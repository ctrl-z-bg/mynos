# hidpadd: the driver of game controllers (doc/decisions/usb.md), through
# usbd (usb/1), served as the service gamepad; no privilege.
# Needs pthreads: dev toolchain only (musl), built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: hidpadd

hidpadd: hidpadd.c ../../mynos-lib/include/mynos_usb.h ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c hidpadd.c -o hidpadd.o
	$(CC) hidpadd.o -o $@ -lpthread $(LDFLAGS)

clean:
	rm -f *.o hidpadd
