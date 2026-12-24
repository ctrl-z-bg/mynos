# The ext2 file system's test (mynos-8byl): init.byte (walk.ml), ext2fs, and
# what they need; the RAM disks are made by run.sh, with the images of
# mkimage.sh (e2fsprogs).
STRIP ?= strip
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml -I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives

all: init.byte ops.byte links ocamlrun vblkd

links: links.o ../../mynos-lib/lib/libmynos.a
	$(CC) links.o -o $@ $(LDFLAGS)

init.byte: walk.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ walk.ml

ops.byte: ops.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ ops.ml

ocamlrun: ../../mynos-runtime/ocamlrun
	$(STRIP) -o $@ $<

vblkd: ../../services/virtio/vblkd
	$(STRIP) -o $@ $<

clean:
	rm -rf *.cm[io] *.o links *.byte ocamlrun vblkd *.img *.fsck tree-* run-*
