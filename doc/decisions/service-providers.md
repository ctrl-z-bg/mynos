# Decision: a service with more than one provider (js: QuickJS or V8)

- **Issues:** mynos-85zk.9; builds on mynos-fazw (package-services.md)
- **Date:** 2026-12-08
- **Status:** the outline agreed with the owner on 2026-12-07
  (mynos-85zk.9); built on 2026-12-08, at the owner's word, for MyNOS 2.0.0,
  before jsd-v8 is ready: jsd-v8 can then come out as a package alone. jsd
  stays included in MyNOS (the owner, 2026-12-08).
- **Before jsd-v8 is published** (the owner, 2026-12-08): no crash of it at
  all. The next provider after a crash (5) is no reason to let it out with
  one known.

## MyNOS's principles here

- **The kernel does not change.** Which program serves a name is policy:
  init's.
- **By IPC.** A client finds `js` in the registry and speaks js/1 to
  whoever answers. Ariadne does not know which engine it has, and does not
  change. The registry's name does what a symbolic link does for Java on
  Linux.

## The question

jsd is QuickJS's: small (1.9 MB), on every processor. jsd-v8 is faster on
heavy pages, and large (44 MB), x86-64 only for now. Both are kept (the
owner, 2026-12-06). A machine should use V8 where it is installed, and
never be without JavaScript because of it.

## How it works

### 1. init knows which names have providers

`init.rc` gets one more kind of line, and jsd's becomes it:

    provide js jsd          the service js; the system's own provider

A package says the same in its services file, through a spec's field
(`PROVIDES='js jsd-v8'`):

    provide js /disk/pkg/jsd-v8/jsd-v8

- **Only a name `init.rc` lists can be provided by a package.** Who serves
  `js` sees everything in the pages: a package cannot pick a name of its
  own to take over. `display`, `keys`, `netd`'s names are not listed.
- In supervisor/1 and sh the service is `js`: `service restart js`,
  whoever provides it.

### 2. Which one

The first that is there:

1. the one chosen by hand (`/disk/pkg/services/js.use`, its name);
2. one installed as a package;
3. the system's, if it has one.

An installed V8 is used with nothing more to do, and removing it brings
QuickJS back. By hand, as Linux's update-alternatives: `pkg use js jsd-v8`,
`pkg use js jsd`, and `pkg use js` to see them. The Packages window shows which is in use.
Installing a provider drops a choice made by hand before; upgrading it does
not.

### 3. When a choice takes effect

**At once if jsd has no context (no page open), else at the next boot**, or
at `service restart js`; pkg says which. Open pages live inside jsd, and
would lose their scripts. js/1 has a request for it, `contexts`: how many are
open. No answer in two seconds (a script is running) counts as in use.
Removing or upgrading the provider that serves does not wait: its files go.

### 4. At boot

The system's jsd starts with the other services, as it did before there were
providers. Once `/disk` is there, an installed one takes its place, by the
rule of 3. (The first proposal started js only when `/disk` was there: every
machine without a disk would have waited 15 seconds for JavaScript, and the
programs' pids would have moved, for a choice most machines do not have.)

### 5. If it fails

init restarts a service that crashes, five times a minute at most, and
then gives up. For a name with providers it goes on to the next one
instead, and logs it. The choice stays: the next boot tries it again.

A provider that ends by itself, cannot be started, or does not have the name
within 30 seconds is passed over at once. `service restart js`, `pkg use` or
the next boot tries it again. This covers:

- V8 without the kernel it needs (regions: address-space-regions.md), or
  on too little memory: it ends at once, and QuickJS serves;
- a fault in V8 itself: pages lose their scripts until they are loaded
  again, as with any crash of jsd today.

### 6. If it is older than the system

A provider is a package, and the system may be upgraded under it. When init
starts one, it asks it what it speaks (every typed service describes itself)
and compares that with the system's own js/1: each request must be there, as
this MyNOS writes it. If not, it is passed over and the system's serves, until
the package is upgraded. Nothing is declared by the package, so nothing can be
forgotten. It covers js/1 only: what Ariadne's scripts find inside the engine
(`__dom` and the others) is not described, and a change there is to come with a
change of js/1.

## The name never free

The registry is first come, first served. Between a provider's end and the
next one's start no other program may take `js`: init asks the registry to
keep the names of its `provide` lines (registry/1's `keep`, for a process with
the io privilege), and then only init's own children can register them. A
package's service is one of them too: what is installed is trusted that far,
a program the user runs is not.

So a jsd being worked on cannot be run by hand in the system's place. It is
made a provider: its program in `/disk/pkg/dev/`, and a file
`/disk/pkg/services/dev.rc` with `provide js /disk/pkg/dev/jsd`; then
`service restart js`.

## What it does not do

- **A package that needs the service and not a provider** (ariadne on `js`,
  Debian's virtual packages): needed only if jsd leaves the system.
- **Move open pages** from one provider to another.
- A program that opens its first page in the instant between init's question
  (3) and the change loses that page's scripts, as when jsd restarts.

## Checked

`tools/run-tests.sh`, lane g, with the system's jsd as a package under another
name: installed, in use; chosen by hand with a page open, then restarted;
ended six times; removed. A provider that ends at once, one that does not speak
js/1, one of a name that is not listed, a program that asks for `js`. By hand:
the choice after a restart of the machine.
