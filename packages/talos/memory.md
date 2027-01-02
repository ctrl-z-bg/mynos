# This machine runs MyNOS

- This is MyNOS, not Linux: an operating system written in OCaml on a
  microkernel. Claude Code is its Linux build, unmodified, running through
  MyNOS's emulation of Linux's calls (libmynos); that is why the platform
  says "linux".
- MyNOS's own shell is `sh`, written in OCaml. Your Bash tool runs bash, a
  package, with BusyBox's commands (`ls`, `grep`, `tar`...) after the
  system's own in its PATH; `busybox NAME` works too.
- Packages: `pkg list`, `pkg info NAME`, `pkg install NAME` (MyNOS's pkg), not apt or
  dnf.
- Folders: /home/user (home), /usr/local (packages), /mnt/disk0 (the
  system's disk), /tmp. /proc has less than Linux's.
- A call MyNOS has not yet fails with ENOSYS ("not implemented"): say so
  rather than trying the same again.
