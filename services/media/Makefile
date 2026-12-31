# mediad: the media service (doc/decisions/media.md): MP3 (minimp3), Vorbis
# (libvorbis), Opus (libopus), FLAC (dr_flac), AAC (FAAD2), WAV; Ogg
# (libogg), WebM and MP4 (its own readers); VP8 and VP9 video (libvpx,
# V1), AV1 (dav1d), H.264 (openh264's decoder, C++: cxxrt.cpp); MP3
# encoded (LAME). And
# mediatool, the same
# decoding as a command: for the host's tools and tests (built with the
# host's cc: make mediatool), and for MyNOS's tests (obj/mediatool, which
# decodes on each architecture, sound card or not). Built by
# tools/build-all.sh.
#
# MEDIA_PATENTED=0 leaves out the decoders of formats under patents in
# some countries (AAC and H.264; media.md, choice 9).

include ../../mynos.mk
CC = $(MYNOS_CC)
AR ?= ar
TP = ../../third_party
MEDIA_PATENTED ?= 1

CFLAGS = -Wall -O2 -I../../mynos-lib/include -DMEDIA_PATENTED=$(MEDIA_PATENTED)
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)
INCLUDES = -I$(TP)/minimp3 -I$(TP)/dr_flac -Iconfig -I$(TP)/libogg/include -I$(TP)/libvorbis/include \
	-I$(TP)/opus/include -I$(TP)/faad2/include -I$(TP)/libvpx -I$(TP)/libvpx/config -I$(TP)/dav1d/include \
	-I$(TP)/openh264/codec/api/wels -I$(TP)/lame/include

# the libraries, unchanged, each built as its own build does, in plain C
# (media.md, choice 2): libogg 1.3.6, libvorbis 1.3.7 (its decoder, and
# its encoder for encode's Vorbis: vorbisenc.c, mynos-dchy.66),
# libopus 1.6.1 (float, as its Makefile.unix), FAAD2 2.11.4 (as its
# CMakeLists.txt). Warnings are theirs: not shown.
OGG_SRC = $(TP)/libogg/src/bitwise.c $(TP)/libogg/src/framing.c
VORBIS_SRC = $(addprefix $(TP)/libvorbis/lib/, mdct.c smallft.c block.c envelope.c window.c lsp.c \
	lpc.c analysis.c synthesis.c psy.c info.c floor1.c floor0.c res0.c mapping0.c registry.c \
	codebook.c sharedbook.c lookup.c bitrate.c vorbisenc.c)
include $(TP)/opus/celt_sources.mk $(TP)/opus/silk_sources.mk $(TP)/opus/opus_sources.mk
OPUS_SRC = $(addprefix $(TP)/opus/, $(CELT_SOURCES) $(SILK_SOURCES) $(SILK_SOURCES_FLOAT) \
	$(OPUS_SOURCES) $(OPUS_SOURCES_FLOAT))
FAAD_SRC = $(wildcard $(TP)/faad2/libfaad/*.c)
# libvpx 1.17.0's VP8 and VP9 decoders: their plain C code (generic-gnu:
# third_party/libvpx/sources.txt, its configure's list), or on the x86-64
# with their SIMD (x86_64-linux-gcc: sources-x86_64.txt, asm-x86_64.txt,
# config/x86_64; SSE2 to AVX-512, chosen at run time: the owner's V3)
VPX_SRC = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/sources.txt))
VPX_SRC_X86_64 = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/sources-x86_64.txt))
VPX_ASM_X86_64 = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/asm-x86_64.txt))
# (x86-32: x86-linux-gcc, the same choice at run time: sources-x86.txt,
# asm-x86.txt, config/x86; AArch64: arm64-linux-gcc, NEON, no run-time
# detection: sources-arm64.txt, config/arm64)
VPX_SRC_X86 = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/sources-x86.txt))
VPX_ASM_X86 = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/asm-x86.txt))
VPX_SRC_ARM64 = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/sources-arm64.txt))
# dav1d 1.5.5's AV1 decoder, 8-bit (its *_tmpl.c with BITDEPTH 8;
# third_party/dav1d/README.mynos): its C code, and on the x86 its
# assembly (SSE, AVX2, AVX-512 on the x86-64, chosen at run time: the
# owner's V3)
DAV1D_SRC = $(wildcard $(TP)/dav1d/src/*.c)
DAV1D_X86_ASM = $(filter-out %/filmgrain_common.asm,$(wildcard $(TP)/dav1d/src/x86/*.asm))
# (and AArch64's NEON: its arm/64 assembly, 8-bit, not its include files)
DAV1D_A64_ASM = $(filter-out %/util.S %_tmpl.S,$(wildcard $(TP)/dav1d/src/arm/64/*.S))
# (each build directory's architecture, from its compiler: obj/ MyNOS's,
# host/ the host's)
ARCH_obj := $(shell $(CC) -dumpmachine 2>/dev/null | cut -d- -f1)
ARCH_host := $(shell cc -dumpmachine 2>/dev/null | cut -d- -f1)
# a build directory's ($(1)) kind of architecture: x86_64, x86 (32 bits),
# aarch64 or plain (C only)
ARCH_KIND = $(if $(filter x86_64,$(ARCH_$(1))),x86_64,$(if $(filter i386 i486 i586 i686,$(ARCH_$(1))),x86,$(if $(filter aarch64,$(ARCH_$(1))),aarch64,plain)))
# its own objects
ARCH_OBJ = $(call ARCH_OBJ_$(call ARCH_KIND,$(1)),$(1))
ARCH_OBJ_x86_64 = $(patsubst $(TP)/%.asm,$(1)/%.o,$(DAV1D_X86_ASM)) $(1)/dav1d/src/x86/cpu.o \
	$(patsubst $(TP)/%.c,$(1)/%.o,$(VPX_SRC_X86_64)) $(patsubst $(TP)/%.asm,$(1)/%.asm.o,$(VPX_ASM_X86_64))
ARCH_OBJ_x86 = $(patsubst $(TP)/%.asm,$(1)/%.o,$(DAV1D_X86_ASM)) $(1)/dav1d/src/x86/cpu.o \
	$(patsubst $(TP)/%.c,$(1)/%.o,$(VPX_SRC_X86)) $(patsubst $(TP)/%.asm,$(1)/%.asm.o,$(VPX_ASM_X86))
ARCH_OBJ_aarch64 = $(patsubst $(TP)/%.S,$(1)/%.o,$(DAV1D_A64_ASM)) $(1)/dav1d/src/arm/cpu.o \
	$(patsubst $(TP)/%.c,$(1)/%.o,$(VPX_SRC_ARM64))
ARCH_OBJ_plain = $(patsubst $(TP)/%.c,$(1)/%.o,$(VPX_SRC))
ARCH_FLAGS = $(if $(filter-out plain,$(call ARCH_KIND,$(1))),-DDAV1D_ASM)
# nasm's: the object format; dav1d's config.asm; libvpx's configuration
NASM_FMT = $(if $(filter x86_64,$(call ARCH_KIND,$(1))),-f elf64,-f elf32)
DAV1D_ASM_CONF = $(if $(filter x86_64,$(call ARCH_KIND,$(1))),$(TP)/dav1d/x86_64/,$(TP)/dav1d/x86_32/)
VPX_CONF_DIR = $(TP)/libvpx/config/$(patsubst aarch64,arm64,$(call ARCH_KIND,$(1)))
VPX_CONF = $(if $(filter-out plain,$(call ARCH_KIND,$(1))),-I$(call VPX_CONF_DIR,$(1)))
# openh264 2.7.0's x86 assembly (its codec/common/x86 and decoder/core/x86,
# as its Makefile builds them: -DX86_ASM -DHAVE_AVX2, and -DX86_32_ASM on
# 32 bits, chosen at run time), its arm64 assembly (-DHAVE_NEON_AARCH64)
H264_ASM_X86 = $(filter-out %/asm_inc.asm,$(wildcard $(TP)/openh264/codec/common/x86/*.asm)) \
	$(wildcard $(TP)/openh264/codec/decoder/core/x86/*.asm)
H264_ASM_ARM64 = $(wildcard $(TP)/openh264/codec/common/arm64/*_neon.S) $(wildcard $(TP)/openh264/codec/decoder/core/arm64/*_neon.S)
H264_ARCH_OBJ = $(call H264_OBJ_$(call ARCH_KIND,$(1)),$(1))
H264_OBJ_x86_64 = $(patsubst $(TP)/%.asm,$(1)/%.asm.o,$(H264_ASM_X86))
H264_OBJ_x86 = $(patsubst $(TP)/%.asm,$(1)/%.asm.o,$(H264_ASM_X86))
H264_OBJ_aarch64 = $(patsubst $(TP)/%.S,$(1)/%.o,$(H264_ASM_ARM64))
H264_ARCH_FLAGS = $(H264_FLAGS_$(call ARCH_KIND,$(1)))
H264_FLAGS_x86_64 = -DX86_ASM -DHAVE_AVX2
H264_FLAGS_x86 = -DX86_ASM -DX86_32_ASM -DHAVE_AVX2
H264_FLAGS_aarch64 = -DHAVE_NEON_AARCH64
H264_NASM = $(if $(filter x86_64,$(call ARCH_KIND,$(1))),-DUNIX64,-DX86_32) -DHAVE_AVX2
# openh264 2.7.0's decoder (H.264), C++ compiled without a C++ library
# (the dev images' MYNOS_GXX through musl-gcc, musl's headers: cxxrt.cpp
# gives its new and delete); its plain C++, no assembly
H264_SRC = $(wildcard $(TP)/openh264/codec/common/src/*.cpp) $(wildcard $(TP)/openh264/codec/decoder/core/src/*.cpp) \
	$(TP)/openh264/codec/decoder/plus/src/welsDecoderExt.cpp
# LAME 4.1's libmp3lame (encode.c; without its decoder), with its vector
# routines, chosen at run time: SSE2, AVX2 and AVX-512 on the x86, NEON on
# AArch64
LAME_SRC = $(wildcard $(TP)/lame/libmp3lame/*.c)
LAME_VEC_x86 = $(filter-out %/neon_choose_table.c,$(wildcard $(TP)/lame/libmp3lame/vector/*.c))
LAME_VEC_x86_64 = $(LAME_VEC_x86)
LAME_VEC_aarch64 = $(TP)/lame/libmp3lame/vector/neon_choose_table.c
LAME_OBJ = $(patsubst $(TP)/%.c,$(1)/%.o,$(LAME_SRC) $(LAME_VEC_$(call ARCH_KIND,$(1))))
LAME_DEFS_x86 = -DHAVE_SSE2_INTRINSICS -DHAVE_AVX2_INTRINSICS -DHAVE_AVX512_INTRINSICS
LAME_DEFS_x86_64 = $(LAME_DEFS_x86)
LAME_DEFS_aarch64 = -DHAVE_NEON_INTRINSICS
LAME_FLAGS = -DHAVE_CONFIG_H -Iconfig/lame -I$(TP)/lame/include -I$(TP)/lame/libmp3lame

CXX_MYNOS = REALGCC=$(MYNOS_GXX) $(CC)
CXX_HOST = c++
CXXFLAGS = -nostdinc++ -fno-exceptions -fno-rtti -fno-threadsafe-statics

LIB_SRC = $(OGG_SRC) $(VORBIS_SRC) $(OPUS_SRC) $(DAV1D_SRC)
ifneq ($(MEDIA_PATENTED),0)
LIB_SRC += $(FAAD_SRC)
LIB_CXX_SRC = $(H264_SRC)
endif

LIBFLAGS = -O2 -w
OGG_FLAGS = -Iconfig -I$(TP)/libogg/include
VORBIS_FLAGS = $(OGG_FLAGS) -I$(TP)/libvorbis/include -I$(TP)/libvorbis/lib
OPUS_FLAGS = -DOPUS_BUILD -DUSE_ALLOCA -DHAVE_LRINTF -DHAVE_LRINT -I$(TP)/opus/include \
	-I$(TP)/opus/celt -I$(TP)/opus/silk -I$(TP)/opus/silk/float
VPX_FLAGS = -DNDEBUG -std=gnu11 -I$(TP)/libvpx -I$(TP)/libvpx/config
DAV1D_FLAGS = -DNDEBUG -std=gnu11 -D_GNU_SOURCE -I$(TP)/dav1d -I$(TP)/dav1d/include
H264_FLAGS = -DNDEBUG $(CXXFLAGS) -I$(TP)/openh264/codec/api/wels -I$(TP)/openh264/codec/common/inc \
	-I$(TP)/openh264/codec/decoder/core/inc -I$(TP)/openh264/codec/decoder/plus/inc
FAAD_FLAGS = -DHAVE_INTTYPES_H=1 -DHAVE_MEMCPY=1 -DHAVE_STRING_H=1 -DHAVE_STRINGS_H=1 \
	-DHAVE_SYS_STAT_H=1 -DHAVE_SYS_TYPES_H=1 -DPACKAGE_VERSION=\"2.11.4\" -DAPPLY_DRC \
	-DHAVE_LRINTF=1 -ffloat-store -I$(TP)/faad2/libfaad -I$(TP)/faad2/include

MEDIA_OBJ = media.o codec.o raw.o ogg.o mkv.o mp4.o mse.o decoders.o vcodec.o
HEADERS = media.h farsound.h webaudio.h camera.h encode.h flacenc.h opusenc.h oggvorbis.h decode1.h h264parse.h ../rtc/rtc_ring.h ../rtc/rtc_vring.h ../../mynos-lib/include/mynos_camera.h

all: mediad obj/mediatool obj/watest obj/vtest obj/vdectest

# the libraries' objects, in obj/ for MyNOS and host/ for mediatool (each
# depending on this Makefile too: its flags and lists made them)
# ($(1): the directory, $(2): the compiler, $(3): the C++ compiler)
define LIBRARIES
$(1)/libogg/%.o: $(TP)/libogg/%.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(OGG_FLAGS) -c $$< -o $$@
$(1)/libvorbis/%.o: $(TP)/libvorbis/%.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(VORBIS_FLAGS) -c $$< -o $$@
$(1)/opus/%.o: $(TP)/opus/%.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(OPUS_FLAGS) -c $$< -o $$@
$(1)/faad2/%.o: $(TP)/faad2/%.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(FAAD_FLAGS) -c $$< -o $$@
$(1)/libvpx/%.o: $(TP)/libvpx/%.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(call VPX_CONF,$(1)) $(VPX_FLAGS) -c $$< -o $$@
$(1)/libvpx/%_mmx.o: $(TP)/libvpx/%_mmx.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(call VPX_CONF,$(1)) $(VPX_FLAGS) -mmmx -c $$< -o $$@
$(1)/libvpx/%_sse2.o: $(TP)/libvpx/%_sse2.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(call VPX_CONF,$(1)) $(VPX_FLAGS) -msse2 -c $$< -o $$@
$(1)/libvpx/%_ssse3.o: $(TP)/libvpx/%_ssse3.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(call VPX_CONF,$(1)) $(VPX_FLAGS) -mssse3 -c $$< -o $$@
$(1)/libvpx/%_avx2.o: $(TP)/libvpx/%_avx2.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(call VPX_CONF,$(1)) $(VPX_FLAGS) -mavx2 -c $$< -o $$@
$(1)/libvpx/%.asm.o: $(TP)/libvpx/%.asm Makefile
	@mkdir -p $$(dir $$@)
	nasm $(call NASM_FMT,$(1)) -I$(TP)/libvpx/ -I$(call VPX_CONF_DIR,$(1))/ $$< -o $$@
$(1)/dav1d/src/%_tmpl.o: $(TP)/dav1d/src/%_tmpl.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(DAV1D_FLAGS) $(call ARCH_FLAGS,$(1)) -DBITDEPTH=8 -c $$< -o $$@
$(1)/dav1d/src/arm/64/%.o: $(TP)/dav1d/src/arm/64/%.S Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(DAV1D_FLAGS) -DDAV1D_ASM -I$(TP)/dav1d/src -c $$< -o $$@
$(1)/dav1d/src/x86/%.o: $(TP)/dav1d/src/x86/%.asm Makefile
	@mkdir -p $$(dir $$@)
	nasm $(call NASM_FMT,$(1)) -I$(TP)/dav1d/src/ -I$(call DAV1D_ASM_CONF,$(1)) $$< -o $$@
$(1)/dav1d/%.o: $(TP)/dav1d/%.c Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(DAV1D_FLAGS) $(call ARCH_FLAGS,$(1)) -c $$< -o $$@
$(1)/openh264/%.o: $(TP)/openh264/%.cpp Makefile
	@mkdir -p $$(dir $$@)
	$(3) $(LIBFLAGS) $(H264_FLAGS) $(call H264_ARCH_FLAGS,$(1)) -c $$< -o $$@
$(1)/openh264/%.o: $(TP)/openh264/%.S Makefile
	@mkdir -p $$(dir $$@)
	$(2) -DHAVE_NEON_AARCH64 -I$(TP)/openh264/codec/common/arm64/ -c $$< -o $$@
$(1)/openh264/%.asm.o: $(TP)/openh264/%.asm Makefile
	@mkdir -p $$(dir $$@)
	nasm $(call NASM_FMT,$(1)) $(call H264_NASM,$(1)) -I$(TP)/openh264/codec/common/x86/ $$< -o $$@
$(1)/lame/%.o: $(TP)/lame/%.c config/lame/config.h Makefile
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(LAME_DEFS_$(call ARCH_KIND,$(1))) $(LAME_FLAGS) -c $$< -o $$@
$(1)/liblame.a: $(call LAME_OBJ,$(1))
	$(AR) rcs $$@ $$^
$(1)/cxxrt.o: cxxrt.cpp Makefile
	@mkdir -p $(1)
	$(3) -O2 -Wall $(CXXFLAGS) -c $$< -o $$@
$(1)/libdecoders.a: $(patsubst $(TP)/%.c,$(1)/%.o,$(LIB_SRC)) $(patsubst $(TP)/%.cpp,$(1)/%.o,$(LIB_CXX_SRC)) $(call ARCH_OBJ,$(1)) \
	$(if $(LIB_CXX_SRC),$(call H264_ARCH_OBJ,$(1))) \
	$(if $(LIB_CXX_SRC),$(1)/cxxrt.o)
	rm -f $$@
	$(AR) rcs $$@ $$^
$(1)/decoders.o: decoders.c Makefile
	@mkdir -p $(1)
	$(2) $(LIBFLAGS) $(INCLUDES) -c $$< -o $$@
$(1)/%.o: %.c $(HEADERS) Makefile
	@mkdir -p $(1)
	$(2) $(CFLAGS) $(if $(filter obj,$(1)),-DMEDIA_MYNOS) $(INCLUDES) -c $$< -o $$@
endef
$(eval $(call LIBRARIES,obj,$(CC),$(CXX_MYNOS)))
$(eval $(call LIBRARIES,host,cc,$(CXX_HOST)))

# (and the Web Audio API's graph: webaudio.c, webaudio/1)
# (and the camera: camera.c, camera/1's client)
# (and the encoder: encode.c, LAME)
# (and FLAC's and Opus's: flacenc.c, opusenc.c, mynos-dchy.65)
mediad: obj/mediad.o obj/farsound.o obj/webaudio.o obj/camera.o obj/encode.o obj/flacenc.o obj/opusenc.o obj/oggvorbis.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a obj/liblame.a ../../mynos-lib/lib/libmynos.a
	$(CC) obj/mediad.o obj/farsound.o obj/webaudio.o obj/camera.o obj/encode.o obj/flacenc.o obj/opusenc.o obj/oggvorbis.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a obj/liblame.a -o $@ -lm $(LDFLAGS)

# FLAC and Opus encoded on the host, then decoded by mediad's own decoders
# (enctest.c: the encoders' check, mynos-dchy.65)
enctest: host/enctest.o host/flacenc.o host/opusenc.o host/oggvorbis.o host/libdecoders.a
	cc $^ -o $@ -lm

# a media decoded to a WAV file, as mediad decodes it: MyNOS's, the host's
obj/mediatool: obj/mediatool.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a ../../mynos-lib/lib/libmynos.a
	$(CC) obj/mediatool.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a -o $@ -lm $(LDFLAGS)
mediatool: host/mediatool.o $(addprefix host/,$(MEDIA_OBJ)) host/libdecoders.a
	cc $^ -o $@ -lm

# a video played by mediad, its pictures in step with its sound (vtest.c:
# MyNOS's, lane g)
obj/vtest: obj/vtest.o ../../mynos-lib/lib/libmynos.a
	$(CC) obj/vtest.o -o $@ $(LDFLAGS)

# a decode/1 service for the tests (vdectest.c, decode1srv.c: mediad's
# own openh264 behind the protocol; lane g, mynos-rawl)
obj/vdectest: obj/vdectest.o obj/decode1srv.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a ../../mynos-lib/lib/libmynos.a
	$(CC) obj/vdectest.o obj/decode1srv.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a -o $@ -lm $(LDFLAGS)

# the H.264 parser for stateless hardware decoders (h264parse.c, gpud's
# UVD), checked on the host against FFmpeg: tests/media/h264parse-check.py
h264parse-test: h264parse_test.c h264parse.c h264parse.h
	cc -O2 -Wall -Wextra -o $@ h264parse_test.c h264parse.c

# webaudio.c's graphs checked (watest.c): MyNOS's (lane g), the host's
obj/watest: obj/watest.o obj/webaudio.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a ../../mynos-lib/lib/libmynos.a
	$(CC) obj/watest.o obj/webaudio.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a -o $@ -lm $(LDFLAGS)
watest: host/watest.o host/webaudio.o $(addprefix host/,$(MEDIA_OBJ)) host/libdecoders.a
	cc $^ -o $@ -lm -lpthread

clean:
	rm -rf obj host mediad mediatool watest h264parse-test
