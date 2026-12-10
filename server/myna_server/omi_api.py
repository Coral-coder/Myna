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
from fastapi.responses import JSONResponse, Response, StreamingResponse

from . import conversations, omi_stt
from .audio import AudioError, LiveGain, decode_wav, resample_to_16k
from .owner_voice import UNSURE, YOU, OwnerVoice, keep_print, print_of_line
from .store import Store

UID = "myna"                 # one person per server; the app needs some uid
CHAT_KEY = "omi_chat"        # chat history lives in the meta table, not in synced records
CHAT_KEEP = 400              # messages kept
NO_LIMIT = 10**12            # "unlimited" for the plan numbers the app shows
TIME_ZONE_KEY = "omi_time_zone"
VOCABULARY_KEY = "omi_vocabulary"   # words the app asked the recognizers to listen for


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
        who = _speaker_of(line)
        out.append({"id": str(line["id"]), "text": text, "speaker": f"SPEAKER_{who:02d}", "speaker_id": who,
                    "start": round(began, 2), "end": round(began + float(line.get("duration") or 0), 2),
                    **label_json(line)})
    if not out and record.get("transcript"):
        # No lines kept (written from another source): one segment of the whole text.
        out.append({"id": "t0", "text": str(record["transcript"]), "speaker": "SPEAKER_00", "speaker_id": 0,
                    "is_user": False, "start": 0.0, "end": round(max(0.0, end - start), 2)})
    return out


def live_record(store: Store, now: float) -> dict | None:
    """The conversation still being recorded, if any: the utterances heard since
    the last written-up conversation, up to now, as long as they are still
    going on. This is what the app shows as the live conversation on top, with
    the backlog it has already transcribed (not only what arrives after it
    opens). None when nothing is live."""
    done = store.browse("conversation", limit=1)
    after = float(done[0].get("endedAt") or done[0]["at"]) if done else 0.0
    recent = [row for row in store.browse("utterance", limit=4000) if row["at"] > after]
    lines = conversations._real(reversed(recent))        # oldest first, real speech only
    group = conversations.in_progress(lines, now)
    if not group:
        return None
    start = float(group[0]["at"])
    return {"id": f"live-{int(start * 1000)}", "startedAt": start, "endedAt": now,
            "title": "", "overview": "", "gist": "", "emoji": "", "category": "other",
            "sections": [], "actionItems": [], "events": [], "discarded": False, "starred": False}


def conversation_json(store: Store, record: dict, with_transcript: bool = True, live: bool = False) -> dict:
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
    out = {
        "id": str(record["id"]),
        "created_at": iso(started) or iso(time.time()),
        "started_at": iso(started) or iso(time.time()),
        "finished_at": None if live else iso(ended),
        "updated_at": iso(record.get("updatedAt") or ended),
        "structured": structured,
        "transcript_segments": segments_for(store, record) if with_transcript else [],
        "discarded": bool(record.get("discarded")),
        "starred": bool(record.get("starred")),
        "status": "in_progress" if live else "completed",
        "visibility": "private",
        "language": "en",
    }
    if live:
        out["tile_state"] = "live"   # top-level; makes the app show it as the live conversation
    return out


# -- speaker labels ------------------------------------------------------------------
#
# The app names who said a line (a person, "you", or nobody) by the transcript
# line ids the server sent it. Every line is one stored utterance, so the label
# is kept on the utterance itself. That works the same for the conversation
# still being recorded (which the app may know only as live-..., or by the id
# of another conversation) as for one already written up.

def _speaker_of(line: dict) -> int:
    who = line.get("speakerId")
    return who if isinstance(who, int) and who >= 0 else 0


def label_json(line: dict) -> dict:
    """A line's speaker label in the shape of the app's transcript segment."""
    person = line.get("personId")
    return {"is_user": bool(line.get("isUser")),
            "person_id": person if isinstance(person, str) and person else None,
            "speaker_label_source": line.get("speakerLabelSource") or None}


def label_lines(store: Store, line_ids: list[str], *, is_user: bool, person_id: str | None,
                source: str | None = "manual") -> list[str]:
    """Put one label on the given lines; the ids of the lines that exist."""
    done: list[str] = []
    for line_id in dict.fromkeys(str(i) for i in line_ids if i):
        data = store.get("utterance", line_id)
        if data is None:
            continue
        labelled = {**data, "isUser": bool(is_user), "personId": None if is_user else (person_id or None),
                    "speakerLabelSource": source if (is_user or person_id) else None}
        if any(data.get(k) != labelled[k] for k in ("isUser", "personId", "speakerLabelSource")):
            _put(store, "utterance", line_id, labelled)
        done.append(line_id)
    # The wearer's own labels teach the voice profile: "you" adds those lines'
    # voice prints, anything else takes them back out.
    if source == "manual" and done:
        owner = OwnerVoice(store)
        if is_user:
            for line_id in done:
                owner.learn(line_id, print_of_line(store, line_id))
        else:
            owner.unlearn(done)
    return done


def window_of(store: Store, conversation_id: str, line_ids: list[str]) -> dict:
    """The conversation the app named, as a record with a start and end: the
    live one, a stored one, or (an id this server doesn't keep) the span of the
    lines themselves."""
    if conversation_id.startswith("live-"):
        record = live_record(store, time.time())
        if record is not None:
            return {**record, "id": conversation_id}
    else:
        record = store.get("conversation", conversation_id)
        if record is not None:
            return {"id": conversation_id, **record}
    times = []
    for line_id in line_ids:
        data = store.get("utterance", str(line_id))
        if data is not None and isinstance(data.get("heardAt"), (int, float)):
            times.append(float(data["heardAt"]))
    start = min(times) if times else time.time()
    end = max(times) if times else start
    return {"id": conversation_id, "startedAt": start, "endedAt": max(end, start), "title": "", "overview": "",
            "gist": "", "emoji": "", "category": "other", "sections": [], "actionItems": [], "events": [],
            "discarded": False, "starred": False}


def same_voice_lines(store: Store, record: dict, line_ids: list[str], speaker_id: int) -> list[str]:
    """Every line in the conversation from the same voice as the given lines:
    the same speaker number and, where the line says which live stream it came
    from, the same stream (speaker numbers start over on each stream)."""
    anchors = [store.get("utterance", str(i)) for i in line_ids]
    streams = {a.get("stream") for a in anchors if a is not None and a.get("stream")}
    start = float(record.get("startedAt") or record.get("at") or 0)
    end = float(record.get("endedAt") or start)
    if not record.get("startedAt") and not record.get("endedAt"):
        return list(line_ids)
    picked = [str(i) for i in line_ids]
    for line in store.browse("utterance", limit=4000, before=end + 1):
        if line["at"] < start - 1:
            continue
        if _speaker_of(line) != speaker_id or not str(line.get("text") or "").strip():
            continue
        if streams and line.get("stream") not in streams:
            continue
        picked.append(str(line["id"]))
    return list(dict.fromkeys(picked))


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


# -- people and settings ----------------------------------------------------------------

def is_named(data: dict) -> bool:
    """A person the wearer has named. The phone also keeps voices it only
    numbered ("Speaker 3"); those aren't people yet."""
    name = str(data.get("name") or "").strip()
    if not name:
        return False
    if "isNamed" in data:
        return bool(data["isNamed"])
    return not name.lower().startswith("speaker ")


def person_json(person_id: str, data: dict) -> dict:
    """One person in the shape of Omi's Person."""
    created = data.get("createdAt") or data.get("at")
    return {
        "id": person_id, "name": str(data.get("name") or ""),
        "created_at": iso(created), "updated_at": iso(data.get("updatedAt") or created),
        "pinned": bool(data.get("pinned")), "pinned_at": iso(data.get("pinnedAt")),
        "speech_samples": [], "speech_samples_version": 3,
    }


def user_vocabulary(store: Store) -> list[str]:
    try:
        words = json.loads(store.get_meta(VOCABULARY_KEY, "[]"))
    except ValueError:
        return []
    return [str(word) for word in words if str(word).strip()] if isinstance(words, list) else []


# -- chat ----------------------------------------------------------------------------
#
# Chat lives in the meta table, not in synced records. The history the server
# kept before chat sessions existed (CHAT_KEY) is the session "default"; every
# session the app starts gets its own history under CHAT_KEY:<id>, and the
# list of sessions (title and times) is kept under SESSIONS_KEY.

SESSIONS_KEY = "omi_chat_sessions"
DEFAULT_SESSION = "default"
_chat_lock = threading.Lock()


def _history_key(session_id: str | None) -> str:
    if not session_id or session_id == DEFAULT_SESSION:
        return CHAT_KEY
    return f"{CHAT_KEY}:{session_id}"


def chat_history(store: Store, session_id: str | None = None) -> list[dict]:
    try:
        history = json.loads(store.get_meta(_history_key(session_id), "[]"))
        return history if isinstance(history, list) else []
    except ValueError:
        return []


def _chat_message(sender: str, text: str, session_id: str | None = None) -> dict:
    message = {"id": str(uuid.uuid4()), "created_at": iso(time.time()), "sender": sender, "text": text,
               "type": "text", "memories_id": [], "files_id": [], "files": [], "memories": [], "reported": False}
    if session_id:
        message["chat_session_id"] = session_id
    return message


def chat_sessions(store: Store) -> dict[str, dict]:
    """Every session the app started, by id: {"title", "created_at", "updated_at"}.
    The "default" entry, when there is one, only holds the old history's title."""
    try:
        sessions = json.loads(store.get_meta(SESSIONS_KEY, "{}"))
        return sessions if isinstance(sessions, dict) else {}
    except ValueError:
        return {}


def _save_sessions(store: Store, sessions: dict[str, dict]) -> None:
    store.set_meta(SESSIONS_KEY, json.dumps(sessions))


def session_exists(store: Store, session_id: str | None) -> bool:
    return not session_id or session_id == DEFAULT_SESSION or session_id in chat_sessions(store)


def _save_chat(store: Store, *messages: dict, session_id: str | None = None) -> None:
    with _chat_lock:
        history = chat_history(store, session_id) + list(messages)
        store.set_meta(_history_key(session_id), json.dumps(history[-CHAT_KEEP:]))
        if session_id and session_id != DEFAULT_SESSION:
            sessions = chat_sessions(store)
            if session_id in sessions:
                sessions[session_id]["updated_at"] = iso(time.time())
                _save_sessions(store, sessions)


def session_json(store: Store, session_id: str, info: dict) -> dict:
    """One session in the shape of Omi's ChatSessionResponse."""
    history = chat_history(store, session_id)
    last = history[-1] if history else None
    created = info.get("created_at") or (history[0].get("created_at") if history else None) or iso(time.time())
    updated = max(str(info.get("updated_at") or created), str((last or {}).get("created_at") or created))
    preview = str(last.get("text") or "")[:200] if last else None
    return {"id": session_id, "title": str(info.get("title") or ""), "preview": preview, "created_at": created,
            "updated_at": updated, "message_count": len(history), "starred": False, "app_id": None,
            "plugin_id": None}


def all_sessions(store: Store) -> list[dict]:
    """The app's sessions, newest first. The old history shows as one more
    session while it holds messages."""
    sessions = chat_sessions(store)
    rows = [session_json(store, session_id, info) for session_id, info in sessions.items()
            if session_id != DEFAULT_SESSION]
    if chat_history(store, DEFAULT_SESSION):
        rows.append(session_json(store, DEFAULT_SESSION, sessions.get(DEFAULT_SESSION, {})))
    rows.sort(key=lambda row: row["updated_at"], reverse=True)
    return rows


def _clean_title(text: str) -> str:
    """A model's answer as a short title: its first line, without quotes or a label."""
    line = next((part.strip() for part in str(text or "").splitlines() if part.strip()), "")
    line = line.strip().strip("*#").strip()
    if line.lower().startswith("title:"):
        line = line[len("title:"):].strip()
    line = line.strip("\"'“”‘’").strip().rstrip(".").strip()
    return _short(line)


def _short(text: str, most: int = 60) -> str:
    text = " ".join(str(text or "").split())
    if len(text) <= most:
        return text
    cut = text[:most]
    space = cut.rfind(" ")
    return (cut[:space] if space > most // 2 else cut).rstrip(" ,.;:") + "…"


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
    generate: Callable[[str, str, int], str] | None = None,
    speech_seconds: Callable[[], Callable[[np.ndarray], float] | None] = lambda: None,
    voice_print: Callable[[], Callable[[np.ndarray], list[float]] | None] = lambda: None,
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

    @app.put("/v1/users/time-zone")
    def user_time_zone(payload: dict = Body(default_factory=dict), _: None = Depends(paired)) -> dict:
        zone = str(payload.get("time_zone") or "").strip()
        if not zone or len(zone) > 64:
            raise HTTPException(status_code=400, detail="A time zone name is needed.")
        store.set_meta(TIME_ZONE_KEY, zone)
        return {"status": "ok"}

    @app.get("/v1/users/transcription-preferences")
    def transcription_preferences(_: None = Depends(paired)) -> dict:
        # The server hears one language (the same answer PATCH /v1/users/language gives).
        return {"language": language(), "single_language_mode": True, "uses_custom_stt": False,
                "custom_stt_since": None, "vocabulary": user_vocabulary(store)}

    @app.patch("/v1/users/transcription-preferences")
    def transcription_preferences_update(payload: dict = Body(default_factory=dict),
                                         _: None = Depends(paired)) -> dict:
        if payload.get("single_language_mode") is False:
            raise HTTPException(status_code=400, detail="This server always listens for one language.")
        words = payload.get("vocabulary")
        if words is not None:
            if not isinstance(words, list):
                raise HTTPException(status_code=400, detail="Vocabulary is a list of words.")
            kept: list[str] = []
            for word in words:
                word = " ".join(str(word or "").split())[:60]
                if word and word.lower() not in {k.lower() for k in kept}:
                    kept.append(word)
            store.set_meta(VOCABULARY_KEY, json.dumps(kept[:200]))
        return {"status": "ok"}

    @app.get("/v1/users/private-cloud-sync")
    def private_cloud_sync(_: None = Depends(paired)) -> dict:
        # Recordings stay on this computer; nothing is synced to anyone's cloud.
        return {"private_cloud_sync_enabled": False}

    # -- people: the named voices the phone keeps (records of kind "person") ---------------

    @app.get("/v1/users/people")
    def people_list(_: None = Depends(paired)) -> list[dict]:
        return [person_json(row["id"], row) for row in store.browse("person", limit=2000) if is_named(row)]

    @app.post("/v1/users/people")
    def person_create(payload: dict = Body(default_factory=dict), _: None = Depends(paired)) -> dict:
        name = " ".join(str(payload.get("name") or "").split())[:100]
        if not name:
            raise HTTPException(status_code=400, detail="A person needs a name.")
        person_id = str(uuid.uuid4()).upper()
        # No voice yet: the phone learns it when this person is heard and named.
        data = {"name": name, "createdAt": time.time(), "sampleCount": 0, "isNamed": True, "voice": ""}
        _put(store, "person", person_id, data)
        return person_json(person_id, data)

    def _person(person_id: str) -> dict:
        data = store.get("person", person_id)
        if data is None or not is_named(data):
            raise HTTPException(status_code=404, detail="Person not found.")
        return data

    @app.get("/v1/users/people/{person_id}")
    def person_get(person_id: str, _: None = Depends(paired)) -> dict:
        return person_json(person_id, _person(person_id))

    @app.get("/v1/users/people/{person_id}/voice-matches")
    def person_voice_matches(person_id: str, _: None = Depends(paired)) -> dict:
        _person(person_id)
        return {"matches": []}   # voices are matched on the phone, not here

    @app.patch("/v1/users/people/{person_id}/name")
    def person_rename(person_id: str, value: str, _: None = Depends(paired)) -> dict:
        name = " ".join(value.split())[:100]
        if not name:
            raise HTTPException(status_code=400, detail="A person needs a name.")
        data = _person(person_id)
        _put(store, "person", person_id, {**data, "name": name, "isNamed": True, "updatedAt": time.time()})
        return {"status": "ok"}

    @app.patch("/v1/users/people/{person_id}/pinned")
    def person_pin(person_id: str, value: bool, _: None = Depends(paired)) -> dict:
        data = _person(person_id)
        _put(store, "person", person_id, {**data, "pinned": value, "pinnedAt": time.time() if value else None,
                                          "updatedAt": time.time()})
        return {"status": "ok"}

    @app.delete("/v1/users/people/{person_id}", status_code=204)
    def person_delete(person_id: str, _: None = Depends(paired)) -> Response:
        _person(person_id)
        _put(store, "person", person_id, None)
        return Response(status_code=204)

    # -- what the app asks on launch that this server has nothing for -------------------
    # Each is the answer the app reads as "none": Omi's own experiments, announcements,
    # suggestions and background work don't exist on your own server.

    @app.get("/v1/flags")
    def flags(_: None = Depends(paired)) -> dict:
        return {"flags": [], "version": None}

    @app.get("/v1/announcements/pending")
    def announcements_pending(_: None = Depends(paired)) -> list:
        return []

    @app.get("/v1/announcements/changelogs")
    def announcements_changelogs(_: None = Depends(paired)) -> list:
        return []

    @app.get("/v1/candidates")
    def candidates(_: None = Depends(paired)) -> dict:
        return {"candidates": [], "has_more": False}

    @app.get("/v1/pending-work")
    def pending_work(_: None = Depends(paired)) -> dict:
        return {"enabled": False, "attention_unseen_count": 0, "items": [], "home_processing_today": False}

    @app.get("/v2/firmware/latest")
    @app.get("/v2/firmware/stable")
    def firmware(_: None = Depends(paired)) -> None:
        # Not "no newer firmware": this server simply doesn't know. The app reads
        # any answer but 200 as a check that couldn't be made.
        raise HTTPException(status_code=501, detail="This server doesn't offer firmware updates.")

    # -- offline recordings ---------------------------------------------------------------

    @app.post("/v2/sync-local-files")
    def sync_local_files(_: None = Depends(paired)) -> JSONResponse:
        # A definite refusal (400): the app keeps the audio on the phone and marks it as
        # not taken, instead of retrying or deleting it. Taking it would need the WAL
        # file format and the job/receipt contract, which this server doesn't have yet.
        return JSONResponse(status_code=400, content={
            "code": "server_refused",
            "detail": "This server can't take offline recordings yet. They stay on your phone."})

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
        # Like Omi's list: no transcripts; the app reads them when a conversation opens.
        return [conversation_json(store, row, with_transcript=False) for row in picked[offset: offset + limit]]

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

    @app.get("/v1/conversations/live")
    def conversations_live(_: None = Depends(paired)) -> dict:
        # The conversation still being recorded, with the backlog already heard,
        # so opening it shows what came before, not only what arrives after.
        record = live_record(store, time.time())
        return {"v3": True, "conversation": conversation_json(store, record, live=True) if record else None}

    @app.get("/v1/conversations/hidden-noise-counts")
    def hidden_noise_counts(_: None = Depends(paired)) -> dict:
        return {"days": []}   # nothing is folded away as noise here

    @app.get("/v1/conversations/{conversation_id}")
    def conversation_get(conversation_id: str, _: None = Depends(paired)) -> dict:
        if conversation_id.startswith("live-"):
            # The live conversation isn't stored yet; rebuild it so the open page
            # keeps showing the backlog and the new lines as they come in.
            record = live_record(store, time.time())
            if record and record["id"] == conversation_id:
                return conversation_json(store, record, live=True)
            raise HTTPException(status_code=404, detail="Conversation not found.")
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

    # -- speaker labels: who said each line --------------------------------------------
    # Labels go on the lines by id (see label_lines), so the conversation id the
    # app sends only says which recording to look in when a label covers a whole
    # voice. An id this server doesn't keep is not an error: the app may still
    # hold an older id for the conversation being recorded.

    def _label_target(person_id: Any, is_user: bool) -> str | None:
        if is_user:
            return None
        person = str(person_id).strip() if person_id not in (None, "", "null") else ""
        if person and person != "user" and store.get("person", person) is None:
            raise HTTPException(status_code=422, detail="unknown_person")
        return person or None

    def _ids(value: Any) -> list[str]:
        return [str(i) for i in value if isinstance(i, (str, int)) and str(i)] if isinstance(value, list) else []

    @app.patch("/v1/conversations/{conversation_id}/recording-speakers")
    def recording_speakers_assign(conversation_id: str, payload: dict = Body(default_factory=dict),
                                  _: None = Depends(paired)) -> dict:
        is_user = bool(payload.get("is_user")) or payload.get("person_id") == "user"
        person = _label_target(payload.get("person_id"), is_user)
        whole = bool(payload.get("whole_recording"))
        selections = payload.get("selections")
        if not isinstance(selections, list) or not selections:
            selections = [{"conversation_id": conversation_id, "segment_ids": payload.get("segment_ids")}]
        outcomes, applied = [], 0
        for selection in selections:
            if not isinstance(selection, dict):
                continue
            owner = str(selection.get("conversation_id") or conversation_id)
            ids = _ids(selection.get("segment_ids"))
            speaker = selection.get("speaker_id")
            if whole and isinstance(speaker, int) and ids:
                ids = same_voice_lines(store, window_of(store, owner, ids), ids, speaker)
            done = label_lines(store, ids, is_user=is_user, person_id=person)
            applied += len(done)
            outcomes.append({"conversation_id": owner, "error": None if done else "lines_not_found",
                             "applied_count": len(done)})
        if not outcomes:
            raise HTTPException(status_code=400, detail="No lines were picked.")
        return {"enabled": True, "conversations": outcomes, "applied_count": applied, "coverage": "complete"}

    def _assign_legacy(conversation_id: str, ids: list[str], assign_type: str, value: Any,
                       speaker_id: int | None = None) -> dict:
        record = window_of(store, conversation_id, ids)
        if speaker_id is not None and ids:
            ids = same_voice_lines(store, record, ids, speaker_id)
        if assign_type == "not_a_person":
            done = label_lines(store, ids, is_user=False, person_id=None)
        elif assign_type == "is_user":
            mine = str(value).lower() not in {"false", "0", "none", "null", ""}
            done = label_lines(store, ids, is_user=mine, person_id=None)
        elif assign_type == "person_id":
            done = label_lines(store, ids, is_user=False, person_id=_label_target(value, False))
        else:
            raise HTTPException(status_code=400, detail="Unknown assign_type.")
        if ids and not done:
            raise HTTPException(status_code=409, detail="lines_not_found")
        live = conversation_id.startswith("live-") or store.get("conversation", conversation_id) is None
        return conversation_json(store, record, live=live)

    @app.patch("/v1/conversations/{conversation_id}/segments/assign-bulk")
    def segments_assign_bulk(conversation_id: str, payload: dict = Body(default_factory=dict),
                             _: None = Depends(paired)) -> dict:
        return _assign_legacy(conversation_id, _ids(payload.get("segment_ids")),
                              str(payload.get("assign_type") or "person_id"), payload.get("value"))

    @app.patch("/v1/conversations/{conversation_id}/assign-speaker/{speaker_id}")
    def assign_speaker(conversation_id: str, speaker_id: int, assign_type: str = "", value: str = "",
                       payload: dict = Body(default_factory=dict), _: None = Depends(paired)) -> dict:
        kind = assign_type or str(payload.get("assign_type") or "person_id")
        given = value if value else payload.get("value")
        return _assign_legacy(conversation_id, _ids(payload.get("segment_ids")), kind, given, speaker_id)

    # -- the wearer's voice ("speech profile" in the Omi app) --------------------------
    # The app's "teach your voice" page records the wearer reading aloud and
    # uploads it here; its voice prints become the profile that tells the
    # wearer's own lines from people talking nearby (see owner_voice.py).

    owner_voice = OwnerVoice(store)

    @app.get("/v3/speech-profile")
    def speech_profile_status(_: None = Depends(paired)) -> dict:
        return {"has_profile": owner_voice.has_profile()}

    @app.get("/v3/speech-profile/stt-availability")
    def speech_profile_stt(_: None = Depends(paired)) -> dict:
        return {"available": True}

    @app.get("/v4/speech-profile")
    def speech_profile_url(_: None = Depends(paired)) -> dict:
        # The recording itself isn't kept, only its voice prints.
        return {"url": None}

    @app.get("/v3/speech-profile/expand")
    def speech_profile_samples(_: None = Depends(paired)) -> list:
        return []

    @app.delete("/v3/speech-profile/expand")
    def speech_profile_sample_delete(_: None = Depends(paired)) -> dict:
        return {"status": "ok"}

    @app.post("/v3/upload-audio")
    async def speech_profile_upload(request: Request, _: None = Depends(paired)) -> dict:
        printer = voice_print()
        if printer is None:
            raise HTTPException(status_code=503, detail="Speaker separation is off on this server, so it can't learn a voice.")
        body = await request.body()
        wav = _uploaded_file(request.headers.get("content-type") or "", body)
        try:
            samples, rate = decode_wav(wav)
        except AudioError as error:
            raise HTTPException(status_code=400, detail=str(error)) from error
        samples = resample_to_16k(samples, rate)
        pieces = speech_pieces(samples)
        if not pieces:
            raise HTTPException(status_code=400, detail="Not enough speech to learn a voice from; read a little longer.")
        prints = []
        for piece in pieces:
            try:
                made = await run_in_threadpool(printer, level(piece))
            except Exception:
                continue
            if made:
                prints.append(list(made))
        if not prints or not owner_voice.enroll(prints):
            raise HTTPException(status_code=500, detail="Couldn't make a voice print from that recording.")
        note("voice", "voice profile", 0.0, f"Learned the wearer's voice from {len(prints)} stretches", 0.0)
        return {"url": ""}

    @app.post("/v1/conversations/{conversation_id}/speakers/{speaker_id}/reject")
    def speaker_reject(conversation_id: str, speaker_id: int, payload: dict = Body(default_factory=dict),
                       _: None = Depends(paired)) -> dict:
        """"Not this person": clear that label from the voice's lines."""
        ids = _ids(payload.get("segment_ids"))
        record = window_of(store, conversation_id, ids)
        ids = same_voice_lines(store, record, ids, speaker_id)
        rejected = payload.get("person_id")
        clear = []
        for line_id in ids:
            data = store.get("utterance", line_id)
            if data is None:
                continue
            if rejected and data.get("personId") != rejected:
                continue
            clear.append(line_id)
        label_lines(store, clear, is_user=False, person_id=None)
        live = conversation_id.startswith("live-") or store.get("conversation", conversation_id) is None
        return conversation_json(store, record, live=live)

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

    def _session(session_id: str | None) -> str | None:
        if not session_exists(store, session_id):
            raise HTTPException(status_code=404, detail="Chat not found.")
        return session_id or None

    @app.get("/v2/chat-sessions")
    def sessions_list(offset: int = 0, limit: int = 50, _: None = Depends(paired)) -> list[dict]:
        return all_sessions(store)[max(0, offset): max(0, offset) + max(1, min(limit, 500))]

    @app.post("/v2/chat-sessions")
    def session_create(_: None = Depends(paired)) -> dict:
        session_id = uuid.uuid4().hex
        now = iso(time.time())
        with _chat_lock:
            sessions = chat_sessions(store)
            sessions[session_id] = {"title": "", "created_at": now, "updated_at": now}
            _save_sessions(store, sessions)
        return session_json(store, session_id, sessions[session_id])

    @app.delete("/v2/chat-sessions/{session_id}", status_code=204)
    def session_delete(session_id: str, _: None = Depends(paired)) -> Response:
        with _chat_lock:
            sessions = chat_sessions(store)
            if session_id != DEFAULT_SESSION and session_id not in sessions:
                raise HTTPException(status_code=404, detail="Chat not found.")
            sessions.pop(session_id, None)
            _save_sessions(store, sessions)
            if session_id == DEFAULT_SESSION:
                store.set_meta(CHAT_KEY, "[]")
            else:
                store.delete_meta(_history_key(session_id))
        return Response(status_code=204)

    @app.post("/v2/chat/generate-title")
    async def session_title(payload: dict = Body(default_factory=dict), _: None = Depends(paired)) -> dict:
        session_id = str(payload.get("session_id") or "") or DEFAULT_SESSION
        _session(session_id)
        given = [m for m in payload.get("messages") or [] if isinstance(m, dict) and str(m.get("text") or "").strip()]
        if not given:
            given = [{"text": m.get("text", ""), "sender": m.get("sender", "")}
                     for m in chat_history(store, session_id) if str(m.get("text") or "").strip()]
        if not given:
            raise HTTPException(status_code=400, detail="Nothing has been said in this chat yet.")
        given = given[:10]
        title = ""
        if generate is not None:
            talk = "\n".join(f"{'Me' if m.get('sender') == 'human' else 'Myna'}: {str(m['text']).strip()[:500]}"
                             for m in given)
            try:
                title = _clean_title(await run_in_threadpool(
                    generate, "Name this chat in a few words, like a short title. Reply with the title only.",
                    talk, 24))
            except Exception:
                title = ""
        if not title:
            # No model answer: the chat's first question, shortened.
            first = next((m for m in given if m.get("sender") == "human"), given[0])
            title = _short(str(first["text"]))
        with _chat_lock:
            sessions = chat_sessions(store)
            info = sessions.get(session_id, {})
            sessions[session_id] = {**info, "title": title}
            _save_sessions(store, sessions)
        return {"title": title}

    @app.get("/v2/messages")
    def messages_list(limit: int = 100, offset: int = 0, chat_session_id: str | None = None,
                      _: None = Depends(paired)) -> list[dict]:
        session_id = _session(chat_session_id)
        history = list(reversed(chat_history(store, session_id)))    # newest first, as Omi sends them
        return history[offset: offset + max(1, min(limit, 1000))]

    @app.delete("/v2/messages")
    def messages_clear(chat_session_id: str | None = None, _: None = Depends(paired)) -> dict:
        session_id = _session(chat_session_id)
        with _chat_lock:
            store.set_meta(_history_key(session_id), "[]")
        # The app shows the message this returns as the chat's new start (Omi sends a
        # greeting). It is not kept: the cleared chat stays empty.
        return _chat_message("ai", "Chat cleared.", session_id)

    @app.post("/v2/messages")
    async def message_send(payload: dict = Body(...), chat_session_id: str | None = None,
                           _: None = Depends(paired)):
        text = str(payload.get("text") or "").strip()
        if not text:
            raise HTTPException(status_code=400, detail="Say something first.")
        session_id = _session(chat_session_id)
        earlier = [{"role": "me" if m.get("sender") == "human" else "myna", "text": m.get("text", "")}
                   for m in chat_history(store, session_id)[-20:]]
        asked = _chat_message("human", text, session_id)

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
            answered = _chat_message("ai", reply, session_id)
            await run_in_threadpool(lambda: _save_chat(store, asked, answered, session_id=session_id))
            yield "done: " + base64.b64encode(json.dumps(answered).encode()).decode() + "\n\n"

        return StreamingResponse(frames(), media_type="text/plain")

    # -- live listening ---------------------------------------------------------------

    @app.websocket("/v4/listen")
    async def listen(websocket: WebSocket, codec: str = "pcm16", sample_rate: int = 16000,
                     gain: float = 0.0, auto_gain: str = ""):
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
        # The Bee's AAC arrives quiet and the bracelet has no mic gain to raise,
        # so its stream is boosted here by default; any stream can ask for it.
        auto = auto_gain.lower() in {"1", "true", "enabled", "on"} if auto_gain else decoder.codec == "aac"
        booster = LiveGain(auto=auto, extra_db=gain)
        elapsed = {"s": 0.0}
        announced = {row["id"] for row in store.browse("conversation", limit=20)}
        lock = asyncio.Lock()

        speakers = LiveSpeakers()
        # Speaker numbers start over on every stream, so each line says which
        # stream it came from; a voice the app has named on this stream keeps
        # that name for the lines still to come.
        stream_key = f"omi-{int(opened * 1000)}"
        named: dict[int, tuple[bool, str | None]] = {}

        async def send_utterance(utt: np.ndarray) -> None:
            duration = len(utt) / omi_stt.RATE
            start, end = elapsed["s"], elapsed["s"] + duration
            elapsed["s"] = end
            loud = level(utt)
            # The same speech check the server uses on clips: a stretch the
            # pause detector let through that holds no real speech (a breath,
            # a rustle, boosted room noise) isn't transcribed, so the
            # recognizer can't "hear" a stray "yeah" in it.
            detect = speech_seconds()
            if detect is not None:
                try:
                    if await run_in_threadpool(detect, loud) < 0.2:
                        stats["no_speech"] = stats.get("no_speech", 0) + 1
                        return
                except Exception:
                    pass  # fails open: transcribe anyway
            # A little recent speech, held in memory only, so the processor and
            # the graphics card can be timed on real speech (placement.py).
            from . import placement

            placement.heard(loud)
            # Transcribe and take the voice print side by side.
            printer = voice_print()
            heard_job = run_in_threadpool(hear, loud)
            print_job = run_in_threadpool(printer, loud[: omi_stt.RATE * 30]) \
                if printer is not None and duration >= LiveSpeakers.SHORTEST else None
            text = (await heard_job).strip()
            voice: list[float] = []
            if print_job is not None:
                try:
                    voice = await print_job
                except Exception:
                    voice = []
            if not text:
                return
            who = speakers.who(voice)
            heard_at = opened + start
            line_id = f"omi-{uuid.uuid4().hex}"
            line = {"text": text, "heardAt": heard_at, "duration": round(duration, 2), "engine": engine_name(),
                    "speakerName": f"Speaker {who + 1}" if speakers.count > 1 else "", "speakerId": who,
                    "context": "omi", "beeId": None, "stream": stream_key}
            if who in named:
                mine, person = named[who]
                line.update({"isUser": mine, "personId": person, "speakerLabelSource": "carried"})
            else:
                # Is this the wearer? The voice (all its sentences on this
                # stream so far) is compared with the wearer's voice profile;
                # only a match is marked as theirs. Nearby voices never are.
                verdict = UNSURE
                try:
                    mine_print = owner_voice.centre()
                    if mine_print is not None:
                        verdict = owner_voice.verdict(speakers.centre_of(who), mine_print)
                        if verdict == UNSURE and voice:
                            verdict = owner_voice.verdict(voice, mine_print)
                except Exception:
                    verdict = UNSURE
                line["voiceMatch"] = verdict
                if verdict == YOU:
                    line.update({"isUser": True, "personId": None, "speakerLabelSource": "auto"})
            await run_in_threadpool(_put, store, "utterance", line_id, line)
            if voice:
                try:
                    keep_print(store, line_id, voice)
                except Exception:
                    pass
            stats["transcribed"] = stats.get("transcribed", 0) + 1
            note("transcribe", f"omi app · {engine_name()}", duration, text, duration)
            async with lock:
                await websocket.send_text(json.dumps([{"id": line_id, "text": text, "speaker": f"SPEAKER_{who:02d}",
                                                       "speaker_id": who, "start": round(start, 2),
                                                       "end": round(end, 2), **label_json(line)}]))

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

        def remember_speaker(control: dict) -> None:
            """The app named a voice on this stream (its labels are saved over
            REST); new lines from that voice carry the name from here on."""
            who = control.get("speaker_id")
            if not isinstance(who, int) or isinstance(who, bool):
                return
            person = control.get("person_id")
            if control.get("assign_type") == "not_a_person" or not person:
                named.pop(who, None)
            elif person == "user":
                named[who] = (True, None)
            elif isinstance(person, str):
                named[who] = (False, person)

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
                    for utt in stream.feed(booster.apply(pcm)):
                        await send_utterance(utt)
                    continue
                text = message.get("text")
                if text:
                    try:
                        control = json.loads(text)
                    except ValueError:
                        control = {}
                    if isinstance(control, dict) and control.get("type") == "speaker_assigned":
                        remember_speaker(control)
                        continue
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


def _uploaded_file(content_type: str, body: bytes) -> bytes:
    """The file in a multipart upload (the app sends one, field "file"), or
    the body itself when it is the file."""
    if "multipart/" not in content_type.lower():
        return body
    from email import policy
    from email.parser import BytesParser

    message = BytesParser(policy=policy.default).parsebytes(
        b"Content-Type: " + content_type.encode("latin-1") + b"\r\n\r\n" + body)
    first = None
    for part in message.iter_parts():
        payload = part.get_payload(decode=True) or b""
        if part.get_param("name", header="content-disposition") == "file":
            return payload
        first = first if first is not None else payload
    if first is None:
        raise HTTPException(status_code=400, detail="No file in the upload.")
    return first


def speech_pieces(samples: np.ndarray, rate: int = 16000, piece_seconds: float = 6.0,
                  most: int = 10) -> list[np.ndarray]:
    """The talking in a recording, quiet gaps taken out, cut into stretches
    long enough for a steady voice print. Under five seconds of talking: none."""
    frame = rate // 50   # 20 ms
    usable = samples[: samples.size - samples.size % frame]
    if usable.size == 0:
        return []
    frames = usable.reshape(-1, frame)
    loudness = np.sqrt(np.mean(frames ** 2, axis=1))
    floor = max(0.002, float(np.percentile(loudness, 90)) * 0.1)
    voiced = frames[loudness >= floor].reshape(-1)
    if voiced.size < rate * 5:
        return []
    size = int(rate * piece_seconds)
    pieces = [voiced[i: i + size] for i in range(0, voiced.size, size)]
    pieces = [p for p in pieces if p.size >= rate * 3] or [voiced]
    return pieces[:most]


class LiveSpeakers:
    """Tells the voices on one live stream apart, sentence by sentence.

    Each sentence's voice print is compared with the voices heard so far on
    this stream: close enough to one of them, it's that speaker (and that
    speaker's print is refined); otherwise it's a new speaker. A sentence too
    short to print reliably goes to whoever spoke last."""

    SHORTEST = 1.0      # seconds of audio below which a print isn't trusted
    SAME = 0.45         # cosine similarity at or above which two prints are one voice

    def __init__(self) -> None:
        self.voices: list[tuple[np.ndarray, int]] = []   # (summed unit prints, how many)
        self.last = 0

    @property
    def count(self) -> int:
        return len(self.voices)

    def centre_of(self, who: int) -> list[float] | None:
        """The average print of one voice heard on this stream."""
        if not 0 <= who < len(self.voices):
            return None
        summed, _ = self.voices[who]
        return list(summed / max(float(np.linalg.norm(summed)), 1e-9))

    def who(self, voice: list[float] | None) -> int:
        if not voice:
            return self.last
        heard = np.asarray(voice, dtype=np.float32)
        size = float(np.linalg.norm(heard))
        if size <= 0:
            return self.last
        heard = heard / size
        best, closest = -1, -1.0
        for index, (summed, _) in enumerate(self.voices):
            centre = summed / max(float(np.linalg.norm(summed)), 1e-9)
            if centre.shape != heard.shape:
                continue
            similarity = float(np.dot(centre, heard))
            if similarity > closest:
                best, closest = index, similarity
        if best >= 0 and closest >= self.SAME:
            summed, many = self.voices[best]
            self.voices[best] = (summed + heard, many + 1)
        else:
            self.voices.append((heard.copy(), 1))
            best = len(self.voices) - 1
        self.last = best
        return best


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
