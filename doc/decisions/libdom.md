# Decision: the DOM inside jsd (libdom)

- **Issues:** mynos-cizl
- **Date:** 2026-12-10
- **Status:** proposed; the owner asked for a branch (`libdom`) and a
  start, QuickJS's jsd first (2026-12-10).

## Why

A page's scripts run in jsd, its DOM lives in Ariadne: every DOM access
from a script is an IPC round trip.

- YouTube's watch page, AArch64 (KVM, QuickJS): 121 000 DOM calls while
  it loads, 26.2 s of its 29-37 s of script time waiting for them.
- One call on AArch64, about 100 us: jsd's prelude and C ~35, the
  kernel's round trip ~20, Ariadne's decoding, dispatch and encoding
  ~26, its runtime lock ~6.5; the DOM operation itself ~5.
- Gmail on the Pi 400, a key in To: 2 681 calls, 571 ms of a 1.3 s key.
- V8's JIT works in jsd-v8 (fib 10x) and YouTube's script time is the
  same as QuickJS's: the time is in the calls, not in the page's code.
- Two steps on the call path (2026-12-10) took 8-17% off; the last idea
  there (a leaner codec) would leave ~50 us a call. Not enough.

## The design proposed

**The DOM's OCaml code as a library linked into jsd.** Not rewritten:
Ariadne's tree (`Dom`, `Nodes`), the tree operations of `Dom_api`,
`Selector` (matches, querySelector) and the HTML parser (`Tokenizer`,
`Treebuilder`, for the page and for innerHTML) are the code that passes
WPT today. A script's DOM call becomes QuickJS -> C -> `caml_callback`
into the library, in the same process: well under a microsecond.

- **jsd keeps its C main** and its thread per page's runtime; a thread
  registers with the OCaml runtime and holds its lock only during a DOM
  call (QuickJS runs the page's code outside it, as in a blocking
  section). jsd-v8 (C++) links the same library later.
- **Ariadne keeps** style, layout, paint, input, the network, cookies
  and the window, with a **mirror of each document's tree**, fed by
  batches of changes from jsd (the same `Dom` operations replayed).
- **Size and position reads** (`box`, `boxes`, `scrollInfo`,
  `computed`...: forced layouts) send the pending batch first, then ask
  Ariadne: hundreds of round trips a page instead of 100 000.
- **Ariadne to jsd**: input events (as today), what the user types in a
  form control, scroll positions, images' and media's states.
- **Cookies stay in Ariadne**: `document.cookie` is a round trip to
  Ariadne's jar; HttpOnly cookies never enter jsd.

## The owner's three questions

1. **jsd as an OCaml service with the JS engine as C?** In effect yes:
   OCaml and C in one program is how every native OCaml program in
   MyNOS is linked already (`tools/ocamlopt-mynos.sh`: libasmrun with
   libmynos and C stubs). jsd keeps its C main (`caml_startup`) and
   jsd-v8 (C++) can link the same; **each page's thread is an OCaml
   domain**, spawned from OCaml, running the page's C loop: with C
   threads registered in domain 0 instead, all pages share one runtime
   lock and a call costs 30-200 us as soon as four pages call at once
   (step 1's measures below).
2. **The DOM in C, linked by jsd and jsd-v8?** Not easier: it would
   rewrite the tree, ~250 operations, the selector engine and the HTML
   parser (~6 000 lines of OCaml with their WPT behaviour), in a
   language without memory safety, parsing hostile pages in the process
   that runs them. Its only gains (no OCaml runtime and GC in jsd, a
   call a little cheaper) do not pay for that.
3. **Security: all pages' DOMs in one process?** Not a new mixing:
   today jsd already holds every page's JavaScript heap, of every user
   (one jsd, started by init: `provide js jsd`), and Ariadne every
   page's DOM. What moves is page content and what is typed in forms
   (passwords too). The boundary that matters is the browser's: the
   network, cookies, saved passwords, the window stay in Ariadne.
   Later: one jsd per Ariadne (in the ariadne package, so that its
   version always matches the Ariadne whose code it links), then if
   wanted a jsd per site (site isolation), which this design makes
   natural. **The owner, 2026-12-10: jsd stays one system service for
   now** (MyNOS has one user); to be changed eventually.

## Open points

- **i386:** no native OCaml there; jsd would link the bytecode
  runtime (`-output-obj`), or keep the IPC DOM on i386.
- **Memory:** a second OCaml heap (jsd's), with the same give-back by
  compaction as Ariadne's (mynos-2o8l).
- **Parsing while loading:** the parser moves into jsd with the tree;
  pages without scripts go through jsd too.
- **Frames, MutationObserver, custom elements, ranges, selection,
  focus:** where each lives (most of it is the prelude's JavaScript
  already, in jsd).

## Step 1's measures (2026-12-10)

`tests/bench/ldom`: a C main with OCaml's runtime (`caml_startup`),
Ariadne's own `dom.ml` and `nodes.ml`, QuickJS (jsd's objects) on
threads of their own calling into the tree; KVM, 200 000 calls a loop,
3 rounds (2 for domains), within a few percent of each other. Microseconds
a call, the loop's JavaScript included:

| | x86-64 | AArch64 | AArch64, 4 domains | 4 C threads, one lock (x86-64 / AArch64) |
|---|---|---|---|---|
| a C function, no OCaml | 0.055 | 0.22 | 0.22 | 0.05 / 0.25 |
| firstChild | 0.18 | 1.45 | 1.56 | 28 / 87 |
| nextSibling | 0.19 | 1.55 | 1.84 | 29 / 92 |
| getAttribute | 0.40 | 3.9 | 4.8 | 60 / 196 |
| setAttribute | 0.68 | 6.9 | 8.8 | 63 / 208 |

Today's getAttribute through jsd and Ariadne: ~20 us on x86-64, 86-100
on AArch64. On AArch64 a firstChild's 1.45 us: QuickJS's C call 0.22,
the runtime lock taken and given back ~0.6, the call into OCaml ~0.4.
Four domains cost little more than one (each minor collection stops
them all); four C threads in domain 0 hand the one lock round through
the kernel at each call.

What this does not remove: the prelude's own JavaScript around each
call (getAttribute's path, its caches, `D`), ~25-30 us on AArch64 in
today's measures. It exists because calls were dear; with calls this
cheap, step 4 gives the hot operations a direct path.

## Steps

1. **Done (above):** OCaml's runtime and Ariadne's tree in a C program
   with QuickJS, on MyNOS x86-64 and AArch64; a domain per page's
   thread.
2. Ariadne's DOM code split into a library without `Style`, `Layout`,
   `Forms` (geometry and form state behind an interface).
3. jsd hosts the documents' trees and the parser; Ariadne's mirror fed
   by batches; size and position reads flush first.
4. The prelude's tree operations called in process; WPT (dom, html,
   cssom) and the measured pages (YouTube, Bluesky, Gmail's keys)
   against next at each step.
5. (Later, the owner 2026-12-10: jsd stays one system service for now.)
6. jsd-v8 links the library.
