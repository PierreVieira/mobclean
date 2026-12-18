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
    """Every stringUnit of a localization: one, or one per plural or device variation,
    with the plural cases of its substitutions, as (unit, substitutions)."""
    subs = localization.get("substitutions", {})
    if "stringUnit" in localization:
        yield localization["stringUnit"], subs
    for variation in localization.get("variations", {}).values():
        for case in variation.values():
            yield from units(case)
    for sub in subs.values():
        for unit, _ in units(sub):
            yield unit, None


def expanded(value, subs):
    """A value with each substitution (%1$#@items@) put back as its format specifier."""
    return re.sub(r"%(\d+\$)?#@(\w+)@", lambda m: "%" + subs.get(m.group(2), {}).get("formatSpecifier", "?"), value)


problems = []
for path in sys.argv[1:]:
    catalog = json.load(open(path))
    for key, entry in catalog["strings"].items():
        if entry.get("extractionState") == "stale" or entry.get("shouldTranslate") is False:
            continue
        for lang in LANGUAGES:
            found = list(units(entry.get("localizations", {}).get(lang, {})))
            if not found or any(u.get("state") != "translated" for u, _ in found):
                problems.append("%s: %r [%s] missing" % (path, key, lang))
                continue
            for u, subs in found:
                # A substitution's cases hold only its own count, as %arg.
                if subs is not None and specs(expanded(u.get("value", ""), subs)) != specs(key):
                    problems.append("%s: %r [%s] has %r: its format specifiers differ" % (path, key, lang, u.get("value")))
for line in problems:
    print(line)
if problems:
    sys.exit("translations: %d problems" % len(problems))
print("translations: every string is in %s" % ", ".join(LANGUAGES))
