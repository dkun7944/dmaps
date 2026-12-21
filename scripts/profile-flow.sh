#!/bin/zsh
# Time Profiler trace of the app while a UI test drives it (simulator).
# Usage: scripts/profile-flow.sh <test, e.g. FlowUITests/testSearchFlow> <outdir> [seconds=45] [DMAPS_X=… more app settings]
# Leaves <outdir>/tp.trace, tp.xml (the time-profile table), hitches.log and test.log.
set -e
TEST=$1; OUT=$2; SECS=${3:-45}; shift 2; [[ $# -gt 0 ]] && shift
UDID=${SIM_UDID:-$(xcrun simctl list devices | grep -m1 "DMapsShots" | grep -oE "[0-9A-F-]{36}")}
cd "$(dirname $0)/.."
mkdir -p $OUT; rm -rf $OUT/tp.trace $OUT/tp.xml
xcrun simctl boot $UDID 2>/dev/null || true
xcrun simctl terminate $UDID com.codalabs.dmaps 2>/dev/null || true
ENVS=(TEST_RUNNER_DMAPS_DEMO=${DMAPS_DEMO:-0})
for kv in "$@"; do ENVS+=("TEST_RUNNER_$kv"); done
env $ENVS xcodebuild test -project DMaps.xcodeproj -scheme DMapsUITests -destination "id=$UDID" -derivedDataPath build \
  -only-testing:DMapsUITests/$TEST > $OUT/test.log 2>&1 &
RUN=$!
PID=""
for i in {1..600}; do
  PID=$(xcrun simctl spawn $UDID launchctl list 2>/dev/null | grep 'UIKitApplication:com.codalabs.dmaps\[' | awk '{print $1}' | head -1)
  [[ -n "$PID" && "$PID" != "-" ]] && break
  sleep 0.2
done
echo "app pid $PID"
xcrun xctrace record --template 'Time Profiler' --device $UDID --attach $PID --time-limit ${SECS}s --output $OUT/tp.trace > $OUT/xctrace.log 2>&1 || true
wait $RUN 2>/dev/null || true
C=$(xcrun simctl get_app_container $UDID com.codalabs.dmaps data)
cp "$C/Documents/hitches.log" $OUT/hitches.log 2>/dev/null || true
xcrun xctrace export --input $OUT/tp.trace --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > $OUT/tp.xml 2>> $OUT/xctrace.log || true
grep -E "error:|passed|failed" $OUT/test.log | head -5
ls -la $OUT/tp.xml
