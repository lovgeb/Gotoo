import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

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
    assertLabelInName(
      "Homebrew · 12.3 MB",
      pkgI18n.t("cache.chipAriaLabel", { label: "Homebrew · 12.3 MB", command: "brew cleanup" }),
      `dev-packages #cache-chips button (${locale})`
    );
    assertLabelInName(
      pkgI18n.t("toast.dismiss"),
      pkgI18n.t("toast.dismissTitle"),
      `dev-packages .toast-dismiss-btn (${locale})`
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

function createDeferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

async function flushMicrotasks(turns = 8) {
  for (let i = 0; i < turns; i += 1) {
    await Promise.resolve();
  }
}

function createMockElement(tagName, id = "") {
  const listeners = new Map();
  const attributes = new Map();
  const classes = new Set();

  const el = {
    tagName: String(tagName || "div").toUpperCase(),
    id,
    children: [],
    dataset: {},
    style: {},
    textContent: "",
    title: "",
    type: "",
    value: "",
    selected: false,
    disabled: false,
    hidden: false,
    clientWidth: 320,
    get className() {
      return Array.from(classes).join(" ");
    },
    set className(val) {
      classes.clear();
      String(val || "")
        .split(/\s+/)
        .filter(Boolean)
        .forEach((c) => classes.add(c));
    },
    classList: {
      add(...names) {
        names.forEach((n) => classes.add(n));
      },
      remove(...names) {
        names.forEach((n) => classes.delete(n));
      },
      toggle(name, force) {
        if (force === undefined) {
          if (classes.has(name)) {
            classes.delete(name);
            return false;
          }
          classes.add(name);
          return true;
        }
        if (force) {
          classes.add(name);
          return true;
        }
        classes.delete(name);
        return false;
      },
      contains(name) {
        return classes.has(name);
      }
    },
    setAttribute(name, value) {
      attributes.set(name, String(value));
    },
    getAttribute(name) {
      return attributes.has(name) ? attributes.get(name) : null;
    },
    removeAttribute(name) {
      attributes.delete(name);
    },
    appendChild(child) {
      if (child && child.__isFragment) {
        for (const item of child.children) {
          this.children.push(item);
        }
        child.children.length = 0;
        return child;
      }
      this.children.push(child);
      return child;
    },
    replaceChildren(...nodes) {
      this.children.length = 0;
      for (const node of nodes) {
        this.appendChild(node);
      }
    },
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(fn);
    },
    dispatchEvent(ev) {
      const list = listeners.get(ev.type) || [];
      for (const fn of list) {
        fn(ev);
      }
    },
    click() {
      if (this.disabled) return;
      this.dispatchEvent({ type: "click", target: this });
    },
    forceClick() {
      this.dispatchEvent({ type: "click", target: this });
    },
    querySelectorAll(selector) {
      const matches = [];
      const visit = (node) => {
        for (const child of node.children || []) {
          if (matchesSelector(child, selector)) {
            matches.push(child);
          }
          visit(child);
        }
      };
      visit(this);
      return matches;
    },
    querySelector(selector) {
      return this.querySelectorAll(selector)[0] || null;
    }
  };
  return el;
}

function matchesSelector(node, selector) {
  if (!node || !selector) return false;
  if (selector.startsWith(".")) {
    const classNames = selector.slice(1).split(".");
    return classNames.every((cls) => node.classList && node.classList.contains(cls));
  }
  const attrMatch = /^\[([a-zA-Z0-9_-]+)="([^"]+)"\]$/.exec(selector);
  if (attrMatch) {
    return node.getAttribute && node.getAttribute(attrMatch[1]) === attrMatch[2];
  }
  return node.tagName === selector.toUpperCase();
}

function collectText(node) {
  if (!node) return "";
  let out = node.textContent || "";
  for (const child of node.children || []) {
    out += " " + collectText(child);
  }
  return out.trim();
}

function bootAIAgentsApp(bridge) {
  const root = path.join(BUILTIN_DIR, "ai-agents/ui");
  const i18nCode = fs.readFileSync(path.join(root, "i18n.js"), "utf8");
  const appCode = fs.readFileSync(path.join(root, "app.js"), "utf8");

  const ids = [
    "app",
    "workspace-pill",
    "workspace-name",
    "launch-agent-btn",
    "copy-setup-btn",
    "refresh-btn",
    "launcher-popover",
    "launcher-close-btn",
    "launcher-list",
    "launcher-install-box",
    "usage-range-bar",
    "usage-body",
    "localhost-count",
    "localhost-list",
    "mcp-count",
    "mcp-list",
    "configs-count",
    "configs-list",
    "toast",
    "toast-message",
    "toast-action-btn"
  ];
  const elements = new Map();
  for (const id of ids) {
    const el = createMockElement("div", id);
    if (id === "launcher-popover" || id === "launcher-install-box" || id === "toast" || id === "toast-action-btn") {
      el.hidden = true;
    }
    elements.set(id, el);
  }

  const docListeners = new Map();
  const winListeners = new Map();

  const documentMock = {
    readyState: "complete",
    documentElement: { lang: "en", dataset: {} },
    getElementById(id) {
      return elements.get(id) || null;
    },
    createElement(tag) {
      return createMockElement(tag);
    },
    createElementNS(_ns, tag) {
      return createMockElement(tag);
    },
    createDocumentFragment() {
      return {
        __isFragment: true,
        children: [],
        appendChild(child) {
          this.children.push(child);
          return child;
        }
      };
    },
    querySelectorAll() {
      return [];
    },
    addEventListener(type, fn) {
      if (!docListeners.has(type)) docListeners.set(type, []);
      docListeners.get(type).push(fn);
    },
    dispatchEvent(ev) {
      const list = docListeners.get(ev.type) || [];
      for (const fn of list) {
        fn(ev);
      }
    }
  };

  const windowMock = {
    innerWidth: 320,
    gotoo: bridge,
    addEventListener(type, fn) {
      if (!winListeners.has(type)) winListeners.set(type, []);
      winListeners.get(type).push(fn);
    }
  };

  const context = vm.createContext({
    window: windowMock,
    globalThis: windowMock,
    document: documentMock,
    navigator: { language: "en" },
    setTimeout: (fn) => {
      void fn;
      return 1;
    },
    clearTimeout: () => {},
    Promise,
    Array,
    Object,
    String,
    Number,
    Boolean,
    Math
  });

  vm.runInContext(i18nCode, context);
  vm.runInContext(appCode, context);

  return { elements, document: documentMock, window: windowMock };
}

test("ai-agents surfaces usageError as role=alert with retry and isolates partial inspect failures", async () => {
  let usageShouldFail = true;
  let inspectShouldFail = false;
  let usageCalls = 0;

  const bridge = {
    locale: "en",
    localhost: {
      list: async () => ({ servers: [] })
    },
    agents: {
      inspect: async () => {
        if (inspectShouldFail) {
          throw new Error("inspect unavailable");
        }
        return {
          workspacePath: "/tmp/demo",
          workspaceName: "demo",
          configs: [],
          mcpServers: [],
          launchableAgents: [],
          shareTargets: []
        };
      },
      usage: async () => {
        usageCalls += 1;
        if (usageShouldFail) {
          throw new Error("usage log parse failed");
        }
        return {
          today: {
            totals: {
              inputTokens: 1000,
              outputTokens: 500,
              cacheReadTokens: 0,
              cacheWriteTokens: 0,
              totalTokens: 1500,
              estimatedCostUSD: 1.25,
              entryCount: 3
            },
            byAgent: [{ key: "claude", label: "Claude Code", totalTokens: 1500, estimatedCostUSD: 1.25 }]
          }
        };
      }
    }
  };

  const { elements } = bootAIAgentsApp(bridge);
  await flushMicrotasks();

  const usageBody = elements.get("usage-body");
  const alertEl = usageBody.querySelector('[role="alert"]');
  assert.ok(alertEl, "usage failure must render a role=alert error note");
  const alertText = collectText(alertEl);
  assert.ok(alertText.includes("usage log parse failed"), "alert must include usageError detail");
  assert.ok(!collectText(usageBody).includes("$0.00"), "usage failure must not render $0.00");

  const retryBtn = alertEl.querySelector(".mini-btn.is-danger.has-icon");
  assert.ok(retryBtn, "usage error note must include .mini-btn.is-danger.has-icon retry button");

  // Retry succeeds for usage while inspect fails: usage data should still render and MCP/Configs show errors
  usageShouldFail = false;
  inspectShouldFail = true;
  retryBtn.click();
  await flushMicrotasks();

  assert.equal(usageCalls, 2);
  assert.equal(usageBody.querySelector('[role="alert"]'), null, "successful usage load must clear usageError alert");
  const renderedUsage = collectText(usageBody);
  assert.ok(renderedUsage.includes("$1.25"), "usage data must render even when agents.inspect fails");
  assert.ok(renderedUsage.includes("1.5K"), "token total must render when usage succeeds");
  assert.ok(elements.get("mcp-list").querySelector('[role="alert"]'), "MCP section must still show agentsError");
  assert.ok(elements.get("configs-list").querySelector('[role="alert"]'), "Configs section must still show agentsError");
});

test("ai-agents ignores out-of-order refresh responses and clears open drawers on folder switch", async () => {
  const inspectQueue = [createDeferred(), createDeferred()];
  const localhostQueue = [createDeferred(), createDeferred()];
  const usageQueue = [createDeferred(), createDeferred()];
  let callIndex = 0;
  let selectionHandler = null;

  const bridge = {
    locale: "en",
    workspace: {
      onSelectionChange: (fn) => {
        selectionHandler = fn;
      }
    },
    localhost: {
      list: () => localhostQueue[callIndex] ? localhostQueue[callIndex].promise : Promise.resolve({ servers: [] })
    },
    agents: {
      inspect: () => {
        const idx = callIndex;
        callIndex += 1;
        return inspectQueue[idx] ? inspectQueue[idx].promise : Promise.resolve(null);
      },
      usage: () => {
        const idx = callIndex - 1;
        return usageQueue[idx] ? usageQueue[idx].promise : Promise.resolve(null);
      }
    }
  };

  const { elements } = bootAIAgentsApp(bridge);
  assert.equal(callIndex, 1, "initial refresh should start");

  // Trigger rapid folder switch before first refresh settles
  selectionHandler({ activeDirectory: { path: "/tmp/project-b" } });
  assert.equal(callIndex, 2, "folder switch should start second refresh");

  // Resolve second (newer) refresh first
  localhostQueue[1].resolve({
    servers: [{ pid: 202, port: 4000, processName: "vite", url: "http://localhost:4000", canStop: true }]
  });
  inspectQueue[1].resolve({
    workspacePath: "/tmp/project-b",
    workspaceName: "project-b",
    configs: [{ relativePath: "CLAUDE.md", absolutePath: "/tmp/project-b/CLAUDE.md", agent: "claudeCode", kind: "instructions" }],
    mcpServers: [
      {
        id: "mcp-b",
        name: "github",
        transport: "stdio",
        configPath: "/tmp/project-b/.mcp.json",
        clientId: "claudeCode",
        clientDisplayName: "Claude Code",
        scope: "workspace"
      }
    ],
    launchableAgents: [],
    shareTargets: [{ clientId: "codex", displayName: "Codex", configPath: "/tmp/.codex/config.toml", configFormat: "toml" }]
  });
  usageQueue[1].resolve(null);
  await flushMicrotasks();

  assert.equal(elements.get("workspace-name").textContent, "project-b");
  assert.ok(collectText(elements.get("localhost-list")).includes("vite"));

  // Now resolve first (stale) refresh — must NOT overwrite project-b
  localhostQueue[0].resolve({
    servers: [{ pid: 101, port: 3000, processName: "old-server", url: "http://localhost:3000", canStop: true }]
  });
  inspectQueue[0].resolve({
    workspacePath: "/tmp/project-a",
    workspaceName: "project-a",
    configs: [],
    mcpServers: [],
    launchableAgents: [],
    shareTargets: []
  });
  usageQueue[0].resolve(null);
  await flushMicrotasks();

  assert.equal(elements.get("workspace-name").textContent, "project-b", "stale refresh must not overwrite newer workspace");
  assert.ok(collectText(elements.get("localhost-list")).includes("vite"), "stale refresh must not overwrite newer servers");
  assert.ok(!collectText(elements.get("localhost-list")).includes("old-server"));

  // Open both MCP share drawer and localhost stop bar, then switch folder
  const shareBtn = elements.get("mcp-list").querySelector(".mini-btn.has-icon");
  const stopBtn = elements.get("localhost-list").querySelector(".mini-btn.is-danger.has-icon");
  shareBtn.click();
  stopBtn.click();
  assert.ok(elements.get("mcp-list").querySelector(".share-drawer"), "share drawer should open");
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"), "stop confirm bar should open");

  selectionHandler({ activeDirectory: { path: "/tmp/project-c" } });
  assert.equal(elements.get("mcp-list").querySelector(".share-drawer"), null, "folder switch must clear open share drawer");
  assert.equal(elements.get("localhost-list").querySelector(".confirm-bar"), null, "folder switch must clear open stop bar");
});

test("ai-agents guards in-flight launch, MCP share, and server stop actions and handles Escape dismissal", async () => {
  const launchDeferred = createDeferred();
  const shareDeferred = createDeferred();
  const stopDeferred = createDeferred();
  let launchCalls = 0;
  let shareCalls = 0;
  let stopCalls = 0;

  const bridge = {
    locale: "en",
    localhost: {
      list: async () => ({
        servers: [{ pid: 505, port: 5173, processName: "dev", url: "http://localhost:5173", canStop: true }]
      }),
      stop: () => {
        stopCalls += 1;
        return stopDeferred.promise;
      }
    },
    agents: {
      inspect: async () => ({
        workspacePath: "/tmp/app",
        workspaceName: "app",
        configs: [],
        mcpServers: [
          {
            id: "mcp-1",
            name: "filesystem",
            transport: "stdio",
            configPath: "/tmp/app/.mcp.json",
            clientId: "claudeCode",
            clientDisplayName: "Claude Code",
            scope: "workspace"
          }
        ],
        launchableAgents: [
          { agent: "claudeCode", displayName: "Claude Code", binaryName: "claude", installed: true, installCommand: "" }
        ],
        shareTargets: [
          { clientId: "codex", displayName: "Codex", configPath: "/tmp/.codex/config.toml", configFormat: "toml" }
        ]
      }),
      usage: async () => null,
      launch: () => {
        launchCalls += 1;
        return launchDeferred.promise;
      },
      shareMCP: () => {
        shareCalls += 1;
        return shareDeferred.promise;
      }
    }
  };

  const { elements, document } = bootAIAgentsApp(bridge);
  await flushMicrotasks();

  // 1. Launch guard
  elements.get("launch-agent-btn").click();
  assert.equal(elements.get("launcher-popover").hidden, false);
  const launcherBtn = elements.get("launcher-list").querySelector(".launcher-item");
  launcherBtn.click();
  assert.equal(launchCalls, 1);
  const disabledLauncherBtn = elements.get("launcher-list").querySelector(".launcher-item");
  assert.equal(disabledLauncherBtn.disabled, true, "launcher item must be disabled while launching");
  disabledLauncherBtn.forceClick();
  assert.equal(launchCalls, 1, "in-flight guard must block duplicate launch calls");

  launchDeferred.reject(new Error("spawn failed"));
  await flushMicrotasks();
  assert.equal(elements.get("launcher-list").querySelector(".launcher-item").disabled, false, "launcher item must re-enable in finally");

  // 2. Open share drawer and stop bar alongside launcher, verify Escape priority order
  elements.get("mcp-list").querySelector(".mini-btn.has-icon").click();
  elements.get("localhost-list").querySelector(".mini-btn.is-danger.has-icon").click();
  assert.equal(elements.get("launcher-popover").hidden, false);
  assert.ok(elements.get("mcp-list").querySelector(".share-drawer"));
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"));

  // 1st Escape closes launcher popover only
  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(elements.get("launcher-popover").hidden, true, "1st Escape closes launcher popover");
  assert.ok(elements.get("mcp-list").querySelector(".share-drawer"), "share drawer stays open on 1st Escape");
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"), "stop bar stays open on 1st Escape");

  // 3. Share guard & Escape blocked while saving
  const shareConfirmBtn = elements.get("mcp-list").querySelector(".share-drawer-actions").children[0];
  shareConfirmBtn.click();
  assert.equal(shareCalls, 1);
  const savingConfirmBtn = elements.get("mcp-list").querySelector(".share-drawer-actions").children[0];
  assert.equal(savingConfirmBtn.disabled, true, "share confirm button must be disabled while saving");
  savingConfirmBtn.forceClick();
  assert.equal(shareCalls, 1, "in-flight guard must block duplicate shareMCP calls");

  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.ok(elements.get("mcp-list").querySelector(".share-drawer"), "Escape must not dismiss share drawer while saving");

  shareDeferred.reject(new Error("conflict: already exists"));
  await flushMicrotasks();
  assert.equal(elements.get("mcp-list").querySelector(".share-drawer-actions").children[0].disabled, false, "share button must re-enable after conflict");

  // 2nd Escape now dismisses share drawer (not saving)
  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(elements.get("mcp-list").querySelector(".share-drawer"), null, "Escape dismisses share drawer when not saving");
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"), "stop bar stays open until next Escape");

  // 4. Stop guard & Escape blocked while stopping
  const stopConfirmBtn = elements.get("localhost-list").querySelector(".confirm-bar").querySelector(".mini-btn.is-danger");
  stopConfirmBtn.click();
  assert.equal(stopCalls, 1);
  const stoppingConfirmBtn = elements.get("localhost-list").querySelector(".confirm-bar").querySelector(".mini-btn.is-danger");
  assert.equal(stoppingConfirmBtn.disabled, true, "stop confirm button must be disabled while stopping");
  stoppingConfirmBtn.forceClick();
  assert.equal(stopCalls, 1, "in-flight guard must block duplicate stopServer calls");

  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"), "Escape must not dismiss stop bar while stopping");

  stopDeferred.reject(new Error("permission denied"));
  await flushMicrotasks();
  assert.equal(elements.get("localhost-list").querySelector(".confirm-bar"), null, "stop bar clears in finally after stop attempt");
  assert.equal(elements.get("localhost-list").querySelector(".mini-btn.is-danger.has-icon").disabled, false, "stop button re-enables in finally");

  // Re-open stop bar and dismiss via Escape
  elements.get("localhost-list").querySelector(".mini-btn.is-danger.has-icon").click();
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"));
  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(elements.get("localhost-list").querySelector(".confirm-bar"), null, "Escape dismisses idle stop confirmation bar");
});

test("ai-agents style.css defines disabled states for mini-btn and launcher-item without altering hairline borders", () => {
  const css = fs.readFileSync(path.join(BUILTIN_DIR, "ai-agents/ui/style.css"), "utf8");
  assert.match(css, /\.mini-btn:disabled\s*\{[^}]*opacity:\s*0\.45;[^}]*cursor:\s*default;/);
  assert.match(css, /\.launcher-item:disabled\s*\{[^}]*opacity:\s*0\.45;[^}]*cursor:\s*default;/);
});

function bootDevPackagesApp(bridge) {
  const root = path.join(BUILTIN_DIR, "dev-packages/ui");
  const i18nCode = fs.readFileSync(path.join(root, "i18n.js"), "utf8");
  const appCode = fs.readFileSync(path.join(root, "app.js"), "utf8");

  const ids = [
    "app",
    "search-input",
    "sort-btn",
    "sort-label",
    "save-list-btn",
    "copy-list-btn",
    "refresh-btn",
    "summary-strip",
    "manager-chips",
    "tidy-section",
    "tidy-chips",
    "tidy-action-bar",
    "cache-section",
    "cache-chips",
    "filter-status",
    "package-list",
    "package-list-status",
    "package-list-items",
    "toast",
    "toast-status-live",
    "toast-alert-live"
  ];

  const elements = new Map();
  const docListeners = new Map();
  const winListeners = new Map();
  const timers = new Map();
  let nextTimerId = 1;

  const bodyMock = createMockElement("body", "body");

  const documentMock = {
    readyState: "complete",
    body: bodyMock,
    activeElement: bodyMock,
    documentElement: { lang: "en", dataset: {} },
    getElementById(id) {
      return elements.get(id) || null;
    },
    createElement(tag) {
      return enhanceFocusElement(createMockElement(tag));
    },
    createElementNS(_ns, tag) {
      return enhanceFocusElement(createMockElement(tag));
    },
    createDocumentFragment() {
      return {
        __isFragment: true,
        children: [],
        appendChild(child) {
          this.children.push(child);
          return child;
        }
      };
    },
    querySelectorAll() {
      return [];
    },
    addEventListener(type, fn) {
      if (!docListeners.has(type)) docListeners.set(type, []);
      docListeners.get(type).push(fn);
    },
    dispatchEvent(ev) {
      const list = docListeners.get(ev.type) || [];
      for (const fn of list) {
        fn(ev);
      }
    }
  };

  function enhanceFocusElement(el) {
    el.focus = function () {
      if (!this.disabled && !this.hidden) {
        documentMock.activeElement = this;
      }
    };
    el.contains = function (target) {
      if (!target) return false;
      if (this === target) return true;
      for (const child of this.children || []) {
        if (child === target || (typeof child.contains === "function" && child.contains(target))) {
          return true;
        }
      }
      return false;
    };
    const origReplaceChildren = el.replaceChildren.bind(el);
    el.replaceChildren = function (...nodes) {
      if (documentMock.activeElement && this.contains(documentMock.activeElement)) {
        documentMock.activeElement = documentMock.body;
      }
      return origReplaceChildren(...nodes);
    };
    return el;
  }

  for (const id of ids) {
    const el = enhanceFocusElement(createMockElement("div", id));
    if (
      id === "tidy-section" ||
      id === "tidy-action-bar" ||
      id === "cache-section" ||
      id === "package-list-status" ||
      id === "package-list-items" ||
      id === "toast"
    ) {
      el.hidden = true;
    }
    elements.set(id, el);
  }

  const windowMock = {
    innerWidth: 320,
    gotoo: bridge,
    addEventListener(type, fn) {
      if (!winListeners.has(type)) winListeners.set(type, []);
      winListeners.get(type).push(fn);
    }
  };

  const context = vm.createContext({
    window: windowMock,
    globalThis: windowMock,
    document: documentMock,
    navigator: { language: "en" },
    setTimeout: (fn, delay) => {
      const id = nextTimerId++;
      timers.set(id, { fn, delay: Number(delay) || 0 });
      return id;
    },
    clearTimeout: (id) => {
      timers.delete(id);
    },
    Promise,
    Array,
    Object,
    String,
    Number,
    Boolean,
    Math,
    Date
  });

  vm.runInContext(i18nCode, context);
  vm.runInContext(appCode, context);

  return {
    elements,
    document: documentMock,
    window: windowMock,
    timers,
    runTimers() {
      const entries = Array.from(timers.entries());
      for (const [id, entry] of entries) {
        if (timers.has(id)) {
          timers.delete(id);
          entry.fn();
        }
      }
    }
  };
}

test("dev-packages index.html and style.css expose valid landmarks, headings, list container, and live regions", () => {
  const html = fs.readFileSync(path.join(BUILTIN_DIR, "dev-packages/ui/index.html"), "utf8");
  const css = fs.readFileSync(path.join(BUILTIN_DIR, "dev-packages/ui/style.css"), "utf8");

  assert.match(html, /<h1 class="sr-only" data-i18n="app\.title">Installed Packages<\/h1>/, "must include sr-only h1 title");
  assert.match(html, /<main id="package-list" class="package-list">/, "main landmark must not be overridden with role=list");
  assert.doesNotMatch(html, /<main[^>]*role="list"/, "main must not carry role=list");
  assert.match(html, /<div id="package-list-items" class="package-list-items" role="list"/, "must have dedicated role=list container inside main");
  assert.match(html, /<section id="tidy-section"[^>]*aria-labelledby="tidy-heading"/, "tidy section must reference heading");
  assert.match(html, /<h2 id="tidy-heading" class="section-heading"/, "tidy heading must be h2");
  assert.match(html, /<section id="cache-section"[^>]*aria-labelledby="cache-heading"/, "cache section must reference heading");
  assert.match(html, /<h2 id="cache-heading" class="section-heading"/, "cache heading must be h2");
  assert.match(html, /<div id="cache-chips" class="chip-row" role="group" aria-labelledby="cache-heading"/, "cache chips must have group role and aria-labelledby");
  assert.match(html, /<div id="manager-chips"[^>]*data-i18n-aria-label="manager\.ariaLabel"/, "manager chips must localize aria-label");
  assert.doesNotMatch(html, /id="summary-strip"[^>]*aria-live/, "summary-strip must not have aria-live");
  assert.match(html, /<div id="filter-status" class="sr-only" role="status" aria-live="polite"/, "must provide visually hidden filter-status live region");
  assert.match(html, /<div id="toast-status-live" class="sr-only" role="status" aria-live="polite"/, "must pre-mount status live region");
  assert.match(html, /<div id="toast-alert-live" class="sr-only" role="alert" aria-live="assertive"/, "must pre-mount alert live region");

  assert.match(css, /\.sr-only\s*\{/, "must define .sr-only utility");
  assert.match(css, /\.section-heading\s*\{[^}]*margin:\s*0;/, "must reset default h2 margin on .section-heading");
  assert.match(css, /\.toast-dismiss-btn:focus-visible/, "must style focus-visible outline on .toast-dismiss-btn");
  assert.match(css, /\.toast-dismiss-btn\s*\{[^}]*min-width:\s*var\(--gotoo-target-min,\s*24px\);[^}]*min-height:\s*var\(--gotoo-target-min,\s*24px\);/, "must enforce 24px minimum target on .toast-dismiss-btn");
});

test("dev-packages preserves chip focus, sets aria-pressed, separates list/status nodes, labels caches, and announces filter counts", async () => {
  const report = {
    scannedAt: "2027-01-01T00:00:00Z",
    totalPackageCount: 2,
    totalSizeBytes: 50_000_000,
    totalCacheBytes: 12_582_912,
    managers: [
      {
        id: "homebrew",
        displayName: "Homebrew",
        available: true,
        status: "ok",
        packageCount: 1,
        cacheSizeBytes: 12_582_912,
        cacheCleanupCommand: "brew cleanup"
      },
      {
        id: "npm",
        displayName: "npm",
        available: true,
        status: "ok",
        packageCount: 1,
        cacheSizeBytes: 0,
        cacheCleanupCommand: ""
      },
      {
        id: "cargo",
        displayName: "Cargo",
        available: true,
        status: "failed",
        errorMessage: "cargo not found",
        packageCount: 0,
        cacheSizeBytes: 0,
        cacheCleanupCommand: ""
      }
    ],
    packages: [
      {
        id: "homebrew:orphan-lib",
        name: "orphan-lib",
        version: "1.0.0",
        manager: "homebrew",
        managerDisplayName: "Homebrew",
        sizeBytes: 20_000_000,
        isOrphanDependency: true,
        duplicateGroupKey: null,
        isUnused: false,
        uninstallCommand: "brew uninstall orphan-lib"
      },
      {
        id: "npm:typescript",
        name: "typescript",
        version: "5.8.0",
        manager: "npm",
        managerDisplayName: "npm",
        sizeBytes: 30_000_000,
        isOrphanDependency: false,
        duplicateGroupKey: null,
        isUnused: false,
        uninstallCommand: "npm uninstall -g typescript"
      }
    ]
  };

  const { elements, document, timers, runTimers } = bootDevPackagesApp({
    locale: "en",
    packages: {
      inspect: async () => report
    }
  });
  await flushMicrotasks();

  // 1. List vs status separation: partial error banner goes in #package-list-status, only role=listitem cards in #package-list-items
  const statusEl = elements.get("package-list-status");
  const itemsEl = elements.get("package-list-items");
  assert.equal(statusEl.hidden, false, "partial failure banner should show in status container");
  assert.ok(statusEl.querySelector('[role="alert"]'), "status container must hold error banner");
  assert.equal(itemsEl.hidden, false, "items container should show matching packages");
  assert.equal(itemsEl.children.length, 2, "items container must contain only package cards");
  assert.ok(
    itemsEl.children.every((child) => child.getAttribute("role") === "listitem"),
    "every child inside role=list container must have role=listitem"
  );
  assert.equal(itemsEl.querySelector(".error-banner"), null, "error banner must not be inside role=list");
  assert.equal(itemsEl.querySelector(".state-box"), null, "state box must not be inside role=list");

  // 2. Manager chips expose data-manager-id + aria-pressed and preserve focus on click
  const managerChips = elements.get("manager-chips");
  const allBtn = managerChips.children[0];
  const brewBtn = managerChips.children[1];
  const npmBtn = managerChips.children[2];
  assert.equal(allBtn.getAttribute("data-manager-id"), "all");
  assert.equal(allBtn.getAttribute("aria-pressed"), "true");
  assert.equal(brewBtn.getAttribute("data-manager-id"), "homebrew");
  assert.equal(brewBtn.getAttribute("aria-pressed"), "false");

  brewBtn.focus();
  brewBtn.click();
  assert.equal(
    document.activeElement.getAttribute("data-manager-id"),
    "homebrew",
    "focus must be restored to rebuilt homebrew chip after click"
  );
  assert.equal(document.activeElement.getAttribute("aria-pressed"), "true");
  assert.equal(elements.get("filter-status").textContent, "1 matching package");

  // 3. Tidy chip focus preservation and fallback when #tidy-section hides after switching to manager with 0 tidy signals
  const tidyChips = elements.get("tidy-chips");
  const orphanBtn = tidyChips.children[0];
  orphanBtn.focus();
  orphanBtn.click();
  assert.equal(
    document.activeElement.getAttribute("data-tidy-filter"),
    "orphan",
    "focus must stay on tidy chip when toggled"
  );
  assert.equal(document.activeElement.getAttribute("aria-pressed"), "true");

  // Un-toggle orphan so selectedTidy is null, keep focus on tidy chip, then switch to npm (0 tidy signals -> #tidy-section hides)
  document.activeElement.click();
  assert.equal(document.activeElement.getAttribute("data-tidy-filter"), "orphan");
  assert.equal(document.activeElement.getAttribute("aria-pressed"), "false");
  // Simulate manager switch while focus is on the tidy chip (e.g., programmatic or keyboard refresh)
  const rebuiltNpmBtn = elements.get("manager-chips").children[2];
  rebuiltNpmBtn.click();
  assert.equal(elements.get("tidy-section").hidden, true, "tidy section should hide when npm has no tidy signals");
  assert.notEqual(document.activeElement, document.body, "focus must not drop to body when tidy section hides");
  assert.equal(
    document.activeElement.getAttribute("data-manager-id"),
    "npm",
    "focus must move to active manager chip when focused tidy chip disappears"
  );

  // 4. Cache chip aria-label starts with visible label and includes copy action
  const cacheBtn = elements.get("cache-chips").children[0];
  assert.ok(cacheBtn, "Homebrew cache chip should render");
  assert.ok(
    cacheBtn.getAttribute("aria-label").startsWith(cacheBtn.textContent),
    "cache chip aria-label must start with visible manager + size text"
  );
  assert.ok(
    cacheBtn.getAttribute("aria-label").includes("brew cleanup"),
    "cache chip aria-label must include cleanup command"
  );

  // 5. Debounced #search-input status announcement (250ms)
  const searchInput = elements.get("search-input");
  searchInput.value = "nonexistent-pkg";
  searchInput.dispatchEvent({ type: "input", target: searchInput });
  assert.equal(elements.get("package-list-items").hidden, true, "empty search hides role=list container");
  assert.ok(elements.get("package-list-status").querySelector(".state-box"), "empty state renders in status container");
  assert.equal(elements.get("filter-status").textContent, "1 matching package", "filter-status should wait for 250ms debounce");
  assert.ok(
    Array.from(timers.values()).some((t) => t.delay === 250),
    "search input should schedule 250ms debounce timer"
  );
  runTimers();
  assert.equal(elements.get("filter-status").textContent, "No matching packages");
});

test("dev-packages keeps interactive Brewfile Reveal toast persistent with Dismiss/Escape focus return, pauses non-interactive toasts, and routes status vs alert live regions", async () => {
  const copied = [];
  const { elements, document, timers, runTimers } = bootDevPackagesApp({
    locale: "en",
    packages: {
      inspect: async () => ({
        scannedAt: "2027-01-01T00:00:00Z",
        totalPackageCount: 1,
        totalSizeBytes: 1000,
        totalCacheBytes: 0,
        managers: [{ id: "homebrew", displayName: "Homebrew", available: true, status: "ok", packageCount: 1 }],
        packages: [
          {
            id: "homebrew:jq",
            name: "jq",
            version: "1.7",
            manager: "homebrew",
            managerDisplayName: "Homebrew",
            sizeBytes: 1000,
            uninstallCommand: "brew uninstall jq"
          }
        ]
      }),
      exportList: async () => ({ saved: true, fileName: "Brewfile", path: "/tmp/Brewfile" })
    },
    clipboard: {
      writeText: async (text) => {
        if (text === "fail") throw new Error("clipboard denied");
        copied.push(text);
      }
    }
  });
  await flushMicrotasks();

  // 1. Interactive Brewfile Reveal toast stays open (no auto-dismiss timer) and renders Dismiss button
  const saveBtn = elements.get("save-list-btn");
  saveBtn.focus();
  saveBtn.click();
  await flushMicrotasks();

  const toast = elements.get("toast");
  assert.equal(toast.hidden, false, "Brewfile save toast should be visible");
  assert.equal(timers.size, 0, "interactive Reveal toast must NOT schedule an auto-dismiss timer");
  assert.ok(toast.querySelector(".toast-reveal-btn"), "interactive toast must render Reveal button");
  const dismissBtn = toast.querySelector(".toast-dismiss-btn");
  assert.ok(dismissBtn, "interactive toast must render Dismiss button");
  assert.equal(elements.get("toast-status-live").textContent, "Saved Brewfile");
  assert.equal(elements.get("toast-alert-live").textContent, "");

  // Focusing Dismiss and clicking it hides toast and returns focus to #save-list-btn
  dismissBtn.focus();
  dismissBtn.click();
  assert.equal(toast.hidden, true, "Dismiss button must hide interactive toast");
  assert.equal(document.activeElement, saveBtn, "Dismissing focused toast must restore focus to #save-list-btn");

  // 2. Re-open interactive toast and dismiss via Escape while focused inside toast
  saveBtn.focus();
  saveBtn.click();
  await flushMicrotasks();
  assert.equal(toast.hidden, false);
  toast.querySelector(".toast-reveal-btn").focus();
  document.dispatchEvent({ type: "keydown", key: "Escape", preventDefault() {} });
  assert.equal(toast.hidden, true, "Escape must hide interactive toast");
  assert.equal(document.activeElement, saveBtn, "Escape dismissal while focused inside toast must restore focus to #save-list-btn");

  // 3. Non-interactive toast pauses on hover/focus and resumes on leave/blur
  const copyUninstallBtn = elements.get("package-list-items").querySelector(".row-action-btn");
  copyUninstallBtn.click();
  await flushMicrotasks();
  assert.equal(toast.hidden, false);
  assert.equal(timers.size, 1, "non-interactive toast should schedule 2600ms timer");
  assert.equal(Array.from(timers.values())[0].delay, 2600);

  toast.dispatchEvent({ type: "mouseenter" });
  assert.equal(timers.size, 0, "mouseenter must pause non-interactive toast timer");
  toast.dispatchEvent({ type: "mouseleave" });
  assert.equal(timers.size, 1, "mouseleave must resume non-interactive toast timer");

  toast.dispatchEvent({ type: "focusin" });
  assert.equal(timers.size, 0, "focusin must pause non-interactive toast timer");
  toast.dispatchEvent({ type: "focusout", relatedTarget: null });
  assert.equal(timers.size, 1, "focusout must resume non-interactive toast timer");

  runTimers();
  assert.equal(toast.hidden, true, "resumed timer must hide non-interactive toast");

  // 4. Error toast routes to #toast-alert-live instead of #toast-status-live
  const copyListBtn = elements.get("copy-list-btn");
  copyListBtn.click(); // exportList returns no content -> triggers copyFailedToast error
  await flushMicrotasks();
  assert.equal(toast.hidden, false);
  assert.ok(toast.classList.contains("is-error"));
  assert.equal(elements.get("toast-alert-live").textContent, "Failed to copy package list");
  assert.equal(elements.get("toast-status-live").textContent, "");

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
      agentsI18n.t("localhost.openBrowser"),
      agentsI18n.t("localhost.openBrowserTitle", { url: "http://localhost:3000" }),
      `ai-agents localhost openBrowser (${locale})`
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
    assertLabelInName(
      agentsI18n.t("configs.preview"),
      agentsI18n.t("configs.previewTitle", { path: "CLAUDE.md" }),
      `ai-agents configs preview (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("configs.edit"),
      agentsI18n.t("configs.editTitle", { path: "CLAUDE.md" }),
      `ai-agents configs edit (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("configs.revert"),
      agentsI18n.t("configs.revertTitle"),
      `ai-agents configs revert (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("configs.save"),
      agentsI18n.t("configs.saveTitle"),
      `ai-agents configs save (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("configs.close"),
      agentsI18n.t("configs.closeTitle"),
      `ai-agents configs close (${locale})`
    );
    assertLabelInName(
      agentsI18n.t("action.undo"),
      agentsI18n.t("configs.undoTitle"),
      `ai-agents configs undo (${locale})`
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

function createDeferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

async function flushMicrotasks(turns = 8) {
  for (let i = 0; i < turns; i += 1) {
    await Promise.resolve();
  }
}

function createMockElement(tagName, id = "") {
  const listeners = new Map();
  const attributes = new Map();
  const classes = new Set();

  const el = {
    tagName: String(tagName || "div").toUpperCase(),
    id,
    children: [],
    dataset: {},
    style: {},
    textContent: "",
    title: "",
    type: "",
    value: "",
    selected: false,
    disabled: false,
    hidden: false,
    clientWidth: 320,
    get className() {
      return Array.from(classes).join(" ");
    },
    set className(val) {
      classes.clear();
      String(val || "")
        .split(/\s+/)
        .filter(Boolean)
        .forEach((c) => classes.add(c));
    },
    classList: {
      add(...names) {
        names.forEach((n) => classes.add(n));
      },
      remove(...names) {
        names.forEach((n) => classes.delete(n));
      },
      toggle(name, force) {
        if (force === undefined) {
          if (classes.has(name)) {
            classes.delete(name);
            return false;
          }
          classes.add(name);
          return true;
        }
        if (force) {
          classes.add(name);
          return true;
        }
        classes.delete(name);
        return false;
      },
      contains(name) {
        return classes.has(name);
      }
    },
    setAttribute(name, value) {
      attributes.set(name, String(value));
    },
    getAttribute(name) {
      return attributes.has(name) ? attributes.get(name) : null;
    },
    removeAttribute(name) {
      attributes.delete(name);
    },
    appendChild(child) {
      if (child && child.__isFragment) {
        for (const item of child.children) {
          this.children.push(item);
        }
        child.children.length = 0;
        return child;
      }
      this.children.push(child);
      return child;
    },
    replaceChildren(...nodes) {
      this.children.length = 0;
      for (const node of nodes) {
        this.appendChild(node);
      }
    },
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(fn);
    },
    dispatchEvent(ev) {
      const list = listeners.get(ev.type) || [];
      for (const fn of list) {
        fn(ev);
      }
    },
    click() {
      if (this.disabled) return;
      this.dispatchEvent({ type: "click", target: this });
    },
    forceClick() {
      this.dispatchEvent({ type: "click", target: this });
    },
    querySelectorAll(selector) {
      const matches = [];
      const visit = (node) => {
        for (const child of node.children || []) {
          if (matchesSelector(child, selector)) {
            matches.push(child);
          }
          visit(child);
        }
      };
      visit(this);
      return matches;
    },
    querySelector(selector) {
      return this.querySelectorAll(selector)[0] || null;
    }
  };
  return el;
}

function matchesSelector(node, selector) {
  if (!node || !selector) return false;
  if (selector.startsWith(".")) {
    const classNames = selector.slice(1).split(".");
    return classNames.every((cls) => node.classList && node.classList.contains(cls));
  }
  const attrMatch = /^\[([a-zA-Z0-9_-]+)="([^"]+)"\]$/.exec(selector);
  if (attrMatch) {
    return node.getAttribute && node.getAttribute(attrMatch[1]) === attrMatch[2];
  }
  return node.tagName === selector.toUpperCase();
}

function collectText(node) {
  if (!node) return "";
  let out = node.textContent || "";
  for (const child of node.children || []) {
    out += " " + collectText(child);
  }
  return out.trim();
}

function bootAIAgentsApp(bridge) {
  const root = path.join(BUILTIN_DIR, "ai-agents/ui");
  const i18nCode = fs.readFileSync(path.join(root, "i18n.js"), "utf8");
  const appCode = fs.readFileSync(path.join(root, "app.js"), "utf8");

  const ids = [
    "app",
    "workspace-pill",
    "workspace-name",
    "launch-agent-btn",
    "copy-setup-btn",
    "refresh-btn",
    "launcher-popover",
    "launcher-close-btn",
    "launcher-list",
    "launcher-install-box",
    "usage-range-bar",
    "usage-body",
    "localhost-count",
    "localhost-list",
    "mcp-count",
    "mcp-list",
    "configs-count",
    "configs-list",
    "toast",
    "toast-message",
    "toast-action-btn"
  ];
  const elements = new Map();
  for (const id of ids) {
    const el = createMockElement("div", id);
    if (id === "launcher-popover" || id === "launcher-install-box" || id === "toast" || id === "toast-action-btn") {
      el.hidden = true;
    }
    elements.set(id, el);
  }

  const docListeners = new Map();
  const winListeners = new Map();

  const documentMock = {
    readyState: "complete",
    documentElement: { lang: "en", dataset: {} },
    getElementById(id) {
      return elements.get(id) || null;
    },
    createElement(tag) {
      return createMockElement(tag);
    },
    createElementNS(_ns, tag) {
      return createMockElement(tag);
    },
    createDocumentFragment() {
      return {
        __isFragment: true,
        children: [],
        appendChild(child) {
          this.children.push(child);
          return child;
        }
      };
    },
    querySelectorAll() {
      return [];
    },
    addEventListener(type, fn) {
      if (!docListeners.has(type)) docListeners.set(type, []);
      docListeners.get(type).push(fn);
    },
    dispatchEvent(ev) {
      const list = docListeners.get(ev.type) || [];
      for (const fn of list) {
        fn(ev);
      }
    }
  };

  const windowMock = {
    innerWidth: 320,
    gotoo: bridge,
    addEventListener(type, fn) {
      if (!winListeners.has(type)) winListeners.set(type, []);
      winListeners.get(type).push(fn);
    }
  };

  const context = vm.createContext({
    window: windowMock,
    globalThis: windowMock,
    document: documentMock,
    navigator: { language: "en" },
    setTimeout: (fn) => {
      void fn;
      return 1;
    },
    clearTimeout: () => {},
    Promise,
    Array,
    Object,
    String,
    Number,
    Boolean,
    Math
  });

  vm.runInContext(i18nCode, context);
  vm.runInContext(appCode, context);

  return { elements, document: documentMock, window: windowMock };
}

test("ai-agents surfaces usageError as role=alert with retry and isolates partial inspect failures", async () => {
  let usageShouldFail = true;
  let inspectShouldFail = false;
  let usageCalls = 0;

  const bridge = {
    locale: "en",
    localhost: {
      list: async () => ({ servers: [] })
    },
    agents: {
      inspect: async () => {
        if (inspectShouldFail) {
          throw new Error("inspect unavailable");
        }
        return {
          workspacePath: "/tmp/demo",
          workspaceName: "demo",
          configs: [],
          mcpServers: [],
          launchableAgents: [],
          shareTargets: []
        };
      },
      usage: async () => {
        usageCalls += 1;
        if (usageShouldFail) {
          throw new Error("usage log parse failed");
        }
        return {
          today: {
            totals: {
              inputTokens: 1000,
              outputTokens: 500,
              cacheReadTokens: 0,
              cacheWriteTokens: 0,
              totalTokens: 1500,
              estimatedCostUSD: 1.25,
              entryCount: 3
            },
            byAgent: [{ key: "claude", label: "Claude Code", totalTokens: 1500, estimatedCostUSD: 1.25 }]
          }
        };
      }
    }
  };

  const { elements } = bootAIAgentsApp(bridge);
  await flushMicrotasks();

  const usageBody = elements.get("usage-body");
  const alertEl = usageBody.querySelector('[role="alert"]');
  assert.ok(alertEl, "usage failure must render a role=alert error note");
  const alertText = collectText(alertEl);
  assert.ok(alertText.includes("usage log parse failed"), "alert must include usageError detail");
  assert.ok(!collectText(usageBody).includes("$0.00"), "usage failure must not render $0.00");

  const retryBtn = alertEl.querySelector(".mini-btn.is-danger.has-icon");
  assert.ok(retryBtn, "usage error note must include .mini-btn.is-danger.has-icon retry button");

  // Retry succeeds for usage while inspect fails: usage data should still render and MCP/Configs show errors
  usageShouldFail = false;
  inspectShouldFail = true;
  retryBtn.click();
  await flushMicrotasks();

  assert.equal(usageCalls, 2);
  assert.equal(usageBody.querySelector('[role="alert"]'), null, "successful usage load must clear usageError alert");
  const renderedUsage = collectText(usageBody);
  assert.ok(renderedUsage.includes("$1.25"), "usage data must render even when agents.inspect fails");
  assert.ok(renderedUsage.includes("1.5K"), "token total must render when usage succeeds");
  assert.ok(elements.get("mcp-list").querySelector('[role="alert"]'), "MCP section must still show agentsError");
  assert.ok(elements.get("configs-list").querySelector('[role="alert"]'), "Configs section must still show agentsError");
});

test("ai-agents ignores out-of-order refresh responses and clears open drawers on folder switch", async () => {
  const inspectQueue = [createDeferred(), createDeferred()];
  const localhostQueue = [createDeferred(), createDeferred()];
  const usageQueue = [createDeferred(), createDeferred()];
  let callIndex = 0;
  let selectionHandler = null;

  const bridge = {
    locale: "en",
    workspace: {
      onSelectionChange: (fn) => {
        selectionHandler = fn;
      }
    },
    localhost: {
      list: () => localhostQueue[callIndex] ? localhostQueue[callIndex].promise : Promise.resolve({ servers: [] })
    },
    agents: {
      inspect: () => {
        const idx = callIndex;
        callIndex += 1;
        return inspectQueue[idx] ? inspectQueue[idx].promise : Promise.resolve(null);
      },
      usage: () => {
        const idx = callIndex - 1;
        return usageQueue[idx] ? usageQueue[idx].promise : Promise.resolve(null);
      }
    }
  };

  const { elements } = bootAIAgentsApp(bridge);
  assert.equal(callIndex, 1, "initial refresh should start");

  // Trigger rapid folder switch before first refresh settles
  selectionHandler({ activeDirectory: { path: "/tmp/project-b" } });
  assert.equal(callIndex, 2, "folder switch should start second refresh");

  // Resolve second (newer) refresh first
  localhostQueue[1].resolve({
    servers: [{ pid: 202, port: 4000, processName: "vite", url: "http://localhost:4000", canStop: true }]
  });
  inspectQueue[1].resolve({
    workspacePath: "/tmp/project-b",
    workspaceName: "project-b",
    configs: [{ relativePath: "CLAUDE.md", absolutePath: "/tmp/project-b/CLAUDE.md", agent: "claudeCode", kind: "instructions" }],
    mcpServers: [
      {
        id: "mcp-b",
        name: "github",
        transport: "stdio",
        configPath: "/tmp/project-b/.mcp.json",
        clientId: "claudeCode",
        clientDisplayName: "Claude Code",
        scope: "workspace"
      }
    ],
    launchableAgents: [],
    shareTargets: [{ clientId: "codex", displayName: "Codex", configPath: "/tmp/.codex/config.toml", configFormat: "toml" }]
  });
  usageQueue[1].resolve(null);
  await flushMicrotasks();

  assert.equal(elements.get("workspace-name").textContent, "project-b");
  assert.ok(collectText(elements.get("localhost-list")).includes("vite"));

  // Now resolve first (stale) refresh — must NOT overwrite project-b
  localhostQueue[0].resolve({
    servers: [{ pid: 101, port: 3000, processName: "old-server", url: "http://localhost:3000", canStop: true }]
  });
  inspectQueue[0].resolve({
    workspacePath: "/tmp/project-a",
    workspaceName: "project-a",
    configs: [],
    mcpServers: [],
    launchableAgents: [],
    shareTargets: []
  });
  usageQueue[0].resolve(null);
  await flushMicrotasks();

  assert.equal(elements.get("workspace-name").textContent, "project-b", "stale refresh must not overwrite newer workspace");
  assert.ok(collectText(elements.get("localhost-list")).includes("vite"), "stale refresh must not overwrite newer servers");
  assert.ok(!collectText(elements.get("localhost-list")).includes("old-server"));

  // Open both MCP share drawer and localhost stop bar, then switch folder
  const shareBtn = elements.get("mcp-list").querySelector(".mini-btn.has-icon");
  const stopBtn = elements.get("localhost-list").querySelector(".mini-btn.is-danger.has-icon");
  shareBtn.click();
  stopBtn.click();
  assert.ok(elements.get("mcp-list").querySelector(".share-drawer"), "share drawer should open");
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"), "stop confirm bar should open");

  selectionHandler({ activeDirectory: { path: "/tmp/project-c" } });
  assert.equal(elements.get("mcp-list").querySelector(".share-drawer"), null, "folder switch must clear open share drawer");
  assert.equal(elements.get("localhost-list").querySelector(".confirm-bar"), null, "folder switch must clear open stop bar");
});

test("ai-agents guards in-flight launch, MCP share, and server stop actions and handles Escape dismissal", async () => {
  const launchDeferred = createDeferred();
  const shareDeferred = createDeferred();
  const stopDeferred = createDeferred();
  let launchCalls = 0;
  let shareCalls = 0;
  let stopCalls = 0;

  const bridge = {
    locale: "en",
    localhost: {
      list: async () => ({
        servers: [{ pid: 505, port: 5173, processName: "dev", url: "http://localhost:5173", canStop: true }]
      }),
      stop: () => {
        stopCalls += 1;
        return stopDeferred.promise;
      }
    },
    agents: {
      inspect: async () => ({
        workspacePath: "/tmp/app",
        workspaceName: "app",
        configs: [],
        mcpServers: [
          {
            id: "mcp-1",
            name: "filesystem",
            transport: "stdio",
            configPath: "/tmp/app/.mcp.json",
            clientId: "claudeCode",
            clientDisplayName: "Claude Code",
            scope: "workspace"
          }
        ],
        launchableAgents: [
          { agent: "claudeCode", displayName: "Claude Code", binaryName: "claude", installed: true, installCommand: "" }
        ],
        shareTargets: [
          { clientId: "codex", displayName: "Codex", configPath: "/tmp/.codex/config.toml", configFormat: "toml" }
        ]
      }),
      usage: async () => null,
      launch: () => {
        launchCalls += 1;
        return launchDeferred.promise;
      },
      shareMCP: () => {
        shareCalls += 1;
        return shareDeferred.promise;
      }
    }
  };

  const { elements, document } = bootAIAgentsApp(bridge);
  await flushMicrotasks();

  // 1. Launch guard
  elements.get("launch-agent-btn").click();
  assert.equal(elements.get("launcher-popover").hidden, false);
  const launcherBtn = elements.get("launcher-list").querySelector(".launcher-item");
  launcherBtn.click();
  assert.equal(launchCalls, 1);
  const disabledLauncherBtn = elements.get("launcher-list").querySelector(".launcher-item");
  assert.equal(disabledLauncherBtn.disabled, true, "launcher item must be disabled while launching");
  disabledLauncherBtn.forceClick();
  assert.equal(launchCalls, 1, "in-flight guard must block duplicate launch calls");

  launchDeferred.reject(new Error("spawn failed"));
  await flushMicrotasks();
  assert.equal(elements.get("launcher-list").querySelector(".launcher-item").disabled, false, "launcher item must re-enable in finally");

  // 2. Open share drawer and stop bar alongside launcher, verify Escape priority order
  elements.get("mcp-list").querySelector(".mini-btn.has-icon").click();
  elements.get("localhost-list").querySelector(".mini-btn.is-danger.has-icon").click();
  assert.equal(elements.get("launcher-popover").hidden, false);
  assert.ok(elements.get("mcp-list").querySelector(".share-drawer"));
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"));

  // 1st Escape closes launcher popover only
  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(elements.get("launcher-popover").hidden, true, "1st Escape closes launcher popover");
  assert.ok(elements.get("mcp-list").querySelector(".share-drawer"), "share drawer stays open on 1st Escape");
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"), "stop bar stays open on 1st Escape");

  // 3. Share guard & Escape blocked while saving
  const shareConfirmBtn = elements.get("mcp-list").querySelector(".share-drawer-actions").children[0];
  shareConfirmBtn.click();
  assert.equal(shareCalls, 1);
  const savingConfirmBtn = elements.get("mcp-list").querySelector(".share-drawer-actions").children[0];
  assert.equal(savingConfirmBtn.disabled, true, "share confirm button must be disabled while saving");
  savingConfirmBtn.forceClick();
  assert.equal(shareCalls, 1, "in-flight guard must block duplicate shareMCP calls");

  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.ok(elements.get("mcp-list").querySelector(".share-drawer"), "Escape must not dismiss share drawer while saving");

  shareDeferred.reject(new Error("conflict: already exists"));
  await flushMicrotasks();
  assert.equal(elements.get("mcp-list").querySelector(".share-drawer-actions").children[0].disabled, false, "share button must re-enable after conflict");

  // 2nd Escape now dismisses share drawer (not saving)
  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(elements.get("mcp-list").querySelector(".share-drawer"), null, "Escape dismisses share drawer when not saving");
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"), "stop bar stays open until next Escape");

  // 4. Stop guard & Escape blocked while stopping
  const stopConfirmBtn = elements.get("localhost-list").querySelector(".confirm-bar").querySelector(".mini-btn.is-danger");
  stopConfirmBtn.click();
  assert.equal(stopCalls, 1);
  const stoppingConfirmBtn = elements.get("localhost-list").querySelector(".confirm-bar").querySelector(".mini-btn.is-danger");
  assert.equal(stoppingConfirmBtn.disabled, true, "stop confirm button must be disabled while stopping");
  stoppingConfirmBtn.forceClick();
  assert.equal(stopCalls, 1, "in-flight guard must block duplicate stopServer calls");

  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"), "Escape must not dismiss stop bar while stopping");

  stopDeferred.reject(new Error("permission denied"));
  await flushMicrotasks();
  assert.equal(elements.get("localhost-list").querySelector(".confirm-bar"), null, "stop bar clears in finally after stop attempt");
  assert.equal(elements.get("localhost-list").querySelector(".mini-btn.is-danger.has-icon").disabled, false, "stop button re-enables in finally");

  // Re-open stop bar and dismiss via Escape
  elements.get("localhost-list").querySelector(".mini-btn.is-danger.has-icon").click();
  assert.ok(elements.get("localhost-list").querySelector(".confirm-bar"));
  document.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(elements.get("localhost-list").querySelector(".confirm-bar"), null, "Escape dismisses idle stop confirmation bar");
});

test("ai-agents style.css defines disabled states for mini-btn and launcher-item without altering hairline borders", () => {
  const css = fs.readFileSync(path.join(BUILTIN_DIR, "ai-agents/ui/style.css"), "utf8");
  assert.match(css, /\.mini-btn:disabled\s*\{[^}]*opacity:\s*0\.45;[^}]*cursor:\s*default;/);
  assert.match(css, /\.launcher-item:disabled\s*\{[^}]*opacity:\s*0\.45;[^}]*cursor:\s*default;/);
});

test("ai-agents inline config drawer supports Preview/Edit, Revert, Cmd-S Save, Undo toast, and omits drawer on directory configs", async () => {
  let fileContent = "# Claude Rules\nOriginal line\n";
  const savedHistory = [];
  const bridge = {
    locale: "en",
    localhost: { list: async () => ({ servers: [] }) },
    agents: {
      inspect: async () => ({
        workspacePath: "/tmp/demo",
        workspaceName: "demo",
        configs: [
          {
            id: "claudeCode:CLAUDE.md",
            agent: "claudeCode",
            agentDisplayName: "Claude Code",
            kind: "instructions",
            relativePath: "CLAUDE.md",
            absolutePath: "/tmp/demo/CLAUDE.md",
            isDirectory: false
          },
          {
            id: "claudeCode:.claude/commands",
            agent: "claudeCode",
            agentDisplayName: "Claude Code",
            kind: "commands",
            relativePath: ".claude/commands",
            absolutePath: "/tmp/demo/.claude/commands",
            isDirectory: true
          }
        ],
        mcpServers: [],
        launchableAgents: [],
        shareTargets: []
      }),
      usage: async () => null,
      readConfig: async ({ relativePath }) => ({
        relativePath,
        absolutePath: "/tmp/demo/" + relativePath,
        content: fileContent,
        sizeBytes: fileContent.length
      }),
      writeConfig: async ({ relativePath, content }) => {
        const previous = fileContent;
        fileContent = content;
        const writeId = "write-" + (savedHistory.length + 1);
        savedHistory.push({ writeId, relativePath, previous });
        return { writeId, relativePath, absolutePath: "/tmp/demo/" + relativePath, sizeBytes: content.length, canUndo: true };
      },
      undoConfigWrite: async ({ writeId }) => {
        const entry = savedHistory.find((s) => s.writeId === writeId);
        fileContent = entry.previous;
        return {
          undone: true,
          writeId,
          relativePath: entry.relativePath,
          absolutePath: "/tmp/demo/" + entry.relativePath,
          content: fileContent,
          sizeBytes: fileContent.length
        };
      }
    }
  };

  const { elements } = bootAIAgentsApp(bridge);
  await flushMicrotasks();

  const cards = elements.get("configs-list").querySelectorAll(".item-card");
  assert.equal(cards.length, 2);
  // Directory card must not render Preview or Edit buttons
  const dirCard = cards[1];
  assert.equal(
    dirCard.querySelectorAll("button").filter((b) => b.dataset.action === "preview-config" || b.dataset.action === "edit-config").length,
    0,
    "directory config card must not show inline Preview/Edit buttons"
  );

  // Open Preview on CLAUDE.md
  const fileCard = cards[0];
  const previewBtn = fileCard.querySelectorAll("button").find((b) => b.dataset.action === "preview-config");
  assert.ok(previewBtn, "non-directory config card must have Preview button");
  previewBtn.click();
  await flushMicrotasks();

  const previewPre = elements.get("configs-list").querySelector(".config-preview");
  assert.ok(previewPre, "Preview mode must render .config-preview");
  assert.equal(previewPre.textContent, "# Claude Rules\nOriginal line\n");

  // Switch to Edit mode
  const editBtn = elements.get("configs-list").querySelectorAll("button").find((b) => b.dataset.action === "edit-config");
  editBtn.click();
  await flushMicrotasks();

  const editor = elements.get("configs-list").querySelector(".config-editor");
  assert.ok(editor, "Edit mode must render .config-editor textarea");
  const dirtyBadge = elements.get("configs-list").querySelector(".config-dirty-indicator");
  assert.equal(dirtyBadge.hidden, true, "dirty indicator starts hidden");

  // Edit content -> dirty indicator appears, Revert restores original
  editor.value = "# Claude Rules\nUnsaved edit\n";
  editor.dispatchEvent({ type: "input", target: editor });
  assert.equal(dirtyBadge.hidden, false, "dirty indicator must appear after edit");

  const revertBtn = elements.get("configs-list").querySelectorAll("button").find((b) => b.dataset.action === "revert-config");
  assert.equal(revertBtn.disabled, false);
  revertBtn.click();
  await flushMicrotasks();
  assert.equal(elements.get("configs-list").querySelector(".config-editor").value, "# Claude Rules\nOriginal line\n");

  // Edit again and save via Cmd-S
  const editor2 = elements.get("configs-list").querySelector(".config-editor");
  editor2.value = "# Claude Rules\nSaved via Cmd-S\n";
  editor2.dispatchEvent({ type: "input", target: editor2 });
  let prevented = false;
  editor2.dispatchEvent({
    type: "keydown",
    key: "s",
    metaKey: true,
    preventDefault: () => {
      prevented = true;
    }
  });
  await flushMicrotasks();

  assert.equal(prevented, true, "Cmd-S must call preventDefault");
  assert.equal(fileContent, "# Claude Rules\nSaved via Cmd-S\n");
  assert.equal(elements.get("toast").hidden, false, "save must show toast");
  assert.equal(elements.get("toast-action-btn").hidden, false, "save toast must offer Undo button");

  // Click Undo on toast -> restores previous bytes and updates open editor
  elements.get("toast-action-btn").click();
  await flushMicrotasks();
  assert.equal(fileContent, "# Claude Rules\nOriginal line\n");
  assert.equal(elements.get("configs-list").querySelector(".config-editor").value, "# Claude Rules\nOriginal line\n");
});

test("ai-agents renders localhost project/uptime/commandSummary with Open in Browser and flags missing stdio MCP binaries", async () => {
  const openedUrls = [];
  const bridge = {
    locale: "en",
    localhost: {
      list: async () => ({
        servers: [
          {
            pid: 1234,
            processName: "node",
            port: 3000,
            host: "127.0.0.1",
            url: "http://localhost:3000",
            canStop: true,
            workingDirectory: "/tmp/my-web-app",
            projectName: "my-web-app",
            commandSummary: "node vite --port 3000",
            uptimeSeconds: 3720
          }
        ]
      }),
      openBrowser: async ({ url }) => {
        openedUrls.push(url);
        return { opened: true, url };
      }
    },
    agents: {
      inspect: async () => ({
        workspacePath: "/tmp/my-web-app",
        workspaceName: "my-web-app",
        configs: [],
        mcpServers: [
          {
            id: "workspace:claudeCode:broken",
            name: "broken-mcp",
            clientId: "claudeCode",
            clientDisplayName: "Claude Code",
            scope: "workspace",
            transport: "stdio",
            command: "missing-binary-cmd",
            args: ["--serve"],
            configPath: "/tmp/my-web-app/.mcp.json",
            envKeys: [],
            executableStatus: "missing",
            resolvedExecutablePath: null
          },
          {
            id: "workspace:claudeCode:healthy",
            name: "healthy-mcp",
            clientId: "claudeCode",
            clientDisplayName: "Claude Code",
            scope: "workspace",
            transport: "stdio",
            command: "node",
            args: ["server.js"],
            configPath: "/tmp/my-web-app/.mcp.json",
            envKeys: [],
            executableStatus: "ok",
            resolvedExecutablePath: "/opt/homebrew/bin/node"
          },
          {
            id: "workspace:claudeCode:remote",
            name: "remote-http",
            clientId: "claudeCode",
            clientDisplayName: "Claude Code",
            scope: "workspace",
            transport: "http",
            url: "https://mcp.example.com",
            configPath: "/tmp/my-web-app/.mcp.json",
            envKeys: [],
            executableStatus: "unverified",
            resolvedExecutablePath: null
          }
        ],
        launchableAgents: [],
        shareTargets: []
      }),
      usage: async () => null
    }
  };

  const { elements } = bootAIAgentsApp(bridge);
  await flushMicrotasks();

  // Localhost card assertions
  const localhostList = elements.get("localhost-list");
  const localhostText = collectText(localhostList);
  assert.ok(localhostText.includes("my-web-app"), "must display projectName");
  assert.ok(localhostText.includes("1h 2m"), "must display formatted uptime");
  assert.ok(localhostText.includes("node vite --port 3000"), "must display commandSummary");

  const openBtn = localhostList.querySelectorAll("button").find((b) => b.dataset.action === "open-browser");
  assert.ok(openBtn, "must render Open in Browser button");
  openBtn.click();
  await flushMicrotasks();
  assert.deepEqual(openedUrls, ["http://localhost:3000"]);

  // MCP warning assertions
  const mcpCards = elements.get("mcp-list").querySelectorAll(".item-card");
  assert.equal(mcpCards.length, 3);

  const brokenCard = mcpCards[0];
  assert.ok(brokenCard.classList.contains("is-warning"), "missing-executable MCP card must have .is-warning");
  const warnBadge = brokenCard.querySelector(".meta-badge.is-warning");
  assert.ok(warnBadge, "missing-executable MCP card must render warning badge");
  assert.ok(warnBadge.title.includes("missing-binary-cmd"), "warning tooltip must mention missing command");

  assert.equal(mcpCards[1].querySelector(".meta-badge.is-warning"), null, "healthy stdio MCP card must not show warning");
  assert.equal(mcpCards[2].querySelector(".meta-badge.is-warning"), null, "HTTP MCP card must not show false warning");
});
