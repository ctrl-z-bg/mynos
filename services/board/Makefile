# boardd: the board shared by the agents (board/1, module Board;
# mynos-hhmr.12). Built in the dev container (tools/build-all.sh), on the
# system RAM disk; started by hand; and the board command. Threads: linked with -noautolink.

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: boardd.byte board.byte

boardd.byte: boardd.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ boardd.ml

# the command: no threads
board.byte: board_main.ml $(MYNOS)
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
		mynos.cma -o $@ board_main.ml

clean:
	rm -f *.cm[io] *.byte
