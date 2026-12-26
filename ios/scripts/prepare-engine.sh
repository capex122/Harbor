#!/bin/bash
# Fetches the packages into ./build and leaves AetherEngine's frame benchmark out of the build. Xcode 26 cannot
# compile that one file (Xcode 27 can), and only the engine's own command-line tool uses it.
set -euo pipefail
cd "$(dirname "$0")/.."
# The download sometimes hangs, so each try gets five minutes.
for try in 1 2 3; do
  perl -e 'alarm shift; exec @ARGV' 300 xcodebuild -resolvePackageDependencies -project Harbor.xcodeproj -scheme Harbor \
    -derivedDataPath build > resolve.log 2>&1 && break
  echo "Try $try to fetch the packages failed."
  tail -15 resolve.log
  [ "$try" = 3 ] && exit 1
done
file=build/SourcePackages/checkouts/AetherEngine/Sources/AetherEngine/Diagnostics/PerFrameBenchmark.swift
test -f "$file"
note="// Left out by Harbor, see ios/scripts/prepare-engine.sh"
# A cached build stays valid only if the file is not written again.
if [ "$(cat "$file")" != "$note" ]; then
  chmod u+w "$file"
  echo "$note" > "$file"
fi
