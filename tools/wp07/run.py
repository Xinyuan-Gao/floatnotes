"""Isolated WP07 selftest, native primary path and distinct process undo."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import sys
import threading


def main():
    root = Path(sys.argv[1]).absolute()
    phase = sys.argv[2] if len(sys.argv) == 3 else "all"
    if phase not in ("all", "primary", "edges", "context", "drop", "todo", "motion") or not str(root).startswith("/tmp/floatnotes-wp07-integration."):
        raise SystemExit("invalid scope")
    bundle = (root / "bundle-id").read_text().strip()
    if not bundle.startswith("com.xy.floatnotes.wp07."):
        raise SystemExit("invalid profile")
    app = root / "repo/dist/悬页.app/Contents/MacOS/FloatNotes"
    env = dict(os.environ, WP07_ROOT=str(root), FLOATNOTES_WP07_BUNDLE=bundle)
    for key, name in {
        "FLOATNOTES_DEFAULT_NOTES_DIRECTORY": "notes",
        "FLOATNOTES_APPEARANCE_DIRECTORY": "appearance",
        "FLOATNOTES_EDGE_TABS_DIRECTORY": "edge-tabs",
        "FLOATNOTES_REVERSIBLE_DIRECTORY": "reversible",
        "FLOATNOTES_AI_KEYCHAIN_TEST_FILE": "test-credentials.json",
    }.items():
        env[key] = str(root / name)

    def profile_clear():
        subprocess.run(["/usr/bin/defaults", "delete", bundle], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, check=False)

    def run(label, *options):
        with (root / f"{label}.log").open("w") as log:
            completed = subprocess.run([str(app), *options], env=env, stdout=log,
                                       stderr=subprocess.STDOUT, timeout=110)
        print(f"{label} exit={completed.returncode}", flush=True)
        if completed.returncode:
            raise SystemExit(completed.returncode)

    if phase == "all":
        run("selftest", "--selftest")
        profile_clear()
        for name in ("notes", "appearance", "edge-tabs", "reversible"):
            source = root / name
            shutil.move(source, root / f"{name}-selftest")
            source.mkdir(mode=0o700)
    if phase == "edges":
        try:
            run("edges", "--wp07-primary", "--wp07-edges")
        finally:
            profile_clear()
        return
    if phase == "context":
        try:
            run("wp08-app-context-native", "--wp08-app-context")
        finally:
            profile_clear()
        return
    if phase == "todo":
        try:
            run("wp10-todo-native", "--wp10-todo")
        finally:
            profile_clear()
        return
    if phase == "motion":
        try:
            run("wp11-motion-native", "--wp11-motion")
        finally:
            profile_clear()
        return

    count = 0

    class Receiver(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            nonlocal count
            raw = self.rfile.read(int(self.headers["Content-Length"]))
            count += 1
            (root / "request.json").write_bytes(raw)
            if phase == "drop":
                (root / f"request-{count}.json").write_bytes(raw)
            (root / "request-count").write_text(str(count))
            response = {"choices": [{"index": 0, "delta": {
                "content": "## 单图事实\n图 1、图 2 的背景一致。\n\n## 推断\n仅报告所见区域。"
            }}]}
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(("data: " + json.dumps(response, ensure_ascii=False) + "\n\ndata: [DONE]\n\n").encode())

    with ThreadingHTTPServer(("127.0.0.1", 0), Receiver) as server:
        env["WP07_PORT"] = str(server.server_port)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            if phase == "drop":
                run("wp09-drop-native", "--wp09-drop")
                run("wp09-undo-native", "--wp09-undo")
            else:
                run("primary", "--wp07-primary")
                run("undo-protect", "--wp07-undo")
            if phase == "drop":
                assert count == 2
                for index in (1, 2):
                    request = (root / f"request-{index}.json").read_bytes()
                    preview = "approved.json" if index == 1 else "approved-2.json"
                    assert request == (root / preview).read_bytes()
                    print(f"request {index} · {len(request)} bytes · SHA-256 {hashlib.sha256(request).hexdigest()}", flush=True)
            else:
                assert count == 1
                request = (root / "request.json").read_bytes()
                assert request == (root / "approved.json").read_bytes()
                print(f"one request · {len(request)} bytes · SHA-256 {hashlib.sha256(request).hexdigest()}", flush=True)
        finally:
            server.shutdown()
            thread.join(timeout=2)
            profile_clear()


if __name__ == "__main__":
    main()
