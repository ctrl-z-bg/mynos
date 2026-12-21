# MyNOS: a PC's older Atheros Wi-Fi, the AR5212 family's AR2425
# (AR5007EG) first (mynos-4gob): Linux's ath5k ported, its hardware files
# (attach.c, reset.c, phy.c, eeprom.c, initvals.c, pcu.c, qcu.c, dma.c,
# desc.c, gpio.c, caps.c) and headers nearly as they are, ath5kd.c the
# rest (pci.c's, base.c's, a station's joining as athd's). WPA2's
# handshakes from the Pi's wifid (../wifi/wpa.c), CCMP on the host
# (iwmd's ../iwm/ccmp.c); SHA-1 and AES from mbedTLS, with netd's
# configuration, as athd builds them. -fno-strict-overflow as the
# kernel builds ath5k

include ../../mynos.mk
CC = $(MYNOS_CC)

MBEDTLS = ../../third_party/mbedtls
MBEDTLS_SRC = sha1.c aes.c aesce.c aesni.c padlock.c platform_util.c
MBEDTLS_OBJ = $(patsubst %.c,mbedtls/%.o,$(MBEDTLS_SRC))
MBEDTLS_CFLAGS = -I$(MBEDTLS)/include -I../net -DMBEDTLS_USER_CONFIG_FILE='"mbedtls_mynos.h"'

CFLAGS = -Wall -O2 -fno-strict-overflow -I../../mynos-lib/include -I../wifi -I../iwm $(MBEDTLS_CFLAGS)
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

OBJ = ath5kd.o attach.o caps.o eeprom.o initvals.o phy.o reset.o pcu.o qcu.o dma.o desc.o gpio.o wpa.o ccmp.o
HEADERS = ath5k.h ath5kcompat.h reg.h eeprom.h desc.h rfbuffer.h rfgain.h ../wifi/wpa.h ../iwm/ccmp.h

.PHONY: all clean

all: ath5kd

ath5kd: $(OBJ) $(MBEDTLS_OBJ) ../../mynos-lib/lib/libmynos.a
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
	rm -rf *~ *.o mbedtls ath5kd
