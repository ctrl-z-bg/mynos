# Decision: services in packages

- **Issues:** mynos-fazw
- **Date:** 2026-12-07
- **Status:** asked by the owner (2026-12-07); the machinery implemented.
  No service has moved: jsd, mediad and the others are still the
  system's. Independent of sgcd (services started on their first
  connect), which the owner evaluated and does not pursue for now.

## MyNOS's principles here

- **The kernel does not change.** Starting, stopping and supervising
  services is policy: init's, with the calls it had (spawn, kill, wait).
- **By IPC.** init answers a typed protocol that describes itself,
  supervisor/1, as it answers power/1. pkg and sh are its clients, as any
  program may be.

## The question

A service may be a package, and another package may need it: Ariadne
would depend on jsd, which would then be installed and launched, and
would not be there on a machine without Ariadne. Packages could have
services already (binary-packages.md, 7), and `depends` installed them
first. A trial on 2026-12-07 (jsd, mediad, compd and fontd made packages
in a copy of the tree) showed what was missing:

- an upgrade left the old process serving: the new one could not have its
  name and ended, while pkg said "started";
- a removed package's service went on running;
- a service pkg had started was not init's child: nobody restarted it
  before the next boot;
- a package others needed was removed with a word only, and one nobody
  needed any more stayed, its service started at each boot.

## The choices

1. **init starts, stops and restarts services at a request**: supervisor/1
   (module `Supervisor`), `list`, `start`, `stop`, `restart`. Every service
   is init's child, whoever asked. `start` answers when the service is
   ready (it registered a name; or it ended with 0; or it has run for two
   seconds), or with the reason it is not: a service that fails at once at
   a request is not tried again.
2. **Who may ask what.** Any process, as for `kill`, with kill's line: not
   the drivers. The system's services (init.rc) can be restarted, not
   stopped: /disk or the clipboard must not go for good by a typing error.
   The packages' can be stopped, until the next boot. Only what init.rc
   and `/disk/pkg/services/*.rc` name is ever started, as before: no
   `driver` line, no program outside `/disk/pkg`.
3. **A name is one service's** (but for those init.rc lets packages provide:
   service-providers.md): its program's file, without `.byte`. The
   system's comes first, then the first package's. A package with a jsd,
   on a MyNOS that has its own, is installed, and its jsd is not started:
   "the system has its own, which stays". So a package can depend on jsd
   before jsd leaves the system.
4. **pkg** stops a package's services before its files change or go, and
   restarts them once they are in place; a package already installed that
   another needs has its services started if they were stopped.
5. **Scripts.** A package may have two, sh's: `install`, run once its files
   are in place and before its services start, and `remove`, run before
   they stop. In them `service start|stop|restart NAME` (sh's, over
   supervisor/1) works on any service, the package's or another's. They
   run in the package's directory with `PKG_NAME`, `PKG_VERSION`,
   `PKG_DIR` and `PKG_OLD_VERSION` (empty: not an upgrade). An install
   script that fails undoes the installation (at an upgrade the version
   before is gone already: the package is not installed then); a remove script that fails
   is said, and the package goes. A script can do what its package's
   programs could: no new privilege.
6. **Services of bytecode packages too**: `SERVICES='NAME.byte ARGS'` in a
   `packages/NAME/spec`, run by init on ocamlrun. If pkg had to compile
   the program, the service is the compiled one. A package `pkg optimize`
   made native (its `installed` marked so) has its services run as
   `/disk/bin/PROG.opt`, as its commands are; the bytecode if that cannot
   start (2026-12-12: the Pi 500's sshd, bytecode beside its .opt, took
   85% of a core for a third of the speed).
7. **Dependencies.** A package installed because another needs it is
   marked (`/disk/pkg/NAME/auto`); asked for by its name, it is not, or no
   longer. `pkg remove` refuses a package that others need (`-f`: all the
   same), and removes with it the marked ones that nobody needs then; an
   upgrade does too; none goes while a package's directory cannot be read
   (it may need them). Packages installed before this have no mark: they
   stay.

A spec's new fields: `SERVICES` (bytecode packages), `ON_INSTALL` and
`ON_REMOVE` (both kinds), files that go into the package as `install.sh`
and `remove.sh`. Without them a package's archive is what it was.

## What it does not do

- Start a service when it is first used: an installed one runs from boot.
- Ask a service to end: it is killed (MyNOS has no signals), and what it
  held for its clients is gone, as when it crashes.
- Versions in `depends`: the index is one consistent set, and a package
  that is needed is brought to the index's version.
- The pkgs already out: they install such a package without its scripts,
  and a bytecode package without its services. MyNOS 1.0's, which reads
  only `index.json`, finds no native package: one that needs a native jsd
  cannot be installed there (Ariadne does not run there anyway).

## To move a service out of the system, when it is decided

A spec for it (`FILES`, `SERVICES`, for the three processors), its line
out of `system/init.rc` and `system/Makefile`, `DEPENDS` in what needs it;
`tools/make-sd-raspi.sh`'s `PKGS`, which refuses packages with services;
Ariadne's WPT and development scripts, which find jsd in the system.
