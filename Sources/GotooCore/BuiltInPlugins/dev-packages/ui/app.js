(function (root) {
  "use strict";

  function filterPackages(packages, options) {
    if (!Array.isArray(packages)) return [];
    const opts = options || {};
    const selectedManager = opts.selectedManager || "all";
    const selectedTidy = opts.selectedTidy || null;
    const sortBy = opts.sortBy || "size";
    const q = String(opts.searchQuery || "").trim().toLowerCase();

    const list = packages.filter(function (pkg) {
      if (!pkg) return false;
      if (selectedManager !== "all" && pkg.manager !== selectedManager) {
        return false;
      }
      if (selectedTidy === "orphan" && !pkg.isOrphanDependency) {
        return false;
      }
      if (selectedTidy === "duplicate" && !pkg.duplicateGroupKey) {
        return false;
      }
      if (selectedTidy === "unused" && !pkg.isUnused) {
        return false;
      }
      if (!q) return true;
      return (
        String(pkg.name || "").toLowerCase().includes(q) ||
        String(pkg.managerDisplayName || pkg.manager || "").toLowerCase().includes(q) ||
        String(pkg.description || "").toLowerCase().includes(q) ||
        String(pkg.duplicateGroupKey || "").toLowerCase().includes(q)
      );
    });

    list.sort(function (a, b) {
      if (sortBy === "size") {
        const sa = typeof a.sizeBytes === "number" ? a.sizeBytes : -1;
        const sb = typeof b.sizeBytes === "number" ? b.sizeBytes : -1;
        if (sa !== sb) return sb - sa;
      }
      return String(a.name || "").localeCompare(String(b.name || ""));
    });
    return list;
  }

  function computeTidyCounts(packages, selectedManager) {
    const counts = { orphan: 0, duplicate: 0, unused: 0 };
    if (!Array.isArray(packages)) return counts;
    const manager = selectedManager || "all";
    packages.forEach(function (pkg) {
      if (!pkg) return;
      if (manager !== "all" && pkg.manager !== manager) return;
      if (pkg.isOrphanDependency) counts.orphan += 1;
      if (pkg.duplicateGroupKey) counts.duplicate += 1;
      if (pkg.isUnused) counts.unused += 1;
    });
    return counts;
  }

  const exportedHelpers = {
    filterPackages: filterPackages,
    computeTidyCounts: computeTidyCounts
  };

  if (typeof module === "object" && module.exports) {
    module.exports = exportedHelpers;
  }
  if (root && typeof root === "object") {
    root.GotooPackagesLogic = exportedHelpers;
  }

  if (typeof document === "undefined" || typeof window === "undefined") {
    return;
  }

  const i18n = window.GotooPackagesI18n;
  if (!i18n) {
    return;
  }

  const els = {
    app: document.getElementById("app"),
    searchInput: document.getElementById("search-input"),
    sortBtn: document.getElementById("sort-btn"),
    sortLabel: document.getElementById("sort-label"),
    saveListBtn: document.getElementById("save-list-btn"),
    copyListBtn: document.getElementById("copy-list-btn"),
    refreshBtn: document.getElementById("refresh-btn"),
    summaryStrip: document.getElementById("summary-strip"),
    managerChips: document.getElementById("manager-chips"),
    tidySection: document.getElementById("tidy-section"),
    tidyChips: document.getElementById("tidy-chips"),
    tidyActionBar: document.getElementById("tidy-action-bar"),
    cacheSection: document.getElementById("cache-section"),
    cacheChips: document.getElementById("cache-chips"),
    filterStatus: document.getElementById("filter-status"),
    packageList: document.getElementById("package-list"),
    packageListStatus: document.getElementById("package-list-status"),
    packageListItems: document.getElementById("package-list-items"),
    toast: document.getElementById("toast"),
    toastStatusLive: document.getElementById("toast-status-live"),
    toastAlertLive: document.getElementById("toast-alert-live")
  };

  const state = {
    loading: false,
    exporting: false,
    error: null,
    report: null,
    selectedManager: "all",
    selectedTidy: null,
    searchQuery: "",
    sortBy: "size",
    toastTimer: null,
    toastPersistent: false,
    toastHovered: false,
    toastFocused: false,
    toastReturnFocusEl: null,
    searchAnnounceTimer: null
  };

  function getBridge() {
    return typeof window !== "undefined" && window.gotoo ? window.gotoo : null;
  }

  function t(key, vars) {
    return i18n.t(key, vars);
  }

  function formatBytes(bytes) {
    if (typeof bytes !== "number" || !Number.isFinite(bytes) || bytes < 0) {
      return t("pkg.sizeUnknown");
    }
    if (bytes < 1024) return bytes + " B";
    const units = ["KB", "MB", "GB", "TB"];
    let value = bytes / 1024;
    let idx = 0;
    while (value >= 1024 && idx < units.length - 1) {
      value /= 1024;
      idx += 1;
    }
    return (value >= 100 ? Math.round(value) : value.toFixed(1)) + " " + units[idx];
  }

  function focusElementSafely(el) {
    if (!el || typeof el.focus !== "function" || el.disabled || el.hidden) {
      return false;
    }
    try {
      el.focus({ preventScroll: true });
    } catch (_) {
      el.focus();
    }
    return true;
  }

  function pauseToastTimer() {
    if (state.toastTimer) {
      clearTimeout(state.toastTimer);
      state.toastTimer = null;
    }
  }

  function resumeToastTimer() {
    if (
      els.toast &&
      !els.toast.hidden &&
      !state.toastPersistent &&
      !state.toastTimer &&
      !state.toastHovered &&
      !state.toastFocused
    ) {
      state.toastTimer = setTimeout(function () {
        hideToast(false);
      }, 2600);
    }
  }

  function hideToast(restoreFocus) {
    pauseToastTimer();
    const shouldRestoreFocus = Boolean(
      restoreFocus &&
        els.toast &&
        document.activeElement &&
        typeof els.toast.contains === "function" &&
        els.toast.contains(document.activeElement)
    );
    const returnTarget = state.toastReturnFocusEl;
    state.toastPersistent = false;
    state.toastHovered = false;
    state.toastFocused = false;
    state.toastReturnFocusEl = null;
    if (els.toast) {
      els.toast.hidden = true;
      els.toast.classList.remove("is-error");
    }
    if (shouldRestoreFocus) {
      if (!focusElementSafely(returnTarget)) {
        if (!focusElementSafely(els.saveListBtn)) {
          focusElementSafely(els.searchInput);
        }
      }
    }
  }

  function announceToastMessage(message, isError) {
    if (isError) {
      if (els.toastStatusLive) els.toastStatusLive.textContent = "";
      if (els.toastAlertLive) {
        els.toastAlertLive.textContent = "";
        els.toastAlertLive.textContent = message;
      }
    } else {
      if (els.toastAlertLive) els.toastAlertLive.textContent = "";
      if (els.toastStatusLive) {
        els.toastStatusLive.textContent = "";
        els.toastStatusLive.textContent = message;
      }
    }
  }

  function showToast(message, isError, revealTargetPath) {
    if (!els.toast) return;
    pauseToastTimer();
    const active = document.activeElement;
    const isInsideToast = Boolean(
      active && typeof els.toast.contains === "function" && els.toast.contains(active)
    );
    if (active && active !== document.body && !isInsideToast) {
      state.toastReturnFocusEl = active;
    } else if (revealTargetPath && els.saveListBtn && !state.toastReturnFocusEl) {
      state.toastReturnFocusEl = els.saveListBtn;
    }

    els.toast.replaceChildren();
    const textSpan = document.createElement("span");
    textSpan.className = "toast-text";
    textSpan.textContent = message;
    els.toast.appendChild(textSpan);

    const isInteractive = Boolean(revealTargetPath);
    if (isInteractive) {
      const actions = document.createElement("div");
      actions.className = "toast-actions";

      const revealBtn = document.createElement("button");
      revealBtn.type = "button";
      revealBtn.className = "toast-reveal-btn";
      revealBtn.textContent = t("export.reveal");
      revealBtn.title = t("export.revealTitle");
      revealBtn.setAttribute("aria-label", t("export.revealTitle"));
      revealBtn.addEventListener("click", function () {
        revealPath(revealTargetPath);
      });
      actions.appendChild(revealBtn);

      const dismissBtn = document.createElement("button");
      dismissBtn.type = "button";
      dismissBtn.className = "toast-dismiss-btn";
      dismissBtn.textContent = t("toast.dismiss");
      dismissBtn.title = t("toast.dismissTitle");
      dismissBtn.setAttribute("aria-label", t("toast.dismissTitle"));
      dismissBtn.addEventListener("click", function () {
        hideToast(true);
      });
      actions.appendChild(dismissBtn);

      els.toast.appendChild(actions);
    }

    els.toast.classList.toggle("is-error", Boolean(isError));
    els.toast.hidden = false;
    state.toastPersistent = isInteractive;
    state.toastFocused = Boolean(
      document.activeElement &&
        typeof els.toast.contains === "function" &&
        els.toast.contains(document.activeElement)
    );

    announceToastMessage(message, Boolean(isError));

    if (!isInteractive && !state.toastHovered && !state.toastFocused) {
      state.toastTimer = setTimeout(function () {
        hideToast(false);
      }, 2600);
    }
  }

  async function copyCommand(command) {
    if (!command) return;
    const bridge = getBridge();
    try {
      if (bridge && bridge.clipboard && typeof bridge.clipboard.writeText === "function") {
        await bridge.clipboard.writeText(command);
      } else if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        await navigator.clipboard.writeText(command);
      }
      showToast(t("toast.copied", { command: command }), false);
      if (bridge && bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(t("status.copiedCommand", { command: command }), "success").catch(function () {});
      }
    } catch (_) {
      showToast(t("toast.copyFailed"), true);
    }
  }

  async function revealPath(path) {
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

  function localizedReason(reason) {
    const key = "pkg.reason." + String(reason || "installed");
    const translated = t(key);
    return translated === key ? String(reason || "") : translated;
  }

  function renderSummary() {
    els.summaryStrip.replaceChildren();
    if (!state.report) return;
    const items = [
      t("summary.packages", { count: state.report.totalPackageCount || 0 }),
      t("summary.disk", { size: formatBytes(state.report.totalSizeBytes || 0) }),
      t("summary.cache", { size: formatBytes(state.report.totalCacheBytes || 0) })
    ];
    items.forEach(function (label) {
      const span = document.createElement("span");
      span.className = "summary-pill";
      span.textContent = label;
      els.summaryStrip.appendChild(span);
    });
  }

  function isManagerError(mgr) {
    return Boolean(mgr && (mgr.status === "failed" || mgr.status === "timed_out"));
  }

  function managerErrorDetail(mgr) {
    if (mgr && typeof mgr.errorMessage === "string" && mgr.errorMessage.trim()) {
      return mgr.errorMessage.trim();
    }
    if (mgr && mgr.status === "timed_out") {
      return t("error.timedOutFallback");
    }
    return t("error.unknown");
  }

  function getFailedManagers() {
    if (!state.report || !Array.isArray(state.report.managers)) return [];
    return state.report.managers.filter(function (m) {
      return m && m.available && isManagerError(m);
    });
  }

  function renderManagerChips() {
    els.managerChips.replaceChildren();
    if (!state.report || !Array.isArray(state.report.managers)) return;

    const available = state.report.managers.filter(function (m) {
      return m && m.available;
    });

    const allBtn = document.createElement("button");
    allBtn.type = "button";
    allBtn.className = "chip-btn" + (state.selectedManager === "all" ? " is-active" : "");
    allBtn.dataset.managerId = "all";
    allBtn.setAttribute("data-manager-id", "all");
    allBtn.setAttribute("aria-pressed", state.selectedManager === "all" ? "true" : "false");
    allBtn.textContent = t("filter.all") + " (" + (state.report.totalPackageCount || 0) + ")";
    allBtn.addEventListener("click", function () {
      state.selectedManager = "all";
      renderAll();
      announceFilterStatus();
    });
    els.managerChips.appendChild(allBtn);

    available.forEach(function (mgr) {
      const failed = isManagerError(mgr);
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className =
        "chip-btn" +
        (state.selectedManager === mgr.id ? " is-active" : "") +
        (failed ? " is-error" : "");
      btn.dataset.managerId = mgr.id;
      btn.setAttribute("data-manager-id", mgr.id);
      btn.setAttribute("aria-pressed", state.selectedManager === mgr.id ? "true" : "false");
      if (failed) {
        const warnDot = document.createElement("span");
        warnDot.className = "chip-warn-dot";
        warnDot.setAttribute("aria-hidden", "true");
        warnDot.textContent = "!";
        const label = document.createElement("span");
        label.className = "chip-label";
        label.textContent = mgr.displayName || mgr.id || "";
        btn.appendChild(warnDot);
        btn.appendChild(label);
        const detail = managerErrorDetail(mgr);
        const titleKey = mgr.status === "timed_out" ? "manager.timedOutTitle" : "manager.failedTitle";
        btn.title = t(titleKey, { name: mgr.displayName || mgr.id || "", detail: detail });
        btn.setAttribute("aria-label", btn.title);
      } else {
        btn.textContent = mgr.displayName + " (" + (mgr.packageCount || 0) + ")";
      }
      btn.addEventListener("click", function () {
        state.selectedManager = mgr.id;
        renderAll();
        announceFilterStatus();
      });
      els.managerChips.appendChild(btn);
    });
  }

  function renderTidyChips() {
    if (!els.tidySection || !els.tidyChips || !els.tidyActionBar) return;
    els.tidyChips.replaceChildren();
    els.tidyActionBar.replaceChildren();
    els.tidyActionBar.hidden = true;

    if (!state.report || !Array.isArray(state.report.packages)) {
      els.tidySection.hidden = true;
      return;
    }

    const counts = computeTidyCounts(state.report.packages, state.selectedManager);
    const totalSignals = counts.orphan + counts.duplicate + counts.unused;
    if (totalSignals === 0 && !state.selectedTidy) {
      els.tidySection.hidden = true;
      return;
    }
    els.tidySection.hidden = false;

    const specs = [
      { id: "orphan", labelKey: "tidy.orphan", titleKey: "tidy.orphanTitle", count: counts.orphan },
      { id: "duplicate", labelKey: "tidy.duplicate", titleKey: "tidy.duplicateTitle", count: counts.duplicate },
      { id: "unused", labelKey: "tidy.unused", titleKey: "tidy.unusedTitle", count: counts.unused }
    ];

    specs.forEach(function (spec) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "chip-btn" + (state.selectedTidy === spec.id ? " is-active" : "");
      btn.dataset.tidyFilter = spec.id;
      btn.setAttribute("data-tidy-filter", spec.id);
      btn.textContent = t(spec.labelKey) + " (" + spec.count + ")";
      btn.title = t(spec.titleKey);
      btn.setAttribute("aria-pressed", state.selectedTidy === spec.id ? "true" : "false");
      btn.addEventListener("click", function () {
        state.selectedTidy = state.selectedTidy === spec.id ? null : spec.id;
        renderAll();
        announceFilterStatus();
      });
      els.tidyChips.appendChild(btn);
    });

    if (state.selectedTidy === "orphan" && counts.orphan > 0) {
      const autoremoveBtn = document.createElement("button");
      autoremoveBtn.id = "copy-autoremove-btn";
      autoremoveBtn.type = "button";
      autoremoveBtn.className = "row-action-btn";
      autoremoveBtn.title = t("tidy.autoremoveTitle");
      autoremoveBtn.setAttribute("aria-label", t("tidy.autoremoveTitle"));
      autoremoveBtn.appendChild(createCopyIconSVG());
      const lbl = document.createElement("span");
      lbl.className = "btn-label";
      lbl.textContent = t("tidy.autoremoveLabel");
      autoremoveBtn.appendChild(lbl);
      autoremoveBtn.addEventListener("click", function () {
        copyCommand("brew autoremove");
      });
      els.tidyActionBar.appendChild(autoremoveBtn);
      els.tidyActionBar.hidden = false;
    }
  }

  function renderCaches() {
    els.cacheChips.replaceChildren();
    if (!state.report || !Array.isArray(state.report.managers)) {
      els.cacheSection.hidden = true;
      return;
    }
    const withCaches = state.report.managers.filter(function (m) {
      return m && m.available && typeof m.cacheSizeBytes === "number" && m.cacheSizeBytes > 0;
    });
    if (withCaches.length === 0) {
      els.cacheSection.hidden = true;
      return;
    }
    els.cacheSection.hidden = false;
    withCaches.forEach(function (mgr) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "chip-btn";
      const visibleLabel = mgr.displayName + " · " + formatBytes(mgr.cacheSizeBytes);
      btn.textContent = visibleLabel;
      btn.title = t("cache.chipTitle", { command: mgr.cacheCleanupCommand });
      btn.setAttribute(
        "aria-label",
        t("cache.chipAriaLabel", { label: visibleLabel, command: mgr.cacheCleanupCommand })
      );
      btn.addEventListener("click", function () {
        copyCommand(mgr.cacheCleanupCommand);
      });
      els.cacheChips.appendChild(btn);
    });
  }

  function filteredPackages() {
    if (!state.report || !Array.isArray(state.report.packages)) return [];
    return filterPackages(state.report.packages, {
      selectedManager: state.selectedManager,
      selectedTidy: state.selectedTidy,
      searchQuery: state.searchQuery,
      sortBy: state.sortBy
    });
  }

  function createCopyIconSVG() {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("class", "icon-svg");
    svg.setAttribute("viewBox", "0 0 16 16");
    svg.setAttribute("aria-hidden", "true");
    const rect1 = document.createElementNS("http://www.w3.org/2000/svg", "rect");
    rect1.setAttribute("x", "5.5");
    rect1.setAttribute("y", "5.5");
    rect1.setAttribute("width", "7.5");
    rect1.setAttribute("height", "7.5");
    rect1.setAttribute("rx", "1.5");
    rect1.setAttribute("fill", "none");
    rect1.setAttribute("stroke", "currentColor");
    rect1.setAttribute("stroke-width", "1.3");
    const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
    path.setAttribute("d", "M10.5 5.5V3.8A1.3 1.3 0 0 0 9.2 2.5H3.8A1.3 1.3 0 0 0 2.5 3.8v5.4a1.3 1.3 0 0 0 1.3 1.3h1.7");
    path.setAttribute("fill", "none");
    path.setAttribute("stroke", "currentColor");
    path.setAttribute("stroke-width", "1.3");
    svg.appendChild(rect1);
    svg.appendChild(path);
    return svg;
  }

  function createRefreshIconSVG() {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("class", "icon-svg");
    svg.setAttribute("viewBox", "0 0 16 16");
    svg.setAttribute("aria-hidden", "true");
    const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
    path.setAttribute("d", "M13 8a5 5 0 1 1-1.35-3.42M13 3.2v2.6h-2.6");
    path.setAttribute("fill", "none");
    path.setAttribute("stroke", "currentColor");
    path.setAttribute("stroke-width", "1.4");
    path.setAttribute("stroke-linecap", "round");
    path.setAttribute("stroke-linejoin", "round");
    svg.appendChild(path);
    return svg;
  }

  function createErrorBanner(titleText, detailText) {
    const banner = document.createElement("div");
    banner.className = "error-banner";
    banner.setAttribute("role", "alert");

    const body = document.createElement("div");
    body.className = "error-banner-body";

    const title = document.createElement("span");
    title.className = "error-banner-title";
    title.textContent = titleText;
    body.appendChild(title);

    if (detailText) {
      const detail = document.createElement("span");
      detail.className = "error-banner-detail";
      detail.textContent = detailText;
      body.appendChild(detail);
    }

    const retryBtn = document.createElement("button");
    retryBtn.type = "button";
    retryBtn.className = "retry-btn";
    retryBtn.title = t("action.retryTitle");
    retryBtn.setAttribute("aria-label", retryBtn.title);
    retryBtn.appendChild(createRefreshIconSVG());
    const retryLbl = document.createElement("span");
    retryLbl.className = "btn-label";
    retryLbl.textContent = t("action.retry");
    retryBtn.appendChild(retryLbl);
    retryBtn.addEventListener("click", function () {
      refreshPackages();
    });

    banner.appendChild(body);
    banner.appendChild(retryBtn);
    return banner;
  }

  function announceFilterStatus() {
    if (!els.filterStatus || state.loading || state.error || !state.report) return;
    const count = filteredPackages().length;
    let message = "";
    if (count === 0) {
      message = t("filter.statusEmpty");
    } else if (count === 1) {
      message = t("filter.statusOne");
    } else {
      message = t("filter.statusCount", { count: count });
    }
    els.filterStatus.textContent = "";
    els.filterStatus.textContent = message;
  }

  function renderPackageList() {
    const statusHost = els.packageListStatus || els.packageList;
    const itemsHost = els.packageListItems || els.packageList;
    if (els.packageListStatus && els.packageListItems) {
      els.packageListStatus.replaceChildren();
      els.packageListStatus.hidden = true;
      els.packageListItems.replaceChildren();
      els.packageListItems.hidden = true;
    } else if (els.packageList) {
      els.packageList.replaceChildren();
    }

    function appendStatusNode(node) {
      statusHost.appendChild(node);
      if (els.packageListStatus) {
        els.packageListStatus.hidden = false;
      }
    }

    if (state.loading) {
      const box = document.createElement("div");
      box.className = "state-box";
      box.textContent = t("state.loading");
      appendStatusNode(box);
      return;
    }
    if (state.error) {
      appendStatusNode(createErrorBanner(t("state.error", { detail: state.error }), null));
      return;
    }

    const availableManagers =
      state.report && Array.isArray(state.report.managers)
        ? state.report.managers.filter(function (m) {
            return m && m.available;
          })
        : [];
    const selectedMgr =
      state.selectedManager !== "all"
        ? availableManagers.find(function (m) {
            return m.id === state.selectedManager;
          })
        : null;

    if (selectedMgr && isManagerError(selectedMgr)) {
      const titleKey = selectedMgr.status === "timed_out" ? "banner.managerTimedOut" : "banner.managerFailed";
      appendStatusNode(
        createErrorBanner(
          t(titleKey, { name: selectedMgr.displayName || selectedMgr.id || "" }),
          managerErrorDetail(selectedMgr)
        )
      );
      return;
    }

    const failedManagers = getFailedManagers();
    if (state.selectedManager === "all" && failedManagers.length > 0) {
      const names = failedManagers
        .map(function (m) {
          return m.displayName || m.id || "";
        })
        .join(", ");
      const detail =
        failedManagers.length === 1
          ? managerErrorDetail(failedManagers[0])
          : failedManagers
              .map(function (m) {
                return (m.displayName || m.id || "") + ": " + managerErrorDetail(m);
              })
              .join(" · ");
      appendStatusNode(
        createErrorBanner(t("banner.partialFailed", { managers: names }), detail)
      );
    }

    const items = filteredPackages();
    if (items.length === 0) {
      if (state.selectedManager === "all" && availableManagers.length > 0 && failedManagers.length === availableManagers.length) {
        return;
      }
      const box = document.createElement("div");
      box.className = "state-box";
      box.textContent = availableManagers.length > 0 ? t("state.empty") : t("state.noManagers");
      appendStatusNode(box);
      return;
    }

    const frag = document.createDocumentFragment();
    items.forEach(function (pkg) {
      const card = document.createElement("article");
      card.className = "pkg-card";
      card.setAttribute("role", "listitem");

      const top = document.createElement("div");
      top.className = "pkg-row-top";

      const nameWrap = document.createElement("div");
      nameWrap.className = "pkg-name-wrap";

      const nameEl = document.createElement("span");
      nameEl.className = "pkg-name";
      nameEl.textContent = pkg.name || "";
      nameEl.title = pkg.description ? pkg.name + " — " + pkg.description : pkg.name || "";

      const verEl = document.createElement("span");
      verEl.className = "pkg-version";
      verEl.textContent = pkg.version || "";
      verEl.title = pkg.version || "";

      nameWrap.appendChild(nameEl);
      nameWrap.appendChild(verEl);

      const sizeEl = document.createElement("span");
      sizeEl.className = "pkg-size";
      sizeEl.textContent = formatBytes(pkg.sizeBytes);

      top.appendChild(nameWrap);
      top.appendChild(sizeEl);
      card.appendChild(top);

      const meta = document.createElement("div");
      meta.className = "pkg-meta";

      const badges = document.createElement("div");
      badges.className = "pkg-badges";

      const mgrBadge = document.createElement("span");
      mgrBadge.className = "meta-badge";
      mgrBadge.textContent = pkg.managerDisplayName || pkg.manager || "";
      badges.appendChild(mgrBadge);

      if (pkg.installReason) {
        const reasonBadge = document.createElement("span");
        reasonBadge.className = "meta-badge";
        reasonBadge.textContent = localizedReason(pkg.installReason);
        badges.appendChild(reasonBadge);
      }

      if (pkg.isOrphanDependency) {
        const orphanBadge = document.createElement("span");
        orphanBadge.className = "meta-badge is-tidy-orphan";
        orphanBadge.textContent = t("tidy.badge.orphan");
        orphanBadge.title = t("tidy.orphanTitle");
        badges.appendChild(orphanBadge);
      }

      if (pkg.duplicateGroupKey) {
        const dupBadge = document.createElement("span");
        dupBadge.className = "meta-badge is-tidy-duplicate";
        dupBadge.textContent = t("tidy.badge.duplicate", { group: pkg.duplicateGroupKey });
        dupBadge.title = t("tidy.duplicateTitle");
        badges.appendChild(dupBadge);
      }

      if (pkg.isUnused) {
        const unusedBadge = document.createElement("span");
        unusedBadge.className = "meta-badge is-tidy-unused";
        unusedBadge.textContent = t("tidy.badge.unused");
        if (pkg.lastUsedAt) {
          const shortDate = String(pkg.lastUsedAt).slice(0, 10);
          unusedBadge.title = t("tidy.badge.unusedTitle", { date: shortDate });
        } else {
          unusedBadge.title = t("tidy.unusedTitle");
        }
        badges.appendChild(unusedBadge);
      }

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "row-action-btn";
      copyBtn.title = t("pkg.copyUninstallTitle", { command: pkg.uninstallCommand || "" });
      copyBtn.setAttribute("aria-label", copyBtn.title);
      copyBtn.appendChild(createCopyIconSVG());
      const lbl = document.createElement("span");
      lbl.className = "btn-label";
      lbl.textContent = t("pkg.copyUninstall");
      copyBtn.appendChild(lbl);
      copyBtn.addEventListener("click", function () {
        copyCommand(pkg.uninstallCommand);
      });

      meta.appendChild(badges);
      meta.appendChild(copyBtn);
      card.appendChild(meta);

      if (pkg.installPath) {
        const pathBtn = document.createElement("button");
        pathBtn.type = "button";
        pathBtn.className = "path-btn";
        pathBtn.textContent = pkg.installPath;
        pathBtn.title = t("pkg.revealPathTitle", { path: pkg.installPath });
        pathBtn.addEventListener("click", function () {
          revealPath(pkg.installPath);
        });
        card.appendChild(pathBtn);
      }

      frag.appendChild(card);
    });
    itemsHost.appendChild(frag);
    if (els.packageListItems) {
      els.packageListItems.hidden = false;
    }
  }

  function updateExportButtonsDisabled() {
    const hasPackages = Boolean(
      state.report && Array.isArray(state.report.packages) && state.report.packages.length > 0
    );
    const disabled = state.loading || state.exporting || !hasPackages;
    if (els.saveListBtn) {
      els.saveListBtn.disabled = disabled;
    }
    if (els.copyListBtn) {
      els.copyListBtn.disabled = disabled;
    }
  }

  function captureChipFocus() {
    const active = document.activeElement;
    if (!active) return null;
    const managerId =
      (typeof active.getAttribute === "function" && active.getAttribute("data-manager-id")) ||
      (active.dataset && active.dataset.managerId) ||
      null;
    if (managerId) {
      return { type: "manager", key: managerId };
    }
    const tidyFilter =
      (typeof active.getAttribute === "function" && active.getAttribute("data-tidy-filter")) ||
      (active.dataset && active.dataset.tidyFilter) ||
      null;
    if (tidyFilter) {
      return { type: "tidy", key: tidyFilter };
    }
    if (active.id === "copy-autoremove-btn") {
      return { type: "autoremove", key: "copy-autoremove-btn" };
    }
    return null;
  }

  function findChildByAttribute(container, attrName, attrValue) {
    if (!container || !container.children || typeof container.children.length !== "number") return null;
    for (let i = 0; i < container.children.length; i += 1) {
      const child = container.children[i];
      if (child && typeof child.getAttribute === "function" && child.getAttribute(attrName) === attrValue) {
        return child;
      }
    }
    return null;
  }

  function restoreChipFocus(focusTarget) {
    if (!focusTarget) return;
    if (focusTarget.type === "manager") {
      const target =
        findChildByAttribute(els.managerChips, "data-manager-id", focusTarget.key) ||
        findChildByAttribute(els.managerChips, "aria-pressed", "true") ||
        (els.managerChips && els.managerChips.children ? els.managerChips.children[0] : null);
      if (!focusElementSafely(target)) {
        focusElementSafely(els.searchInput);
      }
      return;
    }
    if (focusTarget.type === "tidy") {
      if (els.tidySection && !els.tidySection.hidden) {
        const target = findChildByAttribute(els.tidyChips, "data-tidy-filter", focusTarget.key);
        if (focusElementSafely(target)) {
          return;
        }
      }
      const fallbackManager =
        findChildByAttribute(els.managerChips, "aria-pressed", "true") ||
        (els.managerChips && els.managerChips.children ? els.managerChips.children[0] : null);
      if (!focusElementSafely(fallbackManager)) {
        focusElementSafely(els.searchInput);
      }
      return;
    }
    if (focusTarget.type === "autoremove") {
      const autoremoveBtn =
        els.tidyActionBar && !els.tidyActionBar.hidden
          ? els.tidyActionBar.querySelector("#copy-autoremove-btn") ||
            (els.tidyActionBar.children ? els.tidyActionBar.children[0] : null)
          : null;
      if (focusElementSafely(autoremoveBtn)) {
        return;
      }
      const fallbackTidy =
        els.tidySection && !els.tidySection.hidden
          ? findChildByAttribute(els.tidyChips, "aria-pressed", "true")
          : null;
      if (focusElementSafely(fallbackTidy)) {
        return;
      }
      const fallbackManager =
        findChildByAttribute(els.managerChips, "aria-pressed", "true") ||
        (els.managerChips && els.managerChips.children ? els.managerChips.children[0] : null);
      if (!focusElementSafely(fallbackManager)) {
        focusElementSafely(els.searchInput);
      }
    }
  }

  function renderAll() {
    const focusTarget = captureChipFocus();
    const isSizeSort = state.sortBy === "size";
    if (els.sortLabel) {
      els.sortLabel.textContent = isSizeSort ? t("sort.size") : t("sort.name");
    }
    if (els.sortBtn) {
      els.sortBtn.setAttribute(
        "aria-label",
        isSizeSort ? t("sort.ariaLabel.size") : t("sort.ariaLabel.name")
      );
    }
    updateExportButtonsDisabled();
    renderSummary();
    renderManagerChips();
    renderTidyChips();
    renderCaches();
    renderPackageList();
    restoreChipFocus(focusTarget);
  }

  async function savePackageList() {
    if (state.loading || state.exporting) return;
    const bridge = getBridge();
    if (!bridge || !bridge.packages || typeof bridge.packages.exportList !== "function") {
      showToast(t("export.failedToast", { detail: t("error.unknown") }), true);
      return;
    }
    state.exporting = true;
    updateExportButtonsDisabled();
    try {
      const result = await bridge.packages.exportList({});
      if (result && result.cancelled) {
        return;
      }
      if (result && result.saved) {
        const fileName = result.fileName || "Brewfile";
        const savedPath = result.path || "";
        showToast(t("export.savedToast", { fileName: fileName }), false, savedPath || null);
        if (bridge.ui && typeof bridge.ui.showStatus === "function") {
          bridge.ui
            .showStatus(t("export.savedStatus", { path: savedPath || fileName }), "success")
            .catch(function () {});
        }
      }
    } catch (err) {
      const detail = err && err.message ? err.message : String(err);
      showToast(t("export.failedToast", { detail: detail }), true);
    } finally {
      state.exporting = false;
      updateExportButtonsDisabled();
    }
  }

  async function copyPackageList() {
    if (state.loading || state.exporting) return;
    const bridge = getBridge();
    if (!bridge || !bridge.packages || typeof bridge.packages.exportList !== "function") {
      showToast(t("export.copyFailedToast"), true);
      return;
    }
    state.exporting = true;
    updateExportButtonsDisabled();
    try {
      const result = await bridge.packages.exportList({ action: "format" });
      const content = result && typeof result.content === "string" ? result.content : "";
      if (!content) {
        showToast(t("export.copyFailedToast"), true);
        return;
      }
      if (bridge.clipboard && typeof bridge.clipboard.writeText === "function") {
        await bridge.clipboard.writeText(content);
      } else if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        await navigator.clipboard.writeText(content);
      }
      showToast(t("export.copiedToast"), false);
      if (bridge.ui && typeof bridge.ui.showStatus === "function") {
        bridge.ui.showStatus(t("export.copiedStatus"), "success").catch(function () {});
      }
    } catch (_) {
      showToast(t("export.copyFailedToast"), true);
    } finally {
      state.exporting = false;
      updateExportButtonsDisabled();
    }
  }

  async function refreshPackages() {
    if (state.loading) {
      return;
    }
    state.loading = true;
    state.error = null;
    if (els.refreshBtn) {
      els.refreshBtn.disabled = true;
    }
    renderAll();

    const bridge = getBridge();
    if (!bridge || !bridge.packages || typeof bridge.packages.inspect !== "function") {
      state.loading = false;
      state.report = {
        scannedAt: new Date().toISOString(),
        managers: [],
        packages: [],
        totalPackageCount: 0,
        totalSizeBytes: 0,
        totalCacheBytes: 0
      };
      if (els.refreshBtn) {
        els.refreshBtn.disabled = false;
      }
      renderAll();
      return;
    }

    try {
      const report = await bridge.packages.inspect({});
      state.report = report || null;
    } catch (err) {
      state.error = err && err.message ? err.message : String(err);
    } finally {
      state.loading = false;
      if (els.refreshBtn) {
        els.refreshBtn.disabled = false;
      }
      renderAll();
    }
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

    if (els.searchInput) {
      els.searchInput.addEventListener("input", function () {
        state.searchQuery = els.searchInput.value || "";
        renderPackageList();
        if (state.searchAnnounceTimer) {
          clearTimeout(state.searchAnnounceTimer);
          state.searchAnnounceTimer = null;
        }
        state.searchAnnounceTimer = setTimeout(function () {
          state.searchAnnounceTimer = null;
          announceFilterStatus();
        }, 250);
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
      els.toast.addEventListener("focusout", function (ev) {
        const nextTarget = ev && ev.relatedTarget ? ev.relatedTarget : null;
        if (
          nextTarget &&
          typeof els.toast.contains === "function" &&
          els.toast.contains(nextTarget)
        ) {
          return;
        }
        state.toastFocused = false;
        resumeToastTimer();
      });
    }
    document.addEventListener("keydown", function (ev) {
      if (ev && ev.key === "Escape" && els.toast && !els.toast.hidden) {
        if (typeof ev.preventDefault === "function") {
          ev.preventDefault();
        }
        hideToast(true);
      }
    });
    if (els.sortBtn) {
      els.sortBtn.addEventListener("click", function () {
        state.sortBy = state.sortBy === "size" ? "name" : "size";
        renderAll();
      });
    }
    if (els.saveListBtn) {
      els.saveListBtn.addEventListener("click", function () {
        savePackageList();
      });
    }
    if (els.copyListBtn) {
      els.copyListBtn.addEventListener("click", function () {
        copyPackageList();
      });
    }
    if (els.refreshBtn) {
      els.refreshBtn.addEventListener("click", function () {
        refreshPackages();
      });
    }

    applyLayoutClasses();
    if (typeof ResizeObserver === "function" && els.app) {
      const ro = new ResizeObserver(function () {
        applyLayoutClasses();
      });
      ro.observe(els.app);
    }
    window.addEventListener("resize", applyLayoutClasses);

    refreshPackages();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init, { once: true });
  } else {
    init();
  }
})(typeof globalThis !== "undefined" ? globalThis : this);
