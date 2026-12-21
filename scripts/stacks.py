#!/usr/bin/env python3
"""Reads what the app's own sampler caught of the main thread (DMAPS_STACKS=1: see MainSampler.swift).

  stacks.py <dir>                      where the main thread was busy, 12 ms or more at a stretch
  stacks.py <dir> --min 30             ... 30 ms or more
  stacks.py <dir> --tree 5400 5600     what it was doing between those times, as a call tree
  stacks.py <dir> --tree 5400 5600 --pct 2      ... down to branches of 2% (default 3)

<dir> holds stacks.bin and stacks-images.txt out of the app's Documents (and hitches.log, whose marks
are shown beside the stretches). Times are the hitch log's: milliseconds since launch.
"Busy" is anything but waiting in the run loop for something to do: running, or held up waiting on
someone else (which a CPU profile doesn't show).

Names come from `atos`. A simulator's libraries are files on this Mac. The phone's are in Xcode's
"iOS DeviceSupport" folder for its iOS build, and the app's own in the build folder (--app to say where).
"""
import argparse, collections, glob, json, os, re, struct, subprocess, sys

ap = argparse.ArgumentParser(add_help=True)
ap.add_argument('dir')
ap.add_argument('--min', type=float, default=12)
ap.add_argument('--tree', nargs=2, type=float, metavar=('FROM_MS', 'TO_MS'))
ap.add_argument('--pct', type=float, default=3)
ap.add_argument('--app', default=None, help='the built DMaps.app whose code ran (default: build/dev, the phone build)')
ap.add_argument('--all', action='store_true', help='every frame of the tree, also those that only pass on to one callee')
a = ap.parse_args()

here = os.path.dirname(os.path.abspath(__file__))

# --- what was loaded where
images, os_line = [], ''
for line in open(os.path.join(a.dir, 'stacks-images.txt')):
    if line.startswith('os '):
        os_line = line[3:].strip(); continue
    start, size, path = line.rstrip('\n').split(' ', 2)
    images.append((int(start, 16), int(size, 16) or 1 << 24, path))
images.sort()
simulator = any('/CoreSimulator/' in p for _, _, p in images)

def on_mac(path):
    """The file on this Mac that holds the names for a library the app had loaded."""
    if '.app/' in path:
        if simulator and os.path.exists(path): return path
        app = a.app or os.path.join(here, '..', 'build/dev/Build/Products/Debug-iphoneos/DMaps.app')
        f = os.path.join(app, path.split('.app/', 1)[1])
        return f if os.path.exists(f) else None
    if simulator: return path if os.path.exists(path) else None
    build = re.search(r'Build (\w+)', os_line)
    for d in sorted(glob.glob(os.path.expanduser('~/Library/Developer/Xcode/iOS DeviceSupport/*')), reverse=True):
        if build and '(%s)' % build.group(1) not in d: continue
        f = os.path.join(d, 'Symbols', path.lstrip('/'))
        if os.path.exists(f): return f
    return None

def image_of(addr):
    lo, hi = 0, len(images)
    while lo < hi:
        mid = (lo + hi) // 2
        if images[mid][0] <= addr: lo = mid + 1
        else: hi = mid
    if lo == 0: return None
    s, size, p = images[lo - 1]
    return (s, p) if addr < s + size else None

# --- the samples
raw = open(os.path.join(a.dir, 'stacks.bin'), 'rb').read()
words = struct.unpack('<%dQ' % (len(raw) // 8), raw[:len(raw) // 8 * 8])
samples, i = [], 0
while i + 1 < len(words):
    t, n = words[i], words[i + 1]
    if i + 2 + n > len(words): break
    # The first is where it was; the rest are where it would return to (one back is inside the call).
    stack = [words[i + 2] & 0xffffffffffff] + [(w & 0xffffffffffff) - 1 for w in words[i + 3:i + 2 + n]]
    samples.append((t / 1000.0, stack))
    i += 2 + n
if not samples: sys.exit('no samples')

# --- names
cache_path = os.path.join(a.dir, 'stacks.names.json')
names = json.load(open(cache_path)) if os.path.exists(cache_path) else {}
want = collections.defaultdict(set)
for _, st in samples:
    for addr in st:
        if str(addr) in names: continue
        im = image_of(addr)
        if im: want[im].add(addr)
        else: names[str(addr)] = ['?', '?']
for (start, path), addrs in want.items():
    short = os.path.basename(path)
    f = on_mac(path)
    addrs = sorted(addrs)
    out = []
    if f:
        r = subprocess.run(['atos', '-o', f, '-l', hex(start)] + [hex(x) for x in addrs], capture_output=True, text=True)
        out = r.stdout.splitlines()
    for k, addr in enumerate(addrs):
        name = out[k].strip() if k < len(out) else ''
        name = re.sub(r' \(in [^)]*\)( \(.*\))?( \+ \d+)?$', '', name)
        if not name or name.startswith('0x'): name = '%s+0x%x' % (short, addr - start)
        names[str(addr)] = [name, short]
json.dump(names, open(cache_path, 'w'))

APP = {os.path.basename(p) for _, _, p in images if '.app/' in p}
def named(st): return [names[str(x)] for x in st]

def idle(st):
    """Waiting in the run loop for the next thing to do."""
    top = [n for n, _ in named(st[:8])]
    return any(n in ('__CFRunLoopServiceMachPort',) for n in top) and top[0].startswith(('mach_msg', 'libsystem_kernel'))

times = [t for t, _ in samples]
gaps = sorted(b - c for b, c in zip(times[1:], times))
period = gaps[len(gaps) // 2]
busy = [(t, st) for t, st in samples if not idle(st)]

marks = []
hl = os.path.join(a.dir, 'hitches.log')
if os.path.exists(hl):
    for line in open(hl):
        m = re.match(r'(\d+) (.*)', line.strip())
        if m: marks.append((float(m.group(1)), m.group(2)))

def app_leaf(st):
    for name, img in named(st):
        if img in APP and not name.startswith(('thunk', '@objc', 'partial apply', 'closure', 'implicit closure')): return name
    for name, img in named(st):
        if img in APP: return name
    return ''

if not a.tree:
    print('%d samples over %.1f s, one every %.2f ms; %d of them busy' % (len(samples), (times[-1] - times[0]) / 1000, period, len(busy)))
    runs, cur = [], []
    for t, st in busy:
        if cur and t - cur[-1][0] > max(3.0, period * 2.5): runs.append(cur); cur = []
        cur.append((t, st))
    if cur: runs.append(cur)
    for run in runs:
        t0, t1 = run[0][0], run[-1][0] + period
        if t1 - t0 < a.min: continue
        inside = collections.Counter(app_leaf(st) for _, st in run)
        inside.pop('', None)
        what = ', '.join('%s %d%%' % (n[:60], 100 * c / len(run)) for n, c in inside.most_common(2))
        near = '; '.join(text for mt, text in marks if t0 - 40 <= mt <= t1 + 20 and 'hitch' not in text and 'touch' not in text)
        print('  %8.0f  busy %4.0f ms   %s%s' % (t0, t1 - t0, what, ('   [' + near + ']') if near else ''))
    sys.exit(0)

t0, t1 = a.tree
sel = [st for t, st in samples if t0 <= t < t1]
act = [st for st in sel if not idle(st)]
print('%d samples in %.0f..%.0f ms (%.0f ms), %d busy (about %.0f ms)' % (len(sel), t0, t1, t1 - t0, len(act), len(act) * period))
root = {}
for st in act:
    node = root
    for name, img in reversed(named(st)):
        key = (name, img)
        if key not in node: node[key] = [0, {}]
        node[key][0] += 1
        node = node[key][1]
floor = max(1, len(act) * a.pct / 100)
def show(node, depth):
    for (name, img), (count, kids) in sorted(node.items(), key=lambda kv: -kv[1][0]):
        if count < floor: continue
        # A system frame that only passes everything on to one callee says little: left out (--all keeps it).
        big = [c for c, _ in kids.values() if c >= floor]
        passing = len(big) == 1 and big[0] >= count * 0.9 and img not in APP
        if passing and not a.all:
            show(kids, depth)
            continue
        print('%s%s %4.0f  %s  [%s]' % ('  ' * min(depth, 40), 'APP' if img in APP else '   ', count * period, name[:120], img))
        show(kids, depth + 1)
show(root, 0)
