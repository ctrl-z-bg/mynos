# Euterpe, a digital audio workstation (doc/decisions/daw.md): the package
# euterpe (packages/euterpe). Built in the dev container.
#
#   make            euterpe.byte, for MyNOS
#   make test       the core's checks (no input or output), run here: a
#                   64-bit OCaml (a gig's offsets pass 2^30: the dev-x86_64
#                   container)

CORE = wav.ml edit.ml mix.ml meter.ml peaks.ml
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml -I +unix -I +threads -noautolink
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma ../mynos-runtime/primitives

all: euterpe.byte

euterpe.byte: $(CORE) source.ml play.ml euterpe.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ $(CORE) source.ml play.ml euterpe.ml

test: $(CORE) test_core.ml
	mkdir -p host
	cp $(CORE) test_core.ml host/
	cd host && ocamlc -o test_core $(CORE) test_core.ml && ./test_core

clean:
	rm -rf *.cm[iox] *.o euterpe.byte host

.PHONY: all test clean
