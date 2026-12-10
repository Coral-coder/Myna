"""What the server is doing, for the dashboard: models at work, how long each
job takes, live audio streams and the computer's own load.

Nothing here keeps what was said or written. Jobs are recorded by kind, model
and duration only, so the dashboard can be left open without showing any of
the data the server holds.
"""

from __future__ import annotations

import functools
import itertools
import os
import shutil
import subprocess
import sys
import threading
import time
from collections import deque
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Callable, Iterator

try:  # psutil is a dependency; the dashboard still works (with less) without it.
    import psutil
except Exception:  # pragma: no cover - only when the install is incomplete
    psutil = None


class Tracker:
    """Jobs in progress and the last few hundred finished ones, by kind,
    label, model and duration. Safe to use from any thread."""

    def __init__(self, keep: int = 300) -> None:
        self._lock = threading.Lock()
        self._ids = itertools.count(1)
        self._running: dict[int, dict] = {}
        self._recent: deque[dict] = deque(maxlen=keep)
        self._streams: dict[int, dict] = {}
        self._counts: dict[str, int] = {}
        self._queued = 0
        self.audio_seconds = 0.0
        self.started = time.time()

    # -- jobs -----------------------------------------------------------------------

    def start(self, kind: str, label: str, model: str = "") -> int:
        job = next(self._ids)
        with self._lock:
            self._running[job] = {"id": job, "kind": kind, "label": label, "model": model,
                                  "started": time.time(), "_t": time.perf_counter()}
        return job

    def finish(self, job: int, ok: bool = True) -> None:
        with self._lock:
            entry = self._running.pop(job, None)
            if entry is None:
                return
            took = time.perf_counter() - entry.pop("_t")
            entry.update({"seconds": round(took, 3), "ok": ok, "ended": time.time()})
            self._recent.append(entry)
            self._counts[entry["kind"]] = self._counts.get(entry["kind"], 0) + 1

    @contextmanager
    def job(self, kind: str, label: str, model: str = "") -> Iterator[int]:
        job = self.start(kind, label, model)
        ok = False
        try:
            yield job
            ok = True
        finally:
            self.finish(job, ok)

    def wrap(self, obj: Any, method: str, kind: str, label: str) -> None:
        """Times every call of `obj.method` from now on. The model's name is read
        at each call, so switching models shows up. Does nothing to an object
        that can't take it."""
        if obj is None:
            return
        original = getattr(obj, method, None)
        if not callable(original) or getattr(original, "_myna_tracked", False):
            return

        @functools.wraps(original)
        def tracked(*args, **kwargs):
            with self.job(kind, label, str(getattr(obj, "name", "") or "")):
                return original(*args, **kwargs)

        tracked._myna_tracked = True  # type: ignore[attr-defined]
        try:
            setattr(obj, method, tracked)
        except Exception:
            pass

    # -- waiting work -------------------------------------------------------------

    def queued(self, change: int) -> None:
        with self._lock:
            self._queued = max(0, self._queued + change)

    # -- live audio streams -------------------------------------------------------

    def stream_open(self, kind: str, codec: str = "") -> int:
        stream = next(self._ids)
        with self._lock:
            self._streams[stream] = {"id": stream, "kind": kind, "codec": codec, "started": time.time(),
                                     "audio_seconds": 0.0}
        return stream

    def stream_audio(self, stream: int, seconds: float) -> None:
        with self._lock:
            entry = self._streams.get(stream)
            if entry is not None:
                entry["audio_seconds"] += seconds
            self.audio_seconds += seconds

    def stream_close(self, stream: int) -> None:
        with self._lock:
            self._streams.pop(stream, None)

    # -- what the dashboard reads -------------------------------------------------

    def snapshot(self, recent: int = 60) -> dict:
        now = time.time()
        with self._lock:
            running = [
                {k: v for k, v in entry.items() if not k.startswith("_")} | {"elapsed": round(now - entry["started"], 1)}
                for entry in self._running.values()
            ]
            done = list(self._recent)[-recent:]
            streams = [dict(s) | {"elapsed": round(now - s["started"], 1)} for s in self._streams.values()]
            counts = dict(self._counts)
            queued = self._queued
            audio = self.audio_seconds
        durations: dict[str, list[float]] = {}
        for entry in self._recent_copy():
            durations.setdefault(entry["kind"], []).append(entry["seconds"])
        averages = {kind: round(sum(values) / len(values), 3) for kind, values in durations.items() if values}
        running.sort(key=lambda e: e["started"])
        return {
            "running": running,
            "recent": list(reversed(done)),
            "streams": streams,
            "queued": queued,
            "counts": counts,
            "average_seconds": averages,
            "audio_seconds": round(audio, 1),
        }

    def _recent_copy(self) -> list[dict]:
        with self._lock:
            return list(self._recent)


# -- the computer ---------------------------------------------------------------------

_NO_WINDOW = 0x08000000 if sys.platform == "win32" else 0  # CREATE_NO_WINDOW: no console flash


class _Cached:
    """Runs `read` at most once every `every` seconds."""

    def __init__(self, read: Callable[[], Any], every: float) -> None:
        self.read, self.every = read, every
        self.at, self.value = 0.0, None
        self.lock = threading.Lock()

    def __call__(self) -> Any:
        with self.lock:
            if time.time() - self.at >= self.every:
                try:
                    self.value = self.read()
                except Exception:
                    self.value = None
                self.at = time.time()
            return self.value


def _nvidia() -> list[dict] | None:
    exe = shutil.which("nvidia-smi")
    if exe is None:
        return None
    fields = "name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw"
    out = subprocess.run(
        [exe, f"--query-gpu={fields}", "--format=csv,noheader,nounits"],
        capture_output=True, text=True, timeout=4, creationflags=_NO_WINDOW,
    )
    if out.returncode != 0:
        return None
    gpus = []
    for line in out.stdout.strip().splitlines():
        parts = [p.strip() for p in line.split(",")]
        if len(parts) < 6:
            continue

        def number(text: str) -> float | None:
            try:
                return float(text)
            except ValueError:
                return None

        gpus.append({
            "name": parts[0],
            "utilization": number(parts[1]),
            "memory_used_mb": number(parts[2]),
            "memory_total_mb": number(parts[3]),
            "temperature_c": number(parts[4]),
            "power_w": number(parts[5]),
        })
    return gpus or None


_gpu = _Cached(_nvidia, 2.0)


def _process_info(process) -> dict:
    with process.oneshot():
        try:
            name = process.name()
        except Exception:
            name = "?"
        return {
            "pid": process.pid,
            "name": name,
            "cpu": round(process.cpu_percent(interval=None), 1),
            "memory_mb": round(process.memory_info().rss / 1048576, 1),
            "threads": process.num_threads(),
        }


_seen: dict[int, Any] = {}


def system_stats(data_folder: Path | None = None) -> dict:
    """The computer's load right now. A figure that can't be read is None, never
    made up."""
    stats: dict[str, Any] = {
        "cpu_percent": None, "cpu_count": os.cpu_count(), "memory_used_mb": None, "memory_total_mb": None,
        "memory_percent": None, "disk_free_gb": None, "disk_total_gb": None, "processes": [], "gpus": None,
    }
    if psutil is not None:
        try:
            stats["cpu_percent"] = psutil.cpu_percent(interval=None)
            memory = psutil.virtual_memory()
            stats.update(memory_used_mb=round((memory.total - memory.available) / 1048576),
                         memory_total_mb=round(memory.total / 1048576), memory_percent=memory.percent)
        except Exception:
            pass
        try:
            # The worker and anything it started (the model helpers).
            me = _seen.setdefault(os.getpid(), psutil.Process(os.getpid()))
            family = [me]
            for child in me.children(recursive=True):
                family.append(_seen.setdefault(child.pid, child))
            alive = {p.pid for p in family}
            for pid in [pid for pid in _seen if pid not in alive]:
                _seen.pop(pid, None)
            for process in family:
                try:
                    stats["processes"].append(_process_info(process))
                except Exception:
                    continue
        except Exception:
            pass
    try:
        usage = shutil.disk_usage(str(data_folder or Path.home()))
        stats.update(disk_free_gb=round(usage.free / 1e9, 1), disk_total_gb=round(usage.total / 1e9, 1))
    except Exception:
        pass
    stats["gpus"] = _gpu()
    return stats
