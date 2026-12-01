import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import {
  formatInlineValue,
  isSumCommand,
  parseInlineCalculation,
  sumInlineRows,
  unlocalizedInlineValue,
} from "../editor-src/src/inlineCalc.js";

const value = (line) => parseInlineCalculation(line)?.value;

test("arithmetic precedence, associativity and unary signs", () => {
  assert.equal(value("1280 * 0.85 ="), 1088);
  assert.equal(value("(320 + 180) * 1.13 ="), 565);
  assert.equal(value("8 + 6 × 2 - 12 ÷ 4 ="), 17);
  assert.equal(value("24 / 4 / 2 ="), 3);
  assert.equal(value("1 - -2 ="), 3);
  assert.equal(value("-(-8 + 2) ="), 6);
});

test("postfix percentages and grouping within decimal numerals", () => {
  assert.equal(value("2000 * 15% ="), 300);
  assert.equal(value("2000 × (10 + 5)% ="), 300);
  assert.equal(value("12,800 / 4 ="), 3200);
  assert.equal(value("1,024,000.25 + .75 ="), 1024001);
  assert.equal(value("12,800.50 / 2 ="), 6400.25);
});

test("Chinese and English prefixes with whitespace or a colon", () => {
  assert.equal(value("预算 1280 * 0.85 ="), 1088);
  assert.equal(value("餐费：128 + 65 ="), 193);
  assert.equal(value("Quarterly budget: 1280 * 0.85 ="), 1088);
  assert.equal(value("Q4 budget -128 + 65 ="), -63);
  assert.equal(value("總預算 320 + 180 ="), 500);
});

test("float formatting removes tails and gives the editor plain decimal text", () => {
  assert.equal(unlocalizedInlineValue(value("0.1 + 0.2 =")), "0.3");
  assert.equal(formatInlineValue(value("1280 * 0.85 ="), "en"), "1,088");
  assert.equal(formatInlineValue(value("7.500 / 2.5 ="), "zh-Hant"), "3");
  assert.equal(unlocalizedInlineValue(value("1 / 3 =")), "0.333333333333");
  assert.equal(unlocalizedInlineValue(-0), "0");
  assert.equal(unlocalizedInlineValue(value("1 / 10000000000 =")), "0.0000000001");
});

test("incomplete, malformed, non-finite and unsafe-looking input yields no annotation", () => {
  const examples = [
    "", "=", "1 + 2", "1 + 2 = 3", "sum =", "2 / 0 =", "2 / (4 - 4) =",
    "NaN + 2 =", "预算 Infinity + 2 =", "Infinity =", "2 * =",
    "2 + 3) =", "(2 + 3 =", "2.3.4 =", "12,80 + 1 =", "2 + 1, =", "1 2 + 3 =",
    "2 ** 3 =", "20 %% =", "2;3 =", "1 + 2 == ", "2 * hex 0x03 =",
    "2 1 + 3 =", "Budget 1 * 2 / =", "Math.random() =", "1\n+ 2 =",
    "# 2 + 3 =", "10 / 0 * 0 =",
    String.fromCharCode(96).repeat(3) + "2 + 3 =",
    "2 + fetch('/data') =", "1" + "0".repeat(308) + " * 10 =",
  ];
  for (const line of examples) {
    assert.equal(parseInlineCalculation(line), null, line);
  }
  assert.equal(parseInlineCalculation(null), null);
});

test("input size and recursive nesting have hard limits", () => {
  assert.equal(value("(".repeat(20) + "1" + ")".repeat(20) + " ="), 1);
  assert.equal(parseInlineCalculation("(".repeat(100) + "1" + ")".repeat(100) + " ="), null);
  assert.equal(parseInlineCalculation(" ".repeat(2048) + "2 + 3 ="), null);
  assert.equal(parseInlineCalculation("1+".repeat(300) + "2 ="), null);
});

test("supported sum commands are exact and case-insensitive", () => {
  for (const line of ["sum", " SUM = ", "SuM=", "合计", "合计 =", "总计 =", "總計 =", "合計"]) {
    assert.equal(isSumCommand(line), true, line);
  }
  for (const line of ["summary", "sum = 42", "sum = = ", "合计 42", "abc sum", "sum\n="]) {
    assert.equal(isSumCommand(line), false, line);
  }
});

test("summary uses the nearest consecutive numeric rows and list items", () => {
  assert.equal(sumInlineRows(["交通 120", "- 咖啡 38", "198", "", "1000"]), 356);
  assert.equal(sumInlineRows(["+ 购物 12,800", "* 退款 -42", "- 10", "预算 40 * 10% =", " "]), 12772);
  assert.equal(sumInlineRows(["-38", "1", "- 餐费：10", "0"]), -27);
  assert.equal(unlocalizedInlineValue(sumInlineRows(["1.1", "2.2", "-3.3"])), "0");
  assert.equal(sumInlineRows(["预算 2 * 3 = 6", "2+3=", "3"]), 14);
  assert.equal(sumInlineRows(["交通（含税） 120", "- Food & drinks: 38", "198"]), 356);
  assert.equal(sumInlineRows(["0"]), 0);
});

test("headings, code, invalid rows and materialized or live sum lines stop scanning", () => {
  for (const boundary of [null, "", "# 42", "# Heading 42", "    ", "~~~ Code 42", "quote without amount", "sum", "合计 = 42", "2 / 0 =", "budget 12 + 3"]) {
    assert.equal(sumInlineRows(["1", boundary, "9"]), 1, String(boundary));
    assert.equal(sumInlineRows([boundary, "9"]), null, String(boundary));
  }
  assert.equal(sumInlineRows([]), null);
  assert.equal(sumInlineRows(Array(8192).fill("1")), null);
});

test("standalone module uses no dynamic code evaluation or network APIs", async () => {
  const module = await readFile(new URL("../editor-src/src/inlineCalc.js", import.meta.url), "utf8");
  assert.doesNotMatch(module, /\beval\s*\(|\bnew\s+Function\b|\bFunction\s*\(/);
  assert.doesNotMatch(module, /\b(fetch|XMLHttpRequest|WebSocket|sendBeacon)\b/);
});
