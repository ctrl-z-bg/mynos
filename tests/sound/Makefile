# a stream through a ring shared with soundd (mynos-gyzz.1), built like the services (musl, libmynos, 0x40000000)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: ringtest

ringtest: ringtest.o ../../mynos-lib/lib/libmynos.a
	$(CC) ringtest.o -o ringtest $(LDFLAGS)

clean:
	rm -f *~ *.o ringtest
