# MyNOX 1: a C compiler, make and git inside MyNOX

Status: taken by agent2 on 2026-12-25, night (x86-64 done: tcc, make and
git run in MyNOX, sec_mynox checks them), on Cesare's word ("go as far
as you can on mynox"), each choice one that can be undone; for Cesare to
confirm or change. mynos-7wqy.4.

## What is wanted

In the morning, in MyNOX: write `hello.c` in vi, compile it and run it;
`make` a small project; `git init`, commit, `git log`. Built on the PC
first (cross), x86-64 first, then the i386 and AArch64 if there is time (done
2026-12-30: mynos-7wqy.50; tcc's own linker needed `ports/tcc/patches`).

## The choices

1. **The compiler: TinyCC** (tcc, `ports/tcc/build.sh`). Accepted in the
   RFC's comments. LGPL 2.1; one program of about 470 KB that compiles,
   assembles and links; i386, x86-64 and arm64 (AArch64) are its targets,
   the three of MyNOS's. Fetched from its repository at one commit of its
   `mob` branch (2026-12-24: the releases are of 2017, without years of
   fixes), the commit's hash the check; no sources kept here.
   *What it cannot do:* C11 mostly, not all; no optimiser (programs run
   slower than gcc's, compile ten times faster); no C++. GCC inside MyNOX
   (hundreds of MB, cc1's processes) is a later question.
2. **What it makes: MyNOS's programs as they are.** Static, at 0x40000000
   (`mynos.mk`), with libmynos before musl's C library: tcc's implicit
   switches are `-static -Wl,-Ttext=0x40000000`; `/usr/lib/libc.a` is a
   linker script, `GROUP ( libmynos.a libc-musl.a )`; `crt1.o` is musl's
   with what MyNOS's links ask with `-u` (libmynos's stdio, Linux's calls
   answered by the library, memcpy and memmove). A program tcc makes in
   MyNOX is the same kind of program musl-gcc makes on the PC. Dynamic
   programs (ld-mynos, libc.mynos.2.so) later, if wanted.
3. **Where it lives: MyNOX's RAM disk**, `/usr/bin/tcc` (and `cc`, the
   same file), `/usr/lib`, `/usr/include` (musl's headers, then libmynos's
   over them), `/usr/lib/tcc`. About 4 MB more (musl's libc.a 2.6 MB,
   libmynos.a 0.6, tcc 0.5, headers 1.2), some 250 files: the RAM disk
   holds 1,000 (memrofs's MAXFILES). With make and git, MyNOX's RAM disk
   goes from 8 MB to some 20. Read-only, the image's own: a person's
   programs go to their home or /usr/local, on the disk.
4. **make: GNU make 4.4.1** (`ports/make/build.sh`, GPL 3), cross-built
   on the PC like the rest. BusyBox 1.38 has no make (pdpmake is in its
   Windows fork only); GNU's is the one Makefiles are written for.
5. **git 2.47.1: cross-built on the PC** (`ports/git/build.sh`) with
   musl-gcc and libmynos, zlib 1.3.1 under it (GPL 2 and zlib's licence,
   fetched and hash-checked): local work first (init, add, commit, log,
   diff, branch, merge); clone over https (curl, TLS) and over ssh
   (nettools' ssh as git's ssh) after. Without perl, python, Tcl/Tk,
   gettext; its programs for servers and mail (daemon, http-backend,
   imap-send, git-shell, scalar) left out: 3 MB each, static. git and its
   hard links share one copy on the RAM disk (createDisk shares hard
   links' contents too).
6. **ext2:** the system's disk on ext2 is agent1's (mynos-8byl.4); git
   works on FAT, without links and modes, meanwhile.
7. **git over the network** (mynos-7wqy.17, 2026-12-25, agent2's on
   Cesare's word "vai con proc e git clone"): clone, fetch and push.
   - **https:** through libcurl (`ports/curl/build.sh`: curl 8.24.0, its
     signature checked once and its hash kept in the recipe; curl's
     licence, MIT-like) over **mbedTLS 3.6.8**.
   - **Why mbedTLS:** it is already in the repository
     (`third_party/mbedtls`, Apache 2.0) and in use by netd and
     services/js, so there is one TLS library to keep up to date, not
     two. It is small, written for systems like this one, and curl
     supports it. OpenSSL would be a second, much larger library, fetched
     and built for this alone. BearSSL is smaller still, but it has had
     no release since 2018 and curl no longer supports it.
   - **Certificates:** the server's certificate is checked against
     Mozilla's authorities, `third_party/ca-certificates`, on the RAM disk
     as `/share/cacert.pem`. That is the file netd reads, so the two
     systems share one bundle, updated by the same recipe. Another
     authority is given with `GIT_SSL_CAINFO` or `curl --cacert`.
   - **ssh:** git runs nettools' own ssh. ssh now takes OpenSSH's `-o`
     (`SendEnv`, which git passes, among them). It asks its questions
     (a new server's key, the password) only on a terminal: under git,
     a new key is refused unless `-o StrictHostKeyChecking=accept-new`.
   - **The curl command** comes with it: 1.8 MB.
   - **The size:** MyNOX's RAM disk goes from 21.6 to 28.2 MB.
     `git-remote-https`, `-http`, `-ftp` and `-ftps` are hard links
     (4.6 MB once); curl is 1.8 MB; `git-http-fetch` is left out.
   - **wget:** BusyBox's `wget https://` works with BusyBox's own TLS
     (mynos-7wqy.14). That TLS never checks the server's certificate, and
     says so, so curl is the client for https.

8. **Configure scripts** (2026-12-25). An autoconf `./configure` wants
   `ld`, `ar` and `ranlib`, and a build type from config.guess. MyNOX has
   `ld`, `ar` (which always writes the index) and `ranlib` (which does
   nothing) as scripts over TinyCC. `/usr/share/config.site`, named by
   CONFIG_SITE in init.rc, sets the build to `uname -m`-pc-linux-musl.
   That is needed because config.guess does not know `uname -s` =
   MyNOS. **A later choice for Cesare:** a patch to config.guess sent
   upstream, or uname saying Linux. Until then config.site answers for
   configure scripts run in MyNOX. GNU hello 2.12.1 configures (about a
   minute and a half; 13 s on 2026-12-29) and builds.

9. **GCC 14.2 and binutils** (2026-12-29, mynos-7wqy.49, on Cesare's word):
   `ports/gcc`, built on the PC, a folder of the disk (`/usr/local/gcc`, 144
   MB), not the RAM disk's. For what tcc cannot do: C++, all of C11,
   pkgsrc's own builds in MyNOX. tcc stays `cc`.

## What is built where

On the PC, in the dev containers: tcc (twice: once for the container,
which makes its generated header and its runtime `libtcc1.a`, once for
MyNOS with MyNOS's compiler), git, curl (and mbedTLS for it). Inside MyNOX: whatever a person writes.
`tools/build-mynox.sh` puts what is built (`build/tcc-ARCH/root`) on the
RAM disk; MyNOX's image without it is as before.

## Licences

tcc LGPL 2.1, git GPL 2, BusyBox GPL 2, musl MIT, curl's own (MIT-like),
mbedTLS Apache 2.0 (in the repository already): sources fetched by their
recipes with a hash, not kept in this repository; binaries on MyNOX's RAM
disk, which is built, not published. Publishing an image with them would
need their sources offered alongside (Cesare's decision, later).
