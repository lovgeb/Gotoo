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
      "action.launchAgent.label": "Start Agent",
      "action.launchAgent.title": "Start an agent in the active folder…",
      "action.launchAgent.ariaLabel": "Start Agent — launch an AI coding agent in the active folder",
      "action.copySetup.label": "Copy Setup",
      "action.copySetup.title": "Copy detected agent configs to another folder…",
      "action.copySetup.ariaLabel": "Copy Setup — copy detected agent configs to another folder",
      "action.refresh.label": "Refresh",
      "action.refresh.title": "Refresh usage, localhost servers, MCP cards, and agent configs",
      "action.refresh.ariaLabel": "Refresh AI Agents panel",
      "action.retry": "Retry",
      "action.retryTitle": "Retry inspection",
      "action.undo": "Undo",
      "action.undoTitle": "Undo last MCP configuration change",
      "action.dismiss": "Dismiss",
      "error.unknown": "Request failed",
      "section.usage": "Usage",
      "section.localhost": "Localhost Servers",
      "section.mcp": "MCP Servers",
      "section.configs": "Project Agent Configs",
      "usage.range.ariaLabel": "Usage range",
      "usage.range.today": "Today",
      "usage.range.week": "Week",
      "usage.range.month": "Month",
      "usage.range.todayShort": "1D",
      "usage.range.weekShort": "7D",
      "usage.range.monthShort": "30D",
      "usage.group.ariaLabel": "Usage breakdown grouping",
      "usage.group.agent": "Agent",
      "usage.group.project": "Project",
      "usage.group.model": "Model",
      "usage.group.day": "Day",
      "usage.costLabel": "Est. Cost",
      "usage.tokensLabel": "Tokens",
      "usage.inputShort": "In {count}",
      "usage.outputShort": "Out {count}",
      "usage.cacheShort": "Cache {count}",
      "usage.empty": "No local agent usage logs found for this period.",
      "usage.error": "Unable to parse local agent usage logs.",
      "usage.errorTitle": "Usage inspection failed",
      "launcher.heading": "Start an Agent Here",
      "launcher.noFolder": "Open a local folder to launch an agent.",
      "launcher.installed": "Installed",
      "launcher.notInstalled": "Not installed",
      "launcher.installPrompt": "{name} CLI ({binary}) is not installed.",
      "launcher.copyInstall": "Copy Install",
      "launcher.copyInstallTitle": "Copy Install command: {command}",
      "launcher.close": "Close",
      "localhost.empty": "No active localhost listeners detected.",
      "localhost.error": "Unable to inspect localhost servers.",
      "localhost.errorTitle": "Localhost inspection failed",
      "localhost.pid": "PID {pid}",
      "localhost.openBrowser": "Open",
      "localhost.openBrowserTitle": "Open {url} in browser",
      "localhost.projectTitle": "Working directory: {path}",
      "localhost.uptimeTitle": "Uptime: {duration}",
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
      "mcp.executableMissing": "Missing binary",
      "mcp.executableMissingTitle": "Executable not found on disk or PATH: {command}",
      "mcp.executableMissingEmptyTitle": "No stdio command executable configured",
      "mcp.share": "Share",
      "mcp.shareTitle": "Share {name} to another agent",
      "mcp.shareHeading": "Give \"{name}\" to another agent",
      "mcp.shareTargetLabel": "Target agent",
      "mcp.sharePathPreview": "Config: {path}",
      "mcp.shareConfirm": "Copy MCP",
      "mcp.shareOverwrite": "Overwrite",
      "mcp.shareConflict": "\"{name}\" already exists in {client}. Overwrite?",
      "mcp.shareNoTargets": "No other target agent clients available.",
      "configs.empty": "No Claude Code, Codex, Cursor, Gemini CLI, Copilot, OpenCode, or Antigravity configs in this folder.",
      "configs.error": "Unable to inspect project agent configs.",
      "configs.errorTitle": "Project agent config inspection failed",
      "configs.noWorkspace": "Select a local folder in Gotoo to discover per-project AI agent configs.",
      "configs.revealTitle": "Reveal in Gotoo: {path}",
      "configs.copyPathTitle": "Copy path: {path}",
      "configs.preview": "Preview",
      "configs.previewTitle": "Preview {path}",
      "configs.edit": "Edit",
      "configs.editTitle": "Edit {path}",
      "configs.revert": "Revert",
      "configs.revertTitle": "Revert unsaved changes",
      "configs.save": "Save",
      "configs.saveTitle": "Save changes (⌘S)",
      "configs.close": "Close",
      "configs.closeTitle": "Close config drawer",
      "configs.unsaved": "Unsaved",
      "configs.loading": "Loading configuration…",
      "configs.emptyFile": "(Empty file)",
      "configs.editorAriaLabel": "Edit {path}",
      "configs.undoTitle": "Undo last config save",
      "configs.kind.instructions": "Instructions",
      "configs.kind.settings": "Settings",
      "configs.kind.commands": "Commands",
      "configs.kind.mcp": "MCP",
      "configs.kind.rules": "Rules",
      "dialog.chooseCopyTarget": "Choose target project folder for AI agent setup",
      "state.loading": "Inspecting usage, localhost servers, and AI agent configs…",
      "toast.copiedUrl": "Copied {url}",
      "toast.copiedPath": "Copied path",
      "toast.copiedInstall": "Copied install command",
      "toast.copyFailed": "Failed to copy to clipboard",
      "toast.revealFailed": "Unable to reveal file in Gotoo",
      "toast.stopped": "Stopped {name} on port {port}",
      "toast.stopFailed": "Unable to stop server: {detail}",
      "toast.copySetupSuccess": "Copied {count} config(s) to {folder}",
      "toast.copySetupSkipped": "Copied {copied}, skipped {skipped} existing in {folder}",
      "toast.copySetupNone": "No agent configs to copy from the active folder",
      "toast.copySetupFailed": "Failed to copy agent setup: {detail}",
      "toast.launchedAgent": "Started {name} in {folder}",
      "toast.launchFailed": "Unable to start agent: {detail}",
      "toast.mcpShared": "Copied \"{name}\" to {client}",
      "toast.mcpShareFailed": "Failed to share MCP server: {detail}",
      "toast.mcpUndone": "Reverted MCP change in {client}",
      "toast.mcpUndoFailed": "Failed to undo MCP share: {detail}",
      "toast.openBrowserFailed": "Unable to open browser: {detail}",
      "toast.configSaved": "Saved {path}",
      "toast.configSaveFailed": "Failed to save config: {detail}",
      "toast.configUndone": "Restored {path}",
      "toast.configUndoFailed": "Failed to undo config save: {detail}"
    },
    "zh-Hans": {
      "app.title": "AI 代理",
      "toolbar.ariaLabel": "AI 代理工具栏",
      "workspace.none": "无文件夹",
      "workspace.title": "当前工作区：{path}",
      "workspace.noFolderTitle": "在 Gotoo 中打开本地文件夹以检查项目代理配置",
      "action.launchAgent.label": "启动代理",
      "action.launchAgent.title": "在当前文件夹启动 AI 编程代理…",
      "action.launchAgent.ariaLabel": "启动代理 — 在当前文件夹启动 AI 编程代理",
      "action.copySetup.label": "复制配置",
      "action.copySetup.title": "将检测到的代理配置复制到其他文件夹…",
      "action.copySetup.ariaLabel": "复制配置 — 将检测到的代理配置复制到其他文件夹",
      "action.refresh.label": "刷新",
      "action.refresh.title": "刷新用量统计、本地服务器、MCP 卡片与代理配置",
      "action.refresh.ariaLabel": "刷新 AI 代理面板",
      "action.retry": "重试",
      "action.retryTitle": "重试检查",
      "action.undo": "撤销",
      "action.undoTitle": "撤销上一次 MCP 配置写入",
      "action.dismiss": "关闭",
      "error.unknown": "请求失败",
      "section.usage": "用量统计",
      "section.localhost": "本地服务器",
      "section.mcp": "MCP 服务器",
      "section.configs": "项目代理配置",
      "usage.range.ariaLabel": "用量时间范围",
      "usage.range.today": "今日",
      "usage.range.week": "近7天",
      "usage.range.month": "近30天",
      "usage.range.todayShort": "1天",
      "usage.range.weekShort": "7天",
      "usage.range.monthShort": "30天",
      "usage.group.ariaLabel": "用量分组方式",
      "usage.group.agent": "代理",
      "usage.group.project": "项目",
      "usage.group.model": "模型",
      "usage.group.day": "日期",
      "usage.costLabel": "预估费用",
      "usage.tokensLabel": "Token 总量",
      "usage.inputShort": "输入 {count}",
      "usage.outputShort": "输出 {count}",
      "usage.cacheShort": "缓存 {count}",
      "usage.empty": "该时间范围内未发现本地代理用量日志。",
      "usage.error": "无法解析本地代理用量日志。",
      "usage.errorTitle": "用量统计失败",
      "launcher.heading": "在此启动代理",
      "launcher.noFolder": "请先打开本地文件夹再启动代理。",
      "launcher.installed": "已安装",
      "launcher.notInstalled": "未安装",
      "launcher.installPrompt": "未安装 {name} CLI（{binary}）。",
      "launcher.copyInstall": "复制安装命令",
      "launcher.copyInstallTitle": "复制安装命令：{command}",
      "launcher.close": "关闭",
      "localhost.empty": "未检测到活跃的本地监听服务器。",
      "localhost.error": "无法检查本地服务器。",
      "localhost.errorTitle": "本地服务器检查失败",
      "localhost.pid": "PID {pid}",
      "localhost.openBrowser": "打开",
      "localhost.openBrowserTitle": "打开 {url}（默认浏览器）",
      "localhost.projectTitle": "工作目录：{path}",
      "localhost.uptimeTitle": "运行时长：{duration}",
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
      "mcp.executableMissing": "缺少程序",
      "mcp.executableMissingTitle": "在磁盘或 PATH 中未找到可执行文件：{command}",
      "mcp.executableMissingEmptyTitle": "未配置 stdio 命令可执行文件",
      "mcp.share": "分享",
      "mcp.shareTitle": "分享 {name} 到其他代理",
      "mcp.shareHeading": "将“{name}”分享给其他代理",
      "mcp.shareTargetLabel": "目标代理",
      "mcp.sharePathPreview": "配置路径：{path}",
      "mcp.shareConfirm": "写入配置",
      "mcp.shareOverwrite": "覆盖写入",
      "mcp.shareConflict": "“{name}”已存在于 {client} 中，是否覆盖？",
      "mcp.shareNoTargets": "没有其他可用的目标代理客户端。",
      "configs.empty": "当前文件夹中未发现 Claude Code、Codex、Cursor、Gemini CLI、Copilot、OpenCode 或 Antigravity 配置。",
      "configs.error": "无法检查项目代理配置。",
      "configs.errorTitle": "项目代理配置检查失败",
      "configs.noWorkspace": "请在 Gotoo 中选择本地文件夹以发现项目 AI 代理配置。",
      "configs.revealTitle": "在 Gotoo 中定位：{path}",
      "configs.copyPathTitle": "复制路径：{path}",
      "configs.preview": "预览",
      "configs.previewTitle": "预览 {path}",
      "configs.edit": "编辑",
      "configs.editTitle": "编辑 {path}",
      "configs.revert": "还原",
      "configs.revertTitle": "还原未保存的更改",
      "configs.save": "保存",
      "configs.saveTitle": "保存更改 (⌘S)",
      "configs.close": "关闭",
      "configs.closeTitle": "关闭配置抽屉",
      "configs.unsaved": "未保存",
      "configs.loading": "正在加载配置…",
      "configs.emptyFile": "（空文件）",
      "configs.editorAriaLabel": "编辑 {path}",
      "configs.undoTitle": "撤销上一次配置保存",
      "configs.kind.instructions": "指令",
      "configs.kind.settings": "设置",
      "configs.kind.commands": "命令",
      "configs.kind.mcp": "MCP",
      "configs.kind.rules": "规则",
      "dialog.chooseCopyTarget": "选择要复制 AI 代理配置的目标项目文件夹",
      "state.loading": "正在检查用量统计、本地服务器与 AI 代理配置…",
      "toast.copiedUrl": "已复制 {url}",
      "toast.copiedPath": "已复制路径",
      "toast.copiedInstall": "已复制安装命令",
      "toast.copyFailed": "复制到剪贴板失败",
      "toast.revealFailed": "无法在 Gotoo 中定位文件",
      "toast.stopped": "已停止端口 {port} 上的 {name}",
      "toast.stopFailed": "停止服务器失败：{detail}",
      "toast.copySetupSuccess": "已复制 {count} 项配置到 {folder}",
      "toast.copySetupSkipped": "已复制 {copied} 项，跳过 {skipped} 项已存在文件（{folder}）",
      "toast.copySetupNone": "当前文件夹中没有可复制的代理配置",
      "toast.copySetupFailed": "复制代理配置失败：{detail}",
      "toast.launchedAgent": "已在 {folder} 中启动 {name}",
      "toast.launchFailed": "启动代理失败：{detail}",
      "toast.mcpShared": "已将“{name}”写入 {client}",
      "toast.mcpShareFailed": "分享 MCP 服务器失败：{detail}",
      "toast.mcpUndone": "已撤销对 {client} 的 MCP 更改",
      "toast.mcpUndoFailed": "撤销 MCP 分享失败：{detail}",
      "toast.openBrowserFailed": "无法打开浏览器：{detail}",
      "toast.configSaved": "已保存 {path}",
      "toast.configSaveFailed": "保存配置失败：{detail}",
      "toast.configUndone": "已还原 {path}",
      "toast.configUndoFailed": "撤销配置保存失败：{detail}"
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
