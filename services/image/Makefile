# imaged: the picture service (JPEG, PNG, GIF, BMP with stb_image, ICO and CUR, SVG with
# NanoSVG, WebP with libwebp's decoder; doc/decisions/browser.md, M4), and picture, its decoding as a
# command for the host's tools (built with the host's cc: make picture).
# Built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

# libwebp 1.4.0's decoder (third_party/libwebp/README.mynos), unchanged:
# its sources built as its makefile.unix builds them (each SIMD file empty
# where the processor has not that unit; no threads)
WEBP = ../../third_party/libwebp
WEBP_SRC = $(wildcard $(WEBP)/src/dec/*.c $(WEBP)/src/dsp/*.c $(WEBP)/src/utils/*.c)
WEBP_OBJ = $(patsubst $(WEBP)/src/%.c,webp/%.o,$(WEBP_SRC))

all: imaged

webp/%.o: $(WEBP)/src/%.c $(wildcard $(WEBP)/src/*/*.h)
	@mkdir -p $(dir $@)
	$(CC) -O2 -w -I$(WEBP) -c $< -o $@

picture.o: picture.c picture.h ../../third_party/stb/stb_image.h ../../third_party/nanosvg/nanosvg.h \
	../../third_party/nanosvg/nanosvgrast.h $(WEBP)/src/webp/decode.h
	$(CC) $(CFLAGS) -I$(WEBP) -Wno-unused-function -c picture.c -o $@

imaged: imaged.c picture.o $(WEBP_OBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -c imaged.c -o imaged.o
	$(CC) imaged.o picture.o $(WEBP_OBJ) -o $@ -lm $(LDFLAGS)

# the host's: for ariadne/tests/render.ml
picture: picture_tool.c picture.c picture.h $(WEBP_SRC)
	cc -O2 -Wall -Wno-unused-function -I$(WEBP) -o $@ picture_tool.c picture.c $(WEBP_SRC) -lm

clean:
	rm -rf *.o webp imaged picture
