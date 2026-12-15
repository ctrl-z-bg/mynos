# A video layer's whole path, from a program (mynos-lm9z.11): built like the services
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: vlayer

vlayer: vlayer.o ../../mynos-lib/lib/libmynos.a
	$(CC) vlayer.o -o vlayer $(LDFLAGS)

clean:
	rm -f *~ *.o vlayer
