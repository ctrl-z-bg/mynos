# The mount tables and namespaces (mynos-ewyy.1), built like the services
# (musl, libmynos, 0x40000000); run as a boot module with its RAM disk:
# itself (it spawns itself) and etc/fstab
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: mounts ramdisk.dsk

mounts: mounts.o ../../mynos-lib/lib/libmynos.a
	$(CC) mounts.o -o mounts $(LDFLAGS)

ramdisk.dsk: mounts ../../system/fstab
	../../services/fs/memrofs/tool/createDisk mounts etc/fstab=../../system/fstab >/dev/null

clean:
	rm -f *~ *.o mounts ramdisk.dsk
