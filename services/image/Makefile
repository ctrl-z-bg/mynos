# imaged: the picture service (JPEG, PNG, GIF, BMP with stb_image, ICO and CUR, SVG with
# NanoSVG, WebP with libwebp's decoder; PNG and JPEG encoded with stb_image_write;
# doc/decisions/browser.md, M4), and picture, its decoding as a command for the host's
# tools (built with the host's cc: make picture).
# Built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

# libwebp 1.4.0's decoder (third_party/libwebp/README.mynos), unchanged:
# its sources built as its makefile.unix builds them (no threads). Its
# SIMD (mynos-gyzz.19): NEON on AArch64 (always there); on x86 (i386,
# x86-64) its SSE2 and SSE4.1 files built for those units, chosen at run
# time by its own VP8GetCPUInfo (WEBP_HAVE_*): measured bit-exact with
# its C, 31 pictures lossy, lossless, with alpha; i386 1.6 times faster
WEBP = ../../third_party/libwebp
WEBP_SRC = $(wildcard $(WEBP)/src/dec/*.c $(WEBP)/src/dsp/*.c $(WEBP)/src/utils/*.c)
WEBP_OBJ = $(patsubst $(WEBP)/src/%.c,webp/%.o,$(WEBP_SRC))
MACHINE := $(shell $(CC) -dumpmachine)
ifneq ($(filter x86_64-% i386-% i486-% i586-% i686-%,$(MACHINE)),)
WEBP_X86 = -DWEBP_HAVE_SSE2 -DWEBP_HAVE_SSE41
webp/dsp/%_sse2.o: WEBP_X86 += -msse2
webp/dsp/%_sse41.o: WEBP_X86 += -msse4.1
endif
# stb_image's JPEG with SSE2 on i386 (jpeg_sse2.c), used where the
# processor has it; x86-64's SSE2 and AArch64's NEON are picture.c's own
ifneq ($(filter i386-% i486-% i586-% i686-%,$(MACHINE)),)
JPEG_OBJ = jpeg_sse2.o
endif

all: imaged

webp/%.o: $(WEBP)/src/%.c $(wildcard $(WEBP)/src/*/*.h)
	@mkdir -p $(dir $@)
	$(CC) -O2 -w $(WEBP_X86) -I$(WEBP) -c $< -o $@

picture.o: picture.c picture.h ../../third_party/stb/stb_image.h ../../third_party/nanosvg/nanosvg.h \
	../../third_party/nanosvg/nanosvgrast.h $(WEBP)/src/webp/decode.h
	$(CC) $(CFLAGS) -I$(WEBP) -Wno-unused-function -c picture.c -o $@

jpeg_sse2.o: jpeg_sse2.c ../../third_party/stb/stb_image.h Makefile
	$(CC) $(CFLAGS) -msse2 -Wno-unused-function -c jpeg_sse2.c -o $@

# stb_image_write (third_party/stb), for PNG and JPEG (mynos-hhmr.3)
encode.o: encode.c encode.h ../../third_party/stb/stb_image_write.h
	$(CC) $(CFLAGS) -Wno-unused-function -c encode.c -o $@

imaged: imaged.c picture.o encode.o $(WEBP_OBJ) $(JPEG_OBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c imaged.c -o imaged.o
	$(CC) imaged.o picture.o encode.o $(WEBP_OBJ) $(JPEG_OBJ) -o $@ -lm $(LDFLAGS)

# the host's: for ariadne/tests/render.ml
picture: picture_tool.c picture.c picture.h $(WEBP_SRC)
	cc -O2 -Wall -Wno-unused-function -DPICTURE_TOOL -I$(WEBP) -o $@ picture_tool.c picture.c $(WEBP_SRC) -lm

clean:
	rm -rf *.o webp imaged picture
