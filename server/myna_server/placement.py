"""Putting each speech job on the processor or the graphics card, whichever
is faster on this computer, without anyone having to choose.

Three jobs run on the speech side, the same three models Omi's servers use:
the recognizer (Parakeet TDT 0.6B v3), the voice print (WeSpeaker ResNet34)
and the speech detector (Silero). Each can run on either chip. Which one is
faster depends on the computer, the driver and what else is loaded, so the
server races them: while things are quiet it runs each job on both chips over
the same recent speech, in the background helper (never the one serving live
audio), and keeps the faster one. It races again every few days, and whenever
the transcription model changes.

To avoid moving back and forth on a near tie, a job only moves when the other
chip is clearly faster (MOVE_MARGIN).

Recent speech: the kept recordings when there are any, else the last minute
or so of live speech held in memory only (never written to disk), else a test
signal (which measures speed fairly well, since the work is mostly in reading
the audio, but says so on the Models page).
"""

from __future__ import annotations

import threading
import time
from collections import deque

import numpy as np

RATE = 16000
JOBS = ("speech", "voices", "vad")
NAMES = {"speech": "Transcription", "voices": "Voice prints", "vad": "Speech detector"}
MOVE_MARGIN = 1.10        # the other chip must be at least 10% faster to move
RACE_AGAIN_DAYS = 3
QUIET_SECONDS = 10 * 60   # no speech heard for this long before racing
MAX_TEST_SECONDS = 60     # audio raced per chip
_MIN_CLIP = 2.0

_recent: deque = deque()
_recent_seconds = [0.0]
_lock = threading.Lock()
_last_heard = [0.0]
state = {"running": False, "status": ""}


def heard(samples: np.ndarray) -> None:
    """Keep a little recent live speech, in memory only, to race on."""
    _last_heard[0] = time.time()
    seconds = len(samples) / RATE
    if seconds < _MIN_CLIP:
        return
    with _lock:
        _recent.append(np.asarray(samples, dtype=np.float32).copy())
        _recent_seconds[0] += seconds
        while _recent and _recent_seconds[0] - len(_recent[0]) / RATE >= MAX_TEST_SECONDS:
            _recent_seconds[0] -= len(_recent.popleft()) / RATE


def last_heard() -> float:
    return _last_heard[0]


def _key(job: str) -> str:
    return f"place:{job}"


def row(job: str) -> dict:
    from .engines import speeds

    return speeds.get(_key(job))


def device(job: str, model: str = "") -> str:
    """Where a job was found to run fastest: "cuda", "cpu", or "" when it
    hasn't been raced yet (or was raced with another transcription model)."""
    found = row(job)
    if not found.get("settled"):
        return ""
    if job == "speech" and model and found.get("model") != model:
        return ""
    return str(found["settled"])


def provider(job: str, setting: str = "auto", model: str = "", unmeasured: str = "cpu") -> str:
    """The onnxruntime provider a job should use now. `setting` is the
    user's choice ("auto", "gpu", "cpu"); a graphics-card choice only counts
    when the graphics-card build of sherpa-onnx is installed."""
    from .engines import sherpa_has_cuda

    if setting in ("gpu", "cuda"):
        wanted = "cuda"
    elif setting == "cpu":
        wanted = "cpu"
    else:
        wanted = device(job, model) or unmeasured
    return "cuda" if wanted == "cuda" and sherpa_has_cuda() else "cpu"


def due(model: str, now: float | None = None) -> bool:
    """Whether the jobs should be raced (again)."""
    now = now or time.time()
    speech = row("speech")
    if not speech.get("settled") or speech.get("model") != model:
        return True
    return any(now - float(row(job).get("at") or 0) >= RACE_AGAIN_DAYS * 86400 for job in JOBS)


def summary() -> list[str]:
    """One line per job for the Models page."""
    lines = []
    for job in JOBS:
        found = row(job)
        if not found.get("settled"):
            continue
        chip = "graphics card" if found["settled"] == "cuda" else "processor"
        cpu, gpu = float(found.get("cpu") or 0), float(found.get("cuda") or 0)
        if gpu > 0:
            detail = f"{cpu:.0f}x real time on the processor, {gpu:.0f}x on the graphics card"
        else:
            detail = f"{cpu:.0f}x real time on the processor; no graphics-card build to compare"
        when = time.strftime("%d %b %H:%M", time.localtime(float(found.get("at") or 0)))
        test = " (measured on a test signal)" if found.get("test") else ""
        lines.append(f"{NAMES[job]}: {chip} ({detail}, {when}){test}")
    return lines


def _test_audio(store) -> tuple[list[np.ndarray], bool]:
    """Recent speech to race on, up to MAX_TEST_SECONDS, and whether it is a
    test signal rather than real speech."""
    import wave

    clips: list[np.ndarray] = []
    total = 0.0
    if store is not None:
        try:
            for clip in reversed(store.clips_since(time.time() - 3 * 86400)):
                if float(clip.get("seconds") or 0) < _MIN_CLIP:
                    continue
                with wave.open(clip["path"], "rb") as source:
                    audio = np.frombuffer(source.readframes(source.getnframes()), dtype="<i2").astype(np.float32) / 32768.0
                clips.append(audio[: 30 * RATE])
                total += len(clips[-1]) / RATE
                if total >= MAX_TEST_SECONDS:
                    break
        except Exception:
            pass
    if total < 10:
        with _lock:
            clips.extend(list(_recent))
            total = sum(len(clip) for clip in clips) / RATE
    if total >= 10:
        return clips, False
    # A voice-like test signal: a pitched buzz with moving formants and pauses.
    rng = np.random.default_rng(7)
    out = []
    for _ in range(4):
        t = np.arange(int(8 * RATE)) / RATE
        pitch = 120 + 30 * np.sin(2 * np.pi * 0.7 * t)
        buzz = np.sign(np.sin(2 * np.pi * np.cumsum(pitch) / RATE))
        shape = 0.5 + 0.5 * np.sin(2 * np.pi * 3.1 * t) * np.sin(2 * np.pi * 0.4 * t)
        signal = 0.1 * buzz * shape + 0.01 * rng.standard_normal(t.size)
        signal[int(3.5 * RATE): int(4.3 * RATE)] *= 0.02
        out.append(signal.astype(np.float32))
    return out, True


def _measure(side, op_load, op_run, clips: list[np.ndarray], busy) -> float:
    """Seconds of audio per second of work for one job on one chip; 0 if it
    couldn't run. The first run warms the chip up and isn't counted."""
    if op_load is not None:
        side.call(*op_load, timeout=900)
    side.call(*op_run(clips[0][: 3 * RATE]), timeout=300)
    spent, audio = 0.0, 0.0
    for clip in clips:
        if busy():
            raise InterruptedError
        began = time.perf_counter()
        side.call(*op_run(clip), timeout=300)
        spent += time.perf_counter() - began
        audio += len(clip) / RATE
    return audio / spent if spent > 0 else 0.0


def race(model: str, store=None, busy=lambda: False, side=None, has_cuda: bool | None = None,
         fetch=None) -> dict[str, str]:
    """Run each job on both chips over recent speech and keep the faster.
    Returns {job: "cpu"/"cuda"} for the jobs that were settled. Stops (and
    settles nothing) if `busy()` turns true, i.e. speech started again."""
    from . import sidecar
    from .engines import fetch_sherpa, sherpa_has_cuda, speeds

    if state["running"]:
        return {}
    side = side or sidecar.background
    has_cuda = sherpa_has_cuda() if has_cuda is None else has_cuda
    fetch = fetch or fetch_sherpa
    key = model.removeprefix("sherpa:")
    state.update(running=True, status="Measuring the processor against the graphics card…")
    settled: dict[str, str] = {}
    try:
        clips, test = _test_audio(store)
        chips = ("cpu", "cuda") if has_cuda else ("cpu",)
        plans = {
            "speech": lambda chip: (("stt_load", key, chip), lambda clip: ("stt", key, clip, chip)),
            "voices": lambda chip: (("voices_load", chip), lambda clip: ("print", clip[: 30 * RATE], chip)),
            "vad": lambda chip: (None, lambda clip: ("vad", clip, chip)),
        }
        if not model.startswith("sherpa:"):
            plans.pop("speech")   # Whisper places itself (engines.choose_speech_device)
        results: dict[str, dict[str, float]] = {}
        for job, plan in plans.items():
            results[job] = {}
            for chip in chips:
                state["status"] = f"Timing {NAMES[job].lower()} on the {'graphics card' if chip == 'cuda' else 'processor'}…"
                try:
                    if job == "speech":
                        fetch(key, provider=chip)
                    load, run = plan(chip)
                    results[job][chip] = _measure(side, load, run, clips, busy)
                except InterruptedError:
                    state["status"] = "Stopped: speech started. It will measure again when things are quiet."
                    return {}
                except Exception as error:
                    results[job][chip] = 0.0
                    results[job][f"{chip}_error"] = str(error)[:200]
                finally:
                    side.kill()   # free that chip's copy before timing the other
        now = time.time()
        for job, paces in results.items():
            cpu, gpu = paces.get("cpu", 0.0), paces.get("cuda", 0.0)
            if cpu <= 0 and gpu <= 0:
                continue
            before = row(job).get("settled") if (job != "speech" or row(job).get("model") == model) else None
            if before == "cuda" and gpu > 0:
                pick = "cpu" if cpu > gpu * MOVE_MARGIN else "cuda"
            elif before == "cpu" and cpu > 0:
                pick = "cuda" if gpu > cpu * MOVE_MARGIN else "cpu"
            else:
                pick = "cuda" if gpu > cpu else "cpu"
            for name, value in (("cpu", round(cpu, 1)), ("cuda", round(gpu, 1)), ("settled", pick), ("at", now),
                                ("model", model if job == "speech" else ""), ("test", test)):
                speeds.note(_key(job), name, value)
            settled[job] = pick
        state["status"] = "; ".join(summary()) or "Nothing could be measured."
        return settled
    finally:
        state["running"] = False
