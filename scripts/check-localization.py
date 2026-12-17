#!/usr/bin/env python3
"""CI guardrail for Gotoo String Catalog localization and persisted enum decoupling.

Checks:
1. No String-backed Codable / LegacyRawValueDecodable enum declares Chinese raw values.
2. No unlocalized Chinese string literals (single-line or multiline) appear in files
   listed in scripts/localization-migrated-files.txt.
3. Localizable.xcstrings catalogs in GotooAI and GotooCore are valid JSON, have
   non-empty 'en' and 'zh-Hans' translations for every key, and maintain matching
   String(format:) placeholder specifiers between 'en' and 'zh-Hans'.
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
ENUM_HEADER_RE = re.compile(r"^\s*(?:public|internal|private|fileprivate)?\s*enum\s+(\w+)\s*:\s*([^{]+)\{")
CASE_RAW_RE = re.compile(r'^\s*case\s+\w+\s*=\s*"([^"]*)"')
L10N_CALL_RE = re.compile(
    r'(GotooAIL10n|GotooL10n)\.text\(\s*"([^"]+)"\s*,\s*defaultValue:\s*(?:"""(?:[\s\S]*?)"""|"(?:[^"\\]|\\.)*")'
    r'(?:\s*,\s*comment:\s*"(?:[^"\\]|\\.)*")?\s*\)',
    re.S,
)
FORMAT_SPEC_RE = re.compile(
    r"%(?:%|(?:(\d+)\$)?[-+#0 ]*(?:\*|\d+)?(?:\.(?:\*|\d+))?(hh|h|ll|l|q|L|z|t|j)?([@dDuUxXoOfeEgGcCsSpFaA]))"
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
                            # String interpolation: scan nested parens so any inner string
                            # literals are also inspected recursively.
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
                                    # Skip nested single-line string inside interpolation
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

    for raw_entry in MANIFEST.read_text(encoding="utf-8").splitlines():
        entry = raw_entry.strip()
        if not entry or entry.startswith("#"):
            continue
        path = ROOT / entry
        if not path.exists():
            errors.append(f"Manifest entry does not exist: {entry}")
            continue
        text = path.read_text(encoding="utf-8")
        lines = text.splitlines()
        for lineno, literal in iter_swift_string_literals(text):
            if CJK_RE.search(literal):
                line_text = lines[lineno - 1] if 0 < lineno <= len(lines) else ""
                if "// l10n-ignore:" in line_text:
                    continue
                preview = literal.replace("\n", "\\n")
                if len(preview) > 80:
                    preview = preview[:77] + "..."
                errors.append(
                    f'{entry}:{lineno}: unlocalized Chinese string literal "{preview}" in migrated file.'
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
        for lang in ("en", "zh-Hans"):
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
