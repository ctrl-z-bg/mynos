# POSIX in libmynos (mynos-otuj.2), built like the services (musl, libmynos,
# 0x40000000), and its RAM disk: init.byte starts mountd, tmpfs and
# fatfs, then it on /tmp and on the disk (tests/fat's image)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)
STRIP ?= strip
DRIVERS = ../../services/ata/ata.byte ../../services/fatfs/fatfs.byte ../../services/tmpfs/tmpfs.byte \
	../../services/pager/pagerd.byte ../../services/secrets/secretsd.byte
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml

all: posix alone ramdisk.dsk jobs.dsk

posix: posix.o ../../mynos-lib/lib/libmynos.a
	$(CC) posix.o -o posix $(LDFLAGS)

alone: alone.o ../../mynos-lib/lib/libmynos.a
	$(CC) alone.o -o alone $(LDFLAGS)

init.byte: init.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	$(OCAMLC) mynos.cma -o $@ init.ml

ocamlrun: ../../mynos-runtime/ocamlrun
	$(STRIP) -o $@ $<

vblkd: ../../services/virtio/vblkd
	$(STRIP) -o $@ $<

../ext2/links: ../ext2/links.c ../../mynos-lib/lib/libmynos.a
	$(MAKE) -C ../ext2 links

ramdisk.dsk: init.byte ocamlrun posix alone vblkd ../ext2/links ../../sh/sh.byte $(DRIVERS) ../../services/mount/mountd ../../system/fstab
	../../services/fs/memrofs/tool/createDisk init.byte ocamlrun posix alone vblkd ../ext2/links \
	  bin/sh.byte=../../sh/sh.byte \
	  $(DRIVERS) ../../services/mount/mountd etc/fstab=../../system/fstab >/dev/null

# job control on the text console: posix --x-shell, its keys typed
# (tools/run-tests.sh, sec_console)
jobs.byte: jobs.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	$(OCAMLC) mynos.cma -o $@ jobs.ml

jobs.dsk: jobs.byte ocamlrun posix
	rm -rf jobs.d; mkdir jobs.d
	cd jobs.d; ../../../services/fs/memrofs/tool/createDisk init.byte=../jobs.byte ../ocamlrun ../posix >/dev/null
	mv jobs.d/ramdisk.dsk $@; rmdir jobs.d

clean:
	rm -f *~ *.o *.cm[io] *.byte posix alone ocamlrun vblkd ramdisk.dsk jobs.dsk run-*.img
