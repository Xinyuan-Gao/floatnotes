from pathlib import Path
import subprocess,sys
base = Path(sys.argv[1])
project = Path(sys.argv[2])
repo = base/'repo'
for name in ['repo', 'notes', 'appearance', 'edge-tabs', 'reversible', 'bin']:
    (base/name).mkdir(mode=0o700, exist_ok=True)
subprocess.run(['rsync','-a','--exclude=/.git','--exclude=/.build','--exclude=/dist',
                '--exclude=/editor-src/dist','--exclude=/docs/',str(project)+'/',str(repo)+'/'], check=True)
bid = 'com.xy.floatnotes.wp04.' + base.name.rsplit('.',1)[-1].lower()
(base/'bundle-id').write_text(bid)
(base/'test-credentials.json').write_text('{}')
(base/'test-credentials.json').chmod(0o600)
subprocess.run(['/usr/libexec/PlistBuddy','-c',f'Set :CFBundleIdentifier {bid}',str(repo/'Info.plist')], check=True)
shim = base/'bin/security'
shim.write_text('#!/bin/sh\nexit 1\n')
shim.chmod(0o700)
p=repo/'Sources/FloatNotes/main.swift'
s=p.read_text().replace('import AppKit\n',r'''import AppKit

func wp04TemporaryPath(_ value: String) -> Bool {
    let path = URL(fileURLWithPath: value).resolvingSymlinksInPath().path
    return path.hasPrefix("/tmp/floatnotes-wp04-selftest.") || path.hasPrefix("/private/tmp/floatnotes-wp04-selftest.")
}
let wp04Environment = ProcessInfo.processInfo.environment
guard let wp04Domain = wp04Environment["FLOATNOTES_WP04_BUNDLE"],
      wp04Domain.hasPrefix("com.xy.floatnotes.wp04."),
      Bundle.main.bundleIdentifier == wp04Domain,
      let wp04Directory = wp04Environment["FLOATNOTES_DEFAULT_NOTES_DIRECTORY"], wp04TemporaryPath(wp04Directory),
      let wp04Appearance = wp04Environment["FLOATNOTES_APPEARANCE_DIRECTORY"], wp04TemporaryPath(wp04Appearance),
      let wp04Reversible = wp04Environment["FLOATNOTES_REVERSIBLE_DIRECTORY"], wp04TemporaryPath(wp04Reversible),
      let wp04Edge = wp04Environment["FLOATNOTES_EDGE_TABS_DIRECTORY"], wp04TemporaryPath(wp04Edge),
      let wp04Credentials = wp04Environment["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"], wp04TemporaryPath(wp04Credentials),
      UserDefaults.standard.string(forKey: "notesDirectoryPath") == nil else {
    fputs("[wp04] isolation assertion failed\n", stderr)
    exit(90)
}
let wp04Token = UUID().uuidString
UserDefaults.standard.set(wp04Token, forKey: "wp04.isolationSentinel")
UserDefaults.standard.synchronize()
guard UserDefaults.standard.persistentDomain(forName: wp04Domain)?["wp04.isolationSentinel"] as? String == wp04Token,
      NoteStore.shared.root.path == URL(fileURLWithPath: wp04Directory).resolvingSymlinksInPath().path else {
    fputs("[wp04] isolation verification failed\n", stderr)
    exit(91)
}
let wp04Tabs = EdgeTabStore(legacyBallVisible: true)
var wp04Launcher = wp04Tabs.preferences
wp04Launcher.ballMode = .independent
wp04Launcher.lastVisibleBallMode = .independent
try wp04Tabs.setPreferences(wp04Launcher)
fputs("[wp04] independent defaults and note root verified, explicit independent launcher smoke mode\n", stderr)
''',1)
p.write_text(s)
p=repo/'Sources/FloatNotes/AppDelegate.swift'
s=p.read_text()
assert s.count('        setupHotKeys()\n') == 1 and s.count('        stage18()\n') == 1
s=s.replace('        setupHotKeys()\n','        Self.log("[wp04] selftest global hotkeys suppressed")\n')
s=s.replace('        stage18()\n','''        Self.log("[wp04] stage18 and stage19 skipped to keep system clipboard and screen contents untouched")
        stage20()
''')
marker = '        installContentDragMonitor()\n'
assert s.count(marker) == 1
s = s.replace(marker, marker + '''
        if CommandLine.arguments.contains("--wp04-native") {
            WP04ApplicationCheck.run(self, afterRestart: false)
            return
        }
''')
end_of_startup = '''            if let c = cycleProbe { runCycleProbe(mode: c.mode, to: c.out) }
        }
    }
'''
assert s.count(end_of_startup) == 1
s = s.replace(end_of_startup, end_of_startup.removesuffix("    }\n") + '''
        if CommandLine.arguments.contains("--wp04-restart-guard") {
            WP04ApplicationCheck.run(self, afterRestart: true)
        }
    }
''')
(repo/'Sources/FloatNotes/WP04ApplicationCheck.swift').write_text(
    (project/'tools/verify-wp04-app.swift').read_text())
p.write_text(s)

# The native SwiftUI button is represented by a framework accessibility node
# that the local AppKit fixture cannot invoke. Capture the very same action
# the control would call, only in this guarded test copy.
p = repo/'Sources/FloatNotes/TeleprompterPreparation.swift'
s = p.read_text()
marker = '        window.contentView = NSHostingView(rootView: view)\n'
assert s.count(marker) == 1
s = s.replace(marker, marker + """
        if CommandLine.arguments.contains("--wp04-native") {
            WP04ApplicationCheck.prepareButtonHandler = { view.ready(model.cards) }
        }
""")
p.write_text(s)
