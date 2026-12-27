#!/usr/bin/env python3
"""Maintains the translations in the String Catalog (LANGUAGES).

    Tools/localize.py --import <export>/de.xcloc/Localized\\ Contents/de.xliff   # add new keys from an export
    Tools/localize.py --apply de translations.json                                 # apply {"Key": "Translation", …} to one language
    Tools/localize.py --missing                                                    # list keys not translated into every language
                                                                                   # (exits 1 if any; mark keys that need none, such as
                                                                                   # numbers or URLs, "Don't Translate" in Xcode)
    Tools/localize.py --unimported <DerivedData>                                   # list keys in the code that aren't in the catalog
                                                                                   # (exits 1 if any; from a build, see `extracted`)

Create an export: xcodebuild -exportLocalizations -project Diderot.xcodeproj -localizationPath <dir> -exportLanguage de
"""
import argparse
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "Diderot/Resources/Localizable.xcstrings"
LANGUAGES = ("de", "es", "fr", "it", "pl")
NS = {"x": "urn:oasis:names:tc:xliff:document:1.2"}


def load():
    return json.loads(CATALOG.read_text())


def save(catalog):
    CATALOG.write_text(json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True) + "\n")


def translation(entry, language):
    localization = entry.get("localizations", {}).get(language, {})
    if "variations" in localization:  # e.g. singular/plural
        return localization["variations"]
    return localization.get("stringUnit", {}).get("value")


def import_keys(catalog, xliff_path):
    """Adds the source texts of this catalog's section in an XLIFF export as keys (without translation)."""
    tree = ET.parse(xliff_path)
    added = 0
    # The export holds one <file> section per catalog; InfoPlist.xcstrings keys must not land in this one.
    for unit in tree.getroot().iterfind(f"x:file[@original='{CATALOG.relative_to(ROOT)}']//x:trans-unit", NS):
        source = unit.find("x:source", NS)
        if source is None or not source.text:
            continue
        key = unit.get("id") or source.text
        if "|==|" in key:  # singular/plural variant of an existing key, not a key of its own
            continue
        if key not in catalog["strings"]:
            catalog["strings"][key] = {}
            added += 1
    return added


def apply(catalog, language, translations):
    applied, unknown = 0, []
    for key, value in translations.items():
        entry = catalog["strings"].get(key)
        if entry is None:
            unknown.append(key)
            continue
        entry.setdefault("localizations", {})[language] = {"stringUnit": {"state": "translated", "value": value}}
        applied += 1
    return applied, unknown


def missing(catalog):
    """The keys that lack a language, each with those it lacks."""
    lacking = {key: [language for language in LANGUAGES if not translation(entry, language)]
               for key, entry in catalog["strings"].items() if entry.get("shouldTranslate") is not False}
    return sorted((key, languages) for key, languages in lacking.items() if languages)


def extracted(build):
    """The keys the compiler took from the app's code for this catalog: the `*.stringsdata` files every build writes
    (SWIFT_EMIT_LOC_STRINGS in project.yml), the app's own, not its tests'. A key there that isn't in the catalog never got
    imported, so every other language shows it in English. From a clean build, as Tools/check-app.sh makes one: an old
    DerivedData can still hold the strings of a file that is gone."""
    keys = {}
    for path in Path(build).rglob("*.stringsdata"):
        if "/Diderot.build/Objects-normal/" not in path.as_posix():
            continue
        for entry in json.loads(path.read_text()).get("tables", {}).get(CATALOG.stem, []):
            keys.setdefault(entry["key"], path.stem)
    return keys


def unimported(catalog, build):
    """The keys in the code, with a file using each, that aren't in the catalog."""
    keys = extracted(build)
    if not keys:
        sys.exit(f"No strings extracted under {build}: build the app there first.")
    return sorted((key, source) for key, source in keys.items() if key not in catalog["strings"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--import", dest="xliff")
    parser.add_argument("--apply", nargs=2, metavar=("LANGUAGE", "FILE"))
    parser.add_argument("--missing", action="store_true")
    parser.add_argument("--unimported", metavar="DERIVED_DATA")
    args = parser.parse_args()
    catalog = load()
    if args.unimported:
        keys = unimported(catalog, args.unimported)
        print(f"{len(keys)} keys in the code that aren't in the String Catalog")
        for key, source in keys:
            print(f"  {key!r} ({source}.swift)")
        if keys:
            print("Import them: xcodebuild -exportLocalizations, then Tools/localize.py --import and --apply.")
        return 1 if keys else 0
    if args.xliff:
        print(f"{import_keys(catalog, args.xliff)} new keys added")
        save(catalog)
    if args.apply:
        language, file = args.apply
        if language not in LANGUAGES:
            parser.error(f"--apply takes one of {', '.join(LANGUAGES)}")
        applied, unknown = apply(catalog, language, json.loads(Path(file).read_text()))
        print(f"{applied} translations applied")
        if unknown:
            print("Unknown keys (not in the catalog):", *unknown, sep="\n  ")
        save(catalog)
    if args.missing or not (args.xliff or args.apply):
        keys = missing(catalog)
        print(f"{len(keys)} keys not translated into every language")
        for key, languages in keys:
            print(f"  {key!r} ({', '.join(languages)})")
        return 1 if keys else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
