#!/bin/bash
# Prepares a checkout on a build machine. Homebrew has no prebuilt packages for Intel Macs any more, so XcodeGen
# comes from its own release.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
curl -fsSL --retry 3 -o "$tmp/xcodegen.zip" https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  $tmp/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$tmp/xcodegen.zip" -d "$tmp"
"$tmp/xcodegen/bin/xcodegen"
bash scripts/prepare-engine.sh
