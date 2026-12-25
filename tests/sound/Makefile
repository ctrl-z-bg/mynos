# a stream through a ring shared with soundd (mynos-gyzz.1), built like the services (musl, libmynos, 0x40000000)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: ringtest tonemic duptest

ringtest: ringtest.o ../../mynos-lib/lib/libmynos.a
	$(CC) ringtest.o -o ringtest $(LDFLAGS)

# a microphone that hears a tone, for the tests (Ariadne's getUserMedia):
# a package's service (soundd takes sources from init's services only)
tonemic: tonemic.o ../../mynos-lib/lib/libmynos.a
	$(CC) tonemic.o -o tonemic -lm $(LDFLAGS)

# soundd's duplex stream measured (sound.md's 9)
duptest: duptest.o ../../mynos-lib/lib/libmynos.a
	$(CC) duptest.o -o duptest $(LDFLAGS)

clean:
	rm -f *~ *.o ringtest tonemic duptest
