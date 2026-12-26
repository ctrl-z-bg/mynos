# Whose a process is (native 52, mynos-t6ra, doc/decisions/users.md): the
# kernel's part, run as a boot module (it has init's privileges) with a RAM
# disk holding itself: it starts copies of itself and makes them another
# user's
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: identity ramdisk.dsk

identity: identity.o ../../mynos-lib/lib/libmynos.a
	$(CC) identity.o -o identity $(LDFLAGS)

ramdisk.dsk: identity
	../../services/fs/memrofs/tool/createDisk identity >/dev/null

clean:
	rm -f *~ *.o identity ramdisk.dsk
