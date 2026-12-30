# MyNOX's image (mynos-7wqy.2): a Unix system on MyNOS's microkernel. The
# same kernel, init and services as MyNOS (system/), fewer of them, and
# BusyBox for the commands: ash at the console, vi, and the rest. Its
# disk is MyNOS's FAT disk, with the same fstab.
#
# BusyBox is not in the repository (GPL 2, ports/busybox/build.sh fetches
# it and checks its hash): ports/busybox/build.sh ARCH first, then
#   make -C systems/mynox BUSYBOX=$PWD/build/busybox-ARCH
# from the tree that built the kernel (build/x86_64/tree for x86-64).
# tools/build-mynox.sh does both. Only x86-64 for now.
#
# Every BusyBox command is a name of /bin/busybox on the RAM disk
# (busybox.links, less init and linuxrc: the boot is init.byte's): the
# names of one file share its contents (createDisk).

STRIP ?= strip
BUSYBOX ?= $(error BUSYBOX=the folder of ports/busybox/build.sh's busybox)
T = ../..

all: ramdisk.dsk

ocamlrun: $(T)/mynos-runtime/ocamlrun
	$(STRIP) -o $@ $<
consoled: $(T)/services/console/consoled
	$(STRIP) -o $@ $<
netd: $(T)/services/net/netd
	$(STRIP) -o $@ $<
vblkd: $(T)/services/virtio/vblkd
	$(STRIP) -o $@ $<
mountd: $(T)/services/mount/mountd
	$(STRIP) -o $@ $<
# /etc's passwd, group, shells and resolv.conf (mynos-7wqy.12)
include $(T)/mynos.mk
displayctl: displayctl.c $(T)/mynos-lib/lib/libmynos.a
	$(MYNOS_CC) -Wall -O2 -I$(T)/mynos-lib/include displayctl.c -o $@ -L$(T)/mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)

mynox-etc: etc.c $(T)/mynos-lib/lib/libmynos.a
	$(MYNOS_CC) -Wall -O2 -I$(T)/mynos-lib/include etc.c -o $@ -L$(T)/mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)
	$(STRIP) $@
# SSH: nettools' sshd (mynos-7wqy.11), from the package the tree's build
# made last (tools/pkg-build.sh, tmp/packages; the older ones stay there)
NETTOOLS = $(shell ls -t $(T)/tmp/packages/packages/nettools-*.tar 2>/dev/null | head -1)
nettools.byte: $(NETTOOLS)
	tar -xOf $< ./nettools.byte > $@

SBIN = $(T)/init/init.byte init.rc mountd consoled netd vblkd \
	$(T)/services/tmpfs/tmpfs.byte $(T)/services/pager/pagerd.byte \
	$(T)/services/ata/ata.byte $(T)/services/fatfs/fatfs.byte $(T)/services/ext2/ext2fs.byte \
	$(T)/services/svcfs/svcfs.byte $(T)/services/procfs/procfs.byte $(T)/services/logd/logd.byte \
	$(T)/services/time/timed.byte $(T)/services/secrets/secretsd.byte nettools.byte \
	$(T)/services/users/userd.byte \
	telinit shutdown mynox-etc $(T)/services/display/displayd $(T)/services/sound/soundd
# the users' programs, MyNOS's (services/users): login, su, sudo; user is
# user.byte, run by the script user, and pkg pkg.byte, by the script pkg
BIN = ocamlrun $(T)/services/users/login $(T)/services/users/su $(T)/services/users/sudo $(T)/services/users/user.byte $(T)/pkg/pkg.byte

# BusyBox's names: bin/ls=busybox, usr/bin/awk=busybox ... (poweroff, halt
# and reboot among them: libmynos's reboot asks init; shutdown and telinit
# are scripts of ours, for them)
APPLETS = $(shell grep -v '^/linuxrc$$\|^/sbin/init$$' $(BUSYBOX)/busybox.links | sed 's,^/,,')

# (some of usr/bin's in bin too, as where the two are one folder: the scripts
# of pkgsrc's packages built on Linux say /bin/sort; mynos-6m7x. Not all: a
# RAM disk has 1000 files at most, memrofs.h)
BIN_TOO = $(addprefix bin/,basename cmp dirname env expr find head id sort touch tr xargs)

# nettools' commands (BusyBox's nc stays): the script nettool under each name
NETTOOLS_COMMANDS = ssh scp sshfs ssh-keygen dig sntp portscan ipc wg net

# MyNOX 1's tools, where tools/build-mynox.sh brought them into the tree
# (ports/tcc: the C compiler, the C library and its headers; ports/make;
# ports/git), every file at its place; cc is tcc
TOOLS = $(T)/build/mynox-tools
TOOLS_FILES = $(if $(wildcard $(TOOLS)/usr),$(shell cd $(TOOLS) && find . -type f | sed 's,^\./,,'))

# the dynamic loader (doc/decisions/loader.md): pkgsrc's packages built with
# shared libraries need it (mynos-7wqy.39)
LOADER = $(T)/loader/ld-mynos $(T)/loader/out/libc.mynos.2.so

ramdisk.dsk: $(SBIN) $(BIN) $(LOADER) fstab telinit shutdown nettool displayctl startx fullscreen user pkg ar ranlib ld config.site $(BUSYBOX)/busybox $(BUSYBOX)/busybox.links
	$(T)/services/fs/memrofs/tool/createDisk \
	  $(foreach f,$(SBIN),sbin/$(notdir $(f))=$(f)) \
	  $(foreach f,$(BIN),bin/$(notdir $(f))=$(f)) \
	  bin/busybox=$(BUSYBOX)/busybox usr/bin/user=user usr/bin/pkg=pkg \
	  $(foreach f,$(LOADER),lib/$(notdir $(f))=$(f)) \
	  $(foreach c,$(NETTOOLS_COMMANDS),usr/bin/$(c)=nettool) \
	  $(foreach f,$(TOOLS_FILES),$(f)=$(TOOLS)/$(f)) \
	  $(if $(wildcard $(TOOLS)/usr/bin/tcc),usr/bin/cc=$(TOOLS)/usr/bin/tcc usr/bin/ar=ar usr/bin/ranlib=ranlib usr/bin/ld=ld usr/share/config.site=config.site) \
	  $(foreach a,$(APPLETS) $(BIN_TOO),$(a)=$(BUSYBOX)/busybox) \
	  share/cacert.pem=$(T)/third_party/ca-certificates/cacert.pem \
	  share/fonts/terminus16.psf=$(T)/third_party/fonts/terminus16.psf \
	  share/fonts/terminus16-bold.psf=$(T)/third_party/fonts/terminus16-bold.psf \
	  share/mynos-logo-2x.pgm=$(T)/gui/mynos-logo-2x.pgm \
	  usr/bin/displayctl=displayctl usr/bin/fullscreen=fullscreen \
	  $(if $(wildcard $(TOOLS)/usr/bin/Xmynos),usr/bin/startx=startx) \
	  etc/fstab=fstab >/dev/null

clean:
	rm -f ocamlrun consoled netd vblkd mountd nettools.byte mynox-etc displayctl ramdisk.dsk
