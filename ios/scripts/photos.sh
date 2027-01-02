#!/bin/bash
# Usage: photos.sh <simulator udid> <output folder> <screens|themes>. Photographs the installed app.
set -uo pipefail
udid=$1 out=$2 part=$3
id=app.harbor.ios
mkdir -p "$out"
# A simulator now and then stops answering; one missing picture must not hold up the others.
limit() { perl -e 'alarm shift; exec @ARGV' 60 "$@"; }
photo() {
  SIMCTL_CHILD_HARBOR_TAB=$2 SIMCTL_CHILD_HARBOR_OPEN=${3:-} SIMCTL_CHILD_HARBOR_TYPE=${4:-movie} SIMCTL_CHILD_HARBOR_QUERY=dune \
    SIMCTL_CHILD_HARBOR_PANEL=${6:-} SIMCTL_CHILD_HARBOR_MODE=${7:-} limit xcrun simctl launch "$udid" $id ${server[@]+"${server[@]}"} >/dev/null
  sleep ${5:-9}
  # The first start of a fresh simulator can stay black for long.
  for try in 1 2 3 4 5 6 7 8; do
    limit xcrun simctl io "$udid" screenshot "$out/screen-$1.png" >/dev/null 2>&1
    rm -f "$out/small.bmp"
    limit sips -z 60 30 -s format bmp "$out/screen-$1.png" --out "$out/small.bmp" >/dev/null 2>&1
    python3 "$(dirname "$0")/is-drawn.py" "$out/small.bmp" && break
    echo "$1 is still black, try $try"
    # What the app is waiting for tells a hang from a slow machine.
    if [ $try = 2 ]; then
      pid=$(pgrep -nf "Harbor.app/Harbor") && ps -o pid,stat,time,etime -p "$pid" && limit sample "$pid" 2 -file "$out/hang-$1.txt" >/dev/null 2>&1
      uptime
    fi
    sleep 10
  done
  limit xcrun simctl terminate "$udid" $id
}
books=$(xcrun simctl get_app_container "$udid" $id data)/Documents/Books
server=()
mkdir -p "$books"
python3 "$(dirname "$0")/demo-book.py" "$books/Demo.epub"
if [ "$part" = themes ]; then
  photo themes more themes movie 6
  for theme in minui minui-dark void aurora stremio kawaii nord crunchy forest royal dracula noir velvet; do
    export SIMCTL_CHILD_HARBOR_THEME=$theme
    photo $theme-home home "" movie 7
  done
  for theme in minui minui-dark kawaii crunchy; do
    export SIMCTL_CHILD_HARBOR_THEME=$theme
    photo $theme-movie home tt1160419 movie 7
    photo $theme-books more books movie 7
    photo $theme-book-title more book movie 9
    photo $theme-settings more settings movie 5
  done
  export SIMCTL_CHILD_HARBOR_THEME=minui
  photo minui-themes more themes movie 5
  photo minui-reader-settings more reader movie 9 settings
  photo minui-manga more manga movie 6
  rm -f "$out/small.bmp"
  exit 0
fi
python3 "$(dirname "$0")/demo-manga.py" 4567 &
demo=$!
trap 'kill $demo' EXIT
for screen in home search live library more; do photo $screen $screen; done
for screen in manga books music calendar addons settings; do photo $screen more $screen; done
photo reader more reader movie 30
photo reader-settings more reader movie 14 settings
photo reader-voices more reader movie 14 voices
photo reader-book more reader movie 14 "" book
photo book-title more book movie 20
server=(-suwayomi.base http://127.0.0.1:4567)
photo manga-home more manga movie 14
photo manga-title more manga-title movie 14
photo manga-reader more manga-reader movie 14
photo manga-reader-double more manga-reader movie 14 "" double
photo manga-settings more manga-reader movie 14 settings
server=()
photo sources home sources series 7
photo movie home tt1160419
photo show home tt0903747 series
export SIMCTL_CHILD_HARBOR_SCROLL=end
photo movie-end home tt1160419 movie 15
photo show-end home tt0903747 series 15
unset SIMCTL_CHILD_HARBOR_SCROLL
photo reader-notes more reader movie 14 notes
photo reader-highlights more reader movie 14 "" notes
for ms in 450 800 1130; do SIMCTL_CHILD_HARBOR_SPLASH=$ms photo splash-$ms home "" movie 5; done
# From here on a demo account is signed in, so these come last.
for screen in picker editor pin; do SIMCTL_CHILD_HARBOR_ACCOUNT=$screen photo profile-$screen home "" movie 8; done
export SIMCTL_CHILD_HARBOR_ACCOUNT=home
photo account-more more "" movie 7
photo account-settings more settings movie 7
photo account-music more music movie 10
photo account-manga-lists more manga-library movie 8 lists
photo account-manga-marks more manga-library movie 8 marks
photo account-songs more songs movie 8
rm -f "$out/small.bmp"
exit 0
