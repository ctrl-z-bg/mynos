# MyNOS: a PC's Atheros Wi-Fi, the AR9003 family, the AR9485 first
# (mynos-u03m): Linux's ath9k ported, its register headers (reg.h,
# ar9003_phy.h, ...) and the AR9485's initial values as they are;
# ar9003_eeprom.c its EEPROM, hw.c its reset, ar9003_phy.c and
# ar9003_calib.c its baseband and calibrations, mac.c its receiving.
# -fno-strict-overflow as the kernel builds it (ath9k shifts into the
# sign bit)

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -fno-strict-overflow -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

OBJ = athd.o hw.o ar9003_eeprom.o ar9003_hw.o ar9003_phy.o ar9003_calib.o calib.o mac.o
HEADERS = athhw.h athcompat.h reg.h ath_reg.h phy.h ar9003_phy.h reg_mci.h ar9003_eeprom.h \
	ar9003_mac.h ar9485_initvals.h

.PHONY: all clean

all: athd

athd: $(OBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) $(OBJ) -o $@ -lpthread $(LDFLAGS)

%.o: %.c $(HEADERS)
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o athd
