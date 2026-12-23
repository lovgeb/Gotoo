import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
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
  assert.deepEqual(manifest.fileAssociations, [
    {
      suffixes: [".calc.md"],
      autoOpenOnSelect: true,
      displayName: "灵算计算表",
    },
  ]);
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

test("Line references (line N, 第N行, prev/上行/上一行) and anti-cycle guards", () => {
  const doc = evaluateDocument([
    "标题行",
    "100 餐饮",
    "line 2 + 50",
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
    "line 3 + 1",
    "line 5 + 1",
    "line 2 + 1",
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

test("Smart file naming (.calc.md): heading, plain title, suffix dedup, sanitization, and fallback", () => {
  const fixedDate = new Date(2026, 11, 16, 15, 30, 0);

  // 1. Plain title in first 3 lines (screenshot)
  assert.equal(suggestFileName(SCREENSHOT_DOC, fixedDate), "伯虎十二月.calc.md");

  // 2. Markdown heading strips `# `
  assert.equal(
    suggestFileName("\n# 伯虎十二月账单\n-36.78 智谱两日卡", fixedDate),
    "伯虎十二月账单.calc.md"
  );

  // 3. No title -> first annotated calc line remark
  assert.equal(
    suggestFileName("-36.78 智谱两日卡\n477.5 * 2 App Store", fixedDate),
    "智谱两日卡.calc.md"
  );

  // 4. Duplicate extension prevention (`.calc.md`, `.md`, uppercase, chained)
  assert.equal(suggestFileName("伯虎十二月.calc.md\n100", fixedDate), "伯虎十二月.calc.md");
  assert.equal(suggestFileName("伯虎十二月.md\n100", fixedDate), "伯虎十二月.calc.md");
  assert.equal(suggestFileName("# 伯虎十二月.CALC.MD\n100", fixedDate), "伯虎十二月.calc.md");
  assert.equal(suggestFileName("伯虎十二月.calc.md.md\n100", fixedDate), "伯虎十二月.calc.md");
  assert.equal(
    suggestFileName(".calc.md\n100 + 200", fixedDate),
    "计算记录-2026-12-16-1530.calc.md"
  );

  // 5. Pure math -> fallback timestamp
  assert.equal(
    suggestFileName("100 + 200\n50 * 3", fixedDate),
    "计算记录-2026-12-16-1530.calc.md"
  );

  // 6. Sanitization: `/ : \0`, control chars, leading dots, `..`, collapsing whitespace, stem <= 40 chars
  assert.equal(
    suggestFileName("# ...  2026/12:16\0  \t 费用..汇总  \n100", fixedDate),
    "2026 12 16 费用.汇总.calc.md"
  );
  assert.equal(
    suggestFileName("...  伯虎/十二月:账单\0  \t 费用..汇总  \n100", fixedDate),
    "伯虎 十二月 账单 费用.汇总.calc.md"
  );

  const longTitle = "这是一段非常非常长用来验证截断长度绝不超过四十个字符的财务计算记录标题名称测试文本";
  const longName = suggestFileName(`${longTitle}\n100`, fixedDate);
  assert.ok(longName.endsWith(".calc.md"));
  assert.ok(Array.from(longName.slice(0, -".calc.md".length)).length <= 40);

  // 7. All-illegal characters fall back safely (never `.calc.md`)
  assert.equal(
    suggestFileName("///:::...\0\n100", fixedDate),
    "计算记录-2026-12-16-1530.calc.md"
  );
});

test("Markdown export format & lossless gotoo-calculator-raw round-trip", () => {
  const fixedDate = new Date(2026, 11, 16, 15, 30, 0);
  const md = exportMarkdown(SCREENSHOT_DOC, null, { now: fixedDate });

  assert.ok(md.startsWith("# 伯虎十二月\n\n"));
  assert.ok(!md.startsWith("# 伯虎十二月.calc"));
  assert.ok(
    md.includes("> 总计：**700.11**（11 项 · 均值 63.65） · 保存于 2026-12-16 15:30")
  );
  assert.ok(md.includes("| 行 | 表达式与说明 | 结果 |"));
  assert.ok(md.includes("| 2 | -36.78 智谱两日卡 | -36.78 |"));
  assert.ok(md.includes("| 4 | 477.5 × 2 App Store | 955 |"));
  assert.ok(md.includes("| **总计** | **共 11 项有效计算** | **700.11** |"));
  assert.ok(md.includes("<!-- gotoo-calculator-raw\n"));

  // Explicit .calc.md fileName strips `.calc.md` cleanly for heading
  const mdNamed = exportMarkdown("100 + 200", null, {
    now: fixedDate,
    fileName: "测试计算表.calc.md",
  });
  assert.ok(mdNamed.startsWith("# 测试计算表\n\n"));

  // Round-trip raw block verbatim (including CRLF normalization)
  const extracted = extractRawFromMarkdown(md);
  assert.equal(extracted, SCREENSHOT_DOC);
  assert.equal(extractRawFromMarkdown(md.replace(/\n/g, "\r\n")), SCREENSHOT_DOC);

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
  assert.equal(extractRawFromMarkdown(emptyMd), "");
});

test("extractRawFromMarkdown fallback recovery when hidden raw block is absent", () => {
  const fixedDate = new Date(2026, 11, 16, 15, 30, 0);

  // 1. Exported screenshot doc with `<!-- gotoo-calculator-raw ... -->` deleted
  const md = exportMarkdown(SCREENSHOT_DOC, null, { now: fixedDate });
  const withoutHiddenBlock = md.replace(/\n<!-- gotoo-calculator-raw[\s\S]*?-->\s*/m, "\n");
  const recoveredScreenshot = extractRawFromMarkdown(withoutHiddenBlock);
  assert.ok(!recoveredScreenshot.includes("**总计**"));
  assert.ok(!recoveredScreenshot.includes("表达式与说明"));
  assert.ok(!recoveredScreenshot.startsWith("# 伯虎十二月\n伯虎十二月"), "Must not duplicate title already in table row 1");
  assert.ok(recoveredScreenshot.startsWith("伯虎十二月\n-36.78 智谱两日卡"));
  const reEvaluated = evaluateDocument(recoveredScreenshot);
  assert.equal(reEvaluated.summary.count, 11);
  assert.equal(reEvaluated.summary.totalFormatted, "700.11");

  // 2. Externally edited Markdown table where `# 标题` is NOT in row 1, plus escaped pipes & divider
  const externalTableMd = [
    "# 外部编辑预算",
    "",
    "> 外部备注",
    "",
    "| 行 | 表达式与说明 | 结果 |",
    "|---:|---|---:|",
    "| 1 | 100 A \\| B 采购 | 100 |",
    "| 2 | ——— |  |",
    "| 3 | 250 + 50 交通 | 300 |",
    "| **总计** | **共 2 项有效计算** | **400** |",
    "",
  ].join("\n");
  const recoveredExternal = extractRawFromMarkdown(externalTableMd);
  assert.equal(
    recoveredExternal,
    ["# 外部编辑预算", "100 A | B 采购", "---", "250 + 50 交通"].join("\n")
  );
  const externalDoc = evaluateDocument(recoveredExternal);
  assert.equal(externalDoc.summary.count, 2);
  assert.equal(externalDoc.summary.totalFormatted, "400");
  assert.equal(externalDoc.lines[2].kind, "divider");

  // 3. Plain text / non-table Markdown fallback (never opens blank)
  const plainMd = "\n\n  \n咖啡 35 + 午餐 48\n打车 28.5\n\n  ";
  assert.equal(extractRawFromMarkdown(plainMd), "咖啡 35 + 午餐 48\n打车 28.5");
  assert.equal(extractRawFromMarkdown("   \n\n  "), "");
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

test("Document-bound mode static contracts: openFile bridge, in-place overwrite, dirty cache, and UI affordances", () => {
  const appSource = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/app.js"), "utf8");
  const htmlSource = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/index.html"), "utf8");
  const cssSource = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/style.css"), "utf8");

  // 1. Host openFile push + pull cold-start defense
  assert.ok(appSource.includes("bridge.workspace.onOpenFile"), "app.js must subscribe to workspace.onOpenFile");
  assert.ok(appSource.includes("bridge.workspace.getOpenedFile"), "app.js must pull workspace.getOpenedFile on bootstrap");

  // 2. Dual-mode save: in-place overwrite vs rename
  assert.ok(appSource.includes('conflictPolicy: "overwrite"'), 'app.js must support conflictPolicy: "overwrite" for in-place saves');
  assert.ok(appSource.includes("revealInMiddlePane: false"), "in-place overwrite must avoid re-revealing middle pane");
  assert.ok(appSource.includes('conflictPolicy: "rename"'), 'app.js must use conflictPolicy: "rename" for draft/save-as');
  assert.ok(appSource.includes("overwrite_not_authorized"), "app.js must handle overwrite_not_authorized gracefully");

  // 3. Idempotency and unsaved data protection
  assert.ok(appSource.includes("dirtyBuffersByPath"), "app.js must preserve unsaved edits per bound file path");
  assert.ok(
    appSource.includes("state.boundFile.path === payload.path") &&
      appSource.includes("state.lastSavedContent === payload.content"),
    "app.js must guard idempotent openFile events without resetting caret/undo"
  );
  assert.ok(appSource.includes("engine.extractRawFromMarkdown"), "app.js must extract source via extractRawFromMarkdown");
  assert.ok(appSource.includes('.menu-item:not([hidden])'), "popover arrow navigation must skip hidden menu items");

  // 4. HTML & CSS affordances for bound-file pill, dirty dot, and contextual menu items
  assert.ok(htmlSource.includes('id="file-pill"'));
  assert.ok(htmlSource.includes('id="file-dirty-dot"'));
  assert.ok(htmlSource.includes('data-action="reveal-bound-file"'));
  assert.ok(htmlSource.includes('data-action="restore-draft"'));
  assert.ok(cssSource.includes(".file-pill[hidden]"));
  assert.ok(cssSource.includes(".menu-item[hidden]"));
  assert.ok(cssSource.includes(".file-dirty-dot"));
});

test("Document-bound mode behavioral flow: draft protection, dirtyBuffersByPath, idempotency, in-place overwrite, readOnly, and undo", async () => {
  const html = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/index.html"), "utf8");
  const appCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/app.js"), "utf8");
  const idMatches = [...html.matchAll(/id="([^"]+)"/g)].map((m) => m[1]);
  const elements = new Map();

  function makeEl(id = "", tag = "div") {
    const classes = new Set();
    const attrs = new Map();
    const listeners = new Map();
    const el = {
      id,
      tagName: tag.toUpperCase(),
      hidden: false,
      value: "",
      textContent: "",
      title: "",
      clientWidth: 280,
      clientHeight: 400,
      offsetHeight: 400,
      scrollWidth: 40,
      scrollTop: 0,
      selectionStart: 0,
      selectionEnd: 0,
      children: [],
      style: {},
      dataset: {},
      classList: {
        add: (...cs) => cs.forEach((c) => classes.add(c)),
        remove: (...cs) => cs.forEach((c) => classes.delete(c)),
        toggle: (c, f) => {
          if (f === undefined) {
            if (classes.has(c)) classes.delete(c);
            else classes.add(c);
          } else if (f) {
            classes.add(c);
          } else {
            classes.delete(c);
          }
        },
        contains: (c) => classes.has(c),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: (k) => attrs.get(k) ?? null,
      addEventListener: (ev, fn) => {
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).push(fn);
      },
      dispatchEvent: (ev) => {
        for (const fn of listeners.get(ev.type) || []) fn(ev);
      },
      focus: () => {},
      click: () => {
        for (const fn of listeners.get("click") || []) {
          fn({ stopPropagation() {}, preventDefault() {}, target: el });
        }
      },
      setSelectionRange: (s, e) => {
        el.selectionStart = s;
        el.selectionEnd = e;
      },
      setRangeText: (r, s, e) => {
        el.value = el.value.slice(0, s) + r + el.value.slice(e);
      },
      replaceChildren: (frag) => {
        el.children = frag ? frag.children || [] : [];
      },
      appendChild: (c) => {
        el.children.push(c);
        return c;
      },
      getBoundingClientRect: () => ({ height: 26 }),
      querySelector: () => null,
      querySelectorAll: () => [],
      contains: () => false,
      closest: () => null,
      get firstElementChild() {
        return el.children[0] || null;
      },
    };
    return el;
  }

  for (const id of idMatches) {
    elements.set(id, makeEl(id));
  }
  for (const hid of [
    "file-pill",
    "file-dirty-dot",
    "file-readonly-tag",
    "toast-bar",
    "toast-action",
    "total-copied-badge",
    "total-mode-menu",
    "more-menu",
    "menu-item-reveal-file",
    "menu-item-restore-draft",
  ]) {
    elements.get(hid).hidden = true;
  }

  const storageMap = new Map([["draft", "我的草稿 10 + 20"]]);
  const saveCalls = [];
  const revealCalls = [];
  let openFileCb = null;
  let nextSaveError = null;
  let echoOpenFileDuringSave = true;

  const sandbox = {
    console,
    setTimeout,
    clearTimeout,
    Date,
    Map,
    Set,
    Array,
    Object,
    Promise,
    Error,
    Event: class {
      constructor(type) {
        this.type = type;
      }
    },
    document: {
      readyState: "complete",
      documentElement: { dataset: {}, style: { setProperty() {} } },
      visibilityState: "visible",
      getElementById: (id) => {
        assert.ok(elements.has(id), `Expected element #${id} in index.html`);
        return elements.get(id);
      },
      createDocumentFragment: () => ({
        children: [],
        appendChild(c) {
          this.children.push(c);
        },
      }),
      createElement: (tag) => makeEl("", tag),
      querySelectorAll: () => [],
      addEventListener: () => {},
      execCommand: () => false,
    },
    window: null,
    navigator: {},
  };

  sandbox.window = {
    GotooCalcEngine: engine,
    innerWidth: 280,
    requestAnimationFrame: (fn) => {
      fn();
      return 1;
    },
    addEventListener: () => {},
    localStorage: { getItem: () => null, setItem: () => {} },
    gotoo: {
      theme: { getCurrent: async () => ({ isDark: false }), onChange: () => {} },
      storage: {
        get: async (k) => (storageMap.has(k) ? storageMap.get(k) : null),
        set: async (k, v) => {
          storageMap.set(k, v);
        },
      },
      workspace: {
        getActiveDirectory: async () => ({ path: "/tmp/work", name: "work" }),
        onSelectionChange: () => {},
        onOpenFile: (cb) => {
          openFileCb = cb;
        },
        getOpenedFile: async () => null,
        chooseFolder: async () => ({ path: "/tmp/other", cancelled: false }),
        revealInGotoo: async (p) => {
          revealCalls.push(p);
          return { ok: true };
        },
        saveFile: async (opts) => {
          saveCalls.push(opts);
          if (nextSaveError) {
            const err = nextSaveError;
            nextSaveError = null;
            throw err;
          }
          const savedPath = `${opts.directory || "/tmp/work"}/${opts.suggestedFileName}`;
          const res = {
            saved: true,
            path: savedPath,
            fileName: opts.suggestedFileName,
            directory: opts.directory || "/tmp/work",
            renamedFromConflict: false,
            overwritten: opts.conflictPolicy === "overwrite",
            revealed: Boolean(opts.revealInMiddlePane),
          };
          if (echoOpenFileDuringSave && openFileCb) {
            openFileCb({
              path: res.path,
              fileName: res.fileName,
              directory: res.directory,
              content: opts.content,
              readOnly: false,
              modifiedAt: "2026-12-16T10:00:00Z",
            });
          }
          return res;
        },
      },
      clipboard: { writeText: async () => {} },
      ui: { showStatus: async () => {} },
    },
  };

  vm.runInNewContext(appCode, sandbox);
  await new Promise((r) => setTimeout(r, 25));

  const editor = elements.get("editor");
  const filePill = elements.get("file-pill");
  const filePillName = elements.get("file-pill-name");
  const dirtyDot = elements.get("file-dirty-dot");
  const folderPill = elements.get("folder-pill");
  const btnSave = elements.get("btn-save");
  const btnChoose = elements.get("btn-choose-folder");
  const toastMsg = elements.get("toast-message");
  const toastAction = elements.get("toast-action");

  // 1. Draft mode -> edit draft -> open File A flushes draft before binding
  editor.value = "临时草稿 88 + 12";
  editor.dispatchEvent({ type: "input" });
  const fileARaw = "伯虎十二月\n-36.78 智谱两日卡\n100";
  const fileAMd = exportMarkdown(fileARaw, null, { fileName: "伯虎十二月.calc.md" });
  openFileCb({
    path: "/tmp/work/伯虎十二月.calc.md",
    fileName: "伯虎十二月.calc.md",
    directory: "/tmp/work",
    content: fileAMd,
    readOnly: false,
    modifiedAt: "2026-12-16T09:00:00Z",
  });
  assert.equal(storageMap.get("draft"), "临时草稿 88 + 12");
  assert.equal(editor.value, fileARaw);
  assert.equal(filePill.hidden, false);
  assert.equal(folderPill.hidden, true);
  assert.equal(dirtyDot.hidden, true);

  // 2. Edit File A -> dirty dot shows, draft storage untouched, idempotent re-open keeps caret & edit
  editor.value = `${fileARaw}\n25 咖啡`;
  editor.selectionStart = 6;
  editor.dispatchEvent({ type: "input" });
  assert.equal(dirtyDot.hidden, false);
  assert.equal(storageMap.get("draft"), "临时草稿 88 + 12");
  openFileCb({
    path: "/tmp/work/伯虎十二月.calc.md",
    fileName: "伯虎十二月.calc.md",
    directory: "/tmp/work",
    content: fileAMd,
    readOnly: false,
    modifiedAt: "2026-12-16T09:00:00Z",
  });
  assert.equal(editor.value, `${fileARaw}\n25 咖啡`);
  assert.equal(editor.selectionStart, 6);

  // 3. Switch to File B and back to File A -> dirty buffer restored
  const fileBRaw = "项目预算\n500 + 200";
  const fileBMd = exportMarkdown(fileBRaw, null, { fileName: "项目预算.calc.md" });
  openFileCb({
    path: "/tmp/work/项目预算.calc.md",
    fileName: "项目预算.calc.md",
    directory: "/tmp/work",
    content: fileBMd,
    readOnly: false,
  });
  assert.equal(editor.value, fileBRaw);
  assert.equal(dirtyDot.hidden, true);

  openFileCb({
    path: "/tmp/work/伯虎十二月.calc.md",
    fileName: "伯虎十二月.calc.md",
    directory: "/tmp/work",
    content: fileAMd,
    readOnly: false,
  });
  assert.equal(editor.value, `${fileARaw}\n25 咖啡`);
  assert.equal(dirtyDot.hidden, false);

  // 4. In-place save uses overwrite + revealInMiddlePane:false and clears dirty dot
  btnSave.click();
  await new Promise((r) => setTimeout(r, 20));
  assert.equal(saveCalls.at(-1).conflictPolicy, "overwrite");
  assert.equal(saveCalls.at(-1).revealInMiddlePane, false);
  assert.equal(dirtyDot.hidden, true);
  assert.ok(toastMsg.textContent.includes("已更新「伯虎十二月.calc.md」"));

  // 5. overwrite_not_authorized guides Save As
  editor.value = `${fileARaw}\n99 测试`;
  editor.dispatchEvent({ type: "input" });
  nextSaveError = new Error("overwrite_not_authorized: 未授权覆写");
  btnSave.click();
  await new Promise((r) => setTimeout(r, 20));
  assert.ok(toastMsg.textContent.includes("另存为"));
  assert.equal(dirtyDot.hidden, false);

  // 6. Save As chooses folder + rename + revealInMiddlePane:true + switches bound file
  btnChoose.click();
  await new Promise((r) => setTimeout(r, 25));
  assert.equal(saveCalls.at(-1).conflictPolicy, "rename");
  assert.equal(saveCalls.at(-1).revealInMiddlePane, true);
  assert.equal(saveCalls.at(-1).directory, "/tmp/other");
  assert.equal(dirtyDot.hidden, true);

  // 7. Read-only file warns and does NOT attempt overwrite
  const roMd = exportMarkdown("只读账单\n123", null, { fileName: "只读账单.calc.md" });
  openFileCb({
    path: "/tmp/ro/只读账单.calc.md",
    fileName: "只读账单.calc.md",
    directory: "/tmp/ro",
    content: roMd,
    readOnly: true,
  });
  const countBeforeRoSave = saveCalls.length;
  btnSave.click();
  await new Promise((r) => setTimeout(r, 20));
  assert.equal(saveCalls.length, countBeforeRoSave, "Read-only file must not invoke overwrite saveFile");
  assert.ok(toastMsg.textContent.includes("只读"));

  // 8. Clear to new blank draft supports 1-step Undo back to bound file
  elements.get("more-menu").dispatchEvent({
    type: "click",
    target: { closest: () => ({ dataset: { action: "clear-all" } }) },
  });
  assert.equal(filePill.hidden, true);
  assert.equal(editor.value, "");
  toastAction.click();
  assert.equal(filePill.hidden, false);
  assert.equal(filePillName.textContent, "只读账单.calc.md");
  assert.equal(editor.value, "只读账单\n123");

  // 9. File pill click reveals bound file in Gotoo middle pane
  filePill.click();
  assert.equal(revealCalls.at(-1), "/tmp/ro/只读账单.calc.md");

  // 10. Stale persisted lastSaveDirectory triggering directory_not_authorized prompts chooseFolder and retries
  elements.get("more-menu").dispatchEvent({
    type: "click",
    target: { closest: () => ({ dataset: { action: "clear-all" } }) },
  });
  editor.value = "重新授权测试\n100 + 200";
  editor.dispatchEvent({ type: "input" });

  let chooseFolderCalls = 0;
  let lastChooseOpts = null;
  let nextChooseResult = { path: "/tmp/reauthorized", cancelled: false };
  sandbox.window.gotoo.workspace.chooseFolder = async (opts) => {
    chooseFolderCalls += 1;
    lastChooseOpts = opts;
    return nextChooseResult;
  };
  nextSaveError = Object.assign(new Error("directory_not_authorized: 目录未授权"), {
    code: "directory_not_authorized",
  });
  btnSave.click();
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(chooseFolderCalls, 1, "Should prompt chooseFolder on directory_not_authorized");
  assert.equal(lastChooseOpts.defaultPath, "/tmp/other");
  assert.equal(saveCalls.at(-1).directory, "/tmp/reauthorized");
  assert.equal(storageMap.get("lastSaveDirectory"), "/tmp/reauthorized");
  assert.equal(dirtyDot.hidden, true);
  assert.ok(toastMsg.textContent.includes("已保存"));

  // 11. Cancelling chooseFolder on directory_not_authorized does not write silently and offers active-dir fallback
  elements.get("more-menu").dispatchEvent({
    type: "click",
    target: { closest: () => ({ dataset: { action: "clear-all" } }) },
  });
  editor.value = "取消授权测试\n50 + 50";
  editor.dispatchEvent({ type: "input" });
  const saveCountBeforeCancel = saveCalls.length;
  nextChooseResult = { path: null, cancelled: true };
  nextSaveError = new Error("directory_not_authorized: 目录未授权");
  btnSave.click();
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(chooseFolderCalls, 2);
  assert.equal(lastChooseOpts.defaultPath, "/tmp/reauthorized");
  assert.equal(saveCalls.length, saveCountBeforeCancel + 1, "Cancelled re-auth must not retry saveFile silently");
  assert.ok(toastMsg.textContent.includes("尚未在本次会话授权"));
  assert.equal(toastAction.textContent, "改用当前目录");

  // Clicking the fallback action switches to followActiveDirectory and saves to /tmp/work
  toastAction.click();
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(saveCalls.at(-1).directory, "/tmp/work");
  assert.equal(storageMap.get("followActiveDirectory"), "true");
  assert.equal(dirtyDot.hidden, true);
});

test("soulver-calculator manifest.json and ui/i18n.js provide complete en and zh-Hans parity", () => {
  const manifest = JSON.parse(
    fs.readFileSync(path.join(PLUGIN_ROOT, "manifest.json"), "utf8")
  );
  assert.equal(manifest.schemaVersion, 1);
  assert.ok(manifest.localizations && typeof manifest.localizations === "object");

  for (const locale of ["en", "zh-Hans"]) {
    const loc = manifest.localizations[locale];
    assert.ok(loc, `manifest.localizations must contain ${locale}`);
    assert.ok(typeof loc.name === "string" && loc.name.length > 0);
    assert.ok(typeof loc.description === "string" && loc.description.length > 0);
    assert.ok(loc.widget && typeof loc.widget.tabTitle === "string" && loc.widget.tabTitle.length > 0);
    assert.ok(
      loc.fileAssociations &&
        typeof loc.fileAssociations[".calc.md"] === "string" &&
        loc.fileAssociations[".calc.md"].length > 0
    );
  }
  assert.equal(manifest.localizations.en.name, "Soulver Calculator");
  assert.equal(manifest.localizations["zh-Hans"].name, "灵算计算器");

  const i18n = engine.i18n;
  assert.ok(i18n.DICTIONARIES.en && i18n.DICTIONARIES["zh-Hans"]);
  const enKeys = Object.keys(i18n.DICTIONARIES.en).sort();
  const zhKeys = Object.keys(i18n.DICTIONARIES["zh-Hans"]).sort();
  assert.deepEqual(enKeys, zhKeys, "en and zh-Hans dictionaries must have identical keys");

  const placeholderRe = /\{([A-Za-z0-9_]+)\}/g;
  for (const key of enKeys) {
    const enVal = i18n.DICTIONARIES.en[key];
    const zhVal = i18n.DICTIONARIES["zh-Hans"][key];
    assert.ok(typeof enVal === "string" && enVal.length > 0, `Empty en value for ${key}`);
    assert.ok(typeof zhVal === "string" && zhVal.length > 0, `Empty zh-Hans value for ${key}`);
    const enPh = [...enVal.matchAll(placeholderRe)].map((m) => m[1]).sort();
    const zhPh = [...zhVal.matchAll(placeholderRe)].map((m) => m[1]).sort();
    assert.deepEqual(enPh, zhPh, `Placeholder mismatch for key ${key}`);
  }

  assert.equal(i18n.normalizeLocale("en-US"), "en");
  assert.equal(i18n.normalizeLocale("zh-Hans-CN"), "zh-Hans");
  assert.equal(i18n.normalizeLocale("zh_CN"), "zh-Hans");
});

test("Engine English localization: CalcError messages, fallback file name, Markdown export & recovery", () => {
  const fixedDate = new Date(2026, 11, 16, 15, 30, 0);

  const errDoc = evaluateDocument("10 / 0\n(1 + 2\nline 5 + 1", { locale: "en" });
  assert.equal(errDoc.lines[0].error.message, "Cannot divide by 0");
  assert.equal(errDoc.lines[0].error.shortLabel, "Div by 0");
  assert.equal(errDoc.lines[1].error.message, "Missing closing parenthesis )");
  assert.equal(errDoc.lines[1].error.shortLabel, "Missing )");
  assert.equal(errDoc.lines[2].error.message, "Can only reference lines above the current line (line 5)");
  assert.equal(errDoc.lines[2].error.shortLabel, "Invalid ref");

  assert.equal(
    suggestFileName("100 + 200\n50 * 3", fixedDate, { locale: "en" }),
    "Calculation-2026-12-16-1530.calc.md"
  );

  const mdEn = exportMarkdown("Monthly Budget\n-36.78 Cloud\n100 Bonus", null, {
    now: fixedDate,
    locale: "en",
  });
  assert.ok(mdEn.startsWith("# Monthly Budget\n\n"));
  assert.ok(mdEn.includes("> Total: **63.22** (2 items · Average 31.61) · Saved at 2026-12-16 15:30"));
  assert.ok(mdEn.includes("| Line | Expression & Notes | Result |"));
  assert.ok(mdEn.includes("| **Total** | **2 valid calculations** | **63.22** |"));

  // Table-only recovery without hidden raw block works for English Markdown tables too
  const withoutHiddenBlock = mdEn.replace(/\n<!-- gotoo-calculator-raw[\s\S]*?-->\s*/m, "\n");
  const recovered = extractRawFromMarkdown(withoutHiddenBlock);
  assert.ok(!recovered.includes("**Total**"));
  assert.ok(recovered.includes("-36.78 Cloud"));
  assert.ok(recovered.includes("100 Bonus"));
  const reEvaluated = evaluateDocument(recovered, { locale: "en" });
  assert.equal(reEvaluated.summary.totalFormatted, "63.22");
});

test("App UI locale bridge: English initial boot from window.gotoo.locale and runtime gotoo-locale switching", async () => {
  const html = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/index.html"), "utf8");
  const i18nCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/i18n.js"), "utf8");
  const appCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/app.js"), "utf8");
  const idMatches = [...html.matchAll(/id="([^"]+)"/g)].map((m) => m[1]);
  const elements = new Map();
  const dataI18nNodes = [];

  function makeEl(id = "", tag = "div") {
    const classes = new Set();
    const attrs = new Map();
    const listeners = new Map();
    const el = {
      id,
      tagName: tag.toUpperCase(),
      hidden: false,
      value: "",
      textContent: "",
      title: "",
      clientWidth: 280,
      clientHeight: 400,
      offsetHeight: 400,
      scrollWidth: 40,
      scrollTop: 0,
      selectionStart: 0,
      selectionEnd: 0,
      children: [],
      style: {},
      dataset: {},
      classList: {
        add: (...cs) => cs.forEach((c) => classes.add(c)),
        remove: (...cs) => cs.forEach((c) => classes.delete(c)),
        toggle: (c, f) => {
          if (f === undefined) {
            if (classes.has(c)) classes.delete(c);
            else classes.add(c);
          } else if (f) {
            classes.add(c);
          } else {
            classes.delete(c);
          }
        },
        contains: (c) => classes.has(c),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: (k) => attrs.get(k) ?? null,
      addEventListener: (ev, fn) => {
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).push(fn);
      },
      dispatchEvent: (ev) => {
        for (const fn of listeners.get(ev.type) || []) fn(ev);
      },
      focus: () => {},
      click: () => {
        for (const fn of listeners.get("click") || []) {
          fn({ stopPropagation() {}, preventDefault() {}, target: el });
        }
      },
      setSelectionRange: (s, e) => {
        el.selectionStart = s;
        el.selectionEnd = e;
      },
      setRangeText: (r, s, e) => {
        el.value = el.value.slice(0, s) + r + el.value.slice(e);
      },
      replaceChildren: (frag) => {
        el.children = frag.children || [];
      },
      appendChild: (c) => {
        el.children.push(c);
        return c;
      },
      getBoundingClientRect: () => ({ height: 26 }),
      querySelector: () => null,
      querySelectorAll: () => [],
      contains: () => false,
      closest: () => null,
      get firstElementChild() {
        return el.children[0] || null;
      },
    };
    return el;
  }

  for (const id of idMatches) {
    elements.set(id, makeEl(id));
  }
  const placeholderEl = elements.get("editor-placeholder");
  placeholderEl.setAttribute("data-i18n", "editor.placeholder");
  dataI18nNodes.push(placeholderEl);
  const saveLabelEl = makeEl("save-label", "span");
  saveLabelEl.setAttribute("data-i18n", "toolbar.save.label");
  dataI18nNodes.push(saveLabelEl);

  const windowListeners = new Map();
  let localeChangeCb = null;

  const sandbox = {
    console,
    setTimeout,
    clearTimeout,
    Date,
    Map,
    Set,
    Array,
    Object,
    Promise,
    Error,
    Event: class {
      constructor(type) {
        this.type = type;
      }
    },
    document: {
      title: "",
      readyState: "complete",
      documentElement: { lang: "en", dataset: { gotooLocale: "en" }, style: { setProperty() {} } },
      visibilityState: "visible",
      getElementById: (id) => elements.get(id),
      createDocumentFragment: () => ({
        children: [],
        appendChild(c) {
          this.children.push(c);
        },
      }),
      createElement: (tag) => makeEl("", tag),
      querySelectorAll: (selector) => {
        if (selector === "[data-i18n]") return dataI18nNodes;
        return [];
      },
      addEventListener: () => {},
      execCommand: () => false,
    },
    window: null,
    navigator: { language: "en-US" },
  };

  sandbox.window = {
    GotooCalcEngine: engine,
    innerWidth: 280,
    requestAnimationFrame: (fn) => {
      fn();
      return 1;
    },
    addEventListener: (ev, fn) => {
      if (!windowListeners.has(ev)) windowListeners.set(ev, []);
      windowListeners.get(ev).push(fn);
    },
    dispatchEvent: (ev) => {
      for (const fn of windowListeners.get(ev.type) || []) fn(ev);
    },
    localStorage: { getItem: () => null, setItem: () => {} },
    gotoo: {
      locale: "en",
      i18n: {
        getLocale: () => sandbox.window.gotoo.locale,
        onChange: (cb) => {
          localeChangeCb = cb;
        },
      },
      theme: { getCurrent: async () => ({ isDark: false }), onChange: () => {} },
      storage: { get: async () => null, set: async () => {} },
      workspace: {
        getActiveDirectory: async () => null,
        onSelectionChange: () => {},
        onOpenFile: () => {},
        getOpenedFile: async () => null,
      },
      clipboard: { writeText: async () => {} },
      ui: { showStatus: async () => {} },
    },
  };
  sandbox.globalThis = sandbox;

  vm.runInNewContext(i18nCode, sandbox);
  sandbox.window.GotooCalcI18n = sandbox.GotooCalcI18n;
  vm.runInNewContext(appCode, sandbox);
  await new Promise((r) => setTimeout(r, 20));

  // Initial English render
  assert.equal(sandbox.document.title, "Soulver Calculator");
  assert.equal(sandbox.document.documentElement.lang, "en");
  assert.equal(saveLabelEl.textContent, "Save");
  assert.equal(elements.get("folder-name").textContent, "Documents");
  assert.equal(elements.get("total-mode-label").textContent, "Total");
  assert.ok(placeholderEl.textContent.includes("Enter math or notes"));

  // Runtime locale switch via host bridge callback -> zh-Hans
  sandbox.window.gotoo.locale = "zh-Hans";
  assert.ok(typeof localeChangeCb === "function");
  localeChangeCb("zh-Hans");
  assert.equal(sandbox.document.title, "灵算计算器");
  assert.equal(sandbox.document.documentElement.lang, "zh-Hans");
  assert.equal(saveLabelEl.textContent, "保存");
  assert.equal(elements.get("folder-name").textContent, "文稿");
  assert.equal(elements.get("total-mode-label").textContent, "总数");

  // Runtime locale switch via gotoo-locale CustomEvent -> en
  sandbox.window.gotoo.locale = "en";
  sandbox.window.dispatchEvent({ type: "gotoo-locale", detail: { locale: "en" } });
  assert.equal(sandbox.document.title, "Soulver Calculator");
  assert.equal(sandbox.document.documentElement.lang, "en");
  assert.equal(saveLabelEl.textContent, "Save");
  assert.equal(elements.get("total-mode-label").textContent, "Total");
});

test("Indexed variable lookup, sticky regexes, and O(1) prev tracking preserve exact semantics", () => {
  const doc = evaluateDocument([
    "a = 2",
    "ab = 10",
    "abc = 100",
    "单价 = 5",
    "单价表 = 50",
    "折扣 = 20%",
    "toString = 7",
    "constructor = 3",
    "a + ab + abc",
    "单价 + 单价表",
    "500的折扣",
    "原单价 9",
    "toString * constructor",
    "单价 = 8",
    "单价 * 2",
    "小计 备注",
    "小计 单价",
    "// comment line",
    "",
    "10 / 0",
    "prev + 4",
    "上行 * 2",
    "上一行 - 6",
    "GPT-4o App-Store .5 + 1,200.5",
  ].join("\n"));
  assertTokenCoverage(doc);

  assert.equal(doc.lines[8].formatted, "112"); // 2 + 10 + 100
  assert.equal(doc.lines[9].formatted, "55"); // 5 + 50
  assert.equal(doc.lines[10].formatted, "100"); // `500的折扣` -> 500 * 20% = 100
  assert.equal(doc.lines[11].formatted, "9"); // `原单价` does not match `单价`
  assert.ok(doc.lines[11].tokens.every((t) => t.type !== "variable"));
  assert.equal(doc.lines[12].formatted, "21"); // 7 * 3 (prototype-safe trie)
  assert.equal(doc.lines[14].formatted, "16"); // reassigned `单价 = 8` -> 8 * 2
  assert.equal(doc.lines[15].kind, "subtotal");
  assert.equal(doc.lines[16].kind, "calc"); // trailing contains variable `单价`, not plain subtotal
  assert.equal(doc.lines[16].formatted, "8");
  assert.equal(doc.lines[19].kind, "error");
  // `prev` skips error line (20), blank line (19), comment line (18) -> resolves to line 17 (8)
  assert.equal(doc.lines[20].formatted, "12");
  assert.equal(doc.lines[21].formatted, "24");
  assert.equal(doc.lines[22].formatted, "18");
  assert.equal(doc.lines[23].formatted, "1201");
});

test("Incremental renderSheet reuses unchanged DOM nodes on single-line edit, append, and trim", async () => {
  const html = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/index.html"), "utf8");
  const appCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/app.js"), "utf8");
  const idMatches = [...html.matchAll(/id="([^"]+)"/g)].map((m) => m[1]);
  const elements = new Map();

  function makeEl(id = "", tag = "div") {
    const classes = new Set();
    const attrs = new Map();
    const listeners = new Map();
    const el = {
      id,
      tagName: tag.toUpperCase(),
      hidden: false,
      value: "",
      textContent: "",
      title: "",
      clientWidth: 280,
      clientHeight: 400,
      offsetHeight: 400,
      scrollWidth: 40,
      scrollTop: 0,
      selectionStart: 0,
      selectionEnd: 0,
      children: [],
      style: {},
      dataset: {},
      classList: {
        add: (...cs) => cs.forEach((c) => classes.add(c)),
        remove: (...cs) => cs.forEach((c) => classes.delete(c)),
        toggle: (c, f) => {
          if (f === undefined) {
            if (classes.has(c)) classes.delete(c);
            else classes.add(c);
          } else if (f) {
            classes.add(c);
          } else {
            classes.delete(c);
          }
        },
        contains: (c) => classes.has(c),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: (k) => attrs.get(k) ?? null,
      addEventListener: (ev, fn) => {
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).push(fn);
      },
      dispatchEvent: (ev) => {
        for (const fn of listeners.get(ev.type) || []) fn(ev);
      },
      focus: () => {},
      setSelectionRange: (s, e) => {
        el.selectionStart = s;
        el.selectionEnd = e;
      },
      replaceChildren: (frag) => {
        el.children = frag && frag.children ? [...frag.children] : [];
      },
      appendChild: (c) => {
        el.children.push(c);
        return c;
      },
      removeChild: (c) => {
        const idx = el.children.indexOf(c);
        if (idx !== -1) el.children.splice(idx, 1);
        return c;
      },
      getBoundingClientRect: () => ({ height: 26 }),
      querySelector: () => null,
      querySelectorAll: () => [],
      contains: () => false,
      closest: () => null,
      get firstElementChild() {
        return el.children[0] || null;
      },
    };
    return el;
  }

  for (const id of idMatches) {
    elements.set(id, makeEl(id));
  }

  const sandbox = {
    console,
    setTimeout,
    clearTimeout,
    Date,
    Map,
    Set,
    Array,
    Object,
    Promise,
    Error,
    Event: class {
      constructor(type) {
        this.type = type;
      }
    },
    document: {
      readyState: "complete",
      documentElement: { dataset: {}, style: { setProperty() {} } },
      visibilityState: "visible",
      getElementById: (id) => elements.get(id),
      createDocumentFragment: () => ({
        children: [],
        appendChild(c) {
          this.children.push(c);
        },
      }),
      createElement: (tag) => makeEl("", tag),
      querySelectorAll: () => [],
      addEventListener: () => {},
      execCommand: () => false,
    },
    window: null,
    navigator: {},
  };

  sandbox.window = {
    GotooCalcEngine: engine,
    innerWidth: 320,
    requestAnimationFrame: (fn) => {
      fn();
      return 1;
    },
    addEventListener: () => {},
    localStorage: { getItem: () => null, setItem: () => {} },
    gotoo: {
      theme: { getCurrent: async () => ({ isDark: false }), onChange: () => {} },
      storage: { get: async () => null, set: async () => {} },
      workspace: {
        getActiveDirectory: async () => null,
        onSelectionChange: () => {},
        onOpenFile: () => {},
        getOpenedFile: async () => null,
      },
      clipboard: { writeText: async () => {} },
      ui: { showStatus: async () => {} },
    },
  };

  vm.runInNewContext(appCode, sandbox);
  await new Promise((r) => setTimeout(r, 20));

  const editor = elements.get("editor");
  const gutterCol = elements.get("gutter-col");
  const highlightLayer = elements.get("highlight-layer");
  const answerCol = elements.get("answer-col");

  // Initial 4-line sheet
  editor.value = "100 餐饮\n200 交通\n300 房租\n400 储蓄";
  editor.selectionStart = 0;
  editor.dispatchEvent({ type: "input" });

  assert.equal(gutterCol.children.length, 4);
  assert.equal(highlightLayer.children.length, 4);
  assert.equal(answerCol.children.length, 4);

  const initialGutter = [...gutterCol.children];
  const initialMirror = [...highlightLayer.children];
  const initialMirrorSpans = initialMirror.map((row) => [...row.children]);
  const initialAnswer = [...answerCol.children];
  const initialAnswerSpans = initialAnswer.map((row) => row.firstElementChild);

  // Edit only line 2 (index 1: `200 交通` -> `250 交通`)
  editor.value = "100 餐饮\n250 交通\n300 房租\n400 储蓄";
  editor.selectionStart = 8;
  editor.dispatchEvent({ type: "input" });

  // All row containers reused; unchanged rows keep exact child span references
  for (let i = 0; i < 4; i += 1) {
    assert.strictEqual(gutterCol.children[i], initialGutter[i], `Gutter row ${i} must be reused`);
    assert.strictEqual(highlightLayer.children[i], initialMirror[i], `Mirror row ${i} must be reused`);
    assert.strictEqual(answerCol.children[i], initialAnswer[i], `Answer row ${i} must be reused`);
  }
  for (const unchangedIdx of [0, 2, 3]) {
    assert.deepEqual(
      highlightLayer.children[unchangedIdx].children,
      initialMirrorSpans[unchangedIdx],
      `Unchanged mirror row ${unchangedIdx} must keep exact token span nodes`
    );
    assert.strictEqual(
      answerCol.children[unchangedIdx].firstElementChild,
      initialAnswerSpans[unchangedIdx],
      `Unchanged answer row ${unchangedIdx} must keep exact value span node`
    );
  }
  assert.equal(answerCol.children[1].firstElementChild.textContent, "250");
  assert.equal(elements.get("total-value").textContent, "1050");

  // Append a 5th line -> first 4 rows remain untouched DOM nodes
  editor.value = "100 餐饮\n250 交通\n300 房租\n400 储蓄\n50 咖啡";
  editor.dispatchEvent({ type: "input" });
  assert.equal(gutterCol.children.length, 5);
  assert.equal(highlightLayer.children.length, 5);
  assert.equal(answerCol.children.length, 5);
  for (let i = 0; i < 4; i += 1) {
    assert.strictEqual(gutterCol.children[i], initialGutter[i]);
    assert.strictEqual(highlightLayer.children[i], initialMirror[i]);
    assert.strictEqual(answerCol.children[i], initialAnswer[i]);
  }
  assert.equal(answerCol.children[4].firstElementChild.textContent, "50");

  // Shrink back to 3 lines -> first 3 rows remain untouched DOM nodes
  editor.value = "100 餐饮\n250 交通\n300 房租";
  editor.dispatchEvent({ type: "input" });
  assert.equal(gutterCol.children.length, 3);
  assert.equal(highlightLayer.children.length, 3);
  assert.equal(answerCol.children.length, 3);
  for (let i = 0; i < 3; i += 1) {
    assert.strictEqual(gutterCol.children[i], initialGutter[i]);
    assert.strictEqual(highlightLayer.children[i], initialMirror[i]);
    assert.strictEqual(answerCol.children[i], initialAnswer[i]);
  }
});

test("Batched syncRowHeights avoids interleaved read-write reflows and ResizeObserver skips unchanged sizes", async () => {
  const html = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/index.html"), "utf8");
  const appCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/app.js"), "utf8");
  const idMatches = [...html.matchAll(/id="([^"]+)"/g)].map((m) => m[1]);
  const elements = new Map();
  let ops = [];
  let recording = false;

  function makeEl(id = "", tag = "div") {
    const classes = new Set();
    const attrs = new Map();
    const listeners = new Map();
    let styleHeight = "";
    const el = {
      id,
      tagName: tag.toUpperCase(),
      hidden: false,
      value: "",
      textContent: "",
      title: "",
      _clientWidth: 96,
      _clientHeight: 400,
      _offsetHeight: 400,
      scrollTop: 0,
      selectionStart: 0,
      selectionEnd: 0,
      children: [],
      dataset: {},
      style: {
        get height() {
          return styleHeight;
        },
        set height(v) {
          if (recording) ops.push("write:height");
          styleHeight = v;
        },
      },
      get clientWidth() {
        if (recording && id === "answer-col") ops.push("read:layout");
        return el._clientWidth;
      },
      set clientWidth(v) {
        el._clientWidth = v;
      },
      get clientHeight() {
        if (recording && id === "canvas-scroll") ops.push("read:layout");
        return el._clientHeight;
      },
      set clientHeight(v) {
        el._clientHeight = v;
      },
      get offsetHeight() {
        if (recording && id === "highlight-layer") ops.push("read:layout");
        return el._offsetHeight;
      },
      set offsetHeight(v) {
        el._offsetHeight = v;
      },
      get scrollWidth() {
        if (recording) ops.push("read:scrollWidth");
        const len = String(el.textContent || "").length;
        // Normal: 10px/char, compact: 8px/char, tiny: 6px/char
        const charWidth = classes.has("is-tiny-text") ? 6 : classes.has("is-compact-text") ? 8 : 10;
        return len * charWidth;
      },
      classList: {
        add: (...cs) => {
          if (recording && (cs.includes("is-compact-text") || cs.includes("is-tiny-text"))) {
            ops.push("write:class");
          }
          cs.forEach((c) => classes.add(c));
        },
        remove: (...cs) => {
          if (recording && (cs.includes("is-compact-text") || cs.includes("is-tiny-text"))) {
            ops.push("write:class");
          }
          cs.forEach((c) => classes.delete(c));
        },
        toggle: (c, f) => {
          if (f === undefined) {
            if (classes.has(c)) classes.delete(c);
            else classes.add(c);
          } else if (f) {
            classes.add(c);
          } else {
            classes.delete(c);
          }
        },
        contains: (c) => classes.has(c),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: (k) => attrs.get(k) ?? null,
      addEventListener: (ev, fn) => {
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).push(fn);
      },
      dispatchEvent: (ev) => {
        for (const fn of listeners.get(ev.type) || []) fn(ev);
      },
      focus: () => {},
      replaceChildren: (frag) => {
        el.children = frag && frag.children ? [...frag.children] : [];
      },
      appendChild: (c) => {
        el.children.push(c);
        return c;
      },
      removeChild: (c) => {
        const idx = el.children.indexOf(c);
        if (idx !== -1) el.children.splice(idx, 1);
        return c;
      },
      getBoundingClientRect: () => {
        if (recording) ops.push("read:layout");
        return { height: 26 };
      },
      querySelector: () => null,
      querySelectorAll: () => [],
      contains: () => false,
      closest: () => null,
      get firstElementChild() {
        return el.children[0] || null;
      },
    };
    return el;
  }

  for (const id of idMatches) {
    elements.set(id, makeEl(id));
  }
  elements.get("app").clientWidth = 280;
  elements.get("editor-col").clientWidth = 160;
  elements.get("canvas-scroll").clientWidth = 280;
  elements.get("answer-col").clientWidth = 96; // availAnswerWidth = 80

  let roCallback = null;
  let rafCount = 0;
  const rafQueue = [];
  function flushRaf() {
    while (rafQueue.length > 0) {
      const fn = rafQueue.shift();
      fn();
    }
  }

  const sandbox = {
    console,
    setTimeout,
    clearTimeout,
    Date,
    Map,
    Set,
    Array,
    Object,
    Promise,
    Error,
    ResizeObserver: class {
      constructor(cb) {
        roCallback = cb;
      }
      observe() {}
    },
    Event: class {
      constructor(type) {
        this.type = type;
      }
    },
    document: {
      readyState: "complete",
      documentElement: { dataset: {}, style: { setProperty() {} } },
      visibilityState: "visible",
      getElementById: (id) => elements.get(id),
      createDocumentFragment: () => ({
        children: [],
        appendChild(c) {
          this.children.push(c);
        },
      }),
      createElement: (tag) => makeEl("", tag),
      querySelectorAll: () => [],
      addEventListener: () => {},
      execCommand: () => false,
    },
    window: null,
    navigator: {},
  };

  sandbox.window = {
    GotooCalcEngine: engine,
    innerWidth: 280,
    requestAnimationFrame: (fn) => {
      rafCount += 1;
      rafQueue.push(fn);
      return rafCount;
    },
    addEventListener: () => {},
    localStorage: { getItem: () => null, setItem: () => {} },
    gotoo: {
      theme: { getCurrent: async () => ({ isDark: false }), onChange: () => {} },
      storage: { get: async () => null, set: async () => {} },
      workspace: {
        getActiveDirectory: async () => null,
        onSelectionChange: () => {},
        onOpenFile: () => {},
        getOpenedFile: async () => null,
      },
      clipboard: { writeText: async () => {} },
      ui: { showStatus: async () => {} },
    },
  };

  vm.runInNewContext(appCode, sandbox);
  await new Promise((r) => setTimeout(r, 20));

  const editor = elements.get("editor");
  const answerCol = elements.get("answer-col");

  // 15 rows: 5 normal (<=8 chars), 5 compact (9-10 chars), 5 tiny (>=12 chars)
  const lines = [];
  for (let i = 0; i < 5; i += 1) {
    lines.push("100");
    lines.push("123456789"); // 9 chars -> 90px > 81px, compact 72px <= 81px
    lines.push("123456789012"); // 12 chars -> 120px > 81px, compact 96px > 81px -> tiny
  }
  editor.value = lines.join("\n");
  ops = [];
  recording = true;
  editor.dispatchEvent({ type: "input" });
  recording = false;

  // Verify class assignment accuracy
  for (let i = 0; i < 5; i += 1) {
    const normalSpan = answerCol.children[i * 3].firstElementChild;
    const compactSpan = answerCol.children[i * 3 + 1].firstElementChild;
    const tinySpan = answerCol.children[i * 3 + 2].firstElementChild;
    assert.equal(normalSpan.classList.contains("is-compact-text"), false);
    assert.equal(normalSpan.classList.contains("is-tiny-text"), false);
    assert.equal(compactSpan.classList.contains("is-compact-text"), true);
    assert.equal(compactSpan.classList.contains("is-tiny-text"), false);
    assert.equal(tinySpan.classList.contains("is-compact-text"), true);
    assert.equal(tinySpan.classList.contains("is-tiny-text"), true);
  }

  // Collapse consecutive identical ops into phase transitions
  const phases = [];
  for (const op of ops) {
    if (phases[phases.length - 1] !== op) phases.push(op);
  }
  // All initial layout reads happen before any height/class writes
  const lastLayoutRead = phases.lastIndexOf("read:layout");
  const firstHeightWrite = phases.indexOf("write:height");
  assert.ok(lastLayoutRead < firstHeightWrite, `Expected all layout reads before writes, got phases: ${phases.join(" -> ")}`);

  // At most 2 scrollWidth read passes across all 15 rows (zero per-row interleaving)
  const scrollReadPasses = phases.filter((p) => p === "read:scrollWidth").length;
  assert.equal(scrollReadPasses, 2, `Expected exactly 2 batched scrollWidth passes, got ${scrollReadPasses} (${phases.join(" -> ")})`);

  // ResizeObserver deduplication: repeated callbacks with unchanged dimensions do no work
  assert.ok(typeof roCallback === "function");
  const rafBefore = rafCount;
  roCallback(); // initial observation -> records dimensions and schedules 1 sync
  assert.equal(rafCount, rafBefore + 1);
  flushRaf();
  roCallback();
  roCallback();
  roCallback();
  assert.equal(rafCount, rafBefore + 1, "Unchanged dimensions must not schedule redundant syncs");

  // Changing panel width schedules sync and updates width tier
  elements.get("app").clientWidth = 360;
  roCallback();
  assert.equal(rafCount, rafBefore + 2);
  flushRaf();
  assert.equal(elements.get("app").classList.contains("tier-wide"), true);
});

test("Calculator WebView accessibility: answer buttons, popover focus, dynamic ARIA, live region, and toast focus pause", async () => {
  const html = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/index.html"), "utf8");
  const css = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/style.css"), "utf8");
  const i18nCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/i18n.js"), "utf8");
  const appCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/app.js"), "utf8");

  // Static HTML/CSS contracts for live region and answer row button styling
  assert.ok(
    /id="calc-sr-status"[^>]*role="status"[^>]*aria-live="polite"[^>]*aria-atomic="true"/.test(html),
    "index.html must define polite atomic status live region #calc-sr-status"
  );
  assert.ok(css.includes(".sr-only"), "style.css must define .sr-only");
  assert.ok(css.includes("button.answer-line"), "style.css must style button.answer-line");

  const idMatches = [...html.matchAll(/id="([^"]+)"/g)].map((m) => m[1]);
  const elements = new Map();
  let activeElement = null;
  const focusLog = [];
  const copiedTexts = [];
  const windowListeners = new Map();
  const docListeners = new Map();
  let openFileCb = null;

  // Deterministic timer tracking alongside real timers for short async waits
  const activeTimers = new Map();
  let nextTimerId = 1;
  function trackedSetTimeout(fn, ms) {
    const id = nextTimerId++;
    const entry = { id, fn, ms, cleared: false };
    activeTimers.set(id, entry);
    return id;
  }
  function trackedClearTimeout(id) {
    const entry = activeTimers.get(id);
    if (entry) {
      entry.cleared = true;
      activeTimers.delete(id);
    }
  }
  function flushTimers(maxMs = Infinity) {
    const due = [...activeTimers.values()].filter((t) => !t.cleared && t.ms <= maxMs);
    for (const t of due) {
      if (!activeTimers.has(t.id)) continue;
      activeTimers.delete(t.id);
      t.fn();
    }
  }

  function makeEl(id = "", tag = "div") {
    const classes = new Set();
    const attrs = new Map();
    const listeners = new Map();
    const el = {
      id,
      tagName: tag.toUpperCase(),
      type: "",
      hidden: false,
      value: "",
      textContent: "",
      title: "",
      clientWidth: 280,
      clientHeight: 400,
      offsetHeight: 400,
      scrollWidth: 40,
      scrollTop: 0,
      selectionStart: 0,
      selectionEnd: 0,
      parentNode: null,
      children: [],
      style: {},
      dataset: {},
      get className() {
        return [...classes].join(" ");
      },
      set className(val) {
        classes.clear();
        for (const c of String(val || "").split(/\s+/)) {
          if (c) classes.add(c);
        }
      },
      classList: {
        add: (...cs) => cs.forEach((c) => classes.add(c)),
        remove: (...cs) => cs.forEach((c) => classes.delete(c)),
        toggle: (c, f) => {
          if (f === undefined) {
            if (classes.has(c)) classes.delete(c);
            else classes.add(c);
          } else if (f) {
            classes.add(c);
          } else {
            classes.delete(c);
          }
        },
        contains: (c) => classes.has(c),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: (k) => attrs.get(k) ?? null,
      addEventListener: (ev, fn) => {
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).push(fn);
      },
      dispatchEvent: (ev) => {
        const eventObj = {
          preventDefault() {
            this.defaultPrevented = true;
          },
          stopPropagation() {
            this.propagationStopped = true;
          },
          defaultPrevented: false,
          target: el,
          ...ev,
        };
        let cur = el;
        while (cur) {
          for (const fn of cur._listeners.get(eventObj.type) || []) {
            fn(eventObj);
          }
          if (eventObj.propagationStopped) break;
          cur = cur.parentNode;
        }
        return eventObj;
      },
      _listeners: listeners,
      focus: () => {
        activeElement = el;
        focusLog.push(el.id || el.dataset.action || el.dataset.statMode || el.tagName);
      },
      click: () => {
        el.dispatchEvent({ type: "click", target: el });
      },
      setSelectionRange: (s, e) => {
        el.selectionStart = s;
        el.selectionEnd = e;
      },
      setRangeText: (r, s, e) => {
        el.value = el.value.slice(0, s) + r + el.value.slice(e);
        el.selectionStart = s + r.length;
        el.selectionEnd = s + r.length;
      },
      replaceChildren: (frag) => {
        el.children = frag ? frag.children || [] : [];
        for (const c of el.children) c.parentNode = el;
      },
      appendChild: (c) => {
        c.parentNode = el;
        el.children.push(c);
        return c;
      },
      getBoundingClientRect: () => ({ height: 26 }),
      contains: (node) => {
        if (!node) return false;
        let cur = node;
        while (cur) {
          if (cur === el) return true;
          cur = cur.parentNode;
        }
        return false;
      },
      closest: (sel) => {
        let cur = el;
        while (cur) {
          if (matchesSelector(cur, sel)) return cur;
          cur = cur.parentNode;
        }
        return null;
      },
      querySelector: (sel) => queryAllInSubtree(el, sel)[0] || null,
      querySelectorAll: (sel) => queryAllInSubtree(el, sel),
      get firstElementChild() {
        return el.children[0] || null;
      },
    };
    return el;
  }

  function matchesSelector(el, sel) {
    if (sel === ".answer-line") return el.classList.contains("answer-line");
    if (sel === ".menu-item:not([hidden])") return el.classList.contains("menu-item") && !el.hidden;
    if (sel === ".popover-menu .menu-item.is-focused") return el.classList.contains("menu-item") && el.classList.contains("is-focused");
    if (sel === "[data-stat-mode]") return Boolean(el.dataset.statMode);
    if (sel === "[data-action]") return Boolean(el.dataset.action);
    if (sel === ".menu-check") return el.classList.contains("menu-check");
    const attrEq = sel.match(/^\[data-action="([^"]+)"\]$/);
    if (attrEq) return el.dataset.action === attrEq[1];
    return false;
  }

  function queryAllInSubtree(root, sel, out = []) {
    for (const c of root.children) {
      if (matchesSelector(c, sel)) out.push(c);
      queryAllInSubtree(c, sel, out);
    }
    return out;
  }

  for (const id of idMatches) {
    elements.set(id, makeEl(id));
  }
  for (const hid of [
    "file-pill",
    "file-dirty-dot",
    "file-readonly-tag",
    "status-banner",
    "toast-bar",
    "toast-action",
    "total-copied-badge",
    "total-mode-menu",
    "more-menu",
    "menu-item-reveal-file",
    "menu-item-revert-saved",
    "menu-item-restore-draft",
  ]) {
    if (elements.has(hid)) elements.get(hid).hidden = true;
  }

  // Wire #toast-bar children for contains() checks
  const toastBar = elements.get("toast-bar");
  toastBar.appendChild(elements.get("toast-message"));
  toastBar.appendChild(elements.get("toast-action"));
  toastBar.appendChild(elements.get("toast-close"));

  // Wire #total-mode-menu radio items
  const totalModeMenu = elements.get("total-mode-menu");
  const statRadioItems = {};
  for (const mode of ["sum", "avg", "count"]) {
    const item = makeEl(`stat-${mode}`, "button");
    item.classList.add("menu-item");
    item.dataset.statMode = mode;
    item.setAttribute("role", "menuitemradio");
    item.setAttribute("aria-checked", mode === "sum" ? "true" : "false");
    const chk = makeEl("", "span");
    chk.classList.add("menu-check");
    item.appendChild(chk);
    totalModeMenu.appendChild(item);
    statRadioItems[mode] = item;
  }

  // Wire #more-menu items (including hidden & visible items)
  const moreMenu = elements.get("more-menu");
  const moreMenuSpecs = [
    { id: "menu-item-follow-dir", action: "follow-active-dir", hidden: false },
    { id: "menu-item-reveal-file", action: "reveal-bound-file", hidden: true },
    { id: "menu-item-save-as", action: "choose-folder", hidden: false },
    { id: "menu-item-insert-subtotal", action: "insert-subtotal", hidden: false },
    { id: "menu-item-insert-divider", action: "insert-divider", hidden: false },
    { id: "menu-item-toggle-grouping", action: "toggle-grouping", hidden: false },
    { id: "menu-item-clear-all", action: "clear-all", hidden: false },
  ];
  const moreItems = {};
  for (const spec of moreMenuSpecs) {
    const item = elements.get(spec.id) || makeEl(spec.id, "button");
    item.classList.add("menu-item");
    item.dataset.action = spec.action;
    item.hidden = spec.hidden;
    moreMenu.appendChild(item);
    moreItems[spec.action] = item;
  }

  const sandbox = {
    console,
    setTimeout: trackedSetTimeout,
    clearTimeout: trackedClearTimeout,
    Date,
    Map,
    Set,
    Array,
    Object,
    Promise,
    Error,
    Event: class {
      constructor(type) {
        this.type = type;
      }
    },
    document: {
      title: "",
      readyState: "complete",
      documentElement: { lang: "en", dataset: { gotooLocale: "en" }, style: { setProperty() {} } },
      visibilityState: "visible",
      get activeElement() {
        return activeElement;
      },
      getElementById: (id) => elements.get(id),
      createDocumentFragment: () => ({
        children: [],
        appendChild(c) {
          this.children.push(c);
        },
      }),
      createElement: (tag) => makeEl("", tag),
      querySelectorAll: (sel) => {
        if (sel === ".popover-menu .menu-item.is-focused") {
          return [...queryAllInSubtree(moreMenu, sel), ...queryAllInSubtree(totalModeMenu, sel)];
        }
        return [];
      },
      addEventListener: (ev, fn) => {
        if (!docListeners.has(ev)) docListeners.set(ev, []);
        docListeners.get(ev).push(fn);
      },
      execCommand: () => false,
    },
    window: null,
    navigator: { language: "en-US" },
  };

  sandbox.window = {
    GotooCalcEngine: engine,
    innerWidth: 280,
    requestAnimationFrame: (fn) => {
      fn();
      return 1;
    },
    addEventListener: (ev, fn) => {
      if (!windowListeners.has(ev)) windowListeners.set(ev, []);
      windowListeners.get(ev).push(fn);
    },
    dispatchEvent: (ev) => {
      const eventObj = {
        preventDefault() {
          this.defaultPrevented = true;
        },
        stopPropagation() {
          this.propagationStopped = true;
        },
        defaultPrevented: false,
        ...ev,
      };
      for (const fn of windowListeners.get(eventObj.type) || []) fn(eventObj);
      return eventObj;
    },
    localStorage: { getItem: () => null, setItem: () => {} },
    gotoo: {
      locale: "en",
      theme: { getCurrent: async () => ({ isDark: false }), onChange: () => {} },
      storage: { get: async () => null, set: async () => {}, remove: async () => {} },
      workspace: {
        getActiveDirectory: async () => ({ path: "/tmp/work", name: "work" }),
        onSelectionChange: () => {},
        onOpenFile: (cb) => {
          openFileCb = cb;
        },
        getOpenedFile: async () => null,
      },
      clipboard: {
        writeText: async (txt) => {
          copiedTexts.push(txt);
        },
      },
      ui: { showStatus: async () => {} },
    },
  };
  sandbox.globalThis = sandbox;

  vm.runInNewContext(i18nCode, sandbox);
  sandbox.window.GotooCalcI18n = sandbox.GotooCalcI18n;
  vm.runInNewContext(appCode, sandbox);
  await new Promise((r) => setTimeout(r, 20));

  const editor = elements.get("editor");
  const answerCol = elements.get("answer-col");
  const folderPill = elements.get("folder-pill");
  const filePill = elements.get("file-pill");
  const btnMore = elements.get("btn-more");
  const totalModeBtn = elements.get("total-mode-btn");
  const totalValueBtn = elements.get("total-value-btn");
  const srStatus = elements.get("calc-sr-status");

  // 1. Dynamic #folder-pill aria-label starts with visible folder name
  assert.equal(elements.get("folder-name").textContent, "work");
  assert.ok(
    folderPill.getAttribute("aria-label").startsWith("work"),
    `Expected #folder-pill aria-label to start with visible folder name, got: ${folderPill.getAttribute("aria-label")}`
  );

  // 2. Clickable answer rows render as <button type="button"> with dynamic aria-label & keyboard activation
  editor.value = "# Budget\n1200 + 300\n500\n10 / 0";
  editor.dispatchEvent({ type: "input" });
  assert.equal(answerCol.children.length, 4);
  assert.equal(answerCol.children[0].tagName, "DIV", "Heading row must stay non-focusable div");
  assert.equal(answerCol.children[1].tagName, "BUTTON", "Evaluated answer row must be native button");
  assert.equal(answerCol.children[1].type, "button");
  assert.equal(answerCol.children[1].firstElementChild.classList.contains("answer-value"), true);
  assert.ok(answerCol.children[1].getAttribute("aria-label").startsWith("1500"));
  assert.equal(answerCol.children[3].tagName, "DIV", "Error row must stay non-clickable div");

  // Enable thousands grouping via #more-menu keyboard flow, then test Shift+Space plain copy vs Enter formatted copy
  btnMore.click();
  assert.equal(moreMenu.hidden, false);
  assert.equal(activeElement, moreItems["follow-active-dir"], "Opening #more-menu must focus first visible item");

  // End -> focuses last visible item (clear-all), Home -> focuses first visible item
  sandbox.window.dispatchEvent({ type: "keydown", key: "End" });
  assert.equal(activeElement, moreItems["clear-all"]);
  sandbox.window.dispatchEvent({ type: "keydown", key: "Home" });
  assert.equal(activeElement, moreItems["follow-active-dir"]);

  // Escape closes #more-menu and restores focus to #btn-more (not editor)
  sandbox.window.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(moreMenu.hidden, true);
  assert.equal(activeElement, btnMore, "Escape on #more-menu must restore focus to #btn-more");

  // Tab closes #more-menu without preventing default
  btnMore.click();
  const tabEv = sandbox.window.dispatchEvent({ type: "keydown", key: "Tab" });
  assert.equal(moreMenu.hidden, true);
  assert.equal(tabEv.defaultPrevented, false, "Tab dismissal should not trap focus");
  assert.equal(activeElement, btnMore);

  // Non-editor menu action (toggle-grouping) via Space restores focus to #btn-more
  btnMore.click();
  sandbox.window.dispatchEvent({ type: "keydown", key: "End" });
  sandbox.window.dispatchEvent({ type: "keydown", key: "ArrowUp" });
  assert.equal(activeElement, moreItems["toggle-grouping"]);
  sandbox.window.dispatchEvent({ type: "keydown", key: " " });
  assert.equal(moreMenu.hidden, true);
  assert.equal(activeElement, btnMore, "Non-editor #more-menu action must restore focus to #btn-more");

  // Keyboard activation on button.answer-line: Enter (formatted), Shift+Space (plain), Alt+Enter ($N ref)
  const flushAsync = () => new Promise((r) => setImmediate(r));
  const row1Btn = answerCol.children[1];
  row1Btn.focus();
  const enterEv = row1Btn.dispatchEvent({ type: "keydown", key: "Enter" });
  assert.equal(enterEv.defaultPrevented, true);
  await flushAsync();
  assert.equal(copiedTexts.at(-1), "1,500");
  assert.ok(srStatus.textContent.includes("1,500"), "Row copy must announce result in #calc-sr-status");
  assert.equal(activeElement, row1Btn, "Copy announcement must not steal focus");

  // Repeated copy of identical value clears and re-sets #calc-sr-status after timer
  row1Btn.dispatchEvent({ type: "keydown", key: "Enter" });
  await flushAsync();
  assert.equal(srStatus.textContent, "", "Repeated identical copy must clear live region first");
  flushTimers(30);
  assert.ok(srStatus.textContent.includes("1,500"), "Repeated identical copy must re-set live region text");

  // Shift+Space copies plain number without commas
  row1Btn.dispatchEvent({ type: "keydown", key: " ", shiftKey: true });
  await flushAsync();
  assert.equal(copiedTexts.at(-1), "1500");

  // Option/Alt+Enter inserts line 2 reference and moves focus to editor
  editor.selectionStart = editor.value.length;
  editor.selectionEnd = editor.value.length;
  row1Btn.dispatchEvent({ type: "keydown", key: "Enter", altKey: true });
  assert.ok(editor.value.endsWith("line 2"));
  assert.equal(activeElement, editor);

  // Editor-modifying action in #more-menu (insert-subtotal) focuses editor instead of #btn-more
  btnMore.click();
  moreItems["insert-subtotal"].click();
  assert.equal(moreMenu.hidden, true);
  assert.equal(activeElement, editor, "insert-subtotal must focus editor");

  // 3. Summary capsule popover focus (checked radio) and narrow .tier-icon-only dynamic aria-labels
  totalModeBtn.click();
  assert.equal(totalModeMenu.hidden, false);
  assert.equal(activeElement, statRadioItems.sum, "Opening #total-mode-menu must focus checked radio item");
  sandbox.window.dispatchEvent({ type: "keydown", key: "ArrowDown" });
  assert.equal(activeElement, statRadioItems.avg);
  sandbox.window.dispatchEvent({ type: "keydown", key: " " });
  assert.equal(totalModeMenu.hidden, true);
  assert.equal(activeElement, totalModeBtn, "Selecting summary mode must restore focus to #total-mode-btn");

  // Reopening #total-mode-menu focuses newly checked radio (avg)
  totalModeBtn.click();
  assert.equal(activeElement, statRadioItems.avg);
  sandbox.window.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(activeElement, totalModeBtn);

  // Narrow < 246pt (.tier-icon-only) preserves active mode name in dynamic aria-labels
  elements.get("app").clientWidth = 220;
  sandbox.window.innerWidth = 220;
  sandbox.window.dispatchEvent({ type: "resize" });
  assert.equal(elements.get("app").classList.contains("tier-icon-only"), true);
  assert.ok(totalModeBtn.getAttribute("aria-label").startsWith("Average"));
  assert.ok(totalValueBtn.getAttribute("aria-label").includes("Average"));

  // Total copy announces in #calc-sr-status
  totalValueBtn.focus();
  totalValueBtn.click();
  await flushAsync();
  assert.ok(srStatus.textContent.includes(elements.get("total-value").textContent));
  assert.equal(activeElement, totalValueBtn);

  // 4. #file-pill dynamic aria-label includes file name, read-only state, and dirty state
  const roMd = exportMarkdown("100 + 50", null, { fileName: "locked.calc.md", locale: "en" });
  openFileCb({
    path: "/tmp/work/locked.calc.md",
    fileName: "locked.calc.md",
    directory: "/tmp/work",
    content: roMd,
    readOnly: true,
  });
  const roLabel = filePill.getAttribute("aria-label");
  assert.ok(roLabel.includes("locked.calc.md") && roLabel.includes("Read-only"), `Got: ${roLabel}`);
  editor.value = "100 + 50\n25";
  editor.dispatchEvent({ type: "input" });
  const roDirtyLabel = filePill.getAttribute("aria-label");
  assert.ok(
    roDirtyLabel.includes("locked.calc.md") &&
      roDirtyLabel.includes("Read-only") &&
      roDirtyLabel.toLowerCase().includes("unsaved"),
    `Got: ${roDirtyLabel}`
  );

  // 5. #toast-bar pauses auto-dismiss on focusin and resumes only when focus leaves and pointer not hovering
  btnMore.click();
  moreItems["clear-all"].click(); // shows Undo toast (6000ms) and focuses editor
  assert.equal(activeElement, editor, "clear-all must focus editor");
  assert.equal(toastBar.hidden, false);

  // Focus enters toast -> timer pauses
  toastBar.dispatchEvent({ type: "focusin", target: elements.get("toast-action") });
  flushTimers(10000);
  assert.equal(toastBar.hidden, false, "Toast must remain visible while focused");

  // Focus moves between two buttons inside toast -> stays paused
  toastBar.dispatchEvent({
    type: "focusout",
    target: elements.get("toast-action"),
    relatedTarget: elements.get("toast-close"),
  });
  flushTimers(10000);
  assert.equal(toastBar.hidden, false, "Toast must stay paused when relatedTarget is inside #toast-bar");

  // Focus leaves toast while pointer hovers -> stays paused
  toastBar.dispatchEvent({ type: "mouseenter" });
  toastBar.dispatchEvent({ type: "focusout", target: elements.get("toast-close"), relatedTarget: editor });
  flushTimers(10000);
  assert.equal(toastBar.hidden, false, "Toast must stay paused while pointer still hovers");

  // Pointer leaves -> timer restarts and dismisses toast
  toastBar.dispatchEvent({ type: "mouseleave" });
  flushTimers(3000);
  assert.equal(toastBar.hidden, true, "Toast must auto-dismiss once focus and pointer both leave");
});

test("USD currency amounts evaluate as literal numbers identically to ¥ and € without lineRef collision", () => {
  const doc = evaluateDocument([
    "$100 + $50",
    "$1.50 coffee",
    "$36.78 Cloud subscription",
    "-$36.78 refund",
    "500 rent",
    "¥100 + ¥50",
    "€100 + €50",
    "20% of $500",
    "15% off $200",
    "line 1 + 10",
    "$5 coffee",
    "第1行 + 10",
    "prev * 2",
  ].join("\n"));
  assertTokenCoverage(doc);

  assert.equal(doc.lines[0].formatted, "150");
  assert.equal(doc.lines[0].error, null);
  assert.ok(doc.lines[0].tokens.every((t) => t.type !== "lineRef"));

  assert.equal(doc.lines[1].formatted, "1.5");
  assert.equal(doc.lines[1].error, null);

  assert.equal(doc.lines[2].formatted, "36.78");
  assert.equal(doc.lines[2].error, null);

  assert.equal(doc.lines[3].formatted, "-36.78");
  assert.equal(doc.lines[3].error, null);

  assert.equal(doc.lines[4].formatted, "500");
  assert.equal(doc.lines[5].formatted, "150");
  assert.equal(doc.lines[6].formatted, "150");
  assert.equal(doc.lines[7].formatted, "100");
  assert.equal(doc.lines[8].formatted, "170");
  assert.equal(doc.lines[9].formatted, "160");

  // Line 11 `$5 coffee` must evaluate to literal 5, NOT line 5's 500
  assert.equal(doc.lines[10].formatted, "5");
  assert.equal(doc.lines[10].error, null);
  assert.ok(doc.lines[10].tokens.every((t) => t.type !== "lineRef"));

  // Explicit line references still work
  assert.equal(doc.lines[11].formatted, "160");
  assert.equal(doc.lines[12].formatted, "320");

  // Smart file naming strips leading currency symbols from remarks
  const fixedDate = new Date(2026, 11, 16, 15, 30, 0);
  assert.equal(
    suggestFileName("$36.78 Cloud subscription", fixedDate, { locale: "en" }),
    "Cloud subscription.calc.md"
  );
  assert.equal(
    suggestFileName("$100 + $50", fixedDate, { locale: "en" }),
    "Calculation-2026-12-16-1530.calc.md"
  );
});

test("Compact read-only lock icon, Option+Click/Enter line N insertion, and 2.0x textScale clamping", async () => {
  const html = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/index.html"), "utf8");
  const css = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/style.css"), "utf8");
  const i18nCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/i18n.js"), "utf8");
  const appCode = fs.readFileSync(path.join(PLUGIN_ROOT, "ui/app.js"), "utf8");

  // Static HTML/CSS contracts for compact read-only lock icon
  assert.ok(html.includes('id="file-readonly-icon"'), "index.html must include #file-readonly-icon");
  assert.ok(css.includes(".file-readonly-icon"), "style.css must style .file-readonly-icon");
  assert.ok(
    css.includes(".app-shell.tier-icon-only .file-readonly-icon:not([hidden])"),
    "style.css must display .file-readonly-icon in .tier-icon-only"
  );

  const idMatches = [...html.matchAll(/id="([^"]+)"/g)].map((m) => m[1]);
  const elements = new Map();
  const cssProps = new Map();
  const windowListeners = new Map();
  let openFileCb = null;
  let themeChangeCb = null;
  let rafCount = 0;

  function makeEl(id = "", tag = "div") {
    const classes = new Set();
    const attrs = new Map();
    const listeners = new Map();
    const el = {
      id,
      tagName: tag.toUpperCase(),
      type: "",
      hidden: false,
      value: "",
      textContent: "",
      title: "",
      clientWidth: 280,
      clientHeight: 400,
      offsetHeight: 400,
      scrollWidth: 40,
      scrollTop: 0,
      selectionStart: 0,
      selectionEnd: 0,
      parentNode: null,
      children: [],
      style: {},
      dataset: {},
      classList: {
        add: (...cs) => cs.forEach((c) => classes.add(c)),
        remove: (...cs) => cs.forEach((c) => classes.delete(c)),
        toggle: (c, f) => {
          if (f === undefined) {
            if (classes.has(c)) classes.delete(c);
            else classes.add(c);
          } else if (f) {
            classes.add(c);
          } else {
            classes.delete(c);
          }
        },
        contains: (c) => classes.has(c),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: (k) => attrs.get(k) ?? null,
      removeAttribute: (k) => attrs.delete(k),
      addEventListener: (ev, fn) => {
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).push(fn);
      },
      dispatchEvent: (ev) => {
        const eventObj = {
          preventDefault() {
            this.defaultPrevented = true;
          },
          stopPropagation() {
            this.propagationStopped = true;
          },
          target: el,
          ...ev,
        };
        let cur = el;
        while (cur) {
          for (const fn of cur._listeners.get(eventObj.type) || []) fn(eventObj);
          if (eventObj.propagationStopped) break;
          cur = cur.parentNode;
        }
        return eventObj;
      },
      _listeners: listeners,
      focus: () => {},
      setSelectionRange: (s, e) => {
        el.selectionStart = s;
        el.selectionEnd = e;
      },
      setRangeText: (r, s, e) => {
        el.value = el.value.slice(0, s) + r + el.value.slice(e);
        el.selectionStart = s + r.length;
        el.selectionEnd = s + r.length;
      },
      replaceChildren: (frag) => {
        el.children = frag ? frag.children || [] : [];
        for (const c of el.children) c.parentNode = el;
      },
      appendChild: (c) => {
        c.parentNode = el;
        el.children.push(c);
        return c;
      },
      getBoundingClientRect: () => ({ height: 26 }),
      contains: () => false,
      closest: (sel) => {
        let cur = el;
        while (cur) {
          if (sel === ".answer-line" && cur.classList.contains("answer-line")) return cur;
          cur = cur.parentNode;
        }
        return null;
      },
      querySelector: () => null,
      querySelectorAll: () => [],
      get firstElementChild() {
        return el.children[0] || null;
      },
    };
    return el;
  }

  for (const id of idMatches) {
    elements.set(id, makeEl(id));
  }
  for (const hid of [
    "file-pill",
    "file-dirty-dot",
    "file-readonly-icon",
    "file-readonly-tag",
    "status-banner",
    "toast-bar",
    "toast-action",
    "total-copied-badge",
    "total-mode-menu",
    "more-menu",
  ]) {
    if (elements.has(hid)) elements.get(hid).hidden = true;
  }

  const sandbox = {
    console,
    setTimeout,
    clearTimeout,
    Date,
    Map,
    Set,
    Array,
    Object,
    Promise,
    Error,
    Event: class {
      constructor(type) {
        this.type = type;
      }
    },
    document: {
      title: "",
      readyState: "complete",
      documentElement: {
        lang: "en",
        dataset: { gotooLocale: "en" },
        style: {
          setProperty: (k, v) => cssProps.set(k, v),
        },
      },
      visibilityState: "visible",
      getElementById: (id) => elements.get(id),
      createDocumentFragment: () => ({
        children: [],
        appendChild(c) {
          this.children.push(c);
        },
      }),
      createElement: (tag) => makeEl("", tag),
      querySelectorAll: () => [],
      addEventListener: () => {},
      execCommand: () => false,
    },
    window: null,
    navigator: { language: "en-US" },
  };

  sandbox.window = {
    GotooCalcEngine: engine,
    innerWidth: 280,
    requestAnimationFrame: (fn) => {
      rafCount += 1;
      fn();
      return rafCount;
    },
    addEventListener: (ev, fn) => {
      if (!windowListeners.has(ev)) windowListeners.set(ev, []);
      windowListeners.get(ev).push(fn);
    },
    dispatchEvent: (ev) => {
      for (const fn of windowListeners.get(ev.type) || []) fn(ev);
    },
    localStorage: { getItem: () => null, setItem: () => {} },
    gotoo: {
      locale: "en",
      theme: {
        getCurrent: async () => ({ isDark: false, textScale: 1.5 }),
        onChange: (cb) => {
          themeChangeCb = cb;
        },
      },
      storage: { get: async () => null, set: async () => {}, remove: async () => {} },
      workspace: {
        getActiveDirectory: async () => ({ path: "/tmp/work", name: "work" }),
        onSelectionChange: () => {},
        onOpenFile: (cb) => {
          openFileCb = cb;
        },
        getOpenedFile: async () => null,
      },
      clipboard: { writeText: async () => {} },
      ui: { showStatus: async () => {} },
    },
  };
  sandbox.globalThis = sandbox;

  vm.runInNewContext(i18nCode, sandbox);
  sandbox.window.GotooCalcI18n = sandbox.GotooCalcI18n;
  vm.runInNewContext(appCode, sandbox);
  await new Promise((r) => setTimeout(r, 20));

  // 1. textScale 1.5 and 2.0 apply without clamping at 1.35; values > 2.0 clamp to 2.0
  assert.equal(cssProps.get("--calc-text-scale"), "1.5");
  const rafBeforeScale = rafCount;
  themeChangeCb({ isDark: false, textScale: 2.0 });
  assert.equal(cssProps.get("--calc-text-scale"), "2");
  assert.ok(rafCount > rafBeforeScale, "applyTheme must schedule row height sync");
  themeChangeCb({ isDark: false, textScale: 2.75 });
  assert.equal(cssProps.get("--calc-text-scale"), "2");
  themeChangeCb({ isDark: false, textScale: 0.5 });
  assert.equal(cssProps.get("--calc-text-scale"), "0.85");

  // 2. Option+Click and Option+Enter on line 3 insert `line 3`
  const editor = elements.get("editor");
  const answerCol = elements.get("answer-col");
  editor.value = "$100 + $50\n$1.50 coffee\n$36.78 Cloud subscription\n";
  editor.dispatchEvent({ type: "input" });
  editor.selectionStart = editor.value.length;
  editor.selectionEnd = editor.value.length;
  answerCol.children[2].dispatchEvent({ type: "click", altKey: true });
  assert.ok(editor.value.endsWith("line 3"), `Expected line 3 insertion on Option+Click, got: ${editor.value}`);

  editor.value += "\n";
  editor.dispatchEvent({ type: "input" });
  editor.selectionStart = editor.value.length;
  editor.selectionEnd = editor.value.length;
  answerCol.children[2].dispatchEvent({ type: "keydown", key: "Enter", altKey: true });
  assert.ok(editor.value.endsWith("line 3"), `Expected line 3 insertion on Option+Enter, got: ${editor.value}`);

  // 3. Read-only file at 208px, 220px, and 245px unhides #file-readonly-icon with localized tooltip & aria-label
  const appEl = elements.get("app");
  const roIcon = elements.get("file-readonly-icon");
  const roMd = exportMarkdown("$100 + $50", null, { fileName: "locked.calc.md", locale: "en" });
  openFileCb({
    path: "/tmp/work/locked.calc.md",
    fileName: "locked.calc.md",
    directory: "/tmp/work",
    content: roMd,
    readOnly: true,
  });

  for (const w of [208, 220, 245]) {
    appEl.clientWidth = w;
    sandbox.window.innerWidth = w;
    sandbox.window.dispatchEvent({ type: "resize" });
    assert.equal(appEl.classList.contains("tier-icon-only"), true, `Width ${w}px must activate .tier-icon-only`);
    assert.equal(roIcon.hidden, false, `Width ${w}px must unhide #file-readonly-icon for read-only files`);
    assert.ok(roIcon.title.toLowerCase().includes("read-only"), `Expected read-only tooltip, got: ${roIcon.title}`);
    assert.equal(roIcon.getAttribute("aria-label"), "Read-only");
  }

  // Opening a writable file hides #file-readonly-icon again
  openFileCb({
    path: "/tmp/work/editable.calc.md",
    fileName: "editable.calc.md",
    directory: "/tmp/work",
    content: roMd,
    readOnly: false,
  });
  assert.equal(roIcon.hidden, true);
});
