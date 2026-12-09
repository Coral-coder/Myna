"""Only the wearer's own words count as theirs: the voice profile, the live
stream's "is this you?", and write-ups that keep nearby talk out of the
wearer's to-dos and memories."""

import io
import json
import time
import wave

import numpy as np
import pytest
from fastapi.testclient import TestClient

from myna_server import conversations
from myna_server.app import create_app
from myna_server.config import Config
from myna_server.owner_voice import OTHER, UNSURE, YOU, OwnerVoice, keep_print, speaker_tags
from myna_server.store import Store

AUTH = {"Authorization": "Bearer secret-token"}
RATE = 16000


class FakeTranscriber:
    name = "fake-stt"

    def transcribe(self, samples):
        return f"heard {samples.size} samples"


class FakeWriter:
    name = "fake-llm"

    def generate(self, instructions, prompt, max_tokens):
        return "ok"


@pytest.fixture
def app():
    app = create_app(Config(token="secret-token", simple_mode=False), FakeTranscriber(), FakeWriter())
    app.state.save_config = False
    return app


@pytest.fixture
def client(app):
    return TestClient(app)


def pitch_print(samples):
    """A stand-in voice model: low pitch is one voice, high pitch another."""
    spectrum = np.abs(np.fft.rfft(samples[:RATE]))
    return [1.0, 0.0] if int(np.argmax(spectrum)) < 250 else [0.0, 1.0]


def tone(freq, seconds):
    t = np.arange(int(RATE * seconds), dtype=np.float32)
    return (0.1 * np.sin(2 * np.pi * freq * t / RATE)).astype(np.float32)


def wav_bytes(samples):
    out = io.BytesIO()
    with wave.open(out, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(RATE)
        wav.writeframes((np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes())
    return out.getvalue()


# -- the profile -------------------------------------------------------------------

def test_profile_tells_the_wearer_from_others():
    store = Store(":memory:")
    owner = OwnerVoice(store)
    assert not owner.has_profile() and owner.verdict([1.0, 0.0]) == UNSURE
    assert owner.enroll([[1.0, 0.05], [0.95, 0.0]]) == 2
    assert owner.has_profile()
    assert owner.verdict([0.9, 0.1]) == YOU
    assert owner.verdict([0.0, 1.0]) == OTHER
    assert owner.verdict([0.4, 1.0]) == UNSURE   # in between: can't tell


def test_labels_teach_and_unteach_the_profile():
    store = Store(":memory:")
    owner = OwnerVoice(store)
    assert owner.learn("line-1", [0.0, 1.0])
    assert owner.verdict([0.0, 1.0]) == YOU
    assert owner.unlearn(["line-1"]) == 1
    assert not owner.has_profile()


def test_a_new_recording_replaces_the_old_one_but_keeps_labels():
    store = Store(":memory:")
    owner = OwnerVoice(store)
    owner.enroll([[1.0, 0.0]])
    owner.learn("line-1", [1.0, 0.1])
    owner.enroll([[0.9, 0.1], [1.0, 0.0]])
    assert owner.count() == 3


# -- the app's "teach your voice" upload ---------------------------------------------

def test_teach_your_voice_upload_makes_a_profile(app, client):
    app.state.voice_print = pitch_print
    assert client.get("/v3/speech-profile", headers=AUTH).json() == {"has_profile": False}
    reply = client.post("/v3/upload-audio", headers=AUTH,
                        files={"file": ("voice.wav", wav_bytes(tone(150, 12)), "audio/wav")})
    assert reply.status_code == 200, reply.text
    assert reply.json() == {"url": ""}
    assert client.get("/v3/speech-profile", headers=AUTH).json() == {"has_profile": True}
    assert OwnerVoice(app.state.store).verdict([1.0, 0.0]) == YOU


def test_too_short_a_recording_is_refused(app, client):
    app.state.voice_print = pitch_print
    reply = client.post("/v3/upload-audio", headers=AUTH,
                        files={"file": ("voice.wav", wav_bytes(tone(150, 2)), "audio/wav")})
    assert reply.status_code == 400
    assert client.get("/v3/speech-profile", headers=AUTH).json() == {"has_profile": False}


def test_upload_is_refused_when_speakers_are_off(client):
    reply = client.post("/v3/upload-audio", headers=AUTH,
                        files={"file": ("voice.wav", wav_bytes(tone(150, 12)), "audio/wav")})
    assert reply.status_code == 503


# -- the live stream ---------------------------------------------------------------

def test_live_stream_marks_only_the_wearer_as_you(app, client):
    app.state.voice_print = pitch_print
    OwnerVoice(app.state.store).enroll([[1.0, 0.0]])   # the wearer is the low voice
    gap = np.zeros(RATE, dtype=np.float32)
    audio = np.concatenate([tone(150, 2), gap, tone(400, 2), gap])
    pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()
    with client.websocket_connect("/v4/listen?sample_rate=16000&codec=pcm16", headers=AUTH) as ws:
        ws.send_bytes(pcm)
        mine = json.loads(ws.receive_text())[0]
        theirs = json.loads(ws.receive_text())[0]
    assert mine["is_user"] is True and mine["speaker_label_source"] == "auto"
    assert theirs["is_user"] is False
    saved = {line["id"]: line for line in app.state.store.browse("utterance", limit=10)}
    assert saved[mine["id"]]["voiceMatch"] == YOU
    assert saved[theirs["id"]]["voiceMatch"] == OTHER
    # each line keeps its print, so a later label can teach the profile
    assert app.state.store.get_vector("voice", theirs["id"]) == [0.0, 1.0]


def test_labelling_a_line_as_you_teaches_the_voice(app, client):
    store = app.state.store
    now = time.time()
    store.sync(0, [{"kind": "utterance", "id": "a1", "updated_at": now, "deleted": False,
                    "data": {"text": "hi", "heardAt": now - 20, "duration": 1.0, "speakerId": 0,
                             "stream": "s1", "context": "omi"}}])
    keep_print(store, "a1", [0.0, 1.0])
    live = client.get("/v1/conversations/live", headers=AUTH).json()["conversation"]
    reply = client.patch(f"/v1/conversations/{live['id']}/recording-speakers", headers=AUTH, json={
        "selections": [{"conversation_id": live["id"], "segment_ids": ["a1"]}],
        "whole_recording": False, "is_user": True})
    assert reply.status_code == 200
    assert OwnerVoice(store).verdict([0.0, 1.0]) == YOU
    # and "that's not me" takes it back out
    client.patch(f"/v1/conversations/{live['id']}/recording-speakers", headers=AUTH, json={
        "selections": [{"conversation_id": live["id"], "segment_ids": ["a1"]}],
        "whole_recording": False, "is_user": False})
    assert not OwnerVoice(store).has_profile()


# -- write-ups ------------------------------------------------------------------------

def _lines(store, rows):
    lines = []
    for index, (line_id, who, vec, text) in enumerate(rows):
        line = {"id": line_id, "at": 1_700_000_000.0 + index * 5, "text": text, "duration": 2.0,
                "speakerId": who, "stream": "s1", "context": "omi", "speakerName": f"Speaker {who + 1}"}
        keep_print(store, line_id, vec)
        lines.append(line)
    return lines


class Recorder:
    """A writer that records what it was asked and answers with a fixed note."""

    def __init__(self, note):
        self.note = note
        self.asked = []

    def __call__(self, instructions, prompt, max_tokens):
        self.asked.append((instructions, prompt))
        if "memory curator" in instructions:
            return json.dumps({"memories": [{"content": "Plans to repaint the garage this spring", "category": "system"}]})
        return json.dumps(self.note)


NOTE = {"title": "Garage", "gist": "Painting the garage", "overview": "Talk about the garage.",
        "category": "personal", "sections": [{"heading": "Plan", "bullets": ["Paint it"]}],
        "action_items": [{"description": "Buy paint", "said_by": "other", "quote": "I need to buy paint"},
                         {"description": "Call the landlord", "said_by": "you",
                          "quote": "I'll call the landlord about the garage"},
                         # Written as the wearer's, but the wearer never said it.
                         {"description": "Sell the garage", "said_by": "you", "quote": "I'll sell the garage tomorrow"},
                         # The wearer's words, said by someone else.
                         {"description": "Buy brushes", "said_by": "you", "quote": "buy paint and brushes for it"}]}


def test_tags_say_whose_each_line_is():
    store = Store(":memory:")
    OwnerVoice(store).enroll([[1.0, 0.0]])
    lines = _lines(store, [("a", 0, [1.0, 0.0], "I'll call the landlord"),
                           ("b", 1, [0.0, 1.0], "I need to buy paint"),
                           ("c", 1, [0.05, 1.0], "and brushes")])
    tags, known = speaker_tags(store, lines, {})
    assert known and tags == ["You", "Nearby voice A", "Nearby voice A"]
    text = conversations.transcript_text(lines, {}, store)
    assert "You: I'll call the landlord" in text and "Nearby voice A: I need to buy paint" in text


def test_the_closest_voice_is_yours_when_another_microphone_lowers_the_match():
    store = Store(":memory:")
    OwnerVoice(store).enroll([[1.0, 0.0, 0.0]])
    # 0.42 and 0.05: neither a clear match nor clear stranger by score alone
    lines = _lines(store, [("a", 0, [0.42, 0.9, 0.0], "remind me to call the vet"),
                           ("b", 1, [0.05, 0.0, 1.0], "pass the salt")])
    tags, _ = speaker_tags(store, lines, {})
    assert tags == ["You", "Nearby voice A"]


def test_without_a_profile_no_voice_is_assumed_to_be_yours():
    store = Store(":memory:")
    lines = _lines(store, [("a", 0, [1.0, 0.0], "hello"), ("b", 1, [0.0, 1.0], "hi")])
    tags, known = speaker_tags(store, lines, {})
    assert not known and tags == ["Voice A", "Voice B"]


def test_someone_elses_task_never_becomes_yours():
    store = Store(":memory:")
    OwnerVoice(store).enroll([[1.0, 0.0]])
    lines = _lines(store, [("a", 0, [1.0, 0.0], "I'll call the landlord about the garage today " * 3),
                           ("b", 1, [0.0, 1.0], "I need to buy paint and brushes for it " * 3)])
    writer = Recorder(NOTE)
    record = conversations.process(lines, {}, [], [], "Shellz", writer, writer, store=store)
    assert [item["description"] for item in record["actionItems"]] == ["Call the landlord"]
    # The made-up one and the one only someone else said are thrown away, and noted.
    assert [d["text"] for d in record["dropped"] if d["kind"] == "action item"] == ["Sell the garage", "Buy brushes"]
    # A memory with no words from the conversation behind it is thrown away too.
    assert record["memories"] == [] and any(d["kind"] == "memory" for d in record["dropped"])
    instructions, prompt = writer.asked[0] if "discard" not in writer.asked[0][0] else writer.asked[1]
    assert "Lines starting \"You:\" are the owner's own words" in instructions
    assert "SPEAKER_RULES" not in instructions


def test_an_overheard_conversation_gives_you_no_tasks_or_facts():
    store = Store(":memory:")
    OwnerVoice(store).enroll([[1.0, 0.0]])
    lines = _lines(store, [("a", 0, [0.0, 1.0], "I'll pick up the kids and buy paint later " * 4),
                           ("b", 1, [0.1, -1.0], "Sure, and I'll book the dentist for Thursday " * 4)])
    note = {**NOTE, "action_items": [{"description": "Buy paint", "said_by": "you"}]}
    writer = Recorder(note)
    record = conversations.process(lines, {}, [], [], "Shellz", writer, writer, store=store)
    assert record["actionItems"] == []
    assert not [m for m in record["memories"] if m["category"] == "system"]
