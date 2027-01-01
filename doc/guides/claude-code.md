# Claude Code on MyNOS

**What you get:** Anthropic's Claude Code, its official Linux build unmodified, on MyNOS x86-64: `claude -p`
answering, and its full screen in MyNOS's Terminal (the logo, the prompt, the answers), with your own account;
bash and BusyBox for its Bash tool.

**What you need:**

- MyNOS 2.1 on x86-64 (a PC, or QEMU with `CPU=host`); about 400 MB free on the disk;
- the packages `bash` and `busybox` (pkgsrc's, published for x86-64);
- Claude Code's binary for Linux with musl, which you download yourself: it is Anthropic's, and no MyNOS
  package has it (its licence: it is run as it is, with each user's own account).

How a Linux program runs here: [the decisions](../decisions/foreign-calls.md) (the Linux calls it makes
itself go to libmynos's emulator, not to the kernel).

## 1. bash and BusyBox

<!-- not run: the packages come from the network -->
```
mynos:/home/user$ pkg install bash
mynos:/home/user$ pkg install busybox
```

`bash` brings `ncurses` and `pkg_install-info` with it. BusyBox is one command, `busybox`: `busybox ls`,
`busybox grep`. The package puts no `ls` or `grep` in `/usr/local/bin`, where they would come before the
system's own (on MyNOX `/usr/local/bin` is first in `PATH`).

## 2. BusyBox's commands for bash alone

Claude Code's Bash tool runs its commands with bash, and it wants `grep`, `sed`, `tar -z` (which runs
`gzip` from `PATH`) by their names. Copy [claude-code.bashrc](claude-code.bashrc) to `/home/user/.bashrc`
(or add it to yours). At bash's first start it makes `/home/user/.claude/busybox-bin`, a file for each of
BusyBox's commands (`#!!/usr/local/bin/busybox gzip`: MyNOS runs it as `busybox gzip` and its arguments),
and puts that folder at the **end** of bash's `PATH`: a command of the system's or of a package is always
found first. MyNOS's own shell, `sh`, does not read it.

<!-- not run -->
```
mynos:/home/user$ bash -i -c 'type gzip; cd /tmp && echo hi > h && tar -czf h.tgz h && tar -tzf h.tgz'
gzip is /home/user/.claude/busybox-bin/gzip
h
```

## 3. Claude Code's binary

On your PC (the npm registry has it; 2.1.358 was the one tried, about 320 MB unpacked):

<!-- not run -->
```
$ V=$(curl -fsSL https://registry.npmjs.org/@anthropic-ai/claude-code-linux-x64-musl/latest | sed 's/.*"version":"\([^"]*\)".*/\1/')
$ curl -fsSL https://registry.npmjs.org/@anthropic-ai/claude-code-linux-x64-musl/-/claude-code-linux-x64-musl-$V.tgz | tar -xzf - package/claude
$ scp package/claude user@MYNOS:/home/user/claude
```

(`scp` reaches MyNOS through the package `nettools`' sshd; or copy the file onto MyNOS's disk by any other way.)

## 4. Telling it where it is

Claude Code is a Linux program, and it says "linux" for its platform: it takes the machine for Linux. Copy
[claude-code.CLAUDE.md](claude-code.CLAUDE.md) to `/home/user/.claude/CLAUDE.md`, the memory it reads at
every start: it is told it runs on MyNOS, what the shell and the packages are, and what to do with a call
MyNOS has not yet.

## 5. Starting it

Your account: on your PC, `claude setup-token` (after a login in its browser) gives a token for your
subscription; keep it in a file only you can read on MyNOS (here `/home/user/.tk`), and give it to Claude
Code as `CLAUDE_CODE_OAUTH_TOKEN`. An API key works too, as `ANTHROPIC_API_KEY`.

<!-- not run -->
```
mynos:/home/user$ export DISABLE_AUTOUPDATER=1
mynos:/home/user$ /home/user/claude --version
2.1.358 (Claude Code)
mynos:/home/user$ bash -c 'CLAUDE_CODE_OAUTH_TOKEN=$(< .tk) ./claude -p "Say hello"'
```

The full screen: open a Terminal (the MyNOS menu, or the Welcome window's button) and start it there
without `-p`:

<!-- not run -->
```
mynos:/home/user$ bash -c 'CLAUDE_CODE_OAUTH_TOKEN=$(< .tk) exec ./claude'
```

Its first start asks a text style, shows its security notes and asks whether to trust the folder.
The Terminal is a VT100 with xterm's colours (`TERM=xterm-256color`): Claude Code's screen comes out as on
Linux. The console, in text mode, has no Unicode: use the Terminal.

`DISABLE_AUTOUPDATER=1`: the updater would fetch and put another binary in this one's place; update it by
hand as in part 3.

## When it does not work

- It does not start: check that it is the musl build (`-linux-x64-musl`, the one tried) and that MyNOS
  is x86-64's. AArch64 comes later (mynos-m3mx.32).
- `tar -z` says "write error: Broken pipe": bash did not read `.bashrc` (no `gzip` in its `PATH`), or
  BusyBox is not installed; `ls /home/user/.claude/busybox-bin` should list some 380 commands.
- A line "Linux syscall N not implemented": a call of Linux's that MyNOS has not yet; the program goes on
  with ENOSYS. Say which (a bead), with the program. Claude Code makes two at its start (294 inotify_init1,
  327 preadv2) and does without them.
- "Not logged in · Please run /login": the token did not reach it (`$(< .tk)` in bash; MyNOS has no `cat`
  outside its own sh).
- Its Bash tool says "tar: command not found" (or another BusyBox command): its shell has not got the
  BusyBox folder in its PATH yet (mynos-n1kt.4, open); `busybox tar` works meanwhile.
