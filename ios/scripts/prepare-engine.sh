#!/bin/bash
# Fetches the packages into ./build and leaves AetherEngine's frame benchmark out of the build. Xcode 26 cannot
# compile that one file (Xcode 27 can), and only the engine's own command-line tool uses it.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -resolvePackageDependencies -project Harbor.xcodeproj -scheme Harbor -derivedDataPath build > resolve.log 2>&1 || { tail -30 resolve.log; exit 1; }
file=build/SourcePackages/checkouts/AetherEngine/Sources/AetherEngine/Diagnostics/PerFrameBenchmark.swift
test -f "$file"
chmod u+w "$file"
echo "// Left out by Harbor, see ios/scripts/prepare-engine.sh" > "$file"
