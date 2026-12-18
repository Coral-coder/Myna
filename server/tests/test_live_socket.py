"""The live audio socket through a real uvicorn server, the way it runs on the
home computer. TestClient talks to the app directly and never shows whether
uvicorn itself can upgrade to a WebSocket; without a WebSocket library it
answers /v4/listen with a 404 and the Omi app hears nothing back."""

import json
import socket
import threading
import time

import numpy as np
import pytest
import uvicorn

from myna_server.app import create_app
from myna_server.config import Config

from test_omi_api import FakeTranscriber, FakeWriter, speech_and_silence

def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@pytest.fixture
def served():
    app = create_app(Config(token="secret-token", simple_mode=False), FakeTranscriber(), FakeWriter())
    app.state.save_config = False
    port = _free_port()
    server = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_level="warning"))
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    for _ in range(100):
        if server.started:
            break
        time.sleep(0.05)
    assert server.started
    yield port
    server.should_exit = True
    thread.join(timeout=5)


def test_uvicorn_can_serve_websockets():
    # The same check uvicorn makes at start-up ("auto" picks websockets, then wsproto).
    from uvicorn.config import Config as UvicornConfig

    config = UvicornConfig(app=lambda scope, receive, send: None)
    config.load()
    assert config.ws_protocol_class is not None, "no WebSocket library: the live audio socket would 404"


def test_live_audio_socket_transcribes_through_uvicorn(served):
    websockets_client = pytest.importorskip("websockets.sync.client")
    url = f"ws://127.0.0.1:{served}/v4/listen?codec=pcm16&sample_rate=16000"
    samples = (np.clip(speech_and_silence(), -1, 1) * 32767).astype("<i2").tobytes()
    with websockets_client.connect(url, additional_headers={"Authorization": "Bearer secret-token"}) as ws:
        for start in range(0, len(samples), 3200):
            ws.send(samples[start:start + 3200])
        segments = json.loads(ws.recv(timeout=10))
    assert segments and segments[0]["text"].startswith("heard ")


def test_live_audio_socket_refuses_a_wrong_token(served):
    websockets_client = pytest.importorskip("websockets.sync.client")
    url = f"ws://127.0.0.1:{served}/v4/listen?codec=pcm16&sample_rate=16000"
    with pytest.raises(Exception):
        with websockets_client.connect(url, additional_headers={"Authorization": "Bearer wrong"}) as ws:
            ws.recv(timeout=5)
