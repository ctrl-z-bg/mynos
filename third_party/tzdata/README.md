# tzdata

`tzdata.zi`: the IANA time zone database, release 2026f, in its one-file
compact form, as Debian's package `tzdata` has it. Public domain
(https://www.iana.org/time-zones). `system/Makefile` compiles it with `zic`
(`-b slim`) into `/share/zoneinfo` of the RAM disk: 598 files, 350 KB. A newer
release: this file replaced.
