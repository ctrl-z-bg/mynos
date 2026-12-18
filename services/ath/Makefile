# MyNOS: a PC's Atheros Wi-Fi, the AR9003 family, the AR9485 first
# (mynos-u03m): Linux's ath9k ported, its register headers (reg.h,
# ar9003_phy.h, ...) as they are; ar9003_eeprom.c its EEPROM's restore

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

HEADERS = athhw.h athcompat.h reg.h ath_reg.h phy.h ar9003_phy.h reg_mci.h ar9003_eeprom.h

.PHONY: all clean

all: athd

athd: athd.o ar9003_eeprom.o ../../mynos-lib/lib/libmynos.a
	$(CC) athd.o ar9003_eeprom.o -o $@ $(LDFLAGS)

%.o: %.c $(HEADERS)
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o athd
