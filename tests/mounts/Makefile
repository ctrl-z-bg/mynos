# The mount tables and namespaces (mynos-ewyy.1), built like the services
# (musl, libmynos, 0x40000000); run as a boot module with its RAM disk:
# itself (it spawns itself) and etc/fstab
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: mounts ramdisk.dsk fsdirect.byte fsmap.byte fencetry

mounts: mounts.o ../../mynos-lib/lib/libmynos.a
	$(CC) mounts.o -o mounts $(LDFLAGS)

# (what a confined program reaches: the services, a signal, the recorder)
fencetry: fencetry.o ../../mynos-lib/lib/libmynos.a
	$(CC) fencetry.o -o fencetry $(LDFLAGS)

ramdisk.dsk: mounts fstab profile-t
	../../services/fs/memrofs/tool/createDisk mounts etc/fstab=fstab etc/profiles/t=profile-t >/dev/null

clean:
	rm -f *~ *.o mounts ramdisk.dsk *.cm[io] fsdirect.byte fsmap.byte fencetry

# a program that speaks fs/1 to a file service directly (the suite runs it
# confined: the service's own check)
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml
fsdirect.byte: fsdirect.ml ../../mynos-lib/ocaml/mynos.cma
	$(OCAMLC) mynos.cma -o $@ fsdirect.ml
# (and one that asks pagerd for the files, mynos-ih0t)
fsmap.byte: fsmap.ml ../../mynos-lib/ocaml/mynos.cma
	$(OCAMLC) mynos.cma -o $@ fsmap.ml
