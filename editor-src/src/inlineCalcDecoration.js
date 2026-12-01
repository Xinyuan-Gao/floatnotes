import { createBlockNoteExtension } from "@blocknote/core";
import { closeHistory } from "@tiptap/pm/history";
import { Plugin, PluginKey, TextSelection } from "@tiptap/pm/state";
import { Decoration, DecorationSet } from "@tiptap/pm/view";
import {
  MAX_INLINE_ROWS,
  formatInlineValue,
  isSumCommand,
  parseInlineCalculation,
  sumInlineRows,
  unlocalizedInlineValue,
} from "./inlineCalc.js";

const calculationKey = new PluginKey("floatNotesInlineCalculation");
const composingClass = "fn-inline-calc-composing";
const supportedBlocks = new Set(["paragraph", "bulletListItem", "numberedListItem", "checkListItem"]);

// Offsets are relative to the beginning of a textblock's content. Soft breaks
// imported as literal text and Shift-Enter hard breaks both delimit rows.
function textRows(block) {
  const rows = [];
  let text = "";
  let blocked = false;
  const finish = (offset) => {
    const value = blocked ? null : text;
    rows.push({ text: value, offset, sum: isSumCommand(value), expression: parseInlineCalculation(value) });
    text = "";
    blocked = false;
  };
  const append = (part, marked) => {
    if (!part.length || blocked) return;
    if (marked) blocked = true;
    else text += part;
  };
  block.forEach((child, offset) => {
    if (child.type.name === "hardBreak") {
      finish(offset);
      return;
    }
    if (!child.isText) {
      blocked = true;
      return;
    }
    const marked = child.marks.some(({ type }) => type.name === "link" || type.name === "code" || type.spec.code);
    let start = 0;
    for (const match of child.text.matchAll(/\r\n|[\r\n\u2028\u2029]/gu)) {
      append(child.text.slice(start, match.index), marked);
      finish(offset + match.index);
      start = match.index + match[0].length;
    }
    append(child.text.slice(start), marked);
  });
  finish(block.content.size);
  return rows;
}

function resultWidget(position, row, value, { locale, buttonLabel, canMaterialize }) {
  return Decoration.widget(position, (view, getPos) => {
    const display = formatInlineValue(value, locale);
    const button = view.dom.ownerDocument.createElement("button");
    button.type = "button";
    button.className = "fn-inline-calculation";
    button.textContent = display;
    const label = buttonLabel(display);
    button.setAttribute("aria-label", label);
    button.title = label;
    button.addEventListener("mousedown", (event) => event.preventDefault());
    button.addEventListener("click", (event) => {
      event.preventDefault();
      if (!view.editable || view.composing || view.dom.classList.contains(composingClass) || !canMaterialize()) return;
      const pos = getPos();
      if (pos === undefined) return;

      // ProseMirror can retain the same button DOM across edits. Always take
      // the text and value from the current decoration before changing a row.
      const current = calculationKey.getState(view.state).find(pos, pos)
        .find(({ from, spec }) => from === pos && spec.value === value);
      if (!current) return;
      const source = current.spec.row.text;
      const trimmed = source.trimEnd();
      const from = pos - (source.length - trimmed.length);
      const insertion = `${trimmed.endsWith("=") ? " " : " = "}${unlocalizedInlineValue(value)}`;
      const tr = closeHistory(view.state.tr).replaceWith(from, pos, view.state.schema.text(insertion));
      tr.setSelection(TextSelection.create(tr.doc, from + insertion.length));
      view.dispatch(tr);
      view.dispatch(closeHistory(view.state.tr));
      view.focus();
    });
    return button;
  }, {
    key: `inline-calculation:${value}`,
    row,
    value,
    side: -1,
    marks: [],
    ignoreSelection: true,
    stopEvent: () => true,
  });
}

export function inlineCalculationExtension(options) {
  const cachedRows = new WeakMap();
  let composing = false;

  function decorationsFor(doc) {
    const widgets = [];
    const preceding = [];
    const positions = MAX_INLINE_ROWS + 1;
    let count = 0;
    function* nearestRows() {
      for (let index = count - 1; index >= Math.max(0, count - positions); index -= 1) {
        yield preceding[index % positions];
      }
    }
    doc.descendants((node, pos) => {
      if (node.type.name !== "blockContainer") return;
      const block = node.firstChild;
      if (!supportedBlocks.has(block?.type.name)) {
        count = 0;
        return;
      }
      let rows = cachedRows.get(block);
      if (!rows) {
        rows = textRows(block);
        cachedRows.set(block, rows);
      }
      for (const row of rows) {
        const value = row.sum ? sumInlineRows(nearestRows()) : row.expression?.value;
        if (value != null) widgets.push(resultWidget(pos + 2 + row.offset, row, value, options));
        preceding[count % positions] = row.text;
        count += 1;
      }
    });
    return DecorationSet.create(doc, widgets);
  }

  const plugin = new Plugin({
    key: calculationKey,
    state: {
      init: (_, { doc }) => decorationsFor(doc),
      apply: (tr, previous) => {
        if (composing) return tr.docChanged ? previous.map(tr.mapping, tr.doc) : previous;
        return tr.docChanged || tr.getMeta(calculationKey) ? decorationsFor(tr.doc) : previous;
      },
    },
    props: { decorations: (state) => calculationKey.getState(state) },
    view(view) {
      let timer;
      const start = () => {
        clearTimeout(timer);
        composing = true;
        view.dom.classList.add(composingClass);
      };
      const end = () => {
        clearTimeout(timer);
        // Allow ProseMirror to finish its native composition handler first.
        timer = setTimeout(() => {
          composing = false;
          view.dispatch(view.state.tr.setMeta(calculationKey, true).setMeta("addToHistory", false));
          view.dom.classList.remove(composingClass);
        }, 0);
      };
      view.dom.addEventListener("compositionstart", start, true);
      view.dom.addEventListener("compositionend", end, true);
      return {
        destroy() {
          clearTimeout(timer);
          composing = false;
          view.dom.classList.remove(composingClass);
          view.dom.removeEventListener("compositionstart", start, true);
          view.dom.removeEventListener("compositionend", end, true);
        },
      };
    },
  });
  return createBlockNoteExtension({ key: "floatNotesInlineCalculation", plugins: [plugin] });
}
