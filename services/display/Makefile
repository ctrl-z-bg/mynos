# displayd: the display server (doc/decisions/gui.md). Needs pthreads:
# dev toolchain only (musl), built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
# its pixel loops (fill, a row zoomed twice) vectorized whatever their
# length (-O2's model takes only lengths a multiple of the vector's):
# SSE2 on x86-64, NEON on AArch64; a row zoomed 2x 91 -> 45 us (Ryzen 7
# 5800X), fills bound by memory (mynos-gyzz.19)
CFLAGS = -Wall -O2 -fvect-cost-model=dynamic -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: displayd

displayd: displayd.c aafont.c aafont.h igfx.c igfx.h nvdisp.c nvdisp.h radeon.c radeon.h hvs6.c hvs6.h hvs5.c hvs5.h hdmi6.c hdmi6.h vlayer.c vlayer.h gpuc.c gpuc.h Makefile ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c displayd.c -o displayd.o
	$(CC) $(CFLAGS) -I../../third_party/stb -w -c aafont.c -o aafont.o
	$(CC) $(CFLAGS) -c igfx.c -o igfx.o
	$(CC) $(CFLAGS) -c nvdisp.c -o nvdisp.o
	$(CC) $(CFLAGS) -c radeon.c -o radeon.o
	$(CC) $(CFLAGS) -c hvs6.c -o hvs6.o
	$(CC) $(CFLAGS) -c hdmi6.c -o hdmi6.o
	$(CC) $(CFLAGS) -c vlayer.c -o vlayer.o
	$(CC) $(CFLAGS) -c hvs5.c -o hvs5.o
	$(CC) $(CFLAGS) -c gpuc.c -o gpuc.o
	$(CC) displayd.o aafont.o igfx.o nvdisp.o radeon.o hvs6.o hvs5.o hdmi6.o vlayer.o gpuc.o -o $@ -lpthread $(LDFLAGS) -lm

clean:
	rm -f *.o displayd
