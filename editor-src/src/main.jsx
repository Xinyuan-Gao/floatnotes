import React, { useCallback, useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { useCreateBlockNote } from "@blocknote/react";
import { BlockNoteView } from "@blocknote/mantine";
import { zh } from "@blocknote/core/locales";
import remarkGfm from "remark-gfm";
import remarkParse from "remark-parse";
import { unified } from "unified";

import "@blocknote/core/fonts/inter.css";
import "@blocknote/mantine/style.css";

// ── Swift 桥 ────────────────────────────────────────────────
const post = (msg) => {
  try {
    window.webkit?.messageHandlers?.floatnotes?.postMessage(msg);
  } catch (e) {
    /* 在普通浏览器里打开时忽略 */
  }
};
const log = (text) => post({ type: "log", text });

// 判断某个元素是不是「编辑区的空白处」：
// 在编辑区之内、但不在任何内容块（.bn-block-content）里。
// 左右内边距、正文下方的空区都命中编辑器根元素，正好落在这个定义里。
function isBlankTarget(el) {
  if (!el || typeof el.closest !== "function") return false;
  if (!el.closest(".bn-container")) return false;      // 不在编辑区
  if (el.closest(".bn-block-content, button, [role='button']")) return false;
  return true;
}

const prefersDark = () =>
  window.matchMedia?.("(prefers-color-scheme: dark)").matches ?? false;

// ── 图片上传（粘贴 / 拖入 / 选择）──────────────────────────
// 图片不在浏览器里存 base64，而是交给 Swift 落盘到附件目录，
// 回传文件名后拼成 floatnotes://media/<名>，由自定义 scheme 提供。
const pendingUploads = new Map();
let uploadSeq = 0;

function requestUpload(file) {
  return new Promise((resolve) => {
    const id = "u" + ++uploadSeq;
    const cleanup = () => pendingUploads.delete(id);

    const timer = setTimeout(() => {
      if (pendingUploads.has(id)) {
        cleanup();
        log("附件上传超时：" + (file.name || "未命名"));
        resolve(null);
      }
    }, 20000);

    pendingUploads.set(id, (filename) => {
      clearTimeout(timer);
      cleanup();
      resolve(filename);
    });

    const reader = new FileReader();
    reader.onload = () => {
      const s = String(reader.result || "");
      const comma = s.indexOf(",");
      post({
        type: "upload",
        id,
        name: file.name || "paste.png",
        mime: file.type || "image/png",
        data: comma >= 0 ? s.slice(comma + 1) : s,
      });
    };
    reader.onerror = () => {
      clearTimeout(timer);
      cleanup();
      log("附件读取失败：" + (file.name || "未命名"));
      resolve(null);
    };
    reader.readAsDataURL(file);
  });
}

// ── 编辑器 ─────────────────────────────────────────────────
// ── Markdown 的行内颜色、高亮与下划线 ───────────────────────
//
// Markdown 本身表达不了颜色，BlockNote 的 markdown 导出也会把颜色丢掉
// （实测：设完 textColor 再 blocksToMarkdownLossy，输出里一点颜色信息都没有；
//  同样的内容 blocksToHTMLLossy 是留得住的）。所以走业界通行做法——
// 把带色的文字写成**内联 HTML**：
//
//   <span style="color:#e03131">重要</span>
//   <span style="background-color:#ffec99">划重点</span>
//
// GitHub、Obsidian、VS Code 的 markdown 预览都认这个写法，
// 笔记发给别人、换台机器打开也不会掉色。
//
// 实现上不去动 BlockNote 的序列化器（改不动，而且容易把结构搞坏），
// 而是导出前把带色片段换成占位符、导出后把占位符换回 HTML 标签。
// 结构仍然交给 BlockNote；颜色、高亮和它会丢弃的下划线由内联样式保留。

const TEXT_COLORS = [
  ["default", "默认"], ["red", "红"], ["orange", "橙"], ["yellow", "黄"],
  ["green", "绿"], ["blue", "蓝"], ["purple", "紫"], ["pink", "粉"], ["gray", "灰"],
];
const HIGHLIGHT_COLORS = [
  ["default", "无"], ["red", "红"], ["orange", "橙"], ["yellow", "黄"],
  ["green", "绿"], ["blue", "蓝"], ["purple", "紫"], ["pink", "粉"], ["gray", "灰"],
];

// BlockNote 的颜色是「名字」，别的编辑器只认具体色值，这里做一层映射。
// 用的是它自己那套配色，肉眼观感一致。
const COLOR_HEX = {
  red: "#e03131", orange: "#f08c00", yellow: "#f2c037", green: "#2f9e44",
  blue: "#1971c2", purple: "#9c36b5", pink: "#e64980", gray: "#868e96",
};
const HIGHLIGHT_HEX = {
  red: "#ffc9c9", orange: "#ffd8a8", yellow: "#ffec99", green: "#b2f2bb",
  blue: "#a5d8ff", purple: "#eebefa", pink: "#fcc2d7", gray: "#e9ecef",
};

function inlineTokenPrefix(source) {
  let prefix = "FNSTYLETOKEN";
  while (source.includes(prefix)) prefix += "X";
  return prefix;
}

function inlineTokenPattern(prefix) {
  return new RegExp(":" + prefix + "(\\d+)Z:", "g");
}

function inlineToken(prefix, index) {
  // 和 span 标签一样用标点包住占位符，避免 Markdown 改写相邻的粗体和斜体。
  return ":" + prefix + index + "Z:";
}

function hexToName(hex, table) {
  if (!hex) return null;
  const h = String(hex).trim().toLowerCase();
  for (const [name, value] of Object.entries(table)) {
    if (value.toLowerCase() === h) return name;
  }
  // 认不出的色值：BlockNote 只接受它自己那几个名字，只能退回默认
  log("颜色 " + hex + " 不在支持列表里，已忽略");
  return null;
}

function escapeHtml(s) {
  // GFM 表格会把裸竖线当成分栏，即使竖线写在 span 内。
  return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;")
    .replace(/>/g, "&gt;").replace(/\|/g, "&#124;");
}

function unescapeHtml(text) {
  const entities = { "&amp;": "&", "&lt;": "<", "&gt;": ">", "&#124;": "|" };
  return text.replace(/&(?:amp|lt|gt|#124);/g, (entity) => entities[entity]);
}

// 链接和表格也可以应用行内样式。
function mapStyledText(blocks, transform) {
  const mapInline = (content) => content.flatMap((inline) => {
    if (inline.type === "text") return transform(inline);
    if (inline.type === "link") inline.content = inline.content.flatMap(transform);
    return [inline];
  });
  for (const block of blocks) {
    if (Array.isArray(block.content)) {
      block.content = mapInline(block.content);
    } else if (block.content?.type === "tableContent") {
      for (const row of block.content.rows) {
        row.cells = row.cells.map((cell) => Array.isArray(cell)
          ? mapInline(cell)
          : { ...cell, content: mapInline(cell.content) });
      }
    }
    if (block.children?.length) mapStyledText(block.children, transform);
  }
}

/// 导出前：用占位符保留 Markdown 原生不能表达的样式。
function withInlineTokens(doc) {
  const store = [];
  const snapshot = JSON.stringify(doc);
  const clone = JSON.parse(snapshot);
  const prefix = inlineTokenPrefix(snapshot);
  mapStyledText(clone, (inline) => {
    const { textColor, backgroundColor, underline, ...styles } = inline.styles || {};
    const fg = textColor === "default" ? undefined : textColor;
    const bg = backgroundColor === "default" ? undefined : backgroundColor;
    if (!fg && !bg && !underline) return [inline];
    store.push({ text: inline.text, textColor: fg, backgroundColor: bg, underline });
    return [{ ...inline, text: inlineToken(prefix, store.length - 1), styles }];
  });
  return [clone, store, prefix];
}

/// 导出后：把占位符换成内联 HTML
function expandInlineTokens(md, store, prefix) {
  if (!store.length) return md;
  return md.replace(inlineTokenPattern(prefix), (token, n) => {
    const e = store[Number(n)];
    if (!e) return token;
    const css = [];
    if (e.textColor) css.push("color:" + (COLOR_HEX[e.textColor] || e.textColor));
    if (e.backgroundColor) {
      css.push("background-color:" + (HIGHLIGHT_HEX[e.backgroundColor] || e.backgroundColor));
    }
    if (e.underline) css.push("text-decoration:underline");
    // 不嵌套两层标签：一个 span 同时带前景和背景，导入时正则也好解析
    return '<span style="' + css.join(";") + '">' + escapeHtml(e.text) + "</span>";
  });
}

async function serializeMarkdown(editor) {
  const [doc, store, prefix] = withInlineTokens(editor.document);
  const markdown = await editor.blocksToMarkdownLossy(doc);
  return expandInlineTokens(markdown || "", store, prefix);
}

const markdownParser = unified().use(remarkParse).use(remarkGfm).freeze();

function markdownCodeRanges(markdown) {
  const ranges = [];
  const visit = (node) => {
    if (node.type === "code" || node.type === "inlineCode") {
      ranges.push({
        start: node.position.start.offset,
        end: node.position.end.offset,
        block: node.type === "code",
      });
    } else {
      node.children?.forEach(visit);
    }
  };
  visit(markdownParser.parse(markdown));
  return ranges;
}

/// 导入前：只把代码之外的行内样式标签换回占位符。
function extractInlineTokens(md) {
  const store = [];
  const prefix = inlineTokenPrefix(md);
  if (!md.includes('<span style="')) return [md, store, prefix];

  const codeRanges = markdownCodeRanges(md);
  let nextCode = 0;
  const out = md.replace(
    /<span style="([^"]*)">([\s\S]*?)<\/span>/g,
    (whole, css, text, offset) => {
      const end = offset + whole.length;
      while (codeRanges[nextCode]?.end <= offset) nextCode++;
      for (let i = nextCode; i < codeRanges.length && codeRanges[i].start < end; i++) {
        const range = codeRanges[i];
        // 普通带色文字可能包含一对反引号，遇到横跨代码的标签则保留原文。
        if (range.block || range.start <= offset || range.end >= end) return whole;
      }
      const fg = /(?:^|;)\s*color:\s*([^;]+)/.exec(css)?.[1];
      const bg = /background-color:\s*([^;]+)/.exec(css)?.[1];
      const textColor = hexToName(fg, COLOR_HEX);
      const backgroundColor = hexToName(bg, HIGHLIGHT_HEX);
      const underline = /(?:^|;)\s*text-decoration(?:-line)?:\s*underline\s*(?:;|$)/i.test(css);
      if (!textColor && !backgroundColor && !underline) return text;
      store.push({ text: unescapeHtml(text), textColor, backgroundColor, underline });
      return inlineToken(prefix, store.length - 1);
    }
  );
  return [out, store, prefix];
}

/// 载入后：还原文字和 Markdown 之外的行内样式。
function applyInlineTokens(blocks, store, prefix) {
  if (!store.length) return;
  const pattern = inlineTokenPattern(prefix);
  mapStyledText(blocks, (inline) => {
    if (!inline.text?.includes(prefix)) return [inline];
    const fragments = [];
    let last = 0;
    for (const match of inline.text.matchAll(pattern)) {
      const entry = store[Number(match[1])];
      if (!entry) continue;
      if (match.index > last) {
        fragments.push({ ...inline, text: inline.text.slice(last, match.index) });
      }
      const styles = { ...inline.styles };
      if (entry.textColor) styles.textColor = entry.textColor;
      if (entry.backgroundColor) styles.backgroundColor = entry.backgroundColor;
      if (entry.underline) styles.underline = true;
      fragments.push({ ...inline, text: entry.text, styles });
      last = match.index + match[0].length;
    }
    if (last < inline.text.length) {
      fragments.push({ ...inline, text: inline.text.slice(last) });
    }
    return fragments;
  });
}

// ── 格式工具栏 ───────────────────────────────────────────────//
// 选中文字时，把行内样式、块类型和颜色放在同一套工具栏里。

const INLINE_STYLES = [
  ["bold", "B", "粗体"], ["italic", "I", "斜体"], ["underline", "U", "下划线"],
  ["strike", "S", "删除线"], ["code", "</>", "行内代码"],
];

const BLOCK_KINDS = [
  ["paragraph", "正文"],
  ["heading", "标题 1", { level: 1 }],
  ["heading", "标题 2", { level: 2 }],
  ["heading", "标题 3", { level: 3 }],
  ["bulletListItem", "无序列表"],
  ["numberedListItem", "有序列表"],
  ["checkListItem", "待办"],
  ["quote", "引用"],
  ["codeBlock", "代码块"],
];

// 代码块语言。markdown 的 ```json 围栏本来就带语言，是原生支持的。
const CODE_LANGS = ["text", "json", "markdown", "javascript", "typescript",
                    "python", "bash", "sql", "yaml", "xml", "css", "go", "rust", "java"];

function ColorSwatches({ style, labelPrefix, colors, palette, active, onSelect }) {
  return colors.map(([name, label]) => {
    const pressed = (active[style] ?? "default") === name;
    return (
      <button key={name} type="button" className={"fn-tb-swatch" + (pressed ? " on" : "")}
              aria-label={labelPrefix + label} aria-pressed={pressed} title={labelPrefix + label}
              style={{ "--swatch": palette[name] }}
              onClick={() => onSelect(style, name)} />
    );
  });
}

function getCursorBlock(editor) {
  try {
    return editor.getTextCursorPosition()?.block ?? null;
  } catch {
    return null;
  }
}

function blockMatches(block, kind, props) {
  return block?.type === kind && (kind !== "heading" || block.props.level === props.level);
}

function DockToolbar({ editor, dark, typography, onTypographyChange }) {
  const [context, setContext] = useState({ block: null, active: {}, editable: true });
  const [menu, setMenu] = useState(null);
  const toolbarRef = useRef(null);
  const update = useCallback(() => {
    setContext({
      block: getCursorBlock(editor),
      active: editor.getActiveStyles(),
      editable: editor.isEditable,
    });
  }, [editor]);

  useEffect(() => {
    update();
    const tiptap = editor._tiptapEditor;
    tiptap.on("transaction", update);
    return () => tiptap.off("transaction", update);
  }, [editor, update]);

  useEffect(() => {
    if (!menu) return;
    const dismiss = (event) => {
      if (!toolbarRef.current?.contains(event.target)) setMenu(null);
    };
    const escape = (event) => {
      if (event.key !== "Escape") return;
      event.stopPropagation();
      setMenu(null);
    };
    document.addEventListener("pointerdown", dismiss, true);
    document.addEventListener("keydown", escape, true);
    return () => {
      document.removeEventListener("pointerdown", dismiss, true);
      document.removeEventListener("keydown", escape, true);
    };
  }, [menu]);

  const { block, active, editable } = context;
  const { family, size, inheritsFamily, inheritsSize, fonts } = typography;
  const fontLabel = fonts.find(({ id }) => id === family)?.label ?? "字体";
  const activeKind = BLOCK_KINDS.find(([kind, , props]) => blockMatches(block, kind, props));
  const language = block?.type === "codeBlock" ? (block.props.language || "text") : null;

  const apply = (action) => {
    if (!editor.isEditable) return;
    editor.focus();
    action();
    update();
  };

  const applyAndClose = (action) => {
    setMenu(null);
    apply(action);
  };

  const chooseTypography = (change) => {
    setMenu(null);
    editor.focus();
    onTypographyChange(change);
  };

  const changeSize = (delta) => {
    const next = Math.min(26, Math.max(12, Math.round(size) + delta));
    if (next !== size) chooseTypography({ size: next });
  };

  const popoverButton = (name, label, value, className = "") => (
    <button type="button" className={"fn-dock-btn fn-dock-picker " + className}
            aria-label={label} aria-expanded={menu === name} title={label}
            disabled={!editable} onClick={() => setMenu((current) => current === name ? null : name)}>
      <span>{value}</span><span className="fn-dock-chevron" aria-hidden="true" />
    </button>
  );
  const choice = (label, selected, onClick) => (
    <button key={label} type="button" className="fn-dock-option" aria-pressed={selected}
            onClick={onClick}>
      <span>{label}</span><span aria-hidden="true">{selected ? "✓" : ""}</span>
    </button>
  );

  const formatDisabled = !editable || Boolean(language);
  const colorMenu = menu === "textColor" || menu === "backgroundColor";

  return (
    <div ref={toolbarRef} className={"fn-dock" + (dark ? " dark" : "")}
         role="toolbar" aria-label="字样与格式" onMouseDown={(event) => event.preventDefault()}>
      <div className="fn-dock-group" role="group" aria-label="字体与字号">
        {popoverButton("font", "字体", fontLabel, "fn-dock-font")}
        <div className="fn-dock-size">
          <button type="button" className="fn-dock-btn" aria-label="减小字号" title="减小字号"
                  disabled={!editable || size <= 12} onClick={() => changeSize(-1)}>A−</button>
          <output className="fn-dock-size-value" title={inheritsSize ? "字号跟随全局" : "当前笔记字号"}>{size}pt</output>
          <button type="button" className="fn-dock-btn" aria-label="增大字号" title="增大字号"
                  disabled={!editable || size >= 26} onClick={() => changeSize(1)}>A+</button>
        </div>
      </div>
      <div className="fn-dock-group" role="group" aria-label="段落">
        {popoverButton("block", "段落字样", activeKind?.[1] ?? "段落字样", "fn-dock-block")}
        {language && popoverButton("language", "代码语言", language)}
      </div>
      <div className="fn-dock-group fn-dock-inline" role="group" aria-label="文字格式与色彩">
        <div className="fn-dock-marks">
          {INLINE_STYLES.map(([style, label, title]) => (
            <button key={style} type="button" className="fn-dock-btn" data-style={style}
                    aria-label={title} aria-pressed={!!active[style]} title={title}
                    disabled={formatDisabled} onClick={() => apply(() => editor.toggleStyles({ [style]: true }))}>
              {label}
            </button>
          ))}
        </div>
        <div className="fn-dock-color-pickers">
          {[
            ["textColor", "字色", COLOR_HEX], ["backgroundColor", "高亮", HIGHLIGHT_HEX],
          ].map(([kind, label, palette]) => (
            <button key={kind} type="button" className="fn-dock-btn fn-dock-picker"
                    aria-label={label} aria-expanded={menu === kind} title={label}
                    disabled={formatDisabled} onClick={() => setMenu(menu === kind ? null : kind)}>
              <span className="fn-dock-color-icon" aria-hidden="true"
                    style={{ "--sample": palette[active[kind]] }}>{kind === "textColor" ? "A" : "a"}</span>
              <span>{label}</span><span className="fn-dock-chevron" aria-hidden="true" />
            </button>
          ))}
        </div>
      </div>
      {menu && (
        <div className={"fn-dock-popover" + (colorMenu ? " fn-dock-popover-colors" : "")}
             role="group" aria-label={colorMenu ? (menu === "textColor" ? "字色选项" : "高亮选项") : "样式选项"}>
          {menu === "font" && <>
            {choice("跟随全局", inheritsFamily, () => chooseTypography({ family: "global" }))}
            {fonts.map(({ id, label }) =>
              choice(label, !inheritsFamily && family === id, () => chooseTypography({ family: id })))}
            <div className="fn-dock-menu-separator" />
            {choice("恢复全局默认", false, () => chooseTypography({ reset: true }))}
          </>}
          {menu === "block" && (
            <div className="fn-dock-options">
              {BLOCK_KINDS.map(([kind, label, props]) =>
                choice(label, blockMatches(block, kind, props), () => applyAndClose(() => {
                  const target = getCursorBlock(editor);
                  if (target && !blockMatches(target, kind, props)) {
                    editor.updateBlock(target, { type: kind, props });
                  }
                }))
              )}
            </div>
          )}
          {menu === "language" && language && (
            <div className="fn-dock-options">
              {CODE_LANGS.map((item) => choice(item, item === language, () => applyAndClose(() => {
                const target = getCursorBlock(editor);
                if (target?.type === "codeBlock") editor.updateBlock(target, { props: { language: item } });
              })))}
            </div>
          )}
          {colorMenu && (
            <ColorSwatches style={menu} labelPrefix={menu === "textColor" ? "文字" : "高亮"}
                           colors={menu === "textColor" ? TEXT_COLORS : HIGHLIGHT_COLORS}
                           palette={menu === "textColor" ? COLOR_HEX : HIGHLIGHT_HEX} active={active}
                           onSelect={(kind, value) => applyAndClose(() => editor.addStyles({ [kind]: value }))} />
          )}
        </div>
      )}
    </div>
  );
}

function FnFormatToolbar({ editor }) {
  const [selection, setSelection] = useState(null);
  const update = useCallback(() => {
    const sel = window.getSelection();
    const root = document.querySelector(".bn-editor");
    if (!editor.isEditable || !sel || sel.isCollapsed || !sel.rangeCount || !root) {
      setSelection(null);
      return;
    }
    const range = sel.getRangeAt(0);
    const rect = range.getBoundingClientRect();
    if (!root.contains(range.commonAncestorContainer) || (!rect.width && !rect.height)) {
      setSelection(null);
      return;
    }
    const blocks = editor.getSelection()?.blocks;
    const block = blocks?.length === 1 ? blocks[0] : null;
    const codeBlock = block?.type === "codeBlock" ? block : null;
    const below = rect.top < 140;
    const half = Math.min(218, window.innerWidth / 2);
    const x = Math.min(Math.max(rect.left + rect.width / 2, half), window.innerWidth - half);
    setSelection({
      x, y: below ? rect.bottom : rect.top, below, codeBlock,
      active: editor.getActiveStyles(),
    });
  }, [editor]);

  useEffect(() => {
    const unsubscribe = editor.onSelectionChange(update);
    document.addEventListener("selectionchange", update);
    window.addEventListener("resize", update);
    return () => {
      unsubscribe();
      document.removeEventListener("selectionchange", update);
      window.removeEventListener("resize", update);
    };
  }, [editor, update]);

  if (!selection) return null;
  const { x, y, below, active, codeBlock } = selection;

  const hold = (fn) => (e) => {
    e.preventDefault();
    e.stopPropagation();
    if (!editor.isEditable) return;
    fn();
    update();
  };
  const style = (s) => hold(() => editor.toggleStyles({ [s]: true }));
  const setColor = (key, value) => {
    if (!editor.isEditable) return;
    editor.addStyles({ [key]: value });
    update();
  };
  const setBlock = (kind, props) => hold(() => {
    const b = editor.getTextCursorPosition?.()?.block;
    if (b) editor.updateBlock(b, { type: kind, props: { ...(props || {}) } });
  });

  return (
    <div className={"fn-toolbar" + (below ? " below" : "")}
         role="toolbar" aria-label="文字格式"
         style={{ left: x, top: y }}
         onMouseDown={(e) => e.preventDefault()}>
      <div className="fn-tb-row">
        {INLINE_STYLES.map(([key, label, title]) => (
          <button key={key} className={"fn-tb-btn" + (active[key] ? " on" : "")}
                  aria-pressed={!!active[key]} title={title} onClick={style(key)}>{label}</button>
        ))}
        <span className="fn-tb-sep" />
        {BLOCK_KINDS.filter(([kind]) => !kind.endsWith("ListItem")).map(([kind, label, props]) => (
          <button key={label} className="fn-tb-btn fn-tb-wide"
                  onClick={setBlock(kind, props)} title={"转为" + label}>{label}</button>
        ))}
      </div>
      <div className="fn-tb-row fn-tb-colors">
        <span className="fn-tb-label">字色</span>
        <ColorSwatches style="textColor" labelPrefix="文字" colors={TEXT_COLORS}
                       palette={COLOR_HEX} active={active} onSelect={setColor} />
        <span className="fn-tb-sep" />
        <span className="fn-tb-label">高亮</span>
        <ColorSwatches style="backgroundColor" labelPrefix="高亮" colors={HIGHLIGHT_COLORS}
                       palette={HIGHLIGHT_HEX} active={active} onSelect={setColor} />
      </div>
      {codeBlock && (
        <div className="fn-tb-row">
          <span className="fn-tb-label">代码语言</span>
          {CODE_LANGS.map((language) => {
            const pressed = codeBlock.props.language === language;
            return (
              <button key={language} className={"fn-tb-btn" + (pressed ? " on" : "")}
                      aria-pressed={pressed} title={"代码块语言 " + language}
                      onClick={hold(() => editor.updateBlock(codeBlock.id, { props: { language } }))}>
                {language}
              </button>
            );
          })}
        </div>
      )}
    </div>
  );
}

function App() {
  const [systemDark, setSystemDark] = useState(prefersDark);
  // "auto" | "light" | "dark" —— Swift 可以通过 window.FloatNotes.setTheme() 覆盖
  const [themeMode, setThemeMode] = useState("auto");
  const dark = themeMode === "auto" ? systemDark : themeMode === "dark";
  const [formatBarVisible, setFormatBarVisible] = useState(false);
  const [typography, setTypography] = useState({
    family: "system", size: 16, inheritsFamily: true, inheritsSize: true, fonts: [],
  });
  const saveRevision = useRef(0);
  const postedRevision = useRef(0);
  const loading = useRef(false);
  const loadInFlight = useRef(Promise.resolve());

  const editor = useCreateBlockNote({
    dictionary: zh,
    uploadFile: async (file) => {
      const name = await requestUpload(file);
      if (!name) throw new Error("图片保存失败");
      return `floatnotes://media/${name}`;
    },
  });

  const emitChange = useCallback(async () => {
    if (loading.current) return;
    const revision = ++saveRevision.current;
    try {
      const md = await serializeMarkdown(editor);
      if (revision !== saveRevision.current) return;
      // 诊断用：真实打字到底有没有触发 onChange。
      // 「字进不去编辑器」和「进了但回调没触发」是两种完全不同的故障，
      // 没有这个计数器就只能靠猜。
      window.__fnChangeCount = (window.__fnChangeCount || 0) + 1;
      post({ type: "change", markdown: md });
      postedRevision.current = revision;
    } catch (e) {
      log("Markdown 导出失败: " + e);
    }
  }, [editor]);

  // 暴露给 Swift 调用的 API
  useEffect(() => {
    window.FloatNotes = {
      load(markdown) {
        if (!markdown?.trim()) return;
        loadInFlight.current = loadInFlight.current.then(async () => {
          try {
            // 还原样式后再更新编辑器，避免自动保存中间的占位符。
            const [withTokens, store, prefix] = extractInlineTokens(markdown);
            const blocks = await editor.tryParseMarkdownToBlocks(withTokens);
            if (blocks?.length) {
              applyInlineTokens(blocks, store, prefix);
              // 读取磁盘不是本地编辑，不应触发回写或标成待保存。
              loading.current = true;
              try {
                editor.replaceBlocks(editor.document, blocks);
              } finally {
                loading.current = false;
              }
              log("已载入 " + blocks.length + " 个块"
                  + (store.length ? "（含 " + store.length + " 处行内样式）" : ""));
            }
          } catch (e) {
            log("载入失败: " + e);
          }
        });
        return loadInFlight.current;
      },
      exportNow() {
        void emitChange();
      },
      async flushForClose() {
        await loadInFlight.current;
        // Swift 已收到这一版时，由它同步刷掉已排队的防抖写入。
        if (postedRevision.current === saveRevision.current) return null;
        let revision, markdown;
        do {
          revision = saveRevision.current;
          markdown = await serializeMarkdown(editor);
        } while (revision !== saveRevision.current);
        return markdown;
      },
      focus() {
        editor.focus();
      },
      setEditable(v) {
        // Tiptap 默认会把可编辑状态切换也发成一次内容更新。
        editor._tiptapEditor.setEditable(!!v, false);
      },
      setFontSize(px) {
        const n = Number(px);
        if (Number.isFinite(n) && n >= 8 && n <= 48) {
          document.documentElement.style.setProperty("--fn-font-size", n + "px");
        }
      },
      setFormatBarVisible(visible) {
        setFormatBarVisible(Boolean(visible));
      },
      setNoteTypography(value) {
        setTypography(value);
      },
      // 笔记背景图。key 是 BackgroundCatalog 里的文件名（不含扩展名），
      // "none" 表示不要背景。isDark 决定用深护罩还是浅护罩。
      setBackground(key, isDark) {
        const body = document.body;
        if (!key || key === "none") {
          body.classList.remove("fn-has-bg", "fn-bg-dark");
          body.style.backgroundImage = "";
          return;
        }
        body.classList.add("fn-has-bg");
        body.classList.toggle("fn-bg-dark", !!isDark);
        const url = "floatnotes://bg/" + key + ".jpg";
        body.style.backgroundImage = 'url("' + url + '")';
        // 报一下加载结果 —— scheme 没配对的话这里会立刻暴露
        const probe = new Image();
        probe.onload = () => log("背景已加载：" + key + " " + probe.naturalWidth + "×" + probe.naturalHeight);
        probe.onerror = () => log("背景加载失败：" + key + "（" + url + "）");
        probe.src = url;

        // ★ 背景反过来决定主题。
        //   浅底必须配浅色主题（深字），深底必须配深色主题（浅字）——
        //   否则会出现「深字压深底」这种完全看不清的组合。
        //   所以只要选了背景，就由背景说了算，忽略单独的主题设置。
        window.dispatchEvent(
          new CustomEvent("fn-theme", { detail: isDark ? "dark" : "light" })
        );
        log("背景主题：跟随背景 → " + (isDark ? "深色" : "浅色"));
      },

      // 正文字体（CSS font-family 字符串）
      setFontFamily(css) {
        if (typeof css === "string" && css.trim()) {
          document.documentElement.style.setProperty("--fn-font-family", css);
        }
      },
      // 追加一段 Markdown 到文档末尾（今日笔记用）
      _startAppend(md) {
        window.__fnAppend = { done: false, ok: false };
        (async () => {
          try {
            const blocks = await editor.tryParseMarkdownToBlocks(md);
            if (!blocks || !blocks.length) {
              window.__fnAppend = { done: true, ok: false };
              return;
            }
            const doc = editor.document;
            const last = doc[doc.length - 1];
            if (last) {
              editor.insertBlocks(blocks, last, "after");
            } else {
              editor.replaceBlocks(doc, blocks);
            }
            window.__fnAppend = { done: true, ok: true };
          } catch (e) {
            log("追加失败: " + e);
            window.__fnAppend = { done: true, ok: false };
          }
        })();
        return "started";
      },
      setTheme(mode) {
        window.dispatchEvent(
          new CustomEvent("fn-theme", {
            detail: ["auto", "light", "dark"].includes(mode) ? mode : "auto",
          })
        );
      },
      // 导出用：把当前文档转成 HTML，结果写进全局变量供 Swift 轮询。
      // 注意 blocksToHTMLLossy 是「同步」返回字符串的（不像 markdown 那两个是 async），
      // 所以这里用 async IIFE 包一层，避免直接 .then 报 "not a function"。
      _startHTMLExport() {
        window.__fnHtml = { done: false, value: null };
        (async () => {
          try {
            const v = await editor.blocksToHTMLLossy(editor.document);
            window.__fnHtml = { done: true, value: v || "" };
          } catch (e) {
            log("HTML 导出失败: " + e);
            window.__fnHtml = { done: true, value: null };
          }
        })();
        return "started";
      },
      // Swift 回传附件保存结果
      _uploadResult(id, filename) {
        const fn = pendingUploads.get(id);
        if (fn) fn(filename);
      },
      // 自检用：导出真正的 markdown（落盘用的就是它）
      _startMarkdownExport() {
        window.__fnMd = { done: false, value: null };
        (async () => {
          try {
            window.__fnMd = { done: true, value: await serializeMarkdown(editor) };
          } catch (e) {
            window.__fnMd = { done: true, value: "ERR " + e };
          }
        })();
        return "started";
      },

      // 自检用：插入一个图片块
      _insertImage(url, caption) {
        const block = { type: "image", props: { url, caption: caption || "" } };
        let ref = null;
        try { ref = editor.getTextCursorPosition().block; } catch (e) { ref = null; }
        if (!ref) ref = editor.document[editor.document.length - 1];
        if (ref) editor.insertBlocks([block], ref, "after");
        else editor.replaceBlocks(editor.document, [block]);
        return "inserted";
      },

      // 自检用：滚动相关度量
      _scrollInfo() {
        const pick = (sel) => {
          const el = document.querySelector(sel);
          if (!el) return null;
          const cs = getComputedStyle(el);
          return {
            sel,
            overflowY: cs.overflowY,
            scrollH: el.scrollHeight,
            clientH: el.clientHeight,
            canScroll: el.scrollHeight > el.clientHeight + 2,
          };
        };
        return JSON.stringify({
          html: pick("html"),
          body: pick("body"),
          container: pick(".bn-container"),
          editor: pick(".bn-editor"),
          viewportH: window.innerHeight,
        });
      },

      // 自检用：真的滚一下，返回滚动前后的 scrollTop
      _tryScroll(delta) {
        const cands = [".bn-container", ".bn-editor", "body", "html"];
        for (const sel of cands) {
          const el = document.querySelector(sel);
          if (!el) continue;
          const before = el.scrollTop;
          el.scrollTop = before + delta;
          if (el.scrollTop !== before) {
            return JSON.stringify({ ok: true, sel, before, after: el.scrollTop });
          }
        }
        return JSON.stringify({ ok: false, reason: "没有元素能滚动" });
      },

      // 自检用：验证背景图能不能经 floatnotes://bg/ 取到
      _startBgProbe(key) {
        window.__fnBg = { done: false, ok: false, w: 0, h: 0 };
        const img = new Image();
        img.onload = () => {
          window.__fnBg = { done: true, ok: true, w: img.naturalWidth, h: img.naturalHeight };
        };
        img.onerror = () => { window.__fnBg = { done: true, ok: false, w: 0, h: 0 }; };
        img.src = "floatnotes://bg/" + key + ".jpg";
        return "started";
      },
      // 自检用：当前背景状态
      _bgState() {
        const cs = getComputedStyle(document.body);
        return JSON.stringify({
          hasClass: document.body.classList.contains("fn-has-bg"),
          isDark: document.body.classList.contains("fn-bg-dark"),
          bg: cs.backgroundImage.slice(0, 80),
        });
      },
      isBlankAt(x, y) {
        return isBlankTarget(document.elementFromPoint(x, y));
      },
      // 自检用
      async status() {
        const md = await editor.blocksToMarkdownLossy(editor.document);
        return { blocks: editor.document.length, markdownLength: md.length };
      },

      // 自检用：选中正文和代码，点击真正的工具栏。Swift 从自动保存的文件核对结果。
      async _editorProbe(probeText, adjacentText) {
        const out = {};
        const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
        const pm = editor._tiptapEditor;
        const toolbar = () => document.querySelector(".fn-toolbar");
        const button = (title) => [...(toolbar()?.querySelectorAll("button") ?? [])]
          .find((item) => item.title === title);

        const select = async (type, exactText) => {
          let range;
          pm.state.doc.descendants((node, pos, parent) => {
            if (range || !node.isText || parent?.type.name !== type) return;
            const start = exactText ? node.text.indexOf(exactText) : 0;
            const length = exactText?.length ?? Math.min(6, node.text.length);
            if (start >= 0 && length) range = { from: pos + start, to: pos + start + length };
          });
          if (!range) return false;
          editor.focus();
          pm.commands.setTextSelection(range);
          // WebKit 有时只更新编辑器内部的选区，等浏览器选区同步后再检查工具栏。
          await wait(80);
          document.dispatchEvent(new Event("selectionchange"));
          await wait(120);
          return true;
        };

        try {
          out.blockTypes = Object.keys(editor.schema.blockSpecs || {});
          out.styleSpecs = Object.keys(editor.schema.styleSpecs || {});
          out.selectionMade = await select("paragraph", probeText);
          out.ourToolbarShownOnDomSelection = !!toolbar();
          out.ourToolbarButtons = toolbar()?.querySelectorAll("button").length ?? 0;
          out.bnToolbarFoundOnDomSelection = !!document.querySelector(".bn-formatting-toolbar");
          out.codeLanguageRowOnParagraph = !!button("代码块语言 python");
          if (out.ourToolbarShownOnDomSelection) {
            if (adjacentText) button("粗体")?.click();
            button("文字红")?.click();
            await wait(100);
            out.clickRedApplied = button("文字红")?.getAttribute("aria-pressed") === "true";
            button("高亮黄")?.click();
            await wait(100);
            out.clickHighlightChanged = button("高亮黄")?.getAttribute("aria-pressed") === "true";
          }
          if (adjacentText && await select("paragraph", adjacentText)) {
            button("高亮绿")?.click();
          }
          if (await select("codeBlock")) {
            out.codeLanguageRowOnCodeBlock = !!button("代码块语言 python");
            button("代码块语言 python")?.click();
            await wait(100);
            out.codeLangSet = !!document.querySelector('[data-content-type="codeBlock"][data-language="python"]');
          }
        } catch (e) {
          out.error = String(e);
        }
        window.__fnEditorProbe = JSON.stringify(out);
      },

      // 自检：跑一遍图片粘贴的完整链路
      // 构造 File → 交给 Swift 落盘 → 再用 floatnotes:// 取回来，验证 scheme 真的能供图
      async _testImage(b64, mime) {
        try {
          const bin = atob(b64);
          const arr = new Uint8Array(bin.length);
          for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
          const file = new File([arr], "selftest.png", { type: mime || "image/png" });

          const name = await requestUpload(file);
          if (!name) return JSON.stringify({ ok: false, reason: "Swift 未回传文件名" });

          const url = `floatnotes://media/${name}`;

          // 用真实 <img> 加载来验证 —— 这才是编辑器显示图片时走的路径
          const img = new Image();
          const loaded = await new Promise((resolve) => {
            const t = setTimeout(() => resolve(false), 8000);
            img.onload = () => { clearTimeout(t); resolve(true); };
            img.onerror = () => { clearTimeout(t); resolve(false); };
            img.src = url;
          });

          return JSON.stringify({
            ok: loaded && img.naturalWidth > 0,
            filename: name,
            width: img.naturalWidth,
            height: img.naturalHeight,
            src: url,
          });
        } catch (e) {
          return JSON.stringify({ ok: false, reason: String(e) });
        }
      },

      // 启动图片自检并把结果写进全局变量，供 Swift 轮询读取。
      // （不用 Promise 回传是因为 WKWebView 的 callAsyncJavaScript 在本机 SDK 上
      //   拿不到返回值，而 evaluateJavaScript 是可靠的。）
      _startImageTest(b64, mime) {
        window.__fnProbe = { done: false, value: null };
        this._testImage(b64, mime)
          .then((v) => { window.__fnProbe = { done: true, value: v }; })
          .catch((e) => {
            window.__fnProbe = {
              done: true,
              value: JSON.stringify({ ok: false, reason: String(e) }),
            };
          });
        return "started";
      },
    };
    log("BlockNote 已初始化，块数=" + editor.document.length);
    post({ type: "ready" });
  }, [editor, emitChange]);

  // 跟随系统深浅色
  useEffect(() => {
    const mq = window.matchMedia("(prefers-color-scheme: dark)");
    const onChange = (e) => setSystemDark(e.matches);
    mq.addEventListener?.("change", onChange);
    return () => mq.removeEventListener?.("change", onChange);
  }, []);

  // 粘贴图片时显式插成「内嵌图片」块。
  //
  // BlockNote 自带的插入逻辑是按 MIME 逐个块规格匹配，最后一个匹配的赢；
  // 但它的 checkMIMETypesMatch 对 "*/*" 的处理是要求类型段相等，
  // 结果什么都匹配不上，退回默认的 "file" 块 —— 用户看到的是个文件附件，
  // 不是内嵌图片。这里直接接管，保证粘进来就是图。
  useEffect(() => {
    const insertImageBlock = (url) => {
      const block = { type: "image", props: { url } };
      let ref = null;
      try {
        ref = editor.getTextCursorPosition().block;
      } catch (e) {
        ref = null;
      }
      if (!ref) ref = editor.document[editor.document.length - 1];
      if (ref) editor.insertBlocks([block], ref, "after");
      else editor.replaceBlocks(editor.document, [block]);
    };

    const looksLikeImage = (item, file) => {
      const t = (item.type || file?.type || "").toLowerCase();
      if (t.startsWith("image/")) return true;
      return /\.(png|jpe?g|gif|webp|heic|heif|tiff?|bmp)$/i.test(file?.name || "");
    };

    const onPaste = async (e) => {
      const dt = e.clipboardData;
      if (!dt) return;

      const items = Array.from(dt.items || []);
      const target = items.find((it) => {
        if (it.kind !== "file") return false;
        return looksLikeImage(it, it.getAsFile());
      });
      if (!target) return;

      const file = target.getAsFile();
      if (!file) return;

      log("粘贴图片：" + items.map((it) =>
        it.kind + ":" + (it.type || "-") + ":" + (it.getAsFile()?.name || "-")
      ).join(" | "));

      // 抢在 BlockNote 自己的处理之前
      e.preventDefault();
      e.stopPropagation();

      const name = await requestUpload(file);
      if (!name) return;
      insertImageBlock(`floatnotes://media/${name}`);
    };

    // 拖拽图片进来走的是另一条路（drop 而不是 paste），
    // BlockNote 自己那套会建成「文件附件」块。这里一并接管，保持和粘贴一致。
    const onDrop = async (e) => {
      const dt = e.dataTransfer;
      if (!dt) return;
      const files = Array.from(dt.files || []);
      const img = files.find((f) => looksLikeImage({ type: f.type }, f));
      if (!img) return;

      e.preventDefault();
      e.stopPropagation();

      const name = await requestUpload(img);
      if (!name) return;
      insertImageBlock(`floatnotes://media/${name}`);
    };

    document.addEventListener("paste", onPaste, true);
    document.addEventListener("drop", onDrop, true);
    return () => {
      document.removeEventListener("paste", onPaste, true);
      document.removeEventListener("drop", onDrop, true);
    };
  }, [editor]);

  // 主题覆盖
  useEffect(() => {
    const h = (e) => setThemeMode(e.detail || "auto");
    window.addEventListener("fn-theme", h);
    return () => window.removeEventListener("fn-theme", h);
  }, []);

  const changeTypography = (change) => {
    // 先更新本地数值，快速连续点字号时每次都会生效，Swift 回传最终有效设置。
    setTypography((current) => ({
      ...current,
      ...(change.size !== undefined ? { size: change.size, inheritsSize: false } : {}),
      ...(change.family ? {
        family: change.family === "global" ? current.family : change.family,
        inheritsFamily: change.family === "global",
      } : {}),
    }));
    post({ type: "typographyChange", ...change });
  };

  return (
    <div className="fn-app">
      {formatBarVisible && <DockToolbar editor={editor} dark={dark} typography={typography}
                                         onTypographyChange={changeTypography} />}
      <BlockNoteView
        editor={editor}
        theme={dark ? "dark" : "light"}
        formattingToolbar={false}
        onChange={emitChange}
      />
      {!formatBarVisible && <FnFormatToolbar editor={editor} />}
    </div>
  );
}

// 全局兜底
window.addEventListener("error", (e) => log("运行时错误: " + e.message));
window.addEventListener("unhandledrejection", (e) =>
  log("未处理的 Promise 拒绝: " + (e.reason?.message ?? e.reason))
);

createRoot(document.getElementById("root")).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>
);
