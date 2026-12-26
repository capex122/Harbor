#!/bin/bash
# Usage: smoke.sh <simulator udid> <Harbor.app> <clips folder> <output folder>
# Runs the app's playback test in the simulator, then photographs the main screens.
set -uo pipefail
udid=$1 app=$2 clips=$3 out=$4
id=app.harbor.ios
mkdir -p "$out"
here=$(cd "$(dirname "$0")" && pwd)
python3 "$here/serve.py" "$clips" 8099 & server=$!
trap 'kill $server 2>/dev/null' EXIT
xcrun simctl install "$udid" "$app"
data=$(xcrun simctl get_app_container "$udid" $id data)/Documents
rm -f "$data/smoke.json" "$data/shot"
SIMCTL_CHILD_HARBOR_SMOKE=http://127.0.0.1:8099 xcrun simctl launch --stdout="$out/app.log" --stderr="$out/app-err.log" "$udid" $id
for _ in $(seq 1 1500); do
  if [ -f "$data/shot" ]; then
    xcrun simctl io "$udid" screenshot "$out/$(cat "$data/shot").png" >/dev/null 2>&1
    rm -f "$data/shot"
  fi
  [ -f "$data/smoke.json" ] && break
  sleep 0.2
done
xcrun simctl terminate "$udid" $id
if [ ! -f "$data/smoke.json" ]; then
  echo "The playback test did not finish."
  tail -50 "$out/app.log" "$out/app-err.log"
  cp ~/Library/Logs/DiagnosticReports/Harbor* "$out/" 2>/dev/null
  exit 1
fi
cp "$data/smoke.json" "$out/"
for screen in home search live library more; do
  SIMCTL_CHILD_HARBOR_TAB=$screen SIMCTL_CHILD_HARBOR_QUERY=dune xcrun simctl launch "$udid" $id >/dev/null
  sleep 9
  xcrun simctl io "$udid" screenshot "$out/screen-$screen.png" >/dev/null 2>&1
  xcrun simctl terminate "$udid" $id
done
python3 - "$out/smoke.json" <<'P'
import json, sys
rows = json.load(open(sys.argv[1]))
for r in rows:
    print("PASS" if r["ok"] else "FAIL", r["name"], {k: v for k, v in r.items() if k not in ("ok", "name")})
sys.exit(0 if len(rows) == 10 and all(r["ok"] for r in rows) else 1)
P
