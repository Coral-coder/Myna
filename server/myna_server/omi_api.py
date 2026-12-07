"""The Omi app's own API, answered by this server.

The Omi app (built as Myna) talks to this server the way it would talk to
Omi's cloud: the live listening socket, conversations, memories, tasks and
chat. Everything is read from and written to this server's own database
(store.py), so what the old Myna app synced and what the Omi app shows are the
same records. No Firebase, no cloud database: the pairing token is the sign-in.

Shapes follow the Omi app's generated wire models (app/lib/backend/schema/gen).
Only the parts the app needs to work are here; anything else it asks for gets
a 404, which the app treats as "not available".
"""

from __future__ import annotations

import asyncio
import base64
import hmac
import json
import threading
import time
import uuid
from datetime import datetime, timezone
from typing import Any, Callable

import numpy as np
from fastapi import Body, Depends, FastAPI, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import StreamingResponse

from . import omi_stt
from .store import Store

UID = "myna"                 # one person per server; the app needs some uid
CHAT_KEY = "omi_chat"        # chat history lives in the meta table, not in synced records
CHAT_KEEP = 400              # messages kept
NO_LIMIT = 10**12            # "unlimited" for the plan numbers the app shows


# -- small helpers ---------------------------------------------------------------

def iso(seconds: Any) -> str | None:
    """Epoch seconds as the ISO time the app parses (UTC)."""
    if not isinstance(seconds, (int, float)) or seconds <= 0:
        return None
    return datetime.fromtimestamp(float(seconds), tz=timezone.utc).isoformat()


def epoch(value: Any) -> float | None:
    """An ISO time or epoch number from the app, as epoch seconds."""
    if value is None or value == "":
        return None
    if isinstance(value, (int, float)):
        return float(value)
    try:
        text = str(value).replace("Z", "+00:00")
        moment = datetime.fromisoformat(text)
        if moment.tzinfo is None:
            moment = moment.replace(tzinfo=timezone.utc)
        return moment.timestamp()
    except ValueError:
        return None


_NO_ECHO = 2**62             # a sync cursor past every change: write without reading back
_stamp = {"last": 0.0}
_stamp_lock = threading.Lock()


def _now() -> float:
    """A change time that always moves forward, so two quick edits both land
    (the store keeps the newer of two writes)."""
    with _stamp_lock:
        _stamp["last"] = max(time.time(), _stamp["last"] + 0.001)
        return _stamp["last"]


def _put(store: Store, kind: str, record_id: str, data: dict | None) -> None:
    """Write (or, with data None, delete) one record so the phone sync sees it too."""
    data = None if data is None else {k: v for k, v in data.items() if k not in {"at", "id"}}
    store.sync(_NO_ECHO, [{"kind": kind, "id": record_id, "updated_at": _now(),
                           "deleted": data is None, "data": data}])


def _bullets(section: dict) -> str:
    return "\n".join(f"- {bullet}" for bullet in section.get("bullets") or [])


# -- conversations -----------------------------------------------------------------

def segments_for(store: Store, record: dict) -> list[dict]:
    """The conversation's transcript as the app's segments, from the lines the
    server heard between its start and end."""
    start = float(record.get("startedAt") or record.get("at") or 0)
    end = float(record.get("endedAt") or start)
    lines = [line for line in store.browse("utterance", limit=4000, before=end + 1) if line["at"] >= start - 1]
    lines.reverse()
    out = []
    for index, line in enumerate(lines):
        text = str(line.get("text") or "").strip()
        if not text:
            continue
        began = max(0.0, float(line["at"]) - start)
        out.append({"id": str(line["id"]), "text": text, "speaker": "SPEAKER_00", "speaker_id": 0,
                    "is_user": False, "start": round(began, 2),
                    "end": round(began + float(line.get("duration") or 0), 2)})
    if not out and record.get("transcript"):
        # No lines kept (written from another source): one segment of the whole text.
        out.append({"id": "t0", "text": str(record["transcript"]), "speaker": "SPEAKER_00", "speaker_id": 0,
                    "is_user": False, "start": 0.0, "end": round(max(0.0, end - start), 2)})
    return out


def conversation_json(store: Store, record: dict, with_transcript: bool = True) -> dict:
    """One stored conversation in the shape of Omi's Conversation."""
    started = record.get("startedAt") or record.get("at")
    ended = record.get("endedAt") or started
    action_items = [{"description": str(item.get("description") or ""), "completed": bool(item.get("completed")),
                     "due_at": item.get("due_at") or None, "context": item.get("context") or None}
                    for item in record.get("actionItems") or [] if isinstance(item, dict) and item.get("description")]
    events = []
    for event in record.get("events") or []:
        if isinstance(event, dict) and event.get("title") and event.get("start"):
            start = str(event["start"])
            events.append({"title": str(event["title"]), "start": start if "+" in start or start.endswith("Z") else start + ":00",
                           "duration": int(event.get("duration_minutes") or 30), "description": "", "created": False})
    structured = {
        "title": str(record.get("title") or ""),
        "overview": str(record.get("overview") or record.get("gist") or ""),
        "emoji": str(record.get("emoji") or "🧠"),
        "category": str(record.get("category") or "other"),
        "gist": str(record.get("gist") or ""),
        "action_items": action_items,
        "events": events,
        "sections": [{"heading": str(section.get("heading") or ""), "body_markdown": _bullets(section)}
                     for section in record.get("sections") or [] if isinstance(section, dict)],
    }
    return {
        "id": str(record["id"]),
        "created_at": iso(started) or iso(time.time()),
        "started_at": iso(started),
        "finished_at": iso(ended),
        "updated_at": iso(record.get("updatedAt") or ended),
        "structured": structured,
        "transcript_segments": segments_for(store, record) if with_transcript else [],
        "discarded": bool(record.get("discarded")),
        "starred": bool(record.get("starred")),
        "status": "completed",
        "visibility": "private",
        "language": "en",
    }


def _conversation(store: Store, conversation_id: str) -> dict:
    record = store.get("conversation", conversation_id)
    if record is None:
        raise HTTPException(status_code=404, detail="Conversation not found.")
    return {"id": conversation_id, **record}


# -- memories ----------------------------------------------------------------------

def memory_json(record_id: str, data: dict, conversation_id: str | None = None) -> dict:
    created = data.get("createdAt") or data.get("at") or time.time()
    category = str(data.get("category") or "system")
    if category not in {"system", "interesting", "manual", "workflow"}:
        category = "system"
    return {
        "id": record_id, "uid": UID, "content": str(data.get("content") or ""),
        "category": "manual" if data.get("manuallyAdded") and category == "system" else category,
        "created_at": iso(created), "updated_at": iso(data.get("updatedAt") or created),
        "layer": "long_term", "memory_tier": "long_term",
        "manually_added": bool(data.get("manuallyAdded")), "reviewed": bool(data.get("pinned")),
        "edited": bool(data.get("edited")), "visibility": str(data.get("visibility") or "private"),
        "conversation_id": conversation_id or (data.get("sourceNoteID") or None),
        "is_locked": False,
    }


def _derived_id(conversation_id: str, index: int) -> str:
    return f"cm~{conversation_id}~{index}"


def all_memories(store: Store) -> list[dict]:
    """Saved memories and the ones written into conversations, newest first."""
    out = [memory_json(row["id"], row) for row in store.browse("memory", limit=2000)
           if not row.get("archived") and row.get("content")]
    seen = {memory["content"].strip().lower() for memory in out}
    for conversation in store.browse("conversation", limit=1000):
        for index, memory in enumerate(conversation.get("memories") or []):
            if not isinstance(memory, dict) or not memory.get("content") or memory.get("removed"):
                continue
            if memory["content"].strip().lower() in seen:
                continue
            seen.add(memory["content"].strip().lower())
            out.append(memory_json(_derived_id(conversation["id"], index),
                                   {**memory, "createdAt": conversation.get("endedAt") or conversation["at"]},
                                   conversation["id"]))
    out.sort(key=lambda memory: memory["created_at"] or "", reverse=True)
    return out


# -- action items --------------------------------------------------------------------

def item_json(record_id: str, data: dict) -> dict:
    return {
        "id": record_id, "description": str(data.get("text") or ""), "completed": bool(data.get("isDone")),
        "created_at": iso(data.get("createdAt") or data.get("at")), "updated_at": iso(data.get("updatedAt") or data.get("createdAt")),
        "completed_at": iso(data.get("completedAt")), "due_at": iso(data.get("dueDate")),
        "conversation_id": data.get("noteID") or None, "source": str(data.get("source") or "myna"),
        "status": "completed" if data.get("isDone") else "open",
    }


# -- chat ----------------------------------------------------------------------------

def chat_history(store: Store) -> list[dict]:
    try:
        history = json.loads(store.get_meta(CHAT_KEY, "[]"))
        return history if isinstance(history, list) else []
    except ValueError:
        return []


def _chat_message(sender: str, text: str) -> dict:
    return {"id": str(uuid.uuid4()), "created_at": iso(time.time()), "sender": sender, "text": text,
            "type": "text", "memories_id": [], "files_id": [], "files": [], "memories": [], "reported": False}


def _save_chat(store: Store, *messages: dict) -> None:
    history = chat_history(store) + list(messages)
    store.set_meta(CHAT_KEY, json.dumps(history[-CHAT_KEEP:]))


# -- the routes ----------------------------------------------------------------------

def register(
    app: FastAPI,
    *,
    store: Store,
    paired: Callable,
    token: Callable[[], str],
    allowed: Callable[[str | None], bool],
    hear: Callable[[np.ndarray], str],
    level: Callable[[np.ndarray], np.ndarray],
    answer: Callable[[str, list[dict]], dict],
    engine_name: Callable[[], str],
    note: Callable[..., None],
    stats: dict,
    language: Callable[[], str] = lambda: "en",
    tracker=None,
) -> None:
    """Add the Omi app's routes to the server."""

    # -- user and plan: what the app asks on launch ------------------------------------

    @app.get("/v1/users/onboarding")
    def onboarding(_: None = Depends(paired)) -> dict:
        return {"completed": True, "device_onboarding_completed": True, "acquisition_source": ""}

    @app.patch("/v1/users/onboarding")
    def onboarding_update(_: None = Depends(paired)) -> dict:
        return {"status": "ok"}

    @app.get("/v1/users/language")
    def user_language(_: None = Depends(paired)) -> dict:
        return {"language": language()}

    @app.patch("/v1/users/language")
    def user_language_update(_: None = Depends(paired)) -> dict:
        return {"status": "ok", "single_language_mode": True}

    @app.get("/v1/users/me/subscription")
    def subscription(_: None = Depends(paired)) -> dict:
        # Your own server: no plan, no quota. The app reads this as a plan with no limits.
        return {
            "subscription": {"plan": "unlimited", "status": "active", "features": [], "cancel_at_period_end": False},
            "transcription_seconds_used": 0, "transcription_seconds_limit": NO_LIMIT,
            "words_transcribed_used": 0, "words_transcribed_limit": NO_LIMIT,
            "insights_gained_used": 0, "insights_gained_limit": NO_LIMIT,
            "available_plans": [], "show_subscription_ui": False, "trial_eligible": False,
            "chat_quota_allowed": True, "chat_quota_used": 0.0, "chat_quota_percent": 0.0,
        }

    # -- conversations --------------------------------------------------------------------

    @app.get("/v1/conversations")
    def conversations_list(limit: int = 50, offset: int = 0, include_discarded: bool = False,
                           start_date: str | None = None, end_date: str | None = None,
                           starred: bool | None = None, _: None = Depends(paired)) -> list[dict]:
        limit = max(1, min(limit, 500))
        rows = store.browse("conversation", limit=offset + limit + 500)
        after, before = epoch(start_date), epoch(end_date)
        picked = []
        for row in rows:
            started = float(row.get("startedAt") or row["at"])
            if row.get("discarded") and not include_discarded:
                continue
            if after is not None and started < after or before is not None and started > before:
                continue
            if starred is not None and bool(row.get("starred")) != starred:
                continue
            picked.append(row)
        return [conversation_json(store, row) for row in picked[offset: offset + limit]]

    @app.post("/v1/conversations/search")
    def conversations_search(payload: dict = Body(default_factory=dict), _: None = Depends(paired)) -> dict:
        query = str(payload.get("query") or "")
        per_page = max(1, min(int(payload.get("per_page") or 10), 100))
        page = max(1, int(payload.get("page") or 1))
        rows = [row for row in store.browse("conversation", query, limit=1000)
                if payload.get("include_discarded", True) or not row.get("discarded")]
        pages = max(1, -(-len(rows) // per_page))
        chosen = rows[(page - 1) * per_page: page * per_page]
        return {"items": [conversation_json(store, row) for row in chosen], "current_page": page,
                "per_page": per_page, "total_pages": pages}

    @app.get("/v1/conversations/{conversation_id}")
    def conversation_get(conversation_id: str, _: None = Depends(paired)) -> dict:
        return conversation_json(store, _conversation(store, conversation_id))

    @app.delete("/v1/conversations/{conversation_id}")
    def conversation_delete(conversation_id: str, _: None = Depends(paired)) -> dict:
        _conversation(store, conversation_id)
        _put(store, "conversation", conversation_id, None)
        return {"status": "ok"}

    @app.patch("/v1/conversations/{conversation_id}/title")
    def conversation_title(conversation_id: str, title: str, _: None = Depends(paired)) -> dict:
        record = _conversation(store, conversation_id)
        _put(store, "conversation", conversation_id, {**record, "title": title[:200], "updatedAt": time.time()})
        return {"status": "ok"}

    @app.patch("/v1/conversations/{conversation_id}/starred")
    def conversation_starred(conversation_id: str, starred: bool, _: None = Depends(paired)) -> dict:
        record = _conversation(store, conversation_id)
        _put(store, "conversation", conversation_id, {**record, "starred": starred, "updatedAt": time.time()})
        return {"status": "ok"}

    # -- memories -----------------------------------------------------------------------

    @app.get("/v3/memories")
    def memories_list(limit: int = 100, offset: int = 0, _: None = Depends(paired)) -> list[dict]:
        limit = max(1, min(limit, 5000))
        return all_memories(store)[offset: offset + limit]

    @app.post("/v3/memories")
    def memory_create(payload: dict = Body(...), _: None = Depends(paired)) -> dict:
        content = str(payload.get("content") or "").strip()
        if not content:
            raise HTTPException(status_code=400, detail="A memory needs some text.")
        record_id = str(uuid.uuid4()).upper()
        data = {"createdAt": time.time(), "category": str(payload.get("category") or "manual"), "content": content,
                "sourceNoteID": "", "pinned": True, "archived": False, "manuallyAdded": True,
                "visibility": str(payload.get("visibility") or "private")}
        _put(store, "memory", record_id, data)
        return memory_json(record_id, data)

    def _materialize(memory_id: str) -> tuple[str, dict]:
        """A memory's own record, copying one written into a conversation out
        of it the first time it is changed."""
        if memory_id.startswith("cm~"):
            _, conversation_id, index = memory_id.split("~")
            record = _conversation(store, conversation_id)
            memories = list(record.get("memories") or [])
            if not index.isdigit() or int(index) >= len(memories):
                raise HTTPException(status_code=404, detail="Memory not found.")
            found = dict(memories[int(index)])
            memories[int(index)] = {**found, "removed": True}
            _put(store, "conversation", conversation_id, {**record, "memories": memories})
            new_id = str(uuid.uuid4()).upper()
            data = {"createdAt": record.get("endedAt") or time.time(), "category": found.get("category") or "system",
                    "content": found.get("content") or "", "sourceNoteID": conversation_id, "pinned": False,
                    "archived": False, "manuallyAdded": False}
            _put(store, "memory", new_id, data)
            return new_id, data
        data = store.get("memory", memory_id)
        if data is None:
            raise HTTPException(status_code=404, detail="Memory not found.")
        return memory_id, data

    @app.patch("/v3/memories/{memory_id}")
    def memory_edit(memory_id: str, payload: dict = Body(...), _: None = Depends(paired)) -> dict:
        value = str(payload.get("value") or "").strip()
        if not value:
            raise HTTPException(status_code=400, detail="A memory needs some text.")
        record_id, data = _materialize(memory_id)
        data = {**data, "content": value, "edited": True, "updatedAt": time.time()}
        _put(store, "memory", record_id, data)
        return {"status": "ok", "memory": memory_json(record_id, data)}

    @app.patch("/v3/memories/{memory_id}/visibility")
    def memory_visibility(memory_id: str, value: str, _: None = Depends(paired)) -> dict:
        record_id, data = _materialize(memory_id)
        _put(store, "memory", record_id, {**data, "visibility": value, "updatedAt": time.time()})
        return {"status": "ok"}

    @app.delete("/v3/memories/{memory_id}")
    def memory_delete(memory_id: str, _: None = Depends(paired)) -> dict:
        record_id, _data = _materialize(memory_id)
        _put(store, "memory", record_id, None)
        return {"status": "ok"}

    # -- action items -----------------------------------------------------------------

    @app.get("/v1/action-items")
    def items_list(limit: int = 100, offset: int = 0, completed: bool | None = None,
                   include_completed: bool = True, conversation_id: str | None = None,
                   start_date: str | None = None, end_date: str | None = None,
                   due_start_date: str | None = None, due_end_date: str | None = None,
                   _: None = Depends(paired)) -> dict:
        limit = max(1, min(limit, 1000))
        after, before = epoch(start_date), epoch(end_date)
        due_after, due_before = epoch(due_start_date), epoch(due_end_date)
        picked = []
        for row in store.browse("item", limit=5000):
            done = bool(row.get("isDone"))
            if completed is not None and done != completed or not include_completed and done:
                continue
            if conversation_id and row.get("noteID") != conversation_id:
                continue
            made = float(row.get("createdAt") or row["at"])
            if after is not None and made < after or before is not None and made > before:
                continue
            due = row.get("dueDate")
            if (due_after is not None or due_before is not None) and not isinstance(due, (int, float)):
                continue
            if due_after is not None and due < due_after or due_before is not None and due > due_before:
                continue
            picked.append(row)
        page = picked[offset: offset + limit]
        return {"action_items": [item_json(row["id"], row) for row in page],
                "has_more": offset + limit < len(picked)}

    @app.get("/v1/action-items/{item_id}")
    def item_get(item_id: str, _: None = Depends(paired)) -> dict:
        data = store.get("item", item_id)
        if data is None:
            raise HTTPException(status_code=404, detail="Task not found.")
        return item_json(item_id, data)

    @app.post("/v1/action-items")
    def item_create(payload: dict = Body(...), _: None = Depends(paired)) -> dict:
        text = str(payload.get("description") or "").strip()
        if not text:
            raise HTTPException(status_code=400, detail="A task needs a description.")
        done = bool(payload.get("completed"))
        item_id = str(uuid.uuid4()).upper()
        data = {"kind": "todo", "text": text, "detail": "", "dueDate": epoch(payload.get("due_at")), "isDone": done,
                "createdAt": time.time(), "completedAt": time.time() if done else None, "source": "omi",
                "noteID": str(payload.get("conversation_id") or "")}
        _put(store, "item", item_id, data)
        return item_json(item_id, data)

    @app.patch("/v1/action-items/{item_id}")
    def item_update(item_id: str, payload: dict = Body(...), _: None = Depends(paired)) -> dict:
        data = store.get("item", item_id)
        if data is None:
            raise HTTPException(status_code=404, detail="Task not found.")
        data = dict(data)
        if "description" in payload and str(payload["description"] or "").strip():
            data["text"] = str(payload["description"]).strip()
        if "completed" in payload:
            data["isDone"] = bool(payload["completed"])
            data["completedAt"] = time.time() if data["isDone"] else None
        if "due_at" in payload:
            data["dueDate"] = epoch(payload.get("due_at"))
        data["updatedAt"] = time.time()
        _put(store, "item", item_id, data)
        return item_json(item_id, data)

    @app.delete("/v1/action-items/{item_id}")
    def item_delete(item_id: str, _: None = Depends(paired)) -> dict:
        if store.get("item", item_id) is None:
            raise HTTPException(status_code=404, detail="Task not found.")
        _put(store, "item", item_id, None)
        return {"status": "ok"}

    @app.post("/v1/action-items/batch-delete")
    def items_batch_delete(payload: dict = Body(...), _: None = Depends(paired)) -> dict:
        ids = [str(i) for i in payload.get("ids") or payload.get("action_item_ids") or []]
        gone = [i for i in ids if store.get("item", i) is not None]
        for item_id in gone:
            _put(store, "item", item_id, None)
        return {"status": "ok", "deleted_count": len(gone), "deleted_ids": gone}

    # -- chat ----------------------------------------------------------------------------

    @app.get("/v2/messages")
    def messages_list(limit: int = 100, offset: int = 0, _: None = Depends(paired)) -> list[dict]:
        history = list(reversed(chat_history(store)))    # newest first, as Omi sends them
        return history[offset: offset + max(1, min(limit, 1000))]

    @app.delete("/v2/messages")
    def messages_clear(_: None = Depends(paired)) -> dict:
        store.set_meta(CHAT_KEY, "[]")
        return {"status": "ok"}

    @app.post("/v2/messages")
    async def message_send(payload: dict = Body(...), _: None = Depends(paired)):
        text = str(payload.get("text") or "").strip()
        if not text:
            raise HTTPException(status_code=400, detail="Say something first.")
        earlier = [{"role": "me" if m.get("sender") == "human" else "myna", "text": m.get("text", "")}
                   for m in chat_history(store)[-20:]]
        asked = _chat_message("human", text)

        async def frames():
            job = asyncio.ensure_future(run_in_threadpool(answer, text, earlier))
            while not job.done():
                # A comment line keeps the connection open while the model thinks.
                yield ": thinking\n\n"
                await asyncio.wait({job}, timeout=10)
            try:
                result = job.result()
                reply = str(result.get("reply") or "").strip()
            except Exception as error:
                yield "error: " + json.dumps({"message": f"Couldn't answer: {error}"}) + "\n\n"
                return
            if not reply:
                yield "error: " + json.dumps({"message": "No answer came back."}) + "\n\n"
                return
            yield "data: " + reply.replace("\r\n", "\n").replace("\n", "__CRLF__") + "\n\n"
            answered = _chat_message("ai", reply)
            await run_in_threadpool(_save_chat, store, asked, answered)
            yield "done: " + base64.b64encode(json.dumps(answered).encode()).decode() + "\n\n"

        return StreamingResponse(frames(), media_type="text/plain")

    # -- live listening ---------------------------------------------------------------

    @app.websocket("/v4/listen")
    async def listen(websocket: WebSocket, codec: str = "pcm16", sample_rate: int = 16000):
        """The Omi app's live audio. Audio in (PCM, Opus or AAC); transcript
        segments out as they're heard. Each line is saved to this server's
        transcript, which is written up into conversations as usual; a new
        conversation is announced to the app while it is still connected."""
        client = websocket.client.host if websocket.client else None
        given = websocket.headers.get("authorization") or ""
        expected = f"Bearer {token()}"
        if not allowed(client) or not hmac.compare_digest(given.encode(), expected.encode()):
            await websocket.close(code=1008)
            return
        try:
            decoder = Decoder(codec, sample_rate)
        except ValueError as error:
            await websocket.accept()
            await websocket.send_json({"type": "service_status", "status": "error", "status_text": str(error)})
            await websocket.close(code=1003)
            return
        await websocket.accept()
        opened = time.time()
        live = tracker.stream_open("omi-app", codec) if tracker is not None else None
        stream = omi_stt.OmiStream()
        elapsed = {"s": 0.0}
        announced = {row["id"] for row in store.browse("conversation", limit=20)}
        lock = asyncio.Lock()

        async def send_utterance(utt: np.ndarray) -> None:
            duration = len(utt) / omi_stt.RATE
            start, end = elapsed["s"], elapsed["s"] + duration
            elapsed["s"] = end
            text = (await run_in_threadpool(hear, level(utt))).strip()
            if not text:
                return
            heard_at = opened + start
            line_id = f"omi-{uuid.uuid4().hex}"
            await run_in_threadpool(_put, store, "utterance", line_id, {
                "text": text, "heardAt": heard_at, "duration": round(duration, 2), "engine": engine_name(),
                "speakerName": "", "context": "omi", "beeId": None})
            stats["transcribed"] = stats.get("transcribed", 0) + 1
            note("transcribe", f"omi app · {engine_name()}", duration, text, duration)
            async with lock:
                await websocket.send_text(json.dumps([{"id": line_id, "text": text, "speaker": "SPEAKER_00",
                                                       "speaker_id": 0, "is_user": False,
                                                       "start": round(start, 2), "end": round(end, 2)}]))

        async def watch() -> None:
            """Keep the connection alive and tell the app about conversations
            the server writes up while it listens."""
            while True:
                await asyncio.sleep(20)
                try:
                    fresh = [row for row in store.browse("conversation", limit=5)
                             if row["id"] not in announced and float(row.get("endedAt") or row["at"]) >= opened]
                    async with lock:
                        for row in reversed(fresh):
                            announced.add(row["id"])
                            await websocket.send_json({"type": "memory_created",
                                                       "memory": conversation_json(store, row), "messages": []})
                        await websocket.send_text("ping")
                except Exception:
                    return

        watcher = asyncio.create_task(watch())
        try:
            while True:
                message = await websocket.receive()
                if message.get("type") == "websocket.disconnect":
                    break
                data = message.get("bytes")
                if data:
                    try:
                        pcm = decoder.decode(data)
                    except Exception:
                        continue  # one bad frame never ends the session
                    if live is not None:
                        tracker.stream_audio(live, len(pcm) / omi_stt.RATE)
                    for utt in stream.feed(pcm):
                        await send_utterance(utt)
                    continue
                text = message.get("text")
                if text:
                    try:
                        control = json.loads(text)
                    except ValueError:
                        control = {}
                    if isinstance(control, dict) and control.get("type") in {"CloseStream", "stop"}:
                        for utt in stream.flush():
                            await send_utterance(utt)
                        break
        except WebSocketDisconnect:
            pass
        except Exception as error:
            note("transcribe", "omi app", 0.0, f"Omi app stream error: {error}", failed=True)
        finally:
            if live is not None:
                tracker.stream_close(live)
            watcher.cancel()
            # Whatever was said last is still saved, even if the app hung up.
            try:
                leftover = stream.flush()
                for utt in leftover:
                    await send_utterance(utt)
            except Exception:
                pass
            try:
                await websocket.close()
            except Exception:
                pass


class Decoder:
    """Turns the app's audio frames into 16 kHz float samples."""

    def __init__(self, codec: str, sample_rate: int) -> None:
        self.codec = (codec or "pcm16").lower()
        self.rate = int(sample_rate or 16000)
        self.context = None
        self.resampler = None
        if self.codec in {"pcm16", "pcm8"}:
            return
        if self.codec in {"opus", "opus_fs320", "aac"}:
            try:
                import av
                from av.audio.resampler import AudioResampler
            except ImportError as error:  # PyAV comes with the speech packages on the home computer
                raise ValueError(f"This server can't decode {self.codec} audio yet.") from error
            name = "aac" if self.codec == "aac" else "opus"
            self.context = av.CodecContext.create(name, "r")
            if name == "opus":
                self.context.sample_rate = 48000
                self.context.layout = "mono"
            self.resampler = AudioResampler(format="s16", layout="mono", rate=16000)
            return
        raise ValueError(f"Audio format {codec} isn't supported by this server.")

    def decode(self, data: bytes) -> np.ndarray:
        if self.context is None:
            from .audio import resample_to_16k

            samples = np.frombuffer(data[: len(data) - len(data) % 2], dtype="<i2").astype(np.float32) / 32768.0
            return samples if self.rate == 16000 else resample_to_16k(samples, self.rate)
        import av

        packets = self.context.parse(data) if self.codec == "aac" else [av.Packet(data)]
        chunks = []
        for packet in packets:
            for frame in self.context.decode(packet):
                for out in self.resampler.resample(frame):
                    chunks.append(out.to_ndarray().reshape(-1))
        if not chunks:
            return np.zeros(0, dtype=np.float32)
        return np.concatenate(chunks).astype(np.float32) / 32768.0
