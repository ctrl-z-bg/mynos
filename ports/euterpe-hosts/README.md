# euterpe-hosts

Euterpe's plugin hosts for a 32-bit MyNOS (the i386): **claphost**,
**lv2host** and **vst3host**, the processes that CLAP, LV2 and VST3
plugins run in, each plugin in a process of its own.

On 64-bit MyNOS (x86_64, aarch64) they come with Euterpe's own package
and this one is not needed. On a 32-bit MyNOS, pkg compiles Euterpe from
its sources when it installs it, and installs this package with it
(an older pkg does not: then `pkg install euterpe-hosts`).

Plugins themselves are packages of their own (mda-vst3, for one); install
them after this.
