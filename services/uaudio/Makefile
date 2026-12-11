# uaudiod: the driver of USB microphones (doc/decisions/usb.md), through
# usbd (usb/1) and soundd (sound/1); no privilege. Needs pthreads: dev
# toolchain only (musl), built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: uaudiod

uaudiod: uaudiod.c ../../mynos-lib/include/mynos_usb.h ../../mynos-lib/include/mynos_sound.h ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c uaudiod.c -o uaudiod.o
	$(CC) uaudiod.o -o $@ -lpthread $(LDFLAGS)

clean:
	rm -f *.o uaudiod
