#!/bin/bash
# Usage: smoke.sh <simulator udid> <Harbor.app> <clips folder> <output folder> <software|native>
# Runs the app's playback test in the simulator on one decoding route.
set -uo pipefail
udid=$1 app=$2 clips=$3 out=$4 route=$5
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

play() {
  local dir="$out/$route" end=$((SECONDS + 660)) name
  mkdir -p "$dir"
  rm -f "$data/smoke.json" "$data/shot" "$data/hang" "$data/library.json"
  SIMCTL_CHILD_HARBOR_ROUTE=$route SIMCTL_CHILD_HARBOR_SMOKE=http://127.0.0.1:8099 \
    xcrun simctl launch --stdout="$dir/app.log" --stderr="$dir/engine.log" "$udid" $id
  # Beside the loop below, which waits for screenshots.
  while sleep 0.5; do
    [ -f "$data/hang" ] || continue
    rm -f "$data/hang"
    n=$((${n:-0} + 1))
    pid=$(pgrep -nf "Harbor.app/Harbor") && sample "$pid" 2 -file "$dir/hang-$n.txt" >/dev/null 2>&1
    { date; uptime; ps -Ao pcpu,stat,comm -r | head -12; } >"$dir/hang-$n-machine.txt"
  done &
  local watcher=$!
  while [ ! -f "$data/smoke.json" ] && [ $SECONDS -lt $end ]; do
    if [ -f "$data/shot" ]; then
      name=$(cat "$data/shot")
      xcrun simctl io "$udid" screenshot "$dir/$name.png" >/dev/null 2>&1
      rm -f "$data/shot"
    fi
    sleep 0.2
  done
  kill $watcher 2>/dev/null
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
sys.exit(0 if len(rows) == 11 and all(r["ok"] for r in rows) else 1)
P
}
play
