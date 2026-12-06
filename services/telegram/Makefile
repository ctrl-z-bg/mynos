# telegramd: MyNOS's Telegram bot (mynos-hhmr.8): the agents' questions
# (approvalsd) on a phone, notifications (telegram/1). Built in the dev
# container (tools/build-all.sh), on the system RAM disk; started by hand.
# Threads: linked with -noautolink (the runtime has their primitives).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: telegramd.byte

telegramd.byte: telegramd.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ telegramd.ml

clean:
	rm -f *.cm[io] *.byte
