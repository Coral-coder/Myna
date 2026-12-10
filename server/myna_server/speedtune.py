"""Making the main writing model as fast as this computer allows.

When the main model runs on the processor (all of it, or the part that
doesn't fit on the graphics card), its speed depends on settings llama.cpp
leaves to us: which cores do the work, how many threads read the prompt, how
big a slice of the prompt goes to the card at once, whether a small model
guesses the next words ahead for the big one to check. The best mix differs
by model and by computer, so the server tries each setting on real requests,
keeps the fastest, and shows the speed before and after.

Every setting here is one the pinned llama.cpp build accepts
(tests/check_llama_flags.py checks that in the release workflow). If a setting
still stops the model loading, that setting is marked failed and the model
loads with the plain settings it used before, so tuning never leaves it slower
or unable to start.
"""

from __future__ import annotations

import os
import re
import struct
import sys
from dataclasses import dataclass, field
from functools import lru_cache

# A typical request: a few thousand words of transcript in, a few hundred out.
# A setting is judged by how long that request would take with it.
TYPICAL_PROMPT_TOKENS = 2500
TYPICAL_ANSWER_TOKENS = 300
MEASURE_EACH = 3          # real requests measured on a setting before trying the next
IDLE_BEFORE_SWITCH = 90   # seconds with no request before the model is reloaded to try a setting

# Small models from the same family as the main one, which guess the next
# words for it to check in one pass (speculative decoding). Only used for a big
# dense model, where every word costs a full read of the model and checking
# several guessed words at once is nearly free. Same tokenizer as the family.
DRAFTS = (
    (re.compile(r"llama-3\.[0-3]|meta-llama-3", re.I),
     ("bartowski/Llama-3.2-1B-Instruct-GGUF", "Llama-3.2-1B-Instruct-Q4_K_M.gguf")),
    (re.compile(r"qwen3-\d", re.I),
     ("bartowski/Qwen_Qwen3-0.6B-GGUF", "Qwen_Qwen3-0.6B-Q8_0.gguf")),
    (re.compile(r"qwen2\.5-\d", re.I),
     ("bartowski/Qwen2.5-0.5B-Instruct-GGUF", "Qwen2.5-0.5B-Instruct-Q8_0.gguf")),
    (re.compile(r"gemma-3-\d", re.I),
     ("ggml-org/gemma-3-1b-it-GGUF", "gemma-3-1b-it-Q8_0.gguf")),
)
DRAFT_WORTH_GB = 20.0     # smaller main models are fast enough without one


# -- the processor's cores ------------------------------------------------------

@dataclass(frozen=True)
class Cores:
    fast: tuple[int, ...]          # one logical processor on each fast core
    fast_logical: tuple[int, ...]  # every logical processor on the fast cores
    total_cores: int
    hybrid: bool                   # fast and efficient cores (like the i9-14900K's 8 + 16)


def parse_cores(buffer: bytes) -> Cores | None:
    """Read Windows' GetLogicalProcessorInformationEx(RelationProcessorCore)
    answer: one record per physical core, with its efficiency class (higher is
    faster) and which logical processors it carries."""
    cores: list[tuple[int, list[int]]] = []
    offset = 0
    while offset + 8 <= len(buffer):
        relationship, size = struct.unpack_from("<II", buffer, offset)
        if size < 8:
            break
        # RelationProcessorCore = 0. PROCESSOR_RELATIONSHIP starts at +8:
        # Flags (1), EfficiencyClass (1), Reserved (20), GroupCount (2), then
        # GROUP_AFFINITY records (8-byte mask, 2-byte group, padding) from +32.
        if relationship == 0 and offset + 42 <= len(buffer):
            efficiency = buffer[offset + 9]
            groups = struct.unpack_from("<H", buffer, offset + 30)[0]
            if groups >= 1:
                mask, group = struct.unpack_from("<QH", buffer, offset + 32)
                if group == 0:   # llama.cpp pins within the first 64 on Windows
                    ids = [bit for bit in range(64) if mask >> bit & 1]
                    if ids:
                        cores.append((efficiency, ids))
        offset += size
    if not cores:
        return None
    classes = {efficiency for efficiency, _ in cores}
    top = max(classes)
    fast = sorted((ids for efficiency, ids in cores if efficiency == top), key=lambda ids: ids[0])
    return Cores(fast=tuple(ids[0] for ids in fast),
                 fast_logical=tuple(sorted(i for ids in fast for i in ids)),
                 total_cores=len(cores), hybrid=len(classes) > 1)


@lru_cache(maxsize=1)
def cores() -> Cores | None:
    """This computer's cores (Windows only; None elsewhere or if unreadable)."""
    if sys.platform != "win32":
        return None
    try:
        import ctypes
        from ctypes import wintypes

        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        call = kernel.GetLogicalProcessorInformationEx
        call.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.POINTER(wintypes.DWORD)]
        call.restype = wintypes.BOOL
        length = wintypes.DWORD(0)
        call(0, None, ctypes.byref(length))
        if not length.value:
            return None
        buffer = ctypes.create_string_buffer(length.value)
        if not call(0, buffer, ctypes.byref(length)):
            return None
        return parse_cores(buffer.raw[: length.value])
    except Exception:
        return None


def mask(ids) -> str:
    """llama.cpp's --cpu-mask form: hex, bit n = logical processor n."""
    value = 0
    for i in ids:
        value |= 1 << i
    return hex(value)


# -- the settings tried -----------------------------------------------------------

@dataclass(frozen=True)
class Profile:
    name: str
    label: str            # shown in the server window
    args: tuple[str, ...] = ()
    draft: tuple[str, str] | None = None   # (repo, file) of a model that guesses ahead
    extra: dict = field(default_factory=dict, compare=False)


# Kept for every tuned setting: high thread priority (llama.cpp also stops
# Windows throttling those threads), and the model's working memory (its
# attention cache) at 8 bits instead of 16, which halves it so more of the
# model fits on the graphics card and less has to be read per word.
COMMON = ("--prio", "2", "-ctk", "q8_0", "-ctv", "q8_0")


def draft_for(model_file: str, size_gb: float, moe: bool, mtp: bool) -> tuple[str, str] | None:
    if moe or mtp or size_gb < DRAFT_WORTH_GB:
        return None
    for pattern, draft in DRAFTS:
        if pattern.search(model_file):
            return draft
    return None


def profiles(device: str, model_file: str, size_gb: float, moe: bool, mtp: bool,
             configured_threads: int = 0, layout: Cores | None = None) -> list[Profile]:
    """The settings worth trying for this model where it runs ("cpu" or
    "shared"). Empty for a model wholly on the graphics card."""
    if device not in ("cpu", "shared"):
        return []
    layout = layout if layout is not None else cores()
    if layout is not None and layout.fast:
        fast = list(layout.fast)
        threads = configured_threads or len(fast)
        pinned = fast[:threads]
        wide = list(layout.fast_logical)
    else:
        threads = configured_threads or max(2, min(8, (os.cpu_count() or 8) // 4))
        pinned, wide = [], []
    base = ["-t", str(threads)]
    pin = ["--cpu-mask", mask(pinned), "--cpu-strict", "1"] if pinned else []
    if wide:
        # Reading the prompt is arithmetic, not memory-bound: every fast
        # logical processor helps there, while writing word by word stays on
        # one thread per fast core.
        reading = ["-tb", str(len(wide)), "-Cb", mask(wide), "--cpu-strict-batch", "1"]
    else:
        reading = ["-tb", str(max(threads, (os.cpu_count() or threads) // 2))]

    found = [
        Profile("fast", "fast cores", tuple([*COMMON, *base, *pin])),
        Profile("fast-wide", "fast cores, wider prompt reading", tuple([*COMMON, *base, *pin, *reading])),
        Profile("unpinned", "Windows picks the cores", tuple([*COMMON, *base])),
    ]
    if device == "shared":
        # Bigger slices of the prompt per trip to the graphics card.
        found.append(Profile("big-batch", "fast cores, prompt read in bigger slices",
                             tuple([*COMMON, *base, *pin, *reading, "-b", "2048", "-ub", "2048"])))
    if not mtp:
        # Repeated phrases (names, quotes from the transcript) guessed from
        # what's already been said, checked in one pass. No extra model.
        found.append(Profile("echo", "fast cores, guesses repeated phrases",
                             tuple([*COMMON, *base, *pin, *reading, "--spec-type", "ngram-mod"])))
    draft = draft_for(model_file, size_gb, moe, mtp)
    if draft is not None:
        found.append(Profile("draft", "fast cores, a small model guesses ahead",
                             tuple([*COMMON, *base, *pin, *reading, "--spec-type", "draft-simple",
                                    "--spec-draft-n-max", "8",
                                    # The small model on the card when sharing it; on the
                                    # processor when the card is left to the others.
                                    "-ngld", "all" if device == "shared" else "0"]), draft=draft))
    return found


def draft_args(path: str) -> list[str]:
    return ["-md", path]


# -- choosing -------------------------------------------------------------------

def key(model_file: str, device: str, name: str = "") -> str:
    return f"tune|{model_file}|{device}" + (f"|{name}" if name else "")


def cost(row: dict) -> float:
    """Seconds a typical request would take at these measured speeds."""
    writing = float(row.get("writing") or 0)
    reading = float(row.get("reading") or 0)
    if writing <= 0:
        return float("inf")
    return TYPICAL_ANSWER_TOKENS / writing + (TYPICAL_PROMPT_TOKENS / reading if reading > 0 else 0.0)


def choose(model_file: str, device: str, found: list[Profile], speeds) -> tuple[Profile | None, str]:
    """The setting to load with next, and why in words. Each setting is
    measured on a few real requests in turn; then the fastest is kept."""
    if not found:
        return None, ""
    whole = key(model_file, device)
    row = speeds.get(whole)
    if "before" not in row:
        # Remember how fast it ran before any tuning, to show the difference.
        before = speeds.get(model_file)
        by_device = (before.get("by_device") or {}).get(device) or {}
        speeds.note(whole, "before", {"writing": float(by_device.get("writing") or before.get("writing") or 0),
                                      "reading": float(before.get("reading") or 0)})
    usable = [p for p in found if not speeds.get(key(model_file, device, p.name)).get("failed")]
    if not usable:
        return None, "tuned settings didn't load here; using the plain ones"
    settled = row.get("settled")
    for profile in usable:
        if profile.name == settled:
            return profile, "fastest measured"
    for number, profile in enumerate(usable, 1):
        if int(speeds.get(key(model_file, device, profile.name)).get("requests") or 0) < MEASURE_EACH:
            return profile, f"trying setting {number} of {len(usable)}"
    best = min(usable, key=lambda p: cost(speeds.get(key(model_file, device, p.name))))
    speeds.note(whole, "settled", best.name)
    return best, "fastest measured"


def summary(model_file: str, device: str, speeds) -> str:
    """One line for the server window: the speed before tuning and now."""
    row = speeds.get(key(model_file, device))
    before = float((row.get("before") or {}).get("writing") or 0)
    settled = row.get("settled")
    if not settled:
        return ""
    now = float(speeds.get(key(model_file, device, settled)).get("writing") or 0)
    if before > 0 and now > 0:
        return f"{now:.1f} words/s, was {before:.1f} before tuning"
    return f"{now:.1f} words/s" if now > 0 else ""
