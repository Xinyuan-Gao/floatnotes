from pathlib import Path
import subprocess,sys
base = Path(sys.argv[1])
project = Path(sys.argv[2])
repo = base/'repo'
for name in ['repo', 'notes', 'appearance', 'edge-tabs', 'reversible', 'bin']:
    (base/name).mkdir(mode=0o700, exist_ok=True)
subprocess.run(['rsync','-a','--exclude=/.git','--exclude=/.build','--exclude=/dist',
                '--exclude=/editor-src/dist','--exclude=/docs/',str(project)+'/',str(repo)+'/'], check=True)
bid = 'com.xy.floatnotes.wp07.' + base.name.rsplit('.',1)[-1].lower()
(base/'bundle-id').write_text(bid)
(base/'test-credentials.json').write_text('{}')
(base/'test-credentials.json').chmod(0o600)
subprocess.run(['/usr/libexec/PlistBuddy','-c',f'Set :CFBundleIdentifier {bid}',str(repo/'Info.plist')], check=True)
shim = base/'bin/security'
shim.write_text('#!/bin/sh\nexit 1\n')
shim.chmod(0o700)
p=repo/'Sources/FloatNotes/main.swift'
s=p.read_text().replace('import AppKit\n',r'''import AppKit

func wp07TemporaryPath(_ value: String) -> Bool {
    let path = URL(fileURLWithPath: value).resolvingSymlinksInPath().path
    return path.hasPrefix("/tmp/floatnotes-wp07-integration.") || path.hasPrefix("/private/tmp/floatnotes-wp07-integration.")
}
let wp07Environment = ProcessInfo.processInfo.environment
guard let wp07Domain = wp07Environment["FLOATNOTES_WP07_BUNDLE"],
      wp07Domain.hasPrefix("com.xy.floatnotes.wp07."),
      Bundle.main.bundleIdentifier == wp07Domain,
      let wp07Directory = wp07Environment["FLOATNOTES_DEFAULT_NOTES_DIRECTORY"], wp07TemporaryPath(wp07Directory),
      let wp07Appearance = wp07Environment["FLOATNOTES_APPEARANCE_DIRECTORY"], wp07TemporaryPath(wp07Appearance),
      let wp07Reversible = wp07Environment["FLOATNOTES_REVERSIBLE_DIRECTORY"], wp07TemporaryPath(wp07Reversible),
      let wp07Edge = wp07Environment["FLOATNOTES_EDGE_TABS_DIRECTORY"], wp07TemporaryPath(wp07Edge),
      let wp07Credentials = wp07Environment["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"], wp07TemporaryPath(wp07Credentials),
      UserDefaults.standard.string(forKey: "notesDirectoryPath") == nil else {
    fputs("[wp07] isolation assertion failed\n", stderr)
    exit(90)
}
if CommandLine.arguments.contains("--wp07-primary") {
    do {
        try MainActor.assumeIsolated {
            try WP07EdgeStage.seedLegacy(notes: URL(fileURLWithPath: wp07Directory), defaults: .standard)
        }
    } catch {
        fputs("[wp07] isolated legacy seed failed\n", stderr)
        exit(92)
    }
}
let wp07Token = UUID().uuidString
UserDefaults.standard.set(wp07Token, forKey: "wp07.isolationSentinel")
UserDefaults.standard.synchronize()
guard UserDefaults.standard.persistentDomain(forName: wp07Domain)?["wp07.isolationSentinel"] as? String == wp07Token,
      NoteStore.shared.root.path == URL(fileURLWithPath: wp07Directory).resolvingSymlinksInPath().path else {
    fputs("[wp07] isolation verification failed\n", stderr)
    exit(91)
}
if CommandLine.arguments.contains("--selftest") {
    let wp07Tabs = EdgeTabStore(legacyBallVisible: true)
    var wp07Launcher = wp07Tabs.preferences
    wp07Launcher.ballMode = .independent
    wp07Launcher.lastVisibleBallMode = .independent
    try wp07Tabs.setPreferences(wp07Launcher)
}
fputs("[wp07] isolated bundle, preference domain and note root verified\n", stderr)
''',1)
p.write_text(s)


inspect='        installContentDragMonitor()\n'
p=repo/'Sources/FloatNotes/AppDelegate.swift'
s=p.read_text()
assert s.count('        setupHotKeys()\n') == 1 and s.count('        stage18()\n') == 1
s=s.replace('        setupHotKeys()\n','        Self.log("[wp07] isolated system hotkey registration skipped")\n')
s=s.replace('        stage18()\n','''        Self.log("[wp07] selftest stages 18/19 skipped to preserve system clipboard and screen contents")
        stage20()
''')
assert s.count(inspect)==1
s=s.replace(inspect,inspect+'''
        if CommandLine.arguments.contains("--wp07-primary") || CommandLine.arguments.contains("--wp07-undo")
            || CommandLine.arguments.contains("--wp07-edges") || CommandLine.arguments.contains("--wp08-app-context")
            || CommandLine.arguments.contains("--wp09-drop") || CommandLine.arguments.contains("--wp09-undo")
            || CommandLine.arguments.contains("--wp10-todo") || CommandLine.arguments.contains("--wp11-motion") {
            WP07Integration.launch(restart: CommandLine.arguments.contains("--wp07-undo"),
                                   edgesOnly: CommandLine.arguments.contains("--wp07-edges"),
                                   contextOnly: CommandLine.arguments.contains("--wp08-app-context"),
                                   dropOnly: CommandLine.arguments.contains("--wp09-drop"),
                                   dropUndo: CommandLine.arguments.contains("--wp09-undo"))
            return
        }
''')
p.write_text(s)
for fixture in ("Integration", "EdgeStage", "AppContextStage", "DropStage", "TodoStage", "PresentationStage"):
    (repo/'Sources/FloatNotes'/f'WP07{fixture}.swift').write_text(
        (project/'tools/wp07'/f'{fixture}.swift').read_text())

p=repo/'Sources/FloatNotes/MultimodalPanel.swift'
s=p.read_text()
target='        model = MultimodalSessionModel(source: source, generation: generation)\n'
assert s.count(target)==1
s=s.replace(target,target+'''
        if CommandLine.arguments.contains("--wp07-primary") || CommandLine.arguments.contains("--wp07-undo") {
            WP07Integration.model = model
        }
''')
p.write_text(s)

p=repo/'Sources/FloatNotes/LibraryOperations.swift'
s=p.read_text()
target='    static func confirmWrite(title: String, before: Data?, after: Data?) -> Bool {\n'
assert s.count(target)==1
s=s.replace(target,target+'''
        if CommandLine.arguments.contains("--wp07-primary"), MeetingPrivacyShield.allowsSensitivePresentation {
            print("WP07 recorded local approval · " + title)
            return true
        }
''')
target='    private func scanDrafts()'
assert s.count(target)==1
s=s.replace(target,'    private func scanDrafts(now: Date = Date())')
target='drafts.planScan(libraryID: library, autoTrash:'
assert s.count(target)==1
s=s.replace(target,'drafts.planScan(libraryID: library, now: now, autoTrash:')
s+='''
extension LibraryOperations {
    @MainActor func wp07AutoTrashEnabled(_ library: UUID) -> Bool { Self.autoTrash(library) }
    @MainActor func wp07Scan(at time: Date) { scanDrafts(now: time) }
    @MainActor func wp07Archive(_ draft: DraftRecord, to topic: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            archiveDraft(draft, edit: draft.edit, choice: .append(topic)) { result in
                continuation.resume(with: result)
            }
        }
    }
}
'''
p.write_text(s)
subprocess.run([sys.executable, str(project/'tools/wp07/instrument-edge.py'), str(repo)], check=True)
