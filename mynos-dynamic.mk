# Dynamic programs (doc/decisions/loader.md): position-independent, linked
# to libc.mynos.2.so, started by /lib/ld-mynos. Included after mynos.mk by a
# Makefile that sets TOP, the tree's root; the libraries are loader's (make
# -C loader first).
#   $(DYN_CC) $(DYN_CFLAGS) -c x.c
#   $(DYN_CC) $(DYN_LDFLAGS) -o x $(DYN_START) x.o LIBRARIES $(DYN_END)
#   $(DYN_CC) $(DYN_SOFLAGS) -Wl,-soname,liby.so -o liby.so y.o $(DYN_LIBS)
DYN    = $(TOP)/loader/out
DYN_CC := $(shell sh $(TOP)/loader/cc.sh)
DYN_CFLAGS = -O2 -fPIC -nostdinc -isystem $(DYN)/include \
	-isystem $(shell $(DYN_CC) -print-file-name=include) -I$(TOP)/mynos-lib/include
DYN_LINK    = -nostdlib -Wl,--build-id=none -Wl,-z,max-page-size=4096 -Wl,--hash-style=gnu
DYN_LDFLAGS = -pie $(DYN_LINK) -Wl,--dynamic-linker=/lib/libc.mynos.2.so
DYN_SOFLAGS = -shared $(DYN_LINK)
DYN_LIBS    = $(DYN)/libc.mynos.2.so $(shell $(DYN_CC) -print-libgcc-file-name)
DYN_START   = $(DYN)/Scrt1.o $(DYN)/crti.o
DYN_END     = $(DYN_LIBS) $(DYN)/crtn.o
