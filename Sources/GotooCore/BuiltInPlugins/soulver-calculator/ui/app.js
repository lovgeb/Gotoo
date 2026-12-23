(function () {
  "use strict";

  const engine = window.GotooCalcEngine;
  if (!engine) {
    console.error("[com.gotoo.calculator] GotooCalcEngine is not loaded.");
    return;
  }

  const i18n = window.GotooCalcI18n || engine.i18n || null;
  let runtimeLocaleOverride = null;

  function normalizeLocale(raw) {
    if (i18n && typeof i18n.normalizeLocale === "function") {
      return i18n.normalizeLocale(raw);
    }
    if (typeof raw !== "string") return null;
    const cleaned = raw.trim().replace(/_/g, "-").toLowerCase();
    if (!cleaned) return null;
    if (cleaned === "zh" || cleaned.startsWith("zh-")) return "zh-Hans";
    if (cleaned === "en" || cleaned.startsWith("en-")) return "en";
    return null;
  }

  function getActiveLocale() {
    if (runtimeLocaleOverride) return runtimeLocaleOverride;
    const bridge = getBridge();
    if (bridge && typeof bridge.locale === "string") {
      const fromBridge = normalizeLocale(bridge.locale);
      if (fromBridge) return fromBridge;
    }
    const rootEl = document && document.documentElement;
    if (rootEl) {
      const fromData = normalizeLocale(rootEl.dataset && rootEl.dataset.gotooLocale);
      if (fromData) return fromData;
      const fromLang = normalizeLocale(rootEl.lang);
      if (fromLang) return fromLang;
    }
    if (typeof navigator === "object" && navigator && typeof navigator.language === "string") {
      const fromNav = normalizeLocale(navigator.language);
      if (fromNav) return fromNav;
    }
    return "zh-Hans";
  }

  function t(key, params) {
    if (i18n && typeof i18n.t === "function") {
      return i18n.t(key, params, getActiveLocale());
    }
    return key;
  }

  function applyLocale(nextLocale) {
    if (nextLocale !== undefined && nextLocale !== null) {
      const normalized = normalizeLocale(nextLocale);
      if (normalized) {
        runtimeLocaleOverride = normalized;
        if (i18n && typeof i18n.setLocale === "function") {
          i18n.setLocale(normalized);
        }
      }
    }
    const active = getActiveLocale();
    if (document && document.documentElement) {
      document.documentElement.lang = active;
      if (document.documentElement.dataset) {
        document.documentElement.dataset.gotooLocale = active;
      }
    }
    if (i18n && typeof i18n.applyDOMTranslations === "function") {
      i18n.applyDOMTranslations(document, active);
    }
    updateDocumentModeUI();
    if (state.lastDoc) {
      renderSheet();
    }
  }

  const STORAGE_KEYS = {
    draft: "draft",
    boundDirtyDrafts: "boundDirtyDrafts",
    lastSaveDirectory: "lastSaveDirectory",
    followActiveDirectory: "followActiveDirectory",
    prefs: "prefs",
  };

  const MAX_BOUND_DIRTY_STORAGE_BYTES = Math.floor(2.5 * 1024 * 1024);

  const LOCAL_STORAGE_PREFIX = "gotoo.calc.v1.";

  const els = {
    app: document.getElementById("app"),
    folderPill: document.getElementById("folder-pill"),
    folderName: document.getElementById("folder-name"),
    filenamePreview: document.getElementById("filename-preview"),
    filePill: document.getElementById("file-pill"),
    filePillName: document.getElementById("file-pill-name"),
    fileDirtyDot: document.getElementById("file-dirty-dot"),
    fileReadonlyIcon: document.getElementById("file-readonly-icon"),
    fileReadonlyTag: document.getElementById("file-readonly-tag"),
    btnChooseFolder: document.getElementById("btn-choose-folder"),
    btnSave: document.getElementById("btn-save"),
    btnMore: document.getElementById("btn-more"),
    statusBanner: document.getElementById("status-banner"),
    statusBannerTitle: document.getElementById("status-banner-title"),
    statusBannerDetail: document.getElementById("status-banner-detail"),
    statusBannerActions: document.getElementById("status-banner-actions"),
    statusBannerClose: document.getElementById("status-banner-close"),
    toastBar: document.getElementById("toast-bar"),
    toastMessage: document.getElementById("toast-message"),
    toastAction: document.getElementById("toast-action"),
    toastClose: document.getElementById("toast-close"),
    calcSrStatus: document.getElementById("calc-sr-status"),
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
    totalModeSymbol: document.getElementById("total-mode-symbol"),
    totalModeLabel: document.getElementById("total-mode-label"),
    totalValueBtn: document.getElementById("total-value-btn"),
    totalValue: document.getElementById("total-value"),
    totalCopiedBadge: document.getElementById("total-copied-badge"),
    totalModeMenu: document.getElementById("total-mode-menu"),
    menuStatSum: document.getElementById("menu-stat-sum"),
    menuStatAvg: document.getElementById("menu-stat-avg"),
    menuStatCount: document.getElementById("menu-stat-count"),
    moreMenu: document.getElementById("more-menu"),
    menuItemFollowDir: document.getElementById("menu-item-follow-dir"),
    menuItemRevealFile: document.getElementById("menu-item-reveal-file"),
    menuItemSaveAs: document.getElementById("menu-item-save-as"),
    menuItemRevertSaved: document.getElementById("menu-item-revert-saved"),
    menuItemRestoreDraft: document.getElementById("menu-item-restore-draft"),
    menuItemClearAll: document.getElementById("menu-item-clear-all"),
    labelClearAll: document.getElementById("label-clear-all"),
    checkFollowDir: document.getElementById("check-follow-dir"),
    checkGutter: document.getElementById("check-gutter"),
    checkGrouping: document.getElementById("check-grouping"),
  };

  const state = {
    lastDoc: null,
    lastRenderedLocale: null,
    activeLineIndex: 0,
    isComposing: false,
    isSaving: false,
    pendingSave: null,
    widthTier: "medium",
    lastSaveDirectory: null,
    activeWorkspaceDir: null,
    activeWorkspaceName: null,
    followActiveDirectory: true,
    boundFile: null, // null | { path, fileName, directory, readOnly, modifiedAt, contentHash }
    lastSavedContent: null,
    lastSavedRawText: null,
    isDirty: false,
    dirtyBuffersByPath: new Map(),
    externalDiskSnapshot: null,
    activeBanner: null, // null | { kind: "recovery" | "conflict", path }
    lastReportedDirtySig: "",
    hasStoredDraft: false,
    lastDraftSnapshot: "",
    lastClearedState: null,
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
    toastHovered: false,
    toastFocused: false,
    draftSaveTimer: null,
    boundDirtySaveTimer: null,
    totalCopyTimer: null,
    srStatusTimer: null,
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

  async function storageRemove(key) {
    const bridge = getBridge();
    if (bridge && bridge.storage && typeof bridge.storage.remove === "function") {
      try {
        await bridge.storage.remove(key);
        return;
      } catch (err) {
        console.warn("[calc] storage.remove failed:", key, err);
      }
    }
    try {
      window.localStorage.removeItem(LOCAL_STORAGE_PREFIX + key);
    } catch {
      // Ignore storage errors in standalone preview
    }
  }

  function utf8ByteLength(str) {
    if (typeof TextEncoder === "function") {
      return new TextEncoder().encode(str).length;
    }
    return unescape(encodeURIComponent(str)).length;
  }

  function buildPersistedBoundDirtyDraftsJSON() {
    const entries = [];
    for (const [filePath, entry] of state.dirtyBuffersByPath.entries()) {
      if (!filePath || !entry || typeof entry.rawText !== "string") continue;
      entries.push({
        path: filePath,
        record: {
          rawText: entry.rawText,
          baseModifiedAt: entry.baseModifiedAt ?? null,
          baseContentHash: entry.baseContentHash ?? null,
          fileName: entry.fileName || basenameOfPath(filePath),
          updatedAt: typeof entry.updatedAt === "number" ? entry.updatedAt : Date.now(),
        },
      });
    }
    if (entries.length === 0) {
      return null;
    }

    const activePath = state.boundFile ? state.boundFile.path : null;
    entries.sort((a, b) => {
      if (a.path === activePath) return -1;
      if (b.path === activePath) return 1;
      return b.record.updatedAt - a.record.updatedAt;
    });

    const payload = {};
    for (let i = 0; i < entries.length; i += 1) {
      const candidate = entries[i];
      payload[candidate.path] = candidate.record;
      const serialized = JSON.stringify(payload);
      if (utf8ByteLength(serialized) > MAX_BOUND_DIRTY_STORAGE_BYTES) {
        delete payload[candidate.path];
      }
    }

    if (Object.keys(payload).length === 0) {
      return null;
    }
    return JSON.stringify(payload);
  }

  async function persistBoundDirtyDrafts() {
    const serialized = buildPersistedBoundDirtyDraftsJSON();
    if (serialized === null) {
      await storageRemove(STORAGE_KEYS.boundDirtyDrafts);
      return;
    }
    await storageSet(STORAGE_KEYS.boundDirtyDrafts, serialized);
  }

  function scheduleBoundDirtyDraftsSave() {
    if (state.boundDirtySaveTimer) {
      clearTimeout(state.boundDirtySaveTimer);
    }
    state.boundDirtySaveTimer = setTimeout(() => {
      state.boundDirtySaveTimer = null;
      persistBoundDirtyDrafts();
    }, 220);
  }

  function flushBoundDirtyDrafts({ force = false } = {}) {
    const hadTimer = Boolean(state.boundDirtySaveTimer);
    if (state.boundDirtySaveTimer) {
      clearTimeout(state.boundDirtySaveTimer);
      state.boundDirtySaveTimer = null;
    }
    if (state.boundFile && (state.isDirty || els.editor.value !== state.lastSavedRawText)) {
      state.dirtyBuffersByPath.set(state.boundFile.path, {
        rawText: els.editor.value,
        baseModifiedAt: state.boundFile.modifiedAt ?? null,
        baseContentHash: state.boundFile.contentHash ?? null,
        lastSavedContent: state.lastSavedContent,
        lastSavedRawText: state.lastSavedRawText,
        fileName: state.boundFile.fileName,
        updatedAt: Date.now(),
        restoredFromStorage: false,
      });
    }
    if (hadTimer || force || state.dirtyBuffersByPath.size > 0) {
      return persistBoundDirtyDrafts();
    }
    return Promise.resolve();
  }

  function reportDirtyStateToHost(force = false) {
    const dirtyFiles = [];
    const seen = new Set();
    if (state.boundFile && state.isDirty) {
      const name = state.boundFile.fileName || basenameOfPath(state.boundFile.path);
      if (name && !seen.has(name)) {
        seen.add(name);
        dirtyFiles.push(name);
      }
    }
    for (const [filePath, entry] of state.dirtyBuffersByPath.entries()) {
      if (!entry || typeof entry.rawText !== "string") continue;
      const name = entry.fileName || basenameOfPath(filePath);
      if (name && !seen.has(name)) {
        seen.add(name);
        dirtyFiles.push(name);
      }
    }
    const isDirty = dirtyFiles.length > 0;
    const payload = {
      isDirty,
      dirtyFiles,
      activeFilePath: state.boundFile ? state.boundFile.path : null,
      activeFileName: state.boundFile ? state.boundFile.fileName : null,
    };
    const sig = JSON.stringify(payload);
    if (!force && sig === state.lastReportedDirtySig) {
      return;
    }
    state.lastReportedDirtySig = sig;
    const bridge = getBridge();
    if (bridge && bridge.workspace && typeof bridge.workspace.setDirtyState === "function") {
      Promise.resolve(bridge.workspace.setDirtyState(payload)).catch(() => {});
    }
  }

  function scheduleDraftSave() {
    if (state.boundFile) return;
    if (state.draftSaveTimer) {
      clearTimeout(state.draftSaveTimer);
    }
    state.draftSaveTimer = setTimeout(() => {
      state.draftSaveTimer = null;
      if (state.boundFile) return;
      const draftVal = els.editor.value;
      state.lastDraftSnapshot = draftVal;
      state.hasStoredDraft = draftVal.trim().length > 0;
      storageSet(STORAGE_KEYS.draft, draftVal);
    }, 220);
  }

  function flushDraftSave({ force = false } = {}) {
    if (state.boundFile && !force) return;
    const hadTimer = Boolean(state.draftSaveTimer);
    if (state.draftSaveTimer) {
      clearTimeout(state.draftSaveTimer);
      state.draftSaveTimer = null;
    }
    if (hadTimer || force) {
      const draftVal = els.editor.value;
      state.lastDraftSnapshot = draftVal;
      state.hasStoredDraft = draftVal.trim().length > 0;
      storageSet(STORAGE_KEYS.draft, draftVal);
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
    const accentForegroundHex = pick(theme.accentForegroundHex, "accentForeground");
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
    if (accentForegroundHex) {
      root.style.setProperty("--gotoo-accent-foreground", accentForegroundHex);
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
      const clamped = Math.max(0.85, Math.min(2.0, theme.textScale));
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

  function dirnameOfPath(p) {
    if (!p) return "";
    const trimmed = String(p).replace(/\/+$/, "");
    const idx = trimmed.lastIndexOf("/");
    if (idx < 0) return "";
    return idx === 0 ? "/" : trimmed.slice(0, idx);
  }

  function middleTruncate(str, maxChars = 16) {
    const chars = Array.from(String(str || ""));
    if (chars.length <= maxChars) return str;
    const head = Math.ceil((maxChars - 1) * 0.58);
    const tail = Math.floor((maxChars - 1) * 0.42);
    return `${chars.slice(0, head).join("")}…${chars.slice(chars.length - tail).join("")}`;
  }

  function middleTruncateFileName(fileName, maxChars = 20) {
    const str = String(fileName || "");
    const chars = Array.from(str);
    if (chars.length <= maxChars) return str;
    const suffixMatch = str.match(/(\.calc\.md|\.md)$/i);
    if (suffixMatch && maxChars >= suffixMatch[1].length + 4) {
      const suffix = suffixMatch[1];
      const stemChars = Array.from(str.slice(0, str.length - suffix.length));
      const budget = maxChars - suffix.length - 1;
      if (budget >= 2) {
        return `${stemChars.slice(0, budget).join("")}…${suffix}`;
      }
    }
    return middleTruncate(str, maxChars);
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
      displayName: t("toolbar.folderPill.defaultName"),
      source: "default",
    };
  }

  function updateFolderPillUI() {
    const target = getResolvedTargetDirectory();
    const maxLen = state.widthTier === "compact" ? 10 : state.widthTier === "medium" ? 13 : 18;
    const visibleName = middleTruncate(target.displayName, maxLen);
    els.folderName.textContent = visibleName;

    const pathDesc = target.path || t("toolbar.folderPill.defaultPath");
    const modeDesc =
      target.source === "active"
        ? t("toolbar.folderPill.mode.active")
        : target.source === "pinned"
          ? t("toolbar.folderPill.mode.pinned")
          : t("toolbar.folderPill.mode.default");
    els.folderPill.title = t("toolbar.folderPill.tooltip", {
      path: pathDesc,
      mode: modeDesc,
    });
    els.folderPill.setAttribute(
      "aria-label",
      t("toolbar.folderPill.ariaDynamic", {
        name: visibleName,
        mode: modeDesc,
      })
    );

    const followItem = els.moreMenu.querySelector('[data-action="follow-active-dir"]');
    if (followItem) {
      followItem.setAttribute("aria-checked", state.followActiveDirectory ? "true" : "false");
    }
    if (els.checkFollowDir) {
      els.checkFollowDir.textContent = state.followActiveDirectory ? "✓" : "";
    }
  }

  function updateFilenamePreview() {
    if (state.boundFile) {
      els.filenamePreview.textContent = "";
      return;
    }
    if (!state.lastDoc || els.editor.value.trim() === "") {
      els.filenamePreview.textContent = "";
      els.filenamePreview.title = t("toolbar.filenamePreview.emptyTitle");
      return;
    }
    const name = engine.suggestFileName(state.lastDoc, new Date(), { locale: getActiveLocale() });
    els.filenamePreview.textContent = name;
    els.filenamePreview.title = t("toolbar.filenamePreview.tooltip", { name });
  }

  function updateDocumentModeUI() {
    const isBound = Boolean(state.boundFile);
    els.app.classList.toggle("is-bound-file", isBound);

    els.folderPill.hidden = isBound;
    els.filenamePreview.hidden = isBound;
    els.filePill.hidden = !isBound;

    if (isBound) {
      const maxLen =
        state.widthTier === "compact" ? 14 : state.widthTier === "medium" ? 20 : 28;
      const displayFileName = middleTruncateFileName(state.boundFile.fileName, maxLen);
      els.filePillName.textContent = displayFileName;
      els.fileDirtyDot.hidden = !state.isDirty;
      if (els.fileReadonlyIcon) {
        els.fileReadonlyIcon.hidden = !state.boundFile.readOnly;
        els.fileReadonlyIcon.title = t("toolbar.filePill.status.readonly");
        els.fileReadonlyIcon.setAttribute("aria-label", t("toolbar.filePill.readonly"));
      }
      els.fileReadonlyTag.hidden = !state.boundFile.readOnly;
      els.filePill.classList.toggle("is-dirty", state.isDirty);
      els.filePill.classList.toggle("is-readonly", Boolean(state.boundFile.readOnly));

      const statusText = state.boundFile.readOnly
        ? t("toolbar.filePill.status.readonly")
        : state.isDirty
          ? t("toolbar.filePill.status.dirty")
          : t("toolbar.filePill.status.synced");
      els.filePill.title = t("toolbar.filePill.tooltip", {
        path: state.boundFile.path,
        status: statusText,
      });
      const fileAriaKey = state.boundFile.readOnly
        ? state.isDirty
          ? "toolbar.filePill.ariaCurrentReadonlyDirty"
          : "toolbar.filePill.ariaCurrentReadonly"
        : state.isDirty
          ? "toolbar.filePill.ariaCurrentDirty"
          : "toolbar.filePill.ariaCurrent";
      els.filePill.setAttribute(
        "aria-label",
        t(fileAriaKey, { name: displayFileName })
      );

      els.btnSave.classList.toggle("is-dirty", state.isDirty && !state.boundFile.readOnly);
      els.btnSave.title = state.boundFile.readOnly
        ? t("toolbar.save.titleReadonly", { name: state.boundFile.fileName })
        : t("toolbar.save.titleInPlace", { name: state.boundFile.fileName });
    } else {
      els.btnSave.classList.remove("is-dirty");
      els.btnSave.title = t("toolbar.save.title");
      updateFolderPillUI();
      updateFilenamePreview();
    }

    if (els.menuItemFollowDir) {
      els.menuItemFollowDir.hidden = isBound;
    }
    if (els.menuItemRevealFile) {
      els.menuItemRevealFile.hidden = !isBound;
    }
    if (els.menuItemRevertSaved) {
      els.menuItemRevertSaved.hidden = !(isBound && state.isDirty);
    }
    if (els.menuItemRestoreDraft) {
      const canRestoreDraft =
        state.hasStoredDraft &&
        (isBound || (els.editor.value.trim() === "" && state.lastDraftSnapshot.trim().length > 0));
      els.menuItemRestoreDraft.hidden = !canRestoreDraft;
    }
    if (els.labelClearAll) {
      els.labelClearAll.textContent = isBound ? t("menu.newBlankDraft") : t("menu.clearAll");
    }
    if (els.menuItemClearAll) {
      els.menuItemClearAll.classList.toggle("is-danger", !isBound);
    }
  }

  function normalizeOpenedFilePayload(raw) {
    if (!raw || typeof raw !== "object") return null;
    const candidate =
      typeof raw.path !== "string" && raw.file && typeof raw.file === "object"
        ? raw.file
        : raw;
    if (!candidate || typeof candidate.path !== "string" || !candidate.path.trim()) {
      return null;
    }
    if (typeof candidate.content !== "string") {
      return null;
    }
    const filePath = candidate.path.trim();
    const fileName =
      typeof candidate.fileName === "string" && candidate.fileName.trim()
        ? candidate.fileName.trim()
        : basenameOfPath(filePath);
    const directory =
      typeof candidate.directory === "string" && candidate.directory.trim()
        ? candidate.directory.trim()
        : dirnameOfPath(filePath);
    return {
      path: filePath,
      fileName,
      directory,
      content: candidate.content,
      readOnly: Boolean(candidate.readOnly),
      modifiedAt: typeof candidate.modifiedAt === "string" ? candidate.modifiedAt : null,
      contentHash: typeof candidate.contentHash === "string" ? candidate.contentHash : null,
    };
  }

  function handleHostOpenFile(rawPayload) {
    const payload = normalizeOpenedFilePayload(rawPayload);
    if (!payload) return;

    // 1. Echo of our own in-flight saveFile -> bind silently without disturbing caret or undo stack
    if (state.pendingSave && payload.content === state.pendingSave.content) {
      state.boundFile = {
        path: payload.path,
        fileName: payload.fileName,
        directory: payload.directory,
        readOnly: payload.readOnly,
        modifiedAt: payload.modifiedAt,
        contentHash: payload.contentHash,
      };
      state.lastSavedContent = payload.content;
      state.lastSavedRawText = state.pendingSave.rawText;
      state.externalDiskSnapshot = null;
      state.isDirty = els.editor.value !== state.lastSavedRawText;
      if (!state.isDirty) {
        state.dirtyBuffersByPath.delete(payload.path);
        persistBoundDirtyDrafts();
        hideStatusBanner();
      }
      reportDirtyStateToHost();
      updateDocumentModeUI();
      return;
    }

    // 2. Idempotent guard: same bound path & identical saved content -> preserve caret & undo stack
    if (
      state.boundFile &&
      state.boundFile.path === payload.path &&
      state.lastSavedContent === payload.content &&
      (!state.boundFile.contentHash || !payload.contentHash || state.boundFile.contentHash === payload.contentHash)
    ) {
      state.boundFile.fileName = payload.fileName;
      state.boundFile.directory = payload.directory;
      state.boundFile.readOnly = payload.readOnly;
      state.boundFile.modifiedAt = payload.modifiedAt;
      state.boundFile.contentHash = payload.contentHash;
      updateDocumentModeUI();
      return;
    }

    const diskRawText = engine.extractRawFromMarkdown(payload.content);

    // 3. Same path changed externally on disk while user has local dirty edits -> keep local edits & baseline intact, show conflict banner
    if (state.boundFile && state.boundFile.path === payload.path && state.isDirty) {
      state.externalDiskSnapshot = { ...payload, rawText: diskRawText };
      state.dirtyBuffersByPath.set(state.boundFile.path, {
        rawText: els.editor.value,
        baseModifiedAt: state.boundFile.modifiedAt ?? null,
        baseContentHash: state.boundFile.contentHash ?? null,
        lastSavedContent: state.lastSavedContent,
        lastSavedRawText: state.lastSavedRawText,
        fileName: state.boundFile.fileName,
        updatedAt: Date.now(),
        restoredFromStorage: false,
      });
      scheduleBoundDirtyDraftsSave();
      showConflictBanner(payload.fileName);
      reportDirtyStateToHost();
      updateDocumentModeUI();
      return;
    }

    // 4. Protect current edits before switching files
    if (!state.boundFile) {
      // Leaving draft mode -> flush current draft immediately to storage (without clobbering stored draft from an untouched ⌘N blank sheet)
      if (state.draftSaveTimer !== null || els.editor.value.length > 0) {
        flushDraftSave({ force: true });
      }
    } else if (state.boundFile.path !== payload.path) {
      // Leaving bound file A -> cache unsaved edits in memory map + bridge.storage
      if (state.isDirty || els.editor.value !== state.lastSavedRawText) {
        state.dirtyBuffersByPath.set(state.boundFile.path, {
          rawText: els.editor.value,
          baseModifiedAt: state.boundFile.modifiedAt ?? null,
          baseContentHash: state.boundFile.contentHash ?? null,
          lastSavedContent: state.lastSavedContent,
          lastSavedRawText: state.lastSavedRawText,
          fileName: state.boundFile.fileName,
          updatedAt: Date.now(),
          restoredFromStorage: false,
        });
        flushBoundDirtyDrafts({ force: true });
      } else {
        state.dirtyBuffersByPath.delete(state.boundFile.path);
      }
    }

    // 5. Extract source lines & check shadow draft recovery / external conflict
    const cachedDirty = state.dirtyBuffersByPath.get(payload.path);
    let nextEditorText = diskRawText;
    let restoredFromDirty = false;
    let restoredFromStorage = false;
    let hasExternalConflict = false;
    let effectiveBaseModifiedAt = payload.modifiedAt;
    let effectiveBaseContentHash = payload.contentHash;
    let effectiveLastSavedContent = payload.content;
    let effectiveLastSavedRawText = diskRawText;

    if (cachedDirty && typeof cachedDirty.rawText === "string") {
      if (cachedDirty.rawText !== diskRawText) {
        nextEditorText = cachedDirty.rawText;
        restoredFromDirty = true;
        restoredFromStorage = Boolean(cachedDirty.restoredFromStorage);

        const hashChanged =
          Boolean(cachedDirty.baseContentHash) &&
          Boolean(payload.contentHash) &&
          cachedDirty.baseContentHash !== payload.contentHash;
        const mtimeChanged =
          !cachedDirty.baseContentHash &&
          Boolean(cachedDirty.baseModifiedAt) &&
          Boolean(payload.modifiedAt) &&
          cachedDirty.baseModifiedAt !== payload.modifiedAt;

        if (hashChanged || mtimeChanged) {
          hasExternalConflict = true;
          effectiveBaseModifiedAt = cachedDirty.baseModifiedAt ?? payload.modifiedAt;
          effectiveBaseContentHash = cachedDirty.baseContentHash ?? payload.contentHash;
          if (typeof cachedDirty.lastSavedContent === "string") {
            effectiveLastSavedContent = cachedDirty.lastSavedContent;
          }
          if (typeof cachedDirty.lastSavedRawText === "string") {
            effectiveLastSavedRawText = cachedDirty.lastSavedRawText;
          }
        }
      } else {
        state.dirtyBuffersByPath.delete(payload.path);
        persistBoundDirtyDrafts();
      }
    }

    state.boundFile = {
      path: payload.path,
      fileName: payload.fileName,
      directory: payload.directory,
      readOnly: payload.readOnly,
      modifiedAt: effectiveBaseModifiedAt,
      contentHash: effectiveBaseContentHash,
    };
    state.lastSavedContent = effectiveLastSavedContent;
    state.lastSavedRawText = effectiveLastSavedRawText;
    state.externalDiskSnapshot = hasExternalConflict ? { ...payload, rawText: diskRawText } : null;
    state.isDirty = nextEditorText !== effectiveLastSavedRawText || restoredFromDirty;

    if (els.editor.value !== nextEditorText) {
      els.editor.value = nextEditorText;
      els.canvasScroll.scrollTop = 0;
    }

    if (state.lastClearedState) {
      state.lastClearedState = null;
      hideToast();
    }

    closePopovers({ restoreFocus: false });
    updateDocumentModeUI();
    renderSheet();
    reportDirtyStateToHost();

    if (hasExternalConflict) {
      showConflictBanner(payload.fileName);
    } else if (restoredFromStorage) {
      showRecoveryBanner(payload.fileName);
    } else {
      hideStatusBanner();
      if (restoredFromDirty) {
        showToast(t("toast.restoredDirty", { name: payload.fileName }), { duration: 3200 });
      }
    }
  }

  function handleEditorContentChanged() {
    renderSheet();
    if (state.boundFile) {
      const nextDirty = els.editor.value !== state.lastSavedRawText;
      state.isDirty = nextDirty;
      if (nextDirty) {
        state.dirtyBuffersByPath.set(state.boundFile.path, {
          rawText: els.editor.value,
          baseModifiedAt: state.boundFile.modifiedAt ?? null,
          baseContentHash: state.boundFile.contentHash ?? null,
          lastSavedContent: state.lastSavedContent,
          lastSavedRawText: state.lastSavedRawText,
          fileName: state.boundFile.fileName,
          updatedAt: Date.now(),
          restoredFromStorage: false,
        });
        scheduleBoundDirtyDraftsSave();
      } else {
        state.dirtyBuffersByPath.delete(state.boundFile.path);
        scheduleBoundDirtyDraftsSave();
        if (state.activeBanner && state.activeBanner.kind === "recovery") {
          hideStatusBanner();
        }
      }
      reportDirtyStateToHost();
      updateDocumentModeUI();
    } else {
      state.lastDraftSnapshot = els.editor.value;
      state.hasStoredDraft = els.editor.value.trim().length > 0;
      scheduleDraftSave();
    }
  }

  function revealFilePath(filePath) {
    if (!filePath) return;
    const bridge = getBridge();
    if (bridge && bridge.workspace && typeof bridge.workspace.revealInGotoo === "function") {
      Promise.resolve(bridge.workspace.revealInGotoo(filePath)).catch((err) => {
        const msg = err && err.message ? err.message : t("toast.revealFailed");
        showToast(msg, { isError: true });
      });
    } else {
      showToast(t("toast.currentFile", { path: filePath }), { duration: 3000 });
    }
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
    updateDocumentModeUI();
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
    else if (width < 246) tier = "compact";
    const isIconOnly = width < 246;

    state.widthTier = tier;
    els.app.classList.toggle("tier-wide", tier === "wide");
    els.app.classList.toggle("tier-medium", tier === "medium");
    els.app.classList.toggle("tier-compact", tier === "compact");
    els.app.classList.toggle("tier-icon-only", isIconOnly);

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

    updateDocumentModeUI();
  }

  // ---- Recovery & Conflict Status Banner ----

  function hideStatusBanner() {
    state.activeBanner = null;
    if (!els.statusBanner) return;
    els.statusBanner.hidden = true;
    els.statusBanner.classList.remove("is-recovery", "is-conflict");
    if (els.statusBannerActions) {
      els.statusBannerActions.replaceChildren();
    }
  }

  function showStatusBanner({ kind, title, detail, actions = [] }) {
    if (!els.statusBanner) return;
    state.activeBanner = {
      kind,
      path: state.boundFile ? state.boundFile.path : null,
    };
    els.statusBanner.classList.toggle("is-recovery", kind === "recovery");
    els.statusBanner.classList.toggle("is-conflict", kind === "conflict");
    if (els.statusBannerTitle) {
      els.statusBannerTitle.textContent = title;
    }
    if (els.statusBannerDetail) {
      els.statusBannerDetail.textContent = detail;
    }
    if (els.statusBannerActions) {
      const frag = document.createDocumentFragment();
      for (let i = 0; i < actions.length; i += 1) {
        const act = actions[i];
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "banner-btn";
        if (act.variant === "primary") btn.classList.add("is-primary");
        if (act.variant === "danger") btn.classList.add("is-danger");
        if (act.id) btn.id = act.id;
        btn.textContent = act.label;
        btn.addEventListener("click", () => {
          if (typeof act.onClick === "function") {
            act.onClick();
          }
        });
        frag.appendChild(btn);
      }
      els.statusBannerActions.replaceChildren(frag);
    }
    els.statusBanner.hidden = false;
  }

  function showRecoveryBanner(fileName) {
    showStatusBanner({
      kind: "recovery",
      title: t("banner.recovery.title"),
      detail: t("banner.recovery.detail", { name: fileName }),
      actions: [
        {
          id: "banner-btn-recovery-save",
          label: t("banner.recovery.save"),
          variant: "primary",
          onClick: () => saveCurrentDocument(),
        },
        {
          id: "banner-btn-recovery-revert",
          label: t("banner.recovery.revert"),
          variant: "danger",
          onClick: () => revertToSaved(),
        },
      ],
    });
  }

  function showConflictBanner(fileName) {
    showStatusBanner({
      kind: "conflict",
      title: t("banner.conflict.title"),
      detail: t("banner.conflict.detail", { name: fileName }),
      actions: [
        {
          id: "banner-btn-conflict-reload",
          label: t("banner.conflict.reload"),
          onClick: () => reloadBoundFileFromDisk(),
        },
        {
          id: "banner-btn-conflict-copy",
          label: t("banner.conflict.saveAsCopy"),
          onClick: () => saveAsNewFile(),
        },
        {
          id: "banner-btn-conflict-overwrite",
          label: t("banner.conflict.overwrite"),
          variant: "danger",
          onClick: () => saveCurrentDocument({ forceOverwrite: true }),
        },
      ],
    });
  }

  async function reloadBoundFileFromDisk() {
    if (!state.boundFile) return;
    let latest = null;
    const bridge = getBridge();
    if (bridge && bridge.workspace && typeof bridge.workspace.getOpenedFile === "function") {
      try {
        const refreshed = await bridge.workspace.getOpenedFile({ refresh: true });
        latest = normalizeOpenedFilePayload(refreshed);
      } catch (err) {
        console.warn("[calc] getOpenedFile(refresh) failed:", err);
      }
    }
    if (!latest && state.externalDiskSnapshot) {
      latest = state.externalDiskSnapshot;
    }
    if (!latest) {
      showToast(t("toast.reloadDiskFailed"), { isError: true });
      return;
    }
    const diskRawText = engine.extractRawFromMarkdown(latest.content);
    state.boundFile = {
      path: latest.path,
      fileName: latest.fileName,
      directory: latest.directory,
      readOnly: latest.readOnly,
      modifiedAt: latest.modifiedAt,
      contentHash: latest.contentHash,
    };
    state.lastSavedContent = latest.content;
    state.lastSavedRawText = diskRawText;
    state.externalDiskSnapshot = null;
    state.isDirty = false;
    state.dirtyBuffersByPath.delete(latest.path);
    await persistBoundDirtyDrafts();

    els.editor.value = diskRawText;
    els.canvasScroll.scrollTop = 0;
    hideStatusBanner();
    updateDocumentModeUI();
    renderSheet();
    reportDirtyStateToHost();
    showToast(t("toast.reloadedFromDisk", { name: latest.fileName }), { duration: 3200 });
  }

  async function revertToSaved() {
    if (!state.boundFile) return;
    const targetPath = state.boundFile.path;
    const targetName = state.boundFile.fileName;
    const restoredText = typeof state.lastSavedRawText === "string" ? state.lastSavedRawText : "";

    state.isDirty = false;
    state.externalDiskSnapshot = null;
    state.dirtyBuffersByPath.delete(targetPath);
    if (state.boundDirtySaveTimer) {
      clearTimeout(state.boundDirtySaveTimer);
      state.boundDirtySaveTimer = null;
    }
    await persistBoundDirtyDrafts();

    els.editor.value = restoredText;
    hideStatusBanner();
    updateDocumentModeUI();
    renderSheet();
    reportDirtyStateToHost();
    showToast(t("toast.revertedToSaved", { name: targetName }), { duration: 3200 });
  }

  // ---- Toast Feedback ----

  function pauseToastTimer() {
    if (state.toastTimer) {
      clearTimeout(state.toastTimer);
      state.toastTimer = null;
    }
  }

  function resumeToastTimer() {
    if (
      !els.toastBar.hidden &&
      state.toastDuration > 0 &&
      !state.toastTimer &&
      !state.toastHovered &&
      !state.toastFocused
    ) {
      state.toastTimer = setTimeout(() => {
        hideToast();
      }, Math.min(2500, state.toastDuration));
    }
  }

  function hideToast() {
    pauseToastTimer();
    state.toastHovered = false;
    state.toastFocused = false;
    state.toastActionHandler = null;
    els.toastBar.hidden = true;
    els.toastBar.classList.remove("is-error");
    els.toastAction.hidden = true;
  }

  function showToast(message, options = {}) {
    pauseToastTimer();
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
    state.toastFocused = Boolean(
      document.activeElement &&
        typeof els.toastBar.contains === "function" &&
        els.toastBar.contains(document.activeElement)
    );

    const duration = typeof options.duration === "number" ? options.duration : 4800;
    state.toastDuration = duration;
    if (duration > 0 && !state.toastHovered && !state.toastFocused) {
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

    // Phase 1: Batch read all layout metrics before any DOM writes
    const heights = new Array(count);
    for (let i = 0; i < count; i += 1) {
      heights[i] = mirrorLines[i].getBoundingClientRect().height;
    }
    const answerColWidth = els.answerCol.clientWidth;
    const minSheetHeight = els.canvasScroll.clientHeight || 0;
    const contentHeight = els.highlightLayer.offsetHeight || 0;
    const targetHeight = Math.max(minSheetHeight, contentHeight);
    const heightPx = `${targetHeight}px`;

    const valueSpans = [];
    for (let i = 0; i < answerLines.length; i += 1) {
      const valSpan = answerLines[i].firstElementChild;
      if (valSpan && valSpan.classList.contains("answer-value")) {
        valueSpans.push(valSpan);
      }
    }

    // Phase 2: Batch write synchronized row heights, editor height, and reset text-size classes
    for (let i = 0; i < count; i += 1) {
      const hStr = `${heights[i]}px`;
      if (gutterLines[i] && gutterLines[i].style.height !== hStr) {
        gutterLines[i].style.height = hStr;
      }
      if (answerLines[i] && answerLines[i].style.height !== hStr) {
        answerLines[i].style.height = hStr;
      }
    }
    if (els.editor.style.height !== heightPx) {
      els.editor.style.height = heightPx;
    }
    for (let i = 0; i < valueSpans.length; i += 1) {
      valueSpans[i].classList.remove("is-compact-text", "is-tiny-text");
    }

    if (valueSpans.length === 0) return;

    // Phase 3 (Layout read pass 1): Detect answers overflowing normal font size
    const availAnswerWidth = Math.max(40, answerColWidth - 16);
    const compactCandidates = [];
    for (let i = 0; i < valueSpans.length; i += 1) {
      if (valueSpans[i].scrollWidth > availAnswerWidth + 1) {
        compactCandidates.push(valueSpans[i]);
      }
    }
    if (compactCandidates.length === 0) return;

    // Phase 4: Batch write compact text class
    for (let i = 0; i < compactCandidates.length; i += 1) {
      compactCandidates[i].classList.add("is-compact-text");
    }

    // Phase 5 (Layout read pass 2): Detect answers still overflowing compact font size
    const tinyCandidates = [];
    for (let i = 0; i < compactCandidates.length; i += 1) {
      if (compactCandidates[i].scrollWidth > availAnswerWidth + 1) {
        tinyCandidates.push(compactCandidates[i]);
      }
    }

    // Phase 6: Batch write tiny text class
    for (let i = 0; i < tinyCandidates.length; i += 1) {
      tinyCandidates[i].classList.add("is-tiny-text");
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
      sum: t("total.label.sum"),
      avg: t("total.label.avg"),
      count: t("total.label.count"),
    };

    const symbolMap = {
      sum: "Σ",
      avg: "x̄",
      count: "#",
    };

    const valueMap = {
      sum: summary.totalFormatted,
      avg: summary.averageFormatted,
      count: `${summary.count}`,
    };

    const activeModeLabel = labelMap[mode] || t("total.label.sum");
    const activeValueText = valueMap[mode] || summary.totalFormatted;

    if (els.totalModeSymbol) {
      els.totalModeSymbol.textContent = symbolMap[mode] || "Σ";
    }
    els.totalModeLabel.textContent = activeModeLabel;
    els.totalValue.textContent = activeValueText;

    els.totalModeBtn.setAttribute(
      "aria-label",
      t("total.modeBtn.ariaLabel", { mode: activeModeLabel })
    );
    els.totalValueBtn.setAttribute(
      "aria-label",
      t("total.valueBtn.ariaLabel", { value: activeValueText, mode: activeModeLabel })
    );

    els.menuStatSum.textContent = summary.totalFormatted;
    els.menuStatAvg.textContent = summary.averageFormatted;
    els.menuStatCount.textContent = t("total.countItems", { count: summary.count });

    const tooltip = t("total.tooltip", {
      total: summary.totalFormatted,
      avg: summary.averageFormatted,
      count: summary.count,
    });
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

  function areTokensEqual(a, b) {
    if (a === b) return true;
    if (!a || !b || a.length !== b.length) return false;
    for (let i = 0; i < a.length; i += 1) {
      if (a[i].type !== b[i].type || a[i].text !== b[i].text) {
        return false;
      }
    }
    return true;
  }

  function isAnswerContentEqual(a, b) {
    if (!a || !b) return false;
    if (a.kind !== b.kind) return false;
    if (a.formatted !== b.formatted || a.plainFormatted !== b.plainFormatted) return false;
    if (Boolean(a.error) !== Boolean(b.error)) return false;
    if (a.error && b.error) {
      if (
        a.error.code !== b.error.code ||
        a.error.message !== b.error.message ||
        a.error.shortLabel !== b.error.shortLabel
      ) {
        return false;
      }
    }
    return true;
  }

  function clearRowCopyTimer(lineIndex) {
    const timer = state.rowCopyTimers.get(lineIndex);
    if (timer) {
      clearTimeout(timer);
      state.rowCopyTimers.delete(lineIndex);
    }
  }

  function createGutterLine(lineNumber, isActive) {
    const gutterDiv = document.createElement("div");
    gutterDiv.className = isActive ? "gutter-line is-active" : "gutter-line";
    gutterDiv.classList.add("gutter-line");
    if (isActive) gutterDiv.classList.add("is-active");
    gutterDiv.textContent = String(lineNumber);
    return gutterDiv;
  }

  function populateMirrorLine(mirrorDiv, line) {
    mirrorDiv.classList.toggle("is-divider", line.kind === "divider");
    const frag = document.createDocumentFragment();
    if (line.tokens.length === 0) {
      frag.appendChild(document.createElement("br"));
    } else {
      for (let t = 0; t < line.tokens.length; t += 1) {
        const tok = line.tokens[t];
        const span = document.createElement("span");
        span.className = `tok-${tok.type}`;
        span.classList.add(`tok-${tok.type}`);
        span.textContent = tok.text;
        frag.appendChild(span);
      }
    }
    mirrorDiv.replaceChildren(frag);
  }

  function createMirrorLine(line) {
    const mirrorDiv = document.createElement("div");
    mirrorDiv.className = "mirror-line";
    mirrorDiv.classList.add("mirror-line");
    populateMirrorLine(mirrorDiv, line);
    return mirrorDiv;
  }

  function isAnswerClickable(line) {
    return Boolean(line && !line.error && line.formatted);
  }

  function updateAnswerLine(answerEl, line, index, isActive) {
    answerEl.dataset.lineIndex = String(index);
    answerEl.classList.toggle("is-active", isActive);
    answerEl.classList.toggle("is-variable", line.kind === "variable");
    answerEl.classList.toggle("is-subtotal", line.kind === "subtotal");
    answerEl.classList.toggle("is-divider", line.kind === "divider");

    if (line.error) {
      answerEl.classList.add("is-error");
      answerEl.classList.remove("is-clickable");
      answerEl.title = line.error.message;
      if (typeof answerEl.removeAttribute === "function") {
        answerEl.removeAttribute("aria-label");
      }
      const existing = answerEl.firstElementChild;
      if (existing && existing.classList.contains("answer-value")) {
        existing.classList.remove("answer-copied");
        existing.textContent = line.error.shortLabel;
      } else {
        const frag = document.createDocumentFragment();
        const errSpan = document.createElement("span");
        errSpan.className = "answer-value";
        errSpan.classList.add("answer-value");
        errSpan.textContent = line.error.shortLabel;
        frag.appendChild(errSpan);
        answerEl.replaceChildren(frag);
      }
    } else if (line.formatted) {
      answerEl.classList.remove("is-error");
      answerEl.classList.add("is-clickable");
      answerEl.title = t("answer.rowTooltip", {
        formatted: line.formatted,
        plain: line.plainFormatted,
        line: line.lineNumber,
      });
      answerEl.setAttribute(
        "aria-label",
        t("answer.rowAriaLabel", {
          formatted: line.formatted,
          line: line.lineNumber,
        })
      );
      const existing = answerEl.firstElementChild;
      if (existing && existing.classList.contains("answer-value")) {
        existing.classList.remove("answer-copied");
        existing.textContent = line.formatted;
      } else {
        const frag = document.createDocumentFragment();
        const valSpan = document.createElement("span");
        valSpan.className = "answer-value";
        valSpan.classList.add("answer-value");
        valSpan.textContent = line.formatted;
        frag.appendChild(valSpan);
        answerEl.replaceChildren(frag);
      }
    } else {
      answerEl.classList.remove("is-error", "is-clickable");
      answerEl.title = "";
      if (typeof answerEl.removeAttribute === "function") {
        answerEl.removeAttribute("aria-label");
      }
      if (answerEl.children.length > 0) {
        answerEl.replaceChildren(document.createDocumentFragment());
      }
    }
  }

  function createAnswerLine(line, index, isActive) {
    const isClickable = isAnswerClickable(line);
    const answerEl = document.createElement(isClickable ? "button" : "div");
    if (isClickable) {
      answerEl.type = "button";
    }
    answerEl.className = "answer-line";
    answerEl.classList.add("answer-line");
    updateAnswerLine(answerEl, line, index, isActive);
    return answerEl;
  }

  function trimTrailingChildren(container, targetLength) {
    while (container.children.length > targetLength) {
      const last = container.children[container.children.length - 1];
      if (typeof container.removeChild === "function") {
        container.removeChild(last);
      } else if (last && typeof last.remove === "function") {
        last.remove();
      } else {
        container.children.length = targetLength;
        break;
      }
    }
  }

  function renderSheet() {
    const prevDoc = state.lastDoc;
    const prevActiveLineIndex = state.activeLineIndex;
    const prevLocale = state.lastRenderedLocale;

    const text = els.editor.value;
    const activeLocale = getActiveLocale();
    const doc = engine.evaluateDocument(text, {
      useGrouping: state.prefs.useGrouping,
      locale: activeLocale,
    });
    const nextActiveLineIndex = computeCaretLineIndex();
    state.lastDoc = doc;
    state.lastRenderedLocale = activeLocale;
    state.activeLineIndex = nextActiveLineIndex;

    els.placeholder.hidden = text.length > 0;

    const localeChanged = prevLocale !== null && prevLocale !== activeLocale;
    const prevLines = prevDoc ? prevDoc.lines : null;
    const prevCount = prevLines ? prevLines.length : 0;
    const nextCount = doc.lines.length;
    const canPatch =
      prevLines !== null &&
      els.gutterCol.children.length === prevCount &&
      els.highlightLayer.children.length === prevCount &&
      els.answerCol.children.length === prevCount;

    if (!canPatch) {
      for (const timer of state.rowCopyTimers.values()) {
        clearTimeout(timer);
      }
      state.rowCopyTimers.clear();

      const gutterFrag = document.createDocumentFragment();
      const mirrorFrag = document.createDocumentFragment();
      const answerFrag = document.createDocumentFragment();

      for (let i = 0; i < nextCount; i += 1) {
        const line = doc.lines[i];
        const isActive = i === nextActiveLineIndex;
        gutterFrag.appendChild(createGutterLine(line.lineNumber, isActive));
        mirrorFrag.appendChild(createMirrorLine(line));
        answerFrag.appendChild(createAnswerLine(line, i, isActive));
      }

      els.gutterCol.replaceChildren(gutterFrag);
      els.highlightLayer.replaceChildren(mirrorFrag);
      els.answerCol.replaceChildren(answerFrag);
    } else {
      const commonCount = Math.min(prevCount, nextCount);
      const gutterChildren = els.gutterCol.children;
      const mirrorChildren = els.highlightLayer.children;
      const answerChildren = els.answerCol.children;

      for (let i = 0; i < commonCount; i += 1) {
        const prevLine = prevLines[i];
        const line = doc.lines[i];
        const wasActive = i === prevActiveLineIndex;
        const isActive = i === nextActiveLineIndex;

        // 1. Gutter row: reuse element, only toggle active state when changed
        if (wasActive !== isActive) {
          gutterChildren[i].classList.toggle("is-active", isActive);
        }

        // 2. Highlight mirror row: patch in place only when divider state or tokens changed
        if (
          (prevLine.kind === "divider") !== (line.kind === "divider") ||
          !areTokensEqual(prevLine.tokens, line.tokens)
        ) {
          populateMirrorLine(mirrorChildren[i], line);
        }

        // 3. Answer row: patch in place when tag matches, or replace node if clickability changed
        if (localeChanged || !isAnswerContentEqual(prevLine, line)) {
          clearRowCopyTimer(i);
          const currentEl = answerChildren[i];
          const expectedTag = isAnswerClickable(line) ? "BUTTON" : "DIV";
          if (currentEl && currentEl.tagName === expectedTag) {
            updateAnswerLine(currentEl, line, i, isActive);
          } else {
            const nextEl = createAnswerLine(line, i, isActive);
            if (currentEl && typeof els.answerCol.replaceChild === "function") {
              els.answerCol.replaceChild(nextEl, currentEl);
            } else if (currentEl && typeof currentEl.replaceWith === "function") {
              currentEl.replaceWith(nextEl);
            } else {
              answerChildren[i] = nextEl;
            }
          }
        } else if (wasActive !== isActive) {
          answerChildren[i].classList.toggle("is-active", isActive);
        }
      }

      // Append new trailing rows if document grew
      if (nextCount > prevCount) {
        for (let i = prevCount; i < nextCount; i += 1) {
          const line = doc.lines[i];
          const isActive = i === nextActiveLineIndex;
          els.gutterCol.appendChild(createGutterLine(line.lineNumber, isActive));
          els.highlightLayer.appendChild(createMirrorLine(line));
          els.answerCol.appendChild(createAnswerLine(line, i, isActive));
        }
      } else if (nextCount < prevCount) {
        // Trim excess trailing rows if document shrank
        for (let i = nextCount; i < prevCount; i += 1) {
          clearRowCopyTimer(i);
        }
        trimTrailingChildren(els.gutterCol, nextCount);
        trimTrailingChildren(els.highlightLayer, nextCount);
        trimTrailingChildren(els.answerCol, nextCount);
      }
    }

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

    // Also allow after a lineRef (`line 2`, `prev`, `上行`, `上一行`, `第2行`) or defined variable
    if (/(?:prev|上一行|上行|第\s*\d+\s*行|line\s*\d+)$/i.test(withoutTrailingSpaces)) {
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

  function announceStatus(message) {
    if (!els.calcSrStatus || !message) return;
    if (state.srStatusTimer) {
      clearTimeout(state.srStatusTimer);
      state.srStatusTimer = null;
    }
    const text = String(message);
    if (els.calcSrStatus.textContent === text) {
      els.calcSrStatus.textContent = "";
      state.srStatusTimer = setTimeout(() => {
        state.srStatusTimer = null;
        if (els.calcSrStatus) {
          els.calcSrStatus.textContent = text;
        }
      }, 20);
    } else {
      els.calcSrStatus.textContent = text;
    }
  }

  function flashTotalCopied(copiedValue) {
    if (state.totalCopyTimer) {
      clearTimeout(state.totalCopyTimer);
    }
    els.totalCopiedBadge.hidden = false;
    announceStatus(
      copiedValue !== undefined
        ? t("toast.copiedValue", { value: copiedValue })
        : t("total.copied")
    );
    state.totalCopyTimer = setTimeout(() => {
      els.totalCopiedBadge.hidden = true;
      state.totalCopyTimer = null;
    }, 1200);
  }

  function flashRowCopied(lineIndex, originalText, copiedValue) {
    const prevTimer = state.rowCopyTimers.get(lineIndex);
    if (prevTimer) clearTimeout(prevTimer);

    const row = els.answerCol.children[lineIndex];
    if (!row) return;
    const valSpan = row.firstElementChild;
    if (!valSpan) return;

    const announcedValue = copiedValue !== undefined ? copiedValue : originalText;
    announceStatus(t("toast.copiedLineResult", { line: lineIndex + 1, value: announcedValue }));

    valSpan.textContent = t("answer.copied");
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

  async function activateAnswerRow(row, modifiers = {}) {
    if (!row || !row.classList.contains("is-clickable")) return;
    const idx = parseInt(row.dataset.lineIndex || "-1", 10);
    if (idx < 0 || !state.lastDoc || !state.lastDoc.lines[idx]) return;
    const line = state.lastDoc.lines[idx];

    if (modifiers.altKey) {
      insertLineReference(line.lineNumber);
      return;
    }

    const toCopy = modifiers.shiftKey ? line.plainFormatted : line.formatted;
    const ok = await copyText(toCopy);
    if (ok) {
      flashRowCopied(idx, line.formatted, toCopy);
      notifyHostStatus(
        t("toast.copiedLineResult", { line: line.lineNumber, value: toCopy }),
        "info"
      );
    }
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
      flashTotalCopied(textToCopy);
      notifyHostStatus(t("toast.copiedValue", { value: textToCopy }), "info");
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
      out.push(t("copyAll.totalLine", { total: state.lastDoc.summary.totalFormatted }));
    }
    const text = out.join("\n");
    if (!text) {
      showToast(t("toast.nothingToCopy"));
      return;
    }
    const ok = await copyText(text);
    if (ok) {
      showToast(t("toast.copiedAll"));
      notifyHostStatus(t("toast.copiedAllStatus"), "info");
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
    insertTextUndoFriendly(`${needsSpace ? " " : ""}line ${lineNumber}`);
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
    if (state.boundFile) {
      if (state.isDirty || els.editor.value !== state.lastSavedRawText) {
        state.dirtyBuffersByPath.set(state.boundFile.path, {
          rawText: els.editor.value,
          baseModifiedAt: state.boundFile.modifiedAt ?? null,
          baseContentHash: state.boundFile.contentHash ?? null,
          lastSavedContent: state.lastSavedContent,
          lastSavedRawText: state.lastSavedRawText,
          fileName: state.boundFile.fileName,
          updatedAt: Date.now(),
          restoredFromStorage: false,
        });
        flushBoundDirtyDrafts({ force: true });
      }
      state.lastClearedState = {
        rawText: els.editor.value,
        boundFile: { ...state.boundFile },
        lastSavedContent: state.lastSavedContent,
        lastSavedRawText: state.lastSavedRawText,
        isDirty: state.isDirty,
      };
      state.boundFile = null;
      state.lastSavedContent = null;
      state.lastSavedRawText = null;
      state.externalDiskSnapshot = null;
      state.isDirty = false;
      hideStatusBanner();
      els.editor.value = "";
      els.editor.focus();
      updateDocumentModeUI();
      renderSheet();
      reportDirtyStateToHost();

      showToast(t("toast.newBlankDraft"), {
        actionLabel: t("toast.undo"),
        duration: 6000,
        onAction: () => {
          if (!state.lastClearedState) return;
          const restore = state.lastClearedState;
          state.lastClearedState = null;
          state.boundFile = restore.boundFile;
          state.lastSavedContent = restore.lastSavedContent;
          state.lastSavedRawText = restore.lastSavedRawText;
          state.isDirty = restore.isDirty;
          els.editor.value = restore.rawText;
          els.editor.focus();
          updateDocumentModeUI();
          renderSheet();
          hideToast();
        },
      });
      return;
    }

    const current = els.editor.value;
    if (!current) {
      els.editor.focus();
      return;
    }
    state.lastClearedState = {
      rawText: current,
      boundFile: null,
      lastSavedContent: null,
      lastSavedRawText: null,
      isDirty: false,
    };
    els.editor.focus();
    els.editor.setSelectionRange(0, current.length);
    insertTextUndoFriendly("");
    state.lastDraftSnapshot = "";
    state.hasStoredDraft = false;
    storageSet(STORAGE_KEYS.draft, "");

    showToast(t("toast.clearedNotebook"), {
      actionLabel: t("toast.undo"),
      duration: 6000,
      onAction: () => {
        if (state.lastClearedState !== null) {
          const restore = state.lastClearedState;
          state.lastClearedState = null;
          els.editor.focus();
          els.editor.setSelectionRange(0, els.editor.value.length);
          insertTextUndoFriendly(restore.rawText);
          state.lastDraftSnapshot = restore.rawText;
          state.hasStoredDraft = restore.rawText.trim().length > 0;
          storageSet(STORAGE_KEYS.draft, restore.rawText);
          hideToast();
        }
      },
    });
  }

  async function restoreSavedDraft() {
    if (state.boundFile) {
      if (state.isDirty || els.editor.value !== state.lastSavedRawText) {
        state.dirtyBuffersByPath.set(state.boundFile.path, {
          rawText: els.editor.value,
          baseModifiedAt: state.boundFile.modifiedAt ?? null,
          baseContentHash: state.boundFile.contentHash ?? null,
          lastSavedContent: state.lastSavedContent,
          lastSavedRawText: state.lastSavedRawText,
          fileName: state.boundFile.fileName,
          updatedAt: Date.now(),
          restoredFromStorage: false,
        });
        flushBoundDirtyDrafts({ force: true });
      }
    }
    const stored = await storageGet(STORAGE_KEYS.draft);
    const draftText = typeof stored === "string" ? stored : state.lastDraftSnapshot || "";
    state.boundFile = null;
    state.lastSavedContent = null;
    state.lastSavedRawText = null;
    state.externalDiskSnapshot = null;
    state.isDirty = false;
    hideStatusBanner();
    els.editor.value = draftText;
    state.lastDraftSnapshot = draftText;
    state.hasStoredDraft = draftText.trim().length > 0;
    els.editor.focus();
    updateDocumentModeUI();
    renderSheet();
    reportDirtyStateToHost();
    showToast(t("toast.restoredDraft"), { duration: 2800 });
  }

  async function chooseFolder({ saveAfter = false, forceSaveAs = false } = {}) {
    const bridge = getBridge();
    if (!bridge || !bridge.workspace || typeof bridge.workspace.chooseFolder !== "function") {
      showToast(t("toast.standaloneChooseFolder"), { isError: true });
      return false;
    }
    const target = getResolvedTargetDirectory();
    const defaultPath =
      (state.boundFile && state.boundFile.directory) || target.path || undefined;
    try {
      const res = await bridge.workspace.chooseFolder({
        defaultPath,
        title:
          saveAfter || forceSaveAs
            ? t("dialog.chooseFolder.saveAs")
            : t("dialog.chooseFolder.default"),
      });
      if (!res || res.cancelled || !res.path) {
        return false;
      }
      state.lastSaveDirectory = res.path;
      state.followActiveDirectory = false;
      await storageSet(STORAGE_KEYS.lastSaveDirectory, res.path);
      await storageSet(STORAGE_KEYS.followActiveDirectory, "false");
      updateFolderPillUI();

      if (saveAfter || forceSaveAs) {
        await saveCurrentDocument({
          overrideDirectory: res.path,
          forceNewFile: true,
        });
      } else {
        showToast(t("toast.folderSet", { name: basenameOfPath(res.path) || res.path }));
      }
      return true;
    } catch (err) {
      const msg = err && err.message ? err.message : t("toast.chooseFolderFailed");
      showToast(msg, { isError: true });
      notifyHostStatus(msg, "error");
      return false;
    }
  }

  async function saveAsNewFile() {
    if (els.editor.value.trim() === "") {
      if (!state.boundFile) {
        return chooseFolder({ saveAfter: false });
      }
      showToast(t("toast.emptyContent"));
      els.editor.focus();
      return false;
    }
    return chooseFolder({ saveAfter: true, forceSaveAs: true });
  }

  async function saveCurrentDocument({
    overrideDirectory = null,
    forceNewFile = false,
    forceOverwrite = false,
    silentToast = false,
  } = {}) {
    if (state.isSaving) return { saved: false, conflict: false, error: t("toast.saveInProgress") };
    const rawText = els.editor.value;
    if (rawText.trim() === "") {
      if (!silentToast) {
        showToast(t("toast.emptyContent"));
        els.editor.focus();
      }
      return { saved: false, conflict: false, error: t("toast.emptyContentError") };
    }

    const isInPlaceUpdate = Boolean(state.boundFile) && !forceNewFile;
    if (isInPlaceUpdate && state.boundFile.readOnly) {
      const roMsg = t("toast.readonlySaveBlocked", { name: state.boundFile.fileName });
      showToast(roMsg, {
        isError: true,
        actionLabel: t("toast.saveAsAction"),
        duration: 6500,
        onAction: () => {
          hideToast();
          saveAsNewFile();
        },
      });
      notifyHostStatus(roMsg, "warning");
      return { saved: false, conflict: false, error: roMsg };
    }

    const activeLocale = getActiveLocale();
    const doc = engine.evaluateDocument(rawText, {
      useGrouping: state.prefs.useGrouping,
      locale: activeLocale,
    });
    const now = new Date();
    const suggestedFileName = isInPlaceUpdate
      ? state.boundFile.fileName
      : engine.suggestFileName(doc, now, { locale: activeLocale });
    const content = engine.exportMarkdown(rawText, doc, {
      useGrouping: state.prefs.useGrouping,
      fileName: suggestedFileName,
      now,
      locale: activeLocale,
    });

    const bridge = getBridge();
    if (!bridge || !bridge.workspace || typeof bridge.workspace.saveFile !== "function") {
      // Graceful browser standalone fallback: download .calc.md file
      const blob = new Blob([content], { type: "text/markdown;charset=utf-8" });
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = suggestedFileName;
      a.click();
      URL.revokeObjectURL(url);
      if (!silentToast) {
        showToast(t("toast.exportedStandalone", { name: suggestedFileName }));
      }
      return { saved: true, conflict: false };
    }

    state.isSaving = true;
    state.pendingSave = { content, rawText };
    els.btnSave.classList.add("is-saving");

    try {
      let payload;
      if (isInPlaceUpdate) {
        payload = {
          directory: state.boundFile.directory,
          suggestedFileName: state.boundFile.fileName,
          content,
          conflictPolicy: "overwrite",
          revealInMiddlePane: false,
        };
        if (!forceOverwrite) {
          if (state.boundFile.modifiedAt) {
            payload.expectedModifiedAt = state.boundFile.modifiedAt;
          }
          if (state.boundFile.contentHash) {
            payload.expectedContentHash = state.boundFile.contentHash;
          }
        }
      } else {
        let targetDir = overrideDirectory;
        if (!targetDir) {
          if (state.followActiveDirectory) {
            await refreshActiveWorkspaceDir();
          }
          targetDir = getResolvedTargetDirectory().path;
        }
        payload = {
          suggestedFileName,
          content,
          conflictPolicy: "rename",
          revealInMiddlePane: true,
        };
        if (targetDir) {
          payload.directory = targetDir;
        }
      }

      let res;
      try {
        res = await bridge.workspace.saveFile(payload);
      } catch (saveErr) {
        const saveErrMsg =
          saveErr && saveErr.message ? String(saveErr.message) : String(saveErr || "");
        const saveErrCode = saveErr && saveErr.code ? String(saveErr.code) : "";
        const isDirNotAuthorized =
          !isInPlaceUpdate &&
          !overrideDirectory &&
          (saveErrCode === "directory_not_authorized" ||
            saveErrMsg.includes("directory_not_authorized"));

        if (!isDirNotAuthorized) {
          throw saveErr;
        }

        if (state.followActiveDirectory) {
          await refreshActiveWorkspaceDir();
          const refreshedDir = state.activeWorkspaceDir;
          if (refreshedDir) {
            payload.directory = refreshedDir;
          } else {
            delete payload.directory;
          }
          res = await bridge.workspace.saveFile(payload);
        } else if (typeof bridge.workspace.chooseFolder === "function") {
          const chosen = await bridge.workspace.chooseFolder({
            defaultPath: payload.directory || state.lastSaveDirectory || undefined,
            title: t("dialog.reauthorizeFolder"),
          });
          if (!chosen || chosen.cancelled || !chosen.path) {
            await refreshActiveWorkspaceDir();
            const fallbackDir = state.activeWorkspaceDir;
            const cancelTip = fallbackDir
              ? t("toast.reauthorizeUseCurrent")
              : t("toast.reauthorizeChooseFolder");
            showToast(cancelTip, {
              isError: true,
              actionLabel: fallbackDir ? t("toast.useCurrentFolder") : t("toast.chooseFolderAction"),
              duration: 7000,
              onAction: () => {
                hideToast();
                if (fallbackDir) {
                  state.followActiveDirectory = true;
                  storageSet(STORAGE_KEYS.followActiveDirectory, "true");
                  updateFolderPillUI();
                  saveCurrentDocument();
                } else {
                  chooseFolder({ saveAfter: true });
                }
              },
            });
            notifyHostStatus(cancelTip, "warning");
            return;
          }
          state.lastSaveDirectory = chosen.path;
          state.followActiveDirectory = false;
          await storageSet(STORAGE_KEYS.lastSaveDirectory, chosen.path);
          await storageSet(STORAGE_KEYS.followActiveDirectory, "false");
          updateFolderPillUI();
          payload.directory = chosen.path;
          res = await bridge.workspace.saveFile(payload);
        } else {
          await refreshActiveWorkspaceDir();
          if (state.activeWorkspaceDir) {
            payload.directory = state.activeWorkspaceDir;
          } else {
            delete payload.directory;
          }
          res = await bridge.workspace.saveFile(payload);
        }
      }
      if (res && res.saved) {
        const prevBoundPath = state.boundFile ? state.boundFile.path : null;
        const savedName = res.fileName || suggestedFileName;
        const savedPath = res.path || (isInPlaceUpdate ? state.boundFile.path : "");
        const savedDir =
          res.directory || dirnameOfPath(savedPath) || payload.directory || "";

        state.boundFile = {
          path: savedPath,
          fileName: savedName,
          directory: savedDir,
          readOnly: false,
          modifiedAt: typeof res.modifiedAt === "string" ? res.modifiedAt : new Date().toISOString(),
          contentHash: typeof res.contentHash === "string" ? res.contentHash : null,
        };
        state.lastSavedContent = content;
        state.lastSavedRawText = rawText;
        state.externalDiskSnapshot = null;
        state.isDirty = els.editor.value !== state.lastSavedRawText;

        if (!state.isDirty && savedPath) {
          state.dirtyBuffersByPath.delete(savedPath);
        }
        if (forceNewFile && prevBoundPath && prevBoundPath !== savedPath) {
          state.dirtyBuffersByPath.delete(prevBoundPath);
        }
        await persistBoundDirtyDrafts();
        hideStatusBanner();
        reportDirtyStateToHost();
        updateDocumentModeUI();

        if (!silentToast) {
          if (isInPlaceUpdate) {
            const msg = t("toast.updatedFile", { name: savedName });
            notifyHostStatus(msg, "success");
            showToast(msg, {
              actionLabel: savedPath ? t("toast.revealAction") : undefined,
              duration: 4000,
              onAction: savedPath ? () => revealFilePath(savedPath) : undefined,
            });
          } else {
            const renameNote = res.renamedFromConflict ? t("toast.renamedNote") : "";
            const prefix = forceNewFile ? t("toast.savedAsPrefix") : t("toast.savedPrefix");
            const msg = t("toast.savedMessage", { prefix, name: savedName, renameNote });
            notifyHostStatus(t("toast.savedStatus", { message: msg }), "success");
            showToast(msg, {
              actionLabel: savedPath ? t("toast.revealAction") : undefined,
              duration: 6000,
              onAction: savedPath ? () => revealFilePath(savedPath) : undefined,
            });
          }
        }
        return { saved: true, conflict: false };
      } else {
        if (!silentToast) {
          showToast(t("toast.saveIncomplete"), { isError: true });
        }
        return { saved: false, conflict: false, error: t("toast.saveIncomplete") };
      }
    } catch (err) {
      const rawErrMsg =
        err && err.message ? String(err.message) : String(err || t("toast.saveFailedDefault"));
      const rawErrLower = rawErrMsg.toLowerCase();
      const errCode = err && err.code ? String(err.code) : "";
      const isConflict =
        isInPlaceUpdate &&
        (errCode === "file_conflict" || rawErrMsg.includes("file_conflict"));
      const isOverwriteBlocked =
        isInPlaceUpdate &&
        (errCode === "overwrite_not_authorized" ||
          errCode === "directory_not_authorized" ||
          rawErrMsg.includes("overwrite_not_authorized") ||
          rawErrMsg.includes("directory_not_authorized") ||
          rawErrMsg.includes("不可写") ||
          rawErrMsg.includes("只读") ||
          rawErrLower.includes("not writable") ||
          rawErrLower.includes("read-only") ||
          rawErrLower.includes("readonly"));

      if (isConflict) {
        showConflictBanner(state.boundFile.fileName);
        notifyHostStatus(t("toast.fileConflictStatus", { name: state.boundFile.fileName }), "error");
        return { saved: false, conflict: true, error: rawErrMsg };
      }
      if (isOverwriteBlocked) {
        const tip = t("toast.overwriteBlocked", { name: state.boundFile.fileName });
        showToast(tip, {
          isError: true,
          actionLabel: t("toast.saveAsAction"),
          duration: 7000,
          onAction: () => {
            hideToast();
            saveAsNewFile();
          },
        });
        notifyHostStatus(tip, "warning");
      } else {
        const failMsg = t("toast.saveFailed", { reason: rawErrMsg });
        showToast(failMsg, { isError: true });
        notifyHostStatus(failMsg, "error");
      }
      return { saved: false, conflict: false, error: rawErrMsg };
    } finally {
      state.isSaving = false;
      state.pendingSave = null;
      els.btnSave.classList.remove("is-saving");
    }
  }

  async function saveAllDirtyBoundFilesForHost() {
    if (state.boundFile && state.isDirty) {
      const activeRes = await saveCurrentDocument({ silentToast: true });
      if (!activeRes || !activeRes.saved) {
        return activeRes || { saved: false, conflict: false, error: t("toast.saveFailedGeneric") };
      }
    }

    const bridge = getBridge();
    if (!bridge || !bridge.workspace || typeof bridge.workspace.saveFile !== "function") {
      return { saved: true, conflict: false };
    }

    const activeLocale = getActiveLocale();
    const remainingEntries = Array.from(state.dirtyBuffersByPath.entries());
    for (let i = 0; i < remainingEntries.length; i += 1) {
      const [filePath, entry] = remainingEntries[i];
      if (!entry || typeof entry.rawText !== "string") continue;
      const fileName = entry.fileName || basenameOfPath(filePath);
      const directory = dirnameOfPath(filePath);
      const doc = engine.evaluateDocument(entry.rawText, {
        useGrouping: state.prefs.useGrouping,
        locale: activeLocale,
      });
      const content = engine.exportMarkdown(entry.rawText, doc, {
        useGrouping: state.prefs.useGrouping,
        fileName,
        now: new Date(),
        locale: activeLocale,
      });
      const payload = {
        directory,
        suggestedFileName: fileName,
        content,
        conflictPolicy: "overwrite",
        revealInMiddlePane: false,
      };
      if (entry.baseModifiedAt) {
        payload.expectedModifiedAt = entry.baseModifiedAt;
      }
      if (entry.baseContentHash) {
        payload.expectedContentHash = entry.baseContentHash;
      }
      try {
        const res = await bridge.workspace.saveFile(payload);
        if (res && res.saved) {
          state.dirtyBuffersByPath.delete(filePath);
        } else {
          return { saved: false, conflict: false, error: t("toast.saveIncompleteFile", { name: fileName }) };
        }
      } catch (err) {
        const rawErrMsg = err && err.message ? String(err.message) : String(err || t("toast.saveFailedGeneric"));
        const isConflict = rawErrMsg.includes("file_conflict");
        if (isConflict) {
          showConflictBanner(fileName);
          return { saved: false, conflict: true, error: rawErrMsg };
        }
        return { saved: false, conflict: false, error: rawErrMsg };
      }
    }

    await persistBoundDirtyDrafts();
    reportDirtyStateToHost(true);
    return { saved: true, conflict: false };
  }

  async function discardAllDirtyBoundFilesForHost() {
    if (state.boundDirtySaveTimer) {
      clearTimeout(state.boundDirtySaveTimer);
      state.boundDirtySaveTimer = null;
    }
    state.dirtyBuffersByPath.clear();
    state.isDirty = false;
    state.externalDiskSnapshot = null;
    if (state.boundFile && typeof state.lastSavedRawText === "string") {
      els.editor.value = state.lastSavedRawText;
      renderSheet();
    }
    hideStatusBanner();
    await storageRemove(STORAGE_KEYS.boundDirtyDrafts);
    updateDocumentModeUI();
    reportDirtyStateToHost(true);
    return { ok: true };
  }

  // ---- Popover Menus & Keyboard Navigation ----

  function closePopovers({ restoreFocus = true } = {}) {
    if (!state.activePopover) return;
    const prevPopover = state.activePopover;
    let trigger = null;
    if (prevPopover === "more") {
      els.moreMenu.hidden = true;
      els.btnMore.setAttribute("aria-expanded", "false");
      trigger = els.btnMore;
    } else if (prevPopover === "total") {
      els.totalModeMenu.hidden = true;
      els.totalModeBtn.setAttribute("aria-expanded", "false");
      trigger = els.totalModeBtn;
    }
    clearPopoverFocus();
    state.activePopover = null;
    if (restoreFocus && trigger && typeof trigger.focus === "function") {
      trigger.focus();
    }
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
    return Array.from(container.querySelectorAll(".menu-item:not([hidden])"));
  }

  function focusPopoverItem(index) {
    const items = getActivePopoverItems();
    if (items.length === 0) {
      state.popoverFocusIndex = -1;
      return;
    }
    const clamped = Math.max(0, Math.min(items.length - 1, index));
    clearPopoverFocus();
    state.popoverFocusIndex = clamped;
    items[clamped].classList.add("is-focused");
    items[clamped].focus();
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
      closePopovers({ restoreFocus: true });
      return;
    }
    closePopovers({ restoreFocus: false });
    state.activePopover = kind;
    state.popoverFocusIndex = -1;
    if (kind === "more") {
      els.moreMenu.hidden = false;
      els.btnMore.setAttribute("aria-expanded", "true");
    } else if (kind === "total") {
      els.totalModeMenu.hidden = false;
      els.totalModeBtn.setAttribute("aria-expanded", "true");
    }
    const items = getActivePopoverItems();
    if (items.length > 0) {
      let initialIndex = 0;
      if (kind === "total") {
        const checkedIndex = items.findIndex(
          (item) =>
            item.getAttribute("role") === "menuitemradio" &&
            item.getAttribute("aria-checked") === "true"
        );
        if (checkedIndex >= 0) {
          initialIndex = checkedIndex;
        }
      }
      focusPopoverItem(initialIndex);
    }
  }

  function handleMoreMenuAction(action) {
    const focusesEditor =
      action === "insert-subtotal" ||
      action === "insert-divider" ||
      action === "clear-all" ||
      action === "restore-draft";
    closePopovers({ restoreFocus: !focusesEditor });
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
      case "reveal-bound-file":
        if (state.boundFile && state.boundFile.path) {
          revealFilePath(state.boundFile.path);
        }
        break;
      case "restore-draft":
        restoreSavedDraft();
        break;
      case "choose-folder":
        saveAsNewFile();
        break;
      case "revert-to-saved":
        revertToSaved();
        break;
      case "insert-subtotal":
        insertLineAtCursor(t("insert.subtotalKeyword"));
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
      closePopovers({ restoreFocus: false });
      saveCurrentDocument();
    } else if (key === "s" && !alt && shift) {
      matched = true;
      closePopovers({ restoreFocus: false });
      saveAsNewFile();
    } else if (key === "n" && !alt && !shift) {
      matched = true;
      closePopovers({ restoreFocus: false });
      clearNotebook();
    } else if (key === "c" && alt && !shift) {
      matched = true;
      closePopovers({ restoreFocus: false });
      copyCurrentStatistic(false);
    } else if (key === "t" && !alt && !shift) {
      matched = true;
      closePopovers({ restoreFocus: false });
      insertLineAtCursor(t("insert.subtotalKeyword"));
    } else if (key === "l" && alt && !shift) {
      matched = true;
      closePopovers({ restoreFocus: false });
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
      handleEditorContentChanged();
    });
    els.editor.addEventListener("beforeinput", handleBeforeInput);
    els.editor.addEventListener("input", () => {
      handleEditorContentChanged();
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

    // Right column click & keyboard activation: Copy / Shift raw / Option insert line N
    els.answerCol.addEventListener("click", (e) => {
      const row = e.target && typeof e.target.closest === "function"
        ? e.target.closest(".answer-line")
        : null;
      activateAnswerRow(row, {
        shiftKey: Boolean(e.shiftKey),
        altKey: Boolean(e.altKey),
      });
    });
    els.answerCol.addEventListener("keydown", (e) => {
      if (e.metaKey || e.ctrlKey) return;
      if (e.key !== "Enter" && e.key !== " " && e.key !== "Spacebar") return;
      const row = e.target && typeof e.target.closest === "function"
        ? e.target.closest(".answer-line")
        : null;
      if (!row || !row.classList.contains("is-clickable")) return;
      e.preventDefault();
      activateAnswerRow(row, {
        shiftKey: Boolean(e.shiftKey),
        altKey: Boolean(e.altKey),
      });
    });

    // Toolbar buttons
    els.folderPill.addEventListener("click", () => {
      closePopovers({ restoreFocus: false });
      chooseFolder({ saveAfter: false });
    });
    els.filePill.addEventListener("click", () => {
      closePopovers({ restoreFocus: false });
      if (state.boundFile && state.boundFile.path) {
        revealFilePath(state.boundFile.path);
      }
    });
    els.btnChooseFolder.addEventListener("click", () => {
      closePopovers({ restoreFocus: false });
      saveAsNewFile();
    });
    els.btnSave.addEventListener("click", () => {
      closePopovers({ restoreFocus: false });
      saveCurrentDocument();
    });
    els.btnMore.addEventListener("click", (e) => {
      e.stopPropagation();
      togglePopover("more");
    });

    // Toast actions (pause auto-dismiss on pointer hover or keyboard focus)
    if (els.statusBannerClose) {
      els.statusBannerClose.addEventListener("click", hideStatusBanner);
    }
    els.toastAction.addEventListener("click", () => {
      if (typeof state.toastActionHandler === "function") {
        state.toastActionHandler();
      }
    });
    els.toastClose.addEventListener("click", hideToast);
    els.toastBar.addEventListener("mouseenter", () => {
      state.toastHovered = true;
      pauseToastTimer();
    });
    els.toastBar.addEventListener("mouseleave", () => {
      state.toastHovered = false;
      resumeToastTimer();
    });
    els.toastBar.addEventListener("focusin", () => {
      state.toastFocused = true;
      pauseToastTimer();
    });
    els.toastBar.addEventListener("focusout", (e) => {
      const nextTarget = e && e.relatedTarget ? e.relatedTarget : null;
      if (
        nextTarget &&
        typeof els.toastBar.contains === "function" &&
        els.toastBar.contains(nextTarget)
      ) {
        return;
      }
      state.toastFocused = false;
      resumeToastTimer();
    });

    // Floating total capsule
    els.totalModeBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      togglePopover("total");
    });
    els.totalValueBtn.addEventListener("click", (e) => {
      closePopovers({ restoreFocus: false });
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
      closePopovers({ restoreFocus: true });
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
      closePopovers({ restoreFocus: false });
    });

    // Keyboard shortcuts (local keydown + popover navigation)
    window.addEventListener("keydown", (e) => {
      if (state.activePopover) {
        if (e.key === "Escape") {
          e.preventDefault();
          closePopovers({ restoreFocus: true });
          return;
        }
        if (e.key === "Tab") {
          closePopovers({ restoreFocus: true });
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
        if (e.key === "Home") {
          e.preventDefault();
          focusPopoverItem(0);
          return;
        }
        if (e.key === "End") {
          e.preventDefault();
          const items = getActivePopoverItems();
          focusPopoverItem(items.length - 1);
          return;
        }
        if (e.key === "Enter" || e.key === " " || e.key === "Spacebar") {
          const items = getActivePopoverItems();
          let targetIdx = state.popoverFocusIndex;
          if (targetIdx < 0 && document.activeElement) {
            targetIdx = items.indexOf(document.activeElement);
          }
          if (targetIdx >= 0 && items[targetIdx]) {
            e.preventDefault();
            items[targetIdx].click();
            return;
          }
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

    // Flush unsaved draft & bound shadow drafts on hide/unload
    window.addEventListener("pagehide", () => {
      flushDraftSave();
      flushBoundDirtyDrafts({ force: true });
    });
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "hidden") {
        flushDraftSave();
        flushBoundDirtyDrafts({ force: true });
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
        flushBoundDirtyDrafts({ force: true });
      } else {
        if (state.followActiveDirectory) {
          refreshActiveWorkspaceDir();
        }
        applyLayoutClasses();
        scheduleRowHeightSync();
      }
    });

    // Host-dispatched locale sync from PluginWebViewHost.applyLocale
    window.addEventListener("gotoo-locale", (e) => {
      const nextLocale = e && e.detail && e.detail.locale;
      if (typeof nextLocale === "string" && nextLocale.trim()) {
        applyLocale(nextLocale);
      }
    });

    // Responsive ResizeObserver for split-pane drag & wrapped line height sync
    if (typeof ResizeObserver === "function") {
      let lastAppWidth = -1;
      let lastEditorWidth = -1;
      let lastScrollWidth = -1;
      let lastScrollHeight = -1;
      const ro = new ResizeObserver(() => {
        const appWidth = els.app.clientWidth || 0;
        const editorWidth = els.editorCol.clientWidth || 0;
        const scrollWidth = els.canvasScroll.clientWidth || 0;
        const scrollHeight = els.canvasScroll.clientHeight || 0;
        if (
          appWidth === lastAppWidth &&
          editorWidth === lastEditorWidth &&
          scrollWidth === lastScrollWidth &&
          scrollHeight === lastScrollHeight
        ) {
          return;
        }
        const widthChanged = appWidth !== lastAppWidth;
        lastAppWidth = appWidth;
        lastEditorWidth = editorWidth;
        lastScrollWidth = scrollWidth;
        lastScrollHeight = scrollHeight;
        if (widthChanged) {
          applyLayoutClasses();
        }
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
    applyLocale();
    bindEvents();
    applyLayoutClasses();

    const bridge = getBridge();

    // 0. Connect locale bridge
    if (bridge && bridge.i18n && typeof bridge.i18n.onChange === "function") {
      try {
        bridge.i18n.onChange((nextLocale) => {
          applyLocale(nextLocale);
        });
      } catch (err) {
        console.warn("[calc] i18n.onChange failed:", err);
      }
    }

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

    // 2. Restore saved draft, bound shadow drafts, save folder & preferences
    const [savedDraft, savedBoundDraftsRaw, savedDir, savedFollow, savedPrefs] = await Promise.all([
      storageGet(STORAGE_KEYS.draft),
      storageGet(STORAGE_KEYS.boundDirtyDrafts),
      storageGet(STORAGE_KEYS.lastSaveDirectory),
      storageGet(STORAGE_KEYS.followActiveDirectory),
      storageGet(STORAGE_KEYS.prefs),
    ]);

    if (savedBoundDraftsRaw) {
      try {
        const parsed =
          typeof savedBoundDraftsRaw === "string"
            ? JSON.parse(savedBoundDraftsRaw)
            : savedBoundDraftsRaw;
        if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
          for (const [filePath, entry] of Object.entries(parsed)) {
            if (!filePath || !entry || typeof entry.rawText !== "string") continue;
            state.dirtyBuffersByPath.set(filePath, {
              rawText: entry.rawText,
              baseModifiedAt: typeof entry.baseModifiedAt === "string" ? entry.baseModifiedAt : null,
              baseContentHash: typeof entry.baseContentHash === "string" ? entry.baseContentHash : null,
              lastSavedContent: null,
              lastSavedRawText: null,
              fileName:
                typeof entry.fileName === "string" && entry.fileName.trim()
                  ? entry.fileName.trim()
                  : basenameOfPath(filePath),
              updatedAt: typeof entry.updatedAt === "number" ? entry.updatedAt : Date.now(),
              restoredFromStorage: true,
            });
          }
        }
      } catch {
        // Ignore malformed shadow drafts
      }
    }

    if (typeof savedDraft === "string") {
      state.lastDraftSnapshot = savedDraft;
      state.hasStoredDraft = savedDraft.trim().length > 0;
      if (!state.boundFile) {
        els.editor.value = savedDraft;
      }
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

    // 4. Register host lifecycle handlers & connect host openFile push / initial pull
    if (bridge && bridge.workspace) {
      if (typeof bridge.workspace.registerLifecycleHandlers === "function") {
        try {
          bridge.workspace.registerLifecycleHandlers({
            flushDirty: async () => {
              flushDraftSave({ force: !state.boundFile });
              await flushBoundDirtyDrafts({ force: true });
              return { ok: true };
            },
            saveDirty: () => saveAllDirtyBoundFilesForHost(),
            discardDirty: () => discardAllDirtyBoundFilesForHost(),
          });
        } catch (err) {
          console.warn("[calc] registerLifecycleHandlers failed:", err);
        }
      }
      let receivedPushOpenFile = false;
      if (typeof bridge.workspace.onOpenFile === "function") {
        try {
          bridge.workspace.onOpenFile((payload) => {
            receivedPushOpenFile = true;
            handleHostOpenFile(payload);
          });
        } catch (err) {
          console.warn("[calc] workspace.onOpenFile failed:", err);
        }
      }
      if (typeof bridge.workspace.getOpenedFile === "function") {
        try {
          const initialOpened = await bridge.workspace.getOpenedFile();
          if (initialOpened && !receivedPushOpenFile && !state.boundFile) {
            handleHostOpenFile(initialOpened);
          }
        } catch (err) {
          console.warn("[calc] workspace.getOpenedFile failed:", err);
        }
      }
    }

    applyLayoutClasses();
    updateDocumentModeUI();
    renderSheet();
    reportDirtyStateToHost(true);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", bootstrap, { once: true });
  } else {
    bootstrap();
  }
})();
