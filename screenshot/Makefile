# screenshot: the graphical session's screen into a PNG (display/1's
# viewers), in OCaml. Built in the dev container (tools/build-all.sh), on
# the system RAM disk as screenshot.byte.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: screenshot.byte

screenshot.byte: screenshot.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ screenshot.ml

clean:
	rm -f *.cm[io] *.byte
