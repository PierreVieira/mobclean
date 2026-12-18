"""Fails when a string of the app's String Catalogs has no Portuguese or Spanish."""
import json
import sys

LANGUAGES = ("pt-BR", "es")
missing = []
for path in sys.argv[1:]:
    catalog = json.load(open(path))
    for key, entry in catalog["strings"].items():
        if entry.get("extractionState") == "stale" or entry.get("shouldTranslate") is False:
            continue
        locs = entry.get("localizations", {})
        for lang in LANGUAGES:
            unit = locs.get(lang, {}).get("stringUnit", {})
            if unit.get("state") != "translated" or not unit.get("value") and key.strip():
                missing.append("%s: %s [%s]" % (path, key, lang))
for line in missing:
    print(line)
if missing:
    sys.exit("translations: %d missing" % len(missing))
print("translations: every string is in %s" % ", ".join(LANGUAGES))
