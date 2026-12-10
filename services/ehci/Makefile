# MyNOS: ehcid, USB 2's controllers (EHCI) and their high-speed devices, as
# the service usb (mynos-gx3x.11)

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: ehcid

ehcid: ehcid.o ../../mynos-lib/lib/libmynos.a
	$(CC) ehcid.o -o $@ -lpthread $(LDFLAGS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o ehcid
