# ntfsfs: the NTFS file system, read only, a service in OCaml (ntfsfs.ml). Built in the
# dev container (tools/build-all.sh).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: ntfsfs.byte

ntfsfs.byte: drives.ml readonly.ml ntfsfs.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ drives.ml readonly.ml ntfsfs.ml

# (shared: which drive has what, with the other file services; what one that
# only reads is made of, with ext4fs)
drives.ml readonly.ml: %: ../fs/%
	cp $< $@

clean:
	rm -f *.cm[io] *.byte drives.ml readonly.ml
