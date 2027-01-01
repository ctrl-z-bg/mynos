# utils

Commands for text and files, which MyNOS's `sh` does not have built in.
Each is a program of its own on `/usr/local/bin`; with no file, each reads its
standard input, so they work in pipes (`ls /home/user | sort -r | head -3`).

| Command | What it does |
|---|---|
| `grep [-ivnclrFh] PATTERN [FILE...]` | the lines that match; `-i` without case, `-v` those that do not, `-n` with their numbers, `-c` how many, `-l` the files only, `-r` into directories, `-F` a plain string, `-h` without file names |
| `wc [-lwc] [FILE...]` | lines, words, bytes |
| `head [-n N] [FILE...]`, `tail [-n N\|+N] [FILE...]` | the first or last N lines (10) |
| `sort [-rnfu] [-k N] [FILE...]` | the lines sorted: `-n` as numbers, `-f` without case, `-r` reversed, `-u` once each, `-k` from field N |
| `uniq [-cdui] [FILE]` | a run of equal lines once: `-c` counted, `-d` the repeated, `-u` the others |
| `stat [-L] FILE...` | what a file is: kind, size, permissions, owner, names, inode, dates; of a symbolic link, the link itself (`-L`: what it leads to) |
| `ln [-sf] TARGET [NAME]` | another name of a file, or with `-s` a symbolic link (on ext2 and in `/tmp`; FAT has neither) |
| `chmod MODE FILE...` | the permissions: `755`, `+x`, `go-w`, `u=rw,a+r`. Kept and shown; they stop nobody |
| `find [DIR...] [-name P] [-iname P] [-type f\|d\|l] [-maxdepth N]` | the files under DIR whose name matches the pattern |
| `du [-shb] [PATH...]` | space used, in KB: `-s` the total, `-h` in K/M/G, `-b` in bytes |
| `hexdump [-n N] [-s OFFSET] [FILE...]` | bytes in hexadecimal and as text |
| `clip [TEXT...]` | the clipboard (the system's, shared with the windows): prints it; with words, or from a pipe (`ls \| clip`), copies |
| `tree [-ad] [-L N] [DIR...]` | directories as a tree |
| `top [-b] [-n N] [-d SECS]` | the processes, the busiest first: CPU %, memory, threads, page faults a second, and the processors' load (all of them, then each one's: `CPU0 12%  CPU1 3% ...`) and the memory in use; again every SECS seconds (1) until `q`, or `-b` N tables (1) one after the other |
| `htop [-d SECS] [-s cpu\|mem\|pid\|threads\|name] [-t]` | top in a whole screen you move around in: each processor's load and the memory as bars, the processes with their parent and the services they serve; arrows and pages move, `P` `M` `N` `T` sort, `t` the tree, `/` searches, `\` filters, `k` ends the selected process, `h` the help, `q` quits |
| `gputop [-b] [-n N] [-d SECS]` | is the GPU working, and for which programs: each engine (3D, the video decoders, copies) with its state and how busy it is, the programs that use it, what for, their share, drawings or pictures a second, those lost, memory; and the programs refused lately, with the reason. Again every SECS seconds (1) until `q`, `-b` as `top`'s. `-`: not known (a Pi 4's H.264 decoder does not say how busy it is) |

`grep`'s patterns are OCaml's `Str` regular expressions, written as in
Emacs: `.` `*` `+` `?` `[...]` `^` `$`, `\|` between alternatives,
`\(` `\)` around a group. Quote them, so that `sh` leaves them alone:
`grep -n 'let \(rec \)?go' /home/user/src/*.ml`. Patterns for `find` are the
shell's (`*`, `?`, `[...]`), quoted too: `find /home/user -name '*.ml'`.

Exit status: 0, or 1 when a file could not be read; `grep` 0 when a line
matched, 1 when none did, 2 on an error.

## htop

`htop` shows what `top` shows, on the whole screen of the console, of a
terminal window or of an `ssh` session, redrawn every second and at
every key. MyNOS's console has no function keys, so its keys are
letters:

| Key | What it does |
|---|---|
| Up, Down, Page Up, Page Down, Home, End | move the selection |
| `P` `M` `N` `T` | sort by CPU, memory, pid, threads; the same key again, the other way round |
| `>` `<`, `I` | the next or previous column to sort by; the other way round |
| `t` | the tree: each process under the one that started it |
| `/`, `n` | search for a name (Enter keeps it, Esc cancels); the next match |
| `\` | filter: only the processes whose name or services contain the text; Esc clears it |
| `k` | end the selected process, after `y`: as `kill` (not a driver, unless htop could start one) |
| `h`, `?` | the help |
| `q`, Ctrl-C | quit |

Above, a bar for each processor's load (`0`, `1`, ...: the time it spent
out of its idle thread, in two columns from three processors on, as
Linux's htop), or `CPU` where there is one; a process's `%CPU` is the share of one
processor, so one whose threads run on several can pass 100. `MEM` is
its pages in memory, `FLT/s` its page faults a second; drivers are
grey, and the services a process serves are in brackets. The numbers
are the kernel's (system call 38, and its counters of each processor's
idle time: the module `Cpus`), the same as `top`'s and
`sysmonitor`'s. With its output going to a file, `htop` says to use
`top -b`.

