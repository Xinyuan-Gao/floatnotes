"""Build an isolated review app; never overwrite dist, install an app or read real notes.
Usage: python3 tools/prepare-interaction-review.py /tmp/floatnotes-interaction-review.<unique>
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys

project = Path(__file__).resolve().parent.parent
base = Path(sys.argv[1]).resolve()
assert str(base).startswith('/private/tmp/floatnotes-interaction-review.') or str(base).startswith('/tmp/floatnotes-interaction-review.')
base.mkdir(mode=0o700, parents=True, exist_ok=False)
repo = base / 'repo'
repo.mkdir()
for name in ['Sources', 'Resources']:
    shutil.copytree(project / name, repo / name)
for name in ['Package.swift', 'Info.plist']:
    shutil.copy2(project / name, repo / name)
for name in ['notes', 'appearance', 'reversible', 'edge-tabs', 'screenshots']:
    (base / name).mkdir(mode=0o700)
(base / 'credentials.json').write_text('{}')
(base / 'credentials.json').chmod(0o600)
bundle = 'com.xy.floatnotes.interactionreview.' + base.name.split('.')[-1].lower()
(base / 'bundle-id').write_text(bundle)
# Hardwire only this disposable copy to its synthetic data, including direct Finder launch.
p = repo / 'Sources/FloatNotes/main.swift'
env = {
    'FLOATNOTES_DEFAULT_NOTES_DIRECTORY': 'notes',
    'FLOATNOTES_APPEARANCE_DIRECTORY': 'appearance',
    'FLOATNOTES_REVERSIBLE_DIRECTORY': 'reversible',
    'FLOATNOTES_EDGE_TABS_DIRECTORY': 'edge-tabs',
    'FLOATNOTES_AI_KEYCHAIN_TEST_FILE': 'credentials.json',
    'FLOATNOTES_INTERACTION_REVIEW': '.',
}
prefix = '\n'.join(f'setenv({json.dumps(key)}, {json.dumps(str(base / value))}, 1)' for key, value in env.items())
prefix += f'''
precondition(Bundle.main.bundleIdentifier == "{bundle}", "isolated bundle identity")
UserDefaults.standard.set("{base / 'notes'}", forKey: "notesDirectoryPath")
UserDefaults.standard.set(ProcessInfo.processInfo.environment["FLOATNOTES_REVIEW_LANGUAGE"] ?? "zhHans", forKey: "appLanguage")
UserDefaults.standard.set(true, forKey: "hasOnboarded")
UserDefaults.standard.set(false, forKey: "aiEnabled")
'''
p.write_text(p.read_text().replace('import AppKit\n', 'import AppKit\n' + prefix + '\n', 1))
p = repo / 'Sources/FloatNotes/AppDelegate.swift'
s = p.read_text().replace('        setupHotKeys()\n', '        // Isolated review copy never registers global hotkeys.\n')
s = s.replace('    func applicationDidFinishLaunching(_ notification: Notification) {', '''    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--library-features-check") {
            installContentDragMonitor()
            Task { @MainActor in await LibraryFeaturesCheck.run() }
            return
        }
        if CommandLine.arguments.contains("--library-drag-check") {
            installContentDragMonitor()
            Task { @MainActor in await LibraryDragSelectionCheck.run() }
            return
        }
        if CommandLine.arguments.contains("--library-design-check") {
            installContentDragMonitor()
            Task { @MainActor in await LibraryDesignCheck.run() }
            return
        }
        if CommandLine.arguments.contains("--interaction-check") {
            installContentDragMonitor()
            Task { @MainActor in await LibraryInteractionCheck.run() }
            return
        }
''', 1)
p.write_text(s)
# Expose private implementation only in the test copy, leaving production encapsulation intact.
p = repo / 'Sources/FloatNotes/NoteLibraryWindow.swift'
s = p.read_text().replace('private ', '').replace('window.title = L10n.text("笔记目录")', 'window.title = "笔记目录 · 隔离验收"')
s = re.sub(r'\.accessibilityIdentifier\(("Library[^"\n]*")\)', lambda m: m.group(0) + '.background(LibraryLayoutProbe(id: ' + m.group(1) + '))', s)
p.write_text(s)
p = repo / 'Sources/FloatNotes/PaperThemes.swift'
s = re.sub(r'\.accessibilityIdentifier\(("Library[^"\n]*")\)', lambda m: m.group(0) + '.background(LibraryLayoutProbe(id: ' + m.group(1) + '))', p.read_text())
p.write_text(s)
p = repo / 'Sources/FloatNotes/NoteWindowManager.swift'
p.write_text(p.read_text().replace('private var notesInOperation:', 'var notesInOperation:'))
shutil.copy2(project / 'tools/verify-library-interactions.swift', repo / 'Sources/FloatNotes/LibraryInteractionCheck.swift')
shutil.copy2(project / 'tools/verify-library-design.swift', repo / 'Sources/FloatNotes/LibraryDesignCheck.swift')
shutil.copy2(project / 'tools/verify-library-drag-selection.swift', repo / 'Sources/FloatNotes/LibraryDragSelectionCheck.swift')
shutil.copy2(project / 'tools/verify-library-features.swift', repo / 'Sources/FloatNotes/LibraryFeaturesCheck.swift')
subprocess.run(['swift', 'build', '-c', 'debug'], cwd=repo, check=True)
binary = subprocess.check_output(['swift', 'build', '-c', 'debug', '--show-bin-path'], cwd=repo, text=True).strip()
app = base / '悬页-隔离验收.app'
macos = app / 'Contents/MacOS'
resources = app / 'Contents/Resources'
macos.mkdir(parents=True)
resources.mkdir()
shutil.copy2(Path(binary) / 'FloatNotes', macos / 'FloatNotes')
shutil.copy2(repo / 'Info.plist', app / 'Contents/Info.plist')
for key, value in [('CFBundleIdentifier', bundle), ('CFBundleName', '悬页-隔离验收'), ('CFBundleVersion', base.name.split('.')[-1])]:
    subprocess.run(['/usr/libexec/PlistBuddy', '-c', f'Set :{key} {value}', str(app / 'Contents/Info.plist')], check=True)
shutil.copytree(project / 'Resources', resources, dirs_exist_ok=True)
shutil.copytree(project / 'editor-src/dist', resources / 'editor')
shutil.copytree(project / 'Sources/FloatNotes/Resources', resources, dirs_exist_ok=True)
subprocess.run(['codesign', '--force', '--deep', '--sign', '-', str(app)], check=True)
print(app)
