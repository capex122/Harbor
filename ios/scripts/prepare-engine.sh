#!/bin/bash
# Fetches the packages into ./build. Xcode 26 gives up type-checking two expressions in one of AetherEngine's
# benchmark files (Xcode 27 does not), so they are spelled out here. The app does not use that file.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -resolvePackageDependencies -project Harbor.xcodeproj -scheme Harbor -derivedDataPath build > resolve.log 2>&1 || { tail -30 resolve.log; exit 1; }
file=build/SourcePackages/checkouts/AetherEngine/Sources/AetherEngine/Diagnostics/PerFrameBenchmark.swift
chmod u+w "$file"
python3 - "$file" <<'P'
import pathlib, re, sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
new = """        var nals: [[UInt8]] = [[35 << 1, 1, 0x50], sei]
        for i in 0 ..< 4 {
            var nal: [UInt8] = [19 << 1, 1]
            for n in 0 ..< sliceBytes / 4 {
                let low = UInt8(truncatingIfNeeded: n &* 7 &+ i)
                nal.append((0x11 &+ low) | 1)
            }
            nals.append(nal)
        }
        var out: [UInt8] = []
        for nal in nals {
            withUnsafeBytes(of: UInt32(nal.count).bigEndian) { out.append(contentsOf: $0) }
            out += nal
        }
        return out
    }
"""
text, count = re.subn(r"        let nals: \[\[UInt8\]\] = .*?\n        return nals\.flatMap \{.*?\n        \}\n    \}\n", lambda _: new, text, flags=re.S)
if count == 1:
    path.write_text(text)
print(f"engine: {count} function rewritten")
P
