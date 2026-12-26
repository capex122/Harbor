#!/bin/bash
# Usage: smoke.sh <simulator udid> <Harbor.app> <clips folder> <output folder>
# Runs the app's playback test in the simulator, once per decoding route, then photographs the main screens.
set -uo pipefail
udid=$1 app=$2 clips=$3 out=$4
id=app.harbor.ios
mkdir -p "$out"
here=$(cd "$(dirname "$0")" && pwd)
python3 "$here/serve.py" "$clips" 8099 & server=$!
trap 'kill $server 2>/dev/null' EXIT
xcrun simctl install "$udid" "$app"
data=$(xcrun simctl get_app_container "$udid" $id data)/Documents
# The first screenshot of a simulator takes long, so it is not left to the test.
xcrun simctl io "$udid" screenshot "$out/warmup.png" >/dev/null 2>&1
rm -f "$out/warmup.png"
code=0

play() {
  local route=$1 dir="$out/$1" end=$((SECONDS + 420)) name
  mkdir -p "$dir"
  rm -f "$data/smoke.json" "$data/shot" "$data/library.json"
  SIMCTL_CHILD_HARBOR_ROUTE=$route SIMCTL_CHILD_HARBOR_SMOKE=http://127.0.0.1:8099 \
    xcrun simctl launch --stdout="$dir/app.log" --stderr="$dir/engine.log" "$udid" $id
  while [ ! -f "$data/smoke.json" ] && [ $SECONDS -lt $end ]; do
    if [ -f "$data/shot" ]; then
      name=$(cat "$data/shot")
      xcrun simctl io "$udid" screenshot "$dir/$name.png" >/dev/null 2>&1
      rm -f "$data/shot"
    fi
    sleep 0.2
  done
  xcrun simctl terminate "$udid" $id
  if [ ! -f "$data/smoke.json" ]; then
    echo "FAIL $route: the playback test did not finish."
    tail -50 "$dir/engine.log"
    cp ~/Library/Logs/DiagnosticReports/Harbor* "$dir/" 2>/dev/null
    return 1
  fi
  cp "$data/smoke.json" "$dir/"
  python3 - "$dir/smoke.json" "$route" <<'P'
import json, sys
rows = json.load(open(sys.argv[1]))
for r in rows:
    print("PASS" if r["ok"] else "FAIL", sys.argv[2] + ":", r["name"], {k: v for k, v in r.items() if k not in ("ok", "name")})
sys.exit(0 if len(rows) == 10 and all(r["ok"] for r in rows) else 1)
P
}
play software || code=1
play native || code=1

bash "$here/photos.sh" "$udid" "$out"
exit $code
