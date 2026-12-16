import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import engine from "../../Sources/GotooCore/BuiltInPlugins/soulver-calculator/ui/engine.js";

const {
  Decimal,
  evaluateDocument,
  formatDecimal,
  suggestFileName,
  exportMarkdown,
  extractRawFromMarkdown,
} = engine;

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PLUGIN_ROOT = path.resolve(
  __dirname,
  "../../Sources/GotooCore/BuiltInPlugins/soulver-calculator"
);

function assertTokenCoverage(doc) {
  for (const line of doc.lines) {
    const reconstructed = line.tokens.map((t) => t.text).join("");
    assert.equal(
      reconstructed,
      line.raw,
      `Line ${line.lineNumber} tokens must reconstruct raw text verbatim`
    );
  }
}

const SCREENSHOT_DOC = [
  "伯虎十二月",
  "-36.78 智谱两日卡",
  "-149.1 智谱周卡",
  "477.5 × 2 App Store",
  "14.99",
  "10.3 × 2",
  "10.3",
  "5.52 可画",
  "-11 百八用量",
  "-130 周额度",
  "10.3",
  "10.28",
  "",
].join("\n");

test("manifest.json matches exact P1 specification and UI files exist", () => {
  const manifestPath = path.join(PLUGIN_ROOT, "manifest.json");
  const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));

  assert.equal(manifest.schemaVersion, 1);
  assert.equal(manifest.id, "com.gotoo.calculator");
  assert.equal(manifest.name, "灵算计算器");
  assert.equal(manifest.version, "1.0.0");
  assert.equal(manifest.minGotooVersion, "1.0.0");
  assert.deepEqual(manifest.author, {
    name: "Gotoo Official",
    url: "https://github.com/gotoo-app/gotoo",
  });
  assert.equal(manifest.symbolName, "plus.forwardslash.minus");
  assert.deepEqual(manifest.kind, ["widget"]);
  assert.deepEqual(manifest.slots, [
    "slot.rightPanel.tab",
    "slot.commandPalette.actions",
  ]);
  assert.deepEqual(manifest.widget, {
    entry: "ui/index.html",
    tabTitle: "计算器",
    symbolName: "plus.forwardslash.minus",
    preferredMinWidth: 220,
  });
  assert.deepEqual(manifest.permissions, [
    "theme.read",
    "workspace.read.metadata",
    "workspace.chooseFolder",
    "workspace.saveFile",
    "storage.local",
    "clipboard.write",
    "ui.status",
  ]);
  assert.deepEqual(manifest.settingsSchema, []);

  for (const rel of ["ui/index.html", "ui/style.css", "ui/engine.js", "ui/app.js"]) {
    assert.ok(fs.existsSync(path.join(PLUGIN_ROOT, rel)), `Expected ${rel} to exist`);
  }
});

test("User screenshot 12-line exact regression: total 700.11 and zero Chinese false highlighting", () => {
  const doc = evaluateDocument(SCREENSHOT_DOC);
  assertTokenCoverage(doc);

  assert.equal(doc.lines.length, 13);

  // Line 1: plain Chinese title -> blank answer, pure text
  assert.equal(doc.lines[0].kind, "text");
  assert.equal(doc.lines[0].formatted, "");
  assert.deepEqual(doc.lines[0].tokens, [{ type: "text", text: "伯虎十二月" }]);

  // Line 2: `-36.78 智谱两日卡` -> `-36.78`, `智谱两日卡` strictly `text` (no Soulver unit bug!)
  assert.equal(doc.lines[1].kind, "calc");
  assert.equal(doc.lines[1].formatted, "-36.78");
  assert.deepEqual(doc.lines[1].tokens, [
    { type: "number", text: "-36.78" },
    { type: "text", text: " 智谱两日卡" },
  ]);

  // Line 3: `-149.1 智谱周卡`
  assert.equal(doc.lines[2].formatted, "-149.1");
  assert.deepEqual(doc.lines[2].tokens, [
    { type: "number", text: "-149.1" },
    { type: "text", text: " 智谱周卡" },
  ]);

  // Line 4: `477.5 × 2 App Store` -> `955`
  assert.equal(doc.lines[3].formatted, "955");
  assert.deepEqual(doc.lines[3].tokens, [
    { type: "number", text: "477.5" },
    { type: "text", text: " " },
    { type: "operator", text: "×" },
    { type: "text", text: " " },
    { type: "number", text: "2" },
    { type: "text", text: " App Store" },
  ]);

  // Lines 5-8
  assert.equal(doc.lines[4].formatted, "14.99");
  assert.equal(doc.lines[5].formatted, "20.6");
  assert.equal(doc.lines[6].formatted, "10.3");
  assert.equal(doc.lines[7].formatted, "5.52");
  assert.deepEqual(doc.lines[7].tokens, [
    { type: "number", text: "5.52" },
    { type: "text", text: " 可画" },
  ]);

  // Line 9: `-11 百八用量` -> `-11`, `百八用量` NOT parsed as Chinese number
  assert.equal(doc.lines[8].formatted, "-11");
  assert.deepEqual(doc.lines[8].tokens, [
    { type: "number", text: "-11" },
    { type: "text", text: " 百八用量" },
  ]);

  // Lines 10-13
  assert.equal(doc.lines[9].formatted, "-130");
  assert.equal(doc.lines[10].formatted, "10.3");
  assert.equal(doc.lines[11].formatted, "10.28");
  assert.equal(doc.lines[12].kind, "empty");
  assert.equal(doc.lines[12].formatted, "");

  // Exact summary
  assert.equal(doc.summary.count, 11);
  assert.equal(doc.summary.totalFormatted, "700.11");
  assert.equal(doc.summary.totalPlain, "700.11");
  assert.equal(doc.summary.averageFormatted, "63.65");
});

test("High-precision Decimal arithmetic eliminates IEEE-754 float errors", () => {
  const doc = evaluateDocument([
    "0.1 + 0.2",
    "19.99 * 3",
    "0.3 - 0.1",
    "10 / 4",
    "1 / 3",
    "2 / 3",
    "(1 / 3) * 3",
    "2 ^ 10",
    "2 ^ -3",
    "9 ^ 0.5",
    "-2 ^ 2",
    "(-2) ^ 2",
    "2 ^ 3 ^ 2",
  ].join("\n"));
  assertTokenCoverage(doc);

  const expected = [
    "0.3",
    "59.97",
    "0.2",
    "2.5",
    "0.33333333",
    "0.66666667",
    "1",
    "1024",
    "0.125",
    "3",
    "-4",
    "4",
    "512",
  ];
  expected.forEach((exp, idx) => {
    assert.equal(doc.lines[idx].formatted, exp, `Line ${idx + 1}: ${doc.lines[idx].raw}`);
  });

  // Grouping format check
  const big = Decimal.fromString("1234567.8900");
  assert.equal(formatDecimal(big, { useGrouping: true }), "1,234,567.89");
  assert.equal(formatDecimal(big, { useGrouping: false }), "1234567.89");
});

test("Mixed natural language, fullwidth symbols, thousand separators, and Chinese safety", () => {
  const doc = evaluateDocument([
    "咖啡 35 + 午餐 48",
    "打车 28.5 + 过路费 15",
    "1,200.5 * 2",
    "（100 ＋ 200）× 2 ÷ 3",
    "477.5 * 2 (App Store)",
    "5.52（可画）",
    "GPT-4o -140",
    "App-Store 100",
    "我的午饭 35",
    "200 day off",
    "100 cup of coffee",
    "十二月账单 两日卡 百八用量",
    "# 十二月标题",
    "// 100 + 200 整行注释",
    "100 + 200 // 行尾注释",
  ].join("\n"));
  assertTokenCoverage(doc);

  assert.equal(doc.lines[0].formatted, "83");
  assert.equal(doc.lines[1].formatted, "43.5");
  assert.equal(doc.lines[2].formatted, "2401");
  assert.equal(doc.lines[3].formatted, "200");
  assert.equal(doc.lines[4].formatted, "955");
  assert.equal(doc.lines[5].formatted, "5.52");
  assert.equal(doc.lines[6].formatted, "-140");
  assert.equal(doc.lines[7].formatted, "100");
  assert.equal(doc.lines[8].formatted, "35");
  assert.equal(doc.lines[9].formatted, "200");
  assert.equal(doc.lines[10].formatted, "100");

  // Ensure `的`, `off`, `of` were NOT misclassified as percent tokens in normal prose
  assert.ok(doc.lines[8].tokens.every((t) => t.type !== "percent"));
  assert.ok(doc.lines[9].tokens.every((t) => t.type !== "percent"));
  assert.ok(doc.lines[10].tokens.every((t) => t.type !== "percent"));

  // Pure Chinese text line produces no answer and only `text` tokens
  assert.equal(doc.lines[11].kind, "text");
  assert.equal(doc.lines[11].formatted, "");
  assert.deepEqual(doc.lines[11].tokens, [
    { type: "text", text: "十二月账单 两日卡 百八用量" },
  ]);

  // Heading & comments
  assert.equal(doc.lines[12].kind, "heading");
  assert.equal(doc.lines[12].formatted, "");
  assert.equal(doc.lines[13].kind, "comment");
  assert.equal(doc.lines[13].formatted, "");
  assert.equal(doc.lines[14].kind, "calc");
  assert.equal(doc.lines[14].formatted, "300");
  assert.equal(doc.lines[14].tokens.at(-1).type, "comment");
});

test("High-frequency percentage semantics", () => {
  const doc = evaluateDocument([
    "500 + 15%",
    "500 - 20%",
    "20% of 500",
    "500 的 20%",
    "500 * 20%",
    "15% off 200",
    "100 + 20% of 500",
    "100 + 15% off 200",
    "100 + 500 的 20%",
    "500 + 15% + 10%",
    "500 ＋ 15％",
  ].join("\n"));
  assertTokenCoverage(doc);

  const expected = [
    "575",
    "400",
    "100",
    "100",
    "100",
    "170",
    "200",
    "270",
    "200",
    "632.5",
    "575",
  ];
  expected.forEach((exp, idx) => {
    assert.equal(doc.lines[idx].formatted, exp, `Line ${idx + 1}: ${doc.lines[idx].raw}`);
  });

  // Verify `of`, `的`, `off` carry `percent` token type when acting as percentage operators
  assert.ok(doc.lines[2].tokens.some((t) => t.type === "percent" && t.text === "of"));
  assert.ok(doc.lines[3].tokens.some((t) => t.type === "percent" && t.text === "的"));
  assert.ok(doc.lines[5].tokens.some((t) => t.type === "percent" && t.text === "off"));
});

test("Variables (Chinese, English, percent) are excluded from totals and subtotals", () => {
  const doc = evaluateDocument([
    "单价 = 10.3",
    "折扣 = 15%",
    "rate = 0.08",
    "a = 10",
    "b = 3",
    "单价 × 2",
    "200 - 折扣",
    "500 的 折扣",
    "1000 * rate",
    "a-b",
    "原单价 50",
    "小计",
  ].join("\n"));
  assertTokenCoverage(doc);

  // Variable lines
  for (let i = 0; i < 5; i += 1) {
    assert.equal(doc.lines[i].kind, "variable");
    assert.equal(doc.lines[i].includedInTotal, false);
  }
  assert.equal(doc.lines[0].formatted, "10.3");
  assert.equal(doc.lines[1].formatted, "15%");
  assert.equal(doc.lines[2].formatted, "0.08");

  // Expressions using variables
  assert.equal(doc.lines[5].formatted, "20.6");
  assert.equal(doc.lines[6].formatted, "170");
  assert.equal(doc.lines[7].formatted, "75");
  assert.equal(doc.lines[8].formatted, "80");
  assert.equal(doc.lines[9].formatted, "7");
  // `原单价` should NOT falsely trigger variable `单价`
  assert.equal(doc.lines[10].formatted, "50");
  assert.ok(doc.lines[10].tokens.every((t) => t.type !== "variable"));

  // Subtotal and total must equal 20.6 + 170 + 75 + 80 + 7 + 50 = 402.6 (6 items, 0 vars!)
  assert.equal(doc.lines[11].kind, "subtotal");
  assert.equal(doc.lines[11].formatted, "402.6");
  assert.equal(doc.lines[11].includedInTotal, false);
  assert.equal(doc.summary.count, 6);
  assert.equal(doc.summary.totalFormatted, "402.6");
});

test("Line references ($N, line N, 第N行, prev/上行/上一行) and anti-cycle guards", () => {
  const doc = evaluateDocument([
    "标题行",
    "100 餐饮",
    "$2 + 50",
    "line 2 * 2",
    "第2行 - 25",
    "",
    "上行 + 5",
    "上一行 * 2",
    "prev / 2",
    "online 2",
    "online2 50",
    "preview 10",
    "路上行走 20",
  ].join("\n"));
  assertTokenCoverage(doc);

  assert.equal(doc.lines[1].formatted, "100");
  assert.equal(doc.lines[2].formatted, "150");
  assert.equal(doc.lines[3].formatted, "200");
  assert.equal(doc.lines[4].formatted, "75");
  // Line 6 is blank; Line 7 `上行` skips blank to line 5 (75)
  assert.equal(doc.lines[6].formatted, "80");
  assert.equal(doc.lines[7].formatted, "160");
  assert.equal(doc.lines[8].formatted, "80");
  // Non-lineRef prose checks: `online 2` evaluates as 2 (NOT line 2's 100!)
  assert.equal(doc.lines[9].formatted, "2");
  assert.ok(doc.lines[9].tokens.every((t) => t.type !== "lineRef"));
  assert.equal(doc.lines[10].formatted, "50");
  assert.ok(doc.lines[10].tokens.every((t) => t.type !== "lineRef"));
  assert.equal(doc.lines[11].formatted, "10");
  assert.ok(doc.lines[11].tokens.every((t) => t.type !== "lineRef"));
  assert.equal(doc.lines[12].formatted, "20");
  assert.ok(doc.lines[12].tokens.every((t) => t.type !== "lineRef"));

  // Self-reference, forward reference, and blank-line reference errors
  const errDoc = evaluateDocument([
    "prev + 1",
    "标题",
    "$3 + 1",
    "$5 + 1",
    "$2 + 1",
    "100",
  ].join("\n"));
  assertTokenCoverage(errDoc);

  assert.equal(errDoc.lines[0].kind, "error");
  assert.equal(errDoc.lines[0].error.code, "EMPTY_REF");
  assert.equal(errDoc.lines[2].kind, "error");
  assert.equal(errDoc.lines[2].error.code, "INVALID_REF");
  assert.equal(errDoc.lines[3].kind, "error");
  assert.equal(errDoc.lines[3].error.code, "INVALID_REF");
  assert.equal(errDoc.lines[4].kind, "error");
  assert.equal(errDoc.lines[4].error.code, "EMPTY_REF");
  assert.equal(errDoc.lines[5].formatted, "100");
  assert.equal(errDoc.summary.totalFormatted, "100");
});

test("Dividers (---) and subtotals (小计/subtotal/sum/合计) do not double-count", () => {
  const doc = evaluateDocument([
    "# 第一周",
    "100 餐饮",
    "200 交通",
    "单价 = 999",
    "小计",
    "---",
    "50 咖啡",
    "75 书本",
    "subtotal",
    "30 零食",
    "合计",
    "# 第二周",
    "40 地铁",
    "sum",
  ].join("\n"));
  assertTokenCoverage(doc);

  assert.equal(doc.lines[0].kind, "heading");
  assert.equal(doc.lines[4].kind, "subtotal");
  assert.equal(doc.lines[4].formatted, "300"); // excludes `单价 = 999`
  assert.equal(doc.lines[5].kind, "divider");
  assert.equal(doc.lines[8].kind, "subtotal");
  assert.equal(doc.lines[8].formatted, "125");
  assert.equal(doc.lines[10].kind, "subtotal");
  assert.equal(doc.lines[10].formatted, "30"); // resets after previous subtotal!
  assert.equal(doc.lines[13].kind, "subtotal");
  assert.equal(doc.lines[13].formatted, "40"); // resets after `# 第二周`!

  // Total = 100 + 200 + 50 + 75 + 30 + 40 = 495 (6 valid calc lines, no double counting!)
  assert.equal(doc.summary.count, 6);
  assert.equal(doc.summary.totalFormatted, "495");
});

test("Graceful error handling: division by zero, syntax errors, and overflow", () => {
  const doc = evaluateDocument([
    "10 / 0",
    "100 +",
    "(10 + 20",
    "10 20",
    "999999999 ^ 999999999",
    "42 正常行",
  ].join("\n"));
  assertTokenCoverage(doc);

  assert.equal(doc.lines[0].kind, "error");
  assert.equal(doc.lines[0].error.code, "DIV_ZERO");
  assert.equal(doc.lines[1].kind, "error");
  assert.equal(doc.lines[2].kind, "error");
  assert.equal(doc.lines[3].kind, "error");
  assert.equal(doc.lines[4].kind, "error");
  assert.equal(doc.lines[4].error.code, "OVERFLOW");

  // Error lines do not crash or poison valid lines
  assert.equal(doc.lines[5].kind, "calc");
  assert.equal(doc.lines[5].formatted, "42");
  assert.equal(doc.summary.count, 1);
  assert.equal(doc.summary.totalFormatted, "42");
});

test("Smart file naming: heading, plain title, remark extraction, sanitization, and fallback", () => {
  const fixedDate = new Date(2026, 11, 16, 15, 30, 0);

  // 1. Plain title in first 3 lines (screenshot)
  assert.equal(suggestFileName(SCREENSHOT_DOC, fixedDate), "伯虎十二月.md");

  // 2. Markdown heading strips `# `
  assert.equal(
    suggestFileName("\n# 伯虎十二月账单\n-36.78 智谱两日卡", fixedDate),
    "伯虎十二月账单.md"
  );

  // 3. No title -> first annotated calc line remark
  assert.equal(
    suggestFileName("-36.78 智谱两日卡\n477.5 * 2 App Store", fixedDate),
    "智谱两日卡.md"
  );

  // 4. Pure math -> fallback timestamp
  assert.equal(
    suggestFileName("100 + 200\n50 * 3", fixedDate),
    "计算记录-2026-12-16-1530.md"
  );

  // 5. Sanitization: `/ : \0`, control chars, leading dots, `..`, collapsing whitespace, <= 40 chars
  assert.equal(
    suggestFileName("# ...  2026/12:16\0  \t 费用..汇总  \n100", fixedDate),
    "2026 12 16 费用.汇总.md"
  );
  assert.equal(
    suggestFileName("...  伯虎/十二月:账单\0  \t 费用..汇总  \n100", fixedDate),
    "伯虎 十二月 账单 费用.汇总.md"
  );

  const longTitle = "这是一段非常非常长用来验证截断长度绝不超过四十个字符的财务计算记录标题名称测试文本";
  const longName = suggestFileName(`${longTitle}\n100`, fixedDate);
  assert.ok(longName.endsWith(".md"));
  assert.ok(Array.from(longName.slice(0, -3)).length <= 40);

  // 6. All-illegal characters fall back safely (never `.md`)
  assert.equal(
    suggestFileName("///:::...\0\n100", fixedDate),
    "计算记录-2026-12-16-1530.md"
  );
});

test("Markdown export format & lossless gotoo-calculator-raw round-trip", () => {
  const fixedDate = new Date(2026, 11, 16, 15, 30, 0);
  const md = exportMarkdown(SCREENSHOT_DOC, null, { now: fixedDate });

  assert.ok(md.startsWith("# 伯虎十二月\n\n"));
  assert.ok(
    md.includes("> 总计：**700.11**（11 项 · 均值 63.65） · 保存于 2026-12-16 15:30")
  );
  assert.ok(md.includes("| 行 | 表达式与说明 | 结果 |"));
  assert.ok(md.includes("| 2 | -36.78 智谱两日卡 | -36.78 |"));
  assert.ok(md.includes("| 4 | 477.5 × 2 App Store | 955 |"));
  assert.ok(md.includes("| **总计** | **共 11 项有效计算** | **700.11** |"));
  assert.ok(md.includes("<!-- gotoo-calculator-raw\n"));

  // Round-trip raw block verbatim
  const extracted = extractRawFromMarkdown(md);
  assert.equal(extracted, SCREENSHOT_DOC);

  // Pipe character escaping in Markdown table cells
  const pipeDoc = "100 A | B 备注\n200 --> 箭头";
  const pipeMd = exportMarkdown(pipeDoc, null, { now: fixedDate });
  assert.ok(pipeMd.includes("| 1 | 100 A \\| B 备注 | 100 |"));
  assert.equal(extractRawFromMarkdown(pipeMd), pipeDoc);

  // Empty document Markdown export
  const emptyMd = exportMarkdown("", null, { now: fixedDate });
  assert.ok(emptyMd.startsWith("# 计算记录-2026-12-16-1530\n\n"));
  assert.ok(emptyMd.includes("> 暂无有效计算项 · 保存于 2026-12-16 15:30"));
  assert.ok(!emptyMd.includes("| **总计** |"));
});

test("Additional edge cases: implicit paren mul, fullwidth assignment, case-insensitive pct, zero normalization", () => {
  const doc = evaluateDocument([
    "2(3 + 4)",
    "(1 + 2)(3 + 4)",
    "单价 ＝ 10.5",
    "单价 × 2",
    "单价 = 20",
    "单价 × 2",
    "0 * -5",
    "20% + 10%",
    "20% OF 500",
    "15% OFF 200",
    "100 + -20",
    "(-36.78)",
  ].join("\n"));
  assertTokenCoverage(doc);

  assert.equal(doc.lines[0].formatted, "14");
  assert.equal(doc.lines[1].formatted, "21");
  assert.equal(doc.lines[2].kind, "variable");
  assert.equal(doc.lines[2].formatted, "10.5");
  assert.equal(doc.lines[3].formatted, "21");
  assert.equal(doc.lines[4].kind, "variable");
  assert.equal(doc.lines[4].formatted, "20");
  assert.equal(doc.lines[5].formatted, "40");
  assert.equal(doc.lines[6].formatted, "0"); // never -0
  assert.equal(doc.lines[7].formatted, "30%");
  assert.equal(doc.lines[8].formatted, "100");
  assert.equal(doc.lines[9].formatted, "170");
  assert.equal(doc.lines[10].formatted, "80");
  assert.equal(doc.lines[11].formatted, "-36.78");
});

test("UI bridge contracts: popover arrow navigation state, gotoo-visibility listener, and first-frame CSS vars", () => {
  const appSource = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/app.js"), "utf8");
  const cssSource = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/style.css"), "utf8");

  // Fix 2: movePopoverFocus snapshots prevIndex before calling clearPopoverFocus()
  const moveMatch = appSource.match(/function movePopoverFocus\(delta\)\s*\{[\s\S]*?\n  \}/);
  assert.ok(moveMatch, "movePopoverFocus function must exist");
  const moveBody = moveMatch[0];
  const prevIdxPos = moveBody.indexOf("const prevIndex = state.popoverFocusIndex");
  const clearPos = moveBody.indexOf("clearPopoverFocus()");
  assert.ok(prevIdxPos !== -1 && clearPos !== -1 && prevIdxPos < clearPos, "prevIndex must be captured before clearPopoverFocus()");
  assert.ok(moveBody.includes("(prevIndex + delta + items.length) % items.length"), "next index must advance from prevIndex");

  // Fix 5: app.js listens to host gotoo-visibility event
  assert.ok(appSource.includes('window.addEventListener("gotoo-visibility"'), "app.js must listen for gotoo-visibility");
  assert.ok(appSource.includes("flushDraftSave()"), "gotoo-visibility hidden must flush draft");

  // Fix 4: style.css supports .atDocumentStart bridge CSS vars and data-gotoo-* attributes
  assert.ok(cssSource.includes("--gotoo-font-ui"), "style.css must fall back to --gotoo-font-ui");
  assert.ok(cssSource.includes("--gotoo-font-mono"), "style.css must fall back to --gotoo-font-mono");
  assert.ok(cssSource.includes("--calc-text-scale: var(--gotoo-text-scale, 1)"), "style.css must consume --gotoo-text-scale");
  assert.ok(cssSource.includes(':root:not([data-theme="light"]):not([data-gotoo-theme="light"])'));
  assert.ok(cssSource.includes(':root[data-gotoo-theme="dark"]'));
  assert.ok(cssSource.includes(':root[data-gotoo-contrast="high"]'));
  assert.ok(cssSource.includes(':root[data-gotoo-reduce-motion="true"] *'));
});
