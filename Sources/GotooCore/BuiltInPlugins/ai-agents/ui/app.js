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
    copySetupBtn: document.getElementById("copy-setup-btn"),
    refreshBtn: document.getElementById("refresh-btn"),
    localhostCount: document.getElementById("localhost-count"),
    localhostList: document.getElementById("localhost-list"),
    mcpCount: document.getElementById("mcp-count"),
    mcpList: document.getElementById("mcp-list"),
    configsCount: document.getElementById("configs-count"),
    configsList: document.getElementById("configs-list"),
    toast: document.getElementById("toast")
  };

  const state = {
    loading: false,
    localhostError: null,
    agentsError: null,
    servers: [],
    mcpServers: [],
    configs: [],
    workspacePath: null,
    workspaceName: null,
    pendingStopKey: null,
    toastTimer: null
  };

  function getBridge() {
    return typeof window !== "undefined" && window.gotoo ? window.gotoo : null;
  }

  function t(key, vars) {
    return i18n.t(key, vars);
  }

  function showToast(message, isError) {
    if (!els.toast) return;
    if (state.toastTimer) {
      clearTimeout(state.toastTimer);
      state.toastTimer = null;
    }
    els.toast.textContent = message;
    els.toast.classList.toggle("is-error", Boolean(isError));
    els.toast.hidden = false;
    state.toastTimer = setTimeout(function () {
      els.toast.hidden = true;
    }, 2800);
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

  function renderLocalhostSection() {
    els.localhostList.replaceChildren();
    updateCountPill(els.localhostCount, state.servers.length, state.localhostError, "localhost.errorTitle");

    if (state.loading && state.servers.length === 0 && !state.localhostError) {
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("state.loading");
      els.localhostList.appendChild(note);
      return;
    }
    if (state.localhostError) {
      els.localhostList.appendChild(createErrorNote(t("localhost.error"), state.localhostError));
      return;
    }
    if (state.servers.length === 0) {
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("localhost.empty");
      els.localhostList.appendChild(note);
      return;
    }

    const frag = document.createDocumentFragment();
    state.servers.forEach(function (srv) {
      const key = String(srv.pid) + ":" + String(srv.port);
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
        const stopBtn = document.createElement("button");
        stopBtn.type = "button";
        stopBtn.className = "mini-btn is-danger has-icon";
        stopBtn.title = t("localhost.stopTitle", { name: srv.processName, port: srv.port });
        stopBtn.setAttribute("aria-label", stopBtn.title);
        stopBtn.appendChild(createIconSVG("M4.5 4.5h7v7h-7z"));
        const stopLbl = document.createElement("span");
        stopLbl.className = "btn-label";
        stopLbl.textContent = t("localhost.stop");
        stopBtn.appendChild(stopLbl);
        stopBtn.addEventListener("click", function () {
          state.pendingStopKey = state.pendingStopKey === key ? null : key;
          renderLocalhostSection();
        });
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

      const meta = document.createElement("div");
      meta.className = "mono-detail";
      meta.textContent = srv.url + " · " + t("localhost.pid", { pid: srv.pid });
      card.appendChild(meta);

      if (state.pendingStopKey === key) {
        const confirmBar = document.createElement("div");
        confirmBar.className = "confirm-bar";

        const prompt = document.createElement("span");
        prompt.className = "confirm-text";
        prompt.textContent = t("localhost.confirmPrompt", { name: srv.processName, port: srv.port });

        const confirmActions = document.createElement("div");
        confirmActions.className = "card-actions";

        const confirmBtn = document.createElement("button");
        confirmBtn.type = "button";
        confirmBtn.className = "mini-btn is-danger";
        confirmBtn.textContent = t("localhost.confirmStop");
        confirmBtn.addEventListener("click", function () {
          stopServer(srv);
        });

        const cancelBtn = document.createElement("button");
        cancelBtn.type = "button";
        cancelBtn.className = "mini-btn";
        cancelBtn.textContent = t("localhost.cancel");
        cancelBtn.addEventListener("click", function () {
          state.pendingStopKey = null;
          renderLocalhostSection();
        });

        confirmActions.appendChild(confirmBtn);
        confirmActions.appendChild(cancelBtn);
        confirmBar.appendChild(prompt);
        confirmBar.appendChild(confirmActions);
        card.appendChild(confirmBar);
      }

      frag.appendChild(card);
    });
    els.localhostList.appendChild(frag);
  }

  function renderMCPSection() {
    els.mcpList.replaceChildren();
    updateCountPill(els.mcpCount, state.mcpServers.length, state.agentsError, "mcp.errorTitle");

    if (state.agentsError) {
      els.mcpList.appendChild(createErrorNote(t("mcp.error"), state.agentsError));
      return;
    }
    if (state.mcpServers.length === 0) {
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("mcp.empty");
      els.mcpList.appendChild(note);
      return;
    }

    const frag = document.createDocumentFragment();
    state.mcpServers.forEach(function (srv) {
      const card = document.createElement("article");
      card.className = "item-card";
      card.setAttribute("role", "listitem");

      const top = document.createElement("div");
      top.className = "card-top";

      const title = document.createElement("span");
      title.className = "card-title";
      title.textContent = srv.name || "";
      title.title = srv.name || "";

      const transport = document.createElement("span");
      transport.className = "meta-badge";
      transport.textContent = srv.transport || "stdio";

      top.appendChild(title);
      top.appendChild(transport);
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

      frag.appendChild(card);
    });
    els.mcpList.appendChild(frag);
  }

  function localizedConfigKind(kind) {
    const key = "configs.kind." + String(kind || "settings");
    const val = t(key);
    return val === key ? String(kind || "") : val;
  }

  function renderConfigsSection() {
    els.configsList.replaceChildren();
    updateCountPill(els.configsCount, state.configs.length, state.agentsError, "configs.errorTitle");

    if (state.agentsError) {
      els.configsList.appendChild(createErrorNote(t("configs.error"), state.agentsError));
      return;
    }
    if (!state.workspacePath) {
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("configs.noWorkspace");
      els.configsList.appendChild(note);
      return;
    }
    if (state.configs.length === 0) {
      const note = document.createElement("div");
      note.className = "empty-note";
      note.textContent = t("configs.empty");
      els.configsList.appendChild(note);
      return;
    }

    const frag = document.createDocumentFragment();
    state.configs.forEach(function (cfg) {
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

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "mini-btn has-icon";
      copyBtn.title = t("configs.copyPathTitle", { path: cfg.absolutePath || "" });
      copyBtn.setAttribute("aria-label", copyBtn.title);
      copyBtn.appendChild(createIconSVG("M6 3.5h5.5a1.5 1.5 0 0 1 1.5 1.5v5.5M4.5 6H9a1.5 1.5 0 0 1 1.5 1.5V12A1.5 1.5 0 0 1 9 13.5H4.5A1.5 1.5 0 0 1 3 12V7.5A1.5 1.5 0 0 1 4.5 6z"));
      copyBtn.addEventListener("click", function () {
        copyText(cfg.absolutePath, t("toast.copiedPath"));
      });

      top.appendChild(linkBtn);
      top.appendChild(copyBtn);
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
      frag.appendChild(card);
    });
    els.configsList.appendChild(frag);
  }

  function renderAll() {
    renderWorkspaceHeader();
    renderLocalhostSection();
    renderMCPSection();
    renderConfigsSection();
  }

  async function stopServer(srv) {
    const bridge = getBridge();
    state.pendingStopKey = null;
    if (!bridge || !bridge.localhost || typeof bridge.localhost.stop !== "function") {
      renderLocalhostSection();
      return;
    }
    try {
      await bridge.localhost.stop({ pid: srv.pid, port: srv.port, confirmed: true });
      const msg = t("toast.stopped", { name: srv.processName, port: srv.port });
      showToast(msg, false);
      if (bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(msg, "success").catch(function () {});
      }
      await refreshAll();
    } catch (err) {
      const detail = err && err.message ? err.message : String(err);
      showToast(t("toast.stopFailed", { detail: detail }), true);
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
    state.loading = true;
    state.localhostError = null;
    state.agentsError = null;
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
        ? bridge.agents.inspect({ includeGlobalMCP: true })
        : Promise.resolve(null);

    const results = await Promise.allSettled([localhostPromise, agentsPromise]);
    const localhostOutcome = results[0];
    const agentsOutcome = results[1];

    if (localhostOutcome.status === "fulfilled") {
      const localhostRes = localhostOutcome.value;
      state.servers = Array.isArray(localhostRes && localhostRes.servers) ? localhostRes.servers : [];
      state.localhostError = null;
    } else {
      state.servers = [];
      state.pendingStopKey = null;
      state.localhostError = extractErrorMessage(localhostOutcome.reason);
    }

    if (agentsOutcome.status === "fulfilled") {
      const agentsRes = agentsOutcome.value;
      state.agentsError = null;
      if (agentsRes) {
        state.workspacePath = agentsRes.workspacePath || null;
        state.workspaceName = agentsRes.workspaceName || null;
        state.configs = Array.isArray(agentsRes.configs) ? agentsRes.configs : [];
        state.mcpServers = Array.isArray(agentsRes.mcpServers) ? agentsRes.mcpServers : [];
      } else {
        state.workspacePath = null;
        state.workspaceName = null;
        state.configs = [];
        state.mcpServers = [];
      }
    } else {
      state.configs = [];
      state.mcpServers = [];
      state.agentsError = extractErrorMessage(agentsOutcome.reason);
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
          refreshAll();
        }
      });
    }

    if (els.copySetupBtn) {
      els.copySetupBtn.addEventListener("click", copySetupToFolder);
    }
    if (els.refreshBtn) {
      els.refreshBtn.addEventListener("click", refreshAll);
    }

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
