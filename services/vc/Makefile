# vchiqd: a Raspberry Pi's VideoCore through VCHIQ (doc/decisions/media.md,
# choice 11; mynos-rjgz)
include ../../mynos.mk
CC = $(MYNOS_CC)

# MEDIA_PATENTED=0 (services/media's switch): no HEVC decoder
MEDIA_PATENTED ?= 1
CFLAGS = -Wall -O2 -I../../mynos-lib/include -DMEDIA_PATENTED=$(MEDIA_PATENTED)
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: vchiqd hevcd

vchiqd: vchiqd.o ../../mynos-lib/lib/libmynos.a
	$(CC) vchiqd.o -o $@ $(LDFLAGS)

# hevcd: a Pi 4's and 5's HEVC decoder (mynos-gyzz.25), with mediad's HEVC
# parser and decode/1's server
HEVC = hevcd.o pihevc.o hevcparse.o decode1srv.o
hevcd: $(HEVC) ../../mynos-lib/lib/libmynos.a
	$(CC) $(HEVC) -o $@ -lpthread $(LDFLAGS)

$(HEVC): pihevc.h ../media/hevcparse.h ../media/decode1.h ../gpud/usage.h

vchiqd.o: ../gpud/usage.h

%.o: ../media/%.c Makefile
	$(CC) $(CFLAGS) -c $< -o $@

%.o: %.c Makefile
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o vchiqd hevcd
