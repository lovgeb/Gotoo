(function (root, factory) {
  "use strict";
  const api = factory(root);
  if (typeof module === "object" && module.exports) {
    module.exports = api;
  }
  if (root && typeof root === "object") {
    root.GotooCalcI18n = api;
  }
})(typeof globalThis !== "undefined" ? globalThis : this, function (root) {
  "use strict";

  const DICTIONARIES = {
    "en": {
      "app.title": "Soulver Calculator",
      "toolbar.ariaLabel": "Calculator toolbar",
      "toolbar.folderPill.title": "Click to change save folder (⇧⌘S)",
      "toolbar.folderPill.ariaLabel": "Current save directory",
      "toolbar.folderPill.ariaDynamic": "{name}, save folder ({mode})",
      "toolbar.folderPill.defaultName": "Documents",
      "toolbar.folderPill.defaultPath": "~/Documents (Default save location)",
      "toolbar.folderPill.mode.active": "Follow active middle-pane folder",
      "toolbar.folderPill.mode.pinned": "Pinned save folder",
      "toolbar.folderPill.mode.default": "Default Documents folder",
      "toolbar.folderPill.tooltip": "Save folder: {path}\nMode: {mode}\nClick to change save folder (⇧⌘S)",
      "toolbar.filenamePreview.title": "Smart suggested file name",
      "toolbar.filenamePreview.emptyTitle": "Save as .calc.md (⌘S)",
      "toolbar.filenamePreview.tooltip": "Smart file name: {name} (⌘S to save)",
      "toolbar.filePill.title": "Currently opened calculation file",
      "toolbar.filePill.ariaLabel": "Currently opened calculation file",
      "toolbar.filePill.dirtyAriaLabel": "Unsaved changes",
      "toolbar.filePill.readonly": "Read-only",
      "toolbar.filePill.status.readonly": "Read-only (use ⇧⌘S to Save As)",
      "toolbar.filePill.status.dirty": "Unsaved changes",
      "toolbar.filePill.status.synced": "Synced",
      "toolbar.filePill.tooltip": "{path}\nStatus: {status}\n⌘S Save in place · ⇧⌘S Save As · ⌘N New draft",
      "toolbar.filePill.ariaCurrent": "{name}, current calculation file",
      "toolbar.filePill.ariaCurrentDirty": "{name}, unsaved changes",
      "toolbar.filePill.ariaCurrentReadonly": "{name}, Read-only",
      "toolbar.filePill.ariaCurrentReadonlyDirty": "{name}, Read-only, unsaved changes",
      "toolbar.saveAs.title": "Save As new file… ⇧⌘S",
      "toolbar.saveAs.ariaLabel": "Save As new file",
      "toolbar.save.label": "Save",
      "toolbar.save.title": "Save as .calc.md and reveal in middle pane ⌘S",
      "toolbar.save.ariaLabel": "Save calculation sheet",
      "toolbar.save.titleReadonly": "\"{name}\" is read-only. Use Save As ⇧⌘S",
      "toolbar.save.titleInPlace": "Update \"{name}\" in place ⌘S",
      "toolbar.more.title": "More actions",
      "toolbar.more.ariaLabel": "More actions",
      "toast.close.title": "Dismiss notice",
      "toast.close.ariaLabel": "Dismiss notice",
      "banner.close.title": "Dismiss banner",
      "banner.close.ariaLabel": "Dismiss banner",
      "banner.recovery.title": "Restored unsaved changes",
      "banner.recovery.detail": "Unsaved edits for \"{name}\" were restored from local cache.",
      "banner.recovery.save": "Save",
      "banner.recovery.revert": "Revert to Saved",
      "banner.conflict.title": "File modified externally on disk",
      "banner.conflict.detail": "\"{name}\" was modified on disk by another app. Saving was paused to prevent overwriting.",
      "banner.conflict.reload": "Reload from Disk",
      "banner.conflict.saveAsCopy": "Save As Copy",
      "banner.conflict.overwrite": "Overwrite Disk Version",
      "editor.placeholder": "Enter math or notes, e.g. -36.78 Cloud subscription",
      "editor.ariaLabel": "Natural language calculation editor",
      "answer.ariaLabel": "Calculation results column",
      "answer.rowTooltip": "{formatted}\nClick to copy · ⇧+Click for plain number ({plain}) · ⌥+Click to insert line reference (line {line})",
      "answer.rowAriaLabel": "{formatted}, line {line} result. Press Enter or Space to copy, Shift for plain number, Option to insert reference",
      "answer.copied": "Copied",
      "total.modeBtn.title": "Switch summary metric (Total / Average / Count)",
      "total.modeBtn.ariaLabel": "{mode}, switch summary metric",
      "total.valueBtn.title": "Click to copy current metric (⌥⌘C), ⇧+Click for plain number",
      "total.valueBtn.ariaLabel": "{value}, {mode}. Copy summary value",
      "total.copied": "Copied",
      "total.menu.ariaLabel": "Summary metric",
      "total.label.sum": "Total",
      "total.label.avg": "Average",
      "total.label.count": "Count",
      "total.countItems": "{count} items",
      "total.tooltip": "Total: {total} · Average: {avg} · Count: {count} items\nClick value to copy (⌥⌘C), ⇧+Click for plain number",
      "menu.more.ariaLabel": "More actions",
      "menu.followActiveDir": "Follow active middle-pane folder",
      "menu.revealBoundFile": "Reveal current file in middle pane",
      "menu.saveAs": "Save As new file…",
      "menu.revertToSaved": "Revert to Saved",
      "menu.restoreDraft": "Return to previous draft",
      "menu.insertSubtotal": "Insert subtotal line",
      "menu.insertDivider": "Insert divider",
      "menu.copyTotal": "Copy current metric",
      "menu.copyAll": "Copy all results",
      "menu.showLineNumbers": "Show line numbers",
      "menu.useGrouping": "Thousands separator",
      "menu.clearAll": "New / Clear",
      "menu.newBlankDraft": "New blank draft",
      "menu.footerHint": "↑↓ Navigate · ↵ Run · Esc Close",
      "insert.subtotalKeyword": "subtotal",
      "toast.restoredDirty": "Restored unsaved changes for \"{name}\"",
      "toast.reloadDiskFailed": "Unable to read latest version from disk",
      "toast.reloadedFromDisk": "Reloaded disk version of \"{name}\"",
      "toast.revertedToSaved": "Reverted \"{name}\" to last saved content",
      "toast.revealFailed": "Unable to reveal file in middle pane",
      "toast.currentFile": "Current file: {path}",
      "toast.copiedValue": "Copied: {value}",
      "toast.copiedLineResult": "Copied line {line} result: {value}",
      "toast.nothingToCopy": "Nothing to copy yet",
      "toast.copiedAll": "Copied all expressions and results",
      "toast.copiedAllStatus": "Copied all calculation results",
      "toast.newBlankDraft": "Started a new blank draft",
      "toast.clearedNotebook": "Cleared calculation notebook",
      "toast.undo": "Undo",
      "toast.restoredDraft": "Returned to previous draft",
      "toast.standaloneChooseFolder": "Running in standalone preview; choose a save folder inside Gotoo",
      "dialog.chooseFolder.saveAs": "Choose target folder for Save As",
      "dialog.chooseFolder.default": "Change default save folder",
      "dialog.reauthorizeFolder": "Re-authorize save folder",
      "toast.folderSet": "Save folder set to \"{name}\"",
      "toast.chooseFolderFailed": "Failed to choose folder",
      "toast.emptyContent": "Nothing to save yet — enter a calculation first",
      "toast.saveInProgress": "Save already in progress",
      "toast.emptyContentError": "Content is empty",
      "toast.reauthorizeUseCurrent": "Previous save folder is not authorized in this session; you can save to the current folder instead",
      "toast.reauthorizeChooseFolder": "Previous save folder is not authorized in this session; please choose a save folder again",
      "toast.useCurrentFolder": "Use Current Folder",
      "toast.chooseFolderAction": "Choose Folder",
      "toast.readonlySaveBlocked": "\"{name}\" is read-only. Please use Save As (⇧⌘S)",
      "toast.saveAsAction": "Save As ⇧⌘S",
      "toast.exportedStandalone": "Exported \"{name}\"",
      "toast.updatedFile": "Updated \"{name}\"",
      "toast.revealAction": "Reveal in Gotoo",
      "toast.savedPrefix": "Saved",
      "toast.savedAsPrefix": "Saved As",
      "toast.renamedNote": " (auto-renamed)",
      "toast.savedMessage": "{prefix} \"{name}\"{renameNote}",
      "toast.savedStatus": "{message} and revealed in middle pane",
      "toast.saveIncomplete": "Save did not complete, please try again",
      "toast.saveIncompleteFile": "Save did not complete for \"{name}\"",
      "toast.saveFailedDefault": "Failed to save file",
      "toast.saveFailedGeneric": "Save failed",
      "toast.fileConflictStatus": "\"{name}\" has an external modification conflict",
      "toast.overwriteBlocked": "Cannot update \"{name}\" in place. Please use Save As (⇧⌘S)",
      "toast.saveFailed": "Save failed: {reason}",
      "copyAll.totalLine": "Total = {total}",
      "engine.filePrefix": "Calculation",
      "engine.error.short.syntax": "Syntax error",
      "engine.error.short.overflow": "Overflow",
      "engine.error.short.invalidNumber": "Invalid number",
      "engine.error.short.divZero": "Div by 0",
      "engine.error.short.domain": "Invalid op",
      "engine.error.short.invalidRef": "Invalid ref",
      "engine.error.short.emptyRef": "Empty ref",
      "engine.error.short.noPrevRef": "No prev value",
      "engine.error.short.missingParen": "Missing )",
      "engine.error.short.extraParen": "Extra )",
      "engine.error.short.missingOp": "Missing op",
      "engine.error.overflowPrecision": "Number exceeds precision limit",
      "engine.error.invalidNumber": "Invalid number",
      "engine.error.parseNumber": "Cannot parse number: {raw}",
      "engine.error.overflowRange": "Number out of range",
      "engine.error.overflowInvalid": "Invalid or overflowing number",
      "engine.error.divZero": "Cannot divide by 0",
      "engine.error.zeroNegPow": "Cannot raise 0 to a negative power",
      "engine.error.expTooLarge": "Exponent too large",
      "engine.error.negNonIntPow": "Cannot raise a negative number to a non-integer power",
      "engine.error.overflow": "Numeric overflow",
      "engine.error.invalidRef": "Can only reference lines above the current line (line {line})",
      "engine.error.emptyRef": "Line {line} has no numeric value",
      "engine.error.noPrevRef": "No numeric line above",
      "engine.error.deNeedsPercent": "Expected a percentage after \"的\"",
      "engine.error.incompleteExpr": "Incomplete expression",
      "engine.error.missingParen": "Missing closing parenthesis )",
      "engine.error.unexpectedToken": "Unexpected token: {token}",
      "engine.error.extraParen": "Unexpected closing parenthesis )",
      "engine.error.missingOp": "Missing operator between adjacent values",
      "engine.error.cannotParse": "Cannot parse: {token}",
      "engine.error.syntax": "Syntax error",
      "engine.error.varMissingValue": "Missing valid value on right-hand side of variable",
      "engine.md.summary": "> Total: **{total}** ({count} items · Average {avg}) · Saved at {timestamp}",
      "engine.md.summaryEmpty": "> No valid calculation items · Saved at {timestamp}",
      "engine.md.tableHeader": "| Line | Expression & Notes | Result |",
      "engine.md.tableTotalRow": "| **Total** | **{count} valid calculations** | **{total}** |"
    },
    "zh-Hans": {
      "app.title": "灵算计算器",
      "toolbar.ariaLabel": "计算器操作栏",
      "toolbar.folderPill.title": "点击更换保存文件夹 (⇧⌘S)",
      "toolbar.folderPill.ariaLabel": "当前保存目录",
      "toolbar.folderPill.ariaDynamic": "{name}，保存目录（{mode}）",
      "toolbar.folderPill.defaultName": "文稿",
      "toolbar.folderPill.defaultPath": "~/Documents（默认保存位置）",
      "toolbar.folderPill.mode.active": "跟随当前中栏目录",
      "toolbar.folderPill.mode.pinned": "已固定保存文件夹",
      "toolbar.folderPill.mode.default": "默认文稿目录",
      "toolbar.folderPill.tooltip": "保存目录：{path}\n模式：{mode}\n点击更换保存文件夹 (⇧⌘S)",
      "toolbar.filenamePreview.title": "智能建议文件名",
      "toolbar.filenamePreview.emptyTitle": "保存为 .calc.md (⌘S)",
      "toolbar.filenamePreview.tooltip": "智能文件名：{name} (⌘S 保存)",
      "toolbar.filePill.title": "当前打开的计算文件",
      "toolbar.filePill.ariaLabel": "当前打开的计算文件",
      "toolbar.filePill.dirtyAriaLabel": "有未保存更改",
      "toolbar.filePill.readonly": "只读",
      "toolbar.filePill.status.readonly": "只读（请使用 ⇧⌘S 另存为）",
      "toolbar.filePill.status.dirty": "有未保存更改",
      "toolbar.filePill.status.synced": "已同步",
      "toolbar.filePill.tooltip": "{path}\n状态：{status}\n⌘S 原地保存 · ⇧⌘S 另存为 · ⌘N 新建草稿",
      "toolbar.filePill.ariaCurrent": "{name}，当前计算文件",
      "toolbar.filePill.ariaCurrentDirty": "{name}，有未保存更改",
      "toolbar.filePill.ariaCurrentReadonly": "{name}，只读",
      "toolbar.filePill.ariaCurrentReadonlyDirty": "{name}，只读，有未保存更改",
      "toolbar.saveAs.title": "另存为新文件… ⇧⌘S",
      "toolbar.saveAs.ariaLabel": "另存为新文件",
      "toolbar.save.label": "保存",
      "toolbar.save.title": "保存为 .calc.md 并在中栏定位 ⌘S",
      "toolbar.save.ariaLabel": "保存计算记录",
      "toolbar.save.titleReadonly": "「{name}」为只读文件，请使用另存为 ⇧⌘S",
      "toolbar.save.titleInPlace": "原地更新保存「{name}」 ⌘S",
      "toolbar.more.title": "更多操作",
      "toolbar.more.ariaLabel": "更多操作",
      "toast.close.title": "关闭提示",
      "toast.close.ariaLabel": "关闭提示",
      "banner.close.title": "关闭横幅",
      "banner.close.ariaLabel": "关闭横幅",
      "banner.recovery.title": "已恢复未保存更改",
      "banner.recovery.detail": "「{name}」的未保存编辑已从本地缓存恢复。",
      "banner.recovery.save": "保存",
      "banner.recovery.revert": "恢复已保存版本",
      "banner.conflict.title": "磁盘文件已在外部修改",
      "banner.conflict.detail": "「{name}」在磁盘上已被其他应用更改，为避免覆盖已暂停保存。",
      "banner.conflict.reload": "重新加载磁盘版本",
      "banner.conflict.saveAsCopy": "另存为副本",
      "banner.conflict.overwrite": "覆盖磁盘版本",
      "editor.placeholder": "输入算式或备注，例如：-36.78 智谱两日卡",
      "editor.ariaLabel": "自然语言计算编辑器",
      "answer.ariaLabel": "计算结果列",
      "answer.rowTooltip": "{formatted}\n点击复制 · ⇧+点击复制纯数字 ({plain}) · ⌥+点击插入行引用 (line {line})",
      "answer.rowAriaLabel": "{formatted}，第 {line} 行结果。按回车或空格复制，Shift 复制纯数字，Option 插入行引用",
      "answer.copied": "已复制",
      "total.modeBtn.title": "切换统计维度（总数 / 均值 / 计数）",
      "total.modeBtn.ariaLabel": "{mode}，切换统计维度",
      "total.valueBtn.title": "点击复制当前统计值 (⌥⌘C)，⇧+点击复制无逗号纯数字",
      "total.valueBtn.ariaLabel": "{value}，{mode}。复制统计值",
      "total.copied": "已复制",
      "total.menu.ariaLabel": "统计维度",
      "total.label.sum": "总数",
      "total.label.avg": "均值",
      "total.label.count": "计数",
      "total.countItems": "{count} 项",
      "total.tooltip": "总数：{total} · 均值：{avg} · 计数：{count} 项\n点击数值复制 (⌥⌘C)，⇧+点击复制纯数字",
      "menu.more.ariaLabel": "更多操作",
      "menu.followActiveDir": "跟随当前中栏目录",
      "menu.revealBoundFile": "在中栏定位当前文件",
      "menu.saveAs": "另存为新文件…",
      "menu.revertToSaved": "恢复已保存版本",
      "menu.restoreDraft": "返回上次草稿",
      "menu.insertSubtotal": "插入小计行",
      "menu.insertDivider": "插入分隔线",
      "menu.copyTotal": "复制当前统计值",
      "menu.copyAll": "复制全部结果",
      "menu.showLineNumbers": "显示行号",
      "menu.useGrouping": "千位分隔符",
      "menu.clearAll": "新建 / 清空",
      "menu.newBlankDraft": "新建空白草稿",
      "menu.footerHint": "↑↓ 选择 · ↵ 执行 · Esc 关闭",
      "insert.subtotalKeyword": "小计",
      "toast.restoredDirty": "已恢复「{name}」未保存改动",
      "toast.reloadDiskFailed": "无法读取磁盘最新版本",
      "toast.reloadedFromDisk": "已重新加载「{name}」的磁盘版本",
      "toast.revertedToSaved": "已恢复「{name}」上次保存内容",
      "toast.revealFailed": "无法在中栏定位文件",
      "toast.currentFile": "当前文件：{path}",
      "toast.copiedValue": "已复制：{value}",
      "toast.copiedLineResult": "已复制第 {line} 行结果：{value}",
      "toast.nothingToCopy": "暂无可复制的内容",
      "toast.copiedAll": "已复制全部算式与结果",
      "toast.copiedAllStatus": "已复制全部计算结果",
      "toast.newBlankDraft": "已新建空白草稿",
      "toast.clearedNotebook": "已清空计算笔记",
      "toast.undo": "撤销",
      "toast.restoredDraft": "已返回上次草稿",
      "toast.standaloneChooseFolder": "当前处于独立预览模式，请在 Gotoo 中选择保存目录",
      "dialog.chooseFolder.saveAs": "选择另存为的目标文件夹",
      "dialog.chooseFolder.default": "更改默认保存文件夹",
      "dialog.reauthorizeFolder": "重新授权保存文件夹",
      "toast.folderSet": "保存目录已设为「{name}」",
      "toast.chooseFolderFailed": "选择文件夹失败",
      "toast.emptyContent": "内容为空，请先输入计算内容",
      "toast.saveInProgress": "正在保存中",
      "toast.emptyContentError": "内容为空",
      "toast.reauthorizeUseCurrent": "上次保存目录尚未在本次会话授权，可改用当前目录保存",
      "toast.reauthorizeChooseFolder": "上次保存目录尚未在本次会话授权，请重新选择保存文件夹",
      "toast.useCurrentFolder": "改用当前目录",
      "toast.chooseFolderAction": "选择文件夹",
      "toast.readonlySaveBlocked": "「{name}」为只读文件，请另存为新文件 (⇧⌘S)",
      "toast.saveAsAction": "另存为 ⇧⌘S",
      "toast.exportedStandalone": "已导出「{name}」",
      "toast.updatedFile": "已更新「{name}」",
      "toast.revealAction": "在中栏定位",
      "toast.savedPrefix": "已保存",
      "toast.savedAsPrefix": "已另存为",
      "toast.renamedNote": "（自动防重命名）",
      "toast.savedMessage": "{prefix}「{name}」{renameNote}",
      "toast.savedStatus": "{message}并在中栏定位",
      "toast.saveIncomplete": "保存未完成，请重试",
      "toast.saveIncompleteFile": "保存「{name}」未完成",
      "toast.saveFailedDefault": "保存文件失败",
      "toast.saveFailedGeneric": "保存失败",
      "toast.fileConflictStatus": "「{name}」存在外部修改冲突",
      "toast.overwriteBlocked": "无法原地更新「{name}」，请另存为新文件 (⇧⌘S)",
      "toast.saveFailed": "保存失败：{reason}",
      "copyAll.totalLine": "总计 = {total}",
      "engine.filePrefix": "计算记录",
      "engine.error.short.syntax": "语法错误",
      "engine.error.short.overflow": "数值溢出",
      "engine.error.short.invalidNumber": "无效数字",
      "engine.error.short.divZero": "不能 ÷ 0",
      "engine.error.short.domain": "无效运算",
      "engine.error.short.invalidRef": "无法引用",
      "engine.error.short.emptyRef": "引用无值",
      "engine.error.short.noPrevRef": "上方无值",
      "engine.error.short.missingParen": "缺少括号",
      "engine.error.short.extraParen": "多余括号",
      "engine.error.short.missingOp": "缺少运算符",
      "engine.error.overflowPrecision": "数值超出精度上限",
      "engine.error.invalidNumber": "无效数字",
      "engine.error.parseNumber": "无法解析数字: {raw}",
      "engine.error.overflowRange": "数值超出范围",
      "engine.error.overflowInvalid": "数值无效或溢出",
      "engine.error.divZero": "不能除以 0",
      "engine.error.zeroNegPow": "0 不能取负次幂",
      "engine.error.expTooLarge": "指数过大",
      "engine.error.negNonIntPow": "负数不能开非整数次幂",
      "engine.error.overflow": "数值溢出",
      "engine.error.invalidRef": "只能引用当前行上方的行 (line {line})",
      "engine.error.emptyRef": "第 {line} 行无可用数值",
      "engine.error.noPrevRef": "上方无可用数值行",
      "engine.error.deNeedsPercent": "「的」后需要百分比",
      "engine.error.incompleteExpr": "表达式不完整",
      "engine.error.missingParen": "缺少右括号 )",
      "engine.error.unexpectedToken": "意外符号: {token}",
      "engine.error.extraParen": "多余的右括号 )",
      "engine.error.missingOp": "相邻数值之间缺少运算符",
      "engine.error.cannotParse": "无法解析: {token}",
      "engine.error.syntax": "语法错误",
      "engine.error.varMissingValue": "变量右侧缺少有效数值",
      "engine.md.summary": "> 总计：**{total}**（{count} 项 · 均值 {avg}） · 保存于 {timestamp}",
      "engine.md.summaryEmpty": "> 暂无有效计算项 · 保存于 {timestamp}",
      "engine.md.tableHeader": "| 行 | 表达式与说明 | 结果 |",
      "engine.md.tableTotalRow": "| **总计** | **共 {count} 项有效计算** | **{total}** |"
    }
  };

  let explicitLocaleOverride = null;

  function normalizeLocale(raw) {
    if (typeof raw !== "string") return null;
    const cleaned = raw.trim().replace(/_/g, "-").toLowerCase();
    if (!cleaned) return null;
    if (cleaned === "zh" || cleaned.startsWith("zh-")) {
      return "zh-Hans";
    }
    if (cleaned === "en" || cleaned.startsWith("en-")) {
      return "en";
    }
    return null;
  }

  function resolveLocale(explicitLocale) {
    const fromArg = normalizeLocale(explicitLocale);
    if (fromArg) return fromArg;

    if (explicitLocaleOverride) return explicitLocaleOverride;

    const win = root && typeof root.window === "object" ? root.window : root;
    if (win && win.gotoo && typeof win.gotoo.locale === "string") {
      const fromBridge = normalizeLocale(win.gotoo.locale);
      if (fromBridge) return fromBridge;
    }

    const doc = root && typeof root.document === "object" ? root.document : null;
    if (doc && doc.documentElement) {
      const fromData = normalizeLocale(
        doc.documentElement.dataset && doc.documentElement.dataset.gotooLocale
      );
      if (fromData) return fromData;
      const fromLang = normalizeLocale(doc.documentElement.lang);
      if (fromLang) return fromLang;
    }

    const nav = root && typeof root.navigator === "object" ? root.navigator : null;
    if (doc && nav && typeof nav.language === "string") {
      const fromNav = normalizeLocale(nav.language);
      if (fromNav) return fromNav;
    }

    return "zh-Hans";
  }

  function setLocale(nextLocale) {
    explicitLocaleOverride = normalizeLocale(nextLocale);
    return resolveLocale();
  }

  function getLocale() {
    return resolveLocale();
  }

  function interpolate(template, params) {
    if (!params || typeof params !== "object") return template;
    return String(template).replace(/\{([A-Za-z0-9_]+)\}/g, (match, key) => {
      return Object.prototype.hasOwnProperty.call(params, key) ? String(params[key]) : match;
    });
  }

  function t(key, params, localeOverride) {
    const locale = resolveLocale(localeOverride);
    const table = DICTIONARIES[locale] || DICTIONARIES.en;
    const raw =
      (table && Object.prototype.hasOwnProperty.call(table, key) && table[key]) ||
      (DICTIONARIES.en && Object.prototype.hasOwnProperty.call(DICTIONARIES.en, key)
        ? DICTIONARIES.en[key]
        : key);
    return interpolate(raw, params);
  }

  function applyDOMTranslations(targetRoot, localeOverride) {
    const doc = targetRoot || (root && root.document ? root.document : null);
    if (!doc || typeof doc.querySelectorAll !== "function") return;
    const locale = resolveLocale(localeOverride);

    if (doc.documentElement) {
      doc.documentElement.lang = locale;
    }
    if (typeof doc.title === "string" || "title" in doc) {
      doc.title = t("app.title", null, locale);
    }

    const textNodes = doc.querySelectorAll("[data-i18n]");
    for (let i = 0; i < textNodes.length; i += 1) {
      const el = textNodes[i];
      const key = el.getAttribute && el.getAttribute("data-i18n");
      if (key) {
        el.textContent = t(key, null, locale);
      }
    }

    const titleNodes = doc.querySelectorAll("[data-i18n-title]");
    for (let i = 0; i < titleNodes.length; i += 1) {
      const el = titleNodes[i];
      const key = el.getAttribute && el.getAttribute("data-i18n-title");
      if (key) {
        el.title = t(key, null, locale);
      }
    }

    const ariaNodes = doc.querySelectorAll("[data-i18n-aria-label]");
    for (let i = 0; i < ariaNodes.length; i += 1) {
      const el = ariaNodes[i];
      const key = el.getAttribute && el.getAttribute("data-i18n-aria-label");
      if (key && typeof el.setAttribute === "function") {
        el.setAttribute("aria-label", t(key, null, locale));
      }
    }
  }

  return {
    DICTIONARIES,
    SUPPORTED_LOCALES: Object.keys(DICTIONARIES),
    normalizeLocale,
    resolveLocale,
    getLocale,
    setLocale,
    t,
    applyDOMTranslations,
  };
});
