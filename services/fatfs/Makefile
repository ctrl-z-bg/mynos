# fatfs: the FAT filesystem service, in OCaml (fatfs.ml). Built in the dev
# container (tools/build-all.sh), started by init from the system RAM disk.

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: fatfs.byte

fatfs.byte: drives.ml fatfs.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ drives.ml fatfs.ml

# (shared by the two: which drive has the system's disk)
drives.ml: ../fs/drives.ml
	cp $< $@

clean:
	rm -f *.cm[io] *.byte drives.ml
