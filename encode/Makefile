# encode: a WAV file into an MP3 file (module Media: mediad), in OCaml.
# Built in the dev container (tools/build-all.sh), on the system RAM disk
# as encode.byte.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: encode.byte

encode.byte: encode.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ encode.ml

clean:
	rm -f *.cm[io] *.byte
