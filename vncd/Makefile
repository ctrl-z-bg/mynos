# vncd: the graphical session's screen over VNC (RFB), in OCaml, for
# this machine's clients (ssh -L). Built in the dev container
# (tools/build-all.sh), on the system RAM disk as vncd.byte.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: vncd.byte

vncd.byte: vncd.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ vncd.ml

clean:
	rm -f *.cm[io] *.byte
