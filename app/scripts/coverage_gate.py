"""Reads xccov's JSON report on stdin and checks MobcleanKit's line coverage."""
import json
import sys

minimum = float(sys.argv[1])
report = json.load(sys.stdin)
kit = [t for t in report["targets"] if t["name"] == "MobcleanKit.framework"]
if not kit:
    sys.exit("coverage gate: no MobcleanKit.framework in the report")
target = kit[0]
for f in sorted(target["files"], key=lambda f: f["lineCoverage"]):
    print("  %5.1f%%  %s" % (100 * f["lineCoverage"], f["name"]))
pct = 100 * target["lineCoverage"]
print("MobcleanKit: %.1f%% of %d lines (minimum %.0f%%)" % (pct, target["executableLines"], minimum))
if pct < minimum:
    sys.exit("coverage gate: %.1f%% is under %.0f%%" % (pct, minimum))
