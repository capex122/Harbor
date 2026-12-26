#!/bin/bash
# Usage: photos.sh <simulator udid> <output folder>. Photographs the main screens of the installed app.
set -uo pipefail
udid=$1 out=$2
id=app.harbor.ios
mkdir -p "$out"
# A simulator now and then stops answering; one missing picture must not hold up the others.
limit() { perl -e 'alarm shift; exec @ARGV' 60 "$@"; }
photo() {
  SIMCTL_CHILD_HARBOR_TAB=$2 SIMCTL_CHILD_HARBOR_OPEN=${3:-} SIMCTL_CHILD_HARBOR_TYPE=${4:-movie} SIMCTL_CHILD_HARBOR_QUERY=dune \
    limit xcrun simctl launch "$udid" $id >/dev/null
  sleep ${5:-9}
  # The first start of a fresh simulator can stay black for long.
  for try in 1 2 3 4 5 6; do
    limit xcrun simctl io "$udid" screenshot "$out/screen-$1.png" >/dev/null 2>&1
    limit sips -z 60 30 -s format bmp "$out/screen-$1.png" --out "$out/small.bmp" >/dev/null 2>&1
    # Rows run from the bottom up; the top seventh with the clock is left out.
    python3 -c 'import sys; d = open(sys.argv[1], "rb").read()[138:]; sys.exit(max(d[: len(d) * 6 // 7], default=0) < 60)' "$out/small.bmp" && break
    echo "$1 is still black, try $try"
    sleep 10
  done
  limit xcrun simctl terminate "$udid" $id
}
books=$(xcrun simctl get_app_container "$udid" $id data)/Documents/Books
mkdir -p "$books"
python3 "$(dirname "$0")/demo-book.py" "$books/Demo.epub"
for screen in home search live library more; do photo $screen $screen; done
for screen in manga books music calendar addons settings; do photo $screen more $screen; done
photo reader more reader movie 40
photo movie home tt1160419
photo show home tt0903747 series
export SIMCTL_CHILD_HARBOR_SCROLL=end
photo movie-end home tt1160419 movie 15
photo show-end home tt0903747 series 15
rm -f "$out/small.bmp"
exit 0
