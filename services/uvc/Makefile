# uvcd: the driver of USB cameras (the USB Video Class; doc/decisions/usb.md,
# doc/decisions/webrtc.md, choice 13), through usbd (usb/1), answering
# camera/1 for mediad; no privilege. Needs pthreads: dev toolchain only
# (musl), built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: uvcd

uvcd: uvcd.c mjpeg.c mjpeg.h ../../third_party/stb/stb_image.h ../../mynos-lib/include/mynos_usb.h \
	../../mynos-lib/include/mynos_camera.h ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c uvcd.c -o uvcd.o
	$(CC) $(CFLAGS) -c mjpeg.c -o mjpeg.o
	$(CC) uvcd.o mjpeg.o -o $@ -lpthread $(LDFLAGS)

clean:
	rm -f *.o uvcd
