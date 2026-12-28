# pkghello, the native package of pkg's tests (tests/pkgnative/package):
# built like the services (musl, libmynos, 0x40000000)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: pkghello pkg98.byte jshold.byte gz.byte

pkghello: pkghello.o ../../mynos-lib/lib/libmynos.a
	$(CC) pkghello.o -o pkghello $(LDFLAGS)

# pkg as a MyNOS of generation 98.0 has it (tests/pkgnative/upgraded)
P = ../../pkg
pkg98.byte: $(P)/pkg.ml $(P)/pkgdb.ml $(P)/archive.ml $(P)/archive.mli ../../mynos-lib/ocaml/mynos.cma ../../mynos-lib/ocaml/caps.cmo ../../mynos-runtime/primitives
	rm -rf pkg98; mkdir pkg98
	sed 's/^let generation = ".*"$$/let generation = "98.0"/' $(P)/pkgdb.ml > pkg98/pkgdb.ml
	grep -q '^let generation = "98.0"$$' pkg98/pkgdb.ml
	cp $(P)/pkg.ml $(P)/archive.ml $(P)/archive.mli pkg98/
	cd pkg98 && ocamlc -use-prims ../../../mynos-runtime/primitives -I ../../../mynos-lib/ocaml \
	  -I +unix -noautolink mynos.cma unix.cma caps.cmo pkgdb.ml archive.mli archive.ml pkg.ml -o ../pkg98.byte

jshold.byte: jshold.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml mynos.cma jshold.ml -o $@
	rm -f jshold.cm[io]

gz.byte: gz.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml mynos.cma gz.ml -o $@
	rm -f gz.cm[io]

clean:
	rm -rf pkg98
	rm -f pkghello pkghello.o pkg98.byte jshold.byte gz.byte
