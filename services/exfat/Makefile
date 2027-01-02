# exfatfs: the exFAT file system, a service in OCaml (exfatfs.ml). Built in the
# dev container (tools/build-all.sh).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: exfatfs.byte

exfatfs.byte: drives.ml exfatfs.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ drives.ml exfatfs.ml

# (shared with fatfs and ext2fs: which drive has the system's disk)
drives.ml: ../fs/drives.ml
	cp $< $@

clean:
	rm -f *.cm[io] *.byte drives.ml
