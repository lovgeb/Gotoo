(function (root, factory) {
  "use strict";
  const api = factory(root);
  if (typeof module === "object" && module.exports) {
    module.exports = api;
  }
  if (root && typeof root === "object") {
    root.GotooPackagesI18n = api;
  }
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
  "use strict";

  const DICTIONARIES = {
    "en": {
      "app.title": "Installed Packages",
      "toolbar.ariaLabel": "Packages toolbar",
      "search.placeholder": "Filter packages…",
      "search.ariaLabel": "Filter installed packages",
      "sort.size": "Size",
      "sort.name": "Name",
      "sort.title": "Toggle sort order (Size / Name)",
      "sort.ariaLabel": "Size — toggle sort order",
      "sort.ariaLabel.size": "Size — toggle sort order",
      "sort.ariaLabel.name": "Name — toggle sort order",
      "refresh.label": "Refresh",
      "refresh.title": "Rescan installed CLI packages",
      "refresh.ariaLabel": "Refresh — rescan installed CLI packages",
      "summary.packages": "{count} pkgs",
      "summary.disk": "{size} disk",
      "summary.cache": "{size} cache",
      "filter.all": "All",
      "cache.sectionTitle": "Caches (click to copy cleanup command)",
      "cache.chipTitle": "Copy cleanup command: {command}",
      "pkg.copyUninstall": "Copy Uninstall",
      "pkg.copyUninstallTitle": "Copy uninstall command: {command}",
      "pkg.revealPathTitle": "Reveal install path in Gotoo: {path}",
      "pkg.sizeUnknown": "—",
      "pkg.reason.explicit": "Explicit",
      "pkg.reason.dependency": "Dependency",
      "pkg.reason.cask": "Cask",
      "pkg.reason.global": "Global",
      "pkg.reason.installed": "Installed",
      "pkg.reason.isolated-cli": "Isolated CLI",
      "pkg.reason.binary-crate": "Crate",
      "pkg.reason.default": "Default",
      "pkg.reason.go-install": "Go Bin",
      "state.loading": "Scanning CLI package managers…",
      "state.empty": "No packages match the current filter.",
      "state.noManagers": "No supported CLI package managers were detected.",
      "state.error": "Unable to inspect packages: {detail}",
      "action.retry": "Retry",
      "action.retryTitle": "Retry package scan",
      "error.unknown": "Scan failed",
      "error.timedOutFallback": "Scan timed out",
      "manager.failedTitle": "{name} scan failed: {detail}",
      "manager.timedOutTitle": "{name} scan timed out: {detail}",
      "banner.managerFailed": "{name} failed to scan",
      "banner.managerTimedOut": "{name} scan timed out",
      "banner.partialFailed": "Failed to scan: {managers}",
      "toast.copied": "Copied: {command}",
      "toast.copyFailed": "Failed to copy command to clipboard",
      "toast.revealFailed": "Unable to reveal path in Gotoo",
      "status.copiedCommand": "Copied command: {command}",
      "readonly.notice": "Read-only inspector · Paste copied commands into Terminal to execute"
    },
    "zh-Hans": {
      "app.title": "已安装软件包",
      "toolbar.ariaLabel": "软件包工具栏",
      "search.placeholder": "筛选软件包…",
      "search.ariaLabel": "筛选已安装的软件包",
      "sort.size": "大小",
      "sort.name": "名称",
      "sort.title": "切换排序方式（大小 / 名称）",
      "sort.ariaLabel": "大小 — 切换排序方式",
      "sort.ariaLabel.size": "大小 — 切换排序方式",
      "sort.ariaLabel.name": "名称 — 切换排序方式",
      "refresh.label": "刷新",
      "refresh.title": "重新扫描已安装的 CLI 软件包",
      "refresh.ariaLabel": "刷新 — 重新扫描已安装的 CLI 软件包",
      "summary.packages": "{count} 个包",
      "summary.disk": "占用 {size}",
      "summary.cache": "缓存 {size}",
      "filter.all": "全部",
      "cache.sectionTitle": "缓存目录（点击复制清理命令）",
      "cache.chipTitle": "复制清理命令：{command}",
      "pkg.copyUninstall": "复制卸载命令",
      "pkg.copyUninstallTitle": "复制卸载命令：{command}",
      "pkg.revealPathTitle": "在 Gotoo 中定位安装路径：{path}",
      "pkg.sizeUnknown": "—",
      "pkg.reason.explicit": "手动安装",
      "pkg.reason.dependency": "依赖项",
      "pkg.reason.cask": "Cask",
      "pkg.reason.global": "全局",
      "pkg.reason.installed": "已安装",
      "pkg.reason.isolated-cli": "独立 CLI",
      "pkg.reason.binary-crate": "二进制 Crate",
      "pkg.reason.default": "默认",
      "pkg.reason.go-install": "Go 工具",
      "state.loading": "正在扫描 CLI 软件包管理器…",
      "state.empty": "没有符合当前筛选条件的软件包。",
      "state.noManagers": "未检测到受支持的 CLI 软件包管理器。",
      "state.error": "无法检查软件包：{detail}",
      "action.retry": "重试",
      "action.retryTitle": "重试扫描软件包",
      "error.unknown": "扫描失败",
      "error.timedOutFallback": "扫描超时",
      "manager.failedTitle": "{name} 扫描失败：{detail}",
      "manager.timedOutTitle": "{name} 扫描超时：{detail}",
      "banner.managerFailed": "{name} 扫描失败",
      "banner.managerTimedOut": "{name} 扫描超时",
      "banner.partialFailed": "以下管理器扫描失败：{managers}",
      "toast.copied": "已复制：{command}",
      "toast.copyFailed": "复制命令到剪贴板失败",
      "toast.revealFailed": "无法在 Gotoo 中定位该路径",
      "status.copiedCommand": "已复制命令：{command}",
      "readonly.notice": "只读检查器 · 复制命令后可粘贴至终端执行"
    }
  };

  function normalizeLocale(raw) {
    if (!raw || typeof raw !== "string") return "en";
    const lower = raw.trim().toLowerCase().replace(/_/g, "-");
    if (lower.startsWith("zh")) return "zh-Hans";
    return "en";
  }

  let currentLocale = "en";

  function setLocale(next) {
    currentLocale = normalizeLocale(next);
    return currentLocale;
  }

  function getLocale() {
    return currentLocale;
  }

  function t(key, vars) {
    const dict = DICTIONARIES[currentLocale] || DICTIONARIES.en;
    let template = Object.prototype.hasOwnProperty.call(dict, key)
      ? dict[key]
      : Object.prototype.hasOwnProperty.call(DICTIONARIES.en, key)
        ? DICTIONARIES.en[key]
        : key;
    if (vars && typeof vars === "object") {
      template = template.replace(/\{([A-Za-z0-9_]+)\}/g, function (_, name) {
        return Object.prototype.hasOwnProperty.call(vars, name) ? String(vars[name]) : "{" + name + "}";
      });
    }
    return template;
  }

  function applyDOM(rootNode) {
    const scope = rootNode || (typeof document !== "undefined" ? document : null);
    if (!scope || typeof scope.querySelectorAll !== "function") return;
    scope.querySelectorAll("[data-i18n]").forEach(function (el) {
      const key = el.getAttribute("data-i18n");
      if (key) el.textContent = t(key);
    });
    scope.querySelectorAll("[data-i18n-title]").forEach(function (el) {
      const key = el.getAttribute("data-i18n-title");
      if (key) el.setAttribute("title", t(key));
    });
    scope.querySelectorAll("[data-i18n-aria-label]").forEach(function (el) {
      const key = el.getAttribute("data-i18n-aria-label");
      if (key) el.setAttribute("aria-label", t(key));
    });
    scope.querySelectorAll("[data-i18n-placeholder]").forEach(function (el) {
      const key = el.getAttribute("data-i18n-placeholder");
      if (key) el.setAttribute("placeholder", t(key));
    });
  }

  return {
    DICTIONARIES: DICTIONARIES,
    normalizeLocale: normalizeLocale,
    setLocale: setLocale,
    getLocale: getLocale,
    t: t,
    applyDOM: applyDOM
  };
});
