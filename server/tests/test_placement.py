"""Each speech job runs on the processor or the graphics card, whichever was
measured faster (placement.py)."""

import time

import numpy as np

from myna_server import engines, placement
from myna_server.config import Config


class FakeSide:
    """The background helper: each op takes a set time per second of audio."""

    def __init__(self, pace: dict):
        self.pace = pace          # (op, chip) -> seconds of audio per second of work
        self.calls = []
        self.killed = 0

    def call(self, op, *args, timeout=0, **_):
        self.calls.append((op, args[-1] if args else None))
        if op in ("stt_load", "voices_load"):
            return None
        samples = args[1] if op == "stt" else args[0]
        chip = args[-1]
        time.sleep(len(samples) / 16000 / self.pace[(op, chip)])
        return ""

    def kill(self):
        self.killed += 1


def _fresh(tmp_path, monkeypatch):
    monkeypatch.setattr(engines, "data_dir", lambda: tmp_path)
    table = engines.Speeds()
    monkeypatch.setattr(engines, "speeds", table)
    monkeypatch.setattr(engines, "sherpa_has_cuda", lambda: True)
    placement._recent.clear()
    placement._recent_seconds[0] = 0.0
    for _ in range(4):
        placement.heard(np.zeros(16000 * 3, dtype=np.float32))
    return table


def test_each_job_goes_to_the_faster_chip(tmp_path, monkeypatch):
    _fresh(tmp_path, monkeypatch)
    side = FakeSide({("stt", "cpu"): 400, ("stt", "cuda"): 2000, ("print", "cpu"): 2000,
                     ("print", "cuda"): 400, ("vad", "cpu"): 3000, ("vad", "cuda"): 1000})
    settled = placement.race("sherpa:parakeet-v3", side=side, has_cuda=True, fetch=lambda *a, **k: None)
    assert settled == {"speech": "cuda", "voices": "cpu", "vad": "cpu"}
    assert side.killed == 6   # each chip's copy freed before timing the other
    config = Config(token="x" * 20, stt_model="sherpa:parakeet-v3", stt_device="auto")
    assert engines.sherpa_provider(config) == "cuda"
    assert placement.provider("voices", "auto") == "cpu"
    assert placement.provider("vad", "auto") == "cpu"
    # A choice made by hand still wins.
    assert placement.provider("voices", "gpu") == "cuda"
    assert engines.sherpa_provider(Config(token="x" * 20, stt_device="cpu")) == "cpu"
    assert any("graphics card" in line for line in placement.summary())
    assert not placement.due("sherpa:parakeet-v3")
    # Another transcription model has to be measured again.
    assert placement.due("sherpa:parakeet-v2")
    assert placement.device("speech", "sherpa:parakeet-v2") == ""


def test_a_near_tie_does_not_move_a_job(tmp_path, monkeypatch):
    _fresh(tmp_path, monkeypatch)
    pace = {("stt", "cpu"): 1000, ("stt", "cuda"): 900, ("print", "cpu"): 1000, ("print", "cuda"): 1000,
            ("vad", "cpu"): 1000, ("vad", "cuda"): 1000}
    first = placement.race("sherpa:parakeet-v3", side=FakeSide(pace), has_cuda=True, fetch=lambda *a, **k: None)
    assert first["speech"] in ("cpu", "cuda")
    engines.speeds.note("place:speech", "settled", "cuda")
    # The processor now edges ahead by a few percent: not enough to move.
    pace[("stt", "cpu")] = 950
    pace[("stt", "cuda")] = 920
    again = placement.race("sherpa:parakeet-v3", side=FakeSide(pace), has_cuda=True, fetch=lambda *a, **k: None)
    assert again["speech"] == "cuda"


def test_without_a_graphics_card_build_everything_stays_on_the_processor(tmp_path, monkeypatch):
    _fresh(tmp_path, monkeypatch)
    monkeypatch.setattr(engines, "sherpa_has_cuda", lambda: False)
    side = FakeSide({("stt", "cpu"): 500, ("print", "cpu"): 500, ("vad", "cpu"): 500})
    settled = placement.race("sherpa:parakeet-v3", side=side, has_cuda=False, fetch=lambda *a, **k: None)
    assert set(settled.values()) == {"cpu"}
    assert all(chip == "cpu" for _, chip in side.calls)
    assert engines.sherpa_provider(Config(token="x" * 20, stt_device="gpu")) == "cpu"


def test_speech_starting_stops_the_race_and_settles_nothing(tmp_path, monkeypatch):
    _fresh(tmp_path, monkeypatch)
    side = FakeSide({("stt", "cpu"): 500, ("stt", "cuda"): 500, ("print", "cpu"): 500, ("print", "cuda"): 500,
                     ("vad", "cpu"): 500, ("vad", "cuda"): 500})
    assert placement.race("sherpa:parakeet-v3", side=side, has_cuda=True, busy=lambda: True,
                          fetch=lambda *a, **k: None) == {}
    assert placement.device("speech") == ""


def test_a_chip_that_fails_loses(tmp_path, monkeypatch):
    _fresh(tmp_path, monkeypatch)

    class Broken(FakeSide):
        def call(self, op, *args, **kw):
            if args and args[-1] == "cuda":
                raise RuntimeError("CUDA out of memory")
            return super().call(op, *args, **kw)

    side = Broken({("stt", "cpu"): 500, ("print", "cpu"): 500, ("vad", "cpu"): 500})
    settled = placement.race("sherpa:parakeet-v3", side=side, has_cuda=True, fetch=lambda *a, **k: None)
    assert settled == {"speech": "cpu", "voices": "cpu", "vad": "cpu"}


def test_live_speech_is_kept_in_memory_only_and_bounded():
    placement._recent.clear()
    placement._recent_seconds[0] = 0.0
    for _ in range(40):
        placement.heard(np.zeros(16000 * 5, dtype=np.float32))
    assert placement._recent_seconds[0] <= placement.MAX_TEST_SECONDS + 5
    placement.heard(np.zeros(16000, dtype=np.float32))   # too short to time: not kept
    assert placement.last_heard() > 0


def test_the_writer_test_measures_on_this_pc_and_catches_a_stolen_chore(tmp_path, monkeypatch):
    import json

    from myna_server import writer_test

    monkeypatch.setattr(engines, "data_dir", lambda: tmp_path)
    monkeypatch.setattr(engines, "speeds", engines.Speeds())

    class Writer:
        name, _file, running_on = "gemma", "gemma.gguf", "shared"
        last_timings = {}

        def __init__(self, items):
            self.items = items

        def generate(self, instructions, prompt, max_tokens):
            assert "Nearby voice A: That's fine. I'll pick up the dry cleaning" in prompt
            self.last_timings = {"prompt_per_second": 812.4, "predicted_per_second": 21.37,
                                 "prompt_n": 900, "predicted_n": 260}
            return json.dumps({"title": "Plumber", "action_items": self.items})

    good = Writer([{"description": "Text the plumber to confirm Thursday at nine", "said_by": "you",
                    "quote": "I'll text him tonight to confirm Thursday at nine"},
                   {"description": "Call the landlord", "said_by": "you", "quote": "I'll call the landlord tomorrow"}])
    assert writer_test.due("gemma.gguf")
    result = writer_test.run(good, now=1_765_000_000)
    assert result["reading"] == 812.4 and result["writing"] == 21.4 and result["found_mine"]
    assert result["thrown_out"] == ["Call the landlord"] and result["others_taken"] == []
    assert not writer_test.due("gemma.gguf")
    line = writer_test.line(writer_test.last("gemma.gguf"))
    assert "812.4 tokens/s" in line and "21.4 tokens/s" in line and "kept to what was said" in line

    greedy = Writer([{"description": "Pick up the dry cleaning", "said_by": "you",
                      "quote": "I'll pick up the dry cleaning on the way home tonight"}])
    bad = writer_test.run(greedy)
    # The nearby voice's chore isn't on a "You:" line, so it's thrown out, and nothing of hers was found.
    assert bad["thrown_out"] == ["Pick up the dry cleaning"] and not bad["found_mine"]
    assert "missed your to-do" in writer_test.line(bad)
