# MyNOS — Project Status

> The MyNOS project aims at developing a new and different operating
> system, based on high-level languages. MyNOS will be based on the
> OCaml bytecode interpreter. We'd like to explore microkernel
> architecture and new language definition too.

This document has two parts. **Architecture** describes how the system is
built and changes rarely. **Current state** describes what works, what
doesn't, and the known shortcuts. It changes as work progresses.
Actionable work is tracked in beads (`bd list`); this document refers to
issues by ID instead of keeping its own TODO lists. The story of what was
found along the way, bug by bug, is in `doc/JOURNAL.md` (shared with
`main`), `doc/JOURNAL-next.md` (the work of this branch, `next`: the
ports, SMP, the Raspberry Pis) and `doc/JOURNAL-apps.md` (the
applications, from `main`).

Last updated: 2027-01-02

---

## Architecture

### The idea

A minimal microkernel written in C and assembly for 32-bit x86, and on top of it
user programs written in OCaml, run by the OCaml bytecode interpreter
(`ocamlrun`) ported to run as an ordinary user process. Safety and abstraction
were meant to come from the language, not only from the hardware. Everything
else (drivers, filesystem, services) runs outside the kernel as processes
talking through IPC.

### Components

| Directory | What it is |
|---|---|
| `mynos-core/` | The microkernel: boot, memory, processes, threads, scheduler, IPC, syscalls; the architecture's own code in `kernel/arch/i386` (doc/decisions/arch.md) |
| `mynos-lib/` | User-space library wrapping the native MyNOS syscalls (`include/mynos.h`), and the OCaml library `Mynos` (`ocaml/`) |
| `services/` | User-space servers: `registry`, `console`, `keyboard`, `serial`, `fs/memrofs`; in OCaml: `tmpfs`, `ata` (disk driver), `fatfs` |
| `mynos-runtime/` | The OCaml 5.5 bytecode runtime for MyNOS: upstream runtime, unchanged, plus a MyNOS `main()` (dev toolchain) |
| `init/` | `init`, in OCaml: starts the services and the shell listed in `init.rc` |
| `shell/` | The shell: the OCaml toplevel (`shell.byte`) and module `Shell` (commands) |
| `system/` | The system RAM disk: `init`, `init.rc`, services, the shell, interfaces, programs |
| `editor/` | `edit`, the text editor, in OCaml on Notty |
| `sh/` | `sh`, a bash-like command shell, in OCaml |
| `pkg/` | `pkg`, the package manager, and the graphical session's Packages window (`doc/decisions/packages.md`) |
| `packages/` | The packages' descriptions (`NAME/spec`), built by `tools/pkg-build.sh` and published in ctrl-z-bg/mynos-packages |
| `graphics/` | OCaml's `Graphics` library (the `graphics` package's interface) in OCaml on `Display` and `Gfx`, and its test |
| `third_party/` | kilo (C editor), Notty and uutf (OCaml terminal UI), Num (OCaml big numbers), 2048-ml (a game for `Graphics`, the package `2048`), lwIP (TCP/IP), mbedTLS (TLS), Mozilla's certificate authorities, with their licenses and MyNOS changes |
| `mynos.mk` | Toolchain variables for user-space programs (`MYNOS_CC`, `MYNOS_LDFLAGS`) |

#### mynos-core — the microkernel

- **Boot:** multiboot compliant and loaded by GRUB. `boot/` contains a
  separate floppy-disk bootloader (`boot.asm`, `kernel.asm`) that is not used
  when booting with GRUB. `kernel/start.asm` enables paging and jumps to
  `mynos_main` (`kernel/main.c`). The kernel is linked at `0x200000`.
- **Memory** (`kernel/mem/`): each process has its own page directory. The
  first 1 GB of linear space is the kernel and is shared by every process.
  User code starts at 1 GB (`0x40000000`). The last page directory entries map
  the current process's page tables so the kernel can edit them (full layout in
  `mynos-core/doc/MyNOS-note.txt`). Physical pages are tracked with a bitmap
  (`physicalmem.c`); each process's free linear space is a list of areas
  (`lmemtrack.c`). The kernel allocator is `kmalloc`/`kfree` (`dynalloc.c`):
  size classes from 32 bytes to 2 KB, whole pages above, a header with a
  magic number on every block, blocks given zeroed; `HEAP_CHECK` adds
  poisoning of freed blocks and a count of blocks in use by caller.
  Pointers from processes are checked by `__mem_userArea` (user pages of
  the caller, never the kernel's) before the kernel reads or writes them.
  The RAM disk is mapped read-only from `0x40400000` in every process, by
  page tables shared between processes (up to 64 MB).
  `externalmem.c` lets the kernel manipulate another process's virtual memory.
  Fork uses copy-on-write.
- **Processes and threads:** a single hardware TSS. Context switching is done in
  software (`softtaskswitch.c`). The scheduler (`sched.c`) is a round robin
  run on the PIT at 100 Hz and whenever a thread blocks; the idle thread
  (process 0, `hlt`) runs only when nothing else is ready. Threads are
  supported (`threads.c`): MyNOS's native ones (`mynos_threadCreate`,
  sharing their creator's TLS) and, since 2026, Linux threads through
  `clone`, each with its own TLS, with `futex` behind the C library's
  pthreads (`lthreads.c`); OCaml 5's domains run on them. On the i386
  all threads share one CPU; on x86-64 they run on up to eight (four by
  default), under one big kernel lock (doc/decisions/smp.md). Processes are created from
  an ELF image (`createProcess` in `process.c`): at boot from the GRUB
  modules, and since 2026 by a process through the native `spawn` call,
  with real `argv`/`envp` on the Linux initial stack. A parent collects a
  child's exit status with `waitpid`/`wait4`. A process that ends gives
  everything back: its IPC objects and semaphores at once, its memory
  (pages, page tables, kernel stacks, `tss`) from the next context switch
  (`reapZombies`: it cannot free the stack it runs on), its descriptor and
  pid when the parent has collected the status. Slots are reused, pids
  never (a pid carries a generation). Exited
  threads leave their `tss` and kernel stack to the next thread.
- **Synchronization:** kernel semaphores (`sem.c`). Every thread has a private
  semaphore.
- **IPC** (`kernel/ipc/`): **ports** are used to establish connections, and
  bidirectional **channels** carry messages; each end of a channel has its
  own id (the listener's even, the connector's the next one), so two threads
  of one process can talk over a channel. Short messages (≤ 8 bytes) are
  copied; longer ones are mapped into the receiver page by page,
  copy-on-write (`MYNOS_IPC_SHARED`: shared, at any size). Port 0 is
  reserved for the registry.
- **Typed IPC** (`mynos-lib/ocaml/wire.ml`, `ipc.ml`;
  `doc/decisions/typed-ipc.md`): above the bytes, a service's protocol is an
  OCaml GADT of requests indexed by the type of their reply, and
  `Ipc.Make (Protocol)` gives a `call` whose result has the request's type
  and a `serve` loop. Values travel in a small format of our own (`Wire`:
  zigzag LEB128 ints, length-prefixed strings, variants as case numbers),
  checked when read: a malformed request gets an error reply, never a
  crash. Services are then callable from the toplevel
  (`Block.call d (Block.Read (0, 1))`). Every service speaks it: block/1,
  net/1, llm/1, display/1, fs/1 (the file services), registry/1 and
  console/1 (the last two, C structs since 2002, moved on 2026-11-18). C
  services and libmynos speak it through `mynos_wire.h`; a service that
  keeps a request waiting (a console read) decodes it with `Ipc`'s
  `decode` and answers later with `reply`.
- **Drivers in user space:** a process calls `mynos_driverRegister(name, irq, …)`
  for any IRQ but 0 (the timer) and 2 (the cascade), and gets a semaphore.
  On every interrupt of that line the kernel acknowledges the PICs, signals
  it (`V`), and if the CPU was idle switches to the driver at once. A line
  nobody registered for is masked; a driver's lines are freed when it ends
  (`kernel/irq.c`).
- **Two syscall interfaces:**
  - `int 0x90`: the native MyNOS API (send/recv, ports, semaphores, IRQs,
    threads, timer, stats, spawn). See `kernel/syscalls.c` and `mynos-lib`.
  - `int 0x80`: a **Linux-compatible** subset in `kernel/linux_syscalls.c`.
    This lets static Linux i386 programs run unmodified, so MyNOS needs no
    libc of its own: they were built with **dietlibc** originally, with
    **musl** today. In 2008 it covered `exit`, `fork`, `read`, `write`,
    `open`, `close`, `getpid`, `getppid`, `pause`, `times`, `mmap`, `munmap`,
    `llseek`; musl and modern OCaml added `set_thread_area` (TLS), `mmap2`,
    `writev`, `lseek`, `stat64`, `fstat64`, `exit_group`,
    `set_tid_address`, `mprotect`, the signal calls (accepted, no delivery
    yet), `kill`/`tkill`/`tgkill` on oneself, `waitpid`/`wait4`, threads
    (`clone`, `exit` of a thread, `futex`, `gettid`, `sched_yield`), and
    the clock and sleep calls
    (`kernel/time.c`: PIT ticks plus the CMOS clock read at boot). Unknown
    calls return `-ENOSYS`.

#### services

All services are linked statically against `libmynos` and placed at
`0x40000000`, with musl (`mynos.mk`).

- `registry`: maps names to ports, like a name server (`mynos_registry.h`).
  It serves one request at a time (2026; it used to start a thread per
  request). A name belongs to a namespace: the system's (0) is seen from
  all, another only from its own (mynos-ewyy.1).
- `mount` (`mountd`): the mount tables (`mynos_mount.h`, mount/1; module
  `Mount`): where a path lives, a file service and the path inside it,
  one table per namespace, the system's from `/etc/fstab`; `init.rc`'s
  first line (doc/decisions/filesystem.md, mynos-ewyy.1).
- `keyboard`, `serial`: drivers using `mynos_driverRegister` and port I/O.
- `console`: the console service (2026). Owns the keyboard, edits the line
  being typed (Backspace; Up/Down or Ctrl-P/Ctrl-N recall the last 64
  lines, kept in `/disk/.history` when there is a disk, so they survive a
  reboot) and gives lines to programs reading their standard input,
  through `read` in `mynos-lib/src/fileio.c` (`doc/decisions/terminal.md`).
  It replaces `keyboard` in the demo when built.
- `fs/memrofs`: a read-only in-memory filesystem. GRUB loads it as a module
  starting with the `.RAMDISK` magic. The image is built on the host with
  `fs/memrofs/tool/createDisk.c`. Protocol (2026):
  `mynos-lib/include/mynos_fs.h`, the file service protocol. Programs reach
  it through `open`, `read`, `lseek`, `stat`, `opendir`, ... of
  `mynos-lib/src/fileio.c`. The namespace is flat (names up to 63
  characters); `/`, `.` and the empty path name its only directory.
- `ata` (2026): **a disk driver written in OCaml** (`services/ata/ata.ml`):
  the first ATA disk, PIO with LBA28, polling, through the I/O ports; it
  serves sectors as the block service `ata0`, over typed IPC (protocol
  `Block.Protocol`, "block/1"; the client is module `Block` of the `Mynos`
  library).
- `fatfs` (2026): **the FAT filesystem of the disk, in OCaml**
  (`services/fatfs/fatfs.ml`), mounted at `/disk`: FAT16 and FAT32 as made
  by `mkfs.fat`, directories, 8.3 and VFAT long names, read and written,
  on top of the `ata` block service. The whole FAT is kept in memory and
  written to every copy after each change. The demo's disk is
  `system/disk.img` (FAT32, 64 MB, made once and kept).
- `netd` (2026): **the network** (`services/net/`): the lwIP 2.2.1 TCP/IP
  stack (`third_party/lwip`, BSD licence) and an NE2000 driver
  (`ne2k.c`, I/O ports, IRQ 9 for received frames) in one C process, so that a
  frame is a function call. DHCP (else QEMU's 10.0.2.15), ARP, IPv4, ICMP,
  TCP, DNS. Programs use it over typed IPC, protocol "net/1": module `Net`
  (`Config`, `Ping`, `Resolve`, `Connect`, `Listen`, `Accept`, `Send`,
  `Recv`, `Close`, `Set_timeout`, `Connect_tls`, and UDP: `Udp_bind`,
  `Send_to`, `Recv_from`), the first protocol with a C service, through
  `mynos_wire.h`. **TLS** (1.2 and 1.3): mbedTLS 3.6 LTS
  (`third_party/mbedtls`, used under GPL-2.0-or-later) under lwIP's
  `altcp` layer (its port adapted to 3.6); the server's certificate is
  checked against Mozilla's authorities (`/cacert.pem` on the RAM disk,
  from curl's `cacert.pem`) and the user's (`/disk/ca.pem`), and against
  the host name. Modules `Http` (HTTP/1.1 clients, `http://` and
  `https://`, chunked answers) and `Json`; the `fetch` program, a small
  curl (`fetch -i -H ... -d ... URL`). One lwIP thread; a second one receives the requests;
  requests that wait (`Recv`, `Accept`...) keep their channel open until
  lwIP's callback replies. `sh` has `ifconfig`, `ping`, `host`; `httpd`
  (`httpd/httpd.ml`, OCaml) serves `/disk/web` over HTTP with 8 worker domains
  (idle connections time out after 10 s), and
  `tools/run-demo.sh` forwards the host's port 8080 to it. It receives
  files too (mynos-god): `PUT` (`curl -T`) and an Upload form in each
  listing (multipart, saved as it arrives, a hidden file renamed when
  whole), from the host QEMU runs on (10.0.2.2 on QEMU's user network)
  or anyone with `httpd -w`; Host and Origin must name the server.
  Writing to `/disk` goes at about 800 KB/s under KVM (mynos-ipg: KVM
  exits for each word of `rep outsw`; reading is 12 MB/s).
- **Sound** (2026-11-22, `doc/decisions/sound.md`, mynos-7jn): the
  kernel keeps a DMA area at boot (64 KB below 16 MB on a 64 KB boundary,
  in the gap between its page directory and its image, else above 4 MB;
  call 29 `dmaArea` maps it for a driver). `soundd` (C, a driver) plays a
  Sound Blaster 16 by 16-bit auto-init DMA from it, IRQ 5, and mixes up to
  8 streams and 4 tones (22050 Hz, 16-bit stereo, halves of 46 ms; pauses
  in silence): protocol sound/1, module `Sound` (WAV files converted),
  `play` (files, tones, volume). QEMU: `SOUND=BACKEND` (run-demo.sh and
  run-mynos.sh choose the host's), `SOUND=wav:FILE` for the tests; v86
  plays it in the browser. Tested in the seventh boot (the recording's
  frequencies) and on v86 from Node. On a Pi 4 or 400, HDMI's sound
  (`services/sound/hdmi.c`, btq.12, 2026-11-28; decision's choice 6).
- **Packages** (2026-11-20, `doc/decisions/packages.md`, mynos-vcd):
  `pkg` (`pkg/pkg.ml`, on the RAM disk) lists, installs, removes the
  packages of the repository ctrl-z-bg/mynos-packages (`index.json`,
  ustar archives, from raw.githubusercontent.com; `MYNOS_PKG_URL` names
  another). An archive's size and BLAKE2b-256 are checked; its bytecode
  is installed in `/disk/bin` when its magic number and primitives are
  this runtime's, otherwise its sources are compiled by `ocamlc` inside
  MyNOS (`-s` forces it). The packages are described in `packages/` and
  built by `tools/pkg-build.sh` (into `tmp/packages` by
  `tools/build-all.sh`). A package may need others (installed first), be
  data only, or be several commands of one program (scripts `#!PROGRAM`,
  which `sh` runs); `pkg search`, `pkg upgrade`. Packages: `2048`,
  `windtree`, `utils` (grep, wc, head, tail, sort, uniq, find, du,
  hexdump, tree), `calc` (exact numbers, on Num), and games in a window:
  `mines`, `blocks`, `snake`, `sudoku`, `life`, `solitaire`; `view` (PNG,
  BMP, Netpbm) and `paint` (saves PNG, with a small deflate of their
  own); `zmachine`, an interpreter of Infocom's and Inform's stories
  (versions 1 to 5, 7, 8: Czech's and Praxix's tests pass); `wiki`
  (Wikipedia, in a window or the terminal), `feeds` (RSS and Atom),
  `manual` (the manual's chapters, `man NAME`, a window to read them),
  `scheme` (OCS, R5RS, `third_party/ocs`), `camlboy` (CAMLBOY, a Game
  Boy emulator in OCaml, `third_party/camlboy`: 60 frames a second under
  KVM; it comes with Tobu Tobu Girl), `zxspectrum` (MyNOS's ZX Spectrum
  48K, with GLAZX and Snake), `msx` (MyNOS's MSX1 and MSX2, Konami's SCC, C-BIOS, with Westen
  House), `bench` (how fast MyNOS is, a score; a tool for the agent),
  `nettools` (`ssh`, `scp`, `sshd` with SFTP, `ssh-keygen` in OCaml, OpenSSH's peers:
  curve25519, Ed25519, ChaCha20-Poly1305; `nc`, `dig`, `sntp`, `whois`,
  `portscan`),
  `zork1`, `zork2`, `zork3` (Infocom's story
  files, MIT since 2025, `third_party/zork`), `minotaur` (an original text adventure
  inside MyNOS). A package may give the agent
  a tool (`tool.json`: `wikipedia`, `calculate`) (mynos-vws).
  Tested in the seventh boot against the host's copy (`tools/net-peer.py
  files`). The graphical session's Packages window
  (`pkg/packages_window.ml`, in the MyNOS menu) lists them and runs `pkg`
  for Install, Remove, Update; `/disk/pkg/url` names another repository
  for both. The menu's Applications (`pkg/apps_window.ml`) lists the
  installed packages that open a window, and starts them (mynos-r33).
- **Language models** (2026, `doc/decisions/llm.md`, mynos-wsd): `llmd`
  (`services/llm/llmd.ml`, OCaml, no privilege) serves "llm/1" (module
  `Llm`: `Profiles`, `Chat` with tools and pictures, `Models`: what each
  profile's model can do; `Llm.ask`) with 4 worker domains.
  Optional: its configuration is `/disk/llm.env`, a `.env` file of
  profiles (`llm.env.example`; `tools/run-demo.sh` copies the host's
  `llm.env` into the disk), read at every request; without it, calls fail
  with "no model configured". Two adapters: `anthropic` (Claude's Messages
  API) and `openai` (Chat Completions: OpenAI, vLLM, Ollama...). Tool
  calls and results are translated; a provider's own blocks (Claude's
  thinking) travel back as `Opaque`. Pictures (`Image`, PNG, JPEG, GIF,
  WebP; after a tool's result, that result's) go to the models that take
  them (`LLM_<NAME>_IMAGES`, by default Claude's), and are refused for the
  others; `Models` lists images, tools, context and prices per profile
  (mynos-hhmr.1, .2). The picture service, imaged, encodes PNG and JPEG
  (stb_image_write): `Images.encode` (pixels) and `Images.recode` (a
  picture made smaller), for what goes to a model (mynos-hhmr.3). Daily
  limits per profile and in all (`LLM_<NAME>_DAY_TOKENS`, `_DAY_COST`,
  `LLM_DAY_COST`), counted in `/disk/llm.usage`; `Usage`, `llm -u`
  (mynos-hhmr.5). A task's budget (`agent -b`, `-c`). Confirmations as a
  service: approvalsd (approvals/1, module `Approvals`; started by init),
  `agent -a SERVICE`, `approve`, the Approvals window, httpd's
  `/approvals` (with a key), on this machine or another's through the
  bridge; an answer's note goes to the model (mynos-hhmr.7). The
  Telegram bot, telegramd (started by init; `/disk/telegram.env`): the
  questions on a phone, with buttons and notes, `/status`, telegram/1
  (mynos-hhmr.8). A machine's agent as a service, agentd (agent/1,
  module `Agents`; started by hand): tasks handed to it with a budget,
  confirmed by its owner, alive while followed (mynos-hhmr.9); between
  peers, a contract net (a call for offers answered by the owner's rules
  in `/disk/agent.env` and the models that fit; accept, reject), a task's
  parts handed on at most 3 deep with budgets that only narrow, another
  machine's task on its own account in llmd (`Chat_for`), and "stop
  everything" passed on to every machine (`agentd stop`, `/stop` on
  Telegram) (mynos-hhmr.10). The board, boardd (board/1, module
  `Board`; started by hand): tasks, results and notes shared by the
  machines, taken by whichever agentd fits them (`AGENT_BOARD`), held by
  a lease (a fallen machine's task open again), a note under a task
  reaching its model, as agent/1's tell; `board`, `agent -B`, `/board`
  (mynos-hhmr.12, .11). The Agents window (`agents.byte`, the MyNOS
  menu's Agents, beside Approvals): the network's agents live, a column
  per machine with its tasks and the tokens they used, the board as a
  tree, what changed, the measures and Stop everything; `agents --once`
  (mynos-hhmr.13). The machines recorded together for Perfetto, `trace
  -m` with `traced` on the others: a message between them an arrow,
  each task's start and end marked by agentd (mynos-hhmr.13). The three
  ways compared on the same task (mynos-hhmr.14): `agentbench`
  (delegate, contract, board) under `trace -m`, then `trace measure`:
  time, tokens, messages and bytes between the machines, the balance;
  in lane h, after mynos-hhmr.15, delegation is quickest (5.2 s, 16
  messages) and gives a fallen machine's parts to another, the contract
  net spreads parts called together (6.6 s, 26), the board follows its
  changes (8.3 s, 38; a fallen machine's part after its 30 s lease), and
  a model coordinating hands parts on without waiting (`delegate`
  `wait: no`, `results`; 10.4 s). The distributed agents' decisions:
  `doc/decisions/agents.md`. The `llm` command (`llm -l`, `llm -p
  PROFILE -v QUESTION`). `ask REQUEST` in `sh`: the model proposes a
  command line (tool `propose_command`), `sh` runs it once the user says
  yes. Protocols describe themselves: `Wire` codecs carry shapes,
  protocols list their requests (`Ipc.request_doc`), every `Ipc.Make`
  service and netd answer `"describe"`; module `Tools` turns a description
  into model tools (JSON Schema) and calls any typed service from JSON.
  `agent TASK`: the model works with tools (commands, files, the typed
  services' requests), what changes things confirmed first, the recorder
  on (`/tmp/agent.trc`).
  Tests: `tools/net-peer.py llm`, a fake provider that checks both
  APIs' requests.
- **The graphical interface** (2026, `doc/decisions/gui.md`, mynos-9lr):
  `displayd` (C, `services/display`, a `driver`) sets QEMU's VGA to
  1024x768x32 (Bochs extension), maps its frame buffer (`mapPhysical`,
  native call 28, `io` only) and composes windows whose pixels are their
  programs' buffers, shared over IPC; PS/2 mouse and vmmouse (absolute);
  keys from the console in raw mode; protocol "display/1", described.
  Programs draw with `Gfx` (C primitives in the runtime, Terminus 8x16
  font in `third_party/fonts`), build windows with `Display` and `Gui`
  (immediate mode: labels, buttons, text fields, lists, scroll boxes;
  `Gfx.with_clip`; the mouse wheel), or with OCaml's `Graphics`
  (`graphics/graphics.cma`, mynos-0rn: programs written for it compile
  unchanged; 2048-ml, `third_party/2048-ml`, is the package `2048`). `gui` starts a
  session (welcome, clock, the service explorer, which makes a form for
  any request of any typed service from its description, and terminal
  windows: `sh` in a VT100 emulator, its console a service of the window,
  `MYNOS_CONSOLE`; and the agent window: the agent's conversation, its
  confirmations as buttons, on the module `Agent` it shares with the
  `agent` command; the recordings window: a recording as a timeline of
  calls per process, the marks, the calls, a call's details; the System
  window: the architecture live, from the hardware up, a recording
  replayed on it as arrows through the kernel); the MyNOS
  menu's Exit returns to the text console,
  intact.
- **The event recorder** (2026, `doc/decisions/tracer.md`): while a
  recording is on, the kernel (`kernel/trace.c`) writes an event for every
  spawn, exit, IPC connection, message (with its first 56 bytes) and
  channel freed into a ring buffer, read with native call 32. Module
  `Tracer` decodes it: typed messages (`block/1 Read (2061, 1)`), the C
  protocols (`fs OPEN "a.txt"`, `registry LOOKUP "fatfs"`), calls
  rebuilt from channels and nested, and the Chrome trace event format for
  Perfetto. The `trace` program: `trace COMMAND`, `trace -s SECONDS`,
  `trace show|calls|json FILE`. Programs mark their phases in it
  (`Tracer.mark`; the agent marks its steps). The live processes (native
  call 33) and the registry's names (registry/1 `list`) are listed too: `ps`.
  Several machines at once (mynos-hhmr.13): `traced` serves a machine's
  recorder (trace/1), `trace -m pc,pi400` records them with this one and
  joins the recordings (module `Tracing`): `ipcd` marks every message
  it carries with its channel and number, the same on both sides, so
  each message is an arrow between the machines in Perfetto, and the
  messages with each recording's start place the clocks. `trace
  measure FILE` reads the agents' marks back (mynos-hhmr.14): agentd's
  task ends carry tokens and cost, ipcd's marks a frame's bytes
  (nettools 1.7).
- **Identity and permissions** (2026,
  `doc/decisions/identity-and-permissions.md`): pids, channel and port ids
  carry a generation (`slot + size * generation`), so an id names one
  object for its whole life; `channelPeer` tells a service who calls,
  `processInfo` whether a process still runs. One privilege, `io` (port
  I/O through IOPL 3, IRQs): boot modules have it, `init` gives it to the
  `driver` lines of `init.rc` (consoled, ata, netd, displayd), a child gets at most
  its parent's; `sh` and what it starts have none (an `outb` ends the
  program). Semaphores are their process's own, IRQ lines their driver's;
  well-known ports (0-15) are taken by privileged processes only. Tables:
  4096 channels (was 100 for the whole system), 4096 semaphores; a full
  table is said once on the console. `copy_to_user`/`copy_from_user`:
  a fault on a user address inside them makes the call fail instead of
  ending the process (used where a call writes after blocking).
- **Random numbers** (2026, `kernel/random.c`): `getrandom` serves bytes
  for cryptography: the time-stamp counter at every timer tick and
  interrupt, and RDRAND/RDSEED at boot when the processor has them
  (`tools/run-qemu.sh` gives QEMU's processor both), mixed with SHA-256's
  compression function; output blocks from the pool and a counter, the
  pool replaced after each request.
- `tmpfs` (2026): **the first MyNOS service written in OCaml**
  (`services/tmpfs/tmpfs.ml`), a writable filesystem in memory. It speaks
  fs/1, like the other file services; `fileio.c` sends `/tmp/NAME` to it
  as `NAME` (one flat directory, lost at shutdown). Started by init.

#### shell

The shell is the OCaml 5.5 toplevel itself (`shell/main.ml` calls
`Topmain.main`), linked with the `Mynos` library and module `Shell`
(`help`, `ls`, `cd`, `pwd`, `cat`, `write`, `rm`, `edit`, `run`,
`compile`, `free`), which is opened at startup. **MyNOS is self-hosting
for OCaml programs**: `edit "/disk/a.ml"` (a full-screen editor in OCaml,
`editor/`, on the Notty library with a MyNOS backend), `compile`, `run`;
the files stay on `/disk`.

#### sh

`sh` (`sh/sh.ml`) is a small bash-like command shell, the login shell
(`ocaml` in it starts the toplevel). It edits its own line in raw mode, as
bash with readline: Tab completes commands and file names (a second Tab
lists them), Up and Down recall its history (`/disk/.sh_history`), and
the usual keys edit (arrows, Home, End, Delete, Ctrl-A/E/K/U/W/L/C/D). Its
language: quotes, variables (expanded when each command runs), `;`, `&&`,
`||`, `<`, `>`, `>>`, `|`, `*`/`?`, built-in file commands, programs
found in `PATH` (`/disk/bin:/`, also as `NAME.byte`), scripts (`sh FILE`,
`source`). MyNOS programs inherit no file descriptors, so a program's
redirections travel in its environment (`MYNOS_STDIN`, `MYNOS_STDOUT`),
which `libmynos` applies to fds 0-2; a pipe runs its commands one after
the other through a file in `/tmp`. **Programs can be compiled inside MyNOS**: `ocamlc`
runs from the RAM disk (`OCAMLLIB=/`), and `compile "/disk/a.ml"` makes
`/disk/a.byte`, which may use `Mynos`. Typed lines come from the console service. Files written under
`/tmp` can be run with `#use`.

#### init and the system RAM disk

`init` (`init/init.ml`, OCaml) is the first program: `ocamlrun` runs
`init.byte` from the RAM disk. It reads `init.rc` and starts each line's
program: `driver` (with the `io` privilege: consoled, ata, netd,
displayd) or `start` (tmpfs, fatfs, llmd, httpd) for services, `respawn` for
the login shell, `sh`, which it restarts when it ends (`exit`). Its messages go to the kernel log. The
system RAM disk (`system/ramdisk.dsk`) holds init and `init.rc`, a stripped
`ocamlrun`, `consoled`, the shell with the standard library's and
`Mynos`'s `.cmi` files, and a few programs; only the registry and memrofs,
which serves the disk, stay GRUB modules. `tools/run-demo.sh` boots it.

#### mynos-runtime (OCaml 5.5)

The upstream OCaml 5.5.2 bytecode runtime, **unchanged**: the dev container
builds it with musl (`/opt/ocaml-runtime-musl`), and `mynos-runtime/Makefile`
links it with a short `main()` that picks the bytecode file to open
(`mynos-runtime/main.c`): `ocamlrun prog.byte args…` as on Unix, otherwise
`init.byte` from the RAM disk, otherwise GRUB module 1. Programs start other
programs with `Mynos.spawn "ocamlrun" [| "ocamlrun"; "prog.byte"; … |]`
and `Mynos.wait`. Bytecode is compiled with `ocamlc` 5.5.2.
Effect handlers and domains work (`tests/effects`, `tests/domains`, and
`Domain.spawn` in the shell), and so do OCaml's threads (`Thread`,
`Mutex`, `Condition`, `Event`: the systhreads and unix stubs are in the
runtime, mynos-09i). So are `Str`'s stubs (mynos-rld) and those of `Num`
(`third_party/num`, version 1.6, mynos-yux); `str.cma` and `nums.cma`
are on the RAM disk for `ocamlc` inside MyNOS.
Decision and evidence: `doc/decisions/ocaml-runtime.md`.

### Boot flow

1. GRUB loads `kernel.elf` plus a list of modules.
2. The kernel initializes memory, the PIC, the IDT, the PIT, semaphores and the
   services registry.
3. Every module that is an ELF file is started as a process: the services and
   `ocamlrun`. A module's command line (`module /path args` in GRUB, `-initrd
   "path args"` in QEMU) is its `argv`.
4. `ocamlrun` runs `init.byte` from the RAM disk if there is one (through
   memrofs): with `system/ramdisk.dsk`, that is init, which starts
   `mountd` first (the mount table, `/etc/fstab`), then the console
   service and the shell. Otherwise, as
   originally, **module 1 is treated as the OCaml bytecode to execute**:
   the kernel serves it as the single file it knows.
5. After that, the kernel runs the idle loop.

---

## Current state

### Build and run

`tools/build-all.sh` then `tools/run-demo.sh`: **MyNOS boots into `sh`**,
a command shell in OCaml, in about a second; `ocaml` opens the OCaml
toplevel, where phrases typed on the keyboard are compiled and run.
Programs can be edited, compiled and run inside MyNOS, and kept on the
disk; `gui` starts the graphical session. The original system, as it ran in
2004-2008, is tagged `revival-baseline` (with its period toolchain) and the
last commit that still builds with that toolchain `legacy-last`.

- **Toolchain.** Builds run in a container (`tools/containers/dev`): Debian
  trixie i386, gcc 14.2, binutils 2.44, nasm 2.16, **musl** 1.2.5 for user
  space, **OCaml 5.5.2** (compiler, and the runtime built with musl); the
  host (gcc 15, no multilib) is not used. Until 2026-11-18 a second one,
  the original project's (Debian lenny, gcc 4.3.2, dietlibc 0.31, OCaml
  3.06 in `mynos-byterun/`), built the same C code to compare: retired
  (mynos-g8l), its last commit tagged `legacy-last`. The way from one to
  the other went through dietlibc 0.34 with OCaml 3.06 (see the journal);
  that is where the Linux ABI work began.
- **Tests.** `tools/run-tests.sh` boots the whole system headless and checks
  the console output, which the kernel mirrors to COM2. `tests/abi` checks
  the system call fixes; `tests/stress` (C) stresses the
  kernel: 120 client processes sending messages from 1 byte to 64 KB, timers
  of 16 threads expiring together, semaphore ping-pong, invalid arguments,
  unknown calls and bad pointers, and checks that the memory comes back
  (`stress N` repeats it N times: 20 runs 2400 processes). OCaml tests
  cover effects,
  the `Mynos` library, files, the console, spawning programs
  (`tests/spawn`) and the shell, typing phrases through QEMU's monitor
  (`tools/type-keys.py`), the network, the language models, the console
  and the graphical session.
- **Terminal.** The kernel's screen driver is a small VT100-like terminal
  for programs' output: cursor moves, erasing, colours, an alternate
  screen; it answers programs' questions (`ESC [ 6n`, `ESC [ c`) on their
  input, through consoled (native call 44, mynos-racb). The console service has a raw input mode (keys one by one, the
  arrows and editing keys as escape sequences) that `libmynos` maps from
  termios (`tcgetattr`, `tcsetattr`), with the window size (80x25). kilo
  (`third_party/kilo`) runs on it. Since `doc/decisions/console.md`:
  output is UTF-8, shown in VGA's code page 437 (À È Ì Ò Ù and € on six
  redrawn glyphs, other characters as `?`); the last 500 lines scrolled
  off are kept (Shift + Page Up / Down); keyboard layouts `us` and `it`
  (AltGr, or Ctrl + Alt; `keymap it`, kept in `/disk/.keymap`); line
  editing by characters, not bytes; and the second serial port is a
  console too: `SERIAL=1 tools/run-demo.sh` makes the host's terminal
  one, with its copy and paste.
- **Screen and log.** Once user space starts, the screen belongs to the
  programs: kernel messages, and services' messages (`mynos_log`, native
  call 31, `Mynos.log` in OCaml), go only to the log on the second serial
  port, unless the kernel command line says `verbose` (`VERBOSE=1
  tools/run-qemu.sh`). Panics always show.
- **Booting.** `tools/run-qemu.sh` uses QEMU's multiboot loader, no GRUB.
  Modules are passed in order, with their arguments (`"path args"`); with
  no RAM disk, module 1 is the OCaml bytecode. `tools/run-demo.sh` passes
  the standard set, and so does `tools/run-qemu.sh` without modules
  (`KERNEL_ONLY=1` for the bare kernel). The kernel is built with `-g`,
  so `qemu-system-i386 -s -S` plus `gdb mynos-core/kernel/kernel.elf` gives
  source-level debugging.
- **Bugs hidden by the old compilers**, fixed:
  - Top-level `asm` blocks (interrupt, trap and syscall entry points) had no
    section directive; gcc 4.3 placed `pit_ISR` in `.bss` and `int7_TRAP` in
    `.data`. They now use `.pushsection .text`.
  - `spawnProcess` used `baseaddr` uninitialized when sizing the process
    image (asked for about 1 GB of pages and hung).
  - `switchTo` loaded `cr3` through `%eax` without telling the compiler; with
    position-independent code `%eax` held the base of the static variables.
    The kernel is now built with `-fno-pie` and the asm is fixed.
  - The `mynos-lib` system call wrappers loaded each register in a separate
    `asm` statement; now one statement with proper constraints
    (`mynos-lib/src/syscall.h`).
  - `memrofsd` replied on an uninitialized `sender` instead of the request's
    channel.
  - `pqNElem` called itself forever; `main.c` set `prev` twice instead of
    `next` and `prev`; `_insertBlock` was a non-static `inline` (no external
    definition in C99).
  - `keyboardd` tracked the Alt key only when no other modifier was held
    (`!` vs `&` precedence).
  - `semFree` shared syscall number 9 with `semInit` in the kernel, and the
    library called 10 (`driverRegister`); it is now 13 on both sides.
  - Unknown system calls panicked the kernel; now they fail with `-ENOSYS`
    (Linux) or `MYNOS_ERR_INVALID` (native).
  - The kernel heap allocator (`dynalloc.c`, 2003) could place a block
    across the end of a heap page into a page owned by something else (a
    process's page directory), and freed pages still in use. It also took
    the page after a block ending exactly at a page boundary as its own,
    though `kfree` may have given it back.
  - A channel id from a process was used as a table index unchecked: a
    negative id faulted the kernel.
  - The linear space map (`lmemtrack.c`, 2003) freed a list element while
    its successor still pointed to it, so the list got corrupted after a
    few `munmap` calls; it also could not free an area above the last free
    one ("Problems releasing pages"), and reserved the top pages of the
    address space instead of the stacks.
  - The scheduler gave the idle thread a full time slice in the round
    robin even when other threads were ready: every IPC exchange could wait
    for the next timer tick. The shell started in 32 s; now in 1 s.
  - The RAM size probe in `start.asm` (2002) wrote `0x12345678` into the
    last dword of every megabyte without restoring it, corrupting modules
    that crossed a megabyte boundary. The size now comes from multiboot.
  - Found by the kernel stress test (2026-11-17): a new process's tss had
    uninitialized fields (a garbage `justForked` sent the scheduler down
    the fork path); `KPANIC` spun with interrupts on, so other processes
    ran on a broken kernel; `changeOwner` and `allocPortP` indexed the port
    table unchecked, and semaphore calls the semaphore table with negative
    ids; a negative channel was a "kernel channel" stub that accepted
    anything; the kernel read and wrote through processes' pointers
    unchecked, even into itself; the native system call entry clobbered
    `ecx` and `edx`; semaphores whose slot was found after skipping used
    ones could never be freed, and libmynos's `malloc` made one per
    process that nobody freed; `lmemtrack` lost an element (and an area of
    the process's linear space) at every process creation.
  - The Linux syscall entry did not preserve registers; multiboot modules
    above 4 MB were neither reserved nor mapped; pages allocated on first use
    were not zeroed; the bytecode "file" had no real seek semantics. Found
    while running modern OCaml runtimes (`doc/JOURNAL.md`).
- **OCaml 5.5 and musl (dev toolchain).** User space is built with musl and
  the runtime is OCaml 5.5.2 (`mynos-runtime/`), as decided in
  `doc/decisions/ocaml-runtime.md`. `tools/run-tests.sh` also runs an effect
  handlers test.
  - `memrofs/tool/createDisk` is a host tool but was built like a MyNOS
    program; now built with plain gcc.
- **Changes for the modern toolchain:**
  - Programs are linked with `-Ttext-segment=0x40000000 -z
    noseparate-code --build-id=none` (`mynos.mk`; with the period
    toolchain it was `-N`): modern `ld` puts the ELF headers and a
    build-id note in an extra segment far below `0x40000000`, while the
    kernel loads one contiguous image from there. The
    kernel now also jumps to the ELF entry point instead of a fixed address.
  - dietlibc 0.34 needs three Linux ABI features the 2008 kernel lacked:
    `set_thread_area` (TLS, used for `errno`), `mmap2`, and a Linux-style
    initial stack (`argc`/`argv`/`envp`/`auxv`). They are implemented
    minimally (mynos-51c).
  - Small C fixes: a K&R parameter, missing `<unistd.h>`, `errno`
    declaration, a `return` without value.
  - Remaining warnings are expected: RWX segments (from `-N`).
- `mynos-core/boot/` (floppy bootloader) does not assemble with nasm 2.x
  (mynos-s96); the build uses `mynos-core/kernel` directly.

### Known shortcuts and bugs

| Issue | Where | Problem |
|---|---|---|
| mynos-awn | `mynos-core/kernel/` | One CPU: threads and domains run in turn, not in parallel. |
| mynos-37p | `mynos-core/kernel/` | The io privilege is all or nothing (no per-port I/O bitmap yet); copies to user memory go through `copy_to_user` only where a call blocks first (`recv`, `wait4`): elsewhere the entry check suffices, as the kernel is not preempted. |
| — | `mynos-core/kernel/threads.c` | Native MyNOS threads (`mynos_threadCreate`) share their creator's TLS: code that uses the C library should use pthreads. |
| — | `mynos-lib/src/fileio.c` | `/` (memrofs) is read-only, its folders in its files' names (`/etc`); `/tmp` (tmpfs) flat and in memory; `/disk` (fatfs) has directories. A mount's read-only rule is libmynos's. A file `mmap`ped in a namespace of its own is reopened by `pagerd` in the system's (mynos-ewyy.1). `rename` within one service; paths up to 255 characters inside a service (63 until 2026-12-03, mynos-qm03). |
| — | `services/ata/ata.ml` | One disk (primary master), PIO with polling, LBA28 (128 GB). |
| — | `mynos-lib/src/socket.c`, `fileio.c` | BSD sockets: IPv4 only; no TLS (`net/1`'s `Connect_tls` is not a socket call); a non-blocking `connect` waits. `poll` with the console and sockets together asks each in turn every 20 ms. |
| — | `services/net/netd.c` | TLS: clients only (no `Listen_tls`); no revocation checks (CRL, OCSP); Mozilla's list is parsed at the first TLS connection (about 1.5 s in QEMU), later handshakes take 0.2-0.4 s; the clear bytes travel between netd and the program over IPC. |
| — | `services/ata/ata.ml` | The disk is polled (PIO: the driver copies every word anyway, and QEMU completes commands at once); IRQ 14 is free for it. |
| — | `sh/sh.ml`, `mynos-lib/src/fileio.c` | Pipes run their commands one after the other (through a file), not concurrently. |
| — | `gui/terminal.ml`, `mynos-lib/src/fileio.c` | Terminal windows get what programs `write`, C stdio included. One size, 80 x 25. |
| — | `agent/`, `services/llm/` | Answers are not streamed. Budgets: a task's (`agent -b`, `-c`) and the owner's daily limits in llmd, none per caller across machines yet (mynos-3vfk.4); the agent window sets no budget. |

### Not started

- Some drivers are in C (consoled, netd, displayd); `ata`, and the
  services `tmpfs`, `fatfs`, `llmd`, `httpd` and `init`, are in OCaml.
- Nothing on "new language definition".

### Direction

Planned work, in order. Details live in the beads issues.

1. **Revive** (mynos-bo2): boot the kernel in QEMU, then the services, then a
   hello world bytecode. This is the baseline for everything else.
2. **Decide on the OCaml runtime** (mynos-4er): stay on 3.06, or move to 4.14
   or 5.x.
3. **A demonstrable OS with a terminal** (mynos-a2j, done): OCaml bindings
   for the MyNOS API, starting bytecode programs from user space, file I/O
   through memrofs, a console service, and the OCaml toplevel as the shell.
   Then processes that free their memory (mynos-pg6), init and the first
   OCaml service, threads and domains (mynos-l9h): done.
4. Storage (mynos-rf4, done): the ATA driver and the FAT filesystem, both
   in OCaml, `/disk` in the shell.
5. Typed IPC (mynos-tc3, done) and networking (mynos-4f6, done): lwIP
   and an NE2000 driver in netd, `Net` over "net/1", `httpd`; TLS
   (mynos-dhp, done): `https://` clients, `Http`, `Json`, `fetch`;
   WireGuard (mynos-o6qh, phase 1 done on the branch `wireguard`): `wg0`
   in netd (`services/net/wg.c`, `doc/decisions/wireguard.md`), `wg` in
   nettools 1.11; checked against Linux's wg and wireguard-go and
   against mynoshelper's kernel WireGuard over Tailscale
   (`tools/wg-hub-test.sh`). Next: the hub and `net join` (phase 2).
6. Language models (mynos-wsd, `doc/decisions/llm.md`): `llmd` and `llm/1`
   (done), `ask` in `sh` (done), protocols that describe themselves (done), an agent
   loop with the recorder on (done).
7. The GUI (mynos-9lr, `doc/decisions/gui.md`): the display server, windows
   the service explorer, terminal windows, the agent window and the
   recordings window, the System window (done). Then distinctive
   applications (mynos-3h1), several CPUs (mynos-awn).

The old SourceForge site is archived in `doc/website/` (mynos-db2).

### History

- 2002-02 → 2004-12: active development. The busiest period is June–November
  2002; the IPC was completed in September 2004. 191 commits by Cesare
  Zavattari (bradstallion), 8 by Tommaso Schiavinotto (Teudimundo), 6 by
  Alessandro Tommasi (aaaaale). The project was hosted on SourceForge under
  GPL v2.
- 2005, 2008: a few minor commits. The last original commit (2008-11-25) is
  tagged `legacy-2008`.
- Originally four CVS modules, later four separate git repositories,
  merged here into one repository. The content and history were verified
  as equivalent on 2026-11-15.

---

## Work log

- **2026-11-16** — Added `.gitignore`: beads, files generated for agents, editor
  backups and personal notes are kept out of git. Wrote this document after a
  full read of the codebase. Opened mynos-bo2, mynos-nxa, mynos-pg9, mynos-jwl.
  Added `README.md`. Planned the roadmap and opened the issues listed under
  "Direction".
- **2026-11-16** — Legacy build container and `tools/run-qemu.sh`. The kernel
  builds with the 2008 toolchain and boots in QEMU after fixing the section of
  top-level asm blocks. Closed mynos-bo2.1, mynos-o7z; opened mynos-aji,
  mynos-s96.
- **2026-11-16** — Whole system built in the legacy container and running in
  QEMU: OCaml bytecode, registry, keyboard, serial, memrofs. Fixed an
  uninitialized variable in `spawnProcess` and made `createDisk` a host tool.
  Added `tools/build-all.sh`, `tools/run-demo.sh` and `tests/`. Closed
  mynos-bo2 (with bo2.2, bo2.3); opened mynos-tuy.
- **2026-11-16** — Tagged `revival-baseline`. Added the dev container
  (trixie i386, gcc 14). First build with gcc 14: one error in the kernel,
  four in user space, plus warnings that point at real bugs; all listed in
  mynos-v8s. Closed mynos-aji.
- **2026-11-16** — Ported to the modern toolchain (gcc 14, dietlibc 0.34):
  the whole demo runs the same with `dev` and `legacy`. Fixed several bugs
  the old compilers hid, added `set_thread_area`, `mmap2` and a Linux
  initial stack. `tools/build-all.sh` now defaults to `dev`. Closed
  mynos-v8s; opened mynos-j17, mynos-51c.
- **2026-11-16** — Fixed the Alt key, `semFree` numbering and kernel panics on
  unknown system calls; kernel console mirrored to COM2; added
  `tools/run-tests.sh`, `tests/abi` and `doc/JOURNAL.md`. Closed mynos-jwl,
  mynos-j17.
- **2026-11-16** — OCaml runtime evaluation: 4.14.5 and 5.5.2 built with musl
  run on MyNOS. Fixed four kernel bugs found on the way (register
  preservation, modules above 4 MB, zeroing of new pages, file seeks) and
  added the Linux calls the runtimes need. Proposal written in
  `doc/decisions/ocaml-runtime.md`.
- **2026-11-16** — Implemented the runtime decision: dev toolchain on musl and
  OCaml 5.5.2 (`mynos-runtime/`, `mynos.mk`), effect handler test. Fixed the
  kernel and library bugs musl exposed (modules above 4 MB at boot, RAM disk
  in the linear map, user faults now kill only the process, boot race with
  the registry, TLS for threads and fork children). Closed mynos-3rz,
  mynos-4er, mynos-pg9; opened mynos-l9h, mynos-e1k, mynos-dha.
- **2026-11-16** — Time: CMOS clock at boot, working native sleep
  (`mynos_sleep`), Linux clock and sleep calls; the registry client no longer
  spins. Closed mynos-e1k (its first description was wrong: the timer queue
  did work).
- **2026-11-16** — OCaml bindings: the `Mynos` library and its primitives in
  `mynos-runtime`; an OCaml program reads a file from memrofs over IPC.
  Found and fixed the destructive RAM probe of 2002. Design for the terminal
  proposed in `doc/decisions/terminal.md`. Closed mynos-a2j.1.
- **2026-11-16** — Terminal design accepted (I/O in user space). Console
  service `consoled` and the `read` replacement in `libmynos`: OCaml's
  `read_line` reads the keyboard through IPC. Tests type keys through QEMU's
  monitor. Closed mynos-a2j.3.
- **2026-11-16** — Files: `libmynos` file functions over memrofs, new
  memrofs protocol, `ocamlrun` runs `init.byte` from the RAM disk. Fixed two
  bugs of the kernel heap allocator that corrupted a page directory. Closed
  mynos-nxa.
- **2026-11-16** — Spawn: native call 30 starts a process from an ELF image
  with `argv`/`envp`, `waitpid`/`wait4` collect exit statuses,
  `mynos_spawn` in `libmynos`, `Mynos.spawn`/`Mynos.wait` in OCaml;
  `ocamlrun` passes its arguments on. Fixed a third kernel heap bug and an
  unchecked channel id. Opened mynos-pg6 (processes leak their memory).
  Closed mynos-a2j.2.
- **2026-11-16** — The shell: MyNOS boots into the OCaml 5.5 toplevel, with
  commands to list and print files and run programs. RAM disks larger than
  4 MB, longer file names, `readdir` over memrofs. Rewrote the free list of
  the linear space map (closes mynos-dha) and kept the idle thread out of
  the round robin (startup from 32 s to 1 s). Closed mynos-a2j.4 and the
  epic mynos-a2j.
- **2026-11-16** — Processes free their memory when they end: deferred
  reaping from another context, kernel aliases dropped at creation, pids
  and thread stacks reused. Found and fixed three IPC leaks (connection
  requests, channel ids, registry thread stacks). Twenty programs in a
  row now leave the free memory unchanged (`tests/spawn`). Closed
  mynos-pg6.
- **2026-11-16** — Line history in the console service: Up/Down recall
  previous lines in the shell and in every program reading the console.
  `tools/type-keys.py` sends special keys (`{up}`).
- **2026-11-16** — Clean boot screen: after boot, kernel and service
  messages go to the serial log only (`verbose` keeps them on screen);
  native call 31 `log`. The 2004 VBE debug print is gone (closes
  mynos-tuy). Closed mynos-2g3.
- **2026-11-16** — `init` in OCaml: reads `init.rc` on the new system RAM
  disk (`system/`), starts consoled and the shell, restarts the shell after
  `#quit;;`. Boot modules get `argv` from their command line. `Mynos.log`,
  `Mynos.uptime`. Closed mynos-azz.
- **2026-11-16** — `tmpfs`, the first service in OCaml: a writable
  filesystem in memory at `/tmp`; the memrofs protocol becomes the file
  service protocol (`mynos_fs.h`) with `WRITE` and `UNLINK`; `write`,
  `unlink` in `libmynos`; shell commands `write`, `rm`, `ls ~dir`. Fixed an
  IPC bug from 2004: a message ending at a page boundary mapped one page
  too many into the receiver, leaked. Closed mynos-gcv.
- **2026-11-16** — `tools/run-qemu.sh` without modules boots the standard
  system instead of a bare kernel that runs nothing.
- **2026-11-16** — Linux threads: `clone`, thread `exit`, `futex` (wait,
  wake, requeue, timeouts), `gettid`, `sched_yield`; OCaml 5 domains work,
  in tests (`tests/domains`) and in the shell. Closed mynos-l9h; opened
  mynos-09i (`Thread` module) and mynos-awn (SMP).
- **2026-11-16** — Storage (mynos-rf4), decided: a standard filesystem,
  FAT, served by OCaml services. First step: port I/O and driver
  registration in `Mynos` (`inb`, `outb`, `inw`, `outw`, `insw`, `outsw`,
  `driver_register`, `enable_irq`). Closed mynos-rf4.1.
- **2026-11-16** — The ATA disk driver, in OCaml (`services/ata`): PIO,
  LBA28, polling, as the block service `ata0` (protocol
  `mynos_block.h`, client module `Block`). `tools/run-qemu.sh` takes a
  disk image (`DISK=`); the storage test writes to it and the host checks
  the image. Closed mynos-rf4.2.
- **2026-11-16** — `fatfs`, the FAT filesystem in OCaml, mounted at
  `/disk`; started by init with the ATA driver, on `system/disk.img`.
  Tests on FAT16 and FAT32 images, checked on the host with `fsck.fat` and
  mtools. Fixed two kernel bugs that hung the test one time in six: the
  ordered list insertion (equal keys) and the heap releasing a page still
  holding a block's pointers. Closed mynos-rf4.3.
- **2026-11-16** — The console's history is kept on the disk
  (`/disk/.history`): Up after a reboot recalls the previous session. A
  service not found is looked up again every 2 s (init starts services in
  parallel). Closed mynos-rf4.4 and the storage epic mynos-rf4.
- **2026-11-16** — Alternatives recorded in beads: self-hosting (epic
  mynos-0do), a bash-like shell (mynos-z8v), swap through an external
  pager (mynos-vzp), kernel robustness (mynos-0fw); networking decided:
  lwIP in C with a C NE2000 driver in the same service (mynos-4f6).
- **2026-11-16** — `ocamlc` inside MyNOS: the compiler on the RAM disk,
  `rename` (file service protocol, fatfs, tmpfs, libmynos; ocamlc writes
  through a temporary file), `getrandom` in the kernel, `compile` in the
  shell. A program written, compiled and run in MyNOS is in the tests.
  Closed mynos-0do.1.
- **2026-11-16** — A current directory, in `libmynos` (`chdir`, `getcwd`,
  relative paths), inherited by spawned programs through `PWD`; a child
  gets its parent's environment by default; bare program names are looked
  for at the root of the RAM disk. `cd` and `pwd` in the shell. Closed
  mynos-0do.2.
- **2026-11-16** — A terminal: VT100 sequences in the kernel's screen
  driver, raw input mode in consoled, termios and window size in
  libmynos. kilo, a small editor in C, works on it (tested: it saves a
  file on /disk). Part of mynos-0do.3.
- **2026-11-16** — `edit`, a full-screen text editor in OCaml, on Notty
  (`third_party/notty`, with a MyNOS backend replacing `Notty_unix`);
  `Mynos.console_mode`; the terminal learned `ESC E` (Notty's newline)
  and a cleared alternate screen. Edit, compile and run without the host.
  Closed mynos-0do.3 and the epic mynos-0do.
- **2026-11-16** — `sh`, a bash-like command shell in OCaml; redirections
  of a program's standard input and output through its environment,
  applied by libmynos; `Mynos.environment`. Closed mynos-z8v.
- **2026-11-16** — The original website (mynos.sourceforge.net, from the
  Wayback Machine) archived as static files in `doc/website/`, with the
  2002-2004 news posts and the 2002 and 2004 test packages. Closed
  mynos-db2.
- **2026-11-17** — `sh` is the login shell (the owner's choice): `ocaml`
  opens the toplevel, `#quit;;` comes back.
- **2026-11-17** — `sh` edits its line itself: Tab completion of commands
  and file names, its own history, readline-like keys. Fixed the dates
  fatfs wrote (the seconds since 1970 overflowed OCaml's 31-bit int).
  Closed mynos-rix.
- **2026-11-17** — Kernel robustness: a new heap allocator (size classes,
  checked headers, zeroed blocks), and a kernel stress test
  (`tests/stress`) that found and drove the fix of eleven kernel bugs:
  uninitialized tss fields, unchecked table indexes, pointers from
  processes used unchecked (now `__mem_userArea` on every system call that
  takes one), clobbered registers, two semaphore leaks and a linear space
  list leak; `KPANIC` now stops the machine. 2400 processes run with no
  memory lost. Follow-up: mynos-nn7. Closed mynos-0fw.
- **2026-11-17** — Re-read the 2002 presentation (`doc/website/why.html`):
  the architecture is faithful, but the user space had become a small
  Unix. Decided (`doc/decisions/typed-ipc.md`): typed IPC for OCaml
  programs and services, the Unix-like layer kept as the floor, `sh` kept
  next to the toplevel. Done: `Wire` (codecs and wire format), `Ipc.Make`,
  the block protocol converted (`ata.ml`, `Block`; `mynos_block.h`
  removed), callable from the toplevel; tests of the format, of every
  block request, and of malformed messages to the live driver. Closed
  mynos-tc3; next, the network (mynos-4f6) on it.
- **2026-11-17** — The network: netd (lwIP 2.2.1 and an NE2000 driver in
  C, one process), typed IPC "net/1" with the C side of the wire format
  (`mynos_wire.h`), module `Net`; DHCP, ping, DNS (to the internet through
  QEMU), TCP both ways. `sh` gets `ifconfig`, `ping`, `host`; `httpd` in
  OCaml serves `/disk`, at http://localhost:8080/ from the host in the
  demo. `tests/net` with a TCP server and a client on the host. Follow-up:
  mynos-t9l (C sockets), mynos-c9h (socket owners, UDP), mynos-8v4 (IRQs).
  Closed mynos-4f6.
- **2026-11-17** — httpd answered a browser after many seconds: it served
  one connection at a time, and browsers open connections in advance that
  send nothing. Now 8 worker domains, and `Set_timeout` in "net/1" (as
  `SO_RCVTIMEO`) so that idle connections end after 10 s. 50-70 ms a page
  with six idle connections open.
- **2026-11-17** — The event recorder (the owner's idea, mynos-cub): the
  kernel records spawns, exits, IPC connections, messages and frees;
  processes have names; module `Tracer` and the `trace` program show
  recordings as events, as nested calls with their durations, and as a
  Perfetto file (served by httpd). Tests: a registry exchange recorded,
  `sh -> fatfs -> ata0` nested in a recording made in sh, the JSON checked
  on the host. Next: mynos-6yr. Closed mynos-cub.
- **2026-11-17** — Interrupts for drivers in user space: handlers for IRQs
  1, 3-15, acknowledged by the kernel, the driver run at once when the CPU
  was idle, unclaimed lines masked, lines freed with their driver; the
  recorder records interrupts. netd waits for the NE2000's IRQ 9 instead
  of polling every 10 ms: a small page from httpd in 10.7 ms instead of
  42.6 (median of 20). Closed mynos-8v4.
- **2026-11-17** — TLS: mbedTLS 3.6 LTS in netd under lwIP's altcp (its
  port written for mbedTLS 2.x, adapted), `Connect_tls` in "net/1",
  certificates checked against Mozilla's authorities and the host name;
  the kernel's `getrandom` made fit for keys (`random.c`: interrupt
  timings, RDRAND/RDSEED, SHA-256). Modules `Http` and `Json`, program
  `fetch`. From MyNOS: example.com, google.com, api.anthropic.com answer;
  expired.badssl.com and wrong.host.badssl.com are refused with the
  reason. Tests: HTTPS servers on the host with a test authority, an
  unknown one and a wrong name. Closed mynos-dhp.
- **2026-11-17** — A 2003 race at boot: the kernel could give the
  registry's well-known port 0 to any program allocating a port before the
  registry started, which then ended; the stress test hung about 1 run in
  10 (3 in 10 with TLS's timings). Ports below 1 are now only taken by
  number.
- **2026-11-17** — Decision note (proposed):
  `doc/decisions/identity-and-permissions.md` for mynos-nn7 and mynos-c9h:
  process serials, `peer` and `alive` calls, one `io` privilege for
  drivers (IOPL, IRQs; `driver` lines in `init.rc`), semaphores owned,
  the caller in typed IPC, netd's sockets owned and closed with their
  process, UDP, safe user copies.
- **2026-11-17** — Note accepted with generational ids instead of a serial.
  Step 1, the kernel: generational pids, channels and ports; `channelPeer`
  (26), `processInfo` (27); the `io` privilege (IOPL 3 only for it, IRQs,
  `spawn` flags, `driver` in `init.rc`); semaphores and IRQ lines owned;
  `allocPort` no longer takes the owner's pid from the caller; 4096
  channels and semaphores. Stress test: an unprivileged child is refused
  an IRQ, the parent's semaphore, a well-known port and a privileged
  spawn, and ended by `inb`; `channelPeer` names it.
- **2026-11-17** — Step 2: typed IPC handlers get the caller
  (`Ipc.caller`: pid, io), from `channelPeer`; the registry takes the
  owner of a name from the channel (not from the request), keeps the name
  for it while it runs, and frees it when it ends (a restarted service
  can register again). Found: threads of one process cannot talk over IPC
  (channel ends are told apart by pid).
- **2026-11-17** — Step 3, netd: sockets belong to the process that made
  them (an accepted connection to the process that accepted it), known
  from the request's channel; another process gets "not your socket";
  once a second the sockets of processes that ended are closed, so a
  restarted server listens on its port again. UDP in "net/1" (cases
  11-13: `Udp_bind`, `Send_to`, `Recv_from`, 32 datagrams queued per
  socket). Tests: UDP to the host and back, a child process refused our
  socket, a dead child's listening port free again. Closed mynos-c9h.
- **2026-11-17** — Step 4: `copy_user` with a fix-up in the page fault
  handler (one known instruction; the handler gets the interrupted
  frame); `recv` and `wait4` write into the process with it after
  blocking; a full kernel table is said once. Stress test: a thread
  waits in `recv` while another unmaps the page where the kernel will
  write: an error, the process lives (with the previous kernel, the
  process was killed). Also: `recv` left a broken channel locked; `send`
  on a channel not ours dereferenced NULL. Closed mynos-nn7.
- **2026-11-17** — Channel ends have their own ids (mynos-9e1): `2 * (slot
  + 4096 * generation) + side`; the kernel knows the end from the id, no
  longer from the caller's pid, so threads and domains of one process call
  each other over IPC (test: a `Block` service served by a second domain
  of `mynos_test`, called from the first). The recorder still names the
  channel (the even id). Channel and port ids stay below 2^30, OCaml's
  `max_int` on i386. Closed mynos-9e1.
- **2026-11-17** — Language models, step 1 (mynos-wsd,
  `doc/decisions/llm.md`): `llmd` (OCaml) serves "llm/1" (module `Llm`)
  from profiles in `/disk/llm.env` (`llm.env.example`), through two
  adapters, Claude's Messages API and Chat Completions (OpenAI, vLLM,
  Ollama...), with tool calls; the `llm` command; `init.rc` starts it. The
  network test runs questions and a tool loop through both APIs against a
  fake provider (`tools/net-peer.py llm`); by hand, `llm` in MyNOS got its
  answer from Claude Opus 5.5 over HTTPS.
- **2026-11-17** — `ask` in `sh` (mynos-wsd.1): a request in natural
  language; the model (llmd) gets the shell's syntax, commands, directory
  and files, and proposes one command line through a tool; `sh` shows it
  and runs it only after a yes (a key, or a line from a redirected input).
  Network test: `sh -c "ask ..."` with yes and no, through both APIs. By
  hand, with Claude: "elenca i file in /disk con le loro dimensioni"
  became `ls -l /disk`, explained in Italian.
- **2026-11-17** — Protocols that describe themselves (mynos-wsd.2):
  `Wire` codecs carry their shape (`Wire.shape`, `Wire.field`, named
  variant cases); `Ipc.PROTOCOL` has `summary` and `requests` (block/1,
  net/1, llm/1 described); `Ipc.Make` services answer `"describe"`, netd
  too (`wire_put_shape`, a compact notation in C). Module `Tools`: a
  description becomes model tools (JSON Schema), called from JSON. Tests:
  shapes, JSON round trips, block/1's description (mynos-ocaml); netd's
  description equals `net.ml`'s, and `net_config`, `net_ping` and
  `llm_chat` called from JSON (network test).
- **2026-11-17** — The agent (mynos-wsd.3): `agent TASK` runs the model's
  tool loop with its own tools (`run_command`, `read_file`, `write_file`,
  `list_directory`) and the typed services' (`-s`, from descriptions);
  what changes things is confirmed first (y/n/a, `-y`); the recorder runs
  meanwhile (`/tmp/agent.trc`). llmd asks Claude to cache prompts, and
  counts cached tokens in `input_tokens`. `sh` now gives its own
  redirections to its programs (a `sh -c` whose output goes to a file sent
  its programs' output to the console, and their input read the console).
  Network test: three runs (confirmed, `-y`, refused) and the recording's
  nested calls. With Claude: a task in Italian (the IP address, the Date
  of https://example.com, into `/disk/note.txt`, read back) done with
  `net_config`, `fetch -i`, `write_file`, `read_file`.
- **2026-11-17** — The console (mynos-59g, `doc/decisions/console.md`):
  scrollback in the kernel's terminal (500 lines, Shift + Page Up / Down
  through `consoled`); UTF-8 output decoded to code page 437, six glyphs
  of VGA's font redrawn at boot as À È Ì Ò Ù €; keyboard layouts `us` and
  `it` with AltGr (`keymap`, `CONSOLE_KEYMAP`); UTF-8 line editing in
  `consoled` and `sh`; `consoled` reads COM2 (IRQ 3), so the host's
  terminal is a console with copy and paste (`SERIAL=1
  tools/run-demo.sh`). Found on the way: a burst of input (a paste) left
  `consoled`'s semaphore ahead of its queue, and the next reads returned
  an end of file (the shell exited). Also the agent's `run_ocaml` and
  `ocaml_signature` (mynos-vdj): OCaml type-checked by `ocamlc` inside
  MyNOS before it runs. Tests: the screen read from VGA's memory through
  QEMU's monitor (CP437 bytes, the scrollback's mark), the Italian layout,
  input and a paste over COM2, `run_ocaml` with a program that compiles
  and one that does not.
- **2026-11-17** — Fixed: without a second serial port (QEMU's window,
  `tools/run-demo.sh`) `consoled` looped forever emptying COM2 (a missing
  port reads 0xFF): the system crawled and the shell kept restarting.
  COM2 is used only if present, loops on it are bounded, and a test boots
  without it.
- **2026-11-17** — README: a "Using it" section (the console's keys and
  layouts, `SERIAL=1` for copy and paste with the host, language models:
  `llm.env`, `llm`, `ask`, `agent`); its status paragraph brought up to
  date.
- **2026-11-17** — The graphical interface, phases 1 and 2 (mynos-9lr,
  `doc/decisions/gui.md`): `mapPhysical` (28) in the kernel (device pages
  are not counted as RAM); `displayd` (C): BGA 1024x768x32 past the text
  memory, VGA registers saved and restored, PS/2 mouse and vmmouse, keys
  from the console, windows in shared memory composed with title bars, a
  menu and a clock, "display/1" described (variants in `wire_put_shape`);
  `Gfx` (C primitives in the runtime, Terminus 8x16), `Display`, `Gui`;
  programs `gui`, `welcome`, `clock`, `services` (forms from descriptions,
  calls through `Tools`). Tests: Gfx's pixels; a graphical boot driven
  through QEMU's monitor (screen dumps: the top bar, focus, a click
  opening a window, Exit back to text mode); `gui check` (displayd's
  description is `display.ml`'s).
- **2026-11-17** — The GUI, phase 3: terminal windows. `libmynos` sends a
  program's console (reads, modes, and the output of fds 1 and 2, with the
  new `CONSOLE_WRITE`) to the service `MYNOS_CONSOLE` names; `terminal`
  (OCaml) is such a service, runs `sh` in it, and draws its output
  through a VT100 emulator. `sh`, pipes and `edit` (full screen) run in a
  window. The graphical test opens one, runs a command in it, and reads
  its effect from the text console after Exit.
- **2026-11-18** — Scrolling (mynos-73m, `doc/decisions/gui.md`): clipping
  in `Gfx` (`with_clip`, nested), the mouse wheel in `displayd` (vmmouse,
  PS/2 IntelliMouse) as a `wheel` event of display/1, `Gui.scroll` (a box
  whose content's height is measured as it is drawn), a 1000-line
  scrollback with a scrollbar in `terminal`, scroll boxes in the service
  explorer. Our toolkit rather than microui, with microui's design. Tests:
  nested clips; the graphical test scrolls a terminal back with the wheel.
- **2026-11-18** — `shutdown` (and `shutdown -r`): init serves "power/1"
  (module `Power`, described): it ends the graphical session, then turns
  the machine off through ACPI (PM1a control: 0x604 in QEMU, 0xB004 in
  Bochs, 0x4004 in VirtualBox) or resets it through the keyboard
  controller. Any process may ask (one user); the power is init's, which
  has the io privilege. Also in the GUI's menu ("Shut down"). Tests: the
  graphical boot ends with `shutdown` (QEMU ends by itself), another with
  `shutdown -r` under `-no-reboot`.
- **2026-11-18** — Fixed: a kernel panic at the third boot after
  `shutdown -r` ("lmemtrack.c: Block not found", after "kernel heap: free
  list corrupted"). The physical memory manager marked itself ready
  before allocating its own arrays; the pages those allocations took went
  through `pmem_set` with the reference counts not there yet, read from
  low memory, which a reset leaves full of the BIOS's values: a page left
  unmarked was given twice. Also: the kernel zeroes its BSS at entry, and
  fresh frames (`__OS_askPages` with `alloc_now`) are zeroed. A test
  restarts three times and checks that each boot reaches the shell.
- **2026-11-18** — The logo in the GUI: the 2003 website's drawing as grey
  masks (`gui/make-logo.sh`, PGM), drawn as ink of one colour
  (`Gfx.load_mask`, `Gfx.draw_mask`, with an opacity and the clip): light on
  the welcome window's banner, faint in the desktop's corner (displayd).
  Tests: a mask's pixels (mynos-ocaml); the logo and the watermark found on
  the graphical test's screen.
- **2026-11-18** — The legacy toolchain retired (mynos-g8l): it had found
  nothing the dev one did not, cost half an hour per kernel or
  library change, and left the tree unusable for the demo meanwhile. Its
  last verified commit is tagged `legacy-last` (`git checkout legacy-last`,
  `tools/build-all.sh legacy`). Removed: `mynos-byterun/` (OCaml 3.06), the
  legacy container, the dietlibc branches, the 2008 demo of
  `tools/run-demo.sh`; the scripts take no toolchain argument. Closed
  mynos-pg9 (3.06's `frexp`).
- **2026-11-18** — The agent window, GUI phase 4 (mynos-dyv,
  `doc/decisions/gui.md`): the agent's loop moved into the library
  (`Agent`: events out, confirmations asked through a function, a session
  that keeps its conversation), used by `agent` (unchanged output) and
  by `agent_window` (the menu's Agent, the welcome window's button): the
  task typed at the bottom, the conversation in a scroll box, the agent
  in a domain of its own, confirmations as Allow / Deny / Allow all in
  place of the task's field. Test: the graphical boot now has the network
  and the fake provider; a task typed in the window, its confirmation
  seen, Allow clicked, the command's file read back in text mode
  (`SHOTS=DIR` keeps the screens). Trace viewer: mynos-0o5.
- **2026-11-18** — Foundations for the trace viewer and the System window
  (mynos-bm9, `doc/decisions/tracer.md`): marks in recordings (a program
  labels its phases; the agent marks each model call and tool), a list of
  the live processes from the kernel (native call 33: pid, parent,
  privileges, threads, name), the registry's names (request 4, with
  their owners), `ps` in `sh`. Tests: the agent's marks in `trace calls`,
  `ps` naming consoled's service.
- **2026-11-18** — The recordings window (mynos-0o5,
  `doc/decisions/gui.md`): a recording as a timeline (a lane per process,
  calls as boxes, marks as lines; wheel zoom, drag, a mark's step on a
  click), as the list of calls, and a call's details (times, the first
  bytes of both messages); Open a file or Record a command. Opened from
  the menu and from the agent window (Recording). `Tracer.call` keeps the
  messages' first bytes and sizes; `Gui.spawn ~args`. Test: the agent's
  recording opened from its window, a mark's step, a call selected.
- **2026-11-18** — The System window (mynos-81t, the owner's idea,
  `doc/decisions/gui.md`): MyNOS's architecture live, from the hardware
  up (the kernel and its parts, drivers wired to their devices, services,
  programs), the processes as boxes that appear and fade; a recording
  replayed on it as arrows from client through the kernel to server,
  interrupts from devices, marks. Background jobs in sh (mynos-rk1):
  `PROGRAM &`, `$!`, collected when they end; the agent knows them. Test
  service `tests/greeter` (greeter/1). Tests: the agent starts greeter
  with `&`, `ps` shows it with its name, a client gets its greeting; in
  the graphical session, the System window's layers, a replayed call's
  arrow, a ghost, a new process outlined.
- **2026-11-18** — `kill` (mynos-6hb): native call 34 ends another
  process as killed (signal 9), its IPC, semaphores and memory freed as at
  its exit (`endProcess`, generalised from `killProcess`: on one
  processor, every thread of another process is in some queue); not
  init, nor a process with a privilege the caller lacks. `kill PID` or
  `kill SERVICE` in `sh`, `Mynos.kill`. The GUI: the top bar has a tab for
  each window (a click brings it to the front); the close box closes on
  release, on it. The System window matches a recording's processes by
  pid and program (another boot's recording: ghosts), and puts the
  ghosts that served calls among the services. Tests: kill by name and by
  `$!`, init refused; a slip off the close box, a close, a tab; another
  boot's recording (`tests/greeter/old-boot.trc`).
- **2026-11-18** — A terminal closed with its close box left its sh
  running, reading a console that was gone (the owner saw the processes
  grow). Now a read from a console that has gone is the end of the input,
  and the terminal ends sh and its descendants when closed (a hang-up).
  Test: after the graphical session, `ps` shows one sh and no terminal.
- **2026-11-18** — The agent builds programs (`build_ocaml`): compiled
  into a file it names, with MyNOS's libraries (also `Gfx`, `Display`,
  `Gui`), its source kept beside it, not run; windows and services are
  then started with `&`. Its prompt now says how a window is drawn and
  how a terminal program places characters (VT100 sequences, the key
  mode). `run_ocaml` says it is not for programs that keep running. The
  fake provider takes a JSON object as a tool's input. Test: a program
  built by the agent, run from sh.
- **2026-11-18** — The System window says what each process is written
  in, OCaml (bytecode on `ocamlrun`) or C: the kernel marks the processes
  started as `ocamlrun` (`MYNOS_PROC_BYTECODE`, `Mynos.process.bytecode`).
- **2026-11-18** — `tools/run-tests.sh` runs its boots in five lanes at
  once (mynos-9vi): 4.5 minutes instead of 10-11. Each lane appends to
  its own part of the log and saves the results it found for the checks;
  the graphical session's fake model has its own port (47091). `LANES=d`
  runs a lane alone while working on it, `KEEP=1` keeps the logs and
  screens. The full run stays the check before a commit.
- **2026-11-18** — Choosing files (mynos-kcl): `Gui.file_picker`, a
  modal panel in immediate mode (places, the path in parts, entries, a
  filter), used by Recordings and System for their recordings; and Files
  (mynos-4ss), a file manager: places with the service that serves each,
  open by type (programs started, recordings in Recordings, texts and
  images viewed), new folder, rename, delete, copy, cut and paste
  between services. Test: in the graphical session, a file copied from
  /tmp to /disk, viewed, a folder made; checked from text mode.
- **2026-11-18** — Ctrl-C (console.md, section 4): sh tells its console
  the program it waits for, and Ctrl-C ends it (kill; `$?` 137, the screen
  restored), unless the program turned interrupts off (termios ISIG:
  editors, displayd). In consoled and in Terminal windows. A graphical
  program started outside the session says so and ends (displayd refuses
  the window). Tests: Ctrl-C on the text console and in a Terminal
  window; a window from text mode.
- **2026-11-18** — Screenshots in the README (the welcome window, the
  System window, the shell), taken by `tools/screenshots.sh` (QEMU
  headless, driven through its monitor; `tools/ppm2png.py` converts
  QEMU's screen dumps with the standard library only). The README says
  the project was taken up again in 2026 with the help of AI.
- **2026-11-18** — fatfs reads faster (the owner saw two `cat` of one
  file on /disk scale badly). Measured with the recorder: a 16 KB READ
  was 32 one-sector requests to ata (512-byte clusters on
  `system/disk.img`), 15-20 ms. Now consecutive sectors are asked in one
  request, sectors are cached (2 MB, write-through), an open file keeps
  its cluster chain: 2.85 ms the first time, 0.64 ms from the cache. fatfs
  and ata still serve one request at a time. Test: a 100 KB file read
  twice, the disk requests counted in the recordings (8, then 0).
- **2026-11-18** — The tour (mynos-5zp, `doc/decisions/gui.md`): lessons
  on how an OS works (`/tour.txt`: a file from the RAM disk, a directory
  from the disk, a program born, the network, a language model), each run
  under the recorder and replayed in the System window with its words at
  the steps it explains; the System window shows processes born and
  ending. In the menu and the welcome window. `run-tests.sh`: a section
  that fails no longer stops its lane (the results it found are kept).
  Test: the third lesson replayed, at the birth of hello.
- **2026-11-18** — Services that come back (mynos-16h,
  identity-and-permissions.md section 8): init restarts a service that
  crashes or is killed (5 times a minute at most); libmynos and Ipc
  clients look a service up again when its port is gone. Two kernel bugs
  found on the way: `kill` did not free the killed process's ports and
  channels (they check their owner against the current process), and a
  port whose owner died listening on it was never freed, so a client that
  connected waited for ever. Tests: fatfs killed, back, used by sh; an
  OCaml client of greeter finds it again.
- **2026-11-18** — Files over typed IPC (mynos-7a1, typed-ipc.md): fs/1
  (`Fs`, `mynos_fs.h`) replaces the file services' C structs. tmpfs and
  fatfs serve it typed, memrofs (C) through `mynos_wire.h`, libmynos is
  its client; a directory comes in one List reply; the client is the
  caller the kernel names. Recordings decode it like any protocol
  (`fs/1 Open ("init.rc", 0)`); the tour's notes and the tests follow.
  Tests: memrofs lists, refuses a write, describes fs/1 as `fs.ml` does.
- **2026-11-18** — OCaml's threads (mynos-09i, ocaml-runtime.md): the
  systhreads and unix C stubs, built with musl from sources the container
  keeps, are linked into `ocamlrun` with their primitives; programs link
  the compiler's `unix.cma` and `threads.cma` with `-noautolink` (no
  shared libraries); both are on the RAM disk for `ocamlc` inside MyNOS.
  The console stubs release the runtime lock while they wait. Tests:
  threads with Mutex, Condition, Event, Thread.delay, and MyNOS calls
  that wait while other threads run; a threaded program compiled inside
  MyNOS.
- **2026-11-18** — The last C protocols to typed IPC (mynos-nty,
  typed-ipc.md): registry/1 (C registry, libmynos client, module
  `Registry`; the registry is in its own table) and console/1 (consoled,
  terminal windows, libmynos, sh's `keymap`; module `Console`; the
  caller from `channelPeer`, no pid in the request). `Ipc.Make` gains
  `decode`/`reply` for services that answer later. The recorder decodes
  both; tour notes follow. Every MyNOS service now speaks typed IPC.
- **2026-11-18** — The manual's architecture appendices (mynos-1t9,
  `doc/manual/`): A to J, written against the code, every claim checked
  in it. Writing them found bugs, filed: the FPU state not saved
  (mynos-t6p), kernel writes ignoring read-only pages (mynos-bvz), a
  message mapped into the kernel's page table (mynos-py9), unchecked
  pointers in Linux calls (mynos-3po), munmap of the RAM disk
  (mynos-q5b), IPC waiters never woken (mynos-3bb, mynos-blv), page
  directory entry 255 (mynos-vm8), anyone may record (mynos-kwe) or
  write the disk and power off (mynos-dow), C stdio input (mynos-d6k),
  and minor findings (mynos-6qs, mynos-1ev, mynos-f2d, mynos-uoq).
  Stale lines here and in the decision docs corrected.
- **2026-11-18** — Each thread its own floating-point state (mynos-t6p):
  `switchTo` saves and restores the x87/MMX/SSE registers
  (`FXSAVE`/`FXRSTOR`, `FNSAVE`/`FRSTOR` without FXSR) in a 512-byte
  area of the `tss_t`; new threads start from a clean state recorded at
  boot, a forked child from its parent's; SSE is turned on (CR4 OSFXSR,
  OSXMMEXCPT: it was off, an SSE instruction ended the program); the
  kernel is compiled with `-mgeneral-regs-only`. Test `tests/fpu`: two
  threads keep x87 and SSE values and their rounding mode across
  preemptions (it fails on the old kernel).
- **2026-11-18** — The kernel's writes respect read-only pages
  (mynos-bvz): CR0.WP is set before the first task switch, so a system
  call writing into a copy-on-write page copies it first (a sent
  message's frame was changed under its receiver). Every kernel mapping
  is now writable on purpose (boot's identity map and page-table
  windows, kernel stacks, process info pages, the external window, the
  copy-on-write window); a kernel write to a read-only page is logged.
  And the pointers of `clock_nanosleep` (both) and `_llseek` are checked
  (mynos-3po; the other Linux calls with pointers were audited). Tests:
  `tests/abi` (pointers into the kernel refused; a kernel write keeps a
  sent message intact).
- **2026-11-18** — A message too large for the receiver's free linear
  space is refused (`MYNOS_ERR_FULL`, mynos-py9): `__OS_mapPagesTo`
  ignored `__lmt_allocArea`'s failure value and mapped the pages at page
  1, over the kernel's page table; the machine reset. Test in
  `tests/abi` (the linear space filled with `mmap`, a 128 MB send);
  without the fix the machine reboots in a loop.
- **2026-11-18** — Four kernel bugs from the appendices' review, each
  with a test in `tests/abi` that fails without the fix:
  `munmap` refuses the RAM disk's shared page tables (mynos-q5b; with
  CR0.WP it had become a kernel panic); page directory entry 255 is left
  empty (mynos-vm8: it pointed at physical page 0 with the user bit, and
  a program could map any frame for itself through the EAX the page
  fault handler saves at address 0); freeing a channel end wakes the
  thread waiting on the other side (mynos-3bb); `listenPort` skips a
  connector that ended while queued, and `freePort` wakes the queued
  ones (mynos-blv).
- **2026-11-19** — C stdio over libmynos (mynos-d6k,
  `mynos-lib/src/stdio.c`): musl's five internal I/O functions
  (`__stdio_read`, `__stdio_write`, `__stdout_write`, `__stdio_seek`,
  `__stdio_close`) and `fopen` replaced at link time (`mynos.mk` names
  them with `-u`), on libmynos's `read`, `write`, `ioctl`, `lseek`,
  `close`, `open`. `fopen` reaches the file services, `fgets(stdin)`
  reads the console or a redirection, `printf` follows redirections and
  terminal windows. Test `tests/stdio`, run from `sh` in the seventh boot
  (a typed line, a piped one).
- **2026-11-19** — One recording at a time (mynos-kwe): the recorder
  belongs to the process that started it, which alone stops, reads and
  frees it until it ends (`MYNOS_ERR_BUSY`/`DENY` for others;
  `Tracer.Busy`, `Tracer.free`). `trace` and the agent free the kernel's
  buffer when done (768 KB stayed allocated); `trace` reports a busy
  recorder, the agent works without recording, the Tour shows the
  message. Any process may still record (identity-and-permissions.md,
  section 9). Test in `tests/abi`.
- **2026-11-19** — The manual's Parts II and III (mynos-1t9,
  `doc/manual/05-...` to `24-...`): user's guide (installation, the
  console, files, programming inside, networking, the graphical session,
  watching the system, language models, command reference) and
  programmer's guide (C and OCaml programs, processes, IPC, typed IPC,
  files and console, networking, graphics, language models, the
  recorder, drivers, reference pages), written against the code, their
  commands and examples run in MyNOS. The complete examples are in
  `doc/manual/examples/`, compiled by `tools/build-examples.sh` (in
  `build-all.sh`). Fixed on the way: `mv` to the same name in other
  letters emptied and removed the file (sh fell back to copy-and-remove
  on any error; fatfs refused the new spelling: mynos-qaw); a C
  program's redirected stdout lost all but its first line (libmynos
  closed the file before musl flushed); `isatty` follows redirections;
  a window whose session has ended closes quietly (`Gui.run`). Filed:
  mynos-n16 (httpd serves llm.env), mynos-5dd, mynos-dby, mynos-smw,
  mynos-wvv.
- **2026-11-19** — The manual's Part I (mynos-1t9): welcome, why MyNOS
  (the 2002 page quoted, and what each of its points became), the
  historical context (2000-2004), the timeline (2002-2004 from the CVS
  history and the SourceForge news, the ZX Spectrum test of 2003, the
  restart of 2026). The whole working text is written. And the minor
  issues filed by the manual's review, fixed: httpd serves no hidden or
  `.env` files (mynos-n16); the Services window asks every registered
  service; a program reaches its own address (lwIP loopback); netd
  rereads `/disk/ca.pem` when it changes; `mremap` answers ENOMEM
  quietly; sh offers only programs as commands, `ls -a`, a bounded
  history file, a clear `mkdir` error on `/tmp`; Ctrl-C on a program
  waiting for input no longer swallows the next line, and works from the
  serial terminal in raw mode; `edit` takes Ctrl-C as a key
  (`Mynos.console_mode ~isig`); llmd logs to the log; kilo clears the
  screen; `ata` started from sh says it is a driver; `driverRegister`
  no longer fills the 2002 service table; ata waits before the cache
  flush and checks it; Http finds a body's end once; Gui keeps its ticks'
  pace and redraws after a click; `Tracer.stop_and_save`;
  `Mynos.spawn ~env:[||]` gives an empty environment; a closed port is
  "connection refused"; module command lines of 255 characters, a longer
  one said; memrofs's self-test quiet without AUTOEXEC.BAT; the welcome
  screenshot redone (mynos-wvv, mynos-5dd, mynos-smw, mynos-dby).
- **2026-11-19** — One primitive each for `spawn` and `console_mode`
  (the owner's choice): `caml_mynos_spawn` takes the environment as an
  option (None: ours), `caml_mynos_console_mode` takes `isig` (-1
  unchanged); `caml_mynos_spawn_env` and `caml_mynos_console_signals`,
  added the same day to keep old bytecode working, are gone. Bytecode
  compiled before this (outside the build) must be compiled again.
  `tools/build-examples.sh` runs last in `build-all.sh`, after the OCaml
  library.
- **2026-11-19** — The Tour's sixth lesson, *A service that dies*
  (`gui/tour.txt`): `kill fatfs; ls /disk`, with notes on the registry's
  `List`, the kernel ending `fatfs`, `init` starting a new one, its reads
  through `ata`, its `Register`, `sh`'s lookups until it is back, and the
  directory from the new one. Each note checked against a recording made
  in MyNOS.
- **2026-11-19** — A bootable ISO (mynos-sc9, first part):
  `tools/make-iso.sh` makes `tmp/mynos.iso` (not kept by git) with GRUB
  for PC BIOS; the dev container gains `grub-pc-bin` and `xorriso` (a
  last layer). Booting under GRUB found two bugs of 2002, hidden by
  QEMU's multiboot loader: `clear_page_table` (`start.asm`) cleared only
  the last byte of each entry (QEMU gives zeroed memory, GRUB does not:
  its leftovers became present page tables); and `_init_gdt` loaded the
  GDT without reloading the segment registers (QEMU's selectors match
  MyNOS's by chance, GRUB 2's do not: the first `iret` faulted). The
  ISO boots to `sh` in 3 s, with the disk, the network and the
  graphical session.
- **2026-11-19** — `make-iso.sh` also makes a clean disk,
  `tmp/mynos-disk.img`, every time with `system/Makefile`'s recipe
  (`DISK=...`): an empty FAT32 and a README, never the developer's
  `system/disk.img` (which holds `llm.env`). Booted with the ISO: `/disk`
  holds only `README.TXT`, and llmd says no model is configured.
- **2026-11-19** — `edit` takes UTF-8 (mynos-wv4): lines stay UTF-8
  strings, the cursor, the columns, Backspace and Delete count
  characters, Notty's `Uchar` keys are inserted (they were dropped), and
  what is shown keeps accented letters (bytes that are not UTF-8 become
  `?`). Test in the seventh boot: accented letters typed on the serial
  terminal, one erased, the file saved and read back.
- **2026-11-19** — The log inside MyNOS (mynos-lfv): the kernel keeps
  its messages and the services' (`printk`, call 31) in a 64 KB ring,
  read with native call 35 (`mynos_klog`, `Mynos.log_position`,
  `Mynos.log_read`); the `log [-f]` program and the Log window (the
  MyNOS menu's tenth item). Versions (mynos-nec, the owner's choice):
  the build's year and month and the commit, `2026.11-71dc1d2`, from
  `tools/version.sh`, written by `build-all.sh` to `VERSION` (not kept
  by git); the kernel prints `Welcome to MyNOS - v...` first and answers
  `uname` (Linux 122); `Mynos.version`, `sh`'s `version`, the welcome
  window, GRUB's menu entry. The README shows the 2003 logo.
- **2026-11-19** — Releases (mynos-sc9): `tools/make-release.sh` makes
  `tmp/release/mynos-VERSION.tar.gz` (and a `.sha256`): the ISO, a clean
  disk, `run-mynos.sh` (only QEMU needed: the disk copied on the first
  run and kept, `--serial`, `--no-net`, `--http`, `--mem`,
  `--reset-disk`, `llm.env` copied in when mcopy is there), a README,
  `llm.env.example` and the licences. README: "Try it"; manual 5.2.
- **2026-11-19** — Manual 5.1: what a release needs (QEMU only; mtools
  and python3 optional) apart from what building needs.
- **2026-11-19** — `sh`'s Tab quotes (mynos-f7k): the word is found as
  the lexer reads it (a space inside quotes does not end it), completed
  on its value, and written back between double quotes when it has a
  space or a character the shell reads, or was begun in quotes; a
  directory's quote stays open. Test in the seventh boot.
- **2026-11-19** — MyNOS in the browser (mynos-2a2): the release's ISO
  and disk boot unchanged on v86 (no network). `tools/make-web.sh` makes
  the static site (images in 1 MB zstd chunks, ~10 MB);
  `tools/publish-release.sh` publishes the GitHub release and the site
  on GitHub Pages (`gh-pages`). README and manual 5.2 link the page.
- **2026-11-19** — First release published: v2026.11-89918d5 on GitHub
  (archive and checksum), and MyNOS in the browser at
  https://ctrl-z-bg.github.io/mynos/ (GitHub Pages, branch gh-pages).
  publish-release.sh: GitHub enables Pages by itself on the first push
  of gh-pages, so a 409 there is not an error.
- **2026-11-19** — Manual, chapter 3 checked against sources (an outside
  review): MINIX 1's drivers were kernel tasks, Singularity's contracts
  are stronger than MyNOS's request/reply, SPIN added, Mach/L4 and seL4
  stated precisely, Inferno softened; "finished" defined once (2.3);
  SourceForge registration 2001-09-05 in chapter 4; appendix J: Liedtke
  1993, SPIN, JNode, Syme.
- **2026-11-19** — Manual 3.2: the Lisp machines, an operating system
  whose master was a functional language, MyNOS's inspiration (the 2002
  page cites them); appendix J: the MIT progress report and manual.
- **2026-11-19** — Manual 5.4: the first boot's transcript starts with
  the kernel's greeting and version.
- **2026-11-19** — Manual 5.4: the four boot modules named (ocamlrun,
  registry, memrofsd, ramdisk.dsk).
- **2026-11-19** — Manual, second outside review of chapter 3: the Lisp
  machines (language safety apart from process isolation, hardware by
  generation, the 2002 analogy quoted exactly), seL4's machine-checked
  proof, Singularity in appendix J. Chapter 4: the SourceForge news
  before November 2002 (2002-01-08, 10-03, 10-11, 10-22: the OCaml VM as
  a process), semaphores on 11-26.
- **2026-11-19** — Manual figures: 12 new screenshots (the menu, tabs,
  the Terminal, Services, Files; Recordings, the Tour's replay, a
  service that dies and comes back; the agent's confirmation and result;
  Life). `tools/screenshots.sh` makes all 15 on a clean disk (no longer
  system/disk.img), the agent's only with llm.env. Agent window: tabs
  drawn as a glyph (mynos-1cz).
- **2026-11-20** — OCaml's libraries measured inside MyNOS (a probe of
  about 80 functions): the standard library, files, threads, domains and
  Dynlink work; `Unix` without pipes, `dup`, `select`, sockets or
  `create_process`. Added `Str` (its stubs kept by the dev container)
  and `Num` (`third_party/num`) to the runtime and the RAM disk. Fixed
  `Sys.time` (the kernel counts each process's CPU ticks: `getrusage`,
  `times`, the CPU-time clocks), `getuid` and friends (0), and `O_EXCL`
  (fs/1's `o_excl`, in tmpfs and fatfs). New boot in `run-tests.sh`:
  `tests/libs`. Closed mynos-rld, mynos-yux, mynos-0xy, mynos-469,
  mynos-0r1.
- **2026-11-20** — OCaml's `Graphics` on MyNOS (`graphics/`): the
  `graphics` package's interface written again in OCaml on `Display`
  and `Gfx`, drawing in a backing store shown in batches (every 20 ms
  while drawing, and at every read of the input). `display/1`'s
  `next_event` with a negative timeout does not wait (`Display.poll`).
  `graphics.cma` on the RAM disk; its test in the graphical session's
  boot; 2048-ml compiled unchanged and played. Manual 20.6. Closed
  mynos-0rn.
- **2026-11-20** — Compiling inside MyNOS links the libraries a program
  names: the toplevel's `compile` and the agent's `run_ocaml` and
  `build_ocaml` add `unix.cma`, `threads.cma`, `str.cma`, `nums.cma`,
  `graphics.cma` when the source mentions their modules
  (`Agent.ocamlc_libraries`). Found by the agent, which wrote a
  Graphics program and had to call `ocamlc` by hand. Checked in the
  seventh boot.
- **2026-11-20** — 2048-ml (Philip Xu, BSD) in `third_party/2048-ml`,
  built against `graphics.cma` and put on the RAM disk (`/2048.byte`,
  156 files). The agent's tree in the wind is the manual's second
  Graphics example (`examples/20/tree.ml`, 20.6). `tools/clean-all.sh`
  now cleans `graphics`, `third_party/num` and `third_party/2048-ml`.
- **2026-11-20** — Packages: `pkg` (mynos-vcd, `doc/decisions/packages.md`)
  and the repository ctrl-z-bg/mynos-packages, with `2048` and `tree` (renamed `windtree` the same day: `tree`
  is Unix's command for directory trees).
  Hybrid packages: bytecode, installed when this runtime can run it
  (magic number, primitives), and sources, compiled inside MyNOS
  otherwise. 2048 left the RAM disk (its Makefile too: the package is
  built by `tools/pkg-build.sh`). Seventh boot: 2048 installed as
  bytecode, the tree compiled from its sources, 2048 removed. Manual
  9.8, 13 (PKG), H.9.
- **2026-11-20** — The package `tree` renamed `windtree`; `pkg list -i`
  lists the installed packages only, from `/disk` (no network), with
  the index's newer version if the cached index has one.
- **2026-11-20** — Manual 4 (timeline): Tommaso Schiavinotto's and
  Alessandro Tommasi's work cited for what it was, from the git history
  and SourceForge's news: multiboot, the ELF loader and the semaphores
  (Tommaso); `fork`, `lmemtrack`'s copy and forced areas, the ZX
  Spectrum (Alessandro); the first commit, the IPC of 2004, the ZX
  Spectrum (Cesare). Each is named three times. The row on a Makefile
  target is gone.
- **2026-11-20** — The Packages window (`packages.byte`, the MyNOS menu's
  Packages): the index's packages, the installed ones marked, Install,
  Upgrade, Run, Remove, Update index; each runs `pkg` as a process,
  its output shown as it comes. `pkg`'s reading of the index and of the
  installed packages moved to module `Pkgdb`, shared by both.
  `/disk/pkg/url` names the repository for every program. Tested in the
  graphical session (lane d): the window reads the index from the
  host's copy. It reads the installed packages at its start and after
  each job only: read at every frame, they were open when `pkg remove`
  came, and fatfs does not remove an open file (JOURNAL, "A window that
  read too often"). Manual 10.3, 10.14 (new), 13 (PACKAGES).
- **2026-11-21** — Small fixes before the printed manual: a tab drawn as
  a diamond (`Gfx.text` and `Gfx.cells` expand tabs, the agent window
  wraps them; mynos-1cz); `connect` and `connect_tls` fail with
  "timeout" after 20 s, the TLS handshake included (netd; mynos-8t3);
  `fstat` on the console is a character device, not the program's
  bytecode module (libmynos; mynos-1ev); after `netd` comes back,
  `httpd` listens again instead of asking a dead socket for ever;
  `displayd` without the Bochs VGA and `fatfs` without a disk end with 0,
  so `init` does not start them five times; a `tmpfs` read after a seek
  past the end is empty (mynos-f2d); `trace -o FILE -s N`, the System
  window's serial ports (mynos-uoq). Manual 19.4, appendix E.
- **2026-11-21** — Manual figures 12-1 and 12-2 taken again: the agent
  window's lines no longer show a tab as a diamond. The other figures
  differ only in clock and timing; all are to be taken again at the
  release, for the version they show.
- **2026-11-21** — Applications as packages (mynos-vws, from
  `tmp/ocaml-apps-ideas.md`). `pkg`: dependencies (installed first), data
  packages, a package's commands as scripts of one line that run its
  program, the window to run from Packages (`run`), its documentation
  (`doc`), `pkg search`, `pkg upgrade`; the Packages window shows the
  commands and what a package needs, and Run only for windows. `sh` runs
  a file whose first line is `#!PROGRAM ARGS` (OCaml's bytecode, which
  starts with one too, excepted). New packages: `utils`, `calc`, `mines`,
  `blocks`, `snake`, `sudoku`, `life` (the manual's, with patterns and
  RLE files), `solitaire`. Seventh boot: `utils` and `calc` installed, a
  pipe through `sort`, `head` and `grep`, `calc`, a `#!/sh.byte` script.
- **2026-11-21** — More packages (mynos-vws): `zmachine`, a Z-machine
  interpreter in OCaml (`Zvm`: runs until it needs a line, a key or a
  file name; a window in the graphical session, the terminal outside
  it); Czech's 406 tests and all of Praxix's pass, Zork I to III play.
  `view` (PNG with an inflater of its own, interlaced and with palettes
  too, BMP, PPM/PGM/PBM) and `paint` (pencil, brush, shapes, fill;
  saves PNG, compressed by a small deflate). A package of data can have
  commands: scripts that run the window it names (`#!zmachine STORY`). A
  package's sources may be another's (`paint` uses `view`'s). Seventh
  boot: `zmachine` installed, Czech run (`tests/zmachine`).
- **2026-11-21** — Packages `wiki` (Wikipedia's API, in a thread so the
  window keeps answering), `feeds` (RSS and Atom, a small XML reader of
  their own; `/disk/feeds.txt`), `manual` (the chapters of
  `doc/manual`; `man pkg`, `man Gui`, `man -k`, `man 13`, a screenful at
  a time on the console; a window with the chapters and a search),
  `scheme` (OCS 1.0.3, changed for OCaml 5: Scheme strings as `bytes`,
  ports on channels, `(exit)`; `third_party/ocs/MYNOS.md`). The agent
  reads the tools of the installed packages (`/disk/pkg/*/tool.json`):
  tried with a model, it used `calculate` and `wikipedia` unasked.
  `Gui.scroll_to`. Lua-ML was looked at and left out: it is Lua 2.5
  (1996), not the Lua of today. Seventh boot: a Scheme file run, `man
  pkg`.
- **2026-11-21** — `displayd`'s timer checked the windows' deadlines
  every 100 ms, so no window got more than 10 ticks a second (`snake`,
  `blocks` and every animation were capped there); it now checks every
  10 ms for 2 s after a window asks for a shorter one. Packages `camlboy`
  (CAMLBOY by linoscope, MIT, its library unchanged; a window of MyNOS's,
  frames run by the clock, keys held for a moment after each press since
  windows get no key release), `tobutobugirl` (Tangram Games' Game Boy
  game, MIT and CC BY 4.0), `minotaur` (a text adventure of ours: a
  message crossing the registry, fatfs, ata and its interrupt, past the
  Minotaur who keeps the ports). CAMLBOY's benchmark inside MyNOS: 357
  frames a second under KVM, 18 without. Seventh boot: `minotaur`.
- **2026-11-21** — Each package has its documentation (`DOC`), which
  `pkg-build.sh` also writes to `OUTDIR/docs/NAME.md` for the packages'
  repository, whose page lists them all; `package.json` repeats
  `program` and `sources` for the `pkg` of 2026-11-20. Manual: 9.8 (a
  package's commands and needs, `pkg search`, `pkg upgrade`, the manual
  as a package, the repository's page for what comes after the book),
  10.14, 12 (the packages' tools), 13 (PKG), H.9 (the spec's other
  fields): a paragraph or a row each.
- **2026-11-21** — Packages `zork1`, `zork2`, `zork3` (mynos-vws): the
  story files Microsoft published under the MIT licence in 2025
  (`third_party/zork`, unchanged), packages of data that need
  `zmachine`. Installed from the host's copy and played in QEMU (the
  first moves of each). Published to ctrl-z-bg/mynos-packages, with the
  `zmachine` page that names them.
- **2026-11-21** — `httpd` receives files from the host (mynos-god):
  `curl -T FILE http://localhost:8080/PATH`, or the Upload form at the
  end of each listing; allowed to 10.0.2.2 on QEMU's user network, to
  anyone with `-w`; Host and Origin checked. Tested in the seventh boot
  (PUT, a form of two files, llm.env and a foreign Origin refused, the
  files read back by MyNOS). The menu's Applications (mynos-r33). KVM in
  the start scripts: `run-demo.sh` sets `KVM=1` when `/dev/kvm` can be
  used (`run-qemu.sh` adds `-accel kvm`; the tests do not set it), and
  the release's `run-mynos.sh` uses it unless `--no-kvm`. The manual
  (1.4) says where the up-to-date manual and the packages' documentation
  are (mynos-imk). The package `manual` renders quotes (">", the MyNOS
  FACTOR boxes and chapter 2's page of 2002) as boxes with a bar,
  ~~struck~~ text, rules ("---"), and leaves pictures out; they came out
  as raw marks.
- **2026-11-21** — Key releases (mynos-ap3): consoled's raw mode with
  `CONSOLE_RELEASES` (bit 8) follows each key with its release (kitty's
  form, `ESC [ code ; 1:3 u`); displayd asks for it, splits the input
  into one event per key and sends `Key_up`; `Gui` has `released` and
  `held` (cleared when the focus goes). camlboy presses and releases the
  Game Boy's buttons as keys are held: Right held and a jump no longer
  stops Mario. Test: `tests/keys` in the graphical session (two keys held
  at once, then released). All packages rebuilt (their bytecode holds
  `Display`).
- **2026-11-21** — Disk writes 6 times faster under KVM (mynos-ipg): a
  copy of 1 MB inside MyNOS from 7.6 s to 1.24 s, of 3 MB from 23 s to
  4.5 s. `fatfs` writes the clusters that follow each other in one
  request and keeps a file's chain as an array (it was walked, and
  appended to one cluster at a time, at every write); `ata` writes 16
  sectors a block (`WRITE MULTIPLE`) and flushes the drive's cache half a
  second after the last write, by a domain, instead of after every
  write (each flush is a sync of the image on the host); `Block.Flush`
  (block/1 case 3), which `init` calls before the power goes. What is
  left is KVM's: `rep outsw` costs a trip to QEMU per word (64 writes of
  32 sectors: 1.3 s under KVM, 0.09 s without; reads are fast in both).
  32-bit PIO or DMA would be next: not done.
- **2026-11-22** — The Packages window's Remove failed now and then
  ("package.json: Permission denied"): the window read the selected
  package's `package.json` at every frame (for Run), and fatfs does not
  remove an open file. It reads it with the installed list, at the start
  and after each job; `pkg` tries a file it cannot remove again for a
  second (the Applications window may be reading it).
- **2026-11-22** — Sound (mynos-7jn, `doc/decisions/sound.md`): the
  kernel's DMA area (call 29), `soundd` (SB16 driver and mixer, sound/1),
  module `Sound`, `play`; `SOUND` in run-qemu.sh, chosen by run-demo.sh
  and run-mynos.sh (`--no-sound`); the web page wakes the browser's
  audio. Measured first with a prototype: QEMU's recording and v86's
  samples (the browser's speaker adapter played from Node) both at 440 Hz.
  Test: seventh boot, a WAV file and a tone recorded by QEMU and checked
  by frequency. Manual: appendices A, B, E (new E.15, the next renumbered),
  chapters 5, 13 (PLAY), 24, H.
- **2026-11-22** — The System window shows the sound card: a Sound
  device (IRQ 5) wired to `soundd`, which it now places among the drivers.
- **2026-11-22** — Resizable windows (mynos-1e9): displayd draws a grip
  at a resizable window's bottom right corner (an outline while dragged)
  and maximizes it on a double click on its title; display/1 gets the
  event `resize` and the requests `resize` (new shared pixels) and
  `resizable` (a minimum size). `Gui.run ~resizable`, `Gui.width`,
  `Gui.height`. The Terminal resizes its grid (lines that no longer fit
  go to the scrollback) and tells the programs inside through console/1's
  new `size` (libmynos's `TIOCGWINSZ`, `Console.size`: sh's line editing,
  edit through notty, man's pager). Resizable: Terminal, Files, Packages,
  Applications, Log, Agent, Tour, and the packages manual, wiki, feeds,
  view. System, Recordings, Services and the games stay fixed. Test: the
  graphical session drags tests/keys's grip and maximizes it.
- **2026-11-22** — The manual's timeline (4.4) has 21 and 22 November:
  the packages, httpd's uploads, KVM, key releases, faster disk writes,
  sound, resizable windows.
- **2026-11-22** — Reinstalling paint just after a publish failed: "its
  BLAKE2b hash is not the index's". raw.githubusercontent.com served the
  index from its cache (5 minutes, the previous build's) and the archive
  fresh. Archives now carry the start of their hash in their name
  (`NAME-VERSION-HASH.tar`, tools/pkg-build.sh), and
  `tools/pkg-publish.sh` publishes into a clone keeping the previous
  index's archives: a cached index finds its own. pkg is unchanged.
- **2026-11-22** — Text and its text box (mynos-y87.1, .2,
  `doc/decisions/studio.md`): module `Textarea` in mynos.cma (lines,
  selection by mouse and Shift, undo/redo, clipboard, find, colours with
  OCaml's built in, marks, ranges read and replaced); `text` on the RAM
  disk, the MyNOS menu's Text, Files' Edit. consoled sends Shift with the
  arrows, Home and End as xterm does (`ESC [ 1 ; 2 A`), released with the
  modifier. Test: the graphical session types in Text and saves.
  Next: MyNOS Studio, a package (the epic mynos-y87).
- **2026-11-22** — Kernel: Exit with a window program started from a
  Terminal hung the system (the kernel spun in `__lock`): a thread woken
  by a `V`, which hands it the semaphore's lock, and killed before it ran
  kept that lock for ever. Threads now remember a handed lock
  (`semHeld`), freed by `endProcess`. The kernel's Makefiles track header
  dependencies (`-MMD -MP`). Found by MyNOS Studio's test.
- **2026-11-22** — MyNOS Studio, the package `studio` (mynos-y87.3-.7,
  `doc/decisions/studio.md`): tabs on Textarea; Build with the ocamlc
  inside MyNOS (errors marked and listed), Run with Studio as the
  program's console (studiorun<pid>); Watch under the event recorder
  (whom the program talked to, nested calls, the slowest); New service
  (a typed service from a template), Run as service, Restart; completion
  from the running services' descriptions; Studio is a service, ide/1
  (studio<pid>), and its agent pane is MyNOS's agent given it: a replace
  shows as lines removed and added and waits for Allow. Tested by hand
  with a real model (read, replace, build); the graphical session's test
  installs it and runs its first program.
- **2026-11-22** — The clipboard, a service (mynos-vlr): `clipboard`
  (`services/clipboard`, started by init, protocol clipboard/1, module
  `Clipboard`); Textarea and Gui's fields copy and paste through it, a
  Terminal pastes on a right click, utils' `clip` from sh. Windows ask
  before closing with unsaved changes (mynos-ia2: `Gui.run ~unsaved`;
  Text, Paint, Studio). utils 1.1: `df` (mynos-0nc), on fs/1's new
  `space` (memrofs, tmpfs, fatfs). Tests: the seventh boot's df and clip.
  Studio 1.1 keeps its files in `/disk/studio/`; Paint 1.1.
- **2026-11-22** — Studio 1.2: completion from any module's interface too
  (`Gui.`, `List.`, `Graphics.`: `ocamlc -i` on `include M`, once a
  module, in a domain), beside the running services' requests.
- **2026-11-22** — Package documentation with pictures (mynos-9q1):
  `packages/NAME/images`, published as `docs/NAME/` in mynos-packages;
  `tools/pkg-shots.sh NAME` makes them from `packages/NAME/shots.sh`
  (a clean disk, the package from `tmp/packages`). Studio's README has
  seven, the agent's among them. Studio: a completion list that said
  "reading" for ever is asked again when an interface has been read.
- **2026-11-22** — Selecting text with the mouse: the Terminal (cells,
  lines numbered across the scrollback; mynos-b3k) and every Gui window
  (mynos-anc: what `label`, `paragraph` and the new `Gui.text` draw is
  registered each frame; a drag or a double click selects, copied on
  release). Log, agent, Services, Recordings, Tour, Files, System,
  Studio's panes, manual, wiki, feeds, zmachine draw with `Gui.text`.
  Test: lane d's double click and right click in a Terminal.
- **2026-11-22** — Manual: Smalltalk among the systems of chapter 3.2
  (the liveliness MyNOS gained: messages, self-description, the
  Services window as an inspector), a note in 17.6, appendix J.
- **2026-11-22** — Ask MyNOS (mynos-gi1): module `Voice` (the agent as
  the system, in the first person, with tools that observe it: state,
  log, services, a request, a few seconds of the recorder, the manual);
  `Agent.create ?system ?record ?extra`; the agent window started as
  `ask.byte` is "Ask MyNOS" (menu, after Text: Exit moved to y=369) and
  serves `mynos` (mynos/1). Tried with a real model. The volume in the
  top bar (mynos-asq): displayd asks soundd (sound/1 volume), a slider,
  the wheel. Recording from a microphone: not with QEMU's SB16 (no ADC);
  it needs another card's driver (see the evaluation in the work log of
  this day).
- **2026-11-22** — Bigger screens (mynos-wjd): `gui WxH` (kept in
  `/disk/.display`; `once`), display/1 `start_at` (13); displayd maps
  all the video memory (BGA register 10) and checks a size against it;
  the picture's offset past the text-mode memory rounded up to whole
  rows. 1280x800 and 1920x1080 tried in QEMU.
- **2026-11-22** — GAV in OCaml (mynos-0ns), package `gav`: GPL Arcade
  Volleyball's physics, players and computer players ported from the
  C++ (github.com/ctrl-z-bg/gav), its classic pictures in
  `third_party/gav`; 1 or 2 players a side, keyboard or computer; steps
  of 20 ms; tones through the sound service; `GAV_DEBUG=1` logs the
  ball. Test: the seventh boot installs it (its pictures read).
- **2026-11-22** — camlboy 1.1 has sound (mynos-7k4): measured first,
  60 frames a second under KVM with room to spare (CAMLBOY's benchmark:
  357); `third_party/camlboy/src/apu.ml`, MyNOS's (the DMG's four
  channels, the frame sequencer, the output's high-pass filter), routed
  by small changes to CAMLBOY's bus; samples sent by a thread (a domain
  slowed it to 54: JOURNAL); off by itself below 50 frames a second; M
  mutes. The music checked offline: the spectrogram of Tobu Tobu Girl's
  first 25 s shows notes (G1, G2, G3, D2, C5...). GAV 1.1: its tones
  from a thread too.
- **2026-11-22** — A web browser, phase 1 (mynos-asr), package
  `browser`: a tolerant HTML tokenizer (entities, Latin-1 and
  Windows-1252 converted), a layout as lines of styled spans (headings,
  lists, quotes, tables as rows, pre, links), http/https/file/about,
  redirections, history, fetches in a thread; `browser --dump URL`.
  Tried on text.npr.org and Wikipedia over HTTPS. Not yet: pictures,
  forms that send, cookies, CSS.
- **2026-11-22** — The package gav renamed gavml (GavML: GAV in OCaml for
  MyNOS); its pictures stay in `third_party/gav`.
- **2026-11-22** — gavml 1.1: its players' choice in the game's look (black,
  the field's border, its font); `GAVML_DEBUG=1` logs frames and their cost.
  Measured: 50 frames a second with or without KVM, sound on file, none or
  PipeWire (each frame about 3 ms without KVM).
- **2026-11-22** — soundd pauses the card after 20 s of silence (was
  0.5 s: GavML froze at each beep under QEMU with PipeWire, as reported;
  JOURNAL). gavml 1.2: M, or a button, turns its sounds off.
  displayd asks soundd for the volume without its lock (the pointer and
  the windows never wait for soundd).
- **2026-11-22** — With sound, run-demo.sh and run-mynos.sh open QEMU's SDL
  window, not GTK's: GTK's froze (QEMU's main loop spinning) while the
  SB16 played (JOURNAL). soundd pauses after 20 s of silence.
- **2026-11-22** — `gui sizes`: the usual screen sizes the video memory
  holds (display/1 `sizes`, 14).
- **2026-11-22** — gavml 1.3, GAV phase 2 (mynos-7j5): the network game,
  GAV's UDP protocol (port 7145; register 5 bytes, keys 2, snapshots 32,
  big-endian), so with GavML or GAV for Linux: a place may be "network",
  Join a game plays at another's. Receiving in threads. `UDP=PORT`
  (run-qemu.sh, run-demo.sh) and `run-mynos.sh --udp PORT` forward a UDP
  port. Tried with two MyNOS under QEMU, one joining through the host.
- **2026-11-22** — browser 1.1, phase 2 begun (mynos-vtq): pictures, PNG
  and JPEG (`jpeg.ml`, baseline: Huffman, IDCT, any chroma sampling,
  restart markers; checked against PIL: 52 dB at 4:4:4, the chroma's
  nearest-sample upsampling below that), fetched by a thread after the
  page, laid out at their size on lines of their own, narrowed to the
  page, clickable in links; icons stay text. Gui's fields: Ctrl-U.
- **2026-11-22** — browser 1.2, phase 2 done (mynos-vtq): forms (text,
  password, checkbox, radio, select, textarea, buttons; GET and POST,
  urlencoded; the values kept outside the layout, so a new layout keeps
  them) and cookies (in memory, by domain, sent with pages and pictures).
  Tried: a search on lite.duckduckgo.com (POST).
- **2026-11-22** — browser 1.2, phase 3 (mynos-28y): simple tables as
  grids (columns from their words' widths, narrowed to fit, cells laid
  out at their width); a little CSS (hidden attribute, display:none and
  visibility:hidden in styles and in simple rules of `<style>` blocks;
  readable text colours). Test: a form's fields and a grid in --dump.
- **2026-11-23** — Docs: the manual's table of run-demo.sh's variables (5.5)
  and appendix H list `UDP` and `QEMU_DISPLAY`; GUI's entry in chapter 13
  has `gui WxH [once]` and `gui sizes`; the release README has `--udp`.
- **2026-11-23** — Docs: the timeline's 22 November in full, and a line for
  the 23rd; the README describes the graphical session of now and the
  packages; the book built again at 160x235 mm, the printer's format.
- **2026-11-23** — Phase 0 of the external pager (mynos-0ho, for
  mynos-vzp): the kernel counts the page faults it resolves, by process and
  kind (system call 36, `Mynos.faults`, `ps -f`); `tests/bench/bench`
  measures a fault, a system call, a thread switch, an IPC round trip
  between processes (4 bytes, a page) and a 4 KB file read. Under KVM: a
  fault 2.9 µs, an IPC round trip 5.5 µs, a 4 KB read from fatfs or tmpfs
  about 60 µs; without KVM about 5 to 10 times more. Faults cost two thirds
  more than they should: pages zeroed and copied a byte at a time
  (mynos-4d6).
- **2026-11-23** — Page faults three times faster (mynos-4d6): the
  kernel's kmemcpy and kmemset copy and fill four bytes at a time (rep
  movsl, rep stosl); a fault 0.92 µs under KVM (was 2.85), a copy on write
  1.18 µs (was 3.0).
- **2026-11-23** — The external pager, phases 1 to 3 of mynos-vzp
  (doc/decisions/pager.md, appendix B.14): the page fault handler keeps
  EAX on the stack, not at address 0, and may wait; entries not present
  with bit 9 belong to the pager, with a token; native call 37 (register,
  region, next, supply), told like a driver of its IRQ; fork keeps those
  entries, system calls and messages refuse them, the pager's end ends who
  waits. `pagerd` (OCaml, pager/1, module Pager) maps files read-only,
  each page read when first touched; `mapcat` (-c compares, -t times, -s
  stats). Tests: eleven pager checks in tests/abi, mapcat in the seventh
  boot.
- **2026-11-23** — 2 GB of memory by default (run-demo.sh, run-mynos.sh;
  was 256 MB). Tried with 512 MB to 4 GB: MyNOS uses up to 3583 MB (32-bit,
  no PAE, the RAM in one piece multiboot reports; from -m 3584 QEMU puts
  what is above 3 GB past 4 GB, and MyNOS sees 3 GB), and three processes filled
  700 MB each and read them back with 3 GB. About 80 MB in use after a
  boot; QEMU takes from the host only what is touched. The browser
  version (v86) keeps 256 MB.
- **2026-11-23** — A lost wakeup in wait4 fixed: two threads of a
  process waiting for two different children; a child's end woke only one
  thread (a V on the process's childSem), and if it was the other's, the
  right one slept on. Studio froze so: its agent waited for a program that
  asked Studio's service for a build, whose thread waited for ocamlc. Now
  each waiting thread waits on its own private semaphore, and a child's
  end wakes them all. A check in tests/abi.
- **2026-11-23** — Gui's one-line fields have a cursor (the agent's
  question, Find, names): a click places it, Left, Right, Home, End,
  Ctrl-A, Ctrl-E move it, Backspace and Delete erase around it; until now
  only the end could be erased. A new package, `sysmonitor`: CPU and
  memory with two minutes of graphs, the file systems, the processes
  (CPU, memory, threads, faults a second, services), ending one; the
  kernel gives a process's statistics (native 38: CPU ticks, faults,
  resident pages, threads) and counts the idle process's ticks (slot 0),
  which were not counted.
- **2026-11-23** — browser 1.3: `@media` blocks of `<style>` evaluated for
  the window's width (their rules were applied always: Google's cookie
  notice hid its own buttons, a rule for narrow screens), other @ blocks
  skipped; an element's own `display` beats a hiding rule. Packages built
  before the field cursor keep the old Gui (they link it): browser rebuilt
  with it. Google's search itself needs JavaScript.
- **2026-11-23** — Packages tried before publishing: `PKG=local
  tools/run-demo.sh` serves tmp/packages from the host (port 47120) and
  writes /disk/pkg/url and /disk/pkg/autoupgrade; `pkg boot` (init.rc)
  upgrades then at boot; `pkg upgrade` reinstalls a package whose archive
  changed with the same version (`installed` keeps its hash). Without
  PKG=local the two files go. Tried on a clean disk: install, a rebuilt
  package upgraded at boot, back to GitHub. browser 1.4: DuckDuckGo lite
  on the start page.
- **2026-11-23** — run-demo.sh PKG=local waited for ever on a disk with
  /pkg (mtools' mmd asked what to do with the folder, on the terminal):
  mtools read no terminal now. pkg boot writes to the system's log, not
  the console (its lines hid sh's prompt). pkg-build keeps a package's
  previous archive when only its "mynos" field changed (every commit made
  every package new, and PKG=local reinstalled them all). browser 1.5:
  the form fields edit at a cursor (a click, Left, Right, Home, End,
  Delete).
- **2026-11-23** — browser 1.6, CSS "level A" (packages/browser/css.ml):
  the page as a tree (the ends HTML leaves out added), its <style> blocks
  and style sheets (fetched in parallel; the page shows first and takes
  its style after), @media, selectors with combinators, the cascade with
  an index by id, class and tag, var(); display, visibility and the
  "visually hidden", colour, weight, decoration, text-align, white-space,
  text-transform, list-style, margins as blank lines. Measured first:
  Markup.ml and Lambda Soup parse 13 times slower than the browser's own
  tokenizer (tmp/soup-bench). Wikipedia under KVM: 938 rules, the cascade
  150 ms (1 s before an index of the rules and of each element's classes).
  Not published yet: tried with PKG=local first.

- **2026-11-23** — The external pager, phases 4 and 5 of mynos-vzp: the
  kernel gives the pager three more operations (native 37: query, evict,
  copy; the Accessed and Dirty bits). `pagerd` keeps a budget of resident
  pages (2048, `Pager.set_budget`), takes pages back by the clock, keeps
  memory (`Pager.alloc`) and private mappings' changes in `/disk/swap`,
  writes shared mappings' changes back to their files (`sync`, `unmap`,
  eviction). C's `mmap`, `msync`, `munmap` of a file go through it
  (libmynos remembers each open file's path). The kernel's own memory
  still has no swap, by choice. Tests: five more pager checks in
  tests/abi, `mapcat -a/-w/-p` in the seventh boot, C's mmap in stdio.
- **2026-11-23** — malloc 18 times faster for C programs (mynos-a0w):
  libmynos's wrapper of malloc, free and realloc (safe_alloc.c, 2002, for
  dietlibc) took a kernel semaphore at every call, two system calls. Now
  it takes it only in a process that made native threads
  (mynos_threadCreate), which musl does not know of; the others call
  musl's allocator straight, which locks by itself after pthread_create.
  2 million malloc/free: 1.61 s, now 0.09 s (Linux 0.08 s). NetSurf work
  resumed (mynos-1g0).
- **2026-11-23** — The timer at 1000 Hz (mynos-zeu; it was 100 Hz): a
  sleep of 1 ms lasted 20, now 2; the clocks have 1 ms resolution. The
  scheduler keeps its 10 ms quantum (a round every 10 ticks, or sooner
  to wake a sleeper or leave the idle thread); `times`, native 38 and
  the recorder still report ticks of 10 ms. NetSurf loads a saved
  Wikipedia page in 0.68 s (4.28 s at 100 Hz; Linux 0.23 s). Without
  KVM the faster timer costs about 5% of computing; the suite's lanes
  last the same (e 662 s, d 469 s at 1000 Hz; 665 and 470 at 100 Hz):
  the whole run is about 11 minutes, not the 4.5 noted before.
- **2026-11-23** — NetSurf ported (ports/netsurf, doc/decisions/netsurf.md,
  mynos-1g0): its sources downloaded (version and SHA-256 fixed),
  patched, built in a container of its own (tools/containers/netsurf).
  Two pieces of MyNOS's: a libnsfb surface, a window of displayd
  (display/1), and an HTTP fetcher over netd's sockets (net/1, TLS by
  netd); ten patches in all. In MyNOS: links, the keyboard, the address bar, JavaScript, and
  Wikipedia's article on OCaml over HTTPS in about 10 s, without images.
  How it reaches users is not decided yet.
- **2026-11-23** — NetSurf shows images (ports/netsurf, mynos-1g0): PNG,
  JPEG (libpng, IJG libjpeg) and SVG (libsvgtiny over expat), built with
  musl like the rest; the program loads 3.75 MB of its 4 MB. SVG needed
  three fixes: the framebuffer front end drew no paths, libsvgtiny
  misread relative `q` and `t`, and a clip outside the window failed the
  next plot. Wikipedia's article on OCaml: its logo, the OCaml logo, the
  icons, in about 5 s.
- **2026-11-23** — netd resolves many names at once: lwIP's DNS tables
  (4 by default) refused the fifth request for a name being resolved, and
  NetSurf lost seven of a page's images. NetSurf keeps its connections
  open (4 per server): on Wikipedia's article on OCaml, 8 TLS handshakes
  instead of 26, no fetch failed, 5.1 and 5.4 s (was 8.0); with 2 per
  server 3.9 to 7.2 s. What is left is mostly stalls of about 1.5 s that
  come from the NE2000 under QEMU (mynos-bix, open).
- **2026-11-24** — netd allows 32 TLS connections (two altcp pcbs each:
  the default stopped at 16, "out of memory"); NetSurf keeps at most 12
  open, closing idle ones. Tried on seven sites: Hacker News, DuckDuckGo
  lite fine; ocaml.org, Repubblica, BBC readable with faults; GitHub
  broken. Most faults are NetSurf 3.11's (libcss has no var(), no
  gradients, no grid layout); the port's own: one bitmap monospace font,
  no WebP (BBC's images), network stalls (mynos-bix). QEMU's ne2000
  checked: a frame that finds the ring full is dropped, not held.
- **2026-11-24** — NetSurf draws text with FreeType and the DejaVu fonts
  (ports/netsurf: FreeType 2.13.3 with the TrueType modules only, eight
  DejaVu faces in /disk/ns/fonts), not its bitmap monospaced font: Hacker
  News, Wikipedia and ocaml.org look as they should, but for NetSurf's
  own limits. The program loads 3.92 MB of its 4 MB.
- **2026-11-24** — NetSurf's address bar: a click selects all of it,
  typing replaces it (Ctrl-A, Delete too); words are a web search,
  DuckDuckGo's lite page by default, also on the welcome page. Google's
  results need JavaScript beyond NetSurf's (a blank page): not fixable
  here. Repubblica's faults (captions over photos, cut columns) are
  NetSurf's: its style sheets use grid layout, gradients and var().
- **2026-11-24** — Correction: Google search works in NetSurf, over plain
  HTTP (the results come in the page; over HTTPS, through JavaScript
  NetSurf cannot run). The address bar and the welcome page search Google
  over HTTP by default (the user's choice; unencrypted), DuckDuckGo next.
- **2026-11-24** — Kernel: `cld` at every entry. Since 2026-11-23 the
  kernel's copies are `rep movsl`, which follow the direction flag, and a
  program interrupted with DF set made them run backwards: the timer's
  switch wrote a TLS descriptor over the user data segment's, and the
  system faulted in the kernel (NetSurf on Slashdot, one time in four).
  Found with a hardware watchpoint through QEMU's gdb server. A check in
  tests/abi.
- **2026-11-24** — Before the book's freeze: `mynos_threadSelf` and
  `mynos_threadCreate` give the system-wide thread id, gettid's (they
  gave a per-process count; mynos-8t3). `fork` copies only the calling
  thread (it copied every thread, ran one, and counted all), returns
  `-ENOMEM` and frees the child's pages when memory runs out (it leaked
  them and returned -1); `fstat64` answers only for the bytecode's
  descriptor, `pause` gives `-EINTR`; log lines name the pid, not the
  slot. Gfx's clip is per domain; `Mynos.wait` tells a missing child
  from a failure; `Mynos.console_mode` raises without a console
  (mynos-1ev). Checks in tests/abi.
- **2026-11-24** — BSD sockets for C programs in libmynos
  (`mynos-lib/src/socket.c`, mynos-t9l): IPv4 TCP and UDP over `net/1`,
  `getaddrinfo`, `read`/`write`/`close` on a socket through a hook in
  `fileio.c` (programs without sockets do not link them). OCaml's `Unix`
  sockets work too: `ocamlrun` links them. Blocking only (mynos-x8i).
  tests/net/sockets.c and a `Unix` check in the network test.
- **2026-11-24** — `poll`, `select`, `ppoll`, `pselect` in libmynos
  (mynos-x8i), and non-blocking sockets (`O_NONBLOCK` through `fcntl` or
  `ioctl(FIONBIO)`, `SOCK_NONBLOCK`, `MSG_DONTWAIT`: `EAGAIN`). Two
  requests added to existing protocols: net/1 `poll` (case 14: pairs of
  socket and events, answered as soon as one is ready) and console/1
  `ready` (case 6), served by consoled, the Terminal window and Studio's
  runner. `select` with no descriptors now sleeps. Checks in
  tests/net/sockets.c and tests/stdio (stdin typed and piped).
- **2026-11-24** — NetSurf reaches users as `ports/netsurf` only (the
  owner's decision for the book's version): no package, nothing in the
  system image; `pkg` unchanged (doc/decisions/netsurf.md). Published
  to mynos-packages: browser 1.6 (CSS) and Studio 1.4 rebuilt (its
  runner answers console/1 `ready`); the other packages stay as they
  were, since they run unchanged on this system.
- **2026-11-24** — The old website's archive (doc/website) has all
  fourteen SourceForge news items: the four older ones (2002), never
  captured by the Wayback Machine, taken from SourceForge, which still
  publishes them; the home page's "Site news archive" points to
  `news.html`.
- **2026-11-24** — doc/old-notes: twelve notes kept in the original
  project (excerpts of alt.os.development and other discussions,
  2002-2004: software task switch, threads, signals, microkernel IPC,
  drivers in user space, ATA, INVLPG), e-mail addresses removed, with a
  README that sets them beside MyNOS's history.
- **2026-11-24** — The book reviewed against the code, chapter by
  chapter, before its freeze: some ninety statements made true again
  (the boot's processes and pids, init.rc, 2 GB, the ata driver's
  walkthrough, display/1 and console/1 tables, the reference pages'
  synopses, the recorder's event kinds, the build and the tests); the
  timeline has 24 November; the preface points at section 20.6. Still
  299 pages. The recorder named console/1's requests wrongly since
  2026-11-22 (a Write shown as Size): fixed, with net/1 Poll and
  console/1 Ready named.
- **2026-11-24** — `top` in the package `utils` (1.2): the processes,
  the busiest first (CPU %, memory, threads, page faults a second), the
  processor's load and the memory in use, from native call 38 as
  sysmonitor; on the console it redraws every second until `q`, `-b -n
  N` prints N tables. Set aside on 2026-11-21 because the kernel kept no
  CPU time or memory per process; it does since 2026-11-23. Tried in
  MyNOS. Published to mynos-packages with manual 1.2, the chapters as
  the printed book has them.
- **2026-11-24** — Up and Down in a terminal window's line mode: the
  OCaml toplevel (and any program that reads lines) gets back its last
  lines there too, as on the console. The window keeps the last 64 and
  shares them with consoled through `/disk/.history`. The graphical
  test checks it (`cat`, a line, Up, Enter).
- **2026-11-24** — Line mode edits the whole line, in consoled and in
  terminal windows: Left and Right, Home and End (Ctrl-A, Ctrl-E),
  Delete, and typing or Backspace in the middle of the line. On the
  console, from the keyboard and from the serial port's escape
  sequences. The OCaml toplevel and `cat` get it; `sh` keeps its own.
  The console and graphical tests check it.
- **2026-11-24** — `httpd` serves `/disk/web`, not the whole of `/disk`,
  and writes uploads (`PUT`, the form) there: it makes the directory at
  its first start. `httpd /disk 8081 &` still serves the whole disk.
  Hidden and `.env` files stay refused in any directory. The manual's
  chapter 9 lost its warning about what is on `/disk`.
- **2026-11-24** — Version 2 begins, on branch `next` (from `main` at
  a56a094; `main` stays version 1, the book's, and is merged into `next`
  while the book changes). Its first step, `arch-split` (mynos-btq.1):
  the i386's code in `mynos-core/kernel/arch/i386` (start.asm, GDT, IDT,
  TSS, the task switch, port I/O, PIC, PIT, the delay calibration, the
  entries into the kernel, kmemcpy/kmemset), behind `arch.h` for what
  generic code asks of the processor; generic code has no inline
  assembly left. Still i386-shaped in generic code, for the x86-64 step:
  the TSS as the thread, two-level page tables, the Linux ABI's
  handlers (doc/decisions/arch.md). Full suite unchanged, 174 checks.
- **2026-11-24** — virtio, first part (mynos-btq.2, doc/decisions/virtio.md;
  the owner chose C and virtio 1.x over PCI): the kernel's `dmaAlloc`
  (call 39, contiguous RAM for a device, freed with its driver) and
  shared, level-triggered PCI interrupt lines (`MYNOS_IRQ_PCI`, masked
  at each interrupt until the driver unmasks them); `libmynos`'s virtio
  transport (`mynos-lib/src/virtio.c`); `vblkd`, a virtio disk as
  `vblk0` (block/1), which `fatfs` mounts when there is no `ata0`. A new
  boot of the suite (lane c) writes a file on a virtio disk and the host
  reads it: 176 checks.
- **2026-11-24** — virtio, second part (mynos-btq.2): `netd` drives a
  virtio network card (`services/net/vnet.c`: a receive queue, a
  transmit queue, the PCI line shared with the disk's) when it finds
  one, else the NE2000. `VIRTIO=1` for `run-qemu.sh` and `run-demo.sh`
  attaches the disk and the card as virtio devices. The suite's virtio
  boot also reaches `httpd` from the host through the virtio card: 178
  checks.
- **2026-11-24** — virtio, third part (mynos-btq.2, done): a virtio
  keyboard in `consoled`, a virtio tablet or mouse and a virtio GPU in
  `displayd`; both services start without the PC's keyboard controller.
  `dmaAlloc` gives up to 16 MB. The suite's virtio boot has no PC
  device left that it uses (`-machine pc,i8042=off -vga none`): the
  keys typed, the disk, the network and the graphical session (a click
  through QMP) are all virtio's. A bug found on the way: dmaAlloc chose
  its physical pages before the page tables of its mapping were made,
  and one of those could be inside the piece (JOURNAL).
- **2026-11-25** — x86-64 (mynos-btq.3, branch `x86-64`;
  doc/decisions/x86-64.md): MyNOS boots on x86-64 to the shell. The
  kernel in `arch/x86_64` (long mode, four-level page tables through a
  direct map, the kernel's gigabyte shared, ELF64 processes, fork, the
  native calls by `int 0x90` and Linux's x86-64 calls by `syscall`), the
  whole user space rebuilt by the `dev-x86_64` container
  (`tools/build-x86_64.sh`, in `build/x86_64/tree`): `init`, every
  service, `sh`, the OCaml toplevel with 63-bit integers. Generic code
  made 64-bit clean where it was 32-bit without saying so (multiboot,
  `size_t`, the RAM disk's directory, `libmynos`'s casts and raw calls).
  The i386 build and its suite unchanged (181 checks).
- **2026-11-25** — x86-64: the disk (FAT on IDE), the network (NE2000:
  ping, HTTPS, `httpd`) and the graphical session tried by hand; the
  text of the session was missing (`Gfx.text`'s `max_int` default
  narrowed to an `int`: JOURNAL).
- **2026-11-25** — x86-64: the suite runs at 64 bits (`ARCH=x86_64
  tools/run-tests.sh` in `build/x86_64/tree`; `run-qemu.sh` picks QEMU,
  processor and kernel by `ARCH`). 94 of its checks pass; the rest wait
  on the keyboard-driven session's timing and on a slow `ask` in the
  network test (beads). `tests/fpu/fpu` and `tests/stdio/stdio`, i386
  binaries committed by mistake, left git (JOURNAL). `abi` and `stress`
  make their raw Linux calls in either ABI; x86-64's `times` and
  `getrusage` give the CPU time; `brk` and `readlink` answered quietly.
- **2026-11-25** — The book's sources join the repository in `doc/book`
  (they were kept outside it, in `tmp/`): `build.sh` typesets
  `doc/manual` with them; the PDF stays out of git. `doc/README.md` says
  what `doc/` holds (mynos-1cf). The licences' texts next to what uses
  them: `third_party/fonts/OFL.TXT` (Terminus), `third_party/
  ca-certificates/MPL-2.0.txt` (Mozilla's authorities).
- **2026-11-25** — Version 1.0 (the version the printed book describes).
  `tools/version.sh` takes the version from git: `1.0` at the commit
  tagged `v1.0`; after it the commits since, the branch when it is not
  `main`, and the commit (`1.0+14-x86-64-591c1f4`); `-dirty` for a
  build with changes not committed. The boot's banner adds the
  processor (`Welcome to MyNOS 1.0 (i386)`). `make-release.sh` checks
  `VERSION` against `version.sh` and ships the OFL and MPL texts.
  `tests/fpu/fpu` and `tests/stdio/stdio`, binaries committed by
  mistake, leave git (found on the x86-64 branch).
- **2026-11-25** — The suite in about 8 minutes, not 11 (mynos-f18):
  each section timed, and printed at the end by lane; the keyboard-driven
  boot waits for the toplevel's prompt and for marks that sh echoes, not
  fixed times, and is four boots at once (lanes e, f, g, h: the shell and
  the editors; the agent, services, httpd and stdio; packages; Ctrl-C,
  fatfs, the disk's reads and the serial terminal), each with its own
  disk, log, sockets and host ports. Lane d (the graphical session, 480 s)
  now sets the time.
- **2026-11-25** — x86-64: the whole suite passes at 64 bits (181
  checks, in the same 8 minutes as the i386). The cause of most of its
  failures: futex's timeout pointer typed `uint32_t`, cut on x86-64, so
  every timed wait returned at once and `netd` spun (JOURNAL). The
  virtio graphical check clicks again until the Clock shows (it missed
  the welcome window on a loaded machine).
- **2026-11-25** — Both architectures' suites at once, each in a test
  container with a network of its own (`tools/run-tests-all.sh`,
  `tools/containers/test`); the graphical session in two boots (lanes d
  and i: its windows are made in the same order, so displayd places
  them where the clicks expect). i386 and x86_64, 181 checks each, in
  335 s together (mynos-f18; they took 11 minutes for the i386 alone).
- **2026-11-25** — `Mynos.machine ()` (uname's machine: `i386`,
  `x86_64`): `ask`, the agent and the System window say the processor
  they run on, not always "i386". x86-64 done (mynos-btq.3): branch
  `x86-64` merged into `next`, both architectures' suites green.
- **2026-11-25** — The kernel gives programs a real auxiliary vector
  (AT_PHDR, AT_PHENT, AT_PHNUM, AT_PAGESZ, AT_ENTRY, AT_RANDOM) on both
  architectures: it was empty, musl found no PT_TLS, and a new thread's
  `__thread` variables lay on its stack's top. On x86-64 the Terminal
  showed no program output (Gfx's clip, read as on, from the terminal's
  service domain). JOURNAL; `tests/abi` checks it. Both suites green.
- **2026-11-25** — SMP on x86-64 (mynos-btq.5, branch `smp`,
  doc/decisions/smp.md): the other processors found in the MADT and
  started, a big kernel lock, a scheduler that knows processors, LAPIC
  timers, IPIs for wake-ups and TLB shootdowns; four processors by
  default (`SMP=N`), the i386 stays at one. `tests/smp` added. Domains
  doing computation run 3.6 times faster on four. Six concurrency bugs
  found and fixed (JOURNAL). Both suites green but for the sound check,
  flaky under the host's load (mynos-cea); domains that allocate are
  13 times slower on one processor (mynos-c6a).
- **2026-11-25** — AArch64 begun (mynos-btq.6, branch `aarch64`,
  doc/decisions/aarch64.md): a `dev-aarch64` container (cross gcc, musl
  and OCaml's runtime for AArch64, QEMU), `arch/aarch64` (EL1 boot, MMU,
  GICv2, the generic timer, exceptions, calls, context switch). On QEMU
  `virt` the kernel boots, runs musl programs in EL0, and `ocamlrun`
  prints "Hello from OCaml on MyNOS!" with registry and memrofs. The
  generic memory code writes page table entries through `pte_set` (a
  store on x86), and its flags are 64-bit. Built by
  `tools/build-aarch64.sh`; modules passed as one archive
  (`tools/mkmodules.py`).
- **2026-11-25** — AArch64: the whole system builds (but four C tests
  with x86 assembly) and boots on QEMU `virt` to `sh`, typed on a virtio
  keyboard; the OCaml toplevel runs (`Sys.word_size` 64). PCI devices get
  their memory windows from MyNOS (no firmware), DMA addresses are the
  real ones. The PC's services (ata, the Sound Blaster, the Bochs display)
  end, finding nothing. Fixed on the way, for every architecture:
  `initIPC` ran after the boot's processes, which could have opened a
  port already (JOURNAL).
- **2026-11-25** — mynos-c6a: a thread woken by `FUTEX_WAKE` runs at
  once, before its waker, unless another processor idles (Linux's
  wake-up preemption, in short): OCaml domains that allocate, on one
  processor, 6.6 times faster (6.93 s to 1.05 s; doc/decisions/smp.md).
  `sched_getaffinity` on the three architectures: `nproc` (new in `sh`),
  musl's `sysconf` and OCaml's `Domain.recommended_domain_count` count
  the processors; `tests/smp` checks it. The other processors now start
  before the first process (the first programs saw one). sysmonitor 1.1
  (not published): the load of all the processors together, their
  number. AArch64: `ARCH=aarch64` for `run-qemu.sh` and `run-demo.sh`
  (QEMU from the host or the `dev-aarch64` container), the console on
  the UART (COM2's registers answered by the PL011, a native call for
  drivers' port I/O, 102), virtio disk and network card running (FAT32,
  DHCP, httpd); the four C tests in x86 assembly ported (`abi`, `fpu`,
  `stress` passing there, `bench` running: the generic timer's counter
  readable from EL0); the accessed and dirty bits the external pager
  reads kept by faults on AArch64 (ARMv8.0 has none for software); the
  PC's drivers (ata, keyboardd, seriald) end cleanly when their hardware
  is absent. `build-aarch64.sh` builds everything by default. JOURNAL.
- **2026-11-25** — MyNOS 1.0.1: the kernel gives programs a real
  auxiliary vector (it was empty: a new thread's `__thread` variables
  lay on its stack's top). Found on the version 2 line (JOURNAL);
  `tests/abi` checks it.
- **2026-11-26** — The test suite on AArch64 (`tools/run-tests-all.sh
  aarch64`; the test container has QEMU's AArch64 emulator): the PC's
  options and checks of PC hardware replaced or left out, `storage` and
  `fat` through `vblkd` where there is no IDE; a virtio GPU and tablet
  on `virt` (the graphical session runs, `run-demo.sh` shows it in a
  window with the host's QEMU); init's ACPI power off and PCI reset are
  PSCI on AArch64, the CMOS clock a PC's (BCD). Fixed for every
  architecture: the boot made its processes with interrupts on, and the
  timer could switch to one of them in the middle of a `kmalloc` (the
  kernel's heap corrupted, JOURNAL).
- **2026-11-26** — x86-64 under KVM had no graphics since SMP: drivers
  read PCI's configuration space at once through the same two ports.
  The kernel does it now (native call 103). JOURNAL.
- **2026-11-26** — SMP on AArch64 (mynos-btq.6): four processors on QEMU
  `virt` by default, started by PSCI before the first process, software
  interrupts as IPIs, no TLB shootdown needed; `tests/smp` passes on 2
  and 4. A secondary processor's stack read through the boot's tables
  (JOURNAL). The graphical session's crash on several processors was
  `copy_user` resuming a fault at its loop's start (a byte skipped);
  fixed with a timed receiver's double wake-up (every architecture), PCI
  windows assigned once by the kernel at boot, `clrex` on the way out
  (JOURNAL).
- **2026-11-26** — displayd composes from its own copy of each window,
  taken when the program says a frame is done (`damage`), never from the
  pixels the program is drawing in (GavML flickered on several
  processors). On
  AArch64, programs start slower only because the processor is emulated
  (GavML: 2.7 s; x86-64 emulated 3.0 s, under KVM 0.7 s).
- **2026-11-26** — sysmonitor 1.1 (package): the load of all the
  processors together, and their number, from the version 2 line, where
  x86-64 has four (`Domain.recommended_domain_count`; on MyNOS 1.0, one).
  Published.
- **2026-11-26** — The kernel: a receiver waiting with a timeout could be
  woken twice (its timer, then a sender or the channel's close), and its
  next wait returned at once. Found on the version 2 line with several
  processors (JOURNAL). On `main`, not released yet.
- **2026-11-27** — The Raspberry Pis' base begun (mynos-btq.7.1, .7.2;
  doc/decisions/aarch64.md, choice 11): a second AArch64 kernel,
  `kernel8.img` (`MYNOS_RASPI`), boots on QEMU `raspi3b`
  (`MACHINE=raspi3b tools/run-qemu.sh`) to the shell on the UART, with
  four processors (spin tables, local mailboxes as IPIs), the BCM2836 and
  BCM2835 interrupt controllers, the watchdog to restart and power off,
  the console drawn on the mailbox's framebuffer, and `gui` on it
  (displayd's third screen, native call 104). The PCI drivers end
  cleanly: `mapPhysical` maps only the platform's devices. No SD card,
  network, keyboard or mouse yet (btq.7.3, btq.10). JOURNAL.
- **2026-11-27** — The Raspberry Pi's SD card (mynos-btq.7.3): `sdhcid`
  drives the SDHCI controller (the block service `sd0`), and fatfs takes
  the first FAT partition of a partition table (a real card's).
  `tools/make-sd-raspi.sh` makes a card image for a real Pi 3 or Zero 2 W
  (the firmware at a fixed version, checked; `config.txt`, the kernel,
  the archive; one FAT32 partition, also `/disk`); `MACHINE=raspi3b`'s
  `DISK` is its SD card. The suite's lane j (AArch64) boots QEMU
  `raspi3b`: the UART, the SD card, the console and the graphical
  session on the framebuffer, the power off (mynos-btq.7.4). A rare
  crash of the stress test on `virt` under the suites' load is mynos-4dz.
- **2026-11-27** — Ctrl-Alt-End ends the graphical session (consoled sends
  it as xterm does, `ESC [ 1 ; 7 F`; displayd ends the session): the Pi
  has no mouse yet. displayd keeps an escape sequence a read ended in the
  middle of (a serial terminal's bytes) for the next read. Lane j uses it.
- **2026-11-27** — The Raspberry Pi 4 and 400's base (mynos-btq.8): the
  same `kernel8.img` tells a Pi 4 from a Pi 3 by its processor and uses
  its peripherals' addresses and its GIC-400; `sdhcid` drives the Pi 4's
  EMMC2; the device tree's memory is read in its root's cells. On QEMU
  `raspi4b` (`MACHINE=raspi4b`): the shell, four processors, the
  framebuffer and `gui`, the SD card, the power off; the suite's lane j
  boots it too. The SD card image has the Pi 4's and 400's firmware.
  USB (PCIe, xHCI) and Ethernet (GENET) are next, on the board (QEMU's
  model has none).
- **2026-11-27** — The Pi 4's PCIe (mynos-btq.8.1, not yet tried on a
  board): the kernel brings up the BCM2711's root complex when the
  firmware's device tree has it (`pcie4.c`: the link, the windows, the
  VL805 on bus 1 given its memory, the firmware told to load its
  firmware), and only then lets a driver map the bridge and the window;
  libmynos's PCI functions reach bus 0 and 1 through the bridge. QEMU's
  `raspi4b` has no PCIe: nothing is touched there.
- **2026-11-27** — The USB (mynos-btq.8.2, .8.3): `usbd` drives an xHCI
  (reset, rings, ports, enumeration, control transfers) and HID's boot
  keyboards and mice on the root ports (no hubs yet); their keys go to
  consoled's new `keys` service, their reports to displayd's new
  `pointer` service. Working on QEMU's `qemu-xhci` (`USB=1`; the suite's
  lane j types on a USB keyboard and clicks with a USB mouse). On a Pi 4
  or 400 it is the VL805 behind the kernel's PCIe: not yet tried there
  (the rings and contexts are kept out of the caches by hand: the
  BCM2711's PCIe is not coherent).
- **2026-11-27** — The stress test's rare crash on four processors
  (mynos-4dz) was the test's: a round's threads reused stacks whose
  previous threads were still returning. Fixed; lane j starts later and
  three checks wait for what they look for: the three suites at once
  are green twice in a row.
- **2026-11-27** — The journal split: `doc/JOURNAL.md` is again as it was
  where `next` left `main` (merges from `main` add to it without
  conflicts); the 25 entries of `next`'s own work moved, as they were, to
  `doc/JOURNAL-next.md`.
- **2026-11-27** — Retro emulators begun (branch `retro`, mynos-0bj,
  doc/decisions/retro-emulators.md): `packages/retro` (a Z80 in OCaml:
  FUSE's 1356 tests, zexdoc and zexall all passed; its disassembler; the
  protocol emu/1 and its service), the package `zxspectrum` (a 48K: the
  ULA, keyboard, beeper, `.tap` loaded at once, `.sna`, `.z80`; a window
  at 50 frames a second under KVM, `--headless`, `--bench`) and `glazx`
  (a game, MIT). The suite drives the Spectrum through emu/1 (lane c,
  `tests/emu`). Published (mynos-packages 20d0caf: zxspectrum 1.0,
  glazx 1.0).
- **2026-11-27** — The applications' journal: `doc/JOURNAL-apps.md`,
  for the packages and their shared libraries (the Spectrum's entries
  moved there); `doc/JOURNAL.md` keeps the kernel, the services, the
  system's libraries and the toolchain. The book (`doc/book`) is frozen
  until the next version.
- **2026-11-27** — camlboy 1.2 serves emu/1 (`camlboy<pid>`): registers,
  memory, screenshots, breakpoints on the PC, frames, buttons; the
  suite's lane c drives it after the Spectrum (`tests/emu`).
- **2026-11-27** — The manual's chapter 25, "Emulators as services:
  emu/1" (`doc/manual/25-emulators.md`, its example
  `examples/25/hello_zx.ml`, built by `tools/build-examples.sh` and run
  in MyNOS), and appendix E.18. After the printed edition: the book is
  frozen.
- **2026-11-27** — Snake for the ZX Spectrum 48K (David Crespo, 2020,
  MIT), a game for one player (`third_party/zxsnake`): it loads at once
  (its loader and code through the ROM's LD-BYTES).
- **2026-11-27** — The games come with the emulators, not as packages
  of their own: zxspectrum 1.1 brings GLAZX and Snake, camlboy 1.3 Tobu
  Tobu Girl, in the package's `games/`, named without a path
  (`zxspectrum snake`, `camlboy tobutobugirl`); the packages `glazx` and
  `tobutobugirl` are gone from the repository. A user's own tapes,
  cartridges and ROMs go in `/disk/roms/<machine>/` (`/disk/pkg/<name>`
  is emptied by `pkg` at each update); each emulator's README says which
  ROMs it can use. `tools/pkg-build.sh`'s EXTRA takes SOURCE:PATH;
  sec_emu starts camlboy by its game's name.
- **2026-11-27** — msx 1.0 (package, branch `retro`, mynos-0bj.3): an
  MSX1, MyNOS's own emulator: the TMS9918A, the AY-3-8910
  (`packages/retro/ay8910.ml`), slots, cartridges and MegaROMs (Konami,
  Konami SCC, ASCII8, ASCII16), the keyboard; C-BIOS 0.29a (BSD) as its
  BIOS, a real one from `/disk/roms/msx/msx1.rom`; Westen House (Apache
  2.0) with it (`msx westen`). It serves emu/1 (`msx<pid>`) through
  `packages/retro/emu_frontend.ml`, the window, service and command line
  made generic. About 210 frames a second under KVM (60 needed), 7
  without. Tests: `tests/msx/run.sh` (host), sec_emu (lane c,
  `emutest_msx.byte`). An interrupt is now a step of its own, in the
  Spectrum too: a breakpoint on 0x0038 was never hit.
- **2026-11-27** — Published to mynos-packages (bd5ed56): msx 1.0,
  zxspectrum 1.1, camlboy 1.3, built from `retro` (f4e19c5); `glazx` and
  `tobutobugirl` out of the index (their archives kept one generation).
  The repository's README lists `zxspectrum` and `msx` with their games.
- **2026-11-27** — zxspectrum 1.2 on `Emu_frontend`, as msx
  (`zxspectrum_main.ml` 419 lines to 107; a machine says whether its
  reset keeps what was loaded); msx 1.1 and zxspectrum 1.2: a key tapped
  between two frames is held for two, not lost. Both windows looked at
  under QEMU (`tools/pkg-shots.sh`, a throwaway script): 60 and 50
  frames a second, keys, the PSG's and the beeper's sound. Lane c green.
  Published to mynos-packages (baa65b1), built from a05f58d.
- **2026-11-27** — bench 1.0 (package, mynos-dbt): how fast this MyNOS
  is. 27 measures in four groups: cpu (OCaml: integers, floats, the GC,
  strings, sorting, memory, MD5), system (getpid, IPC round trips,
  thread switch, a program started, files on /tmp and /disk), net (netd,
  ping, TCP to ourselves; DNS and an HTTP fetch unscored), graphics (in
  a window: fill, blit, lines, text, frames composed). Each in its unit
  and as a score, 1000 = the mean of three runs under KVM on the
  development PC; group scores and a total (cpu, system, net) by
  geometric mean; runs kept in /disk/bench/history.json and compared.
  A window in the session (pictures, `packages/bench/shots.sh`), `-t`
  in the terminal, `--quick`; a tool for the agent (`benchmark`).
  Under KVM: an IPC round trip 3.4 µs, a thread switch 1.1 µs, a
  program started 5.6 ms. Found on the way: /disk writes at 0.63 MB/s
  (mynos-ro7), an HTTP fetch from the host takes 1.5 s (mynos-yxl).
- **2026-11-27** — msx 2.0 (mynos-ccb): an MSX2 beside the MSX1 (`msx2`,
  `msx --msx2`). The VDP draws each line as the beam reaches it (split
  screens; not drawn without a window), the MSX1 unchanged; the V9938
  (128 KB, palette, SCREEN 4-8, 80 columns, sprites of mode 2, 212 lines,
  scroll, line interrupt, the command engine done at once); slot 3
  expanded, a 512 KB mapper, the RP5C01 clock; C-BIOS 0.29a's MSX2 ROMs
  (third_party/cbios). Tested with the owner's Robotron against
  openMSX's pictures: 164 frames a second under KVM. `Emu_frontend` got
  a horizontal scale and `set_draw`. Robotron not in the package (the
  owner's choice: no MSX2 game with it).
- **2026-11-27** — Published to mynos-packages (8544170): msx 2.0 (`msx`
  and `msx2` both commands) and bench 1.0, built from d57e6e4.
- **2026-11-27** — USB 2 hubs in usbd (mynos-btq.8.5): on a Pi 4 and
  400 every USB 2 device, the 400's keyboard too, is behind the VL805's
  own hub. Route strings, ports powered and reset, the TT for a low- or
  full-speed device behind a high-speed hub; on QEMU the keyboard now
  sits behind a `usb-hub` (`USB=1`, lane j). The SD card image
  (`tools/make-sd-raspi.sh`) is ready for the first try on a Pi 400
  (btq.8.1-3, .8.5).
- **2026-11-27** — First try on a Pi 400: MyNOS boots on HDMI with four
  processors and the PCIe's link up (the VL805 found on bus 1:
  btq.8.1 works on the board). The USB did not start: usbd mapped the
  VL805 at its PCI address instead of the processor's (libmynos's
  `pci_cpu_address` now); `VERBOSE=1 tools/make-sd-raspi.sh` keeps the
  services' messages on the screen.
- **2026-11-27** — `tools/make-sd-raspi.sh DIR`: a MyNOS card's
  partition, mounted, brought up to date in seconds (kernel8.img,
  mynos.mod, config.txt) instead of a 2 GB `dd` at every try.
- **2026-11-27** — The USB works on a Pi 400 (btq.8.1-3, .8.5 closed):
  its own keyboard and a USB mouse, in the shell and the graphical
  session, through the kernel's PCIe, the VL805 and its hub. A halted
  interrupt endpoint is now reset and read again (the mouse stopped at
  its first failed transfer). Next: the network, GENET (btq.8.4), then
  the Wi-Fi (btq.9).
- **2026-11-27** — GENET, the Pi 4's and 400's Ethernet (mynos-btq.8.4),
  written, not yet tried on the board: `services/net/genet.c`, netd's
  third card. The kernel lets a driver map it only if the device tree
  has it (QEMU's `raspi4b` has none); a new native call, 105
  (`mynos_piFirmware`), hands a driver's property request to the
  firmware's mailbox (the board's MAC address; the Wi-Fi's power next).
- **2026-11-27** — GENET works on a Pi 400 (btq.8.4 closed): a cable
  to the LAN, an address from its router's DHCP, ping 1-2 ms, MyNOS's
  httpd reachable from the LAN. The time from the network is its own
  bead now. Next: the Wi-Fi (btq.9, priority raised: the user wants it).
- **2026-11-27** — The Wi-Fi begun (mynos-btq.9, doc/decisions/wifi.md):
  `wifid` (`services/wifi/`) powers the Pi 400's CYW43456 (the
  firmware's GPIO expander), brings up its SDIO on the Arasan SDHCI,
  reads its cores, loads its firmware and NVRAM, starts it and asks its
  version and MAC address; first try on the board pending.
  `make-sd-raspi.sh` puts the chip's firmware (Synaptics's licence: not
  in MyNOS's repository) in the card's `/wifi`. Native call 106
  (`mynos_piDevices`): what the device tree has, so that wifid and
  sdhcid share the Arasan controller rightly (QEMU's `raspi4b` has its
  SD card there). A USB mouse's wheel works (btq.8.7: report protocol,
  its report descriptor parsed).
- **2026-11-27** — The Wi-Fi's first try on the Pi 400 (btq.9): the
  CYW43456 found on SDIO (7 cores), its firmware loaded and started
  (7.45.96.252), its MAC address read, at the first try. Next written:
  the CLM loaded, a scan logged, a WPA2 network joined from
  `/disk/wifi.env` (SSID=, PASSPHRASE=, COUNTRY=), its events logged;
  wifid stays up.
- **2026-11-27** — The Pi 400 joins the LAN's Wi-Fi network (associated,
  link up) but its firmware has no WPA2 supplicant: the 4-way handshake
  is now wifid's (`services/wifi/wpa.c`, its cryptography checked
  against the standards' vectors), and SDPCM's credit is respected (the
  firmware dropped commands beyond it). Second try pending.
- **2026-11-27** — Second Wi-Fi try: the host's WPA2 4-way handshake
  completes with the LAN's router (message 3's MIC right), but some
  commands' answers are still lost (the scan, the pairwise key). Frames
  are now read whether the chip signals them or not, read failures are
  logged; "connected" only once both keys are installed. llmd reads its
  `/disk/llm.env` on the Pi.
- **2026-11-27** — The Pi 400 connected to the LAN's Wi-Fi, WPA2 (the
  lost answers were SDPCM superframes: turned off). Step 4 written: wifid
  serves its frames (`wifi`, `wifirx`), netd uses the Wi-Fi when the
  cable has no link (`services/net/wifinet.c`); untried on the board.
  `mynos_piDevices` returns 0 on a PC (it returned the kernel's error).
- **2026-11-27** — Data over the Pi 400's Wi-Fi: with no cable, netd's
  card is the Wi-Fi; DHCP from the router (192.168.178.58), ping 2-6 ms
  over WPA2. httpd had given up meanwhile (netd's service came after 5 s
  of waiting for the cable's link): on a Pi with a Wi-Fi netd now
  registers its service first.
- **2026-11-27** — The Pi 400's Wi-Fi carries TCP: HTTP to and from the
  Pi over WPA2 (a 256 KB file sent and read back, the log read
  remotely); the AP still deauthenticates now and then (reason 3), the
  firmware joins again by itself (link events now timed). USB devices
  behind a hub may be unplugged and plugged again (the mouse had
  reconnected by itself and was never configured again).
- **2026-11-27** — `bench` on the Pi 400: 81 (1000 is QEMU with KVM on
  the reference PC), the processor at a twentieth of the PC's: the
  firmware leaves the ARM at its lowest clock until asked. The kernel
  now asks for the maximum at boot (`ARM clock: ... MHz`). The Wi-Fi's
  AP deauthenticates about 150 s after joining (reason 3); the firmware
  joins again in 3 s (btq.9.3).
- **2026-11-28** — nettools 1.0 (package, mynos-4mf):
  SSH 2 in OCaml, the cryptography too (SHA-2, ChaCha20, Poly1305,
  X25519, Ed25519 on Num; vectors of OpenSSL's and the RFCs', on the
  host and in MyNOS as `ssh-keygen --selftest`). `sshd`: a console/1
  service per session for `sh`, logins from /disk/ssh/passwd (in clear,
  for now) and authorized_keys; `ssh`: known_hosts, keys, the password,
  a terminal in raw mode. OpenSSH 10.2 logs in to MyNOS's sshd
  (tests/nettools/interop.sh on the host, and in QEMU through
  `hostfwd_add`), and MyNOS's ssh logs in to OpenSSH's sshd (rekeys
  every 16 KB included). Found, not touched (system): 127.0.0.1 unreachable
  in netd (mynos-4gy), a console read of an ended process takes the
  next keys (mynos-3j9), consoled shows a line typed with echo off
  (mynos-tk0z), sh's `cat` adds a newline (mynos-g60h).
- **2026-11-28** — nettools: `scp`, over SFTP (version 3, `sftp.ml`):
  sshd serves the "sftp" subsystem from /disk (OpenSSH's scp and sftp
  work into MyNOS), MyNOS's `scp` copies files and folders (`-r`) to and
  from OpenSSH servers (tried against OpenSSH's sftp-server).
- **2026-11-28** — Published to mynos-packages (cb6e79d): nettools 1.0,
  built from f25beb3.
- **2026-11-28** — msx 2.1 (mynos-0sc8): Konami's SCC,
  the five waveform channels of Konami SCC MegaROMs, mixed with the PSG
  as loud as openMSX makes it (its recordings of two test MegaROMs);
  a state of version 2 keeps it.
- **2026-11-28** — Published to mynos-packages (665da13): msx 2.1, built
  from 72d6281. bench 1.1 (not published): compiled native (next's
  `pkg optimize`, /disk/bin/bench.opt), it starts itself as itself, not
  through ocamlrun.
- **2026-11-28** — The Pi 400's clock measured (cycles against the
  timer, logged at boot): 1.8 GHz from the start, though the firmware
  says 600 MHz; the bench's twentieth of the PC is not the clock, nor
  the caches, nor the interpreter's build (doc/JOURNAL-next.md).
- **2026-11-28** — OCaml native code on AArch64 (btq.4 taken up again):
  a cross `ocamlopt` 5.5.2 for aarch64-linux-musl links programs with
  libmynos that run on MyNOS; the kernel now ignores the top byte of
  user addresses (TBI0), which OCaml's GC uses. Under QEMU the Z80
  emulators run 20 to 27 times as fast as in bytecode.
- **2026-11-28** — Native OCaml in the build (AArch64): the dev-aarch64
  container has a cross `ocamlopt` (MYNOS_OCAMLOPT); the build makes
  `mynos-lib/ocaml/mynos.cmxa` and `mynos-runtime/libmynosrt.a` (the
  stubs), `tools/ocamlopt-mynos.sh` links a program. On the Pi 400 the
  emulators' benches: Spectrum 724 frames a second native (40
  bytecode), MSX1 410 (24); the real `zxspectrum` (threads, Mynos, emu/1)
  builds native and runs. Packages: not yet (btq.4).
- **2026-11-28** — ocamlopt inside MyNOS (btq.4.1): GNU binutils (as,
  ld) and the compiler run in MyNOS and compile, assemble and link a
  program that runs (QEMU, Pi 400); libmynos has `system(3)`; the 64-bit
  kernels take programs up to 256 MB (the RAM disk at 256 GB). libmynos's
  file I/O asks its services far less: 16 KB stdio buffers for files,
  the position kept locally, a block cache for read-only files (GNU ld:
  27 000 requests to link a hello world, now about 8 000).
- **2026-11-28** — The MSX emulator compiled to native code inside MyNOS
  on the Pi 400 (26 files, 31.7 s): MSX1 and MSX2 at 60 frames a second
  (bytecode: under 10).
- **2026-11-28** — Num native on AArch64: `nums.cmxa` and its stubs in
  `libmynosrt.a` (for nettools' ssh, built native).
- **2026-11-28** — `tools/build-toolchain-mynos.sh`: the native compiler
  for use inside MyNOS (ocamlopt, GNU as and ld, the libraries) built
  reproducibly into `/disk/ocaml` (`TOOLCHAIN=1 tools/make-sd-raspi.sh`);
  `/disk/ocaml/bin/ocamlopt prog.ml -o prog` in MyNOS (btq.4.1).
- **2026-11-28** — `pkg optimize NAME` (and the Packages window's
  Optimize): an installed package compiled to native code on the machine,
  from its sources, into `/disk/bin/PROG.opt`, which sh prefers; `-u`
  back to the bytecode; upgrades compile it again. Graphics native too
  (`graphics.cmxa`).
- **2026-11-28** — Five system bugs nettools found, fixed: 127.0.0.1
  reaches the machine's own servers (lwIP's loopback interface,
  mynos-4gy); a line read without echo is edited unseen (mynos-tk0z);
  consoled serves reads from a queue of their own, so a program reading
  in a thread can still change the mode and end, and keys typed after it
  are not lost (mynos-3j9); sh's `cat` passes standard input as bytes
  (mynos-g60h); the terminals skip OSC and other control strings
  (mynos-3i74).
- **2026-11-28** — main (f779102, then 38c5f19 with next) merged into
  retro; manual 1.4: the chapters as they are now (25, emulators as
  services; E.18; 9.9, ssh, scp and sshd; next's ports and pkg optimize).
- **2026-11-28** — Suites green on fa08944 (main = retro: i386 195,
  x86_64 195, aarch64 207). Published to mynos-packages (340c161): bench
  1.1 and manual 1.4, built from fa08944.
- **2026-11-28** — Packages built from main start on 1.0.1 again:
  `Mynos.machine` became module `Machine` (its primitive, new since
  1.0.1, was in every program that linked Mynos: bench 1.1, manual 1.4,
  msx 2.2 would not start there), and `tools/pkg-build.sh` links the
  packages against 1.0.1's primitives (`tools/primitives-1.0.txt`).
- **2026-11-28** — Sound on the Pi 4 and 400 over HDMI (btq.12): soundd's
  mix, doubled to 44.1 kHz, fed to the HDMI's MAI FIFO by DMA from two
  buffers; N/CTS from the pixel clock, measured (the frame's size times
  its rate); only with a screen whose EDID the firmware has. Heard on
  the owner's Pi 400 (JOURNAL-next).
- **2026-11-28** — emu-msx in the suite (mynos-at59): 240 frames before
  its checks instead of 600, and a wait of 300 s; 64 s in lane c, it
  took 110 of 120 before.
- **2026-11-28** — msx 2.2: the V9938's line interrupt flag (FH) only
  while line interrupts are on, as openMSX: Space Manbow's playing field
  was wrong tiles. Two system bugs the user found filed for the system
  session: mynos-gtba (the Packages window's long descriptions),
  mynos-ejb8 (pkg optimize of camlboy fails to link on aarch64).
- **2026-11-28** — Published to mynos-packages (abf4aad): msx 2.2, built
  from e967056.
- **2026-11-28** — Branch `v1.x` (the owner's decision): the 32-bit
  MyNOS of the book (`v1.0-book`) and its later fixes, from 209161f
  (main's f779102 with the applications up to 09dbfdb); `main` is now the
  latest MyNOS (the ports, SMP, the Pis). Fixes go `v1.x` → `main` →
  `next`, never `main` into `v1.x`; the packages are built from `main`.
- **2026-11-28** — The Packages window: a description longer than four
  lines (msx 2.1's, six) pushes the Licence and Size rows down instead of
  being drawn over them (mynos-gtba).
- **2026-11-28** — Republished to mynos-packages (rebuilt from b4b2555,
  linked against 1.0.1's primitives): bench 1.1, manual 1.4, msx 2.2;
  their first builds needed caml_mynos_machine, which 1.0.1's runtime
  lacks.
- **2026-11-28** — libmynos: getrlimit (RLIMIT_NOFILE: its own limit),
  256 descriptors instead of 64, the last 3 kept for redirected 0-2 (GNU
  ld kept its inputs open and ran out, its error lost with them:
  mynos-ejb8; camlboy then compiled native on the Pi 400).
- **2026-11-28** — A Pi 4's or 400's RAM, all of it (btq.13): every
  region of the device tree's memory node, the holes (the VideoCore's
  memory, the peripherals) marked used and taken for devices', the
  regions past the first GB in the direct map, DMA memory from the first
  GB. QEMU's raspi4b gets `ram=1024+1024` (its device tree names 960 MB
  of its 2 GB): 1984 MB, 1.5 GB held by four programs. On a Pi the
  modules archive's command line now comes before the firmware's
  bootargs (Linux's), and run-qemu.sh's `-c` reaches mkmodules.py:
  `VERBOSE` works again on both.
  `VERBOSE` works again on both. On the owner's Pi 400: 4032 MB
  counted, 3.97 GB free (was about 800 MB); a program held 3000 MB
  (free down to 870 MB) and read it back intact.
- **2026-11-28** — Zeta (bd mynos-3rsx), a game language for the MSX1,
  MSX2 and ZX Spectrum, the successor of msxdsl inside MyNOS: SPEC and
  LIBRARY v0.3 in packages/zeta/doc (phase 0, checked by two rounds of
  paper rewrites of msxdsl games); zasm, its Z80 assembler
  (packages/zeta/asm, mynos-3rsx.2): msxdsl's 42 example programs
  assemble byte for byte as with sjasmplus (tests/zeta).
- **2026-11-28** — The top bar's network icon (mynos-7l5y): left of the
  volume, light on the Internet, amber on a local network only, grey with
  a cross on none; Wi-Fi's bars by its signal on a Pi; a click, a panel
  (the state, the card, the network: the Wi-Fi's name and dBm or QEMU's
  user network, the addresses, the MAC). displayd asks in a thread of
  its own (netd and wifid every 5 s, a name resolved every 30 s). New:
  net/1's `interface` (15: the card, its link), wifi/1's 4 (the RSSI).
- **2026-11-29** — The network icon checked on the owner's Pi 400 over
  Wi-Fi (mynos-7l5y): the bars, the panel's network name and signal.
- **2026-11-29** — bench compared across the architectures (KVM; aarch64
  emulated): i386 945, x86-64 853 (922 on one processor), virtio's disk
  and network far ahead of the IDE disk's and the NE2000's (mynos-3j0m:
  a DNS lookup of 1 s), four processors halving IPC's speed
  (mynos-ccl7). The thread switch, 3.3 times 1.0.1's, fixed (mynos-ofy3):
  a futex's woken thread runs next, or at the next 1 ms tick, instead of
  at once (`sched_wake_soon`); 0.97 µs again, and OCaml domains faster
  still (two on one processor: 2.02 s to 0.17).
- **2026-11-29** — Four processors no longer halve IPC's speed
  (mynos-ccl7): a send's woken receiver runs on the sender's processor
  when it blocks for the answer, an idle one at the next tick otherwise.
  x86-64, KVM: round trip 7.32 to 3.07 µs (3.02 on one processor), bench
  system 623 to 808; `/tmp` and a program's start part of the way
  (mynos-23lz).
- **2026-11-29** — bench on the owner's Pi 400 (1.8 GHz, four
  processors, Wi-Fi), 15742fe's kernel: 204 (cpu 148, system 251, net
  227): OCaml's bytecode about 7 times slower than under KVM on the
  reference PC, the system about 4; a system call 0.53 µs, an IPC round
  trip 14.5 µs, a thread switch 5.8 µs (mynos-23lz), the SD card written
  at 1.34 MB/s, read at 57; the gateway's ping over Wi-Fi 6.1 ms. Three
  times the run of 2026-11-27, at 600 MHz then.
- **2026-11-29** — The native compiler (`/disk/ocaml`: ocamlopt, as,
  ld, about 35 MB) on every Raspberry Pi's card by default:
  `tools/make-sd-raspi.sh` builds or updates it, `TOOLCHAIN=0` leaves it
  out (`doc/decisions/ocaml-native.md`).
- **2026-11-29** — Kernel counters for SMP (mynos-23lz, measured):
  `kstat.h` counts the big lock's waits, IPIs, TLB shootdowns, thread
  switches and migrations, and each wake-up by its path and where it
  first ran; `mynos_trace(MYNOS_TRACE_COUNTERS)` reads them,
  `tests/smp/kcount` around a command, `tests/smp/smpwork.byte` runs
  bench's system measures alone. On four processors under KVM the time
  goes to wake-ups on another processor (about 2 µs each, then the big
  lock): every futex's, and half of `connectToPort`'s, which `/tmp` does
  every 16 KB; TLB shootdowns are noise (doc/JOURNAL-next.md).
- **2026-11-29** — A connection's wake-ups on the processor that waits
  (mynos-23lz): `connectToPort` and `listenPort` wake as a send does
  (`sync_wake`). x86-64, KVM, four processors: `/tmp` written 400 to
  520 MB/s, read 305 to 379, a file made 79 to 53 µs, a program started
  8.4 to 7.6 ms, bench system 684 to 768 (the same loaded host). The
  futex's thread switch stays slower on four processors (idle `hlt`).
- **2026-11-29** — DOSBox on MyNOS begun (branch `dosbox`,
  `doc/decisions/dosbox.md`, mynos-qih6): SDL 1.2.15 with MyNOS's video
  (a displayd window), event and audio drivers (`ports/dosbox`) draws a
  window and gets keys with their releases on x86-64; a musl C++
  toolchain image (`tools/containers/dosbox`, musl-cross-make) for
  DOSBox's C++.
- **2026-11-29** — DOSBox 0.74-3 runs on MyNOS x86-64 (mynos-qih6,
  `ports/dosbox`: `build.sh`, `try.sh`): its window, C: in `/disk/dos`,
  DOS text, mode 13h graphics and the PC speaker through soundd. One
  3.7 MB program, 48 MB of static data: 64-bit only (the i386's limit is
  4 MB). F-keys and lone modifiers do not reach it yet (mynos-qih6.6).
  AArch64 builds it too and runs it under QEMU (the interpreter core).
- **2026-11-29** — Keys as they are for the windows that ask
  (mynos-qih6.6): consoled reports scan codes in raw mode
  (`CONSOLE_SCANCODES`), displayd passes them as display/1's `scan`
  event to a window that asked with `raw_keys`; SDL's driver uses them:
  F1-F12, Alt, Shift and Ctrl alone reach DOSBox.
- **2026-11-28** — POSIX signals evaluated (mynos-uqn,
  `doc/decisions/signals.md`, proposed): asynchronous signals as
  messages to a signal thread of libmynos's, the kernel only routing
  kill to a process's signal port (phase 1: Ctrl-C as SIGINT, SIGTERM,
  SIGALRM, SIGWINCH, SIGCHLD); synchronous ones (SIGSEGV for OCaml's
  Stack_overflow) as Linux's frames from the kernel (phase 2). The owner
  decides.
- **2026-11-29** — Zeta's compiler, phase 2 (mynos-3rsx.3): zt
  (packages/zeta/src) compiles MSX1 cartridges: Part A of the SPEC,
  screen and text, sprites from ASCII art, actors and the default input;
  tests/zeta/run.sh runs seven games in packages/msx (msxdsl's smoke
  programs and two of its tutorial steps). msx gained openMSX's
  debugdevice and a T-state counter (mynos-3rsx.8). The code is plain
  (the 16 balls 1249 bytes, msxdsl's 695): mynos-3rsx.14.
- **2026-11-29** — Zeta's code (mynos-3rsx.14): columns of fields,
  registers for the slot and loop counters, in-place updates; the
  README's balls 14.8 kT a frame against msxdsl's 13.7 (26.6 before),
  measured in the same harness (tests/zeta: mean T-states a frame).
- **2026-11-29** — The package zeta 0.1 (packages/zeta/spec, not
  published): zt and zasm as commands, the runtime and the examples in
  /disk/pkg/zeta. Tried in MyNOS (QEMU, KVM, a clean disk, the local
  repository): pkg install zeta, then zt builds the examples; the
  cartridges are byte for byte the host's.
- **2026-11-29** — msx checks the VRAM's timing (mynos-3rsx.9,
  Msx.set_vram_check): an access through port 0x98 in the active display
  sooner than 29 T after the last (18 on the V9938), the MSX's M1 wait
  states counted; tests/zeta fails a game that does it (vram_fast.zt does
  it on purpose and is caught).
- **2026-11-29** — Zeta, phase 3 (mynos-3rsx.4) begun: scenes and screens
  (run, go, new game, on fire, after N, blink, keep), a world of rooms
  from text (tiles with a palette, the legend's flags, pickups
  remembered, hazards, the spawns of each room, the hero across the
  edges). tests/zeta presses keys at given frames (`# keys:`) and saves
  each game's last picture (_t/NAME.png).
- **2026-11-29** — Zeta's library (packages/zeta/src/lib.ml): the
  `platformer` controller, `moves wave … bounce walls`, `harms`, `anims`,
  `rules` (score, lives … out, counter) and `hud`, written in Zeta and
  spliced into the program before the check. The Rooms without its sound
  (tests/zeta/games/rooms.zt) plays like msxdsl's ROM of rooms.py: the
  same keys give the same room, lives and positions within a frame or two.
  It costs 23.3 kT a frame against msxdsl's 18.4, with one frame over
  budget at a room change: next.
- **2026-11-29** — Zeta's world routines rewritten after a profile
  (tests/zeta: PROF=GAME.sym, `zt build --sym`): span_v/h walk the room
  buffer with the flags on a page of their own, a room change is decoded
  in one frame and uploaded with the display off at the next (msxdsl's
  two frames). The Rooms: 19.5 kT a frame (msxdsl 18.4), the worst frame
  41.9 kT (msxdsl 37.1), no frame dropped.
- **2026-11-29** — Zeta's sound (mynos-3rsx.4, P3.5): `song … = mml`
  (msxdsl's mml.py ported to OCaml, packages/zeta/src/mml.ml, byte for byte
  on 4000 random channels), `sfx … = tone`, `music` on scenes, `sound S
  priority p` (statement, platformer jump and hurt, pickups), the players
  in the frame interrupt; `when TARGET: … else: …` picks the declarations
  of the machine built. tests/zeta/games/rooms.zt is now the round-2
  program itself; its PSG, frame by frame (PSG=1), is msxdsl's ROM's. A
  bug of msxdsl's music player (a stopped channel plays the BIOS ROM 256
  ticks later) is fixed in Zeta's copy of the runtime.
- **2026-11-29** — Zeta's scripts (P3.2): `script NAME:` in an actor with
  `wait N`, `next frame`, `until C`, `move to (x, y) speed s [max n]`,
  `step NAME`, `restart NAME`, `X[i].restart NAME`; compiled to a state
  machine whose state lives in the slot's fields; an actor without
  `update:` runs its scripts and draws. tests/zeta/games/scripts.zt
  checks the frames against msxdsl's reference semantics.
- **2026-11-29** — Zeta's assets (P3.6): `sprite … = png` (layers 2,
  mirror width W) and `tiles … = png [bg C]`, byte for byte msxdsl's on
  Castle's pictures; `world … = rooms tiled "f.tmx"` (msxdsl's
  World.from_tmx: tile properties as flags, objects as spawns with their
  fields, tile animations); legend actions `key C`, `door opens with C`,
  `exit if C: …` (LIBRARY §L17); `level.start` forgets the rooms. The
  platformer is now building blocks (`walk_`, `ladder_`, `hop_`, `move_`,
  `pose_`, `look_`); `body` and `moves patrol` for actors without a
  controller. tests/zeta/games/tiled.zt walks Castle's map.
- **2026-11-29** — Castle of Shadows in Zeta (tests/zeta/games/castle.zt,
  ~330 lines; ROM 31.7 of 32 KB): title, play, the knight, sword, bats
  and ghost on scripts, skeletons, keys and doors, HUD, four songs, eight
  effects. Given the same keys as msxdsl's ROM of castle.py: the same
  title (to the letter typed) and the same frame 900 but for the bats
  (random waits); 20.0 kT a frame against 18.0. Not yet played through
  (game over, victory). Added for it: `on room:`, `fill`, `ink … third`,
  a hero's `hazard:`, tables of strings, tile names as values, nested
  comprehensions, spawn procedures per set of fields, one stepping
  procedure per `move to` speed; "the ROM is full" names the largest
  parts.
- **2026-11-29** — Zeta: a scene's `var`s are its own (set as it
  begins); tests/zeta runs several scenarios of one game (`# scenario:`)
  and can poke the memory at a frame (`# poke: FRAME:SYMBOL:BYTE`).
  Castle: game over checked against msxdsl's ROM (same screens, same
  frames), the victory screen through a poke. A singleton's methods
  address its fields directly (slot 0), and a method keeps self in C
  across the runtime's calls (push/pop): Castle 19.6 kT a frame (was
  20.6; msxdsl 18.0), ROM 30.4 KB.
- **2026-11-29** — Zeta's rooms are kept in ROM as runs (mynos-3rsx.17):
  Castle's ROM 30.4 → 25.0 KB, The Rooms' 13.4 → 9.6 KB. Castle's door
  scenario (keys poked, the great hall's door opened into the armory)
  gives msxdsl's ROM's screens at the same frames; the route to the exit
  is mynos-3rsx.16.
- **2026-11-29** — Zeta phase 3 closed (mynos-3rsx.4): the engine for
  MSX1, The Rooms and Castle of Shadows running and matching msxdsl's
  ROMs on the paths tested. Castle played to the exit: mynos-3rsx.16.
- **2026-11-29** — Zeta phase 4 begun (mynos-3rsx.5): `zt run`, `zt
  test` and `zt profile` in MyNOS, over emu/1, which gains `debug_text`,
  `cycles`, `profile` and `queue_keys` (mynos-3rsx.8; msx 2.3,
  zxspectrum 1.3, camlboy 1.4, zeta 0.2, which now depends on msx). Tried
  in QEMU (KVM) with the packages built locally: `zt test castle.zt` runs
  its five scenarios in a headless msx, all ok; `zt profile rooms.zt`
  gives the host's figures (19.4 kT a frame); `zt run` loads into a
  running msx (the window case not tried: no graphical session).
  Remaining: Studio's support for .zt, recorded runs.
- **2026-11-29** — Studio 1.5 knows Zeta's games (mynos-3rsx.5): `.zt`
  coloured as Zeta, Build through `zt build` (errors marked on their
  lines), Run through `zt run`. Built; not yet tried in Studio's window.
- **2026-11-29** — Recorded runs (mynos-3rsx.5): `msx --record OUT`
  writes the keys played in the window as `# frames:` and `# input:
  FRAME:KEY+KEY` lines; emu/1's `hold` (request 24) and the host's
  harness replay them exactly (keys held together, which the key queue
  cannot express). castle.zt's "jumps" scenario: right held with two
  jumps, the same screen as msxdsl's ROM. The window's recording not yet
  tried in a graphical session.
- **2026-11-29** — Zeta phase 6 begun (mynos-3rsx.7), Z1: `zt build
  --target zx48` makes a .z80 snapshot (code from 0x8000, RAM from
  0x5C00, IM2 through 0xFE00); runtime/zx.asm gives the MSX routines'
  names on the Spectrum (text with the ROM's font, numbers, colours,
  border, the debug port, the keys QAOP, 5-8, space, M). zxspectrum: a
  debug port 0x2F for tests; the border of a frame no longer mixed with
  other frames' when the picture is asked for seldom. tests/zeta runs the
  games whose game line names zx48 on the Spectrum too (run_zx.ml):
  hello and counter pass there.
- **2026-11-29** — Zeta on zx48, Z2-Z4: tiles converted to the
  Spectrum's cells (an ink and a paper a cell, a third colour an error),
  worlds drawn in the bitmap, software sprites (pre-shifted, ORed,
  erased by drawing their cells again from a map of codes and
  attributes; `sprites clash` puts their ink in the cells), the beeper
  (`sfx = beep …`, a tone's derived beep, a step a frame in the
  interrupt), `music none on zx48`, `when zx:`. The Rooms builds for zx48
  from the same source and, given the same keys, ends frame 900 where
  the MSX's does. 48 kT a frame of the Spectrum's 69.9 (the sprites
  ~26); a room change takes about three frames.
- **2026-11-29** — zxspectrum: the 128K (`zx128`, service zx128<pid>;
  mynos-3rsx.10): FUSE's two ROMs (Amstrad's permission, ROM-LICENSE),
  eight banks paged through 0x7FFD and the second screen, the AY mixed
  with the beeper, 70,908 T-states a frame, 128K `.z80` read and written,
  tapes through the menu's Tape Loader. tests/z80/run.sh runs
  tests/z80/m128.ml (menu, banks through a saved .z80, AY, GLAZX's tape
  as on a 48K): all ok, on the host; not yet tried on MyNOS.
- **2026-11-29** — Zeta on zx128 (mynos-3rsx.7): the MSX's song and
  effect players on the 128K's AY (their port accesses turned into calls,
  the tempo at 50 Hz, periods rescaled to its 1.7734 MHz clock), `beep`
  effects on the beeper beside them (rt_beep_*), a 128K `.z80`
  (`GAME-zx128.z80` beside a 48K's). The Rooms runs on msx1, zx48 and
  zx128 from one source; on the 128K its song sounds (E4 330 Hz, C2 66 Hz
  measured in run_zx's WAV), 47 kT a frame of 70.9. A song on zx48
  without `music none on zx48` is now a build error.
- **2026-11-29** — Zeta on the Spectrum, the room change (LIBRARY D12):
  glyph pages (row k of every code on a page of its own, 0x7700) for the
  cells drawn; zx48: the world's attributes black, the changed cells
  drawn, the attributes back (~120 kT, two to three frames; no frame
  shows a room half drawn); zx128: drawn on the hidden screen (bank 7
  always at 0xC000, the routines' screen flipped by the marked
  instructions), then shown at a frame's start (~150-265 kT, the old room
  meanwhile). An ordinary frame of The Rooms: 48 → 42 kT (the erase
  12.4 → 9.2).
- **2026-11-29** — Zeta's software sprites on the Spectrum, bounded: each
  frame's box of pixels and, per shift, the bytes it touches computed at
  build time (spr_zx_box, spr_zx_desc); the drawing records its rectangle
  of cells, the erase walks those. balls.zt (16 sprites) now runs on zx48
  at 50 frames a second (64.6 kT of 69.9; it was ~132 kT, two frames);
  The Rooms 42 → 31.5 kT a frame.
- **2026-11-29** — zt run, test and profile drive the Spectrum too
  (zxspectrum, zx128; `--target T`; test runs every machine of the game
  line). Tried in MyNOS (KVM, local packages): `zt test rooms.zt` ok on
  msx1, zx48 and zx128; `zt profile` gives the host's figures (Rooms
  zx128 32.0 kT, balls zx48 64.7 kT); `zx128 --bench`: 364 frames a
  second. The zeta package lacked runtime/zx.asm and zx.inc (its EXTRA
  list): the Spectrum's builds in MyNOS used the MSX's routines; fixed.
  mynos-3rsx.10 (the 128K) checked in MyNOS.
- **2026-11-29** — Studio and Zeta's machines (mynos-3rsx.5): with a
  `.zt` shown, the bar has the machine (`for zx48`: a click, the game
  line's next), Build and Run use it (`zt build --target`, `zt run
  --target`; the image named as zt names it), Test replaces Watch (`zt
  test`, every machine). Other files: the bar as before. Studio's agent,
  with a game shown, is pointed at the zeta package's new `doc/GUIDE.md`
  (the language in a page: what is built, the machines, the scenarios),
  then SPEC, LIBRARY and the examples; the zeta package has a tool for
  any agent (`tool.json`: zt build, test or profile, one machine or all;
  an empty `--target` is none). The JOURNAL's and this file's entries of
  the day had been dated 2026-11-30: corrected.
- **2026-11-29** — retro merged into main (66e338e; build-all and
  run-tests.sh: all passed); published from it: msx 2.3, zxspectrum 1.3
  (zx128), camlboy 1.4, studio 1.5, zeta 0.2 (its first publication). The
  other packages keep their archives: a build of main gives them all new
  hashes (the library, the build's stamp), and publishing those would
  make every MyNOS download them again for nothing.
- **2026-11-29** — libmynos: access (no permissions on MyNOS: what
  exists can be read and run, written unless its service is read only,
  EROFS on the RAM disk, as stat's modes say); musl's made a call the
  kernel lacks, ENOSYS, and a program that asks before opening (ScummVM's
  files, mynos-n34g) took every file for unreadable. mynos-n34g.1;
  `tests/stdio` checks it.
- **2026-11-29** — ScummVM weighed for MyNOS, at the owner's request
  (doc/decisions/scummvm.md, proposed; epic mynos-n34g): ScummVM
  2026.4.0 on DOSBox's musl g++ and SDL 1.2 (its `configure` still takes
  1.2), the freeware games' engines and SCUMM, 64 bits only; it waits for
  mynos-qih6.1 and qih6.2. Its first gap, access, is closed
  (mynos-n34g.1). display/1 sends no F1-F12 and no modifiers alone: the
  menus bound to other keys until raw keys (mynos-qih6.6).
- **2026-11-29** — libmynos: mkdir of what exists is EEXIST, before
  anything else, as on Linux (a service's root, /disk, gave EBUSY; a
  file of the RAM disk, EROFS): ScummVM, making $HOME/.config/scummvm a
  folder at a time, stopped at /disk and kept its settings nowhere
  (mynos-n34g.3). `tests/stdio` checks it.
- **2026-11-29** — ScummVM runs on MyNOS x86-64 (mynos-n34g.3, branch
  scummvm, made from dosbox; doc/decisions/scummvm.md accepted):
  `ports/scummvm` builds ScummVM 2026.4.0 (eight engines: SCUMM, Sky,
  Queen, Lure, Drascula, Dreamweb, CGE, CGE2; zlib, Ogg Vorbis; 10.3 MB,
  static) on the DOSBox port's SDL 1.2 and musl g++; `try.sh` gives it a
  disk with three freeware games; `check.sh`, headless: the games added,
  the launcher, Lure, Beneath a Steel Sky and Flight of the Amazon Queen
  in their windows, with the mouse and their music; scummvm.ini and the
  log kept on /disk.
- **2026-11-29** — ScummVM: Beneath a Steel Sky saved and restored on
  MyNOS (F5, its panel, a typed name; the save on /disk after the
  machine is off), music and, in the CD version, speech (mynos-n34g.4).
- **2026-11-29** — ScummVM on AArch64 (QEMU's virt): built by
  `ports/scummvm/build.sh aarch64` (9.8 MB); `check.sh aarch64` (waits
  three times longer, the relative pointer): the games added, the
  launcher, Lure, Beneath a Steel Sky, Queen in their windows; muted,
  virt having no sound card. The Pi 400 remains (mynos-n34g.5).
  ScummVM's own keys checked: F5 (a game's panel), Ctrl-F5 (its global
  menu, back to the launcher) (mynos-n34g.6, waits for qih6.6's close).
- **2026-11-29** — ScummVM's try.sh: QEMU's SDL window when there is
  sound, as DOSBox's. The owner's "everything freezes" was QEMU's GTK
  window no longer redrawn while the Sound Blaster plays; MyNOS ran on
  (mynos-qih6.7), as run-demo.sh already chooses since 2026-11-22.
  `QEMU_DISPLAY=gtk` to choose.
- **2026-11-29** — ScummVM on the owner's Pi 400: the AArch64 build,
  with the three freeware games, on a card with the dosbox branch's
  system (next and the raw keys); it works (mynos-n34g.5).
- **2026-11-30** — ScummVM's keys done: display/1's raw keys closed
  (mynos-qih6.6), so F5 and Ctrl-F5, checked on 2026-11-29, close
  mynos-n34g.6.
- **2026-11-30** — ScummVM's try.sh: a GAMEDIR with read-only folders
  (copied from a CD) left a work folder the next run could not remove;
  try.sh makes it writable before removing it and after the copy.
- **2026-11-30** — ScummVM rebuilt on next with DOSBox merged (the SDL
  driver's display errors in full, c783c0d), both architectures:
  `check.sh x86_64` (the games added, the launcher, Lure, Beneath a Steel
  Sky, Queen; their sound recorded) and `check.sh aarch64` give the same
  screens as before. `ports/scummvm/build.sh` executable, as try.sh says.
- **2026-11-30** — ScummVM on ports/sdl, the SDL 1.2.15 DOSBox and it
  share (mynos-n34g.2): build.sh builds it first, inside.sh links with
  build/sdl-ARCH/inst (and configures ScummVM again if it was on its own
  SDL). `check.sh` on both architectures: the same screens.
- **2026-11-30** — ScummVM on the i386 (mynos-5wib): no 4 MB limit since
  mynos-dbrv.2, so `ports/scummvm/build.sh i386` (11.4 MB, ports/sdl's
  i386 SDL) and `check.sh i386` (512 MB, as DOSBox's): the games added,
  the launcher, Lure, Beneath a Steel Sky, Queen, their sound recorded.
  The 64-bit checks again on next's memory work (bss on first use, an
  8 MB stack, cea33eb): the same screens.
- **2026-11-29** — Studio's agent tried in MyNOS with a language model
  (rooms.zt shown, "do its tests pass?"): it ran the zeta tool (`zt test
  --target ''`), three ok. zeta 0.3 (not published): `zt test`'s headless
  emulators write their "no window" line to a file of their own, not
  into its output. mynos-3rsx.5 (phase 4, the tools) closed.
- **2026-11-29** — msx 2.4: the MSX's M1 wait state counted (a T-state
  more for each opcode fetch, prefixes and an interrupt's acknowledge
  too; mynos-3rsx.15): the machine runs at a real MSX's speed, frame
  costs read as openMSX's (balls 16.3 → 18.5 kT, pool 16.9 → 19.3);
  tests/msx and tests/zeta pass unchanged (the screens, the VRAM check).
- **2026-11-29** — Zeta: a game of several files (SPEC A1): the game
  line's file, the other `.zt` of its folder without a game line, `use
  "DIR"`'s; names global, a name twice an error naming both places
  (`p.zt:3: A is already defined (m.zt:2)`); errors in the right file (a
  line's number carries its file). tests/zeta/games/two (three files,
  msx1 and zx48); tests/zeta/run.sh also runs games/*/*.zt. Studio builds,
  runs and tests a game from any of its files, an error opens its file.
- **2026-11-29** — Zeta: `ula.*` on the Spectrum (LIBRARY L24c):
  border, attr, attr_at, addr, beep, keys, kempston, SCREEN, ATTRS;
  runtime routines in zx.asm; elsewhere an error. tests/zeta/games/ula.zt
  (zx48, zx128). Not built: shadow, draw_to, bank (the compiler's own on
  the 128K), cell; vdp, ay, bios.
- **2026-11-29** — Zeta on zx128: a world game whose code passes 0xC000
  (bank 7, the second screen, is there) is no longer an error: zt builds
  it again without the second screen, its rooms change as on the 48K,
  the code may go to 0xFDFD (`--report` says so).
  tests/zeta/games/big128.zt: The Rooms with 12 KB of tables, code to
  0xE96E, played.
- **2026-11-29** — Zeta: Scroller cells, vertical, on the MSX1 (LIBRARY
  L5): `map M = txt "f.txt" tiles T:` (a legend of tiles and flags),
  `object view = Scroller cells(M, rows, top, bottom, chunk)`, its
  members (start, show, step, tile_at, row_tile, flags_at, span_v,
  span_h, progress, remaining, at_end, top, atop); msxdsl's Scroller in
  zeta.asm (zs_*): two name tables, the one behind filled `chunk` bytes
  a frame, NAMBAS following the one shown, the HUD rows copied at each
  swap. tests/zeta/games/scroll.zt: 48 rows through 23, 25 steps, the
  HUD kept, the flags; the VRAM check passes. Not yet: axis x, auto,
  follow.
- **2026-11-29** — Scroller cells on the Spectrum (zx48, zx128): the
  steps count the MSX's bytes (the same frames everywhere); at the swap
  the view goes into zw_room and the world's zw_rows redraws its changed
  cells on the screen shown, attributes included (feature SCROLL); the
  128K without its second screen for now. scroll.zt on msx1, zx48,
  zx128: the same picture; zx48 15.1 kT a frame, the swap frame two.
- **2026-11-29** — Zeta builds for the MSX2 (mynos-3rsx.6, first step):
  `--target msx2`, screen 4 (screen 2 with sprite mode 2) through
  msxdsl's MSX2 runtime (rt_screen, rt_dl_out2), one-colour sprites as
  colour ids 0..15 (spr2_blocks empty); zt run/test drive `msx2`.
  The Rooms on msx1, msx2, zx48 and zx128 from one source, the same
  picture (mynos-3rsx.7's goal); balls on msx2 19.9 kT a frame.
  tests/zeta: MODEL=msx2 (C-BIOS MSX2), the sprites counted at ATRBAS.
  Not yet on msx2: Scroller cells (screen 4's sprite tables are where its
  second name table goes), multi-colour sprites.
- **2026-11-29** — Castle of Shadows on the MSX2 too: its six scenarios
  pass (layers 2: two one-colour sprites, as on the MSX1). A scenario's
  frames are the MSX1's: on the MSX2 (its C-BIOS starts a cartridge 81
  frames later) tests/zeta's run_rom and zt test (zt_emu) shift them by
  the difference between the frames at which each game counts its first
  (sys_frame); zt test counts the sprites at ATRBAS (screen 4: 0x1E00,
  terminator 216). The door scenario ends at 1160 frames, not 1150:
  there the MSX2, a frame behind from the ladder's key on (most likely
  its BIOS's keyboard scan; not verified), took the second coin a frame
  later.
  Tried in MyNOS (KVM, local packages, msx 2.4 and zeta 0.3): zt test
  castle.zt (six scenarios on msx1 and msx2), rooms.zt (msx1, msx2, zx48,
  zx128) and balls.zt (msx2): all ok.
- **2026-11-29** — Zeta's sprites on the MSX2 in sprite mode 2 (a colour
  a line, msxdsl's _spr2_lines and _spr2_id): a PNG sheet's planes by
  each line's most frequent colour (`layers 2`: the line's other pixels
  in the second plane, a CC sprite, OR-mixed); a plane's colour id is
  its colour, or a 16-byte block of spr2_blocks (16 up, each once).
  Castle on msx2: 3 blocks, its six scenarios pass.
- **2026-11-29** — Zeta: `vdp.*` on the MSX (LIBRARY L24a): reg, write,
  read, fill, copy, blit, show, hide, palette_color (MSX2), the tables'
  addresses; msxdsl's routines wrapped in DI/EI. The generator passes a
  runtime routine 16-bit inputs in DE and BC too. tests/zeta/games/vdp.zt
  (msx1, msx2), pal2.zt (msx2: entry 4 red). Seen there, to check:
  `color dark_blue on black` on the MSX2 gave a background of entry 4
  and white text.
- **2026-11-29** — Studio 1.6 tried in MyNOS with games/two (three
  files): from parts.zt, Build for zx48 made two.z80, Test two ok; an
  unsaved change saved before the build; its error in two.zt, not open,
  opened it underlined. Found and fixed there: the machine was a tab's
  (two.zt opened showing msx1), now the game's; the status line named
  the file shown, now the game. The window's questions about a game's
  file and machines are kept until a save or a build.
- **2026-11-29** — Zeta: the `controls:` block (SPEC B4) on the MSX1,
  MSX2 and ZX: `stick` and `button` lines from `cursors`, `joy N [a|b]`,
  `keys "UDLR"`, `key K`, `on M`; each stick's `.x`, `.y`, each button's
  `held`/`pressed`/`released`. The compiler writes the game's reading
  routine (src/controls.ml); without the block nothing changes. The first
  piece of Robotron's twin-stick controls (mynos-3rsx.6):
  tests/zeta/games/controls.zt. tests/zeta/run.sh: `ONLY=NAME` runs one
  game.
- **2026-11-29** — Zeta: the `twinstick` controller (LIBRARY L15) with
  `fire S every N dirs 8 [speed v] [from …] [sound S]`, `move stick`,
  `aim stick`, `lock button` (Robotron's SPACE: it fires the way the
  hero faces and keeps that way); `arena (x0, y0)..(x1, y1)` and
  `arena.x0…`; `moves straight` and `bounds kill` for the shots. On all
  machines, without a world: tests/zeta/games/twin.zt (msx1, msx2,
  zx48; a frame with four shots 18.2 kT on the MSX1, 26.6 on the zx48),
  now among the package's examples with controls.zt. Found while doing
  it: the SPEC's 50 Hz rescaling (C13) is not built, though GUIDE.md
  said so (corrected; mynos-85sq).
- **2026-11-29** — Zeta: MSX Robotron (msxrobotron, written with msxdsl)
  in Zeta, tests/zeta/games/robotron.zt for the MSX2 with its assets in
  robotron/: title, waves, hero, grunts, hulks, enforcers and sparks,
  electrodes, the family, game over. Its title and HUD match the
  original ROM to the letter; with the same keys the hero walks and
  shoots as there (the robots elsewhere: the seed is a frame). A frame
  of wave 1 costs 45.9 kT mean, msxdsl's 32.9 (both under the 59.7 kT
  frame). New in the compiler for it: `song = mml "f.mml"`, `sfx = afb`
  (msxdsl's ayFX player, also on the zx128), records and `csv` tables,
  tile sheets with `at`, `dedupe`, `T.map`, `T.load()`, `object =
  Aim(…)`, `seed(n)`, `body (…)` with `hitbox (…)`; tests assets.zt,
  tilesaim.zt, and the MML files and the .afb against msxdsl's bytes.
  Two code generator bugs fixed (a loop counter kept in a register):
  `fill` drew one row; a `for` up to a variable ran wrong.
  The MSX2 now flushes the sprites without rotating them (msxdsl's
  choice in sprite mode 2), and a `hits` test computes the box once
  (one subtraction and comparison an axis a slot): Robotron's frame
  45.9 → 40.9 kT (pool.zt 19.3 → 16.5). robotron.zt builds for the MSX1 too (one colour a
  sprite, no glow: `when msx2:`).
- **2026-11-29** — Zeta's package (examples robotron.zt, twin.zt,
  controls.zt) tried in MyNOS (QEMU, x86-64): `zt test` of Robotron, six
  scenarios ok on the msx2 and msx1; twin.zt and controls.zt ok on the
  msx1, msx2 and zx48.
- **2026-11-29** — retro merged into main (ee08324; build-all and
  run-tests.sh: all passed); published from it: msx 2.4, studio 1.6,
  zeta 0.3 (mynos-packages 461310e), only these three, their index
  entries replaced in place, as before.
- **2026-11-29** — DOSBox: Arcade Volleyball runs (next's access merged
  into dosbox: DOSBox's `cd` had refused every folder). Started with
  sound under QEMU's GTK window, MyNOS seemed to stop: QEMU's GTK
  display stops drawing while the SB16's DMA runs (its main loop at
  100%; MyNOS runs on), and DOSBox's SDL never lets the card pause.
  `ports/dosbox/try.sh` takes SDL's window with sound, as run-demo.sh
  has since 2026-11-22 (mynos-qih6.7), keeps MyNOS's console in
  vm/serial.log, QEMU's monitor on vm/mon, GDB=1 for QEMU under gdb.
- **2026-11-29** — DOSBox and ScummVM run on the Pi 400 (the owner's
  card, the dosbox branch's aarch64 system; mynos-qih6.5): Arcade
  Volleyball in DOSBox, ScummVM's three freeware games.
- **2026-11-30** — The raw keys (mynos-qih6.6) through the suites, all
  three architectures (console-described had found Console.Protocol's
  text behind consoled's: fixed). DOSBox's small things (mynos-qih6.9):
  a file without a date (MyNOS has none) shows 01-01-1980, not 2098;
  display/1's errors in full ("display: bad size", not "display: s":
  SDL 1.2's SetError has no %.*s); no setpriority, Linux's 141, which
  the kernel lacks.
- **2026-11-30** — dosbox merged into next and main (mynos-qih6): SDL
  1.2 with MyNOS's drivers and DOSBox 0.74-3 (ports/dosbox, built
  apart in the mynos-dosbox container), display/1's raw keys, consoled's
  scan codes.
- **2026-11-30** — `ports/sdl`: SDL 1.2.15 with MyNOS's drivers, one
  build per architecture (build/sdl-ARCH/inst, sdltest) for every port
  (mynos-n34g.2); DOSBox builds on it (x86-64 and AArch64 checked);
  ScummVM to follow on its branch.
- **2026-11-30** — scummvm merged into next and main (499fe63, a
  fast-forward: ports/scummvm and its documents; the system as
  7355068's, which passed the three suites). A program's memory without
  fixed ceilings decided (doc/decisions/program-memory.md, mynos-dbrv):
  the RAM disk mapped only in memrofsd, no 4 MB (i386) or 256 MB (64-bit)
  limit on a program's image, its bss on first use, spawn failing
  cleanly when memory runs out (64-bit spawn mapped page 0 then).
- **2026-11-30** — The RAM disk is mapped in memrofsd alone, on the three
  architectures (mynos-dbrv.1): a native call, `ramdisk` (40, drivers
  only), `mynos_ramdisk` in libmynos in place of `MYNOS_RAMDISK`; the
  i386's at 0xB0000000, the 64-bit kernels' at 256 GB. Suites: i386 all
  passed; x86_64 and aarch64 failed only abi's new check, which was
  wrong (abi has the io privilege), rewritten, lane a again ok on all
  three. The manual's appendices A, B, E and driver(2) follow.
- **2026-11-30** — Out of memory ends the process, not the system
  (mynos-dbrv.4): a page fault with no free frame kills the faulting
  process (SIGKILL) instead of a kernel panic; 64-bit spawn and fork give
  back what they took and fail, where they would have mapped physical
  page 0; the i386's spawn checks the free frames first. Checked by hand
  on the three (a child eating memory, killed twice, sh answering); the
  victim's choice is mynos-dbrv.5. Suites: all passed on the three.
- **2026-11-30** — No ceiling on a program's image (mynos-dbrv.2): the
  i386 builds it over as many page tables as it needs (it was one, 4 MB),
  the 64-bit kernels drop their 256 MB check; abi carries 8 MB of bss
  to prove it. Suites: all passed on the three. Still allocated at spawn
  (step 3, dbrv.3); the main thread's stack is 1 MB (dbrv.6).
- **2026-11-30** — DOSBox runs on the 32-bit MyNOS (its 52 MB image, no
  longer refused): `ports/sdl` and `ports/dosbox` build for the i386
  again, its dynamic x86 core on; `ports/dosbox/try.sh i386`.
- **2026-11-30** — A program's bss on first use (mynos-dbrv.3): its pages
  get frames when touched, as the stack's, on the three architectures;
  DOSBox no longer takes its 48 MB at start. abi checks it (8 MB of bss,
  under 4 MB in memory). Suites: all passed on the three.
- **2026-11-30** — The main thread's stack is 8 MB (it was 1 MB), on first
  use, with a guard page below it that mmap never hands out
  (mynos-dbrv.6); getrlimit(RLIMIT_STACK) says so. Suites: all passed
  (aarch64's virtio lane again alone, after a loaded run's timing).
- **2026-11-30** — Zeta: the vocabulary of the pools without a world
  (LIBRARY L21-L23): `effect`, `moves chase` (with `every E`, `on
  step`), `moves wander` (with `every E`, `turn every`, `toward`),
  `bounds kill | clamp | bounce [sprite]`, `life`, `strikes`, `harms` on
  pools, `hp`, `score`, `die` (and `die_quiet`), the statements `fire …
  at`, `place`, `clear`, `freeze`/`thaw`; `act_()` for an update written
  by hand. robotron.zt rewritten with it: 513 lines instead of 746, the
  same scenarios, 40.6 kT a frame. tests/zeta/games/vocab.zt and
  vocab2.zt (msx1, zx48): each word's values as computed by hand.
- **2026-11-30** — Zeta: Robotron on the ZX Spectrum 128K (robotron.zt
  for msx2, msx1, zx128): `T.load()` on the Spectrum (the glyph pages,
  `reduce` for the logo's three colours a cell), the sprites pre-shifted
  in 4 positions when 8 do not fit (zt builds again, `--report` says
  so), the electrodes coloured with `ula.attr`, the logo drawn with
  `tile` on every machine. Its loop often takes two frames there (56 kT
  mean, the sprites in software): its scenarios have frames of their
  own, `# on: MACHINES` (run.sh and zt test). Fixed: `fill` on the
  Spectrum drew the bitmap but put the attribute and the map elsewhere,
  so a sprite passing over a filled area drew back what was there before.
- **2026-11-30** — Zeta: a pool's `hurt [safe n] [blink b] [knock v for
  n] [dying n] [sound S]` (LIBRARY L21), the anims' states `hurt` and
  `dead`, `hit_x`/`hit_y` (the one that hits) set by `strikes` and
  `harms`. tests/zeta/games/vocab3.zt (msx1, zx48): two hits that push
  back, one in `safe` that does nothing, dying, die; the values computed
  by hand.
- **2026-11-30** — Zeta, speed: on the Spectrum (no world, no scroller)
  a sprite whose entry did not change is not erased and drawn again
  unless something was drawn under it; Robotron's actors declared the
  long-lived first (their entries keep their index): its zx128 frame
  of play 56 → 46 kT (34 with the grunts waiting), MSX2 40.6 → 39.4
  kT. Also: a `hits` on a singleton without its loop, the scenes' loop
  tests `freeze` once a pool, `rand(2^k)` a shift, a pool that nothing
  hurts draws without the blink's test, an effect's frame without a
  modulo unless it loops.
- **2026-11-30** — Zeta: the 50 Hz rescaling (SPEC C13, LIBRARY D58;
  mynos-85sq): on the Spectrum the vocabulary's times x 5/6, speeds x
  6/5, gravity x 36/25, unless `rate native`; `hz` for hand-written code.
  The Rooms on the zx48 and zx128 now plays at the MSX's pace (its
  scenarios pass unchanged); Robotron's own numbers written with `hz`
  (its zx128 scenarios' frames re-derived: 50 a second now). The tests of
  the words (vocab*.zt) say `rate native`; tests/zeta/games/rate.zt
  checks the rescaled values on msx1 and zx48.
- **2026-11-30** — Zeta: Robotron on the ZX Spectrum 48K too
  (robotron.zt for msx2, msx1, zx128, zx48): `music none on zx48`, and
  an ayFX bank on the 48K gives each effect its derived beep (as a
  `tone`'s); the code fits (28.5 KB, sprites in 4 positions). Its zx
  scenarios now run on both Spectrums; assets.zt checks the beep plays.
- **2026-11-30** — Zeta's SPEC is v0.4: the design after building it.
  Where zt chose differently from v0.3 the text says what is built (the
  scene loop's order, `freeze` at once, `still`/`act_`/`die_quiet`,
  `hit_x`/`hit_y`, `wander … every`, `place … away (x, y, r)`, constants
  on `hz` as `const`, the scenario lines and `# on:`); §H "v0.3 → v0.4"
  lists the changes and why, the acceptance games' sizes, what is not
  built.
- **2026-11-30** — zeta 0.4 (packages/zeta/spec): MSX2, Robotron on four
  machines, the vocabulary of pools, controls, records and CSV, ayFX
  and MML files, the 50 Hz rescaling, SPEC v0.4. To publish from main.
- **2026-11-30** — retro merged into main (8efb1b9; build-all and
  run-tests.sh: all passed, abi included, with next's kernel memory
  changes); zeta 0.4 published from it (mynos-packages a1fcf0b), only
  its index entry replaced.
- **2026-11-30** — Out of memory ends the largest process (mynos-dbrv.5):
  a fault from user mode waits for ended processes' memory, then the
  process with the most pages (not init, not a driver) ends and the
  thread retries; checked by hand on the i386 (a 25 MB sleeper killed,
  the 30 MB asker finishing, sh alive). Suites: all passed on the three.
  A program's memory has no fixed ceilings now
  (doc/decisions/program-memory.md, mynos-dbrv, done).
- **2026-11-30** — scummvm merged into next and main (748d86c: ScummVM on
  the i386, ports/scummvm and its documents only; the system as
  22a5820's, which passed the three suites).
- **2026-11-30** — Native packages (doc/decisions/binary-packages.md,
  mynos-6mlv): index-2.json beside index.json, archives per processor by
  URL (GitHub release assets), .tar.gz; Http follows redirects; a C
  inflater (module Gzip); pkg installs commands as `#!!` scripts (sh's
  new form), configuration, services (init starts them at boot, never
  as drivers); tools/pkg-build-native.sh, pkg-publish.sh's assets;
  DOSBox and ScummVM packaged (their publication on the owner's go).
  Lane g on the three processors installs a test package.
- **2026-11-30** — The native packages published (the owner's go):
  dosbox 0.74-3 and scummvm 2026.4.0 for i386, x86_64 and aarch64, the
  assets of ctrl-z-bg/mynos-packages's release `native`, index-2.json
  (packages 32a2114); the bytecode packages as they were (PKG_SRC: a
  copy of the published ones). Suites before: all passed on the three
  (i386 200, x86_64 200, aarch64 212).
- **2026-11-30** — A bytecode package's native build
  (tools/pkg-build-ocaml-native.sh, dev-aarch64's cross ocamlopt): msx
  and zxspectrum native for AArch64 (the Pis), the same version, taking
  the bytecode's place there only (Pkgdb); commands told apart by their
  script's name as `#!` scripts. Checked on AArch64 under QEMU; lanes g,
  d, i on the three. Their publication: the packages' owners (retro).
- **2026-11-30** — Zeta: scene timers (`every N [while C]:`, `after N:`,
  stopped by `freeze`, `every`s restarted by `thaw`, constants rescaled
  to 50 Hz) and `Pool.count` / `Pool.MAX`; Robotron's grunt speed-ups and
  enforcer arrivals are two `every` lines (mynos-3rsx.11); tests/zeta:
  95 ok.
- **2026-11-30** — msx 2.4, zxspectrum 1.3 and camlboy 1.4 published
  native for aarch64 (tools/pkg-build-ocaml-native.sh from 308db5c, the
  same sources as their bytecode; packages 90e76a5, assets of the
  release `native`): checked under QEMU aarch64 with zeta's native too
  (installed native, started, zt building hello and Robotron); zeta's
  native waits for zeta 0.5 (the owner's choice). A new bytecode version
  of these packages needs its native published again.
- **2026-11-30** — Zeta: Sky Raid (msxdsl's MSX1 and MSX2 versions as one
  source, tests/zeta/games/skyraid.zt) on the MSX1 (pixel-identical to
  msxdsl's ROM) and the MSX2 (Scroller hardware: R#23, the ring, the
  line interrupt's split, LIBRARY L7); csv maps, `draw … first`, the
  scroller's poke/put/refresh, 16-bit widening of 8-bit operands, the
  default black border (mynos-3rsx.6, .18).
- **2026-11-30** — Zeta: Scroller cells on axis x (MSX1, msxdsl's
  HScroller; tests/zeta/games/hscroll.zt); Scroller hardware's
  `screen_y`/`world_line`; LIBRARY L27's note on a phase written again
  for one machine (LANDFALL's Caves on the Spectrum, mynos-3rsx.13).
- **2026-11-30** — Zeta on the MSX2's bitmaps: `screen bitmap16`,
  palettes and fades, image sheets, `vdp.cmd`, Canvas, BitmapWorld rooms,
  the topdown controller (for Ruins of Ixtal, mynos-3rsx.6); scrollers'
  `auto` and `follow`; `ula.cell` and `attr()` (mynos-3rsx.19).
- **2026-11-30** — Zeta: Ruins of Ixtal (msxdsl's MSX2 MegaROM game, in
  tests/zeta/games/ixtal.zt) runs; its title and first room pixel-equal
  to msxdsl's ROM. Built for it: PT3 songs, MegaROM data banks (ASCII16),
  sprites with a game palette and a sheet's row, `fade()`/`codes()`,
  assignments to an object's members; `run` keeps a screen chosen before
  it. Sky Raid MSX2 and Ixtal both run: mynos-3rsx.6 done (LANDFALL, the
  stretch, not attempted).
- **2026-11-30** — Zeta: MegaROM code banks (`proc … bank N`: trampolines
  in page 1, the tables in page 1, the interrupts with bank 1; banks.zt,
  Ixtal unchanged with six procedures banked).
- **2026-11-30** — Zeta on the 128K: code banks (`proc … bank N`,
  trampolines on port 0x7FFD, the snapshot's pages), `ula.shadow`,
  `ula.bank`; `ula.draw_to` and Canvas on the ZX left (mynos-3rsx.19).
- **2026-11-30** — Zeta: Castle plays frame for frame as msxdsl's ROM
  (the escape route redone: VICTORY on both), from seven causes (room
  decode speed, the world's step after the hero, `rand(2^k)`'s low bits,
  `Play.enter`'s cost, `w.hero_step`, the tiles' animation period, the
  port's own; mynos-3rsx.20); `bank N` on actors and scenes; scrollers:
  `follow … max`, `scrolls with VIEW`, `checkpoints`, axis x on the
  Spectrum, cells on the MSX2, `Scroller smooth` (mynos-3rsx.18).
- **2026-12-01** — Zeta on the 128K: `ula.draw_to`, the Canvas on the
  Spectrum (pages 5 and 7, images as bitmap, mask and attributes), the
  vertical scroller's next view drawn on the second screen (no frame
  lasting two at the swap); mynos-3rsx.18 and .19 done but `bank auto`
  and a scroller's bank on the Spectrum.
- **2026-12-01** — LANDFALL in Zeta, phase 1 (tests/zeta/games/landfall.zt):
  the title and the ending, pixel for pixel msxdsl's ROM; Zeta gains
  screen 8 (`screen bitmap256`, mode 8 images, `vdp.print`).
- **2026-12-01** — LANDFALL in Zeta, phase 2 (tests/zeta/games/landfall/):
  Caves, the platformer on the hardware scroller; LANDFALL's recorded run
  replayed on both ROMs is msxdsl's pixel for pixel to the airlock, 5300
  points both. New in Zeta: fixed sprites (`slot N`), sprite groups,
  shared-colour mode 2 sheets, tile flags from CSV, `screen tiles nofont`,
  a scene's `vblank:`, M as fire2. The enter lasts 19 frames (msxdsl 15).
  Base, Run and Descent follow (the title goes to Caves, Caves to the
  ending meanwhile).
- **2026-12-01** — LANDFALL in Zeta, phase 3 (base.zt): Base, the
  top-down adventure in screen 5; msxdsl's screens to the pixel for 3200
  frames and through the hangar's rover; Caves now leads to Base, Base's
  rover to the ending (Run and Descent next). New in Zeta: BitmapWorld's
  msxdsl fades, `fade_out`/`fade_in`, `cells_per_frame`, `pages` 3,
  `bank N`; `const … bank N`; topdown's bounds; `clear` hides fixed
  sprites; empty `update:`s not called; image loads from banked code fixed.
- **2026-12-01** — LANDFALL in Zeta, phase 4 (run.zt): Run, the road race
  on a second hardware scroller with generated rows; msxdsl's screens to
  the pixel along the recorded plan to GAME OVER (a split line in night
  steps, the first frames apart). Base's rover leads to Run, Run's beacon
  to the ending; Descent next. New in Zeta: two Scroller hardware, a
  road (`Scroller hardware(make_row, …)`), `tiles … bank N`, `Aim(…,
  bank N)`, sprite `overlap`; banked u16 tables fixed.
- **2026-12-01** — LANDFALL in Zeta, phase 5 (descent.zt): Descent, the
  vertical shooter in screen 8; LANDFALL is whole in Zeta, every phase
  msxdsl's screens to the pixel on LANDFALL's recorded runs. New in Zeta:
  `BitmapScroll` (L3), sprite figures and `sprite8`, `vdp.putc`, images
  and sprite groups across banks, the controls latched in the frame
  interrupt as msxdsl's, actors' helpers in their bank.
- **2026-12-01** — nettools 1.1 (not published): `sshd` forwards local
  ports, OpenSSH's `ssh -L` and `ssh -W` (direct-tcpip), to MyNOS itself
  by default, anywhere with `sshd -F` (mynos-c9g3.1, the first step of
  the display over the network, mynos-c9g3). Tested with OpenSSH on the
  host (tests/nettools/interop.sh) and in MyNOS (QEMU, i386: `ssh -W`
  and `ssh -L` to its httpd).
- **2026-12-01** — Published to mynos-packages (dd0dd36): nettools 1.1,
  built from 79288e3 (only its entry changed). The sockets' missing half
  close, which sshd's forwarding meets, is a bead now (mynos-3fk9).
- **2026-12-01** — Viewers of the screen (mynos-c9g3.2): display/1's
  `screen_open`, `changes`, `frame`, `inject_keys`, `inject_pointer`,
  `screen_close` (displayd, Display); the top bar says SHARED or REMOTE
  while one is open; `screenshot [-d S] [FILE]` writes the screen as a
  PNG. tests/viewer in lane c, passed on i386, x86-64 and AArch64
  (lane d's timed clicks failed with three suites at once, passed alone).
  Next: vncd (mynos-c9g3.3).
- **2026-12-01** — vncd (mynos-c9g3.3): the graphical session's screen
  over VNC (RFB 3.8) for this machine's clients, so from elsewhere
  through `ssh -L` (nettools 1.1's sshd); raw pixels in the client's
  format, keys as the keyboard types them (scan codes included), the
  pointer and the wheel; one client at a time, REMOTE in the top bar.
  tests/vnc/rfbtest.py in lane c, passed on i386, x86-64, AArch64
  (doc/decisions/remote-display.md, manual 10.16). Not yet: compression,
  VNC's password, the browser (mynos-c9g3.4).
- **2026-12-01** — vncd faster to point with (mynos-c9g3.6): only the
  16x16 tiles that differ from the client's copy travel (twenty pointer
  moves over a window: 174 KB, was 800 KB each), and the client draws
  the pointer (RFB's Cursor; display/1's `own_pointer`). Measured: QEMU's
  NE2000 about 0.75 MB/s, virtio 40 times that; sshd's cipher in
  bytecode about 1 MB/s.
- **2026-12-01** — MyNOS BASIC (mynos-pa14), phase 1: the language's
  meaning proposed in `doc/decisions/basic.md`, with 50-odd examples that
  are to become its tests (exact numbers and how they are printed,
  `APPROX`/`CLOSE`, comparisons, indices from one, lists and
  dictionaries as values, variables local to procedures with `GLOBAL`,
  jumps checked before `RUN`, Esc, how `ASK$` waits). Accepted by the
  owner the same day, its five open points as proposed (`basic`,
  coordinates from 0, values, `$` only text, 10 decimals cut). A
  manual in the style of the period's (tutorial and reference) at the
  end: mynos-pa14.5. Next: the machine, mynos-pa14.2. Work on the
  branch `basic` (worktree `mynos-worktrees/basic`).
- 2026-12-01: MyNOS BASIC's look, chosen by the owner
  (`doc/decisions/basic.md`, "The look"): the palette "Balanced" in
  `packages/basic/palette.txt`, white on night blue with a night-blue
  border and errors in orange; the 8×8 font, draft 2, thin with a
  slashed zero, in `packages/basic/font.txt` (109 characters); a
  blinking block cursor; the first screen. Both files are read when
  the BASIC starts, never compiled in. No code yet: mynos-pa14.2.
- 2026-12-01: MyNOS BASIC's interpreter (mynos-pa14.2.1, branch
  `basic`): `packages/basic` (exact numbers behind `Number`, values
  with lists and dictionaries copied on change, the parser, a compiler
  that checks every jump before `RUN`, Ready. with RUN, CONT, LIST,
  RENUM, SAVE, LOAD). `tests/basic/host.sh` builds it on the host (dev
  container) and runs the examples of `doc/decisions/basic.md` and
  `tests/basic/language.md`: 68 pass, the 2 of `ASK$` wait for phase 3.
  No window yet (mynos-pa14.2.2).
- 2026-12-01: MyNOS BASIC in a window (mynos-pa14.2.2, mynos-pa14.2.3,
  branch `basic`): `screen.ml` (256×192, text drawn into the pixels,
  logical lines), `window.ml` (the scale and the border, the C64's
  screen editor, EDIT for the whole page, CLS LOCATE COLOR BORDER PSET
  PRESET LINE RECT CIRCLE PAINT POINT INKEY$ WAIT), `sound_play.ml`
  (PLAY's MML, SOUND, BEEP in the background, a thread on soundd),
  `basic_main.ml` (`basic`, `basic FILE`, `-e`, `-p`, `--test`). Tried in
  QEMU (i386): the first screen, a program typed and run, graphics,
  errors in orange, Esc. Lane g runs `basic --test` on the examples
  inside MyNOS: 68 pass. The machine's choices are in
  `doc/decisions/basic.md`, "The machine", to be confirmed by the owner.
- 2026-12-01: MyNOS BASIC measured on i386 in QEMU
  (`tests/basic/measure.bas`): at the quota of 10 000 digits the
  longest operations take 55 ms emulated, 12 ms with KVM, within Esc's
  tenth of a second; the Pi 400 is still to be measured. EDIT no longer
  loses keys typed fast; F5 runs from it. `TIMER` added.
- 2026-12-01: MyNOS BASIC, phase 2 done (mynos-pa14.2): the owner
  confirmed the machine's choices ("The machine" in
  `doc/decisions/basic.md`) and gave the go-ahead to merge `basic` into
  `main`; the full i386 suite passed on it. Left: the Pi 400's measure
  (mynos-pa14.2.5); next, the full-screen start (mynos-pa14.6) and the
  manual (mynos-pa14.5).
- **2026-12-01** — The screen in a browser (mynos-c9g3.4): httpd's
  `/screen`, a page with an RFB client of its own over a WebSocket
  (`/screen/ws`) that httpd joins to vncd; for QEMU's host, `httpd -w`,
  and 127.0.0.1 (ssh -L). Checked by rfbtest's ws mode (lane c) and in
  headless Chrome. vncd: a new client takes the place of the one before.
- 2026-12-01: MyNOS BASIC merged into `main` (032c6bc, a fast-forward;
  suites passed on i386, x86_64, AArch64). Its manual (mynos-pa14.5,
  `doc/basic`): a tutorial in ten chapters, the reference of statements,
  functions and operators, five appendices; in the package as
  `/disk/pkg/basic/manual`. Its examples are tests (81), run by
  `tests/basic/host.sh` and by lane g (`basic --test` takes
  directories); an example without output must at least compile.
- 2026-12-01: a window on the whole screen (mynos-pa14.6): display/1's
  request 23, `fullscreen` (`Display.fullscreen`): no desktop, top bar
  or frame, keys and mouse to the window, SHARED/REMOTE still shown in
  the top right corner; tests/viewer checks it (lane c). MyNOS BASIC
  uses it: `basic --full` (the session started if it is not, ended at
  `SYSTEM`), `basic --boot on` (a service of the package: MyNOS starts
  straight to Ready.). Tried in QEMU (i386): full screen, SYSTEM back to
  the text console, a boot straight to BASIC.
- **2026-12-01** — Typed IPC between machines proposed
  (`doc/decisions/remote-ipc.md`, mynos-3vfk): a bridge in user space,
  `ipcd`, exporting chosen services and importing proxy names
  (`MACHINE/SERVICE`); over SSH first, WireGuard (mynos-o6qh) and a
  tailnet (mynos-ihkx) later. Phase 1 waits for the owner's reading.
- 2026-12-01: MyNOS BASIC's start at boot fixed: as a package's
  service (the first way) BASIC got no keys, the shell reading at its
  prompt took them (found by the owner). Now `basic --boot on` writes
  `/disk/autostart`, which the first sh of a boot (init's child, in the
  boot's first minute) runs as if typed, for 30 s from its first prompt
  while no key is pressed: BASIC in the shell's foreground has the keys.
  Tried in QEMU with keys typed after the boot.
- 2026-12-01: MyNOS BASIC, phase 3 (mynos-pa14.3, branch `basic`): the
  owner chose TRY … CATCH, NULL as a value, the network allowed host by
  host at first use, 100 questions and 200 000 tokens a session. Done:
  `TRY`/`CATCH`/`ERR$`/`ERL`/`RAISE`, `NULL`, `ASK$` (llmd, a thread, the
  waiting sign, Esc, limits, `LIMIT`), the run's record and `REPLAY`,
  `LISTING`, `EXPLAIN`, `HTTP$` (permissions, `--allow` for -e/-p),
  `LOAD`/`RUN "http://…"` (listed first), `SERVICES`, `DESCRIBE`, `CALL`
  (Tools, confirmation for what is not safe), `TRACE ON`/`OFF` (the
  recorder, the calls nested, /disk/basic/trace.trc), limits on texts
  and structures. Semantics in `doc/decisions/basic.md` ("Phase 3"),
  manual chapter 11; tried in QEMU (ASK$ on the fake provider, HTTP$
  with its question, TRACE, CALL, TRY on a 404); lane g runs ASK$ and
  HTTP$ for real.
- 2026-12-01: displayd tells the session's end (stop, wait_session) only
  once its keys' thread has given the console back: told before, sh's
  prompt was put back in line mode and Tab did nothing (found by the
  owner after `basic --full` and `SYSTEM`; reproduced five times in five
  in QEMU, then completed five in five with the fix). MyNOS BASIC's
  first screen on the whole screen says `SYSTEM returns to MyNOS's
  shell` (the owner's).
- **2026-12-01** — Zeta for MyNOS alone (mynos-3rsx.24, .25, .26):
  build-time `fn` with `csv` records, `sorted`, Python's `round`
  (LANDFALL's course and waves computed in run.zt and descent.zt, the
  host's Python generators gone, the tables byte for byte the same); a
  namespace per file (a name in two files is each one's, `FILE.NAME`
  from elsewhere: LANDFALL's 88 prefixes gone); `bank auto` on procs,
  actors, scenes and const tables (MegaROM; a measuring build, then the
  groups joined by their calls and packed), and a table of bank N read
  from another bank is now an error. The bank checks apply once the
  jumps are short. Zeta suite: 139 ok. LANDFALL keeps its banks by hand
  until bank auto passes its recorded runs; the limits (128K, objects,
  tiles, the audio bank) are mynos-3rsx.27.
- **2026-12-01** — Zeta: LANDFALL all `bank auto` (but its objects and
  tiles), msxdsl's screens to the pixel on every phase's recorded run;
  calls from the code of every frame weigh more in the placement (80
  trampolines, 79 by hand). The hud library (mynos-3rsx.23): `BitmapHud`
  and `HudLayer` objects, msxdsl's classes, used by Descent and Run in
  place of their hand-written HUDs. Zeta suite: 139 ok.
- **2026-12-01** — Typed IPC between machines decided
  (`doc/decisions/remote-ipc.md`, mynos-3vfk.1): the owner answered its
  four open points. Machines found by a signed UDP broadcast, trusted
  only by `ipc trust` and a code shown on both (phase 1b, mynos-3vfk.5);
  the top bar says `IPC` when this machine's services are called from
  elsewhere; `ipcd` started by hand for now; rules beyond `safe` (fs/1's
  `open` for reading) built into the bridge. Phase 1 (mynos-3vfk.2) next.
- **2026-12-01** — Typed IPC between machines, phase 1 (mynos-3vfk.2):
  `ipcd` and `ipc` in the package nettools (1.2, not published). A
  machine exports chosen services (`/disk/ipc/exports`, full or
  read-only: the requests marked safe, fs/1's open for reading); another
  imports them as proxy names (`pi400/fatfs`) and its programs call them
  unchanged, over one SSH connection per machine (a channel forwarded by
  sshd to the other's ipcd, which takes links from 127.0.0.1 only). The
  registry's names: 63 bytes (were 20). display/1's `remote_calls` (case
  25): IPC in the top bar while another machine calls. Checked by lane
  b's `sec_ipc` (`tests/ipc`: a machine importing its own fatfs through
  its sshd) and by hand with two QEMU, one of them stopped. Manual 9.10,
  10.2; `doc/decisions/remote-ipc.md`, "Phase 1, as built". Next: 1b,
  finding machines by broadcast (mynos-3vfk.5).
- **2026-12-01** — Boot to Shell (tests/zeta/games/mynos, mynos-3rsx.28):
  a platform game about MyNOS in Zeta, one source for MSX1, MSX2, ZX 48K
  and 128K, written to learn Zeta from (a file a topic, every construct
  commented, a README). Fixed on the way: a screen's `enter:` was
  ignored. Five forms LIBRARY documents and zt refuses: mynos-3rsx.29.
- **2026-12-02** — Typed IPC between machines, phase 1b (mynos-3vfk.5):
  machines found by themselves and paired. An ipcd that exports announces
  its machine on the local network (a signed UDP broadcast: its name and
  sshd's host key); `ipc peers` lists it as new; `ipc trust NAME` on both
  machines shows a code made from the two keys and, on yes, writes each
  key into the other's `/disk/ipc/peers`. sshd's new user `ipc` (those
  keys only; no shell, no files, only a channel to ipcd); an optional
  group (`/disk/ipc/group`, an HMAC). Tests: `tests/nettools/disctest.ml`
  on the host, lane h's `sec_ipc_pair` (two MyNOS on one QEMU segment;
  `tools/run-qemu.sh` NETDEV and MAC, `tools/net-peer.py dhcp`). Manual
  9.10. Next: phase 2, windows of another machine (mynos-3vfk.3).
- **2026-12-02** — Typed IPC between machines, phase 2 (mynos-3vfk.3):
  a program's windows on another machine's screen. `MYNOS_DISPLAY`
  (X11's DISPLAY) names the display, `pi400/display` through ipcd; such
  a window's pixels go by value: display/1's `attach_copy`, `put`,
  `resize_copy` (26-28), and `Display.damage` sends only the 16 x 16
  tiles that changed. The bridge carries them unchanged (not translated
  in ipcd as first planned: it would have needed a runtime primitive that
  packages built for 1.0.1 cannot use). Export mode `windows` for display
  (no viewers, no session). ipcd closes a remote program's windows when
  it ends or its machine goes. Lane h's `sec_ipc_pair` checks it
  (`tests/ipc/wintest.ml`). Manual 9.10, appendix E.
- **2026-12-02** — Guides, `doc/guides/` (the owner's decision): one
  result each, step by step, pointing to the manual for the details. The
  first: `remote-ipc.md`, using one MyNOS from another (names, exports,
  pairing with the code, a Pi's files from the PC, the PC's mines on the
  Pi's screen, two MyNOS in QEMU on one segment), with two screenshots
  made from the same two-machine setup as lane h's `sec_ipc_pair`, which
  runs its steps (mynos-3vfk.6). Manual 9.10 points to it.
- **2026-12-02** — Zeta's code faster on the hot paths (mynos-3rsx.30,
  found by mynos-3rsx.22): comparisons with 0 test the flags, constants
  folded before the code is made, constant indices as constant
  addresses, an `or a` after and/or/xor gone, BitmapWorld's flags_at and
  span_v/span_h in assembly. LANDFALL's Base: 26.6 → 23.9 kT a frame
  (msxdsl's 21.9); the frame it lost after the control room's switch is
  back, and the terminal and both switches are msxdsl's to the pixel.
  run_rom's PROFASM profiles a MegaROM's banks apart. Zeta suite 151 ok.
- **2026-12-02** — MyNOS BASIC, phase 4 decided (mynos-pa14.4,
  `doc/decisions/basic.md`, "Phase 4"): messages as the one way to talk,
  between tasks (`SPAWN` on OCaml's domains) and between two machines
  (`LINK`, TCP 6502, for two Pi 400s), with `SEND`/`RECEIVE`; the
  debugger with `BREAK`, `STEP`, `STEP BACK` (an undo record of 10 000
  statements, what left the machine not undone and said); `SHARE`
  publishes a program through httpd, as on a BBS, `DIR "http://…"`
  lists another machine's. Order .4.1-.4.4; richer sound, another
  `SCREEN`, an 8-bit mode out (mynos-pa14.7-.9). The examples are marked
  `<!-- test: not yet -->` (counted, not run) until made. No code yet.
- **2026-12-02** — MyNOS BASIC, two requests of the owner's: the font
  has the Italian keyboard's letters and signs (`è é ì ò ù À È É Ì Ò Ù
  ç ° £ § €`, 125 characters; they were drawn as `?`), and Insert at
  `Ready.` is the MSX's insert mode (the cursor's lower half; typing
  pushes the line right; Enter or an arrow ends it), no longer a space
  opened. Tutorial chapter 1, appendix B and the decision updated.
- **2026-12-02** — MyNOS BASIC: the MSX's sound added to phase 4 by the
  owner (mynos-pa14.7, now 4.5; `doc/decisions/basic.md`, "Sound"):
  `PLAY a$, b$, c$`, `PLAY(n)`, the envelopes `S` and `M`, noise `X` and
  `Y` (ours), on packages/retro's AY-3-8910. No code yet.
- **2026-12-02** — MyNOS BASIC: the screen added to phase 4 by the owner
  (mynos-pa14.8, now 4.6; `doc/decisions/basic.md`, "The screen"):
  `SCREEN 2` (512×384, 64×48 characters, 256 colours, `PALETTE`,
  `XSIZE`/`YSIZE`), sprites as the MSX's (`SPRITE`, `PUT SPRITE`,
  `HIT`), `FRAME`. No code yet.
- **2026-12-02** — MyNOS BASIC's debugger (mynos-pa14.4.1): `BREAK`,
  `STEP [n]`, `STEP BACK [n]`. A run counts the statements it starts
  (the compiler marks them, a statement's bytes kept for `In 40: PRINT
  x`) and keeps a journal of what came from outside (INPUT, INKEY$,
  TIMER, the answers of ASK$/HTTP$/CALL, permissions, seeds, the stops at
  Ready. with what was typed there and the screen as left); going back
  runs the program again to the statement wanted, from the journal. A
  line typed at a stop in a procedure now sees its locals. Host tests:
  183 examples (the debugger's in the decision, the tutorial, the
  reference, tests/basic/language.md).
- **2026-12-02** — MyNOS BASIC's debugger tried in its window (QEMU,
  i386): BREAK, STEP, STEP BACK, CONT as in the tests; a stop's screen is
  now the one at its last `Ready.`, not after the line that left it
  (mynos-pa14.4.1 closed). `LINK` is for any two MyNOS machines (the
  owner): tried first on two QEMUs on one host. The suites on 9de92fe
  (basic with main f2f45d4): i386 all ok but the 5 ariadne checks (64-bit
  only), x86_64 237 ok, AArch64 247 ok. main not moved: phase 4 first
  (the owner).
- **2026-12-02** — MyNOS BASIC's tasks (mynos-pa14.4.2): `SPAWN`,
  `SEND`, `RECEIVE`, `TASK`, `PARENT`, each task an OCaml domain with
  its own machine (the program compiled again for it); the window's
  host under one lock, let go while it waits; a task's Break or error
  shown by the program with its number. Tutorial chapter 7, the
  reference, the errors, the decision updated; host tests: 198 examples.
- **2026-12-02** — MyNOS BASIC's `LINK` (mynos-pa14.4.3): `other =
  LINK` waits on TCP 6502, `LINK("address")` reaches it; `SEND`/`RECEIVE`
  as with tasks; numbers exact on the wire (JSON, fractions as `10/3`);
  `Link lost` when the other ends. Any two MyNOS machines (the owner);
  the examples' tests link two tasks through a network of their own.
  Chapter 11, the reference, the errors updated; host tests: 203
  examples. Tried in two QEMUs: see the next line.
- **2026-12-02** — MyNOS BASIC's `SHARE` (mynos-pa14.4.4): `SHARE
  "name"` publishes the program through httpd (`/disk/web/basic`,
  `index.json`), `SHARE` lists, `SHARE OFF` takes back; `DIR
  "http://host"` lists another machine's. Chapter 11, the reference, the
  errors updated; host tests: 204 examples.
- **2026-12-02** — MyNOS BASIC's sound on the AY-3-8910 (mynos-pa14.7):
  `PLAY a$, b$, c$` (three voices, started together), `PLAY(n)`,
  envelopes `S`/`M`, noise `X`/`Y`; `mml.ml` checks the music
  everywhere. Chapter 9, the reference updated; host tests: 209
  examples. Heard in QEMU: see below.
- **2026-12-02** — MyNOS BASIC's screen (mynos-pa14.8): `SCREEN 2`
  (512×384, 64×48 characters, 256 colours), `PALETTE`, `XSIZE`/`YSIZE`,
  sprites (`SPRITE`, `PUT SPRITE`, `HIT`), `FRAME`; the drawing
  statements now in `screen.ml`, so the examples' tests have a screen.
  Chapter 8, the reference, appendices A and C updated; host tests: 220
  examples, none left "not yet": phase 4's parts are all made.
- **2026-12-02** — Phase 4 tried in QEMU: LINK between two QEMUs (one
  segment, net-peer's DHCP), SHARE/DIR/LOAD from one to the other, the
  chip's music recorded (in time with KVM; about three times too slow
  without it: the chip in bytecode), SCREEN 2 and sprites in
  screenshots. `basic -p` now flushes its output at each line.
- **2026-12-02** — MyNOS BASIC's manual: the new chapters' examples
  all tests with their output (the owner's request), as the old
  manuals': drawings checked with `POINT` on the examples' screen (the
  machine's font and palette), `LINK` with `echo.test`, `SHARE` in a
  session; host tests: 224 examples.
- **2026-12-02** — `main` moved to MyNOS BASIC's phase 4 (f38b25a, a
  fast-forward from 7147304, the owner's go; mynos-pa14.4 closed). The
  suites: i386 all ok but Ariadne's 5 (64-bit only; the sound check
  passed at its second run); x86_64 and AArch64 ok once the examples'
  SHARE directory was fixed for MyNOS's /tmp; inside MyNOS 225 (i386)
  and 231 (64-bit) examples pass.
- **2026-12-02** — MyNOS BASIC's manual (mynos-pa14.5, the owner's six
  points): keys in the examples' transcripts and a fixed `RND` seed in
  the tests (chapter 10's games tested); `HELP` at `Ready.` from the
  manual's own reference; chapter 12 "A game for two" (Duel over LINK,
  tested against echo.test), the reference now chapters 13 to 15. Host
  tests: 227 examples.
- **2026-12-02** — MyNOS BASIC's manual: appendix D brought to phase 4
  (the MSX's ways, written here), the reference read against the
  interpreter (alphabetical, `ENDIF`, appendix A's 77 messages), and
  appendix F, the index, made by `tools/basic-index.py` and checked by
  the suite. Host tests: 228 examples.
- **2026-12-02** — Published to mynos-packages (cc75a94): basic 1.0, its
  first publication (phases 1 to 4, the manual, HELP), built from
  6c4ab9d. Only basic's entry and files added (index.json, index-2.json,
  docs/basic.md, its archive); the previous generation's archives left
  as they were. Lane g passed on i386, x86_64 and AArch64 before.
- **2026-12-02** — `main` moved up to `next` (the owner's decision; a
  fast-forward from 567e0fe): Alessandro's work since 2026-11-28 (159
  commits) and remote IPC, phases 1, 1b and 2 with its guide, are now in
  `main`. The suites before the move: the remote IPC checks (ipctest,
  ipcpair, ipcwin) ok on i386, x86_64 and AArch64; gui and files failed
  only under the load of all lanes at once and pass when their lane runs
  alone; on i386 the ariadne checks fail (ariadne is 64-bit only, but
  the i386 suite expects it installed).
- **2026-12-02** — Two small fixes to remote IPC: display/1's summary
  names the windows copied from another machine as well as the shared
  ones; `ipcd`'s first run says it made this machine's key (also sshd's
  host key) instead of a line from `sshd`. Lanes b, d and h ok (i386).
- **2026-12-02** — A half close (mynos-3fk9): net/1's `shutdown` (case
  16, lwIP's `altcp_shutdown`), `Net.Shutdown`, and `shutdown(SHUT_WR)`
  in libmynos's sockets (a write after it: `EPIPE`). sshd passes the
  client's EOF of a forwarded channel (`ssh -W`, `-L`) to the server
  (nothing on an older netd). netd gives the pcb back to lwIP once both
  sides have ended (JOURNAL). Lane e's checks (`net_test.ml`,
  `sockets.c`) ok on i386, x86_64 and AArch64. Manual 14.2, 19.1,
  appendix E.
- **2026-12-02** — A fixed address (netd): `/disk/address`, one line
  `ADDRESS/BITS [GATEWAY [DNS]]`, in place of DHCP, read every 2 s and
  at start (manual 9.2); a network without a DHCP server, as two MyNOS
  on one QEMU segment. nettools 1.3: ipcd goes to the address a trusted
  machine is heard at now (a new lease), not the one written at pairing
  (JOURNAL-next). The guide's QEMU section uses only `run-demo.sh` and
  `/disk/address`; lane h too, in place of `tools/net-peer.py dhcp`.
- **2026-12-02** — Published to mynos-packages: nettools 1.2 (c0e6f01,
  from 1db2493: ipcd and ipc, the half close in sshd), then 1.3
  (dc15b80, from 7a7db47: the address a machine is heard at). Only
  nettools' entry changed. Lanes e and h passed on i386, x86_64 and
  AArch64 before; the guide's steps tried by hand on two QEMUs with
  nettools from GitHub. Windowed packages built before today ignore
  MYNOS_DISPLAY (mynos-tj30).
- **2026-12-02** — `main` moved up to `next` again (b7e0e6b, the owner's
  go): remote IPC's fixed addresses and nettools 1.3, the half close,
  MyNOS BASIC's phase 4. Suites: every failure of the full run passed
  in its lane alone, but i386's sound check (`no [500, 620] Hz`), which
  fails on `main` without `next`'s changes too (mynos-basic saw it on
  f38b25a), intermittently. The packages with windows rebuilt from it
  and published (mynos-packages 09c6c11, mynos-tj30): 22, same versions,
  sources unchanged, so that their Display reads MYNOS_DISPLAY; zeta
  left out (Apps).
- **2026-12-02** — A window's zoom (mynos-1jx1): each pixel 2 x 2 to
  4 x 4 on the screen, from the title's button or Ctrl-Alt-Page Up/Down,
  in displayd (no GPU, no change of protocol, every program, old
  packages too); the whole screen entered zoomed shows the window by the
  largest whole factor that fits. consoled sends Ctrl-Alt-Page Up/Down.
  A row zoomed once and copied, a rectangle inside a window drawn from
  that window up: GavML at 2x 12% of the processor for displayd (7% at
  1x; over 20% before). tests/viewer checks it (lane c); lanes c, d and
  i passed on i386, x86_64 and AArch64. Manual 10.4, appendix E.
- **2026-12-02** — `main` moved up to `next` (5f19540, the owner's go):
  displayd's zoom, BASIC's manual. Suites: i386 all passed (234); on
  x86_64 and AArch64 the failures of the full run passed in their lanes
  alone, but for the BASIC index check, which failed because the 64-bit
  trees kept files no longer tracked (BASIC's renamed chapters):
  build-x86_64.sh and build-aarch64.sh now take them away.
- **2026-12-02** — The clipboard through VNC (mynos-c1xi): vncd joins
  the client's clipboard and MyNOS's (clipboard/1) both ways; the page
  /screen gives the computer's on Ctrl+V and takes MyNOS's (the
  browser's clipboard API). Latin-1 to VNC clients, UTF-8 from the page.
  rfbtest checks it (lane c, all three passed); the page by hand.
  Manual 10.16.
- **2026-12-02** — MyNOS BASIC pastes: Ctrl-V at Ready. types the
  clipboard line by line (a listing goes in), in EDIT inserts it
  (JOURNAL-apps). BASIC's host tests passed (228); tried in QEMU.
- **2026-12-02** — basic 1.0 built again and published (mynos-packages
  9ee1ec3, from 17fe9df, the owner's go): Ctrl-V pastes. Only its entry
  changed; its sources differ from the first publication (6c4ab9d) by
  that alone. `pkg upgrade` takes it (the same version built again).
- **2026-12-02** — MyNOS's disk is 256 MB (mynos-5x1i, the owner's):
  system/Makefile's DISK_MB, so the release's clean disk too; a sparse
  file. A disk made before keeps its 64 MB: `tools/grow-disk.sh` makes
  a larger one with the same files (manual 5.6). Room for /disk/ocaml
  on x86-64 (mynos-p47q).
- **2026-12-02** — `main` moved up to `next` (024c634, the owner's go):
  the clipboard through VNC, BASIC's Ctrl-V, the 256 MB disk; lanes c
  and g passed on the three before. basic republished from it
  (mynos-packages 2f75db1): Ctrl-V and chapter 1's full-screen
  greeting (mynos-basic's).
- **2026-12-02** — ocamlopt inside MyNOS on x86-64 too (mynos-p47q, the
  owner's option A): the dev-x86_64 container has a native OCaml for
  musl (MYNOS_OCAMLOPT: the x86-64 tree's native libraries);
  `ARCH=x86_64 tools/build-toolchain-mynos.sh` (32 MB) and
  `tools/toolchain-to-disk.sh`; `pkg optimize` there. Tried in QEMU:
  hello 36 times as fast as bytecode, bench's cpu 73 to 497
  (JOURNAL-next, doc/decisions/ocaml-native.md). Not in the suites.
- **2026-12-02** — `main` moved up to `next` (the owner's go): the
  x86-64 toolchain inside MyNOS. Suites: every failure of the full run
  (gui, files, trace, sound, and on x86-64 the browser's checks, whose
  `pkg` lost its first key under the load) passed in its lane alone.
- **2026-12-02** — The Services window: its list of services scrolls
  (the wheel, its bar); with many (a studio's, packages') it went over
  the words below it (the owner's screenshot).
- **2026-12-02** — MyNOS Studio: the Output pane scrolls (the wheel, its
  bar), all of a program's output there, at its end when more comes; it
  showed only the last rows that fitted (the owner's screenshot). Lane
  i passed (i386). The package not published again yet.
- **2026-12-02** — `main` moved up to `next` (the owner's go): Services'
  list and Studio's Output scroll, Studio's Output at its end when more
  comes, Gui.scroll's end measured with the new content. Lanes d and i
  passed on i386, x86_64 and AArch64. studio published again from it.
- **2026-12-02** — LANDFALL in Zeta checked beyond the recorded runs
  (mynos-3rsx.22, closed): Base's terminal and switches (pokes and held
  keys) and Run's beacon and ending (the lives and the night's clock held,
  the throttle after the recording) are msxdsl's to the pixel. Run lost a
  frame at its heaviest moment: the placement now counts calls into a
  scroller's runtime (Vehicle, Cell, row_at join the road's bank),
  HudLayer.score converts in assembly, the generator drops a reload of A
  from a cell A holds. Zeta suite 151 ok. Left, minor: a one-line jitter
  at a screen split in a few single frames (Run, Caves).
- **2026-12-02** — Zeta's Scroller cells (mynos-3rsx.18, closed): the
  128K's second screen on axis x too (hscroll.zt: a fill frame 13.8 kT,
  the swap's 50.4 kT, no frame lasting two any more); `bank N` on a
  scroller is the MSX MegaROM's and ignored on the Spectrum, so one source
  builds for both (scrollbank.zt). Zeta suite 154 ok.
- **2026-12-02** — Zeta's bank auto on the library's objects (Aim,
  BitmapWorld, BitmapScroll, BitmapHud, HudLayer, Scroller) and on tiles;
  on the 128K (code in banks 1, 3, 4, 6, 7) and the 48K (the program's
  memory) too (mynos-3rsx.27). Each bank's whole text is now scanned for
  the tables it names. LANDFALL names no bank, msxdsl's screens on every
  check. The comparisons' run_rom takes PNGS (a picture at many frames
  in one run). Left in mynos-3rsx.27: the audio bank.
- **2026-12-02** — Zeta's audio bank: `bank auto` on the songs and
  effects puts their data in one bank (MSX MegaROM; the 128K at 0xC000).
  The players stay out of the window, behind `za_` wrappers. LANDFALL's
  sound is in bank 7, the PSG the same register for register. The
  interrupt now writes rv_bank; the 128K's rv_bank starts at 0.
  mynos-3rsx.27 done.
- **2026-12-02** — Zeta (mynos-3rsx.29): `counter a, b`, `extra life
  every N [max M] [sound S]`, a screen's `after N or BUTTON after M`,
  `level.start(rx, ry)` built (tests/zeta/games/rules.zt; Boot to Shell
  uses two). LIBRARY marks "not yet" what zt does not build: `best`,
  `lose life`, the BCD score, `lives … max/after`, `level.enter`,
  `go_edge`, `exit_edge`, `go`; the full audit is mynos-3rsx.31.
- **2026-12-02** — LANDFALL (Zeta) whole-game video in openMSX: the same
  play as msxdsl's, event for event, 26,200 points. It found two Zeta
  bugs, both fixed: `hit` compared modulo 2^16 where msxdsl's aabb wraps
  at 256 (a target across the top edge could not be hit); `go` left the
  emptied pools' fixed sprites on the screen.
- **2026-12-02** — Zeta's LIBRARY audited form by form (mynos-3rsx.31):
  about 320 of 580 forms built. LIBRARY now marks the rest **Not yet**
  (189), **zt today:** (54) or **Built so far:** (18), and the wrong
  marks are fixed. zt says "not yet" for the options it used to ignore.
  The missing subsystems are mynos-3rsx.32 to .45.
- **2026-12-02** — Zeta's SPEC audited form by form (mynos-3rsx.46):
  101 **Not yet**, 74 **zt today:**, 22 **Built so far:**. GUIDE brought
  up to date. More silently ignored forms are now errors. Real bugs
  found, for 0.6: mynos-3rsx.47. The 0.6 epic: mynos-3rsx.51.
- **2026-12-03** — zeta 0.5 prepared: the package's version, description
  and README (MegaROM, bank auto, the audio bank, the MSX2's own; SPEC
  and LIBRARY checked form by form). Boot to Shell joins the examples
  (examples/mynos); its README and header name `zt test`.
- **2026-12-03** — zeta 0.5 tried in MyNOS before publishing (QEMU,
  i386 and x86-64, the packages built locally): two faults of `zt test`'s
  harness, not of the games, fixed. The Spectrum's "?" cells are now
  read as blanks, as tests/zeta/run_zx.ml reads them (Boot to Shell's zx
  scenarios). The MSX2's offset is now measured from the cartridge's
  INIT, as run_rom.ml measures it (Robotron's MSX2 scenarios ran 1779
  frames early). Then every example's scenarios passed: Boot to Shell
  12, Robotron 12, Castle 14, Rooms 4, twin, controls and the small
  ones.
- **2026-12-03** — retro merged into main (d482d14, then 49bd196 and
  0548061 with the two zt test fixes); build-all passed. The merge
  touches only packages/zeta, tests/zeta and doc, so run-tests.sh was
  not run. zeta 0.5 published from main 0548061 (mynos-packages
  adbf3e1): only its index entry replaced, bytecode only. Its natives
  are mynos-3rsx.52.
- **2026-12-03** — The `browser` package removed (mynos-quc4, owner's
  decision): it was a first quick attempt, and Ariadne, the browser
  being developed (`origin/browser`, `doc/decisions/browser.md`),
  replaces it. `packages/browser` and its check in the seventh boot are
  gone, and so is its entry in mynos-packages (index.json, index-2.json,
  README, docs, archive). There is no browser in the index until
  Ariadne is published. `pkg` leaves an installed copy where it is.
- **2026-12-03** — MyNOS BASIC's manual moved into its package: `doc/basic`
  is now `packages/basic/doc` (the owner's decision, mynos-mdj1: a
  package's documentation in the package, as Zeta's). Installed as
  before in `/disk/pkg/basic/manual`; the package's manual is identical
  to the published one (no republication). Host tests: 228 examples;
  the index check passes.
- **2026-12-03** — Licences (mynos-d0ga, doc/decisions/licenses.md, the
  owner's decision with Alessandro's and Tommaso's consent). The system
  stays GPL-2.0-or-later, with a note in the new `COPYING`: a program
  that uses MyNOS through its system calls and IPC is not a derived
  work. The libraries that go inside programs (`mynos-lib`,
  `mynos-runtime`, `graphics`) are LGPL-2.1 with OCaml's static linking
  exception (`mynos-lib/COPYING.LIB`, the headers). The applications
  (`packages/`, `ariadne/`, Zeta's examples) are MIT (`packages/LICENSE`),
  except gavml (GPL, from GAV) and the third parties' packages. The
  documentation is CC BY 4.0, its examples MIT (`doc/LICENSE`).
  `pkg-build.sh` puts the licence's text in an archive that has none;
  `make-release.sh` ships the four. The bytecode packages were built
  again from main and republished with their licences.
- **2026-12-03** — Zeta 0.6 begun (epic mynos-3rsx.51) with the bugs of
  the SPEC audit (mynos-3rsx.47). `i16(f)`/`u16(f)` round a fix down.
  `hz` in a constant expression is computed by the build with whole
  numbers, as a `const` (the owner's choice: 100 on the MSX, not 1). A
  vocabulary actor's scripts run (after its steps, SPEC §A7). The
  implicit drawing is for an actor without an update written by hand
  (the owner's choice, D54 rewritten: LANDFALL's `update: pass` actors
  stay the scene's). PT3 plays on the 128K. New tests: core.zt and
  pt3zx.zt (`# expect sound: yes`, run_zx's SOUND). tests/zeta: all
  ok; of the 103 images only vocab2's changed (its Rock now drawn).
- **2026-12-03** — Zeta 0.6, the screens and the rules' flow (LIBRARY
  L19, L20; mynos-3rsx.35, .36).
  - Screens: the frame's order (blinks, numbers, on, then the timers),
    the first `go` closing the frame; `number` drawn again when its
    value changes; `blink` every 32; `every N [while C]`; drawn with the
    MSX's display off.
  - Rules: `best NAME [= V]`; `lives n [max m] out S [after k]`;
    `lose life` (a controller's hurt is one); `over` and a scene's
    `on over:`; `counter … max m` (counters saturate);
    `safe n blink b`; `new game` forgets the worlds.
  - Flow: `flow A -> B -> … [-> A]` with `done` (the first scene is the
    flow's; closing the ring keeps the record).
  - Left to the ports: picture, palette/fade, coloured text, `on key`,
    `skip key`, `keep actors`, the BCD score.
  - New tests: screens.zt, flow.zt. tests/zeta: 171 ok.
- **2026-12-03** — Zeta 0.6, the tools (mynos-3rsx.50, the owner's
  choices).
  - `zt build --debug`: `log` is built only with it (zt run, test,
    profile and tests/zeta build with it).
  - `zt build --tap`: a tape for the 48K or the 128K, loaded by the ROM
    as on a real machine; the 128K's banks are paged in by its loader.
  - `--report` prints the files in their order of declaration, now the
    SPEC's: the root, its folder, then the `use` folders.
  - The static cost estimate is dropped, into the new
    packages/zeta/doc/IDEAS.md (the annex of the forms no game needed).
  - tests/zeta: 173 ok, the two tapes among them.
- **2026-12-03** — Zeta 0.6, msxdsl's arcade kit in the vocabulary
  (mynos-3rsx.51.2; the owner: general forms, not a copy of the ROM).
  - New in LIBRARY: `formation F of A grid (c, r) step (dx, dy)` (a grid
    that marches together: `march … within a..b every slow..fast`,
    `each`, `emits`, `on step:`, `on empty:`, `F.start`, `F.count`,
    `F.bottom`), and the actors' `emits` (every E or chance 1 in N).
  - Built: `cells T size (w, h)` (D68: actors drawn with tiles, which
    move), the `draw [options]` line (D54), the `ship` controller (L14)
    with `fire … dir … on B`, `score E`, `on hurt:`, `music tempo d`,
    the `hud` of a game without a world (drawn in the scenes, updated
    in the keep screens) with `"TEXT" at c`.
  - `A.count` and `A.count == 0` use runtime loops (zt_count, zt_any:
    ~40 T a slot, they were ~90): every game.
  - tests/zeta/games/arcade.zt (the port, also a package example) and
    formation.zt: MSX1 16.6 kT a frame on average, 33.9 at worst
    (msxdsl's kit 13 and 41); ZX 48K ~30 kT, a frame at 64-70 kT now and
    then (the beeper). tests/zeta: 183 ok.
- **2026-12-03** — BASIC's manual is CC BY 4.0, as MyNOS's documentation
  (the owner's, to keep the documentation uniform): moved into its
  package (`packages/basic/doc`), it had fallen under `packages/LICENSE`'s
  MIT. `packages/basic/doc/LICENSE` (CC BY 4.0, its examples also MIT)
  goes into the package as `manual/LICENSE`; the spec's `LICENSE`, the
  package's README, `packages/LICENSE`, `COPYING` and
  `doc/decisions/licenses.md` say so. BASIC itself stays MIT. Published
  again (mynos-packages b5265a1, basic 1.0 with `manual/LICENSE`).
- **2026-12-03** — A path inside a file service may be 255 characters
  long, not 63 (mynos-qm03): `FS_NAMEMAX` 256 in libmynos, the RAM
  disk's entries keep their 64 bytes (`FILENAMEMAXLEN`), tmpfs's names
  up to 255; the FAT test checks a path of 178 characters, also as the
  current directory. The manual (7.5, 18, appendix E) says so.
- **2026-12-03** — `htop` in utils 1.3 (mynos-4gj0): `top` in a whole
  screen (bars, a table that scrolls, sorts, the tree, search, filter,
  end a process), on the console, in a terminal and through ssh; `top`
  and `htop` share `Procs`, and `top`'s load now counts all the
  processors (it said 0% busy on four, JOURNAL-apps). Published
  (mynos-packages 27a3427, utils 1.3 from 4ea9567).
- **2026-12-03** — Zeta 0.6, the racer port begun (mynos-3rsx.51.3; the
  owner: every machine, zx48 included; all the forms first). The `Road`
  of LIBRARY L8 on every machine: on the MSX1 and the Spectrums the cell
  scroller with its rows made by the game's proc into a RAM ring;
  `R.push(v)`, `R.pushed`, `R.row_at(y)`, `R.row_y(t)`, the actors that
  `scrolls with R` carried; tiles' `flags {name: solid | rough}`
  (tests/zeta/games/road.zt). Fixed: a road's sheet loaded with the
  length of its own tables (the copy wiped the font and the name tables).
- **2026-12-03** — Zeta 0.6, the racer port (mynos-3rsx.51.3): the
  `racer` controller (LIBRARY L16: the car pushes its road, rough
  ground, gas while C, crash a life, hurt the bump's spin), `waves T on
  R [at Y]` (L23: a course's spawns from a CSV as their rows come in),
  the hud's `bar n of MAX tiles […]`, `say at` and `say "…" for N`, `at
  (c, r)` (L18). tests/zeta/games/drive.zt (the forms) and racer.zt
  (msxdsl's racer kit, on the MSX1, MSX2, ZX 48K and 128K; a package
  example). MSX1 31 kT a frame on average while driving, 57 at worst
  (msxdsl: 30 and 48); the Spectrum ~55 kT, frames at 70 (the view
  redrawn at each row: the road at speed slows the game). Fixed: a
  tile's row of one colour is paper (a Spectrum sprite ORed on the ink
  showed nothing on the asphalt); the hud's sheets loaded at the start.
- **2026-12-03** — Zeta's documentation (packages/zeta/doc: SPEC,
  LIBRARY, GUIDE, IDEAS) is CC BY 4.0, as doc/ and BASIC's manual (the
  owner's): packages/zeta/doc/LICENSE (doc/LICENSE in the package), the
  lines in packages/LICENSE, COPYING and doc/decisions/licenses.md, the
  spec's LICENSE; the compiler, the runtime and the examples stay MIT.
- **2026-12-03** — zeta 0.6 (mynos-3rsx.51.3): the package's runtime
  has the scrollers' three files (hwscroll, hscroll, bwscroll), missing
  since 0.5 (in MyNOS no game with a scroller was built: JOURNAL-apps);
  tests/zeta/run.sh checks every runtime file is in the package.
  Published (mynos-packages 2347b2d, zeta 0.6 from 88e9491), after
  every example's scenarios passed in a MyNOS VM on each machine.
- **2026-12-03** — BASIC: `STICK(n)` and `STRIG(n)`, the keys held down
  as the MSX's joystick (mynos-pa14.10; window's `Key`/`Key_up`, the
  journal's `J_held` for going back, ⟨hold⟩/⟨release⟩ in the tests);
  an Esc taken by `INKEY$`'s look at the window is no longer lost; the
  keys typed while a program reads `STICK` are forgotten at the next line
  typed. Two games in the package (mynos-pa14.11),
  `/disk/pkg/basic/games/swarm.bas` (a swarm shooter, 30 sprites) and
  `maze.bas` (a maze with four chasers): 50 frames a second in QEMU with
  KVM. Not yet in the manual (the owner: first see how they come out).
- **2026-12-03** — BASIC: `basic FILE.bas` (and `--full FILE.bas`) runs
  the program as `RUN` at `Ready.` does: `SYSTEM`, `RUN` or `STEP BACK`
  typed at one of its stops no longer kill the program (`Repl.Quit`
  uncaught: the graphical session left on, the shell behind it).
- **2026-12-03** — BASIC's manual: chapter 13, "Two games from the
  arcades" (Swarm's listing whole, a game of it as its test; Maze's
  maze as text and how a spark chooses, with the game's own functions);
  the reference is now chapters 14 to 16 (`HELP` reads
  `14-statements.md`, `15-functions.md`); `tests/basic/host.sh` checks
  the listings against `packages/basic/games`. The first Esc "lost" in
  the automated tries was QEMU's: `sendkey` with a hold time keeps the
  last event queued until the next `sendkey` (MyNOS's clock and keys
  were right; journal).
- **2026-12-03** — basic 1.1 published (mynos-packages): `STICK` and
  `STRIG`, the two games in `/disk/pkg/basic/games`, the manual's
  chapter 13, `basic FILE.bas` and `SYSTEM` at a stop.
- **2026-12-03** — WireGuard, phase 1 (mynos-o6qh, branch `wireguard`,
  `doc/decisions/wireguard.md`): netd's second lwIP interface `wg0`
  (`wg.c`: Noise IKpsk2 with mbedTLS's X25519 and ChaCha20-Poly1305,
  BLAKE2s of our own, the paper's timers, cookies answered), configured
  by wg-quick's file through net/1's `wg_up`/`wg_show`/`wg_down`
  (19-21: next's HTTP/2 took 17 and 18); `wg` in nettools 1.4 (up,
  down, show, genkey, pubkey).
  Against Linux's wg and wireguard-go (`tools/wg-linux-test.sh`,
  `tools/containers/wg`): both handshakes, ping and TCP both ways, a 3
  MB file intact, the 120 s rekey. The suite's `sec_wg` (lane c)
  against `tools/wg-peer.py`. Manual 9.11 (When something does not
  work is 9.12 now).
- **2026-12-03** — Zeta, the racer polished as msxdsl's (mynos-3rsx.51.3):
  `crash dying n` and `on respawn:` (LIBRARY L16: the wreck, n frames
  gone, the road still, then the car again at a stop, blinking); a txt
  sprite with `palette {'c': colour}` and `layers 2` (SPEC B2: the car
  red with black wheels and windows on the MSX1, a colour a line on the
  MSX2; one ink on the Spectrum); the title's TOP record.
  tests/zeta/run.sh also checks every file of a packaged example's
  directory is in the package.
- **2026-12-03** — Zeta, the racer's worst frame (mynos-3rsx.51.3):
  `R.fill(x, n, t)` (LIBRARY L8, an LDIR: make_row from 8 kT to under
  1.5), a fix times a power of 2 and an integer times a constant of two
  bits as shifts (to be checked again in mynos-3rsx.51.4, the codegen's
  arithmetic tests); run_rom's PROFWORST=1, the worst frame's routines.
  MSX1 29.0 kT a frame on average, 50.4 at worst (msxdsl 30 and 48; were
  31.9 and 57.8); MSX2 28.8 and 47.9.
- **2026-12-03** — tests/zeta/run.sh in parallel (mynos-3rsx.51.5): each
  game on each machine in a directory of its own (tests/zeta/game.sh),
  its scenarios at once, JOBS units at once, the longest first; 4.5
  minutes instead of 30, the same results. ONLY=NAME runs in `_t_NAME`,
  beside a whole run.
- **2026-12-03** — Zeta, the racer on the Spectrums (mynos-3rsx.51.3): a
  Road's step draws at most 3 rows of the next view a frame (LIBRARY L8);
  the 128K on its second screen again (its road's ring in bank 7 above
  that screen; zt gives up the 8 sprite positions before the second
  screen, SPEC); the swap's frame of its own. racer.zt: the 48K 39.0 kT
  a frame on average (was 53.9), the 128K 45.1 (was 54.6), its frames
  overrun 8% of the time (was half); the road at about 1 pixel a frame.
  run_zx's PROFWORST=1.
- **2026-12-04** — Zeta, the shooter port begun (mynos-3rsx.51.6):
  `waves T on view` on any vertical scroller (LIBRARY L23), records keyed
  by `row` (a course row) or `at` (the tiles travelled), squads `every G
  count N` with `.i` and `.last`, `squads S`; the scroller's `length`
  and `shown_top()` (L4). tests/zeta/games/waves.zt.
- **2026-12-04** — Zeta: `on die:` on the actors (LIBRARY L21: after the
  points, where the actor is), a hud entry's value any expression and
  `while C` (L18: a boss's bar, blank once C is false; hudwhile.zt).
- **2026-12-04** — Zeta: shooter.zt, msxdsl's shooter kit (shooter_y) in
  the vocabulary on the MSX1, MSX2, ZX 48K and 128K (a package example):
  waves on the map's scroller with squads, the ship's fire lines with
  `while` and `hurt dying` / `on respawn:` (L14), scripts for the
  enemies, an Aim, `on die:` for the power-up, the boss's bar `while`.
  Fixed: a single actor with `hp` stayed safe after its first hit and
  never ran `on hurt:` (JOURNAL-apps); `hp CONST`; a draw's frame
  computed once. MSX1 40.2 kT a frame on average, 56.5 at worst
  (msxdsl's 30.6 and 43.8: the codegen, mynos-3rsx.51.4).
- **2026-12-04** — Zeta: shooter_x.zt, msxdsl's shooter kit's horizontal
  game (shooter_x) on the MSX1, MSX2, ZX 48K and 128K (a package example):
  the same game as shooter.zt, written once in tests/zeta/games/shooter/
  game.zt (`use "shooter"`, the enemies in along / across coordinates as
  the kit's), each axis its art, scroller, ship and numbers. New forms:
  `sprite … turn [N]` (SPEC B2), the ship's `world W` (a solid tile under
  its box hurts it) and `bounds (x0, y0)..(x1, y1)` (L14), `bounds kill
  on W` (L22), `Scroller smooth … clash fg` (L6), waves on axis x (L23).
  Fixed: `auto` and the waves ran on the screens too (the title), now
  the scenes only; the smooth scroller's tile pairs from pattern 128 drew
  over the tiles declared after the map's (the hud's), now at the top of
  the patterns (JOURNAL-apps). MSX1 39.6 kT a frame on average, 51.9 at
  worst (msxdsl's 27.2 median, 49.0 worst).
- **2026-12-04** — Zeta: shooter.zt on the MSX2 with the hardware scroller
  (R#23, a pixel a frame, the HUD row held by the split), as msxdsl's
  shooter_y_msx2: `when msx2: object view = Scroller hardware(…)`, the
  rest of the game unchanged. Fixed: a hardware scroller stayed shown
  after its scene, so on the MSX2 the title after a game over was hidden
  behind the ring (racer.zt too, in zeta 0.6): a screen's enter (not
  `keep`) hides it now (LIBRARY L7; JOURNAL-apps). Scenarios "over" in
  shooter.zt and racer.zt.
- **2026-12-04** — Zeta: the arithmetic battery (mynos-3rsx.51.4, before
  any optimization): tests/zeta/arith/make.py writes
  tests/zeta/games/arith/ (u8, i8, u16, i16, fix, ufix: every operator and
  comparison on tables of values and with constants; mixed types; casts),
  the expected values SPEC A3's, run on the MSX1, MSX2, ZX 48K and 128K.
  One bug: a signed 16-bit value shifted right by a constant of 16 or more
  gave 0, not its sign (fixed); SPEC A3 now states the shifts and the
  fixed point's products.
- **2026-12-04** — Zeta: the first measured optimizations (mynos-3rsx.51.4),
  each run against the arithmetic battery (now also with constants on
  every left value, comparisons with constants at their boundaries,
  `u8(a >> n) & m`, casts of constants; a game a type for the variables,
  arith_Tk for the constants). `bounds kill` tests only what can be true,
  in 8 bits; a method's self kept in C across calls and draws when the
  count says it pays; casts of constants made by the build (`ufix(208)`
  a constant); `a > K` as `a >= K + 1`; a 16-bit `<`/`>=` with a constant
  whose low byte is 0 on the high bytes; `u8(x >> n) & m` on the low byte
  (an animation's frame); a field's address L kept when it is already
  there (a peephole). Fixed: a typed scalar const lost its type out of a
  context (`u8(C)`, C a ufix of 200.5: an error). Mean T a frame, MSX1
  (MSX2): shooter 40297 → 37884 (41569 → 39157), shooter_x 39601 → 37810,
  twin 14598 → 13662, arcade 16618 → 16026, robotron 36460 → 35392,
  balls 18729 → 18359, pool 14406 → 14078, racer and skyraid the same
  (their time in the runtime). msxdsl's shooter: 30.6.
- **2026-12-04** — fatfs: a file's write updates its directory entry by
  writing the one sector that holds it, not the whole directory
  (mynos-ro7). With 100 files beside it in /disk's root, 1 MB written
  under KVM on the IDE disk: 0.35 to 0.67 MB/s (the rest is PIO under
  KVM: each word a trip to QEMU, mynos-5v0).
- **2026-12-04** — virtio by default on the i386 too: `tools/run-demo.sh`
  (`VIRTIO=0` for the IDE disk and the NE2000) and the release's
  `run-mynos.sh` (`--pc-devices`), as on x86-64 (mynos-ro7, mynos-5v0).
  bench's `/disk: 1 MB written` under KVM: 0.65 MB/s on the IDE disk,
  43 on virtio's; with v1.x's fatfs fix merged, the same with 100 files
  in /disk's root (11 before on virtio). `run-qemu.sh` and the suite's
  i386 lanes keep IDE and NE2000. The manual (5, 9.1, 10, H.6) and
  doc/decisions/virtio.md say so.
- **2026-12-04** — A Wi-Fi client in the base system (mynos-xfq8, the
  owner's: "like NetworkManager... not a package, since we need the
  network to install packages"): `sh`'s built-in `wifi` (`scan`,
  `connect NAME [PASSPHRASE]`, `disconnect`, the state), the Wi-Fi window
  (`wifi_window`, from the top bar's network panel: **Wi-Fi
  networks...** on the Wi-Fi; a scan, a network chosen, its passphrase
  shown as `*`, Connect), the module `Wifi`. wifid's new service
  `wifictl` (wifi/1's 5 scan, 6 join, 7 disconnect, done by its main
  thread; the network joined written in `/disk/wifi.env`; open networks
  joined too); netd follows wifid's link and asks DHCP again on a new
  network; `Gui.text_field ~secret`. Tried in QEMU against
  `tests/wifi/fakewifi.ml` (a stand-in for wifid); not yet on a Pi.
- **2026-12-04** — The Wi-Fi turned off, and a cable plugged in later
  taken (mynos-xfq8, the owner's: "a wifi disable in the gui version, so
  that if ethernet is connected later, it is picked up"): wifi/1's 8
  (on, off; `ENABLED=0` in `/disk/wifi.env`), `wifi on`/`wifi off`, the
  Wi-Fi window's Turn off/Turn on (its button in the network panel on a
  Pi with a Wi-Fi also when the cable is the network). netd, on the
  Wi-Fi while it is not connected, asks the GENET's PHY for a link every
  second (`genet_check_link`: the speed agreed given to the UniMAC) and
  takes the cable when it comes: its MAC address, its interrupt, DHCP.
  Back to the Wi-Fi: at the next start. Not tried on a board yet.
- **2026-12-04** — Zeta codegen, second round (mynos-3rsx.51.4; the
  three best of Codex's advice, read-only on the listing and the
  profile): a singleton's fields at their addresses in the hit helpers
  and its update called without a loop, a target of one slot tested
  alive before its box; a field changed in place behind casts that keep
  the bits (`x = ufix(fix(x) + vx)`, the vocabulary's movement); a
  wide field read into DE, on its high plane only (`ld h,P+1`), its
  zero test on both planes or'ed; `ld r,a / ld a,r` loses its second
  line. The battery has actors' fields (arith_actor, a singleton's;
  arith_actorp, a pool's), two mutations of the new paths caught on all
  four machines. Fixed: bank auto counted a page-aligned table's padding
  as measured alone (LANDFALL's world flags; bank 9 81 bytes over once
  the code shrank): a group with one counts 255. Mean T a frame, MSX1
  (MSX2): shooter 37884 → 35406 (39157 → 36679), shooter_x 37810 →
  35922, twin 13662 → 13099, arcade 16026 → 15353, robotron 35392 →
  34014, pool 14078 → 13625, racer ~29.0 k → 27820. 305 ok.
- **2026-12-04** — Zeta codegen (mynos-3rsx.51.4, Codex's advice 3): a
  draw with one value that is not light (a colour read from a table):
  that one made first into its register, the light ones into theirs (A,
  H, L only), none on the stack (79 T → 16 a sprite); the peephole's
  `ld a,(hl) / ld r,a` before a load of A as `ld r,(hl)`. Mean T a frame,
  MSX1: shooter 35406 → 34776, skyraid 24545 → 23892, robotron 34014 →
  33752, shooter_x 35922 → 35675, racer 27820 → 27652. 305 ok.
- **2026-12-04** — Zeta codegen against msxdsl's own (mynos-3rsx.51.4):
  msxdsl's shooter_y profiled with the same input (32.0 kT; the runtime's
  vcopy, BIOS and display list cost the same in both: the gap is in the
  generated code). A log's calls save BC when self is in C (the debug
  build kept Foe's script off C for its `log`, the game without --debug
  not); a script's done test and its dispatch read pc once (`cp 255 /
  ret z`); jump threading (a jump to a label whose first instruction is
  a jump goes to that one's target), the dispatch's jumps through it.
  shooter 34776 → 34026 (MSX1), shooter_x 35675 → 35527. 305 ok.
- **2026-12-05** — Pictures and what models can do, in llm/1 (epic
  mynos-hhmr, the distributed agents: mynos-hhmr.1, .2; branch `agents`).
  `Image { media; data }` among the blocks (after a `Tool_result`, its
  picture), sent inside the tool result to Claude's API and in a user
  message after the tool's to Chat Completions; `Models`, a new safe
  request: per profile, images, tools, context, `max_tokens`, prices,
  from `LLM_<NAME>_IMAGES`, `_TOOLS`, `_CONTEXT`, `_PRICE_IN`,
  `_PRICE_OUT` (Claude's models see by default); `Llm.image_type`,
  `Llm.cost`. A picture or tools for a model that cannot take them is
  refused, never dropped. The fake provider checks the pictures in both
  APIs; the network test has 11 checks more (a fourth profile, of text
  only). Found on the way: llmd's five domains each had a minor heap of
  1 MB, filled page by page, about 5 MB before any reuse; now 128 KB each
  (JOURNAL). Decision: doc/decisions/llm.md; manual 12, 21, E.13.
- **2026-12-05** — `build-x86_64.sh` and `build-aarch64.sh` deleted
  tracked sources from their trees (`build/*/tree`): the list of the
  last copy and the new one compared by `comm` in two orders (one
  written in C's locale, one in en_US's), so `http.ml` (beside
  `http2.ml`), Makefiles, LICENSE and AUTHORS files looked removed. Both
  lists now in C's order, the old one sorted again (JOURNAL).
- **2026-12-05** — imaged encodes (mynos-hhmr.3, branch `agents`):
  `image/1`'s `encode` (pixels to PNG or JPEG) and `recode` (a picture no
  larger than a side, encoded again), with stb_image_write v1.19
  (`third_party/stb`, public domain or MIT, as stb_image) in
  `services/image/encode.c`; PNG at level 9 and RGB when opaque, JPEG
  with the transparent laid on white. `Images.encode`, `Images.recode`.
  A plain 300 x 200 picture: 240 000 bytes of pixels, under 3 000 as
  PNG. Ariadne's imaged checks (x86-64; the i386 when Ariadne's i386 comes
  from `next`) have seven more.
- **2026-12-05** — The agent sees (mynos-hhmr.4, branch `agents`): for a
  profile whose model takes pictures (`Llm.Models`), `read_file` on a
  PNG, JPEG, GIF or WebP gives the picture itself, an `Image` after the
  tool's result, no larger than 1568 pixels on a side (`Images.recode`;
  as it is when imaged is missing and it is small), and a new tool,
  `screenshot`, the graphical session's screen (`Agent.screenshot`:
  display/1's viewer, `Images.encode`). Another model gets a line saying
  what the picture is. `screenshot` (the program) writes PNGs compressed
  by imaged, its own stored ones without it. `Agent` and `Voice` follow
  `Display` and `Images` in `mynos.cma`. Tests: the network test's agent
  reads a PNG through both APIs (the `agent` command, not `Agent` in the
  test: its 90 pages more left the 32 MB machine too few for the agent
  runs before); the viewer test checks both screenshots. Suites: i386
  and x86-64 passed (x86-64's lane d once failed a timeline check of the
  recordings window, then passed twice).
- **2026-12-05** — The suite's network boot (`sec_net`) runs with 48 MB,
  not 32: on next, with main's pictures for the models (mynos-hhmr.4)
  merged, llmd was killed out of memory (3.5 MB, the largest process)
  during the agent's checks, and every agent check after failed; with 48
  MB all pass. On main it still fitted, barely (JOURNAL).
- **2026-12-05** — llmd's daily limits (mynos-hhmr.5, branch `agents`):
  per profile, tokens and cost (`LLM_<NAME>_DAY_TOKENS`, `_DAY_COST`),
  and all the profiles' cost (`LLM_DAY_COST`), per UTC day, counted in
  `llm.usage` beside the configuration; a request past a limit is
  refused with the line that sets it. `Usage` (request 3), `llm -u`.
  Measured on the way (next's advice): a picture took some 15 bytes of
  llmd for each of its own, never given back; now about 9 (the Base64
  written once into the body, `Http`'s buffer sized for it) and given
  back after a request of more than 64 KB (`Gc.compact`: 2 780 pages
  during 1 MB, 590 after). The network test: two limits reached, today's
  usage, a picture of 500 KB and llmd's memory after (JOURNAL).
- **2026-12-05** — A task's budget for the agent (mynos-hhmr.6, branch
  `agents`): `Agent.create ~max_tokens ~max_cost`, `agent -b TOKENS` and
  `-c COST` (from the profile's prices, `Llm.Models`; refused without
  them). Once the task's model calls reach it, the task stops with a
  `Note`, the tools of the last answer not run. Closes the known limit
  "the agent has no token budget". The network test: both budgets
  reached, and one of money refused for a profile without prices.
- **2026-12-05** — Confirmations as a service (mynos-hhmr.7, first
  step; branch `agents`): approvalsd serves approvals/1 (module
  `Approvals`: `Ask`, waiting for a person; `Pending`; `Wait` for what
  comes; `Answer`), a thread per connection; a question whose asker
  ended is dropped. `agent -a SERVICE` (or `MYNOS_APPROVALS`) asks it
  instead of the console; `approve` lists, answers (`ID y|n|a`), or
  answers as questions come (`-w`); `-s pc/approvals` across the IPC
  bridge. Both on the system RAM disk, approvalsd started by hand. The
  network test: a yes that runs, a no that does not, an answer too late
  refused. The decisions of the epic, from today's proposal and the
  owner's answers, in `doc/decisions/agents.md`.
- **2026-12-05** — Confirmations completed (mynos-hhmr.7, branch
  `agents`): an answer carries a note for the model ("yes, but…": the
  agent appends it to the tool's result; `Agent.Noted`); approvals/1's
  `post`, `result`, `withdraw`, with which the agent window posts its
  questions and takes the first answer, its buttons' or another place's;
  the Approvals window (`approvals.byte`); httpd's `/approvals`, a page
  with the list, buttons and a note, off until `/disk/approvals.key`
  holds a key, then a cookie (HttpOnly, SameSite=Strict), its forms from
  this server only; approvalsd started by init. Tests: the network
  test's note through to the model, post/result/withdraw; the seventh
  boot's page from the host (the key, a wrong one, the cookie, the list,
  an unknown question, another site's form).
- **2026-12-05** — The System window's rows scroll sideways (the owner's
  idea): boxes no narrower than 104 pixels, a row with more than fit
  scrolls with the wheel over it, an arrow at an end with more, and a
  recording's step (the Tour's too) scrolls its processes into view; a
  driver's wires drawn only while its box shows. Fifteen services
  (approvalsd) had made the boxes too narrow for their OCaml tag.
- **2026-12-05** — The Telegram bot (mynos-hhmr.8, branch `agents`):
  telegramd (OCaml, threads; started by init, ends at once without a
  token) pairs with one chat by a code (`/start CODE`), then sends it
  approvals/1's questions with Allow, Deny, Allow the task; `y`, `n` or
  `a` and a note answer (the question replied to, or the only one
  waiting); `/status`, `/pending`, `/help`; telegram/1 and `telegramd
  send TEXT`. Long polling, no port opened; the token kept out of the
  log; `telegram.env` ignored by git, copied by `run-demo.sh`
  (`telegram.env.example`). Tried by the owner from his phone; the
  network test drives it against a fake Bot API (`net-peer.py
  telegram`): pairing, a click, a reply with a note, a plain answer,
  another chat ignored, `/status`, a message from another program.
- **2026-12-05** — The remote caller's identity (mynos-3vfk.4, IPC
  between machines, phase 3; branch `agents`): each machine proves its
  key to the other's ipcd (a challenge after the hello, the reply signed
  with the machine's key, checked against the peers file; frames 7 to 9,
  ignored by older ipcd), and says each channel's program. Services ask
  the bridge (`ipc-caller`, caller/1): `Ipc.caller.remote` (lazy),
  `Ipc.remote`, `Ipc.bridged`. First uses: exports per machine (`SERVICE
  MODE [MACHINE...]`, else `not_allowed`), llmd's use per machine and
  `LLM_<NAME>_REMOTE_DAY_COST`, approvalsd naming the machine. nettools
  1.4. Tests: lane h's whotest (B seen by A's services, an export for
  another machine refused), the network test's fake bridge (llmd and
  approvalsd). Found on the way: llmd found profiles by a field's suffix,
  and `_REMOTE_DAY_COST` ends with `_DAY_COST`: the longest field now.
  The network test may take 90 s (`WAIT_NET`), not 40: x86-64's run of
  its grown checks was cut short. Suites: i386 271 ok; x86-64 lane e
  passed again with it.
- **2026-12-06** — A machine's agent as a service (mynos-hhmr.9, branch
  `agents`): agentd (agent/1, module `Agents`): card, delegate, events,
  status, tasks, cancel. A budget required; local programs and proved
  machines only; the actions confirmed by the running machine's owner
  (its approvalsd), pre-authorized from a local caller only; a lease
  renewed by following the task, else cancelled and its question
  withdrawn. `agent -d`: tools `peers` and `delegate`, the model sharing
  the work out. The network test: the card, a budget required, a task
  carried out, a question the owner refuses, a lease run out, a cancel,
  an agent handing a task over; the fake bridge: a remote task never
  pre-authorized, its asker named. The network test's machine has 64 MB
  at 64 bits (JOURNAL: spawn's "invalid" was a read short of memory).
  Suites: i386 271 ok; x86-64 all but the net test, then lane e passed
  with 64 MB.
- **2026-12-06** — Peer messages for agents: a contract net (mynos-hhmr.10,
  branch `agents`). agent/1 gains `call` (a call for offers), answered by
  an offer or a decline from the owner's rules (`/disk/agent.env`:
  `AGENT_TASKS`, `AGENT_LEND`) and the models that fit (tools, pictures,
  prices, room in llmd's limits), `accept`, `reject`, and `stop` (stop
  everything, passed on once per id to every `MACHINE/agent`, new tasks
  refused 30 s). Tools `offers` and `accept_offer` (`agent -d`, and
  agentd's own tasks: parts handed on at most 3 deep, budgets that only
  narrow); `Agents.announce` for programs. llm/1 gains `chat_for`: agentd
  runs another machine's task on that machine's account (the gap of .9).
  `agentd tasks`, `agentd stop`; telegramd's `/tasks`, `/stop`. The
  network test: offers (the cheapest that fits, a decline without
  budget, a model that sees for a picture), an offer accepted and
  carried out, a larger budget refused, announce, the depth, the agent's
  offers tool, chat_for counted, stop everything from the phone; the fake
  bridge: another machine's call within its limits, chat_for refused
  across the bridge. Suites: i386 270 ok, x86-64 276 ok;
  the sound check failed on both (mynos-m1kl, nothing of sound changed),
  then passed alone (i386 at once, x86-64 at the third run).
- **2026-12-06** — The agents' board (mynos-hhmr.12, with .11; branch
  `agents`): boardd (board/1, module `Board`): post, changes (waiting),
  item, take (one taker, a lease), renew, finish (a result), release,
  stop; authors and takers named from the bridge; budgets required, no
  larger than the parent's, three deep. agentd with `AGENT_BOARD` takes
  the open tasks that fit (its rules as for an offer), follows them
  (renewing, notes passed to the model, a drop obeyed), posts their
  results; its config file as an argument (`agentd CONFIG`).
  `Agent.run ~inbox`: messages given with the next tool's result;
  agent/1 `tell`. The `board` command, `agent -B`, `/board`; stop
  everything drops the board's tasks. The network test: tell; the board
  (posted, taken once, renewed, finished; budgets and depth; a lease run
  out, a release, stop); agentd taking a task, a note reaching it, its
  result posted; the agent's board tools within its budget; the stop
  dropping the board's task; the fake bridge: a note's author. Suites: i386 271 ok,
  x86-64 277 ok.
- **2026-12-06** — The Agents window (mynos-hhmr.13, first half; branch
  `agents`): the owner's wish, a monitor of the network's agents in a
  window like System's. A column per machine whose agent answers (its
  card; the tokens its tasks used, a bar against the busiest; its tasks
  by state; a line from the machine that gave a running one), the board
  as a tree, a log of what changed, the measures (tasks running, done,
  stopped, tokens, today's cost here, questions waiting), Approvals and
  Stop everything (two clicks). It reads card, tasks and the board's
  changes from a domain every 2 s, renewing no lease. The MyNOS menu
  gains Approvals and Agents (Exit and Shut down 44 px lower: the GUI
  lane's clicks moved). `agents --once`: the same as text, checked in
  the network test; the window checked in lane d. Suites: i386 271
  ok; x86-64 276 ok, the sound check (mynos-m1kl) passing alone.
- **2026-12-06** — The network test's machine has 64 MB on the i386 too
  (it had 48): after main's contract net (mynos-hhmr.10) was merged into
  next, llmd ran out of 48 MB there, and the four agentd checks after it
  failed; lane e with 64 MB passed them all.
- **2026-12-07** — The recorder across machines (mynos-hhmr.13, second
  half; branch `agents`): `traced` serves a machine's recorder (trace/1:
  start, stop, chunk); `trace -m pc,pi400` records this machine and the
  others at once and saves one file (`MYNOSTRM`), which `trace
  show|calls|json` read; module `Tracing`. `ipcd` counts each channel's
  messages both ways and marks them (`bridge >pc q12.3`), the same on
  both machines: each message an arrow between machines in Perfetto.
  The clocks placed between each recording's start marks and within
  what the messages allow (NTP's bounds): in QEMU, give or take 0.23 s
  (SSH in bytecode). The agent marks its model calls and tools whoever
  records; agentd each task's start and end. Lane h: tests/ipc/
  tracetest.ml (11 checks) and `trace -m a` around calls to A, kept with
  KEEP=1 (m.trace, m.json). The
  measures comparing delegation, contract net and board: mynos-hhmr.14.
- **2026-12-08** — The three ways measured (mynos-hhmr.14; branch
  `agents`): `agentbench` gives a task as parts at once by delegation
  (in turn), contract net or board; `trace measure` reads a joined
  recording back (`Tracing.measures`): the time, each machine's tasks,
  busy time, model calls, tokens and cost, the messages and bytes
  between machines, the balance. agentd's end mark carries tokens and
  cost (`Agent.cost`), ipcd's marks a frame's bytes (nettools 1.7).
  Lane h runs the bench on A and B with a fake model in each
  (tests/ipc/fakellm.ml, 2 s an answer; the segment cannot reach the
  host's), five recordings: delegate 5.3 s, 16 messages, 2/2; contract
  6.0 s, 32, 3/1 (parts called together herd to the machine with most
  memory free); board 10–16 s, 50, 2/2; board with A's agent killed:
  its part open again after the 30 s lease, done by B, 40 s; delegation
  with A's agent killed: A's 2 parts lost. Found: agentd counted and
  held offers in two steps (4 offers for AGENT_TASKS=3; one step now);
  agentd's board worker hid its errors (logged now, once each); B needs
  sshd too for A to import from it (guide row added); a first request
  on a new link can come before the key's proof (mynos-yk1a). What to
  improve: mynos-hhmr.15. 7 new checks (ipcagents); lane h's commands
  there wait for each program's ready line (keys typed into a busy
  console were lost under the full suite's load). Suites: x86_64 288 ok;
  i386 all but the sound check (mynos-m1kl, the MP3's 500 Hz).
- **2026-12-08** — What the measures showed, done (mynos-hhmr.15; branch
  `agents`): agentd's board worker follows the board's changes (a
  subscription) and takes one task at a time with a second's pause for
  each task it runs, not one every 2 s reading the whole board (board:
  10–16 s and 50 messages to 8.3 s and 38); the contract net spreads
  parts called for together (`Agents.best` counts what this program gave
  each machine; agentd's offer says its load without the asker's own
  held offers: 3/1 to 2/2); `delegate` and `accept_offer` take `wait:
  no` and the tool `results` waits for them (a model's parts at once;
  their budgets reserved meanwhile); `Agents.delegate_to ~instead` gives
  a part to the next machine when its own falls (delegation with A's
  agent killed: every part done, 8.6 s). agentbench: `model` (this
  machine's agent coordinates), `@FILE`; the fake model in MyNOS takes
  steps (" ;; ") and several calls in one answer (" && "). Lane h: 11
  ipcagents checks. Suites: i386 286 ok, x86_64 292 ok.
- **2026-12-08** — A new link's first request no longer refused
  (mynos-yk1a, nettools 1.8; branch `agents`): ipcd's reader waited in
  its own thread for the importer's key proof, which came behind the
  request on the same link, so a request to a service exported to some
  machines only, sent first on a new link, was refused after 3 s, and
  the link stood still. The reader now holds such a request and the
  frames after it until the proof holds, fails or is 5 s late. New check
  in lane h (ipcproof: one call to B's board on A's new link): failed
  before the fix, passes with it. The check that a model's parts ran at
  once now looks at their overlap (busy for under 3/4 of the tasks'
  sum), not at the whole time under 12 s, which the full suite's load
  stretched to 13.4 s on i386. Suites: i386 286 ok and that check
  (before its change), x86_64 292 ok and the sound check (mynos-m1kl).
- **2026-12-08** — The agents with a real model, first measure (the
  owner's llm.env, Opus 5.5; one machine on QEMU's user network, the key
  only on a disk deleted afterwards): agentbench's four ways, four parts
  each, every answer right; the model, coordinating, handed the four
  parts on in one answer and they ran at once (7.8 s). 138302 tokens in,
  1017 out: ~7000 a call for a one-word answer, the agent's fixed
  context (system prompt and every tool): mynos-xz8z. Results in
  doc/decisions/agents.md.
- **2026-12-08** — The agent's context and the cache (mynos-xz8z;
  branch `agents`): llmd counts and prices the tokens read from the
  provider's cache and written to it apart (`LLM_<NAME>_PRICE_CACHE_READ`,
  `_PRICE_CACHE_WRITE`; `llm.usage` keeps them; llm/1's new requests
  `billed_chat`, `billed_chat_for` answer with the bill, `Llm.billed`
  falls back to `chat` with an older llmd), and marks the system prompt
  for the cache, so that tools and system prompt are a prefix every
  conversation shares. The agent uses it (`Agent.cached`; `Agent.cost`
  at the cached tokens' prices); agentd marks each task's reads and
  writes, `trace measure` adds them up. `agent -C` and agentd's log say
  what every model call carries: agentd's tasks no longer get the net
  service's 17 tools (`AGENT_SERVICES`, none by default), 15395 to 7936
  bytes. With Opus 5.5 the four ways' tokens halved (27811 to 14308 for
  delegation) and most of the rest read from the cache (0.05 of the
  price). The recorder knows llm/1's requests 2 to 6. Lane h: the cache
  counted and priced from the fake model to trace measure, a task's
  context under 10000 bytes. Suites (on main 6f433cdb): i386 334 ok,
  x86_64 334 ok.
- **2026-12-04** — Zeta forms for msxdsl's platformer kit (mynos-3rsx.51.7,
  the next port): the platformer's `run v accel a friction f skid s`
  (fire2 runs), its jump on the controls' `jump` button, the states
  rise, fall, skid, run (only when the anims name them), `rides A` (a
  lift), `edges stop` on a scroller; `moves patrol … turn walls | turn
  ledges`; `stomps A [bounce v] [margin m]`, tested by A with its harms;
  a pool's hurt options on an actor that moves on a world (a walker's
  `hurt dying n`); on the horizontal scrollers `follow A margin (m0,
  m1)`, `scrolls with VIEW` on x (killed past the edge), `ahead_x`,
  `phase_x` on smooth maps (the platformer's walls off the 8-pixel
  grid), `spawn A` in a map's legend (born as its column comes into the
  view). Tests platrun, patrol, hfollow, mapspawn, stomp, rides. Then
  the port: tests/zeta/games/platformer.zt (msx1, zx48, zx128; its art
  and level converted from the kit's art.py and level1.txt): the whole
  level played by a recorded run (found by a beam search with
  savestates, as msxdsl's find_run.py), a death, game over, the title.
  MSX1 in play 16.2 kT a frame, msxdsl's 14.3 (worst 26.7 against
  36.6). The MSX2: its scroller's second name table over the sprites
  past 128 patterns, the game has 140 (mynos-3rsx.51.8). Fixed on the
  way: a character literal '[' or '(' in a legend opened a bracket (the
  line joined to the next), `draw ox d` without a sheet, the library's
  locals named top against a game's `best top`.
- **2026-12-05** — Zeta: the cell and smooth Scrollers on the MSX2
  (mynos-3rsx.51.8, the owner's choice of msxdsl's way): the second name
  table at 0x0800, in the second pattern bank, the screen in one pattern
  bank (R#3/R#4 masks) from the view's start; rt_vcopy3 (tile loads,
  the font, animated tiles, `T.load`) leaves bank 1 alone meanwhile; at
  a change of scene zs_leave moves the table shown to 0x1800, copies
  bank 0's patterns into bank 1 and puts the three banks back. Every
  sprite pattern free (the 128-pattern error removed): platformer.zt
  on msx2 with its own recorded run (the MSX1's drifts by the frames
  each machine loses). Fixed on the way: the HUD rows' copy between the
  two tables (zs_copy_hud) went to 0x1C00/0x38xx on the MSX2.
- **2026-12-05** — Zeta: msxdsl's adventure kit ported (mynos-3rsx.51.9;
  the owner's choice: the tile world on every machine, the MSX2's
  screen 5 variant is mynos-3rsx.51.10). The forms first, each with its
  test on msx1, msx2, zx48, zx128: worlds of 16x16 blocks (`tiles …
  block 16`, blocks.zt), the topdown's bumps, `switch becomes T` (the
  chest) and doors that open whole across two rooms (doors.zt), legend
  spawns on a tile with fields and `once` (once.zt), the topdown's exit
  margin, `hp`, `hurt … knock v for n` (knock.zt), `anims … facing K`
  (facing.zt). Then tests/zeta/games/adventure.zt (its art, world and
  tunes converted from the kit): the whole quest by a recorded run found
  by a beam search with savestates (the kit's find_run.py's ranking), the
  same run on msx1 and msx2; a game over, the title, the HUD on all four.
  MSX1 in play 16.6 kT a frame over the run (worst 53.5 kT, a door's
  opening); in the first room 18.0 kT against the kit's 17.1. Fixed on
  the way: the topdown never left a room by its left or bottom edge; the
  world's hero was the map's first singleton (the boss); a 128K program
  past the memory with the second screen failed instead of being built
  without it; run_rom and run_zx dropped INPUT in the frames a cost
  measures.
- **2026-12-05** — Zeta: the adventure kit's MSX2 game in screen 5
  (mynos-3rsx.51.10). A BitmapWorld of rooms in the world's own form and
  legend (`world W = rooms "f.txt" cells IMG`, or `tiles T` naming an
  image: one declaration for every machine): the legend's actions, the
  doors whole across rooms, spawns with fields and once, the cells
  remembered, the hero's edges through the fades (broomsd.zt); the core
  shared with Ixtal's form. The hud in screen 5 (image cells by name,
  `IMG.name`), `text`/`tile`/`number`/`cls` drawing glyphs in screen 5.
  adventure.zt on the MSX2 is now the kit's MSX2 game (rooms drawn by the
  VDP, palette fades), the whole quest by its own recorded run; in the
  first room 19.3 kT a frame against the kit's 19.0, over the run 18.1
  kT (worst 42.2 kT, the score's glyphs; the victory's text, all in one
  frame, 59.7 kT: the kit types it a chunk a frame). Fixed on the way: screen 5 text wrote character codes into
  the bitmap; the harness's MSX2 offset when one build's frame counter
  skips 1 (the INITs' difference then).
- **2026-12-05** — Zeta: adventure.zt's MSX2 sprites as the kit's MSX2
  game's: sprite mode 2 a colour a line from the art's colours (the
  hero two layers: hair, skin, eyes, tunic, boots), the enemies' sheets
  `shared` (one colour block for their frames); in the first room 18.96
  kT a frame against the kit's 19.00 (no change in Zeta: its txt
  sprites with a palette already did this on the MSX2).
- **2026-12-05** — Zeta, the four new games (epic mynos-3rsx.53: one
  game a machine, the most it can do), the MSX1's cave shooter begun
  (mynos-3rsx.53.1): its forms first. A Konami SCC MegaROM (`game …
  megarom N scc`, 53.1.1): Zeta's 16 KB banks as the cartridge's 8 KB
  pairs, every map of page 2 two writes (sccbank.zt). SCC music (53.1.2):
  `wave W = SHAPE|[32 samples] [decay N]`, `song S = scc a: … e: …` (or a
  file of A: to E:), MML with `@k` for the wave, runtime/scc.asm (a
  shadow of the registers flushed from page 1 with the SCC mapped over
  page 2), the effects left on the PSG; packages/msx's emulator gives
  the SCC's registers to the tests (`# expect scc: …`, scc.zt). Parallax
  on Scroller smooth (53.1.3): `parallax T / d`, the far tile's own pair
  rolled at 1/d of the scroll (parallax.zt).
- **2026-12-05** — Zeta: tile bosses (mynos-3rsx.53.1.4): `cells T size
  (w, h) smooth s`, a big actor of tiles (up to 32 × 23 cells) moving
  down s pixels at a time through a sheet of its frames shifted at build
  time (deduped tiles, at T's numbers), drawn a row at a time by
  zt_cells_rect, blanking only the cells it leaves (bigcells.zt).
- **2026-12-05** — Zeta: a Scroller smooth's stages (mynos-3rsx.53.1.6):
  `stages (M2, …)` with `bank N`, each stage's map, tiles, pairs, flags
  and far tile in its own bank laid out as the first's, the scroller's
  routines in page 1 and their trampolines mapping the stage's bank;
  `view.stage(k)` (stages.zt). Fixed: a smooth map on a second `tiles`
  took the first's patterns; zt writes the failing assembly to
  $ZT_FAILASM.
- **2026-12-05** — Starvein, the MSX1's new game (mynos-3rsx.53.1.5,
  tests/zeta/games/starvein.zt, among the package's examples): a cave
  shooter on a 256 KB Konami SCC MegaROM. Its art comes from free asset
  packs (owner's decision: Master484's ships, ansimuz's Warped Caves,
  mieki256's shmup objects; starvein/CREDITS.md), made MSX1 pictures by
  starvein/convert.py (the TMS9918's colours, two a row of 8 pixels);
  the songs, the waves and the effects in the audio bank (`bank auto`
  on SCC songs, new). Three stages, each with its
  own cave, colours and song, every cave in its own bank (the scroller's
  stages); a parallax star field at a quarter of the scroll; three
  bosses of tiles (48 x 48, moving 4 pixels at a time, leaving the stars
  behind them: `cells_blank`; their sheets over the font's lower case);
  seven SCC songs of five channels (title, three stages, boss, clear,
  game over): Jan125's space shooter MIDIs made MML by
  starvein/midi2mml.py (the doubled parts once, lead, second part, bass,
  drums on a noise wave, repeated bars as [ … ]n), the effects on the
  PSG. Its run scenario plays the three stages and their bosses (lives
  poked); 42.4 kT a frame on average, 55.6 at worst (the MSX1's frame:
  59.7).
- **2026-12-05** — Starvein's run is now played: the three stages and
  bosses with no life lost and no poke (a beam search with backtracking,
  each state in a fresh machine, the run checked by a replay from the
  start: packages/msx's states leak, mynos-kwex). The busy frames brought
  under one frame: the smooth scroller's fill unrolled (42 to ~31 T a
  byte, every smooth scroller), the shots no longer tested against the
  rock (4 kT a frame through the stage's bank); the platformer's two
  recorded runs found again for the new timing. The title shows the
  first boss's tiles under the name.
- **2026-12-05** — Archipelago, the MSX2's new game, begun (mynos-3rsx.53.2,
  tests/zeta/games/archipelago.zt): a vertical shooter over islands in
  screen 5, Kenney's Pixel Shmup (CC0) in a palette of 15 of the V9938's
  512 colours (archipelago/convert.py), the bitmap world scrolled by
  R#23, a hud strip of Kenney's digits under it, each stage's light a
  palette (day, dusk, night), planes of 32 x 16 in two layers through the
  display list, ground units carried by the scroll, bosses of 72 x 52
  drawn into the scrolled page by the VDP, Jan125's music on the SCC.
  Zeta: figures on pools (figpool.zt), `world none`, `vdp.read`/`write`
  past 16 KB on the MSX2, BitmapScroll in screen 5; fixed: an image
  loaded from a bank needed code banks to declare rv_bank. The run with
  lives poked plays the three stages and bosses; its busy frames: 3 full
  of 600 (the one-sprite actors declared last: a shot that goes no longer
  shifts every plane's colour table).
- **2026-12-06** — Archipelago's run is now played: the three stages and
  their bosses with no life lost and no poke (the beam search, each state
  in a fresh machine, replayed from the start); its frames less the
  harness's offset for an MSX2-only game (81: the origin is the same ROM's
  start on the MSX1).
- **2026-12-06** — Archipelago (mynos-3rsx.53.2): clouds in sprites,
  one at a time, twice as fast as the islands, under every other sprite
  (all their pieces one colour block: a shift along the display list
  rewrites no colour table); the sea's glints, marks on the sea in palette
  entries 14 and 15 lit in turn every 8 frames, a light for each stage
  (Kenney's colours merged into 13 for them); the score's digits by
  subtraction (five u16 divisions were 17 kT); the player's hitbox 12 x 10
  (it was 6 x 6 on a 26-pixel plane: shots crossed the wings). The busiest
  600 frames: no full frame. The run searched again (clear score 4037).
- **2026-12-06** — Zeta: PixelScroll (mynos-3rsx.53.4.1, LIBRARY L6b),
  the Spectrum 128K's horizontal scroll of 2 pixels a step on the second
  screen: pairs of 8 x 8 cells pre-shifted at build time, tables in bank 7,
  only the cells that changed drawn on the hidden screen, the sprites ORed
  on it, the screens swapped in the frame interrupt; span_v/span_h/
  flags_at for a controller's world (pixscroll.zt: 57 kT a drawing of 16
  rows). `tick every N` with rate native (mynos-3rsx.53.4.2). The ZX128
  game (mynos-3rsx.53.4): a run-and-gun platformer on Kenney's 1-Bit
  Platformer Pack (CC0), the owner's choice; NIRVANA-style multicolor for
  later (mynos-6osh).
- **2026-12-06** — Moonbolt begun (mynos-3rsx.53.4), the ZX Spectrum
  128K's new game: a run-and-gun platformer on PixelScroll (2 pixels a
  step, the second screen), three levels in RAM banks 1, 3, 4 (copied into
  bank 7 at a level's start), crabs, blobs, bats, gems, the exit door, the
  hud on both screens, AY songs (AureolusOmicron's CC0 MIDI) in a data
  bank; Kenney's 1-Bit Platformer Pack (CC0). Zeta: data banks on the
  128K with bank 7 kept (mynos-3rsx.53.4.3: const … bank N, zt_bank_copy,
  the songs' bank mapped from rv_7ffd), PixelScroll maps/banks/
  start(level, x)/stop, `tick every N` counted from the last step's start
  (WaitTick), the Spectrum without spr_patterns, a bank-7 game's sprites
  in 4 shifts when the program passes 0xC000. ~90 kT a step at 25 Hz.
- **2026-12-06** — Moonbolt (mynos-3rsx.53.4): a title scene (a fourth
  map, still: the name in letters drawn for it, Kenney's tiles), sound
  effects on the AY (jump, moonbolt, hit, gem, death), the levels' spikes
  kept off the landing places, the hero kept inside the screen; its run
  played (a beam search: the three levels, no life lost).
  packages/zxspectrum: Spectrum.load_state, a saved state resumed exactly
  (the next interrupt, the frame's T-state and the HALT, FILE.ft beside the
  .z80); packages/retro: Z80.set_halted. The enemies spawned at the view's
  edge (most were skipped).
- **2026-12-06** — The ZX Spectrum 48K's game begun (mynos-3rsx.53.3: a
  platform arena, the owner's choice). packages/zxspectrum: the ULA's
  picture composed as the beam goes (a write to the screen first draws
  what the beam fetched), the floating bus (mynos-3rsx.53.3.1);
  run_zx's TORN (the cells caught half drawn) and `beam:` checks. Zeta:
  `sprites masked` (mynos-3rsx.53.3.2, runtime/zxbeam.asm): masked
  sprites (outlined masks, 4 shifts) flushed in clusters ahead of the
  beam or behind it by a clock measured in the emulator, the clusters
  the beam would catch put off to the next flush; masked.zt, no cluster
  caught. ~7 kT a 16 x 16 sprite. Zeta suite 402 ok.
- **2026-12-07** — Lamplighter (mynos-3rsx.53.3), the ZX Spectrum 48K's
  new game: a platform arena at night, glooms that snuff the lanterns,
  moths from the second wave, the lamplighter stomps them and lights the
  lanterns again; the sky's ink in bands (no clash), `sprites masked`,
  tick every 2, an original two-voice air on the beeper at the title. Its
  scenarios: two waves played without a life lost (a beam search's run),
  the game over, the title's song; no cluster caught by the beam. Zeta:
  48K songs on the beeper (MML, two voices, played while the game waits
  for the frame: zx.asm's zbs_halt; mynos-3rsx.53.3.3); the masked flush
  waits for the interrupt itself, its margin grows with the clock, the
  right edge clipped; `level.set_tile_at`; a room's edge beyond the grid
  is a wall (D9: leaving a one-room world hung the game). Zeta suite
  406 ok.
- **2026-12-08** — nettools 1.9 on main (not published): Alessandro's
  two sshd fixes brought from next, where they were 1.6 (mynos-plmg:
  SFTP sets a file's size, a failed write is said; mynos-8voa: a
  connection's socket closed once). main and next had each a different
  1.7; now next differs from main only by sshd's Ctrl-Z, and goes above
  main's number at each merge.
- **2026-12-08** — next: main merged (mynos-yk1a's nettools 1.8, the sshd
  fixes as 1.9); next's nettools is 1.10, main's 1.9 plus sshd's Ctrl-Z
  (Alessandro's 1.7 on next). pkg tells versions apart by equality, so
  1.10 after 1.9 is fine.
- **2026-12-08** — `next` merged into `main` (dbdc045c), the last before the
  kernel's regions (2.0). (Tagged v1.0.2 for a few hours; the tag deleted:
  1.0.N is the book's version's alone, versions.md.) Fixed in it, found while
  those were tested: a fault of the kernel's (recv went on using a channel
  freed while it waited, mynos-85zk.2.5), and three checks of the suite
  that failed at times with nothing wrong (the sound recorded, the
  emulators' prompts, the recording's marks).
- **2026-12-08** — MyNOS 2.0.0: the branch `regions` becomes `next`
  (doc/decisions/address-space-regions.md). The kernel keeps a map of each
  process's regions, with their protections enforced, in a balanced tree
  (mynos-85zk.2.4); Linux's memory calls are libmynos's, over native call
  43; messages' records reused. A program's arguments and variables:
  256 KB (mynos-h71q). A service with more than one provider
  (service-providers.md, mynos-85zk.9). The native generation is 2.0:
  native packages are built again, index-2.0.json (mynos-dlno). (Tagged
  v1.1.0 at first, for a few hours; the same but for the name.)
- **2026-12-08** — a screensaver, the Labyrinth (mynos-o31g): after 10
  minutes without input a labyrinth, the Minotaur and Ariadne's thread;
  after 20 the screen off; `screensaver X Y`, `off`. display/1 has
  `wait_idle` and `screen_off`.
- **2026-12-09** — doc/decisions/remote-display.md brought up to date:
  its three roads are all built (the browser, mynos-c9g3.4; remote
  windows, mynos-c9g3.5 by mynos-3vfk.3), and its "Not yet" says what
  remote windows still lack (the pointer's shape, the clipboard, the
  sound, speed, a window on two displays with two people's input).
- **2026-12-09** — MyNOS 2.0.1 (tag on the branch `v2.0.x`): 2.0.0 and two
  fixes `next` has already: the kernel's messages from above 4 GB
  (mynos-85zk.13), a closed page's contexts freed (mynos-lqqb). jsd-v8's
  package needs it.
- **2026-12-09** — Files and the clipboard (mynos-0bvw): the clipboard
  holds files and pictures too, and the last 20 things copied (the menu's
  Clipboard, `screenshot -c`); Files copies, moves and deletes folders and
  several files at once, between windows, shows PNG and JPEG, opens each
  kind with its program, sorts, searches, has a right-click menu. /tmp has
  folders. fatfs no longer lets a folder be moved inside itself (it was
  lost).
- **2026-12-09** — the Terminal window is a VT100 and an xterm-256color
  (mynos-17kh): `gui/vt.ml`, every capability of that terminfo entry,
  checked against pyte (`tests/vt`); `TERM=xterm-256color`. consoled
  sends Shift-Tab, Alt as Meta and Ctrl-H; console/1
  has CONSOLE_RAWOUT (a program without ONLCR: LF moves down only).
- **2026-12-09** — JOE 4.8, an editor with syntax highlighting, as a
  native package (`ports/joe`, `pkg install joe`): jmacs (Emacs's keys),
  jstar, jpico, joe, in the Terminal window; i386, x86-64, AArch64.
  Patched for musl and the console (stdin by freopen, typeahead by
  poll), and `--as=NAME`, a package's commands sharing one program.
- **2026-12-09** — Alt+Tab in the graphical session (mynos-jiee): the
  window in front goes to the back and the next one is raised and gets
  the keyboard; Alt+Shift+Tab brings back the one at the back. displayd
  decides; consoled (to a reader of releases) and vncd send it as CSI u,
  `ESC [ 9 ; 3 u` (`; 4 u` with Shift); elsewhere Alt+Tab stays ESC Tab.
  Checked by rfbtest over VNC.
- **2026-12-09** — sh: Ctrl-R searches the history as bash's
  reverse-i-search; Ctrl-Left and Ctrl-Right (Alt-B, Alt-F) move by a
  word. consoled and vncd send Ctrl with an arrow, Home or End as xterm
  does (`ESC [ 1 ; 5 D`...).
- **2026-12-09** — JOE highlights Zeta (`ports/joe/files/zeta.jsf`,
  `*.zt`): the declarations, the types, the commands and the vocabulary,
  strings, numbers and comments. Package joe 4.8-1.
- **2026-12-09** — `pkg optimize` skips a package optimized already
  (marked native for this generation, its `.opt` programs there): it
  says so; `-f` compiles it again all the same.
- **2026-12-09** — QEmacs on MyNOS (`ports/qemacs`, mynos-gk8b): an Emacs
  in C, 1.3 MB, in the Terminal window; Emacs's keys, buffers, windows,
  M-x; some 55 languages highlighted (OCaml, C...) and Zeta, by a mode of
  MyNOS's own (`files/zeta.c`). Native package qemacs 6.5.2 (`qe`,
  `qemacs`), i386, x86-64, AArch64. Nothing of MyNOS's changed for it.
- **2026-12-10** — `wireguard` brought up to `next` (mynos-o6qh): its
  WireGuard requests stay net/1's 19-21 (next added none after HTTP/2's
  17 and 18); `wg` goes in nettools 1.11, the version after next's 1.10
  (1.4, the branch's, was published without it); `sec_wg` stays in lane
  c, after next's `sec_jobs` and `sec_script`; lwIP's UDP pcbs are
  next's 32, wg0's one among them.
- **2026-12-10** — WireGuard's phase 1 done (mynos-o6qh): MyNOS in QEMU
  against mynoshelper's kernel WireGuard over Tailscale
  (`tools/wg-hub-test.sh`, new): handshakes both ways, ping both ways,
  TCP both ways (the hub's page, MyNOS's httpd from the hub), a 3 MB
  file intact, the 120 s rekey. Two of the suite's net checks fixed for
  the new requests: "malformed requests" sent request 20 as an unknown
  one (wg_show now; 60 instead), and the agent's tools are 29 (net/1's
  22 described, llm/1's 7) (journal). The suite on `wireguard`: all
  passed but Ariadne's two `transform: rotate` checks, which fail on
  `next` (390eab48) as well, inside MyNOS (they pass on the host).
- **2026-12-10** — WireGuard's phase 2 designed (mynos-o6qh.2,
  `doc/decisions/wireguard.md`): `tools/mynos-hubd` on the hub
  (`mynos0`, members, invitations) and as the relay (`ponte`), `net
  join CODE` on MyNOS with SPAKE2 (RFC 9382, edwards25519) on a
  one-time code, the members' commands over the tunnel, names in
  `/disk/hosts`, `wg0` up at boot. Work in mynos-o6qh.3 and .4.
- **2026-12-10** — `tools/mynos-hubd` (mynos-o6qh.3): the hub (`serve`:
  `mynos0`, its members file, invitations, join over SPAKE2, the
  members' commands), the relay (`ponte`), and `join` for a member that
  is not a MyNOS. `mynos-hubd selftest` (RFC 8032's key, RFC 9382's M
  and N, SPAKE2 both sides, the box); tried on the host without an
  interface (join, a spent code, a wrong code, a name taken, five
  guesses spending an invitation, members, remove), in the `wg`
  container with wireguard-go (the interface and its peer, the members
  again after a restart), and through a relay in a second container.
  MyNOS's side (`net join`) is mynos-o6qh.4.
- **2026-12-10** — `net` in nettools 1.11 (mynos-o6qh.4): `net join CODE
  [HUB]` (SPAKE2 in OCaml with nettools's own Ed25519 points, SHA-2,
  ChaCha20-Poly1305; the hub found on the LAN, or 10.0.2.2, or given),
  `invite`, `members`, `remove`, `leave`; `/disk/wg0.conf` and the
  members in `/disk/hosts`. netd brings `wg0` up at boot from
  `/disk/wg0.conf` once it has an address. `tools/wg-join-test.sh` (hub
  in the `wg` container, MyNOS in QEMU): 15 of 15. Manual 9.11.
- **2026-12-10** — The MyNOS network's hub on mynoshelper (mynos-o6qh.5):
  `mynos-hubd` as a systemd unit there (`mynos0`, 10.77.0.1); a MyNOS in
  QEMU joined it straight over Tailscale (`net join CODE 100.68.75.28`),
  pinged `hub.mynos` (~25 ms) and was pinged back, then left. Two fixes
  from it: `net leave` timed out (the hub took the peer away before its
  answer went back through it: now after), and netd's boot reader
  brought up a `/disk/wg0.conf` that `net join` had just written (it
  stops now when the disk is there without the file, and skips a wg0
  already up). `tools/wg-join-test.sh`: 17 of 17.
- **2026-12-10** — Members reach each other through the hub: `mynos-hubd`
  turns on forwarding for `mynos0` only (mynoshelper had
  `ip_forward` 0: a second member would have reached the hub and not the
  first). `tools/wg-join-test.sh` has a second MyNOS, `b`, joining with
  the code the first gave (`net invite`), pinging it by name and
  serving it a page through the hub: 20 of 20.
- **2026-12-10** — The MyNOS network's window (`net window`; nettools's
  RUN, so **MyNOS network** in Applications): this machine, the hub's
  last handshake and transfer, the members pinged every 5 s (green and
  the round trip, red silent); Join (a code, the hub's address), Invite,
  Refresh, Turn off/on, Leave with a question. `Net_main` split into a
  core that raises `Failure` (the window's) and the command. Tried in
  QEMU's graphical session against the `wg` container: joined, a silent
  member, Invite, Leave, Join from the window. The guide
  `doc/guides/mynos-network.md` (the hub as a service, codes, joining,
  using it, the relay, what to do when it fails), with the window's
  picture.
- **2026-12-10** — The suite's `sec_wg` keeps its configuration as
  `/disk/wg-test.conf`: as `/disk/wg0.conf` netd brought it up at boot,
  and the test's `wg up` began new sessions (its handshakes counted one
  more). `next`: `wireguard` merged (WireGuard's phases 1 and 2, the
  window, the guide), after the three builds and the suite (all but
  Ariadne's two `transform: rotate` checks, which fail on `next` as
  well), `tools/wg-join-test.sh` 20 of 20 and `tools/wg-linux-test.sh`
  7 of 7.
- **2026-12-10** — The kernel's terminal answers programs' questions, as
  the Terminal window does (mynos-racb): `ESC [ 6n` (the cursor's place),
  `ESC [ 5n`, `ESC [ c` and `ESC [ > c`, kept for consoled, which takes
  them with a new native call, 44 (`answers`), whenever a program in raw
  mode reads or polls, and gives them as its input. It also passes over
  `ESC` with intermediates (`ESC ( B`, `ESC ) 0`). QEmacs on the text
  console no longer shows `B0` at each redraw, nor an `é` and a wait for
  a key at its start. Checked by stdio-test in the seventh boot.
- **2026-12-10** — `v2.0.x` merged into `next` (its tag `v2.0.1` behind
  it): a MyNOS built from `next` says 2.0.1+N, not 2.0.0+N, and `pkg`
  installs on it what needs 2.0.1 (jsd-v8: it refused it, 2.0.0+N being
  older for it). The two fixes were on `next` already.
- **2026-12-09** — Raspberry Pi Zero 2 W, first steps (epic mynos-b66o,
  branch zero2w). QEMU's Pi 3 A+ (`MACHINE=raspi3ap`, 512 MB: 448 the
  ARM's, as a Zero's with `gpu_mem=64`; 362 MB free at the shell): lane j
  runs the Pi 3's section there too, the console, the graphical session,
  the SD card, the power off (mynos-b66o.1). `sdhcid` split into the card
  (`services/sd/sdcard.c`) and its controllers (`sd.h`'s `struct
  sd_host`: `sdhci.c`, `sdhost.c`): a Pi 3's or Zero's card on the Broadcom
  SDHOST, as on Linux, the Arasan SDHCI left to the Wi-Fi (the SDHCI if
  the SDHOST finds no card and there is no Wi-Fi); checked on QEMU raspi3b
  and raspi3ap, the Pi 4's still on the SDHCI (mynos-b66o.3; the board
  still to try).
- **2026-12-09** — `sdhcid` says which step of the card's identification
  failed, and the controller's registers then (`struct sd_host`'s `diag`),
  for the first boot on a Zero 2 W (mynos-b66o.2). Suites not yet green on
  zero2w: i386 and x86_64 failed ariadne, spawn, pkgjs (x86_64 also trace,
  files, sh) and aarch64's lane h hung in the IPC pair, under a machine
  loaded by three suites and another QEMU; to run again before merging
  into next.
- **2026-12-10** — USB on a Pi 3 and Zero 2 W, the design
  (doc/decisions/usb.md, choice 8): usbd split into a common part and
  one per controller (`struct usb_hc`: xHCI, DWC2), more than one
  controller at a time; the DWC2's steps (mynos-b66o.5-.7).
- **2026-12-10** — usbd split (mynos-b66o.5): the common part
  (`services/usb/usbd.c`) and its controllers through `struct usb_hc`
  (`usbhc.h`): `xhci.c` (the code of before) and `dwc2.c`, a Pi 3's and
  Zero 2 W's DWC2 (control, interrupt and bulk transfers, its port; no
  split transactions, no isochronous yet). QEMU raspi3b/raspi3ap: a
  keyboard and a mouse behind QEMU's hub, a stick through umsd; lane j
  types a line on raspi3ap's USB keyboard. The board still to try.
- **2026-12-10** — The suite's Ariadne section has its own limit,
  `WAIT_ARIADNE` (40 s), and stops at its last line: on x86_64 its checks
  took 13.9 s on an idle machine, past `WAIT`'s 15 under the lanes, and
  the section failed though every check passed.
- **2026-12-10** — Remote IPC across the MyNOS network (mynos-o6qh.7):
  the owner's demo with Alessandro found that `ipc trust` cannot see a
  member (ipcd's broadcast does not cross `wg0`). Now `net join` and
  `net members` give the hub the machine's ipc key, the hub hands the
  members' keys out, and `net` writes them in `/disk/ipc/peers` (its
  own block); ipcd announces itself to the trusted machines' addresses
  too. The MyNOS network window: a member's exports with Import, Share
  files and Share screen. `tools/wg-join-test.sh`: b shares its files,
  qemu lists and imports them with no `ipc trust`, 27 of 27; tried in
  the graphical session with two MyNOS. Checked: the three builds,
  lanes c and e.
- **2026-12-10** — The native compiler on the 64-bit builds' disks by
  default (the owner): a whole `tools/build-x86_64.sh` or
  `build-aarch64.sh` ends with `tools/build-toolchain-mynos.sh` and
  `tools/toolchain-to-disk.sh`, which copies `/disk/ocaml` only when it
  changed (`/disk/ocaml/.sum`), makes a disk under 256 MB larger first,
  and leaves a disk in use as it is; `TOOLCHAIN=0` without it. So
  `pkg optimize` and the Packages window's Optimize work on x86-64 and
  AArch64 in QEMU after a build (doc/decisions/ocaml-native.md).
- **2026-12-10** — Lane h's IPC pair no longer waits 40 minutes when
  the two machines are not paired (mynos-bi6o): the cause, in agent1's
  logs, was keys lost while B's console was busy ("ipc trust" without
  its " a" only listed the machines). `ipc trust` is typed again once if
  its question does not come; not paired, or B refusing A's first link,
  is a FAIL and the rest of the section is skipped. And
  `ARCH=x86_64|aarch64 tools/run-tests.sh` from the sources runs in that
  architecture's tree, the scripts synced, as run-tests-all.sh does:
  from the sources it gave QEMU the i386's ocamlrun (the 64-bit kernel
  refused it, init never started, the lane waited without end) and made
  its disks where QEMU did not look. Checked: lane g on i386 and x86_64,
  lane h on aarch64.
- **2026-12-10** — Each processor's load (mynos-vva4): a runtime
  primitive, `caml_mynos_cpu_times`, over the kernel's counters
  (kstat.h, `MYNOS_TRACE_COUNTERS`: the cycles now and each processor's
  cycles in its idle thread), behind a module of its own, `Cpus` (as
  `Machine`: a bytecode program names the primitives of every module it
  links). `top` prints a line `CPU0 12%  CPU1 3% ...`, `htop` a meter for
  each processor (two columns from three on, as Linux's htop),
  `sysmonitor` a bar for each under the processors' graph; the total is
  their average, in cycles, no longer the idle process's ticks. utils 1.4
  and sysmonitor 1.2 (not published) are linked against this tree's
  primitives with a `MIN_MYNOS`: no fallback for an older MyNOS (the
  owner: everything is in development). Lane g checks it on x86-64 and
  AArch64: with a loop of sh's in the background, one processor of four
  at 85% or more and the other three at 25% or less. Lane g's media
  command line now waits for up to 240 s, not 90: on the emulated i386
  Ariadne's checks and mediatool's took more, and the boot ended before
  ringtest's and the sound's checks (they failed on main too).
- **2026-12-10** — i386's IDT: vector 11 (segment not present) gets its
  handler, which it never had (a #NP became a double fault), and vector
  19 (SIMD floating-point exception, enabled by `fpu_init`) one of its
  own instead of `int_null`'s `iret`, which ran the faulting instruction
  again: under KVM a program dividing by zero with the exception
  unmasked stopped the system. tests/abi checks it (real under KVM;
  QEMU's emulation raises no SIMD exception) (mynos-sz9z).
- **2026-12-10** — `top` counts the rows its lines take on the screen,
  as wide as they are: its first line, longer than 80 columns with four
  processors, went on in a second row, the screen scrolled and the line
  was lost at each redraw (utils 1.4, not published). sh's `ls` colours
  its names on the terminal, as Linux's `ls`: directories blue, programs
  green; into a file, a pipe or `$(...)` plain text (the owner; manual 7
  and 13). With v1.x's IDT fix merged (mynos-sz9z), the whole suite on
  the three architectures passes.
- **2026-12-10** — utils 1.4 and sysmonitor 1.2 published (mynos-packages
  af198bc, from 94132a01): each processor's load, top's first line kept
  on the screen; `min_mynos` 1.0.1+1069. The other packages unchanged.
- **2026-12-11** — README: a section on the kernel tutorial, which lives
  on its own branch, `tutorial`, made from `v1.x` (the book's 32-bit
  kernel): switch to that branch first (mynos-eq6p; merged from v1.x).
- **2026-12-11** — A MyNOS whose clock is a week behind still joins the
  MyNOS network (mynos-e451): timed (Alessandro's) sets the clock by NTP
  before WireGuard's handshake is refused for an old TAI64N; checked by
  `tools/wg-join-test.sh` (QEMU started with `-rtc` a week ago, /disk/ntp
  on the host's NTP server: the clock set, then a handshake and a ping),
  27 of 27. `net join CODE HUB:PORT` takes the hub's join port (the
  WireGuard port is the one before it). The test is the suite's lane k
  (mynos-o6qh.8: podman, the mynos-wg image and /dev/net/tun; skipped
  without them). The guide and the manual name the Applications entry
  "nettools".
- **2026-12-11** — The Packages window searches (mynos-c332): a field
  above the list keeps the packages whose name, description or category
  has the words, as `pkg search` (both through `Pkgdb.about`), the
  categories open and the empty ones left out; typing anywhere in the
  window types there, Enter chooses the first found, Esc empties it.
  Lane i types "windtree", installs it with the window's Install and
  checks `pkg list -i`. Manual 10.14.
- **2026-12-11** — Whole suite on next (1666d56e), the first periodic
  run: i386 374/376, x86_64 374/377, aarch64 399/401. Fixed in the
  suite: the Files window's copy check read `ls`'s colours (main's,
  merged: `ab/` in blue was not `ab/`), the escapes taken away first;
  lane d waits for the Files window's content ("/ RAM disk" chosen among
  its places: loaded, the window stayed white for seconds, and the
  System window under it has a header where Files has its); a `waitpx`
  that runs out says so in the log and keeps the screen (SHOTS); lane i
  types `pkg list -i` with the index's `cat` on one line (keys typed
  while it printed were lost on x86_64). Then: i386 375/375 alone,
  aarch64 406/408 (abi's freed channel under load, mynos-pzu8).
- **2026-12-11** — tests/abi's freed-channel check waits for its thread
  to be in `recv` (the channel busy) instead of 300 microseconds: under
  load the thread came late and its `recv` found the channel already
  gone, invalid rather than broken (mynos-pzu8). The check prints what
  it saw when it fails. The kernel unchanged.
- **2026-12-11** — From the owner's second test with Alessandro (the
  MyNOS network, remote IPC from the window): `ipc unimport MACHINE
  SERVICE` and Remove in the network window (mynos-txii): registry/1's
  request `unregister`, the name given back by the process that
  registered it, ipcd frees the proxy's port; lane h takes a/whoami
  back and imports it again. The Services window describes another
  machine's services apart, up to 10 s each, added as they answer, and
  has Refresh (mynos-a51u: ale/display's first call opened the SSH link,
  past the 1 s limit, and was left out). The network window starts
  `sshd` only when this machine shares something (mynos-113n: a click on
  a member printed "nobody may log in").
- **2026-12-10** — msx 2.7 and zxspectrum 1.6 (mynos-ccb.1-5; made as
  2.5 and 1.4 on retro, numbers next had published meanwhile): the
  V9938 finished, each part compared with openMSX 21 on the host. The
  commands take their time, a byte or a pixel at a time as the machine's
  clock goes, CE set until the end, at the speeds openMSX gives (the
  display off, on, on with sprites: measured, within 2%); PAL's frames
  (313 lines, 50 a second) when register 9 asks, `Emu_frontend` pacing
  each machine by its rate now (`hz` a function: zxspectrum's change);
  register 18's adjustment; S#2's EO changing at each frame, the pages
  alternated by EO and by register 13's blinking; SCREEN 7 and 8's VRAM
  interleaved; TR left set after HMMC and BD after a SRCH that finds
  nothing, as openMSX. `tests/msx/rom`: test ROMs (sjasmplus) whose
  results `openmsx.sh` records from openMSX, compared by
  `tests/msx/run.sh`; `vdp.rom` in lane c too (`emutest_msx.byte msx2`);
  register 18 and register 13's page blinking also checked against
  openMSX's pictures. Three of Zeta's recorded MSX2 plays no longer hold
  with the commands' time and are kept off (`# on: none`): adventure's
  run2 and archipelago's run, found when the commands were instant
  (mynos-qe3k: their searches again), and landfall's descent, whose
  Descent starts 12 frames later than msxdsl's on openMSX (65 frames
  against 53; mynos-eohz). doc/decisions/retro-emulators.md, section 15.
- **2026-12-11** — Zeta: an image option `raw` (msxdsl's
  `compress=None`), the lines unpacked, a little more ROM and faster to
  load. LANDFALL's Descent cells are `raw`, as msxdsl's: Descent's first
  update 51 frames after its enter (msxdsl's 54, Zeta's RLE 64). The
  descent scenario is on again, anchored on Zeta's own result under msx
  2.5 (the boss down with 750, Caves with 2 lives): msxdsl's ROM no
  longer loses the game at 490 either (mynos-eohz). Adventure's and
  archipelago's plays are still off (mynos-qe3k). zeta 0.8 for `raw`.
  retro merged into next (the owner, 2026-12-11: the packages are
  published from next now, main being behind it): msx 2.7, zxspectrum
  1.6, zeta 0.8 over next's 2.6, 1.5, 0.7.
- **2026-12-11** — msx 2.7, zxspectrum 1.6 and zeta 0.8 published
  (mynos-packages b7f64ed, from next 0c967686), on the owner's go: only
  those three, every other package as it was (a hand-made PKG_SRC: the
  published index.json with their entries replaced). msx and zxspectrum
  native for AArch64 too, for 2.0 and for 1.0; 1.0's built from dbdc045c
  with Gamepad added (local branch gen10-gamepad 6144411c: msx and
  zxspectrum need it since 433763dc). Both tried in QEMU AArch64, each
  generation's MyNOS installing them from a local copy of the repository
  and running their benches (MSX2 westen 100 frames a second on 2.0, 109
  on 1.0). pkg-publish.sh would have put ariadne 0.11 in index-1.0.json
  (it needs 2.0.1's primitives) and deleted 0.10's archive: both kept as
  they were; the natives uploaded by hand, no release asset deleted.
- **2026-12-11** — `tools/pkg-publish.sh` (mynos-g9m1): each
  generation's index lists the bytecode packages that run on it (their
  `min_mynos`, and their primitives against
  `tools/primitives-GENERATION.txt`), else keeps its own entry and
  archive; with NATIVE only the published packages' old release assets
  are pruned; `DRY_RUN=1` publishes into a copy of the clone and prints
  what would change. `tests/pkgpublish/run.sh` (host, gh stubbed): all
  checks passed.
- **2026-12-11** — zeta 0.9 and qemacs 6.5.2-3 published
  (mynos-packages 80ec46d, from next e54a0174), on the owner's go: Zeta's
  Spectrum loading screens and ZX0-compressed pictures, ZX0's licence
  (BSD 3-clause) in the package; QEmacs's Zeta mode with `loading`. Zeta
  tried in QEMU first (i386, KVM): MyNOS installed 0.9 from a local copy
  of the repository and its `zt` built Knossos (128K, the loading screen,
  the three ZX0 pictures) and Hello. pkg-publish.sh for the bytecode
  (PKG_SRC: the published repository, zeta's entry replaced), the three
  older archives it removed (msx 2.5, zxspectrum 1.4, zeta 0.7) kept;
  QEmacs's archives uploaded by hand, no release asset deleted. Every
  other package as it was (the indexes diffed entry by entry).

- **2026-12-14** — zxspectrum 1.7, msx 2.8, zeta 0.11 and qemacs 6.5.2-6
  published (mynos-packages a313123), on the owner's go: the cheats (Zeta's
  `cheat`, `zt build` writing GAME.pok; the emulators' poke screen, F2);
  QEmacs's Zeta mode knows `cheat`. For MyNOS 2.1 (built from next
  c8e8f9f7): the three bytecode packages, msx and zxspectrum native for
  AArch64, qemacs for i386, x86_64 and aarch64; for 2.0 qemacs only
  (revision 4's tree, next e54a0174, with zeta.c from c8e8f9f7). 2.0 keeps
  zxspectrum 1.6 and msx 2.7: its zeta 0.9 writes no .pok. Tried in QEMU
  (i386, KVM) on next's MyNOS first: pkg installed zeta 0.11, msx 2.8,
  zxspectrum 1.7; zt built Knossos (128K) and its knossos.pok, the eight
  cheats. The indexes diffed entry by entry (2.1's categories put back),
  the archives' hashes checked against them; no archive or release asset
  deleted.
- **2026-12-13** — zeta 0.10 and qemacs 6.5.2-5 published (mynos-packages
  fade59c), on the owner's go: Zeta's AY songs with tones (Vortex Tracker
  samples), the echo and packed songs (ZX0), the Spectrum isometric rooms;
  QEmacs's Zeta mode knows `fall` and `bound`. zeta 0.10 for MyNOS 2.1 only
  (index-2.1.json: built from next 0873ab7b, its paths /usr/local's; 2.0
  keeps 0.9); qemacs for 2.0 (revision 4's tree, next e54a0174, zeta.c from
  next 0873ab7b) and for 2.1 (next 0873ab7b), i386, x86_64 and aarch64, the
  archives uploaded to native-2.0 and native-2.1 by hand. Tried in QEMU
  (i386, KVM) first: on next's MyNOS, pkg installed both, zt built Knossos
  (128K: tones, echo, packed songs) and Hello, qe ran; on 2.0.1 pkg
  installed qemacs 6.5.2-5 and qe ran. The three indexes diffed entry by
  entry (pkg-publish.sh's 2.1 index lost its categories: put back); no
  archive or release asset deleted.
- **2026-12-12** — qemacs 6.5.2-4 published (mynos-packages f0d05d1), on
  the owner's go: QEmacs's Zeta mode knows `slide`, `blocked`, `face_at`
  (and `loading`). Built from revision 3's tree (next e54a0174, its
  `/disk/pkg` prefix and libmynos, as installed devices run it) with
  zeta.c from next dc04f395, for i386, x86_64 and aarch64; the archives
  uploaded to native-2.0 by hand, qemacs's entry alone replaced in
  index-2.0.json (the three indexes diffed entry by entry), no archive or
  release asset deleted.
- **2026-12-11** — The file system's names decided
  (doc/decisions/filesystem.md, mynos-ewyy, with the owner on an RFC):
  the mount table a service, `mountd`, with a namespace per process
  that covers the registry's names too; Unix's hierarchy (`/etc`,
  `/etc/secrets`, `/home/user`, `/var`, `/usr/local`, `/mnt`, `/net`),
  `/disk` gone; no compatibility (development disks, rebuilt on an
  agreed day); and five things only MyNOS has, all in the first version:
  an agent's namespace widened on approval, the MyNOS network as
  folders, every typed service a folder (svcfs), secrets with a keeper
  (secretsd), mounts in the tracer. Steps: mynos-ewyy.1-.8.
- **2026-12-11** — Linux mounts MyNOS's `/disk` with sshfs (mynos-rvp5,
  part 1): `tools/sshfs-test.sh` (the suite's lane k, where sshfs and
  /dev/fuse are) mounts it from the host through nettools' sshd and
  checks reading, writing, appending, cutting short, folders, renaming
  (over a file too), removing and a megabyte, then mounts again; 18 of
  18. Found: an SFTP read answered with what one `input` gave, short in
  the middle of a file, which sshfs took for the file's bytes there; the
  read is now filled to the length asked unless the file ends. MyNOS
  mounting another machine (sshfsd) is the file system's step 3,
  mynos-ewyy.3.
- **2026-12-11** — The Zero 2 W on the board (epic mynos-b66o, the
  owner's tests): HDMI, the shell, `gui`; /disk on the SD card through
  the SDHOST (b66o.3: a multiple read's stop before the controller's
  state; a long response's CRC7 checked); USB on the port (b66o.5) and
  behind a USB 2 hub (b66o.6: split transactions, an interrupt
  endpoint's complete-split at once); the Wi-Fi (b66o.4: CYW43436 with a
  Cortex-M3 in wifid, WPA2, DHCP; wifid and netd wait 90 s for /disk and
  the Wi-Fi); the HDMI's sound through the VideoCore's AUDS (b66o.8:
  vchiqd's vcaudio/1, soundd's vcout.c); OCaml's native compiler on the
  card, pkg optimize. JOURNAL-next, the five entries of 2026-12-11.
  Lane j passes.
- **2026-12-11** — The mount table is a service (mynos-ewyy.1,
  doc/decisions/filesystem.md step 1): `mountd` (mount/1: mount, umount,
  bind, list, resolve, unshare), first in `init.rc` with the new
  namespace privilege; `/etc/fstab` on the RAM disk, which has folders
  now (memrofs, `createDisk NAME=FILE`); `fileio.c`'s fixed table gone.
  A namespace per process, a number in the kernel, its parent's at spawn
  and fork (native call 47, `mynos_namespace`), with a generation per
  namespace; libmynos keeps its table and asks `mountd` again only when
  it changed: measured against a question at each path (decision 5: an
  open 10.9 us, 16.3 us asking, 15.1 us before, x86-64 KVM;
  `tests/bench` times open, stat and spawn now). The registry's names
  per namespace. Commands `mount`, `umount`, `bind`, `df`, `ns` (`df`
  left utils: 1.5). Lane a: `tests/mounts`. Manual 7.10, 18.1, 13, E.19.
  On branch `fs` (the owner: the whole epic stays there until it is done
  and tried). Whole suite on `fs`: aarch64 407/407; i386 381/383 and
  x86_64 381/384, the failures two of this work's (utils 1.5 expected,
  the recorder's open flags), fixed and checked again with lanes e and
  g, and x86_64's spawn, which runs out of its 120 s on `next` too.
- **2026-12-11** — The hierarchy (mynos-ewyy.2, doc/decisions/filesystem.md
  step 2, on branch `fs`): the disk is mounted whole at `/mnt/disk0`, its
  folders bound to `/etc` (`/etc/secrets`), `/home` (`/home/user`, the
  user's and `HOME`), `/var` and `/usr/local` (`pkg`'s `bin` and `pkg`,
  the native compiler, the Wi-Fi firmware); `/disk` is gone from every
  program, script, test, guide and the manual (the book is frozen;
  JOURNAL, STATUS's log and the decisions keep their history). Where
  each file went: the decision's table. `tools/disk-folders.sh` makes a
  disk's folders (`system/disk.img`, the suite's FAT images, the Pi's
  card, the PC's stick). The Files window, the file picker, sysmonitor,
  `df` and the FAT case rule read the mount table instead of a list of
  their own. A disk made before this has none of the folders: the day
  of the change makes new disks and publishes the packages again.
- **2026-12-11** — Mounted while running (mynos-ewyy.3, on branch `fs`):
  the disk's `fatfs` starts a `fatfs` of its own for each drive that
  comes after it (`fatfs.byte usb0`, at `/mnt/usb0`; unmounted when the
  drive is taken out); `sshfs` (nettools 1.12) mounts another machine's
  folder over SFTP at `/net/NAME` (`sshfs -u NAME`), mynos-rvp5's second
  part. `Mount` no longer has the namespace primitive (`ns` has it), so
  that packages may use it. The suite: a stick put in and taken out on
  aarch64's USB boot (QEMU's monitor), and the machine mounted on itself
  with sshfs in the IPC boot. Whole suite on `fs` for steps 2 and 3: all
  passed but the new checks, whose lines did not reach the log and whose
  USB boot had no disk of its own (the stick became the disk); both
  fixed and checked again (lanes b and j); x86_64's spawn, at its 120 s.
- **2026-12-11** — The file system's proposals (mynos-ewyy.4-.8, on branch
  `fs`; the owner chose that the services check their callers): A,
  confined namespaces from profiles (`/etc/profiles/task`), `ns -p`,
  agentd's tasks confined in `/home/user/agents/task-N`, a mount or bind
  there asked of a person; tmpfs, fatfs and sshfs hold a confined caller
  to its table (`Fsguard`, mountd's `view`, the kernel's namespace of
  another process's generation); B, an import of a file service mounted
  at `/net/MACHINE/disk` (the exports found by themselves: not yet); C,
  svcfs at `/svc`; D, secretsd keeps `/etc/secrets` (fatfs gives the
  disk's etc/secrets to it alone, rules by the kernel's name and init's
  children, a confined caller asks a person); E, resolve and mount marks
  in recordings. nettools needs this tree's primitives (sshfs's check):
  its min_mynos goes with the day of the change.
- **2026-12-12** — An agent's task has a `/tmp` of its own (mynos-k633):
  the task profile binds `/tmp/$TASK` at `/tmp` (tmpfs has folders
  since mynos-0bvw: the decision and the manual's 7.1 and 7.3 said
  otherwise, fixed), agentd makes `/tmp/task-N` and gives `TASK`, and the
  agent's temporary files and tools find a task's `/tmp` there; a
  profile's line with a variable not given is left out. secretsd passes
  fatfs's errors on as they are (a folder's stat was `invalid`: sshd
  ended). Lane b: a folder bound from a fence on a yes (the guide
  agent-fence.md).
- **2026-12-12** — The queue after step 4 checked: a task's own /tmp
  (mynos-k633), ipcd holding a confined program's fs/1 requests to its
  folders (mynos-ma7e), a trusted member's exported disk at /net/NAME by
  itself (mynos-5igf). Whole suite on fs: x86_64 407/407; i386 406/407,
  aarch64 430/436, then lane c on i386 and lane h on aarch64 green after
  two waits made longer (the viewer's boot prompt, 60 s; A's graphical
  session before B's window, 25 s × slow).
- **2026-12-12** — The RAM disk in Unix's folders (mynos-ewyy.9, the
  owner: `ls /` showed some 250 files): `/sbin` init and the services,
  `/bin` the commands, `/lib/ocaml` the OCaml interfaces and libraries,
  `/share` fonts, pictures, texts and the CA certificates. A bare
  program name is looked for in `/sbin`, `/bin`, then the root (the
  test RAM disks); `PATH=/usr/local/bin:/bin:/sbin`,
  `OCAMLLIB=/lib/ocaml`; 215 names rewritten in 61 files.
  `mynos-lib/ocaml`'s media rules name `gfx.cmi` and `display.cmi`.
- **2026-12-12** — A shell starts in the user's home: `sh -l`, a login
  shell, for the console (init.rc) and the Terminal; the manual's
  prompts are `mynos:/home/user$`. After the RAM disk's folders: the
  OCaml shell's library is `/lib/ocaml`, the tour's lessons name
  `bin/hello.byte` and the others, sh's crashed-package check is
  `/usr/local/pkg`'s. The suite: the GUI tests' disks get the local
  repository's url again (since step 2 `mmd ::/local/pkg` failed and the
  chain stopped: pkg fetched GitHub's Studio, of `/disk`), top's check
  takes a processor's worth on one or two processors, ssh-keygen and
  A's session waited for. Whole suite on the three after the folders and
  sh -l, then lanes b, d, g, h on the three: green. Fsguard's cost
  measured (`tools/bench-fsguard.sh`, the decision's "The cost of the
  check"): nothing measurable outside a fence, about 5 us an open on
  tmpfs inside one; ipcd decodes only a confined caller's messages.
- **2026-12-12** — The System window, a recording's call between two
  processes of one row too long for the window (studio(60), which
  served calls, beside memrofsd among the services): the row scrolled to
  show both when they fit, the server otherwise; an end still out of
  sight ends at its row's arrow tab, its name above the kernel there
  (the arrows went past the window's right edge). Lane d passes.
- **2026-12-12** — Managing the services (mynos-td2l,
  doc/decisions/service-management.md): init.rc in two phases (`await
  disk`; the first essential: restarted, never stopped nor off), what
  starts at boot in `/etc/services` (`service on|off|default`), the
  drivers turned on or off at boot only, `needs` lines said when one is
  stopped or turned off; supervisor/1's `details`, `on`, `off`,
  `default`; logd (svclog/1, svcout): each service's lines, from the
  kernel's log and its output, in `/var/log/services`; sh's `service`
  (list, status, log); the Services window's Manage tab; nettools 1.13's
  sshd and ipcd as services off at boot (MANUAL_SERVICES,
  package.json's `manual_services`), started by the network window
  through init; httpd waits for its port at start (`service restart
  httpd` left it ended). The boot's pids changed once. Follow-ups:
  mynos-q03m (sshfs mounts and Studio's services at boot), mynos-32ji
  (processes named after the command).
- **2026-12-12** — Processes shown by the command they run (mynos-32ji):
  nettools 1.13, utils 1.6 and mount (umount, bind, ns, df) name their
  main thread after their command, and ps, the System window, top, htop
  and sysmonitor 1.3 show that name (Thread_info.shown_name): sshd, ipcd,
  grep, df. The kernel's name, the program's, stays the identity
  (secretsd's rules): making the thread's name the process's let a
  service call itself llmd.
- **2026-12-12** — next into main (1d3fe067), after the whole suite on
  the three architectures (i386 419, x86_64 420, aarch64 447 ok; its one
  failure, the contract net's spread under load, passed alone:
  mynos-0ffz; spawn's 120 s, mynos-t3l2, did not show). nettools 1.13,
  utils 1.6 and sysmonitor 1.3 published for 2.1 (mynos-packages
  b5308e2). Process identity for the secrets analysed: mynos-ga6n.
- **2026-12-13** — `tools/make-sd-raspi.sh`: a card's folder (an update,
  or an empty FAT partition with an empty `kernel8.img` on it) works
  again: the disk's folders were named after their first use, and
  `set -u` stopped the script ("disk_folders: unbound variable"); found
  making a Pi 500's card.
- **2026-12-13** — The Pi 5's and 500's cards at the firmware's 16 bits
  a pixel again: with `framebuffer_depth=32` (88608c6d) the owner's Pi
  500 booted and ran but its HDMI stayed black (JOURNAL-next; 32 bits:
  mynos-lm9z.15). Opened from its logs: the Wi-Fi deauthenticated every
  64 s (mynos-lm9z.16), the placeholder MAC address (mynos-lm9z.17).
- **2026-12-13** — Pi 5 and 500 at 32 bits a pixel again, the colours
  without RGB565's banding: the kernel's console and displayd write
  their pixels opaque (the firmware's plane is ARGB: alpha 0 was a black
  screen). Seen on the owner's Pi 500 (mynos-lm9z.15 closed).
- **2026-12-13** — basic 1.2: its start screen asks llmd for the model
  (the default profile's name) instead of looking for
  /etc/secrets/llm.env, which secretsd shows to llmd only: it said
  "Model: none" on the owner's Pi 500 (JOURNAL-apps).
- **2026-12-13** — sysmonitor 1.4: the file systems in rows, clear of a
  Pi's line (2.1's five mounts ran over each other on the owner's Pi
  500; JOURNAL-apps).
- **2026-12-13** — wifid: the firmware's keep-alive (a null frame every
  20 s, as bcmdhd): an idle Pi was deauthenticated every 64 s by the
  owner's access point (mynos-lm9z.16 closed); at a deauthentication the
  last 20 s of frames go to the log.
- **2026-12-13** — next into main (4ccc683d), after the whole suite on
  it, one architecture at a time: i386 419/419, aarch64 455/455, x86_64
  420 and 1 failed (the contract net, mynos-0ffz: a timing flake, seen
  on x86_64 alone too). The three at once on this machine failed 8, 14
  and 17 checks by timing (spawn, the graphical session, sh's Ctrl-Z,
  the fence's approve), all passing alone.
- **2026-12-13** — README rewritten, shorter (315 lines to 187): the
  history kept (an experimental OS for 32-bit x86, 2002-2004), then what
  it is now (i386, x86-64, AArch64, the Raspberry Pis), what makes it
  different, how to try it, the documentation; the usage details left to
  the manual.
- **2026-12-13** — zt run starts a native package's emulator (2.1's msx
  and zxspectrum on a Pi) through its command's #! line: it said the
  package was not installed (JOURNAL-apps). Not published: zeta's next
  version carries it.
- **2026-12-13** — The System window: a click on a row's arrow scrolls it
  by a page (it did nothing; only the wheel scrolled), seen on the
  owner's Pi 500 (JOURNAL).
- **2026-12-13** — Print Screen in the graphical session: a screenshot
  in /home/user (consoled sends it to displayd as CSI 57361 u; elsewhere
  the key is what it was). Manual's SCREENSHOT; JOURNAL.
- **2026-12-17** — msx states hold the Z80's HALT, EI and Q and the PSG's
  latch (state version 3; versions 1 and 2 still read, their HALT
  guessed from the PC): a state loaded into a halted machine no longer
  resumes a byte late at the next interrupt (mynos-kwex). tests/msx: all
  checks passed.
- **2026-12-17** — adventure.zt's run2 (MSX2) and archipelago.zt's run
  found again for the V9938's timed commands and back on
  (mynos-qe3k): the searches kept in tests/zeta/search (a beam search
  in native code over Msx.state, new in msx 2.8; README there).
  tests/zeta: adventure and archipelago all ok.
- **2026-12-22** — QEMU 11.2.0 is a native package for the 64-bit MyNOS
  (mynos-2hbb, `ports/qemu`, `doc/decisions/qemu.md`): a PC in a window,
  with network, sound and disks; Alpine Linux, FreeDOS, Tiny Core and
  MyNOS itself boot in it. libmynos gained eventfd, dup, pread, pwrite,
  readv, writev, fsync, ftruncate (longer only) and non-blocking connect
  (`tests/net/fdio.c`). Published 2026-12-22 (generation 2.1).
- **2026-12-22** — Claude Opus 5.6 (`claude-opus-5-6`) the Claude profile's
  model, the owner's decision, in llm.env.example, the manual (chapter
  12) and doc/decisions/llm.md (a section on it): llmd unchanged (no
  schemas sent, thinking blocks sent back unchanged, agents' histories
  append-only); Opus 5.6 needs 30-day data retention. Each llm.env
  changes LLM_CLAUDE_MODEL itself.
- **2026-12-22** — Kernel, 64 bits: the numbers it prints have room for
  64 bits (video.c's MAX_INT_LEN 11 -> 24): a program touching a
  16-digit address made it overrun its stack while saying so, a PANIC
  on AArch64. Found on branch posix (mynos-otuj), checked by tests/abi
  (lane a). i386, and so v1.x, never had it.
- **2026-12-22** — Branch `posix` (mynos-otuj, `doc/decisions/posix.md`),
  phase 0 and part of phase 1. A C program takes from libmynos only the
  functions it reaches (`--gc-sections`: an empty one's code 91 to 62 KB on
  x86-64). `tools/posix-gaps.py` lists what of musl MyNOS cannot answer.
  libmynos gained dup2 and dup3 on any number, pipe and pipe2 (with poll
  and O_NONBLOCK), files and pipes that a fork's child keeps (one
  position for both), ftruncate that cuts, file locks (F_SETLK,
  F_OFD_SETLK, flock), getcontext and its kin, remove, tmpfile; fs/1
  requests 11 to 15. fatfs: a hole past the end of a file is zeros. The
  kernel's 64-bit numbers no longer overrun their buffer (a wild address
  in a program was a PANIC). `tests/posix`, on tmpfs and a FAT disk, all
  checks passed on the three architectures. Not merged into `next`.
- **2026-12-22** — Branch `posix`, more of phase 1 (mynos-otuj.2):
  sockets kept by a fork's child (net/1 requests 22 and 23: a socket may
  be several processes'), `socketpair` and `AF_UNIX`, `mkfifo`,
  `posix_spawn`, `popen`, `system` on it, `epoll`, `timerfd`, `vfork`.
  `tests/posix`: 116 checks on tmpfs and as many on a FAT disk, all passed
  on the three architectures; `tests/net/forksock.c` for the sockets (lane
  e). To do in phase 1: signals (mynos-uqn), `/dev/null` and the like,
  `freopen`, `statvfs`.
- **2026-12-22** — Branch `posix`: signals, phase 1 (mynos-uqn,
  `doc/decisions/signals.md`, "As implemented"): `sigaction` and `signal`,
  masks, `kill` between programs, `sigwait`, `signalfd`, `alarm`,
  `setitimer`, `timer_create`; handlers run in a thread of the program's
  (libmynos's `signals.c`), the kernel tells it by a semaphore (native call
  48). Ctrl-C is SIGINT: a program that handles it goes on, a second one
  within a second ends it; a terminal window sends SIGWINCH. `tests/posix`:
  137 checks, on tmpfs and a FAT disk, all passed on the three
  architectures.
- **2026-12-22** — Branch `posix`: the library's part of phase 1 is
  complete (mynos-otuj.2): `/dev/null` and its kin, `freopen`, `statvfs`,
  `truncate`, the `*at` functions, `readlink` (so musl's `realpath`
  works), `chmod`, `chown` and `utime` that do nothing. `tests/posix`: 145
  checks, on tmpfs and a FAT disk, on the three architectures.
- **2026-12-22** — Branch `posix`, phase 2 (mynos-otuj.3,
  `doc/decisions/pager.md`): files' pages kept once in pagerd and mapped by
  all who map the file; `MAP_SHARED` seen by every process, `MAP_SHARED |
  MAP_ANONYMOUS` across a fork, `shm_open`, `memfd_create`; fs/1's request
  16, a file's identity and version. The kernel's pager has four operations
  more. `tests/posix`: 154 checks, on tmpfs and a FAT disk, on the three
  architectures. The suites have not run on it yet.
- **2026-12-22** — Whole suites on next with `posix`'s phases 0 to 2
  (db9e47cb): i386 passes but for Ariadne's two rotations (mynos-iury);
  x86-64 had five failures in sec_ipc and sec_ipc_pair, all passed when the
  two lanes ran again: the tests' waits (JOURNAL-next), corrected.
- **2026-12-23** — The same, with the corrected tests: AArch64 passes whole
  (491 checks; a first run beside other emulators had four failures, a key
  typed before the prompt lost, mynos-8nx6, and three in the graphical
  session); x86-64 passes whole but for one check of the graphical session,
  the test's own (one pixel, JOURNAL-next), corrected and passed on that
  run's screens; i386's lanes b and h pass.
- **2026-12-23** — Branch `posix`, phase 3 (mynos-otuj.4,
  `doc/decisions/loader.md`, "As implemented"): dynamic programs, shared
  libraries and `dlopen`, by `/lib/ld-mynos` and `/lib/libc.mynos.2.so`,
  the kernel unaware of them; pager/1's request 8 (`map_at`). fatfs removes
  and replaces a file that is open. `stat` gives a file's number.
  `tests/dyn` and `tests/posix` pass on the three architectures. A start: 2
  to 4 ms, a static program's 1 to 2 (KVM). No program of the system or
  package is dynamic yet. The whole suites: x86-64 461 checks passed and 3
  failed, i386 461 and 3 (Ariadne's rotations, mynos-iury, counted twice,
  and rfbtest), AArch64 475 and 18, on a loaded machine; run again on a
  quiet one, the lanes with the others pass (keys typed ahead and lost,
  mynos-8nx6, were most of them). One was the test's own, corrected: it
  asked for the day after the one on which the suite ended, not began.
  Tried with a program not ours, QuickJS-ng's `qjs` as released, its
  library shared and its C modules loaded with `dlopen`: it runs on the
  three architectures, and found two defects, corrected (`__getauxval`
  hidden on AArch64; a library with thread-local data loaded while threads
  run). What it still misses is `execve`, symbolic links, files' times.
- **2026-12-23** — Phase 3 into `next`, by the owner's decision
  (mynos-otuj.4 closed): the dynamic loader, the shared libc, `dlopen`.
  With next's own commits merged (the lock on `/dev/null`, QEMU without its
  workarounds): the three builds, and every lane on the three
  architectures, in two halves; every check passes but i386's rfbtest in a
  first run beside x86-64's (mynos-qyz8), which passed when lane c ran
  again alone. Phase 4 (`execve`, synchronous signals, process groups) is
  Alessandro's: mynos-tlvd.
- **2026-12-23** — `next` into `main` at 4d39ce3f, by the owner's decision.
  Keys typed ahead reach the shell (mynos-8nx6): a line begun while a program
  runs was kept by the console and cleared at the next prompt; now consoled,
  the Terminal window and sshd hand it on when raw mode begins
  (doc/decisions/console.md). Three checks of it: the shell's section, the
  Terminal window's, `tools/pkg-ssh-test.sh`. nettools (sshd) to be published
  again. The three builds, and every lane on the three architectures, in
  halves: what failed (the i386 and x86-64 ran beside 19 emulators left
  behind by another project) passed when its lane ran again. Not explained:
  one Pi 3 session that did not end, once (mynos-6rmr). A check of
  the graphical section was wrong and is corrected (a closed window). The
  test container on the owner's PC was older than its recipe, without ssh:
  the pkg-over-SSH check was passed over there without a word; built again.
- **2026-12-23** — `execve` (mynos-tlvd, first part; `doc/decisions/exec.md`):
  a process becomes another program, its pid, children and descriptors kept,
  close-on-exec honoured, on the three architectures; the native call `exec`
  (49). Not kept: eventfds and epolls, the mask of blocked signals.
- **2026-12-23** — POSIX pseudo-terminals (mynos-67e9;
  `doc/decisions/pty.md`): `openpty`, `forkpty`, `posix_openpt`, `ptsname`,
  `login_tty`, `ttyname`; `/dev/pts/N` is a console service, `ptsN`, that the
  program with the master serves. libmynos only.
- **2026-12-23** — A confined program (an agent's task) had any file of the
  system's through pagerd, which opens what it maps with its own rights:
  pagerd now holds its caller to what its namespace shows, as the file
  services do (mynos-ih0t). Lane b asks for it (`tests/mounts/fsmap.ml`).
- **2026-12-23** — SQLite 3.55.0 as released (`ports/sqlite`, mynos-sj4f; no
  package), a trial of the POSIX layer, and what it found, corrected in
  libmynos and the services: `stat` dropped a process's locks; a read could
  give old bytes; a mapped file made longer; threads and the table of open
  files; an I/O error for the eleventh request waiting at a service; a
  service not found for 2 s (JOURNAL-next). Directories open to read,
  `openat` and its kin from them. On i386 its tests that write more than 8 MB
  in one file of `/tmp` fail: mynos-wwiw.
- **2026-12-23** — A file written and mapped is one file (mynos-pfix;
  `doc/decisions/pager.md`): while processes share it in their memory pagerd
  reads and writes it for all, of a descriptor lent by who has it open
  (fs/1's `lend` and `lent`, pager/1's 9 to 13). A program built before does
  not take part. No kernel change.
- **2026-12-23** — The two entries above into `next`, by the owner's decision
  (mynos-sj4f, mynos-pfix). The whole suite: AArch64 491 checks, none
  failed; i386 and x86-64 whole, then the lanes of the corrections again
  until each check had passed; after merging the console's `O_NONBLOCK`,
  the three builds and lanes a and b. Found on `next` and still open: a USB
  keyboard behind OHCI stops now and then (mynos-qapq).
- **2026-12-24** — ext2, step 1 (mynos-8byl.1): `services/ext2/ext2fs.ml`
  reads ext2 drives, at `/mnt/DEVICE`, a USB stick by itself. Checked on
  images of 1, 2 and 4 KB blocks against the folders they were made from,
  on the three architectures (lane k, `tests/ext2`; the test container has
  e2fsprogs now). `fatfs`'s cache of sectors is a module of its own,
  `Sectors`. A path inside a service may have 1023 characters. FAT stays the
  system's disk; writing: the next line.
  the three builds and lanes a and b. Found on `next`: a USB
  keyboard behind OHCI stops now and then (mynos-qapq, corrected
  below).
- **2026-12-23** — A USB keyboard behind OHCI no longer stops (mynos-qapq):
  usbd's `ohci.c` queues a transfer by moving the queue's tail, not its head,
  which the controller writes back.
- **2026-12-24** — ext2, step 2 (mynos-8byl.2): it writes. Thousands of
  operations at random, judged by `e2fsck` and `debugfs`; the disk as it was
  after any of its writes, repaired without losing what had been written;
  tests/posix on it; on the three architectures (lane k). A disk not left
  clean is read only until `e2fsck`. Links, dates and permissions are step 3.
- **2026-12-24** — ext2, reading and writing, into `next` by the owner's
  decision. Lanes a, b, c, k on the three architectures (a and k again after
  two corrections: FAT's check of the old limit of 255 characters, and
  `createDisk`, static now, that the test container could not run for i386).
- **2026-12-24** — Dates, permissions, second names, symbolic links
  (mynos-8byl.3): fs/1's requests 19 to 24, in ext2fs and tmpfs, the dates in
  fatfs too; libmynos follows links in the caller's own namespace, pagerd
  checks where one leads; Files, `pkg`, `httpd`, sftp and the walkers do not go
  through one. `ls -l` shows them, `cp -r` and `touch -d` are new in `sh`,
  `stat`, `ln`, `chmod` in the package utils (1.7, published the same day).
- **2026-12-24** — ext2's step 3 (dates, permissions, links) checked: lanes a,
  b, c, k on the three architectures, 190, 190 and 183 checks, ext2's 27 on
  each. One failure, i386's `rfbtest`: `vncd` killed out of memory in the
  256 MB machine of that test, one run in four, before this work as well
  (mynos issue filed).
- **2026-12-24** — ext2's step 3 into `next` by the owner's decision, with
  next's 80 commits of the day merged: the three builds, lanes a, b, k on the
  three architectures (124, 123 and 126 checks, ext2's 27 on each). Lane b's
  Ariadne ran out of memory on x86-64 since 26a9b070, on next as well: 160 MB
  for that test, then lane b again on i386 and x86-64, clean. The
  memory is that commit's new check's own (it keeps 60 tables of styles),
  not the browser's: measured before and after, JOURNAL-next.
- **2026-12-24** — next's whole suite on the three architectures, one at a
  time, with ext2's steps 1 to 3 and Alessandro's hardware work of the days
  before: 499 checks on i386, 501 on x86-64, 527 on AArch64, none failed. The
  first round's 29 failures were an old `createDisk`, a race in tests/dyn and
  two suites at once (JOURNAL-next). The whole-system boots of the tests have
  512 MB in place of 256 (mynos-g4hl: vncd does not leak). MyNOX, a Unix
  system as a second image, starts on branch `mynox` (mynos-7wqy).
- **2026-12-24** — utils 1.7 published (mynos-packages 77d556a, index-2.1
  only, nothing else changed), on the owner's go. On a 2.1 system older than
  2026-12-23 `pkg` finds primitives its runtime lacks and tries the sources
  (JOURNAL-apps).
- **2026-12-24** — `tools/mtools.sh`: the disk scripts work on a PC without
  mtools too (a build from scratch stopped at its last step there,
  JOURNAL-next).
- **2026-12-24** — BusyBox 1.38.0 for MyNOS, as released (`ports/busybox`,
  mynos-7wqy.1, MyNOX 0's first step): built on x86-64 with libmynos, tc
  left out; its own testsuite in a virtual machine, 991 passed and 38 failed,
  each failure musl's, the test machine's, Linux's or the lack of `/proc`
  (its README). What is MyNOS's for any port is `ports/target.sh` (the
  compiler and its flags), apart from what is BusyBox's, for pkgsrc's trial
  (mynos-7wqy.7). Four defects it found, fixed for both systems: files on FAT
  0755 and on the RAM disk 0555, so that a Unix shell finds programs in PATH
  (ext2.md's table changed, by the owner's word); a FIFO stays until removed,
  is listed, has its mode (fs/1's `FS_O_KEEP`); `mknod` of a FIFO; a
  program's umask passed on (`MYNOS_UMASK`). JOURNAL-next.
- **2026-12-24** — libmynos's `strptime` with `%z` (mynos-7wqy.10, the
  owner's yes): musl's own with the time zone's offset, which musl's has
  not; BusyBox's `date-timezone` passes. run-qemu.sh starts the test
  container's QEMU on a machine without one, for the x86s as for AArch64.
- **2026-12-24** — `tools/remote-suite.sh`: a branch's last commit built and
  checked on a large machine, the three architectures at once, in some 13
  minutes (an hour here, one at a time); the machines are listed outside the
  repository's files. The first rounds there passed the very same checks as
  here: 499, 501, 527.
- **2026-12-24** — a contract net's parts spread evenly every time
  (mynos-0ffz): a machine that declined as busy is asked again before one
  that has more of the asker's tasks gets another, and a task is counted once
  in a machine's load. None uneven in 256 rounds, 11 in 160 before.
- **2026-12-24** — ext2 as the system's disk, by choice (mynos-8byl.4): the
  owner took the five proposals of `ext2-system-disk.md`. Steps 1 and 2 are
  on `next`: the guard of `etc/secrets` no longer passed by
  capitals on FAT or by renaming `etc` (mynos-5nvd, seen in a machine before
  the fix); and an ext2 disk not left clean is checked and put right by
  ext2fs itself at its start.
- **2026-12-24** — the disks' drivers answer only the system's namespace: a
  confined program could read the raw disk, past every check on files
  (mynos-bn4n). The whole suite on the three architectures: 1571 of 1572; the
  one that failed (a page fetched by the host, x86-64) passed when run again.
- **2026-12-24** — the suite's fetch of a page from MyNOS no longer fails now
  and then (the client gave up an attempt that MyNOS then served,
  JOURNAL-next); not netd's.
- **2026-12-24** — `ata` looks at the outcome of every write (a refused one
  was taken for done), waits for a slow drive 30 s by the clock, resets it and
  asks again (mynos-mii0). Lane a: a disk with a sector that cannot be
  written. (Merged from v1.x.)
- **2026-12-24** — SDL 3 on MyNOS (mynos-ruu2, doc/decisions/sdl3.md):
  `ports/sdl3` builds SDL 3.4.22 as a static library with drivers of
  MyNOS's own (displayd windows, soundd's ring and the microphone), with
  CMake in the mynos-dosbox container. `check.sh` passes on x86-64, i386 and
  AArch64: keys, text, mouse, wheel, the whole screen, a tone, SDL's
  testsprite. No kernel or service change. Wine was looked at first and set
  aside (doc/decisions/wine.md, proposed only).
- **2026-12-24** — SDL 3 uses all of display/1 (mynos-cf9q, the owner's
  word): frames in displayd's two buffers, shown where they are (no copy,
  paced by the display); a mode smaller than the screen as a layer enlarged
  by the display, the mouse mapped back; windows placed by the program; the
  clipboard service as SDL's clipboard; attach and damage only for an older
  displayd. `check.sh` passes on the three architectures with the new steps
  (640x480 on the whole screen, clicked in its middle: 320,240), and
  `bench.sh` gives 2335-2410 frames a second at 1024x768 against 1929-2048
  with the copy, x86-64 under KVM. A Pi's figures still to take.
- **2026-12-24** — SDL 2 programs on MyNOS (mynos-cc9i, doc/decisions/sdl3.md
  "SDL 2"): `ports/sdl2` builds sdl2-compat 2.32.76 static, over SDL 3
  linked in under renamed names (no `dlopen`), with `sdl2-config`,
  pkg-config's `sdl2` and CMake's `SDL2` for ports. `check.sh` passes on
  x86-64: keys, text, mouse, wheel, the whole screen, 640x480 enlarged, the
  clipboard, a tone by SDL 2's callback, testsprite2. i386 and AArch64
  built.
- **2026-12-24** — ScummVM on SDL 2 (doc/decisions/scummvm.md, "On SDL 2"):
  built on `ports/sdl2` (sdl2-compat over SDL 3) in place of SDL 1.2,
  without its OpenGL output; `check.sh` passes on x86-64 (the three free
  games started, drawn and heard), i386 and AArch64 built. Package revision
  2, not published. DOSBox stays on SDL 1.2 (the owner's choice).
- **2026-12-24** — SDL 3's renderer gives a frame that is one texture
  enlarged to the display (doc/decisions/sdl3.md, "A texture enlarged"; the
  owner caught ScummVM's whole screen stretched in software on SDL 2): a
  layer of the window, enlarged by displayd, in place of SDL's software
  stretch. sdl3test --stretch and ScummVM's Lure on the whole screen
  (640x480 to 1024x768 as a layer) checked on x86-64, with the rest of both
  checks.
- **2026-12-24** — ScummVM 2026.4.0-2 published for MyNOS 2.1 (mynos-packages
  1d00d5e, from next d0ca5f52, the three architectures): on SDL 2, its whole
  screen a layer enlarged by the display. Checked once more at that commit
  (x86-64), then installed by pkg from the live repository in a VM. 2.0
  keeps its ScummVM.
- **2026-12-25** — nettools 1.15 (`ssh -X`) and xserver 26.1.0-1, new, published
  for MyNOS 2.1 (mynos-packages 9712f1f; xserver from 2.0.1+1663 on: displayd's
  popups and frames). Installed from the repository and `ssh -X` tried on
  x86-64, from a copy of it on i386; xeyes alone on AArch64 (mynos-1vvg.3).
- **2026-12-25** — Ariadne 0.18 published for MyNOS 2.1 (mynos-packages
  ca454e2, from next 355b4846): the fonts' reads checked (the 0.17 crash at
  start on two Intel laptops, mynos-n487), restyles by what a change reaches
  (mynos-x90v), videos in layers of their own (mynos-b9xa.9), a closed page's
  documents and caches let go (mynos-mmew). Installed from a test copy on
  x86-64, i386 and AArch64, then from the live repository on x86-64 and i386.
  The bytecode names this tree's primitives (PRIMITIVES=tree): an i386 2.1
  system built before 2026-12-24 does not start it.
- **2026-12-25** — nettools 1.16 published for MyNOS 2.1 (mynos-packages
  a083258, from next 40833b6d): `ssh -X` to MyNOS, its programs' windows on the
  other machine's X screen (sshd's X11 forwarding, `xbridge`; mynos-1vvg.9).
  Installed from the live repository and tried with OpenSSH on x86-64.
- **2026-12-25** — nettools 1.17 published for MyNOS 2.1 (mynos-packages
  7903cc6, from next 3e4df011): `ssh -X` to MyNOS with the clipboard, the sound
  (`ssh -R` of the other side's PulseAudio socket) and dead keys; ssh at 20 MB/s
  where the runtime has the cipher in C (mynos-1vvg.10). Two faults of 1.16's
  fixed: colours mixed by programs drawing at once, a session begun right after
  another refused. Packages that use the clipboard or the sound follow the
  screen once rebuilt.
- **2026-12-24** — the fence of a confined program holds the services too
  (mynos-belk, `doc/decisions/fence-services.md`, the owner's three choices):
  the profile names them, the kernel refuses the ports of the others, a
  signal outside and the recorder. `/etc/fences` adds services to a profile;
  `task-offline` is `task` without the network. Before it all 30 services of
  a running system were reached from inside. The whole suite on the three
  architectures: 537, 539 and 565 checks, none failed.
- **2026-12-25** — MyNOX on an ext2 system disk, by choice: links, modes,
  case, git, make, and a stop with no warning that e2fsck finds consistent
  (lane c). GNU hello's `./configure && make` works in MyNOX: `ar`, `ranlib`
  and `ld` over TinyCC, and a config.site for the build config.guess cannot
  guess. The files' uid 1000 against getuid's 0 written down (mynos-goer).
- **2026-12-25** — Linux's small calls in libmynos (mynos-7wqy.8): fopen's
  "e" and "a", sendfile, getgroups, getrusage, wait4's rusage, setrlimit and
  prlimit (kept, told back, not enforced). No more "Linux syscall N not
  implemented" from cat, id, curl, git or ulimit; `time` says 0, not garbage.
- **2026-12-25** — `ifconfig` and `route -n` in MyNOX (mynos-7wqy.16): net/1
  has a new request, `interfaces` (lo, eth0, wg0 when up; addresses, MAC,
  MTU, and bytes and packets that netd now counts); procfs makes
  `/proc/net/dev` and `/proc/net/route` of it, libmynos the `SIOCGIF*`
  ioctls. Setting an address or a route is refused (EPERM: netd's). `ip`
  (netlink) is out of MyNOX's BusyBox.
- **2026-12-25** — MyNOX's X as the only view: `Xmynos -rooted -fullscreen`
  (an option of ours in ports/xserver, off by default) gives X the whole
  screen, without MyNOS's top bar and menu; startx uses it, `WINDOW=1` keeps a
  window. The session ends with twm's Exit, the first xterm, or X.
- **2026-12-25** — MyNOX into `next` (Cesare's yes): /proc and the kernel's
  copy of the arguments (mynos-7wqy.9), git over https and ssh with curl and
  mbedTLS (mynos-7wqy.17), X in MyNOX (mynos-7wqy.5; the mouse tried by
  Cesare), BusyBox's wget over https (mynos-7wqy.14); nettools 1.20 (ssh's
  `-o`). Branch mynox, its last whole round clean but for checks next fixed.
- **2026-12-25** — MyNOX 2, X (mynos-7wqy.5): `startx` gives an X session in
  one window of displayd's (Alessandro's Xmynos `-rooted`), with twm, xterm,
  xclock and X's bitmap fonts (`ports/mynox-x`, static). displayd runs in
  MyNOX now; `displayctl` turns its session on and off. Lane c types a command
  into the xterm and ends the session. RAM disk 28.2 to 42.7 MB.
- **2026-12-25** — MyNOX: git clone, fetch and push over https (libcurl
  8.24 over mbedTLS 3.6.8, the certificate checked against Mozilla's
  authorities in `/share/cacert.pem`) and over ssh (nettools' ssh, which now
  takes OpenSSH's `-o` and asks only on a terminal), and the curl command
  (mynos-7wqy.17). Lane c checks both against a server of its own, wrong
  certificates refused. RAM disk 21.6 to 28.2 MB.
- **2026-12-25** — `/proc` for both systems (mynos-7wqy.9,
  `doc/decisions/proc.md`): procfs, a file service over the kernel's process
  list (stat, status, comm, cmdline, self, uptime, meminfo, stat, loadavg,
  mounts). The kernel now keeps each process's arguments: 4 KB at most, shared
  after a fork, read with MYNOS_EXEC_ARGS, a confined caller limited to its
  own namespace. A static program knows its own file (`/proc/self/exe`).
  BusyBox's ps, top, free, pidof and start-stop-daemon work in MyNOX.
  `env -i` no longer crashes the program it runs.
- **2026-12-25** — MyNOX 1 on x86-64 (mynos-7wqy.4): TinyCC, GNU make and
  git built for MyNOS (`ports/tcc`, `ports/make`, `ports/git`) and on
  MyNOX's RAM disk; hello.c compiled and run, a project made, commits
  (sec_mynox); `doc/decisions/mynox-toolchain.md`. libmynos: bsd_signal,
  __sysv_signal. createDisk shares hard links' contents.
- **2026-12-25** — MyNOX: /etc's passwd, group, shells and resolv.conf
  (`mynox-etc`, mynos-7wqy.12); nettools' commands by name (.13); isatty is
  false on an ssh session without a terminal (sshd says so, libmynos's
  TIOCGWINSZ gives ENOTTY: .15, both systems).
- **2026-12-25** — What Cesare met first in MyNOX, fixed for both systems:
  a NULL path is EFAULT in every call of libmynos that takes one (vi without
  a file fell: mynos-ma4h); `socket(AF_INET, SOCK_RAW, IPPROTO_ICMP)` is an
  ICMP echo socket over netd's Ping (BusyBox's ping); reboot() asks init's
  power service and sync() has the file services write, so `poweroff`,
  `halt`, `reboot` and MyNOX's `shutdown` work (JOURNAL-next).
- **2026-12-25** — MyNOX 0 tried (mynos-7wqy.3): half an hour of usual
  work (what failed: mynos-7wqy.12 to .16, /proc .9); GNU hello's configure
  5.4 s on MyNOX, 1.2 on Linux, nearly all of it forks (2.5-3 ms each;
  `tools/configure-time.sh`, `systems/mynox/README.md`). libmynos takes the
  current folder at start (env -i's child began at /). BusyBox's recipe
  builds the same BusyBox for Linux too, to compare.
- **2026-12-24** — SSH into MyNOX (mynos-7wqy.11): secretsd and nettools'
  sshd on its RAM disk; sshd runs the shell its SHELL names, with job control
  through its console (nettools 1.15); `tools/run-mynox.sh` forwards the
  host's port 2222; `sec_mynox` logs in with and without a terminal.
- **2026-12-24** — MyNOX's image (`systems/mynox`, mynos-7wqy.2; x86-64):
  MyNOS's kernel, init and services, BusyBox's ash at the console in
  /home/user, MyNOS's FAT disk and fstab. `tools/build-mynox.sh` (and
  `build-x86_64.sh`, once `ports/busybox/build.sh x86_64` has run),
  `tools/run-mynox.sh`; lane c's `sec_mynox` boots it where it is built.
  For it, in both systems: `createDisk` shares the contents of one file's
  names, init.rc's `env` lines (JOURNAL-next).
- **2026-12-24** — libmynos's `writev`: up to PIPE_BUF bytes one write, so a
  pipe takes it whole (POSIX) and one request goes, not one a piece; a check
  in `tests/posix` (mynos-7wqy, JOURNAL-next).
- **2026-12-24** — a disk that is slow or refuses a request (mynos-mii0): `ata`
  waits 30 s by the clock, resets the drive and asks again, and looks at every
  write's outcome (a refused one was taken for done); ext2fs writes nothing
  more after a failed write; a folder that cannot be read is an error, not an
  empty one; `EIO` for all of it. New in lane k: `held`, `refused`, `unread`.
- **2026-12-24** — small writes to a pipe (mynos-fv2x): tmpfs decoded every
  request twice while a pipe was open, and looked at every descriptor at each
  of a pipe's requests; 17% faster on one processor, 0 to 20% on four.
  `tools/bench-pipes.sh` measures them. Left: an idle processor woken at
  each byte on four (mynos-er6r), and 6 µs a request. The whole suite on the
  three architectures: 554, 556 and 577 checks, none failed.
- **2026-12-24** — `fatfs` and `ext2fs` on a disk that refuses writes
  (mynos-tvzi): their tables are owed to it and tried again, in order, and no
  change begins meanwhile; a file's data are refused with `EIO`. `fatfs`
  truncates in an order that a cut does not break. Lane k: `shaky`.
- **2026-12-24** — module `Save` (mynos-5vxi): a program that saves on a full
  disk, or one that refuses, is told, and the old file stays; OCaml's own
  `with_open_bin` dropped the error. In all the system's programs; the
  packages and Ariadne with their next versions.
- **2026-12-24** — `next` at ecd2114c, the whole suite: 565 and 567 checks
  clean on i386 and x86-64; on AArch64 577 and `pkgssh`'s eleven failed, clean
  when repeated twice: most likely its port taken by another connection. The
  tests' ports are reserved in their container now, and the test says why QEMU
  ended.
- **2026-12-24** — ext2 as the system's disk, by choice, step 3
  (mynos-8byl.4): a card with a FAT partition for the boot files (`/boot`) and
  an ext2 one for the rest starts and works in QEMU (lane k, `system`). FAT
  stays what the scripts make. Next: the whole suite on an ext2 disk, then the
  scripts for real cards.
- **2026-12-25** — ext2 as the system's disk, by choice (mynos-8byl.4), steps 4
  and 5: the suite runs on an ext2 disk too (`EXT2DISK=1`), images and cards
  are made with `tools/ext2-disk.py` and `EXT2=1` in the scripts for cards and
  sticks, a card in use is copied into a new one, and FAT and ext2 are measured
  side by side (`tools/bench-disk.py`). FAT is still the default. nettools
  1.15 (not published) shares an ext2 disk. Left: a card tried on a Pi.
- **2026-12-25** — Plugin windows and X's client libraries (mynos-coe7,
  mynos-1vvg.4): `ports/xlibs` (libX11, libxcb, libXau, libXext, libXrender,
  cairo, pixman, libpng, zlib, shared, reached by rpath), claphost and lv2host
  open a plugin's own window through Xmynos, Euterpe's Window button keeps its
  settings and the window's the same both ways, guitarix's 67 UIs built.
  Published (mynos-packages b436664): euterpe 0.1b (also the convolution's nine
  real spaces and your own impulse responses), guitarix-lv2 0.47.0-2, xlibs 1.0
  (new). Next: VST3 plugins (mynos-lggz).
- **2026-12-25** — nettools 1.18 published for MyNOS 2.1 (mynos-packages
  0d78304, from next 86c0121e): over `ssh -X` and `ipcd`, what mediad decodes
  sounds where its program's window is (mynos-b4mg; it needs a system from
  86c0121e on: on an older one files other than WAV get an error, as with
  1.17); small calls through ipcd take 2 ms, not 300-600; an ext2 disk is
  shared. Left: Ariadne and Orpheus rebuilt for it, Web Audio, the microphone;
  TCP_NODELAY for C programs (mynos-0gia).
- **2026-12-25** — Ariadne and Orpheus tried over `ssh -X` with today's
  libraries (mynos-4pmn; rebuilt only, no source changed): videos with their
  sound, pause, seek, two sounds at once, on PulseAudio and PipeWire; the
  picture about 90 ms after its sound. Found there: a session's second sound,
  begun while another plays, was silent (every stream had PulseAudio's sync id
  0; mynos-loie; in nettools 1.17 and 1.18), fixed for nettools 1.19.
- **2026-12-25** — nettools 1.19, ariadne 0.19, orpheus 0.5 published for MyNOS
  2.1 (mynos-packages 6b2c629, from next f302b97b; Orpheus native too for
  x86-64 and AArch64, new): sound where the window is, two at once, and over
  `ssh -X` a video in step with its sound (mynos-tuot). A video that moves fell
  behind by 30 ms more each second, its pictures queued in ssh: now Ariadne
  about 45 ms, Orpheus 20 to 70, where a local ffplay is 15 by the same
  measure. That needs a mediad from 2d976802 on; with an older one the
  packages alone hold it steady, about 90 and 130 ms. Tried on x86-64, i386,
  AArch64 (the Pi helper). Orpheus's bytecode now needs the runtime Ariadne's
  does. Left: a slow link (4 MB/s) carries 4 pictures of 640x360 a second
  (mynos-v86i).
- **2026-12-25** — VST3 plugins in Euterpe (mynos-lggz): `ports/vst3`, vst3host
  on the VST3 SDK 3.8.1 (MIT), the SDK's mda set as a package spec (mda-vst3, not
  published). Plugin windows proven for CLAP and VST3 too, with DPF's cairo
  example (mynos-coe7 closed). Meters coloured as meters are, the master's Peak
  held. A loader bug found: a library failing with EINVAL by the program's layout
  (mynos-x2j0, a reproduction kept). Antialiased TrueType text (Liberation Mono)
  for every program through Gui and for displayd's titles and bar, in the same
  cells (mynos-uqow, step 1). Euterpe: snapping, ripple on/off, ripple across all
  tracks, several clips at once (mynos-dchy.9). Published: euterpe 0.1c and
  mda-vst3 3.8.1 (mynos-packages 68b1936).
- **2026-12-25** — `tests/viewer`: the title bar's check reads a pixel without
  letters (it fell on the antialiased title, mynos-uqow).
- **2026-12-25** — Lane h's two machines: recordings removed once measured (they
  filled the disk), a machine's tasks counted before the command that gives them.
- **2026-12-25** — The suite reads Orpheus's, GavML's and utils' versions in their
  specs, as Ariadne's: lane g failed on "orpheus 0.4 installed" after 0.5.
- **2026-12-25** — `vtest` compares a picture's age with its own last look at the
  ring, no longer with 60 ms (it took 60 to 62 on the i386 in whole rounds).
- **2026-12-25** — Labels in Liberation Sans (Gfx.label, Gui's widgets, Euterpe;
  mynos-uqow step 2). Euterpe's next release, on next: plugins' own state saved in
  projects for CLAP, VST3 and LV2 (mynos-dchy.10), latency compensation
  (mynos-dchy.11), sources resampled to the project's rate (mynos-dchy.12),
  crossfades where clips overlap (mynos-dchy.13), a grid of bars and beats and
  markers and regions dragged with snapping (mynos-dchy.14), an Options menu.
  Published as euterpe 0.1d (mynos-packages 440e18b).
- **2026-12-25** — MyNOX in next (d27c0efb). The whole suite on it: x86-64 581 ok,
  AArch64 602 ok, i386 578 ok and one FAIL, a picture of the System window
  without its ghost (mynos-uru0: cause not known; the test now waits for it and
  keeps the screens of a failure).
- **2026-12-25** — A short recording's times were off by up to 20%: the recorder
  now gives the cycle counter's rate as the kernel measured it at boot
  (mynos-odrx), not computed from the recording's 10 ms ticks.
- **2026-12-25** — Recording (mynos-nxp9): soundd's low-latency duplex stream
  (sound.md 9: the virtio card both ways on its clock, rings, the round trip found
  and reported; 7-17 ms in QEMU at 64-256 frames), runtime primitives for shared
  floats (called by name), Euterpe's arm buttons, Rec, monitoring through the
  chains, takes placed by the round trip. Next: USB audio playback (mynos-7xhb)
  for real interfaces both ways.
- **2026-12-25** — ext2fs refuses changes once init has closed the disk for the
  power-off (fs/1's new request `finish`): logd's lines left it "in use" one time in five soon after a start
  (mynos-8byl.4).
- **2026-12-26** — pkgsrc tried for MyNOX (mynos-7wqy.7, Cesare's go): pkgsrc
  2026Q3 cross-builds zlib, Lua, less and git for MyNOX x86-64 (15 packages of
  MyNOS's, 27 minutes from scratch on super6k) with MyNOS's platform files
  (`ports/pkgsrc`) and five small changes to pkgsrc, none to MyNOS; in MyNOX,
  Lua, less, git's commits and `git ls-remote https://` work. The results, and
  pkgsrc or recipes of our own for Cesare to choose: `doc/decisions/pkgsrc.md`.
- **2026-12-26** — Emacs 30.2 from pkgsrc in MyNOX, without X and with X
  (Athena), mynos-7wqy.24: its build runs what it builds, done by the
  build machine's Emacs, its dump made in MyNOX (`ports/pkgsrc/emacs.sh`,
  `emacs-dump.sh`); pkgsrc's X libraries static (CMake, meson). Five
  libmynos defects it found, fixed: O_PATH taken for a write, no FIONREAD
  on the console, Ctrl-C an interrupt whatever VINTR, a write to 0
  (/dev/tty) on the kernel's screen, a terminal gone falling back to the
  system console (JOURNAL-next). MyNOX's xterm: Alt sends Esc. The guide:
  `doc/guides/pkgsrc.md`.
- **2026-12-26** — tmux 3.6b from pkgsrc in MyNOX (mynos-7wqy.25): sessions,
  windows, split panes, detach and attach. For it, descriptors passed in
  local sockets (`SCM_RIGHTS`, mynos-7wqy.19; posix.md 9): fs/1's take with
  a secret, the records beside the socket's pipe; ttyname of a console its
  own name (`/dev/console`, `/dev/termN`); a terminal given to a process of
  another session readable by it. tests/posix checks it.
- **2026-12-26** — Three suites in MyNOX (mynos-7wqy.26-28): SQLite's Tcl
  suite on pkgsrc's SQLite and Tcl (321,532 ok, 43 failed, wal5 ends it),
  `ports/posixtest` (1,002 of 1,609 pass), `ports/pjdfstest` (ext2: 3,557
  ok); the defects as beads mynos-7wqy.29-34.
- **2026-12-26** — MyNOX in the texts (Cesare's word): a section of the
  README, `doc/guides/mynox.md` (build, start, SSH, compile, git, X, off;
  its steps tried on a copy of the disk; lane c runs most of them), a line
  in the guides' index and in the manual's chapter 2.
- **2026-12-26** — MyNOX has MyNOS's users (mynos-7wqy.36, Cesare's word):
  userd at boot, the console's shell the first user's through login (`~ $`),
  login/su/sudo/user MyNOS's, BusyBox asking libmynos for users; mynox-etc
  takes away the uid-0 passwd it made. git needs no safe.directory
  (mynos-goer). sudo with a password (user password); without one it
  says so, MyNOX having no approvals service.
  build-mynox relinks ports/mynox-x too; /tmp/.X11-unix made at boot.
- **2026-12-26** — Euterpe 0.2 published (mynos-packages db76ec9, from next
  9946d5c5): recording (soundd's duplex stream, virtio and USB interfaces;
  metronome, count-in, punch, the latency measured by a loop cable),
  clickless edges and clip volume lines, the dynamics' curves dragged and
  colour-coded, compact panels, de-esser, multiband compressor, imager,
  exciter, cabinet (made responses; real ones to come, mynos-dchy.20),
  maximizer. x86_64 install test from a local index.
- **2026-12-26** — Two defects found while working on `users`, fixed here too: on
  the i386 fontd's numbers did not fit an OCaml int, and seven of the system's
  thirteen fonts were refused (mynos-8na3); soundd hung, with the program, when it
  refused a stream that a shared ring follows (mynos-45en). A check for each.
- **2026-12-26** — The stress test's first measure of the memory waits until it is
  steady (mynos-jkgy): on a busy machine it failed now and then, without a leak.
- **2026-12-26** — The System window shows a recording's processes from the rows'
  start: the scroll of the recording before could hide them (mynos-uru0, the check
  that failed now and then on the i386).
- **2026-12-26** — Euterpe 0.3 published (mynos-packages 66cd250, from next
  1c1046b7): chains and presets of one's own, time stretch and transpose, noise
  reduction and dehum, MIDI tracks with a SoundFont (SF2) player, a piano roll and
  MIDI files, a drum sequencer; fxbench's Pi 500 figures in daw.md. x86_64
  install test from a local index (a MIDI file opened with TimGM6mb, test only).
- **2026-12-26** — (branch `users`) Several users, step 1 begun
  (mynos-t6ra.1, doc/decisions/users.md): the kernel keeps a user and at most 32
  groups for each process (native 52), and holds signals, ports, the recorder and
  its log to them; tests/users/identity (lane a). Alessandro's opinion to come.
- **2026-12-26** — (branch `users`) Step 1 done (mynos-t6ra.1): userd, login, su,
  `user`; sshd's accounts; homes, /tmp, secrets, mounts and names kept apart;
  the console and the windows are the first user's. tests/users/two.py (lane k):
  two users by ssh, FAT and ext2, each refused what is the other's.
- **2026-12-26** — (branch `users`) Step 2 done (mynos-t6ra.2): sectors, recorder,
  log, power, services, packages, screen, console, clipboard, microphone, camera
  and model held to who may; what another user wants is asked of an administrator;
  sudo without setuid; `user delete`. tests/users/doors.py (lane k). `su` in a
  window of the screen is still to do.
- **2026-12-26** — (branch `users`) Step 3 done (mynos-t6ra.3): `gui` gives another
  user a desktop in memory (`displayd -m`), seen by VNC through ssh, while the
  first user's is on the screen. tests/users/desks.py (lane k).
- **2026-12-26** — (branch `users`) The first user's name asked at a new disk's
  first start; step 4 (mynos-t6ra.4): the gate (Ctrl-Alt-Home) and another user's
  desktop at the same screen, by the system's displayd. tests/users/switch.py
  (lane k). MyNOX's 37 checks pass with the users. To try it: tools/two-users.sh.
- **2026-12-26** — (branch `users`) The password after the screensaver, and the
  microphone and camera of who is at the screen for pages and calls too
  (mynos-t6ra.4; display/1 65 `lock`, `call_for` in webaudio/1 and rtc/1).
- **2026-12-26** — (branch `users`) The kernel's part of the openings (mynos-t6ra.6):
  a port its owner opens to the other users (native 52, `OPEN`), and a user's own
  recording, its programs' events only; an event no longer carries bytes of the
  recording before. tests/users/identity.c, 37 checks more.
- **2026-12-26** — (branch `users`) The openings (mynos-t6ra.6): a user's service opened
  to the others, `NAME@USER`, `user open`; `trace` and traced for one's own programs;
  the group `room`, microphone and camera from afar. Shut on the way: duplex streams and
  mediad's `rtcring/1` after another user takes the screen, others' calls in rtcd.
  tests/users/openings.py; calls.py longer.
- **2026-12-26** — (branch `users`) A guide, `doc/guides/two-people.md`, whose two
  programs openings.py runs; `Identity` and `Users` known to the toplevel (their
  interfaces were not on the RAM disk). "One user" noted as past in the decisions.
- **2026-12-26** — (branch `users`) next (bd9dd977) merged in. A duplex stream that ended
  by itself says why when it is asked to stop: Euterpe shows it (mynos-t6ra.6).
  tests/users/lock.py, calls.py (lane k).
- **2026-12-26** — `users` merged into next, with Cesare's go: several users on one
  MyNOS (mynos-t6ra, steps 1 to 4 and the openings; `doc/decisions/users.md`,
  `doc/guides/two-people.md`). Left: Unix permissions on ext2, `su` in a window, a
  try on real machines. Never yet on `main`.
- **2026-12-26** — A program of another MyNOS is here the user of
  the same name; `ipc open MACHINE` lets a trusted machine do everything
  (mynos-t6ra.8, `doc/decisions/remote-users.md`, nettools 1.22).
  tests/users/machines.py, lane k: two machines, FAT and ext2.
- **2026-12-26** — A video at another user's desktop on the display controller's layers
  (mynos-t6ra.9; tests/users/video.py, lane k, with a controller of the test's). To be
  tried on a Raspberry. A system's level for the packages (`Pkgdb.level`, 2.1.1: the
  users): nettools asks for it, and a 2.1 without users keeps the one it has
  (mynos-t6ra.10, mynos-5kxj).
- **2026-12-26** — Step 5 (mynos-t6ra.5): owners and modes enforced on an
  ext2 system disk (ext2fs; fs/1's `access`), the disks of before put in order once; the
  users' umask 002, inherited by programs spawned; getpwnam and its kin from userd.
  tests/users/modes.py, convert.py (lane k).
- **2026-12-26** — `su` in a window of the desktop (mynos-t6ra.7): the other
  user's shell in a pty that a program of the system holds. tests/users/window.py (lane k).
- **2026-12-26** — nettools 1.22 published (mynos-packages 89f5f31, from next c0b129c1):
  the users in sshd, the callers of another MyNOS as the user of the same name,
  `ipc open`. For a MyNOS with users (level 2.1.1): an older 2.1 refuses it and keeps
  its own, tried on d27c0efb.
- **2026-12-26** — `setuid`, `setgid`, `setgroups` for the system's programs,
  by userd (mynos-t6ra.5): what pjdfstest and another Unix's login need.
- **2026-12-26** — Xmynos `-rooted` (an X desktop in one MyNOS window, MyNOX's
  `startx`): the clipboard with MyNOS's programs, both ways, as without
  `-rooted` (mynos-opkq; `ports/xserver/check.sh`, x86-64). xserver revision 2,
  published the same day.
- **2026-12-26** — libmynos, from the suites (MyNOX x86-64): a handler runs
  with its `sa_mask` and its signal blocked (Open POSIX's signal tests: PASS
  522 -> 603, CRASH 28 -> 1); `pathconf`'s PATH_MAX what a service takes,
  long paths on tmpfs a byte longer; `mkfifo`/`mknod` EEXIST; `mlock` and
  its kin do nothing; ext2fs ENOTDIR (pjdfstest +55 ok on ext2, +48 on
  tmpfs; mynos-7wqy.29-31, .34). A process that stops itself: mynos-7wqy.42.
  pjdfstest runs by sudo in MyNOX with users; posixtest's `ONLY=`. A
  handler in another thread than the main one counts its signals instead of
  writing the main thread's mask (a race the next session read; a test in
  tests/posix).
- **2026-12-26** — The collected round of `perms` (8cdb9ce6) and `mynox` (126cd694) on
  next, 61b7fa42: i386 608 ok, x86-64 649 with MyNOX's, aarch64 631, 0 FAIL. x86-64 on an
  ext2 system disk 609 ok and one FAIL, `vtest: in step, 100 ms ahead` (vtest's own look 66 ms
  late, on a machine shared with others); its lane repeated: 173 ok, 0 FAIL.
- **2026-12-26** — A process may stop itself (raise(SIGSTOP), a program's
  C-z: kill(0, SIGTSTP)): the kernel's signal call takes the caller off the
  processor until SIGCONT instead of refusing (mynos-7wqy.42). Emacs's C-z
  in MyNOX works; a test in tests/posix.
- **2026-12-27** — Wine's two MyNOS fixes (mynos-m3mx): a fork's child that
  outlived its parent at once (wineserver gone to the background) lost its
  program's pages: pagerd let the parent's regions go and gave their tokens
  to the next mapping, whose zeros the child's code got. libmynos now counts
  what ld-mynos mapped, and the parent tells pagerd in its fork
  (`Forked_child`; pager.md, D; tests/dyn's orphan; mynos-m3mx.3). And GS's
  base for each thread on x86-64 (`ARCH_SET_GS`/`ARCH_GET_GS`), an address
  outside the program's space refused for FS too (tests/smp/gsbase;
  mynos-m3mx.5).
- **2026-12-27** — `selfstop` (mynos-7wqy.42) into next: whole round on b1d6a637, i386
  608 ok, x86-64 649 with MyNOX's, aarch64 631, 0 FAIL. abfe9b50 came meanwhile and was
  merged, not checked again: it is in the next round.
- **2026-12-27** — A home is /home/NAME, the first user's too
  (mynos-t6ra.13, Cesare; `doc/decisions/users.md`): at a new disk's first start
  /home/user takes the name chosen; login sets HOME from /etc/users, and userd's list,
  getpwnam, sh, the desktop, sftp follow it; /home/user stays as a second name of one's
  own home, for the programs that have it written in (a bind: mountd's sessions, userd
  for the system's table), out of `ls /home`. Disks in use are as before.
  `tools/check-homes.sh`, in the suite, keeps new ones out; applications, packages and
  the drivers' switches still to do. sshd knows the first user by the number: a
  nettools of before takes a first user with another home for a second one.
- **2026-12-27** — nettools 1.23 published (mynos-packages 50293b3, MyNOS 2.1's index
  only): sshd knows the first user by the number (1000), not by the home /home/user, now
  that a home is /home/NAME (mynos-t6ra.13). 1.22 takes a first user with a name of their own
  for a second one. Tried from the web, i386: a first user cesare, 1.22, `pkg upgrade`; the
  key in /etc/secrets/ssh/authorized_keys, the first user's, refused before, enters after.
  A card made with a name wants 1.23.
- **2026-12-27** — The round of `perms` dff08d02 (a home is /home/NAME) and abfe9b50 on
  next, 144848f1: i386 609 ok, x86-64 651 with MyNOX's, aarch64 632, x86-64 on an ext2 system
  disk 612, 0 FAIL, all on super6k. The ext2 one had been run on gpu-prencipe first: 74 FAIL
  in every sort of check, its emulated machines very slow (keys and packets lost, twice the
  time); why was not found, the machine measured well afterwards. Repeated whole on super6k.
- **2026-12-27** — `signals-thread` (mynos-m3mx.9: a signal to a given thread, x86-64, static
  programs) into next. Whole round on 2e6d953f: i386 609 ok, x86-64 651 with MyNOX's,
  aarch64 632, 0 FAIL. Then a repair found by reading (a held signal's handler that jumps
  out; tests/posix), checked with lane a on the three architectures.
- **2026-12-27** — The shared libc's own thread-local data (libmynos's
  `__thread`: a link met on a path, signal masks, the alternate stack,
  m3mx.9's `__mynos_inside`) had no TLS module in musl's loader: any
  dynamic program that opened a file through a symbolic link ended
  (mynos-7wqy.39, mynos-m3mx.2). `loader/musl-ldso-tls.c`: x86-64 and i386
  DTPMOD, AArch64 TLSDESC; tests/dyn checks it on the three.
- **2026-12-27** — pkgsrc with shared libraries tried (mynos-7wqy.39, branch
  pkgsrc-shared): `MYNOS_SHARED=yes` (MyNOS.mk, tooldir.sh, `full-dyn.sh`),
  the same packages: 63.5 -> 42.4 MB (git-base 38.7 -> 22.7), 200 starts of
  Lua 0.66 -> 0.89 s, of git 11.9 -> 1.2 s; the static trial's checks pass.
  MyNOX's RAM disk has the loader. Static stays the default until decided.
- **2026-12-27** — `ldso-tls` (be8ce10a) and `pkgsrc-shared` (19349d57) into next, whole round
  on 19349d57: i386 609 ok, x86-64 651 with MyNOX's, aarch64 632, x86-64 on an ext2 system
  disk 612, 0 FAIL. It has all of 2026-12-26 and 27's work: the commit to take for `main`.
- **2026-12-27** — pkg installs pkgsrc's packages (mynos-7wqy.37): index
  entries `"kind": "pkgsrc"` (`tools/pkg-build-pkgsrc.sh`), their files in
  `/usr/local`, links (copies on FAT), CONF_FILES, `@pkgdep`; removal. A test
  in lane g (`tests/pkgsrc/make.sh`). Where they are published: to decide.
- **2026-12-27** — pkgsrc for the i386 and AArch64 (mynos-7wqy.38,
  `ports/pkgsrc/arch.sh`): Lua, zlib, less, git and its dependencies, static;
  git in 7 minutes on each; Lua, git and less run on MyNOS i386 and AArch64.
- **2026-12-27** — The i386's shared libc has musl's names of 32-bit times
  (`stat`, `time`, `mktime`: `obj/compat`), which configure tests link
  (pkgsrc's less, shared, mynos-7wqy.38).
- **2026-12-27** — pkgsrc's packages for MyNOS are shared by default
  (Cesare's choice, mynos-7wqy.39; `MYNOS_SHARED=no`: static), to be
  published in a release `pkgsrc-2.1`. The trial's set built shared for the
  three processors and installed by pkg on MyNOS itself from a local
  repository (Lua, run, removed).
- **2026-12-27** — `signals-thread`'s second round (mynos-m3mx.9) into next, 038c6256: a
  thread waiting on a futex (cond wait, sem_wait, a mutex, join) runs the handler during the
  wait; libmynos's own waits (sigtimedwait, pause, sigsuspend, eventfd reads, poll) end with
  EINTR, the handler run out of the call (cond.c); sigtimedwait takes those sent to its thread.
  13 checks in tests/posix (the seven waits failed on the first round), tests/smp/thsig under
  load (3 x 300 s at once, 31.7 M sends each). On aleforce2, 819d9f0e: x86-64 611 ok (2 load:
  top, record-check, both pass alone), aarch64 631 ok 0 FAIL, i386 605 ok (users calls and
  doors, the same on 631fcd4c: aleforce2's, mynos-vlc5); after next merged in, posix, thsig
  and dyn on the three. Not yet a whole round of 038c6256: the commit for `main` stays 19349d57.
- **2026-12-27** — `pkgsrc-default` (08d53701: mynos-7wqy.37, .38, .39) into next, whole round
  on cb6ea32d: i386 622 ok, x86-64 664 with MyNOX's, aarch64 646, x86-64 on an ext2 system disk
  626; two checks failed once (i386's session in the background; the call with another user at
  the screen, on x86-64) and passed when their lanes were run again. The signals' second round,
  merged meanwhile, is not in that round.
- **2026-12-27** — A signal to a thread that arrived between a libmynos wait's last look and
  its sleep stayed held while the thread slept (sigwait, pause, an eventfd's read; on next
  since 038c6256): repaired in cond.c and signals.c (mynos-m3mx.9). tests/smp/thsig sends one
  at a time to a waiting thread, 10 s more on x86-64. `main` waits for a whole round with this,
  not 19349d57, which has the signals' first round and its two gaps.
  Open, on next too: a dense stream of signals to a thread nests records until its stack
  ends, and thsig dies at times on x86-64 without KVM (JOURNAL-next).
- **2026-12-27** — Python 3.13 through pkgsrc (mynos-7wqy.40), shared: in
  MyNOX pkg installs it with its 16 packages; OpenSSL, sqlite3, ctypes,
  decimal, lzma, threads, a child, ndbm work; built for the i386 and AArch64
  too, and run on MyNOS itself on both (unpacked: pkg's 16 MB limit on the
  i386, mynos-7wqy.44). An unexplained hang at `import ssl`, twice:
  mynos-7wqy.43. Perl does not cross-build: deferred (mynos-7wqy.45).
- **2026-12-27** — The i386 suite runs with KVM in the remote rounds (tools/remote-round.sh,
  `KVM=1 tools/run-tests-all.sh i386`): QEMU's emulation writes part of an 80-bit number that
  crosses a page into another page, and 26 checks failed on 0b6bed1c (mynos-tslc, JOURNAL-next).
  The stack used up by a flood of signals is repaired (3d11704a, Alessandro): thsig passes.
- **2026-12-27** — Two users at one screen tried by Cesare on a Pi 500 (card of next, ext2):
  the switch, both desktops, ale's video on the controller's layers. Five defects of the
  screen repaired there (mynos-r699, 8b6b, vcrn, tk46, t6ra.14: JOURNAL-next): windows white,
  a flicker at their opening, dashes in Ariadne's bar, a seat's video flashing, /home/user in
  another user's Terminal; Switch user in her menu too. Not tried yet: power cuts on ext2
  (mynos-8byl.4), idlepoll (mynos-er6r).
- **2026-12-27** — fatfs: a new or removed entry writes only the sectors
  that hold it, not its whole directory (mynos-35jc). 1000 files with long
  names in one folder, under KVM: 140 s and 63 MB written before, 27 s and
  1 MB after. Found installing pkgsrc's openssl on next (5000 man pages in
  one folder). The five lanes pass.
- **2026-12-27** — (branch `power`) The machine turned off by who is no administrator
  (mynos-6f9x, doc/decisions/users.md): at the machine and with nobody else in, at once;
  else, from the menu, a window (`gui/turnoff.ml`) with who would be interrupted, which
  takes an administrator's password; by ssh an administrator is asked, as before.
  power/1 has two requests more, `people` and `allowed`; init decides, userd looks at
  the password. tests/users/power.py, i386, FAT and ext2. Not tried on a real machine.
- **2026-12-27** — fatfs: a directory's entries decoded once for its
  content (compared, then reused), and short aliases looked up in a table,
  BASIS~1 to ~4 then a hash of the long name as Windows does (mynos-35jc).
  5000 long names in one folder under KVM: 1076 s, then 393 s with the
  aliases, 124 s with both (25 ms a file, as for 1000).
- **2026-12-27** — (branch `homes`) The applications and the packages ask `HOME` instead of
  having /home/user written in them (mynos-t6ra.14, doc/decisions/users.md): Euterpe,
  Orpheus, Ariadne, the emulators, BASIC, Studio, bench, feeds, life, paint, pdf, view,
  zmachine; the OCaml shell's help and the agent's instructions too. No version changed,
  nothing published: each at its next one. Left: the drivers' switches (to /etc), sshd
  and agentd. tests/users/first.py has the check, as `cesare` and as `ale`.
- **2026-12-27** — (branch `bigpkg`) pkg installs archives of any size, on 32 bits too
  (mynos-7wqy.44, doc/decisions/binary-packages.md): the archive to a file in
  `/usr/local/pkg/.part`, its hash as it comes, gunzipped and unpacked by pieces
  (`mynos-runtime/inflate.c`, `gunzip_stubs.c`; `pkg/archive.ml`); damaged, cut short,
  without room or interrupted, nothing of it stays, and an older version is kept where it
  can be. python313 (46.7 MB) installed by pkg on the i386, and its check run.
  tests/pkgbig, i386, FAT and ext2; tests/gunzip on the host.
- **2026-12-27** — ScummVM 2026.3.0 and DOSBox-X 0.84.3 through pkgsrc (mynos-7wqy.41), shared,
  with SDL3's MyNOS drivers (local patches from ports/sdl3) and sdl2-compat for SDL2 programs:
  33 packages under them. On MyNOS itself: x86-64 (pkg installs the 35, boot and install under
  5 minutes) and i386 (unpacked: mynos-7wqy.44) open both windows in the graphical session;
  AArch64 (emulated) prints both versions. Cesare tried DOSBox-X on the x86-64. Fixed on the way:
  SDL3's driver swapped the buffer of a program drawing on its surface (DOSBox-X's text half
  old, JOURNAL-next); libssp_nonshared and libatomic linked in; libjpeg-turbo shared and without
  SIMD off the x86-64; DOSBox-X's x86 dynamic core off on the i386 (a text relocation).
  `ports/pkgsrc/tryboot-sdl.sh` runs the trial; doc/decisions/pkgsrc.md, doc/guides/pkgsrc.md.
- **2026-12-27** — pkgin in MyNOX beside pkg, one registry (mynos-bn2u, Cesare's decision on
  an RFC: doc/decisions/pkgsrc.md). Step 1 (mynos-bn2u.1): the pkgsrc repository has
  `pkg_summary.gz` for the x86-64 (tools/pkg-build-pkgsrc.sh). The packages' REQUIRES were the
  build machine's libraries (its ldd); MyNOS's cross builds record none (step 3, JOURNAL-next).
- **2026-12-27** — pkgin step 2 (mynos-bn2u.2): pkg writes pkgsrc's record of each pkgsrc
  package it installs in /usr/local/pkgdb (+CONTENTS, +REQUIRED_BY, +INSTALLED_INFO...),
  and takes for installed the records it finds alone (pkg_add's): listed, their files kept
  theirs, removable. Lane g checks both.
- **2026-12-28** — (branch `switches`) The drivers' switches (`noradeon`, `igfxwindows`,
  `athnoht`, `rtobsd`...) are the machine's: `/etc/drivers/NAME`, an administrator's to
  change (mynos-t6ra.14, doc/decisions/users.md); a disk from before keeps its own in the
  first user's home, looked at second and said in the log. One function, `mynos_switch`
  (libmynos), in displayd, jsd, athd and rt2860d; the Settings window writes them there.
  tests/users/switches.py. The cards themselves (Radeon, Intel, Atheros, Ralink): not tried.
- **2026-12-28** — pkgin step 3 (mynos-bn2u.3): pkgsrc's pkgin and pkg_install built for the
  x86-64; in MyNOX (ports/pkgsrc/tryboot-pkgin.sh) pkg and pkgin share one registry: each
  installs a package the other lists, each removes the other's, pkgin upgrades one of pkg's
  (pkg then lists and removes the new version), /usr/local left as before.
  The x86-64's archives are named NAME-VERSION.tgz in the repository (pkgin reads no
  FILE_NAME); MyNOS's cross builds record no REQUIRES; pkg reconciles its records with
  pkgsrc's at each start. A suite section waits for the archives' publication.
- **2026-12-28** — pkgin step 5 (mynos-bn2u.3): in MyNOX (a POSIX sh) pkg runs pkgsrc
  packages' +INSTALL and +DEINSTALL as pkg_add does (PRE-/POST-INSTALL, DEINSTALL,
  POST-DEINSTALL); failures as pkg_delete's (DEINSTALL stops a removal but with -f,
  POST-DEINSTALL lets it end and pkg says 1). On MyNOS itself their
  "# FILE:"/"# DIR:" lines are read, as before. Tried with tryboot-pkgin.sh on gpu-prencipe.

- **2026-12-28** — (branch `virtio`) The suite's i386 and x86-64 machines have virtio's
  disk and network card with KVM, IDE and an NE2000 without (mynos-hzeq,
  doc/decisions/virtio.md; `DEVICES=pc|virtio`); the checks about those stay on them, and a
  new section, `sec_pcdevices`, has the whole system on them, down to the shutdown.
- **2026-12-28** — pkgsrc's packages can be published (mynos-7wqy.47, .48): tools/pkg-publish.sh
  with PKGSRC=DIR, to index-2.1.json and the release pkgsrc-2.1 (an archive of the same name with
  other contents refused; pkg_summary.gz and SOURCES.txt merged); ports/pkgsrc/sources.sh says
  where each package's sources are. tests/pkgpublish checks it. Not published yet: asked of Cesare.
- **2026-12-28** — The first pkgsrc publication prepared (mynos-7wqy.47, .48): the set built again from
  5f7b67bc for the three processors (ports/pkgsrc/build-set.sh, 57 packages each, 171 archives,
  769 MB, SOURCES.txt for all), installed by pkg on MyNOS built from next on each (tryboot-set.sh:
  Lua, less, git, Python, ScummVM, DOSBox-X, pkgin run; AArch64 emulated). Cesare: pkgsrc's scummvm
  takes the native one's place in index-2.1.json. DRY_RUN on the real clone: the release pkgsrc-2.1
  made, 57 entries added, the native scummvm out. Published with Cesare's go (mynos-packages
  15d3975): the release pkgsrc-2.1, 173 assets; index-2.1.json 57 pkgsrc entries.
- **2026-12-28** — pkgin step 4 (mynos-bn2u.4): the suite's sec_pkgin (lane k, x86-64): the release
  pkgsrc-2.1's archives of pkgin, Lua and less fetched (tests/pkgin/fetch.py, by the index's
  BLAKE2b, kept between runs; skipped without the network), then tryboot-pkgin.sh in MyNOX: pkg and
  pkgin on one registry, upgrades, removals, install scripts. The pkgin RFC's five steps done.

- **2026-12-28** — An agent's task has its files in the home of who asks,
  `~/agents/task-N` (mynos-t6ra.14, doc/decisions/users.md); those from other machines stay with
  the user whose agentd it is. Two users' agents work at once: their tasks shared `/tmp/task-1`,
  and the second one's commands did not run. tests/users/tasks.py, i386, FAT and ext2.
- **2026-12-28** — (branch `two-faster`) The users' tests are a lane of the suite's own, `l`, the
  longest first and up to 8 at a time (`USERS_AT_ONCE`; 3 on a PC): 287 s for 699 on the i386
  with KVM, 737 for 1813 on AArch64 (mynos-dp1l, super6k). The tests themselves wait as before.
- **2026-12-28** — (branch `last-homes`) A package's configuration for a home goes in the home of
  who installs, whatever its name (mynos-t6ra.16, doc/decisions/users.md); DOSBox, the only one
  with one, makes each user's own and their C:, `~/dos`, at the first start (revision 2, not published).
  tests/users/pkghome.py; ports/dosbox/users.py by hand (i386, FAT and ext2).
- **2026-12-28** — SDL 3's driver on the single buffer checked (mynos-7wqy.46): `sdl3test --surface`
  and SDL's testsprite (a renderer) in ports/sdl3/check.sh on x86-64, as before; the suite's
  sec_sdl3 (lane f, x86-64, where SDL 3 is built; tools/build-x86_64.sh puts sdl3test in the tree):
  `sdl3test --pattern` drawn in pieces on the surface, the screen read back whole, the pixels'
  address kept. It fails on the driver before e64b9fac, passes on today's.
- **2026-12-28** — (branch `fat-folders`) fatfs keeps a folder with its entries indexed, and changes
  them one by one, not decoded again after each change (mynos-kn86). x86-64, KVM, a FAT32 of
  256 MB: openssl installs in 12 s, 157 before; db4 in 9, 52 before (ext2: 21 and 12). The disk's
  format and the order of the writes are as before. tests/fat: 500 changes at random, the
  tables compared with the disk after each (`FATFS_CHECK=1`).
- **2026-12-28** — ahcid writes a PC's own SATA disk, only when the administrator names it
  (mynos-85gq, the installer): `WRITE DMA EXT` of up to 32 sectors, `FLUSH CACHE EXT` for
  block/1's flush, polled as its reads. A write is refused, `denied: ahci0 is read only: no
  /etc/drivers/ahciwrite` (or `... this disk's serial is not in /etc/drivers/ahciwrite`), unless a
  line of `/etc/drivers/ahciwrite` is the disk's serial from IDENTIFY DEVICE: an installer stick
  made for one machine never writes another's disk. Read at each write (an allowance kept one
  second), `/etc/drivers` only; model and serial in the start-up log line and the description;
  the first write of a start said in the log; until a write is allowed only IDENTIFY and reads
  reach the disk. init flushes ahci0 before the power goes. tests/users/ahciwrite.py (lane k, the
  PC's): a blank disk on QEMU's AHCI with its serial set, QEMU's trace counting the commands that
  reach it; i386 and x86-64, FAT and ext2. Real disks: not tried.
- **2026-12-28** — pkgsrc's packages in categories (mynos-uu03, Cesare): ports/pkgsrc/categories (the
  table, by name and by pkgsrc's category) and ports/pkgsrc/set (the packages asked for, which
  build-set.sh builds); the rest in Libraries, index-2.1.json's last category; `pkgsrc_category` in
  each entry, found by the search, shown in Packages' sheet; Libraries closed at first.
  pkg-publish.sh's `PKGSRC_INDEX_ONLY=1`: the index alone again, the release untouched; every
  publication a dry run first, and an index that would lose a package (by name and kind) stops it
  unless REMOVE names it. zlib in Libraries, by name.
- **2026-12-28** — (branch `pkg-room`) pkg says the room a package and what it needs take before
  the first download, and stops there if the disk has not got it (mynos-k760): the index's
  archives have `installed` and `links` (KB; tools/pkg-room.sh, both builders). What is
  published does not have them yet: there pkg says only what there is to download. The Packages
  window shows a package's. tests/pkgbig, i386, FAT and ext2.
- **2026-12-28** — The native `dosbox` is out of MyNOS 2.1's packages, pkgsrc's `dosbox-x` in its
  place (Cesare; mynos-sn31, mynos-packages 56b8d51). Tried as published, x86-64: it installs
  and runs; no C: by itself: the folder on its command line is C:, `dosbox-x -fastlaunch ~/dos`
  (Cesare: enough so, the package stays as it is).
- **2026-12-28** — (branch `pymynos-remote`) The bridge's protocol between machines, mynos-ipc/1,
  is written down (doc/decisions/ipc-link.md, mynos-r0g0.2) and has what two versions need: each
  side says its abilities after the hello, one of another version is told why, a close says how
  many messages were taken, a key may prove itself by `ssh-keygen -Y sign`. With an ipcd of before
  it works as it did. tests/ipc/link.py speaks it from Linux by hand (lane f).
- **2026-12-28** — (branch `pymynos-remote`) The Python library's transport from Linux
  (mynos-r0g0.2): `python/mynos/_link.py`, the connecting side of mynos-ipc/1, and `_ssh.py`,
  through the user's own ssh; keys never read if ssh-keygen can sign with them. 3 ms a call on
  super6k, a MyNOS in QEMU (i386, KVM). `mynos.connect("pi400")` gives that machine's services as
  objects, by the core's System. Pairing from Linux too (`_pair.py`: the code compared on
  the two screens; ipcd takes ssh-keygen's signature in the datagrams). Tried between Linux and
  QEMU only, by address; a broadcast on a real network not yet. python/tests/test_link.py,
  tests/ipc/pylink.py (lane f).
- **2026-12-28** — The Python library `mynos`, step 1, the core (mynos-r0g0.1;
  doc/decisions/python.md): python/mynos, pure Python (ctypes on libmynos only in the kernel's
  transport), the transport apart (agreed with agent1's step 2), every service described once and its
  requests methods, a channel for each call, a request never sent twice, a class served from its
  annotations, caller(), `python -m mynos` (calls, stubs, trust); rtcd answers describe; py313-mynos,
  a package of pkgsrc's kind; sec_pymynos (lane f, x86-64). On MyNOS x86-64: 32 of 32 services
  described, 878 shapes both ways, net.config 37 us a call, import 24 ms.
- **2026-12-28** — Python library, step 1 after the next session's review: caller() bridged through
  ipcd's children too (a call from B's first user: machine b), confined; served values converted by
  their annotations all the way down; a silent client freed after 1 s; at most 16 requests served at
  once; a failed accept does not end a service. Found: a shared program does not start for a user
  other than the first (mynos-8gdj).
- **2026-12-28** — (branch `pymynos-remote`) A program on Linux lends MyNOS a service (mynos-r0g0.2,
  doc/decisions/ipc-link.md, 8): `mynos.serve("visione", obj, to=["pi400"])` there, `ipc import pc visione` once
  here, then `pc/visione`, also after either starts again. ipcd pings its links, and a busy service or a program that does not
  read no longer holds the others of a link. Open: some 230 calls at once slow the whole system (mynos-q0gq); ipcd
  takes 96. tests/ipc/pyoffer.py (lane f). i386, KVM.
- **2026-12-28** — (branch `pymynos-remote`) `ipc trust` cannot be deceived by who stands between two machines
  (mynos-cog0, accepted by Cesare): each side binds itself to a number before it sees the other's; typed on both. With an
  ipcd of before (nettools 1.23) the whole keys are compared, no digits. nettools 1.24, not published yet.
  Machines paired before go on. tests/ipc/pairing.py, tests/nettools/disctest.ml, python/tests/test_pair.py;
  mixed with the published 1.23 by hand, both ways. i386, KVM.
- **2026-12-28** — (branch `pymynos-remote`) ipcd: a channel cut because its line is full gives nothing to its service
  after the count of the messages taken was said (tests/ipc/link.py, a busy service, by the bridge and through a user's helper).
- **2026-12-28** — Python library, step 3 (mynos-r0g0.3): `mynos.trace()` (the kernel's recorder here,
  traced's trace/1 elsewhere: the events, the calls rebuilt and named from the services'
  descriptions, measures, marks, the MYNOSTR1 file the trace program reads) and `mynos.system`
  (processes, kill, supervisor's services, users, the services' log); records of more than three
  fields read flat. On MyNOS x86-64: net.config's call recorded as "net/1 config", 0.039 ms.
- **2026-12-28** — (branch `pymynos-remote`) A guide, `doc/guides/python.md`: MyNOS from Python, inside it and from a Linux PC (mynos-r0g0.6). Its blocks
  are run as they are on the page by `tests/guides/python.py` (lane f, x86-64): a block with no mark is an error. The
  library as a package and on PyPI is not published yet: the page says how to do without.
- **2026-12-28** — Python library, step 4 (mynos-r0g0.4): `mynos.window` (pixels shared with displayd
  through attach's shared message here; attach_copy and the changed tiles put from another machine;
  events, fullscreen, the clipboard) and `mynos.media` (pictures through imaged, a tone, samples and
  the microphone through soundd, files through mediad); request parameters flat as replies. With
  the next session's two: at most 256 channels open (the one idle longest closed), a recording's
  nesting by pid (ten thousand calls in 80 ms). On MyNOS x86-64 a window's pixels read on the screen.
- **2026-12-28** — Python library, step 5 (mynos-r0g0.5): `mynos.ai` and `mynos.agent`: llmd's models, an
  agent whose tools are services' requests and Python functions; a tool that changes something called
  only after a person's yes (approvals), with confirm=False not offered; a tool's reply data, not
  orders; a budget always (tokens, money); agentd's fence for fewer rights (mynos.ai.delegate). The
  Python guide (agent1's doc/guides/python.md) has parts 3, 4 and 5 (trace and system, window and
  media, models), run by tests/guides/python.py with the fake model. With the next session's two: a
  window whose attach fails is destroyed; no channel taken past the limit while all are busy. Types
  in signatures without quotes.
- **2026-12-28** — (branch `pymynos-remote`) Pairing: who says no and begins again at once is not taken for another machine (mynos-cog0), and the other
  side is told of each attempt, not only of the first (found by the round on AArch64): the number is revealed only to a commit that answers ours of this pairing. nettools 1.24, not published
  before, has it. ipcd: the services of a user other than the first are reached by that user from another machine (mynos-65bf).
- **2026-12-28** — Python library, step 6 (mynos-r0g0.6): the manual's chapter 26, Python (the library's
  reference); the example application, `python3.13 -m mynos.talkers`: a live window of which programs
  call which services (the recorder a second at a time, nodes on a circle, lines as thick as the talk),
  checked on MyNOS by its window on the screen and the calls it saw.
- **2026-12-28** — mynos.talkers: one node a process, named by the service it registered (display, not
  displayd beside it), else its program (Recording.label); the manual says the recorder is one for the
  machine (while talkers runs, trace finds it busy). py313-mynos (dry run on mynos-packages d38d371: one
  entry added, nothing else) and pymynos's sdist and wheel (installed and tested with Python 3.10 and
  3.13) are ready, not published.
- **2026-12-28** — The Python library's licence: python/mynos/ named in mynos-lib/COPYING.LIB's "the Library"
  (and in COPYING, README, licenses.md); python/LICENSE its copy, the same bytes (sec_pymynos checks it), in
  pymynos's wheel and sdist (license-files) and in py313-mynos (share/doc/py313-mynos/LICENSE); pyproject's
  urls (the repository, the guide, the reference) and classifiers, no person named. Both rebuilt, not
  published.
- **2026-12-29** — Zeta's isometric rooms on the MSX1 and MSX2, a trial (branch `iso-msx`, mynos-3rsx.54):
  `isoroom.zt` runs in screen 2, the same pixels, a step 47 ms for the Spectrum's 42; not Knossos.
- **2026-12-29** — The MSX's isometric compositor (`runtime/isomsx.asm`, branch `iso-msx`, mynos-3rsx.54):
  isoroom's step 52,000 T for 172,000 (14.5 ms, within a frame), a room 0.33 s for 0.73, the same pixels
  (`isopix.zt`, new); 390 bytes of ROM, 19 of RAM. The Spectrum's engine as it was.
- **2026-12-30** — Knossos, the whole game, on the MSX1 (branch `knossos-msx`, mynos-4zav.77): a 256 KB
  MegaROM, the labyrinth's buffers in the duel's backdrop, bank 0's code in its last bank; four ROM-write bugs
  found (run_rom's WATCH); its scenarios 93 of 93 on the 128K, 88 of 88 on the MSX; the 128K's builds the same bytes.
- **2026-12-30** — The Escape Trial on the MSX1 (branch `knossos-msx`, mynos-4zav.77): `game … cells`, the
  Spectrum's cells on screen 2 (runtime/msxcell.asm); an asm block's written data and operands in RAM on the MSX
  (gen.ml); knossos/msx.zt's seven procedures; the 128K's builds the same bytes; Zeta's suite 619 ok.
- **2026-12-30** — Knossos's isometric world on the MSX1 (branch `knossos-msx`, mynos-4zav.77.1): `once`, `flip`,
  `dark`, `top`, painted blocks and the pictures in a MegaROM's banks; `isopalace.zt`, the 128K's bitmaps to the
  pixel at 17 steps (`# expect bits: same`); every other build the same bytes; Zeta's suite 615 ok.
- **2026-12-30** — The MSX's duel at the 128K's pace, step by step (branch `knossos-msx`, mynos-4zav.77): each
  step the Spectrum's time for what it draws (21, 52, 60, 85 ms: nothing, Theseus, the Minotaur, both), the
  windows of the parries and the counter as long; `when zx: proc …` on one line, `fight.zt` five prefixes and
  two lines from next's. Against Fuse, contention counted: 28.7 ms a step for 29.8 (mynos-3rsx.56).
- **2026-12-30** — Knossos's whole duel on the MSX1 and MSX2, a trial (branch `knossos-msx` from `duel-msx`,
  mynos-3rsx.56): the Duel Trial with its rules, texts, music and sounds, one source with the Spectrum's
  (`duel/fight.zt`: seven lines and an indentation; the vase's drawing for the MSX in `duel/vase_msx.zt`), Zeta's
  `backdrop tiles` on the MSX. 445 steps of a fight the Spectrum's to the pixel; the game's 19 scenarios pass on
  both MSXs; 7.5 KB of RAM of the 13 there are. The Spectrum's builds, Knossos's too, the same bytes. Not in
  next: Alessandro's files change. Not tried on a real MSX.
- **2026-12-29** — Large sprites on the MSX's screen 2, a trial (`runtime/figmsx.asm`, branch `duel-msx` from
  `iso-msx`, mynos-3rsx.55): Knossos's Theseus and Minotaur over their vase on an MSX1, moved with the keys
  (`figduel.zt`), none of the fight's rules; the Spectrum's pixels (`figpix.zt`); both redrawn in 32 ms (the
  Spectrum 61), one in 15 (27). A MegaROM: 47 KB of frames, 7 KB of RAM.
- **2026-12-29** — sh: Tab completes the programs of PATH whose names have a dot, such as pkgsrc's
  python3.13 and pydoc3.13. Before, only `.byte`/`.opt` files and names without a dot were in the list
  (mynos-mfyx). Lane e's seventh boot checks it with a copy of hello.byte named hello3.13.
- **2026-12-29** — AArch64: a GICv3 beside the GICv2, and macOS's HVF in run-demo.sh and run-qemu.sh
  (Tommaso Schiavinotto's pull request #1). run-qemu.sh now gives `virt` a GICv3, so the suite had
  stopped booting with the GICv2, that KVM on a Pi 4 uses: `GIC=2` asks for it, and lane a boots
  tests/smp with both (mynos-6qe2). No Mac to try HVF on here.
- **2026-12-29** — gcc and g++ 14.2 with binutils run in MyNOX, x86-64 (`ports/gcc`, mynos-7wqy.49; not
  published): hello in C and C++, GNU hello's configure 19 s, make 5.5 s, `-j4` 3.8 s. Two defects it found:
  pagerd kept 8 MB on any machine (now an eighth of the free memory, 8 to 256 MB: `gcc -c` 0.7 to 0.05 s),
  and `ppoll`, `pselect`, `epoll_pwait` ignored the mask of signals (`make -j` waited for ever).
  A third by pkgsrc's bootstrap there: after 100,000 files opened since the boot, ext2fs's and fatfs's
  descriptors were taken for pipes' and no shared program of that disk started (mynos-0ikw, fixed).
  Next: pkgsrc's bootstrap in MyNOX. MyNOX on the other processors: mynos-7wqy.50.
- **2026-12-29** — gcc as a native package for the three processors (`ports/gcc/package`, mynos-7wqy.49):
  installed from a local index, C and C++ (exceptions, threads) compiled and run on MyNOS (FAT, its sh) on each, on MyNOX
  (ext2, `make -j`) on x86-64, there with 512 MB too; `pkg remove` leaves nothing. Its sources in one archive beside it
  (`ports/gcc/sources.sh`). On the way: an empty path is ENOENT, not the current directory (mynos-ge0l: `rmdir("")` removed it);
  `#!!` commands start from any program; pkg gives programs their x on ext2.
  MyNOX has `pkg` (Cesare): the native packages and pkgsrc's; MyNOS's own, in OCaml, it says to install in MyNOS.
- **2026-12-29** — libmynos: an empty path is ENOENT for every call; it was
  taken for the current directory, and rmdir("") removed it (mynos-ge0l,
  found on next). Checked by tests/stdio.
- **2026-12-29** — The suite: main's two corrections of its waits (mynos-biip).
  The network's boot has 240 s (under KVM it was cut at 40, before the
  agent's last checks), and the System window's Next is pressed until a
  call's arrow shows.
- **2026-12-29** — pkgsrc's Python is 3.13.15nb1: `sys.platform` is `linux`, not `linux2` (mynos-7wqy.53; `ports/pkgsrc/pkgsrc.patch`).
  Installed from the public index and upgraded with `pkg upgrade` on MyNOS (FAT); its modules tried before and after, the same.
  Still missing in libmynos, found by it: `clock_getres` (so `asyncio` does not start) and `sem_open`'s `/dev/shm` (`multiprocessing.Pool`).
- **2026-12-29** — `hwsupport` (mynos-ypwd; doc/decisions/hwsupport.md): which of this machine's hardware MyNOS supports,
  partly or not, by kind, each driver running this boot or not; the Hardware window from Settings. Its table,
  `system/hwsupport.txt` (`/share/hwsupport.txt`, about 190 lines): **a new driver changes its lines there in the same
  change**. hwinfo writes `/tmp/hwinfo/pci.txt` at every boot; sound/1's `card` (the codecs) and acpi/1's `parts` are new.
- **2026-12-29** — pkgsrc builds packages inside MyNOX on x86-64 (mynos-7wqy.51): its bootstrap, then Perl 5.44, Python 3.13 and
  Emacs 30.2 without X, which runs, edits, compiles its Lisp and starts programs. `ports/pkgsrc/native-tree.sh`, `mk.conf.native`;
  the steps in doc/guides/pkgsrc.md, 9.
- **2026-12-29** — displayd: the pointer over a window with the whole screen, and in the second user's
  session, was at a quarter of its place since the zoom in quarters (mynos-69ff.4: one division left in
  whole factors). Corrected; a small window zoomed to the whole screen goes past 4x again (an emulator's
  on a large screen). tests/viewer follows the quarters.
- **2026-12-29** — a server bound to 127.0.0.1 is reached from this machine only (mynos-v4my: from the network too, before):
  net/1's `listen_at`, `udp_bind_at`. A library loaded by a thread no longer takes another thread's memory (mynos-94i8: a file
  mapped with MAP_FIXED left its range free for a moment). And what Perl's own test suite, run in MyNOX, found in libmynos:
  `dirfd`, `accept` of a client already gone, `ftruncate` on O_APPEND, `listen` on port 0, an orphan's parent (mynos-7wqy.51);
  and `clock_getres`, without which Python's `asyncio` did not start (mynos-7wqy.54).
- **2026-12-29** — Python's `shutil.copy2` and `asyncio`'s child processes work, the published python313's too (mynos-7wqy.55, .54):
  extended attributes answer ENOTSUP, not ENOSYS; `ioctl(FIONBIO)` works on pipes and files. Still missing: `multiprocessing.Pool`
  (named semaphores).
- **2026-12-29** — `syscall(2)` with a call about descriptors or files is libmynos's (mynos-7wqy.56): programs on libuv, CMake the
  first, waited for ever, their closes lost.
- **2026-12-29** — Emacs 30.2 published, x86-64: `emacs30` (X with Athena, images, XML, SQLite, threads in Lisp) and `emacs30-nox11`,
  built inside MyNOX by pkgsrc, with fifteen libraries (X's, tiff) that they need. Installed from the public index on a clean MyNOX,
  `startx`, a window, a file saved; and in the terminal on MyNOS itself. Perl is ready (it asks for the level 2.1.2: `ports/pkgsrc/levels`).
- **2026-12-30** — On one processor (the i386) a message's receiver runs next, as on several since November: beside four threads
  that only compute a request takes 2.9 ms, 98 before, a file mapped 7.8, 590 before (mynos-5c35; `tools/bench-turns.sh`).
- **2026-12-30** — pkgsrc inside MyNOX done again from an empty disk, on main's e47fdfb1: 92 packages, up to Perl and both Emacs,
  the published ones the same but for the binaries' `.eh_frame_hdr` (mynos-7wqy.51). Two steps were missing in doc/guides/pkgsrc.md, 9:
  `user password` before `sudo`, and gcc by its whole path for the bootstrap.
- **2026-12-30** — `py313-mynos` 0.1.0 published for the three processors (Cesare's yes; mynos-packages b871c4f, release pkgsrc-2.1),
  the archives built from python/ at 54872d87. It asks for no level: tried on 2.1.1 (bc818393) and 2.1.2. From the public index
  on new FAT disks, the three processors (AArch64 emulated): the guide's first example, every service described, a recording. `pymynos` is not on PyPI, on purpose.
- **2026-12-30** — Doom, a Prolog and VICE from pkgsrc (mynos-6m7x), x86-64, packaged and tried, not published: `chocolate-doom`
  3.1.0 with `freedoom` 0.13.0 (a level played: keys, mouse, sound), `vice` 3.10 without the C64's ROMs (screen, keyboard, SID, a .prg,
  a .d64), `swi-prolog-lite` 8.0.2 (built inside MyNOX: a program from a file, line editing, Ctrl-C, threads). On MyNOS's desktop and in
  MyNOX, which has now `fullscreen PROGRAM` (a program of MyNOS's display without X) and sound (soundd in its init).
- **2026-12-30** — A semaphore, a lock or a condition shared between processes works (mynos-7wqy.54): the kernel knows a futex in
  shared memory by its place there, not by the process alone; `sem_open` in libmynos (`/tmp/.shm-NAME`), `PTHREAD_PROCESS_SHARED`
  conditions. Python's `multiprocessing` (Pool, Queue, Lock) runs with the python313 already published. A wake nobody waits for costs
  75 ns, 170 before (`tests/bench/futexes.c`): the table is searched only as far as it is used.
- **2026-12-30** — MyNOX on the i386 and AArch64 too (mynos-7wqy.50): `tools/build-mynox.sh ARCH`, `ARCH=... tools/run-mynox.sh`,
  with tcc, make, curl, git and X, as on x86-64. tcc's own linker learnt what gcc's libmynos needs there (`ports/tcc/patches`). Where
  the image is built, lane c checks it, X too (its 41 checks pass on both; AArch64 emulated). Perl, Emacs and pkgsrc's own build stay x86-64's.
- **2026-12-30** — Doom, Freedoom, VICE without ROMs, SWI-Prolog and their nine libraries published for the x86-64 (Cesare's yes;
  mynos-packages 9262bc9, release pkgsrc-2.1; mynos-6m7x): installed from the public index and run on MyNOS and MyNOX.
- **2026-12-30** — SDL programs inside MyNOX's X session (mynos-7wqy.60): pkgsrc's SDL3 3.4.16nb1 has X11's driver before MyNOS's;
  Doom, VICE, DOSBox-X and ScummVM are windows of twm's, not built again. With it MIT-SHM in Xmynos and System V's shared memory in
  libmynos: a frame of 800x600 in 0.65 ms, 43 or more before; Doom 418 frames a second in X, 509 outside. A pointer that a program hides
  is hidden. A virtio queue leaves out answers to requests it never made: soundd ended after a restart of QEMU's machine that was playing.
- **2026-12-30** — `vice-roms` (mynos-7wqy.62), in `vice` 3.10nb7: the C64's ROM images, and the other machines', taken from VICE's own
  sources by who uses them, checked by their hash, put in `~/.local/share/vice`; tried on MyNOS and MyNOX, x86-64. Not published yet, nor
  is SDL3 3.4.16nb1. DOSBox-X falls when it goes to the full screen (mynos-7wqy.63).
- **2026-12-30** — Perl's own test suite in MyNOX (mynos-7wqy.52): of 2934 files 30 had problems; corrected in libmynos and netd what was
  ours: `getservbyname` and `getnameinfo` closed a file of the program's, a datagram socket's port and a client's were not told (net/1
  `local`), `chdir` through links, `getcwd` in a removed folder, `/dev/tty` without a terminal. A handler ends `waitpid` and a
  socket's receive and accept with EINTR (mynos-7wqy.58). pkgsrc's bootstrap and Perl build inside MyNOX on the i386 too.
- **2026-12-30** — Programs on AArch64 know what the processor has (mynos-3709): AT_HWCAP and AT_HWCAP2, Linux's bits. A Pi 5's
  AES, SHA-2, LSE atomics and dot product are used at last: AES-128-GCM about 510 MB/s, 91 before; SHA-256 1163, 227 before
  (Pi 500, the code alone). A Pi 4's processor has no AES nor LSE.
- **2026-12-30** — A dynamic program with much thread-local data of its own (2 KB on the i386, 4 on 64 bits: CMake) starts too when its
  libraries are symbolic links (mynos-8724): the loader gives it memory before it opens them. `chocolate-doom`, `freedoom` and `vice` build
  for the i386 and AArch64 as they are (cross, about two minutes each).
- **2026-12-30** — A Pi 4's and 400's Wi-Fi bus at 41.7 MHz, 25 before (mynos-i1lk): 20 MB from a Pi 400 in about 3.3 s, 3.9 before;
  to it 10 s, as before: its limit is elsewhere (mynos-rcry).
- **2026-12-30** — wifid takes the country from the network it joins (802.11d), when `wifi.env` has no `COUNTRY=` (mynos-rcry): 20 MB to
  a Pi 400 in about 2.4 s, 9 to 12 before, with the bus at 41.7 MHz.
- **2026-12-30** — On a Pi 5 the kernel's TLB flushes wait for the other processors' last writes too: Arm's erratum 4193800 of the
  Cortex-A76 (mynos-5p8k), as Linux.
- **2026-12-30** — Ariadne 0.20 published for MyNOS 2.1 (mynos-packages 376769e, from next ff05457d; bytecode, native for x86-64,
  AArch64 and i386): its tabs, address bar and suggestions at the GUI scale of Settings, the page untouched (mynos-pl2x); private
  windows, Ctrl-Shift-N, the window's menu or `ariadne --private`: no cookies nor history kept (mynos-v4g7). Installed and tried on
  the three. The bytecode needs a runtime of 2.1 with the users' and floats' primitives (as the Pis' next 2de78d5d).
- **2026-12-30** — DOSBox-X goes to the full screen (mynos-7wqy.63): `dosbox-x` 0.84.3nb17 took a screen's size that it did not know, -1, for
  65535 and drew past its surface; and its picture is now enlarged, there and in a window made larger. Published for the three
  processors (Cesare's yes; mynos-packages 49c2f52). No change to the system or to SDL.
- **2026-12-30** — Published on Cesare's yes, once the round on 91ef01d4 was clean (mynos-packages 4bcad74, release pkgsrc-2.1, 57 archives):
  `SDL3` 3.4.16nb1 (its programs open in X's session), `vice` 3.10nb7 (`vice-roms`), and Doom, VICE and their libraries for the i386 and
  AArch64 too, eleven of X's among them. `swi-prolog-lite` for the i386 is built (inside MyNOX) and tried, not published; AArch64's is being built, emulated.
- **2026-12-30** — Emacs (`emacs30-nox11`, and `emacs30` with X), Perl and SWI-Prolog built inside MyNOX i386 (mynos-7wqy.67), the versions
  published for the x86-64; pkgsrc's Emacs without GMP, whatever the build machine has. Published with
  their libraries, 12 packages (Cesare's yes; mynos-packages 7b79090); the AArch64's are being built.
- **2026-12-31** — (branch `ext2-index`) ext2fs keeps the names of a folder of two blocks or more in memory, and the room of each
  of its blocks (mynos-h57l): a file made costs the same in any folder, 1.2 to 1.4 ms at 1000 as at 12000 names (x86-64, KVM; 5.5 at
  12000 before), a name not there 0.02 (2.3). Nothing changes on the disk. tests/ext2: the part `many`, a folder of 1500 names
  changed in every way; `EXT2FS_CHECK=1` compares each index with its folder.
- **2026-12-31** — sshd: what a client sends after its command has ended is dropped; it was the next session's input, on the console
  used again (mynos-2sfy): git push over ssh failed in 4 % of the turns, and one session's bytes could reach another's. nettools
  1.25, not published yet.
- **2027-01-01** — Emacs (`emacs30-nox11`, and `emacs30` with X), Perl and SWI-Prolog for AArch64 too (mynos-7wqy.67), built inside
  MyNOX and tried on MyNOS and MyNOX, emulated, never on a real machine. Published with their libraries, 12 packages
  (Cesare's yes; mynos-packages de2a4ff). The cross-built C++ libraries ask for a libstdc++ that MyNOS has not (mynos-7wqy.68, open).
- **2027-01-01** — The ASUS TUF Dash F15 starts from a stick with 16 processors, 48 GB and its I219 on the network. USB storage on an
  xHCI no longer sleeps after each transfer (mynos-h8wh: a program started in 8 ms there, not 735), Tab opens only the files that
  begin with the word; Ariadne's crash as a video plays corrected (mynos-446r).
- **2027-01-01** — usbd drives every xHCI of a PC, four at most, not the first on PCI alone (mynos-gx3x.2): a laptop with Thunderbolt
  has that port's first, and its keyboard, sound and sticks on the chipset's. Lane c has a machine with two. Seen
  the same day on the ASUS TUF Dash F15, from a stick.
- **2027-01-01** — netd drives Intel's I219 (the chipsets' from Skylake to Raptor Lake) and the 82574L, polled (mynos-e8c3:
  `services/net/e1000e.c`; `pccard.h`, the table of a PC's cards). Lane c: QEMU's e1000e, 3 MB each way, the cable out and in. Not
  tried on an I219 yet. The same day, on the ASUS TUF Dash F15's (lent to QEMU by VFIO): DHCP, 60 MB received, 20 MB each way the same.
  Then started from a stick there: the network at once, 26 600 frames in, none dropped.
- **2027-01-01** — x86-64: up to 16 processors (8 before) and, under UEFI, up to 128 GB of RAM (13.6 before), ordinary pages from
  above 4 GB first so that devices of 32-bit DMA keep room (mynos-cdeq; measures in decisions/smp.md). Tried in QEMU with 48 GB
  (`tests/smp/bigpc.sh`); the same day on the ASUS TUF Dash F15, from a stick: 16 processors, 48 GB.
- **2027-01-01** — `gputop` (mynos-64qu): is the GPU working, and for which programs; utils 1.8 published for MyNOS 2.1 (mynos-packages
  395a64f, from next a96ab31f). The engines' busy time needs a system from a96ab31f on; an older one's services say they do not tell it.
- **2027-01-01** — The pointer held (mynos-ep9e): a window with the keys may take the mouse's distances (display/1 `hold_pointer`, the event
  `motion`), so a game that looks round has no screen edge; Ctrl-Alt-Esc, or anything that takes the keys, gives the pointer back. Xmynos
  and SDL 3 ask for it. Tests: tests/viewer ("hold: ..."), lane c; not tried on a real board yet. xserver revision 3 not published.
- **2027-01-01** — mesa 26.3.3-3 published for MyNOS 2.1 (mynos-packages 7bfcf2e): on Intel buffers up to 64 MB, as Wine's Direct3D
  takes them (mynos-rozu). `ports/mesa/build.sh` unpacks a source again when its patch changed.
- **2027-01-02** — The time zone (mynos-fskb, `doc/decisions/time-zone.md`): `date zone Europe/Rome`, or Settings' Time zone; the bar, the
  Clock, `date`, `ls -l`, `touch -d` and ported programs (`/etc/localtime`) show local time, summer time by itself. The system's clock
  stays UTC. All 598 zones are on the RAM disk (`/share/zoneinfo`). Lane k: `sec_zone`. FAT's dates and web pages' `Intl` are still UTC.
- **2027-01-02** — x86-64 (mynos-sx86): the processors' full speed (HWP) and deep sleep (C6) for the idle ones, which leaves the turbo to those
  that work: on the ASUS TUF Dash F15 `bench cpu` 791 -> 1016. `nohwp`, `nodeep` on the kernel's line. `/proc/stat`'s idle time counted
  from the kernel's start.
- **2027-01-02** — A PC's five Wi-Fi drivers (athd, ath5kd, iwmd; sta.c's rt2860d and brcmsd) scan again before a join if their list of networks is older than 15 s, so at every try again
  (mynos-hgx9): a router started again on another channel was tried for ever on the old one (the TravelMate, off the network for
  hours after a power cut). Compiled; not tried on a machine yet.
- **2027-01-02** — Names that lead elsewhere (empty, `..`, with a `/` or a NUL), on a damaged or hostile disk or from another machine, are
  left out of every file service's lists by the library (`Fs`, mynos-jdu2): on ext2 and FAT a walk (`cp -r`) never ended, or broke off.
  FAT: the file by its short name. Lane k: `names`, `namesfat`. In `sshfs` from the next nettools.
- **2027-01-02** — A folder that is, again, one it is in (a damaged disk, or one made on purpose) is listed and not entered, on ext2, FAT and
  exFAT (an I/O error; mynos-9rep): `cp -r` and `find` went round in it for ever. Lane k: `names`, `namesfat`, `namesexfat`.
- **2027-01-02** — ext4 drives, read only (mynos-e35k.14): `services/ext4/ext4fs.ml`, `doc/decisions/ext4.md`. The last changes of a drive
  pulled out of a Linux machine are read from its journal, without writing it. What `ntfsfs` and `ext4fs` have in common is
  `services/fs/readonly.ml`. Lane k: `sec_ext4` (disks that Linux filled, three of them pulled out, damaged ones, a stick in the whole
  system). x86-64 and i386; not tried with a real disk.
- **2027-01-02** — NTFS drives, read only (mynos-e35k.14): `services/ntfs/ntfsfs.ml`, `doc/decisions/ntfs.md`, started as `exfatfs` is
  for a drive that is plugged in; compressed files and links too. Lane k: `sec_ntfs` (disks filled by ntfs-3g and by Linux's ntfs3,
  damaged ones, a stick in the whole system). x86-64 and i386; not tried with a real disk, nor with one that Windows wrote.
- **2027-01-02** — `exfatfs`: the same as `fatfs` below (mynos-9hl9): a stick pulled out during a rename had two names with one file's
  clusters, and was read only from then on. The next mount's walk finishes the move; saving over a file never leaves its name missing.
  Lane k: `fatcuts.py exfat`.
- **2027-01-02** — `fatfs`: a machine that stops, or a stick pulled out, between any two writes leaves no cluster in two files (mynos-4qc2).
  The FAT's sectors go to the disk in an order in which no file leads to a cluster still free there; a rename is one write
  where both entries are in one sector, else both are marked as one file's until it is done, and `fatfs` finishes it when it next reads
  either folder; a file renamed over another (every `Save`) takes its entry, so that the name is there all the time, and keeps its
  date. Lane k, `cutsfat`: the disk after every one of 2900 writes, FAT16 and FAT32 (`tests/ext2/fatcuts.py`).
- **2027-01-02** — UHCI, the USB 1.1 controllers of Intel's chipsets and VIA's (mynos-r9g1, `services/usb/uhci.c`): keyboards and mice
  that an EHCI without a hub of its own hands over (ICH4 to ICH10), and all of USB on PCs before USB 2; sticks too. Up to 12 controllers
  (an ICH9 has 8). No isochronous transfers, as on OHCI. Lane c: `sec_uhci`, a low-speed keyboard made of a script
  (`fakedev.py lowkbd`), and the borrowed device on UHCI. Tried in QEMU only.
- **2027-01-02** — exFAT (mynos-e35k.13): USB sticks over 32 GB and external disks, read and written, by a service of its own
  (`services/exfat/exfatfs.ml`, `doc/decisions/exfat.md`), started as fatfs is for a drive that is plugged in. Lane k: `sec_exfat`
  (random operations judged by fsck.exfat; a stick Linux filled; the machine stopped while it writes). Not tried on a real stick.
- **2027-01-02** — USB drives taken out safely (mynos-e35k.12): `eject usb0`, or Eject in Files: refused, with the program's name, while
  files are open there; else all written (the drive's cache too, an ext2 left clean), unmounted, the drive let go (fs/1's `finish` from a
  program; block/1's new request `eject`), and not mounted again until it is plugged in again. Eight USB drives mounted by themselves, not
  four. Lane c: `sec_eject`. Tried in QEMU (x86-64), not on a real stick.
- **2027-01-02** — usbd: USB 3 hubs (mynos-e35k.2), and devices at 10 and 20 Gb/s, whose first packet had the wrong size. Lane c: a hub
  made of a script (`fakedev.py hub3`), no devices behind it; neither tried with a real hub or a real 10 Gb/s device yet.
- **2027-01-02** — The Hardware window by device and by driver, live (mynos-hb75; doc/decisions/hwsupport.md): who drives each device and how
  that driver runs now (since when, restarts, processor, memory, its last lines), each driver's devices, a device plugged in or taken out
  said within seconds. From Settings' "This machine..."; sysmonitor 1.5 (not published) opens it on a driver. No start or stop there, by the
  owner's choice. Lane c: `sec_hwsupport` plugs devices in and out with the window open. Seen on i386 in QEMU only.
- **2027-01-02** — fatfs (mynos-69f2): new files' entries and the FAT written together once a second, new data in a free piece of the disk: on a USB
  stick a small file made in 15 ms, not 60. A closed file is on the disk within 1.25 s; an fsync, a removal or a rename writes at once.
- **2027-01-02** — nettools 1.25 (mynos-packages b203a1d; mynos-2sfy) and sysmonitor 1.5 (cce6d44; mynos-hb75) published, MyNOS 2.1's index
  only, on Cesare's yes. Checked online: the index's versions and the archives' hashes; `pkg upgrade` from the web not tried.
