# mount, umount, bind, ns, df, eject: the mount tables (module Mount: mountd;
# mynos-ewyy.1), one program by six names; mount_main.ml, as Mount is the
# library's module. Built in the dev container (tools/build-all.sh), on
# the system RAM disk as mount.byte, and the others as scripts of sh's
# (umount, bind, ns, df, eject: "#!!ocamlrun /bin/mount.byte --as NAME").
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma \
	../mynos-runtime/primitives
all: mount.byte

mount.byte: mount_main.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ mount_main.ml

clean:
	rm -f *.cm[io] *.byte
