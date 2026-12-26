#!/bin/bash
# Usage: photos.sh <simulator udid> <output folder>. Photographs the main screens of the installed app.
set -uo pipefail
udid=$1 out=$2
id=app.harbor.ios
mkdir -p "$out"
photo() {
  SIMCTL_CHILD_HARBOR_TAB=$2 SIMCTL_CHILD_HARBOR_OPEN=${3:-} SIMCTL_CHILD_HARBOR_TYPE=${4:-movie} SIMCTL_CHILD_HARBOR_QUERY=dune \
    xcrun simctl launch "$udid" $id >/dev/null
  sleep 9
  xcrun simctl io "$udid" screenshot "$out/screen-$1.png" >/dev/null 2>&1
  xcrun simctl terminate "$udid" $id
}
for screen in home search live library more; do photo $screen $screen; done
for screen in manga books music calendar addons settings; do photo $screen more $screen; done
photo movie home tt1160419
photo show home tt0903747 series
