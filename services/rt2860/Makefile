# MyNOS: a PC's Ralink Wi-Fi, the RT5390 first (mynos-9a4o): OpenBSD's
# ral(4) rt2860.c ported (rt2860d.c), its rt2860reg.h as it is; the
# station on the host from ../wifi (sta.c: scanning, joining, wifi/1;
# wpci.c: the card on PCI), WPA2's handshakes from the Pi's wifid
# (../wifi/wpa.c), CCMP on the host (iwmd's ../iwm/ccmp.c); SHA-1 and AES
# from mbedTLS, with netd's configuration, as athd builds them

include ../../mynos.mk
CC = $(MYNOS_CC)

MBEDTLS = ../../third_party/mbedtls
MBEDTLS_SRC = sha1.c aes.c aesce.c aesni.c padlock.c platform_util.c
MBEDTLS_OBJ = $(patsubst %.c,mbedtls/%.o,$(MBEDTLS_SRC))
MBEDTLS_CFLAGS = -I$(MBEDTLS)/include -I../net -DMBEDTLS_USER_CONFIG_FILE='"mbedtls_mynos.h"'

CFLAGS = -Wall -O2 -I../../mynos-lib/include -I../wifi -I../iwm $(MBEDTLS_CFLAGS)
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

OBJ = rt2860d.o sta.o wpci.o wpa.o ccmp.o
HEADERS = rt2860reg.h rt2860compat.h ../wifi/sta.h ../wifi/wpci.h ../wifi/wpa.h ../iwm/ccmp.h

.PHONY: all clean

all: rt2860d

rt2860d: $(OBJ) $(MBEDTLS_OBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) $(OBJ) $(MBEDTLS_OBJ) -o $@ -lpthread $(LDFLAGS)

sta.o: ../wifi/sta.c $(HEADERS)
	$(CC) $(CFLAGS) -c $< -o $@

wpci.o: ../wifi/wpci.c $(HEADERS)
	$(CC) $(CFLAGS) -c $< -o $@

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
	rm -rf *~ *.o mbedtls rt2860d
