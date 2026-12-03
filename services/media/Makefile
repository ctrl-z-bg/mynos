# mediad: the media service (doc/decisions/media.md): MP3 (minimp3), Vorbis
# (libvorbis), Opus (libopus), FLAC (dr_flac), AAC (FAAD2), WAV; Ogg
# (libogg), WebM and MP4 (its own readers); VP8 and VP9 video (libvpx,
# V1), AV1 (dav1d), H.264 (openh264's decoder, C++: cxxrt.cpp). And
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
	-I$(TP)/openh264/codec/api/wels

# the libraries, unchanged, each built as its own build does, in plain C
# (media.md, choice 2): libogg 1.3.6, libvorbis 1.3.7's decoder,
# libopus 1.6.1 (float, as its Makefile.unix), FAAD2 2.11.4 (as its
# CMakeLists.txt). Warnings are theirs: not shown.
OGG_SRC = $(TP)/libogg/src/bitwise.c $(TP)/libogg/src/framing.c
VORBIS_SRC = $(addprefix $(TP)/libvorbis/lib/, mdct.c smallft.c block.c envelope.c window.c lsp.c \
	lpc.c analysis.c synthesis.c psy.c info.c floor1.c floor0.c res0.c mapping0.c registry.c \
	codebook.c sharedbook.c lookup.c bitrate.c)
include $(TP)/opus/celt_sources.mk $(TP)/opus/silk_sources.mk $(TP)/opus/opus_sources.mk
OPUS_SRC = $(addprefix $(TP)/opus/, $(CELT_SOURCES) $(SILK_SOURCES) $(SILK_SOURCES_FLOAT) \
	$(OPUS_SOURCES) $(OPUS_SOURCES_FLOAT))
FAAD_SRC = $(wildcard $(TP)/faad2/libfaad/*.c)
# libvpx 1.17.0's VP8 and VP9 decoders, their plain C code (generic-gnu:
# third_party/libvpx/sources.txt, its configure's list)
VPX_SRC = $(addprefix $(TP)/libvpx/, $(shell cat $(TP)/libvpx/sources.txt))
# dav1d 1.5.5's AV1 decoder, its plain C code, 8-bit (its *_tmpl.c with
# BITDEPTH 8; third_party/dav1d/README.mynos)
DAV1D_SRC = $(wildcard $(TP)/dav1d/src/*.c)
# openh264 2.7.0's decoder (H.264), C++ compiled without a C++ library
# (the dev images' MYNOS_GXX through musl-gcc, musl's headers: cxxrt.cpp
# gives its new and delete); its plain C++, no assembly
H264_SRC = $(wildcard $(TP)/openh264/codec/common/src/*.cpp) $(wildcard $(TP)/openh264/codec/decoder/core/src/*.cpp) \
	$(TP)/openh264/codec/decoder/plus/src/welsDecoderExt.cpp
CXX_MYNOS = REALGCC=$(MYNOS_GXX) $(CC)
CXX_HOST = c++
CXXFLAGS = -nostdinc++ -fno-exceptions -fno-rtti -fno-threadsafe-statics

LIB_SRC = $(OGG_SRC) $(VORBIS_SRC) $(OPUS_SRC) $(VPX_SRC) $(DAV1D_SRC)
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
HEADERS = media.h webaudio.h

all: mediad obj/mediatool obj/watest obj/vtest

# the libraries' objects, in obj/ for MyNOS and host/ for mediatool
# ($(1): the directory, $(2): the compiler, $(3): the C++ compiler)
define LIBRARIES
$(1)/libogg/%.o: $(TP)/libogg/%.c
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(OGG_FLAGS) -c $$< -o $$@
$(1)/libvorbis/%.o: $(TP)/libvorbis/%.c
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(VORBIS_FLAGS) -c $$< -o $$@
$(1)/opus/%.o: $(TP)/opus/%.c
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(OPUS_FLAGS) -c $$< -o $$@
$(1)/faad2/%.o: $(TP)/faad2/%.c
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(FAAD_FLAGS) -c $$< -o $$@
$(1)/libvpx/%.o: $(TP)/libvpx/%.c
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(VPX_FLAGS) -c $$< -o $$@
$(1)/dav1d/src/%_tmpl.o: $(TP)/dav1d/src/%_tmpl.c
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(DAV1D_FLAGS) -DBITDEPTH=8 -c $$< -o $$@
$(1)/dav1d/%.o: $(TP)/dav1d/%.c
	@mkdir -p $$(dir $$@)
	$(2) $(LIBFLAGS) $(DAV1D_FLAGS) -c $$< -o $$@
$(1)/openh264/%.o: $(TP)/openh264/%.cpp
	@mkdir -p $$(dir $$@)
	$(3) $(LIBFLAGS) $(H264_FLAGS) -c $$< -o $$@
$(1)/cxxrt.o: cxxrt.cpp
	@mkdir -p $(1)
	$(3) -O2 -Wall $(CXXFLAGS) -c $$< -o $$@
$(1)/libdecoders.a: $(patsubst $(TP)/%.c,$(1)/%.o,$(LIB_SRC)) $(patsubst $(TP)/%.cpp,$(1)/%.o,$(LIB_CXX_SRC)) \
	$(if $(LIB_CXX_SRC),$(1)/cxxrt.o)
	rm -f $$@
	$(AR) rcs $$@ $$^
$(1)/decoders.o: decoders.c
	@mkdir -p $(1)
	$(2) $(LIBFLAGS) $(INCLUDES) -c $$< -o $$@
$(1)/%.o: %.c $(HEADERS)
	@mkdir -p $(1)
	$(2) $(CFLAGS) $(INCLUDES) -c $$< -o $$@
endef
$(eval $(call LIBRARIES,obj,$(CC),$(CXX_MYNOS)))
$(eval $(call LIBRARIES,host,cc,$(CXX_HOST)))

# (and the Web Audio API's graph: webaudio.c, webaudio/1)
mediad: obj/mediad.o obj/webaudio.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a ../../mynos-lib/lib/libmynos.a
	$(CC) obj/mediad.o obj/webaudio.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a -o $@ -lm $(LDFLAGS)

# a media decoded to a WAV file, as mediad decodes it: MyNOS's, the host's
obj/mediatool: obj/mediatool.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a ../../mynos-lib/lib/libmynos.a
	$(CC) obj/mediatool.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a -o $@ -lm $(LDFLAGS)
mediatool: host/mediatool.o $(addprefix host/,$(MEDIA_OBJ)) host/libdecoders.a
	cc $^ -o $@ -lm

# a video played by mediad, its pictures in step with its sound (vtest.c:
# MyNOS's, lane g)
obj/vtest: obj/vtest.o ../../mynos-lib/lib/libmynos.a
	$(CC) obj/vtest.o -o $@ $(LDFLAGS)

# webaudio.c's graphs checked (watest.c): MyNOS's (lane g), the host's
obj/watest: obj/watest.o obj/webaudio.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a ../../mynos-lib/lib/libmynos.a
	$(CC) obj/watest.o obj/webaudio.o $(addprefix obj/,$(MEDIA_OBJ)) obj/libdecoders.a -o $@ -lm $(LDFLAGS)
watest: host/watest.o host/webaudio.o $(addprefix host/,$(MEDIA_OBJ)) host/libdecoders.a
	cc $^ -o $@ -lm -lpthread

clean:
	rm -rf obj host mediad mediatool watest
