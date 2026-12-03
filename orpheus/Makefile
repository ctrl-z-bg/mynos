# Orpheus, MyNOS's media player (doc/decisions/media.md, choice 12): the
# package orpheus (packages/orpheus). Built in the dev container
# (tools/build-all.sh).
#
#   make            orpheus.byte, for MyNOS
#   make test       the core's checks (core.ml: no input or output), run here

OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml -I +unix -I +threads -noautolink
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma ../mynos-runtime/primitives

all: orpheus.byte

orpheus.byte: core.ml player.ml orpheus.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ core.ml player.ml orpheus.ml

test: core.ml test_core.ml
	mkdir -p host
	cp core.ml test_core.ml host/
	cd host && ocamlc -o test_core core.ml test_core.ml && ./test_core

clean:
	rm -rf *.cm[io] orpheus.byte host

.PHONY: all test clean
