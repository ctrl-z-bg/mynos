# Whose a process is (native 52, mynos-t6ra, doc/decisions/users.md): the
# kernel's part, run as a boot module (it has init's privileges) with a RAM
# disk holding itself: it starts copies of itself and makes them another
# user's
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: identity ramdisk.dsk tries.byte sata.byte keys.byte rec.byte share.byte modes.byte whois.byte task.byte dup switches

identity: identity.o ../../mynos-lib/lib/libmynos.a
	$(CC) identity.o -o identity $(LDFLAGS)

switches: switches.o ../../mynos-lib/lib/libmynos.a
	$(CC) switches.o -o switches $(LDFLAGS)

ramdisk.dsk: identity
	../../services/fs/memrofs/tool/createDisk identity >/dev/null

# (what a user's program is refused: the suite runs it as two users)
tries.byte: tries.ml ../../mynos-lib/ocaml/mynos.cma
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml mynos.cma -o $@ tries.ml
# (ahci0's sectors written and read back: ahciwrite.py, mynos-85gq)
sata.byte: sata.ml ../../mynos-lib/ocaml/mynos.cma
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml mynos.cma -o $@ sata.ml
keys.byte: keys.ml ../../mynos-lib/ocaml/mynos.cma
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml mynos.cma -o $@ keys.ml
rec.byte: rec.ml ../../mynos-lib/ocaml/mynos.cma
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml mynos.cma -o $@ rec.ml
whois.byte: whois.ml ../../mynos-lib/ocaml/mynos.cma
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml mynos.cma -o $@ whois.ml
share.byte: share.ml ../../mynos-lib/ocaml/mynos.cma
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma -o $@ share.ml

modes.byte: modes.ml ../../mynos-lib/ocaml/mynos.cma
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml -I +unix -noautolink mynos.cma unix.cma -o $@ modes.ml

task.byte: task.ml ../../mynos-lib/ocaml/mynos.cma
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma -o $@ task.ml

# (with Euterpe's own side of the stream: 64-bit only, as Euterpe is)
dup: dup.ml ../../euterpe/duplex.ml ../../euterpe/wide_64.ml ../../mynos-lib/ocaml/mynos.cma
	rm -f dup.byte
	if [ "`ocamlc -config-var word_size`" = 64 ]; then \
	  cp ../../euterpe/duplex.ml duplex.ml && cp ../../euterpe/wide_64.ml wide.ml && \
	  ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml mynos.cma -o dup.byte wide.ml duplex.ml dup.ml && \
	  rm -f duplex.ml wide.ml; fi
.PHONY: dup

clean:
	rm -f *~ *.o *.cm[io] *.byte identity switches ramdisk.dsk
