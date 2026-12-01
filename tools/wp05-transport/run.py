"""Drive the isolated production transport using synthetic loopback SSE/JSON only."""
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile
import threading
import time


def event(content=None, finish=None, index=0, sep="\n\n"):
    choice = {"index": index}
    if content is not None:
        choice["delta"] = {"content": content}
    if finish is not None:
        choice["finish_reason"] = finish
    return ("data: " + json.dumps({"choices": [choice]}) + sep).encode()


def main():
    binary = Path(sys.argv[1]).resolve()
    proof = Path(sys.argv[2]).resolve() if len(sys.argv) == 3 else None
    with tempfile.TemporaryDirectory(prefix="wp05-transport-") as directory:
        root = Path(directory)
        credentials = root / "credentials.json"
        credentials.write_text("{}", encoding="utf8")
        credentials.chmod(0o600)
        recorded = []
        done = b"data: [DONE]\n\n"
        partial = event("kept")

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                assert self.path == "/v1/chat/completions"
                body = self.rfile.read(int(self.headers["Content-Length"]))
                message = json.loads(body)["messages"][0]["content"]
                label = message[0]["text"] if isinstance(message, list) else message
                (root / f"wire-{label}.json").write_bytes(body)
                recorded.append(label)
                (root / "count.txt").write_text(str(len(recorded)), encoding="utf8")
                payloads = {
                    "DONE_CRLF": b": comment\r\n\r\n" + event("sp", sep="\r\n\r\n") + event("lit", sep="\r\n\r\n") + b"data: [DONE]\r\n\r\n",
                    "FINISH_STOP": event("complete", finish="stop"),
                    "TRUNCATED": partial,
                    "NO_BLANK_TERMINAL": partial + b"data: [DONE]\n",
                    "TRUNCATED_EVENT": partial + event("DO_NOT_DISPATCH", sep="\n"),
                    "HTTP_LENGTH_TRUNCATED": partial,
                    "LENGTH_FINISH": event("partial", finish="length") + done,
                    "FILTERED_FINISH": event("partial", finish="content_filter") + done,
                    "CHOICE_ONE_STOP": partial + event(finish="stop", index=1),
                    "INVALID_UTF8": partial + event("BAD_UTF_8").replace(b"BAD_UTF_8", bytes([255])) + done,
                    "CANCEL": event("first") + event("LATE") + done,
                }
                mime = "text/event-stream"
                if label in ("JSON_FALLBACK", "JSON_LENGTH"):
                    finished = label == "JSON_FALLBACK"
                    mime = "application/json"
                    payload = json.dumps({"choices": [{
                        "index": 0,
                        "message": {"content": "json" if finished else "partial"},
                        "finish_reason": "stop" if finished else "length"
                    }]}).encode()
                else:
                    payload = payloads.get(label, event(f"received {label}") + done)
                self.send_response(200)
                self.send_header("Content-Type", mime)
                self.send_header("Content-Length", str(len(payload) + (500 if label == "HTTP_LENGTH_TRUNCATED" else 0)))
                self.end_headers()
                try:
                    if label == "CANCEL":
                        size = len(event("first"))
                        self.wfile.write(payload[:size])
                        self.wfile.flush()
                        time.sleep(0.3)
                        self.wfile.write(payload[size:])
                    else:
                        self.wfile.write(payload)
                except (BrokenPipeError, ConnectionResetError):
                    pass

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                subprocess.run([str(binary)], env=os.environ | {
                    "WP05_TRANSPORT_ROOT": directory,
                    "WP05_TRANSPORT_PORT": str(server.server_port),
                    "FLOATNOTES_AI_KEYCHAIN_TEST_FILE": str(credentials),
                }, check=True, timeout=35)
                expected = [
                    *(f"ORDER_{index}" for index in range(1, 5)), "DONE_CRLF", "FINISH_STOP", "JSON_FALLBACK",
                    "TRUNCATED", "NO_BLANK_TERMINAL", "TRUNCATED_EVENT", "HTTP_LENGTH_TRUNCATED", "LENGTH_FINISH",
                    "FILTERED_FINISH", "CHOICE_ONE_STOP", "INVALID_UTF8", "JSON_LENGTH", "CANCEL",
                ]
                assert recorded == expected, recorded
                print(f"Loopback captured {len(recorded)} approved one-shot requests in order")
            finally:
                server.shutdown()
                worker.join(timeout=3)
                if proof:
                    proof.mkdir(parents=True, exist_ok=True)
                    (proof / "request-labels.json").write_text(json.dumps(recorded, indent=2) + "\n", encoding="utf8")
                    for path in sorted(root.glob("*.json")):
                        if path != credentials:
                            (proof / path.name).write_bytes(path.read_bytes())


if __name__ == "__main__":
    main()
