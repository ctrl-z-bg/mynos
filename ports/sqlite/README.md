SQLite 3.55.0 for MyNOS, its sources as released: no patch.

    ports/sqlite/build.sh [i386|x86_64|aarch64]
    KVM=1 ports/sqlite/test.sh ARCH [PART...]

The first builds, with MyNOS's own compilers, `build/sqlite-ARCH/sqlite3`
(static), the same shell on a shared library with an extension it loads
(`dyn/`), and SQLite's own C test programs. The second runs them, each part
in a virtual machine of its own, on `/tmp` and on a FAT disk:

| part | what |
|---|---|
| `shell` | tables, a rollback, JSON, full text, R-tree, VACUUM; the dynamic one and `.load` |
| `speed` | `speedtest1`, in rollback and in WAL mode |
| `processes-tmp`, `processes-fat` | `mptest`: several processes on one database |
| `threads-1` to `-4` | `threadtest3`: threads, checkpoints, shared cache |
| `kill`, `kill-mapped` | ours (`test/killtest.c`): writers killed in the middle of transactions while others write; the sums, the log and `integrity_check` after each |
| `cost` | ours: what a read costs, kept here or asked of the service |

It was ported to try MyNOS's POSIX layer (mynos-sj4f), and found seven defects
of it: doc/JOURNAL-next.md, 2026-12-23. There is no package yet.

`HAVE_MREMAP=0`: MyNOS has no `mremap` of a file; SQLite maps again.

SQLite's memory-mapped I/O (`PRAGMA mmap_size`, off unless a program asks)
corrupted databases used by several processes until `write` and the
mappings of a file were made one thing (mynos-pfix, doc/decisions/pager.md);
`kill-mapped` and `mptest`'s two `config` scripts use it.

On an emulated machine without KVM `processes-*-1` and `-3` (`crash01`,
`config02`) often end with "database is locked": six processes ask for the
lock every 10 ms and fill the file service, and the waits run out. The same
on x86-64 without KVM as on AArch64; no database was ever wrong.
