#!/bin/zsh
# Copyright (c) 2026 Radhakrishna Giduthuri
# SPDX-License-Identifier: MIT
# Targeted UI tests on the iPhone 16 Pro simulator with compact output.
# Usage: Scripts/uitest.sh testNamedCameraLifecycle [testPanZoomTiltAndNavigator ...]
# No arguments runs the whole suite (slow). Never targets a physical device.
# Uses the project signing (never CODE_SIGNING_ALLOWED=NO): the Keychain needs
# entitlements, and a differently signed install loses access to saved credentials.
set -u
cd "${0:A:h}/.."
OUT="${RTSPCAMS_OUT:-${TMPDIR:-/tmp}/RtspCams-uitest}"
DEVICE="${RTSPCAMS_SIMULATOR:-iPhone 16 Pro}"
mkdir -p "$OUT"
# A simulator UDID selects one device when several share a name.
if [[ "$DEVICE" =~ "^[0-9A-F]{8}-[0-9A-F-]{27}$" ]]; then dest="id=$DEVICE"; else dest="name=$DEVICE"; fi
only=()
for t in "$@"; do only+=("-only-testing:RtspCamsUITests/RtspCamsUITests/$t"); done
rm -rf "$OUT/Result.xcresult"
xcodebuild test -project RtspCams.xcodeproj -scheme RtspCams \
  -destination "platform=iOS Simulator,$dest" -derivedDataPath "$OUT/DerivedData" \
  -resultBundlePath "$OUT/Result.xcresult" "${only[@]}" >"$OUT/test.log" 2>&1
code=$?
grep -E "Test Case .*(passed|failed)|error: -\[|: error: |Executed [0-9]+ test|TEST (SUCCEEDED|FAILED)|BUILD FAILED" "$OUT/test.log" \
  | sed -E 's/^.*(Test Case)/\1/' | sort -u | head -40
echo "exit $code · full log: $OUT/test.log"
exit $code
