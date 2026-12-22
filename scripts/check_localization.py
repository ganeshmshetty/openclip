#!/usr/bin/env python3
"""Audit Localizable.xcstrings and InfoPlist.xcstrings against Sources/ and the supported-language roster."""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LOCALIZABLE_PATH = ROOT / "Sources" / "OpenClip" / "Resources" / "Localizable.xcstrings"
INFOPLIST_PATH = ROOT / "Sources" / "OpenClip" / "Resources" / "InfoPlist.xcstrings"
ROSTER_PATH = ROOT / "scripts" / "supported-languages.json"

_roster = json.loads(ROSTER_PATH.read_text(encoding="utf-8"))
SOURCE_LOCALE = _roster["source"]
SUPPORTED_LOCALES = [code for code in _roster["languages"] if code != SOURCE_LOCALE]
REQUIRED_LOCALES = [code for code in _roster["complete"] if code != SOURCE_LOCALE]
if not set(REQUIRED_LOCALES).issubset(SUPPORTED_LOCALES):
    raise SystemExit(f"{ROSTER_PATH} has 'complete' locales outside 'languages'")

SPEC_RE = re.compile(r"%(?:\d+\$)?(?:lld|ld|llu|[@dDuUxXoOfeEgGcCsSpaAF])")
POS_STRIP_RE = re.compile(r"^%\d+\$")

SWIFTUI_LITERAL_RE = re.compile(
    r'\b(?:Text|Button|Toggle|Section|Picker|Label|Menu|Link|SettingsCard|SettingsRow|SettingsToggleRow|TextField)'
    r'\(\s*(?:title:\s*)?"((?:[^"\\]|\\.)+)"'
)
STRING_LOCALIZED_RE = re.compile(r'String\(localized:\s*"((?:[^"\\]|\\.)*)"')


def normalize_spec(spec: str) -> str:
    return POS_STRIP_RE.sub("%", spec)


def extract_specs(text: str) -> list[str]:
    return sorted(normalize_spec(s) for s in SPEC_RE.findall(text))


def iter_localized_values(loc_obj: dict) -> list[str]:
    values: list[str] = []
    if "stringUnit" in loc_obj:
        values.append(loc_obj["stringUnit"].get("value", ""))
    if "variations" in loc_obj:
        for var_group in loc_obj["variations"].values():
            if isinstance(var_group, dict):
                for form in var_group.values():
                    if isinstance(form, dict):
                        values.extend(iter_localized_values(form))
    return values


def iter_variation_values(loc_obj: dict) -> list[tuple[str, str]]:
    values: list[tuple[str, str]] = []
    for var_group in loc_obj.get("variations", {}).values():
        if not isinstance(var_group, dict):
            continue
        for name, form in var_group.items():
            if not isinstance(form, dict):
                continue
            if "stringUnit" in form:
                values.append((name, form["stringUnit"].get("value", "")))
            if "variations" in form:
                values.extend((f"{name}.{nested}", value) for nested, value in iter_variation_values(form))
    return values


def unescape_swift_literal(raw: str) -> str:
    return raw.replace(r'\"', '"').replace(r"\n", "\n").replace(r"\t", "\t")


def key_used_in_sources(key: str, all_src: str) -> bool:
    esc = key.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
    if f'"{esc}"' in all_src or f'"{key}"' in all_src:
        return True
    if "%" in key:
        parts = re.split(r"%(?:\d+\$)?(?:lld|ld|llu|@|d|f)", key)
        regex = (
            r'"'
            + r"\\\([^)]+\)".join(
                re.escape(p.replace('"', '\\"').replace("\n", "\\n")) for p in parts
            )
            + r'"'
        )
        if re.search(regex, all_src):
            return True
        non_empty = [p for p in parts if len(p) >= 4]
        if non_empty and all(p.replace('"', '\\"') in all_src for p in non_empty):
            return True
    return False


def check_catalog(path: Path, check_placeholders: bool = True) -> list[str]:
    errors: list[str] = []
    if not path.exists():
        return [f"Missing catalog: {path.relative_to(ROOT)}"]

    data = json.loads(path.read_text(encoding="utf-8"))
    strings = data.get("strings", {})
    rel = path.relative_to(ROOT)

    for key, entry in strings.items():
        if entry.get("shouldTranslate") is False:
            continue
        locs = entry.get("localizations", {})
        allowed_locales = set(SUPPORTED_LOCALES) | {SOURCE_LOCALE}
        for lang in locs:
            if lang not in allowed_locales:
                errors.append(
                    f"{rel}: unsupported locale '{lang}' for {key!r} "
                    f"(not in {ROSTER_PATH.relative_to(ROOT)})"
                )
        en_specs = extract_specs(key) if check_placeholders else []
        for lang in REQUIRED_LOCALES:
            loc = locs.get(lang)
            if not loc:
                errors.append(f"{rel}: missing '{lang}' translation for {key!r}")
                continue
            vals = iter_localized_values(loc)
            if not vals or any(not v for v in vals):
                errors.append(f"{rel}: empty '{lang}' translation for {key!r}")
                continue
            if check_placeholders and en_specs:
                if "variations" in loc:
                    for variant, v in iter_variation_values(loc):
                        tr_specs = extract_specs(v)
                        # A fixed singular form may legitimately omit the count placeholder.
                        if tr_specs and tr_specs != en_specs:
                            errors.append(
                                f"{rel}: placeholder mismatch in '{lang}' variation '{variant}' for {key!r} "
                                f"(expected {en_specs}, got {tr_specs})"
                            )
                else:
                    for v in vals:
                        tr_specs = extract_specs(v)
                        if tr_specs != en_specs:
                            errors.append(
                                f"{rel}: placeholder mismatch in '{lang}' for {key!r} "
                                f"(expected {en_specs}, got {tr_specs})"
                            )
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description="Validate OpenClip app localization catalogs.")
    parser.add_argument(
        "--check-stale",
        action="store_true",
        help="Fail if keys in Localizable.xcstrings appear unused in Sources/.",
    )
    args = parser.parse_args()

    errors: list[str] = []
    errors.extend(check_catalog(LOCALIZABLE_PATH, check_placeholders=True))
    errors.extend(check_catalog(INFOPLIST_PATH, check_placeholders=False))

    xc_strings = json.loads(LOCALIZABLE_PATH.read_text(encoding="utf-8")).get("strings", {})
    swift_files = sorted((ROOT / "Sources").rglob("*.swift"))
    all_src = "\n".join(p.read_text(encoding="utf-8") for p in swift_files)

    # Verify non-interpolated String(localized:) across Sources/OpenClip and Sources/Core
    missing_sl: set[tuple[str, str]] = set()
    for p in swift_files:
        txt = p.read_text(encoding="utf-8")
        rel = str(p.relative_to(ROOT))
        for m in STRING_LOCALIZED_RE.finditer(txt):
            raw = m.group(1)
            if r"\(" in raw:
                continue
            key = unescape_swift_literal(raw)
            if key not in xc_strings:
                missing_sl.add((key, rel))

    for key, rel in sorted(missing_sl):
        errors.append(f"Missing String(localized:) key {key!r} ({rel})")

    # Verify non-interpolated SwiftUI literals in Sources/OpenClip
    missing_ui: set[tuple[str, str]] = set()
    for p in sorted((ROOT / "Sources" / "OpenClip").rglob("*.swift")):
        txt = p.read_text(encoding="utf-8")
        rel = str(p.relative_to(ROOT))
        for m in SWIFTUI_LITERAL_RE.finditer(txt):
            raw = m.group(1)
            if r"\(" in raw:
                continue
            key = unescape_swift_literal(raw)
            if len(key) >= 2 and any(c.isalpha() for c in key) and key not in xc_strings:
                missing_ui.add((key, rel))

    for key, rel in sorted(missing_ui):
        errors.append(f"Missing SwiftUI literal key {key!r} ({rel})")

    stale = [k for k in sorted(xc_strings) if not key_used_in_sources(k, all_src)]
    if args.check_stale:
        for k in stale:
            errors.append(f"Stale key in Localizable.xcstrings: {k!r}")

    if errors:
        for err in errors:
            print(f"ERROR: {err}")
        print(f"\nLocalization audit failed with {len(errors)} error(s).")
        return 1

    pending = len(set(SUPPORTED_LOCALES) - set(REQUIRED_LOCALES))
    print(
        f"Localization audit passed: {len(xc_strings)} keys in Localizable.xcstrings "
        f"(complete: {', '.join(REQUIRED_LOCALES)}; "
        f"roster: {len(SUPPORTED_LOCALES)} targets, {pending} pending), "
        f"InfoPlist.xcstrings OK, stale candidates: {len(stale)}."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
