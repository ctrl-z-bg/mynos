# MyNOS: a PC's Broadcom Wi-Fi, the BCM4313 (mynos-6k1h): Linux's
# brcmsmac ported, its files as they are where they can be (aiutils.c,
# ampdu.c, antsel.c, channel.c, dma.c, main.c, pmu.c, rate.c, stf.c,
# ucode_loader.c, phy_shim.c; phy/'s LCN PHY: phy_cmn.c, phy_lcn.c,
# phytbl_lcn.c, phy_qmath.c; brcmutil's utils.c as brcmu_utils.c; its
# register headers; lib/math's cordic.c), what changed marked "MyNOS";
# bcma.c the backplane from Linux's drivers/bcma; brcmscompat.h what
# Linux's headers and mac80211 give them; brcmsd.c in place of
# mac80211_if.c. The N PHY is not ported (phy/phy_n_stub.c). The station
# on the host from ../wifi (sta.c: scanning, joining, wifi/1; wpci.c:
# the card on PCI), WPA2's handshakes from the Pi's wifid (../wifi/wpa.c),
# CCMP on the host (iwmd's ../iwm/ccmp.c); SHA-1 and AES from mbedTLS,
# with netd's configuration, as athd builds them. The kernel's code
# generation options for the ported files (-fno-strict-aliasing,
# -fno-strict-overflow: brcmsmac shifts into the sign bit and casts
# between its register structures)

include ../../mynos.mk
CC = $(MYNOS_CC)

MBEDTLS = ../../third_party/mbedtls
MBEDTLS_SRC = sha1.c aes.c aesce.c aesni.c padlock.c platform_util.c
MBEDTLS_OBJ = $(patsubst %.c,mbedtls/%.o,$(MBEDTLS_SRC))
MBEDTLS_CFLAGS = -I$(MBEDTLS)/include -I../net -DMBEDTLS_USER_CONFIG_FILE='"mbedtls_mynos.h"'

CFLAGS = -Wall -O2 -I../../mynos-lib/include -I../wifi -I../iwm $(MBEDTLS_CFLAGS)
BRCMS_CFLAGS = -Wall -O2 -fno-strict-aliasing -fno-strict-overflow -fno-delete-null-pointer-checks \
	-I. -Iphy -I../../mynos-lib/include -I../wifi -I../iwm
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

BRCMS_OBJ = brcmsd.o bcma.o aiutils.o ampdu.o antsel.o channel.o dma.o main.o pmu.o rate.o stf.o \
	ucode_loader.o phy_shim.o brcmu_utils.o cordic.o \
	phy/phy_cmn.o phy/phy_lcn.o phy/phytbl_lcn.o phy/phy_qmath.o phy/phy_n_stub.o
OBJ = $(BRCMS_OBJ) sta.o wpci.o wpa.o ccmp.o
HEADERS = $(wildcard *.h) $(wildcard phy/*.h) $(wildcard linux/bcma/*.h) $(wildcard linux/ssb/*.h) \
	../wifi/sta.h ../wifi/wpci.h ../wifi/wpa.h ../iwm/ccmp.h

.PHONY: all clean

all: brcmsd

brcmsd: $(OBJ) $(MBEDTLS_OBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) $(OBJ) $(MBEDTLS_OBJ) -o $@ -lpthread $(LDFLAGS)

sta.o: ../wifi/sta.c ../wifi/sta.h ../wifi/wpa.h ../iwm/ccmp.h
	$(CC) $(CFLAGS) -c $< -o $@

wpci.o: ../wifi/wpci.c ../wifi/wpci.h ../wifi/sta.h
	$(CC) $(CFLAGS) -c $< -o $@

wpa.o: ../wifi/wpa.c ../wifi/wpa.h
	$(CC) $(CFLAGS) -c $< -o $@

ccmp.o: ../iwm/ccmp.c ../iwm/ccmp.h
	$(CC) $(CFLAGS) -c $< -o $@

mbedtls/%.o: $(MBEDTLS)/library/%.c
	@mkdir -p mbedtls
	$(CC) -O2 -w $(MBEDTLS_CFLAGS) -c $< -o $@

%.o: %.c $(HEADERS)
	$(CC) $(BRCMS_CFLAGS) -c $< -o $@

clean:
	rm -rf *~ *.o phy/*.o mbedtls brcmsd
