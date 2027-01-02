(function () {
  "use strict";

  const i18n = window.GotooAgentsI18n;
  if (!i18n) {
    return;
  }

  const els = {
    app: document.getElementById("app"),
    workspacePill: document.getElementById("workspace-pill"),
    workspaceName: document.getElementById("workspace-name"),
    launchAgentBtn: document.getElementById("launch-agent-btn"),
    copySetupBtn: document.getElementById("copy-setup-btn"),
    refreshBtn: document.getElementById("refresh-btn"),
    launcherPopover: document.getElementById("launcher-popover"),
    launcherCloseBtn: document.getElementById("launcher-close-btn"),
    launcherList: document.getElementById("launcher-list"),
    launcherInstallBox: document.getElementById("launcher-install-box"),
    usageRangeBar: document.getElementById("usage-range-bar"),
    usageBody: document.getElementById("usage-body"),
    localhostCount: document.getElementById("localhost-count"),
    localhostList: document.getElementById("localhost-list"),
    mcpCount: document.getElementById("mcp-count"),
    mcpList: document.getElementById("mcp-list"),
    configsCount: document.getElementById("configs-count"),
    configsList: document.getElementById("configs-list"),
    toast: document.getElementById("toast"),
    toastMessage: document.getElementById("toast-message"),
    toastActionBtn: document.getElementById("toast-action-btn"),
    toastDismissBtn: document.getElementById("toast-dismiss-btn")
  };

  const state = {
    loading: false,
    localhostError: null,
    agentsError: null,
    usageError: null,
    refreshSeq: 0,
    usage: null,
    usageRange: "today",
    usageGroup: "agent",
    launchableAgents: [],
    shareTargets: [],
    launcherOpen: false,
    launcherInstallAgent: null,
    launchingAgentKey: null,
    servers: [],
    mcpServers: [],
    configs: [],
    workspacePath: null,
    workspaceName: null,
    pendingStopKey: null,
    stoppingServerKey: null,
    pendingShareCardId: null,
    pendingShareTargetId: null,
    pendingShareConflict: null,
    sharingMCPKey: null,
    configDrawer: null,
    configDrawerSeq: 0,
    toastTimer: null,
    toastRafId: null,
    toastActionHandler: null,
    toastIsInteractive: false,
    toastRemainingMs: 0,
    toastTimerStartedAt: 0,
    toastHovered: false,
    toastFocused: false,
    toastReturnFocusEl: null
  };

  function getBridge() {
    return typeof window !== "undefined" && window.gotoo ? window.gotoo : null;
  }

  function t(key, vars) {
    return i18n.t(key, vars);
  }

  function isFocusWithin(container) {
    if (!container || typeof document === "undefined") return false;
    const active = document.activeElement;
    if (!active) return false;
    if (active === container) return true;
    if (typeof container.contains === "function") {
      return container.contains(active);
    }
    return false;
  }

  function safeFocus(el) {
    if (el && typeof el.focus === "function" && !el.disabled && !el.hidden) {
      el.focus();
      return true;
    }
    return false;
  }

  function safeDomId(prefix, raw) {
    return prefix + "-" + String(raw || "").replace(/[^A-Za-z0-9_-]/g, "_");
  }

  function setListRole(container, hasItems) {
    if (!container) return;
    if (hasItems) {
      container.setAttribute("role", "list");
    } else {
      container.removeAttribute("role");
    }
  }

  function clearToastTimer() {
    if (state.toastTimer) {
      clearTimeout(state.toastTimer);
      state.toastTimer = null;
    }
  }

  function clearToastRaf() {
    if (state.toastRafId !== null) {
      if (typeof cancelAnimationFrame === "function") {
        cancelAnimationFrame(state.toastRafId);
      }
      state.toastRafId = null;
    }
  }

  function scheduleToastTimer(ms) {
    clearToastTimer();
    state.toastRemainingMs = Math.max(0, Number(ms) || 0);
    state.toastTimerStartedAt = Date.now();
    state.toastTimer = setTimeout(function () {
      hideToast();
    }, state.toastRemainingMs);
  }

  function pauseToastTimer() {
    if (state.toastIsInteractive || !state.toastTimer) return;
    const elapsed = Math.max(0, Date.now() - state.toastTimerStartedAt);
    state.toastRemainingMs = Math.max(200, state.toastRemainingMs - elapsed);
    clearToastTimer();
  }

  function resumeToastTimer() {
    if (
      state.toastIsInteractive ||
      !els.toast ||
      els.toast.hidden ||
      state.toastTimer ||
      state.toastHovered ||
      state.toastFocused
    ) {
      return;
    }
    scheduleToastTimer(state.toastRemainingMs > 0 ? state.toastRemainingMs : 2800);
  }

  function hideToast() {
    const wasFocusedInside = isFocusWithin(els.toast);
    const returnFocusEl = state.toastReturnFocusEl;
    clearToastTimer();
    clearToastRaf();
    state.toastActionHandler = null;
    state.toastIsInteractive = false;
    state.toastRemainingMs = 0;
    state.toastTimerStartedAt = 0;
    state.toastHovered = false;
    state.toastFocused = false;
    state.toastReturnFocusEl = null;
    if (els.toastActionBtn) {
      els.toastActionBtn.hidden = true;
    }
    if (els.toastDismissBtn) {
      els.toastDismissBtn.hidden = true;
    }
    if (els.toast) {
      els.toast.hidden = true;
    }
    if (
      wasFocusedInside &&
      returnFocusEl &&
      (!document.contains || document.contains(returnFocusEl))
    ) {
      safeFocus(returnFocusEl);
    }
  }

  function showToast(message, isError, actionOptions) {
    if (!els.toast) return;
    clearToastTimer();
    clearToastRaf();

    if (
      typeof document !== "undefined" &&
      document.activeElement &&
      document.activeElement !== document.body &&
      !isFocusWithin(els.toast)
    ) {
      state.toastReturnFocusEl = document.activeElement;
    }

    const errorMode = Boolean(isError);
    els.toast.setAttribute("role", errorMode ? "alert" : "status");
    els.toast.setAttribute("aria-live", errorMode ? "assertive" : "polite");
    els.toast.classList.toggle("is-error", errorMode);

    const isInteractive = Boolean(actionOptions && typeof actionOptions.onClick === "function");
    state.toastIsInteractive = isInteractive;

    if (els.toastActionBtn) {
      if (isInteractive) {
        els.toastActionBtn.textContent = actionOptions.label || t("action.undo");
        els.toastActionBtn.title = actionOptions.title || t("action.undoTitle");
        els.toastActionBtn.setAttribute("aria-label", els.toastActionBtn.title);
        els.toastActionBtn.hidden = false;
        state.toastActionHandler = actionOptions.onClick;
      } else {
        els.toastActionBtn.hidden = true;
        state.toastActionHandler = null;
      }
    }

    if (els.toastDismissBtn) {
      if (isInteractive) {
        const dismissLabel = t("action.dismiss");
        els.toastDismissBtn.textContent = dismissLabel;
        els.toastDismissBtn.title = dismissLabel;
        els.toastDismissBtn.setAttribute("aria-label", dismissLabel);
        els.toastDismissBtn.hidden = false;
      } else {
        els.toastDismissBtn.hidden = true;
      }
    }

    els.toast.hidden = false;

    const targetEl = els.toastMessage || els.toast;
    if (typeof requestAnimationFrame === "function") {
      targetEl.textContent = "";
      state.toastRafId = requestAnimationFrame(function () {
        state.toastRafId = null;
        targetEl.textContent = message;
      });
    } else {
      targetEl.textContent = message;
    }

    if (!isInteractive) {
      state.toastRemainingMs = 2800;
      if (!state.toastHovered && !state.toastFocused) {
        scheduleToastTimer(2800);
      }
    } else {
      state.toastRemainingMs = 0;
    }
  }

  async function copyText(text, toastMessage) {
    if (!text) return;
    const bridge = getBridge();
    try {
      if (bridge && bridge.clipboard && typeof bridge.clipboard.writeText === "function") {
        await bridge.clipboard.writeText(text);
      } else if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        await navigator.clipboard.writeText(text);
      }
      showToast(toastMessage, false);
      if (bridge && bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(toastMessage, "success").catch(function () {});
      }
    } catch (_) {
      showToast(t("toast.copyFailed"), true);
    }
  }

  async function revealInGotoo(path) {
    if (!path) return;
    const bridge = getBridge();
    if (!bridge || !bridge.workspace || typeof bridge.workspace.revealInGotoo !== "function") {
      return;
    }
    try {
      await bridge.workspace.revealInGotoo(path);
    } catch (_) {
      showToast(t("toast.revealFailed"), true);
    }
  }

  function applyLayoutClasses() {
    if (!els.app) return;
    const width = els.app.clientWidth || window.innerWidth || 280;
    let tier = "medium";
    if (width >= 340) tier = "wide";
    else if (width < 246) tier = "compact";
    const isIconOnly = width < 246;
    els.app.classList.toggle("tier-wide", tier === "wide");
    els.app.classList.toggle("tier-medium", tier === "medium");
    els.app.classList.toggle("tier-compact", tier === "compact");
    els.app.classList.toggle("tier-icon-only", isIconOnly);
  }

  function createIconSVG(pathData) {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("class", "icon-svg");
    svg.setAttribute("viewBox", "0 0 16 16");
    svg.setAttribute("aria-hidden", "true");
    const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
    path.setAttribute("d", pathData);
    path.setAttribute("fill", "none");
    path.setAttribute("stroke", "currentColor");
    path.setAttribute("stroke-width", "1.35");
    path.setAttribute("stroke-linecap", "round");
    path.setAttribute("stroke-linejoin", "round");
    svg.appendChild(path);
    return svg;
  }

  function formatCompactTokens(count) {
    const num = Number(count) || 0;
    if (num >= 1_000_000_000) return (num / 1_000_000_000).toFixed(2) + "B";
    if (num >= 1_000_000) return (num / 1_000_000).toFixed(2) + "M";
    if (num >= 1_000) return (num / 1_000).toFixed(1) + "K";
    return String(Math.round(num));
  }

  function formatUSD(amount) {
    const num = Number(amount) || 0;
    if (num > 0 && num < 0.01) {
      return "$" + num.toFixed(4);
    }
    return "$" + num.toFixed(2);
  }

  function formatUptime(seconds) {
    if (seconds === null || seconds === undefined) return null;
    const num = Number(seconds);
    if (!Number.isFinite(num) || num < 0) return null;
    const whole = Math.floor(num);
    if (whole < 60) return whole + "s";
    const mins = Math.floor(whole / 60);
    if (mins < 60) return mins + "m";
    const hours = Math.floor(mins / 60);
    const remMins = mins % 60;
    if (hours < 24) return remMins > 0 ? hours + "h " + remMins + "m" : hours + "h";
    const days = Math.floor(hours / 24);
    const remHours = hours % 24;
    return remHours > 0 ? days + "d " + remHours + "h" : days + "d";
  }

  function renderWorkspaceHeader() {
    if (state.workspacePath) {
      els.workspaceName.textContent = state.workspaceName || state.workspacePath;
      els.workspacePill.title = t("workspace.title", { path: state.workspacePath });
    } else {
      els.workspaceName.textContent = t("workspace.none");
      els.workspacePill.title = t("workspace.noFolderTitle");
    }
    if (els.copySetupBtn) {
      els.copySetupBtn.disabled = !state.workspacePath || state.configs.length === 0;
    }
    if (els.launchAgentBtn) {
      els.launchAgentBtn.setAttribute("aria-expanded", state.launcherOpen ? "true" : "false");
    }
  }

  function extractErrorMessage(err) {
    if (err && typeof err.message === "string" && err.message.trim()) {
      return err.message.trim();
    }
    if (typeof err === "string" && err.trim()) {
      return err.trim();
    }
    return t("error.unknown");
  }

  function updateCountPill(pillEl, count, errorMessage, errorTitleKey) {
    if (!pillEl) return;
    if (errorMessage) {
      pillEl.textContent = "!";
      pillEl.classList.add("is-error");
      pillEl.title = t(errorTitleKey) + ": " + errorMessage;
      pillEl.setAttribute("aria-label", pillEl.title);
    } else {
      pillEl.textContent = String(count);
      pillEl.classList.remove("is-error");
      pillEl.removeAttribute("title");
      pillEl.removeAttribute("aria-label");
    }
  }

  function createErrorNote(titleText, detailText) {
    const note = document.createElement("div");
    note.className = "error-note";
    note.setAttribute("role", "alert");

    const body = document.createElement("div");
    body.className = "error-note-body";

    const title = document.createElement("span");
    title.className = "error-note-title";
    title.textContent = titleText;
    body.appendChild(title);

    if (detailText) {
      const detail = document.createElement("span");
      detail.className = "error-note-detail";
      detail.textContent = detailText;
      body.appendChild(detail);
    }

    const retryBtn = document.createElement("button");
    retryBtn.type = "button";
    retryBtn.className = "mini-btn is-danger has-icon";
    retryBtn.title = t("action.retryTitle");
    retryBtn.setAttribute("aria-label", retryBtn.title);
    retryBtn.appendChild(createIconSVG("M13 8a5 5 0 1 1-1.35-3.42M13 3.2v2.6h-2.6"));
    const retryLbl = document.createElement("span");
    retryLbl.className = "btn-label";
    retryLbl.textContent = t("action.retry");
    retryBtn.appendChild(retryLbl);
    retryBtn.addEventListener("click", function () {
      refreshAll();
    });

    note.appendChild(body);
    note.appendChild(retryBtn);
    return note;
  }

  // MARK: - Launcher Popover

  function setLauncherOpen(open) {
    const wasOpen = state.launcherOpen;
    const wasFocusedInside = isFocusWithin(els.launcherPopover);
    state.launcherOpen = Boolean(open);
    if (!state.launcherOpen) {
      state.launcherInstallAgent = null;
    }
    if (els.launchAgentBtn) {
      els.launchAgentBtn.setAttribute("aria-expanded", state.launcherOpen ? "true" : "false");
    }
    renderLauncherPopover();
    if (state.launcherOpen) {
      const items = els.launcherList
        ? Array.from(els.launcherList.querySelectorAll('[role="menuitem"]')).filter(function (item) {
            return !item.disabled;
          })
        : [];
      if (items.length > 0) {
        safeFocus(items[0]);
      } else {
        safeFocus(els.launcherCloseBtn);
      }
    } else if (wasOpen && wasFocusedInside) {
      safeFocus(els.launchAgentBtn);
    }
  }

  function renderLauncherPopover(options) {
    if (!els.launcherPopover || !els.launcherList || !els.launcherInstallBox) return;
    els.launcherPopover.hidden = !state.launcherOpen;
    if (!state.launcherOpen) return;

    const focusedAgent =
      (options && options.focusAgent) ||
      (isFocusWithin(els.launcherList) && document.activeElement && document.activeElement.dataset
        ? document.activeElement.dataset.agent || null
        : null);

    els.launcherList.replaceChildren();
    if (!state.workspacePath) {
      els.launcherList.removeAttribute("role");
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("launcher.noFolder");
      els.launcherList.appendChild(note);
      els.launcherInstallBox.hidden = true;
      return;
    }

    els.launcherList.setAttribute("role", "menu");
    const agents = state.launchableAgents.length > 0
      ? state.launchableAgents
      : [
          { agent: "claudeCode", displayName: "Claude Code", binaryName: "claude", installed: false, installCommand: "npm install -g @anthropic-ai/claude-code" },
          { agent: "codex", displayName: "Codex", binaryName: "codex", installed: false, installCommand: "npm install -g @openai/codex" },
          { agent: "geminiCLI", displayName: "Gemini CLI", binaryName: "gemini", installed: false, installCommand: "npm install -g @google/gemini-cli" },
          { agent: "copilot", displayName: "GitHub Copilot", binaryName: "copilot", installed: false, installCommand: "npm install -g @github/copilot" },
          { agent: "openCode", displayName: "OpenCode", binaryName: "opencode", installed: false, installCommand: "brew install opencode" }
        ];

    const activeAgentKey =
      focusedAgent &&
      agents.some(function (opt) {
        return String(opt.agent || "") === String(focusedAgent);
      })
        ? String(focusedAgent)
        : String((agents[0] && agents[0].agent) || "");

    const isLaunching = Boolean(state.launchingAgentKey);
    const frag = document.createDocumentFragment();
    let focusTarget = null;
    agents.forEach(function (opt) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "launcher-item";
      btn.setAttribute("role", "menuitem");
      btn.setAttribute("tabindex", String(opt.agent || "") === activeAgentKey ? "0" : "-1");
      btn.dataset.agent = opt.agent;
      btn.disabled = isLaunching;
      if (state.launchingAgentKey === String(opt.agent || "")) {
        btn.setAttribute("aria-busy", "true");
      }

      const left = document.createElement("span");
      left.className = "launcher-item-left";

      const dot = document.createElement("span");
      dot.className = "status-dot" + (opt.installed ? " is-installed" : "");
      dot.setAttribute("aria-hidden", "true");

      const name = document.createElement("span");
      name.className = "card-title";
      name.textContent = opt.displayName || opt.agent;

      left.appendChild(dot);
      left.appendChild(name);

      const badge = document.createElement("span");
      badge.className = "meta-badge";
      badge.textContent = opt.installed ? t("launcher.installed") : t("launcher.notInstalled");

      btn.appendChild(left);
      btn.appendChild(badge);
      btn.addEventListener("click", function () {
        launchAgent(opt);
      });
      if (focusedAgent && String(opt.agent || "") === String(focusedAgent)) {
        focusTarget = btn;
      }
      frag.appendChild(btn);
    });
    els.launcherList.appendChild(frag);
    if (focusTarget) {
      safeFocus(focusTarget);
    }

    els.launcherInstallBox.setAttribute("aria-live", "polite");
    els.launcherInstallBox.replaceChildren();
    if (state.launcherInstallAgent) {
      const info = state.launcherInstallAgent;
      const prompt = document.createElement("div");
      prompt.className = "mono-detail";
      prompt.textContent = t("launcher.installPrompt", {
        name: info.displayName || info.agent,
        binary: info.binaryName || info.agent
      });

      const cmd = document.createElement("div");
      cmd.className = "launcher-install-cmd";
      cmd.textContent = info.installCommand || "";

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "mini-btn has-icon";
      copyBtn.title = t("launcher.copyInstallTitle", { command: info.installCommand || "" });
      copyBtn.setAttribute("aria-label", copyBtn.title);
      copyBtn.appendChild(createIconSVG("M6 3.5h5.5a1.5 1.5 0 0 1 1.5 1.5v5.5M4.5 6H9a1.5 1.5 0 0 1 1.5 1.5V12A1.5 1.5 0 0 1 9 13.5H4.5A1.5 1.5 0 0 1 3 12V7.5A1.5 1.5 0 0 1 4.5 6z"));
      const lbl = document.createElement("span");
      lbl.className = "btn-label";
      lbl.textContent = t("launcher.copyInstall");
      copyBtn.appendChild(lbl);
      copyBtn.addEventListener("click", function () {
        copyText(info.installCommand, t("toast.copiedInstall"));
      });

      els.launcherInstallBox.appendChild(prompt);
      els.launcherInstallBox.appendChild(cmd);
      els.launcherInstallBox.appendChild(copyBtn);
      els.launcherInstallBox.hidden = false;
    } else {
      els.launcherInstallBox.hidden = true;
    }
  }

  async function launchAgent(option) {
    if (!option.installed) {
      state.launcherInstallAgent = option;
      renderLauncherPopover({ focusAgent: option.agent });
      return;
    }
    const agentKey = String(option.agent || "");
    if (state.launchingAgentKey) {
      return;
    }
    const bridge = getBridge();
    if (!bridge || !bridge.agents || typeof bridge.agents.launch !== "function") {
      return;
    }
    state.launchingAgentKey = agentKey;
    renderLauncherPopover();
    let restoreAgent = null;
    try {
      const res = await bridge.agents.launch({ agent: option.agent });
      if (res && res.installed === false) {
        state.launcherInstallAgent = res;
        restoreAgent = option.agent;
        return;
      }
      setLauncherOpen(false);
      const folder = state.workspaceName || state.workspacePath || "";
      const msg = (res && res.message) || t("toast.launchedAgent", { name: option.displayName, folder: folder });
      showToast(msg, false);
    } catch (err) {
      showToast(t("toast.launchFailed", { detail: extractErrorMessage(err) }), true);
    } finally {
      state.launchingAgentKey = null;
      renderLauncherPopover(restoreAgent ? { focusAgent: restoreAgent } : null);
    }
  }

  // MARK: - Usage Section

  function renderUsageSection(options) {
    if (!els.usageBody) return;
    const focusedGroup =
      (options && options.focusGroup) ||
      (isFocusWithin(els.usageBody) && document.activeElement && document.activeElement.dataset
        ? document.activeElement.dataset.group || null
        : null);

    els.usageBody.replaceChildren();

    let activeRangeId = "usage-range-" + state.usageRange;
    if (els.usageRangeBar) {
      els.usageRangeBar.querySelectorAll(".range-pill").forEach(function (btn) {
        const active = btn.dataset.range === state.usageRange;
        btn.classList.toggle("is-active", active);
        btn.setAttribute("aria-selected", active ? "true" : "false");
        btn.setAttribute("tabindex", active ? "0" : "-1");
        btn.setAttribute("aria-controls", "usage-body");
        if (active && btn.id) {
          activeRangeId = btn.id;
        }
      });
    }
    els.usageBody.setAttribute("role", "tabpanel");
    els.usageBody.setAttribute("aria-labelledby", activeRangeId);

    if (state.loading && !state.usage && !state.usageError && !state.agentsError) {
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("state.loading");
      els.usageBody.appendChild(note);
      return;
    }

    const usageErr = state.usageError || (!state.usage ? state.agentsError : null);
    if (usageErr) {
      els.usageBody.appendChild(createErrorNote(t("usage.error"), usageErr));
      return;
    }

    const rangeData = state.usage && state.usage[state.usageRange];
    const totals = (rangeData && rangeData.totals) || {
      inputTokens: 0,
      outputTokens: 0,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
      totalTokens: 0,
      estimatedCostUSD: 0,
      entryCount: 0
    };

    const card = document.createElement("article");
    card.className = "item-card";

    const metrics = document.createElement("div");
    metrics.className = "usage-metrics-row";

    const costBox = document.createElement("div");
    costBox.className = "usage-metric-box";
    const costLabel = document.createElement("span");
    costLabel.className = "usage-metric-label";
    costLabel.textContent = t("usage.costLabel");
    const costVal = document.createElement("span");
    costVal.className = "usage-metric-value";
    costVal.textContent = formatUSD(totals.estimatedCostUSD);
    costBox.appendChild(costLabel);
    costBox.appendChild(costVal);

    const tokenBox = document.createElement("div");
    tokenBox.className = "usage-metric-box";
    const tokenLabel = document.createElement("span");
    tokenLabel.className = "usage-metric-label";
    tokenLabel.textContent = t("usage.tokensLabel");
    const tokenVal = document.createElement("span");
    tokenVal.className = "usage-metric-value";
    tokenVal.textContent = formatCompactTokens(totals.totalTokens);
    tokenBox.appendChild(tokenLabel);
    tokenBox.appendChild(tokenVal);

    metrics.appendChild(costBox);
    metrics.appendChild(tokenBox);
    card.appendChild(metrics);

    const cacheTotal = (Number(totals.cacheReadTokens) || 0) + (Number(totals.cacheWriteTokens) || 0);
    const subline = document.createElement("div");
    subline.className = "mono-detail";
    subline.textContent =
      t("usage.inputShort", { count: formatCompactTokens(totals.inputTokens) }) +
      " · " +
      t("usage.outputShort", { count: formatCompactTokens(totals.outputTokens) }) +
      " · " +
      t("usage.cacheShort", { count: formatCompactTokens(cacheTotal) });
    card.appendChild(subline);

    if ((Number(totals.totalTokens) || 0) === 0) {
      const emptyNote = document.createElement("div");
      emptyNote.className = "mono-detail";
      emptyNote.textContent = t("usage.empty");
      card.appendChild(emptyNote);
      els.usageBody.appendChild(card);
      return;
    }

    const groupLabels = {
      agent: t("usage.group.agent"),
      project: t("usage.group.project"),
      model: t("usage.group.model"),
      day: t("usage.group.day")
    };
    const groupKeys = ["agent", "project", "model", "day"];
    const groupBar = document.createElement("div");
    groupBar.className = "usage-group-bar";
    groupBar.setAttribute("role", "tablist");
    groupBar.setAttribute("aria-label", t("usage.group.ariaLabel"));
    let focusGroupTab = null;
    groupKeys.forEach(function (groupKey) {
      const isActive = state.usageGroup === groupKey;
      const tab = document.createElement("button");
      tab.id = "usage-group-" + groupKey;
      tab.type = "button";
      tab.className = "group-tab" + (isActive ? " is-active" : "");
      tab.setAttribute("role", "tab");
      tab.setAttribute("aria-selected", isActive ? "true" : "false");
      tab.setAttribute("tabindex", isActive ? "0" : "-1");
      tab.setAttribute("aria-controls", "usage-breakdown-panel");
      tab.dataset.group = groupKey;
      tab.textContent = groupLabels[groupKey] || groupKey;
      tab.addEventListener("click", function () {
        state.usageGroup = groupKey;
        renderUsageSection({ focusGroup: groupKey });
      });
      if (focusedGroup === groupKey) {
        focusGroupTab = tab;
      }
      groupBar.appendChild(tab);
    });
    groupBar.addEventListener("keydown", function (ev) {
      const key = ev.key;
      if (key !== "ArrowLeft" && key !== "ArrowRight" && key !== "Home" && key !== "End") {
        return;
      }
      const currentTab =
        (ev.target && ev.target.closest ? ev.target.closest(".group-tab") : null) ||
        (isFocusWithin(groupBar) ? document.activeElement : null);
      const currentGroup = currentTab && currentTab.dataset ? currentTab.dataset.group : state.usageGroup;
      const idx = Math.max(0, groupKeys.indexOf(currentGroup));
      let nextIdx = idx;
      if (key === "ArrowRight") nextIdx = (idx + 1) % groupKeys.length;
      else if (key === "ArrowLeft") nextIdx = (idx - 1 + groupKeys.length) % groupKeys.length;
      else if (key === "Home") nextIdx = 0;
      else if (key === "End") nextIdx = groupKeys.length - 1;
      if (typeof ev.preventDefault === "function") ev.preventDefault();
      const nextGroup = groupKeys[nextIdx];
      state.usageGroup = nextGroup;
      renderUsageSection({ focusGroup: nextGroup });
    });
    card.appendChild(groupBar);

    let rows = [];
    if (rangeData) {
      if (state.usageGroup === "agent") rows = Array.isArray(rangeData.byAgent) ? rangeData.byAgent : [];
      else if (state.usageGroup === "project") rows = Array.isArray(rangeData.byProject) ? rangeData.byProject : [];
      else if (state.usageGroup === "model") rows = Array.isArray(rangeData.byModel) ? rangeData.byModel : [];
      else if (state.usageGroup === "day") {
        rows = Array.isArray(rangeData.byDay)
          ? rangeData.byDay.map(function (d) {
              return {
                key: d.date,
                label: d.date,
                totalTokens: d.totalTokens,
                estimatedCostUSD: d.estimatedCostUSD
              };
            })
          : [];
      }
    }

    const list = document.createElement("div");
    list.id = "usage-breakdown-panel";
    list.className = "usage-breakdown-list";
    list.setAttribute("role", "tabpanel");
    list.setAttribute("aria-labelledby", "usage-group-" + state.usageGroup);
    const maxTokens = rows.reduce(function (acc, item) {
      return Math.max(acc, Number(item.totalTokens) || 0);
    }, 1);

    rows.slice(0, 6).forEach(function (item) {
      const row = document.createElement("div");
      row.className = "usage-row";

      const top = document.createElement("div");
      top.className = "usage-row-top";

      const lbl = document.createElement("span");
      lbl.className = "usage-row-label";
      lbl.textContent = item.label || item.key || "";
      lbl.title = lbl.textContent;

      const stat = document.createElement("span");
      stat.className = "usage-row-stat";
      stat.textContent = formatCompactTokens(item.totalTokens) + " · " + formatUSD(item.estimatedCostUSD);

      top.appendChild(lbl);
      top.appendChild(stat);

      const track = document.createElement("div");
      track.className = "usage-bar-track";
      const fill = document.createElement("div");
      fill.className = "usage-bar-fill";
      const pct = Math.max(4, Math.min(100, Math.round(((Number(item.totalTokens) || 0) / maxTokens) * 100)));
      fill.style.width = pct + "%";
      track.appendChild(fill);

      row.appendChild(top);
      row.appendChild(track);
      list.appendChild(row);
    });

    card.appendChild(list);
    els.usageBody.appendChild(card);
    if (focusGroupTab) {
      safeFocus(focusGroupTab);
    }
  }

  // MARK: - Localhost Section

  function renderLocalhostSection(options) {
    const focusConfirmKey = options && options.focusConfirmKey ? String(options.focusConfirmKey) : null;
    const restoreStopKey = options && options.restoreStopKey ? String(options.restoreStopKey) : null;
    els.localhostList.replaceChildren();
    updateCountPill(els.localhostCount, state.servers.length, state.localhostError, "localhost.errorTitle");

    if (state.loading && state.servers.length === 0 && !state.localhostError) {
      setListRole(els.localhostList, false);
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("state.loading");
      els.localhostList.appendChild(note);
      return;
    }
    if (state.localhostError) {
      setListRole(els.localhostList, false);
      els.localhostList.appendChild(createErrorNote(t("localhost.error"), state.localhostError));
      return;
    }
    if (state.servers.length === 0) {
      setListRole(els.localhostList, false);
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("localhost.empty");
      els.localhostList.appendChild(note);
      return;
    }

    setListRole(els.localhostList, true);
    const frag = document.createDocumentFragment();
    let focusTarget = null;
    state.servers.forEach(function (srv) {
      const key = String(srv.pid) + ":" + String(srv.port);
      const confirmBarId = safeDomId("confirm-bar", key);
      const card = document.createElement("article");
      card.className = "item-card";
      card.setAttribute("role", "listitem");

      const top = document.createElement("div");
      top.className = "card-top";

      const titleGroup = document.createElement("div");
      titleGroup.className = "card-title-group";

      const dot = document.createElement("span");
      dot.className = "live-dot";
      dot.setAttribute("aria-hidden", "true");

      const portBadge = document.createElement("span");
      portBadge.className = "port-badge";
      portBadge.textContent = ":" + srv.port;

      const nameEl = document.createElement("span");
      nameEl.className = "card-title";
      nameEl.textContent = srv.processName || "server";
      nameEl.title = (srv.processName || "server") + " (" + t("localhost.pid", { pid: srv.pid }) + ")";

      titleGroup.appendChild(dot);
      titleGroup.appendChild(portBadge);
      titleGroup.appendChild(nameEl);

      const actions = document.createElement("div");
      actions.className = "card-actions";

      const openBtn = document.createElement("button");
      openBtn.type = "button";
      openBtn.className = "mini-btn has-icon";
      openBtn.dataset.action = "open-browser";
      openBtn.title = t("localhost.openBrowserTitle", { url: srv.url });
      openBtn.setAttribute("aria-label", openBtn.title);
      openBtn.appendChild(
        createIconSVG(
          "M9.5 3h3.5v3.5M13 3L7.5 8.5M11.5 9.2v2.6a1.2 1.2 0 0 1-1.2 1.2H4.2A1.2 1.2 0 0 1 3 11.8V5.7a1.2 1.2 0 0 1 1.2-1.2h2.6"
        )
      );
      const openLbl = document.createElement("span");
      openLbl.className = "btn-label";
      openLbl.textContent = t("localhost.openBrowser");
      openBtn.appendChild(openLbl);
      openBtn.addEventListener("click", function () {
        openLocalhostInBrowser(srv);
      });
      actions.appendChild(openBtn);

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "mini-btn has-icon";
      copyBtn.title = t("localhost.copyUrlTitle", { url: srv.url });
      copyBtn.setAttribute("aria-label", copyBtn.title);
      copyBtn.appendChild(createIconSVG("M6 3.5h5.5a1.5 1.5 0 0 1 1.5 1.5v5.5M4.5 6H9a1.5 1.5 0 0 1 1.5 1.5V12A1.5 1.5 0 0 1 9 13.5H4.5A1.5 1.5 0 0 1 3 12V7.5A1.5 1.5 0 0 1 4.5 6z"));
      const copyLbl = document.createElement("span");
      copyLbl.className = "btn-label";
      copyLbl.textContent = t("localhost.copyUrl");
      copyBtn.appendChild(copyLbl);
      copyBtn.addEventListener("click", function () {
        copyText(srv.url, t("toast.copiedUrl", { url: srv.url }));
      });
      actions.appendChild(copyBtn);

      if (srv.canStop) {
        const isStopping = Boolean(state.stoppingServerKey);
        const stopBtn = document.createElement("button");
        stopBtn.type = "button";
        stopBtn.className = "mini-btn is-danger has-icon";
        stopBtn.title = t("localhost.stopTitle", { name: srv.processName, port: srv.port });
        stopBtn.setAttribute("aria-label", stopBtn.title);
        stopBtn.setAttribute("aria-expanded", state.pendingStopKey === key ? "true" : "false");
        stopBtn.setAttribute("aria-controls", confirmBarId);
        stopBtn.dataset.stopKey = key;
        stopBtn.disabled = isStopping;
        if (state.stoppingServerKey === key) {
          stopBtn.setAttribute("aria-busy", "true");
        }
        stopBtn.appendChild(createIconSVG("M4.5 4.5h7v7h-7z"));
        const stopLbl = document.createElement("span");
        stopLbl.className = "btn-label";
        stopLbl.textContent = t("localhost.stop");
        stopBtn.appendChild(stopLbl);
        stopBtn.addEventListener("click", function () {
          if (state.stoppingServerKey) return;
          const opening = state.pendingStopKey !== key;
          state.pendingStopKey = opening ? key : null;
          renderLocalhostSection(opening ? { focusConfirmKey: key } : { restoreStopKey: key });
        });
        if (restoreStopKey === key) {
          focusTarget = stopBtn;
        }
        actions.appendChild(stopBtn);
      } else {
        const sysBadge = document.createElement("span");
        sysBadge.className = "meta-badge";
        sysBadge.textContent = t("localhost.protected");
        actions.appendChild(sysBadge);
      }

      top.appendChild(titleGroup);
      top.appendChild(actions);
      card.appendChild(top);

      const uptimeText = formatUptime(srv.uptimeSeconds);
      if (srv.projectName || uptimeText) {
        const metaBadges = document.createElement("div");
        metaBadges.className = "badge-row localhost-meta-row";
        if (srv.projectName) {
          const projectBadge = document.createElement("span");
          projectBadge.className = "meta-badge is-scope-workspace";
          projectBadge.textContent = srv.projectName;
          projectBadge.title = t("localhost.projectTitle", {
            path: srv.workingDirectory || srv.projectName
          });
          metaBadges.appendChild(projectBadge);
        }
        if (uptimeText) {
          const uptimeBadge = document.createElement("span");
          uptimeBadge.className = "meta-badge";
          uptimeBadge.textContent = uptimeText;
          uptimeBadge.title = t("localhost.uptimeTitle", { duration: uptimeText });
          metaBadges.appendChild(uptimeBadge);
        }
        card.appendChild(metaBadges);
      }

      const meta = document.createElement("div");
      meta.className = "mono-detail";
      meta.textContent = srv.url + " · " + t("localhost.pid", { pid: srv.pid });
      card.appendChild(meta);

      if (srv.commandSummary) {
        const cmdDetail = document.createElement("div");
        cmdDetail.className = "mono-detail localhost-cmd";
        cmdDetail.textContent = srv.commandSummary;
        cmdDetail.title = srv.commandSummary;
        card.appendChild(cmdDetail);
      }

      if (state.pendingStopKey === key) {
        const isStopping = Boolean(state.stoppingServerKey);
        const confirmBar = document.createElement("div");
        confirmBar.id = confirmBarId;
        confirmBar.className = "confirm-bar";
        confirmBar.dataset.confirmKey = key;

        const prompt = document.createElement("span");
        prompt.className = "confirm-text";
        prompt.textContent = t("localhost.confirmPrompt", { name: srv.processName, port: srv.port });

        const confirmActions = document.createElement("div");
        confirmActions.className = "card-actions";

        const confirmBtn = document.createElement("button");
        confirmBtn.type = "button";
        confirmBtn.className = "mini-btn is-danger";
        confirmBtn.textContent = t("localhost.confirmStop");
        confirmBtn.disabled = isStopping;
        if (state.stoppingServerKey === key) {
          confirmBtn.setAttribute("aria-busy", "true");
        }
        confirmBtn.addEventListener("click", function () {
          stopServer(srv);
        });

        const cancelBtn = document.createElement("button");
        cancelBtn.type = "button";
        cancelBtn.className = "mini-btn";
        cancelBtn.textContent = t("localhost.cancel");
        cancelBtn.disabled = isStopping;
        cancelBtn.addEventListener("click", function () {
          if (state.stoppingServerKey) return;
          const prevKey = state.pendingStopKey;
          state.pendingStopKey = null;
          renderLocalhostSection({ restoreStopKey: prevKey });
        });
        if (focusConfirmKey === key) {
          focusTarget = cancelBtn;
        }

        confirmActions.appendChild(confirmBtn);
        confirmActions.appendChild(cancelBtn);
        confirmBar.appendChild(prompt);
        confirmBar.appendChild(confirmActions);
        card.appendChild(confirmBar);
      }

      frag.appendChild(card);
    });
    els.localhostList.appendChild(frag);
    if (focusTarget) {
      safeFocus(focusTarget);
    }
  }

  // MARK: - MCP Section & Cross-Agent Sharing

  function eligibleShareTargetsFor(srv) {
    return state.shareTargets.filter(function (target) {
      return target.configPath !== srv.configPath;
    });
  }

  function renderMCPSection(options) {
    const wasShareSelectFocused =
      isFocusWithin(els.mcpList) &&
      document.activeElement &&
      document.activeElement.classList &&
      document.activeElement.classList.contains("share-select");
    const focusShareSelect = Boolean((options && options.focusShareSelect) || wasShareSelectFocused);
    const restoreShareCardId = options && options.restoreShareCardId ? String(options.restoreShareCardId) : null;

    els.mcpList.replaceChildren();
    updateCountPill(els.mcpCount, state.mcpServers.length, state.agentsError, "mcp.errorTitle");

    if (state.agentsError) {
      setListRole(els.mcpList, false);
      els.mcpList.appendChild(createErrorNote(t("mcp.error"), state.agentsError));
      return;
    }
    if (state.mcpServers.length === 0) {
      setListRole(els.mcpList, false);
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("mcp.empty");
      els.mcpList.appendChild(note);
      return;
    }

    setListRole(els.mcpList, true);
    const frag = document.createDocumentFragment();
    let focusTarget = null;
    state.mcpServers.forEach(function (srv) {
      const drawerId = safeDomId("share-drawer", srv.id);
      const isMissingExecutable = srv.executableStatus === "missing";
      const card = document.createElement("article");
      card.className = "item-card" + (isMissingExecutable ? " is-warning" : "");
      card.setAttribute("role", "listitem");

      const top = document.createElement("div");
      top.className = "card-top";

      const title = document.createElement("span");
      title.className = "card-title";
      title.textContent = srv.name || "";
      title.title = srv.name || "";

      const rightActions = document.createElement("div");
      rightActions.className = "card-actions";

      const transport = document.createElement("span");
      transport.className = "meta-badge";
      transport.textContent = srv.transport || "stdio";
      rightActions.appendChild(transport);

      const isSharing = Boolean(state.sharingMCPKey);
      const eligibleTargets = eligibleShareTargetsFor(srv);
      if (srv.configPath && eligibleTargets.length > 0) {
        const shareBtn = document.createElement("button");
        shareBtn.type = "button";
        shareBtn.className = "mini-btn has-icon";
        shareBtn.title = t("mcp.shareTitle", { name: srv.name || "" });
        shareBtn.setAttribute("aria-label", shareBtn.title);
        shareBtn.setAttribute("aria-expanded", state.pendingShareCardId === srv.id ? "true" : "false");
        shareBtn.setAttribute("aria-controls", drawerId);
        shareBtn.dataset.shareCardId = String(srv.id);
        shareBtn.disabled = isSharing;
        shareBtn.appendChild(createIconSVG("M8 2.8v6.4M5.4 5.4L8 2.8l2.6 2.6M3.5 9.5v2.3a1.2 1.2 0 0 0 1.2 1.2h6.6a1.2 1.2 0 0 0 1.2-1.2V9.5"));
        const shareLbl = document.createElement("span");
        shareLbl.className = "btn-label";
        shareLbl.textContent = t("mcp.share");
        shareBtn.appendChild(shareLbl);
        shareBtn.addEventListener("click", function () {
          if (state.sharingMCPKey) return;
          if (state.pendingShareCardId === srv.id) {
            state.pendingShareCardId = null;
            state.pendingShareTargetId = null;
            state.pendingShareConflict = null;
            renderMCPSection({ restoreShareCardId: srv.id });
          } else {
            state.pendingShareCardId = srv.id;
            state.pendingShareTargetId = eligibleTargets[0].clientId;
            state.pendingShareConflict = null;
            renderMCPSection({ focusShareSelect: true });
          }
        });
        if (restoreShareCardId === String(srv.id)) {
          focusTarget = shareBtn;
        }
        rightActions.appendChild(shareBtn);
      }

      top.appendChild(title);
      top.appendChild(rightActions);
      card.appendChild(top);

      const badges = document.createElement("div");
      badges.className = "badge-row";

      const clientBadge = document.createElement("span");
      clientBadge.className = "meta-badge";
      clientBadge.textContent = srv.clientDisplayName || srv.clientId || "";
      badges.appendChild(clientBadge);

      const scopeBadge = document.createElement("span");
      scopeBadge.className = "meta-badge" + (srv.scope === "workspace" ? " is-scope-workspace" : "");
      scopeBadge.textContent = srv.scope === "workspace" ? t("mcp.scope.workspace") : t("mcp.scope.global");
      badges.appendChild(scopeBadge);

      if (Array.isArray(srv.envKeys) && srv.envKeys.length > 0) {
        const envBadge = document.createElement("span");
        envBadge.className = "meta-badge";
        envBadge.textContent = t("mcp.envCount", { count: srv.envKeys.length });
        envBadge.title = srv.envKeys.join(", ");
        badges.appendChild(envBadge);
      }

      if (isMissingExecutable) {
        const warnBadge = document.createElement("span");
        warnBadge.className = "meta-badge is-warning has-icon";
        const warnTooltip = srv.command
          ? t("mcp.executableMissingTitle", { command: srv.command })
          : t("mcp.executableMissingEmptyTitle");
        warnBadge.title = warnTooltip;
        warnBadge.setAttribute("aria-label", warnTooltip);
        warnBadge.appendChild(createIconSVG("M8 2.6L13.6 12.6H2.4L8 2.6zM8 6.4v2.8M8 11.1h.01"));
        const warnLbl = document.createElement("span");
        warnLbl.className = "btn-label";
        warnLbl.textContent = t("mcp.executableMissing");
        warnBadge.appendChild(warnLbl);
        badges.appendChild(warnBadge);
      }

      card.appendChild(badges);

      const endpoint = srv.url || [srv.command].concat(srv.args || []).filter(Boolean).join(" ");
      if (endpoint) {
        const detail = document.createElement("div");
        detail.className = "mono-detail";
        detail.textContent = endpoint;
        detail.title = endpoint;
        card.appendChild(detail);
      }

      if (srv.configPath) {
        const revealBtn = document.createElement("button");
        revealBtn.type = "button";
        revealBtn.className = "card-link-btn";
        revealBtn.textContent = srv.configPath;
        revealBtn.title = t("mcp.revealConfigTitle", { path: srv.configPath });
        revealBtn.addEventListener("click", function () {
          revealInGotoo(srv.configPath);
        });
        card.appendChild(revealBtn);
      }

      if (state.pendingShareCardId === srv.id) {
        const drawer = document.createElement("div");
        drawer.id = drawerId;
        drawer.className = "share-drawer";
        drawer.dataset.shareCardId = String(srv.id);

        const heading = document.createElement("div");
        heading.className = "launcher-title";
        heading.textContent = t("mcp.shareHeading", { name: srv.name || "" });
        drawer.appendChild(heading);

        const selectedTarget =
          eligibleTargets.find(function (item) {
            return item.clientId === state.pendingShareTargetId;
          }) || eligibleTargets[0];

        const select = document.createElement("select");
        select.className = "share-select";
        select.setAttribute("aria-label", t("mcp.shareTargetLabel"));
        select.disabled = isSharing;
        eligibleTargets.forEach(function (target) {
          const opt = document.createElement("option");
          opt.value = target.clientId;
          opt.textContent = target.displayName + " (" + String(target.configFormat || "json").toUpperCase() + ")";
          if (selectedTarget && target.clientId === selectedTarget.clientId) {
            opt.selected = true;
          }
          select.appendChild(opt);
        });
        select.addEventListener("change", function () {
          if (state.sharingMCPKey) return;
          state.pendingShareTargetId = select.value;
          state.pendingShareConflict = null;
          renderMCPSection({ focusShareSelect: true });
        });
        if (focusShareSelect) {
          focusTarget = select;
        }
        drawer.appendChild(select);

        if (selectedTarget) {
          const preview = document.createElement("div");
          preview.className = "mono-detail";
          preview.textContent = t("mcp.sharePathPreview", { path: selectedTarget.configPath });
          preview.title = selectedTarget.configPath;
          drawer.appendChild(preview);
        }

        if (state.pendingShareConflict && selectedTarget) {
          const conflictMsg = document.createElement("div");
          conflictMsg.className = "confirm-text";
          conflictMsg.setAttribute("role", "alert");
          conflictMsg.textContent = t("mcp.shareConflict", {
            name: srv.name || "",
            client: selectedTarget.displayName
          });
          drawer.appendChild(conflictMsg);
        }

        const drawerActions = document.createElement("div");
        drawerActions.className = "share-drawer-actions";

        const confirmBtn = document.createElement("button");
        confirmBtn.type = "button";
        confirmBtn.className = "mini-btn" + (state.pendingShareConflict ? " is-danger" : "");
        confirmBtn.textContent = state.pendingShareConflict ? t("mcp.shareOverwrite") : t("mcp.shareConfirm");
        confirmBtn.disabled = isSharing;
        if (isSharing) {
          confirmBtn.setAttribute("aria-busy", "true");
        }
        confirmBtn.addEventListener("click", function () {
          if (!selectedTarget) return;
          shareMCPToTarget(srv, selectedTarget, Boolean(state.pendingShareConflict));
        });

        const cancelBtn = document.createElement("button");
        cancelBtn.type = "button";
        cancelBtn.className = "mini-btn";
        cancelBtn.textContent = t("localhost.cancel");
        cancelBtn.disabled = isSharing;
        cancelBtn.addEventListener("click", function () {
          if (state.sharingMCPKey) return;
          const prevCardId = state.pendingShareCardId;
          state.pendingShareCardId = null;
          state.pendingShareTargetId = null;
          state.pendingShareConflict = null;
          renderMCPSection({ restoreShareCardId: prevCardId });
        });

        drawerActions.appendChild(confirmBtn);
        drawerActions.appendChild(cancelBtn);
        drawer.appendChild(drawerActions);
        card.appendChild(drawer);
      }

      frag.appendChild(card);
    });
    els.mcpList.appendChild(frag);
    if (focusTarget) {
      safeFocus(focusTarget);
    }
  }

  async function shareMCPToTarget(srv, target, overwrite) {
    const shareKey = String(srv.id || srv.name || "") + ":" + String(target.clientId || "");
    if (state.sharingMCPKey) {
      return;
    }
    const bridge = getBridge();
    if (!bridge || !bridge.agents || typeof bridge.agents.shareMCP !== "function") {
      return;
    }
    state.sharingMCPKey = shareKey;
    renderMCPSection();
    try {
      const res = await bridge.agents.shareMCP({
        serverName: srv.name,
        sourceConfigPath: srv.configPath,
        targetClientId: target.clientId,
        overwrite: Boolean(overwrite)
      });
      state.pendingShareCardId = null;
      state.pendingShareTargetId = null;
      state.pendingShareConflict = null;

      const msg = t("toast.mcpShared", {
        name: (res && res.serverName) || srv.name,
        client: (res && res.targetClientDisplayName) || target.displayName
      });
      const shareId = res && res.shareId;
      const clientLabel = (res && res.targetClientDisplayName) || target.displayName;
      showToast(
        msg,
        false,
        shareId
          ? {
              label: t("action.undo"),
              title: t("action.undoTitle"),
              onClick: function () {
                undoMCPShare(shareId, clientLabel);
              }
            }
          : null
      );
      if (bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(msg, "success").catch(function () {});
      }
      await refreshAll();
    } catch (err) {
      const detail = extractErrorMessage(err);
      if (detail.indexOf("conflict:") === 0 || detail.toLowerCase().indexOf("already exists") !== -1) {
        state.pendingShareConflict = detail;
        return;
      }
      showToast(t("toast.mcpShareFailed", { detail: detail }), true);
    } finally {
      state.sharingMCPKey = null;
      renderMCPSection();
    }
  }

  async function undoMCPShare(shareId, clientLabel) {
    const bridge = getBridge();
    if (!bridge || !bridge.agents || typeof bridge.agents.undoMCPShare !== "function") {
      return;
    }
    try {
      await bridge.agents.undoMCPShare({ shareId: shareId });
      const msg = t("toast.mcpUndone", { client: clientLabel });
      showToast(msg, false);
      if (bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(msg, "success").catch(function () {});
      }
      await refreshAll();
    } catch (err) {
      showToast(t("toast.mcpUndoFailed", { detail: extractErrorMessage(err) }), true);
    }
  }

  // MARK: - Project Configs Section & Inline Config Drawer

  function localizedConfigKind(kind) {
    const key = "configs.kind." + String(kind || "settings");
    const val = t(key);
    return val === key ? String(kind || "") : val;
  }

  async function openConfigDrawer(cfg, mode) {
    if (!cfg || cfg.isDirectory || !cfg.relativePath) return;
    const desiredMode = mode === "edit" ? "edit" : "preview";
    const current = state.configDrawer;

    if (current && current.relativePath === cfg.relativePath) {
      if (current.saving) return;
      if (current.mode === desiredMode) {
        state.configDrawer = null;
        renderConfigsSection();
        return;
      }
      current.mode = desiredMode;
      renderConfigsSection();
      return;
    }

    const seq = ++state.configDrawerSeq;
    state.configDrawer = {
      relativePath: cfg.relativePath,
      absolutePath: cfg.absolutePath || "",
      mode: desiredMode,
      loading: true,
      saving: false,
      error: null,
      original: "",
      draft: "",
      loadSeq: seq
    };
    renderConfigsSection();

    const bridge = getBridge();
    if (!bridge || !bridge.agents || typeof bridge.agents.readConfig !== "function") {
      if (state.configDrawer && state.configDrawer.loadSeq === seq) {
        state.configDrawer.loading = false;
        state.configDrawer.error = t("error.unknown");
        renderConfigsSection();
      }
      return;
    }

    try {
      const res = await bridge.agents.readConfig({ relativePath: cfg.relativePath });
      if (!state.configDrawer || state.configDrawer.loadSeq !== seq) {
        return;
      }
      const content = res && typeof res.content === "string" ? res.content : "";
      state.configDrawer.loading = false;
      state.configDrawer.error = null;
      state.configDrawer.original = content;
      state.configDrawer.draft = content;
      renderConfigsSection();
    } catch (err) {
      if (!state.configDrawer || state.configDrawer.loadSeq !== seq) {
        return;
      }
      state.configDrawer.loading = false;
      state.configDrawer.error = extractErrorMessage(err);
      renderConfigsSection();
    }
  }

  async function saveConfigDrawer() {
    const drawer = state.configDrawer;
    if (!drawer || drawer.loading || drawer.saving || drawer.draft === drawer.original) {
      return;
    }
    const bridge = getBridge();
    if (!bridge || !bridge.agents || typeof bridge.agents.writeConfig !== "function") {
      return;
    }

    const targetPath = drawer.relativePath;
    const contentToSave = drawer.draft;
    drawer.saving = true;
    renderConfigsSection();

    try {
      const res = await bridge.agents.writeConfig({
        relativePath: targetPath,
        content: contentToSave
      });
      if (state.configDrawer && state.configDrawer.relativePath === targetPath) {
        state.configDrawer.original = contentToSave;
        state.configDrawer.draft = contentToSave;
        state.configDrawer.error = null;
      }
      const msg = t("toast.configSaved", { path: targetPath });
      const writeId = res && res.writeId;
      showToast(
        msg,
        false,
        writeId
          ? {
              label: t("action.undo"),
              title: t("configs.undoTitle"),
              onClick: function () {
                undoConfigWrite(writeId, targetPath);
              }
            }
          : null
      );
      if (bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(msg, "success").catch(function () {});
      }
    } catch (err) {
      showToast(t("toast.configSaveFailed", { detail: extractErrorMessage(err) }), true);
    } finally {
      if (state.configDrawer && state.configDrawer.relativePath === targetPath) {
        state.configDrawer.saving = false;
      }
      renderConfigsSection();
    }
  }

  async function undoConfigWrite(writeId, relativePath) {
    const bridge = getBridge();
    if (!bridge || !bridge.agents || typeof bridge.agents.undoConfigWrite !== "function") {
      return;
    }
    try {
      const res = await bridge.agents.undoConfigWrite({ writeId: writeId });
      if (
        state.configDrawer &&
        state.configDrawer.relativePath === relativePath &&
        res &&
        typeof res.content === "string"
      ) {
        state.configDrawer.original = res.content;
        state.configDrawer.draft = res.content;
        state.configDrawer.error = null;
        renderConfigsSection();
      }
      const msg = t("toast.configUndone", { path: (res && res.relativePath) || relativePath });
      showToast(msg, false);
      if (bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(msg, "success").catch(function () {});
      }
    } catch (err) {
      showToast(t("toast.configUndoFailed", { detail: extractErrorMessage(err) }), true);
    }
  }

  function renderConfigsSection() {
    els.configsList.replaceChildren();
    updateCountPill(els.configsCount, state.configs.length, state.agentsError, "configs.errorTitle");

    if (state.agentsError) {
      setListRole(els.configsList, false);
      els.configsList.appendChild(createErrorNote(t("configs.error"), state.agentsError));
      return;
    }
    if (!state.workspacePath) {
      setListRole(els.configsList, false);
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("configs.noWorkspace");
      els.configsList.appendChild(note);
      return;
    }
    if (state.configs.length === 0) {
      setListRole(els.configsList, false);
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("configs.empty");
      els.configsList.appendChild(note);
      return;
    }

    setListRole(els.configsList, true);
    const frag = document.createDocumentFragment();
    state.configs.forEach(function (cfg) {
      const drawer =
        !cfg.isDirectory && state.configDrawer && state.configDrawer.relativePath === cfg.relativePath
          ? state.configDrawer
          : null;
      const isDirty = Boolean(drawer && !drawer.loading && drawer.draft !== drawer.original);

      const card = document.createElement("article");
      card.className = "item-card";
      card.setAttribute("role", "listitem");

      const top = document.createElement("div");
      top.className = "card-top";

      const linkBtn = document.createElement("button");
      linkBtn.type = "button";
      linkBtn.className = "card-link-btn";
      linkBtn.textContent = cfg.relativePath || "";
      linkBtn.title = t("configs.revealTitle", { path: cfg.absolutePath || cfg.relativePath || "" });
      linkBtn.addEventListener("click", function () {
        revealInGotoo(cfg.absolutePath);
      });

      const actions = document.createElement("div");
      actions.className = "card-actions";

      if (!cfg.isDirectory) {
        const previewBtn = document.createElement("button");
        previewBtn.type = "button";
        previewBtn.className = "mini-btn has-icon" + (drawer && drawer.mode === "preview" ? " is-active" : "");
        previewBtn.dataset.action = "preview-config";
        previewBtn.title = t("configs.previewTitle", { path: cfg.relativePath || "" });
        previewBtn.setAttribute("aria-label", previewBtn.title);
        previewBtn.setAttribute("aria-expanded", drawer && drawer.mode === "preview" ? "true" : "false");
        previewBtn.disabled = Boolean(drawer && drawer.saving);
        previewBtn.appendChild(createIconSVG("M1.8 8s2.4-4 6.2-4 6.2 4 6.2 4-2.4 4-6.2 4-6.2-4-6.2-4zM8 6.3a1.7 1.7 0 1 0 0 3.4 1.7 1.7 0 0 0 0-3.4z"));
        const previewLbl = document.createElement("span");
        previewLbl.className = "btn-label";
        previewLbl.textContent = t("configs.preview");
        previewBtn.appendChild(previewLbl);
        previewBtn.addEventListener("click", function () {
          openConfigDrawer(cfg, "preview");
        });
        actions.appendChild(previewBtn);

        const editBtn = document.createElement("button");
        editBtn.type = "button";
        editBtn.className = "mini-btn has-icon" + (drawer && drawer.mode === "edit" ? " is-active" : "");
        editBtn.dataset.action = "edit-config";
        editBtn.title = t("configs.editTitle", { path: cfg.relativePath || "" });
        editBtn.setAttribute("aria-label", editBtn.title);
        editBtn.setAttribute("aria-expanded", drawer && drawer.mode === "edit" ? "true" : "false");
        editBtn.disabled = Boolean(drawer && drawer.saving);
        editBtn.appendChild(createIconSVG("M10.8 2.8l2.4 2.4-7.2 7.2-2.8.6.6-2.8 7-7.4z"));
        const editLbl = document.createElement("span");
        editLbl.className = "btn-label";
        editLbl.textContent = t("configs.edit");
        editBtn.appendChild(editLbl);
        editBtn.addEventListener("click", function () {
          openConfigDrawer(cfg, "edit");
        });
        actions.appendChild(editBtn);
      }

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "mini-btn has-icon";
      copyBtn.title = t("configs.copyPathTitle", { path: cfg.absolutePath || "" });
      copyBtn.setAttribute("aria-label", copyBtn.title);
      copyBtn.appendChild(createIconSVG("M6 3.5h5.5a1.5 1.5 0 0 1 1.5 1.5v5.5M4.5 6H9a1.5 1.5 0 0 1 1.5 1.5V12A1.5 1.5 0 0 1 9 13.5H4.5A1.5 1.5 0 0 1 3 12V7.5A1.5 1.5 0 0 1 4.5 6z"));
      copyBtn.addEventListener("click", function () {
        copyText(cfg.absolutePath, t("toast.copiedPath"));
      });
      actions.appendChild(copyBtn);

      top.appendChild(linkBtn);
      top.appendChild(actions);
      card.appendChild(top);

      const badges = document.createElement("div");
      badges.className = "badge-row";

      const agentBadge = document.createElement("span");
      agentBadge.className = "meta-badge is-scope-workspace";
      agentBadge.textContent = cfg.agentDisplayName || cfg.agent || "";
      badges.appendChild(agentBadge);

      const kindBadge = document.createElement("span");
      kindBadge.className = "meta-badge";
      kindBadge.textContent = localizedConfigKind(cfg.kind);
      badges.appendChild(kindBadge);

      card.appendChild(badges);

      if (drawer) {
        const drawerEl = document.createElement("div");
        drawerEl.className = "config-drawer";

        const drawerHeader = document.createElement("div");
        drawerHeader.className = "config-drawer-header";

        const modeGroup = document.createElement("div");
        modeGroup.className = "card-actions";

        const modePreviewBtn = document.createElement("button");
        modePreviewBtn.type = "button";
        modePreviewBtn.className = "mini-btn has-icon" + (drawer.mode === "preview" ? " is-active" : "");
        modePreviewBtn.title = t("configs.previewTitle", { path: cfg.relativePath || "" });
        modePreviewBtn.setAttribute("aria-label", modePreviewBtn.title);
        modePreviewBtn.disabled = drawer.saving;
        modePreviewBtn.appendChild(createIconSVG("M1.8 8s2.4-4 6.2-4 6.2 4 6.2 4-2.4 4-6.2 4-6.2-4-6.2-4zM8 6.3a1.7 1.7 0 1 0 0 3.4 1.7 1.7 0 0 0 0-3.4z"));
        const modePreviewLbl = document.createElement("span");
        modePreviewLbl.className = "btn-label";
        modePreviewLbl.textContent = t("configs.preview");
        modePreviewBtn.appendChild(modePreviewLbl);
        modePreviewBtn.addEventListener("click", function () {
          if (drawer.saving || drawer.mode === "preview") return;
          drawer.mode = "preview";
          renderConfigsSection();
        });
        modeGroup.appendChild(modePreviewBtn);

        const modeEditBtn = document.createElement("button");
        modeEditBtn.type = "button";
        modeEditBtn.className = "mini-btn has-icon" + (drawer.mode === "edit" ? " is-active" : "");
        modeEditBtn.title = t("configs.editTitle", { path: cfg.relativePath || "" });
        modeEditBtn.setAttribute("aria-label", modeEditBtn.title);
        modeEditBtn.disabled = drawer.saving;
        modeEditBtn.appendChild(createIconSVG("M10.8 2.8l2.4 2.4-7.2 7.2-2.8.6.6-2.8 7-7.4z"));
        const modeEditLbl = document.createElement("span");
        modeEditLbl.className = "btn-label";
        modeEditLbl.textContent = t("configs.edit");
        modeEditBtn.appendChild(modeEditLbl);
        modeEditBtn.addEventListener("click", function () {
          if (drawer.saving || drawer.mode === "edit") return;
          drawer.mode = "edit";
          renderConfigsSection();
        });
        modeGroup.appendChild(modeEditBtn);

        const dirtyBadge = document.createElement("span");
        dirtyBadge.className = "config-dirty-indicator";
        dirtyBadge.hidden = !isDirty;
        dirtyBadge.title = t("configs.unsaved");
        const dirtyDot = document.createElement("span");
        dirtyDot.className = "config-dirty-dot";
        dirtyDot.setAttribute("aria-hidden", "true");
        const dirtyLbl = document.createElement("span");
        dirtyLbl.className = "btn-label";
        dirtyLbl.textContent = t("configs.unsaved");
        dirtyBadge.appendChild(dirtyDot);
        dirtyBadge.appendChild(dirtyLbl);
        modeGroup.appendChild(dirtyBadge);

        const closeBtn = document.createElement("button");
        closeBtn.type = "button";
        closeBtn.className = "mini-btn has-icon";
        closeBtn.dataset.action = "close-config";
        closeBtn.title = t("configs.closeTitle");
        closeBtn.setAttribute("aria-label", closeBtn.title);
        closeBtn.disabled = drawer.saving;
        closeBtn.appendChild(createIconSVG("M4.2 4.2l7.6 7.6M11.8 4.2l-7.6 7.6"));
        const closeLbl = document.createElement("span");
        closeLbl.className = "btn-label";
        closeLbl.textContent = t("configs.close");
        closeBtn.appendChild(closeLbl);
        closeBtn.addEventListener("click", function () {
          if (drawer.saving) return;
          state.configDrawer = null;
          renderConfigsSection();
        });

        drawerHeader.appendChild(modeGroup);
        drawerHeader.appendChild(closeBtn);
        drawerEl.appendChild(drawerHeader);

        if (drawer.loading) {
          const loadingNote = document.createElement("div");
          loadingNote.className = "mono-detail";
          loadingNote.textContent = t("configs.loading");
          drawerEl.appendChild(loadingNote);
        } else if (drawer.error) {
          const errMsg = document.createElement("div");
          errMsg.className = "confirm-text";
          errMsg.setAttribute("role", "alert");
          errMsg.textContent = drawer.error;
          drawerEl.appendChild(errMsg);
        } else if (drawer.mode === "preview") {
          const pre = document.createElement("pre");
          pre.className = "config-preview";
          pre.textContent = drawer.draft.length > 0 ? drawer.draft : t("configs.emptyFile");
          drawerEl.appendChild(pre);
        } else {
          const editor = document.createElement("textarea");
          editor.className = "config-editor";
          editor.value = drawer.draft;
          editor.disabled = drawer.saving;
          editor.setAttribute("spellcheck", "false");
          editor.setAttribute("aria-label", t("configs.editorAriaLabel", { path: cfg.relativePath || "" }));

          const footer = document.createElement("div");
          footer.className = "config-drawer-actions";

          const revertBtn = document.createElement("button");
          revertBtn.type = "button";
          revertBtn.className = "mini-btn has-icon";
          revertBtn.dataset.action = "revert-config";
          revertBtn.title = t("configs.revertTitle");
          revertBtn.setAttribute("aria-label", revertBtn.title);
          revertBtn.disabled = !isDirty || drawer.saving;
          revertBtn.appendChild(createIconSVG("M4.2 6.5H10a2.8 2.8 0 1 1 0 5.6H6.5M6.2 4.3L4 6.5l2.2 2.2"));
          const revertLbl = document.createElement("span");
          revertLbl.className = "btn-label";
          revertLbl.textContent = t("configs.revert");
          revertBtn.appendChild(revertLbl);
          revertBtn.addEventListener("click", function () {
            if (drawer.saving) return;
            drawer.draft = drawer.original;
            renderConfigsSection();
          });

          const saveBtn = document.createElement("button");
          saveBtn.type = "button";
          saveBtn.className = "mini-btn is-primary has-icon";
          saveBtn.dataset.action = "save-config";
          saveBtn.title = t("configs.saveTitle");
          saveBtn.setAttribute("aria-label", saveBtn.title);
          saveBtn.disabled = !isDirty || drawer.saving;
          if (drawer.saving) {
            saveBtn.setAttribute("aria-busy", "true");
          }
          saveBtn.appendChild(createIconSVG("M3.5 8.2l3 3 6-6.4"));
          const saveLbl = document.createElement("span");
          saveLbl.className = "btn-label";
          saveLbl.textContent = t("configs.save");
          saveBtn.appendChild(saveLbl);
          saveBtn.addEventListener("click", function () {
            saveConfigDrawer();
          });

          editor.addEventListener("input", function () {
            drawer.draft = editor.value;
            const nowDirty = drawer.draft !== drawer.original;
            dirtyBadge.hidden = !nowDirty;
            revertBtn.disabled = !nowDirty || drawer.saving;
            saveBtn.disabled = !nowDirty || drawer.saving;
          });
          editor.addEventListener("keydown", function (ev) {
            if ((ev.metaKey || ev.ctrlKey) && String(ev.key || "").toLowerCase() === "s") {
              if (typeof ev.preventDefault === "function") {
                ev.preventDefault();
              }
              saveConfigDrawer();
            }
          });

          footer.appendChild(revertBtn);
          footer.appendChild(saveBtn);
          drawerEl.appendChild(editor);
          drawerEl.appendChild(footer);
        }

        card.appendChild(drawerEl);
      }

      frag.appendChild(card);
    });
    els.configsList.appendChild(frag);
  }

  function renderAll() {
    renderWorkspaceHeader();
    renderLauncherPopover();
    renderUsageSection();
    renderLocalhostSection();
    renderMCPSection();
    renderConfigsSection();
  }

  async function openLocalhostInBrowser(srv) {
    if (!srv || !srv.url) return;
    const bridge = getBridge();
    if (!bridge || !bridge.localhost || typeof bridge.localhost.openBrowser !== "function") {
      return;
    }
    try {
      await bridge.localhost.openBrowser({ url: srv.url });
    } catch (err) {
      showToast(t("toast.openBrowserFailed", { detail: extractErrorMessage(err) }), true);
    }
  }

  async function stopServer(srv) {
    const key = String(srv.pid) + ":" + String(srv.port);
    if (state.stoppingServerKey) {
      return;
    }
    const bridge = getBridge();
    if (!bridge || !bridge.localhost || typeof bridge.localhost.stop !== "function") {
      state.pendingStopKey = null;
      renderLocalhostSection();
      return;
    }
    state.stoppingServerKey = key;
    renderLocalhostSection();
    try {
      await bridge.localhost.stop({ pid: srv.pid, port: srv.port, confirmed: true });
      state.pendingStopKey = null;
      const msg = t("toast.stopped", { name: srv.processName, port: srv.port });
      showToast(msg, false);
      if (bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(msg, "success").catch(function () {});
      }
      await refreshAll();
    } catch (err) {
      const detail = err && err.message ? err.message : String(err);
      showToast(t("toast.stopFailed", { detail: detail }), true);
    } finally {
      state.stoppingServerKey = null;
      state.pendingStopKey = null;
      renderLocalhostSection();
    }
  }

  async function copySetupToFolder() {
    const bridge = getBridge();
    if (!bridge || !bridge.workspace || !bridge.agents) return;
    if (state.configs.length === 0) {
      showToast(t("toast.copySetupNone"), true);
      return;
    }
    try {
      const picked = await bridge.workspace.chooseFolder({
        title: t("dialog.chooseCopyTarget")
      });
      if (!picked || picked.cancelled || !picked.path) {
        return;
      }
      const res = await bridge.agents.copySetup({
        destinationDirectory: picked.path,
        relativePaths: state.configs.map(function (c) {
          return c.relativePath;
        }),
        overwrite: false
      });
      const copiedCount = Array.isArray(res && res.copiedPaths) ? res.copiedPaths.length : 0;
      const skippedCount = Array.isArray(res && res.skippedPaths) ? res.skippedPaths.length : 0;
      const folderName = String(picked.path).split("/").filter(Boolean).pop() || picked.path;
      const msg =
        skippedCount > 0
          ? t("toast.copySetupSkipped", { copied: copiedCount, skipped: skippedCount, folder: folderName })
          : t("toast.copySetupSuccess", { count: copiedCount, folder: folderName });
      showToast(msg, false);
      if (bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(msg, "success").catch(function () {});
      }
    } catch (err) {
      const detail = err && err.message ? err.message : String(err);
      showToast(t("toast.copySetupFailed", { detail: detail }), true);
    }
  }

  async function refreshAll() {
    const requestId = ++state.refreshSeq;
    state.loading = true;
    state.localhostError = null;
    state.agentsError = null;
    state.usageError = null;
    renderAll();

    const bridge = getBridge();
    if (!bridge) {
      state.loading = false;
      renderAll();
      return;
    }

    const localhostPromise =
      bridge.localhost && typeof bridge.localhost.list === "function"
        ? bridge.localhost.list({})
        : Promise.resolve({ servers: [] });

    const agentsPromise =
      bridge.agents && typeof bridge.agents.inspect === "function"
        ? bridge.agents.inspect({ includeGlobalMCP: true, includeUsage: false })
        : Promise.resolve(null);

    const usagePromise =
      bridge.agents && typeof bridge.agents.usage === "function"
        ? bridge.agents.usage({})
        : Promise.resolve(null);

    const results = await Promise.allSettled([localhostPromise, agentsPromise, usagePromise]);
    if (requestId !== state.refreshSeq) {
      return;
    }
    const localhostOutcome = results[0];
    const agentsOutcome = results[1];
    const usageOutcome = results[2];

    if (localhostOutcome.status === "fulfilled") {
      const localhostRes = localhostOutcome.value;
      state.servers = Array.isArray(localhostRes && localhostRes.servers) ? localhostRes.servers : [];
      state.localhostError = null;
    } else {
      state.servers = [];
      state.pendingStopKey = null;
      state.localhostError = extractErrorMessage(localhostOutcome.reason);
    }

    if (
      state.pendingStopKey &&
      !state.servers.some(function (srv) {
        return srv.canStop && String(srv.pid) + ":" + String(srv.port) === state.pendingStopKey;
      })
    ) {
      state.pendingStopKey = null;
    }

    if (agentsOutcome.status === "fulfilled") {
      const agentsRes = agentsOutcome.value;
      state.agentsError = null;
      if (agentsRes) {
        state.workspacePath = agentsRes.workspacePath || null;
        state.workspaceName = agentsRes.workspaceName || null;
        state.configs = Array.isArray(agentsRes.configs) ? agentsRes.configs : [];
        state.mcpServers = Array.isArray(agentsRes.mcpServers) ? agentsRes.mcpServers : [];
        state.launchableAgents = Array.isArray(agentsRes.launchableAgents) ? agentsRes.launchableAgents : [];
        state.shareTargets = Array.isArray(agentsRes.shareTargets) ? agentsRes.shareTargets : [];
        if (usageOutcome.status === "fulfilled" && !usageOutcome.value && agentsRes.usage) {
          state.usage = agentsRes.usage;
        }
      } else {
        state.workspacePath = null;
        state.workspaceName = null;
        state.configs = [];
        state.mcpServers = [];
        state.launchableAgents = [];
        state.shareTargets = [];
      }
    } else {
      state.configs = [];
      state.mcpServers = [];
      state.launchableAgents = [];
      state.shareTargets = [];
      state.agentsError = extractErrorMessage(agentsOutcome.reason);
    }

    if (state.pendingShareCardId) {
      const matchingMCP = state.mcpServers.find(function (srv) {
        return srv.id === state.pendingShareCardId;
      });
      if (!matchingMCP || !matchingMCP.configPath || eligibleShareTargetsFor(matchingMCP).length === 0) {
        state.pendingShareCardId = null;
        state.pendingShareTargetId = null;
        state.pendingShareConflict = null;
      }
    }

    if (state.configDrawer) {
      const matchingConfig = state.configs.find(function (cfg) {
        return !cfg.isDirectory && cfg.relativePath === state.configDrawer.relativePath;
      });
      if (!matchingConfig) {
        state.configDrawer = null;
      }
    }

    if (usageOutcome.status === "fulfilled") {
      state.usageError = null;
      if (usageOutcome.value) {
        state.usage = usageOutcome.value;
      } else if (agentsOutcome.status !== "fulfilled" || !agentsOutcome.value || !agentsOutcome.value.usage) {
        state.usage = null;
      }
    } else {
      state.usage = null;
      state.usageError = extractErrorMessage(usageOutcome.reason);
    }

    state.loading = false;
    renderAll();
  }

  function applyLocale(nextLocale) {
    i18n.setLocale(nextLocale);
    document.documentElement.lang = i18n.getLocale();
    i18n.applyDOM(document);
    renderAll();
  }

  function init() {
    const bridge = getBridge();
    const initialLocale =
      (bridge && bridge.i18n && typeof bridge.i18n.getLocale === "function" && bridge.i18n.getLocale()) ||
      (bridge && bridge.locale) ||
      document.documentElement.dataset.gotooLocale ||
      navigator.language ||
      "en";
    applyLocale(initialLocale);

    if (bridge && bridge.i18n && typeof bridge.i18n.onChange === "function") {
      bridge.i18n.onChange(function (loc) {
        applyLocale(loc);
      });
    }
    window.addEventListener("gotoo-locale", function (ev) {
      if (ev && ev.detail && ev.detail.locale) {
        applyLocale(ev.detail.locale);
      }
    });

    if (bridge && bridge.workspace && typeof bridge.workspace.onSelectionChange === "function") {
      bridge.workspace.onSelectionChange(function (payload) {
        const nextDir = payload && payload.activeDirectory && payload.activeDirectory.path;
        if (nextDir !== state.workspacePath) {
          state.pendingShareCardId = null;
          state.pendingShareTargetId = null;
          state.pendingShareConflict = null;
          state.pendingStopKey = null;
          state.configDrawer = null;
          refreshAll();
        }
      });
    }

    if (els.launchAgentBtn) {
      els.launchAgentBtn.addEventListener("click", function () {
        setLauncherOpen(!state.launcherOpen);
      });
    }
    if (els.launcherCloseBtn) {
      els.launcherCloseBtn.addEventListener("click", function () {
        setLauncherOpen(false);
      });
    }
    if (els.launcherList) {
      els.launcherList.addEventListener("keydown", function (ev) {
        const key = ev.key;
        if (key !== "ArrowDown" && key !== "ArrowUp" && key !== "Home" && key !== "End") {
          return;
        }
        const items = Array.from(els.launcherList.querySelectorAll('[role="menuitem"]')).filter(function (item) {
          return !item.disabled;
        });
        if (items.length === 0) return;
        const current =
          (ev.target && ev.target.closest ? ev.target.closest('[role="menuitem"]') : null) ||
          (isFocusWithin(els.launcherList) ? document.activeElement : null);
        const idx = Math.max(0, items.indexOf(current));
        let nextIdx = idx;
        if (key === "ArrowDown") nextIdx = (idx + 1) % items.length;
        else if (key === "ArrowUp") nextIdx = (idx - 1 + items.length) % items.length;
        else if (key === "Home") nextIdx = 0;
        else if (key === "End") nextIdx = items.length - 1;
        if (typeof ev.preventDefault === "function") ev.preventDefault();
        items.forEach(function (item, itemIdx) {
          item.setAttribute("tabindex", itemIdx === nextIdx ? "0" : "-1");
        });
        safeFocus(items[nextIdx]);
      });
    }
    if (els.usageRangeBar) {
      els.usageRangeBar.addEventListener("click", function (ev) {
        const btn = ev.target && ev.target.closest ? ev.target.closest(".range-pill") : null;
        if (!btn || !btn.dataset.range) return;
        state.usageRange = btn.dataset.range;
        renderUsageSection();
      });
      els.usageRangeBar.addEventListener("keydown", function (ev) {
        const key = ev.key;
        if (key !== "ArrowLeft" && key !== "ArrowRight" && key !== "Home" && key !== "End") {
          return;
        }
        const pills = Array.from(els.usageRangeBar.querySelectorAll(".range-pill"));
        if (pills.length === 0) return;
        const current =
          (ev.target && ev.target.closest ? ev.target.closest(".range-pill") : null) ||
          (isFocusWithin(els.usageRangeBar) ? document.activeElement : null);
        const idx = Math.max(0, pills.indexOf(current));
        let nextIdx = idx;
        if (key === "ArrowRight") nextIdx = (idx + 1) % pills.length;
        else if (key === "ArrowLeft") nextIdx = (idx - 1 + pills.length) % pills.length;
        else if (key === "Home") nextIdx = 0;
        else if (key === "End") nextIdx = pills.length - 1;
        if (typeof ev.preventDefault === "function") ev.preventDefault();
        const nextBtn = pills[nextIdx];
        if (!nextBtn || !nextBtn.dataset.range) return;
        state.usageRange = nextBtn.dataset.range;
        renderUsageSection();
        safeFocus(nextBtn);
      });
    }
    if (els.toastActionBtn) {
      els.toastActionBtn.addEventListener("click", function () {
        const handler = state.toastActionHandler;
        hideToast();
        if (typeof handler === "function") {
          handler();
        }
      });
    }
    if (els.toastDismissBtn) {
      els.toastDismissBtn.addEventListener("click", function () {
        hideToast();
      });
    }
    if (els.toast) {
      els.toast.addEventListener("mouseenter", function () {
        state.toastHovered = true;
        pauseToastTimer();
      });
      els.toast.addEventListener("mouseleave", function () {
        state.toastHovered = false;
        resumeToastTimer();
      });
      els.toast.addEventListener("focusin", function () {
        state.toastFocused = true;
        pauseToastTimer();
      });
      els.toast.addEventListener("focusout", function () {
        state.toastFocused = false;
        resumeToastTimer();
      });
    }
    if (els.copySetupBtn) {
      els.copySetupBtn.addEventListener("click", copySetupToFolder);
    }
    if (els.refreshBtn) {
      els.refreshBtn.addEventListener("click", refreshAll);
    }

    document.addEventListener("keydown", function (ev) {
      if (ev.key !== "Escape") return;
      if (state.launcherOpen) {
        setLauncherOpen(false);
        return;
      }
      if (state.pendingShareCardId) {
        if (!state.sharingMCPKey) {
          const drawer = els.mcpList ? els.mcpList.querySelector(".share-drawer") : null;
          const wasInside = isFocusWithin(drawer);
          const prevCardId = state.pendingShareCardId;
          state.pendingShareCardId = null;
          state.pendingShareTargetId = null;
          state.pendingShareConflict = null;
          renderMCPSection(wasInside ? { restoreShareCardId: prevCardId } : null);
        }
        return;
      }
      if (state.pendingStopKey) {
        if (!state.stoppingServerKey) {
          const confirmBar = els.localhostList ? els.localhostList.querySelector(".confirm-bar") : null;
          const wasInside = isFocusWithin(confirmBar);
          const prevKey = state.pendingStopKey;
          state.pendingStopKey = null;
          renderLocalhostSection(wasInside ? { restoreStopKey: prevKey } : null);
        }
        return;
      }
      if (state.configDrawer) {
        if (!state.configDrawer.saving) {
          state.configDrawer = null;
          renderConfigsSection();
        }
        return;
      }
      if (els.toast && !els.toast.hidden) {
        hideToast();
      }
    });

    applyLayoutClasses();
    if (typeof ResizeObserver === "function" && els.app) {
      const ro = new ResizeObserver(function () {
        applyLayoutClasses();
      });
      ro.observe(els.app);
    }
    window.addEventListener("resize", applyLayoutClasses);

    refreshAll();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init, { once: true });
  } else {
    init();
  }
})();
