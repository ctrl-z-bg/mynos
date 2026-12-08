# Decision: a service with more than one provider (js: QuickJS or V8)

- **Issues:** mynos-85zk.9; builds on mynos-fazw (package-services.md)
- **Date:** 2026-12-08
- **Status:** proposed, for the owner's review; nothing built. The outline
  was agreed on 2026-12-07.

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

## Proposed

### 1. init knows which names have providers

`init.rc` gets one more kind of line, and jsd's becomes it:

    provide js jsd          the service js; the system's own provider

A package says the same in its services file, through a spec's field
(`PROVIDES='js jsd-v8'`):

    provide js /disk/pkg/jsd-v8/jsd-v8

- **Only a name `init.rc` lists can be provided by a package.** Who serves
  `js` sees everything in the pages: a package cannot pick a name of its
  own to take over. `display`, `keys`, `netd`'s names are not listed.
- If jsd leaves the system one day, the line is `provide js` alone.
- In supervisor/1 and sh the service is `js`: `service restart js`,
  whoever provides it.

### 2. Which one

The first that is there:

1. the one chosen (`/disk/pkg/providers/js`, a package's name);
2. the system's;
3. any other installed.

**Installing a provider chooses it, removing it takes the choice back.**
By hand: `pkg use js jsd-v8`, `pkg use js jsd`, and `pkg use js` to see
them. The Packages window shows which is in use.

### 3. When a choice takes effect

**At the next boot, or at `service restart js`**, and pkg says so. Not at
once: open pages live inside jsd, and would lose their scripts.

### 4. At boot

js is started when `/disk` is there and the choice is known, or after the
15 seconds init already allows a machine without a disk. Nothing in the
system needs js earlier. One jsd is started, not two.

### 5. If it fails

init restarts a service that crashes, five times a minute at most, and
then gives up. For a name with providers it goes on to the next one
instead, and logs it. The choice stays: the next boot tries it again.

This covers, with nothing more to write:

- V8 without the kernel it needs (regions: address-space-regions.md), or
  on too little memory: it ends at once, and QuickJS serves;
- a fault in V8 itself: pages lose their scripts until they are loaded
  again, as with any crash of jsd today.

## Not now

- **Packages depending on a service** (`DEPENDS='js'`, met by jsd or
  jsd-v8). Needed only once jsd leaves the system, and the pkgs already
  out would refuse such a package ("no such package"). Its own step, with
  that move.
- **The name while nobody has it.** Between a provider's end and the next
  one's start, any program could register `js`; so it is at every restart
  of a service today. The answer is the registry's, for all the services
  (a name kept for init's children), and its own issue.

## The work

init: the `provide` line, the choice, the next provider. pkg: the spec's
field, the choice at install and remove, `use`. The package jsd-v8
(x86-64). A lane of the suite: a provider chosen, one that crashes and
gives way, one removed.

## Questions for the owner

1. Installing V8 chooses it (2): as proposed, or only `pkg use`?
2. A choice takes effect at the next boot or by hand (3): as proposed?
3. After five crashes QuickJS serves until the next boot (5): as proposed,
   or the choice taken back for good?
