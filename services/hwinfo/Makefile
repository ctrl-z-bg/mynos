# MyNOS: hwinfo, a PC's hardware written to its disk (mynos-gx3x.1)

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: hwinfo

hwinfo: hwinfo.o ../../mynos-lib/lib/libmynos.a
	$(CC) hwinfo.o -o $@ $(LDFLAGS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o hwinfo
