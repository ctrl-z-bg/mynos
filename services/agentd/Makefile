# agentd: this machine's agent as a service (agent/1, module Agents;
# mynos-hhmr.9); agentbench, the same task given out in the three ways
# (mynos-hhmr.14). Built in the dev container (tools/build-all.sh), on the
# system RAM disk; started by hand. Threads: linked with -noautolink.

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: agentd.byte agentbench.byte

agentd.byte: agentd.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ agentd.ml

agentbench.byte: agentbench.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ agentbench.ml

clean:
	rm -f *.cm[io] *.byte
