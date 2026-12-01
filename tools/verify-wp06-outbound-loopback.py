"""Run only the Swift fixture that links the production AI client and approval gate."""
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import threading


def main():
    binary = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="wp06-network-") as directory:
        root = Path(directory)
        (root / "credentials.json").write_text("{}", encoding="utf-8")
        count = 0

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                nonlocal count
                assert self.path == "/v1/chat/completions"
                body = self.rfile.read(int(self.headers["Content-Length"]))
                count += 1
                (root / "actual.json").write_bytes(body)
                (root / "request-count").write_text(str(count), encoding="utf-8")
                response = (
                    'data: {"choices":[{"index":0,"delta":{"content":"WP06 synthetic response"}}]}\n\n'
                    'data: [DONE]\n\n'
                ).encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Content-Length", str(len(response)))
                self.end_headers()
                self.wfile.write(response)

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                subprocess.run([str(binary)], env=os.environ | {
                    "WP06_OUTBOUND_SCRATCH": directory,
                    "WP06_OUTBOUND_PORT": str(server.server_port),
                    "FLOATNOTES_AI_KEYCHAIN_TEST_FILE": str(root / "credentials.json"),
                }, check=True, timeout=30)
                assert count == 1, f"Expected exactly one request, got {count}"
            finally:
                server.shutdown()
                thread.join(timeout=3)


if __name__ == "__main__":
    main()
