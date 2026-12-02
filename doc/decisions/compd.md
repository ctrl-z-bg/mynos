# Decision: compd, a (de)compression service

- **Issues:** none
- **Date:** 2026-11-29
- **Status:** proposed, and built at the owner's word (2026-11-29: "why not
  do fontd and compd"). To be reviewed.

## Why

Ariadne asks every server for compressed answers (Content-Encoding: gzip,
deflate, br, as browsers do) and decodes them with its own OCaml
decoders (`ariadne/brotli.ml`, `ariadne/inflate.ml`). They are correct
and memory-safe, but bytecode: Repubblica's 477 KB page takes about
100-120 ms to inflate on the host, twice that in MyNOS; a compression
bomb of 1 GB takes 6 s to reach the 64 MB limit. The reference
libraries in C do the same in a few milliseconds.

`browser.md`'s rule is "C only in services for specific jobs": C that
parses untrusted bytes (a server's answer) runs in a process of its own,
where a bad stream crashes the service, not the browser. Decoding
compressed data is such a job, and other programs need it too: `fetch`,
`pkg` (its packages), fontd (WOFF's zlib, WOFF2's Brotli).

## The choices

- **compd**, a service in C, registered as `comp`, protocol `comp/1`,
  with the reference libraries vendored unchanged: zlib 1.3.1
  (`third_party/zlib`) and Brotli 1.1.0's decoder (`third_party/brotli/c`).
- **Requests:** `decode coding data limit`: gzip, deflate (zlib, or a bare
  stream, as servers send both), zlib, raw, br; the output stops at
  `limit` bytes (an error past it: a bomb is stopped where it would
  exceed). `encode coding level data`: gzip, zlib, raw (zlib's deflate;
  Brotli's encoder is large and nothing needs it yet). `describe`, as
  every service.
- **The client:** `Comp` in mynos-lib (typed IPC, as `Images`).
  Ariadne's Loader decodes through compd when it is there and with its
  OCaml decoders when not (a MyNOS without compd, the host's tests).
- **Started at boot** (init.rc), last, so that the other programs keep
  their pids.

## The data's way

A large message travels in pages: MyNOS's IPC maps its pages into the
receiver (`__OS_mapPagesTo`, mynos-core/kernel/ipc/ipc.c), no copy. The
OCaml binding then copies a received message into a string
(`caml_mynos_recv`), and the sender builds one: a memcpy each, about
50 microseconds for a 500 KB page, against tens or hundreds of
milliseconds of decoding. A zero-copy binding (a Bigarray over the mapped
pages) is not needed for compd; if a service ever moves enough data for
the copies to show, it is the binding's change, for every service.

## Not now

- Streaming (a body decoded as it comes): requests are whole bodies.
- Brotli's encoder.
