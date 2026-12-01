const maxLineLength = 512;
const maxParenthesisDepth = 24;
export const MAX_INLINE_ROWS = 4096;
const lineBreak = /[\r\n\u2028\u2029]/u;
const sumCommand = /^(?:sum|合计|总计|合計|總計)\s*=?$/iu;
const labelPrefix = /^[\p{L}\p{M}][\p{L}\p{M}\d_-]*(?:\s+[\p{L}\p{M}][\p{L}\p{M}\d_-]*)*(?:\s*[:：]\s*|\s+)/u;

function normalizedLine(text) {
  if (typeof text !== "string" || text.length > maxLineLength || lineBreak.test(text)) return "";
  return text.trim();
}

function withoutLabel(text) {
  const prefix = labelPrefix.exec(text)?.[0];
  // A malformed numeric literal at the start must not look like a label.
  if (!prefix || /\b(?:NaN|Infinity)\b/iu.test(prefix)) return text;
  return text.slice(prefix.length);
}

function calculate(source) {
  let cursor = 0;
  const numeral = /(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d*)?|\.\d+/y;

  function current() {
    while (/\s/u.test(source[cursor] ?? "")) cursor += 1;
    return source[cursor];
  }

  function primary(depth) {
    if (current() === "(") {
      if (depth >= maxParenthesisDepth) return NaN;
      cursor += 1;
      const value = expression(depth + 1);
      if (current() !== ")") return NaN;
      cursor += 1;
      return value;
    }

    numeral.lastIndex = cursor;
    const token = numeral.exec(source)?.[0];
    if (!token) return NaN;
    cursor = numeral.lastIndex;
    return Number(token.replaceAll(",", ""));
  }

  function operand(depth) {
    const sign = current();
    if (sign === "+" || sign === "-" || sign === "−") cursor += 1;
    let value = primary(depth);
    if (current() === "%") {
      cursor += 1;
      value /= 100;
    }
    return sign === "-" || sign === "−" ? -value : value;
  }

  function term(depth) {
    let value = operand(depth);
    while (Number.isFinite(value)) {
      const operation = current();
      if (operation !== "*" && operation !== "×" && operation !== "/" && operation !== "÷") break;
      cursor += 1;
      const right = operand(depth);
      value = operation === "*" || operation === "×" ? value * right : value / right;
    }
    return Number.isFinite(value) ? value : NaN;
  }

  function expression(depth) {
    let value = term(depth);
    while (Number.isFinite(value)) {
      const operation = current();
      if (operation !== "+" && operation !== "-" && operation !== "−") break;
      cursor += 1;
      const right = term(depth);
      value = operation === "+" ? value + right : value - right;
    }
    return value;
  }

  const value = expression(0);
  return current() === undefined && Number.isFinite(value) ? value : null;
}

export function isSumCommand(text) {
  return sumCommand.test(normalizedLine(text));
}

export function parseInlineCalculation(text) {
  const line = normalizedLine(text);
  if (!line.endsWith("=")) return null;
  const value = calculate(withoutLabel(line.slice(0, -1).trimEnd()));
  return value === null ? null : { value, kind: "expression" };
}

function numericAmount(text) {
  return /^[+\-−]?\s*[\d,.]+\s*%?$/u.test(text) ? calculate(text) : null;
}

function lineItemAmount(text) {
  if (!/^[\p{L}\p{M}]/u.test(text)) return null;
  const match = /(?:\s|[:：])([+\-−]?[\d,.]+\s*%?)$/u.exec(text);
  if (!match) return null;
  const label = text.slice(0, match.index).trimEnd();
  const amount = match[1];
  if (/[+\-−*/×÷]$/u.test(label) || /\b(?:NaN|Infinity)\b/iu.test(label)) return null;
  if (/^[+\-−]/u.test(amount) && /\d$/u.test(label)) return null;
  return numericAmount(amount);
}

function summaryRow(text) {
  const line = normalizedLine(text).replace(/^[-+*]\s+/u, "");
  if (!line || isSumCommand(line)) return null;
  const calculated = parseInlineCalculation(line);
  if (calculated) return calculated.value;

  // A materialized expression still contributes, while any summary stays a boundary.
  const equals = line.indexOf("=");
  if (equals >= 0) {
    if (!parseInlineCalculation(line.slice(0, equals + 1))) return null;
    return numericAmount(line.slice(equals + 1).trim());
  }
  return numericAmount(line) ?? lineItemAmount(line);
}

// Rows are nearest-first. A null row represents a structural editor boundary.
export function sumInlineRows(rows) {
  let total = 0;
  let remainder = 0;
  let count = 0;
  for (const row of rows) {
    const value = summaryRow(row);
    if (value === null) break;
    count += 1;
    if (count > MAX_INLINE_ROWS) return null;

    // Compensated addition protects small amounts in a large running total.
    const next = total + value;
    if (!Number.isFinite(next)) return null;
    remainder += Math.abs(total) >= Math.abs(value) ? (total - next) + value : (value - next) + total;
    total = next;
  }
  const value = total + remainder;
  return count > 0 && Number.isFinite(value) ? value : null;
}

function displayNumber(value, locale, useGrouping) {
  const rounded = Number.isInteger(value) ? value : Number(value.toPrecision(15));
  const formatter = new Intl.NumberFormat(locale, { useGrouping, maximumFractionDigits: 12 });
  return formatter.format(Math.abs(rounded) < 0.5e-12 ? 0 : rounded);
}

export function formatInlineValue(value, locale = "en") {
  return displayNumber(value, locale, true);
}

export function unlocalizedInlineValue(value) {
  return displayNumber(value, "en-US", false);
}
