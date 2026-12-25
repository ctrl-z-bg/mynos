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
# SSH: nettools' sshd (mynos-7wqy.11), from the package the tree's build
# made (tools/pkg-build.sh, tmp/packages)
NETTOOLS = $(lastword $(sort $(wildcard $(T)/tmp/packages/packages/nettools-*.tar)))
nettools.byte: $(NETTOOLS)
	tar -xOf $< ./nettools.byte > $@

SBIN = $(T)/init/init.byte init.rc mountd consoled netd vblkd \
	$(T)/services/tmpfs/tmpfs.byte $(T)/services/pager/pagerd.byte \
	$(T)/services/ata/ata.byte $(T)/services/fatfs/fatfs.byte \
	$(T)/services/svcfs/svcfs.byte $(T)/services/logd/logd.byte \
	$(T)/services/time/timed.byte $(T)/services/secrets/secretsd.byte nettools.byte \
	telinit shutdown
BIN = ocamlrun

# BusyBox's names: bin/ls=busybox, usr/bin/awk=busybox ... (poweroff, halt
# and reboot among them: libmynos's reboot asks init; shutdown and telinit
# are scripts of ours, for them)
APPLETS = $(shell grep -v '^/linuxrc$$\|^/sbin/init$$' $(BUSYBOX)/busybox.links | sed 's,^/,,')

ramdisk.dsk: $(SBIN) $(BIN) fstab telinit shutdown $(BUSYBOX)/busybox $(BUSYBOX)/busybox.links
	$(T)/services/fs/memrofs/tool/createDisk \
	  $(foreach f,$(SBIN),sbin/$(notdir $(f))=$(f)) \
	  $(foreach f,$(BIN),bin/$(notdir $(f))=$(f)) \
	  bin/busybox=$(BUSYBOX)/busybox \
	  $(foreach a,$(APPLETS),$(a)=$(BUSYBOX)/busybox) \
	  etc/fstab=fstab >/dev/null

clean:
	rm -f ocamlrun consoled netd vblkd mountd nettools.byte ramdisk.dsk
