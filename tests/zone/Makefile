# check.byte, for run.sh. Built in the dev container (tools/build-all.sh)
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml -I +unix -noautolink
check.byte: check.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	$(OCAMLC) mynos.cma unix.cma -o $@ check.ml
clean:
	rm -f *.cm[io] *.byte
