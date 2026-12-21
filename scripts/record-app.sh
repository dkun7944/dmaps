#!/bin/zsh
# Records the simulator's screen while the app runs on its own (a DMAPS_SCREEN script such as roam or tour).
# Usage: scripts/record-app.sh <outdir> <seconds> [DMAPS_X=… app settings]   (--cold first: forget Apple's places)
# Leaves <outdir>/flow.mp4, hitches.log (the app's frame clock, marks and missed refreshes) and apple.log.
set -e
COLD=0; if [[ $1 == --cold ]]; then COLD=1; shift; fi
OUT=$1; SECS=$2; shift 2
UDID=${SIM_UDID:-$(xcrun simctl list devices | grep -m1 "DMapsShots" | grep -oE "[0-9A-F-]{36}")}
cd "$(dirname $0)/.."
mkdir -p $OUT; rm -f $OUT/flow.mp4 $OUT/apple.log $OUT/hitches.log
xcrun simctl boot $UDID 2>/dev/null || true
xcrun simctl install $UDID build/Build/Products/Debug-iphonesimulator/DMaps.app
xcrun simctl terminate $UDID com.codalabs.dmaps 2>/dev/null || true
C=$(xcrun simctl get_app_container $UDID com.codalabs.dmaps data)
rm -f "$C/Documents/apple.log" "$C/Documents/hitches.log"
if [[ $COLD == 1 ]]; then rm -f "$C"/Library/Caches/apple-places*.json; fi
xcrun simctl io $UDID recordVideo --codec h264 --force $OUT/flow.mp4 > $OUT/record.log 2>&1 &
REC=$!
sleep 1.5
ENVS=(SIMCTL_CHILD_DMAPS_HUD=1 SIMCTL_CHILD_DMAPS_APPLELOG=1)
for kv in "$@"; do ENVS+=("SIMCTL_CHILD_$kv"); done
env $ENVS xcrun simctl launch $UDID com.codalabs.dmaps > /dev/null
sleep $SECS
kill -INT $REC; wait $REC 2>/dev/null || true
cp "$C/Documents/hitches.log" $OUT/hitches.log 2>/dev/null || true
cp "$C/Documents/apple.log" $OUT/apple.log 2>/dev/null || true
ffprobe -v error -select_streams v:0 -show_entries stream=avg_frame_rate,nb_frames,duration -of default=nw=1 $OUT/flow.mp4
