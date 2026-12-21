#!/bin/zsh
# Runs the app with its own main-thread sampler on (DMAPS_STACKS=1, see MainSampler.swift) and brings back
# what it caught. On the phone with DEV=<CoreDevice id> (the build scripts/device.sh installed, phone
# unlocked); otherwise in the simulator (the build in build/, installed here).
# Usage: scripts/stacks.sh <outdir> <seconds | Class/test> [DMAPS_X=… app settings]
#   scripts/stacks.sh /tmp/tour 24 DMAPS_SCREEN=tour DMAPS_DEMO=1     the app drives itself for 24 seconds
#   scripts/stacks.sh /tmp/hand 40                                     you use it for 40 seconds
#   scripts/stacks.sh /tmp/pins FlowUITests/testPins DMAPS_DEMO=1      a UI test taps through it
# Then: scripts/stacks.py <outdir>   (busy stretches)   and   scripts/stacks.py <outdir> --tree <from ms> <to ms>
set -e
OUT=$1; WHAT=$2; shift 2
cd "$(dirname $0)/.."
mkdir -p $OUT; rm -f $OUT/stacks.bin $OUT/stacks-images.txt $OUT/stacks.names.json $OUT/hitches.log
FILES=(hitches.log stacks.bin stacks-images.txt)
if [[ -n $DEV ]]; then
  if [[ $WHAT == */* ]]; then
    xcrun devicectl device info details --device $DEV --json-output $OUT/device.json > /dev/null
    HW=$(plutil -extract result.hardwareProperties.udid raw $OUT/device.json)
    RUN=(TEST_RUNNER_DMAPS_STACKS=1)
    for kv in "$@"; do RUN+=("TEST_RUNNER_$kv"); done
    env $RUN xcodebuild test -project DMaps.xcodeproj -scheme DMapsUITests -destination "id=$HW" -derivedDataPath build \
      -allowProvisioningUpdates "-only-testing:DMapsUITests/$WHAT" > $OUT/test.log 2>&1 || true
    grep -E "Test Case.*(passed|failed)|error:" $OUT/test.log | tail -5
  else
    JSON='{"DMAPS_HUD":"1","DMAPS_STACKS":"1"'
    for kv in "$@"; do JSON+=",\"${kv%%=*}\":\"${kv#*=}\""; done
    JSON+='}'
    xcrun devicectl device process launch --device $DEV --terminate-existing --environment-variables "$JSON" com.codalabs.dmaps | tail -1
    sleep $WHAT
  fi
  for f in $FILES; do
    xcrun devicectl device copy from --device $DEV --domain-type appDataContainer --domain-identifier com.codalabs.dmaps \
      --source Documents/$f --destination $OUT/$f > /dev/null
  done
else
  UDID=${SIM_UDID:-$(xcrun simctl list devices | grep -m1 "DMapsShots" | grep -oE "[0-9A-F-]{36}")}
  xcrun simctl boot $UDID 2>/dev/null || true
  if [[ $WHAT == */* ]]; then
    RUN=(TEST_RUNNER_DMAPS_STACKS=1)
    for kv in "$@"; do RUN+=("TEST_RUNNER_$kv"); done
    env $RUN xcodebuild test -project DMaps.xcodeproj -scheme DMapsUITests -destination "id=$UDID" -derivedDataPath build \
      "-only-testing:DMapsUITests/$WHAT" > $OUT/test.log 2>&1 || true
    grep -E "Test Case.*(passed|failed)|error:" $OUT/test.log | tail -5
    C=$(xcrun simctl get_app_container $UDID com.codalabs.dmaps data)
  else
    xcrun simctl install $UDID build/Build/Products/Debug-iphonesimulator/DMaps.app
    xcrun simctl terminate $UDID com.codalabs.dmaps 2>/dev/null || true
    C=$(xcrun simctl get_app_container $UDID com.codalabs.dmaps data)
    for f in $FILES; do rm -f "$C/Documents/$f"; done
    ENVS=(SIMCTL_CHILD_DMAPS_HUD=1 SIMCTL_CHILD_DMAPS_STACKS=1)
    for kv in "$@"; do ENVS+=("SIMCTL_CHILD_$kv"); done
    env $ENVS xcrun simctl launch $UDID com.codalabs.dmaps > /dev/null
    sleep $WHAT
  fi
  for f in $FILES; do cp "$C/Documents/$f" $OUT/$f; done
fi
ls -la $OUT/stacks.bin
