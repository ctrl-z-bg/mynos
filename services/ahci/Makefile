# MyNOS: ahcid, a SATA disk through AHCI, read only unless /etc/drivers/ahciwrite names it (mynos-gx3x.4, mynos-85gq)

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: ahcid

ahcid: ahcid.o ../../mynos-lib/lib/libmynos.a
	$(CC) ahcid.o -o $@ -lpthread $(LDFLAGS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o ahcid
