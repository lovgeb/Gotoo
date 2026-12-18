(function (root, factory) {
  "use strict";
  const i18n =
    (root && typeof root === "object" && root.GotooCalcI18n) ||
    (typeof require === "function" ? require("./i18n.js") : null);
  const api = factory(i18n);
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    module.exports.Decimal = api.Decimal;
    module.exports.CalcError = api.CalcError;
    module.exports.evaluateDocument = api.evaluateDocument;
    module.exports.formatDecimal = api.formatDecimal;
    module.exports.formatSummaryMean = api.formatSummaryMean;
    module.exports.suggestFileName = api.suggestFileName;
    module.exports.exportMarkdown = api.exportMarkdown;
    module.exports.extractRawFromMarkdown = api.extractRawFromMarkdown;
    module.exports.i18n = api.i18n;
  }
  if (root && typeof root === "object") {
    root.GotooCalcEngine = api;
  }
})(typeof globalThis !== "undefined" ? globalThis : this, function (i18n) {
  "use strict";

  let activeLocale = undefined;

  function tr(key, params, localeOverride) {
    const loc = localeOverride !== undefined ? localeOverride : activeLocale;
    if (i18n && typeof i18n.t === "function") {
      return i18n.t(key, params, loc);
    }
    return key;
  }

  const INTERNAL_DIV_SCALE = 14;
  const INTERNAL_MUL_MAX_SCALE = 24;
  const DISPLAY_MAX_DECIMALS = 8;
  const MAX_DIGITS = 120;
  const MAX_ABS_EXPONENT = 1000;
  const MAX_DIGITS_BOUND = 10n ** BigInt(MAX_DIGITS);

  const POW10_CACHE = [1n];
  function pow10(n) {
    if (n <= 0) return 1n;
    while (POW10_CACHE.length <= n) {
      POW10_CACHE.push(POW10_CACHE[POW10_CACHE.length - 1] * 10n);
    }
    return POW10_CACHE[n];
  }

  class CalcError extends Error {
    constructor(code, message, shortLabel) {
      super(message);
      this.name = "CalcError";
      this.code = code;
      this.shortLabel = shortLabel || tr("engine.error.short.syntax");
    }
  }

  class Decimal {
    constructor(digits, scale = 0) {
      if (typeof digits !== "bigint") {
        throw new TypeError("Decimal digits must be BigInt");
      }
      if (!Number.isInteger(scale) || scale < 0) {
        throw new RangeError("Decimal scale must be a non-negative integer");
      }
      let d = digits;
      let s = scale;
      if (d === 0n) {
        s = 0;
      } else {
        while (s > 0 && d % 10n === 0n) {
          d /= 10n;
          s -= 1;
        }
      }
      if (d >= MAX_DIGITS_BOUND || d <= -MAX_DIGITS_BOUND) {
        throw new CalcError(
          "OVERFLOW",
          tr("engine.error.overflowPrecision"),
          tr("engine.error.short.overflow")
        );
      }
      this.digits = d;
      this.scale = s;
    }

    static fromString(raw) {
      const cleaned = String(raw).trim().replace(/,/g, "");
      if (!cleaned) {
        throw new CalcError(
          "INVALID_NUMBER",
          tr("engine.error.invalidNumber"),
          tr("engine.error.short.invalidNumber")
        );
      }
      const sciMatch = cleaned.match(/^([+-]?)(\d+(?:\.\d*)?|\.\d+)(?:[eE]([+-]?\d+))?$/);
      if (!sciMatch) {
        throw new CalcError(
          "INVALID_NUMBER",
          tr("engine.error.parseNumber", { raw }),
          tr("engine.error.short.invalidNumber")
        );
      }
      const sign = sciMatch[1] === "-" ? -1n : 1n;
      const body = sciMatch[2];
      const exp = sciMatch[3] ? parseInt(sciMatch[3], 10) : 0;
      if (!Number.isFinite(exp) || Math.abs(exp) > MAX_ABS_EXPONENT) {
        throw new CalcError(
          "OVERFLOW",
          tr("engine.error.overflowRange"),
          tr("engine.error.short.overflow")
        );
      }
      const dotIdx = body.indexOf(".");
      let rawDigits;
      let scale;
      if (dotIdx === -1) {
        rawDigits = body;
        scale = 0;
      } else {
        rawDigits = body.slice(0, dotIdx) + body.slice(dotIdx + 1);
        scale = body.length - dotIdx - 1;
      }
      let digits = BigInt(rawDigits || "0") * sign;
      const adjustedScale = scale - exp;
      if (adjustedScale >= 0) {
        if (adjustedScale > MAX_DIGITS) {
          return Decimal.ZERO;
        }
        return new Decimal(digits, adjustedScale);
      }
      const shiftUp = -adjustedScale;
      if (shiftUp > MAX_DIGITS) {
        throw new CalcError(
          "OVERFLOW",
          tr("engine.error.overflowRange"),
          tr("engine.error.short.overflow")
        );
      }
      digits *= pow10(shiftUp);
      return new Decimal(digits, 0);
    }

    static fromNumber(n) {
      if (!Number.isFinite(n)) {
        throw new CalcError(
          "OVERFLOW",
          tr("engine.error.overflowInvalid"),
          tr("engine.error.short.overflow")
        );
      }
      return Decimal.fromString(String(n));
    }

    isZero() {
      return this.digits === 0n;
    }

    isNegative() {
      return this.digits < 0n;
    }

    neg() {
      return new Decimal(-this.digits, this.scale);
    }

    abs() {
      return this.digits < 0n ? new Decimal(-this.digits, this.scale) : this;
    }

    toNumber() {
      return Number(this.toPlainString(15));
    }

    equals(other) {
      return this.digits === other.digits && this.scale === other.scale;
    }

    round(maxDecimals) {
      if (maxDecimals < 0) {
        throw new RangeError("maxDecimals must be >= 0");
      }
      if (this.scale <= maxDecimals || this.digits === 0n) {
        return this;
      }
      const diff = this.scale - maxDecimals;
      const divisor = pow10(diff);
      const neg = this.digits < 0n;
      const absDigits = neg ? -this.digits : this.digits;
      let quotient = absDigits / divisor;
      const remainder = absDigits % divisor;
      if (remainder * 2n >= divisor) {
        quotient += 1n;
      }
      return new Decimal(neg ? -quotient : quotient, maxDecimals);
    }

    add(other) {
      if (this.scale === other.scale) {
        return new Decimal(this.digits + other.digits, this.scale);
      }
      if (this.scale < other.scale) {
        const scaled = this.digits * pow10(other.scale - this.scale);
        return new Decimal(scaled + other.digits, other.scale);
      }
      const scaled = other.digits * pow10(this.scale - other.scale);
      return new Decimal(this.digits + scaled, this.scale);
    }

    sub(other) {
      return this.add(other.neg());
    }

    mul(other) {
      const product = this.digits * other.digits;
      const scale = this.scale + other.scale;
      const dec = new Decimal(product, scale);
      if (dec.scale > INTERNAL_MUL_MAX_SCALE) {
        return dec.round(INTERNAL_MUL_MAX_SCALE);
      }
      return dec;
    }

    div(other, maxScale = INTERNAL_DIV_SCALE) {
      if (other.isZero()) {
        throw new CalcError("DIV_ZERO", tr("engine.error.divZero"), tr("engine.error.short.divZero"));
      }
      if (this.isZero()) {
        return Decimal.ZERO;
      }
      const neg = (this.digits < 0n) !== (other.digits < 0n);
      const absA = this.digits < 0n ? -this.digits : this.digits;
      const absB = other.digits < 0n ? -other.digits : other.digits;
      const shift = other.scale + maxScale - this.scale;
      let num;
      let den;
      if (shift >= 0) {
        if (shift > MAX_DIGITS) {
          throw new CalcError(
            "OVERFLOW",
            tr("engine.error.overflowRange"),
            tr("engine.error.short.overflow")
          );
        }
        num = absA * pow10(shift);
        den = absB;
      } else {
        const down = -shift;
        if (down > MAX_DIGITS) {
          return Decimal.ZERO;
        }
        num = absA;
        den = absB * pow10(down);
      }
      let q = num / den;
      const r = num % den;
      if (r * 2n >= den) {
        q += 1n;
      }
      return new Decimal(neg ? -q : q, maxScale);
    }

    pow(other) {
      if (other.isZero()) {
        return Decimal.ONE;
      }
      if (this.isZero()) {
        if (other.isNegative()) {
          throw new CalcError(
            "DIV_ZERO",
            tr("engine.error.zeroNegPow"),
            tr("engine.error.short.divZero")
          );
        }
        return Decimal.ZERO;
      }
      if (other.scale === 0) {
        const expNum = Number(other.digits);
        if (!Number.isSafeInteger(expNum) || Math.abs(expNum) > MAX_ABS_EXPONENT) {
          throw new CalcError(
            "OVERFLOW",
            tr("engine.error.expTooLarge"),
            tr("engine.error.short.overflow")
          );
        }
        const negExp = expNum < 0;
        let e = Math.abs(expNum);
        let base = this;
        let result = Decimal.ONE;
        while (e > 0) {
          if (e & 1) {
            result = result.mul(base);
          }
          e >>= 1;
          if (e > 0) {
            base = base.mul(base);
          }
        }
        return negExp ? Decimal.ONE.div(result) : result;
      }
      if (this.isNegative()) {
        throw new CalcError(
          "DOMAIN",
          tr("engine.error.negNonIntPow"),
          tr("engine.error.short.domain")
        );
      }
      const val = Math.pow(this.toNumber(), other.toNumber());
      if (!Number.isFinite(val)) {
        throw new CalcError("OVERFLOW", tr("engine.error.overflow"), tr("engine.error.short.overflow"));
      }
      return Decimal.fromNumber(Number(val.toPrecision(12)));
    }

    toPlainString(maxDecimals = DISPLAY_MAX_DECIMALS) {
      return formatDecimal(this, { maxDecimals, useGrouping: false, isPercent: false });
    }
  }

  Decimal.ZERO = new Decimal(0n, 0);
  Decimal.ONE = new Decimal(1n, 0);
  Decimal.HUNDRED = new Decimal(100n, 0);

  function addThousandSeparators(intPart) {
    return intPart.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  }

  function formatDecimal(dec, options = {}) {
    if (!dec) return "";
    const maxDecimals =
      typeof options.maxDecimals === "number" ? options.maxDecimals : DISPLAY_MAX_DECIMALS;
    const useGrouping = Boolean(options.useGrouping);
    const isPercent = Boolean(options.isPercent);

    const target = isPercent ? dec.mul(Decimal.HUNDRED) : dec;
    const rounded = target.round(maxDecimals);
    if (rounded.isZero()) {
      return isPercent ? "0%" : "0";
    }
    const neg = rounded.isNegative();
    const absStr = (neg ? -rounded.digits : rounded.digits).toString();
    let intPart;
    let fracPart;
    if (rounded.scale === 0) {
      intPart = absStr;
      fracPart = "";
    } else if (absStr.length <= rounded.scale) {
      intPart = "0";
      fracPart = "0".repeat(rounded.scale - absStr.length) + absStr;
    } else {
      const split = absStr.length - rounded.scale;
      intPart = absStr.slice(0, split);
      fracPart = absStr.slice(split);
    }
    const formattedInt = useGrouping ? addThousandSeparators(intPart) : intPart;
    const signStr = neg ? "-" : "";
    const core = fracPart ? `${signStr}${formattedInt}.${fracPart}` : `${signStr}${formattedInt}`;
    return isPercent ? `${core}%` : core;
  }

  function formatSummaryMean(dec, options = {}) {
    if (!dec) return "0";
    const useGrouping = Boolean(options.useGrouping);
    if (dec.scale <= 2) {
      return formatDecimal(dec, { maxDecimals: 2, useGrouping });
    }
    const rounded2 = dec.round(2);
    if (rounded2.isZero() && !dec.isZero()) {
      return formatDecimal(dec, { maxDecimals: DISPLAY_MAX_DECIMALS, useGrouping });
    }
    return formatDecimal(rounded2, { maxDecimals: 2, useGrouping });
  }

  // ---- Character helpers ----
  const RE_HAN = /\p{Script=Han}/u;
  const RE_WS = /\s/;
  const RE_ASCII_VAR_NAME = /^[A-Za-z_][A-Za-z0-9_]*$/;
  const RE_STICKY_DOLLAR_REF = /\$(\d+)/y;
  const RE_STICKY_CJK_LINE_REF = /第\s*(\d+)\s*行/y;
  const RE_STICKY_CJK_PREV_REF = /(?:上一行|上行)/y;
  const RE_STICKY_LINE_REF = /line\s*(\d+)(?![A-Za-z0-9_])/iy;
  const RE_STICKY_PREV_REF = /prev(?![A-Za-z0-9_])/iy;
  const RE_STICKY_NUMBER = /(?:\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?|\.\d+)/y;
  const RE_STICKY_DIGIT_LETTER = /\d+[A-Za-z]/y;
  const RE_RESERVED_VARS = new Set([
    "prev",
    "上行",
    "上一行",
    "subtotal",
    "sum",
    "小计",
    "合计",
    "of",
    "off",
    "line",
  ]);

  function isHan(ch) {
    return Boolean(ch) && RE_HAN.test(ch);
  }

  function isAsciiIdentChar(ch) {
    if (!ch) return false;
    const c = ch.charCodeAt(0);
    return (
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c === 95
    );
  }

  function isAsciiIdentStart(ch) {
    if (!ch) return false;
    const c = ch.charCodeAt(0);
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95;
  }

  function isAsciiLetter(ch) {
    if (!ch) return false;
    const c = ch.charCodeAt(0);
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
  }

  function isDigit(ch) {
    if (!ch) return false;
    const c = ch.charCodeAt(0);
    return c >= 48 && c <= 57;
  }

  function isWhitespace(ch) {
    if (!ch) return false;
    const c = ch.charCodeAt(0);
    if (c === 32 || (c >= 9 && c <= 13)) return true;
    return c > 127 && RE_WS.test(ch);
  }

  function execSticky(re, str, index) {
    re.lastIndex = index;
    return re.exec(str);
  }

  function testSticky(re, str, index) {
    re.lastIndex = index;
    return re.test(str);
  }

  function isValidVarBoundary(str, index, name, precomputedAsciiOnly) {
    const prev = index > 0 ? str[index - 1] : "";
    const next = index + name.length < str.length ? str[index + name.length] : "";
    const isAsciiOnly =
      precomputedAsciiOnly !== undefined ? precomputedAsciiOnly : RE_ASCII_VAR_NAME.test(name);
    if (isAsciiOnly) {
      return !isAsciiIdentChar(prev) && !isAsciiIdentChar(next);
    }
    // CJK-containing variable: avoid matching inside a longer CJK word.
    // Allow `的` immediately before the variable so `500的折扣` works cleanly.
    const prevBlocks = isHan(prev) && prev !== "的";
    const nextBlocks = isHan(next) && next !== "的";
    return !prevBlocks && !nextBlocks;
  }

  function createVarTrie() {
    return Object.create(null);
  }

  function insertVarIntoTrie(root, name) {
    let children = root;
    let node = null;
    for (let i = 0; i < name.length; i += 1) {
      const ch = name[i];
      node = children[ch];
      if (!node) {
        node = { varName: null, isAsciiOnly: false, children: null };
        children[ch] = node;
      }
      if (i + 1 < name.length) {
        if (!node.children) {
          node.children = Object.create(null);
        }
        children = node.children;
      }
    }
    if (node) {
      node.varName = name;
      node.isAsciiOnly = RE_ASCII_VAR_NAME.test(name);
    }
  }

  function matchLongestVarAt(root, code, startIndex) {
    let node = root[code[startIndex]];
    if (!node) return null;
    const len = code.length;
    let matchedVar = null;
    let j = startIndex;
    while (node) {
      if (node.varName !== null && isValidVarBoundary(code, startIndex, node.varName, node.isAsciiOnly)) {
        matchedVar = node.varName;
      }
      j += 1;
      if (j >= len) break;
      node = node.children ? node.children[code[j]] : undefined;
    }
    return matchedVar;
  }

  function containsAnyVarInTrie(root, str) {
    if (!root || !str) return false;
    const len = str.length;
    for (let i = 0; i < len; i += 1) {
      let node = root[str[i]];
      let j = i;
      while (node) {
        if (node.varName !== null) return true;
        j += 1;
        if (j >= len) break;
        node = node.children ? node.children[str[j]] : undefined;
      }
    }
    return false;
  }

  function splitTrailingComment(raw) {
    const idx = raw.indexOf("//");
    if (idx === -1) {
      return { code: raw, comment: "" };
    }
    return { code: raw.slice(0, idx), comment: raw.slice(idx) };
  }

  function lexExpression(code, context) {
    const { variables, varTrie } = context;
    const rawTokens = [];
    const len = code.length;
    let i = 0;

    while (i < len) {
      const ch = code[i];

      // 1. Whitespace
      if (isWhitespace(ch)) {
        const start = i;
        while (i < len && isWhitespace(code[i])) i += 1;
        rawTokens.push({ type: "whitespace", text: code.slice(start, i), start, end: i });
        continue;
      }

      // 2. Line references: $N, 第N行, line N / lineN, 上一行 / 上行, prev
      if (ch === "$") {
        const m = execSticky(RE_STICKY_DOLLAR_REF, code, i);
        if (m && !isAsciiIdentChar(code[i + m[0].length])) {
          const text = m[0];
          rawTokens.push({
            type: "lineRef",
            refKind: "index",
            refLine: parseInt(m[1], 10),
            text,
            start: i,
            end: i + text.length,
          });
          i += text.length;
          continue;
        }
      }

      if (ch === "第") {
        const m = execSticky(RE_STICKY_CJK_LINE_REF, code, i);
        if (m) {
          const text = m[0];
          rawTokens.push({
            type: "lineRef",
            refKind: "index",
            refLine: parseInt(m[1], 10),
            text,
            start: i,
            end: i + text.length,
          });
          i += text.length;
          continue;
        }
      }

      if (ch === "上") {
        const m = execSticky(RE_STICKY_CJK_PREV_REF, code, i);
        if (m) {
          const prev = i > 0 ? code[i - 1] : "";
          const next = code[i + m[0].length] || "";
          if (!(isHan(prev) && isHan(next))) {
            const text = m[0];
            rawTokens.push({
              type: "lineRef",
              refKind: "prev",
              text,
              start: i,
              end: i + text.length,
            });
            i += text.length;
            continue;
          }
        }
      }

      if ((ch === "l" || ch === "L") && (i === 0 || !isAsciiIdentChar(code[i - 1]))) {
        const m = execSticky(RE_STICKY_LINE_REF, code, i);
        if (m) {
          const text = m[0];
          rawTokens.push({
            type: "lineRef",
            refKind: "index",
            refLine: parseInt(m[1], 10),
            text,
            start: i,
            end: i + text.length,
          });
          i += text.length;
          continue;
        }
      }

      if ((ch === "p" || ch === "P") && (i === 0 || !isAsciiIdentChar(code[i - 1]))) {
        const m = execSticky(RE_STICKY_PREV_REF, code, i);
        if (m) {
          const text = m[0];
          rawTokens.push({
            type: "lineRef",
            refKind: "prev",
            text,
            start: i,
            end: i + text.length,
          });
          i += text.length;
          continue;
        }
      }

      // 3. Defined variables (longest first via prefix trie)
      const matchedVar = matchLongestVarAt(varTrie, code, i);
      if (matchedVar !== null) {
        const entry = variables.get(matchedVar);
        rawTokens.push({
          type: "variable",
          varName: matchedVar,
          decimal: entry.value,
          isPercent: entry.isPercent,
          text: matchedVar,
          start: i,
          end: i + matchedVar.length,
        });
        i += matchedVar.length;
        continue;
      }

      // 4. Numbers (ASCII digits; ignore alphanumeric identifiers like 4o, 2nd, 3rd)
      if (isDigit(ch) || (ch === "." && isDigit(code[i + 1]))) {
        const prev = i > 0 ? code[i - 1] : "";
        if (!isAsciiIdentStart(prev)) {
          const m = execSticky(RE_STICKY_NUMBER, code, i);
          if (m) {
            const text = m[0];
            const after = code[i + text.length] || "";
            if (isAsciiLetter(after)) {
              // e.g. `4o`, `2nd`, `16gb` -> keep whole alphanumeric sequence as plain text
              let end = i + text.length;
              while (end < len && isAsciiIdentChar(code[end])) end += 1;
              rawTokens.push({ type: "text", text: code.slice(i, end), start: i, end });
              i = end;
              continue;
            }
            rawTokens.push({
              type: "number",
              text,
              decimal: Decimal.fromString(text),
              start: i,
              end: i + text.length,
            });
            i += text.length;
            continue;
          }
        }
      }

      // 5. Operators & Percent (ASCII + fullwidth)
      if (ch === "+" || ch === "＋") {
        rawTokens.push({ type: "operator", op: "PLUS", text: ch, start: i, end: i + 1 });
        i += 1;
        continue;
      }
      if (ch === "-" || ch === "－" || ch === "−") {
        // Keep intra-word hyphens like `App-Store`, `wi-fi`, `GPT-4o` as text,
        // while preserving subtraction after variables/lineRefs like `a-b` or `prev-1`.
        const prevTok = rawTokens.length > 0 ? rawTokens[rawTokens.length - 1] : null;
        const prevIsPlainWord = prevTok && (prevTok.type === "word" || prevTok.type === "text");
        const prev = i > 0 ? code[i - 1] : "";
        const next = code[i + 1] || "";
        const isIntraWord =
          prevIsPlainWord &&
          isAsciiLetter(prev) &&
          (isAsciiLetter(next) || testSticky(RE_STICKY_DIGIT_LETTER, code, i + 1));
        if (isIntraWord) {
          rawTokens.push({ type: "text", text: ch, start: i, end: i + 1 });
        } else {
          rawTokens.push({ type: "operator", op: "MINUS", text: ch, start: i, end: i + 1 });
        }
        i += 1;
        continue;
      }
      if (ch === "*" || ch === "×" || ch === "＊") {
        rawTokens.push({ type: "operator", op: "MUL", text: ch, start: i, end: i + 1 });
        i += 1;
        continue;
      }
      if (ch === "/" || ch === "÷" || ch === "／") {
        rawTokens.push({ type: "operator", op: "DIV", text: ch, start: i, end: i + 1 });
        i += 1;
        continue;
      }
      if (ch === "^" || ch === "＾") {
        rawTokens.push({ type: "operator", op: "POW", text: ch, start: i, end: i + 1 });
        i += 1;
        continue;
      }
      if (ch === "(" || ch === "（") {
        rawTokens.push({ type: "operator", op: "LPAREN", text: ch, start: i, end: i + 1 });
        i += 1;
        continue;
      }
      if (ch === ")" || ch === "）") {
        rawTokens.push({ type: "operator", op: "RPAREN", text: ch, start: i, end: i + 1 });
        i += 1;
        continue;
      }
      if (ch === "%" || ch === "％") {
        rawTokens.push({ type: "percent", op: "PERCENT", text: ch, start: i, end: i + 1 });
        i += 1;
        continue;
      }

      // 6. ASCII words (e.g. `App`, `Store`, `GPT4`, `of`, `off`)
      if (isAsciiIdentStart(ch)) {
        const start = i;
        while (i < len && isAsciiIdentChar(code[i])) i += 1;
        rawTokens.push({ type: "word", text: code.slice(start, i), start, end: i });
        continue;
      }

      // 7. Contextual `的`
      if (ch === "的") {
        rawTokens.push({ type: "text", maybeDe: true, text: ch, start: i, end: i + 1 });
        i += 1;
        continue;
      }

      // 8. Any other text character
      rawTokens.push({ type: "text", text: ch, start: i, end: i + 1 });
      i += 1;
    }

    return rawTokens;
  }

  function isValueToken(tok) {
    return tok && (tok.type === "number" || tok.type === "variable" || tok.type === "lineRef");
  }

  function isValueEnd(tok) {
    return (
      isValueToken(tok) ||
      (tok && tok.type === "operator" && tok.op === "RPAREN") ||
      (tok && tok.type === "percent" && tok.op === "PERCENT")
    );
  }

  function isValueStart(tok) {
    return (
      isValueToken(tok) ||
      (tok &&
        tok.type === "operator" &&
        (tok.op === "LPAREN" || tok.op === "PLUS" || tok.op === "MINUS"))
    );
  }

  function resolveContextualTokens(rawTokens, lineResults, currentLineIndex, lastNumericLine) {
    // Attach resolved values to lineRef tokens early so contextual checks know `isPercent`
    let refError = null;
    for (let i = 0; i < rawTokens.length; i += 1) {
      const tok = rawTokens[i];
      if (tok.type !== "lineRef") continue;
      if (tok.refKind === "index") {
        const targetIndex = tok.refLine - 1;
        if (tok.refLine < 1 || targetIndex >= currentLineIndex) {
          if (!refError) {
            refError = new CalcError(
              "INVALID_REF",
              tr("engine.error.invalidRef", { line: tok.refLine }),
              tr("engine.error.short.invalidRef")
            );
          }
        } else {
          const target = lineResults[targetIndex];
          if (!target || !target.decimal) {
            if (!refError) {
              refError = new CalcError(
                "EMPTY_REF",
                tr("engine.error.emptyRef", { line: tok.refLine }),
                tr("engine.error.short.emptyRef")
              );
            }
          } else {
            tok.decimal = target.decimal;
            tok.isPercent = Boolean(target.isPercent);
            tok.resolvedLine = tok.refLine;
          }
        }
      } else if (tok.refKind === "prev") {
        const found = lastNumericLine || null;
        if (!found) {
          if (!refError) {
            refError = new CalcError(
              "EMPTY_REF",
              tr("engine.error.noPrevRef"),
              tr("engine.error.short.noPrevRef")
            );
          }
        } else {
          tok.decimal = found.decimal;
          tok.isPercent = Boolean(found.isPercent);
          tok.resolvedLine = found.lineNumber;
        }
      }
    }

    // Build index of non-whitespace tokens
    const nonWsIndices = [];
    for (let i = 0; i < rawTokens.length; i += 1) {
      if (rawTokens[i].type !== "whitespace") {
        nonWsIndices.push(i);
      }
    }

    // 1. Demote parenthesized groups that contain ZERO value tokens (e.g. `477.5 * 2 (App Store)`)
    const parenStack = [];
    for (let p = 0; p < nonWsIndices.length; p += 1) {
      const idx = nonWsIndices[p];
      const tok = rawTokens[idx];
      if (tok.type === "operator" && tok.op === "LPAREN") {
        parenStack.push({ nonWsPos: p, tokenIndex: idx, hasValue: false });
      } else if (tok.type === "operator" && tok.op === "RPAREN") {
        if (parenStack.length > 0) {
          const open = parenStack.pop();
          if (!open.hasValue) {
            // Demote both parens and any stray operators inside the pure-text parens
            for (let k = open.tokenIndex; k <= idx; k += 1) {
              if (rawTokens[k].type !== "whitespace") {
                rawTokens[k] = {
                  type: "text",
                  text: rawTokens[k].text,
                  start: rawTokens[k].start,
                  end: rawTokens[k].end,
                };
              }
            }
          } else if (parenStack.length > 0) {
            parenStack[parenStack.length - 1].hasValue = true;
          }
        }
      } else if (isValueToken(tok)) {
        if (parenStack.length > 0) {
          parenStack[parenStack.length - 1].hasValue = true;
        }
      }
    }

    // 2. Promote contextual `of`, `off`, and `的`
    for (let p = 0; p < nonWsIndices.length; p += 1) {
      const idx = nonWsIndices[p];
      const tok = rawTokens[idx];
      const prevTok = p > 0 ? rawTokens[nonWsIndices[p - 1]] : null;
      const nextTok = p + 1 < nonWsIndices.length ? rawTokens[nonWsIndices[p + 1]] : null;

      if (tok.type === "word") {
        const lower = tok.text.toLowerCase();
        if (lower === "of" || lower === "off") {
          const prevIsPercent =
            (prevTok && prevTok.type === "percent" && prevTok.op === "PERCENT") ||
            (prevTok && (prevTok.type === "variable" || prevTok.type === "lineRef") && prevTok.isPercent);
          if (prevIsPercent && isValueStart(nextTok)) {
            rawTokens[idx] = {
              type: "percent",
              op: lower === "of" ? "OF" : "OFF",
              text: tok.text,
              start: tok.start,
              end: tok.end,
            };
          } else {
            rawTokens[idx] = { type: "text", text: tok.text, start: tok.start, end: tok.end };
          }
        } else {
          rawTokens[idx] = { type: "text", text: tok.text, start: tok.start, end: tok.end };
        }
      } else if (tok.maybeDe) {
        const prevIsVal = isValueEnd(prevTok);
        let nextIsPercent = false;
        if (nextTok) {
          if ((nextTok.type === "variable" || nextTok.type === "lineRef") && nextTok.isPercent) {
            nextIsPercent = true;
          } else if (nextTok.type === "number") {
            const afterNext = p + 2 < nonWsIndices.length ? rawTokens[nonWsIndices[p + 2]] : null;
            if (afterNext && afterNext.type === "percent" && afterNext.op === "PERCENT") {
              nextIsPercent = true;
            }
          } else if (nextTok.type === "operator" && nextTok.op === "LPAREN") {
            // Look ahead to matching RPAREN and check for trailing PERCENT
            let depth = 0;
            for (let q = p + 1; q < nonWsIndices.length; q += 1) {
              const qt = rawTokens[nonWsIndices[q]];
              if (qt.type === "operator" && qt.op === "LPAREN") depth += 1;
              else if (qt.type === "operator" && qt.op === "RPAREN") {
                depth -= 1;
                if (depth === 0) {
                  const afterParen = q + 1 < nonWsIndices.length ? rawTokens[nonWsIndices[q + 1]] : null;
                  if (afterParen && afterParen.type === "percent" && afterParen.op === "PERCENT") {
                    nextIsPercent = true;
                  }
                  break;
                }
              }
            }
          }
        }
        if (prevIsVal && nextIsPercent) {
          rawTokens[idx] = {
            type: "percent",
            op: "DE",
            text: tok.text,
            start: tok.start,
            end: tok.end,
          };
        } else {
          rawTokens[idx] = { type: "text", text: tok.text, start: tok.start, end: tok.end };
        }
      }
    }

    return { rawTokens, refError };
  }

  function buildMathStream(rawTokens) {
    const mathTokens = [];
    let sawTextSinceLastMath = false;
    for (let i = 0; i < rawTokens.length; i += 1) {
      const tok = rawTokens[i];
      if (tok.type === "whitespace") {
        continue;
      }
      if (tok.type === "text") {
        sawTextSinceLastMath = true;
        continue;
      }
      mathTokens.push({
        token: tok,
        rawIndex: i,
        precededByText: sawTextSinceLastMath,
      });
      sawTextSinceLastMath = false;
    }
    return mathTokens;
  }

  function parseMathStream(mathStream) {
    let pos = 0;

    function peek(offset = 0) {
      return pos + offset < mathStream.length ? mathStream[pos + offset] : null;
    }

    function consume() {
      const item = mathStream[pos];
      pos += 1;
      return item;
    }

    function parseAdditive() {
      let left = parseMultiplicative();
      while (true) {
        const cur = peek();
        if (!cur || cur.token.type !== "operator") break;
        const op = cur.token.op;
        if (op !== "PLUS" && op !== "MINUS") break;
        consume();
        const right = parseMultiplicative();
        if (op === "PLUS") {
          if (!left.isPercent && right.isPercent) {
            left = {
              value: left.value.mul(Decimal.ONE.add(right.value)),
              isPercent: false,
            };
          } else if (left.isPercent && right.isPercent) {
            left = { value: left.value.add(right.value), isPercent: true };
          } else {
            left = { value: left.value.add(right.value), isPercent: false };
          }
        } else {
          if (!left.isPercent && right.isPercent) {
            left = {
              value: left.value.mul(Decimal.ONE.sub(right.value)),
              isPercent: false,
            };
          } else if (left.isPercent && right.isPercent) {
            left = { value: left.value.sub(right.value), isPercent: true };
          } else {
            left = { value: left.value.sub(right.value), isPercent: false };
          }
        }
      }
      return left;
    }

    function parseMultiplicative() {
      let left = parsePercentPhrase();
      while (true) {
        const cur = peek();
        if (!cur) break;
        if (cur.token.type === "operator" && (cur.token.op === "MUL" || cur.token.op === "DIV")) {
          const op = cur.token.op;
          consume();
          const right = parsePercentPhrase();
          if (op === "MUL") {
            left = { value: left.value.mul(right.value), isPercent: false };
          } else {
            left = { value: left.value.div(right.value), isPercent: false };
          }
        } else if (
          cur.token.type === "operator" &&
          cur.token.op === "LPAREN" &&
          !cur.precededByText
        ) {
          // Implicit multiplication strictly for directly adjacent parentheses: `2(3+4)` / `(1+2)(3+4)`
          const right = parsePercentPhrase();
          left = { value: left.value.mul(right.value), isPercent: false };
        } else {
          break;
        }
      }
      return left;
    }

    function parsePercentPhrase() {
      let left = parseUnary();
      while (true) {
        const cur = peek();
        if (!cur || cur.token.type !== "percent") break;
        if (cur.token.op === "OF" && left.isPercent) {
          consume();
          const right = parseUnary();
          left = { value: left.value.mul(right.value), isPercent: false };
        } else if (cur.token.op === "OFF" && left.isPercent) {
          consume();
          const right = parseUnary();
          left = {
            value: right.value.mul(Decimal.ONE.sub(left.value)),
            isPercent: false,
          };
        } else if (cur.token.op === "DE") {
          consume();
          const right = parseUnary();
          if (!right.isPercent) {
            throw new CalcError(
              "SYNTAX",
              tr("engine.error.deNeedsPercent"),
              tr("engine.error.short.syntax")
            );
          }
          left = { value: left.value.mul(right.value), isPercent: false };
        } else {
          break;
        }
      }
      return left;
    }

    function parseUnary() {
      const cur = peek();
      if (cur && cur.token.type === "operator" && (cur.token.op === "PLUS" || cur.token.op === "MINUS")) {
        const op = cur.token.op;
        consume();
        const operand = parseUnary();
        return {
          value: op === "MINUS" ? operand.value.neg() : operand.value,
          isPercent: operand.isPercent,
        };
      }
      return parsePower();
    }

    function parsePower() {
      const base = parsePostfix();
      const cur = peek();
      if (cur && cur.token.type === "operator" && cur.token.op === "POW") {
        consume();
        const exp = parseUnary();
        return { value: base.value.pow(exp.value), isPercent: false };
      }
      return base;
    }

    function parsePostfix() {
      let val = parsePrimary();
      const cur = peek();
      if (cur && cur.token.type === "percent" && cur.token.op === "PERCENT") {
        consume();
        val = { value: val.value.div(Decimal.HUNDRED), isPercent: true };
      }
      return val;
    }

    function parsePrimary() {
      const cur = peek();
      if (!cur) {
        throw new CalcError(
          "SYNTAX",
          tr("engine.error.incompleteExpr"),
          tr("engine.error.short.syntax")
        );
      }
      const tok = cur.token;
      if (tok.type === "number") {
        consume();
        return { value: tok.decimal, isPercent: false };
      }
      if (tok.type === "variable" || tok.type === "lineRef") {
        consume();
        return { value: tok.decimal, isPercent: Boolean(tok.isPercent) };
      }
      if (tok.type === "operator" && tok.op === "LPAREN") {
        consume();
        const inner = parseAdditive();
        const close = peek();
        if (!close || close.token.type !== "operator" || close.token.op !== "RPAREN") {
          throw new CalcError(
            "SYNTAX",
            tr("engine.error.missingParen"),
            tr("engine.error.short.missingParen")
          );
        }
        consume();
        return inner;
      }
      throw new CalcError(
        "SYNTAX",
        tr("engine.error.unexpectedToken", { token: tok.text }),
        tr("engine.error.short.syntax")
      );
    }

    const result = parseAdditive();
    if (pos < mathStream.length) {
      const leftover = mathStream[pos].token;
      if (leftover.type === "operator" && leftover.op === "RPAREN") {
        throw new CalcError(
          "SYNTAX",
          tr("engine.error.extraParen"),
          tr("engine.error.short.extraParen")
        );
      }
      if (isValueToken(leftover)) {
        throw new CalcError(
          "SYNTAX",
          tr("engine.error.missingOp"),
          tr("engine.error.short.missingOp")
        );
      }
      throw new CalcError(
        "SYNTAX",
        tr("engine.error.cannotParse", { token: leftover.text }),
        tr("engine.error.short.syntax")
      );
    }
    return result;
  }

  function buildDisplayTokens(rawTokens) {
    // Match Soulver screenshot: leading/unary `-` directly attached to a number literal
    // (when not followed by `^`) renders in the same blue `number` token style,
    // without mutating the semantic tokens consumed by the parser.
    const visualTokens = rawTokens.map((t) => ({ type: t.type, text: t.text, op: t.op }));
    let prevNonWs = null;
    for (let i = 0; i < rawTokens.length; i += 1) {
      const tok = rawTokens[i];
      if (tok.type === "whitespace") continue;
      if (
        tok.type === "operator" &&
        tok.op === "MINUS" &&
        i + 1 < rawTokens.length &&
        rawTokens[i + 1].type === "number"
      ) {
        const isUnaryPosition = !prevNonWs || !isValueEnd(prevNonWs);
        let nextAfterNum = null;
        for (let k = i + 2; k < rawTokens.length; k += 1) {
          if (rawTokens[k].type !== "whitespace") {
            nextAfterNum = rawTokens[k];
            break;
          }
        }
        const isPowerBase =
          nextAfterNum && nextAfterNum.type === "operator" && nextAfterNum.op === "POW";
        if (isUnaryPosition && !isPowerBase) {
          visualTokens[i] = { type: "number", text: tok.text };
        }
      }
      prevNonWs = tok;
    }
    return mergeDisplayTokens(visualTokens);
  }

  function mergeDisplayTokens(tokens) {
    const merged = [];
    for (let i = 0; i < tokens.length; i += 1) {
      const tok = tokens[i];
      const displayType = tok.type === "whitespace" ? "text" : tok.type;
      if (merged.length > 0 && merged[merged.length - 1].type === displayType) {
        merged[merged.length - 1].text += tok.text;
      } else {
        merged.push({ type: displayType, text: tok.text });
      }
    }
    return merged;
  }

  function evaluateExpressionSlice(code, context) {
    const lexed = lexExpression(code, context);
    const { rawTokens, refError } = resolveContextualTokens(
      lexed,
      context.lineResults,
      context.lineIndex,
      context.lastNumericLine
    );

    const hasAnyValue = rawTokens.some(isValueToken);
    if (!hasAnyValue) {
      return {
        hasExpression: false,
        tokens: mergeDisplayTokens(rawTokens.map((t) => ({ type: "text", text: t.text }))),
        value: null,
        isPercent: false,
        error: null,
      };
    }

    const displayTokens = buildDisplayTokens(rawTokens);

    if (refError) {
      return {
        hasExpression: true,
        tokens: displayTokens,
        value: null,
        isPercent: false,
        error: refError,
      };
    }

    const mathStream = buildMathStream(rawTokens);
    try {
      const evaluated = parseMathStream(mathStream);
      return {
        hasExpression: true,
        tokens: displayTokens,
        value: evaluated.value,
        isPercent: evaluated.isPercent,
        error: null,
      };
    } catch (err) {
      const calcErr =
        err instanceof CalcError
          ? err
          : new CalcError(
              "SYNTAX",
              err && err.message ? err.message : tr("engine.error.syntax"),
              tr("engine.error.short.syntax")
            );
      return {
        hasExpression: true,
        tokens: displayTokens,
        value: null,
        isPercent: false,
        error: calcErr,
      };
    }
  }

  const RE_HEADING_LINE = /^(\s*)(#{1,6})(.*)$/;
  const RE_COMMENT_LINE = /^(\s*)(\/\/.*)$/;
  const RE_DIVIDER_LINE = /^(\s*)(-{3,})(\s*)$/;
  const RE_SUBTOTAL_LINE = /^(\s*)(小计|合计|subtotal|sum)(.*)$/i;
  const RE_SUBTOTAL_MATH_CHAR = /[0-9+\-*/×÷^%()=＝$＋－＊／＾％（）]/;
  const RE_VAR_ASSIGN_LINE = /^(\s*)([A-Za-z_\p{Script=Han}][A-Za-z0-9_\p{Script=Han}]*)(\s*)([=＝])(.*)$/u;
  const RE_LINE_REF_VAR_NAME = /^line\d+$/i;

  function evaluateDocument(text, options = {}) {
    const prevLocale = activeLocale;
    activeLocale = options && options.locale !== undefined ? options.locale : prevLocale;
    try {
      return evaluateDocumentImpl(text, options);
    } finally {
      activeLocale = prevLocale;
    }
  }

  function evaluateDocumentImpl(text, options = {}) {
    const normalizedText = String(text ?? "").replace(/\r\n?/g, "\n");
    const useGrouping = Boolean(options.useGrouping);
    const rawLines = normalizedText.split("\n");

    const variables = new Map();
    const varTrie = createVarTrie();
    const lineResults = [];

    let sectionSum = Decimal.ZERO;
    let totalSum = Decimal.ZERO;
    let totalCount = 0;
    let lastNumericLine = null;

    for (let i = 0; i < rawLines.length; i += 1) {
      const raw = rawLines[i];
      const lineNumber = i + 1;

      // 1. Empty line
      if (raw.trim() === "") {
        lineResults.push({
          lineNumber,
          raw,
          kind: "empty",
          tokens: raw ? [{ type: "text", text: raw }] : [],
          decimal: null,
          isPercent: false,
          formatted: "",
          plainFormatted: "",
          includedInTotal: false,
          error: null,
        });
        continue;
      }

      // 2. Heading (`# 标题`)
      const headingMatch = raw.includes("#") ? RE_HEADING_LINE.exec(raw) : null;
      if (headingMatch) {
        sectionSum = Decimal.ZERO;
        const tokens = [];
        if (headingMatch[1]) tokens.push({ type: "text", text: headingMatch[1] });
        tokens.push({ type: "comment", text: headingMatch[2] });
        if (headingMatch[3]) tokens.push({ type: "heading", text: headingMatch[3] });
        lineResults.push({
          lineNumber,
          raw,
          kind: "heading",
          tokens,
          decimal: null,
          isPercent: false,
          formatted: "",
          plainFormatted: "",
          includedInTotal: false,
          error: null,
        });
        continue;
      }

      // 3. Full-line comment (`// ...`)
      const commentLineMatch = raw.includes("//") ? RE_COMMENT_LINE.exec(raw) : null;
      if (commentLineMatch) {
        const tokens = [];
        if (commentLineMatch[1]) tokens.push({ type: "text", text: commentLineMatch[1] });
        tokens.push({ type: "comment", text: commentLineMatch[2] });
        lineResults.push({
          lineNumber,
          raw,
          kind: "comment",
          tokens,
          decimal: null,
          isPercent: false,
          formatted: "",
          plainFormatted: "",
          includedInTotal: false,
          error: null,
        });
        continue;
      }

      // 4. Horizontal divider (`---`)
      const dividerMatch = raw.includes("---") ? RE_DIVIDER_LINE.exec(raw) : null;
      if (dividerMatch) {
        sectionSum = Decimal.ZERO;
        const tokens = [];
        if (dividerMatch[1]) tokens.push({ type: "text", text: dividerMatch[1] });
        tokens.push({ type: "divider", text: dividerMatch[2] });
        if (dividerMatch[3]) tokens.push({ type: "text", text: dividerMatch[3] });
        lineResults.push({
          lineNumber,
          raw,
          kind: "divider",
          tokens,
          decimal: null,
          isPercent: false,
          formatted: "",
          plainFormatted: "",
          includedInTotal: false,
          error: null,
        });
        continue;
      }

      const { code, comment } = splitTrailingComment(raw);

      // 5. Subtotal line (`小计` / `subtotal` / `sum` / `合计`)
      const subtotalMatch = RE_SUBTOTAL_LINE.exec(code);
      if (subtotalMatch) {
        const trailing = subtotalMatch[3];
        const trailingLooksPlain =
          trailing.trim() === "" ||
          (!RE_SUBTOTAL_MATH_CHAR.test(trailing) &&
            !containsAnyVarInTrie(varTrie, trailing));
        if (trailingLooksPlain) {
          const subtotalVal = sectionSum;
          sectionSum = Decimal.ZERO;
          const tokens = [];
          if (subtotalMatch[1]) tokens.push({ type: "text", text: subtotalMatch[1] });
          tokens.push({ type: "subtotal", text: subtotalMatch[2] });
          if (trailing) tokens.push({ type: "text", text: trailing });
          if (comment) tokens.push({ type: "comment", text: comment });
          const subtotalLine = {
            lineNumber,
            raw,
            kind: "subtotal",
            tokens,
            decimal: subtotalVal,
            isPercent: false,
            formatted: formatDecimal(subtotalVal, { useGrouping }),
            plainFormatted: formatDecimal(subtotalVal, { useGrouping: false }),
            includedInTotal: false,
            error: null,
          };
          lineResults.push(subtotalLine);
          lastNumericLine = subtotalLine;
          continue;
        }
      }

      // 6. Variable assignment (`单价 = 10.3`, `折扣 = 15%`, `rate = 0.08`)
      const varMatch =
        code.includes("=") || code.includes("＝") ? RE_VAR_ASSIGN_LINE.exec(code) : null;
      if (varMatch) {
        const leadingWs = varMatch[1];
        const varName = varMatch[2];
        const preEqWs = varMatch[3];
        const eqChar = varMatch[4];
        const rhsCode = varMatch[5];
        const lowerName = varName.toLowerCase();
        const isLineRefName = RE_LINE_REF_VAR_NAME.test(varName);

        if (!RE_RESERVED_VARS.has(lowerName) && !isLineRefName) {
          const prefixTokens = [];
          if (leadingWs) prefixTokens.push({ type: "text", text: leadingWs });
          prefixTokens.push({ type: "variable", text: varName });
          if (preEqWs) prefixTokens.push({ type: "text", text: preEqWs });
          prefixTokens.push({ type: "operator", text: eqChar });

          if (rhsCode.trim() === "") {
            const tokens = [...prefixTokens];
            if (rhsCode) tokens.push({ type: "text", text: rhsCode });
            if (comment) tokens.push({ type: "comment", text: comment });
            lineResults.push({
              lineNumber,
              raw,
              kind: "variable",
              variableName: varName,
              tokens,
              decimal: null,
              isPercent: false,
              formatted: "",
              plainFormatted: "",
              includedInTotal: false,
              error: null,
            });
            continue;
          }

          const rhsResult = evaluateExpressionSlice(rhsCode, {
            variables,
            varTrie,
            lineResults,
            lineIndex: i,
            lastNumericLine,
          });

          const tokens = [...prefixTokens, ...rhsResult.tokens];
          if (comment) tokens.push({ type: "comment", text: comment });

          if (rhsResult.error || !rhsResult.hasExpression) {
            const err =
              rhsResult.error ||
              new CalcError(
                "SYNTAX",
                tr("engine.error.varMissingValue"),
                tr("engine.error.short.syntax")
              );
            lineResults.push({
              lineNumber,
              raw,
              kind: "error",
              variableName: varName,
              tokens,
              decimal: null,
              isPercent: false,
              formatted: "",
              plainFormatted: "",
              includedInTotal: false,
              error: {
                code: err.code,
                message: err.message,
                shortLabel: err.shortLabel,
              },
            });
            continue;
          }

          const isNewVar = !variables.has(varName);
          variables.set(varName, {
            value: rhsResult.value,
            isPercent: rhsResult.isPercent,
          });
          if (isNewVar) {
            insertVarIntoTrie(varTrie, varName);
          }

          const varLine = {
            lineNumber,
            raw,
            kind: "variable",
            variableName: varName,
            tokens,
            decimal: rhsResult.value,
            isPercent: rhsResult.isPercent,
            formatted: formatDecimal(rhsResult.value, {
              useGrouping,
              isPercent: rhsResult.isPercent,
            }),
            plainFormatted: formatDecimal(rhsResult.value, {
              useGrouping: false,
              isPercent: rhsResult.isPercent,
            }),
            includedInTotal: false,
            error: null,
          };
          lineResults.push(varLine);
          lastNumericLine = varLine;
          continue;
        }
      }

      // 7. Standard expression or plain text line
      const evalResult = evaluateExpressionSlice(code, {
        variables,
        varTrie,
        lineResults,
        lineIndex: i,
        lastNumericLine,
      });

      const tokens = [...evalResult.tokens];
      if (comment) tokens.push({ type: "comment", text: comment });

      if (!evalResult.hasExpression) {
        lineResults.push({
          lineNumber,
          raw,
          kind: "text",
          tokens,
          decimal: null,
          isPercent: false,
          formatted: "",
          plainFormatted: "",
          includedInTotal: false,
          error: null,
        });
        continue;
      }

      if (evalResult.error) {
        lineResults.push({
          lineNumber,
          raw,
          kind: "error",
          tokens,
          decimal: null,
          isPercent: false,
          formatted: "",
          plainFormatted: "",
          includedInTotal: false,
          error: {
            code: evalResult.error.code,
            message: evalResult.error.message,
            shortLabel: evalResult.error.shortLabel,
          },
        });
        continue;
      }

      totalSum = totalSum.add(evalResult.value);
      sectionSum = sectionSum.add(evalResult.value);
      totalCount += 1;

      const calcLine = {
        lineNumber,
        raw,
        kind: "calc",
        tokens,
        decimal: evalResult.value,
        isPercent: evalResult.isPercent,
        formatted: formatDecimal(evalResult.value, {
          useGrouping,
          isPercent: evalResult.isPercent,
        }),
        plainFormatted: formatDecimal(evalResult.value, {
          useGrouping: false,
          isPercent: evalResult.isPercent,
        }),
        includedInTotal: true,
        error: null,
      };
      lineResults.push(calcLine);
      lastNumericLine = calcLine;
    }

    const avgDecimal =
      totalCount > 0 ? totalSum.div(Decimal.fromNumber(totalCount)) : Decimal.ZERO;

    return {
      lines: lineResults,
      summary: {
        count: totalCount,
        totalDecimal: totalSum,
        totalFormatted: formatDecimal(totalSum, { useGrouping }),
        totalPlain: formatDecimal(totalSum, { useGrouping: false }),
        averageDecimal: avgDecimal,
        averageFormatted: formatSummaryMean(avgDecimal, { useGrouping }),
        averagePlain: formatSummaryMean(avgDecimal, { useGrouping: false }),
        averageFullPlain: formatDecimal(avgDecimal, { useGrouping: false }),
      },
    };
  }

  // ---- Smart File Naming ----

  const CALC_FILE_SUFFIX = ".calc.md";

  function formatTimestampForName(date) {
    const d = date instanceof Date ? date : new Date();
    const pad = (n) => String(n).padStart(2, "0");
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}-${pad(d.getHours())}${pad(d.getMinutes())}`;
  }

  function formatTimestampForDoc(date) {
    const d = date instanceof Date ? date : new Date();
    const pad = (n) => String(n).padStart(2, "0");
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  function stripCalcExtensions(raw) {
    let s = String(raw ?? "");
    let prev;
    do {
      prev = s;
      s = s.replace(/[.\s]+$/, "").trim();
      s = s.replace(/(?:\.calc\.md|\.md)$/i, "").trim();
    } while (s !== prev);
    return s;
  }

  function sanitizeFileStem(raw) {
    if (!raw) return "";
    let s = String(raw);
    // Strip ASCII control chars & NUL
    s = s.replace(/[\x00-\x1f\x7f]/g, "");
    // Replace path separators and forbidden filename chars with space
    s = s.replace(/[/\\:*?"<>|]/g, " ");
    // Collapse consecutive dots so `..` can never appear in the filename
    s = s.replace(/\.{2,}/g, ".");
    // Collapse consecutive whitespace
    s = s.replace(/\s+/g, " ").trim();
    // Strip trailing `.calc.md` / `.md` suffixes and trailing dots/spaces to prevent double suffixes
    s = stripCalcExtensions(s);
    // Strip leading dots and whitespace iteratively (prevent hidden dotfiles)
    while (s.startsWith(".") || s.startsWith(" ")) {
      s = s.replace(/^[.\s]+/, "");
    }
    // Trim trailing dots/spaces again
    s = stripCalcExtensions(s);
    // Truncate by Unicode code points to <= 40 chars
    const chars = Array.from(s);
    if (chars.length > 40) {
      s = stripCalcExtensions(chars.slice(0, 40).join(""));
    }
    return s;
  }

  function extractRemarkFromLine(line) {
    const parts = [];
    for (let i = 0; i < line.tokens.length; i += 1) {
      const tok = line.tokens[i];
      if (tok.type === "text") {
        const cleaned = tok.text.trim();
        if (cleaned) parts.push(cleaned);
      }
    }
    const joined = parts.join(" ").replace(/^[\s\-—–·•,，。;；:：()（）[\]【】]+|[\s\-—–·•,，。;；:：()（）[\]【】]+$/g, "");
    return sanitizeFileStem(joined);
  }

  function suggestFileName(text, now = new Date(), options = {}) {
    const locale = options && options.locale !== undefined ? options.locale : undefined;
    const doc = typeof text === "string" ? evaluateDocument(text, { locale }) : text;
    const lines = doc && Array.isArray(doc.lines) ? doc.lines : [];

    // 1. First non-empty pure heading or plain text line within the first 3 lines
    const firstThree = lines.slice(0, 3);
    for (let i = 0; i < firstThree.length; i += 1) {
      const line = firstThree[i];
      if (line.kind === "heading") {
        const stripped = line.raw.replace(/^\s*#{1,6}\s*/, "");
        const stem = sanitizeFileStem(stripped);
        if (stem) return `${stem}${CALC_FILE_SUFFIX}`;
      } else if (line.kind === "text") {
        const stem = sanitizeFileStem(line.raw);
        if (stem) return `${stem}${CALC_FILE_SUFFIX}`;
      }
    }

    // 2. Otherwise extract descriptive phrase from the first calculation/variable line with remarks
    for (let i = 0; i < lines.length; i += 1) {
      const line = lines[i];
      if (line.kind === "calc" || line.kind === "variable") {
        const stem = extractRemarkFromLine(line);
        if (stem) return `${stem}${CALC_FILE_SUFFIX}`;
      }
    }

    // 3. Fallback timestamp name
    return `${tr("engine.filePrefix", null, locale)}-${formatTimestampForName(now)}${CALC_FILE_SUFFIX}`;
  }

  // ---- Markdown Export & Recovery ----

  function escapeMarkdownCell(str) {
    return String(str ?? "")
      .replace(/\r/g, "")
      .replace(/\|/g, "\\|")
      .trim();
  }

  function exportMarkdown(text, docResult = null, options = {}) {
    const rawText = String(text ?? "").replace(/\r\n?/g, "\n");
    const useGrouping = Boolean(options.useGrouping);
    const locale = options && options.locale !== undefined ? options.locale : undefined;
    const now = options.now instanceof Date ? options.now : new Date();
    const doc = docResult || evaluateDocument(rawText, { useGrouping, locale });

    const suggested = options.fileName || suggestFileName(doc, now, { locale });
    const title = stripCalcExtensions(suggested) || suggested.replace(/(?:\.calc)?\.md$/i, "");
    const timestamp = formatTimestampForDoc(now);
    const { summary, lines } = doc;

    const out = [];
    out.push(`# ${title}`);
    out.push("");
    if (summary.count > 0) {
      out.push(
        tr(
          "engine.md.summary",
          {
            total: summary.totalFormatted,
            count: summary.count,
            avg: summary.averageFormatted,
            timestamp,
          },
          locale
        )
      );
    } else {
      out.push(tr("engine.md.summaryEmpty", { timestamp }, locale));
    }
    out.push("");
    out.push(tr("engine.md.tableHeader", null, locale));
    out.push("|---:|---|---:|");

    // Trim trailing completely empty lines from the visual table (keep internal empty lines)
    let lastNonEmpty = lines.length - 1;
    while (lastNonEmpty >= 0 && lines[lastNonEmpty].kind === "empty") {
      lastNonEmpty -= 1;
    }

    for (let i = 0; i <= lastNonEmpty; i += 1) {
      const line = lines[i];
      const exprCell =
        line.kind === "divider" ? "———" : escapeMarkdownCell(line.raw);
      let resultCell = "";
      if (line.kind === "subtotal") {
        resultCell = `**${line.formatted}**`;
      } else if (line.formatted) {
        resultCell = line.formatted;
      } else if (line.error) {
        resultCell = line.error.shortLabel;
      }
      out.push(`| ${line.lineNumber} | ${exprCell} | ${resultCell} |`);
    }

    if (summary.count > 0) {
      out.push(
        tr(
          "engine.md.tableTotalRow",
          {
            count: summary.count,
            total: summary.totalFormatted,
          },
          locale
        )
      );
    }

    const safeRaw = rawText.replace(/-->/g, "--\u200B>");
    out.push("");
    out.push("<!-- gotoo-calculator-raw");
    out.push(safeRaw);
    out.push("-->");
    out.push("");

    return out.join("\n");
  }

  function parseMarkdownTableRow(line) {
    const trimmed = String(line ?? "").trim();
    if (!trimmed || !trimmed.includes("|")) return null;

    const cells = [];
    let current = "";
    let unescapedPipeCount = 0;
    let endedWithUnescapedPipe = false;

    for (let i = 0; i < trimmed.length; i += 1) {
      const ch = trimmed[i];
      if (ch === "\\" && i + 1 < trimmed.length && trimmed[i + 1] === "|") {
        current += "|";
        i += 1;
        endedWithUnescapedPipe = false;
      } else if (ch === "|") {
        cells.push(current);
        current = "";
        unescapedPipeCount += 1;
        endedWithUnescapedPipe = i === trimmed.length - 1;
      } else {
        current += ch;
        endedWithUnescapedPipe = false;
      }
    }
    cells.push(current);

    if (unescapedPipeCount === 0) return null;
    if (trimmed.startsWith("|")) {
      cells.shift();
    }
    if (endedWithUnescapedPipe) {
      cells.pop();
    }
    if (cells.length < 2) return null;
    return cells.map((cell) => cell.trim());
  }

  function isMarkdownTableSeparatorRow(line) {
    const cells = parseMarkdownTableRow(line);
    if (!cells || cells.length < 2) return false;
    return cells.every((cell) => /^:?-{2,}:?$/.test(cell));
  }

  function isMarkdownSummaryRow(cells) {
    if (!cells || cells.length < 2) return false;
    const first = cells[0].replace(/^\*\*|\*\*$/g, "").replace(/^__|__$/g, "").trim();
    if (/^(?:总计|Total)$/i.test(first)) {
      return true;
    }
    return false;
  }

  function trimBlankEdgeLines(text) {
    const lines = String(text ?? "").split("\n");
    let start = 0;
    let end = lines.length - 1;
    while (start <= end && lines[start].trim() === "") start += 1;
    while (end >= start && lines[end].trim() === "") end -= 1;
    return start <= end ? lines.slice(start, end + 1).join("\n") : "";
  }

  function extractRawFromMarkdown(markdown) {
    const normalized = String(markdown ?? "").replace(/\r\n?/g, "\n");

    // 1. Lossless hidden raw comment block (highest priority)
    const rawMatch = normalized.match(/<!--\s*gotoo-calculator-raw\n([\s\S]*?)\n-->/);
    if (rawMatch) {
      return rawMatch[1].replace(/--\u200B>/g, "-->");
    }

    // 2. Fallback Markdown table parser (for externally edited .calc.md without hidden block)
    const lines = normalized.split("\n");
    let firstHeadingLine = null;
    let firstHeadingText = "";
    const tableExprRows = [];
    let foundTable = false;

    for (let i = 0; i < lines.length; i += 1) {
      const line = lines[i];

      if (!foundTable && firstHeadingLine === null) {
        const headingMatch = line.match(/^\s*#\s+(.+?)\s*$/);
        if (headingMatch) {
          firstHeadingText = headingMatch[1].trim();
          firstHeadingLine = `# ${firstHeadingText}`;
          continue;
        }
      }

      if (
        i + 1 < lines.length &&
        parseMarkdownTableRow(line) &&
        isMarkdownTableSeparatorRow(lines[i + 1])
      ) {
        foundTable = true;
        i += 2; // Skip header row and `|---:|---|---:|` separator row
        while (i < lines.length) {
          const rowCells = parseMarkdownTableRow(lines[i]);
          if (!rowCells) {
            i -= 1;
            break;
          }
          if (!isMarkdownTableSeparatorRow(lines[i]) && !isMarkdownSummaryRow(rowCells)) {
            const rawExpr = rowCells[1];
            tableExprRows.push(rawExpr === "———" ? "---" : rawExpr);
          }
          i += 1;
        }
      }
    }

    if (foundTable && tableExprRows.length > 0) {
      const out = [];
      if (firstHeadingLine) {
        const firstRowNormalized = (tableExprRows[0] || "").replace(/^#{1,6}\s*/, "").trim();
        const headingStem = sanitizeFileStem(firstHeadingText);
        const rowStem = sanitizeFileStem(firstRowNormalized);
        const alreadyInFirstRow =
          firstRowNormalized.length > 0 &&
          (firstRowNormalized === firstHeadingText ||
            (headingStem.length > 0 && headingStem === rowStem));
        if (!alreadyInFirstRow) {
          out.push(firstHeadingLine);
        }
      }
      for (let j = 0; j < tableExprRows.length; j += 1) {
        out.push(tableExprRows[j]);
      }
      return out.join("\n");
    }

    // 3. Final fallback: return raw text with leading/trailing blank lines trimmed (never blank if non-empty)
    return trimBlankEdgeLines(normalized);
  }

  return {
    Decimal,
    CalcError,
    evaluateDocument,
    formatDecimal,
    formatSummaryMean,
    suggestFileName,
    exportMarkdown,
    extractRawFromMarkdown,
    i18n,
  };
});
