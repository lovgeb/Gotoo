#!/usr/bin/env python3
"""CI guardrail for Gotoo String Catalog localization, legacy baselines, and built-in plugins.

Checks:
1. No String-backed Codable / LegacyRawValueDecodable enum declares Chinese raw values.
2. No unlocalized Chinese string literals (single-line or multiline) appear in files
   listed in scripts/localization-migrated-files.txt.
3. Per-file baseline ceiling (scripts/localization-baseline.json) for legacy unmigrated
   Swift files under Sources/, and a zero-literal ban for any newly added Swift file not
   present in the baseline.
4. Localizable.xcstrings catalogs in GotooAI and GotooCore are valid JSON, have
   non-empty 'en' and 'zh-Hans' translations for every key, and maintain matching
   String(format:) placeholder specifiers between 'en' and 'zh-Hans'.
5. Every GotooAIL10n.text/format("key", ...) and GotooL10n.text/format("key", ...) key used in
   Sources/ exists in its corresponding Localizable.xcstrings catalog.
6. Every built-in plugin under Sources/GotooCore/BuiltInPlugins/ provides 'en' and
   'zh-Hans' entries in manifest.json and its bundled ui/i18n.js dictionary with
   matching keys, placeholders, and HTML/JS key references.
7. Zero-baseline enforcement for Sources/GotooCore/Views/: no view file may appear in
   scripts/localization-baseline.json or contain unlocalized Chinese string literals.
8. Partial-migration seam gate: no Swift file under Sources/GotooCore/Views/ or outside
   scripts/localization-baseline.json may mix GotooL10n/GotooAIL10n calls with unlocalized
   Chinese string literals.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"
MANIFEST = ROOT / "scripts" / "localization-migrated-files.txt"
BASELINE = ROOT / "scripts" / "localization-baseline.json"
VIEWS_PREFIX = "Sources/GotooCore/Views/"
VIEWS_DIR = SOURCES / "GotooCore" / "Views"
BUILTIN_PLUGINS_DIR = SOURCES / "GotooCore" / "BuiltInPlugins"
REQUIRED_LOCALES = ("en", "zh-Hans")

CJK_RE = re.compile(r"[\u4e00-\u9fff]")
ENUM_HEADER_RE = re.compile(r"^\s*(?:public|internal|private|fileprivate)?\s*enum\s+(\w+)\s*:\s*([^{]+)\{")
CASE_RAW_RE = re.compile(r'^\s*case\s+\w+\s*=\s*"([^"]*)"')
L10N_CALL_RE = re.compile(
    r'(GotooAIL10n|GotooL10n)\.(text|format)\(\s*"([^"]+)"\s*,\s*defaultValue:\s*(?:"""(?:[\s\S]*?)"""|"(?:[^"\\]|\\.)*")',
    re.S,
)
L10N_ANY_USAGE_RE = re.compile(r"\b(?:GotooAIL10n|GotooL10n)\.(?:text|format)\(")
FORMAT_SPEC_RE = re.compile(
    r"%(?:%|(?:(\d+)\$)?[-+#0 ]*(?:\*|\d+)?(?:\.(?:\*|\d+))?(hh|h|ll|l|q|L|z|t|j)?([@dDuUxXoOfeEgGcCsSpFaA]))"
)
JS_PLACEHOLDER_RE = re.compile(r"\{([A-Za-z0-9_]+)\}")
HTML_I18N_ATTR_RE = re.compile(r'data-i18n(?:-(?:title|aria-label))?="([^"]+)"')
JS_TR_CALL_RE = re.compile(r'(?<![A-Za-z0-9_.])(?:t|tr)\(\s*"([^"]+)"')


def strip_line_comment(line: str) -> str:
    in_string = False
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if ch == "\\" and in_string:
            escaped = True
            continue
        if ch == '"':
            in_string = not in_string
            continue
        if not in_string and ch == "/" and idx + 1 < len(line) and line[idx + 1] == "/":
            return line[:idx]
    return line


def iter_swift_string_literals(text: str) -> list[tuple[int, str]]:
    """Extract all single-line and multiline Swift string literals with 1-based line numbers.

    Skips // line comments and nested /* ... */ block comments, and handles raw
    strings (#"..."#, #\"\"\"...\"\"\"#), escape sequences, and string interpolations.
    """
    literals: list[tuple[int, str]] = []
    n = len(text)
    i = 0
    line = 1
    block_comment_depth = 0

    while i < n:
        ch = text[i]

        if block_comment_depth > 0:
            if ch == "\n":
                line += 1
                i += 1
            elif ch == "/" and i + 1 < n and text[i + 1] == "*":
                block_comment_depth += 1
                i += 2
            elif ch == "*" and i + 1 < n and text[i + 1] == "/":
                block_comment_depth -= 1
                i += 2
            else:
                i += 1
            continue

        if ch == "\n":
            line += 1
            i += 1
            continue

        # Line comment
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            nl = text.find("\n", i + 2)
            if nl == -1:
                break
            line += 1
            i = nl + 1
            continue

        # Block comment
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            block_comment_depth = 1
            i += 2
            continue

        # Potential raw string prefix (#+"..."#+) or standard string ("..." / """...""")
        if ch == "#" or ch == '"':
            hash_count = 0
            j = i
            while j < n and text[j] == "#":
                hash_count += 1
                j += 1
            if j < n and text[j] == '"':
                start_line = line
                is_multiline = text[j : j + 3] == '"""'
                if is_multiline:
                    j += 3
                else:
                    j += 1
                buf: list[str] = []
                close_delim = ('"""' if is_multiline else '"') + ("#" * hash_count)
                escape_prefix = "\\" + ("#" * hash_count)

                while j < n:
                    if text.startswith(close_delim, j):
                        j += len(close_delim)
                        break
                    c = text[j]
                    if c == "\n":
                        line += 1
                        buf.append(c)
                        j += 1
                        continue
                    if text.startswith(escape_prefix, j) and j + len(escape_prefix) < n:
                        next_c = text[j + len(escape_prefix)]
                        if next_c == "(":
                            interp_start = j + len(escape_prefix) + 1
                            depth = 1
                            k = interp_start
                            interp_line = line
                            while k < n and depth > 0:
                                ic = text[k]
                                if ic == "\n":
                                    line += 1
                                elif ic == "(":
                                    depth += 1
                                elif ic == ")":
                                    depth -= 1
                                    if depth == 0:
                                        break
                                elif ic == '"':
                                    k += 1
                                    while k < n and text[k] != '"':
                                        if text[k] == "\\" and k + 1 < n:
                                            k += 2
                                        else:
                                            if text[k] == "\n":
                                                line += 1
                                            k += 1
                                k += 1
                            interp_expr = text[interp_start:k]
                            for sub_line, sub_lit in iter_swift_string_literals(interp_expr):
                                literals.append((interp_line + sub_line - 1, sub_lit))
                            j = k + 1
                            continue
                        buf.append(text[j : j + len(escape_prefix) + 1])
                        if next_c == "\n":
                            line += 1
                        j += len(escape_prefix) + 1
                        continue
                    buf.append(c)
                    j += 1

                literals.append((start_line, "".join(buf)))
                i = j
                continue

        i += 1

    return literals


def find_unlocalized_chinese_literals(path: pathlib.Path) -> list[tuple[int, str]]:
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    hits: list[tuple[int, str]] = []
    for lineno, literal in iter_swift_string_literals(text):
        if CJK_RE.search(literal):
            line_text = lines[lineno - 1] if 0 < lineno <= len(lines) else ""
            if "// l10n-ignore:" in line_text:
                continue
            hits.append((lineno, literal))
    return hits


def format_literal_preview(literal: str) -> str:
    preview = literal.replace("\n", "\\n")
    if len(preview) > 80:
        return preview[:77] + "..."
    return preview


def load_migrated_files() -> set[str]:
    if not MANIFEST.exists():
        return set()
    entries: set[str] = set()
    for raw_entry in MANIFEST.read_text(encoding="utf-8").splitlines():
        entry = raw_entry.strip()
        if entry and not entry.startswith("#"):
            entries.add(entry)
    return entries


def extract_format_placeholders(value: str) -> dict[int, str]:
    """Extract normalized printf-style placeholder map {1-based-index: length+spec}."""
    placeholders: dict[int, str] = {}
    auto_idx = 1
    for m in FORMAT_SPEC_RE.finditer(value):
        if m.group(0) == "%%":
            continue
        pos_str, length_mod, conv = m.group(1), m.group(2) or "", m.group(3)
        idx = int(pos_str) if pos_str else auto_idx
        if not pos_str:
            auto_idx += 1
        placeholders[idx] = f"{length_mod}{conv}"
    return placeholders


def check_codable_enum_raw_values() -> list[str]:
    errors: list[str] = []
    for swift_file in sorted(SOURCES.rglob("*.swift")):
        rel = swift_file.relative_to(ROOT)
        lines = swift_file.read_text(encoding="utf-8").splitlines()
        in_codable_string_enum = False
        enum_name = ""
        brace_depth = 0

        for lineno, raw_line in enumerate(lines, start=1):
            code = strip_line_comment(raw_line)
            if not in_codable_string_enum:
                m = ENUM_HEADER_RE.match(code)
                if m:
                    name, conformances = m.group(1), m.group(2)
                    if "String" in conformances and (
                        "Codable" in conformances or "LegacyRawValueDecodable" in conformances
                    ):
                        in_codable_string_enum = True
                        enum_name = name
                        brace_depth = code.count("{") - code.count("}")
                        continue
            else:
                if brace_depth == 1:
                    cm = CASE_RAW_RE.match(code)
                    if cm and CJK_RE.search(cm.group(1)):
                        errors.append(
                            f"{rel}:{lineno}: Codable enum '{enum_name}' declares Chinese rawValue "
                            f'"{cm.group(1)}"; use canonical ASCII rawValue + localizedTitle instead.'
                        )
                brace_depth += code.count("{") - code.count("}")
                if brace_depth <= 0:
                    in_codable_string_enum = False
                    enum_name = ""
    return errors


def check_migrated_files_no_chinese_literals() -> list[str]:
    errors: list[str] = []
    if not MANIFEST.exists():
        return [f"Missing manifest: {MANIFEST.relative_to(ROOT)}"]

    for entry in sorted(load_migrated_files()):
        path = ROOT / entry
        if not path.exists():
            errors.append(f"Manifest entry does not exist: {entry}")
            continue
        for lineno, literal in find_unlocalized_chinese_literals(path):
            errors.append(
                f'{entry}:{lineno}: unlocalized Chinese string literal "{format_literal_preview(literal)}" in migrated file.'
            )
    return errors


def compute_legacy_baseline() -> dict[str, int]:
    migrated = load_migrated_files()
    counts: dict[str, int] = {}
    for swift_file in sorted(SOURCES.rglob("*.swift")):
        rel = swift_file.relative_to(ROOT).as_posix()
        if rel in migrated:
            continue
        hits = find_unlocalized_chinese_literals(swift_file)
        if hits:
            counts[rel] = len(hits)
    return counts


def load_baseline_files_map(path: pathlib.Path) -> tuple[dict[str, int] | None, list[str]]:
    if not path.exists():
        return None, [
            f"Missing baseline file: {path} "
            "(run `python3 scripts/check-localization.py --update-baseline`)."
        ]
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        return None, [f"{path}: invalid JSON ({exc})"]
    files_map = data.get("files")
    if not isinstance(files_map, dict):
        return None, [f"{path}: 'files' must be a JSON object"]
    return files_map, []


def load_baseline_files_from_ref(ref_or_path: str) -> tuple[dict[str, int] | None, list[str]]:
    candidate = pathlib.Path(ref_or_path)
    if candidate.exists() and candidate.is_file():
        return load_baseline_files_map(candidate)
    rel_baseline = BASELINE.relative_to(ROOT).as_posix()
    proc = subprocess.run(
        ["git", "show", f"{ref_or_path}:{rel_baseline}"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        return None, [f"Could not read baseline from '{ref_or_path}': {proc.stderr.strip() or 'git show failed'}"]
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        return None, [f"{ref_or_path}:{rel_baseline}: invalid JSON ({exc})"]
    files_map = data.get("files")
    if not isinstance(files_map, dict):
        return None, [f"{ref_or_path}:{rel_baseline}: 'files' must be a JSON object"]
    return files_map, []


def check_baseline_ratchet(
    previous_files: dict[str, int],
    current_files: dict[str, int],
    migrated: set[str],
    source_label: str = "previous baseline",
) -> list[str]:
    """Ensure localization-baseline.json only ratchets downward (never adds files or raises ceilings)."""
    errors: list[str] = []
    for rel, ceiling in sorted(current_files.items()):
        if rel in migrated:
            errors.append(
                f"Baseline ratchet FAILED: migrated file '{rel}' must not appear in {BASELINE.relative_to(ROOT)}."
            )
            continue
        if rel not in previous_files:
            errors.append(
                f"Baseline ratchet FAILED: '{rel}' ({ceiling} literal(s)) was not in {source_label}; "
                "new legacy baseline entries are disallowed."
            )
            continue
        prev_ceiling = previous_files[rel]
        if isinstance(prev_ceiling, int) and isinstance(ceiling, int) and ceiling > prev_ceiling:
            errors.append(
                f"Baseline ratchet FAILED: '{rel}' ceiling increased from {prev_ceiling} to {ceiling} "
                f"relative to {source_label}."
            )
    prev_total = sum(v for v in previous_files.values() if isinstance(v, int))
    curr_total = sum(v for v in current_files.values() if isinstance(v, int))
    if curr_total > prev_total:
        errors.append(
            f"Baseline ratchet FAILED: total legacy literal ceiling increased from {prev_total} to {curr_total} "
            f"relative to {source_label}."
        )
    return errors


def write_baseline_file(allow_regression: bool = False) -> list[str]:
    counts = compute_legacy_baseline()
    migrated = load_migrated_files()
    if BASELINE.exists() and not allow_regression:
        prev_files, load_errors = load_baseline_files_map(BASELINE)
        if load_errors:
            return load_errors
        if prev_files is not None:
            ratchet_errors = check_baseline_ratchet(
                prev_files,
                counts,
                migrated,
                source_label=str(BASELINE.relative_to(ROOT)),
            )
            if ratchet_errors:
                return ratchet_errors
    payload = {
        "schemaVersion": 1,
        "description": (
            "Per-file unlocalized Chinese string literal ceilings for legacy unmigrated Swift files. "
            "New Swift files not listed here must have 0 unlocalized Chinese literals."
        ),
        "files": counts,
    }
    BASELINE.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return []


def check_baseline_and_new_files() -> list[str]:
    errors: list[str] = []
    files_map, load_errors = load_baseline_files_map(BASELINE)
    if load_errors or files_map is None:
        return load_errors

    migrated = load_migrated_files()
    for rel, ceiling in sorted(files_map.items()):
        if not isinstance(ceiling, int) or ceiling <= 0:
            errors.append(
                f"{BASELINE.relative_to(ROOT)}: invalid ceiling for '{rel}': {ceiling!r} "
                "(must be a positive integer; remove 0-literal files from baseline)."
            )
            continue
        if rel in migrated:
            errors.append(
                f"{BASELINE.relative_to(ROOT)}: '{rel}' is already in localization-migrated-files.txt "
                "and must be removed from the legacy baseline."
            )
            continue
        path = ROOT / rel
        if not path.exists():
            errors.append(
                f"{BASELINE.relative_to(ROOT)}: '{rel}' no longer exists and must be removed from the legacy baseline."
            )
            continue
        actual_hits = len(find_unlocalized_chinese_literals(path))
        if actual_hits == 0:
            errors.append(
                f"{BASELINE.relative_to(ROOT)}: '{rel}' now has 0 unlocalized Chinese literals; "
                "remove it from localization-baseline.json and register it in localization-migrated-files.txt."
            )

    for swift_file in sorted(SOURCES.rglob("*.swift")):
        rel = swift_file.relative_to(ROOT).as_posix()
        if rel in migrated:
            continue
        hits = find_unlocalized_chinese_literals(swift_file)
        if not hits:
            continue
        if rel not in files_map:
            first_line, first_lit = hits[0]
            errors.append(
                f"{rel}:{first_line}: newly added or unbaselined Swift file has {len(hits)} "
                f'unlocalized Chinese string literal(s) (first: "{format_literal_preview(first_lit)}"); '
                "use GotooL10n.text / GotooAIL10n.text instead."
            )
        else:
            ceiling = files_map[rel]
            if isinstance(ceiling, int) and len(hits) > ceiling:
                first_line, first_lit = hits[-1]
                errors.append(
                    f"{rel}:{first_line}: unlocalized Chinese literal count increased from baseline "
                    f'{ceiling} to {len(hits)} (e.g. "{format_literal_preview(first_lit)}"); '
                    "localize new strings with GotooL10n.text / GotooAIL10n.text."
                )

    return errors


def check_views_zero_baseline() -> list[str]:
    """Enforce zero legacy baseline entries and zero unlocalized Chinese literals under Sources/GotooCore/Views/."""
    errors: list[str] = []
    files_map, load_errors = load_baseline_files_map(BASELINE)
    if load_errors or files_map is None:
        return load_errors

    for rel in sorted(files_map):
        if rel.startswith(VIEWS_PREFIX):
            errors.append(
                f"{BASELINE.relative_to(ROOT)}: view file '{rel}' must not appear in the legacy baseline; "
                f"all files under {VIEWS_PREFIX} must be fully localized."
            )

    if VIEWS_DIR.is_dir():
        for swift_file in sorted(VIEWS_DIR.rglob("*.swift")):
            rel = swift_file.relative_to(ROOT).as_posix()
            for lineno, literal in find_unlocalized_chinese_literals(swift_file):
                errors.append(
                    f'{rel}:{lineno}: unlocalized Chinese string literal "{format_literal_preview(literal)}" '
                    f"in {VIEWS_PREFIX} (zero-baseline view directory)."
                )

    return errors


def check_partial_migration_seams() -> list[str]:
    """Fail when any view file or non-baselined Swift file mixes GotooL10n/GotooAIL10n with unlocalized Chinese literals."""
    errors: list[str] = []
    files_map, load_errors = load_baseline_files_map(BASELINE)
    if load_errors or files_map is None:
        return load_errors

    for swift_file in sorted(SOURCES.rglob("*.swift")):
        rel = swift_file.relative_to(ROOT).as_posix()
        is_view_file = rel.startswith(VIEWS_PREFIX)
        if not is_view_file and rel in files_map:
            continue
        text = swift_file.read_text(encoding="utf-8")
        if not L10N_ANY_USAGE_RE.search(text):
            continue
        hits = find_unlocalized_chinese_literals(swift_file)
        if hits:
            first_line, first_lit = hits[0]
            errors.append(
                f"{rel}:{first_line}: partial-migration seam detected — mixes GotooL10n/GotooAIL10n calls with "
                f'{len(hits)} unlocalized Chinese literal(s) (first: "{format_literal_preview(first_lit)}"); '
                "migrate all remaining literals in this file."
            )

    return errors


def load_catalog(path: pathlib.Path, errors: list[str]) -> set[str]:
    rel = path.relative_to(ROOT)
    if not path.exists():
        errors.append(f"Missing String Catalog: {rel}")
        return set()
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f"{rel}: invalid JSON ({exc})")
        return set()

    if data.get("version") != "1.0":
        errors.append(f"{rel}: expected version '1.0', got {data.get('version')!r}")
    if data.get("sourceLanguage") != "en":
        errors.append(f"{rel}: expected sourceLanguage 'en', got {data.get('sourceLanguage')!r}")

    strings = data.get("strings")
    if not isinstance(strings, dict):
        errors.append(f"{rel}: 'strings' must be a JSON object")
        return set()

    keys: set[str] = set()
    for key, entry in strings.items():
        keys.add(key)
        locs = entry.get("localizations", {}) if isinstance(entry, dict) else {}
        lang_values: dict[str, str] = {}
        for lang in REQUIRED_LOCALES:
            unit = locs.get(lang, {}).get("stringUnit", {}) if isinstance(locs, dict) else {}
            val = unit.get("value")
            if not isinstance(val, str) or not val:
                errors.append(f"{rel}: key '{key}' is missing non-empty '{lang}' translation")
            else:
                lang_values[lang] = val
        if "en" in lang_values and "zh-Hans" in lang_values:
            en_ph = extract_format_placeholders(lang_values["en"])
            zh_ph = extract_format_placeholders(lang_values["zh-Hans"])
            if en_ph != zh_ph:
                errors.append(
                    f"{rel}: key '{key}' format placeholder mismatch between en ({en_ph}) and zh-Hans ({zh_ph})"
                )
    return keys


def check_catalogs_and_references() -> list[str]:
    errors: list[str] = []
    ai_keys = load_catalog(ROOT / "Sources" / "GotooAI" / "Resources" / "Localizable.xcstrings", errors)
    core_keys = load_catalog(ROOT / "Sources" / "GotooCore" / "Resources" / "Localizable.xcstrings", errors)

    for swift_file in sorted(SOURCES.rglob("*.swift")):
        rel = swift_file.relative_to(ROOT)
        text = swift_file.read_text(encoding="utf-8")
        for m in L10N_CALL_RE.finditer(text):
            ns, method, key = m.group(1), m.group(2), m.group(3)
            catalog_keys = ai_keys if ns == "GotooAIL10n" else core_keys
            if key not in catalog_keys:
                errors.append(f"{rel}: {ns}.{method} key '{key}' missing from Localizable.xcstrings")
    return errors


def extract_js_dictionaries_object(js_text: str) -> dict | None:
    """Extract the `const DICTIONARIES = { ... };` JSON literal in pure Python."""
    marker = re.search(r"\bconst\s+DICTIONARIES\s*=\s*\{", js_text)
    if not marker:
        return None
    start = marker.end() - 1
    depth = 0
    in_string = False
    escaped = False
    for idx in range(start, len(js_text)):
        ch = js_text[idx]
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
            continue
        if ch == '"':
            in_string = True
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                raw_json = js_text[start : idx + 1]
                return json.loads(raw_json)
    return None


def check_builtin_plugins_localization() -> list[str]:
    errors: list[str] = []
    if not BUILTIN_PLUGINS_DIR.exists():
        return errors

    plugin_dirs = sorted(p for p in BUILTIN_PLUGINS_DIR.iterdir() if p.is_dir())
    for plugin_dir in plugin_dirs:
        manifest_path = plugin_dir / "manifest.json"
        if not manifest_path.exists():
            continue
        rel_manifest = manifest_path.relative_to(ROOT)
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f"{rel_manifest}: invalid JSON ({exc})")
            continue

        locs = manifest.get("localizations")
        if not isinstance(locs, dict):
            errors.append(f"{rel_manifest}: missing 'localizations' object for built-in plugin")
        else:
            has_widget_title = isinstance(manifest.get("widget"), dict) and bool(
                (manifest["widget"].get("tabTitle") or "").strip()
            )
            assoc_suffixes: list[str] = []
            for assoc in manifest.get("fileAssociations") or []:
                if isinstance(assoc, dict):
                    for suffix in assoc.get("suffixes") or []:
                        if isinstance(suffix, str) and suffix.strip():
                            assoc_suffixes.append(suffix.strip())
            setting_keys: list[str] = []
            for setting in manifest.get("settingsSchema") or []:
                if isinstance(setting, dict) and isinstance(setting.get("key"), str) and setting["key"].strip():
                    setting_keys.append(setting["key"].strip())

            for lang in REQUIRED_LOCALES:
                entry = locs.get(lang)
                if not isinstance(entry, dict):
                    errors.append(f"{rel_manifest}: missing '{lang}' entry in 'localizations'")
                    continue
                for field in ("name", "description"):
                    val = entry.get(field)
                    if not isinstance(val, str) or not val.strip():
                        errors.append(f"{rel_manifest}: localizations.{lang}.{field} must be a non-empty string")
                if has_widget_title:
                    widget_loc = entry.get("widget")
                    tab_title = widget_loc.get("tabTitle") if isinstance(widget_loc, dict) else None
                    if not isinstance(tab_title, str) or not tab_title.strip():
                        errors.append(f"{rel_manifest}: localizations.{lang}.widget.tabTitle must be a non-empty string")
                if assoc_suffixes:
                    assoc_locs = entry.get("fileAssociations")
                    if not isinstance(assoc_locs, dict):
                        errors.append(f"{rel_manifest}: localizations.{lang}.fileAssociations must be an object")
                    else:
                        for suffix in assoc_suffixes:
                            val = assoc_locs.get(suffix)
                            if not isinstance(val, str) or not val.strip():
                                errors.append(
                                    f"{rel_manifest}: localizations.{lang}.fileAssociations['{suffix}'] must be a non-empty string"
                                )
                if setting_keys:
                    setting_locs = entry.get("settingsSchema")
                    if not isinstance(setting_locs, dict):
                        errors.append(f"{rel_manifest}: localizations.{lang}.settingsSchema must be an object")
                    else:
                        for key in setting_keys:
                            s_entry = setting_locs.get(key)
                            title = s_entry.get("title") if isinstance(s_entry, dict) else None
                            if not isinstance(title, str) or not title.strip():
                                errors.append(
                                    f"{rel_manifest}: localizations.{lang}.settingsSchema['{key}'].title must be a non-empty string"
                                )

        ui_dir = plugin_dir / "ui"
        if not ui_dir.is_dir():
            continue

        i18n_path = ui_dir / "i18n.js"
        rel_i18n = i18n_path.relative_to(ROOT)
        if not i18n_path.exists():
            errors.append(f"{rel_i18n}: built-in plugin with ui/ must provide bundled ui/i18n.js")
            continue

        try:
            dicts = extract_js_dictionaries_object(i18n_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f"{rel_i18n}: invalid JSON in DICTIONARIES ({exc})")
            continue

        if not isinstance(dicts, dict):
            errors.append(f"{rel_i18n}: could not locate `const DICTIONARIES = {{ ... }}` JSON object")
            continue

        locale_maps: dict[str, dict[str, str]] = {}
        for lang in REQUIRED_LOCALES:
            table = dicts.get(lang)
            if not isinstance(table, dict) or not table:
                errors.append(f"{rel_i18n}: missing non-empty '{lang}' dictionary in DICTIONARIES")
                continue
            locale_maps[lang] = table
            for key, val in table.items():
                if not isinstance(val, str) or not val:
                    errors.append(f"{rel_i18n}: key '{key}' has empty or non-string value in '{lang}'")

        if "en" in locale_maps and "zh-Hans" in locale_maps:
            en_keys = set(locale_maps["en"].keys())
            zh_keys = set(locale_maps["zh-Hans"].keys())
            for missing in sorted(en_keys - zh_keys):
                errors.append(f"{rel_i18n}: key '{missing}' missing from 'zh-Hans'")
            for missing in sorted(zh_keys - en_keys):
                errors.append(f"{rel_i18n}: key '{missing}' missing from 'en'")
            for key in sorted(en_keys & zh_keys):
                en_val = locale_maps["en"][key]
                zh_val = locale_maps["zh-Hans"][key]
                if isinstance(en_val, str) and isinstance(zh_val, str):
                    en_ph = set(JS_PLACEHOLDER_RE.findall(en_val))
                    zh_ph = set(JS_PLACEHOLDER_RE.findall(zh_val))
                    if en_ph != zh_ph:
                        errors.append(
                            f"{rel_i18n}: key '{key}' placeholder mismatch between en ({sorted(en_ph)}) and zh-Hans ({sorted(zh_ph)})"
                        )

            all_known_keys = en_keys & zh_keys
            for html_file in sorted(ui_dir.glob("*.html")):
                rel_html = html_file.relative_to(ROOT)
                html_text = html_file.read_text(encoding="utf-8")
                for key in HTML_I18N_ATTR_RE.findall(html_text):
                    if key not in all_known_keys:
                        errors.append(f"{rel_html}: data-i18n key '{key}' missing from {rel_i18n}")
            for js_file in sorted(ui_dir.glob("*.js")):
                if js_file.name == "i18n.js":
                    continue
                rel_js = js_file.relative_to(ROOT)
                js_text = js_file.read_text(encoding="utf-8")
                for key in JS_TR_CALL_RE.findall(js_text):
                    if key not in all_known_keys:
                        errors.append(f"{rel_js}: i18n key '{key}' missing from {rel_i18n}")

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Gotoo localization CI guardrail")
    parser.add_argument(
        "--update-baseline",
        action="store_true",
        help="Regenerate scripts/localization-baseline.json from current unmigrated Swift files (enforcing monotonic ratchet).",
    )
    parser.add_argument(
        "--allow-baseline-regression",
        action="store_true",
        help="Allow --update-baseline to add files or raise ceilings (escape hatch, not for normal migrations).",
    )
    parser.add_argument(
        "--ratchet-against",
        metavar="REF_OR_PATH",
        help="Verify scripts/localization-baseline.json does not add files or raise ceilings compared to a git ref or JSON file.",
    )
    args = parser.parse_args(argv)

    if args.update_baseline:
        update_errors = write_baseline_file(allow_regression=args.allow_baseline_regression)
        if update_errors:
            print("Baseline update FAILED:", file=sys.stderr)
            for err in update_errors:
                print(f"  - {err}", file=sys.stderr)
            return 1
        print(f"Updated {BASELINE.relative_to(ROOT)}")
        return 0

    errors: list[str] = []
    errors.extend(check_codable_enum_raw_values())
    errors.extend(check_migrated_files_no_chinese_literals())
    errors.extend(check_baseline_and_new_files())
    errors.extend(check_views_zero_baseline())
    errors.extend(check_partial_migration_seams())
    if args.ratchet_against:
        prev_files, prev_errors = load_baseline_files_from_ref(args.ratchet_against)
        curr_files, curr_errors = load_baseline_files_map(BASELINE)
        errors.extend(prev_errors)
        errors.extend(curr_errors)
        if prev_files is not None and curr_files is not None:
            errors.extend(
                check_baseline_ratchet(
                    prev_files,
                    curr_files,
                    load_migrated_files(),
                    source_label=args.ratchet_against,
                )
            )
    errors.extend(check_catalogs_and_references())
    errors.extend(check_builtin_plugins_localization())

    if errors:
        print("Localization check FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(
        "Localization check PASSED: all Codable enums decoupled, migrated files clean, "
        "baselines enforced, catalogs & built-in plugins complete."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
