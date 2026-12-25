# xlibs' test: xltest, a dynamic MyNOS program (mynos-dynamic.mk) on X's
# shared libraries; XL: their headers and libraries (build/xlibs-ARCH/deps).
# (at the link, the libraries' own: theirs beside them, and their libc.so,
# which on MyNOS is the libc running: libc.mynos.2.so)
TOP = ../../..
include $(TOP)/mynos.mk
include $(TOP)/mynos-dynamic.mk
XL ?= xlibs-deps
# (at run time: their package's folder, named in the program; MyNOS's loader
# takes no LD_LIBRARY_PATH: loader.md)
XLINK = -Wl,-rpath-link,$(XL)/lib -Wl,-rpath-link,ldlink -Wl,-rpath,/usr/local/pkg/xlibs/lib
xltest: xltest.c ldlink/libc.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall -I$(XL)/include -c xltest.c -o xltest.o
	$(DYN_CC) $(DYN_LDFLAGS) $(XLINK) -o $@ $(DYN_START) xltest.o $(XL)/lib/libcairo.so $(XL)/lib/libX11.so $(DYN_END)
ldlink/libc.so:
	mkdir -p ldlink && ln -sf $(abspath $(DYN))/libc.mynos.2.so ldlink/libc.so
clean:
	rm -rf xltest xltest.o ldlink
