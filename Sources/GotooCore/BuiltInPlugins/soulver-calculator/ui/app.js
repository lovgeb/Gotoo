(function () {
  "use strict";

  const engine = window.GotooCalcEngine;
  if (!engine) {
    console.error("[com.gotoo.calculator] GotooCalcEngine is not loaded.");
    return;
  }

  const STORAGE_KEYS = {
    draft: "draft",
    lastSaveDirectory: "lastSaveDirectory",
    followActiveDirectory: "followActiveDirectory",
    prefs: "prefs",
  };

  const LOCAL_STORAGE_PREFIX = "gotoo.calc.v1.";

  const els = {
    app: document.getElementById("app"),
    folderPill: document.getElementById("folder-pill"),
    folderName: document.getElementById("folder-name"),
    filenamePreview: document.getElementById("filename-preview"),
    btnChooseFolder: document.getElementById("btn-choose-folder"),
    btnSave: document.getElementById("btn-save"),
    btnMore: document.getElementById("btn-more"),
    toastBar: document.getElementById("toast-bar"),
    toastMessage: document.getElementById("toast-message"),
    toastAction: document.getElementById("toast-action"),
    toastClose: document.getElementById("toast-close"),
    canvasScroll: document.getElementById("canvas-scroll"),
    sheetGrid: document.getElementById("sheet-grid"),
    gutterCol: document.getElementById("gutter-col"),
    editorCol: document.getElementById("editor-col"),
    highlightLayer: document.getElementById("highlight-layer"),
    placeholder: document.getElementById("editor-placeholder"),
    editor: document.getElementById("editor"),
    answerCol: document.getElementById("answer-col"),
    totalCapsule: document.getElementById("total-capsule"),
    totalModeBtn: document.getElementById("total-mode-btn"),
    totalModeLabel: document.getElementById("total-mode-label"),
    totalValueBtn: document.getElementById("total-value-btn"),
    totalValue: document.getElementById("total-value"),
    totalCopiedBadge: document.getElementById("total-copied-badge"),
    totalModeMenu: document.getElementById("total-mode-menu"),
    menuStatSum: document.getElementById("menu-stat-sum"),
    menuStatAvg: document.getElementById("menu-stat-avg"),
    menuStatCount: document.getElementById("menu-stat-count"),
    moreMenu: document.getElementById("more-menu"),
    checkFollowDir: document.getElementById("check-follow-dir"),
    checkGutter: document.getElementById("check-gutter"),
    checkGrouping: document.getElementById("check-grouping"),
  };

  const state = {
    lastDoc: null,
    activeLineIndex: 0,
    isComposing: false,
    isSaving: false,
    widthTier: "medium",
    lastSaveDirectory: null,
    activeWorkspaceDir: null,
    activeWorkspaceName: null,
    followActiveDirectory: true,
    lastClearedDraft: null,
    prefs: {
      showLineNumbers: "auto", // "auto" | "show" | "hide"
      useGrouping: false,
      statMode: "sum", // "sum" | "avg" | "count"
    },
    activePopover: null,
    popoverFocusIndex: -1,
    toastTimer: null,
    toastDuration: 4800,
    toastActionHandler: null,
    draftSaveTimer: null,
    totalCopyTimer: null,
    rowCopyTimers: new Map(),
    lastShortcutStamp: { sig: "", time: 0 },
    syncRafId: 0,
  };

  function getBridge() {
    return typeof window.gotoo === "object" && window.gotoo ? window.gotoo : null;
  }

  // ---- Storage helpers (Bridge + localStorage fallback) ----

  function unwrapStorageValue(raw) {
    if (raw === null || raw === undefined) return null;
    if (typeof raw === "string") return raw;
    if (typeof raw === "object" && "value" in raw) {
      return raw.value === undefined ? null : raw.value;
    }
    return raw;
  }

  async function storageGet(key) {
    const bridge = getBridge();
    if (bridge && bridge.storage && typeof bridge.storage.get === "function") {
      try {
        const res = await bridge.storage.get(key);
        return unwrapStorageValue(res);
      } catch (err) {
        console.warn("[calc] storage.get failed:", key, err);
      }
    }
    try {
      return window.localStorage.getItem(LOCAL_STORAGE_PREFIX + key);
    } catch {
      return null;
    }
  }

  async function storageSet(key, value) {
    const serialized = typeof value === "string" ? value : JSON.stringify(value);
    const bridge = getBridge();
    if (bridge && bridge.storage && typeof bridge.storage.set === "function") {
      try {
        await bridge.storage.set(key, serialized);
        return;
      } catch (err) {
        console.warn("[calc] storage.set failed:", key, err);
      }
    }
    try {
      window.localStorage.setItem(LOCAL_STORAGE_PREFIX + key, serialized);
    } catch {
      // Ignore storage quota errors in standalone preview
    }
  }

  function scheduleDraftSave() {
    if (state.draftSaveTimer) {
      clearTimeout(state.draftSaveTimer);
    }
    state.draftSaveTimer = setTimeout(() => {
      state.draftSaveTimer = null;
      storageSet(STORAGE_KEYS.draft, els.editor.value);
    }, 220);
  }

  function flushDraftSave() {
    if (state.draftSaveTimer) {
      clearTimeout(state.draftSaveTimer);
      state.draftSaveTimer = null;
      storageSet(STORAGE_KEYS.draft, els.editor.value);
    }
  }

  function persistPrefs() {
    storageSet(STORAGE_KEYS.prefs, JSON.stringify(state.prefs));
  }

  // ---- Clipboard & Host Status helpers ----

  async function copyText(text) {
    const str = String(text ?? "");
    const bridge = getBridge();
    if (bridge && bridge.clipboard && typeof bridge.clipboard.writeText === "function") {
      try {
        await bridge.clipboard.writeText(str);
        return true;
      } catch (err) {
        console.warn("[calc] clipboard.writeText failed:", err);
      }
    }
    if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
      try {
        await navigator.clipboard.writeText(str);
        return true;
      } catch {
        // Fallback below
      }
    }
    try {
      const ta = document.createElement("textarea");
      ta.value = str;
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      document.execCommand("copy");
      document.body.removeChild(ta);
      return true;
    } catch {
      return false;
    }
  }

  function notifyHostStatus(message, severity = "info") {
    const bridge = getBridge();
    if (bridge && bridge.ui && typeof bridge.ui.showStatus === "function") {
      Promise.resolve(bridge.ui.showStatus(message, severity)).catch(() => {});
    }
  }

  // ---- Theme Synchronization ----

  function applyTheme(theme) {
    if (!theme || typeof theme !== "object") return;
    const root = document.documentElement;
    const isDark = Boolean(theme.isDark);
    const themeName = isDark ? "dark" : "light";
    const contrastName = theme.isIncreasedContrast ? "high" : "normal";
    const reduceMotionStr = theme.reduceMotion ? "true" : "false";
    root.dataset.theme = themeName;
    root.dataset.gotooTheme = themeName;
    root.dataset.contrast = contrastName;
    root.dataset.gotooContrast = contrastName;
    root.dataset.reduceMotion = reduceMotionStr;
    root.dataset.gotooReduceMotion = reduceMotionStr;

    const colors = theme.colors && typeof theme.colors === "object" ? theme.colors : {};
    const pick = (direct, colorKey) => direct || colors[colorKey] || null;

    const canvasHex = pick(theme.canvasHex, "canvas");
    const surfaceHex = pick(theme.surfaceHex, "surface");
    const surfaceRaisedHex = pick(theme.surfaceRaisedHex, "surfaceRaised");
    const accentHex = pick(theme.accentHex, "accent");
    const inkPrimaryHex = pick(theme.inkPrimaryHex, "inkPrimary");
    const inkSecondaryHex = pick(theme.inkSecondaryHex, "inkSecondary");
    const inkTertiaryHex = pick(theme.inkTertiaryHex, "inkTertiary");
    const borderHex = pick(theme.borderHex, "border");
    const dangerHex = pick(theme.dangerHex, "danger");
    const successHex = pick(theme.successHex, "success");

    if (canvasHex) root.style.setProperty("--gotoo-canvas", canvasHex);
    if (surfaceHex) root.style.setProperty("--gotoo-surface", surfaceHex);
    if (surfaceRaisedHex) root.style.setProperty("--gotoo-surface-raised", surfaceRaisedHex);
    if (accentHex) {
      root.style.setProperty("--gotoo-accent", accentHex);
      root.style.setProperty("--calc-caret", accentHex);
    }
    if (inkPrimaryHex) root.style.setProperty("--gotoo-ink-primary", inkPrimaryHex);
    if (inkSecondaryHex) root.style.setProperty("--gotoo-ink-secondary", inkSecondaryHex);
    if (inkTertiaryHex) root.style.setProperty("--gotoo-ink-tertiary", inkTertiaryHex);
    if (borderHex) root.style.setProperty("--gotoo-border", borderHex);
    if (dangerHex) root.style.setProperty("--gotoo-danger", dangerHex);
    if (successHex) root.style.setProperty("--gotoo-success", successHex);

    if (theme.uiFontFamily) {
      root.style.setProperty("--gotoo-ui-font", theme.uiFontFamily);
    }
    if (theme.monoFontFamily) {
      root.style.setProperty("--gotoo-mono-font", theme.monoFontFamily);
    }
    if (typeof theme.textScale === "number" && Number.isFinite(theme.textScale)) {
      const clamped = Math.max(0.85, Math.min(1.35, theme.textScale));
      root.style.setProperty("--calc-text-scale", String(clamped));
    }

    scheduleRowHeightSync();
  }

  // ---- Path & Folder UI helpers ----

  function basenameOfPath(p) {
    if (!p) return "";
    const trimmed = String(p).replace(/\/+$/, "");
    if (!trimmed) return "/";
    const idx = trimmed.lastIndexOf("/");
    return idx === -1 ? trimmed : trimmed.slice(idx + 1);
  }

  function middleTruncate(str, maxChars = 16) {
    const chars = Array.from(String(str || ""));
    if (chars.length <= maxChars) return str;
    const head = Math.ceil((maxChars - 1) * 0.58);
    const tail = Math.floor((maxChars - 1) * 0.42);
    return `${chars.slice(0, head).join("")}…${chars.slice(chars.length - tail).join("")}`;
  }

  function getResolvedTargetDirectory() {
    if (!state.followActiveDirectory && state.lastSaveDirectory) {
      return {
        path: state.lastSaveDirectory,
        displayName: basenameOfPath(state.lastSaveDirectory) || state.lastSaveDirectory,
        source: "pinned",
      };
    }
    if (state.activeWorkspaceDir) {
      return {
        path: state.activeWorkspaceDir,
        displayName:
          state.activeWorkspaceName ||
          basenameOfPath(state.activeWorkspaceDir) ||
          state.activeWorkspaceDir,
        source: "active",
      };
    }
    if (state.lastSaveDirectory) {
      return {
        path: state.lastSaveDirectory,
        displayName: basenameOfPath(state.lastSaveDirectory) || state.lastSaveDirectory,
        source: "pinned",
      };
    }
    return {
      path: null,
      displayName: "文稿",
      source: "default",
    };
  }

  function updateFolderPillUI() {
    const target = getResolvedTargetDirectory();
    const maxLen = state.widthTier === "compact" ? 10 : state.widthTier === "medium" ? 13 : 18;
    els.folderName.textContent = middleTruncate(target.displayName, maxLen);

    const pathDesc =
      target.path ||
      "~/Documents（默认保存位置）";
    const modeDesc =
      target.source === "active"
        ? "跟随当前中栏目录"
        : target.source === "pinned"
          ? "已固定保存文件夹"
          : "默认文稿目录";
    els.folderPill.title = `保存目录：${pathDesc}\n模式：${modeDesc}\n点击更换保存文件夹 (⇧⌘S)`;

    const followItem = els.moreMenu.querySelector('[data-action="follow-active-dir"]');
    if (followItem) {
      followItem.setAttribute("aria-checked", state.followActiveDirectory ? "true" : "false");
    }
    if (els.checkFollowDir) {
      els.checkFollowDir.textContent = state.followActiveDirectory ? "✓" : "";
    }
  }

  function updateFilenamePreview() {
    if (!state.lastDoc || els.editor.value.trim() === "") {
      els.filenamePreview.textContent = "";
      els.filenamePreview.title = "保存为 Markdown (⌘S)";
      return;
    }
    const name = engine.suggestFileName(state.lastDoc);
    els.filenamePreview.textContent = name;
    els.filenamePreview.title = `智能文件名：${name} (⌘S 保存)`;
  }

  async function refreshActiveWorkspaceDir() {
    const bridge = getBridge();
    if (!bridge || !bridge.workspace || typeof bridge.workspace.getActiveDirectory !== "function") {
      updateFolderPillUI();
      return;
    }
    try {
      const info = await bridge.workspace.getActiveDirectory();
      if (info && typeof info.path === "string" && info.path.trim()) {
        state.activeWorkspaceDir = info.path.trim();
        state.activeWorkspaceName =
          typeof info.name === "string" && info.name.trim()
            ? info.name.trim()
            : basenameOfPath(state.activeWorkspaceDir);
      }
    } catch (err) {
      console.warn("[calc] getActiveDirectory failed:", err);
    }
    updateFolderPillUI();
  }

  // ---- Responsive Tier & Gutter Visibility ----

  function isGutterVisible() {
    if (state.prefs.showLineNumbers === "show") return true;
    if (state.prefs.showLineNumbers === "hide") return false;
    return state.widthTier !== "compact";
  }

  function applyLayoutClasses() {
    const width = els.app.clientWidth || window.innerWidth || 280;
    let tier = "medium";
    if (width >= 340) tier = "wide";
    else if (width < 260) tier = "compact";

    state.widthTier = tier;
    els.app.classList.toggle("tier-wide", tier === "wide");
    els.app.classList.toggle("tier-medium", tier === "medium");
    els.app.classList.toggle("tier-compact", tier === "compact");

    const showGutter = isGutterVisible();
    els.app.classList.toggle("gutter-hidden", !showGutter);

    const gutterItem = els.moreMenu.querySelector('[data-action="toggle-gutter"]');
    if (gutterItem) {
      gutterItem.setAttribute("aria-checked", showGutter ? "true" : "false");
    }
    if (els.checkGutter) {
      els.checkGutter.textContent = showGutter ? "✓" : "";
    }

    const groupItem = els.moreMenu.querySelector('[data-action="toggle-grouping"]');
    if (groupItem) {
      groupItem.setAttribute("aria-checked", state.prefs.useGrouping ? "true" : "false");
    }
    if (els.checkGrouping) {
      els.checkGrouping.textContent = state.prefs.useGrouping ? "✓" : "";
    }

    updateFolderPillUI();
  }

  // ---- Toast Feedback ----

  function hideToast() {
    if (state.toastTimer) {
      clearTimeout(state.toastTimer);
      state.toastTimer = null;
    }
    state.toastActionHandler = null;
    els.toastBar.hidden = true;
    els.toastBar.classList.remove("is-error");
    els.toastAction.hidden = true;
  }

  function showToast(message, options = {}) {
    if (state.toastTimer) {
      clearTimeout(state.toastTimer);
      state.toastTimer = null;
    }
    els.toastMessage.textContent = message;
    els.toastBar.classList.toggle("is-error", Boolean(options.isError));
    if (options.actionLabel && typeof options.onAction === "function") {
      els.toastAction.textContent = options.actionLabel;
      els.toastAction.hidden = false;
      state.toastActionHandler = options.onAction;
    } else {
      els.toastAction.hidden = true;
      state.toastActionHandler = null;
    }
    els.toastBar.hidden = false;

    const duration = typeof options.duration === "number" ? options.duration : 4800;
    state.toastDuration = duration;
    if (duration > 0) {
      state.toastTimer = setTimeout(() => {
        hideToast();
      }, duration);
    }
  }

  // ---- Active Line Tracking ----

  function computeCaretLineIndex() {
    const pos = els.editor.selectionStart || 0;
    const textBefore = els.editor.value.slice(0, pos);
    let count = 0;
    for (let i = 0; i < textBefore.length; i += 1) {
      if (textBefore.charCodeAt(i) === 10) count += 1;
    }
    return count;
  }

  function updateActiveLineHighlight() {
    const newIndex = computeCaretLineIndex();
    if (newIndex === state.activeLineIndex) return;
    const prevGutter = els.gutterCol.children[state.activeLineIndex];
    const prevAnswer = els.answerCol.children[state.activeLineIndex];
    if (prevGutter) prevGutter.classList.remove("is-active");
    if (prevAnswer) prevAnswer.classList.remove("is-active");

    state.activeLineIndex = newIndex;
    const nextGutter = els.gutterCol.children[newIndex];
    const nextAnswer = els.answerCol.children[newIndex];
    if (nextGutter) nextGutter.classList.add("is-active");
    if (nextAnswer) nextAnswer.classList.add("is-active");
  }

  // ---- Sheet Rendering & Pixel-Exact Row Height Synchronization ----

  function syncRowHeights() {
    state.syncRafId = 0;
    const mirrorLines = els.highlightLayer.children;
    const gutterLines = els.gutterCol.children;
    const answerLines = els.answerCol.children;
    const count = mirrorLines.length;

    // Batch read measured heights (avoid read/write interleaving)
    const heights = new Array(count);
    for (let i = 0; i < count; i += 1) {
      heights[i] = mirrorLines[i].getBoundingClientRect().height;
    }
    const answerColWidth = els.answerCol.clientWidth;

    // Batch write synchronized heights
    for (let i = 0; i < count; i += 1) {
      const hStr = `${heights[i]}px`;
      if (gutterLines[i] && gutterLines[i].style.height !== hStr) {
        gutterLines[i].style.height = hStr;
      }
      if (answerLines[i] && answerLines[i].style.height !== hStr) {
        answerLines[i].style.height = hStr;
      }
    }

    // Shrink over-long answers cleanly in narrow panels so values remain readable
    const availAnswerWidth = Math.max(40, answerColWidth - 16);
    for (let i = 0; i < answerLines.length; i += 1) {
      const valSpan = answerLines[i].firstElementChild;
      if (!valSpan || !valSpan.classList.contains("answer-value")) continue;
      valSpan.classList.remove("is-compact-text", "is-tiny-text");
      if (valSpan.scrollWidth > availAnswerWidth + 1) {
        valSpan.classList.add("is-compact-text");
        if (valSpan.scrollWidth > availAnswerWidth + 1) {
          valSpan.classList.add("is-tiny-text");
        }
      }
    }

    // Keep transparent textarea covering the full scrollable sheet height
    const minSheetHeight = els.canvasScroll.clientHeight || 0;
    const contentHeight = els.highlightLayer.offsetHeight || 0;
    const targetHeight = Math.max(minSheetHeight, contentHeight);
    const heightPx = `${targetHeight}px`;
    if (els.editor.style.height !== heightPx) {
      els.editor.style.height = heightPx;
    }
  }

  function scheduleRowHeightSync() {
    if (state.syncRafId) return;
    state.syncRafId = window.requestAnimationFrame(syncRowHeights);
  }

  function updateSummaryCapsule(doc) {
    const { summary } = doc;
    const mode = state.prefs.statMode;

    const labelMap = {
      sum: "总数",
      avg: "均值",
      count: "计数",
    };

    const valueMap = {
      sum: summary.totalFormatted,
      avg: summary.averageFormatted,
      count: `${summary.count}`,
    };

    els.totalModeLabel.textContent = labelMap[mode] || "总数";
    els.totalValue.textContent = valueMap[mode] || summary.totalFormatted;

    els.menuStatSum.textContent = summary.totalFormatted;
    els.menuStatAvg.textContent = summary.averageFormatted;
    els.menuStatCount.textContent = `${summary.count} 项`;

    const tooltip = `总数：${summary.totalFormatted} · 均值：${summary.averageFormatted} · 计数：${summary.count} 项\n点击数值复制 (⌥⌘C)，⇧+点击复制纯数字`;
    els.totalCapsule.title = tooltip;
    els.totalValueBtn.title = tooltip;

    const modeItems = els.totalModeMenu.querySelectorAll("[data-stat-mode]");
    for (let i = 0; i < modeItems.length; i += 1) {
      const item = modeItems[i];
      const active = item.dataset.statMode === mode;
      item.setAttribute("aria-checked", active ? "true" : "false");
      const check = item.querySelector(".menu-check");
      if (check) check.textContent = active ? "✓" : "";
    }
  }

  function renderSheet() {
    for (const timer of state.rowCopyTimers.values()) {
      clearTimeout(timer);
    }
    state.rowCopyTimers.clear();

    const text = els.editor.value;
    const doc = engine.evaluateDocument(text, {
      useGrouping: state.prefs.useGrouping,
    });
    state.lastDoc = doc;
    state.activeLineIndex = computeCaretLineIndex();

    els.placeholder.hidden = text.length > 0;

    const gutterFrag = document.createDocumentFragment();
    const mirrorFrag = document.createDocumentFragment();
    const answerFrag = document.createDocumentFragment();

    for (let i = 0; i < doc.lines.length; i += 1) {
      const line = doc.lines[i];
      const isActive = i === state.activeLineIndex;

      // 1. Gutter cell
      const gutterDiv = document.createElement("div");
      gutterDiv.className = isActive ? "gutter-line is-active" : "gutter-line";
      gutterDiv.textContent = String(line.lineNumber);
      gutterFrag.appendChild(gutterDiv);

      // 2. Highlight mirror line (100% character-exact to editor.value)
      const mirrorDiv = document.createElement("div");
      mirrorDiv.className = "mirror-line";
      if (line.kind === "divider") {
        mirrorDiv.classList.add("is-divider");
      }
      if (line.tokens.length === 0) {
        mirrorDiv.appendChild(document.createElement("br"));
      } else {
        for (let t = 0; t < line.tokens.length; t += 1) {
          const tok = line.tokens[t];
          const span = document.createElement("span");
          span.className = `tok-${tok.type}`;
          span.textContent = tok.text;
          mirrorDiv.appendChild(span);
        }
      }
      mirrorFrag.appendChild(mirrorDiv);

      // 3. Answer cell
      const answerDiv = document.createElement("div");
      answerDiv.className = "answer-line";
      answerDiv.dataset.lineIndex = String(i);
      if (isActive) answerDiv.classList.add("is-active");
      if (line.kind === "variable") answerDiv.classList.add("is-variable");
      if (line.kind === "subtotal") answerDiv.classList.add("is-subtotal");
      if (line.kind === "divider") answerDiv.classList.add("is-divider");

      if (line.error) {
        answerDiv.classList.add("is-error");
        answerDiv.title = line.error.message;
        const errSpan = document.createElement("span");
        errSpan.className = "answer-value";
        errSpan.textContent = line.error.shortLabel;
        answerDiv.appendChild(errSpan);
      } else if (line.formatted) {
        answerDiv.classList.add("is-clickable");
        answerDiv.title = `${line.formatted}\n点击复制 · ⇧+点击复制纯数字 (${line.plainFormatted}) · ⌥+点击插入行引用 ($${line.lineNumber})`;
        const valSpan = document.createElement("span");
        valSpan.className = "answer-value";
        valSpan.textContent = line.formatted;
        answerDiv.appendChild(valSpan);
      }
      answerFrag.appendChild(answerDiv);
    }

    els.gutterCol.replaceChildren(gutterFrag);
    els.highlightLayer.replaceChildren(mirrorFrag);
    els.answerCol.replaceChildren(answerFrag);

    updateSummaryCapsule(doc);
    updateFilenamePreview();

    // Measure synchronously right away to avoid single-frame jump on line wraps
    syncRowHeights();
  }

  // ---- Undo-friendly text insertion & operator beautification ----

  function insertTextUndoFriendly(replacement, replacePrevCount = 0) {
    const editor = els.editor;
    editor.focus();
    const start = editor.selectionStart;
    const end = editor.selectionEnd;
    if (replacePrevCount > 0 && start >= replacePrevCount) {
      editor.setSelectionRange(start - replacePrevCount, end);
    }
    let inserted = false;
    try {
      inserted = document.execCommand("insertText", false, replacement);
    } catch {
      inserted = false;
    }
    if (!inserted) {
      const s = editor.selectionStart;
      const e = editor.selectionEnd;
      editor.setRangeText(replacement, s, e, "end");
      editor.dispatchEvent(new Event("input", { bubbles: true }));
    }
  }

  function isBeautifyContextValid(lineBeforeCaret) {
    const trimmedStart = lineBeforeCaret.trimStart();
    if (trimmedStart.startsWith("#")) return false;
    if (lineBeforeCaret.includes("//")) return false;

    const withoutTrailingSpaces = lineBeforeCaret.replace(/[ \t]+$/, "");
    if (!withoutTrailingSpaces) return false;
    const lastChar = withoutTrailingSpaces[withoutTrailingSpaces.length - 1];
    if (/[0-9)）%％]/.test(lastChar)) return true;

    // Also allow after a lineRef (`$2`, `prev`, `上行`, `上一行`, `第2行`) or defined variable
    if (/(?:\$\d+|prev|上一行|上行|第\s*\d+\s*行|line\s*\d+)$/i.test(withoutTrailingSpaces)) {
      return true;
    }
    if (state.lastDoc) {
      for (let i = 0; i < state.lastDoc.lines.length; i += 1) {
        const ln = state.lastDoc.lines[i];
        if (ln.kind === "variable" && ln.variableName && withoutTrailingSpaces.endsWith(ln.variableName)) {
          return true;
        }
      }
    }
    return false;
  }

  function handleBeforeInput(e) {
    if (state.isComposing || e.isComposing) return;
    if (e.inputType !== "insertText") return;
    const data = e.data;
    if (data !== "*" && data !== "/") return;

    const editor = els.editor;
    const selStart = editor.selectionStart;
    const selEnd = editor.selectionEnd;
    if (selStart !== selEnd) return;

    const value = editor.value;
    const lineStart = value.lastIndexOf("\n", selStart - 1) + 1;
    const lineBeforeCaret = value.slice(lineStart, selStart);

    if (data === "/") {
      // Typing `/` immediately after `÷` turns `÷` back into `//` comment seamlessly
      if (lineBeforeCaret.endsWith("÷")) {
        e.preventDefault();
        insertTextUndoFriendly("//", 1);
        return;
      }
      // Never beautify `//`
      if (lineBeforeCaret.endsWith("/")) return;
      if (isBeautifyContextValid(lineBeforeCaret)) {
        e.preventDefault();
        insertTextUndoFriendly("÷", 0);
      }
      return;
    }

    if (data === "*") {
      if (isBeautifyContextValid(lineBeforeCaret)) {
        e.preventDefault();
        insertTextUndoFriendly("×", 0);
      }
    }
  }

  // ---- Actions ----

  function flashTotalCopied() {
    if (state.totalCopyTimer) {
      clearTimeout(state.totalCopyTimer);
    }
    els.totalCopiedBadge.hidden = false;
    state.totalCopyTimer = setTimeout(() => {
      els.totalCopiedBadge.hidden = true;
      state.totalCopyTimer = null;
    }, 1200);
  }

  function flashRowCopied(lineIndex, originalText) {
    const prevTimer = state.rowCopyTimers.get(lineIndex);
    if (prevTimer) clearTimeout(prevTimer);

    const row = els.answerCol.children[lineIndex];
    if (!row) return;
    const valSpan = row.firstElementChild;
    if (!valSpan) return;

    valSpan.textContent = "已复制";
    valSpan.classList.add("answer-copied");

    const timer = setTimeout(() => {
      state.rowCopyTimers.delete(lineIndex);
      const currentRow = els.answerCol.children[lineIndex];
      if (!currentRow) return;
      const span = currentRow.firstElementChild;
      if (!span) return;
      span.classList.remove("answer-copied");
      const currentLine = state.lastDoc && state.lastDoc.lines[lineIndex];
      span.textContent = currentLine && currentLine.formatted ? currentLine.formatted : originalText;
    }, 1000);
    state.rowCopyTimers.set(lineIndex, timer);
  }

  async function copyCurrentStatistic(plainOnly = false) {
    if (!state.lastDoc) return;
    const { summary } = state.lastDoc;
    const mode = state.prefs.statMode;
    let textToCopy;
    if (mode === "count") {
      textToCopy = String(summary.count);
    } else if (mode === "avg") {
      textToCopy = plainOnly ? summary.averagePlain : summary.averageFormatted;
    } else {
      textToCopy = plainOnly ? summary.totalPlain : summary.totalFormatted;
    }
    const ok = await copyText(textToCopy);
    if (ok) {
      flashTotalCopied();
      notifyHostStatus(`已复制：${textToCopy}`, "info");
    }
  }

  async function copyAllResults() {
    if (!state.lastDoc) return;
    const out = [];
    for (let i = 0; i < state.lastDoc.lines.length; i += 1) {
      const ln = state.lastDoc.lines[i];
      if (ln.formatted) {
        out.push(`${ln.raw} = ${ln.formatted}`);
      } else if (ln.raw.trim()) {
        out.push(ln.raw);
      }
    }
    if (state.lastDoc.summary.count > 0) {
      out.push(`---`);
      out.push(`总计 = ${state.lastDoc.summary.totalFormatted}`);
    }
    const text = out.join("\n");
    if (!text) {
      showToast("暂无可复制的内容");
      return;
    }
    const ok = await copyText(text);
    if (ok) {
      showToast("已复制全部算式与结果");
      notifyHostStatus("已复制全部计算结果", "info");
    }
  }

  function insertLineAtCursor(lineText) {
    const editor = els.editor;
    editor.focus();
    const val = editor.value;
    const pos = editor.selectionEnd;
    const lineStart = val.lastIndexOf("\n", pos - 1) + 1;
    const nextNl = val.indexOf("\n", pos);
    const lineEnd = nextNl === -1 ? val.length : nextNl;
    const currentLineContent = val.slice(lineStart, lineEnd);

    if (currentLineContent.trim() === "") {
      editor.setSelectionRange(lineStart, lineEnd);
      insertTextUndoFriendly(`${lineText}\n`);
    } else {
      editor.setSelectionRange(lineEnd, lineEnd);
      insertTextUndoFriendly(`\n${lineText}\n`);
    }
  }

  function insertLineReference(lineNumber) {
    const editor = els.editor;
    editor.focus();
    const pos = editor.selectionStart;
    const charBefore = pos > 0 ? editor.value[pos - 1] : "";
    const needsSpace = charBefore && !/[\s(\[（+\-×÷*/^=＝]/.test(charBefore);
    insertTextUndoFriendly(`${needsSpace ? " " : ""}$${lineNumber}`);
  }

  function toggleLineNumbers() {
    const currentlyVisible = isGutterVisible();
    state.prefs.showLineNumbers = currentlyVisible ? "hide" : "show";
    persistPrefs();
    applyLayoutClasses();
    scheduleRowHeightSync();
  }

  function toggleGrouping() {
    state.prefs.useGrouping = !state.prefs.useGrouping;
    persistPrefs();
    applyLayoutClasses();
    renderSheet();
  }

  function clearNotebook() {
    const current = els.editor.value;
    if (!current) {
      els.editor.focus();
      return;
    }
    state.lastClearedDraft = current;
    els.editor.focus();
    els.editor.setSelectionRange(0, current.length);
    insertTextUndoFriendly("");
    storageSet(STORAGE_KEYS.draft, "");

    showToast("已清空计算笔记", {
      actionLabel: "撤销",
      duration: 6000,
      onAction: () => {
        if (state.lastClearedDraft !== null) {
          const restore = state.lastClearedDraft;
          state.lastClearedDraft = null;
          els.editor.focus();
          els.editor.setSelectionRange(0, els.editor.value.length);
          insertTextUndoFriendly(restore);
          hideToast();
        }
      },
    });
  }

  async function chooseFolder({ saveAfter = false } = {}) {
    const bridge = getBridge();
    if (!bridge || !bridge.workspace || typeof bridge.workspace.chooseFolder !== "function") {
      showToast("当前处于独立预览模式，请在 Gotoo 中选择保存目录", { isError: true });
      return false;
    }
    const target = getResolvedTargetDirectory();
    try {
      const res = await bridge.workspace.chooseFolder({
        defaultPath: target.path || undefined,
        title: saveAfter ? "选择计算记录保存文件夹" : "更改默认保存文件夹",
      });
      if (!res || res.cancelled || !res.path) {
        return false;
      }
      state.lastSaveDirectory = res.path;
      state.followActiveDirectory = false;
      await storageSet(STORAGE_KEYS.lastSaveDirectory, res.path);
      await storageSet(STORAGE_KEYS.followActiveDirectory, "false");
      updateFolderPillUI();

      if (saveAfter) {
        await saveCurrentDocument();
      } else {
        showToast(`保存目录已设为「${basenameOfPath(res.path) || res.path}」`);
      }
      return true;
    } catch (err) {
      const msg = err && err.message ? err.message : "选择文件夹失败";
      showToast(msg, { isError: true });
      notifyHostStatus(msg, "error");
      return false;
    }
  }

  async function saveCurrentDocument() {
    if (state.isSaving) return;
    const rawText = els.editor.value;
    if (rawText.trim() === "") {
      showToast("内容为空，请先输入计算内容");
      els.editor.focus();
      return;
    }

    const doc =
      state.lastDoc ||
      engine.evaluateDocument(rawText, { useGrouping: state.prefs.useGrouping });
    const now = new Date();
    const suggestedFileName = engine.suggestFileName(doc, now);
    const content = engine.exportMarkdown(rawText, doc, {
      useGrouping: state.prefs.useGrouping,
      fileName: suggestedFileName,
      now,
    });

    const bridge = getBridge();
    if (!bridge || !bridge.workspace || typeof bridge.workspace.saveFile !== "function") {
      // Graceful browser standalone fallback: download .md file
      const blob = new Blob([content], { type: "text/markdown;charset=utf-8" });
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = suggestedFileName;
      a.click();
      URL.revokeObjectURL(url);
      showToast(`已导出「${suggestedFileName}」`);
      return;
    }

    state.isSaving = true;
    els.btnSave.classList.add("is-saving");

    try {
      if (state.followActiveDirectory) {
        await refreshActiveWorkspaceDir();
      }
      const target = getResolvedTargetDirectory();
      const payload = {
        suggestedFileName,
        content,
        conflictPolicy: "rename",
        revealInMiddlePane: true,
      };
      if (target.path) {
        payload.directory = target.path;
      }

      const res = await bridge.workspace.saveFile(payload);
      if (res && res.saved) {
        const savedName = res.fileName || suggestedFileName;
        const savedPath = res.path;
        const renameNote = res.renamedFromConflict ? "（自动防重命名）" : "";
        const msg = `已保存「${savedName}」${renameNote}`;
        notifyHostStatus(`${msg}并在中栏定位`, "success");
        showToast(msg, {
          actionLabel: savedPath ? "在中栏定位" : undefined,
          duration: 6000,
          onAction: savedPath
            ? () => {
                if (bridge.workspace && typeof bridge.workspace.revealInGotoo === "function") {
                  Promise.resolve(bridge.workspace.revealInGotoo(savedPath)).catch(() => {});
                }
              }
            : undefined,
        });
      } else {
        showToast("保存未完成，请重试", { isError: true });
      }
    } catch (err) {
      const msg = err && err.message ? err.message : "保存文件失败";
      showToast(`保存失败：${msg}`, { isError: true });
      notifyHostStatus(`保存失败：${msg}`, "error");
    } finally {
      state.isSaving = false;
      els.btnSave.classList.remove("is-saving");
    }
  }

  // ---- Popover Menus & Keyboard Navigation ----

  function closePopovers() {
    if (!state.activePopover) return;
    if (state.activePopover === "more") {
      els.moreMenu.hidden = true;
      els.btnMore.setAttribute("aria-expanded", "false");
    } else if (state.activePopover === "total") {
      els.totalModeMenu.hidden = true;
      els.totalModeBtn.setAttribute("aria-expanded", "false");
    }
    clearPopoverFocus();
    state.activePopover = null;
  }

  function clearPopoverFocus() {
    const focused = document.querySelectorAll(".popover-menu .menu-item.is-focused");
    for (let i = 0; i < focused.length; i += 1) {
      focused[i].classList.remove("is-focused");
    }
    state.popoverFocusIndex = -1;
  }

  function getActivePopoverItems() {
    const container =
      state.activePopover === "more"
        ? els.moreMenu
        : state.activePopover === "total"
          ? els.totalModeMenu
          : null;
    if (!container) return [];
    return Array.from(container.querySelectorAll(".menu-item"));
  }

  function movePopoverFocus(delta) {
    const items = getActivePopoverItems();
    if (items.length === 0) return;
    const prevIndex = state.popoverFocusIndex;
    clearPopoverFocus();
    if (prevIndex < 0) {
      state.popoverFocusIndex = delta > 0 ? 0 : items.length - 1;
    } else {
      state.popoverFocusIndex = (prevIndex + delta + items.length) % items.length;
    }
    items[state.popoverFocusIndex].classList.add("is-focused");
    items[state.popoverFocusIndex].focus();
  }

  function togglePopover(kind) {
    if (state.activePopover === kind) {
      closePopovers();
      return;
    }
    closePopovers();
    state.activePopover = kind;
    state.popoverFocusIndex = -1;
    if (kind === "more") {
      els.moreMenu.hidden = false;
      els.btnMore.setAttribute("aria-expanded", "true");
    } else if (kind === "total") {
      els.totalModeMenu.hidden = false;
      els.totalModeBtn.setAttribute("aria-expanded", "true");
    }
  }

  function handleMoreMenuAction(action) {
    closePopovers();
    switch (action) {
      case "follow-active-dir":
        state.followActiveDirectory = !state.followActiveDirectory;
        storageSet(
          STORAGE_KEYS.followActiveDirectory,
          state.followActiveDirectory ? "true" : "false"
        );
        if (state.followActiveDirectory) {
          refreshActiveWorkspaceDir();
        } else {
          updateFolderPillUI();
        }
        break;
      case "choose-folder":
        chooseFolder({ saveAfter: els.editor.value.trim().length > 0 });
        break;
      case "insert-subtotal":
        insertLineAtCursor("小计");
        break;
      case "insert-divider":
        insertLineAtCursor("---");
        break;
      case "copy-total":
        copyCurrentStatistic(false);
        break;
      case "copy-all":
        copyAllResults();
        break;
      case "toggle-gutter":
        toggleLineNumbers();
        break;
      case "toggle-grouping":
        toggleGrouping();
        break;
      case "clear-all":
        clearNotebook();
        break;
      default:
        break;
    }
  }

  // ---- Dual-Channel Shortcut Dispatch (`keydown` + `gotoo-shortcut`) ----

  function handleShortcutDetail(detail) {
    if (!detail || !detail.metaKey || detail.ctrlKey) return false;
    let key = String(detail.key || "").toLowerCase();
    const code = String(detail.code || "");
    if (/^Key[A-Z]$/.test(code)) {
      key = code.slice(3).toLowerCase();
    }
    const shift = Boolean(detail.shiftKey);
    const alt = Boolean(detail.altKey);

    const sig = `${key}|${shift ? "S" : ""}|${alt ? "A" : ""}`;
    const now = Date.now();
    if (state.lastShortcutStamp.sig === sig && now - state.lastShortcutStamp.time < 45) {
      return true;
    }

    let matched = false;
    if (key === "s" && !alt && !shift) {
      matched = true;
      closePopovers();
      saveCurrentDocument();
    } else if (key === "s" && !alt && shift) {
      matched = true;
      closePopovers();
      chooseFolder({ saveAfter: els.editor.value.trim().length > 0 });
    } else if (key === "n" && !alt && !shift) {
      matched = true;
      closePopovers();
      clearNotebook();
    } else if (key === "c" && alt && !shift) {
      matched = true;
      closePopovers();
      copyCurrentStatistic(false);
    } else if (key === "t" && !alt && !shift) {
      matched = true;
      closePopovers();
      insertLineAtCursor("小计");
    } else if (key === "l" && alt && !shift) {
      matched = true;
      closePopovers();
      toggleLineNumbers();
    }

    if (matched) {
      state.lastShortcutStamp = { sig, time: now };
    }
    return matched;
  }

  function bindEvents() {
    // Editor input & composition
    els.editor.addEventListener("compositionstart", () => {
      state.isComposing = true;
    });
    els.editor.addEventListener("compositionend", () => {
      state.isComposing = false;
      renderSheet();
      scheduleDraftSave();
    });
    els.editor.addEventListener("beforeinput", handleBeforeInput);
    els.editor.addEventListener("input", () => {
      renderSheet();
      scheduleDraftSave();
    });

    // Caret / active row tracking
    ["click", "keyup", "select", "focus"].forEach((evt) => {
      els.editor.addEventListener(evt, updateActiveLineHighlight);
    });

    // Clicking empty canvas space focuses editor cleanly
    els.canvasScroll.addEventListener("mousedown", (e) => {
      if (e.target === els.canvasScroll || e.target === els.sheetGrid || e.target === els.gutterCol) {
        e.preventDefault();
        els.editor.focus();
      }
    });

    // Right column click: Copy / Shift+Click raw / Option+Click insert $N
    els.answerCol.addEventListener("click", async (e) => {
      const row = e.target.closest(".answer-line");
      if (!row || !row.classList.contains("is-clickable")) return;
      const idx = parseInt(row.dataset.lineIndex || "-1", 10);
      if (idx < 0 || !state.lastDoc || !state.lastDoc.lines[idx]) return;
      const line = state.lastDoc.lines[idx];

      if (e.altKey) {
        insertLineReference(line.lineNumber);
        return;
      }

      const toCopy = e.shiftKey ? line.plainFormatted : line.formatted;
      const ok = await copyText(toCopy);
      if (ok) {
        flashRowCopied(idx, line.formatted);
        notifyHostStatus(`已复制第 ${line.lineNumber} 行结果：${toCopy}`, "info");
      }
    });

    // Toolbar buttons
    els.folderPill.addEventListener("click", () => {
      closePopovers();
      chooseFolder({ saveAfter: false });
    });
    els.btnChooseFolder.addEventListener("click", () => {
      closePopovers();
      chooseFolder({ saveAfter: els.editor.value.trim().length > 0 });
    });
    els.btnSave.addEventListener("click", () => {
      closePopovers();
      saveCurrentDocument();
    });
    els.btnMore.addEventListener("click", (e) => {
      e.stopPropagation();
      togglePopover("more");
    });

    // Toast actions (pause auto-dismiss on hover so action links are easy to click)
    els.toastAction.addEventListener("click", () => {
      if (typeof state.toastActionHandler === "function") {
        state.toastActionHandler();
      }
    });
    els.toastClose.addEventListener("click", hideToast);
    els.toastBar.addEventListener("mouseenter", () => {
      if (state.toastTimer) {
        clearTimeout(state.toastTimer);
        state.toastTimer = null;
      }
    });
    els.toastBar.addEventListener("mouseleave", () => {
      if (!els.toastBar.hidden && state.toastDuration > 0 && !state.toastTimer) {
        state.toastTimer = setTimeout(() => {
          hideToast();
        }, Math.min(2500, state.toastDuration));
      }
    });

    // Floating total capsule
    els.totalModeBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      togglePopover("total");
    });
    els.totalValueBtn.addEventListener("click", (e) => {
      closePopovers();
      copyCurrentStatistic(Boolean(e.shiftKey));
    });

    // Popover item clicks
    els.totalModeMenu.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-stat-mode]");
      if (!btn) return;
      state.prefs.statMode = btn.dataset.statMode;
      persistPrefs();
      if (state.lastDoc) {
        updateSummaryCapsule(state.lastDoc);
      }
      closePopovers();
    });

    els.moreMenu.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-action]");
      if (!btn) return;
      handleMoreMenuAction(btn.dataset.action);
    });

    // Outside click dismisses popovers
    document.addEventListener("mousedown", (e) => {
      if (!state.activePopover) return;
      if (
        els.moreMenu.contains(e.target) ||
        els.totalModeMenu.contains(e.target) ||
        els.btnMore.contains(e.target) ||
        els.totalModeBtn.contains(e.target)
      ) {
        return;
      }
      closePopovers();
    });

    // Keyboard shortcuts (local keydown + popover navigation)
    window.addEventListener("keydown", (e) => {
      if (state.activePopover) {
        if (e.key === "Escape") {
          e.preventDefault();
          closePopovers();
          els.editor.focus();
          return;
        }
        if (e.key === "ArrowDown") {
          e.preventDefault();
          movePopoverFocus(1);
          return;
        }
        if (e.key === "ArrowUp") {
          e.preventDefault();
          movePopoverFocus(-1);
          return;
        }
        if (e.key === "Enter" && state.popoverFocusIndex >= 0) {
          e.preventDefault();
          const items = getActivePopoverItems();
          if (items[state.popoverFocusIndex]) {
            items[state.popoverFocusIndex].click();
          }
          return;
        }
      }

      if (handleShortcutDetail(e)) {
        e.preventDefault();
        e.stopPropagation();
      }
    });

    // Host-forwarded shortcuts from PluginWebViewHost.performKeyEquivalent
    window.addEventListener("gotoo-shortcut", (e) => {
      if (e && e.detail) {
        handleShortcutDetail(e.detail);
      }
    });

    // Flush unsaved draft on hide/unload
    window.addEventListener("pagehide", flushDraftSave);
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "hidden") {
        flushDraftSave();
      } else {
        if (state.followActiveDirectory) {
          refreshActiveWorkspaceDir();
        }
      }
    });

    // Host-dispatched visibility sync from PluginWebViewHost.setPanelVisible
    window.addEventListener("gotoo-visibility", (e) => {
      const visible = Boolean(e && e.detail && e.detail.visible);
      if (!visible) {
        flushDraftSave();
      } else {
        if (state.followActiveDirectory) {
          refreshActiveWorkspaceDir();
        }
        applyLayoutClasses();
        scheduleRowHeightSync();
      }
    });

    // Responsive ResizeObserver for split-pane drag & wrapped line height sync
    if (typeof ResizeObserver === "function") {
      const ro = new ResizeObserver(() => {
        applyLayoutClasses();
        scheduleRowHeightSync();
      });
      ro.observe(els.app);
      ro.observe(els.editorCol);
      ro.observe(els.canvasScroll);
    } else {
      window.addEventListener("resize", () => {
        applyLayoutClasses();
        scheduleRowHeightSync();
      });
    }
  }

  async function bootstrap() {
    bindEvents();
    applyLayoutClasses();

    const bridge = getBridge();

    // 1. Connect theme bridge
    if (bridge && bridge.theme) {
      if (typeof bridge.theme.getCurrent === "function") {
        try {
          const currentTheme = await bridge.theme.getCurrent();
          applyTheme(currentTheme);
        } catch (err) {
          console.warn("[calc] theme.getCurrent failed:", err);
        }
      }
      if (typeof bridge.theme.onChange === "function") {
        try {
          bridge.theme.onChange((nextTheme) => {
            applyTheme(nextTheme);
          });
        } catch (err) {
          console.warn("[calc] theme.onChange failed:", err);
        }
      }
    }

    // 2. Restore saved draft, save folder & preferences
    const [savedDraft, savedDir, savedFollow, savedPrefs] = await Promise.all([
      storageGet(STORAGE_KEYS.draft),
      storageGet(STORAGE_KEYS.lastSaveDirectory),
      storageGet(STORAGE_KEYS.followActiveDirectory),
      storageGet(STORAGE_KEYS.prefs),
    ]);

    if (typeof savedDraft === "string") {
      els.editor.value = savedDraft;
    }

    if (typeof savedDir === "string" && savedDir.trim()) {
      state.lastSaveDirectory = savedDir.trim();
    }

    if (savedFollow === "false" || savedFollow === false) {
      state.followActiveDirectory = false;
    } else if (savedFollow === "true" || savedFollow === true) {
      state.followActiveDirectory = true;
    } else if (state.lastSaveDirectory) {
      // Priority per spec: memorized directory > active directory > ~/Documents
      state.followActiveDirectory = false;
    }

    if (savedPrefs) {
      try {
        const parsed = typeof savedPrefs === "string" ? JSON.parse(savedPrefs) : savedPrefs;
        if (parsed && typeof parsed === "object") {
          if (
            parsed.showLineNumbers === "auto" ||
            parsed.showLineNumbers === "show" ||
            parsed.showLineNumbers === "hide"
          ) {
            state.prefs.showLineNumbers = parsed.showLineNumbers;
          }
          if (typeof parsed.useGrouping === "boolean") {
            state.prefs.useGrouping = parsed.useGrouping;
          }
          if (
            parsed.statMode === "sum" ||
            parsed.statMode === "avg" ||
            parsed.statMode === "count"
          ) {
            state.prefs.statMode = parsed.statMode;
          }
        }
      } catch {
        // Ignore malformed prefs
      }
    }

    // 3. Connect workspace active directory & selection observer
    await refreshActiveWorkspaceDir();
    if (bridge && bridge.workspace && typeof bridge.workspace.onSelectionChange === "function") {
      try {
        bridge.workspace.onSelectionChange((payload) => {
          if (!payload || typeof payload !== "object") return;
          const activeDir = payload.activeDirectory;
          if (typeof activeDir === "string" && activeDir.trim()) {
            state.activeWorkspaceDir = activeDir.trim();
            state.activeWorkspaceName = basenameOfPath(state.activeWorkspaceDir);
            updateFolderPillUI();
          } else if (activeDir && typeof activeDir.path === "string" && activeDir.path.trim()) {
            state.activeWorkspaceDir = activeDir.path.trim();
            state.activeWorkspaceName = activeDir.name || basenameOfPath(state.activeWorkspaceDir);
            updateFolderPillUI();
          }
        });
      } catch (err) {
        console.warn("[calc] workspace.onSelectionChange failed:", err);
      }
    }

    applyLayoutClasses();
    renderSheet();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", bootstrap, { once: true });
  } else {
    bootstrap();
  }
})();
