"""Knowing the wearer's own voice, so only their own words count as theirs.

A wearable microphone hears everyone near it. Without knowing which voice is
the wearer's, every write-up guessed that the lines were theirs, and other
people's plans and chores became the wearer's to-dos. This keeps a voice
profile of the wearer (a handful of voice prints) and answers, for a voice
heard on the live stream, "is this the wearer?":

- "you": the voice matches the profile,
- "other": the voice clearly isn't the wearer (someone nearby),
- "": can't tell (no profile yet, or the voice sits in between).

The profile is learned from the Omi app's own "teach your voice" recording
(POST /v3/upload-audio) and from lines the wearer labels as "you" in the app.
A line labelled as someone else takes that line's print back out.

Every line heard on the live stream keeps its voice print (in the store's
vectors table, kind "voice", not synced to the phone), so a label given later
can teach the profile, and a write-up can decide per voice rather than per
sentence.
"""

from __future__ import annotations

import json
import time
from typing import Iterable

import numpy as np

from .store import Store

META_KEY = "owner_voice"
VECTOR_KIND = "voice"
IS_YOU = 0.5        # cosine similarity at or above which a voice is the wearer's
NOT_YOU = 0.3       # below this it is someone else; in between, can't tell
CLOSE_ENOUGH = 0.35 # the closest voice in a recording, at least this close...
MARGIN = 0.15       # ...and this much closer than any other voice, is the wearer's
MOST_SAMPLES = 60   # prints kept in the profile; the oldest labelled ones go first

YOU, OTHER, UNSURE = "you", "other", ""


def _unit(vector: Iterable[float] | None) -> np.ndarray | None:
    if vector is None:
        return None
    heard = np.asarray(list(vector), dtype=np.float32)
    if heard.size == 0 or not np.all(np.isfinite(heard)):
        return None
    size = float(np.linalg.norm(heard))
    return heard / size if size > 0 else None


class OwnerVoice:
    """The wearer's voice profile, kept in the store's meta table."""

    def __init__(self, store: Store) -> None:
        self.store = store

    # -- the stored profile ---------------------------------------------------------

    def _load(self) -> list[dict]:
        raw = self.store.get_meta(META_KEY, "")
        if not raw:
            return []
        try:
            data = json.loads(raw)
        except ValueError:
            return []
        samples = data.get("samples") if isinstance(data, dict) else None
        return [s for s in samples or [] if isinstance(s, dict) and isinstance(s.get("vec"), list)]

    def _save(self, samples: list[dict]) -> None:
        if not samples:
            self.store.delete_meta(META_KEY)
            return
        # Enrolment samples stay; labelled ones are dropped oldest first.
        enrolled = [s for s in samples if s.get("source") == "enroll"]
        labelled = [s for s in samples if s.get("source") != "enroll"]
        keep = enrolled[-MOST_SAMPLES:] + labelled[-max(0, MOST_SAMPLES - len(enrolled)):]
        self.store.set_meta(META_KEY, json.dumps({"samples": keep, "updatedAt": time.time()}))

    def centre(self) -> np.ndarray | None:
        """The profile's average voice print, or None without a profile."""
        vectors = [_unit(s["vec"]) for s in self._load()]
        vectors = [v for v in vectors if v is not None]
        if not vectors:
            return None
        shapes = {v.shape for v in vectors}
        if len(shapes) > 1:   # a different voice model was used for some; keep the newest kind
            newest = vectors[-1].shape
            vectors = [v for v in vectors if v.shape == newest]
        return _unit(np.sum(vectors, axis=0))

    def has_profile(self) -> bool:
        return self.centre() is not None

    def count(self) -> int:
        return len(self._load())

    # -- learning --------------------------------------------------------------------

    def enroll(self, prints: list[list[float]]) -> int:
        """A fresh "teach your voice" recording: replaces the earlier recording's
        prints (labels from the app stay). Returns how many prints were kept."""
        fresh = [{"vec": [round(float(x), 5) for x in v], "source": "enroll", "at": time.time()}
                 for v in prints if _unit(v) is not None]
        if not fresh:
            return 0
        kept = [s for s in self._load() if s.get("source") != "enroll"]
        self._save(fresh + kept)
        return len(fresh)

    def learn(self, line_id: str, vector: list[float] | None) -> bool:
        """A line the wearer said is theirs: its print joins the profile."""
        if _unit(vector) is None:
            return False
        samples = [s for s in self._load() if s.get("line") != line_id]
        samples.append({"vec": [round(float(x), 5) for x in vector], "source": "label", "line": line_id,
                        "at": time.time()})
        self._save(samples)
        return True

    def unlearn(self, line_ids: Iterable[str]) -> int:
        """Lines the wearer said aren't theirs: their prints leave the profile."""
        drop = set(line_ids)
        samples = self._load()
        kept = [s for s in samples if s.get("line") not in drop]
        if len(kept) != len(samples):
            self._save(kept)
        return len(samples) - len(kept)

    def forget(self) -> None:
        self.store.delete_meta(META_KEY)

    # -- deciding ------------------------------------------------------------------

    def similarity(self, vector: Iterable[float] | None, centre: np.ndarray | None = None) -> float | None:
        mine = centre if centre is not None else self.centre()
        heard = _unit(vector)
        if mine is None or heard is None or heard.shape != mine.shape:
            return None
        return float(np.dot(mine, heard))

    def verdict(self, vector: Iterable[float] | None, centre: np.ndarray | None = None) -> str:
        """YOU, OTHER or UNSURE for one voice print."""
        score = self.similarity(vector, centre)
        if score is None:
            return UNSURE
        if score >= IS_YOU:
            return YOU
        if score < NOT_YOU:
            return OTHER
        return UNSURE


# -- the line prints ----------------------------------------------------------------

def keep_print(store: Store, line_id: str, vector: list[float] | None) -> None:
    if _unit(vector) is not None:
        store.put_vector(VECTOR_KIND, line_id, [float(x) for x in vector], time.time())


def print_of_line(store: Store, line_id: str) -> list[float] | None:
    return store.get_vector(VECTOR_KIND, line_id)


def voice_groups(lines: list[dict]) -> dict[tuple, list[dict]]:
    """The lines grouped by voice: the live stream they came from and the
    speaker number on it (numbers start over on every stream)."""
    groups: dict[tuple, list[dict]] = {}
    for line in lines:
        who = line.get("speakerId")
        if not isinstance(who, int) or isinstance(who, bool) or not line.get("stream"):
            continue
        groups.setdefault((line["stream"], who), []).append(line)
    return groups


def decide_lines(store: Store, lines: list[dict]) -> dict[str, str]:
    """For each line id, who said it as far as the voice can tell:
    YOU, OTHER or UNSURE. A label the wearer gave wins; otherwise each voice
    (all its lines' prints together, steadier than one sentence) is compared
    with the profile, and a line on its own falls back to its own print or the
    verdict made while it was heard."""
    owner = OwnerVoice(store)
    centre = owner.centre()
    out: dict[str, str] = {}
    group_verdict: dict[tuple, str] = {}
    if centre is not None:
        scores: dict[tuple, float] = {}
        for key, members in voice_groups(lines).items():
            prints = [_unit(print_of_line(store, str(m["id"]))) for m in members if m.get("id")]
            prints = [p for p in prints if p is not None and p.shape == centre.shape]
            if prints:
                score = owner.similarity(np.sum(prints, axis=0), centre)
                if score is not None:
                    scores[key] = score
                    group_verdict[key] = owner.verdict(np.sum(prints, axis=0), centre)
        # The profile may come from another microphone (the phone, the Omi)
        # than this recording's (the Bee), which lowers every score a little.
        # When no voice clearly matches, the voice that comes closest, by a
        # clear margin over every other voice, is still the wearer's.
        if scores and YOU not in group_verdict.values():
            ranked = sorted(scores.items(), key=lambda kv: -kv[1])
            best_key, best = ranked[0]
            runner_up = ranked[1][1] if len(ranked) > 1 else NOT_YOU - MARGIN
            if best >= CLOSE_ENOUGH and best - runner_up >= MARGIN:
                group_verdict[best_key] = YOU
    for line in lines:
        line_id = str(line.get("id") or "")
        if line.get("isUser"):
            out[line_id] = YOU
            continue
        if line.get("personId"):
            out[line_id] = OTHER
            continue
        key = (line.get("stream"), line.get("speakerId"))
        verdict = group_verdict.get(key, UNSURE) if key[0] else UNSURE
        if verdict == UNSURE and centre is not None and line_id:
            own = print_of_line(store, line_id)
            if own is not None:
                verdict = owner.verdict(own, centre)
        if verdict == UNSURE:
            verdict = line.get("voiceMatch") or UNSURE
        out[line_id] = verdict
    return out


def speaker_tags(store: Store | None, lines: list[dict], names: dict[str, str]) -> tuple[list[str], bool]:
    """A spoken-by tag for every line, for the write-up's transcript, and
    whether the wearer's voice is known at all.

    "You" for the wearer; a person's name when one was given; "Nearby voice A",
    "Nearby voice B"... for other voices; "Unclear voice" where the profile
    can't tell. Without a profile, only labels are used, and other voices
    are told apart as "Voice A", "Voice B"..., never assumed to be the wearer.
    """
    known = store is not None and OwnerVoice(store).has_profile()
    verdicts = decide_lines(store, lines) if store is not None else {}
    letters: dict[tuple, str] = {}
    several = len({(l.get("stream"), l.get("speakerId")) for l in lines
                   if l.get("stream") and isinstance(l.get("speakerId"), int)}) > 1
    tags: list[str] = []
    for line in lines:
        line_id = str(line.get("id") or "")
        person = line.get("personId")
        if line.get("isUser"):
            tags.append("You")
            continue
        if person and names.get(person):
            tags.append(names[person])
            continue
        named = str(line.get("speakerName") or names.get(line.get("speaker", ""), "") or "")
        if named and not named.lower().startswith("speaker "):
            tags.append(named)   # a real name from an older source (Bee's cloud, the old app)
            continue
        verdict = verdicts.get(line_id, UNSURE)
        key = (line.get("stream"), line.get("speakerId"))
        if verdict == YOU:
            tags.append("You")
        elif verdict == OTHER or (not known and several and key[0]):
            if key not in letters:
                letters[key] = chr(ord("A") + len(letters) % 26)
            tags.append(("Nearby voice " if known else "Voice ") + letters[key])
        elif known:
            tags.append("Unclear voice")
        else:
            tags.append("")
    return tags, known
