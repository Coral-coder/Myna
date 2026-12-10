"""Reading the audio the phone sends: 16-bit mono WAV."""

from __future__ import annotations

import io
import wave

import numpy as np


class AudioError(ValueError):
    pass


def decode_wav(data: bytes) -> tuple[np.ndarray, int]:
    """Return (samples in -1..1 as float32, sample rate)."""
    try:
        with wave.open(io.BytesIO(data), "rb") as wav:
            channels = wav.getnchannels()
            width = wav.getsampwidth()
            rate = wav.getframerate()
            frames = wav.readframes(wav.getnframes())
    except (wave.Error, EOFError) as error:
        raise AudioError(f"not a WAV file: {error}") from error
    if width != 2:
        raise AudioError(f"expected 16-bit audio, got {width * 8}-bit")
    samples = np.frombuffer(frames, dtype="<i2").astype(np.float32) / 32768.0
    if channels > 1:
        samples = samples.reshape(-1, channels).mean(axis=1)
    return samples, rate


def resample_to_16k(samples: np.ndarray, rate: int) -> np.ndarray:
    """Linear resampling; the phone already sends 16 kHz, so this is rarely used."""
    if rate == 16000 or samples.size == 0:
        return samples
    duration = samples.size / rate
    target = int(round(duration * 16000))
    source_positions = np.linspace(0, samples.size - 1, num=target)
    return np.interp(source_positions, np.arange(samples.size), samples).astype(np.float32)


def level(samples: np.ndarray, target: float = 0.8, most: float = 8.0) -> np.ndarray:
    """Bring quiet audio up to a working loudness before it is transcribed.

    Speech from across a room arrives very quiet, and the models do much better
    when it isn't. The gain is set from the loud end of the clip (so a single
    click doesn't decide it) and capped, so near-silence isn't blown up into
    noise. Omi uses the same bounded peak gain (0.8 of full scale; it caps at
    4x, this allows 8x for far-field speech). The earlier 30x cap blew room
    noise up far enough for recognizers to "hear" words in it.
    """
    if samples.size == 0:
        return samples
    loud = float(np.percentile(np.abs(samples), 99.5))
    if loud <= 1e-5:
        return samples
    gain = min(target / loud, most)
    if gain <= 1.05:
        return samples
    return np.clip(samples * gain, -1.0, 1.0).astype(np.float32)


class LiveGain:
    """Raises a quiet live stream to a steady speaking level before it is cut
    into utterances, so the pause detector and the recognizer both hear it.

    The Bee bracelet has no microphone gain setting over Bluetooth (its
    commands cover transmit power, bitrate, brightness and recording state
    only), and its audio often arrives far quieter than the Omi's. So the
    boost happens here. `auto` follows the voice: the gain only moves on
    stretches that rise well above their own quiet moments (speech), drops at
    once when it gets loud, and creeps back up slowly, capped at `most` so
    room noise isn't blown up. `extra_db` is a fixed boost on top (0 to 24 dB)
    for a person who wants it louder still.
    """

    WINDOW = 320  # 20 ms at 16 kHz

    def __init__(self, auto: bool = True, extra_db: float = 0.0, target: float = 0.08, most: float = 16.0) -> None:
        self.auto = auto
        self.extra = float(10 ** (min(max(float(extra_db or 0.0), 0.0), 24.0) / 20))
        self.target = target
        self.most = most
        self.gain = 1.0
        self.floor = 0.0005

    @property
    def active(self) -> bool:
        return self.auto or self.extra > 1.0

    def apply(self, pcm: np.ndarray) -> np.ndarray:
        if pcm.size == 0 or not self.active:
            return pcm
        if self.auto:
            usable = pcm.size - pcm.size % self.WINDOW
            speech = []
            for level in np.sqrt(np.mean(np.square(pcm[:usable].reshape(-1, self.WINDOW)), axis=1)) if usable else []:
                level = float(level)
                # The background estimate falls at once to any quieter moment and
                # creeps up slowly, so talking doesn't raise the bar it's judged by.
                if level < self.floor:
                    self.floor = level
                else:
                    self.floor = min(self.floor * 1.002, 0.02)
                self.floor = max(self.floor, 0.0001)
                if level > max(0.0006, self.floor * 3):
                    speech.append(level)
            if speech:
                wanted = min(max(self.target / max(speech), 1.0), self.most)
                if wanted < self.gain:
                    self.gain = wanted
                else:
                    self.gain += (wanted - self.gain) * 0.1
        total = self.gain * self.extra
        if total <= 1.01:
            return pcm
        return np.clip(pcm * total, -1.0, 1.0).astype(np.float32)


def loudness(samples: np.ndarray) -> float:
    """How loud a clip is overall (root mean square)."""
    return float(np.sqrt(np.mean(np.square(samples)))) if samples.size else 0.0
