# trace: the event recorder's command, in OCaml; traced, the recorder as a
# service (trace/1), for recordings of several machines (mynos-hhmr.13).
# Built in the dev container (tools/build-all.sh), on the system RAM disk
# as trace.byte and traced.byte. traced has threads: linked with -noautolink.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: trace.byte traced.byte

trace.byte: trace_main.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ trace_main.ml

traced.byte: traced.ml $(MYNOS)
	$(OCAMLC) -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma -o $@ traced.ml

clean:
	rm -f *.cm[io] *.byte
