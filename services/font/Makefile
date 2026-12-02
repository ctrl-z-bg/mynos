# fontd: the font service (doc/decisions/fontd.md): stb_truetype, zlib 1.3.1 and
# Brotli 1.1.0's decoder, vendored in third_party, unchanged. Built by
# tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
Z = ../../third_party/zlib
B = ../../third_party/brotli/c
CFLAGS = -Wall -O2 -I../../mynos-lib/include -I$(Z) -I$(B)/include -I../../third_party/stb
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

ZSRC = adler32.c compress.c crc32.c deflate.c inffast.c inflate.c inftrees.c trees.c uncompr.c zutil.c
BSRC = common/constants.c common/context.c common/dictionary.c common/platform.c common/shared_dictionary.c \
	common/transform.c dec/bit_reader.c dec/decode.c dec/huffman.c dec/state.c
ZOBJ = $(addprefix z-,$(ZSRC:.c=.o))
BOBJ = $(addprefix b-,$(subst /,-,$(BSRC:.c=.o)))

all: fontd

z-%.o: $(Z)/%.c
	$(CC) -O2 -w -I$(Z) -c $< -o $@
b-common-%.o: $(B)/common/%.c
	$(CC) -O2 -w -I$(B)/include -c $< -o $@
b-dec-%.o: $(B)/dec/%.c
	$(CC) -O2 -w -I$(B)/include -c $< -o $@

fontd: fontd.c $(ZOBJ) $(BOBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -Wno-unused-function -c fontd.c -o fontd.o
	$(CC) fontd.o $(ZOBJ) $(BOBJ) -o $@ -lm $(LDFLAGS)

clean:
	rm -f *.o fontd
