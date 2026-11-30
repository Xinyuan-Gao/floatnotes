import React, { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { createRoot } from "react-dom/client";
import { BlockNoteSchema, blockToNode, createBlockSpec, inlineContentToNodes } from "@blocknote/core";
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
  if (el.closest(".fn-toolbar, .fn-dock, .fn-format-popover")) return false;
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
const activeUploads = new Set();
let uploadSeq = 0;

function requestUpload(file) {
  const upload = new Promise((resolve) => {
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
  activeUploads.add(upload);
  const cleanup = () => activeUploads.delete(upload);
  upload.then(cleanup, cleanup);
  return upload;
}

// ── 编辑器 ─────────────────────────────────────────────────
// BlockNote 的 Markdown 转换器支持 <hr>，默认块集合会将其丢弃。
const renderHorizontalRule = () => ({ dom: document.createElement("hr") });
const editorSchema = BlockNoteSchema.create().extend({
  blockSpecs: {
    horizontalRule: createBlockSpec(
      { type: "horizontalRule", propSchema: {}, content: "none" },
      {
        parse: (element) => element.tagName === "HR" ? {} : undefined,
        render: renderHorizontalRule,
        toExternalHTML: renderHorizontalRule,
      },
    )(),
  },
});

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
  ["red", "红"], ["orange", "橙"], ["yellow", "黄"],
  ["green", "绿"], ["blue", "蓝"], ["purple", "紫"], ["pink", "粉"], ["gray", "灰"],
];
const HIGHLIGHT_COLORS = [
  ["red", "红"], ["orange", "橙"], ["yellow", "黄"],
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

async function parseEditorMarkdown(editor, markdown) {
  const [withTokens, store, prefix] = extractInlineTokens(markdown);
  const blocks = await editor.tryParseMarkdownToBlocks(withTokens) ?? [];
  if (blocks.length) applyInlineTokens(blocks, store, prefix);
  return blocks;
}

const AI_ACTIONS = [
  ["summarize", "提炼要点"],
  ["rewrite", "润色改写"],
  ["translate", "中英互译"],
  ["explain", "解释概念"],
  ["checklist", "转为待办清单"],
  ["custom", "自由指令…"],
];

function selectedText(editor) {
  const { doc, selection } = editor._tiptapEditor.state;
  return !selection.empty && doc.textBetween(selection.from, selection.to, "\n").trim();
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

const TEXT_STYLE_SLOTS = {
  body: { label: "正文", short: "正文", size: 16, min: 12, max: 28 },
  h1: { label: "标题 1", short: "H1", size: 26, min: 16, max: 48 },
  h2: { label: "标题 2", short: "H2", size: 21, min: 14, max: 40 },
  h3: { label: "标题 3", short: "H3", size: 18, min: 13, max: 32 },
  quote: { label: "引用", short: "引用", size: 16, min: 12, max: 28 },
};
const DEFAULT_FONT_CSS = '-apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif';
const DEFAULT_TEXT_STYLES = {
  styles: Object.fromEntries(Object.entries(TEXT_STYLE_SLOTS).map(([slot, { size }]) => [slot, {
    family: "system", cssFamily: DEFAULT_FONT_CSS, size,
    bold: slot.startsWith("h"), italic: false, color: "default",
    inheritsFamily: true, inheritsSize: true, own: false,
  }])),
  fonts: [],
};

function styleSlotForBlock(block) {
  if (!block) return "body";
  if (block.type === "heading") {
    const slot = `h${block.props.level || 1}`;
    return Object.hasOwn(TEXT_STYLE_SLOTS, slot) ? slot : null;
  }
  if (block.type === "quote") return "quote";
  return ["paragraph", "bulletListItem", "numberedListItem", "checkListItem"].includes(block.type)
    ? "body" : null;
}

function writeTextStyleCSS(styles) {
  const root = document.documentElement.style;
  for (const [slot, appearance] of Object.entries(styles)) {
    const prefix = `--fn-style-${slot}-`;
    root.setProperty(prefix + "font", appearance.cssFamily);
    root.setProperty(prefix + "size", `${appearance.size}px`);
    root.setProperty(prefix + "weight", appearance.bold ? "700" : "400");
    root.setProperty(prefix + "italic", appearance.italic ? "italic" : "normal");
    if (COLOR_HEX[appearance.color]) {
      root.setProperty(prefix + "color", COLOR_HEX[appearance.color]);
    } else {
      root.removeProperty(prefix + "color");
    }
  }
}

// 代码块语言。markdown 的 ```json 围栏本来就带语言，是原生支持的。
const CODE_LANGS = ["text", "json", "markdown", "javascript", "typescript",
                    "python", "bash", "sql", "yaml", "xml", "css", "go", "rust", "java"];

function getCursorBlock(editor) {
  try {
    return editor.getTextCursorPosition()?.block ?? null;
  } catch {
    return null;
  }
}

function getFormattingContext(editor) {
  const blocks = editor.getSelection()?.blocks;
  return {
    block: blocks?.[0] ?? getCursorBlock(editor),
    singleBlock: !blocks || blocks.length <= 1,
  };
}

function blockMatches(block, kind, props) {
  return block?.type === kind && (kind !== "heading" || block.props.level === props.level);
}

const FORMAT_GUTTER = 6;
const FORMAT_GAP = 6;

function clamp(value, min, max) {
  return Math.max(min, Math.min(value, max));
}

function useFloatingPosition(ref, rect) {
  const [position, setPosition] = useState(null);

  useLayoutEffect(() => {
    if (!rect || !ref.current) return;
    const { width, height } = ref.current.getBoundingClientRect();
    const maxLeft = window.innerWidth - width - FORMAT_GUTTER;
    const above = rect.top - FORMAT_GAP - FORMAT_GUTTER;
    const below = window.innerHeight - rect.bottom - FORMAT_GAP - FORMAT_GUTTER;
    const top = above >= height || above > below
      ? rect.top - FORMAT_GAP - height
      : rect.bottom + FORMAT_GAP;
    setPosition({
      left: clamp(rect.left + rect.width / 2 - width / 2, FORMAT_GUTTER, maxLeft),
      top: clamp(top, FORMAT_GUTTER, window.innerHeight - height - FORMAT_GUTTER),
    });
  }, [rect, ref]);

  return position;
}

function FormatPopover({ kind, anchor, dark, toolbarPosition, popoverRef, children }) {
  const [position, setPosition] = useState(null);

  useLayoutEffect(() => {
    const dock = anchor.closest(".fn-dock");
    const reposition = () => {
      if (!popoverRef.current || !anchor.isConnected) return;
      const trigger = anchor.getBoundingClientRect();
      const edge = dock?.getBoundingClientRect() ?? trigger;
      const surface = popoverRef.current;
      const { width } = surface.getBoundingClientRect();
      const height = surface.scrollHeight + surface.offsetHeight - surface.clientHeight;
      const above = edge.top - FORMAT_GAP - FORMAT_GUTTER;
      const below = window.innerHeight - edge.bottom - FORMAT_GAP - FORMAT_GUTTER;
      const opensBelow = below >= height || below >= above;
      const maxHeight = Math.max(0, opensBelow ? below : above);
      const top = opensBelow
        ? edge.bottom + FORMAT_GAP
        : edge.top - FORMAT_GAP - Math.min(height, maxHeight);
      setPosition({
        maxHeight,
        top,
        left: clamp(trigger.left, FORMAT_GUTTER, window.innerWidth - width - FORMAT_GUTTER),
      });
    };
    reposition();
    window.addEventListener("resize", reposition);
    const observer = dock && typeof ResizeObserver !== "undefined" ? new ResizeObserver(reposition) : null;
    if (observer) observer.observe(dock);
    return () => {
      observer?.disconnect();
      window.removeEventListener("resize", reposition);
    };
  }, [anchor, popoverRef, toolbarPosition]);

  const isColor = kind === "textColor" || kind === "backgroundColor";
  const variant = isColor ? " fn-format-palette"
    : kind === "typography" ? " fn-format-typography fn-text-style-panel" : "";
  const label = {
    textColor: "字色选项", backgroundColor: "高亮选项", block: "段落字样选项",
    language: "代码语言选项", typography: "字体与字号", ai: "选字 AI 指令",
  }[kind];

  return createPortal(
    <div ref={popoverRef} className={"fn-format-popover" + variant + (dark ? " dark" : "")}
         data-format-menu={kind} role="group" aria-label={label}
         style={position ?? { visibility: "hidden", left: 0, top: 0 }}
         onMouseDown={(event) => event.preventDefault()}>
      {children}
    </div>,
    document.body,
  );
}

function FormatOption({ label, selected, css, fontId, onClick }) {
  return (
    <button type="button" className="fn-format-option" data-font={fontId} aria-pressed={selected} onClick={onClick}>
      <span style={css ? { fontFamily: css } : undefined}>{label}</span>
      <span className="fn-format-option-check" aria-hidden="true">{selected ? "✓" : ""}</span>
    </button>
  );
}

function FontSizeStepper({ slot, appearance, editable, onChange }) {
  const { size, inheritsSize } = appearance;
  const min = appearance.minSize ?? TEXT_STYLE_SLOTS[slot].min;
  const max = appearance.maxSize ?? TEXT_STYLE_SLOTS[slot].max;
  return (
    <div className="fn-format-stepper">
      <button type="button" className="fn-format-button" aria-label="减小字号" title="减小字号"
              disabled={!editable || size <= min} onClick={() => onChange({ step: -1 })}>−</button>
      <output className="fn-format-size" title={inheritsSize ? "继承默认字号" : "当前样式字号"}>{size}pt</output>
      <button type="button" className="fn-format-button" aria-label="增大字号" title="增大字号"
              disabled={!editable || size >= max} onClick={() => onChange({ step: 1 })}>+</button>
    </div>
  );
}

function FormatPalette({ kind, active, onSelect }) {
  const text = kind === "textColor";
  const title = text ? "字色" : "高亮";
  const colors = text ? TEXT_COLORS : HIGHLIGHT_COLORS;
  const palette = text ? COLOR_HEX : HIGHLIGHT_HEX;
  const current = active[kind] ?? "default";

  return (
    <>
      <div className="fn-format-palette-head">
        <span>{title}</span>
        <button type="button" className="fn-format-reset" aria-pressed={current === "default"}
                onClick={() => onSelect("default")}>恢复默认</button>
      </div>
      <div className="fn-format-swatches">
        {colors.map(([name, label]) => {
          const accessibleLabel = (text ? "文字" : "高亮") + label;
          return (
            <button key={name} type="button" className="fn-format-swatch"
                    aria-label={accessibleLabel} aria-pressed={current === name} title={accessibleLabel}
                    style={{ "--swatch": palette[name] }} onClick={() => onSelect(name)} />
          );
        })}
      </div>
    </>
  );
}

function TextStylePanel({ slot, showCodeHint, textStyles, editable, onSelectSlot, onChange, onReset, onPromote, onPin }) {
  const [promoted, setPromoted] = useState(false);
  const appearance = textStyles.styles[slot];
  const { label } = TEXT_STYLE_SLOTS[slot];

  return (
    <>
      <div className="fn-style-slots" role="group" aria-label="段落样式">
        {Object.entries(TEXT_STYLE_SLOTS).map(([id, item]) => (
          <button key={id} type="button" className="fn-style-slot fn-format-button" data-slot={id}
                  aria-label={item.label} aria-pressed={slot === id} onClick={() => {
                    setPromoted(false);
                    onSelectSlot(id);
                  }}>
            {item.short}
          </button>
        ))}
      </div>
      <div className="fn-style-scope" role="status">
        {promoted ? "已设为全部笔记默认"
          : showCodeHint ? "代码块保持等宽字体" : `同步修改本篇全部「${label}」`}
      </div>
      <div className="fn-style-controls">
        <div className="fn-format-size-row">
          <span>字号</span>
          <FontSizeStepper slot={slot} appearance={appearance} editable={editable} onChange={onChange} />
        </div>
        <div className="fn-style-marks" role="group" aria-label="样式字形">
          <button type="button" className="fn-format-button fn-format-mark" data-style="bold"
                  aria-label="样式加粗" title="样式加粗" aria-pressed={appearance.bold}
                  disabled={!editable} onClick={() => onChange({ bold: !appearance.bold })}>B</button>
          <button type="button" className="fn-format-button fn-format-mark" data-style="italic"
                  aria-label="样式斜体" title="样式斜体" aria-pressed={appearance.italic}
                  disabled={!editable} onClick={() => onChange({ italic: !appearance.italic })}>I</button>
        </div>
      </div>
      <div className="fn-style-colors" role="group" aria-label="样式字色">
        <button type="button" className="fn-style-default fn-format-button" aria-label="样式字色默认"
                title="样式字色默认" aria-pressed={appearance.color === "default"}
                disabled={!editable} onClick={() => onChange({ color: "default" })}>默认</button>
        <div className="fn-format-swatches">
          {TEXT_COLORS.map(([name, nameLabel]) => (
            <button key={name} type="button" className="fn-format-swatch"
                    aria-label={`样式${nameLabel}`} title={`样式${nameLabel}`}
                    aria-pressed={appearance.color === name} style={{ "--swatch": COLOR_HEX[name] }}
                    disabled={!editable} onClick={() => onChange({ color: name })} />
          ))}
        </div>
      </div>
      <div className="fn-format-options">
        <FormatOption label="跟随全局" fontId="global" selected={appearance.inheritsFamily}
                      onClick={() => onChange({ family: "global" })} />
        {textStyles.fonts.map(({ id, label, css }) => (
          <FormatOption key={id} label={label} fontId={id} css={css}
                        selected={!appearance.inheritsFamily && appearance.family === id}
                        onClick={() => onChange({ family: id })} />
        ))}
      </div>
      <div className="fn-style-actions fn-format-popover-footer">
        <button type="button" className="fn-format-option" disabled={!editable} onClick={onReset}>
          还原「{label}」默认
        </button>
        <button type="button" className="fn-format-option" disabled={!editable} onClick={() => {
          onPromote();
          setPromoted(true);
        }}>设为全部笔记默认</button>
        {onPin && <button type="button" className="fn-format-option" onClick={onPin}>固定顶部格式栏</button>}
      </div>
    </>
  );
}

function FormatToolbar({ editor, dark, textStyles, onTextStyleChange, selection, onPin,
                         aiEnabled, onAskAI }) {
  const floating = Boolean(selection);
  const [context, setContext] = useState({
    block: null, singleBlock: true, active: {}, editable: editor.isEditable, hasSelection: false,
  });
  const [menu, setMenu] = useState(null);
  const toolbarRef = useRef(null);
  const popoverRef = useRef(null);
  const position = useFloatingPosition(toolbarRef, selection?.rect);
  const menuOpen = Boolean(menu);

  const update = useCallback(() => {
    setContext({
      ...getFormattingContext(editor),
      active: editor.getActiveStyles(),
      editable: editor.isEditable,
      hasSelection: Boolean(selectedText(editor)),
    });
  }, [editor]);

  useEffect(() => {
    update();
    const tiptap = editor._tiptapEditor;
    tiptap.on("transaction", update);
    return () => tiptap.off("transaction", update);
  }, [editor, update]);

  useEffect(() => {
    if ((!aiEnabled || !context.hasSelection) && menu?.kind === "ai") setMenu(null);
  }, [aiEnabled, context.hasSelection, menu?.kind]);

  useEffect(() => {
    if (!menuOpen) return;
    const dismissMenu = () => setMenu(null);
    const dismiss = (event) => {
      if (toolbarRef.current?.contains(event.target) || popoverRef.current?.contains(event.target)) return;
      // 首次点外部只关闭浮层，保留正文选区。之后的点击照常交给编辑器。
      if (event.button === 0) {
        event.preventDefault();
        event.stopPropagation();
      }
      dismissMenu();
    };
    const escape = (event) => {
      if (event.key !== "Escape") return;
      event.preventDefault();
      event.stopImmediatePropagation();
      dismissMenu();
    };
    post({ type: "formatMenuState", open: true });
    document.addEventListener("pointerdown", dismiss, true);
    window.addEventListener("keydown", escape, true);
    window.addEventListener("fn-dismiss-format-menu", dismissMenu);
    return () => {
      document.removeEventListener("pointerdown", dismiss, true);
      window.removeEventListener("keydown", escape, true);
      window.removeEventListener("fn-dismiss-format-menu", dismissMenu);
      post({ type: "formatMenuState", open: false });
    };
  }, [menuOpen]);

  const { active, editable } = context;
  const { block, singleBlock } = selection || context;
  const code = block?.type === "codeBlock";
  const language = code && singleBlock ? (block.props.language || "text") : null;
  const activeKind = BLOCK_KINDS.find(([kind, , props]) => blockMatches(block, kind, props));
  const cursorSlot = styleSlotForBlock(block);
  const cursorStyle = textStyles.styles[cursorSlot];
  const fontLabel = code ? "等宽"
    : textStyles.fonts.find(({ id }) => id === cursorStyle?.family)?.label ?? "字体";
  const formatDisabled = !editable || code;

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

  const trigger = (kind, label, content, options = {}) => (
    <button type="button" className={"fn-format-button fn-format-trigger" + (options.className ?? "")}
            aria-label={label} title={label} aria-expanded={menu?.kind === kind}
            disabled={!editable || options.disabled}
            onClick={(event) => {
              const anchor = event.currentTarget;
              setMenu((open) => open?.kind === kind ? null : {
                kind, anchor, slot: cursorSlot || "body", showCodeHint: code,
              });
            }}>
      {typeof content === "string" ? <span className="fn-format-trigger-label">{content}</span> : content}
      <span className="fn-format-chevron" aria-hidden="true" />
    </button>
  );

  const separator = (group) => <span className="fn-format-separator" data-after={group} aria-hidden="true" />;
  return (
    <div ref={toolbarRef} className={(floating ? "fn-toolbar" : "fn-dock")
         + (dark ? " dark" : "") + (aiEnabled ? " has-ai" : "")}
         role="toolbar" aria-label={floating ? "文字格式" : "字样与格式"}
         style={floating ? position ?? { visibility: "hidden", left: 0, top: 0 } : undefined}
         onMouseDown={(event) => event.preventDefault()}>
      <div className="fn-format-row">
        <div className="fn-format-group" data-group="paragraph" role="group" aria-label="段落">
          {trigger("block", "段落字样", activeKind?.[1] ?? "正文", { className: " fn-format-block" })}
          {language && trigger("language", "代码语言", floating ? "语言" : language, { className: " fn-format-language" })}
        </div>
        {separator("paragraph")}
        {!floating && <>
          <div className="fn-format-group" data-group="typography" role="group" aria-label="字体与字号">
            {trigger("typography", "字体", fontLabel)}
            {cursorStyle && <FontSizeStepper slot={cursorSlot} appearance={cursorStyle} editable={editable}
                                            onChange={(style) => onTextStyleChange({ slot: cursorSlot, style })} />}
          </div>
          {separator("typography")}
        </>}
        <div className="fn-format-group" data-group="marks" role="group" aria-label="文字样式">
          {INLINE_STYLES.map(([style, label, title]) => (
            <button key={style} type="button" className="fn-format-button fn-format-mark" data-style={style}
                    aria-label={title} aria-pressed={!!active[style]} title={title}
                    disabled={formatDisabled} onClick={() => apply(() => editor.toggleStyles({ [style]: true }))}>
              {label}
            </button>
          ))}
        </div>
        {separator("marks")}
        <div className="fn-format-group" data-group="colors" role="group" aria-label="字色与高亮">
          {trigger("textColor", "字色", <span className="fn-format-text-icon" aria-hidden="true"
                                            style={{ "--sample": COLOR_HEX[active.textColor] }}>A</span>,
                   { disabled: formatDisabled })}
          {trigger("backgroundColor", "高亮",
                   <span className={"fn-format-highlight-icon" + (HIGHLIGHT_HEX[active.backgroundColor] ? " has-color" : "")}
                         aria-hidden="true" style={{ "--sample": HIGHLIGHT_HEX[active.backgroundColor] }}>a</span>,
                   { disabled: formatDisabled })}
        </div>
        {floating && <>
          {separator("colors")}
          <div className="fn-format-group">
            {trigger("typography", "字体与字号", "Aa")}
          </div>
        </>}
        {aiEnabled && <>
          {separator("ai-entry")}
          <div className="fn-format-group" data-group="ai" role="group" aria-label="AI">
            {trigger("ai", "选字 AI", "✨ AI", {
              className: " fn-format-ai", disabled: !context.hasSelection,
            })}
          </div>
        </>}
      </div>
      {menu && (
        <FormatPopover key={menu.kind} kind={menu.kind} anchor={menu.anchor} dark={dark}
                       toolbarPosition={position} popoverRef={popoverRef}>
          {menu.kind === "typography" && (
            <TextStylePanel slot={menu.slot} showCodeHint={menu.showCodeHint} textStyles={textStyles} editable={editable}
                            onSelectSlot={(slot) => setMenu({ ...menu, slot, showCodeHint: false })}
                            onChange={(style) => onTextStyleChange({ slot: menu.slot, style })}
                            onReset={() => onTextStyleChange({ slot: menu.slot, reset: true })}
                            onPromote={() => onTextStyleChange({ promote: true })}
                            onPin={floating ? () => { setMenu(null); onPin(); } : undefined} />
          )}
          {menu.kind === "block" && (
            <div className="fn-format-options">
              {BLOCK_KINDS.map(([kind, label, props]) => (
                <FormatOption key={label} label={label} selected={blockMatches(block, kind, props)}
                              onClick={() => applyAndClose(() => {
                                const target = getCursorBlock(editor);
                                if (target && !blockMatches(target, kind, props)) {
                                  editor.updateBlock(target, { type: kind, props });
                                }
                              })} />
              ))}
            </div>
          )}
          {menu.kind === "language" && language && (
            <div className="fn-format-options">
              {CODE_LANGS.map((item) => (
                <FormatOption key={item} label={item} selected={item === language}
                              onClick={() => applyAndClose(() => {
                                const target = getCursorBlock(editor);
                                if (target?.type === "codeBlock") {
                                  editor.updateBlock(target, { props: { language: item } });
                                }
                              })} />
              ))}
            </div>
          )}
          {(menu.kind === "textColor" || menu.kind === "backgroundColor") && (
            <FormatPalette kind={menu.kind} active={active}
                           onSelect={(value) => applyAndClose(() => editor.addStyles({ [menu.kind]: value }))} />
          )}
          {aiEnabled && menu.kind === "ai" && (
            <div className="fn-format-options">
              {AI_ACTIONS.map(([id, label]) => (
                <FormatOption key={id} label={label} onClick={() => {
                  const rect = menu.anchor.getBoundingClientRect();
                  setMenu(null);
                  onAskAI(id, rect);
                }} />
              ))}
            </div>
          )}
        </FormatPopover>
      )}
    </div>
  );
}

function DockToolbar(props) {
  return <FormatToolbar {...props} />;
}

function FnFormatToolbar({ editor, textStyles, ...props }) {
  const [selection, setSelection] = useState(null);
  const update = useCallback(() => {
    const selected = window.getSelection();
    const root = document.querySelector(".bn-editor");
    if (!editor.isEditable || !selected || selected.isCollapsed || !selected.rangeCount || !root) {
      setSelection(null);
      return;
    }
    const range = selected.getRangeAt(0);
    const rect = range.getBoundingClientRect();
    if (!root.contains(range.commonAncestorContainer) || (!rect.width && !rect.height) ||
        rect.bottom <= 0 || rect.top >= window.innerHeight) {
      setSelection(null);
      return;
    }
    setSelection({ rect, ...getFormattingContext(editor) });
  }, [editor]);

  useLayoutEffect(() => {
    update();
  }, [update, textStyles.styles]);

  useEffect(() => {
    const tiptap = editor._tiptapEditor;
    tiptap.on("transaction", update);
    document.addEventListener("selectionchange", update);
    document.addEventListener("scroll", update, true);
    window.addEventListener("resize", update);
    return () => {
      tiptap.off("transaction", update);
      document.removeEventListener("selectionchange", update);
      document.removeEventListener("scroll", update, true);
      window.removeEventListener("resize", update);
    };
  }, [editor, update]);

  if (!selection) return null;
  return <FormatToolbar {...props} editor={editor} textStyles={textStyles} selection={selection} />;
}

function App() {
  const [systemDark, setSystemDark] = useState(prefersDark);
  // "auto" | "light" | "dark" —— Swift 可以通过 window.FloatNotes.setTheme() 覆盖
  const [themeMode, setThemeMode] = useState("auto");
  const dark = themeMode === "auto" ? systemDark : themeMode === "dark";
  const [formatBarVisible, setFormatBarVisible] = useState(false);
  const [aiEnabled, setAIEnabled] = useState(false);
  const aiEnabledRef = useRef(false);
  const selectionSnapshot = useRef(null);
  const selectionSequence = useRef(0);
  const [textStyles, setTextStyles] = useState(DEFAULT_TEXT_STYLES);
  const currentTextStyles = useRef(DEFAULT_TEXT_STYLES);
  const pendingSizes = useRef({});
  const saveRevision = useRef(0);
  const postedRevision = useRef(0);
  const loading = useRef(false);
  const loadInFlight = useRef(Promise.resolve());

  const editor = useCreateBlockNote({
    dictionary: zh,
    schema: editorSchema,
    uploadFile: async (file) => {
      const name = await requestUpload(file);
      if (!name) throw new Error("图片保存失败");
      return `floatnotes://media/${name}`;
    },
  });

  const syncTextStyles = useCallback((value) => {
    currentTextStyles.current = value;
    writeTextStyleCSS(value.styles);
    setTextStyles(value);
  }, []);

  const updateTextStyle = useCallback((slot, changes) => {
    const current = currentTextStyles.current;
    syncTextStyles({
      ...current,
      styles: { ...current.styles, [slot]: { ...current.styles[slot], ...changes } },
    });
  }, [syncTextStyles]);

  const receiveTextStyles = useCallback((value) => {
    const styles = {};
    for (const [slot, defaults] of Object.entries(DEFAULT_TEXT_STYLES.styles)) {
      const resolved = { ...defaults, ...value.styles?.[slot] };
      const pending = pendingSizes.current[slot];
      if (pending !== undefined && pending !== resolved.size) {
        styles[slot] = { ...resolved, size: pending, inheritsSize: false };
      } else {
        delete pendingSizes.current[slot];
        styles[slot] = resolved;
      }
    }
    syncTextStyles({ styles, fonts: value.fonts ?? [] });
  }, [syncTextStyles]);

  function askSelectionAI(preset, rect) {
    if (!aiEnabledRef.current || !editor.isEditable) return;
    const text = selectedText(editor);
    if (!text) return;
    const { doc, selection } = editor._tiptapEditor.state;
    const { from, to } = selection;
    const blockId = editor.getSelection()?.blocks?.at(-1)?.id ?? getCursorBlock(editor)?.id;
    const token = crypto.randomUUID?.() ?? `${Date.now()}-${++selectionSequence.current}`;
    selectionSnapshot.current = { token, doc, from, to, blockId };
    post({ type: "askSelectionAI", token, preset, text,
      rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height } });
  }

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
            const blocks = await parseEditorMarkdown(editor, markdown);
            if (blocks?.length) {
              // 读取磁盘不是本地编辑，不应触发回写或标成待保存。
              loading.current = true;
              try {
                editor.replaceBlocks(editor.document, blocks);
              } finally {
                loading.current = false;
              }
              log("已载入 " + blocks.length + " 个块");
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
      setAIEnabled(enabled) {
        aiEnabledRef.current = Boolean(enabled);
        if (!enabled) selectionSnapshot.current = null;
        setAIEnabled(Boolean(enabled));
      },
      async readForAI() {
        await Promise.all(activeUploads);
        await loadInFlight.current;
        while (aiEnabledRef.current) {
          const doc = editor._tiptapEditor.state.doc;
          const markdown = await serializeMarkdown(editor);
          if (editor._tiptapEditor.state.doc === doc) return { status: "ok", markdown };
        }
        return { status: "disabled" };
      },
      async applyAIResult(markdown, placement, token, expiresAt) {
        const tiptap = editor._tiptapEditor;
        const target = token ? selectionSnapshot.current : null;
        const valid = () => !token || (target && selectionSnapshot.current === target
          && target.token === token && tiptap.state.doc === target.doc);
        if (!aiEnabledRef.current || !editor.isEditable) return { status: "disabled" };
        if (!valid()) return { status: "stale" };
        await loadInFlight.current;
        const fenced = /^\s*```(?:markdown|md)[ \t]*\r?\n([\s\S]+?)\r?\n```\s*$/i.exec(markdown);
        const content = (fenced?.[1] ?? markdown).trim();
        if (!content) return { status: "empty" };
        const blocks = await parseEditorMarkdown(editor, content);
        if (!aiEnabledRef.current || !editor.isEditable) return { status: "disabled" };
        if (Date.now() >= expiresAt) return { status: "error" };
        if (!valid()) return { status: "stale" };
        if (!blocks.length) return { status: "empty" };

        if (placement === "replace" && target) {
          const { doc, tr } = tiptap.state;
          const { from, to } = target;
          const first = doc.resolve(from);
          const last = doc.resolve(to);
          if (first.parent.type.spec.code && last.parent.type.spec.code) {
            tr.insertText(content, from, to);
          } else {
            const inline = first.sameParent(last) && blocks.length === 1 &&
              blocks[0].type === "paragraph" && !blocks[0].children.length;
            const nodes = inline ? inlineContentToNodes(blocks[0].content, editor.pmSchema)
              : blocks.map((block) => blockToNode(block, editor.pmSchema));
            // 结构化回答使用完整块，避免剪贴板的开放切片把待办首项并入所选段落。
            tr.replaceWith(from, to, nodes);
          }
          if (!tr.docChanged) return { status: "empty" };
          tiptap.view.dispatch(tr);
        } else if (placement === "below" && target?.blockId) {
          editor.insertBlocks(blocks, target.blockId, "after");
        } else if (!target && (placement === "start" || placement === "end")) {
          const reference = placement === "start" ? editor.document[0] : editor.document.at(-1);
          if (!reference) return { status: "empty" };
          editor.insertBlocks(blocks, reference, placement === "start" ? "before" : "after");
        } else {
          return { status: "stale" };
        }
        return { status: "ok" };
      },
      async flushForClose() {
        // 上传中的图片会在 Swift 回传文件名后写进文档。
        await Promise.all(activeUploads);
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
          updateTextStyle("body", { size: n, inheritsSize: false });
        }
      },
      setFormatBarVisible(visible) {
        setFormatBarVisible(Boolean(visible));
      },
      dismissFormatMenu() {
        window.dispatchEvent(new Event("fn-dismiss-format-menu"));
      },
      setTextStyles(value) {
        if (value) receiveTextStyles(value);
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
          updateTextStyle("body", { cssFamily: css });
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
        const popover = () => document.querySelector(".fn-format-popover");
        const button = (label, surface = toolbar()) => [...(surface?.querySelectorAll("button") ?? [])]
          .find((item) => (item.getAttribute("aria-label") || item.textContent.replace("✓", "").trim()) === label);
        const choose = async (trigger, option) => {
          button(trigger)?.click();
          await wait(60);
          button(option, popover())?.click();
          await wait(60);
        };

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
          out.codeLanguageRowOnParagraph = !!button("代码语言");
          if (out.ourToolbarShownOnDomSelection) {
            button("字体与字号")?.click();
            await wait(60);
            out.textStyleSlotOnParagraph = popover()?.querySelector(".fn-style-slot[aria-pressed='true']")?.dataset.slot;
            popover()?.querySelector(".fn-style-slot[data-slot='h2']")?.click();
            await wait(60);
            out.textStyleSlotSwitch = popover()?.querySelector(".fn-style-slot[aria-pressed='true']")?.dataset.slot;
            window.dispatchEvent(new Event("fn-dismiss-format-menu"));
            await wait(60);
            if (adjacentText) button("粗体")?.click();
            await choose("字色", "文字红");
            out.clickRedApplied = editor.getActiveStyles().textColor === "red";
            await choose("高亮", "高亮黄");
            out.clickHighlightChanged = editor.getActiveStyles().backgroundColor === "yellow";
          }
          if (adjacentText && await select("paragraph", adjacentText)) {
            await choose("高亮", "高亮绿");
          }
          if (await select("codeBlock")) {
            out.codeLanguageRowOnCodeBlock = !!button("代码语言");
            await choose("代码语言", "python");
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
  }, [editor, emitChange, receiveTextStyles, updateTextStyle]);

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
      if (!editor.isEditable) return;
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
      if (!editor.isEditable) return;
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

  const changeTextStyle = ({ slot, style, reset, promote }) => {
    if (!editor.isEditable) return;
    if (promote) {
      post({ type: "textStyleChange", promote: true });
      return;
    }
    if (reset) {
      delete pendingSizes.current[slot];
      post({ type: "textStyleChange", slot, reset: true });
      return;
    }

    const current = currentTextStyles.current.styles[slot];
    if (style.step !== undefined) {
      const limits = TEXT_STYLE_SLOTS[slot];
      const size = clamp(Math.round(current.size) + style.step, current.minSize ?? limits.min, current.maxSize ?? limits.max);
      if (current.size === size) return;
      pendingSizes.current[slot] = size;
      style = { size };
    }
    const { family, ...changes } = style;
    const previewFamily = currentTextStyles.current.fonts.find(({ id }) => id === family);
    updateTextStyle(slot, {
      ...changes,
      ...(style.size !== undefined ? { inheritsSize: false } : {}),
      ...(family === "global" ? { inheritsFamily: true } : {}),
      ...(previewFamily ? { family, cssFamily: previewFamily.css, inheritsFamily: false } : {}),
      own: true,
    });
    post({ type: "textStyleChange", slot, style });
  };

  return (
    <div className="fn-app">
      {formatBarVisible && <DockToolbar editor={editor} dark={dark} textStyles={textStyles}
                                         onTextStyleChange={changeTextStyle}
                                         aiEnabled={aiEnabled} onAskAI={askSelectionAI} />}
      <BlockNoteView
        editor={editor}
        theme={dark ? "dark" : "light"}
        formattingToolbar={false}
        onChange={emitChange}
      />
      {!formatBarVisible && (
        <FnFormatToolbar editor={editor} dark={dark} textStyles={textStyles}
                         onTextStyleChange={changeTextStyle}
                         aiEnabled={aiEnabled} onAskAI={askSelectionAI}
                         onPin={() => post({ type: "setFormatBar", open: true })} />
      )}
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
