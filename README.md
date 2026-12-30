<p align="center">
  <img src="doc/website/img/mynos-logo.jpg" alt="The MyNOS Minotaur, drawn by Luigi Ferrini (2003)"><br>
  <sub>Logo by Luigi Ferrini</sub>
</p>

# MyNOS

> The MyNOS project aims at developing a new and different operating
> system, based on high-level languages. MyNOS will be based on the
> OCaml bytecode interpreter. We'd like to explore microkernel
> architecture and new language definition too.

MyNOS was born between 2002 and 2004 as an experimental operating system
for 32-bit x86: a small microkernel in C and assembly, drivers and
services running as user processes, and the OCaml bytecode interpreter
ported on top of it, so that programs would be written in a high-level
language rather than in C. Development stopped at the end of 2004.

In 2026 it was taken up again with the help of AI (Claude, through
Claude Code). The original system was rebuilt and moved to OCaml 5.5,
and it kept growing from there. Today MyNOS runs on 32-bit and 64-bit
x86 and on 64-bit ARM, with several processors, in QEMU and on the
Raspberry Pi 3, Zero 2 W, 4, 400, 5 and 500. The kernel is still the
small one in C; most drivers and services are OCaml programs.

## What makes it different

- **Typed services that describe themselves.** Every service speaks a
  typed protocol over IPC and can be asked what it speaks; each one is
  also a folder under `/svc`
  ([typed IPC](doc/manual/17-typed-ipc.md)).
- **One network of machines.** A service of another MyNOS is called as
  a local one, over WireGuard, and the caller's identity travels with
  the call ([guide](doc/guides/mynos-network.md),
  [remote IPC](doc/guides/remote-ipc.md)).
- **A system you can watch.** Every message between processes can be
  recorded; the System window draws the architecture live and replays a
  recording as arrows through the kernel
  ([watching the system](doc/manual/11-watching.md)).
- **Agents that ask first.** `agent` carries out tasks with the
  system's typed services as tools, and can run in a fence (a namespace
  per process: only the folders it was given); it asks before anything
  that changes things, in a window or from Telegram
  ([language models](doc/manual/12-language-models.md),
  [the fence](doc/guides/agent-fence.md)).
- **Programmable from inside.** The OCaml toplevel, the bytecode and
  native compilers, and an editor run inside MyNOS; services are
  ordinary OCaml programs.
- **Its own applications.** Ariadne, a web browser (HTML, CSS,
  JavaScript); Orpheus, a media player; MSX and ZX Spectrum emulators
  as services, and Zeta, a language for Z80 games
  ([emulators](doc/manual/25-emulators.md)); a BASIC home computer;
  Studio, an OCaml editor.

## MyNOX: Unix on the same kernel

MyNOX is a second image of this repository, not a second system: MyNOS's
kernel, init, services and library, unchanged, with BusyBox's shell and
Unix's tools on top instead of MyNOS's own, plus ssh, a C compiler, make,
git and an X session. It is an experiment, and a stress test: whether
the minimal architecture and its POSIX layer can carry a Unix system.
What it needed went into MyNOS for both: BusyBox's testsuite found
defects of the POSIX layer, `ps` made `/proc` a service, Emacs and tmux
(trials from pkgsrc) brought descriptors passed between programs.

It runs on x86-64, the i386 and AArch64. Start with the
[MyNOX guide](doc/guides/mynox.md); the design is in
[`systems/mynox/README.md`](systems/mynox/README.md).

## Try it

**In your browser:** [ctrl-z-bg.github.io/mynos](https://ctrl-z-bg.github.io/mynos/)
runs the 32-bit MyNOS on [v86](https://github.com/copy/v86), a PC
emulated in JavaScript: the commands, the graphical session and its
Tour. There is no network there, and so no language models or agent;
nothing is kept.

**With QEMU:** the [Releases](https://github.com/ctrl-z-bg/mynos/releases)
page has MyNOS 1.0, the 32-bit system of the book; install QEMU
(`apt install qemu-system-x86`, `brew install qemu`...), then:

```
tar xzf mynos-*.tar.gz && cd mynos-*/ && ./run-mynos.sh
```

The current system (64-bit, the network, the agents) is built from
source: see [Building](#building).

**On a Raspberry Pi:** `tools/make-sd-raspi.sh` makes a card for any of
the Pis above, with the packages you name.

Once it has booted: `help` lists the commands, `gui` starts the
graphical session, and its Tour explains how the system works.

## Screenshots

| | | |
|---|---|---|
| ![The graphical session](doc/screenshots/welcome.png) | ![The System window](doc/screenshots/system.png) | ![The shell](doc/screenshots/shell.png) |
| The graphical session: every window a process, drawing in memory it shares with the display server | The System window: the architecture as it is now, from the hardware up | The shell, in OCaml, and its processes |

`tools/screenshots.sh` takes them again.

## Documentation

- [**The MyNOS Manual**](doc/manual/README.md), written against the
  code: [introduction](doc/manual/01-welcome.md) and history,
  [user's guide](doc/manual/05-installation.md),
  [programmer's guide](doc/manual/14-c-and-ocaml.md),
  [how it works inside](doc/manual/appendix-a-microkernel.md).
- [**Guides**](doc/guides/README.md): one result each, step by step.
- [**The tutorial**](https://github.com/ctrl-z-bg/mynos/blob/tutorial/tutorial/README.md),
  on the `tutorial` branch: write MyNOS's 32-bit microkernel yourself,
  in nine steps, each built and checked in QEMU.
- [`doc/STATUS.md`](doc/STATUS.md), the architecture and the current
  state; [`doc/JOURNAL.md`](doc/JOURNAL.md), what was found on the way,
  bug by bug; [`doc/decisions/`](doc/decisions/), the design decisions.

## Building

Builds run in containers with [podman](https://podman.io/) (gcc 14,
musl, OCaml 5.5); QEMU runs on the host.

```sh
tools/containers/build-image.sh dev    # once
tools/build-all.sh                     # i386
tools/build-x86_64.sh                  # x86-64
tools/build-aarch64.sh                 # AArch64
tools/run-demo.sh                      # boot it in QEMU (ARCH=x86_64 or aarch64)
tools/run-tests.sh                     # the test suite, headless
```

Language models are optional: copy [`llm.env.example`](llm.env.example)
to `llm.env` (ignored by git) and put your keys in it; `run-demo.sh`
gives it to the system. The details are in
[appendix H](doc/manual/appendix-h-building.md).

## Branches

`main` is the current MyNOS; `next` the work in progress, merged into
`main` once the test suites pass on the three architectures; `v1.x` is
the 32-bit MyNOS of the book (tag `v1.0-book`) and its fixes;
`tutorial`, the kernel tutorial.

## What's inside

| Directory | Contents |
|---|---|
| [`mynos-core/`](mynos-core/) | The microkernel: boot, memory, processes and threads, the scheduler on several processors, IPC, system calls; `kernel/arch/` for i386, x86-64 and AArch64 |
| [`mynos-lib/`](mynos-lib/) | The library of programs: system calls, files and console over IPC, and the OCaml library `Mynos` with typed IPC |
| [`mynos-runtime/`](mynos-runtime/) | The OCaml 5.5 runtime, unchanged, plus a MyNOS `main()` |
| [`init/`](init/), [`sh/`](sh/), [`shell/`](shell/) | `init` and its supervisor, the command shell, the OCaml toplevel |
| [`services/`](services/) | The drivers and the services: disks, USB, Wi-Fi, sound, display, file systems, mounts, the network, secrets, logs, language models, agents |
| [`gui/`](gui/) | The graphical session's programs |
| [`ariadne/`](ariadne/) | Ariadne, the web browser |
| [`pkg/`](pkg/), [`packages/`](packages/) | The package manager, and the packages' sources (published in [mynos-packages](https://github.com/ctrl-z-bg/mynos-packages)) |
| [`tools/`](tools/), [`tests/`](tests/) | Building, running and testing |
| [`doc/`](doc/) | The manual, the guides, the decisions, the journals |

Low-level design notes from 2002 are in
[`mynos-core/doc/MyNOS-note.txt`](mynos-core/doc/MyNOS-note.txt).

## Authors

[Cesare Zavattari](https://github.com/bradstallion),
[Alessandro Tommasi](https://github.com/aaaaale) and
[Tommaso Schiavinotto](https://github.com/Teudimundo). Originally hosted on
SourceForge (`sourceforge.net/projects/mynos`).

Logo by Luigi Ferrini (2003).

Some code in `mynos-core/kernel/idt.[hc]` and `pic.[hc]` is derived from
gazos-0.2 by Gareth Owen (see [`mynos-core/CREDITS`](mynos-core/CREDITS)).
`mynos-core/kernel/3parts/` contains code taken from other projects, such as
the delay loop calibration by Ramon van Handel. The OCaml runtime (OCaml
5.5's, built in the container and linked in `mynos-runtime/`) is by Xavier
Leroy and others, © INRIA.

## License

As with Linux, the system is under the GPL and the programs written for it
may have any license. [`COPYING`](COPYING) says it in full:

- the kernel, the services and the system programs: the GNU General Public
  License, version 2 or (at your option) any later version, with a note: a
  program that uses MyNOS through its system calls and its services' IPC
  messages is not a derived work;
- the libraries that go inside programs (`mynos-lib/`, `mynos-runtime/`,
  `graphics/`, the Python library `python/mynos/`): the GNU Lesser General Public License, version 2.1, with
  the OCaml static linking exception, as OCaml's runtime
  ([`mynos-lib/COPYING.LIB`](mynos-lib/COPYING.LIB));
- the applications (`packages/`, `ariadne/`, Zeta's examples): the MIT
  license ([`packages/LICENSE`](packages/LICENSE)), except a package made
  from code of others, which keeps that code's license (each spec's
  `LICENSE`);
- the documentation (`doc/`, but the book): Creative Commons Attribution
  4.0, its examples of code MIT ([`doc/LICENSE`](doc/LICENSE));
- the code under `third_party/` keeps its own (see each directory's
  README); the OCaml runtime is INRIA's, LGPL with the same exception.

Until December 2026 (v1.0-book, the `v1.x` branch) all of MyNOS was under
the GPL-2.0-or-later.
