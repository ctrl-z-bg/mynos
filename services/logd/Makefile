# logd: each service's output (svcout, console/1) and its lines (svclog,
# svclog/1); doc/decisions/service-management.md. Built in the dev
# container (tools/build-all.sh), on the system RAM disk.
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: logd.byte

logd.byte: logd.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ logd.ml

clean:
	rm -f *.cm[io] *.byte
