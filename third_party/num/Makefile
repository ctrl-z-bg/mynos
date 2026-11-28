# nums.cma: the Num library (see README.md), its C stubs in MyNOS's
# ocamlrun (mynos-runtime/Makefile). Built in the dev container
# (tools/build-all.sh).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -w -a

# native too where there is a cross ocamlopt (the dev-aarch64 container):
# nums.cmxa, its C stubs in mynos-runtime/libmynosrt.a
all: nums.cma $(if $(MYNOS_OCAMLOPT),nums.cmxa)

MODS = int_misc nat big_int arith_flags ratio num arith_status

nums.cma: $(MODS:%=%.mli) $(MODS:%=%.ml) ../../mynos-runtime/primitives
	for m in $(MODS); do $(OCAMLC) -c $$m.mli $$m.ml || exit 1; done
	$(OCAMLC) -a -o $@ $(MODS:%=%.cmo)

nums.cmxa: nums.cma $(MODS:%=%.ml)
	$(MYNOS_OCAMLOPT) -w -a -a -o $@ $(MODS:%=%.ml)

clean:
	rm -f *.cm[ioax] *.cmxa *.o *.a
