# displayinfo: how the display shows things, by the display controller or
# composed by displayd, and why (display/1's how_all and backend,
# mynos-e704), in OCaml. Built in the dev container (tools/build-all.sh),
# on the system RAM disk as displayinfo.byte.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: displayinfo.byte

displayinfo.byte: displayinfo.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ displayinfo.ml

clean:
	rm -f *.cm[io] *.byte
