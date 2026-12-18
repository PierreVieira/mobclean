"""Fails when a string of the app's String Catalogs has no Portuguese or Spanish, or a
translation whose format specifiers (%@, %lld, %%) differ from its key's."""
import json
import re
import sys
from collections import Counter

LANGUAGES = ("pt-BR", "es")
SPEC = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|@|%|f|\.\d+f)")


def specs(text):
    return Counter(re.sub(r"\d+\$", "", s) for s in SPEC.findall(text))


def units(localization):
    """Every stringUnit of a localization: one, or one per plural or device variation."""
    if "stringUnit" in localization:
        yield localization["stringUnit"]
    for variation in localization.get("variations", {}).values():
        for case in variation.values():
            yield from units(case)


problems = []
for path in sys.argv[1:]:
    catalog = json.load(open(path))
    for key, entry in catalog["strings"].items():
        if entry.get("extractionState") == "stale" or entry.get("shouldTranslate") is False:
            continue
        for lang in LANGUAGES:
            found = list(units(entry.get("localizations", {}).get(lang, {})))
            if not found or any(u.get("state") != "translated" for u in found):
                problems.append("%s: %r [%s] missing" % (path, key, lang))
                continue
            for u in found:
                if specs(u.get("value", "")) != specs(key):
                    problems.append("%s: %r [%s] has %r: its format specifiers differ" % (path, key, lang, u.get("value")))
for line in problems:
    print(line)
if problems:
    sys.exit("translations: %d problems" % len(problems))
print("translations: every string is in %s" % ", ".join(LANGUAGES))
