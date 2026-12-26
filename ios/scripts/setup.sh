#!/bin/bash
# Prepares a checkout on a build machine. Homebrew has no prebuilt packages for Intel Macs any more, so XcodeGen
# comes from its own release.
# "setup.sh test" also lets the engine use its hardware route on a Mac without a hardware decoder when the app runs
# with HARBOR_ROUTE=native, so the playback test covers the route iPhones take. Never used for the IPA.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
curl -fsSL --retry 3 -o "$tmp/xcodegen.zip" https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  $tmp/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$tmp/xcodegen.zip" -d "$tmp"
"$tmp/xcodegen/bin/xcodegen"
bash scripts/prepare-engine.sh
if [ "${1:-}" = test ]; then
  probe=build/SourcePackages/checkouts/AetherEngine/Sources/AetherEngine/Video/VTCapabilityProbe.swift
  chmod u+w "$probe"
  grep -q HARBOR_ROUTE "$probe" || sed -i '' 's/_RequireHardwareAcceleratedVideoDecoder: true,/_RequireHardwareAcceleratedVideoDecoder: ProcessInfo.processInfo.environment["HARBOR_ROUTE"] != "native",/' "$probe"
  grep -c HARBOR_ROUTE "$probe"
fi
