# The time zone (mynos-fskb)

2027-01-02. Before it every clock in MyNOS said UTC.

## The decision

1. **The system's clock stays UTC**: the kernel's, `Mynos.time`, files'
   dates, services' logs, limits by the day (llmd). A zone is for showing a
   time to a person, and for reading one typed.
2. **The machine's zone is `/etc/localtime`**, a compiled zone of the IANA's
   database, and its name is in `/etc/timezone`, as on Linux. So ported
   programs follow it with nothing done: musl's `localtime` and OCaml's
   `Unix.localtime` read that file when `TZ` is not set, and
   `TZ=America/New_York program` works, as musl looks in
   `/share/zoneinfo`. Without the file: UTC.
3. **The database is in the system**, not a package: `/share/zoneinfo` on the
   RAM disk, 598 zones, 350 KB. One source file (`third_party/tzdata`,
   110 KB) that `system/Makefile` compiles with `zic`. The RAM disk's table
   has room for 2000 files for it (1000 before), 72 KB more.
4. **timed sets it** (time/1's `set_zone`), for an administrator, not for
   another machine: the zone is the machine's, and `/etc` is not every
   user's to write. It writes only a zone that it can read.
   `date zone Europe/Rome` and the Time zone window, from Settings, ask it.
5. **Programs in OCaml show times through `Zone`** (libmynos): the same files
   read when asked, where `Unix.localtime` reads them once in a program's
   life. A shell, or the Clock, follows a zone changed meanwhile.
6. **displayd does not read a file**: its network thread asks timed every 5 s
   how far ahead of UTC the clock is now (`zone`), and the bar's clock adds
   it. So a changed zone, and summer time, show within 5 s. timed reads
   the file again each 30 s, in case somebody wrote it by hand.

## What is still UTC

- FAT's and exFAT's dates. FAT's are meant as local time without saying
  which; MyNOS writes and reads them as UTC (doc/decisions/ext2.md), so a
  camera's or Windows' files show hours that are off by the zone. To
  read them as local would move every date on a FAT system disk when
  the zone changes: it may be right for USB sticks only.
- Web pages' `Intl` (Ariadne): it says UTC; `Date` follows the zone.

## Tests

`tests/zone/compare.py`: module `Zone` against Python's, every zone, to the
second around each change of 2024-2040, and at 300 moments of 1902-2200.
`tests/zone/run.sh`: the whole system, started a minute before summer time in
Rome: the zone set, `date`, `ls -l`, C's `localtime`, the hour that is not there.
