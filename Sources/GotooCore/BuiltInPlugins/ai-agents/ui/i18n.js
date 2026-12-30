(function (root, factory) {
  "use strict";
  const api = factory(root);
  if (typeof module === "object" && module.exports) {
    module.exports = api;
  }
  if (root && typeof root === "object") {
    root.GotooAgentsI18n = api;
  }
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
  "use strict";

  const DICTIONARIES = {
    "en": {
      "app.title": "AI Agents",
      "toolbar.ariaLabel": "AI Agents toolbar",
      "workspace.none": "No folder",
      "workspace.title": "Active workspace: {path}",
      "workspace.noFolderTitle": "Open a local folder in Gotoo to inspect project agent configs",
      "action.copySetup.label": "Copy Setup",
      "action.copySetup.title": "Copy detected agent configs to another folder…",
      "action.copySetup.ariaLabel": "Copy Setup — copy detected agent configs to another folder",
      "action.refresh.label": "Refresh",
      "action.refresh.title": "Refresh localhost servers, MCP cards, and agent configs",
      "action.refresh.ariaLabel": "Refresh AI Agents panel",
      "action.retry": "Retry",
      "action.retryTitle": "Retry inspection",
      "error.unknown": "Request failed",
      "section.localhost": "Localhost Servers",
      "section.mcp": "MCP Servers",
      "section.configs": "Project Agent Configs",
      "localhost.empty": "No active localhost listeners detected.",
      "localhost.error": "Unable to inspect localhost servers.",
      "localhost.errorTitle": "Localhost inspection failed",
      "localhost.pid": "PID {pid}",
      "localhost.copyUrl": "Copy URL",
      "localhost.copyUrlTitle": "Copy URL: {url}",
      "localhost.stop": "Stop",
      "localhost.stopTitle": "Stop {name} on port {port}",
      "localhost.confirmPrompt": "Stop {name} (:{port})?",
      "localhost.confirmStop": "Confirm",
      "localhost.cancel": "Cancel",
      "localhost.protected": "System",
      "mcp.empty": "No MCP server definitions found in workspace or client configs.",
      "mcp.error": "Unable to inspect MCP servers.",
      "mcp.errorTitle": "MCP inspection failed",
      "mcp.scope.workspace": "Project",
      "mcp.scope.global": "Global",
      "mcp.revealConfigTitle": "Reveal MCP config in Gotoo: {path}",
      "mcp.envCount": "{count} env",
      "configs.empty": "No Claude Code, Codex, Cursor, Gemini CLI, or Copilot configs in this folder.",
      "configs.error": "Unable to inspect project agent configs.",
      "configs.errorTitle": "Project agent config inspection failed",
      "configs.noWorkspace": "Select a local folder in Gotoo to discover per-project AI agent configs.",
      "configs.revealTitle": "Reveal in Gotoo: {path}",
      "configs.copyPathTitle": "Copy path: {path}",
      "configs.kind.instructions": "Instructions",
      "configs.kind.settings": "Settings",
      "configs.kind.commands": "Commands",
      "configs.kind.mcp": "MCP",
      "configs.kind.rules": "Rules",
      "dialog.chooseCopyTarget": "Choose target project folder for AI agent setup",
      "state.loading": "Inspecting localhost servers and AI agent configs…",
      "toast.copiedUrl": "Copied {url}",
      "toast.copiedPath": "Copied path",
      "toast.copyFailed": "Failed to copy to clipboard",
      "toast.revealFailed": "Unable to reveal file in Gotoo",
      "toast.stopped": "Stopped {name} on port {port}",
      "toast.stopFailed": "Unable to stop server: {detail}",
      "toast.copySetupSuccess": "Copied {count} config(s) to {folder}",
      "toast.copySetupSkipped": "Copied {copied}, skipped {skipped} existing in {folder}",
      "toast.copySetupNone": "No agent configs to copy from the active folder",
      "toast.copySetupFailed": "Failed to copy agent setup: {detail}"
    },
    "zh-Hans": {
      "app.title": "AI 代理",
      "toolbar.ariaLabel": "AI 代理工具栏",
      "workspace.none": "无文件夹",
      "workspace.title": "当前工作区：{path}",
      "workspace.noFolderTitle": "在 Gotoo 中打开本地文件夹以检查项目代理配置",
      "action.copySetup.label": "复制配置",
      "action.copySetup.title": "将检测到的代理配置复制到其他文件夹…",
      "action.copySetup.ariaLabel": "复制配置 — 将检测到的代理配置复制到其他文件夹",
      "action.refresh.label": "刷新",
      "action.refresh.title": "刷新本地服务器、MCP 卡片与代理配置",
      "action.refresh.ariaLabel": "刷新 AI 代理面板",
      "action.retry": "重试",
      "action.retryTitle": "重试检查",
      "error.unknown": "请求失败",
      "section.localhost": "本地服务器",
      "section.mcp": "MCP 服务器",
      "section.configs": "项目代理配置",
      "localhost.empty": "未检测到活跃的本地监听服务器。",
      "localhost.error": "无法检查本地服务器。",
      "localhost.errorTitle": "本地服务器检查失败",
      "localhost.pid": "PID {pid}",
      "localhost.copyUrl": "复制地址",
      "localhost.copyUrlTitle": "复制地址：{url}",
      "localhost.stop": "停止",
      "localhost.stopTitle": "停止端口 {port} 上的 {name}",
      "localhost.confirmPrompt": "停止 {name} (:{port})？",
      "localhost.confirmStop": "确认停止",
      "localhost.cancel": "取消",
      "localhost.protected": "系统",
      "mcp.empty": "在当前工作区和客户端配置中未发现 MCP 服务器定义。",
      "mcp.error": "无法检查 MCP 服务器。",
      "mcp.errorTitle": "MCP 服务器检查失败",
      "mcp.scope.workspace": "项目",
      "mcp.scope.global": "全局",
      "mcp.revealConfigTitle": "在 Gotoo 中定位 MCP 配置：{path}",
      "mcp.envCount": "{count} 个环境变量",
      "configs.empty": "当前文件夹中未发现 Claude Code、Codex、Cursor、Gemini CLI 或 Copilot 配置。",
      "configs.error": "无法检查项目代理配置。",
      "configs.errorTitle": "项目代理配置检查失败",
      "configs.noWorkspace": "请在 Gotoo 中选择本地文件夹以发现项目 AI 代理配置。",
      "configs.revealTitle": "在 Gotoo 中定位：{path}",
      "configs.copyPathTitle": "复制路径：{path}",
      "configs.kind.instructions": "指令",
      "configs.kind.settings": "设置",
      "configs.kind.commands": "命令",
      "configs.kind.mcp": "MCP",
      "configs.kind.rules": "规则",
      "dialog.chooseCopyTarget": "选择要复制 AI 代理配置的目标项目文件夹",
      "state.loading": "正在检查本地服务器与 AI 代理配置…",
      "toast.copiedUrl": "已复制 {url}",
      "toast.copiedPath": "已复制路径",
      "toast.copyFailed": "复制到剪贴板失败",
      "toast.revealFailed": "无法在 Gotoo 中定位文件",
      "toast.stopped": "已停止端口 {port} 上的 {name}",
      "toast.stopFailed": "停止服务器失败：{detail}",
      "toast.copySetupSuccess": "已复制 {count} 项配置到 {folder}",
      "toast.copySetupSkipped": "已复制 {copied} 项，跳过 {skipped} 项已存在文件（{folder}）",
      "toast.copySetupNone": "当前文件夹中没有可复制的代理配置",
      "toast.copySetupFailed": "复制代理配置失败：{detail}"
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
