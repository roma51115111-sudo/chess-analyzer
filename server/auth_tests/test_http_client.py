"""Настоящий HTTP-клиент против локального сервера."""
import gzip
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

pytest.importorskip("requests")

from auth.links import HttpError, RequestsHttpClient  # noqa: E402


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, status, body, headers=()):
        self.send_response(status)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        p = self.path
        if p == "/ok":
            self._send(200, b'{"a":1}')
        elif p == "/gzip":
            self._send(200, gzip.compress(b'{"a":1}'), [("Content-Encoding", "gzip")])
        elif p == "/exact":
            self._send(200, b"x" * 1000)
        elif p == "/big":
            self._send(200, b"x" * 1001)
        elif p == "/bomb":
            self._send(200, gzip.compress(b"x" * 5_000_000), [("Content-Encoding", "gzip")])
        elif p == "/redirect":
            self._send(302, b"", [("Location", "/ok")])
        elif p == "/slow":
            time.sleep(1.0)
        elif p == "/drip":
            self.send_response(200)
            self.send_header("Content-Length", "100")
            self.end_headers()
            try:
                for _ in range(30):
                    self.wfile.write(b"x")
                    self.wfile.flush()
                    time.sleep(0.1)
            except OSError:
                pass


@pytest.fixture(scope="module")
def base():
    srv = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{srv.server_address[1]}"
    srv.shutdown()


def client():
    return RequestsHttpClient(timeout=0.5, max_bytes=1000)


def test_ok_gzip_limit_and_redirect(base):
    assert client().request("GET", base + "/ok", {}).body == b'{"a":1}'
    assert client().request("GET", base + "/gzip", {}).body == b'{"a":1}'
    assert len(client().request("GET", base + "/exact", {}).body) == 1000
    assert client().request("GET", base + "/redirect", {}).status == 302  # не идём по Location
    for path in ("/big", "/bomb"):
        with pytest.raises(HttpError, match="too_large"):
            client().request("GET", base + path, {})


@pytest.mark.parametrize("path", ["/slow", "/drip"])
def test_timeouts(base, path):
    start = time.monotonic()
    with pytest.raises(HttpError):
        client().request("GET", base + path, {})
    assert time.monotonic() - start < 1.0


def test_network_error_text_has_no_url_or_token():
    with pytest.raises(HttpError) as ei:
        client().request("GET", "http://127.0.0.1:1/secretnick", {"Authorization": "Bearer secret"})
    assert "secret" not in str(ei.value) and ei.value.__cause__ is None
