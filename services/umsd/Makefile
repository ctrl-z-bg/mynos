# umsd: the driver of USB drives (doc/decisions/usb.md), through
# usbd (usb/1), served as block services usb0...; no privilege.
# Needs pthreads: dev toolchain only (musl), built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: umsd

umsd: umsd.c ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c umsd.c -o umsd.o
	$(CC) umsd.o -o $@ -lpthread $(LDFLAGS)

clean:
	rm -f *.o umsd
