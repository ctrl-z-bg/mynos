# Measures for the external pager (mynos-0ho), built like the services (musl, libmynos, 0x40000000)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: bench disk ramdisk.dsk

bench: bench.o ../../mynos-lib/lib/libmynos.a
	$(CC) bench.o -o bench $(LDFLAGS)

# the disk's file service, FAT and ext2: tools/bench-disk.py
disk: disk.o ../../mynos-lib/lib/libmynos.a
	$(CC) disk.o -o disk $(LDFLAGS)

clean:
	rm -f *~ *.o *.cm[io] *.byte bench disk futexes maps turns pipes files ramdisk.dsk maps.dsk turns.dsk handoff handoff.dsk pipes.dsk files.dsk lib.so ocamlrun vblkd

# the futex's times (mynos-7wqy.54): tests/bench/futexes.c says how; not by all
futexes: futexes.o ../../mynos-lib/lib/libmynos.a
	$(CC) futexes.o -o futexes $(LDFLAGS)

# a RAM disk with bench itself, for its spawn's measure (run as a module
# beside it: tools/run-qemu.sh services/registry/registry
# services/fs/memrofs/memrofsd "tests/bench/bench /bench" tests/bench/ramdisk.dsk)
ramdisk.dsk: bench
	../../services/fs/memrofs/tool/createDisk bench >/dev/null

# files mapped (mynos-otuj.3), in a boot of its own: made and run by
# tools/bench-maps.sh, not by all
STRIP ?= strip
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml
SERVICES = ../../services/tmpfs/tmpfs.byte ../../services/ata/ata.byte \
	../../services/fatfs/fatfs.byte ../../services/pager/pagerd.byte

maps: maps.o ../../mynos-lib/lib/libmynos.a
	$(CC) maps.o -o maps $(LDFLAGS)

init.byte: mapsinit.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	$(OCAMLC) mynos.cma -o $@ mapsinit.ml

ocamlrun: ../../mynos-runtime/ocamlrun
	$(STRIP) -o $@ $<

vblkd: ../../services/virtio/vblkd
	$(STRIP) -o $@ $<

# (as large as musl's libc.so with libmynos in it: 740 KB)
lib.so:
	LC_ALL=C awk 'BEGIN { for (i = 0; i < 757760; i++) printf "%c", 1 + i % 120 }' > $@

maps.dsk: init.byte ocamlrun maps vblkd lib.so $(SERVICES) ../../services/mount/mountd ../../system/fstab
	../../services/fs/memrofs/tool/createDisk init.byte ocamlrun maps vblkd lib.so $(SERVICES) \
	  ../../services/mount/mountd etc/fstab=../../system/fstab >/dev/null
	mv ramdisk.dsk $@
	$(MAKE) ramdisk.dsk

# what waits for threads that only compute (mynos-5c35): tools/bench-turns.sh,
# maps' boot with another program in its place
turns: turns.c ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) turns.c -o turns -lpthread $(LDFLAGS)

turns.dsk: init.byte ocamlrun turns vblkd lib.so $(SERVICES) ../../services/mount/mountd ../../system/fstab
	../../services/fs/memrofs/tool/createDisk init.byte ocamlrun maps=turns vblkd lib.so $(SERVICES) \
	  ../../services/mount/mountd etc/fstab=../../system/fstab >/dev/null
	mv ramdisk.dsk $@
	$(MAKE) ramdisk.dsk

# two threads handing work to each other (mynos-5xe5): BENCH=handoff
# tools/bench-turns.sh
handoff: handoff.c ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) handoff.c -o handoff -lpthread $(LDFLAGS)

handoff.dsk: init.byte ocamlrun handoff vblkd lib.so $(SERVICES) ../../services/mount/mountd ../../system/fstab
	../../services/fs/memrofs/tool/createDisk init.byte ocamlrun maps=handoff vblkd lib.so $(SERVICES) \
	  ../../services/mount/mountd etc/fstab=../../system/fstab >/dev/null
	mv ramdisk.dsk $@
	$(MAKE) ramdisk.dsk

# small writes, to a file and to a pipe (mynos-fv2x): tools/bench-pipes.sh
pipes: pipes.o ../../mynos-lib/lib/libmynos.a
	$(CC) pipes.o -o pipes $(LDFLAGS)

pipes.byte: pipesinit.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	$(OCAMLC) mynos.cma -o $@ pipesinit.ml

pipes.dsk: pipes.byte ocamlrun pipes ../../services/tmpfs/tmpfs.byte ../../services/mount/mountd ../../system/fstab
	../../services/fs/memrofs/tool/createDisk init.byte=pipes.byte ocamlrun pipes ../../services/tmpfs/tmpfs.byte \
	  ../../services/mount/mountd etc/fstab=../../system/fstab >/dev/null
	mv ramdisk.dsk $@
	$(MAKE) ramdisk.dsk

# requests on names, few files in /tmp and many (mynos-wkfo): tools/bench-files.sh
files: files.o ../../mynos-lib/lib/libmynos.a
	$(CC) files.o -o files $(LDFLAGS)

files.byte: filesinit.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	$(OCAMLC) mynos.cma -o $@ filesinit.ml

files.dsk: files.byte ocamlrun files ../../services/tmpfs/tmpfs.byte ../../services/mount/mountd ../../system/fstab
	../../services/fs/memrofs/tool/createDisk init.byte=files.byte ocamlrun files ../../services/tmpfs/tmpfs.byte \
	  ../../services/mount/mountd etc/fstab=../../system/fstab >/dev/null
	mv ramdisk.dsk $@
	$(MAKE) ramdisk.dsk

futexes.dsk: futexesinit.ml ../../mynos-lib/ocaml/mynos.cma ocamlrun futexes ../../services/tmpfs/tmpfs.byte ../../services/pager/pagerd.byte ../../services/mount/mountd
	$(OCAMLC) mynos.cma -o futexesinit.byte futexesinit.ml
	../../services/fs/memrofs/tool/createDisk init.byte=futexesinit.byte ocamlrun futexes ../../services/tmpfs/tmpfs.byte \
	  ../../services/pager/pagerd.byte ../../services/mount/mountd >/dev/null
	mv ramdisk.dsk $@
