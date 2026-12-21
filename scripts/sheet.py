#!/usr/bin/env python3
"""Contact sheets from a screen recording: consecutive frames side by side, to check animations frame by frame.

  scripts/sheet.py video.mp4 <from s> <to s> out.png [--cols 8] [--width 240] [--crop x:y:w:h] [--every 1] [--fps N]

Times are seconds into the video. --crop is in video pixels (before scaling). One PNG per sheet of
cols x rows frames (out.png, out-2.png, …). --every N takes every Nth frame of the recording in one
pass, which is quick, but the simulator's recorder writes frames in bursts with their times bunched
while the screen is moving, and a pass over such a stretch can skip most of it (the clock in the
frames then jumps). --fps N is the one to trust: N frames a second, each looked up by its own time."""
import argparse, subprocess, sys, os
a = argparse.ArgumentParser()
a.add_argument('video'); a.add_argument('t0', type=float); a.add_argument('t1', type=float); a.add_argument('out')
a.add_argument('--cols', type=int, default=8); a.add_argument('--rows', type=int, default=2)
a.add_argument('--width', type=int, default=240); a.add_argument('--crop'); a.add_argument('--every', type=int, default=1)
a.add_argument('--fps', type=float)
o = a.parse_args()
vf = []
if not o.fps and o.every > 1: vf.append(f"select='not(mod(n\\,{o.every}))'")
if o.crop:
    # The debug clock (top-left of the screen, see DebugHUD) is carried onto each cropped frame.
    x, y, w, h = o.crop.split(':')
    vf.append(f'split[m0][h0];[m0]crop={w}:{h}:{x}:{y}[m];[h0]crop=186:45:12:174[h];[m][h]overlay=0:0')
vf.append(f'scale={o.width}:-2')
tile = f'tile={o.cols}x{o.rows}:padding=4:color=0x303030'
base, ext = os.path.splitext(o.out)
ff = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y']
if o.fps:
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        for i in range(int((o.t1 - o.t0) * o.fps + 0.5)):
            subprocess.run(ff + ['-ss', f'{o.t0 + i / o.fps:.3f}', '-i', o.video, '-frames:v', '1', '-vf', ','.join(vf), f'{d}/{i:05d}.png'], check=True)
        subprocess.run(ff + ['-framerate', '1', '-i', f'{d}/%05d.png', '-vf', tile, '-vsync', '0', base + '-%d' + ext], check=True)
else:
    subprocess.run(ff + ['-ss', f'{o.t0:.3f}', '-to', f'{o.t1:.3f}', '-i', o.video, '-vf', ','.join(vf + [tile]), '-vsync', '0', base + '-%d' + ext], check=True)
n = len([f for f in os.listdir(os.path.dirname(base) or '.') if os.path.basename(f).startswith(os.path.basename(base) + '-')])
print(n, 'sheets')
