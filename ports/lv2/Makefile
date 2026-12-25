# LV2 for MyNOS's Euterpe (doc/decisions/daw.md, LV2 plugins): lv2host,
# the process an LV2 plugin runs in (dynamic: loader.md's dlopen), with
# lilv, serd, sord, sratom and zix inside it (ISC; fetched into ext/ by
# ports/lv2/build.sh). make -C loader first.
TOP = ../..
include $(TOP)/mynos.mk
include $(TOP)/mynos-dynamic.mk
STRIP ?= strip
E = ext
INC = -I$(E)/lv2/include -I$(E)/zix/include -I$(E)/serd/include -I$(E)/sord/include \
      -I$(E)/sratom/include -I$(E)/lilv/include -I$(E)/zix/src -I$(E)/serd/src -I$(E)/sord/src -I$(E)/lilv/src
DEFS = -DZIX_STATIC -DSERD_STATIC -DSORD_STATIC -DSRATOM_STATIC -DLILV_STATIC \
       -DZIX_INTERNAL -DSERD_INTERNAL -DSORD_INTERNAL -DSRATOM_INTERNAL -DLILV_INTERNAL \
       -D_POSIX_C_SOURCE=200809L -D_DEFAULT_SOURCE -DHAVE_COPY_FILE_RANGE=0
CFLAGS_LV2 = $(DYN_CFLAGS) -std=gnu11 -w $(INC) $(DEFS)
SRC = $(wildcard $(E)/zix/src/*.c) $(wildcard $(E)/zix/src/posix/*.c) \
      $(filter-out %/serdi.c,$(wildcard $(E)/serd/src/*.c)) \
      $(E)/sord/src/sord.c $(E)/sord/src/syntax.c $(E)/sratom/src/sratom.c \
      $(wildcard $(E)/lilv/src/*.c)
OBJ = $(patsubst $(E)/%.c,obj/%.o,$(SRC))

all: lv2host

obj/%.o: $(E)/%.c
	@mkdir -p $(dir $@)
	$(DYN_CC) $(CFLAGS_LV2) -c $< -o $@

lv2host: host/lv2host.c ../clap/host/xwin.c $(OBJ) $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall $(INC) -DZIX_STATIC -DSERD_STATIC -DSORD_STATIC -DSRATOM_STATIC -DLILV_STATIC -c host/lv2host.c -o lv2host.o
	$(DYN_CC) $(DYN_CFLAGS) -Wall -c ../clap/host/xwin.c -o xwin.o
	$(DYN_CC) $(DYN_LDFLAGS) -Wl,--export-dynamic -Wl,-rpath,'$$ORIGIN' -o $@ $(DYN_START) lv2host.o xwin.o $(OBJ) $(DYN_END)
	$(STRIP) $@

clean:
	rm -rf obj *.o lv2host
