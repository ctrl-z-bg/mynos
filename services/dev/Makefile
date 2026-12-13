# devd: drivers started when their devices are plugged in, stopped when
# they are gone (doc/decisions/usb.md, choice 9). Built in the dev container
# (tools/build-all.sh), on the system RAM disk with its rules, devices.rc.
# Threads: linked with -noautolink (the runtime has unix's and threads'
# primitives).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: devd.byte

devd.byte: devd.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ devd.ml

clean:
	rm -f *.cm[io] *.byte
