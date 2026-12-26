"""Prints the udid of an iPhone, or of the kind given, on the newest iOS that `simctl list -j` offers."""
import json, re, sys

kind = sys.argv[1] if len(sys.argv) > 1 else "iPhone"
best = None
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    for d in devices if m else []:
        if d["name"].startswith(kind):
            rank = (int(m[1]), int(m[2]), "Pro" in d["name"])
            if best is None or rank > best[0]:
                best = (rank, d["udid"], d["name"], runtime)
if not best:
    sys.exit(f"no {kind} simulator found")
print(best[2:], file=sys.stderr)
print(best[1])
