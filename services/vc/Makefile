# vchiqd: a Raspberry Pi's VideoCore through VCHIQ (doc/decisions/media.md,
# choice 11; mynos-rjgz)
include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: vchiqd

vchiqd: vchiqd.o ../../mynos-lib/lib/libmynos.a
	$(CC) vchiqd.o -o $@ $(LDFLAGS)

%.o: %.c Makefile
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o vchiqd
