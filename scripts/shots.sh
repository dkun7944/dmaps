#!/bin/zsh
# Build and screenshot screens in a simulator on sample data.
# Usage: scripts/shots.sh <outdir> [dark|light] screen...   (screens: map results:coffee place:pizza photos:coffee saved)
set -e
OUT=$1; MODE=${2:-dark}; shift 2
UDID=${SIM_UDID:-$(xcrun simctl list devices | grep -m1 "DMapsShots" | grep -oE "[0-9A-F-]{36}" || true)}
if [ -z "$UDID" ]; then UDID=$(xcrun simctl create DMapsShots "iPhone 17 Pro"); fi
cd "$(dirname $0)/.."
xcodegen generate -q
# Stop on a failed build, rather than screenshotting the last good one.
if ! LOG=$(xcodebuild -project DMaps.xcodeproj -scheme DMaps -destination "id=$UDID" -derivedDataPath build -quiet build 2>&1); then
  echo "$LOG" | grep -E "error" ; exit 1
fi
xcrun simctl boot $UDID 2>/dev/null || true
xcrun simctl ui $UDID appearance $MODE
xcrun simctl location $UDID set 40.7268,-73.9840 2>/dev/null || true
xcrun simctl uninstall $UDID com.codalabs.dmaps 2>/dev/null || true
xcrun simctl install $UDID build/Build/Products/Debug-iphonesimulator/DMaps.app
xcrun simctl privacy $UDID grant location com.codalabs.dmaps 2>/dev/null || true
mkdir -p $OUT
for s in "$@"; do
  xcrun simctl terminate $UDID com.codalabs.dmaps 2>/dev/null || true
  SIMCTL_CHILD_DMAPS_DEMO=${DMAPS_DEMO:-1} SIMCTL_CHILD_DMAPS_PROBE=${DMAPS_PROBE:-0} SIMCTL_CHILD_DMAPS_NATIVE=${DMAPS_NATIVE:-0} SIMCTL_CHILD_DMAPS_SCREEN=$s xcrun simctl launch $UDID com.codalabs.dmaps >/dev/null
  sleep ${WAIT:-5}
  xcrun simctl io $UDID screenshot "$OUT/${MODE}-${s//:/_}.png" >/dev/null 2>&1
done
