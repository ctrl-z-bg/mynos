# gpud: a GPU's engines in one service (mynos-rawl.1, doc/decisions/gpu.md),
# a driver: the Radeon Palm's core, DMA engine, CP and 3D engine, and the
# modules written against radeon_core.h (each radeon_*.c here is linked:
# the UVD decoder's module comes as one more). Needs pthreads: dev
# toolchain only (musl), built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

SRCS = gpud.c $(sort $(wildcard radeon_*.c))
OBJS = $(SRCS:.c=.o)

all: gpud

%.o: %.c $(wildcard *.h) Makefile
	$(CC) $(CFLAGS) -c $< -o $@

gpud: $(OBJS) ../../mynos-lib/lib/libmynos.a
	$(CC) $(OBJS) -o $@ -lpthread $(LDFLAGS)

clean:
	rm -f *.o gpud
