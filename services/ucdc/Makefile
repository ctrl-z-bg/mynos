# MyNOS: ucdcd, a USB Ethernet adapter, CDC ECM (mynos-gx3x.3)

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: ucdcd

ucdcd: ucdcd.o ../../mynos-lib/lib/libmynos.a
	$(CC) ucdcd.o -o $@ -lpthread $(LDFLAGS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o ucdcd
