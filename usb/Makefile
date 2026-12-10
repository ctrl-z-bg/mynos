# usb: the USB devices connected (module Usb: usbd), in OCaml; usb_main.ml,
# as Usb is the library's module. Built in the dev container
# (tools/build-all.sh), on the system RAM disk as usb.byte.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives

all: usb.byte

usb.byte: usb_main.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ usb_main.ml

clean:
	rm -f *.cm[io] *.byte
