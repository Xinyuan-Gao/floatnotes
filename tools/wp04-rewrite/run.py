"""Build and run the production preparation handlers in two isolated app processes."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import threading
from time import sleep
from uuid import uuid4

repo = Path(__file__).resolve().parents[2]
root = Path(tempfile.mkdtemp(prefix="wp04-rewrite.", dir="/tmp"))
print(f"WP04 rewrite evidence directory: {root}", flush=True)
domain = "com.xuanpage.wp04.rewrite." + uuid4().hex
app = root / "WP04 Fixture.app"
bundle = app / "Contents/MacOS"
bundle.mkdir(parents=True)
source = root / "src"
source.mkdir()
shutil.copy2(repo / "Package.swift", source)
shutil.copytree(repo / "Sources", source / "Sources")
fixture_sources = source / "Sources/FloatNotes"
shutil.copy2(Path(__file__).with_name("Fixture.swift"), fixture_sources / "WP04RewriteFixture.swift")
(fixture_sources / "main.swift").write_text(
    '''import AppKit
let environment = ProcessInfo.processInfo.environment
guard let root = try? MainActor.assumeIsolated({ try WP04RewriteFixture.scope() }),
      let domain = environment["WP04_REWRITE_BUNDLE"] else { exit(90) }
let sentry = UUID().uuidString
UserDefaults.standard.set(sentry, forKey: "wp04RewriteIsolationSentry")
guard UserDefaults.standard.persistentDomain(forName: domain)?["wp04RewriteIsolationSentry"] as? String == sentry
else { exit(91) }
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
MainActor.assumeIsolated { WP04RewriteFixture.launch() }
app.run()
''', encoding="utf-8"
)
plist = plistlib.loads((repo / "Info.plist").read_bytes())
plist["CFBundleIdentifier"] = domain
(app / "Contents/Info.plist").write_bytes(plistlib.dumps(plist))
subprocess.run(["shasum", "-a", "256", str(fixture_sources / "TeleprompterPreparation.swift")],
               check=True, stdout=(root / "source.sha256").open("w"))
with (root / "build.log").open("w") as log:
    subprocess.run(["swift", "build", "-c", "release", "-Xswiftc", "-strict-concurrency=complete"],
                   cwd=source, stdout=log, stderr=subprocess.STDOUT, check=True)
bin_path = subprocess.check_output(["swift", "build", "-c", "release", "--show-bin-path"], cwd=source, text=True).strip()
binary = bundle / "FloatNotes"
shutil.copy2(Path(bin_path) / "FloatNotes", binary)
subprocess.run(["codesign", "--force", "--deep", "--sign", "-", app], check=True)
for name in ("notes", "appearance", "edges", "operations"):
    (root / name).mkdir(mode=0o700)
credentials = root / "credentials.json"
credentials.touch(mode=0o600)
credentials.write_text("{}", encoding="utf-8")


class Server(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        wire = self.rfile.read(int(self.headers["Content-Length"]))
        count_file = root / "request-count"
        number = int(count_file.read_text(encoding="utf-8")) if count_file.exists() else 0
        number += 1
        (root / f"request-{number}.json").write_bytes(wire)
        count_file.write_text(str(number), encoding="utf-8")
        payload = {"choices": [{"message": {"content": "First spoken card.\n\nSecond spoken card."}}]}
        data = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if number == 3:
            sleep(0.48)
        try:
            self.wfile.write(data)
        except BrokenPipeError:
            pass


server = HTTPServer(("127.0.0.1", 0), Server)
thread = threading.Thread(target=server.serve_forever, daemon=True)
thread.start()
env = os.environ | {
    "WP04_REWRITE_ROOT": str(root),
    "WP04_REWRITE_BUNDLE": domain,
    "WP04_REWRITE_PORT": str(server.server_port),
    "FLOATNOTES_DEFAULT_NOTES_DIRECTORY": str(root / "notes"),
    "FLOATNOTES_APPEARANCE_DIRECTORY": str(root / "appearance"),
    "FLOATNOTES_EDGE_TABS_DIRECTORY": str(root / "edges"),
    "FLOATNOTES_REVERSIBLE_DIRECTORY": str(root / "operations"),
    "FLOATNOTES_AI_KEYCHAIN_TEST_FILE": str(credentials),
}
try:
    for command in ("--wp04-rewrite-fixture", "--wp04-rewrite-undo"):
        with (root / (command[2:] + ".log")).open("w") as log:
            result = subprocess.run([binary, command], env=env, stdout=log, stderr=subprocess.STDOUT, timeout=25)
        print((root / (command[2:] + ".log")).read_text(encoding="utf-8"), end="")
        result.check_returncode()
finally:
    server.shutdown()
    subprocess.run(["/usr/bin/defaults", "delete", domain], capture_output=True)
