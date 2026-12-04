"""Omi's custom-transcription WebSocket, served by this computer.

The official Omi app has a setting — Developer Settings → Transcription →
Custom — where you point it at a `wss://…/stt/<secret>` endpoint. The app then
streams raw microphone audio there and shows whatever transcript the endpoint
sends back. This lets the Omi app use THIS server (and its Parakeet recognizer)
for transcription instead of Omi's cloud.

Protocol (from Omi's docs and the `locket` reference):
- URL: /stt/<secret> — the secret is the last path segment.
- Inbound audio: raw binary WebSocket frames, signed 16-bit little-endian PCM,
  mono, 16 kHz, no WAV header. A text frame {"type":"CloseStream"} ends it.
- Outbound: JSON {"segments":[{"text":…, "speaker":"SPEAKER_00",
  "start":<s>, "end":<s>}]} — one message per finished utterance. A bare array
  is rejected; `type` must be absent or "Results".
- Omi closes the socket after 90 s of silence, so we keep it alive.

We cut the stream into utterances with a simple energy gate (the same approach
as the phone's live path), transcribe each with the server's recognizer, send
the segment, and also save it into this server's own transcript so it shows up
in Today and Ask too."""

from __future__ import annotations

import numpy as np

RATE = 16000
_WINDOW = 320          # 20 ms at 16 kHz
_SILENCE_CUT = 0.6     # seconds of quiet after speech that ends an utterance
_MAX_SECONDS = 15      # cut a monologue at least this often


class OmiStream:
    """Cuts a 16 kHz float stream into utterances on pauses, the same way the
    phone does: judge each 20 ms window against the room's own noise floor."""

    def __init__(self) -> None:
        self.buf = np.zeros(0, dtype=np.float32)
        self.cursor = 0        # samples of buf already scanned
        self.voiced = 0        # voiced samples in the current utterance
        self.silence = 0       # trailing quiet samples
        self.floor = 0.002     # background level estimate

    def feed(self, pcm: np.ndarray) -> list[np.ndarray]:
        """Add audio; return any utterances that just completed."""
        self.buf = np.concatenate([self.buf, pcm.astype(np.float32)])
        out: list[np.ndarray] = []
        while self.cursor + _WINDOW <= self.buf.size:
            window = self.buf[self.cursor:self.cursor + _WINDOW]
            self.cursor += _WINDOW
            level = float(np.sqrt(np.mean(window * window))) if window.size else 0.0
            # The floor drops quickly to any quieter moment and creeps up slowly,
            # so talk doesn't raise the bar it's judged against.
            if level < self.floor:
                self.floor = self.floor * 0.5 + level * 0.5
            else:
                self.floor *= 1.0005
            self.floor = min(max(self.floor, 0.0002), 0.02)
            speaking = level > max(0.0012, self.floor * 2.2)
            if speaking:
                self.voiced += _WINDOW
                self.silence = 0
            else:
                self.silence += _WINDOW

            cut = 0
            if self.voiced > 0 and self.silence >= _SILENCE_CUT * RATE:
                cut = self.cursor
            elif self.buf.size >= _MAX_SECONDS * RATE:
                cut = self.cursor
            if cut:
                if self.voiced > 0:
                    out.append(self.buf[:cut].copy())
                self.buf = self.buf[cut:]
                self.cursor = self.voiced = self.silence = 0
        return out

    def flush(self) -> list[np.ndarray]:
        """Whatever speech is left when the stream ends."""
        if self.voiced > 0 and self.buf.size:
            utt = self.buf
            self.buf = np.zeros(0, dtype=np.float32)
            self.cursor = self.voiced = self.silence = 0
            return [utt]
        return []


def pcm16_to_float(data: bytes) -> np.ndarray:
    """A binary PCM16 little-endian frame as a float32 array in [-1, 1]."""
    return np.frombuffer(data, dtype="<i2").astype(np.float32) / 32768.0


def store_line(store, text: str, when: float) -> None:
    """Save an Omi-app line into this server's own transcript, so it shows in
    Today and Ask as well."""
    import time
    import uuid

    text = (text or "").strip()
    if not text:
        return
    uid = f"omi-{uuid.uuid4().hex}"
    store.sync(0, [{"kind": "utterance", "id": uid, "updated_at": time.time(), "deleted": False, "data": {
        "text": text, "heardAt": when, "duration": 0.0, "engine": "parakeet",
        "speakerName": "", "context": "omi", "beeId": None,
    }}])
