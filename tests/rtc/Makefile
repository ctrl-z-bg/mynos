# rtcd's parts on the host (doc/decisions/webrtc.md): make -C tests/rtc host
# (gcc, mbedTLS from third_party, built once into build/rtc-host)
TP = ../../third_party
B = ../../build/rtc-host
HCC = gcc
HCFLAGS = -O1 -Wall -I$(TP)/mbedtls/include -I../../services/rtc -DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"' 

host: $(B)/test_srtp $(B)/test_stun $(B)/test_dtls
	$(B)/test_srtp
	$(B)/test_stun
	$(B)/test_dtls

$(B)/libmbed.a: ../../services/rtc/rtc_mbedtls.h
	mkdir -p $(B)/mbed
	cd $(B)/mbed && for f in ../../../third_party/mbedtls/library/*.c; do $(HCC) -O1 -I../../../third_party/mbedtls/include -I../../../third_party/mbedtls/library -I../../../services/rtc -DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"' -c $$f || exit 1; done
	ar rcs $@ $(B)/mbed/*.o

$(B)/test_srtp: test_srtp.c ../../services/rtc/srtp.c ../../services/rtc/srtp.h $(B)/libmbed.a
	$(HCC) $(HCFLAGS) -o $@ test_srtp.c ../../services/rtc/srtp.c $(B)/libmbed.a

$(B)/test_stun: test_stun.c ../../services/rtc/stun.c ../../services/rtc/stun.h $(B)/libmbed.a
	$(HCC) $(HCFLAGS) -o $@ test_stun.c ../../services/rtc/stun.c $(B)/libmbed.a

$(B)/test_dtls: test_dtls.c ../../services/rtc/dtls.c ../../services/rtc/dtls.h ../../services/rtc/srtp.c $(B)/libmbed.a
	$(HCC) $(HCFLAGS) -o $@ test_dtls.c ../../services/rtc/dtls.c ../../services/rtc/srtp.c $(B)/libmbed.a
