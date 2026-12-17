# MyNOS: a PC's Intel Wi-Fi, the Wireless-AC 3165 (mynos-gx3x.8): OpenBSD's
# iwm(4) ported, its registers' header (iwmreg.h) as it is; WPA2's
# handshakes from the Pi's wifid (../wifi/wpa.c), CCMP on the host
# (ccmp.c); SHA-1 and AES from mbedTLS, with netd's configuration

include ../../mynos.mk
CC = $(MYNOS_CC)

MBEDTLS = ../../third_party/mbedtls
MBEDTLS_SRC = sha1.c aes.c aesce.c aesni.c padlock.c platform_util.c
MBEDTLS_OBJ = $(patsubst %.c,mbedtls/%.o,$(MBEDTLS_SRC))
MBEDTLS_CFLAGS = -I$(MBEDTLS)/include -I../net -DMBEDTLS_USER_CONFIG_FILE='"mbedtls_mynos.h"'

CFLAGS = -Wall -O2 -I../../mynos-lib/include -I../wifi $(MBEDTLS_CFLAGS)
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: iwmd

iwmd: iwmd.o ccmp.o wpa.o $(MBEDTLS_OBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) iwmd.o ccmp.o wpa.o $(MBEDTLS_OBJ) -o $@ -lpthread $(LDFLAGS)

wpa.o: ../wifi/wpa.c ../wifi/wpa.h
	$(CC) $(CFLAGS) -c $< -o $@

mbedtls/%.o: $(MBEDTLS)/library/%.c
	@mkdir -p mbedtls
	$(CC) -O2 -w $(MBEDTLS_CFLAGS) -c $< -o $@

%.o: %.c iwmreg.h iwmcompat.h ccmp.h ../wifi/wpa.h
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -rf *~ *.o mbedtls iwmd
