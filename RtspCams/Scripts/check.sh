#!/bin/zsh
# Copyright (c) 2026 Radhakrishna Giduthuri
# SPDX-License-Identifier: MIT
# Fast local checks with compact output: geometry, then an unsigned simulator build.
# Usage: Scripts/check.sh [--no-build]
set -u
cd "${0:A:h}/.."
OUT="${RTSPCAMS_OUT:-${TMPDIR:-/tmp}/RtspCams-checks}"
mkdir -p "$OUT"
rc=0
python3 Check.py || rc=1
# The notices reproduce the VLC build script (LGPL source requirement): keep them identical.
python3 -c 'import sys; n=open("Licenses/THIRD-PARTY-NOTICES.txt").read(); s=open("Scripts/build-mobilevlckit.sh").read()
b, e = "--- BEGIN build-mobilevlckit.sh ---\n", "--- END build-mobilevlckit.sh ---"
sys.exit(0 if b in n and n.split(b, 1)[1].split(e, 1)[0] == s else "Notices Part 4 differs from Scripts/build-mobilevlckit.sh")' || rc=1
if swiftc -module-cache-path "$OUT/module-cache" RtspCams/ViewportGeometry.swift \
    RtspCams/StreamAddress.swift RtspCams/ConnectionPolicy.swift \
    RtspCams/CameraConfiguration.swift RtspCams/CaptureMetadata.swift RtspCams/TestHooks.swift \
    Tests/StoreChecks.swift Tests/ViewportChecks.swift -o "$OUT/viewport-checks" 2>"$OUT/swiftc.log"; then
  "$OUT/viewport-checks" || rc=1
else
  echo "Viewport checks failed to compile:"; grep -m 20 "error:" "$OUT/swiftc.log"; rc=1
fi
if [[ "${1:-}" != "--no-build" ]]; then
  test -d Vendor/MobileVLCKit-binary/MobileVLCKit.xcframework || { echo "MobileVLCKit missing: see README.md"; exit 1; }
  xcodebuild -project RtspCams.xcodeproj -scheme RtspCams -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$OUT/DerivedData" CODE_SIGNING_ALLOWED=NO build >"$OUT/build.log" 2>&1
  grep -E "(error|warning): " "$OUT/build.log" | grep -v "not stripping binary\|AppIntents" | sort -u | head -30
  if grep -q "BUILD SUCCEEDED" "$OUT/build.log"; then echo "BUILD SUCCEEDED"; else echo "BUILD FAILED (log: $OUT/build.log)"; rc=1; fi
fi
exit $rc
