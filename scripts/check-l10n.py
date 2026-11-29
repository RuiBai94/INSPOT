#!/usr/bin/env python3
"""
Scans Shelf/**/*.swift for user-visible localized string literals and checks that
Shelf/Resources/Localizable.xcstrings contains a zh-Hans translation for every key.
"""
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHELF_DIR = ROOT / "Shelf"
XCSTRINGS = SHELF_DIR / "Resources" / "Localizable.xcstrings"

# Patterns capturing the first double-quoted string literal argument of SwiftUI / Foundation l10n APIs.
CALL_PATTERNS = [
    r'\bText\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bButton\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bLabel\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bToggle\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bPicker\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bStepper\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bSection\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bMenu\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bLabeledContent\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bTextField\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bWindow\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\.help\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\.navigationTitle\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\.alert\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bString\(\s*localized:\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bLocalizedStringKey\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bSidebarRow\(\s*title:\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bSectionHeader\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bsection\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\brow\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bfield\(\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
    r'\bstep\(\s*\d+\s*,\s*"((?:[^"\\]|\\.|\\\([^)]*\))*)"',
]

INT_HINTS = ("count", "star", "concurrency", "port", "number", "processed", "total", "itemsImported", "foldersCreated", "itemsSkipped", "active", "Int(")

def swift_literal_to_xcstrings_key(raw: str) -> str:
    # Replace Swift string interpolations \(...) handling balanced parens
    out = []
    i = 0
    n = len(raw)
    while i < n:
        if raw[i] == "\\" and i + 1 < n and raw[i + 1] == "(":
            depth = 1
            j = i + 2
            while j < n and depth > 0:
                if raw[j] == "(":
                    depth += 1
                elif raw[j] == ")":
                    depth -= 1
                j += 1
            expr = raw[i + 2 : j - 1].strip()
            if any(h in expr for h in INT_HINTS):
                out.append("%lld")
            else:
                out.append("%@")
            i = j
        else:
            out.append(raw[i])
            i += 1
    key = "".join(out)
    # Unescape standard Swift escapes
    key = key.replace(r'\"', '"').replace(r'\n', '\n').replace(r'\\', '\\')
    return key

def should_skip(key: str) -> bool:
    stripped = key.strip()
    if not stripped:
        return True
    # Pure punctuation, symbols, numbers, or format placeholders only
    if re.fullmatch(r'[\s\d%@lld.:/+·•\-⌥⌘%]+', stripped):
        return True
    if stripped.startswith(r"\(") or "? " in stripped:
        return True
    # Product/proper names that stay identical in all languages
    if stripped in ("INSPOT", "Eagle", "SVG", "简体中文", "English", "example.com", "https://...", "chrome://extensions", "space", "⌥"):
        return True
    return False

def collect_keys() -> set[str]:
    keys = set()
    for swift_file in sorted(SHELF_DIR.rglob("*.swift")):
        text = swift_file.read_text(encoding="utf-8")
        # Strip line comments
        lines = []
        for line in text.splitlines():
            if line.lstrip().startswith("//"):
                continue
            lines.append(line)
        clean = "\n".join(lines)
        for pat in CALL_PATTERNS:
            for m in re.finditer(pat, clean):
                key = swift_literal_to_xcstrings_key(m.group(1))
                if not should_skip(key):
                    keys.add(key)
    return keys

def main():
    keys = collect_keys()
    if "--list" in sys.argv:
        for k in sorted(keys):
            print(repr(k))
        print(f"\nTotal extracted keys: {len(keys)}")
        return 0

    if not XCSTRINGS.exists():
        print(f"ERROR: {XCSTRINGS} does not exist.")
        return 1

    catalog = json.loads(XCSTRINGS.read_text(encoding="utf-8"))
    strings = catalog.get("strings", {})

    missing = []
    for k in sorted(keys):
        entry = strings.get(k)
        zh = (
            entry.get("localizations", {})
            .get("zh-Hans", {})
            .get("stringUnit", {})
            .get("value", "")
            if isinstance(entry, dict)
            else ""
        )
        if not zh.strip():
            missing.append(k)

    if missing:
        print(f"MISSING zh-Hans translations ({len(missing)}):")
        for k in missing:
            print(f"  - {k!r}")
        return 1

    print(f"OK: 0 missing zh-Hans translations across {len(keys)} extracted UI keys ({len(strings)} total in catalog).")
    return 0

if __name__ == "__main__":
    sys.exit(main())
