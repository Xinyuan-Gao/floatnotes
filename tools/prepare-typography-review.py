"""Build a disposable review bundle from source without installation or production data."""
from pathlib import Path
import json, re, shutil, subprocess, sys
root=Path(__file__).resolve().parents[1]
base=Path(sys.argv[1]).resolve()
assert str(base).startswith(('/tmp/floatnotes-typography.', '/private/tmp/floatnotes-typography.'))
base.mkdir(parents=True,exist_ok=False)
repo=base/'repo';repo.mkdir()
for name in ['Sources','Resources']:shutil.copytree(root/name,repo/name)
for name in ['Package.swift','Info.plist']:shutil.copy2(root/name,repo/name)
for name in ['notes','appearance','reversible','edge-tabs','evidence']:(base/name).mkdir()
(base/'credentials.json').write_text('{}')
bundle='com.xy.floatnotes.typographyreview.'+base.name.split('.')[-1].lower()
env={'FLOATNOTES_DEFAULT_NOTES_DIRECTORY':'notes','FLOATNOTES_APPEARANCE_DIRECTORY':'appearance','FLOATNOTES_REVERSIBLE_DIRECTORY':'reversible','FLOATNOTES_EDGE_TABS_DIRECTORY':'edge-tabs','FLOATNOTES_AI_KEYCHAIN_TEST_FILE':'credentials.json','FLOATNOTES_TYPOGRAPHY_REVIEW':'.'}
p=repo/'Sources/FloatNotes/main.swift'
prefix='\n'.join(f'setenv({json.dumps(k)}, {json.dumps(str(base/v))}, 1)' for k,v in env.items())
prefix+=f'''\nprecondition(Bundle.main.bundleIdentifier == "{bundle}")
UserDefaults.standard.set("{base/'notes'}", forKey:"notesDirectoryPath")
UserDefaults.standard.set("zhHans",forKey:"appLanguage")
UserDefaults.standard.set(true,forKey:"hasOnboarded")
UserDefaults.standard.set(false,forKey:"aiEnabled")
'''
p.write_text(p.read_text().replace('import AppKit\n','import AppKit\n'+prefix+'\n',1))
p=repo/'Sources/FloatNotes/AppDelegate.swift';s=p.read_text().replace('        setupHotKeys()\n','        // Review app does not register global hotkeys.\n')
s=s.replace('    func applicationDidFinishLaunching(_ notification: Notification) {','''    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--typography-demo") {
            DispatchQueue.main.asyncAfter(deadline:.now()+1) { TypographyNativeCheck.demo() }
        }
        if CommandLine.arguments.contains("--typography-check") {
            Task { @MainActor in await TypographyNativeCheck.run() }
            return
        }
''',1);p.write_text(s)
# Expose test-only access to production components without altering the shipping API.
p=repo/'Sources/FloatNotes/PinnedImageWindow.swift';p.write_text(re.sub(r'\b(?:fileprivate|private) ', '', p.read_text()))
shutil.copy2(root/'tools/verify-typography-native.swift',repo/'Sources/FloatNotes/TypographyNativeCheck.swift')
(base/'fixture.md').write_text('前缀 统一性与野生感 后缀\n\n是\n\n# 标题字体试写\n\n合成笔记，仅用于隔离体验。\n')
shutil.copy2(base/'fixture.md',base/'notes/字体与选区验收.md')
subprocess.run(['swift','build','-c','debug'],cwd=repo,check=True)
bin=Path(subprocess.check_output(['swift','build','-c','debug','--show-bin-path'],cwd=repo,text=True).strip())/'FloatNotes'
app=base/'悬页-字体与选区隔离体验.app';contents=app/'Contents';(contents/'MacOS').mkdir(parents=True)
shutil.copy2(bin,contents/'MacOS/FloatNotes');shutil.copy2(repo/'Info.plist',contents/'Info.plist')
for key,value in [('CFBundleIdentifier',bundle),('CFBundleName','悬页-字体与选区隔离体验')]:subprocess.run(['/usr/libexec/PlistBuddy','-c',f'Set :{key} {value}',str(contents/'Info.plist')],check=True)
shutil.copytree(root/'Resources',contents/'Resources');shutil.copytree(root/'editor-src/dist',contents/'Resources/editor');shutil.copytree(root/'Sources/FloatNotes/Resources',contents/'Resources',dirs_exist_ok=True)
subprocess.run(['codesign','--force','--deep','--sign','-',str(app)],check=True)
(base/'app-path').write_text(str(app))
launcher = base / '体验.command'
launcher.write_text('#!/bin/zsh\nREVIEW_ROOT="$(cd "$(dirname "$0")" && pwd)"\nopen -n "$REVIEW_ROOT/悬页-字体与选区隔离体验.app" --args --typography-demo\n')
launcher.chmod(0o755)
(base/'说明.md').write_text('双击体验.command打开合成笔记及模拟截图画布。此应用使用独立 Bundle ID，数据固定在本目录，不注册全局快捷键，不读取正式笔记或正式偏好；请保持本目录原位，不覆盖安装。\n')
print(app)
