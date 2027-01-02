#!/usr/bin/env python3
"""compare.py ZONES PROGRAM: every zone of the folder, by module Zone (host.ml)
and by Python's zoneinfo: the same dates, offsets and names, around each
change of 2024-2040 (to the second) and at 300 moments of 1902-2200."""
import datetime, os, random, subprocess, sys, zoneinfo
top, program = os.path.abspath(sys.argv[1]), sys.argv[2]
zoneinfo.reset_tzpath([top])
names = sorted(os.path.relpath(os.path.join(d, f), top) for d, _, fs in os.walk(top) for f in fs)
random.seed(1)
utc = datetime.timezone.utc
start = datetime.datetime(1970, 1, 1, tzinfo=utc)
def at(t): return start + datetime.timedelta(seconds=t)
times = [random.randrange(-2145916800, 7258118400) for _ in range(300)]
def changes(z):
    out, t, last = [], 1704067200, None
    while t < 2240524800:
        o = at(t).astimezone(z).utcoffset()
        if last is not None and o != last:
            lo, hi = t - 86400, t
            while hi - lo > 1:
                m = (lo + hi) // 2
                if at(m).astimezone(z).utcoffset() == last: lo = m
                else: hi = m
            out += [hi - 1, hi]
        last, t = o, t + 86400
    return out
bad = total = twice = 0
# zones of the same changes together
groups = {}
for n in names: groups.setdefault(tuple(changes(zoneinfo.ZoneInfo(n))), []).append(n)
for extra, members in groups.items():
    out = subprocess.run([program] + [str(t) for t in times + list(extra)], input="\n".join(members) + "\n",
                         capture_output=True, text=True, check=True, env={"ZONES": top}).stdout.splitlines()
    for line in out:
        name, t, day, clock, wd, off, short, back = line.split(" ")
        d = at(int(t)).astimezone(zoneinfo.ZoneInfo(name)); total += 1
        want = (d.strftime("%Y-%m-%d").rjust(10, "0"), d.strftime("%H:%M:%S"), str(d.isoweekday() % 7),
                str(int(d.utcoffset().total_seconds())), d.tzname())
        if (day, clock, wd, off, short) != want:
            bad += 1
            if bad < 20: print("different:", line, want)
        if back != "0": twice += 1
print(f"{len(names)} zones, {total} moments, {bad} different; {twice} came back as another (hours that come twice)")
sys.exit(1 if bad or total < 100000 or twice > total / 50 else 0)
