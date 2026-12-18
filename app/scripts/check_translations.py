"""Fails when a string of the app's String Catalogs has no Portuguese or Spanish, or a
translation (English plurals included) whose format specifiers (%@, %lld, %%) differ
from its key's."""
import json
import re
import sys
from collections import Counter

LANGUAGES = ("pt-BR", "es")
# English has no translations to miss, but its plural forms are text too.
CHECKED = ("en",) + LANGUAGES
SPEC = re.compile(r"%(?:(\d+)\$)?(#@\w+@|lld|ld|d|@|%|f|\.\d+f)")


def specs(text, subs=None):
    """The arguments a format takes, by type. A substitution (%2$#@items@) counts as its
    own specifier; an argument used twice (%1$lld … %1$#@done@) counts once."""
    by_position, plain = {}, Counter()
    for position, spec in SPEC.findall(text):
        if spec.startswith("#@"):
            spec = (subs or {}).get(spec[2:-1], {}).get("formatSpecifier", "?")
        if position:
            by_position[position] = spec
        else:
            plain[spec] += 1
    return plain + Counter(by_position.values())


def units(localization):
    """Every stringUnit of a localization, as (unit, substitutions, is a case of a
    substitution): one, one per plural or device variation, and each substitution's."""
    subs = localization.get("substitutions", {})
    if "stringUnit" in localization:
        yield localization["stringUnit"], subs, False
    for variation in localization.get("variations", {}).values():
        for case in variation.values():
            yield from units(case)
    for sub in subs.values():
        for unit, _, _ in units(sub):
            yield unit, None, True


# Arguments: catalogs, or "--synced COMMITTED SYNCED" pairs. SYNCED is a copy of
# COMMITTED synced with the code (scripts/strings.sh): a string it has and COMMITTED
# lacks is in the code but not in the catalog, and one it marks stale is no longer used.
args, catalogs = sys.argv[1:], []
while args:
    if args[0] == "--synced":
        catalogs.append((args[1], args[2]))
        args = args[3:]
    else:
        catalogs.append((args[0], None))
        args = args[1:]

problems = []
for path, synced_path in catalogs:
    catalog = json.load(open(path))
    stale = set()
    if synced_path:
        synced = json.load(open(synced_path))["strings"]
        stale = {k for k, e in synced.items() if e.get("extractionState") == "stale"}
        for key in synced:
            if key not in catalog["strings"] and key not in stale:
                problems.append("%s: %r is in the code, not in the catalog (scripts/strings.sh sync)" % (path, key))
    for key, entry in catalog["strings"].items():
        if key in stale or entry.get("extractionState") == "stale" or entry.get("shouldTranslate") is False:
            continue
        for lang in CHECKED:
            found = list(units(entry.get("localizations", {}).get(lang, {})))
            if lang in LANGUAGES and (not found or any(u.get("state") != "translated" for u, _, _ in found)):
                problems.append("%s: %r [%s] missing" % (path, key, lang))
                continue
            for u, subs, case in found:
                value = u.get("value", "")
                if case:
                    # A substitution's case holds its own count (%arg) at most, nothing else.
                    if value.count("%arg") > 1 or SPEC.search(value.replace("%arg", "")):
                        problems.append("%s: %r [%s] has the case %r: only %%arg may be in it" % (path, key, lang, value))
                elif specs(value, subs) != specs(key):
                    problems.append("%s: %r [%s] has %r: its format specifiers differ" % (path, key, lang, value))
for line in problems:
    print(line)
if problems:
    sys.exit("translations: %d problems" % len(problems))
print("translations: every string is in %s" % ", ".join(LANGUAGES))
