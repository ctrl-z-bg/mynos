# Decision: QEMU on MyNOS

- **Issue:** mynos-2hbb
- **Date:** 2026-12-22
- **Status:** asked for by the owner (2026-12-22); done, a native package
  (`ports/qemu`).

## The choices

1. **QEMU 11.2.0, 64-bit hosts only** (x86-64, AArch64): the owner's word;
   QEMU itself no longer supports 32-bit hosts.
2. **TCG only, one target, `x86_64-softmmu`**: it runs 32-bit PCs too. No
   KVM: the kernel has no hypervisor.
3. **What was missing went into libmynos**, not into QEMU's patch, where
   other programs can use it: eventfd, dup, pread/pwrite and their vectors,
   readv/writev, fsync, ftruncate (longer only), fcntl on files,
   non-blocking connect. No kernel change. An eventfd is of one process, a
   counter and a condition variable; poll waits on it, and asks netd about
   the sockets beside it every 1 to 8 ms.
4. **MyNOS's own display and sound** (`ports/qemu/src`), on display/1 and
   soundd's shared ring, rather than SDL: QEMU wants SDL 2, MyNOS has 1.2.
5. **The patch to QEMU** only leaves out what MyNOS lacks: inotify, and a
   memfd for the screen, which nobody shares: ordinary memory instead. (Not
   for want of a memfd, since 2026-12-23: measured in an emulated x86-64,
   the first drawing of 1920x1080 took 379 ms through pagerd and 21 ms in
   ordinary memory, the next ones 2.1 and 2.0; and its 8 MB would be there
   twice, in tmpfs and in pagerd, whose budget for all is 8 MB.) Since 2026-12-23 ucontext, signalfd, epoll, file
   locks (two guests on one disk are refused) and truncation are
   libmynos's (posix.md, mynos-og8d): on a MyNOS whose file
   services do not know fs/1's lock (index 2.1 serves those too, and pkg
   cannot tell them apart) the patch lets QEMU go on without locks; without
   its truncate, making an image shorter is refused.
6. **The network is libslirp**, with netd's DNS server: TCP and UDP through
   MyNOS's sockets, no privileges, nothing to configure.

7. **A real USB device** is borrowed from usbd (`host-mynos.c`, QEMU's
   `usb-host`), a person asked each time: `usb.md`, choice 10. Every kind of
   endpoint since revision 4 (mynos-z9hq): interrupt OUT as bulk, isochronous
   ones (sound, cameras) through usbd's framed streams, so only behind an
   xHCI. The guest asks for a packet each interval by its own clock, usbd by
   the real one's, some at a time: 32 ms of packets are gathered before a
   stream flows, and again whenever it runs dry; at most 200 ms wait. The
   feedback endpoint of an asynchronous speaker is read by usbd; the guest
   is given its last value.
8. **One pointer over the picture** (mynos-m95r): with a USB tablet, or the
   whole screen, MyNOS's arrow is hidden over it (display/1's `pointer`,
   shape 3) and the guest's own is seen; with a plain mouse both, as they
   may drift apart. An older MyNOS keeps its arrow.
9. **The microphone** is a recording of soundd's, begun when the guest
   records and ended with it: what MyNOS says of who listens is true.
10. **UEFI in the package** (mynos-spze), not apart: edk2's firmware as
   QEMU's authors build it, 2.2 MB more to fetch. One file, `uefi.fd`, its
   variables' store and its code, so that `-bios uefi.fd` is enough to start
   a CD, and a copy of it as the flash (`if=pflash`) remembers boot entries.
   Without Secure Boot (that build needs SMM: slower, and Microsoft's keys).

## Left out

A processor's own virtualization (mynos-th5x).
