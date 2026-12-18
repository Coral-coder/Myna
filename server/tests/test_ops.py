import json
import threading

import numpy as np
from fastapi.testclient import TestClient

from myna_server import ops
from myna_server.app import create_app
from myna_server.config import Config

AUTH = {"Authorization": "Bearer secret-token"}
SECRET_WORDS = "the launch code is pineapple"


class FakeTranscriber:
    name = "fake-stt"

    def transcribe(self, samples):
        return SECRET_WORDS


class FakeWriter:
    name = "fake-llm"

    def generate(self, instructions, prompt, max_tokens):
        return SECRET_WORDS


def make():
    app = create_app(Config(token="secret-token", simple_mode=False), FakeTranscriber(), FakeWriter())
    return app, TestClient(app)


def test_tracker_times_jobs_and_keeps_no_content():
    tracker = ops.Tracker(keep=3)
    with tracker.job("generate", "Writer model", "m1"):
        running = tracker.snapshot()["running"]
        assert [j["label"] for j in running] == ["Writer model"] and running[0]["elapsed"] >= 0
    try:
        with tracker.job("transcribe", "Speech to text", "m2"):
            raise RuntimeError("boom")
    except RuntimeError:
        pass
    snap = tracker.snapshot()
    assert snap["running"] == []
    assert [(j["kind"], j["ok"]) for j in snap["recent"]] == [("transcribe", False), ("generate", True)]
    assert all(j["seconds"] >= 0 for j in snap["recent"])
    for i in range(5):
        with tracker.job("embed", f"e{i}"):
            pass
    assert len(tracker.snapshot()["recent"]) == 3  # a ring buffer, not a growing list
    assert tracker.snapshot()["counts"] == {"generate": 1, "transcribe": 1, "embed": 5}


def test_tracker_wrap_streams_queue_and_threads():
    tracker = ops.Tracker()
    writer = FakeWriter()
    tracker.wrap(writer, "generate", "generate", "Writer model")
    tracker.wrap(writer, "generate", "generate", "Again")  # never wrapped twice
    assert writer.generate("a", "b", 1) == SECRET_WORDS
    (job,) = tracker.snapshot()["recent"]
    assert job["label"] == "Writer model" and job["model"] == "fake-llm"
    tracker.wrap(None, "generate", "generate", "x")  # a missing model is fine

    stream = tracker.stream_open("omi-app", "opus")
    tracker.stream_audio(stream, 1.5)
    assert tracker.snapshot()["streams"][0]["audio_seconds"] == 1.5
    tracker.stream_close(stream)
    assert tracker.snapshot()["streams"] == [] and tracker.snapshot()["audio_seconds"] == 1.5

    tracker.queued(1)
    tracker.queued(-1)
    tracker.queued(-1)
    assert tracker.snapshot()["queued"] == 0

    def work():
        for _ in range(200):
            with tracker.job("generate", "w"):
                pass

    threads = [threading.Thread(target=work) for _ in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert tracker.snapshot()["counts"]["generate"] == 801


def test_system_stats_reports_real_figures_or_none():
    stats = ops.system_stats()
    for key in ("cpu_percent", "cpu_count", "memory_used_mb", "memory_total_mb", "disk_free_gb", "processes", "gpus"):
        assert key in stats
    assert stats["memory_total_mb"] is None or stats["memory_total_mb"] > 0
    assert any(p["pid"] for p in stats["processes"]) or ops.psutil is None


def test_dashboard_needs_pairing():
    _, client = make()
    assert client.get("/ops").status_code == 401
    assert client.get("/ops/stats.json").status_code == 401
    page = client.get("/ops", headers=AUTH)
    assert page.status_code == 200 and "/ops/stats.json" in page.text and 'href="/data"' in page.text


def test_dashboard_shows_model_work_but_never_what_was_said():
    app, client = make()
    client.post("/v1/generate", json={"instructions": "i", "prompt": SECRET_WORDS, "max_tokens": 5}, headers=AUTH)
    with client.websocket_connect("/v4/listen?codec=pcm16&sample_rate=16000", headers=AUTH) as ws:
        tone = (np.sin(np.linspace(0, 2 * np.pi * 220, 16000)) * 0.3 * 32767).astype("<i2").tobytes()
        ws.send_bytes(tone)
        body = client.get("/ops/stats.json", headers=AUTH).json()
        assert body["jobs"]["streams"] and body["jobs"]["streams"][0]["audio_seconds"] >= 1.0
    body = client.get("/ops/stats.json", headers=AUTH).json()
    assert {"version", "uptime_seconds", "jobs", "models", "system"} <= set(body)
    assert body["models"]["transcriber"] == "fake-stt" and body["models"]["writer"] == "fake-llm"
    kinds = {(j["kind"], j["model"]) for j in body["jobs"]["recent"]}
    assert ("generate", "fake-llm") in kinds
    for key in ("cpu_percent", "memory_total_mb", "processes", "gpus"):
        assert key in body["system"]
    text = json.dumps(body)
    assert "pineapple" not in text and SECRET_WORDS not in text
    for field in ('"text"', '"transcript"', '"events"', '"conversation"', '"memories"'):
        assert field not in text
