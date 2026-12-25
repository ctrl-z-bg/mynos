# ext2fs: the ext2 file system, a service in OCaml (ext2fs.ml; ext2check.ml,
# its check of a disk not left clean). Built in the dev
# container (tools/build-all.sh).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: ext2fs.byte

ext2fs.byte: ext2check.ml ext2fs.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ ext2check.ml ext2fs.ml

clean:
	rm -f *.cm[io] *.byte
