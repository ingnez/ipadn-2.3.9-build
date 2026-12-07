#!/usr/bin/env bash
# Runs a whole test bundle on a fresh simulator and fails when any test fails.
#   scripts/ci_run_tests.sh unit|ui [extra xcodebuild args, e.g. -skip-testing:...]
# Expects `xcodebuild build-for-testing ... -derivedDataPath build/DerivedDataTests`
# to have run. Writes build/<kind>-test.log, build/<kind>.xcresult and
# build/<kind>-failures.txt (one failing test per line, empty when green).
set -uo pipefail
kind=${1:?unit or ui}; shift
case "$kind" in
  unit) bundle=iPadnTests ;;
  ui) bundle=iPadnUITests ;;
  *) echo "unknown kind $kind"; exit 2 ;;
esac
[ -d build/DerivedDataTests ] || { echo "no test build"; exit 1; }
RUNTIME=$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS-[0-9-]*' | tail -1)
TYPE=$(xcrun simctl list devicetypes | grep -o 'com.apple.CoreSimulator.SimDeviceType.iPhone-1[0-9]-Pro' | tail -1)
[ -n "$TYPE" ] || TYPE=$(xcrun simctl list devicetypes | grep -o 'com.apple.CoreSimulator.SimDeviceType.iPhone-1[0-9]' | tail -1)
UDID=$(xcrun simctl create "iPadn-$kind" "$TYPE" "$RUNTIME")
echo "simulator $UDID ($TYPE, $RUNTIME)"
rm -rf "build/$kind.xcresult"
xcodebuild test-without-building -project iPadn.xcodeproj -scheme iPadn \
  -destination "id=$UDID" -derivedDataPath build/DerivedDataTests \
  -resultBundlePath "build/$kind.xcresult" -parallel-testing-enabled NO \
  -only-testing:"$bundle" "$@" > "build/$kind-test.log" 2>&1
status=$?
grep -E "Test Case .*failed|error: -\[" "build/$kind-test.log" | head -200
grep -oE "Test Case '-\[[A-Za-z0-9_.]+ [A-Za-z0-9_]+\]' failed" "build/$kind-test.log" \
  | sed -E "s/Test Case '-\[([A-Za-z0-9_.]+) ([A-Za-z0-9_]+)\]' failed/\1\/\2/" | sort -u > "build/$kind-failures.txt"
passed=$(grep -cE "Test Case .* passed" "build/$kind-test.log")
failed=$(grep -cE "Test Case .* failed" "build/$kind-test.log")
skipped=$(grep -cE "Test Case .* skipped" "build/$kind-test.log")
echo "== $kind summary: passed=$passed failed=$failed skipped=$skipped xcodebuild_status=$status"
grep -E "Executed [0-9]+ test|\*\* TEST" "build/$kind-test.log" | tail -6
echo "== distinct failing tests ($(wc -l < "build/$kind-failures.txt")):"
cat "build/$kind-failures.txt"
tail -8 "build/$kind-test.log"
if [ "$kind" = ui ]; then
  # Screenshots and debug text of failed tests (and of the largest-text
  # confirmation flow) for the artefact; recordings are left out.
  python3 scripts/ci_export_attachments.py "build/$kind.xcresult" build/ui-shots \
    --failures "build/$kind-failures.txt" --keep testCompactNoticeAndAccessibleConfirmation || true
fi
xcrun simctl delete "$UDID" || true
exit "$status"
