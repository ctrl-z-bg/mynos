# agentd: this machine's agent as a service (agent/1, module Agents;
# mynos-hhmr.9). Built in the dev container (tools/build-all.sh), on the
# system RAM disk; started by hand. Threads: linked with -noautolink.

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: agentd.byte

agentd.byte: agentd.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ agentd.ml

clean:
	rm -f *.cm[io] *.byte
