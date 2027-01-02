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
      "export.saveLabel": "Save List",
      "export.saveTitle": "Save List — save installed packages as a Brewfile",
      "export.saveAriaLabel": "Save List — save installed packages as a Brewfile",
      "export.copyLabel": "Copy List",
      "export.copyTitle": "Copy List — copy Brewfile and package list to clipboard",
      "export.copyAriaLabel": "Copy List — copy Brewfile and package list to clipboard",
      "export.savedToast": "Saved {fileName}",
      "export.savedStatus": "Saved package list to {path}",
      "export.copiedToast": "Copied package list to clipboard",
      "export.copiedStatus": "Copied Brewfile and package list to clipboard",
      "export.failedToast": "Failed to save package list: {detail}",
      "export.copyFailedToast": "Failed to copy package list",
      "export.reveal": "Reveal",
      "export.revealTitle": "Reveal saved package list in Gotoo",
      "tidy.sectionTitle": "Tidy up",
      "tidy.ariaLabel": "Tidy up filters",
      "tidy.orphan": "Left behind",
      "tidy.orphanTitle": "Show Homebrew dependencies no longer needed by any explicit formula",
      "tidy.duplicate": "Two of the same",
      "tidy.duplicateTitle": "Show duplicate installed versions or packages installed across multiple managers",
      "tidy.unused": "Not run lately",
      "tidy.unusedTitle": "Show packages not used in 90 days or more",
      "tidy.badge.orphan": "Left behind",
      "tidy.badge.duplicate": "Duplicate · {group}",
      "tidy.badge.unused": "Not run lately",
      "tidy.badge.unusedTitle": "Last used: {date}",
      "tidy.autoremoveLabel": "Copy brew autoremove",
      "tidy.autoremoveTitle": "Copy brew autoremove — copy cleanup command for orphaned Homebrew dependencies",
      "summary.packages": "{count} pkgs",
      "summary.disk": "{size} disk",
      "summary.cache": "{size} cache",
      "filter.all": "All",
      "filter.statusEmpty": "No matching packages",
      "filter.statusOne": "1 matching package",
      "filter.statusCount": "{count} matching packages",
      "manager.ariaLabel": "Package managers",
      "cache.sectionTitle": "Caches (click to copy cleanup command)",
      "cache.chipTitle": "Copy cleanup command: {command}",
      "cache.chipAriaLabel": "{label} — copy cleanup command: {command}",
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
      "toast.dismiss": "Dismiss",
      "toast.dismissTitle": "Dismiss notification",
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
      "export.saveLabel": "保存清单",
      "export.saveTitle": "保存清单 — 将已安装软件包保存为 Brewfile",
      "export.saveAriaLabel": "保存清单 — 将已安装软件包保存为 Brewfile",
      "export.copyLabel": "复制清单",
      "export.copyTitle": "复制清单 — 复制 Brewfile 与软件包清单到剪贴板",
      "export.copyAriaLabel": "复制清单 — 复制 Brewfile 与软件包清单到剪贴板",
      "export.savedToast": "已保存 {fileName}",
      "export.savedStatus": "已将软件包清单保存到 {path}",
      "export.copiedToast": "已复制软件包清单到剪贴板",
      "export.copiedStatus": "已复制 Brewfile 与软件包清单到剪贴板",
      "export.failedToast": "保存软件包清单失败：{detail}",
      "export.copyFailedToast": "复制软件包清单失败",
      "export.reveal": "定位",
      "export.revealTitle": "定位已保存的软件包清单",
      "tidy.sectionTitle": "整理建议",
      "tidy.ariaLabel": "整理筛选条件",
      "tidy.orphan": "孤立依赖",
      "tidy.orphanTitle": "显示不再被任何手动安装软件所需的 Homebrew 依赖",
      "tidy.duplicate": "重复版本",
      "tidy.duplicateTitle": "显示重复安装的版本或跨管理器重复安装的软件包",
      "tidy.unused": "长期未用",
      "tidy.unusedTitle": "显示 90 天及以上未使用的软件包",
      "tidy.badge.orphan": "孤立依赖",
      "tidy.badge.duplicate": "重复 · {group}",
      "tidy.badge.unused": "长期未用",
      "tidy.badge.unusedTitle": "上次使用：{date}",
      "tidy.autoremoveLabel": "复制 brew autoremove",
      "tidy.autoremoveTitle": "复制 brew autoremove — 复制清理 Homebrew 孤立依赖的命令",
      "summary.packages": "{count} 个包",
      "summary.disk": "占用 {size}",
      "summary.cache": "缓存 {size}",
      "filter.all": "全部",
      "filter.statusEmpty": "没有匹配的软件包",
      "filter.statusOne": "1 个匹配的软件包",
      "filter.statusCount": "{count} 个匹配的软件包",
      "manager.ariaLabel": "软件包管理器",
      "cache.sectionTitle": "缓存目录（点击复制清理命令）",
      "cache.chipTitle": "复制清理命令：{command}",
      "cache.chipAriaLabel": "{label} — 复制清理命令：{command}",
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
      "toast.dismiss": "关闭",
      "toast.dismissTitle": "关闭通知",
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
