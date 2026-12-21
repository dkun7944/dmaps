#!/bin/zsh
# Contact sheets for a span of a recording, by the app's own clock (the yellow number in the frames).
# Usage: scripts/cut.sh <dir with flow.mp4> <offset: video seconds at app clock 0> <name> <from ms> <to ms> [sheet.py options]
D=$1; OFF=$2; NAME=$3; A=$4; B=$5; shift 5
T0=$(python3 -c "print($OFF + $A/1000)"); T1=$(python3 -c "print($OFF + $B/1000)")
rm -f $D/$NAME-*.png
"$(dirname $0)/sheet.py" $D/flow.mp4 $T0 $T1 $D/$NAME.png "$@" 2>/dev/null
