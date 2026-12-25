# CLAP for Euterpe

CLAP is an open plugin format (MIT, free-audio/clap). Euterpe runs each
CLAP plugin in a process of its own, `claphost`: a plugin that crashes
stops only itself, and Euterpe passes its sound through
(doc/decisions/daw.md, Plugins).

- **Plugins:** `.clap` files built for MyNOS (x86-64 or AArch64), in
  /home/user/.euterpe/clap or in a package's /usr/local/pkg/NAME/clap. Euterpe
  finds them when it starts; they are in each strip's + FX menu.
- **No plugin windows:** CLAP's windows are X11's, macOS's or Windows'.
  Euterpe shows a plugin's parameters as knobs.
- **Effects only** for now: no instruments, no latency compensation.

`include/clap`: CLAP 1.2.11's headers (MIT, their LICENSE beside them).
`plugins/mynos-test.c`: test plugins (a gain, a tremolo, one that
crashes), not packaged. `plugins/mynos-test-cpp.cpp`: a C++ one (an
echo), built with musl's g++ and shipped with libstdc++.so.6 and
libgcc_s.so.1 beside it: how C++ plugins come to MyNOS.
