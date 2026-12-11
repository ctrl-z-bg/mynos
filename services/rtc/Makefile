# rtcd: the call service (doc/decisions/webrtc.md): ICE, DTLS-SRTP
# (mbedTLS, third_party/mbedtls, with use_srtp: rtc_mbedtls.h), SRTP, RTP
# and Opus (libopus, third_party/opus, built as mediad builds it), VP8
# encoded (libvpx's encoder, real-time only: third_party/libvpx's
# vp8enc-*.txt and config-vp8enc, as mediad builds its decoders). Built by
# tools/build-all.sh; its parts checked on the host by tests/rtc.

include ../../mynos.mk
CC = $(MYNOS_CC)
AR ?= ar
TP = ../../third_party
CFLAGS = -Wall -Wno-format-truncation -O2 -I../../mynos-lib/include -I$(TP)/mbedtls/include -I$(TP)/opus/include -I$(TP)/libvpx -I. \
	-DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"'
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

MBEDTLS_SRC = $(wildcard $(TP)/mbedtls/library/*.c)
MBEDTLS_OBJ = $(patsubst $(TP)/mbedtls/library/%.c,obj/mbedtls/%.o,$(MBEDTLS_SRC))
include $(TP)/opus/celt_sources.mk $(TP)/opus/silk_sources.mk $(TP)/opus/opus_sources.mk
OPUS_SRC = $(CELT_SOURCES) $(SILK_SOURCES) $(SILK_SOURCES_FLOAT) $(OPUS_SOURCES) $(OPUS_SOURCES_FLOAT)
OPUS_OBJ = $(patsubst %.c,obj/opus/%.o,$(OPUS_SRC))
OPUS_FLAGS = -DOPUS_BUILD -DUSE_ALLOCA -DHAVE_LRINTF -DHAVE_LRINT -I$(TP)/opus/include \
	-I$(TP)/opus/celt -I$(TP)/opus/silk -I$(TP)/opus/silk/float
# libvpx 1.17.0's VP8 encoder: its configure's files for this
# architecture (from the compiler's), its SIMD (SSE2 to AVX-512 chosen at
# run time on the x86; NEON on AArch64), each with that configure's flags
ARCH := $(shell $(CC) -dumpmachine 2>/dev/null | cut -d- -f1)
VPXE_KIND := $(if $(filter x86_64,$(ARCH)),x86_64,$(if $(filter i386 i486 i586 i686,$(ARCH)),x86,$(if $(filter aarch64,$(ARCH)),arm64,)))
VPXE_LIST = $(if $(VPXE_KIND),-$(VPXE_KIND))
VPXE_SRC = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/vp8enc-sources$(VPXE_LIST).txt))
VPXE_ASM = $(if $(filter x86%,$(VPXE_KIND)),$(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/vp8enc-asm$(VPXE_LIST).txt)))
VPXE_OBJ = $(patsubst $(TP)/libvpx/%.c,obj/vpx/%.o,$(VPXE_SRC)) $(patsubst $(TP)/libvpx/%.asm,obj/vpx/%.asm.o,$(VPXE_ASM))
VPXE_CONF = $(TP)/libvpx/config-vp8enc$(if $(VPXE_KIND),/$(VPXE_KIND))
VPXE_FLAGS = -O2 -w -DNDEBUG -std=gnu11 -I$(VPXE_CONF) -I$(TP)/libvpx -I$(TP)/libvpx/config-vp8enc
NASM_FMT = $(if $(filter x86_64,$(VPXE_KIND)),-f elf64,-f elf32)
RTC_OBJ = obj/rtcd.o obj/pc.o obj/stun.o obj/dtls.o obj/srtp.o obj/sctp.o obj/venc.o

all: rtcd

obj/mbedtls/%.o: $(TP)/mbedtls/library/%.c rtc_mbedtls.h $(TP)/mbedtls/library/ssl_misc.h $(TP)/mbedtls/include/mbedtls/ssl.h
	@mkdir -p $(dir $@)
	$(CC) -O2 -w -I$(TP)/mbedtls/include -I. -DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"' -c $< -o $@

obj/opus/%.o: $(TP)/opus/%.c
	@mkdir -p $(dir $@)
	$(CC) -O2 -w $(OPUS_FLAGS) -c $< -o $@

obj/vpx/%.o: $(TP)/libvpx/%.c Makefile
	@mkdir -p $(dir $@)
	$(CC) $(VPXE_FLAGS) $(VPXE_SIMD) -c $< -o $@
obj/vpx/%_mmx.o: VPXE_SIMD = -mmmx
obj/vpx/%_sse2.o: VPXE_SIMD = -msse2
obj/vpx/%_ssse3.o: VPXE_SIMD = -mssse3
obj/vpx/%_sse4.o: VPXE_SIMD = -msse4.1
obj/vpx/%_avx2.o: VPXE_SIMD = -mavx2
obj/vpx/%_avx512.o: VPXE_SIMD = -mavx512f -mavx512cd -mavx512bw -mavx512dq -mavx512vl
obj/vpx/%.asm.o: $(TP)/libvpx/%.asm Makefile
	@mkdir -p $(dir $@)
	nasm $(NASM_FMT) -I$(TP)/libvpx/ -I$(VPXE_CONF)/ $< -o $@

obj/%.o: %.c pc.h stun.h dtls.h srtp.h sctp.h venc.h rtc_ring.h rtc_vring.h rtc_mbedtls.h ../../mynos-lib/include/mynos_camera.h
	@mkdir -p obj
	$(CC) $(CFLAGS) -c $< -o $@

obj/libdeps.a: $(MBEDTLS_OBJ) $(OPUS_OBJ)
	rm -f $@; $(AR) rcs $@ $(MBEDTLS_OBJ) $(OPUS_OBJ)

# (its own: an object's name, entropy.o, is mbedTLS's too)
obj/libvpxenc.a: $(VPXE_OBJ)
	rm -f $@; $(AR) rcs $@ $(VPXE_OBJ)

rtcd: $(RTC_OBJ) obj/libdeps.a obj/libvpxenc.a ../../mynos-lib/lib/libmynos.a
	$(CC) $(RTC_OBJ) obj/libdeps.a obj/libvpxenc.a -o $@ -lm -lpthread $(LDFLAGS)

clean:
	rm -rf obj rtcd

# what encoding costs on this machine (not installed: copied to a test disk)
obj/vencbench: obj/vencbench.o obj/venc.o obj/libvpxenc.a ../../mynos-lib/lib/libmynos.a
	$(CC) obj/vencbench.o obj/venc.o obj/libvpxenc.a -o $@ -lm -lpthread $(LDFLAGS)
