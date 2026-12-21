# MyNOS: a PC's Atheros Wi-Fi, the AR9003 family, the AR9485 first
# (mynos-u03m): Linux's ath9k ported, its register headers (reg.h,
# ar9003_phy.h, ...) and the AR9485's initial values as they are;
# ar9003_eeprom.c its EEPROM and power, hw.c its reset, ar9003_phy.c and
# ar9003_calib.c its baseband and calibrations, mac.c its receiving and
# transmitting. WPA2's handshakes from the Pi's wifid (../wifi/wpa.c),
# CCMP in the chip's key cache, else on the host (iwmd's ../iwm/ccmp.c);
# SHA-1 and AES from mbedTLS, with netd's configuration, as iwmd builds
# them. -fno-strict-overflow as the kernel builds ath9k (it shifts into
# the sign bit)

include ../../mynos.mk
CC = $(MYNOS_CC)

MBEDTLS = ../../third_party/mbedtls
MBEDTLS_SRC = sha1.c aes.c aesce.c aesni.c padlock.c platform_util.c
MBEDTLS_OBJ = $(patsubst %.c,mbedtls/%.o,$(MBEDTLS_SRC))
MBEDTLS_CFLAGS = -I$(MBEDTLS)/include -I../net -DMBEDTLS_USER_CONFIG_FILE='"mbedtls_mynos.h"'

CFLAGS = -Wall -O2 -fno-strict-overflow -I../../mynos-lib/include -I../wifi -I../iwm $(MBEDTLS_CFLAGS)
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

OBJ = athd.o hw.o ar9003_eeprom.o ar9003_hw.o ar9003_phy.o ar9003_calib.o calib.o mac.o wpa.o ccmp.o
HEADERS = athhw.h athcompat.h reg.h ath_reg.h phy.h ar9003_phy.h reg_mci.h ar9003_eeprom.h \
	mac.h ar9003_mac.h ar9485_initvals.h ../wifi/wpa.h ../iwm/ccmp.h

.PHONY: all clean

all: athd

athd: $(OBJ) $(MBEDTLS_OBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) $(OBJ) $(MBEDTLS_OBJ) -o $@ -lpthread $(LDFLAGS)

wpa.o: ../wifi/wpa.c ../wifi/wpa.h
	$(CC) $(CFLAGS) -c $< -o $@

ccmp.o: ../iwm/ccmp.c ../iwm/ccmp.h
	$(CC) $(CFLAGS) -c $< -o $@

mbedtls/%.o: $(MBEDTLS)/library/%.c
	@mkdir -p mbedtls
	$(CC) -O2 -w $(MBEDTLS_CFLAGS) -c $< -o $@

%.o: %.c $(HEADERS)
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -rf *~ *.o mbedtls athd
