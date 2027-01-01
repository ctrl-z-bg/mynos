# gpud: a GPU's engines in one service (mynos-rawl.1, doc/decisions/gpu.md),
# a driver: the Radeon Palm's core, DMA engine, CP and 3D engine, the
# Intel backend (intel_core.c, intel_blt.c: Ivy Bridge, Gen9), and the
# modules written against radeon_core.h (each radeon_*.c here is linked:
# the UVD decoder's module comes as one more). Needs pthreads: dev
# toolchain only (musl), built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
# MEDIA_PATENTED=0 (services/media's switch): no UVD module (H.264 only)
MEDIA_PATENTED ?= 1
CFLAGS = -Wall -O2 -I../../mynos-lib/include -DMEDIA_PATENTED=$(MEDIA_PATENTED)
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

SRCS = gpud.c $(sort $(wildcard radeon_*.c)) intel_core.c intel_ring.c intel_blt.c intel_mfx.c intel_avc.c intel_render.c v3d.c render.c
OBJS = $(SRCS:.c=.o)

all: gpud

%.o: %.c $(wildcard *.h) Makefile
	$(CC) $(CFLAGS) -c $< -o $@

# (the UVD module takes mediad's H.264 parser and decode/1's server in as
# sources: a change to them rebuilds it)
$(OBJS): usage.h

radeon_uvd.o: ../media/h264parse.c ../media/h264parse.h ../media/decode1srv.c ../media/decode1.h

intel_mfx.o: ../media/h264parse.h ../media/decode1.h ../media/d1hold.h
intel_avc.o: ../media/h264parse.h

gpud: $(OBJS) ../../mynos-lib/lib/libmynos.a
	$(CC) $(OBJS) -o $@ -lpthread $(LDFLAGS)

clean:
	rm -f *.o gpud
