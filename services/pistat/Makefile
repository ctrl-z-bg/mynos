# pistatd: a Raspberry Pi's clock, temperature and throttling, from its
# firmware, served as pistat (mynos-sk1y); a driver (the mailbox).

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: pistatd

pistatd: pistatd.c ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c pistatd.c -o pistatd.o
	$(CC) pistatd.o -o $@ $(LDFLAGS)

clean:
	rm -f *.o pistatd
