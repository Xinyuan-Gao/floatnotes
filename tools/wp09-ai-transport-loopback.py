"""Exercise the approved request against a loopback endpoint and read-only legacy credentials."""

from hashlib import sha256
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile
import threading


def run(binary: Path, mode: str):
    recorded = []
    with tempfile.TemporaryDirectory(prefix="wp09-ai-wire-") as tmp:
        root = Path(tmp)
        credential = root / "credentials.json"

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                recorded.append((self.path, body, self.headers.get("Authorization") == "Bearer wp09-synthetic-credential"))
                if self.path == "/redirect/chat/completions":
                    data = b""
                    self.send_response(307)
                    self.send_header("Location", "/unreviewed/chat/completions")
                else:
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    data = json.dumps({"choices": [{"index": 0, "message": {"content": "approved fixture response"},
                                                   "finish_reason": "stop"}]}).encode()
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            origin = f"http://127.0.0.1:{server.server_port}"
            credential.write_text(json.dumps({origin: "wp09-synthetic-credential"}), encoding="utf-8")
            credential.chmod(0o600)
            before = (credential.read_bytes(), credential.stat().st_ino, credential.stat().st_mtime_ns)
            try:
                executed = subprocess.run([str(binary)], check=False, capture_output=True, text=True, timeout=15, env=os.environ | {
                    "WP09_TRANSPORT_ROOT": tmp, "WP09_TRANSPORT_URL": origin + "/" + mode,
                    "FLOATNOTES_AI_KEYCHAIN_TEST_FILE": str(credential),
                })
            finally:
                server.shutdown()
                worker.join(timeout=2)
        after = (credential.read_bytes(), credential.stat().st_ino, credential.stat().st_mtime_ns)
        approved = (root / "approved.json").read_bytes()
        checks = {
            "exit": executed.returncode == 0,
            "approved-endpoint-only": [x[0] for x in recorded] == [f"/{mode}/chat/completions"],
            "exact-bytes": bool(recorded) and all(x[1] == approved for x in recorded),
            "legacy-authorized": bool(recorded) and all(x[2] for x in recorded),
            "credential-unchanged": after == before,
            "response": ("same-origin redirect refused" if mode == "redirect" else "approved response received") in executed.stdout,
        }
        wire = sha256(recorded[0][1]).hexdigest() if recorded else "none"
        print(f"{mode}: {checks}; POST paths {[x[0] for x in recorded]}; approved SHA-256 {sha256(approved).hexdigest()}; wire SHA-256 {wire}")
        if executed.stderr:
            print(executed.stderr)
        return all(checks.values())


if __name__ == "__main__":
    outcomes = [run(Path(sys.argv[1]).resolve(), mode) for mode in ("normal", "redirect")]
    raise SystemExit(0 if all(outcomes) else 1)
