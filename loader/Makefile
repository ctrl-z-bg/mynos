# The dynamic loader (doc/decisions/loader.md): ld-mynos, static, and the
# shared libc, out/libc.mynos.2.so
include ../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../mynos-lib/include
STRIP ?= strip
SO = out/libc.mynos.2.so

all: ld-mynos $(SO)

ld-mynos: ld-mynos.o ../mynos-lib/lib/libmynos.a
	$(CC) ld-mynos.o -o $@ -L../mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)
	$(STRIP) $@

$(SO): build-libc.sh musl-ldso-tls.c $(wildcard ../mynos-lib/src/*.[ch] ../mynos-lib/include/*.h)
	sh build-libc.sh out ../third_party/musl/musl-1.2.5.tar.gz

clean:
	rm -f *.o *~ ld-mynos
	rm -rf out
