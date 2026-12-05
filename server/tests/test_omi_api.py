"""The Omi app's API, answered by this server from its own store."""

import base64
import json
import time

import numpy as np
import pytest
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from myna_server import omi_api
from myna_server.app import create_app
from myna_server.config import Config

AUTH = {"Authorization": "Bearer secret-token"}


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


def put(app, kind, record_id, data, updated=None):
    app.state.store.sync(0, [{"kind": kind, "id": record_id, "updated_at": updated or time.time() - 100,
                              "deleted": False, "data": data}])


def a_conversation(app, record_id="c-1700000000000", started=1_700_000_000.0):
    put(app, "utterance", "u1", {"text": "Let's book the dentist", "heardAt": started + 5, "duration": 2.0,
                                 "engine": "x", "speakerName": "", "context": "", "beeId": None})
    put(app, "conversation", record_id, {
        "startedAt": started, "endedAt": started + 60, "words": 4, "transcript": "Let's book the dentist",
        "title": "Dentist plans", "gist": "Booking the dentist", "overview": "We talked about the dentist.",
        "emoji": "🦷", "category": "health",
        "sections": [{"heading": "Plan", "bullets": ["Call on Monday"]}],
        "actionItems": [{"description": "Call the dentist", "owner": "me", "due_at": None, "context": ""}],
        "events": [{"title": "Dentist", "start": "2023-11-20T09:00", "duration_minutes": 45}],
        "memories": [{"content": "Prefers morning appointments", "category": "system"}],
        "discarded": False, "failed": False, "songs": [],
    })
    return record_id


def speech_and_silence(rate=16000):
    t = np.arange(rate, dtype=np.float32)
    speech = 0.1 * np.sin(2 * np.pi * 220 * t / rate)
    return np.concatenate([speech, np.zeros(int(rate * 0.9), dtype=np.float32)])


# -- every route needs the pairing token ------------------------------------------

@pytest.mark.parametrize("method,path", [
    ("get", "/v1/conversations"), ("get", "/v3/memories"), ("get", "/v1/action-items"),
    ("get", "/v2/messages"), ("get", "/v1/users/onboarding"), ("get", "/v1/users/me/subscription"),
])
def test_routes_need_pairing(client, method, path):
    assert getattr(client, method)(path).status_code == 401
    assert getattr(client, method)(path, headers={"Authorization": "Bearer wrong"}).status_code == 401


def test_unknown_omi_route_is_a_plain_404(client):
    assert client.get("/v1/apps", headers=AUTH).status_code == 404


# -- user basics ---------------------------------------------------------------------

def test_user_basics_let_the_app_start(client):
    assert client.get("/v1/users/onboarding", headers=AUTH).json()["completed"] is True
    assert client.patch("/v1/users/onboarding", headers=AUTH, json={}).json() == {"status": "ok"}
    assert "language" in client.get("/v1/users/language", headers=AUTH).json()
    updated = client.patch("/v1/users/language", headers=AUTH, json={"language": "en"}).json()
    assert updated["status"] == "ok" and "single_language_mode" in updated
    plan = client.get("/v1/users/me/subscription", headers=AUTH).json()
    assert plan["subscription"]["status"] == "active" and plan["show_subscription_ui"] is False
    for field in ("insights_gained_limit", "insights_gained_used", "transcription_seconds_limit",
                  "transcription_seconds_used", "words_transcribed_limit", "words_transcribed_used"):
        assert isinstance(plan[field], int)


# -- conversations -------------------------------------------------------------------

def test_conversations_list_get_and_shape(app, client):
    cid = a_conversation(app)
    listed = client.get("/v1/conversations?limit=10&offset=0&include_discarded=false", headers=AUTH).json()
    assert [c["id"] for c in listed] == [cid]
    one = client.get(f"/v1/conversations/{cid}", headers=AUTH).json()
    for field in ("id", "created_at", "started_at", "finished_at", "structured"):
        assert field in one
    s = one["structured"]
    assert s["title"] == "Dentist plans" and s["emoji"] == "🦷" and s["category"] == "health"
    assert s["action_items"][0] == {"description": "Call the dentist", "completed": False,
                                    "due_at": None, "context": None}
    assert s["events"][0]["title"] == "Dentist" and s["events"][0]["start"].startswith("2023-11-20T09:00")
    assert s["sections"][0] == {"heading": "Plan", "body_markdown": "- Call on Monday"}
    seg = one["transcript_segments"][0]
    assert seg["text"] == "Let's book the dentist" and seg["start"] == 5.0 and seg["end"] == 7.0
    assert one["started_at"].startswith("2023-11-14T22:13:20")


def test_conversations_skip_discarded_and_filter_by_date(app, client):
    a_conversation(app, "c-old", started=1_600_000_000.0)
    a_conversation(app, "c-new", started=1_700_000_000.0)
    put(app, "conversation", "c-gone", {"startedAt": 1_700_000_500.0, "endedAt": 1_700_000_600.0,
                                        "title": "x", "discarded": True})
    ids = [c["id"] for c in client.get("/v1/conversations", headers=AUTH).json()]
    assert ids == ["c-new", "c-old"]
    ids = [c["id"] for c in client.get("/v1/conversations?include_discarded=true", headers=AUTH).json()]
    assert ids == ["c-gone", "c-new", "c-old"]
    ids = [c["id"] for c in client.get("/v1/conversations?start_date=2023-01-01T00:00:00Z", headers=AUTH).json()]
    assert ids == ["c-new"]
    assert len(client.get("/v1/conversations?limit=1&offset=1", headers=AUTH).json()) == 1


def test_conversation_search_title_and_delete(app, client):
    cid = a_conversation(app)
    found = client.post("/v1/conversations/search", headers=AUTH,
                        json={"query": "dentist", "page": 1, "per_page": 10, "include_discarded": False}).json()
    assert [c["id"] for c in found["items"]] == [cid] and found["total_pages"] == 1
    none = client.post("/v1/conversations/search", headers=AUTH, json={"query": "volcano"}).json()
    assert none["items"] == []
    assert client.patch(f"/v1/conversations/{cid}/title?title=New%20name", headers=AUTH).status_code == 200
    assert client.get(f"/v1/conversations/{cid}", headers=AUTH).json()["structured"]["title"] == "New name"
    assert client.delete(f"/v1/conversations/{cid}?cascade=true", headers=AUTH).json() == {"status": "ok"}
    assert client.get(f"/v1/conversations/{cid}", headers=AUTH).status_code == 404
    assert client.delete(f"/v1/conversations/{cid}", headers=AUTH).status_code == 404
    # The phone's sync sees the delete too.
    assert app.state.store.get("conversation", cid) is None


# -- memories -----------------------------------------------------------------------

def test_memories_list_create_edit_delete(app, client):
    cid = a_conversation(app)
    put(app, "memory", "M1", {"createdAt": 1_700_000_100.0, "category": "system", "content": "Has a cat",
                             "sourceNoteID": "", "pinned": False, "archived": False, "manuallyAdded": False})
    put(app, "memory", "M2", {"createdAt": 1_700_000_200.0, "category": "system", "content": "Old",
                             "sourceNoteID": "", "pinned": False, "archived": True, "manuallyAdded": False})
    listed = client.get("/v3/memories?limit=100", headers=AUTH).json()
    contents = {m["content"] for m in listed}
    assert contents == {"Has a cat", "Prefers morning appointments"}
    for memory in listed:
        for field in ("id", "uid", "content", "created_at", "updated_at", "layer", "category"):
            assert field in memory

    made = client.post("/v3/memories", headers=AUTH,
                       json={"content": "Likes jazz", "visibility": "private", "category": "manual"}).json()
    assert made["content"] == "Likes jazz" and made["manually_added"] is True
    assert app.state.store.get("memory", made["id"])["content"] == "Likes jazz"
    assert client.post("/v3/memories", headers=AUTH, json={"content": "  "}).status_code == 400

    edited = client.patch(f"/v3/memories/{made['id']}", headers=AUTH, json={"value": "Loves jazz"}).json()
    assert edited["status"] == "ok" and edited["memory"]["content"] == "Loves jazz"

    # A memory written into a conversation can be edited too: it becomes its own record.
    derived = next(m for m in listed if m["content"] == "Prefers morning appointments")
    assert derived["conversation_id"] == cid
    changed = client.patch(f"/v3/memories/{derived['id']}", headers=AUTH, json={"value": "Prefers 9am"}).json()
    assert changed["memory"]["content"] == "Prefers 9am"
    contents = [m["content"] for m in client.get("/v3/memories", headers=AUTH).json()]
    assert "Prefers 9am" in contents and "Prefers morning appointments" not in contents

    assert client.delete(f"/v3/memories/{made['id']}", headers=AUTH).json() == {"status": "ok"}
    assert client.delete("/v3/memories/M1", headers=AUTH).status_code == 200
    contents = [m["content"] for m in client.get("/v3/memories", headers=AUTH).json()]
    assert contents == ["Prefers 9am"]
    assert client.delete("/v3/memories/nope", headers=AUTH).status_code == 404


# -- action items -----------------------------------------------------------------

def test_action_items_list_create_update_delete(app, client):
    put(app, "item", "I1", {"kind": "todo", "text": "Buy milk", "detail": "", "dueDate": None, "isDone": False,
                           "createdAt": 1_700_000_000.0, "completedAt": None, "source": "", "noteID": "c-1"})
    listed = client.get("/v1/action-items", headers=AUTH).json()
    assert listed["has_more"] is False
    assert listed["action_items"][0]["description"] == "Buy milk"
    assert listed["action_items"][0]["completed"] is False
    assert listed["action_items"][0]["conversation_id"] == "c-1"

    made = client.post("/v1/action-items", headers=AUTH,
                       json={"description": "Call mum", "completed": False, "due_at": "2026-12-24T10:00:00Z"}).json()
    assert made["description"] == "Call mum" and made["due_at"].startswith("2026-12-24T10:00:00")
    stored = app.state.store.get("item", made["id"])
    assert stored["text"] == "Call mum" and stored["isDone"] is False

    done = client.patch(f"/v1/action-items/{made['id']}", headers=AUTH, json={"completed": True}).json()
    assert done["completed"] is True and done["completed_at"]
    assert client.get(f"/v1/action-items/{made['id']}", headers=AUTH).json()["completed"] is True
    open_only = client.get("/v1/action-items?completed=false", headers=AUTH).json()["action_items"]
    assert [i["description"] for i in open_only] == ["Buy milk"]
    by_conversation = client.get("/v1/action-items?conversation_id=c-1", headers=AUTH).json()["action_items"]
    assert [i["id"] for i in by_conversation] == ["I1"]

    assert client.delete(f"/v1/action-items/{made['id']}", headers=AUTH).json() == {"status": "ok"}
    assert client.get(f"/v1/action-items/{made['id']}", headers=AUTH).status_code == 404
    gone = client.post("/v1/action-items/batch-delete", headers=AUTH, json={"ids": ["I1", "missing"]}).json()
    assert gone == {"status": "ok", "deleted_count": 1, "deleted_ids": ["I1"]}
    assert client.get("/v1/action-items", headers=AUTH).json()["action_items"] == []


# -- chat ------------------------------------------------------------------------------

def test_chat_send_streams_the_answer_and_keeps_history(client, monkeypatch):
    seen = {}

    def fake_answer(store, generate, lookup, question, history, embed=None, shell=None, mcp=None):
        seen["question"], seen["history"] = question, history
        return {"reply": "Line one\nLine two", "searched": [], "steps": []}

    monkeypatch.setattr("myna_server.ask.answer", fake_answer)
    response = client.post("/v2/messages", headers=AUTH, json={"text": "What's on today?", "file_ids": []})
    assert response.status_code == 200
    frames = [f for f in response.text.split("\n\n") if f and not f.startswith(":")]
    assert frames[0] == "data: Line one__CRLF__Line two"
    done = json.loads(base64.b64decode(frames[-1][len("done: "):]))
    assert done["sender"] == "ai" and done["text"] == "Line one\nLine two" and done["type"] == "text"
    assert done["id"] and done["created_at"]
    assert seen["question"] == "What's on today?"

    history = client.get("/v2/messages?limit=10", headers=AUTH).json()
    assert [(m["sender"], m["text"]) for m in history] == [("ai", "Line one\nLine two"), ("human", "What's on today?")]

    client.post("/v2/messages", headers=AUTH, json={"text": "And tomorrow?"})
    assert seen["history"][-1] == {"role": "myna", "text": "Line one\nLine two"}

    assert client.delete("/v2/messages", headers=AUTH).json() == {"status": "ok"}
    assert client.get("/v2/messages", headers=AUTH).json() == []


def test_chat_reports_a_failed_answer(client, monkeypatch):
    def broken(*args, **kwargs):
        raise RuntimeError("model is off")

    monkeypatch.setattr("myna_server.ask.answer", broken)
    text = client.post("/v2/messages", headers=AUTH, json={"text": "hello"}).text
    assert "error: " in text and "model is off" in text
    assert client.get("/v2/messages", headers=AUTH).json() == []


# -- live listening ----------------------------------------------------------------

def test_listen_streams_segments_and_saves_lines(app, client):
    pcm = (np.clip(speech_and_silence(), -1, 1) * 32767).astype("<i2").tobytes()
    with client.websocket_connect("/v4/listen?language=en&sample_rate=16000&codec=pcm16&uid=x", headers=AUTH) as ws:
        ws.send_bytes(pcm)
        segments = json.loads(ws.receive_text())
        assert isinstance(segments, list) and segments
        seg = segments[0]
        assert seg["text"].startswith("heard ") and seg["speaker"] == "SPEAKER_00"
        assert seg["is_user"] is False and seg["end"] > seg["start"] >= 0 and seg["id"]
        ws.send_text(json.dumps({"type": "CloseStream"}))
    lines = app.state.store.browse("utterance", limit=10)
    assert any(line["id"] == seg["id"] and line["context"] == "omi" and line["engine"] == "fake-stt"
               for line in lines)


def test_listen_resamples_8khz_pcm(app, client):
    pcm = (np.clip(speech_and_silence(8000), -1, 1) * 32767).astype("<i2").tobytes()
    with client.websocket_connect("/v4/listen?sample_rate=8000&codec=pcm8", headers=AUTH) as ws:
        ws.send_bytes(pcm)
        segments = json.loads(ws.receive_text())
        assert segments and segments[0]["text"].startswith("heard ")


def test_listen_needs_the_token(client):
    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect("/v4/listen?codec=pcm16", headers={"Authorization": "Bearer wrong"}):
            pass
    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect("/v4/listen?codec=pcm16"):
            pass


def test_listen_refuses_an_unknown_codec(client):
    with client.websocket_connect("/v4/listen?codec=lc3_fs1030", headers=AUTH) as ws:
        status = ws.receive_json()
        assert status["type"] == "service_status" and "lc3" in status["status_text"]


def test_listen_announces_a_new_conversation(app, client, monkeypatch):
    """When the server writes up a conversation while the app is listening,
    the app is told with a memory_created event."""
    real_sleep = omi_api.asyncio.sleep

    async def quick(seconds):
        await real_sleep(0.05)

    monkeypatch.setattr(omi_api.asyncio, "sleep", quick)
    with client.websocket_connect("/v4/listen?codec=pcm16", headers=AUTH) as ws:
        put(app, "conversation", "c-live", {"startedAt": time.time(), "endedAt": time.time() + 1,
                                            "title": "Live one", "emoji": "🎤"})
        while True:
            frame = ws.receive_text()
            if frame != "ping":
                break
        event = json.loads(frame)
        assert event["type"] == "memory_created" and event["memory"]["id"] == "c-live"
        assert event["memory"]["structured"]["title"] == "Live one"


def test_listen_decodes_aac():
    av = pytest.importorskip("av")
    app = create_app(Config(token="secret-token", simple_mode=False), FakeTranscriber(), FakeWriter())
    app.state.save_config = False
    client = TestClient(app)

    import io

    buffer = io.BytesIO()
    container = av.open(buffer, mode="w", format="adts")
    stream = container.add_stream("aac", rate=16000)
    stream.layout = "mono"
    samples = (np.clip(speech_and_silence(), -1, 1) * 32767).astype(np.int16)
    for start in range(0, len(samples), 1024):
        frame = av.AudioFrame.from_ndarray(samples[start:start + 1024].reshape(1, -1), format="s16", layout="mono")
        frame.sample_rate = 16000
        for packet in stream.encode(frame):
            container.mux(packet)
    for packet in stream.encode(None):
        container.mux(packet)
    container.close()

    with client.websocket_connect("/v4/listen?codec=aac&sample_rate=16000", headers=AUTH) as ws:
        data = buffer.getvalue()
        for start in range(0, len(data), 400):
            ws.send_bytes(data[start:start + 400])
        segments = json.loads(ws.receive_text())
        assert segments and segments[0]["text"].startswith("heard ")


def test_listen_decodes_opus():
    av = pytest.importorskip("av")
    try:
        encoder = av.CodecContext.create("libopus", "w")
    except Exception:
        pytest.skip("no opus encoder here")
    encoder.sample_rate = 16000
    encoder.layout = "mono"
    encoder.format = "s16"
    encoder.open()
    samples = (np.clip(speech_and_silence(), -1, 1) * 32767).astype(np.int16)
    packets = []
    for start in range(0, len(samples) - 320, 320):  # 20 ms frames, as the Omi device sends
        frame = av.AudioFrame.from_ndarray(samples[start:start + 320].reshape(1, -1), format="s16", layout="mono")
        frame.sample_rate = 16000
        packets += [bytes(p) for p in encoder.encode(frame)]

    app = create_app(Config(token="secret-token", simple_mode=False), FakeTranscriber(), FakeWriter())
    app.state.save_config = False
    with TestClient(app).websocket_connect("/v4/listen?codec=opus&sample_rate=16000", headers=AUTH) as ws:
        for packet in packets:
            ws.send_bytes(packet)
        segments = json.loads(ws.receive_text())
        assert segments and segments[0]["text"].startswith("heard ")
