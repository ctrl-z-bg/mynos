# MyNOS: a PC's Intel Wi-Fi, the Wireless-AC 3165 (mynos-gx3x.8): OpenBSD's
# iwm(4) ported, its registers' header (iwmreg.h) as it is

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: iwmd

iwmd: iwmd.o ../../mynos-lib/lib/libmynos.a
	$(CC) iwmd.o -o $@ -lpthread $(LDFLAGS)

%.o: %.c iwmreg.h iwmcompat.h
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o iwmd
