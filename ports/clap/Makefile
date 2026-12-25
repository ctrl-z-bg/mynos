# CLAP for MyNOS (doc/decisions/daw.md, Plugins): claphost, the process a
# plugin runs in for Euterpe (dynamic: loader.md's dlopen), and a test
# plugin of our own (mynos-test.clap: a gain, a tremolo). The headers:
# include/clap, CLAP 1.2.11 (MIT, free-audio/clap). make -C loader first.
TOP = ../..
include $(TOP)/mynos.mk
include $(TOP)/mynos-dynamic.mk
STRIP ?= strip
CFLAGS_CLAP = $(DYN_CFLAGS) -Wall -Iinclude

all: claphost mynos-test.clap

claphost: host/claphost.c host/xwin.c host/xwin.h $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(CFLAGS_CLAP) -c host/claphost.c -o claphost.o
	$(DYN_CC) $(CFLAGS_CLAP) -c host/xwin.c -o xwin.o
	$(DYN_CC) $(DYN_LDFLAGS) -Wl,--export-dynamic -o $@ $(DYN_START) claphost.o xwin.o -L$(TOP)/mynos-lib/lib $(DYN_END)
	$(STRIP) $@

mynos-test.clap: plugins/mynos-test.c $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(CFLAGS_CLAP) -c plugins/mynos-test.c -o mynos-test.o
	$(DYN_CC) $(DYN_SOFLAGS) -Wl,-soname,$@ -o $@ mynos-test.o $(DYN_LIBS)
	$(STRIP) $@

clean:
	rm -f *.o claphost *.clap
