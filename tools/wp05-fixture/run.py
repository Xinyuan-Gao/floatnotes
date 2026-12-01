"""Run the scoped native fixture and its distinct persistent-Undo process."""
import hashlib
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import sys
import threading
import time


def main():
    root = Path(sys.argv[1]).absolute()
    if not str(root).startswith("/tmp/floatnotes-wp05-selftest."):
        raise SystemExit("invalid fixture root")
    bundle = (root / "bundle-id").read_text().strip()
    if not bundle.startswith("com.xy.floatnotes.wp05."):
        raise SystemExit("invalid fixture bundle")
    executable = root / "repo/dist/悬页.app/Contents/MacOS/FloatNotes"
    env = dict(os.environ, FLOATNOTES_WP05_BUNDLE=bundle, WP05_FIXTURE_ROOT=str(root))
    for key, entry in {
        "FLOATNOTES_DEFAULT_NOTES_DIRECTORY": "notes",
        "FLOATNOTES_REVERSIBLE_DIRECTORY": "reversible",
        "FLOATNOTES_EDGE_TABS_DIRECTORY": "edge-tabs",
        "FLOATNOTES_APPEARANCE_DIRECTORY": "appearance",
        "FLOATNOTES_AI_KEYCHAIN_TEST_FILE": "test-credentials.json",
    }.items():
        env[key] = str(root / entry)
    count = 0
    lock = threading.Lock()

    class Receiver(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            nonlocal count
            raw = self.rfile.read(int(self.headers["Content-Length"]))
            with lock:
                count += 1
                number = count
                (root / f"request-{number}.json").write_bytes(raw)
                temporary = root / "request-count.tmp"
                temporary.write_text(str(number))
                temporary.replace(root / "request-count")
            marker = ["OLD-QUESTION", "NEW-AFTER-REMOVE", "NEW-AFTER-MASK", "EARLY-EOF", "CANCEL-ME", "PROTECT-ME"][number - 1]
            assert marker.encode() in raw
            answer = ["OLD-ANSWER", "REMOVE-ANSWER", "MASK-ANSWER", "PARTIAL-ANSWER", "CANCELLED-ANSWER", "PRIVATE-ANSWER"][number - 1]
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Connection", "close")
            self.end_headers()
            if number >= 5:
                time.sleep(0.35)
            event = "data: " + json.dumps({"choices": [{"index": 0, "delta": {
                "content": f"## 单图可见事实\n图 1 {answer}。图 9 不存在。"
            }}]}, ensure_ascii=False) + "\n\n"
            body = event if number == 4 else event + "data: [DONE]\n\n"
            try:
                self.wfile.write(body.encode())
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Receiver) as server:
        env["WP05_FIXTURE_PORT"] = str(server.server_port)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            for stage in ["fixture", "restart"]:
                with (root / f"{stage}.log").open("w") as log:
                    result = subprocess.run([str(executable), "--wp05-" + stage], env=env,
                                            stdout=log, stderr=subprocess.STDOUT, timeout=60)
                print(f"{stage} exit={result.returncode}")
                if result.returncode:
                    raise SystemExit(result.returncode)
            assert count == 6
            for number in range(1, 7):
                approved = (root / f"approved-{number}.json").read_bytes()
                request = (root / f"request-{number}.json").read_bytes()
                assert approved == request
                print(f"request {number} {len(request)} bytes sha256={hashlib.sha256(request).hexdigest()}")
        finally:
            server.shutdown()
            thread.join(timeout=2)
            subprocess.run(["/usr/bin/defaults", "delete", bundle], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, check=False)


if __name__ == "__main__":
    main()
