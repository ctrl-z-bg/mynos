# soundd: the sound server, a virtio sound card's driver (vsnd.c), a Sound
# Blaster 16's, a PC's HD Audio (hda.c), HDMI on a Raspberry Pi 4 (hdmi.c) and a mixer
# (mynos-7jn). Needs pthreads: dev toolchain only (musl), built by
# tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: soundd

soundd: soundd.c hdmi.c hdmi.h hda.c hda.h vsnd.c vsnd.h vcout.c vcout.h ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c soundd.c -o soundd.o
	$(CC) $(CFLAGS) -c hdmi.c -o hdmi.o
	$(CC) $(CFLAGS) -c hda.c -o hda.o
	$(CC) $(CFLAGS) -c vsnd.c -o vsnd.o
	$(CC) $(CFLAGS) -c vcout.c -o vcout.o
	$(CC) soundd.o hdmi.o hda.o vsnd.o vcout.o -o $@ -lpthread $(LDFLAGS)

clean:
	rm -f *.o soundd
