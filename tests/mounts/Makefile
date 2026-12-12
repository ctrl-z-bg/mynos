# The mount tables and namespaces (mynos-ewyy.1), built like the services
# (musl, libmynos, 0x40000000); run as a boot module with its RAM disk:
# itself (it spawns itself) and etc/fstab
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: mounts ramdisk.dsk fsdirect.byte

mounts: mounts.o ../../mynos-lib/lib/libmynos.a
	$(CC) mounts.o -o mounts $(LDFLAGS)

ramdisk.dsk: mounts fstab profile-t
	../../services/fs/memrofs/tool/createDisk mounts etc/fstab=fstab etc/profiles/t=profile-t >/dev/null

clean:
	rm -f *~ *.o mounts ramdisk.dsk *.cm[io] fsdirect.byte

# a program that speaks fs/1 to a file service directly (the suite runs it
# confined: the service's own check)
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml
fsdirect.byte: fsdirect.ml ../../mynos-lib/ocaml/mynos.cma
	$(OCAMLC) mynos.cma -o $@ fsdirect.ml
