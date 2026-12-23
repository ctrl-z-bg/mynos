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
| `kill` | ours (`test/killtest.c`): writers killed in the middle of transactions while others write; the sums, the log and `integrity_check` after each |
| `cost` | ours: what a read costs, kept here or asked of the service |

It was ported to try MyNOS's POSIX layer (mynos-sj4f), and found six defects
of it: doc/JOURNAL-next.md, 2026-12-23. There is no package yet.

One option is not the default: `SQLITE_MAX_MMAP_SIZE=0`. SQLite's
memory-mapped I/O (off unless a program asks, `PRAGMA mmap_size`) needs
`write` and mappings of a file to be one thing, and in MyNOS they are not
(mynos-pfix): with it, several processes corrupt a database. WAL's shared
memory does not depend on that, and works.
