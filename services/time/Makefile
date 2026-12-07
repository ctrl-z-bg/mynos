# timed: the time from the network (time/1, module Timed;
# doc/decisions/timed.md). Built in the dev container (tools/build-all.sh),
# on the system RAM disk. Threads: linked with -noautolink (the runtime has
# unix's and threads' primitives).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: timed.byte

timed.byte: timed_main.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ timed_main.ml

clean:
	rm -f *.cm[io] *.byte
