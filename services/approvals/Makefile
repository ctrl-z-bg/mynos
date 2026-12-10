# approvalsd: confirmations as a service (approvals/1, module Approvals;
# mynos-hhmr.7), and approve, the command that answers them. Built in the
# dev container (tools/build-all.sh), on the system RAM disk. Threads:
# linked with -noautolink (the runtime has unix's and threads' primitives).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: approvalsd.byte approve.byte

approvalsd.byte: approvalsd.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ approvalsd.ml

approve.byte: approve.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ approve.ml

clean:
	rm -f *.cm[io] *.byte
