# pkghello, the native package of pkg's tests (tests/pkgnative/package):
# built like the services (musl, libmynos, 0x40000000)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: pkghello

pkghello: pkghello.o ../../mynos-lib/lib/libmynos.a
	$(CC) pkghello.o -o pkghello $(LDFLAGS)

clean:
	rm -f pkghello pkghello.o
