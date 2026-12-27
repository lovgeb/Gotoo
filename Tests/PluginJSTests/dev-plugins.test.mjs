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
      "agents.config.read"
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
