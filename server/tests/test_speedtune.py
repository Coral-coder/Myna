"""The speed tune for the main model on the processor: which settings it tries,
how it measures them on real requests and keeps the fastest."""

import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from myna_server import speedtune  # noqa: E402
from myna_server.engines import runner_args  # noqa: E402

HYBRID = speedtune.Cores(fast=(0, 2, 4, 6), fast_logical=(0, 1, 2, 3, 4, 5, 6, 7), total_cores=8, hybrid=True)


def core_record(efficiency: int, mask: int, group: int = 0) -> bytes:
    """One SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX record for a core."""
    body = bytes([1 if bin(mask).count("1") > 1 else 0, efficiency]) + bytes(20)
    body += struct.pack("<H", 1) + struct.pack("<QH", mask, group) + bytes(6)
    return struct.pack("<II", 0, 8 + len(body)) + body


class FakeSpeeds:
    def __init__(self):
        self.table = {}

    def get(self, key):
        return dict(self.table.get(key) or {})

    def note(self, key, name, value):
        self.table.setdefault(key, {})[name] = value

    def measure(self, key, writing, reading=100.0, times=speedtune.MEASURE_EACH):
        row = self.table.setdefault(key, {})
        row.update(writing=writing, reading=reading, requests=int(row.get("requests", 0)) + times)


def test_reads_fast_and_efficient_cores_from_windows():
    # Two hyperthreaded fast cores (class 1) and two efficient cores (class 0).
    buffer = core_record(1, 0b11) + core_record(1, 0b1100) + core_record(0, 1 << 4) + core_record(0, 1 << 5)
    layout = speedtune.parse_cores(buffer)
    assert layout.fast == (0, 2)
    assert layout.fast_logical == (0, 1, 2, 3)
    assert layout.total_cores == 4 and layout.hybrid


def test_same_cores_everywhere_is_not_hybrid():
    layout = speedtune.parse_cores(core_record(0, 1) + core_record(0, 2))
    assert layout.fast == (0, 1) and not layout.hybrid
    assert speedtune.parse_cores(b"") is None


def test_nothing_to_tune_on_the_graphics_card():
    assert speedtune.profiles("gpu", "x.gguf", 7, False, False, layout=HYBRID) == []


def test_settings_tried_on_the_processor():
    found = speedtune.profiles("cpu", "Llama-3.3-70B-Instruct-Q6_K.gguf", 58, False, False, layout=HYBRID)
    names = [p.name for p in found]
    assert names == ["fast", "fast-wide", "unpinned", "echo", "draft"]
    fast = list(found[0].args)
    assert fast[fast.index("-t") + 1] == "4"                 # one thread per fast core
    assert fast[fast.index("--cpu-mask") + 1] == "0x55"      # cores 0, 2, 4 and 6
    wide = list(found[1].args)
    assert wide[wide.index("-tb") + 1] == "8" and wide[wide.index("-Cb") + 1] == "0xff"
    draft = found[-1]
    assert draft.draft[1] == "Llama-3.2-1B-Instruct-Q4_K_M.gguf"
    assert list(draft.args)[list(draft.args).index("-ngld") + 1] == "0"   # card left alone


def test_shared_adds_bigger_batches_and_puts_the_draft_on_the_card():
    found = speedtune.profiles("shared", "Llama-3.3-70B-Instruct-Q6_K.gguf", 58, False, False, layout=HYBRID)
    assert "big-batch" in [p.name for p in found]
    draft = found[-1]
    assert list(draft.args)[list(draft.args).index("-ngld") + 1] == "all"


def test_no_extra_guessing_for_mixture_of_experts_or_mtp_models():
    moe = speedtune.profiles("cpu", "gpt-oss-120b-F16.gguf", 65, True, False, layout=HYBRID)
    assert "draft" not in [p.name for p in moe]
    mtp = speedtune.profiles("shared", "Qwen3.6-35B-A3B-UD-Q4_K_XL.gguf", 23, True, True, layout=HYBRID)
    assert {"draft", "echo"}.isdisjoint(p.name for p in mtp)


def test_measures_each_setting_then_keeps_the_fastest():
    found = speedtune.profiles("cpu", "big.gguf", 58, False, False, layout=HYBRID)
    speeds = FakeSpeeds()
    speeds.table["big.gguf"] = {"writing": 1.2, "reading": 20.0, "by_device": {"cpu": {"writing": 1.1}}}
    first, why = speedtune.choose("big.gguf", "cpu", found, speeds)
    assert first.name == "fast" and "1 of" in why
    assert speeds.get(speedtune.key("big.gguf", "cpu"))["before"]["writing"] == 1.1
    for profile, writing in zip(found, (1.6, 1.8, 1.4, 2.5)):
        speeds.measure(speedtune.key("big.gguf", "cpu", profile.name), writing)
    best, why = speedtune.choose("big.gguf", "cpu", found, speeds)
    assert best.name == "echo" and why == "fastest measured"
    assert speedtune.summary("big.gguf", "cpu", speeds) == "2.5 words/s, was 1.1 before tuning"
    again, _ = speedtune.choose("big.gguf", "cpu", found, speeds)
    assert again.name == "echo"


def test_a_setting_that_failed_to_load_is_never_tried_again():
    found = speedtune.profiles("cpu", "big.gguf", 58, False, False, layout=HYBRID)
    speeds = FakeSpeeds()
    speeds.note(speedtune.key("big.gguf", "cpu", "fast"), "failed", "unknown option")
    first, _ = speedtune.choose("big.gguf", "cpu", found, speeds)
    assert first.name == "fast-wide"
    for profile in found:
        speeds.note(speedtune.key("big.gguf", "cpu", profile.name), "failed", "no")
    assert speedtune.choose("big.gguf", "cpu", found, speeds)[0] is None


def test_tuned_settings_go_after_the_plain_ones_without_doubling_threads():
    plain = runner_args("cpu", "/m.gguf", 8192, 8791, 8)
    tuned = runner_args("cpu", "/m.gguf", 8192, 8791, 8, extra=["-t", "4", "--cpu-mask", "0x55"])
    assert tuned.count("-t") == 1 and tuned[tuned.index("-t") + 1] == "4"
    assert tuned[: len(plain) - 2] == [a for a in plain if a not in ("-t", "8")][: len(plain) - 2]
    assert runner_args("gpu", "/m.gguf", 8192, 8791, 8, extra=["-x"])[-1] == "-x"
