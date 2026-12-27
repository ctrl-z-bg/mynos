# 6. First steps at the console

When MyNOS has started, the screen belongs to **`sh`**, the command
shell. This chapter shows how to talk to it: how to type commands and
correct them, which commands there are, how to stop a program or leave
one running, how to use a second terminal, and how to turn the machine
off. Files have a chapter of their own (chapter 7).

## 6.1 The prompt

```
  mynos:/home/user$ _
```

The **prompt** says that `sh` is waiting for a command. Between the
colon and the dollar sign is the **current directory**, here
`/home/user`, your home (`/home/cesare` if you gave the name `cesare` at a new
card's first start: 6.14): the console's shell and the Terminal's start
there (they are *login shells*, `sh -l`). Type a command, press Enter, and `sh` runs it; when it has
finished, the prompt comes back.

`sh` is a small shell in the style of the Unix shells, written in OCaml
(`sh/sh.ml`). MyNOS has a second, very different shell, the OCaml
toplevel, which `ocaml` starts (chapter 8). The console itself, the
keyboard and the screen, is a service of its own, `consoled`.

## 6.2 Your first commands

Type `help` and press Enter. `sh` prints a short summary of everything it
knows. Then try these, one at a time:

```
  mynos:/home/user$ echo hello world
  hello world
  mynos:/home/user$ pwd
  /
  mynos:/home/user$ which ls edit
  ls: built in
  /bin/edit.byte
  mynos:/home/user$ free
  2012032 KB free
```

`echo` repeats its words; `pwd` prints the current directory; `which`
says where a command comes from; `free` prints the free memory. Now
`ps`, which lists the processes:

```
  mynos:/home/user$ ps
    pid  ppid thr io  name            services
      0     0   1     kernel
      1     0   4 io  ocamlrun        power
      2     0   1 io  registry        registry
      3     0   1 io  memrofsd        memrofs
      5     1   3 io  consoled        console
     ...
      9     1   1     fatfs           fatfs
     ...
     17     1   1     sh
```

Each line is a process: its number (`pid`), its parent's, its number of
threads, `io` if it may touch the hardware, its name, and the names it
registered as a service. Process 1, shown as `ocamlrun`, is `init`, an
OCaml program run by the bytecode interpreter; process 17 is the shell
you are typing to.

## 6.3 Built-in commands and programs

A command is either **built into** `sh` or a **program**: a file that
`sh` starts as a new process.

| Built in | What it does |
|---|---|
| `help` | the summary |
| `cd`, `pwd` | change, print the current directory (chapter 7) |
| `version` | the system's version (also the boot's first line) |
| `ls [-l] [-a]`, `cat`, `cp`, `mv`, `rm`, `mkdir`, `rmdir`, `touch` | files (chapter 7) |
| `echo WORDS` | print the words |
| `export NAME=value`, `unset NAME`, `env` | variables |
| `which NAME` | where a command comes from |
| `source FILE` (or `. FILE`) | run the commands of a file in this shell |
| `free` | free memory |
| `nproc` | the number of processors (4 on x86-64, 1 on the i386) |
| `ps`, `kill PID` or `kill SERVICE` | processes (6.10) |
| `keymap [us\|it]` | the keyboard layout (6.4) |
| `ifconfig`, `ping HOST [COUNT]`, `host NAME` | the network (chapter 9) |
| `wifi [scan \| connect NAME [PASSPHRASE] \| disconnect \| on \| off]` | a Raspberry Pi's Wi-Fi (chapter 9) |
| `ask REQUEST` | a command proposed by a language model (chapter 12) |
| `clear` | clear the screen |
| `true`, `false` | succeed, fail |
| `exit [N]` | leave the shell (6.13) |
| `ocaml` | start the OCaml toplevel (chapter 8) |

Programs are files. `sh` looks for a name in the directories of the
variable `PATH`, which is `/usr/local/bin:/bin:/sbin`: first `/usr/local/bin` (yours, on the
disk), then the RAM disk's `/bin` (the commands) and `/sbin` (the services). It tries the name as it is, then with
`.byte` added, so `edit` finds `/bin/edit.byte`. A bytecode file is run by
`ocamlrun`; a file that starts like an ELF program is run directly.

| Program | What it is |
|---|---|
| `edit FILE`, `kilo FILE` | text editors (chapter 8) |
| `ocamlc` | the OCaml compiler (chapter 8) |
| `hello` | a small test program |
| `trace` | the event recorder (chapter 11) |
| `log [-f]` | the kernel's log, since boot (`-f`: follow it) |
| `fetch URL` | HTTP and HTTPS (chapter 9) |
| `pkg` | packages: demos and programs from the web, installed in `/usr/local/bin` (chapter 9) |
| `llm`, `agent` | language models (chapter 12) |
| `gui` | the graphical session (chapter 10) |
| `shutdown [-r]` | turn the machine off, or restart it |

The current directory is **not** in `PATH`. To run a program of the
current directory, name it with a `/`: `./hello` runs `hello.byte` of
the current directory, while `hello` alone runs `/bin/hello.byte` of the
RAM disk. A program you want to call by its name from anywhere goes into
`/usr/local/bin`.

After every command, `$?` holds its **exit status**: 0 for success.
`sh` itself uses 127 for "command not found", 130 after Ctrl-C and 137 for a program ended
by Ctrl-C or `kill`.

```
  mynos:/home/user$ nosuch; echo $?
  sh: nosuch: command not found
  127
```

## 6.4 Several commands, quotes and variables

```
  mynos:/home/user$ X=5; echo "x is $X" 'and $X'
  x is 5 and $X
  mynos:/home/user$ true && echo yes || echo no
  yes
```

- `;` separates commands; `A && B` runs B only if A succeeded, `A || B`
  only if A failed.
- `NAME=value` sets a variable, `$NAME` or `${NAME}` uses it. Inside
  `"double quotes"` variables are replaced, inside `'single quotes'`
  nothing is. Every variable is given to the programs `sh` starts.
- `#` begins a comment, to the end of the line.
- `sh FILE ARGS` runs a file of commands (a script), where `$1`, `$2`...
  are its arguments and `$#` their number; `source FILE` runs it in the
  current shell, so that its variables and `cd` stay.

The language is that of the standard Unix shell, `sh`: scripts written for
it run here, if the programs they call exist.

```
  mynos:/home/user$ for f in /home/user/*.ml
  > do
  >   if grep -q Printf "$f"; then echo "$f prints"; fi
  > done
  /home/user/hello.ml prints
  mynos:/home/user$ area() { echo $(( $1 * $2 )); }
  mynos:/home/user$ echo "a page is $(area 21 29) cm2"
  a page is 609 cm2
```

(`grep` is in the package `utils`.) When a line begins something it does
not end, the prompt becomes `>` until it is ended; Ctrl-C gives it up.
Chapter 13, 13.2, has the whole language.

## 6.5 The keyboard

The keyboard starts as a US keyboard. For an Italian one:

```
  mynos:/home/user$ keymap it
```

`keymap` alone says which layout is in use; `keymap us` goes back. The
choice is saved on the disk (`/etc/keymap`) and comes back at the next
boot.

On the Italian layout, the characters that are not on the keys are
typed with **AltGr**, the right Alt key, or with **Ctrl + Alt** on
keyboards without one:

| AltGr + | gives | | AltGr + | gives |
|---|---|---|---|---|
| `è` | `[` | | `+` | `]` |
| `7` | `{` | | `0` | `}` |
| `8` | `[` | | `9` | `]` |
| `ò` | `@` | | `à` | `#` |
| `ì` | `~` | | `'` | `` ` `` |
| `5` or `e` | `€` | | `\` | `¬` |

Accented letters are shown on the screen, and reach programs as UTF-8.
The screen is the PC's text mode, whose font has the accented
lower-case letters; MyNOS redraws six of its characters at boot for À
È Ì Ò Ù and €. A character the font cannot draw is shown as `?`.

## 6.6 Correcting the line

`sh` lets you move along the line and change it before pressing Enter:

| Key | Effect |
|---|---|
| Left, Right | move by one character |
| Ctrl-Left, Ctrl-Right (or Alt-B, Alt-F) | move by one word |
| Home or Ctrl-A, End or Ctrl-E | to the start, to the end of the line |
| Backspace, Delete | erase before, under the cursor |
| Ctrl-K | erase to the end of the line |
| Ctrl-U | erase to the start of the line |
| Ctrl-W | erase the word before the cursor |
| Ctrl-L | clear the screen |
| Up, Down | the previous, the next line of the history (6.7) |
| Ctrl-R | search the history: type part of a line; Ctrl-R again for an older one, Enter runs it, another key edits it, Ctrl-G gives up |
| Tab | complete (6.8) |
| Ctrl-C | abandon the line |
| Ctrl-D | on an empty line: leave the shell (6.13) |

A line longer than the screen scrolls sideways.

Other programs that read lines from the keyboard (the OCaml toplevel,
`cat` reading what you type) get the console's own, simpler editing:
Left and Right, Home or Ctrl-A and End or Ctrl-E to move, Backspace and
Delete, Up and Down (or Ctrl-P and Ctrl-N) for the history, Enter, and
Ctrl-D for "end of input". A line has at most 255 characters.

## 6.7 The history

Press Up: the last command comes back, ready to be run again (Enter) or
changed. Up again goes further back, Down forward again.

`sh` keeps its history in `/home/user/.sh_history`, and reads the last 200
lines of it when it starts, so the commands of earlier sessions come
back too. The lines typed to other programs, the toplevel's phrases for
example, have a history of their own, the last 64 lines, kept by
`consoled` and the terminal windows in `/home/user/.history`. Without a
disk, both live only until the machine stops.

## 6.8 Completing with Tab

Type the start of a name and press Tab: `sh` completes it as far as it
can.

- At the start of the line it completes **commands**: the built-ins and
  the programs of `PATH`.
- Anywhere else it completes **file names**, with their directory:
  `cat /home/user/RE` and Tab gives `cat /home/user/README.TXT `.

A complete name gets a space after it, a directory a `/`. A name with a
space (or a character the shell reads, such as `$` or `&`) is completed
between double quotes: `cat /home/user/my` and Tab gives
`cat "/home/user/my file.txt" `; a directory's quote stays open, so that Tab
goes on inside it. Tab also completes inside quotes you have opened
(`cat "/home/user/my f`). When several names fit, Tab completes their common
part, and a second Tab lists them:

```
  mynos:/home/user$ sh            (Tab, Tab)
  sh        shell     shutdown
  mynos:/home/user$ sh_
```

## 6.9 Looking back

The screen has 25 lines. What scrolls off the top is not lost: the last
500 lines are kept. **Shift + Page Up** shows the previous page, with
the number of lines back in the top right corner (`[-24]`); **Shift +
Page Down** comes forward again. Any other key, or any output, brings
back the live screen. The full-screen editors have a screen of their
own, which is not kept.

## 6.10 Stopping a program; programs in the background

**Ctrl-C** ends the program `sh` is waiting for:

```
  mynos:/home/user$ trace -s 30
  ^C
  mynos:/home/user$ echo $?
  130
```

`sh` tells the console which program it is waiting for; on Ctrl-C the
console interrupts that program and all it started, which ends them (a script and the program it runs, every command of a
pipe), and drops what had been typed for it. What followed on the line
(`trace -s 30; ls`) does not run. If the program had changed the screen
(colours, a hidden cursor, a full screen of its own), `sh` puts it back.

A program may do something else on Ctrl-C (it handles the signal, `SIGINT`:
appendix D.8). **The OCaml toplevel** ends the phrase that is running, or
the line being typed, says `Interrupted.` and stays, with everything
defined in it. A second Ctrl-C within a second ends such a program all the
same. The editors `edit` and `kilo` take Ctrl-C and Ctrl-Z as ordinary
keys: they end with Ctrl-Q, and nothing is lost by a stray Ctrl-C.

**Ctrl-Z** stops the program instead: it stays in memory as it is, and
does nothing until you continue it, with `fg` (in the foreground again) or
`bg` (in the background, while you go on typing). `jobs` lists the
programs stopped or in the background:

```
  mynos:/home/user$ ocaml
  # let x = 42;;
  val x : int = 42
  # ^Z
  [1] 33 stopped  ocaml
  mynos:/home/user$ ls /home/user
  ...
  mynos:/home/user$ fg
  ocaml
  x;;
  - : int = 42
```

(The prompt `#` was printed before the stop: `ocaml` does not print it
again.) `fg`, `bg` and `kill` take a job's number, the one in brackets:
`fg 1`, `kill %1`. A program with a window, started from a terminal, stops
too: its window stays, and does not answer. Leaving `sh` with programs
stopped, it says so once; `exit` again ends them.

A program can also be left running from the start: put `&` after it. `sh`
prints its number and its pid, and `$!` holds the pid:

```
  mynos:/home/user$ trace -s 30 &
  [1] 18
  mynos:/home/user$ echo $!
  18
  mynos:/home/user$ kill $!
  mynos:/home/user$
  [1] 18 done, status 137  trace -s 30
```

When a program in the background has ended, `sh` says so (`done`, and
its status) the next time you press Enter. `&` runs one program, not a
pipe, and a built-in command after `&` runs in the foreground as usual.

`kill` ends a process by its pid, or by the name of the service it
registered, as `ps` shows it:

```
  mynos:/home/user$ kill fatfs
  mynos:/home/user$ ls /home/user
  README.TXT
```

`init` starts a service that ended this way again, within a second: its
clients find it by its name, and go on. `init` itself (`kill 1`) and
the drivers cannot be killed: `kill: 1: not allowed (init, or a
driver)`.

## 6.11 A second terminal: the serial port

QEMU's window is a PC screen, without copy and paste. MyNOS can use the
terminal on your computer as a second console. Start it with:

```
SERIAL=1 tools/run-demo.sh
```

The terminal is connected to MyNOS's second serial port. It shows
everything the screen shows, and what you type there goes to MyNOS as
if typed on its keyboard: there is one console, with two keyboards and
two screens. Line editing, Tab, the history and Ctrl-C work from both.
Your terminal's own scrollback and fonts are used, and accented letters
travel as UTF-8.

Some differences:

- The terminal also shows the messages of the kernel and of the
  services (`init: started ...`, `process 18 (trace) killed by 5`),
  which the screen does not.
- Ctrl-C goes to MyNOS. To stop QEMU, type **Ctrl-A, then X**, or close
  the window.
- MyNOS believes its screen is 80 columns by 25 lines: make the terminal
  that size before using `edit` or `kilo`.
- `SERIAL=1 tools/run-demo.sh -- -display none` opens no window at all.

## 6.12 Copy and paste

QEMU's window cannot paste text from your computer into MyNOS (MyNOS's
own clipboard serves its windows, chapter 10). With `SERIAL=1` (6.11) your terminal's copy and paste work:
select text, copy it, paste it into the terminal, and MyNOS receives it
as typed. Several lines pasted at once run one after the other, as if
each had been typed and followed by Enter.

Inside MyNOS, `edit` moves whole lines with Ctrl-K (cut) and Ctrl-U
(paste) (chapter 8), and the graphical session's Files window copies
files (chapter 10).

## 6.13 Leaving the shell, turning off

`exit`, or Ctrl-D on an empty line, ends `sh`. `init` then starts a new
one at once, in the root directory: the greeting and the prompt come
back. This is also how to start afresh with a clean set of variables.

To turn the machine off:

```
  mynos:/home/user$ shutdown
  MyNOS: turning the machine off.
```

and QEMU ends. `reboot` restarts MyNOS instead: the kernel boots
again, `/tmp` is empty, and `/home/user` keeps your files (chapter 7).

## 6.14 More than one person

A MyNOS alone with you asks for nothing: the console and the windows are the
**first user's**, already in, an administrator. The name is `user`, or the one you
gave at a new card's first start: then the home has it too, `/home/NAME`. To let somebody else in, add them:

```
  mynos:/home/user$ user add ale
  New password:
  Again:
  ale, 1001: /home/ale. It may enter by ssh, or with: su ale
  mynos:/home/user$ user
  user              1000  /home/user           admin,shared  (no password: the console only)
  ale               1001  /home/ale            shared
```

Ale enters by `ssh` (9.9) and finds a home of her own, `/home/ale`. (`/home/user`
is for each person a second name of their own home, for the programs that have it
written in them.) `/tmp` and `/etc/secrets` show her files only.
Nobody reads the other's home, an administrator neither (`sudo`, below, does).
`/home/shared` is for all.

| | an administrator | another user |
|---|---|---|
| their own files and programs | yes | yes |
| `/etc`, `/usr/local`, packages, services, the network's settings | at once | read only; `pkg install` asks an administrator |
| `shutdown` | at once | at once if alone at the machine; else an administrator's password, or asks one |
| the screen | the first user | no: `gui` gives a desktop of their own (10.19) |
| the microphone, the camera | who is at the screen | the same; from afar, in the group `room` |
| `trace` | everybody's programs | their own programs |
| the language models | yes | in the group `llm` |

What is asked waits two minutes; an administrator answers with `approve`, the
Approvals window or Telegram.

**Turning the machine off.** Ale, at the screen with nobody else in, turns it off or
restarts it like anybody. If somebody is in (a program of theirs runs: a window left
open, `ssh`), **Shut down** and **Reboot** in her menu open a window that says who would be
interrupted, and takes an administrator's password; Cancel, and nothing happens. By
`ssh`, `shutdown` asks an administrator.

**The commands.** `user add NAME`, `user remove NAME` (the files stay), `user delete
NAME` (the files too: a person is always asked), `user password`, `user groups NAME
GROUP...` (`admin` makes an administrator; there is always one), `user rename`.
`su NAME` makes this shell theirs, with their password. `sudo COMMAND` runs a
command as the system, for an administrator, with one's own password, asked again
after five minutes; without a password set, you are asked to confirm it.

**Sharing.** What is yours is yours alone until you share it, and to share it you ask
nobody. Files: `/home/shared`. A program that serves others: it opens its port with one
line (24.27), and the others find it as `chat@ale`, never as `chat`: that is always
one's own, or the system's. `user open` lists what is open, and whose.

**The microphone and the camera** hear and see the room, so they are for who sits
there. An administrator may let somebody use them from elsewhere, or while another
has the screen: `user groups ale shared room`, from ale's next login; taken away, it
ends at once. The screen does not say that somebody is listening.

> **THE MyNOS FACTOR — The console is a program you can replace.**
> On Unix, in canonical mode (the default), the line you are typing is
> edited by the terminal driver, in the kernel. In MyNOS the kernel only draws characters: `consoled`, an
> ordinary process, owns the keyboard, edits lines, keeps the history,
> knows the Italian layout and ends a program on Ctrl-C; `sh` edits its
> own line on top of it. A terminal window of the graphical session
> answers the same requests, so `sh` runs there unchanged, with no idea
> that its keyboard is now a window.
