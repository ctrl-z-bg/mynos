# hwsupport: which of this machine's hardware MyNOS supports (mynos-ypwd;
# doc/decisions/hwsupport.md), in OCaml: the command hwsupport.byte and
# the Hardware window, hardware.byte (Settings opens it), on the system
# RAM disk; the table is system/hwsupport.txt (/share/hwsupport.txt).
# Built in the dev container (tools/build-all.sh). Table (table.ml) is
# plain OCaml: tests/hwsupport runs it on the host.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: hwsupport.byte hardware.byte

hwsupport.byte: table.ml report.ml hwsupport.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ table.ml report.ml hwsupport.ml

hardware.byte: table.ml report.ml hardware.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ table.ml report.ml hardware.ml

clean:
	rm -f *.cm[io] *.byte
