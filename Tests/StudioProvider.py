"""Exercise both provider routes against a loopback-only, stateless model."""
import json
import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer


class Provider(BaseHTTPRequestHandler):
    requests = 0

    def do_POST(self):
        size = int(self.headers["Content-Length"])
        body = json.loads(self.rfile.read(size))
        assert self.path == "/v1/chat/completions"
        assert self.headers.get("authorization") == "Bearer local-fixture"
        assert body["model"] == "example" and body["stream"] is False
        assert "tools" not in body and [v["role"] for v in body["messages"]] == ["system", "user"]
        assert body["messages"][1]["content"] == "Spring?"
        Provider.requests += 1
        data = json.dumps({"choices": [{"message": {"content": "Ready"}}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


with HTTPServer(("127.0.0.1", 0), Provider) as server:
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        env = {**os.environ, "PERSONOS_STUDIO_PROVIDER": str(server.server_port)}
        subprocess.run([sys.argv[1]], env=env, check=True, timeout=110)
        assert Provider.requests == 2
    finally:
        server.shutdown()
        thread.join()
