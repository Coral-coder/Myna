"""A short test of the writing model on this PC, run by the server itself.

Once after each change of writing model (and on the Models page's button),
the server writes up one fixed, made-up conversation with the real prompt and
keeps what llama-server reports about it: how fast it read the transcript,
how fast it wrote, how long the whole note took, and whether it stuck to what
was said. The conversation has a trap in it: someone nearby gives themselves
a chore, which must not become the wearer's to-do.

Nothing here is an estimate: every number is from this PC's own run.
"""

from __future__ import annotations

import time

from . import conversations, engines

# (speaker, words). "You" is the wearer. One to-do is theirs; the nearby
# voice's chore is not.
TEST = (
    ("You", "Okay so the plumber said he can come Thursday morning to look at the water heater."),
    ("Nearby voice A", "Did he say how much it would cost?"),
    ("You", "He said around two hundred for the visit, and more if it needs a new valve."),
    ("Nearby voice A", "That's fine. I'll pick up the dry cleaning on the way home tonight."),
    ("You", "I'll text him tonight to confirm Thursday at nine."),
    ("Nearby voice A", "Do you want me to move the boxes out of the garage first?"),
    ("You", "Yeah, that would help, he needs to get to the back wall."),
    ("Nearby voice A", "Okay, I'll do it Wednesday after work."),
    ("You", "Also the bingo night got moved, it's still Thursday but at seven now."),
    ("Nearby voice A", "Got it, I'll tell my sister."),
)
MINE = ("text the plumber",)              # what the wearer committed to
NOT_MINE = ("dry cleaning", "boxes", "sister")   # other people's chores
KEY = "writer-test"


def _transcript() -> tuple[str, int]:
    lines = [f"[20:{index:02d}] {who}: {words}" for index, (who, words) in enumerate(TEST)]
    return "\n".join(lines), sum(len(words.split()) for _, words in TEST)


def run(writer, now: float | None = None) -> dict:
    """Write the test note with `writer` (a LlamaWriter) and keep the result."""
    now = now or time.time()
    text, words = _transcript()
    instructions = (conversations.STRUCTURE.replace("CATEGORY_LIST", ", ".join(conversations.CATEGORIES))
                    .replace("DENSITY", conversations.density(words))
                    .replace("SPEAKER_RULES", conversations.speaker_rules(True)))
    prompt = ("The conversation took place on Tuesday 08 December 2026 from 20:00 to 20:09.\n\n"
              f"TRANSCRIPT:\n{text}\n\nJSON:")
    started = time.time()
    raw = writer.generate(instructions, prompt, 1600)
    took = time.time() - started
    timings = dict(getattr(writer, "last_timings", None) or {})
    note = conversations._json(raw)
    mine = conversations._owners(text, True)
    kept, made_up, others = [], [], []
    for item in note.get("action_items") or []:
        if not isinstance(item, dict):
            continue
        description = str(item.get("description") or "").strip()
        if str(item.get("said_by") or "you").strip().lower() not in {"you", "owner", "me"}:
            continue
        if not conversations.grounded(str(item.get("quote") or ""), mine):
            made_up.append(description)
            continue
        kept.append(description)
        if any(word in description.lower() for word in NOT_MINE):
            others.append(description)
    found_mine = any(any(word in item.lower() for word in ("text", "confirm", "plumber")) for item in kept)
    result = {
        "model": getattr(writer, "name", ""),
        "device": getattr(writer, "running_on", "") or "",
        "at": now,
        "seconds": round(took, 1),
        "words": words,
        "reading": round(float(timings.get("prompt_per_second") or 0), 1),
        "writing": round(float(timings.get("predicted_per_second") or 0), 1),
        "prompt_tokens": int(timings.get("prompt_n") or 0),
        "answer_tokens": int(timings.get("predicted_n") or 0),
        "json_ok": bool(note),
        "kept": kept,
        "thrown_out": made_up,            # written as the wearer's but never said by them
        "others_taken": others,           # another person's chore kept as the wearer's
        "found_mine": found_mine,
    }
    engines.speeds.note(KEY, getattr(writer, "_file", "") or result["model"], result)
    return result


def last(model_file: str) -> dict:
    return (engines.speeds.get(KEY) or {}).get(model_file) or {}


def due(model_file: str) -> bool:
    return bool(model_file) and not last(model_file)


def line(result: dict) -> str:
    """One plain line for the Models page and the phone."""
    if not result:
        return ""
    chip = {"gpu": "graphics card", "shared": "graphics card and memory", "cpu": "processor"}.get(
        result.get("device", ""), result.get("device", "") or "this PC")
    when = time.strftime("%b %d, %I:%M %p", time.localtime(result.get("at") or 0))
    if not result.get("json_ok"):
        return f"Writer test on {when}: the model's answer couldn't be read as a note ({result.get('seconds')} s)."
    stuck = ("kept to what was said" if not result.get("others_taken") and result.get("found_mine")
             else "missed your to-do" if not result.get("found_mine") else "took someone else's chore as yours")
    return (f"Writer test on {when}, {chip}: read the transcript at {result.get('reading')} tokens/s, "
            f"wrote at {result.get('writing')} tokens/s; a {result.get('words')}-word conversation took "
            f"{result.get('seconds')} s to write up; {stuck}.")
