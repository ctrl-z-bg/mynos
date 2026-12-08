# record: the microphone into a WAV file (module Sound: soundd), in OCaml.
# Built in the dev container (tools/build-all.sh), on the system RAM disk
# as record.byte.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: record.byte

record.byte: record.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ record.ml

clean:
	rm -f *.cm[io] *.byte
