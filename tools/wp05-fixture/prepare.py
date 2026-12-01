from pathlib import Path
import subprocess,sys
base = Path(sys.argv[1])
project = Path(sys.argv[2])
repo = base/'repo'
for name in ['repo', 'notes', 'appearance', 'edge-tabs', 'reversible', 'bin']:
    (base/name).mkdir(mode=0o700, exist_ok=True)
subprocess.run(['rsync','-a','--exclude=/.git','--exclude=/.build','--exclude=/dist',
                '--exclude=/editor-src/dist','--exclude=/docs/',str(project)+'/',str(repo)+'/'], check=True)
bid = 'com.xy.floatnotes.wp05.' + base.name.rsplit('.',1)[-1].lower()
(base/'bundle-id').write_text(bid)
(base/'test-credentials.json').write_text('{}')
(base/'test-credentials.json').chmod(0o600)
subprocess.run(['/usr/libexec/PlistBuddy','-c',f'Set :CFBundleIdentifier {bid}',str(repo/'Info.plist')], check=True)
shim = base/'bin/security'
shim.write_text('#!/bin/sh\nexit 1\n')
shim.chmod(0o700)
p=repo/'Sources/FloatNotes/main.swift'
s=p.read_text().replace('import AppKit\n',r'''import AppKit

func wp05TemporaryPath(_ value: String) -> Bool {
    let path = URL(fileURLWithPath: value).resolvingSymlinksInPath().path
    return path.hasPrefix("/tmp/floatnotes-wp05-selftest.") || path.hasPrefix("/private/tmp/floatnotes-wp05-selftest.")
}
let wp05Environment = ProcessInfo.processInfo.environment
guard let wp05Domain = wp05Environment["FLOATNOTES_WP05_BUNDLE"],
      wp05Domain.hasPrefix("com.xy.floatnotes.wp05."),
      Bundle.main.bundleIdentifier == wp05Domain,
      let wp05Directory = wp05Environment["FLOATNOTES_DEFAULT_NOTES_DIRECTORY"], wp05TemporaryPath(wp05Directory),
      let wp05Appearance = wp05Environment["FLOATNOTES_APPEARANCE_DIRECTORY"], wp05TemporaryPath(wp05Appearance),
      let wp05Reversible = wp05Environment["FLOATNOTES_REVERSIBLE_DIRECTORY"], wp05TemporaryPath(wp05Reversible),
      let wp05Edge = wp05Environment["FLOATNOTES_EDGE_TABS_DIRECTORY"], wp05TemporaryPath(wp05Edge),
      let wp05Credentials = wp05Environment["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"], wp05TemporaryPath(wp05Credentials),
      UserDefaults.standard.string(forKey: "notesDirectoryPath") == nil else {
    fputs("[wp05] isolation assertion failed\n", stderr)
    exit(90)
}
let wp05Token = UUID().uuidString
UserDefaults.standard.set(wp05Token, forKey: "wp05.isolationSentinel")
UserDefaults.standard.synchronize()
guard UserDefaults.standard.persistentDomain(forName: wp05Domain)?["wp05.isolationSentinel"] as? String == wp05Token,
      NoteStore.shared.root.path == URL(fileURLWithPath: wp05Directory).resolvingSymlinksInPath().path else {
    fputs("[wp05] isolation verification failed\n", stderr)
    exit(91)
}
let wp05Tabs = EdgeTabStore(legacyBallVisible: true)
var wp05Launcher = wp05Tabs.preferences
wp05Launcher.ballMode = .independent
wp05Launcher.lastVisibleBallMode = .independent
try wp05Tabs.setPreferences(wp05Launcher)
fputs("[wp05] independent defaults and note root verified, explicit independent launcher smoke mode\n", stderr)
''',1)
p.write_text(s)

p=repo/'Sources/FloatNotes/AppDelegate.swift'
s=p.read_text()
assert s.count('        setupHotKeys()\n') == 1 and s.count('        stage18()\n') == 1
s=s.replace('        setupHotKeys()\n','        Self.log("[wp05] isolated global hotkeys suppressed")\n')
s=s.replace('        stage18()\n', '''        Self.log("[wp05] stages 18/19 skipped to preserve clipboard and screen contents")
        stage20()
''')
marker = '        installContentDragMonitor()\n'
assert s.count(marker) == 1
s=s.replace(marker, marker + '''
        if CommandLine.arguments.contains("--wp05-fixture") || CommandLine.arguments.contains("--wp05-restart") {
            WP05Fixture.launch(restart: CommandLine.arguments.contains("--wp05-restart"))
            return
        }
''')
p.write_text(s)
(repo/'Sources/FloatNotes/WP05Fixture.swift').write_text((project/'tools/wp05-fixture/Fixture.swift').read_text())

p=repo/'Sources/FloatNotes/MultimodalPanel.swift'
s=p.read_text()
marker='        model = MultimodalSessionModel(source: source, generation: generation)\n'
assert s.count(marker) == 1
s=s.replace(marker, marker+'''
        if CommandLine.arguments.contains("--wp05-fixture") { WP05Fixture.visibleModel = model }
''')
p.write_text(s)

p=repo/'Sources/FloatNotes/LibraryOperations.swift'
s=p.read_text()
marker = '    static func confirmWrite(title: String, before: Data?, after: Data?) -> Bool {\n'
assert s.count(marker) == 1
s=s.replace(marker, marker+'''
        if CommandLine.arguments.contains("--wp05-fixture"),
           MeetingPrivacyShield.allowsSensitivePresentation {
            print("WP05 isolated local review · " + title)
            return MainActor.assumeIsolated { WP05Fixture.allowLocalReview }
        }
''')
p.write_text(s)
