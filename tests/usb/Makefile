# usb/1 with a device made for it (mynos-z9hq), built like the services (musl, libmynos, 0x40000000)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

usbdev: usbdev.o ../../mynos-lib/lib/libmynos.a
	$(CC) usbdev.o -o usbdev $(LDFLAGS)

clean:
	rm -f *~ *.o usbdev
