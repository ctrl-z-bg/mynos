# ntfsfs: the NTFS file system, read only, a service in OCaml (ntfsfs.ml). Built in the
# dev container (tools/build-all.sh).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: ntfsfs.byte

ntfsfs.byte: drives.ml ntfsfs.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ drives.ml ntfsfs.ml

# (shared with fatfs and ext2fs: which drive has the system's disk)
drives.ml: ../fs/drives.ml
	cp $< $@

clean:
	rm -f *.cm[io] *.byte drives.ml
