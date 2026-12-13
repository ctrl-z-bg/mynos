# Decision: timed, the time from the network

- **Issues:** mynos-e451, mynos-btq.8.6 (the Pi's time), after mynos-rver
  (the kernel's clock)
- **Date:** 2026-12-07
- **Status:** asked by the owner (2026-12-07: "getting the time from the
  network when available, too! I want that"); implemented.

## MyNOS's principles here

- **The kernel keeps the mechanism**: one native call, `setTime` (45), that
  says what the wall clock is now, for a process with the io privilege.
- **The policy is a service's**, `timed`: whom to ask, when, what to
  believe. It describes itself (time/1, module `Timed`); reading the time
  needs no service, as before.

## The question

A Raspberry Pi 4 has no real-time clock. MyNOS's clock starts there, at
each boot, at the last commit its kernel was built from: hours or weeks
behind. A Pi 5 has one (in its power chip, kept by a battery when
unplugged), behind its firmware.
Certificates, cookies, files' dates and WireGuard's handshakes (a peer
refuses one older than the last it saw) need better. A PC has a clock,
which drifts, and may be set wrong.

## The choices

1. **SNTP (RFC 4330), from UDP**, not an HTTP server's `Date`: NTP says the
   time to milliseconds, and its servers are there for it.
2. **When**: on a Pi as soon as there is an address; on a PC, which read
   its clock at boot, a minute later (a machine started for a test asks
   nobody). Then each hour. After a failure, sooner: 8 s, then twice as
   late each time, up to 17 minutes.
3. **Whom**: `/disk/ntp`, a server a line; without it three names of
   pool.ntp.org; the word `off`, and nobody is asked.
4. **What to believe.** NTP has no signature. The question carries 64
   random bits in place of our time, and an answer without them, or from
   another address, is not one: a forger must see the question. The
   servers that agree with the middle answer count (within a second), so
   one that is wrong alone does not, and of them the quickest: an answer
   may be off by half its round trip. Once the clock is set, a jump of more
   than 1000 s needs two servers that agree; before, the first answer is
   better than the date of a commit. No time before 2026-12-01.
5. **The clock jumps** (if it is off by more than 0.1 s, and by more than
   the answer may be), it is not slowed or hurried. Only CLOCK_REALTIME: sleeps, timeouts and the time since boot
   do not move.
6. **A Pi 5's real-time clock** (mynos-lm9z.13): pistatd reads and
   writes it through the firmware (tags 0x00030087 and 0x00038087,
   register 0, as Linux's rtc-rpi), timed decides. At boot timed takes its
   time if it is later than the clock's (without a battery it starts
   again from 1970 when unplugged), unless NTP was quicker. After each
   NTP answer timed asks pistatd to save the clock into it; pistatd saves
   its own clock, never a number given, so any program may ask.
7. **`date`** in sh: the time; `date status`, whose it is; `date sync`, ask
   now (time/1, which any program may call, once each 15 s at most).

## What it does not do

- Time zones: the clock, `date` and the graphical session's bar are UTC.
- Set a PC's own clock: it is read at boot only (a Pi 5's is set).
- Authenticated time (NTS, RFC 8915).

## Before MyNOS is given to many people

The NTP Pool asks the makers of systems that use it by default to have a
zone of their own (`0.NAME.pool.ntp.org`), free, on request. MyNOS has
none yet.
