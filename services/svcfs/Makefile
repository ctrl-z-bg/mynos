# svcfs: the typed services as folders, /svc (mynos-ewyy.6). Built in the dev
# container (tools/build-all.sh), on the system RAM disk.
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: svcfs.byte

svcfs.byte: svcfs.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ svcfs.ml

clean:
	rm -f *.cm[io] *.byte
