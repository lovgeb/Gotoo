#!/usr/bin/env python3
"""CI guardrail for Gotoo String Catalog localization and persisted enum decoupling.

Checks:
1. No String-backed Codable / LegacyRawValueDecodable enum declares Chinese raw values.
2. No unlocalized Chinese string literals appear in files listed in
   scripts/localization-migrated-files.txt.
3. Localizable.xcstrings catalogs in GotooAI and GotooCore are valid JSON and have
   non-empty 'en' and 'zh-Hans' translations for every key.
4. Every GotooAIL10n.text("key", ...) and GotooL10n.text("key", ...) key used in
   Sources/ exists in its corresponding Localizable.xcstrings catalog.
"""

from __future__ import annotations

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"
MANIFEST = ROOT / "scripts" / "localization-migrated-files.txt"

CJK_RE = re.compile(r"[\u4e00-\u9fff]")
STRING_LITERAL_RE = re.compile(r'"((?:[^"\\]|\\.)*)"')
ENUM_HEADER_RE = re.compile(r"^\s*(?:public|internal|private|fileprivate)?\s*enum\s+(\w+)\s*:\s*([^{]+)\{")
CASE_RAW_RE = re.compile(r'^\s*case\s+\w+\s*=\s*"([^"]*)"')
L10N_CALL_RE = re.compile(
    r'(GotooAIL10n|GotooL10n)\.text\(\s*"([^"]+)"\s*,\s*defaultValue:\s*"((?:[^"\\]|\\.)*)"'
    r'(?:\s*,\s*comment:\s*"((?:[^"\\]|\\.)*)")?\s*\)',
    re.S,
)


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

    for raw_entry in MANIFEST.read_text(encoding="utf-8").splitlines():
        entry = raw_entry.strip()
        if not entry or entry.startswith("#"):
            continue
        path = ROOT / entry
        if not path.exists():
            errors.append(f"Manifest entry does not exist: {entry}")
            continue
        for lineno, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
            code = strip_line_comment(raw_line)
            for match in STRING_LITERAL_RE.finditer(code):
                literal = match.group(1)
                if CJK_RE.search(literal):
                    errors.append(
                        f"{entry}:{lineno}: unlocalized Chinese string literal \"{literal}\" in migrated file."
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
        for lang in ("en", "zh-Hans"):
            unit = locs.get(lang, {}).get("stringUnit", {}) if isinstance(locs, dict) else {}
            val = unit.get("value")
            if not isinstance(val, str) or not val:
                errors.append(f"{rel}: key '{key}' is missing non-empty '{lang}' translation")
    return keys


def check_catalogs_and_references() -> list[str]:
    errors: list[str] = []
    ai_keys = load_catalog(ROOT / "Sources" / "GotooAI" / "Resources" / "Localizable.xcstrings", errors)
    core_keys = load_catalog(ROOT / "Sources" / "GotooCore" / "Resources" / "Localizable.xcstrings", errors)

    for swift_file in sorted(SOURCES.rglob("*.swift")):
        rel = swift_file.relative_to(ROOT)
        text = swift_file.read_text(encoding="utf-8")
        for m in L10N_CALL_RE.finditer(text):
            ns, key = m.group(1), m.group(2)
            catalog_keys = ai_keys if ns == "GotooAIL10n" else core_keys
            if key not in catalog_keys:
                errors.append(f"{rel}: {ns}.text key '{key}' missing from Localizable.xcstrings")
    return errors


def main() -> int:
    errors: list[str] = []
    errors.extend(check_codable_enum_raw_values())
    errors.extend(check_migrated_files_no_chinese_literals())
    errors.extend(check_catalogs_and_references())

    if errors:
        print("Localization check FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print("Localization check PASSED: all Codable enums decoupled, migrated files clean, catalogs complete.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
