# 13. Command Reference

This chapter describes, in alphabetical order, every command you can
type at the `sh` prompt: the commands built into the shell and the
programs on the RAM disk. Each entry gives the command's purpose, its
syntax, its type, what it does, examples, and related commands. 13.1
explains the notation, 13.2 summarizes the shell's language, 13.3 holds
the entries, and 13.4 lists the files of the RAM disk that look like
commands but are not meant to be typed.

## 13.1 How to read an entry

```
UPPER CASE        the command's name (type it in lower case)
cat FILE...       words in this type are typed as shown
FILE              a word in capitals is one you choose
[-l]              brackets: an optional part
...               the part before may be repeated
a|b               one or the other
```

**Type** is either *built in* (part of `sh`: it runs inside the shell,
and changes the shell itself, as `cd` does) or *program* (a file on the
RAM disk, started as a process of its own; most are OCaml bytecode,
`NAME.byte`, run by `ocamlrun`). `which NAME` tells which.

A program is found in the directories of `PATH`, which is `/usr/local/bin:/bin:/sbin`:
first `/usr/local/bin`, where you may put programs of your own, then the RAM
disk's `/bin` and `/sbin`. `NAME` finds `NAME` or `NAME.byte`. A name containing `/`
(`./hello`, `/tmp/p.byte`) is taken as a path.

Every command returns an **exit status**: 0 for success; 1 (usually) for
a failure; 2 for a mistake in the command line; 126 if a program could
not be started; 127 for a command not found; 128 plus a number for a
program ended from outside (130: by Ctrl-C; 137: by `kill`). `$?` is
the last status.

## 13.2 The shell in brief

Chapters 6 and 7 introduce the shell; this is the summary.

| Write | Meaning |
|---|---|
| `cmd1 ; cmd2` | one after the other |
| `cmd1 && cmd2` | `cmd2` only if `cmd1` succeeded (status 0) |
| `cmd1 \|\| cmd2` | `cmd2` only if `cmd1` failed |
| `cmd &` | start a program and do not wait; `$!` is its pid; several commands too (`{ a; b; } &`, `a && b &`) |
| `cmd < FILE` | standard input from `FILE` |
| `cmd > FILE`, `cmd >> FILE` | standard output into `FILE`, replaced or appended |
| `2> FILE`, `2>&1`, `>&2` | the errors into `FILE`; the errors where the output goes; the output where the errors go. `/dev/null`: nowhere |
| `cmd <<END` | standard input from the lines that follow, up to the line `END`; `$` is expanded in them, unless it is `<<'END'`; `<<-`: their tabs at the start taken off |
| `cmd1 \| cmd2` | the output of `cmd1` as the input of `cmd2`, both at the same time |
| `'text'`, `"text"`, `\c` | quoting; `$` is expanded inside `"..."`, not inside `'...'` |
| `$NAME`, `${NAME}` | a variable's value. Outside `"..."` it is split into words at its spaces: write `"$FILE"` for a name that may have some |
| `${NAME:-word}`, `:=`, `:+`, `:?` | `word` if `NAME` is not set or empty; and set to it; `word` if it is set; an error if it is not. Without the `:`, an empty one counts as set |
| `${#NAME}`, `${NAME#pat}`, `${NAME%pat}` | its length; without what matches `pat` at its start, at its end (`##`, `%%`: the longest) |
| `$(cmd)`, `` `cmd` `` | what `cmd` writes |
| `$((1 + 2 * n))` | arithmetic, on 64 bits, with C's operators |
| `$?`, `$!`, `$$`, `$#`, `$0`, `$1`... | last status, last background pid, the shell's pid, number of arguments, the script's name and arguments; `"$@"`: all of them, each a word |
| `NAME=value` | set a variable (alone on the line), or set it for one command (before the command's name) |
| `*`, `?`, `[a-z]` | in a word: the file names that match (names starting with `.` only if the pattern does) |
| `# ...` | a comment, to the end of the line |

The constructs, which may take several lines:

```
if CMD; then ...; elif CMD; then ...; else ...; fi
while CMD; do ...; done              until CMD; do ...; done
for NAME in WORDS; do ...; done      break [N], continue [N]
case WORD in PATTERN|PATTERN) ... ;; *) ... ;; esac
NAME() { ...; }                      a function: $1..., local, return
{ ...; }    ( ... )                  together; in a shell of their own
! CMD                                the opposite status
```

and the built-ins that go with them: `test` and `[` (`-e -f -d -s` FILE,
`-n -z` TEXT, `= !=`, `-eq -ne -lt -le -gt -ge`, `! -a -o`), `printf`,
`read [-r] NAME...`, `set -e` (stop at the first failure), `-u`, `-x`,
`set -- WORDS`, `shift`, `eval`, `command`, `trap CMD EXIT`, `exit`.

It is POSIX `sh`'s language, not `bash`'s: no arrays, no `[[ ]]`, no
`<( )`. Only the files 0, 1 and 2 can be redirected. `&` leaves a built-in of the language
(`echo`) in the foreground. All variables are passed to the programs the
shell starts, as many as fit: MyNOS gives a program 256 KB for its
arguments and its variables together, and the longest variables are left
out (too many arguments are an error). Initially: `PATH=/usr/local/bin:/bin:/sbin`, `HOME=/home/user`, `OCAMLLIB=/lib/ocaml`.

**Keys at the prompt.** Left, Right, Home (Ctrl-A), End (Ctrl-E) move;
Ctrl-Left and Ctrl-Right (Alt-B, Alt-F) move by a word;
Backspace and Delete erase; Ctrl-K erases to the end, Ctrl-U to the
start, Ctrl-W the word before; Ctrl-L clears the screen; Ctrl-C abandons
the line; Ctrl-D on an empty line leaves the shell. Up and Down recall
earlier lines, kept in `/home/user/.sh_history` (the last 200); Ctrl-R
searches them, as bash's reverse-i-search. Tab completes
a command's name or a file's; a second Tab lists the choices. While a
program runs, Ctrl-C ends it and Ctrl-Z stops it (FG); Shift+Page Up and Page Down scroll the
console back.

**At boot.** The first shell of a boot, at the text console, runs the
line in `/etc/autostart`, if there is one, as if it were typed: it
looks for it for 30 seconds from its first prompt, while no key has
been pressed (the disk comes some seconds after the shell). `basic
--boot on` writes `basic --full` there; delete the file to start as
usual. It runs with the shell's powers: whoever can write on `/home/user`
(sftp, sshd) can make a command start at the next boot. The first shell
is init's child started in the boot's first minute: one that `exit`
ends in that minute comes back, and runs it again.

## 13.3 The commands

---

### . (SOURCE)

Runs the commands of a file in the current shell. See SOURCE.

---

### AGENT

**Purpose** Carries out a task with a language model and the system's
tools, asking before it changes anything.

**Syntax**

```
agent [-p PROFILE] [-s SERVICE,...] [-y] [-n TURNS] [-b TOKENS] [-c COST] [-a APPROVALS] [-d] [-B BOARD] [-t FILE] TASK...
```

**Type** Program (`/bin/agent.byte`).

**Description** The words of `TASK` go to the model with the agent's
tools (commands, files, OCaml programs) and the requests of the typed
services named by `-s` (`net` by default). Each action that changes
something is shown with `Do it? [y/N/a]`: `y` yes, `a` yes to all, any
other key no. `-p` chooses the model profile, `-y` answers yes to
everything, `-n` limits the calls to the model (20), `-b` and `-c` give
the task a budget of tokens (in and out) or of money (from the profile's
prices: it needs them), past which it stops, `-a` sends its questions to
an approvals service instead of the console (APPROVE; also
`MYNOS_APPROVALS`), `-d` lets it hand work to other agents (`peers`,
`delegate`, `offers`, `accept_offer`: AGENTD), `-B` lets it use a board
(`board_read`, `board_post`, `board_wait`: BOARD; also `MYNOS_BOARD`),
what it hands on coming out of its budget, `-t` names the
recording's file (`/tmp/agent.trc`). Ends with the tokens used. Status 0
once the model has answered, 1 if it stopped (an error, a refusal, too
many calls), 2 for a bad command line. Needs a configured model.

**Examples**

```
agent Write the IP address of MyNOS in /home/user/ip.txt
agent -s net,registry Which services are running?
trace calls /tmp/agent.trc
```

**See also** ASK, LLM, TRACE; chapter 12.

---

### AGENT_WINDOW

**Purpose** The agent in a window.

**Syntax** `agent_window`

**Type** Program (`/bin/agent_window.byte`), graphical.

**Description** Opens the Agent window of the graphical session (the
MyNOS menu's Agent): a task typed at the bottom, the conversation above,
confirmations as Allow, Deny and Allow all buttons, a Recording button.
Outside the session it says so and ends with status 2, like every
graphical program.

**See also** AGENT, GUI; chapter 12, 12.8.

---

### APPROVALSD, APPROVE, APPROVALS

**Purpose** Confirmations as a service: what agents ask before they
change things, answered by a person from elsewhere. **Syntax**
`approve [-s SERVICE] [ID y|n|a [NOTE...] | -w]`; `approvals [SERVICE]`.
**Type** Programs (`/sbin/approvalsd.byte`, a service started by `init`;
`/bin/approve.byte`; `/bin/approvals.byte`, a window).

**Description** `approvalsd` serves approvals/1 as `approvals`. An agent
started with `agent -a approvals` asks it, and waits. `approve` lists
what waits; `approve ID y` answers yes, `n` no, `a` yes to the rest of
that task, and the words after it are a note for the agent's model;
`approve -w` shows each question as it comes and reads the answer (and a
note) from the keyboard. `approvals` is the same in a window, with
buttons. `httpd` serves them as a page, `/approvals`, once
`/etc/secrets/approvals.key` holds a key. An answer is refused (`denied: only
a person answers`) when another program ran `approve`: an agent, a script's
interpreter other than `sh`, an editor's shell. `-s` names another service:
another machine's, imported through the IPC bridge (`approve -s pc/approvals`,
or `agent -a pc/approvals` on the machine that asks). **See also**
AGENT, IPC; chapter 12, 12.6.

---

### AGENTD

**Purpose** This machine's agent as a service, for tasks other programs
and machines hand it. **Syntax** `agentd [CONFIG] &`; `agentd tasks`;
`agentd stop`. **Type** Program (`/sbin/agentd.byte`), a service (`agent`, protocol
agent/1), started by hand.

**Description** A task needs a budget; it comes from a local program or
a machine whose key the IPC bridge proved; its actions are confirmed by
this machine's approvalsd; it stops when its asker stops following it;
another machine's runs on that machine's account in llmd. It answers
calls for offers by `/etc/agent.env` (`AGENT_TASKS`, `AGENT_LEND`) and
by the models that fit; with `AGENT_BOARD=SERVICE`, it takes the board's
open tasks that fit (12.11). `CONFIG`: its rules (`/etc/agent.env`).
A task's files are in `~/agents/task-N`, in the home of who started agentd: each
user has an agentd of their own, and other machines' tasks are its user's too.
`tasks` lists the tasks; `stop` stops them all, here and, passed on, on
every machine reachable, and drops the board's. `agent -d` hands tasks
to it and to other machines' (`MACHINE/agent`). Each task's start and
end (with the tokens and money it used) are marked for the recorder.
**See also** AGENT, AGENTBENCH, APPROVE, IPC; chapter 12, 12.10.

---

### AGENTBENCH

**Purpose** The same task given out in the three ways the agents of
several machines have, to compare them. **Syntax** `agentbench [-n
PARTS] [-m MACHINES] [-b TOKENS] [-B BOARD] [-w SECONDS]
delegate|contract|board|model TASK...`. **Type** Program (`/bin/agentbench.byte`).

**Description** Gives TASK as PARTS parts (4; `%n` in it is the part's
number), each with a budget of TOKENS (5000), all at once: `delegate`
hands them to the machines of MACHINES in turn (`here,pc`; every agent
reachable by default; a machine that cannot be reached, or falls, has
its part given to the next), `contract` announces each one (offers
called for, the best accepted), `board` posts them on the board
(`board`, or `-B pc/board`) for whichever agentd has room, `model` gives
the whole task to this machine's agent with the tools to hand work on,
its model sharing it out. `@FILE` as TASK: the file's text. It waits for them all
(SECONDS at most, 300) and prints each part's machine, outcome and
time. Run under `trace -m`, then `trace measure` (12.13). **See also**
AGENTD, BOARD, TRACE; chapter 12, 12.13.

---

### SU, SUDO

**Syntax** `su [NAME] [-c COMMAND]`, `sudo COMMAND [ARGS...]`

`su` makes this shell another user's, with that user's password (without NAME, the
user called `user`); `exit` comes back. In a window of the screen too.

`sudo` runs one command as the system, for an administrator, with the
administrator's own password; it is not asked again in the same shell for five
minutes. Without a password set, a person is asked (`approve`). The command gets a
clean environment, and no driver's privilege. See 6.14.


### TELEGRAMD

**Purpose** MyNOS's Telegram bot: the agents' questions on a phone, and
messages to it. **Syntax** `telegramd [CONFIG]`; `telegramd send TEXT...`.
**Type** Program (`/sbin/telegramd.byte`), a service started by `init`.

**Description** Reads `/etc/secrets/telegram.env` (`TELEGRAM_TOKEN`, from
@BotFather; without it, it ends at once). Unpaired, it writes a code to
the log and to `/home/user/telegram.code`: `/start CODE` to the bot pairs the
chat. The approvals' questions come with buttons; `y`, `n` or `a` and a
note answer with the note. `/status`, `/pending`, `/help`; `/tasks`,
`/stop` (agentd's, 12.10), `/board` (12.11). `send TEXT`
writes to the phone through the running bot (the service `telegram`).
**See also** APPROVE; chapter 12, 12.6.

---

### BOARD, BOARDD

**Purpose** The board shared by the agents of a network of machines:
tasks, results and notes; each machine's agentd takes what fits it.
**Syntax** `boardd &`; `board [-s SERVICE]`; `board show ID`; `board
post [-b TOKENS] [-p] [-u ID] TEXT...`; `board note [-u ID] TEXT...`;
`board watch`; `board stop`. **Type** Programs (`/sbin/boardd.byte`, a
service, `board`, protocol board/1, started by hand; `/bin/board.byte`).

**Description** `board` alone shows the tasks as a tree, with their
state, author, taker and results, and the notes. `post` writes a task
(20000 tokens unless `-b`; `-p`: it needs a model that sees; `-u`: a
part of task ID), `note` a note (under a task: a message to its agent).
`-s`: another machine's board (`pc/board`), or `$MYNOS_BOARD`. A task
taken is held by a lease: if its taker falls silent it is open again.
**See also** AGENTD, AGENT (`-B`); chapter 12, 12.11.

---

### AGENTS

**Purpose** The Agents window: the agents of the network of machines at
work, live. **Syntax** `agents [-b BOARD]`; `agents --once [-b BOARD]`.
**Type** Program (`/bin/agents.byte`), graphical (the MyNOS menu's Agents).

**Description** A column for each machine whose agent answers (agentd
here, `MACHINE/agent` imported), with its card, the tokens its tasks
used and its tasks by state; the board as a tree; a log of what
changed; the measures (tasks running, done, stopped, tokens, today's
cost here, questions waiting) and Stop everything (two clicks). It only
reads. `--once`: the same as text, in the console. **See also** AGENTD,
BOARD, APPROVE; chapter 12, 12.12.

---

### APPS

**Purpose** The Applications window: the installed packages that open a
window. **Syntax** `apps`. **Type** Program (`/bin/apps.byte`), graphical.

**Description** A click starts one; the MyNOS menu's Applications opens
it. **See also** PACKAGES, PKG; chapter 10, 10.14.

---

### ARIADNE

**Purpose** The new web browser, in OCaml (in progress).

**Syntax**

```
ariadne [--private] [URL]
ariadne --dump URL
ariadne --layout URL [WIDTH]
ariadne --time URL
```

**Type** Program (`/ariadne.byte`); graphical, except with `--dump`,
`--layout` and `--time`.

**Description** Ariadne is MyNOS's new browser, being written in OCaml
(`doc/decisions/browser.md`, `BROWSER-TODO.md`); it replaces the
`browser` package, a first quick attempt, removed in December 2026. It parses pages with the HTML Standard's parser, applies
their CSS (style sheets, selectors, the cascade, `@media`, custom
properties) and lays them out: blocks and lines, floats, positioning,
flexbox, grid and tables, in the Liberation fonts (Sans, Serif, Mono,
from the page's font-family); pictures show as their words or a frame
(milestone M4), there is no JavaScript (M6).
Without an option it opens a window: Back and Forward, Reload, an
address field (Enter or Go loads), and the page, which scrolls (the
wheel, Page Up, Page Down, the arrows, Home, End); a click follows a
link, whose address the status line shows. `--dump` prints the page as
text (`#` before headings, `-` before list items), then its links;
`--layout` prints its display list (rectangles, words and links, laid out
WIDTH pixels wide, 800 by default); `--time` prints how long each stage
took (loading, decoding, parsing, style sheets, cascade, layout).
Addresses: `http:`, `https:`, `file:` (a file, or a folder as a list),
`about:start`, `about:tests` (the test pages built into Ariadne, as
`about:test/NAME`). A typed `example.com` is `https://example.com`;
`/home/user/page.html` is a file.
`--private` opens a private window (as Ctrl-Shift-N, or "New private
window" in the window's menu, does): a process of its own, its toolbar
purple and marked Private, whose cookie jar starts empty and is never
written (`~/ariadne-cookies.txt` is the other windows'), whose visits are
not added to the history; its cache and its pages' storage, as every
window's, are its memory and go with it. Its bookmarks and downloads are
kept.

**Examples**

```
ariadne &
ariadne en.wikipedia.org/wiki/Ariadne &
ariadne --private &
ariadne --dump about:test/basic
ariadne --time https://en.wikipedia.org/wiki/Ariadne
```

**See also** FETCH.

---

### ASK

**Purpose** Asks a language model for a command line, and runs it if you
agree.

**Syntax**

```
ask [-p PROFILE] REQUEST...
```

**Type** Built in.

**Description** The model is told about the shell, its commands, the
current directory and its files, and proposes one command line with an
explanation. `ask` prints both and asks `Run it? [y/N]`; `y` runs the line
in this shell (a `cd` in it stays), anything else does not (status 1).
An answer in words, when no command is needed, is printed instead.

**Examples**

```
ask list the files in /home/user with their sizes
ask -p local how much memory is free?
```

**See also** AGENT, LLM; chapter 12, 12.4.

---

### BG

**Purpose** Continues a stopped program in the background.

**Syntax** `bg [JOB]`

**Type** Built in.

**Description** `JOB` is a job's number (`1` or `%1`) or its pid; without
it, the one stopped last.

**See also** FG, JOBS.

---

### CAT

**Purpose** Prints files.

**Syntax** `cat [FILE...]`

**Type** Built in.

**Description** Writes the files, one after the other, to the standard
output. Without a file, it copies its input (from `<`, a pipe, or the
keyboard until Ctrl-D).

**Examples**

```
cat /sbin/init.rc
cat a.txt b.txt > both.txt
cat /home/user/notes.txt | cat
```

**See also** ECHO, EDIT, HEAD, TAIL; chapter 7.

---

### CD

**Purpose** Changes the current directory.

**Syntax** `cd [DIRECTORY]`

**Type** Built in.

**Description** Without a directory, goes to `$HOME` (`/home/user`). The
prompt shows the current directory; programs started afterwards start
there.

**Examples** `cd /home/user/docs`, `cd ..`, `cd`

**See also** PWD; chapter 7, 7.5.

---

### CHILD

**Purpose** A test program: prints its arguments and ends with a chosen
status.

**Syntax** `child [CODE|crash]`

**Type** Program (`/bin/child.byte`), used by the tests.

**Description** Prints `spawn child PID (parent PPID): args [...]`, then
ends with status `CODE` (3 without an argument). `crash` makes it fail
on a bad system call.

**Example**

```
mynos:/home/user$ child 7; echo status $?
spawn child 41 (parent 13): args [7]
status 7
```

**See also** HELLO.

---

### CLEAR

**Purpose** Clears the screen.

**Syntax** `clear`

**Type** Built in. (Ctrl-L at the prompt does the same.)

---

### CLOCK

**Purpose** A clock window.

**Syntax** `clock`

**Type** Program (`/bin/clock.byte`), graphical.

**Description** A round clock with the time in the machine's time zone, redrawn every
second. In the graphical session only.

**See also** GUI; chapter 10, 10.7.

---

### CP

**Purpose** Copies a file, or a directory.

**Syntax** `cp [-r] SOURCE DESTINATION`

**Type** Built in.

**Description** Copies one file. If `DESTINATION` is a directory, the
copy keeps the source's name in it. With `-r` a directory is copied with
all that is in it; a symbolic link inside is copied as a link.

**Examples** `cp /sbin/init.rc /home/user/init.rc`, `cp notes.txt /tmp`

**See also** MV, RM.

---

### DATE

**Purpose** Prints the time, says whether it is the network's, and sets the time zone.

**Syntax** `date [-u|status|sync|zone [NAME]]`

**Type** Built in.

**Description** Without arguments, the day and the time in the machine's time
zone; with `-u`, UTC. `zone` prints the time zone's name, and `zone NAME` sets
another, for the whole machine (an administrator): a name of
`/share/zoneinfo`, such as `Europe/Rome`. Summer time is then followed by
itself. It is kept in `/etc/localtime` and `/etc/timezone`, as on Linux; for
one program, `TZ=America/New_York PROGRAM`. `status` says which time server last set the clock or
found it right, how long ago, and how far off the clock was; `sync` asks
the servers now. `timed` (appendix E.4) asks them by itself when the
network is up, then each hour: three of pool.ntp.org's, or those of
`/etc/ntp`, one a line (`NAME`, `ADDRESS`, or either with `:PORT`); the
word `off` there, and it asks nobody.

**Examples**

```
mynos:/home/user$ date zone Europe/Rome
mynos:/home/user$ date
Mon 2026-12-07 15:20:31 CET
mynos:/home/user$ date status
by 1.pool.ntp.org, 312 s ago: the clock was 4860.217 s behind, and was set
```

**See also** CLOCK.

---

### DISPLAYINFO

**Purpose** Says how the display shows things: its backend, the screen's
modes, and each window.

**Syntax** `displayinfo [mode]`

**Type** Program (`/bin/displayinfo.byte`).

**Description** `displayinfo` names the display's backend and what it
does in hardware (video layers, windows as the controller's elements,
planes...), the switches that change it (files of `/etc/drivers`: 7.4), then the screen:
the mode it is driven at and its own (from its EDID: its size, refresh and
name). A screen driven at another mode than its own shows a scaled, perhaps
distorted, picture. Then each window on the screen, bottom to top, and its
layers: shown by the display controller or composed by `displayd`, and why
`displayd` composes it. While it reads, the top bar says SHARED.

`displayinfo mode`, on a Raspberry Pi whose firmware drives the screen at
another mode than its own (a TV mode on a small panel): writes the
screen's own mode into the card's `config.txt` (the old one kept as
`config.prev`), used from the next start.

**Example**

```
mynos:/home/user$ displayinfo
backend: the Pi 4's HVS
  in hardware: video layers
  ...
screen: driven at 720x576; its own mode 1024x600 at 60 Hz (its EDID)
  the picture is scaled to 720x576, perhaps distorted: displayinfo mode sets its own from the next start
```

**See also** GUI, SCREENSHOT.

---

### ECHO

**Purpose** Prints its arguments.

**Syntax** `echo [WORD...]`

**Type** Built in.

**Description** Writes the words, separated by one space, and a new line.
There are no options.

**Examples** `echo hello > /tmp/a.txt`, `echo status $?`

---

### EDIT

**Purpose** A full-screen text editor, in OCaml.

**Syntax** `edit FILE`

**Type** Program (`/bin/edit.byte`).

**Description** Arrows, Home, End, Page Up and Page Down move; typing
inserts; Backspace, Delete and Enter join and split lines. Ctrl-S saves,
Ctrl-Q quits (twice if there are unsaved changes), Ctrl-K cuts a line,
Ctrl-U pastes it, Ctrl-F searches (Enter: the next match, Esc: done).
Tabs become spaces when the file is read. Text is UTF-8: accented
letters are typed and shown. Ctrl-C is an ordinary key. It works in a
terminal window too.

**Example** `edit /home/user/hello.ml`

**See also** KILO, OCAMLC; chapter 8, 8.3.

---

### ENV

**Purpose** Lists the shell's variables.

**Syntax** `env`

**Type** Built in.

**Description** Prints `NAME=value` for each variable, sorted. All of
them are passed to the programs the shell starts.

**See also** EXPORT, UNSET.

---

### ENCODE

**Purpose** Makes an MP3 file of a WAV file.

**Syntax** `encode [-q 0..9 | -b KBIT/S] [-t NAME=VALUE]... [-c PICTURE] IN.wav OUT.mp3`

**Type** Program (`/bin/encode.byte`).

**Description** Encodes the sound of `IN.wav` (16, 24 or 32-bit integers
or 32-bit floats, 1 or 2 channels) through `mediad`, with LAME. `-q`: a
variable bit rate, from the best quality, 0, to the smallest file, 9; 2 if
nothing is said, about 190 kbit/s. `-b`: a constant one (128, 192, 320...).
`-t`, as many as wanted: `title`, `artist`, `album`, `album_artist`,
`track`, `date`, `genre`, `composer`, `comment`; `-c`: the cover, a JPEG,
PNG or GIF file. The rate stays the file's: one MP3 has not (96000 Hz) is
refused. `OUT.mp3` appears once it is whole.

**Example**

```
mynos:/home/user$ record voice.wav 5
mynos:/home/user$ encode -t title=Notes -t artist=Me voice.wav voice.mp3
mynos:/home/user$ play voice.mp3
```

**See also** PLAY, RECORD; appendix E, E.15; `doc/decisions/media.md`.

---

### EXIT

**Purpose** Leaves the shell.

**Syntax** `exit [STATUS]`

**Type** Built in.

**Description** Ends the shell with `STATUS`, or with the last command's
status. At the console, `init` starts a new shell at once; in a terminal
window, the window closes; in a script, the script ends.

**See also** SHUTDOWN.

---

### EXPORT

**Purpose** Sets variables.

**Syntax** `export NAME=value...`

**Type** Built in.

**Description** Sets each variable. Every variable is passed to programs
anyway: `export X=1` is the same as `X=1`. A word without `=` is ignored.

**See also** ENV, UNSET.

---

### FALSE

**Purpose** Fails: does nothing, with status 1.

**Syntax** `false`

**Type** Built in.

**Example** `false || echo it failed`

**See also** TRUE.

---

### FETCH

**Purpose** An HTTP or HTTPS request from the command line.

**Syntax**

```
fetch [-i] [-o FILE] [-H 'Name: value']... [-d DATA|@FILE] [-X METHOD] URL
```

**Type** Program (`/bin/fetch.byte`).

**Description** Prints the body of the answer. `-i` prints the status and
the headers first; `-o` writes the body into a file; `-H` adds a header;
`-d` sends data (`@FILE`: a file's contents), as a `POST`; `-X` sets the
method. HTTPS certificates are checked against `/share/cacert.pem` and
`/home/user/ca.pem`. Status 0 for an answer below 400, 1 otherwise or on an
error (`fetch: REASON`), 2 for a bad command line.

**Examples**

```
fetch https://example.com/
fetch -i -o /tmp/ex.html https://example.com/
fetch -d "q=1" -H "X-Test: yes" https://httpbin.org/post
fetch -o /home/user/notes.txt http://10.0.2.2:8000/notes.txt
```

**See also** HOST, PING; chapter 9, 9.5.

---

### FG

**Purpose** Brings a program back to the foreground.

**Syntax** `fg [JOB]`

**Type** Built in.

**Description** A program stopped by Ctrl-Z goes on where it was, with the
keyboard; one in the background (`&`, BG) gets the keyboard, and `sh`
waits for it. `JOB` is a job's number (`1` or `%1`) or its pid; without
it, the one stopped last, or else the last put in the background.

**See also** BG, JOBS; chapter 6, 6.10.

---

### FILES

**Purpose** The file manager.

**Syntax** `files [DIRECTORY]`

**Type** Program (`/bin/files.byte`), graphical.

**Description** Opens the Files window at `DIRECTORY` (`/` by default):
places, the service that serves each, entries; Open, New folder, Rename,
Delete, Copy, Cut, Paste.

**See also** GUI; chapter 10, 10.9.

---

### FREE

**Purpose** Shows the free memory.

**Syntax** `free`

**Type** Built in.

**Example**

```
mynos:/home/user$ free
2012032 KB free
```

**See also** PS.

---

### GUI

**Purpose** Starts the graphical session.

**Syntax** `gui [WxH [once] | sizes | stop | check]`

**Type** Program (`/bin/gui.byte`).

**Description** `gui` switches the screen to graphics, opens the welcome
window, and waits until the session ends (the MyNOS menu's Exit); then it
prints `gui: the graphical session ended`. `gui WxH` (`gui 1280x800`)
starts it with the screen at that size and keeps the size in
`/home/user/.display` for the next `gui`; `gui WxH once` does not keep it.
Without a size kept, the session takes the screen's own size where the
display knows it (a Raspberry Pi's, a PC firmware's), else 1024x768; a
size kept that is larger than the screen gives way to the screen's.
`gui sizes` lists the usual sizes the video memory holds and the screen's
own, and marks the one `gui` starts with. `gui stop` ends the session
from any program. `gui check` compares the display server's description
of its protocol with the library's (for the tests).

**See also** chapter 10.

---

### HEAD, TAIL

**Purpose** Print the first or the last lines.

**Syntax** `head [-n N | -N] [FILE...]`, `tail [-n N | -N] [FILE...]`

**Type** Built in.

**Description** `head` writes the first N lines (10 if not said) of the
files, one after the other, or of its input (from `<` or a pipe);
`tail` the last N.

**Examples**

```
log | tail -40
head -n 3 /sbin/init.rc
```

**See also** CAT, LOG.

---

### HELLO

**Purpose** The smallest OCaml program.

**Syntax** `hello`

**Type** Program (`/bin/hello.byte`).

**Description** Prints `Hello from OCaml on MyNOS!` and five squares.
The Tour's third lesson watches it being born.

---

### HELP

**Purpose** A summary of the shell's commands.

**Syntax** `help`

**Type** Built in.

---

### HOST

**Purpose** Finds a machine's address by its name (DNS).

**Syntax** `host NAME`

**Type** Built in.

**Example**

```
mynos:/home/user$ host example.com
example.com has address 104.20.23.154
```

**See also** PING; chapter 9, 9.4.

---

### HWSUPPORT

**Purpose** Says which of this machine's hardware MyNOS supports, partly
supports, or does not, and whether each driver runs.

**Syntax** `hwsupport [--all] [--pci FILE] [--table FILE] [--check]`

**Type** Program (`/bin/hwsupport.byte`).

**Description** `hwsupport` lists the machine's devices, grouped by kind
(display, network, Wi-Fi, storage, sound, USB, input, power, other): the
PCI functions (the list `hwinfo` writes at boot in `/tmp/hwinfo/pci.txt`),
the USB devices (`usbd`'s), the HD Audio codecs (`soundd`'s), the ACPI
parts (battery, lid, buttons, the embedded controller: `acpid`'s). Each is
looked up in MyNOS's table, `/share/hwsupport.txt`: *supported*,
*partial* (what works and what is missing, with the issues that plan the
rest), *unsupported* (no driver), or *unsupported (not in the table)*: a
device MyNOS does not know, its ids and class shown to report it. A
device's driver is said running this boot or not, and why not (`service
log NAME` tells more). Each kind ends with what its services say: the
display's backend and mode, the network's interfaces, the disks. The first
line counts them.

`--all` shows the bridges and the other parts that need no driver too,
hidden otherwise. `--pci FILE` classifies another list of PCI functions,
a `pci.txt` from a stick's `/var/hwinfo` (another machine's), and only
those. `--table FILE` uses another table; `--check` says its faults.
The Hardware window (`hardware`, chapter 10, 10.11) shows the same, live.

**Example**

```
mynos:/home/user$ hwsupport
hwsupport: 9 supported, 3 partial, 2 unsupported (1 not in the table); 5 internal not shown (hwsupport --all)

network
  pci 00:03.0   1af4:1000  supported: Virtio network card
      netd: 32 receive and 16 send buffers, its interrupt; no checksum offload
      driver: netd running
  pci 00:05.0   8086:100e  unsupported: Intel 82540EM Gigabit (e1000)
      no e1000 driver: netd drives virtio, the RTL8111/8168 and RTL810x, an NE2000 (QEMU: virtio-net-pci)
  * eth0: the card virtio, up
...
```

**See also** SERVICE, USB, DISPLAYINFO.

---

### IFCONFIG

**Purpose** Shows the network's configuration.

**Syntax** `ifconfig`

**Type** Built in.

**Example**

```
mynos:/home/user$ ifconfig
e0: 52:54:00:12:34:56
    address 10.0.2.15 netmask 255.255.255.0
    gateway 10.0.2.2 dns 10.0.2.3
```

**See also** chapter 9, 9.2.

---

### JOBS

**Purpose** Lists the programs stopped or in the background.

**Syntax** `jobs`

**Type** Built in.

**Description** One line each: its number, its pid, `running` or
`stopped`, its command. They are this shell's: another terminal has its
own.

**See also** BG, FG, KILL, PS.

---

### KEYMAP

**Purpose** Shows or changes the keyboard layout.

**Syntax** `keymap [us|it]`

**Type** Built in.

**Description** Without an argument, prints the layout in use. `it` is
the Italian layout, with AltGr (or Ctrl+Alt) for `@ # [ ] { } ~ €`; `us`
the American one. The choice is kept on `/etc/keymap`.

**See also** chapter 6, 6.5.

---

### KILL

**Purpose** Ends processes.

**Syntax** `kill PID|SERVICE...`, `kill %JOB`, `kill -INT|-TERM|-KILL|-STOP|-CONT PID|%JOB...`

**Type** Built in.

**Description** Each argument is a pid, or the name a service registered
(`fatfs`, `llm`...), which stands for its process. The process ends at
once (no program handles signals: it is killed, status 137). A job
(`%1`) ends with all it started. `-STOP` stops a process and `-CONT`
continues it, as Ctrl-Z and `fg` do; `-INT` ends it as Ctrl-C does
(status 130). `init` (pid 1)
and the drivers cannot be killed. A service `init` started comes back
(chapter 11, 11.7); SERVICE stops a package's for good.

**Examples**

```
kill 43
hello > /tmp/h.txt & kill $!
kill fatfs
kill -STOP %1
```

**See also** JOBS, PS.

---

### KILO

**Purpose** A small text editor, in C.

**Syntax** `kilo FILE`

**Type** Program (`/bin/kilo`, native).

**Description** Salvatore Sanfilippo's kilo, with two small changes for
MyNOS (in how it reads and saves files): Ctrl-S saves, Ctrl-Q quits
(three times if the file is modified), Ctrl-F finds. It is there to
show that an ordinary C program for a Unix terminal runs on MyNOS.

**See also** EDIT; chapter 8, 8.4.

---

### LLM

**Purpose** Asks a language model a question.

**Syntax**

```
llm [-p PROFILE] [-s SYSTEM] [-v] QUESTION...
llm -l
llm -u
```

**Type** Program (`/bin/llm.byte`).

**Description** Prints the model's answer. `-p` chooses a profile of
`/etc/secrets/llm.env`, `-s` gives a system prompt (one word: quote it), `-v`
adds the model's name and the tokens used, `-l` lists the profiles,
`-u` what each profile used today (UTC) and its daily limits.
Without a question, it is read from the input.

**Examples**

```
llm -l
llm Which year was OCaml born?
llm -p local -s 'Answer in one word.' Capital of Italy?
llm < question.txt
```

**See also** AGENT, ASK; chapter 12.

---

### LOG

**Purpose** Prints the kernel's log: its messages and the services'
(`Mynos.log`) since boot, the last 64 KB of them.

**Syntax** `log [-f]`

**Type** Program (`/bin/log.byte`).

**Description** Without options, prints what the kernel has kept. `-f`
then follows it: new messages appear as they are logged, until Ctrl-C.
The same messages go to the second serial port, as they always did.

**Example**

```
mynos:/home/user$ log
Welcome to MyNOS - v2026.11-71dc1d2
...
init: started fatfs.byte (pid 9)
fatfs: FAT32, 129022 clusters of 512 bytes, service fs/1 as fatfs
```

**See also** LOG_WINDOW, TRACE; chapter 11.

---

### LOG_WINDOW

**Purpose** The kernel's log in a window, followed as it grows.

**Syntax** `log_window`

**Type** Program (`/bin/log_window.byte`), graphical; the MyNOS menu's
**Log**.

**See also** LOG; chapter 10.

---

### LS

**Purpose** Lists directories.

**Syntax** `ls [-l] [-a] [PATH...]`

**Type** Built in.

**Description** Lists the entries of each directory (the current one by
default), sorted, directories followed by `/`; names starting with `.`
are not shown. A file is listed by its name. With `-l`, each line has
the kind (`d` a directory, `l` a symbolic link, `p` a pipe) and the
permissions, how many names it has, the size (in bytes below 10,000, else in
KB, `397K`) or `dir`, the date of the last change (in the machine's time zone; `-` where none is
kept), the name, and after `->` what a link says.
On the terminal the names are coloured, as Linux's `ls` does:
directories blue, programs green, links cyan. Into a file, a pipe or `$(...)`, they
are plain text.

**Examples** `ls`, `ls -l /home/user`, `ls /*.cma`

**See also** CD, FILES; chapter 7.

---

### MAPCAT

**Purpose** Tries the external pager.

**Syntax** `mapcat FILE...`, `mapcat -c FILE...`, `mapcat -t FILE`,
`mapcat -a PAGES [BUDGET]`, `mapcat -w FILE TEXT`, `mapcat -p FILE`,
`mapcat -s`

**Type** Program (`/bin/mapcat.byte`).

**Description** Through `pagerd` (module `Pager`): with files, maps each
into memory and writes it out, every page read from the file when first
touched; `-c` compares each mapping with the file read as usual (`the
same` or `DIFFERENT`); `-t` times a page through the pager and read as
usual. `-a` asks for memory of so many pages (and sets `pagerd`'s
budget first), writes each page and reads them all back: with more
pages than the budget they go through `/var/swap`. `-w` writes TEXT at
the start of FILE through a shared mapping, `-p` changes a private one
(the file must not change). `-s` prints what `pagerd` has done:
mappings, pages given and refused, in memory and the budget, swapped
out and in, written back.

**Examples** `mapcat -c /bin/ocamlc.byte`, `mapcat -a 1000 64`, `mapcat -s`

**See also** PS (`ps -f`); appendices B.14 and E.16.

---

### MD5SUM

**Purpose** Prints files' MD5 sums, to check a copy.

**Syntax** `md5sum FILE...`

**Type** Built in.

**Description** For each file, its MD5 sum in hexadecimal, two spaces and
its name, as Linux's `md5sum` prints them: a file copied to or from MyNOS
(`scp`, a card) compared with its original on the other machine, without
copying it back. MD5 tells a damaged copy from a good one; it is no
protection against a copy changed on purpose.

**Examples**

```
mynos:/home/user$ md5sum /home/user/kernel8.img
3f8e2c...  /home/user/kernel8.img
```

---

### MKDIR

**Purpose** Makes directories.

**Syntax** `mkdir DIRECTORY...`

**Type** Built in.

**Description** In `/home/user` and in `/tmp`; `/` is read-only.

**See also** RMDIR.

---

### MOUNT, UMOUNT, BIND, DF, EJECT, NS

**Purpose** The mount table: where each file service is.

**Syntax** `mount`, `mount [-r] SERVICE PATH`, `umount PATH`,
`bind [-r] FROM TO`, `df [-h]`, `eject [DRIVE]`, `ns`, `ns new [COMMAND ARGS...]`,
`ns -p PROFILE [NAME=VALUE...] [COMMAND ARGS... | -- PROGRAM ARGS...]`

**Type** Program (`/bin/mount.byte`; `umount`, `bind`, `df`, `eject`, `ns`: scripts
that run it).

**Description** Through `mountd` (module `Mount`, mount/1). `mount`
alone prints the table of the shell's namespace; with a service and a
path it puts the service's files there (any service that speaks fs/1;
`-r`: read-only), replacing what was there. `umount` takes it away.
`bind` makes `TO` show what `FROM` is: a folder at another path. `df`
prints each mounted service's size, used and free space, in KB (`-h`:
K, M, G). `eject usb0` (or `/mnt/usb0`) makes a USB drive ready to be taken
out: all is written, its folder unmounted, the drive let go until it is
plugged in again; refused, with their names, while programs have files open
there. Alone, it lists the drives. (`umount` only takes the folder away.)
`ns` prints the namespace's number and its table; `ns new`
runs COMMAND (a shell without one) in a namespace of its own, a copy of
this one: what it mounts, binds or registers stays there. `ns -p` runs
it confined, in a namespace made from `/etc/profiles/PROFILE` whose
folders the file services hold it to, and whose services are the only
ones it reaches, with those `/etc/fences` adds (7.10); a mount or a bind
there is asked of you (`approve`). The system's table comes from `/etc/fstab` at
boot.

**Examples** `mount -r memrofs /system`, `umount /system`,
`bind /home/user/notes /n`, `df -h`, `eject usb0`, `ns new ls /tmp`

**See also** LS; sections 7.10 and 18.1; appendix E.19.

---

### MV

**Purpose** Moves or renames a file.

**Syntax** `mv SOURCE DESTINATION`

**Type** Built in.

**Description** If `DESTINATION` is a directory, the file goes into it.
Within one file service it is renamed; between two (`/tmp` and `/home/user`)
it is copied, then removed.

**Examples** `mv a.txt b.txt`, `mv /tmp/out.txt /home/user`

**See also** CP, RM.

---

### OCAML

**Purpose** The OCaml toplevel.

**Syntax** `ocaml`

**Type** Built in name for the program `/bin/shell.byte`.

**Description** Phrases typed, ended by `;;`, are compiled and run.
Module `Shell` is open (`ls ();;`, `run "hello.byte" [];;`, `sh ();;`);
the system's interface is module `Mynos`. `#quit;;` or Ctrl-D comes back
to `sh`.

**See also** OCAMLC; chapter 8, 8.1.

---

### OCAMLC

**Purpose** The OCaml bytecode compiler, inside MyNOS.

**Syntax** `ocamlc [OPTIONS] FILE.ml...`

**Type** Program (`/bin/ocamlc.byte`), the standard compiler, OCaml 5.5.2.

**Description** Compiles OCaml programs into bytecode that runs on
MyNOS. To use MyNOS's library (`Mynos`, `Net`, `Gui`...), add `-use-prims
/lib/ocaml/primitives mynos.cma`; for threads, also `unix.cma threads.cma
-noautolink`.

**Examples**

```
ocamlc -o /home/user/hello.byte /home/user/hello.ml && /home/user/hello
ocamlc -use-prims /lib/ocaml/primitives mynos.cma -o p.byte p.ml
```

**See also** EDIT, OCAML; chapter 8, 8.5–8.7.

---

### PACKAGES

**Purpose** The packages, in a window.

**Syntax** `packages`

**Type** Program (`/bin/packages.byte`), graphical.

**Description** Opens the Packages window: the packages of the index,
the installed ones marked; for the one chosen, its description and
Install, Upgrade, Run, Remove; Update index. Each button runs `pkg` and
shows its output.

**See also** PKG, GUI; chapter 10, 10.14.

---

### PING

**Purpose** Checks that a machine answers.

**Syntax** `ping HOST [COUNT]`

**Type** Built in.

**Description** Sends `COUNT` echo requests (3 by default), one a second,
and prints each round trip time, or why there was none (`timeout`, after
two seconds). `HOST` is an address or a name.

**Examples**

```
mynos:/home/user$ ping 10.0.2.2 2
reply from 10.0.2.2: time 0 ms
reply from 10.0.2.2: time 0 ms
```

**See also** HOST, IFCONFIG; chapter 9, 9.3.

---

### PKG

**Purpose** Installs packages: demos and programs from the web.

**Syntax**

```
pkg list [-i | -c CATEGORY]
pkg categories
pkg search WORD
pkg info NAME
pkg install [-s] NAME...
pkg remove [-f] NAME...
pkg optimize [-u | -f] NAME...
pkg use SERVICE [PROVIDER]
pkg update
pkg upgrade
pkg check [-o | NAME]
pkg boot
```

**Type** Program (`/bin/pkg.byte`).

**Description** Reads the index of the packages' repository
(`ctrl-z-bg/mynos-packages` on GitHub, or the one `MYNOS_PKG_URL`, or
else the first line of `/usr/local/pkg/url`, names) and keeps a copy in `/usr/local/pkg/index.json`; `update` reads it
again. `install` first says what the package and those it needs take: how much to
download, how much on the disk, how much is free there; if the disk has not the
room, it stops with nothing done. (On a FAT disk symbolic links are copies, and
count.) Then it downloads each package's archive (on the console or a
Terminal, a bar shows how much has come: not when the output goes to a
file; for the Packages window, given `MYNOS_PKG_PROGRESS=FILE`, `pkg`
writes `NAME RECEIVED TOTAL` into `FILE` as it comes, and removes it at
the end), checks its size and
BLAKE2b hash against the index, reads it through (a damaged archive, or one
the disk has no room for, is refused, and an older version stays), unpacks it in `/usr/local/pkg/NAME` and puts
its program in `/usr/local/bin`, on `PATH`: the bytecode it holds if this
MyNOS can run it, otherwise (or with `-s`) the program compiled from its
sources by `ocamlc`; the packages it needs come first, and its commands
(scripts of one line, `#!PROGRAM`) go beside it. `remove` deletes them,
and with them the packages installed only because they needed them; it
refuses a package that others need (`-f`: all the same). A package may
have *services*, which `init` starts when it is installed and at each
boot, and stops when it is removed (SERVICE), and *scripts* of `sh`'s, run
when it is installed and removed, which may start, stop and restart
services (doc/decisions/package-services.md).
A *native* package (in the index of this MyNOS's native generation,
`index-1.0.json` for 1.0, which `pkg` reads before
`index.json`: DOSBox-X, ScummVM) holds programs for one processor: `pkg`
takes the archive for this machine's (`i386`, `x86_64`, `aarch64`), from
the URL the index gives (a GitHub release's asset: redirects followed),
a `.tar.gz`, checked, then unpacked; its commands in `/usr/local/bin` are
scripts `#!!PROGRAM ARGS` that run the program where it is, in
`/usr/local/pkg/NAME`; its configuration files are copied where it looks
(only if not there yet, and kept when it is removed). `optimize` does not apply to it. A package may be native on
some processors and bytecode on the others (the emulators, native on the
Raspberry Pis): `pkg` takes the native one where there is one.
A package of *pkgsrc*'s (NetBSD's collection of Unix programs, built for
MyNOS: doc/decisions/pkgsrc.md) is native too, a `.tgz` with its packing
list (`+CONTENTS`): its files go where pkgsrc built them to be, in
`/usr/local` (`bin`, `lib`, `share`, `etc`...), its own list and scripts in
`/usr/local/pkg/NAME`, to remove it; the packages it needs (`@pkgdep`)
first; its symbolic links (a library's names) and hard links made, or
copies where the disk has none (FAT); the examples of its configuration
copied into place if not there yet (its install script's `# FILE:` lines),
and removed with it only if still as they were. `pkg` refuses one whose
files another package has (another pkgsrc package's, or a command of one of
MyNOS's own), and one of MyNOS's packages whose command is a pkgsrc
package's file.
A package may *provide* a service in the place of the system's own: JavaScript
(`js`), the system's `jsd` unless another is installed. Installed, it serves
at once if no page is open, else from the next boot or after `service restart
js`; removed, or if it keeps failing, the system's serves again. `use js`
lists the providers and which is in use; `use js PROVIDER` chooses one, for the
next boots too.
A package may need a MyNOS of some version or later (`info` says which),
and native programs run only on the MyNOS *generation* they were built for:
each generation has its own list of them, and `pkg` refuses a package this
MyNOS cannot run, before it downloads it. After the system itself is
upgraded to another generation, `list -i` says which installed packages no
longer run, and `upgrade` installs them again, built for it (those made by
`optimize` go back to their bytecode, and are compiled again if they can
be).
`upgrade` reads the index and installs the newer versions (and a
version built again, another archive), never an older one than is installed; `boot`, run by `init`, upgrades
when `/usr/local/pkg/autoupgrade` is there (`PKG=local tools/run-demo.sh`,
appendix H.9); `search`
looks in names, descriptions and categories. Each package has a
category, of a list the index gives (productivity, internet, multimedia,
games, emulators, programming, system, documentation, demos; a category
may have no package yet): `categories` lists them, each with its
packages, `list -c CATEGORY` the packages of one (its name or title),
and `info` says a package's. `list` marks the installed
packages, with their version when it is older than the index's;
`list -i` lists the installed packages only, from `/home/user`, without the
network. `optimize` compiles an installed package's programs to native
code, here, from the sources it keeps in `/usr/local/pkg/NAME/src`, with
MyNOS's own native compiler: the package `ocamlopt`'s (`pkg install
ocamlopt`, x86-64, AArch64 and the i386), else `/usr/local/ocaml/bin/ocamlopt` (on a
Raspberry Pi's card, unless it was made with `TOOLCHAIN=0`; on x86-64 and
AArch64 in QEMU, on the disk the build makes, unless built with
`TOOLCHAIN=0`; appendix H):
`PROG.opt` beside
`PROG.byte` in `/usr/local/bin`, which `sh` prefers, and the commands'
scripts name it; tens of seconds on a Pi 4, a program several times as
fast. A package optimized already, for this MyNOS, is not compiled
again (`optimize -f` compiles it all the same: after a new compiler);
`optimize -u` (or `--undo`) goes back to the bytecode; an upgrade
compiles a native package again. Status 0
on success, 1 on an error (`pkg: REASON`), 2 for a bad command line.

`check NAME` says whether an installed package's native programs were built for
this MyNOS (`pkg upgrade` replaces those that were not); the shell asks it
when a package's program has crashed. `check` alone goes through every
installed package, a line each: its version, its kind (`bytecode`,
`optimized`: compiled here by `optimize`, `native`: a native package,
`pkgsrc`, `data`) and `ok`, or what is wrong with its native programs:
built for another MyNOS (`pkg upgrade` makes them again), a program
missing, or another processor's; status 1 if any is wrong. `check -o`
also compiles each bytecode or optimized package as `optimize` would,
into `/tmp`, nothing installed: `ok, compiles`, or `pkg optimize would
fail` and why (the compiler's messages shown as it goes), as when a
package uses a module of the Mynos library newer than the installed
`ocamlopt`'s.

**Examples**

```
pkg list
pkg install 2048
pkg list -i
pkg info windtree
pkg optimize zxspectrum
MYNOS_PKG_URL=http://10.0.2.2:8000/ pkg install -s windtree
pkg install dosbox-x
pkg remove 2048
```

`dosbox-x`, a PC with DOS in a window of the graphical session, takes on its command
line the folder that is to be its drive C: `dosbox-x -fastlaunch ~/dos` opens at
`C:\>`, in the folder `dos` of your home, which must be there. Without `-fastlaunch` it may
first ask, in the Terminal, which folder to work in. F12 and F together give
it the whole screen, and back.

**See also** FETCH, PACKAGES, WHICH; chapter 9, 9.8; chapter 10, 10.14;
appendix H, H.9.

---

### PLAY

**Purpose** Plays sound: media files and tones.

**Syntax** `play [-s SEC] FILE` · `play -t HZ [MS]` · `play -v [LEVEL]`

**Type** Program (`/bin/play.byte`).

**Description** Plays a media file and returns when it has played: MP3,
Ogg (Vorbis, Opus or FLAC), Opus, FLAC, M4A and MP4 (AAC, MP3 or Opus),
WebM (Opus or Vorbis), AAC (ADTS) and WAV files (PCM, IEEE float, A-law,
mu-law). The media service, `mediad`, reads the file's format from its
name and its first bytes, decodes it and plays it through `soundd`,
resampled to the card's 44100 Hz stereo; more than two channels are
mixed down to two. `-s` starts `SEC` seconds in. `-t` plays a tone of `HZ` for `MS` milliseconds
(200); `-v` sets the volume (0 to 100) or prints it. Several programs may
play at once: `soundd` mixes them. On a Raspberry Pi 4 or 400 the sound
is the HDMI screen's (appendix E.15). Without a sound card (`--no-sound`,
a PC without a Sound Blaster 16, a Pi without a screen that takes sound)
it says so and ends with status 1; a file it cannot play, with
`mediad`'s reason. Ctrl-C ends it, and its sound.

**Example**

```
mynos:/home/user$ play -t 440 500
mynos:/home/user$ play /home/user/hello.wav
mynos:/home/user$ play /home/user/song.mp3
mynos:/home/user$ play -s 90 /home/user/song.mp3
mynos:/home/user$ play /home/user/notes.txt
play: /home/user/notes.txt: not a media type mediad plays
mynos:/home/user$ play -v 50
volume 50
```

**See also** appendix E, E.15; `doc/decisions/media.md`.

---

### PS

**Purpose** Lists the processes.

**Syntax** `ps [-f | -t PID]`

**Type** Built in.

**Description** One line per process: pid, parent, threads, `io` for a
process with the hardware privilege, its name, and the names it
registered (its services). `ps -f` lists instead the page faults the
kernel resolved for each process: pages allocated at their first use
(`alloc`) and pages copied on a write (`cow`); the last line counts
them for the whole system since boot (appendix B.7). `ps -t PID` lists
that process's threads: each one's id, the processor time it used (in
milliseconds, counted at the timer's ticks) and the name it gave itself
(`Thread_info.set_name`; empty if none): in a program of several
threads, which one works (appendix A).

**See also** KILL, SYSTEM; chapter 11, 11.1.

---

### PWD

**Purpose** Prints the current directory.

**Syntax** `pwd`

**Type** Built in.

---

### REBOOT

**Purpose** Restarts the machine.

**Syntax** `reboot`

**Type** Script (`/bin/reboot`): `shutdown -r`.

**See also** SHUTDOWN.

---

### RECORD

**Purpose** Records from the microphone into a WAV file.

**Syntax** `record [-r HZ] FILE.wav [SECONDS]` · `record -i`

**Type** Program (`/bin/record.byte`).

**Description** Writes what the microphone hears to `FILE.wav` (stereo,
16-bit, 44100 Hz, or `HZ` from 8000 to 96000) for `SECONDS`, or until
Ctrl-C; a file interrupted so plays as far as it got, to within a second.
One program records at a time: another is refused, and told which process
records. `-i` says whether there is a microphone and who records now. The
microphone is on only while a program records. There is one in QEMU with
a virtio sound card, the host's own: `ARCH=x86_64 tools/run-demo.sh`
gives it where the host's sound is PipeWire's (`MIC=0`: none; `MIC=1`:
with another sound system too); a Raspberry Pi has none yet.

**Example**

```
mynos:/home/user$ record -i
a microphone, 44100 Hz, 2 channels; nobody records
mynos:/home/user$ record /home/user/voice.wav 5
record: recording into /home/user/voice.wav (44100 Hz, stereo)
record: 5.0 s in /home/user/voice.wav
mynos:/home/user$ play /home/user/voice.wav
```

**See also** ENCODE, PLAY; appendix E, E.15; `doc/decisions/sound.md`.

---

### RECORDINGS

**Purpose** The recordings window.

**Syntax** `recordings [FILE]`

**Type** Program (`/bin/recordings.byte`), graphical.

**Description** Shows a recording of the event recorder as a timeline
or as a list of calls: `FILE`, else `/tmp/agent.trc`, else
`/tmp/last.trace`. It can also record a command.

**See also** SYSTEM, TRACE; chapter 11, 11.4.

---

### RM

**Purpose** Removes files.

**Syntax** `rm FILE...`

**Type** Built in.

**Description** Removes each file; there is no `-r`, and directories are
removed with `rmdir`. Nothing can be removed from `/`.

**See also** RMDIR.

---

### RMDIR

**Purpose** Removes empty directories.

**Syntax** `rmdir DIRECTORY...`

**Type** Built in.

---

### SCREENSAVER

**Purpose** Shows the Labyrinth when nobody is there, then turns the
screen off.

**Syntax** `screensaver` | `screensaver X Y` | `screensaver off` |
`screensaver when`

**Type** Program (`/bin/screensaver.byte`), graphical.

**Description** Alone, shows the Labyrinth now. `X Y`: the Labyrinth
after `X` minutes without a key or the mouse, the screen off after `Y`
(more than `X`; `0.5` is half a minute), from now on and at the next
sessions: kept in `/home/user/.screensaver`. Until then, 10 and 20. `off`:
neither. `when`: what is set. Any key or the mouse brings the screen
back; that key goes to no program. If the first user has a password, it
is asked then.

**Example**

```
mynos:/home/user$ screensaver 5 15
screensaver: the Labyrinth after 5 minutes, the screen off after 15
```

**See also** GUI; chapter 10.18.

---

### SCREENSHOT

**Purpose** Saves the graphical session's screen as a PNG.

**Syntax** `screenshot [-d SECONDS] [-c | FILE]`

**Type** Program (`/bin/screenshot.byte`).

**Description** Reads the screen as the display composed it (a viewer of
display/1, appendix E.14) and writes it to `FILE` (`/tmp/screen.png`),
after `-d` seconds if given; with `-c`, on the clipboard instead, to paste
(in Files: a new file). 8-bit RGB, not compressed (2.3 MB at
1024x768). While it reads, the top bar says SHARED. Outside the
graphical session it says so and ends with status 1. In the graphical
session the Print Screen key does the same, into
`/home/user/screenshot-YYYYMMDD-HHMMSS.png` (the time in the machine's time zone).

**Example**

```
mynos:/home/user$ screenshot -d 5 /home/user/desk.png &
mynos:/home/user$ gui
```

**See also** GUI; chapter 10.

---

### SERVICE

**Purpose** The services `init` supervises: lists them, starts, stops and
restarts them, chooses what starts at boot, shows what each wrote.

**Syntax**

```
service [list]
service status NAME
service start|stop|restart NAME...
service on|off|default [-f] NAME...
service log [NAME [LINES]]
```

**Type** Built in.

**Description** Without arguments (or `list`), a line for each service:
its name, its state (`running`; `ended`, by itself; `stopped`; `failed`;
`off`, not started at boot), whether it starts at boot (`always`: an
essential one; `on`; `off`), its pid, how long it has run, how many times
`init` started it again, and its package (`-`: the system's). `status`
says all of it for one, with its command line, its memory and what it
needs and what needs it. `start` starts one that is not running and waits
until it is ready; `stop` ends it, until it is started again or the next
boot; `restart` ends one and starts it again from its file.

The boot has two phases (`/sbin/init.rc`'s `await disk`): the first,
before the disk, is essential (mountd, consoled, the disks' drivers,
fatfs, secretsd, logd...) and so is the shell: they are restarted, never
stopped nor turned off. The drivers are turned on or off at boot only.
`on` and `off` choose whether one starts at boot, from the next boot, in
`/etc/services` (lines `on NAME`, `off NAME`); `default` takes its line
out. Stopping or turning off a service that others need (`needs`
lines of `init.rc`: `uvcd` needs `usbd`, `httpd` `netd`...) asks first;
`-f` does not ask. A package's service may be off at boot by default
(nettools's `sshd` and `ipcd`).

`log` lists the services that wrote something this boot; with a name, its
last lines (all that are kept, 300, or LINES): its messages in the
kernel's log, what it wrote on its output, and `init`'s lines about it.
`logd` keeps them, and writes them to `/var/log/services/NAME.log`.

A service with more than one provider (`js`: PKG, `pkg use`) has a line
for each: one is `running`, the others `standby`, or `next` (its turn,
once the service is restarted); `restart js` changes to it, and the pages
open lose their scripts. A package's scripts use it too. Status 1 if
`init` refuses, with its reason.

**Examples**

```
service
service status httpd
service off uvcd
service on sshd; service start sshd
service log netd 20
```

**See also** KILL, LOG, PKG, PS; appendix E.17; the Services window's Manage tab (10.8).

---

### SERVICES

**Purpose** The service explorer.

**Syntax** `services`

**Type** Program (`/bin/services.byte`), graphical.

**Description** Lists every typed service the registry knows (but the
terminal windows' consoles), their requests from their own
descriptions, and makes a form to call any of them.

**See also** chapter 10, 10.8.

---

### SH

**Purpose** The command shell.

**Syntax**

```
sh
sh -l
sh FILE [ARGUMENT...]
sh -c COMMANDS
```

**Type** Program (`/bin/sh.byte`).

**Description** Without arguments, an interactive shell (this one).
`sh FILE` runs a script, its arguments in `$1`, `$2`..., `$#`; `sh -c`
runs commands (`sh -c COMMANDS NAME ARGUMENT...`: `$0`, `$1`...). `sh -l`
is a login shell: it starts in `$HOME` (`/home/user`); `init` starts the
console's `sh -l` and starts it again when it ends, and a Terminal
window runs one too. Programs started by `sh -c CMD > FILE` write into `FILE` too.
A command that is a script whose first line is `#!PROGRAM ARGS` runs as
`PROGRAM ARGS SCRIPT` and its arguments (`#!/bin/sh.byte`: a script of sh's;
a package's commands, which tell themselves apart by the script's name);
`#!!PROGRAM ARGS` runs `PROGRAM ARGS` and its arguments, without the
script's path (a native package's commands: the program as if typed).

**Examples**

```
sh /home/user/setup.sh one two
sh -c 'cd /home/user; ls'
```

**See also** SOURCE; 13.2.

---

### SHELL

The program behind `ocaml` (`/bin/shell.byte`). See OCAML.

---

### SHUTDOWN

**Purpose** Turns the machine off, or restarts it.

**Syntax** `shutdown [-r]`

**Type** Program (`/bin/shutdown.byte`).

**Description** Asks `init`, which ends the graphical session if one is
on, then turns the machine off (QEMU ends) or, with `-r`, restarts it.
If the machine does not turn itself off, MyNOS says it can be turned off
now. For a user who is no administrator it is done at once at the
machine with nobody else in; else an administrator is asked, for two
minutes (6.14).

**See also** EXIT, REBOOT; chapter 6, 6.13.

---

### SLEEP

**Purpose** Waits.

**Syntax** `sleep SECONDS`

**Type** Built in.

**Description** `SECONDS` may have decimals (`sleep 0.5`).

---

### SMBFS

**Purpose** A NAS's or a Windows machine's shared folder (SMB) at
`/net/NAME`.

**Syntax** `smbfs [-U USER] [-W DOMAIN] //HOST[:PORT]/SHARE NAME`,
`smbfs -l [-U USER] [-W DOMAIN] HOST[:PORT]`, `smbfs -u NAME`

**Type** Program (`/bin/smbfs.byte`).

**Description** Logs in to HOST (a name netd resolves or an address)
and serves SHARE as the file service `smbfs-NAME`, mounted at
`/net/NAME` while it runs (start it with `&`); every program reads and
writes it as its own files. `-l` lists HOST's shared folders, a line
each: the name, its kind (disk, printer), its comment. `-u` unmounts
`/net/NAME` and ends its `smbfs`. Without `-U`: the login Files kept for
HOST (`/etc/secrets/smb/`), else anonymous (a guest). The password:
`MYNOS_SMB_PASSWORD` in the environment, the one kept, else asked on the
terminal, not shown. SMB 2 (2.0.2, 2.1; signed when the server
requires it); SMB1 only with a server that offers nothing newer. Files'
Network place (10.9) does all this with a click.

**Example**

```
mynos:/home/user$ smbfs -l 192.168.1.99
dialect SMB1 (NT LM 0.12) guest
Volume_1	disk
mynos:/home/user$ smbfs //192.168.1.99/Volume_1 nas &
smbfs: //192.168.1.99/Volume_1 (SMB1 (NT LM 0.12), as a guest) at /net/nas
```

### SOURCE

**Purpose** Runs the commands of a file in this shell.

**Syntax** `source FILE [ARGUMENT...]` or `. FILE [ARGUMENT...]`

**Type** Built in.

**Description** Like `sh FILE`, but in the current shell: a `cd` or a
variable set in the file stays set afterwards.

**Example**

```
mynos:/home/user$ echo 'echo script $1 $#' > /tmp/s.sh
mynos:/home/user$ source /tmp/s.sh c
script c 1
```

**See also** SH.

---

### SYSTEM

**Purpose** The System window: MyNOS as it runs.

**Syntax** `system [FILE] [--lesson LESSON]`

**Type** Program (`/bin/system.byte`), graphical.

**Description** Draws the hardware, the kernel, the drivers, the
services and the programs, one box per live process; replays `FILE`, a
recording, on it. `--lesson` (used by the Tour) shows it as a lesson
written in the Tour's format.

**See also** RECORDINGS, TOUR; chapter 11, 11.5.

---

### TERMINAL

**Purpose** A terminal window with its own shell.

**Syntax** `terminal`

**Type** Program (`/bin/terminal.byte`), graphical.

**Description** Runs `sh` in a window of 80 x 25 at first, resizable,
with 1000 lines of scrollback. Closing it ends its `sh`.

**See also** chapter 10, 10.6.

---

### TEXT

**Purpose** The text editor of the graphical session. **Syntax** `text
[FILE]`. **Type** Program (`/bin/text.byte`), graphical.

**Description** One file in a resizable window: New, Open, Save, Save
as, Find; OCaml files coloured. The menu's Text, and Files' Edit, open
it. **See also** EDIT, FILES; chapter 10, 10.9.

---

### TIMEZONE

**Purpose** The machine's time zone, chosen in a window.

**Syntax** `timezone`

**Type** Program (`/bin/timezone.byte`), graphical; Settings' **Time zone...**.

**Description** The time there now, and all the zones: type some of a name
to find it, click it to set it (an administrator). As `date zone NAME`.

**See also** DATE; chapter 10, 10.7.

---

### TOUCH

**Purpose** Creates empty files, or changes files' dates.

**Syntax** `touch [-d DATE] FILE...`

**Type** Built in.

**Description** Creates each file if it does not exist; one that exists
gets the date of now. With `-d` the date given: `YYYY-MM-DD`, `YYYY-MM-DD
HH:MM[:SS]` (in the machine's time zone) or `@SECONDS` since 1970.

---

### TOUR

**Purpose** Lessons on how an operating system works.

**Syntax** `tour`

**Type** Program (`/bin/tour.byte`), graphical.

**Description** Lists the lessons of `/share/tour.txt` and `/home/user/tour.txt`;
each runs a command under the recorder and replays it in the System
window.

**See also** chapter 11, 11.6.

---

### TRACE

**Purpose** Records what the whole system does.

**Syntax**

```
trace [-m MACHINES] [-o FILE] COMMAND...
trace [-m MACHINES] -s SECONDS [-o FILE]
trace show FILE
trace calls FILE
trace json FILE OUT
trace measure FILE
```

**Type** Program (`/bin/trace.byte`).

**Description** `trace COMMAND` runs the command (with `sh -c`), records
every message, process and interrupt meanwhile, saves the recording
(`/tmp/last.trace`, or `-o FILE`) and prints the calls. `-s` records the
whole system for some seconds. `show` prints a recording's events,
`calls` its calls, nested, with their durations and marks; `json` writes
it for Perfetto. One recording at a time. `-m pc,pi400` records those
machines too (their `traced`, imported as `pc/trace`) and joins the
recordings into one: each machine's clock placed on this one's, the
messages between them joined (22.8); `show`, `calls` and `json` take
such a file as well. `measure` says what the agents' tasks in a
recording cost the machines: the time, each machine's tasks, model
calls and tokens, the messages and bytes between the machines, and the
balance of the work (12.13).

**Examples**

```
trace cat /home/user/hello.txt
trace -o /tmp/h.trc ls /home/user
trace calls /tmp/agent.trc
trace json /tmp/h.trc /home/user/h.json
trace -m pc -o /home/user/both.trace agent -d "what is in pc's /home/user?"
trace measure /home/user/both.trace
```

**See also** RECORDINGS, SYSTEM, TRACED; chapter 11, 11.2, 22.8.

---

### TRACED

**Purpose** Lets other machines record this one.

**Syntax** `traced &`

**Type** Program (`/sbin/traced.byte`): a service, `trace` (protocol
`trace/1`, module `Tracing`).

**Description** Serves this machine's recorder: `start` (for at most so
many seconds), `stop`, and the events recorded, in pieces. `trace -m`
calls it from another machine through the IPC bridge, once
`/etc/ipc/exports` exports it (`trace full pi400`) and that machine
imported it (`ipc import pc trace`). One recording at a time; it ends by
itself when its time is over (an hour at most) and keeps 16 MB of
events. A machine that proved no key may not record. Started by hand.

**See also** IPC, TRACE; 22.8.

---

### TRUE

**Purpose** Succeeds: does nothing, with status 0.

**Syntax** `true`

**Type** Built in.

**See also** FALSE.

---

### UNSET

**Purpose** Removes variables.

**Syntax** `unset NAME...`

**Type** Built in.

**See also** ENV, EXPORT.

---

### USER

**Syntax** `user [list]`, `user add NAME [GROUP...]`, `user remove NAME`, `user delete NAME`,
`user password [NAME]`, `user groups NAME GROUP...`, `user rename NAME OTHER`, `user open`

The people who may use this MyNOS (6.14; `/etc/users`). All but the list and one's own
password are an administrator's. `remove` leaves the files in `/home/NAME`; `delete`
takes them away for good, and always asks a person first. The groups: `admin`
(administrators; there is always one), `shared` (`/home/shared`), `llm` (the
language models), `room` (the microphone and the camera, also when another user or
nobody of theirs is at the screen); a line `group NAME NUMBER` in `/etc/users` makes another.
`open` lists the services that users' programs opened to the others, as they are looked
up: `chat@ale`.


### VERSION

**Purpose** Prints the system's version: the year and month it was
built, and the commit it was built from.

**Syntax** `version`

**Type** Built in.

**Example**

```
mynos:/home/user$ version
MyNOS 2026.11-71dc1d2
```

**See also** the boot's first line, `Welcome to MyNOS - v...`.

---

### VNCD

**Purpose** The graphical session's screen over VNC, for a client on
another computer.

**Syntax** `vncd [-p PORT] [-a ADDRESS] [-v]`

**Type** Program (`/sbin/vncd.byte`).

**Description** Serves RFB 3.8 on `PORT` (5900) to connections from
MyNOS itself (`127.0.0.1`): from another computer, through `ssh -L
5900:127.0.0.1:5900` (chapter 10.16). The client sees the screen as
composed (it waits for the session if none runs) and types and points as
MyNOS's keyboard and mouse do; the top bar says REMOTE meanwhile. Of MyNOS's own
programs only `ssh -L` and `httpd` may connect, and `vncd` itself must be
started by a person: from a shell, not by another program. `-a`
admits `ADDRESS` too, with no password: QEMU's host, `10.0.2.2`, through
a forwarding of QEMU's. `-v` prints more. One client at a time, a new
one taking the place of the one before; pixels raw, only those that
changed, in the client's format (true colour).

**See also** SCREENSHOT, GUI; chapter 10.16; appendix E.14.

---

### WELCOME

**Purpose** The welcome window.

**Syntax** `welcome`

**Type** Program (`/bin/welcome.byte`), graphical.

**See also** GUI; chapter 10, 10.1.

---

### WHICH

**Purpose** Tells what a command name is.

**Syntax** `which NAME...`

**Type** Built in.

**Description** For a built-in, prints `NAME: built in`; for a program,
its file. The status is 1 if one of the names is neither.

**Example**

```
mynos:/home/user$ which ls fetch
ls: built in
/bin/fetch.byte
```

---

### WIFI

**Purpose** A Raspberry Pi's Wi-Fi: its state, the networks in range,
joining one, leaving it.

**Syntax** `wifi [scan | connect NAME [PASSPHRASE] | disconnect | on | off]`

**Type** Built in.

**Description** Alone, whether the Wi-Fi is connected, to which network
and with what signal. `scan` lists the networks in range (about ten
seconds), the strongest first, `*` before the one connected. `connect`
joins a network: WPA2 with its passphrase (8 to 63 characters), an open
one with an empty one; without PASSPHRASE it is asked, not shown, and
stays out of the shell's history (Enter alone: an open network); it leaves the current one first, waits up to fifteen
seconds, and says why when it fails (the passphrase not accepted, no
such network in range). A network joined is remembered in
`/etc/secrets/wifi.env` and joined again at the next start; netd asks for an
address on it by DHCP (`ifconfig`). `disconnect` leaves it (it stays
remembered). `off` turns the Wi-Fi off: no network joined, scans
refused, until `on`, which joins the network remembered again; it is
remembered across starts (`ENABLED=0` in `/etc/secrets/wifi.env`). While the
Wi-Fi is not connected (off, left, out of range), a cable plugged into a
Pi 4 or 400 is taken within a second: netd goes on with the Ethernet
until the next start. The requests go to wifid (protocol `wifi/1`, module
`Wifi`); on a machine without a Wi-Fi that MyNOS drives (a PC, QEMU)
the command says so. Quote a name with spaces; a passphrase given on
the command line goes in single quotes (`$`, spaces, quotes, `\`... are
the shell's).

**Example**

```
mynos:/home/user$ wifi scan
scanning...
  NAME                               SIGNAL   CH  SECURITY
  home                              -48 dBm    6  WPA2
  cafe                              -71 dBm   11  open
mynos:/home/user$ wifi connect home 'my passphrase'
connecting to home...
connected to home (remembered in /etc/secrets/wifi.env); the address comes by DHCP (ifconfig)
mynos:/home/user$ wifi
connected to home (-48 dBm)
```

**See also** WIFI_WINDOW, IFCONFIG; chapter 9, 9.2.

---

### WIFI_WINDOW

**Purpose** The Wi-Fi in a window: the networks in range, joining one.

**Syntax** `wifi_window`

**Type** Program (`/bin/wifi_window.byte`), graphical; the top bar's network
panel's **Wi-Fi networks...** on a Raspberry Pi's Wi-Fi.

**Description** Scans when it opens and on **Scan**; a network chosen,
its passphrase (shown as `*`, **Show** shows it) and **Connect** (or
Enter); **Disconnect**; **Turn off** and **Turn on**. As `wifi`, whose
requests it makes. On a Pi whose network is the cable, the panel's
button is there too: the window says so.

**See also** WIFI; chapter 10.

## 13.4 Files of the RAM disk that are not commands

`PATH` includes `/`, so every program of the RAM disk can be typed by
name, and Tab offers them all. These are not meant to be started by
hand:

| Name | What it is |
|---|---|
| `init` | the first program, started at boot; it reads `init.rc` and starts the services: not to be started again |
| `ata`, `consoled`, `displayd`, `netd`, `soundd` | drivers, started by `init` with the `io` privilege; started from `sh` they have none: `ata` says so and stops, the others are ended at their first access to the hardware (status 139) |
| `pagerd` | the external pager, a driver too (B.14) |
| `fatfs`, `tmpfs`, `clipboard`, `llmd` | services, started by `init` and restarted by it (chapter 11, 11.7) |
| `httpd` | the web server, started by `init`; `httpd [-w] [DIR [PORT]] &` starts another, on another port; it receives files too (`curl -T`) (chapter 9, 9.7); `/screen` shows the graphical session's screen in a browser, through `vncd` (chapter 10.16); `/approvals`, the agents' questions (chapter 12.6) |
| `ocamlrun` | the OCaml runtime, which `sh` uses to run every `.byte` program |
| `primitives`, `runtime-launch-info` | data files for `ocamlc`, not programs: `sh` does not offer them as commands |
