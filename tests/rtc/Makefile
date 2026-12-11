# rtcd's parts on the host (doc/decisions/webrtc.md): make -C tests/rtc host
# (gcc, mbedTLS from third_party, built once into build/rtc-host)
TP = ../../third_party
B = ../../build/rtc-host
HCC = gcc
HCFLAGS = -O1 -Wall -I$(TP)/mbedtls/include -I../../services/rtc -DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"' 

host: $(B)/test_srtp $(B)/test_stun $(B)/test_dtls $(B)/test_sctp $(B)/test_call
	$(B)/test_srtp
	$(B)/test_stun
	$(B)/test_dtls
	$(B)/test_sctp
	$(B)/test_call

$(B)/libmbed.a: ../../services/rtc/rtc_mbedtls.h $(TP)/mbedtls/library/ssl_misc.h $(TP)/mbedtls/include/mbedtls/ssl.h
	mkdir -p $(B)/mbed
	cd $(B)/mbed && for f in ../../../third_party/mbedtls/library/*.c; do $(HCC) -O1 -I../../../third_party/mbedtls/include -I../../../third_party/mbedtls/library -I../../../services/rtc -DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"' -c $$f || exit 1; done
	ar rcs $@ $(B)/mbed/*.o

$(B)/test_srtp: test_srtp.c ../../services/rtc/srtp.c ../../services/rtc/srtp.h $(B)/libmbed.a
	$(HCC) $(HCFLAGS) -o $@ test_srtp.c ../../services/rtc/srtp.c $(B)/libmbed.a

$(B)/test_stun: test_stun.c ../../services/rtc/stun.c ../../services/rtc/stun.h $(B)/libmbed.a
	$(HCC) $(HCFLAGS) -o $@ test_stun.c ../../services/rtc/stun.c $(B)/libmbed.a

$(B)/test_dtls: test_dtls.c ../../services/rtc/dtls.c ../../services/rtc/dtls.h ../../services/rtc/srtp.c $(B)/libmbed.a
	$(HCC) $(HCFLAGS) -o $@ test_dtls.c ../../services/rtc/dtls.c ../../services/rtc/srtp.c $(B)/libmbed.a

# libopus, as mediad builds it (float, USE_ALLOCA)
include $(TP)/opus/celt_sources.mk $(TP)/opus/silk_sources.mk $(TP)/opus/opus_sources.mk
OPUS_SRC = $(addprefix $(TP)/opus/, $(CELT_SOURCES) $(SILK_SOURCES) $(SILK_SOURCES_FLOAT) $(OPUS_SOURCES) $(OPUS_SOURCES_FLOAT))
OPUS_FLAGS = -DOPUS_BUILD -DUSE_ALLOCA -DHAVE_LRINTF -DHAVE_LRINT -I$(TP)/opus/include -I$(TP)/opus/celt -I$(TP)/opus/silk -I$(TP)/opus/silk/float
$(B)/libopus.a:
	mkdir -p $(B)/opus
	for f in $(OPUS_SRC); do $(HCC) -O2 $(OPUS_FLAGS) -c $$f -o $(B)/opus/$$(basename $$(dirname $$f))_$$(basename $$f .c).o || exit 1; done
	ar rcs $@ $(B)/opus/*.o

RTC_SRC = ../../services/rtc/pc.c ../../services/rtc/stun.c ../../services/rtc/dtls.c ../../services/rtc/srtp.c ../../services/rtc/sctp.c
$(B)/test_sctp: test_sctp.c ../../services/rtc/sctp.c ../../services/rtc/sctp.h ../../services/rtc/dtls.c $(B)/libmbed.a
	$(HCC) $(HCFLAGS) -o $@ test_sctp.c ../../services/rtc/sctp.c ../../services/rtc/dtls.c ../../services/rtc/srtp.c $(B)/libmbed.a

# libvpx's VP8 encoder, as rtcd builds it (its plain C: generic-gnu's)
VPXE_SRC = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/vp8enc-sources.txt))
$(B)/libvpxenc.a: $(TP)/libvpx/vp8enc-sources.txt
	mkdir -p $(B)/vpxenc
	for f in $(VPXE_SRC); do $(HCC) -O2 -w -DNDEBUG -std=gnu11 -I$(TP)/libvpx/config-vp8enc -I$(TP)/libvpx -c $$f -o $(B)/vpxenc/$$(echo $$f | sed 's@.*/libvpx/@@; s@/@_@g; s@\.c$$@.o@') || exit 1; done
	ar rcs $@ $(B)/vpxenc/*.o

$(B)/test_call: test_call.c $(RTC_SRC) ../../services/rtc/venc.c ../../services/rtc/pc.h ../../services/rtc/venc.h ../../services/rtc/sctp.h $(B)/libmbed.a $(B)/libopus.a $(B)/libvpxenc.a
	$(HCC) $(HCFLAGS) -I$(TP)/opus/include -I$(TP)/libvpx -o $@ test_call.c $(RTC_SRC) ../../services/rtc/venc.c $(B)/libmbed.a $(B)/libopus.a $(B)/libvpxenc.a -lm -lpthread
