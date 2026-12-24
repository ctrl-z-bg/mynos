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

.DEFAULT_GOAL = all
# the commands of the package utils, for the shell's test (programs.sh)
UTILS = $(addprefix ../../packages/utils/,util.ml grep.ml wc.ml head.ml tail.ml sort.ml uniq.ml find.ml du.ml hexdump.ml \
	tree.ml clip.ml stat.ml ln.ml chmod.ml procs.ml top.ml htop.ml utils.ml)
utils.byte: $(UTILS) $(MYNOS)
	rm -rf utils.d; mkdir utils.d; cp $(UTILS) utils.d
	cd utils.d; ocamlc -use-prims ../../../mynos-runtime/primitives -I ../../../mynos-lib/ocaml -I +unix -I +str -noautolink \
	  mynos.cma unix.cma str.cma -o ../$@ $(notdir $(UTILS))
	rm -rf utils.d

all: init.byte ops.byte utils.byte links ocamlrun vblkd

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
	rm -rf *.cm[io] *.o links *.byte ocamlrun vblkd utils.d *.img *.fsck tree-* run-*
