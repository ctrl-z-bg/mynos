# procfs: the processes as files, /proc (mynos-7wqy.9). Built in the dev
# container (tools/build-all.sh), on the system RAM disk.
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: procfs.byte

procfs.byte: procfs.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ procfs.ml

clean:
	rm -f *.cm[io] *.byte
