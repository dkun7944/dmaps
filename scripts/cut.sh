#!/bin/zsh
# Contact sheets for a span of a recording, by the app's own clock (the yellow number in the frames).
# Usage: scripts/cut.sh <dir with flow.mp4> <offset: video seconds at app clock 0> <name> <from ms> <to ms> [sheet.py options]
#        scripts/cut.sh <dir with flow.mp4> clock [video seconds=20]
# The second form writes <dir>/clock.png, the app's clock as it reads at the first frame from that
# point of the video on, and says when that frame is: the offset is that time minus the reading.
# Read it near the stretch you want: the offset is not the same all the way through a recording (in
# one it moved by almost a second between 6 and 15 seconds in). The clock in the frames is the
# truth; check it on the sheet.
D=$1
if [[ $2 == clock ]]; then
  T=${3:-20}
  # The first frame at or after that point (a still screen stores no frames), and when it really is.
  AT=$(ffmpeg -hide_banner -y -i $D/flow.mp4 -vf "trim=start=${T}:end=$((T + 3)),showinfo,crop=186:45:12:174,scale=372:-1" -frames:v 1 $D/clock.png 2>&1 \
    | grep -m1 -oE "pts_time:[0-9.]+" | cut -d: -f2)
  echo "$D/clock.png is the clock at video second $AT"
  exit
fi
OFF=$2; NAME=$3; A=$4; B=$5; shift 5
T0=$(python3 -c "print($OFF + $A/1000)"); T1=$(python3 -c "print($OFF + $B/1000)")
rm -f $D/$NAME-*.png(N)
"$(dirname $0)/sheet.py" $D/flow.mp4 $T0 $T1 $D/$NAME.png "$@" 2>/dev/null
