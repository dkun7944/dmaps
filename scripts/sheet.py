#!/usr/bin/env python3
"""Contact sheets from a screen recording: consecutive frames side by side, to check animations frame by frame.

  scripts/sheet.py video.mp4 <from s> <to s> out.png [--cols 8] [--width 240] [--crop x:y:w:h] [--every 1] [--fps N]

Times are seconds into the video. --crop is in video pixels (before scaling). One PNG per sheet of
cols x rows frames (out.png, out-2.png, …). --every N takes every Nth stored frame; --fps N takes N
frames a second instead.

The video is read from its start, not by seeking: the simulator's recorder writes frames in bursts
with their times bunched while the screen is moving, and a seek into such a stretch comes back with
frames missing or out of order (the clock in the frames then jumps, or runs backwards)."""
import argparse, subprocess, sys, os
a = argparse.ArgumentParser()
a.add_argument('video'); a.add_argument('t0', type=float); a.add_argument('t1', type=float); a.add_argument('out')
a.add_argument('--cols', type=int, default=8); a.add_argument('--rows', type=int, default=2)
a.add_argument('--width', type=int, default=240); a.add_argument('--crop'); a.add_argument('--every', type=int, default=1)
a.add_argument('--fps', type=float)
o = a.parse_args()
vf = [f'trim=start={o.t0:.3f}:end={o.t1:.3f}', 'setpts=PTS-STARTPTS']
if o.fps: vf.append(f'fps={o.fps}')
elif o.every > 1: vf.append(f"select='not(mod(n\\,{o.every}))'")
if o.crop:
    # The debug clock (top-left of the screen, see DebugHUD) is carried onto each cropped frame.
    x, y, w, h = o.crop.split(':')
    vf.append(f'split[m0][h0];[m0]crop={w}:{h}:{x}:{y}[m];[h0]crop=186:45:12:174[h];[m][h]overlay=0:0')
vf += [f'scale={o.width}:-2', f'tile={o.cols}x{o.rows}:padding=4:color=0x303030']
base, ext = os.path.splitext(o.out)
subprocess.run(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-i', o.video, '-vf', ','.join(vf), '-vsync', '0', base + '-%d' + ext], check=True)
n = len([f for f in os.listdir(os.path.dirname(base) or '.') if os.path.basename(f).startswith(os.path.basename(base) + '-')])
print(n, 'sheets')
