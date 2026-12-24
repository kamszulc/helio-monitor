#!/usr/bin/env python3
"""Adds or replaces texts in a string catalog, without opening Xcode.

    scripts/strings.py ios/HelioMonitor/Sleep/Sleep.xcstrings <<'JSON'
    {
      "title": {"en": "Sleep", "pl": "Sen"},
      "nights": {"en": {"one": "%(count)lld night", "other": "%(count)lld nights"},
                 "pl": {"one": "%(count)lld noc", "few": "%(count)lld noce",
                        "many": "%(count)lld nocy", "other": "%(count)lld nocy"}},
      "old.key": null
    }
    JSON

A null removes the key. "comment" next to the languages is kept for translators. Keys, placeholders and
plural forms are described in docs/en/ARCHITECTURE.md ("Two languages").
"""
import json
import sys
from pathlib import Path


def unit(text):
    return {"stringUnit": {"state": "translated", "value": text}}


def localization(text):
    if isinstance(text, str):
        return unit(text)
    return {"variations": {"plural": {form: unit(value) for form, value in text.items()}}}


def main():
    if len(sys.argv) != 2 or not sys.argv[1].endswith(".xcstrings"):
        sys.exit(__doc__)
    path = Path(sys.argv[1])
    catalog = {"sourceLanguage": "en", "strings": {}, "version": "1.0"}
    if path.exists():
        catalog = json.loads(path.read_text(encoding="utf-8"))
    strings = catalog["strings"]
    for key, texts in json.load(sys.stdin).items():
        if texts is None:
            strings.pop(key, None)
            continue
        entry = {"extractionState": "manual"}
        if "comment" in texts:
            entry["comment"] = texts["comment"]
        entry["localizations"] = {language: localization(texts[language]) for language in ("en", "pl")}
        strings[key] = entry
    # The layout Xcode writes, so that opening the catalog there changes nothing.
    text = json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : "))
    path.write_text(text + "\n", encoding="utf-8")


main()
