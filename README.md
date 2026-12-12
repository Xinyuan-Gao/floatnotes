# 悬页 XuanPage

**选中一句，接着读。**

在 Mac 上按 `⌥⌘E`，把选中的文字和可用的出处收进今日笔记。笔记浮在阅读资料旁，读完，再整理成本地 Markdown。

[快速开始](#start) · [使用演示](#demo) · [快捷键](#shortcuts) · [English](#english)

![悬页真实浮窗与原创阅读示例并排：左侧选中一句话，右侧笔记保留摘录、来源和自己的想法。](docs/readme/hero.png)

<a id="start"></a>
## 快速开始

需要 **macOS 14+**、Apple Command Line Tools（含 Swift 5.9+ 与 macOS SDK），以及 **Node.js 20+ / npm**。无需安装完整 Xcode；尚未安装命令行工具时先运行 `xcode-select --install`。

目前没有预编译的 GitHub Release，请从源码构建：

```bash
git clone https://github.com/Xinyuan-Gao/floatnotes.git
cd floatnotes
./build.sh
open "dist/悬页.app"
```

构建脚本会安装编辑器依赖、编译 Swift，并在 `dist/悬页.app` 生成应用。首次构建需要联网下载依赖。确认运行正常后，退出应用，将它从 `dist` 拖入「应用程序」即可安装。

第一次使用：

1. 在菜单栏打开悬页，按提示授予「辅助功能」权限。
2. 回到阅读的应用，选中一句话，按 `⌥⌘E`。默认只出现轻提示，摘录存入今日笔记。
3. 按 `⌥⌘T` 查看；读完按 `⌥⌘G`，勾选摘录并归档到主题笔记。

**从旧版升级**：先退出旧应用，再替换应用副本，保留笔记目录。已配置的自定义目录继续使用；未配置时，若存在 `~/Documents/悬浮笔记/` 就沿用它，否则默认使用 `~/Documents/悬页/`。替换后若捕获失效，见[权限排查](#permissions)。

<a id="demo"></a>
## 从一场分享，到一篇自己的笔记

以下画面使用隔离运行的真实应用组件，阅读资料、图示与笔记均为原创示例。

### 01 · 图留在眼前，思路接着走

听一场关于「简单系统」的技术分享，按 `⌥⌘A` 框住关键图。松手后仍可移动选区、拖动把手改大小；按 `↵`、双击或点确认，才会截图并固定。

钉图支持图形、箭头、画笔、马赛克和文字标注。圈出「今日笔记」，再写一句“先记下，再整理”。按 `⌘C` 复制，在笔记里 `⌘V` 粘贴；按 `⌘S` 可另存 PNG。

![真实钉图窗口展示原创分享图：圈出今日笔记，并以手札体标注“先记下，再整理”，底部显示标注工具栏。](docs/readme/pin.png)

### 02 · 摘录带着出处，想法留在旁边

阅读配套文章时，选中“把捕获与整理分开，思路才能继续。”，按 `⌥⌘E`。悬页会保存选中文字、时间，以及原应用能提供的来源标题和 URL；拿不到的出处不会凭空补齐。

按 `⌥⌘T` 打开今日笔记，补上自己的理解。浮窗支持置顶、收起、透明度和独立主题，可在阅读资料旁编辑；也支持作为其他应用全屏 Space 的辅助窗口。按住标题栏或正文空白处可以拖动。

选中文字后，用格式工具栏调整**这段文字**的字体、字号、颜色或高亮；需要统一整篇时，再选“调整整篇同类样式…”。正文、标题、引用可以分别设置。

![真实笔记编辑器的字体面板显示“仅选中文字”，可修改局部字体与字号，笔记使用雾蓝远山纸张主题。](docs/readme/type.png)

### 03 · 读完归档，下次接着用

按 `⌥⌘G` 打开整理视图，勾选今日摘录，确认后移动到「技术分享 · 简单系统」这篇主题笔记，也可以新建目标。归档保留摘录的来源；整理视图提供撤销，若文件后来又被修改，会先检查能否安全恢复。

从菜单栏打开**笔记目录**：搜索标题或正文，右键将常用笔记置顶；用 `↑↓` 选中、`空格` 预览、`↵` 打开。目录置顶只改变列表顺序，与浮窗置顶分开。点“选择”进入批量模式，支持拖选、全选和删除后撤销。

![真实笔记目录将技术分享笔记置顶，右侧叠放同一篇笔记的只读预览；可见搜索、今日笔记和新建入口。](docs/readme/library.png)

## 留在本地，也能继续编辑

笔记正文是普通 **`.md` 文件**，图片放在同一笔记库的 **`attachments/`** 中，以相对路径引用。备份或搬走时，请把笔记和附件一起带上。可用其他编辑器打开，外部改动会由文件监听同步回来；外观、目录置顶等设置另存于本机元数据，不写入正文。

编辑器基于 BlockNote，支持斜杠命令、待办、表格、代码块、行内格式与图片粘贴，也可导出 RTF 或复制富文本。局部字体、字号、颜色等 Markdown 无法直接表达的样式以**内联 HTML** 保存；第三方阅读器可能过滤样式或缺少相应字体，显示效果会有差异。

<a id="shortcuts"></a>
## 常用快捷键

`⌥` = Option，`⌘` = Command，`⌃` = Control。

| 快捷键 | 动作 |
| --- | --- |
| `⌥⌘E` | 捕获选中文字，默认存入今日笔记 |
| `⌥⌘T` | 打开今日笔记 |
| `⌥⌘G` | 整理今日摘录 |
| `⌥⌘A` | 框选截图并固定 |
| `⌥⌘K` | 搜索笔记 |
| `⌥⌘N` | 新建笔记 |

<details>
<summary>更多窗口、钉图与边签操作</summary>

| 快捷键 / 操作 | 动作与范围 |
| --- | --- |
| `⌥⌘H` | 显示 / 隐藏全部笔记 |
| `⌥⌘R` | 全部收起 / 展开 |
| `⌥⌘L` | 切换是否盖住菜单栏和 Dock |
| `⌥⌘B` | 悬页内显示 / 隐藏悬浮球；全局快捷键需在设置中另行分配 |
| 双击悬浮球 | 新建笔记；球可拖动并靠左右边缘吸附 |
| `⌃⌥⌘.` | 唤起边签入口 |
| `⌃⌥⌘/` | 紧急隐藏提词器 |
| `⌥⌘I` | 划词问 AI，需要先启用并配置 |
| 框选时方向键 / `⇧` + 方向键 | 移动选区；按住 Shift 以 1 pt 微调 |
| 框选时 `esc` | 取消截图 |
| 钉图 `⌘C` / `⌘S` | 复制 / 保存带标注图像 |
| `esc` / `⌘W` | 关闭鼠标指向或最近固定的钉图 |
| 编辑时 `⌘Z` / `⇧⌘Z` | 撤销 / 重做 |

快捷键冲突时可从菜单栏使用相同入口。捕获也可在设置中切为“每条摘录新建笔记”。

</details>

<a id="permissions"></a>
<details>
<summary>权限与捕获排查</summary>

- **划词捕获**需要「系统设置 → 隐私与安全性 → 辅助功能」。优先读取辅助功能选区，必要时向原应用模拟复制并恢复先前剪贴板。原应用不暴露选区、受保护内容或复制受限时可能无法捕获；请回到原文重新选中，再按 `⌥⌘E`。
- **截图固定**需要「屏幕录制」（部分系统版本称“屏幕与系统音频录制”）。可从悬页菜单栏查看权限状态；授权后按提示重新启动应用。
- **重建后显示已授权却仍失败**：本地 ad-hoc 签名会随二进制变化，系统记录可能对应旧副本。先确认运行的是刚安装的应用，再重新授予权限。频繁开发时可选用 `./tools/setup-signing.sh` 创建本机签名身份，随后重新构建；脚本会修改本机钥匙串。
- 仍需清除旧屏幕权限记录时，可手动执行 `tccutil reset ScreenCapture com.xy.floatnotes`，然后重新授权。此命令会重置悬页的屏幕录制权限。

</details>

<details>
<summary>可选 AI 与联网行为</summary>

AI 默认关闭，基础记录、编辑与手动整理不要求配置 AI。启用后需配置兼容的 API 地址、模型和凭据；凭据使用本机钥匙串保存。

AI 请求发送前提供目的地址、模型与待发送内容的确认预览。根据所选入口，内容可能包含选中文字、笔记正文、明确选中的标题或图像；确认后会发往你配置的服务。远程地址要求 HTTPS，本机回环服务可使用 HTTP。图像能力需单独配置，不代表所有模型均支持图片。

笔记中的外部链接、远程图片，以及首次构建的依赖下载也可能涉及网络；“本地 Markdown”不等于应用完全不联网。

</details>

<details>
<summary>已知边界与格式兼容</summary>

- 来源信息取决于原应用提供的辅助功能数据；不能保证每个应用都能读取选区、标题或 URL。
- 全屏、窗口层级、多显示器与会议共享行为受 macOS 和其他应用影响。窗口隐藏设置不能作为所有共享客户端均不录入内容的保证。
- 搜索以子串匹配为主，没有拼音搜索；今日整理的目标为已有或新建笔记，没有标签式归档。
- 目录预览为只读摘要视图，不是完整编辑器渲染；本地附件可显示缩略图，不会在预览中加载远程图像。
- Markdown 保存时可能规范化列表符号与格式；内联 HTML、字体和部分块结构在其他工具中的效果需要按目标工具核验。建议编辑重要笔记前先备份整个笔记库。
- 可用字体随本机实际安装情况变化，新增中文字体按可用字形检测后显示。

</details>

<details>
<summary>源码、开发与设计记录</summary>

原生 AppKit 管理窗口与系统交互，WKWebView 承载 React / BlockNote 编辑器；Vite 将编辑器打包为本地 HTML，SwiftPM 编译应用。截图使用 ScreenCaptureKit，最低部署目标为 macOS 14。

| 路径 | 内容 |
| --- | --- |
| [`Sources/FloatNotes/`](Sources/FloatNotes/) | 原生窗口、捕获、存储、整理与 AI |
| [`editor-src/`](editor-src/) | 编辑器、行内样式和 Markdown 往返 |
| [`build.sh`](build.sh) | 编辑器构建、Swift 编译、打包与本机签名 |
| [`tools/`](tools/) | 图标、验证工具与隔离体验脚本 |
| [`docs/`](docs/) | 产品设计、各阶段实现与验收记录 |

开发时可运行 `./build.sh debug`；仅重建编辑器可运行 `npm run build --prefix editor-src`。完整构建需要命令行工具与 npm 依赖。默认构建面向本机架构，仓库不提供通用二进制下载。

`--selftest`、`--dom-probe` 等开发诊断会启动应用；其中自检会操作当前配置的笔记库和偏好。请在独立测试库与隔离环境中使用，勿直接针对日常笔记运行。隔离脚本和用例说明见 `tools/` 及对应交付记录。

历史报告反映对应阶段，功能和命令请以当前源码为准：

- [调研与设计方案](docs/调研与设计方案.md) · [产品需求文档](docs/悬页%20FloatNotes%20产品需求文档.md)
- [M0 技术验证](docs/M0技术验证报告.md) · [M1 MVP](docs/M1可用MVP交付报告.md) · [M2 体验打磨](docs/M2体验打磨交付报告.md)
- [M3 静默捕获与字体](docs/M3静默捕获与字体交付报告.md) · [M4 今日整理](docs/M4今日笔记整理交付报告.md)
- [交付与验收总表](docs/WP07-发布门禁与验收总表.md) · [视觉与多语言](docs/WP07.5-视觉与多语言验收.md) · [图标设计](docs/图标交付报告.md)

</details>

<a id="english"></a>
## English

**Select a line. Keep reading.**

XuanPage is a floating note app for **macOS 14+**. Press `⌥⌘E` to collect selected text into today's note, together with the time and any source title or URL the original app exposes. Capture is quiet by default. Press `⌥⌘T` to review your notes and `⌥⌘G` to move selected excerpts into existing or new topic notes.

- Pin a region with `⌥⌘A`, annotate it, then copy the image into a note.
- Keep notes beside your reading, with independent themes, opacity and window pinning.
- Search with `⌥⌘K`; pin frequently used notes in the library and press Space for a read-only preview. Batch selection supports dragging and deletion undo.
- Edit blocks, tasks, tables and code; change fonts or sizes for just the selected text.
- Keep Markdown files and relative `attachments/` together. Extra text styles use inline HTML; rendering varies between Markdown tools.

**Build and install:** there is currently no prebuilt GitHub Release. Install Apple's Command Line Tools (`xcode-select --install`, Swift 5.9+ and macOS SDK) and Node.js 20+ with npm, then run:

```bash
git clone https://github.com/Xinyuan-Gao/floatnotes.git
cd floatnotes
./build.sh
open "dist/悬页.app"
```

The first build downloads dependencies. Quit the app before dragging `dist/悬页.app` into Applications. A full Xcode installation is not required. Builds target the local machine's architecture.

Grant **Accessibility** for text capture and **Screen Recording** for region capture in System Settings → Privacy & Security. Selection and source capture depend on the original app; some content cannot be read. Rebuilding with an ad-hoc signature may require granting permissions again.

Upgrading preserves the configured notes directory. Without a custom location, an existing `~/Documents/悬浮笔记/` is reused; otherwise the default is `~/Documents/悬页/`. Keep that folder and its attachments when replacing the app.

AI is optional and off by default. When enabled, requests show the destination, model and outgoing content for confirmation before sending to your configured service. Local Markdown storage does not imply that every feature is offline.

[Back to top](#悬页-xuanpage) · [MIT License](LICENSE)

---

开源许可：[MIT](LICENSE)
