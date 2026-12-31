import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const BUILTIN_DIR = path.resolve(__dirname, "../../Sources/GotooCore/BuiltInPlugins");

const PLUGINS = [
  {
    dir: "dev-packages",
    id: "com.gotoo.packages",
    requiredPermissions: [
      "theme.read",
      "workspace.read.metadata",
      "clipboard.write",
      "ui.status",
      "system.packages.read"
    ]
  },
  {
    dir: "ai-agents",
    id: "com.gotoo.ai-agents",
    requiredPermissions: [
      "theme.read",
      "workspace.read.metadata",
      "workspace.chooseFolder",
      "clipboard.write",
      "ui.status",
      "system.localhost.read",
      "system.localhost.stop",
      "agents.config.read",
      "agents.config.write",
      "agents.launch"
    ]
  }
];

for (const spec of PLUGINS) {
  const root = path.join(BUILTIN_DIR, spec.dir);

  test(`${spec.dir} manifest.json has valid schema, permissions, and en/zh-Hans localizations`, () => {
    const manifestPath = path.join(root, "manifest.json");
    assert.ok(fs.existsSync(manifestPath), `missing ${manifestPath}`);
    const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));

    assert.equal(manifest.schemaVersion, 1);
    assert.equal(manifest.id, spec.id);
    assert.deepEqual(manifest.kind, ["widget"]);
    assert.ok(manifest.slots.includes("slot.rightPanel.tab"));
    assert.equal(manifest.widget.entry, "ui/index.html");
    assert.equal(manifest.widget.preferredMinWidth, 220);

    for (const perm of spec.requiredPermissions) {
      assert.ok(manifest.permissions.includes(perm), `${spec.dir} missing permission ${perm}`);
    }

    for (const lang of ["en", "zh-Hans"]) {
      const loc = manifest.localizations?.[lang];
      assert.ok(loc && typeof loc.name === "string" && loc.name.length > 0);
      assert.ok(loc && typeof loc.description === "string" && loc.description.length > 0);
      assert.ok(loc && typeof loc.widget?.tabTitle === "string" && loc.widget.tabTitle.length > 0);
    }
  });

  test(`${spec.dir} UI enforces <246pt tier-icon-only and 0.5px hairline borders in default contrast mode`, () => {
    const css = fs.readFileSync(path.join(root, "ui/style.css"), "utf8");
    const js = fs.readFileSync(path.join(root, "ui/app.js"), "utf8");
    const html = fs.readFileSync(path.join(root, "ui/index.html"), "utf8");

    assert.match(css, /--[a-z]+-border-width:\s*0\.5px;/, "must define 0.5px hairline border width in default mode");
    assert.match(css, /\.app-shell\.tier-icon-only\s+\.btn-label\s*\{\s*display:\s*none;/, "must hide button labels in .tier-icon-only");
    assert.match(js, /width\s*<\s*246/, "must toggle compact/icon-only tier below 246px");
    assert.match(js, /classList\.toggle\(\s*"tier-icon-only"/, "must toggle tier-icon-only on root shell");
    assert.ok(html.includes('id="app" class="app-shell"'), "must render root .app-shell");
  });

  test(`${spec.dir} ui/i18n.js provides complete en and zh-Hans dictionary parity`, async () => {
    const i18nMod = await import(path.join(root, "ui/i18n.js"));
    const api = i18nMod.default || i18nMod;
    const enKeys = Object.keys(api.DICTIONARIES.en).sort();
    const zhKeys = Object.keys(api.DICTIONARIES["zh-Hans"]).sort();
    assert.deepEqual(enKeys, zhKeys);
    assert.ok(enKeys.length >= 20);

    api.setLocale("zh-Hans");
    assert.equal(api.getLocale(), "zh-Hans");
    assert.equal(api.t("app.title"), api.DICTIONARIES["zh-Hans"]["app.title"]);
    api.setLocale("en");
    assert.equal(api.getLocale(), "en");
  });
}

test("dev-packages ui/app.js guards overlapping refreshes and disables #refresh-btn until completion", () => {
  const js = fs.readFileSync(path.join(BUILTIN_DIR, "dev-packages/ui/app.js"), "utf8");

  assert.match(js, /async function refreshPackages\(\)\s*\{\s*if\s*\(\s*state\.loading\s*\)\s*\{\s*return;\s*\}/);
  assert.match(js, /els\.refreshBtn\.disabled\s*=\s*true;/);
  assert.match(js, /finally\s*\{[\s\S]*?state\.loading\s*=\s*false;[\s\S]*?els\.refreshBtn\.disabled\s*=\s*false;/);
});

test("dev-packages UI surfaces manager scan errors with error chips, role=alert banners, and inline retry", () => {
  const root = path.join(BUILTIN_DIR, "dev-packages");
  const js = fs.readFileSync(path.join(root, "ui/app.js"), "utf8");
  const css = fs.readFileSync(path.join(root, "ui/style.css"), "utf8");

  assert.match(js, /status\s*===\s*"failed"/, "must check failed manager status");
  assert.match(js, /status\s*===\s*"timed_out"/, "must check timed_out manager status");
  assert.match(js, /setAttribute\(\s*"role",\s*"alert"\s*\)/, "must render role=alert error banners");
  assert.match(js, /refreshPackages\(\)/, "must wire inline retry to refreshPackages()");
  assert.match(css, /\.chip-btn\.is-error/, "must style error manager chips");
  assert.match(css, /\.error-banner/, "must style inline error banners");
  assert.match(css, /\.app-shell\.tier-icon-only\s+\.retry-btn/, "must adapt retry button in tier-icon-only");
});

test("ai-agents UI tracks bridge rejections via Promise.allSettled with per-section role=alert notes and retry", () => {
  const root = path.join(BUILTIN_DIR, "ai-agents");
  const js = fs.readFileSync(path.join(root, "ui/app.js"), "utf8");
  const css = fs.readFileSync(path.join(root, "ui/style.css"), "utf8");

  assert.match(js, /localhostError/, "must track localhostError state");
  assert.match(js, /agentsError/, "must track agentsError state");
  assert.match(js, /Promise\.allSettled\(/, "must use Promise.allSettled instead of swallowing rejections");
  assert.match(js, /setAttribute\(\s*"role",\s*"alert"\s*\)/, "must render role=alert error notes");
  assert.match(css, /\.count-pill\.is-error/, "must style error count pill");
  assert.match(css, /\.error-note/, "must style inline error note");
});

function assertLabelInName(visibleLabel, accessibleName, context) {
  const normalizedVisible = visibleLabel.trim().toLowerCase();
  const normalizedAccessible = accessibleName.trim().toLowerCase();
  assert.ok(
    normalizedAccessible.includes(normalizedVisible),
    `${context}: accessible name "${accessibleName}" must contain visible label "${visibleLabel}"`
  );
  assert.ok(
    normalizedAccessible.startsWith(normalizedVisible),
    `${context}: accessible name "${accessibleName}" should start with visible label "${visibleLabel}"`
  );
}

test("built-in plugins satisfy WCAG 2.2 SC 2.5.3 Label in Name across en and zh-Hans locales", async () => {
  const pkgI18nMod = await import(path.join(BUILTIN_DIR, "dev-packages/ui/i18n.js"));
  const pkgI18n = pkgI18nMod.default || pkgI18nMod;
  const agentsI18nMod = await import(path.join(BUILTIN_DIR, "ai-agents/ui/i18n.js"));
  const agentsI18n = agentsI18nMod.default || agentsI18nMod;
  const calcI18nMod = await import(path.join(BUILTIN_DIR, "soulver-calculator/ui/i18n.js"));
  const calcI18n = calcI18nMod.default || calcI18nMod;

  for (const locale of ["en", "zh-Hans"]) {
    pkgI18n.setLocale(locale);
    assertLabelInName(pkgI18n.t("sort.size"), pkgI18n.t("sort.ariaLabel.size"), `dev-packages #sort-btn size (${locale})`);
    assertLabelInName(pkgI18n.t("sort.name"), pkgI18n.t("sort.ariaLabel.name"), `dev-packages #sort-btn name (${locale})`);
    assertLabelInName(pkgI18n.t("refresh.label"), pkgI18n.t("refresh.ariaLabel"), `dev-packages #refresh-btn (${locale})`);
    assertLabelInName(pkgI18n.t("export.saveLabel"), pkgI18n.t("export.saveAriaLabel"), `dev-packages #save-list-btn (${locale})`);
    assertLabelInName(pkgI18n.t("export.copyLabel"), pkgI18n.t("export.copyAriaLabel"), `dev-packages #copy-list-btn (${locale})`);
    assertLabelInName(pkgI18n.t("tidy.autoremoveLabel"), pkgI18n.t("tidy.autoremoveTitle"), `dev-packages #copy-autoremove-btn (${locale})`);
    assertLabelInName(pkgI18n.t("export.reveal"), pkgI18n.t("export.revealTitle"), `dev-packages .toast-reveal-btn (${locale})`);
    assertLabelInName(pkgI18n.t("action.retry"), pkgI18n.t("action.retryTitle"), `dev-packages .retry-btn (${locale})`);
    assertLabelInName(
      pkgI18n.t("pkg.copyUninstall"),
      pkgI18n.t("pkg.copyUninstallTitle", { command: "brew uninstall jq" }),
      `dev-packages .row-action-btn (${locale})`
    );

    agentsI18n.setLocale(locale);
    assertLabelInName(
      agentsI18n.t("action.launchAgent.label"),
      agentsI18n.t("action.launchAgent.ariaLabel"),
      `ai-agents #launch-agent-btn (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("action.copySetup.label"),
      agentsI18n.t("action.copySetup.ariaLabel"),
      `ai-agents #copy-setup-btn (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("action.refresh.label"),
      agentsI18n.t("action.refresh.ariaLabel"),
      `ai-agents #refresh-btn (${locale})`
    );
    assertLabelInName(agentsI18n.t("action.retry"), agentsI18n.t("action.retryTitle"), `ai-agents .retry-btn (${locale})`);
    assertLabelInName(agentsI18n.t("action.undo"), agentsI18n.t("action.undoTitle"), `ai-agents #toast-action-btn (${locale})`);
    assertLabelInName(
      agentsI18n.t("launcher.copyInstall"),
      agentsI18n.t("launcher.copyInstallTitle", { command: "npm install -g @openai/codex" }),
      `ai-agents launcher copyInstall (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("mcp.share"),
      agentsI18n.t("mcp.shareTitle", { name: "gotoo" }),
      `ai-agents mcp share (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("localhost.copyUrl"),
      agentsI18n.t("localhost.copyUrlTitle", { url: "http://localhost:3000" }),
      `ai-agents localhost copyUrl (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("localhost.stop"),
      agentsI18n.t("localhost.stopTitle", { name: "node", port: 3000 }),
      `ai-agents localhost stop (${locale})`
    );

    calcI18n.setLocale(locale);
    assertLabelInName(
      calcI18n.t("toolbar.save.label"),
      calcI18n.t("toolbar.save.ariaLabel"),
      `soulver-calculator #btn-save (${locale})`
    );
    assertLabelInName(
      calcI18n.t("total.label.sum"),
      calcI18n.t("total.modeBtn.ariaLabel", { mode: calcI18n.t("total.label.sum") }),
      `soulver-calculator #total-mode-btn (${locale})`
    );
    assertLabelInName(
      "42",
      calcI18n.t("total.valueBtn.ariaLabel", { value: "42", mode: calcI18n.t("total.label.sum") }),
      `soulver-calculator #total-value-btn (${locale})`
    );
  }

  pkgI18n.setLocale("en");
  agentsI18n.setLocale("en");
  calcI18n.setLocale("en");

  const pkgHtml = fs.readFileSync(path.join(BUILTIN_DIR, "dev-packages/ui/index.html"), "utf8");
  const pkgJs = fs.readFileSync(path.join(BUILTIN_DIR, "dev-packages/ui/app.js"), "utf8");
  const agentsHtml = fs.readFileSync(path.join(BUILTIN_DIR, "ai-agents/ui/index.html"), "utf8");

  assert.match(pkgHtml, /id="sort-btn"[\s\S]*?aria-label="Size\b/);
  assert.match(pkgHtml, /id="save-list-btn"[\s\S]*?aria-label="Save List\b/);
  assert.match(pkgHtml, /id="copy-list-btn"[\s\S]*?aria-label="Copy List\b/);
  assert.match(pkgHtml, /id="refresh-btn"[\s\S]*?aria-label="Refresh\b/);
  assert.match(pkgJs, /sortBtn\.setAttribute\(\s*"aria-label"/, "must sync #sort-btn aria-label when toggling sort mode");
  assert.match(agentsHtml, /id="launch-agent-btn"[\s\S]*?aria-label="Start Agent\b/);
  assert.match(agentsHtml, /id="copy-setup-btn"[\s\S]*?aria-label="Copy Setup\b/);
});

test("ai-agents UI wires Usage section, Start Agent launcher popover, and reversible MCP sharing with Undo toast", () => {
  const root = path.join(BUILTIN_DIR, "ai-agents");
  const html = fs.readFileSync(path.join(root, "ui/index.html"), "utf8");
  const js = fs.readFileSync(path.join(root, "ui/app.js"), "utf8");
  const css = fs.readFileSync(path.join(root, "ui/style.css"), "utf8");

  assert.ok(html.includes('id="usage-section"'), "must render #usage-section");
  assert.ok(html.includes('id="launch-agent-btn"'), "must render #launch-agent-btn");
  assert.ok(html.includes('id="launcher-popover"'), "must render #launcher-popover");
  assert.ok(html.includes('id="toast-action-btn"'), "must render #toast-action-btn for Undo");

  assert.match(js, /agents\.usage\(/, "must call gotoo.agents.usage");
  assert.match(js, /agents\.launch\(/, "must call gotoo.agents.launch");
  assert.match(js, /agents\.shareMCP\(/, "must call gotoo.agents.shareMCP");
  assert.match(js, /agents\.undoMCPShare\(/, "must call gotoo.agents.undoMCPShare");
  assert.match(js, /usageError/, "must track usageError state");

  assert.match(css, /\.usage-metrics-row\b/, "must style usage summary metrics row");
  assert.match(css, /\.launcher-popover\b/, "must style launcher popover");
  assert.match(css, /\.share-drawer\b/, "must style inline MCP share drawer");
  assert.match(css, /\.toast-action-btn\b/, "must style toast Undo action button");
});

test("built-in plugin stylesheets enforce 24px target minimums, fluid text scaling, and prefers-reduced-motion", () => {
  const pkgCss = fs.readFileSync(path.join(BUILTIN_DIR, "dev-packages/ui/style.css"), "utf8");
  const agentsCss = fs.readFileSync(path.join(BUILTIN_DIR, "ai-agents/ui/style.css"), "utf8");
  const calcCss = fs.readFileSync(path.join(BUILTIN_DIR, "soulver-calculator/ui/style.css"), "utf8");

  for (const [name, css] of [
    ["dev-packages", pkgCss],
    ["ai-agents", agentsCss],
    ["soulver-calculator", calcCss]
  ]) {
    assert.match(css, /var\(--gotoo-target-min,\s*24px\)/, `${name} must use --gotoo-target-min with 24px standalone fallback`);
    assert.match(css, /@media\s*\(prefers-reduced-motion:\s*reduce\)/, `${name} must honor prefers-reduced-motion`);
    assert.match(css, /:root\[data-gotoo-reduce-motion="true"\]/, `${name} must honor data-gotoo-reduce-motion`);
  }

  assert.doesNotMatch(pkgCss, /\.row-action-btn\s*\{[^}]*\bheight:\s*22px;/, "dev-packages .row-action-btn must not fix 22px height");
  assert.doesNotMatch(pkgCss, /\.tier-icon-only\s+\.row-action-btn\s*\{[^}]*\bwidth:\s*22px;/, "dev-packages icon-only .row-action-btn must not fix 22px width");
  assert.doesNotMatch(agentsCss, /\.mini-btn\s*\{[^}]*\bheight:\s*22px;/, "ai-agents .mini-btn must not fix 22px height");
  assert.doesNotMatch(agentsCss, /\.tier-icon-only\s+\.mini-btn\.has-icon\s*\{[^}]*\bwidth:\s*22px;/, "ai-agents icon-only .mini-btn must not fix 22px width");

  assert.match(calcCss, /--calc-font-size:\s*calc\(13\.5px \* var\(--calc-text-scale\)\);/, "must preserve calculator editor font-size token");
  assert.match(calcCss, /--calc-line-height:\s*calc\(26px \* var\(--calc-text-scale\)\);/, "must preserve calculator editor line-height token");
  assert.doesNotMatch(calcCss, /\.toolbar\s*\{[^}]*\bheight:\s*36px;/, "calculator .toolbar must use fluid min-height instead of fixed 36px height");
  assert.doesNotMatch(calcCss, /\.menu-item\s*\{[^}]*\bheight:\s*26px;/, "calculator .menu-item must use fluid min-height instead of fixed 26px height");
});

test("dev-packages Tidy up filters (Left behind, Two of the same, Not run lately) compose with manager chips and search text", async () => {
  const logicMod = await import(path.join(BUILTIN_DIR, "dev-packages/ui/app.js"));
  const { filterPackages, computeTidyCounts } = logicMod.default || logicMod;

  const samplePackages = [
    {
      id: "homebrew:ripgrep",
      name: "ripgrep",
      manager: "homebrew",
      managerDisplayName: "Homebrew",
      sizeBytes: 12_000_000,
      description: "Fast regex search",
      isOrphanDependency: false,
      duplicateGroupKey: "ripgrep",
      isUnused: false
    },
    {
      id: "cargo:ripgrep",
      name: "ripgrep",
      manager: "cargo",
      managerDisplayName: "Cargo",
      sizeBytes: 14_000_000,
      description: "Fast regex search crate",
      isOrphanDependency: false,
      duplicateGroupKey: "ripgrep",
      isUnused: true
    },
    {
      id: "homebrew:orphan-lib",
      name: "orphan-lib",
      manager: "homebrew",
      managerDisplayName: "Homebrew",
      sizeBytes: 4_000_000,
      description: "Unused shared library",
      isOrphanDependency: true,
      duplicateGroupKey: null,
      isUnused: true
    },
    {
      id: "homebrew:node",
      name: "node",
      manager: "homebrew",
      managerDisplayName: "Homebrew",
      sizeBytes: 60_000_000,
      description: "JavaScript runtime",
      isOrphanDependency: false,
      duplicateGroupKey: "node",
      isUnused: false
    },
    {
      id: "homebrew:node@24",
      name: "node@24",
      manager: "homebrew",
      managerDisplayName: "Homebrew",
      sizeBytes: 62_000_000,
      description: "JavaScript runtime 24",
      isOrphanDependency: false,
      duplicateGroupKey: "node",
      isUnused: true
    },
    {
      id: "npm:typescript",
      name: "typescript",
      manager: "npm",
      managerDisplayName: "npm",
      sizeBytes: 30_000_000,
      description: "TypeScript compiler",
      isOrphanDependency: false,
      duplicateGroupKey: null,
      isUnused: false
    }
  ];

  assert.deepEqual(computeTidyCounts(samplePackages, "all"), {
    orphan: 1,
    duplicate: 4,
    unused: 3
  });
  assert.deepEqual(computeTidyCounts(samplePackages, "homebrew"), {
    orphan: 1,
    duplicate: 3,
    unused: 2
  });

  // Left behind (orphan) filter
  const orphans = filterPackages(samplePackages, { selectedTidy: "orphan" });
  assert.deepEqual(orphans.map((p) => p.id), ["homebrew:orphan-lib"]);

  // Two of the same (duplicate) filter
  const duplicates = filterPackages(samplePackages, { selectedTidy: "duplicate", sortBy: "name" });
  assert.deepEqual(duplicates.map((p) => p.id), [
    "homebrew:node",
    "homebrew:node@24",
    "homebrew:ripgrep",
    "cargo:ripgrep"
  ]);

  // Duplicate + manager chip composition
  const brewDuplicates = filterPackages(samplePackages, {
    selectedManager: "homebrew",
    selectedTidy: "duplicate",
    sortBy: "size"
  });
  assert.deepEqual(brewDuplicates.map((p) => p.id), [
    "homebrew:node@24",
    "homebrew:node",
    "homebrew:ripgrep"
  ]);

  // Duplicate + search text composition
  const nodeDuplicates = filterPackages(samplePackages, {
    selectedTidy: "duplicate",
    searchQuery: "node",
    sortBy: "name"
  });
  assert.deepEqual(nodeDuplicates.map((p) => p.id), ["homebrew:node", "homebrew:node@24"]);

  // Not run lately (unused) filter + manager + search composition
  const unusedAll = filterPackages(samplePackages, { selectedTidy: "unused", sortBy: "name" });
  assert.deepEqual(unusedAll.map((p) => p.id), [
    "homebrew:node@24",
    "homebrew:orphan-lib",
    "cargo:ripgrep"
  ]);

  const unusedCargoRipgrep = filterPackages(samplePackages, {
    selectedManager: "cargo",
    selectedTidy: "unused",
    searchQuery: "ripgrep"
  });
  assert.deepEqual(unusedCargoRipgrep.map((p) => p.id), ["cargo:ripgrep"]);
});
