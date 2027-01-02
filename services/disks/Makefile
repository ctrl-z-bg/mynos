# disksd: the disks service (disks/1, mynos-onhm.2), partitions (Parttab) and
# formats (fatmk.ml) changed for an administrator; disk: its command. Built
# in the dev container (tools/build-all.sh): disksd.byte in /sbin (manual in
# init.rc: started when asked), disk.byte in /bin.

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: disksd.byte disk.byte

disksd.byte: drives.ml fatmk.ml disksd.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ drives.ml fatmk.ml disksd.ml

disk.byte: disk.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ disk.ml

# (the file services': which drive has the system's disk, its volumes)
drives.ml: ../fs/drives.ml
	cp $< $@

clean:
	rm -f *.cm[io] *.byte drives.ml
