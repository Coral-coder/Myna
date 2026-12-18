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
    ("get", "/v2/chat-sessions"), ("post", "/v2/chat-sessions"), ("delete", "/v2/chat-sessions/x"),
    ("post", "/v2/chat/generate-title"), ("delete", "/v2/messages"), ("get", "/v1/users/people"),
    ("post", "/v1/users/people"), ("get", "/v1/users/people/x"), ("delete", "/v1/users/people/x"),
    ("put", "/v1/users/time-zone"), ("get", "/v1/users/transcription-preferences"),
    ("patch", "/v1/users/transcription-preferences"), ("get", "/v1/users/private-cloud-sync"),
    ("get", "/v1/flags"), ("get", "/v1/announcements/pending"), ("get", "/v1/announcements/changelogs"),
    ("get", "/v1/candidates"), ("get", "/v1/pending-work"), ("get", "/v1/conversations/live"),
    ("get", "/v1/conversations/hidden-noise-counts"), ("get", "/v2/firmware/latest"),
    ("post", "/v2/sync-local-files"),
    ("patch", "/v1/conversations/c/recording-speakers"), ("patch", "/v1/conversations/c/segments/assign-bulk"),
    ("patch", "/v1/conversations/c/assign-speaker/0"), ("post", "/v1/conversations/c/speakers/0/reject"),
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

    cleared = client.delete("/v2/messages", headers=AUTH).json()
    # The app decodes this as a Message (Omi answers a clear with the chat's first message).
    for field in ("id", "created_at", "sender", "text", "type"):
        assert cleared[field]
    assert cleared["sender"] == "ai"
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


def test_live_conversation_serves_the_in_progress_backlog(app, client):
    now = time.time()
    # A conversation still going on: two lines heard a few seconds ago.
    put(app, "utterance", "lu1", {"text": "so about the trip", "heardAt": now - 12, "duration": 2.0,
                                  "engine": "x", "speakerName": "", "speakerId": 0, "context": "omi", "beeId": None})
    put(app, "utterance", "lu2", {"text": "we leave on Friday", "heardAt": now - 6, "duration": 2.0,
                                  "engine": "x", "speakerName": "", "speakerId": 0, "context": "omi", "beeId": None})

    read = client.get("/v1/conversations/live", headers=AUTH).json()
    assert read["v3"] is True
    convo = read["conversation"]
    assert convo is not None
    assert convo["status"] == "in_progress" and convo["tile_state"] == "live"
    assert convo["finished_at"] is None and convo["started_at"]
    texts = [seg["text"] for seg in convo["transcript_segments"]]
    # The backlog heard before opening is there, not only what comes after.
    assert "so about the trip" in texts and "we leave on Friday" in texts

    # Opening it by id rebuilds the same live conversation (so the page keeps it).
    again = client.get(f"/v1/conversations/{convo['id']}", headers=AUTH)
    assert again.status_code == 200
    assert again.json()["id"] == convo["id"] and again.json()["status"] == "in_progress"


def test_no_live_conversation_when_nothing_is_being_said(app, client):
    now = time.time()
    # The last thing heard is well past the silence gap: nothing live.
    put(app, "utterance", "old1", {"text": "that was earlier", "heardAt": now - 4000, "duration": 2.0,
                                   "engine": "x", "speakerName": "", "speakerId": 0, "context": "omi", "beeId": None})
    read = client.get("/v1/conversations/live", headers=AUTH).json()
    assert read["v3"] is True and read["conversation"] is None
    # An unknown live id is simply gone, not a crash.
    assert client.get("/v1/conversations/live-1", headers=AUTH).status_code == 404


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


# -- chat sessions -------------------------------------------------------------------

def test_chat_sessions_keep_their_own_history(app, client, monkeypatch):
    seen = []

    def fake_answer(store, generate, lookup, question, history, embed=None, shell=None, mcp=None):
        seen.append(history)
        return {"reply": f"re: {question}", "searched": [], "steps": []}

    monkeypatch.setattr("myna_server.ask.answer", fake_answer)
    assert client.get("/v2/chat-sessions?offset=0&limit=50", headers=AUTH).json() == []

    # The chat from before sessions existed shows as one session.
    client.post("/v2/messages", headers=AUTH, json={"text": "old question"})
    listed = client.get("/v2/chat-sessions", headers=AUTH).json()
    assert [(s["id"], s["message_count"], s["preview"]) for s in listed] == [("default", 2, "re: old question")]

    made = client.post("/v2/chat-sessions", headers=AUTH, content="{}").json()
    for field in ("id", "title", "created_at", "updated_at", "message_count", "starred"):
        assert field in made
    assert made["message_count"] == 0 and made["title"] == ""
    sid = made["id"]

    response = client.post(f"/v2/messages?chat_session_id={sid}", headers=AUTH, json={"text": "new question"})
    done = [f for f in response.text.split("\n\n") if f.startswith("done: ")][0]
    answered = json.loads(base64.b64decode(done[len("done: "):]))
    assert answered["chat_session_id"] == sid
    assert seen[-1] == []                       # the new session starts with no earlier talk

    in_session = client.get(f"/v2/messages?chat_session_id={sid}&offset=0&limit=100", headers=AUTH).json()
    assert [m["text"] for m in in_session] == ["re: new question", "new question"]
    legacy = client.get("/v2/messages?app_id=&dropdown_selected=false&limit=100&offset=0", headers=AUTH).json()
    assert [m["text"] for m in legacy] == ["re: old question", "old question"]

    listed = client.get("/v2/chat-sessions", headers=AUTH).json()
    assert [s["id"] for s in listed] == [sid, "default"]
    assert client.get("/v2/chat-sessions?offset=1&limit=1", headers=AUTH).json()[0]["id"] == "default"

    # Clearing one session leaves the other alone.
    cleared = client.delete(f"/v2/messages?app_id=&chat_session_id={sid}", headers=AUTH).json()
    assert cleared["sender"] == "ai" and cleared["chat_session_id"] == sid
    assert client.get(f"/v2/messages?chat_session_id={sid}", headers=AUTH).json() == []
    assert len(client.get("/v2/messages", headers=AUTH).json()) == 2

    assert client.delete(f"/v2/chat-sessions/{sid}", headers=AUTH).status_code == 204
    assert [s["id"] for s in client.get("/v2/chat-sessions", headers=AUTH).json()] == ["default"]
    assert client.get(f"/v2/messages?chat_session_id={sid}", headers=AUTH).status_code == 404
    assert client.delete(f"/v2/chat-sessions/{sid}", headers=AUTH).status_code == 404
    assert client.post("/v2/messages?chat_session_id=nope", headers=AUTH, json={"text": "hi"}).status_code == 404

    assert client.delete("/v2/chat-sessions/default", headers=AUTH).status_code == 204
    assert client.get("/v2/chat-sessions", headers=AUTH).json() == []
    assert client.get("/v2/messages", headers=AUTH).json() == []


def test_chat_title_comes_from_the_model_and_is_kept(app, client):
    sid = client.post("/v2/chat-sessions", headers=AUTH).json()["id"]
    named = client.post("/v2/chat/generate-title", headers=AUTH, json={
        "session_id": sid, "messages": [{"text": "When is the dentist?", "sender": "human"},
                                        {"text": "Monday at nine.", "sender": "ai"}]}).json()
    assert named == {"title": "ok"}               # FakeWriter answers "ok"
    assert client.get("/v2/chat-sessions", headers=AUTH).json()[0]["title"] == "ok"
    assert client.post("/v2/chat/generate-title", headers=AUTH,
                       json={"session_id": "missing", "messages": [{"text": "x", "sender": "human"}]}).status_code == 404
    assert client.post("/v2/chat/generate-title", headers=AUTH,
                       json={"session_id": sid, "messages": []}).status_code == 400


def test_chat_title_falls_back_to_the_first_question(app, client):
    class Broken:
        def generate(self, *args):
            raise RuntimeError("model is off")

    app = create_app(Config(token="secret-token", simple_mode=False), FakeTranscriber(), Broken())
    app.state.save_config = False
    client = TestClient(app)
    sid = client.post("/v2/chat-sessions", headers=AUTH).json()["id"]
    long_question = "Can you remind me what we decided about the kitchen renovation budget last week please"
    title = client.post("/v2/chat/generate-title", headers=AUTH, json={
        "session_id": sid, "messages": [{"text": long_question, "sender": "human"}]}).json()["title"]
    assert title.startswith("Can you remind me") and title.endswith("…") and len(title) <= 61


def test_clean_title():
    assert omi_api._clean_title('Title: "Dentist plans."\nmore') == "Dentist plans"
    assert omi_api._clean_title("**Weekend trip**") == "Weekend trip"


# -- conversations list --------------------------------------------------------------

def test_conversation_list_leaves_transcripts_to_the_detail(app, client):
    cid = a_conversation(app)
    listed = client.get("/v1/conversations?statuses=&include_discarded=false&limit=10&offset=0", headers=AUTH).json()
    assert listed[0]["id"] == cid and listed[0]["transcript_segments"] == []
    assert listed[0]["structured"]["title"] == "Dentist plans"
    assert client.get(f"/v1/conversations/{cid}", headers=AUTH).json()["transcript_segments"]


def test_live_and_noise_counts_are_not_taken_for_conversation_ids(app, client):
    a_conversation(app)
    assert client.get("/v1/conversations/live", headers=AUTH).json() == {"v3": True, "conversation": None}
    counts = client.get("/v1/conversations/hidden-noise-counts?start_date=2026-12-01T00:00:00Z"
                        "&end_date=2026-12-07T00:00:00Z&tz=America/New_York", headers=AUTH)
    assert counts.status_code == 200 and counts.json() == {"days": []}


# -- people ----------------------------------------------------------------------------

def test_people_list_create_rename_pin_delete(app, client):
    put(app, "person", "voice-1", {"name": "Alex", "createdAt": 1_700_000_000.0, "sampleCount": 4,
                                   "isNamed": True, "voice": "AAAA"})
    put(app, "person", "voice-2", {"name": "Speaker 2", "createdAt": 1_700_000_000.0, "sampleCount": 1,
                                   "isNamed": False, "voice": "AAAA"})
    listed = client.get("/v1/users/people?include_speech_samples=true&include_stats=true", headers=AUTH).json()
    assert [(p["id"], p["name"]) for p in listed] == [("voice-1", "Alex")]
    for field in ("id", "name", "created_at", "pinned", "speech_samples"):
        assert field in listed[0]

    made = client.post("/v1/users/people", headers=AUTH, json={"name": "  Jordan  "}).json()
    assert made["name"] == "Jordan"
    stored = app.state.store.get("person", made["id"])
    assert stored["isNamed"] is True and stored["voice"] == "" and stored["sampleCount"] == 0
    assert client.post("/v1/users/people", headers=AUTH, json={"name": " "}).status_code == 400

    assert client.patch(f"/v1/users/people/{made['id']}/name?value=Jordan%20Lee", headers=AUTH).status_code == 200
    assert client.patch(f"/v1/users/people/{made['id']}/pinned?value=true", headers=AUTH).status_code == 200
    one = client.get(f"/v1/users/people/{made['id']}?include_speech_samples=false", headers=AUTH).json()
    assert one["name"] == "Jordan Lee" and one["pinned"] is True and one["pinned_at"]
    assert client.get(f"/v1/users/people/{made['id']}/voice-matches", headers=AUTH).json() == {"matches": []}

    assert client.delete(f"/v1/users/people/{made['id']}", headers=AUTH).status_code == 204
    assert app.state.store.get("person", made["id"]) is None
    assert client.get(f"/v1/users/people/{made['id']}", headers=AUTH).status_code == 404
    assert client.get("/v1/users/people/voice-2", headers=AUTH).status_code == 404   # an unnamed voice


# -- settings ----------------------------------------------------------------------------

def test_time_zone_and_transcription_preferences(app, client):
    assert client.put("/v1/users/time-zone", headers=AUTH, json={"time_zone": "America/New_York"}).json() == {
        "status": "ok"}
    assert app.state.store.get_meta(omi_api.TIME_ZONE_KEY) == "America/New_York"
    assert client.put("/v1/users/time-zone", headers=AUTH, json={}).status_code == 400

    prefs = client.get("/v1/users/transcription-preferences", headers=AUTH).json()
    assert prefs["single_language_mode"] is True and prefs["vocabulary"] == [] and prefs["language"] == "en"
    ok = client.patch("/v1/users/transcription-preferences", headers=AUTH,
                      json={"single_language_mode": None, "vocabulary": ["Shellz", " Titusville ", "shellz", ""]})
    assert ok.json() == {"status": "ok"}
    assert client.get("/v1/users/transcription-preferences", headers=AUTH).json()["vocabulary"] == [
        "Shellz", "Titusville"]
    # The recognizers are told to listen for those words first.
    from myna_server import blend
    assert blend.vocabulary(app.state.store)[:2] == ["Shellz", "Titusville"]
    # The server can't switch to listening for several languages, so it says so.
    refused = client.patch("/v1/users/transcription-preferences", headers=AUTH,
                           json={"single_language_mode": False, "vocabulary": None})
    assert refused.status_code == 400

    assert client.get("/v1/users/private-cloud-sync", headers=AUTH).json() == {"private_cloud_sync_enabled": False}


# -- startup reads with nothing behind them ------------------------------------------------

def test_startup_reads_answer_none_instead_of_404(client):
    assert client.get("/v1/flags?surface=mobile", headers=AUTH).json() == {"flags": [], "version": None}
    assert client.get("/v1/announcements/pending?app_version=1.0&platform=ios&trigger=app_launch",
                      headers=AUTH).json() == []
    assert client.get("/v1/announcements/changelogs?limit=5", headers=AUTH).json() == []
    assert client.get("/v1/candidates?surface=suggested", headers=AUTH).json() == {"candidates": [], "has_more": False}
    work = client.get("/v1/pending-work", headers=AUTH).json()
    assert work["enabled"] is False and work["items"] == [] and work["attention_unseen_count"] == 0
    # Firmware: not "up to date" (this server doesn't know), so not the 404 the app reads that way.
    for path in ("/v2/firmware/latest?device_model=Omi%20CV%201&firmware_revision=1",
                 "/v2/firmware/stable?device_model=Omi%20CV%201"):
        response = client.get(path, headers=AUTH)
        assert response.status_code == 501 and "firmware" in response.json()["detail"]


def test_offline_recordings_are_refused_so_the_phone_keeps_them(client):
    response = client.post("/v2/sync-local-files?conversation_id=c1", headers=AUTH,
                           files={"files": ("audio_omi_opus_16000_1_fs160_1700000000.bin", b"\x00" * 64)})
    assert response.status_code == 400
    body = response.json()
    assert body["code"] == "server_refused" and "phone" in body["detail"]


def quiet_talk(scale=0.02, rate=16000):
    """A pause, then a voice that rises and falls, then a pause."""
    t = np.arange(rate * 2, dtype=np.float32)
    envelope = 0.5 + 0.5 * np.sin(2 * np.pi * 3 * t / rate) ** 2
    voice = 0.1 * envelope * np.sin(2 * np.pi * 220 * t / rate)
    pause = np.zeros(rate // 2, dtype=np.float32)
    return (np.concatenate([pause, voice, pause]) * scale).astype(np.float32)


def test_live_gain_raises_quiet_speech_and_leaves_silence_alone():
    from myna_server.audio import LiveGain

    booster = LiveGain()
    quiet = quiet_talk()  # a bracelet's voice, well under the Omi's level
    out = np.concatenate([booster.apply(chunk) for chunk in np.array_split(quiet, 48)])
    assert booster.gain > 4
    voice = slice(quiet.size // 2, quiet.size - 8000)
    assert float(np.sqrt(np.mean(out[voice] ** 2))) > float(np.sqrt(np.mean(quiet[voice] ** 2))) * 4
    assert np.abs(out).max() <= 1.0

    still = LiveGain()
    hush = np.full(16000, 0.0004, dtype=np.float32)  # steady background, no speech
    still.apply(hush)
    assert still.gain == 1.0


def test_live_gain_backs_off_at_once_when_it_gets_loud():
    from myna_server.audio import LiveGain

    booster = LiveGain()
    for chunk in np.array_split(quiet_talk(), 48):
        booster.apply(chunk)
    raised = booster.gain
    loud = quiet_talk(scale=9)[8000:24000]
    booster.apply(loud)
    assert booster.gain < raised and booster.gain <= 1.0 + 1e-6


def test_live_gain_extra_boost_and_off():
    from myna_server.audio import LiveGain

    tone = np.full(1600, 0.01, dtype=np.float32)
    assert np.allclose(LiveGain(auto=False, extra_db=12).apply(tone), tone * 10 ** (12 / 20), atol=1e-6)
    assert LiveGain(auto=False).apply(tone) is tone
    assert np.allclose(LiveGain(auto=False, extra_db=99).extra, 10 ** (24 / 20))


def test_listen_boosts_a_quiet_stream_when_asked(app, client):
    audio = np.concatenate([quiet_talk(scale=0.01), np.zeros(16000, dtype=np.float32)])
    pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()
    with client.websocket_connect("/v4/listen?sample_rate=16000&codec=pcm16&auto_gain=enabled&gain=6",
                                  headers=AUTH) as ws:
        ws.send_bytes(pcm)
        segments = json.loads(ws.receive_text())
        assert segments and segments[0]["text"].startswith("heard ")


def test_live_speakers_tell_two_voices_apart():
    from myna_server.omi_api import LiveSpeakers

    rng = np.random.default_rng(1)
    first, second = rng.normal(size=256), rng.normal(size=256)
    near = lambda v: list(v + rng.normal(scale=0.3, size=256))
    speakers = LiveSpeakers()
    order = [speakers.who(near(first)), speakers.who(near(second)), speakers.who(near(first)),
             speakers.who([]), speakers.who(near(second))]
    assert order == [0, 1, 0, 0, 1]
    assert speakers.count == 2


def two_voices():
    """Two sentences with a pause after each, as a live stream."""
    rate = 16000
    t = np.arange(rate * 2, dtype=np.float32)
    low = 0.1 * np.sin(2 * np.pi * 150 * t / rate)
    high = 0.1 * np.sin(2 * np.pi * 400 * t / rate)
    gap = np.zeros(rate, dtype=np.float32)
    return np.concatenate([low, gap, high, gap]).astype(np.float32)


def test_listen_labels_each_voice(app, client):
    def print_of(samples):
        # A stand-in voice model: the pitch of the clip decides the voice.
        spectrum = np.abs(np.fft.rfft(samples[:16000]))
        return [1.0, 0.0] if int(np.argmax(spectrum)) < 250 else [0.0, 1.0]

    app.state.voice_print = print_of
    pcm = (np.clip(two_voices(), -1, 1) * 32767).astype("<i2").tobytes()
    with client.websocket_connect("/v4/listen?sample_rate=16000&codec=pcm16", headers=AUTH) as ws:
        ws.send_bytes(pcm)
        first = json.loads(ws.receive_text())[0]
        second = json.loads(ws.receive_text())[0]
    assert (first["speaker"], first["speaker_id"]) == ("SPEAKER_00", 0)
    assert (second["speaker"], second["speaker_id"]) == ("SPEAKER_01", 1)
    saved = {line["id"]: line for line in app.state.store.browse("utterance", limit=10)}
    assert saved[second["id"]]["speakerId"] == 1 and saved[second["id"]]["speakerName"] == "Speaker 2"


def test_listen_skips_a_stretch_with_no_speech(app, client):
    app.state.speech_seconds = lambda samples: 0.0   # the detector finds no speech at all
    pcm = (np.clip(speech_and_silence(), -1, 1) * 32767).astype("<i2").tobytes()
    with client.websocket_connect("/v4/listen?sample_rate=16000&codec=pcm16", headers=AUTH) as ws:
        ws.send_bytes(pcm)
        ws.send_text(json.dumps({"type": "CloseStream"}))
    assert not app.state.store.browse("utterance", limit=10)


def test_conversation_segments_keep_their_speakers(app):
    put(app, "utterance", "u-a", {"text": "Hi there", "heardAt": 1_700_000_005.0, "duration": 1.0,
                                  "engine": "x", "speakerName": "", "speakerId": 0, "context": "omi", "beeId": None})
    put(app, "utterance", "u-b", {"text": "Hello", "heardAt": 1_700_000_007.0, "duration": 1.0,
                                  "engine": "x", "speakerName": "Speaker 2", "speakerId": 1, "context": "omi",
                                  "beeId": None})
    record = {"startedAt": 1_700_000_000.0, "endedAt": 1_700_000_060.0}
    segments = omi_api.segments_for(app.state.store, record)
    assert [(s["speaker"], s["speaker_id"]) for s in segments] == [("SPEAKER_00", 0), ("SPEAKER_01", 1)]


# -- speaker labels ------------------------------------------------------------------

def _live_lines(app, now, *rows):
    for line_id, who, ago, stream in rows:
        put(app, "utterance", line_id, {"text": f"line {line_id}", "heardAt": now - ago, "duration": 1.0,
                                        "engine": "x", "speakerName": "", "speakerId": who, "context": "omi",
                                        "beeId": None, "stream": stream})


def _person(client, name="Alice"):
    return client.post("/v1/users/people", headers=AUTH, json={"name": name}).json()["id"]


def test_label_a_live_line_by_its_id_and_see_it_in_the_transcript(app, client):
    now = time.time()
    _live_lines(app, now, ("a1", 0, 20, "s1"), ("a2", 1, 15, "s1"), ("a3", 0, 10, "s1"))
    live = client.get("/v1/conversations/live", headers=AUTH).json()["conversation"]
    alice = _person(client)
    reply = client.patch(f"/v1/conversations/{live['id']}/recording-speakers", headers=AUTH, json={
        "selections": [{"conversation_id": live["id"], "segment_ids": ["a2"]}],
        "whole_recording": False, "is_user": False, "person_id": alice})
    assert reply.status_code == 200
    body = reply.json()
    assert body["enabled"] is True and body["applied_count"] == 1 and body["coverage"] == "complete"
    assert body["conversations"] == [{"conversation_id": live["id"], "error": None, "applied_count": 1}]
    segments = {s["id"]: s for s in client.get(f"/v1/conversations/{live['id']}", headers=AUTH)
                .json()["transcript_segments"]}
    assert segments["a2"]["person_id"] == alice and segments["a2"]["speaker_label_source"] == "manual"
    assert segments["a1"]["person_id"] is None and segments["a1"]["is_user"] is False


def test_label_a_whole_voice_stays_on_its_own_stream(app, client):
    now = time.time()
    # Speaker 0 on two streams: only the stream of the tapped line is labelled.
    _live_lines(app, now, ("b1", 0, 30, "s1"), ("b2", 0, 25, "s2"), ("b3", 1, 20, "s1"), ("b4", 0, 15, "s1"))
    live = client.get("/v1/conversations/live", headers=AUTH).json()["conversation"]
    reply = client.patch(f"/v1/conversations/{live['id']}/recording-speakers", headers=AUTH, json={
        "selections": [{"conversation_id": live["id"], "segment_ids": ["b1"], "speaker_id": 0}],
        "whole_recording": True, "is_user": True, "person_id": None}).json()
    assert reply["applied_count"] == 2
    store = app.state.store
    assert store.get("utterance", "b1")["isUser"] and store.get("utterance", "b4")["isUser"]
    assert not store.get("utterance", "b2").get("isUser") and not store.get("utterance", "b3").get("isUser")


def test_label_works_with_an_old_or_unknown_conversation_id(app, client):
    # The phone can hold a stale id for the conversation being recorded; the
    # lines are labelled by their own ids all the same.
    now = time.time()
    _live_lines(app, now, ("c1", 0, 10, "s1"))
    alice = _person(client)
    reply = client.patch("/v1/conversations/some-old-id/recording-speakers", headers=AUTH, json={
        "selections": [{"conversation_id": "some-old-id", "segment_ids": ["c1"], "speaker_id": 0}],
        "whole_recording": True, "is_user": False, "person_id": alice})
    assert reply.status_code == 200 and reply.json()["applied_count"] == 1
    assert app.state.store.get("utterance", "c1")["personId"] == alice


def test_label_reports_missing_lines_and_unknown_people(app, client):
    reply = client.patch("/v1/conversations/x/recording-speakers", headers=AUTH, json={
        "selections": [{"conversation_id": "x", "segment_ids": ["nope"]}], "is_user": True}).json()
    assert reply["applied_count"] == 0 and reply["conversations"][0]["error"] == "lines_not_found"
    put(app, "utterance", "d1", {"text": "hi", "heardAt": time.time(), "duration": 1.0, "speakerId": 0})
    bad = client.patch("/v1/conversations/x/recording-speakers", headers=AUTH, json={
        "selections": [{"conversation_id": "x", "segment_ids": ["d1"]}], "person_id": "NOT-A-PERSON"})
    assert bad.status_code == 422


def test_legacy_assign_routes_and_reject(app, client):
    now = time.time()
    _live_lines(app, now, ("e1", 0, 20, "s1"), ("e2", 0, 15, "s1"), ("e3", 1, 10, "s1"))
    live = client.get("/v1/conversations/live", headers=AUTH).json()["conversation"]
    alice = _person(client)
    bulk = client.patch(f"/v1/conversations/{live['id']}/segments/assign-bulk", headers=AUTH,
                        json={"segment_ids": ["e3"], "assign_type": "person_id", "value": alice})
    assert bulk.status_code == 200 and bulk.json()["id"] == live["id"]
    assert app.state.store.get("utterance", "e3")["personId"] == alice
    speaker = client.patch(f"/v1/conversations/{live['id']}/assign-speaker/0?assign_type=is_user&value=true",
                           headers=AUTH, json={"segment_ids": ["e1"]})
    assert speaker.status_code == 200
    assert app.state.store.get("utterance", "e2")["isUser"] is True
    rejected = client.post(f"/v1/conversations/{live['id']}/speakers/1/reject", headers=AUTH,
                           json={"kind": "not_person", "person_id": alice, "segment_ids": ["e3"]})
    assert rejected.status_code == 200
    assert app.state.store.get("utterance", "e3")["personId"] is None
    gone = client.patch(f"/v1/conversations/{live['id']}/segments/assign-bulk", headers=AUTH,
                        json={"segment_ids": ["e1"], "assign_type": "not_a_person"})
    assert gone.status_code == 200 and app.state.store.get("utterance", "e1")["isUser"] is False


def test_live_stream_carries_a_named_voice_to_new_lines(app, client):
    pcm = (np.clip(speech_and_silence(), -1, 1) * 32767).astype("<i2").tobytes()
    alice = _person(client)
    with client.websocket_connect("/v4/listen?sample_rate=16000&codec=pcm16", headers=AUTH) as ws:
        ws.send_bytes(pcm)
        first = json.loads(ws.receive_text())[0]
        assert first["person_id"] is None and first["is_user"] is False
        ws.send_text(json.dumps({"type": "speaker_assigned", "speaker_id": first["speaker_id"],
                                 "person_id": alice, "segment_ids": [first["id"]]}))
        ws.send_bytes(pcm)
        second = json.loads(ws.receive_text())[0]
        ws.send_text(json.dumps({"type": "CloseStream"}))
    assert second["person_id"] == alice and second["speaker_label_source"] == "carried"
    saved = app.state.store.get("utterance", second["id"])
    assert saved["personId"] == alice and saved["stream"].startswith("omi-")
