# pkgsrc for MyNOS: the trial's files (mynos-7wqy.7)

What MyNOS needs from pkgsrc 2026Q3 to cross-build its packages for MyNOX on
x86-64, from Linux. How to use it: `doc/guides/pkgsrc.md`. The trial and its
results: `doc/decisions/pkgsrc.md`.
Only the files MyNOS adds; pkgsrc itself is fetched, never kept here. The
trial ran in the mynos-dosbox container (musl-cross-make's gcc and g++),
with `/t` the trial's folder and `/mynos` MyNOS's tree.

| File | What it is |
|---|---|
| `mk/platform/MyNOS.mk` | pkgsrc's platform file for MyNOS: shared libraries (`ELF`, MyNOS's loader: the default, mynos-7wqy.39), or with `MYNOS_SHARED=no` static programs only (`_OPSYS_SHLIB_TYPE=none`, as FreeMiNT); no rpath, the run-time tools the target has (`_OPSYS_CROSS_RUN_TOOLS`) |
| `mk/tools/cross.MyNOS.mk` | the cross toolchain: `TOOLDIR/bin/x86_64-pc-linux-musl-*` |
| `mk/tools/tools.MyNOS.mk` | the tools MyNOX has, for builds inside it (mynos-7wqy.51): BusyBox's, GNU make, curl, gcc's strip |
| `tooldir.sh` | makes `TOOLDIR` (the compilers with MyNOS's flags, from `ports/target.sh`; `MYNOS_ARCH`: x86_64, i386, aarch64) and the cross root; and `/t/native`, the build machine's compilers with its own linker first |
| `mk.conf.mynos` | appended to the bootstrap's `mk.conf`: the cross settings (pkgsrc sees MyNOS, configure sees `x86_64-pc-linux-musl`), and the settings of the packages that need their own |
| `pkgsrc.patch` | the changes to pkgsrc's own files (`patch -p1` in pkgsrc's tree): five of the trial, Python's dbm and gdbm_compat's cross link (mynos-7wqy.40), ScummVM's and DOSBox-X's dependencies on MyNOS and SDL2's buildlink3 without libsamplerate (mynos-7wqy.41), OpenGL from MyNOS's mesa and SDL 1.2 from sdl12-compat (mynos-ysxl) |
| `localpatches.sh` | pkgsrc's local patches for MyNOS (`LOCALPATCHES` in `mk.conf.mynos`), made from the ports they come from: SDL3 with `ports/sdl3`'s patches and drivers, fribidi's man page, DOSBox-X on musl (mynos-7wqy.41) |
| `local/` | the longer of those patches, as files: DOSBox-X's picture enlarged (mynos-7wqy.63) |
| `pkgs/` | packages of MyNOS's, copied into pkgsrc's tree: `devel/sdl2-compat`, SDL2's interface on SDL3, which SDL2 programs take on MyNOS (`BUILDLINK_PKGSRCDIR.SDL2`); `emulators/wine-mynos`, Wine 11.0 (pkgsrc's `emulators/wine` is 9.0 and does not cross-build; mynos-m3mx.8); `graphics/mynos-mesa`, a picture of MyNOS's own OpenGL (the package `mesa`, `ports/mesa/build.sh ARCH` first; x86-64 and AArch64) that programs are built with, `graphics/MesaLib` for them, never published (mynos-ysxl) |
| `native-tree.sh` | pkgsrc's tree made ready to build inside MyNOX with its own gcc (`ports/gcc`; mynos-7wqy.51) |
| `mk.conf.native` | the settings of the builds inside MyNOX, appended to the bootstrap's `mk.conf` (mynos-7wqy.51) |
| `full.sh` | the trial from scratch, timed: bootstrap, then zlib, Lua, less, git |
| `trydisk.sh`, `tryboot.sh` | an ext2 MyNOX disk with the packages in `/usr/local`, and the checks typed at MyNOX's console (in the mynos-test container) |
| `emacs.sh`, `emacs-dump.sh` | Emacs, whose build runs what it builds: this machine's Emacs does that part, MyNOS's temacs is the package's emacs, its dump made in MyNOX (`doc/guides/pkgsrc.md`, 7) |
| `full-dyn.sh` | after `full.sh`: the same packages with shared libraries (`MYNOS_SHARED=yes` in `mk.conf`, read by `MyNOS.mk`, `mk.conf.mynos` and `tooldir.sh`; mynos-7wqy.39), the static run kept in `/t/static` (`full-dyn.sh static` puts it back) |
| `trydisk-dyn.sh`, `tryboot-dyn.sh` | the shared run's packages in MyNOX, the static run's checks and 200 starts of Lua and git, shared and static |
| `arch.sh` | packages for the i386 or AArch64 (mynos-7wqy.38): their own tool folder, cross root and packages, the build machine's tools shared |
| `tryboot-arch.sh` | a static program of the i386's or AArch64's (Lua) run on MyNOS itself, from its FAT32 disk (MyNOX is x86-64 only) |
| `tryboot-pkg.sh` | on MyNOS itself, any processor: a repository of Lua's packages on its disk, installed by pkg, run, removed |
| `trydisk-python.sh`, `tryboot-python.sh`, `python-check.py` | pkgsrc's Python in MyNOX: installed by pkg with what it needs, its modules tried (mynos-7wqy.40) |
| `tryboot-unpacked.sh` | on MyNOS itself, the packages unpacked by hand (pkg's limit on the i386, mynos-7wqy.44), Python's checks run |
| `tryboot-sdl.sh` | on MyNOS itself (x86-64 and i386 under KVM, AArch64 emulated, at the console): pkg installs (or, ARCH=i386, unpacks by hand) ScummVM and DOSBox-X from a local repository, both print their versions, then open their windows in the graphical session; three screens kept (mynos-7wqy.41) |
| `build-set.sh` | the packages to publish, built again from nothing for a processor (x86_64, i386, aarch64), shared: the packages of `set` (zlib, Lua, less, git, Python, ScummVM, DOSBox-X, pkgin) and what they need (mynos-7wqy.47) |
| `tryboot-set.sh` | on MyNOS itself, a processor: pkg installs each package of the set from a local repository, each says its version (before a publication) |
| `set` | the packages asked for by name, one PKGPATH a line: what `build-set.sh` builds (a package for some processors only, by its ONLY_FOR_PLATFORM, left out for the others: Wine, x86-64), and what `categories` files under ours; a package to publish later (Euterpe's LV2 plugins, say) needs its line here, else it goes to Libraries |
| `categories` | the index's category of each of pkgsrc's packages (mynos-uu03): by name, else by pkgsrc's category for the set's, else Libraries; `tools/pkg-build-pkgsrc.sh` reads it (through `tools/pkgsrc-category.sh`) |
| `levels` | the oldest MyNOS a package runs on, where it needs one (Perl: 2.1.2) |
| `needs` | MyNOS's own packages a pkgsrc package needs besides pkgsrc's, in its index entry's `depends` (wine: xserver; tuxracer, luanti: mesa, xserver) |
| `tryboot-categories.sh` | on MyNOS itself (x86-64): a pkg of before and this tree's read an index with the categories from a local repository; the Packages window's screens |
| `sources.sh` | `SOURCES.txt` of pkgsrc's packages, what their licences ask (mynos-7wqy.48): pkgsrc's branch and folder, the distfiles (where, SHA512), MyNOS's changes at a commit; `tools/pkg-publish.sh` (PKGSRC) publishes it |
| `tryboot-pkgin.sh` | in MyNOX under KVM: pkg and pkgin on one registry (mynos-bn2u.3): pkg installs pkgin, each installs a package the other then lists, each removes the other's, pkgin upgrades one of pkg's; pkgsrc's install scripts run by pkg (four stages; a failing PRE-INSTALL leaves nothing) |
| `trydisk-emacs.sh`, `tryboot-emacs.sh` | Emacs's package tried in MyNOX: batch, then edited, saved and ended at the console |

The steps:

```sh
curl -O https://cdn.netbsd.org/pub/pkgsrc/pkgsrc-2026Q3/pkgsrc.tar.xz
tar -xJf pkgsrc.tar.xz            # (in /t)
cp -r ports/pkgsrc/mk pkgsrc/     # MyNOS.mk, cross.MyNOS.mk
cp ports/pkgsrc/*.sh ports/pkgsrc/mk.conf.mynos .
(cd pkgsrc && patch -p1 < ports/pkgsrc/pkgsrc.patch)
# then, in the mynos-dosbox container, /t and /mynos mounted:
bash /t/full.sh
```
