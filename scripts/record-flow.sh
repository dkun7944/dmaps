#!/bin/zsh
# Records the simulator's screen while a UI test drives the app with real touches.
# Usage: scripts/record-flow.sh <test, e.g. FlowUITests/testSearchFlow> <outdir> [DMAPS_X=… more app settings]
# Leaves <outdir>/flow.mp4, hitches.log (the app's frame clock, touches and missed refreshes) and test.log.
set -e
TEST=$1; OUT=$2; shift 2
UDID=${SIM_UDID:-$(xcrun simctl list devices | grep -m1 "DMapsShots" | grep -oE "[0-9A-F-]{36}")}
cd "$(dirname $0)/.."
mkdir -p $OUT; rm -f $OUT/flow.mp4
xcrun simctl boot $UDID 2>/dev/null || true
ENVS=(TEST_RUNNER_DMAPS_DEMO=${DMAPS_DEMO:-0})
for kv in "$@"; do ENVS+=("TEST_RUNNER_$kv"); done
xcrun simctl io $UDID recordVideo --codec h264 --force $OUT/flow.mp4 > $OUT/record.log 2>&1 &
REC=$!
sleep 1.5
env $ENVS xcodebuild test -project DMaps.xcodeproj -scheme DMapsUITests -destination "id=$UDID" -derivedDataPath build \
  -only-testing:DMapsUITests/$TEST > $OUT/test.log 2>&1 || true
sleep 1
kill -INT $REC; wait $REC 2>/dev/null || true
C=$(xcrun simctl get_app_container $UDID com.codalabs.dmaps data)
cp "$C/Documents/hitches.log" $OUT/hitches.log 2>/dev/null || true
grep -E "error:|passed|failed" $OUT/test.log | head -5
ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate,avg_frame_rate,nb_frames,duration -of default=nw=1 $OUT/flow.mp4
