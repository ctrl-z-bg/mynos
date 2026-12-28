# sh: the MyNOS command shell, in OCaml (sh.ml; its language, syntax.ml and
# script.ml; gnu.ml, mkdir.ml, rmdir.ml: its mkdir and rmdir). Built in the dev container
# (tools/build-all.sh); it runs from the system RAM disk.

OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml -I +unix -I +threads -noautolink
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: sh.byte

sh.byte: syntax.mli syntax.ml script.ml gnu.ml mkdir.ml rmdir.ml sh.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ syntax.mli syntax.ml script.ml gnu.ml mkdir.ml rmdir.ml sh.ml

clean:
	rm -f *.cm[io] *.byte
