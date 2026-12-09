"""A helper process for the sherpa-onnx models (the non-Whisper transcribers
and the voice models).

They run apart from the main worker for two reasons: their native libraries
can clash with the graphics-card libraries Whisper uses when both are loaded
into one process, and if one of them crashes it must not take the whole
server down with it: transcription carries on and the page says what failed.
"""

from __future__ import annotations

import multiprocessing
import threading


def serve(connection) -> None:
    """Runs in the helper process: load models and answer requests."""
    from . import engines

    # This is a separate process, so the graphics-card libraries (shipped as
    # pip packages) must be made findable here too, or a CUDA sherpa model
    # silently falls back to the processor.
    engines._add_nvidia_dll_dirs()

    recognizers: dict = {}
    voices = engines.VoicesLocal()
    detector = engines.SpeechDetector()

    def status(text: str) -> None:
        try:
            connection.send(("status", text))
        except Exception:
            pass

    while True:
        try:
            op, args = connection.recv()
        except (EOFError, OSError):
            return
        try:
            if op == "stt_load":
                key, provider = args
                spot = (key, provider)
                if spot not in recognizers:
                    while len(recognizers) >= 2:  # at most two held: the one in use and its partner
                        recognizers.pop(next(iter(recognizers)))
                    recognizers[spot] = engines.load_sherpa(key, status, provider)
                result = None
            elif op == "stt":
                key, samples, provider = args
                spot = (key, provider)
                if spot not in recognizers:
                    while len(recognizers) >= 2:
                        recognizers.pop(next(iter(recognizers)))
                    recognizers[spot] = engines.load_sherpa(key, status, provider)
                result = engines.decode_sherpa(recognizers[spot], key, samples)
            # The voice and speech-detector requests may name the chip to run
            # on ("cpu" or "cuda", chosen by placement.py); without one, the
            # processor.
            elif op == "vad":
                result = detector.speech_seconds(args[0], *args[1:2])
            elif op == "voices_load":
                voices.load(status, *args[:1])
                result = None
            elif op == "split":
                result = voices.split(args[0], *args[1:2])
            elif op == "print":
                result = voices.print_of(args[0], *args[1:2])
            else:
                raise RuntimeError(f"unknown request: {op}")
            connection.send(("ok", result))
        except Exception as error:  # report it; stay alive for the next request
            connection.send(("error", str(error)))


class Sidecar:
    """The main worker's handle on the helper process."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._process = None
        self._connection = None
        self.crashes = 0

    def kill(self) -> None:
        """Stop the helper process now, even in the middle of a request (a
        request waiting on it then fails at once). It starts again on next use,
        with a clean slate."""
        process = self._process
        if process is not None:
            try:
                process.kill()
                process.join(timeout=5)
            except Exception:
                pass
        self._process = None
        self.crashes = 0

    def _ensure(self) -> None:
        if self._process is not None and self._process.is_alive():
            return
        if self._process is not None and self._process.exitcode not in (None, -9):
            self.crashes += 1  # it died between requests (not by being stopped)
            self._process = None
        if self.crashes >= 3:
            raise RuntimeError("switched off after stopping unexpectedly three times; restart the server to try again")
        context = multiprocessing.get_context("spawn")
        self._connection, child = context.Pipe()
        self._process = context.Process(target=serve, args=(child,), daemon=True, name="myna-sherpa")
        self._process.start()
        child.close()

    def call(self, op: str, *args, report=None, timeout: float = 900, wait: float | None = None):
        """Run `op` in the helper. `wait` bounds how long to queue behind
        another request (None = as long as it takes); live audio uses a short
        wait so a slow job elsewhere can't hold it up."""
        if not self._lock.acquire(timeout=-1 if wait is None else wait):
            raise RuntimeError("the helper is busy with something else")
        try:
            return self._call(op, *args, report=report, timeout=timeout)
        finally:
            self._lock.release()

    def _call(self, op: str, *args, report=None, timeout: float = 900):
        self._ensure()
        try:
            self._connection.send((op, args))
            while True:
                if not self._connection.poll(timeout):
                    # Its answer would arrive in reply to the next request, so
                    # stop it; it starts again cleanly on next use.
                    self.kill()
                    raise RuntimeError("the helper took too long and was restarted")
                kind, value = self._connection.recv()
                if kind == "status":
                    if report:
                        report(value)
                elif kind == "ok":
                    return value
                else:
                    raise RuntimeError(value)
        except (EOFError, OSError, BrokenPipeError) as error:
            code = None
            if self._process is not None:
                self._process.join(timeout=2)
                code = self._process.exitcode
            self._process = None
            self.crashes += 1
            shown = f"0x{code & 0xFFFFFFFF:08x}" if isinstance(code, int) else "unknown"
            raise RuntimeError(f"its helper process stopped unexpectedly (code {shown})") from error


# The helper for live audio, and a second one for background work (trying a
# model on the Experiment tab, re-processing, tuning), so that background work
# never queues in front of live audio.
helper = Sidecar()
background = Sidecar()
