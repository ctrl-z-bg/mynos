# rtcd: the call service (doc/decisions/webrtc.md): ICE, DTLS-SRTP
# (mbedTLS, third_party/mbedtls, with use_srtp: rtc_mbedtls.h), SRTP, RTP
# and Opus (libopus, third_party/opus, built as mediad builds it). Built by
# tools/build-all.sh; its parts checked on the host by tests/rtc.

include ../../mynos.mk
CC = $(MYNOS_CC)
AR ?= ar
TP = ../../third_party
CFLAGS = -Wall -Wno-format-truncation -O2 -I../../mynos-lib/include -I$(TP)/mbedtls/include -I$(TP)/opus/include -I. \
	-DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"'
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

MBEDTLS_SRC = $(wildcard $(TP)/mbedtls/library/*.c)
MBEDTLS_OBJ = $(patsubst $(TP)/mbedtls/library/%.c,obj/mbedtls/%.o,$(MBEDTLS_SRC))
include $(TP)/opus/celt_sources.mk $(TP)/opus/silk_sources.mk $(TP)/opus/opus_sources.mk
OPUS_SRC = $(CELT_SOURCES) $(SILK_SOURCES) $(SILK_SOURCES_FLOAT) $(OPUS_SOURCES) $(OPUS_SOURCES_FLOAT)
OPUS_OBJ = $(patsubst %.c,obj/opus/%.o,$(OPUS_SRC))
OPUS_FLAGS = -DOPUS_BUILD -DUSE_ALLOCA -DHAVE_LRINTF -DHAVE_LRINT -I$(TP)/opus/include \
	-I$(TP)/opus/celt -I$(TP)/opus/silk -I$(TP)/opus/silk/float
RTC_OBJ = obj/rtcd.o obj/pc.o obj/stun.o obj/dtls.o obj/srtp.o obj/sctp.o

all: rtcd

obj/mbedtls/%.o: $(TP)/mbedtls/library/%.c rtc_mbedtls.h $(TP)/mbedtls/library/ssl_misc.h $(TP)/mbedtls/include/mbedtls/ssl.h
	@mkdir -p $(dir $@)
	$(CC) -O2 -w -I$(TP)/mbedtls/include -I. -DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"' -c $< -o $@

obj/opus/%.o: $(TP)/opus/%.c
	@mkdir -p $(dir $@)
	$(CC) -O2 -w $(OPUS_FLAGS) -c $< -o $@

obj/%.o: %.c pc.h stun.h dtls.h srtp.h sctp.h rtc_ring.h rtc_vring.h rtc_mbedtls.h
	@mkdir -p obj
	$(CC) $(CFLAGS) -c $< -o $@

obj/libdeps.a: $(MBEDTLS_OBJ) $(OPUS_OBJ)
	rm -f $@; $(AR) rcs $@ $(MBEDTLS_OBJ) $(OPUS_OBJ)

rtcd: $(RTC_OBJ) obj/libdeps.a ../../mynos-lib/lib/libmynos.a
	$(CC) $(RTC_OBJ) obj/libdeps.a -o $@ -lm -lpthread $(LDFLAGS)

clean:
	rm -rf obj rtcd
