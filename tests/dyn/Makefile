# Dynamic programs (doc/decisions/loader.md): dyn, on a library of its own
# (libgreet.so, beside it) and one it loads itself (libmore.so); plain, the
# same source static; orphan, on the libc alone, whose child outlives it; notls, with no TLS of its own;
# fixed, notls built for fixed addresses (ET_EXEC);
# thdyn and thsig (../smp's), signals sent to a thread (mynos-m3mx.9). Their RAM disk: init.byte starts mountd, tmpfs and
# pagerd, then dyn. (make -C loader first)
TOP = ../..
include $(TOP)/mynos.mk
include $(TOP)/mynos-dynamic.mk
CC = $(MYNOS_CC)
STRIP ?= strip
DRIVERS = ../../services/tmpfs/tmpfs.byte ../../services/pager/pagerd.byte
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml

all: ramdisk.dsk

libgreet.so: greet.c $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(DYN_CFLAGS) -c greet.c -o greet.o
	$(DYN_CC) $(DYN_SOFLAGS) -Wl,-soname,$@ -o $@ greet.o $(DYN_LIBS)

libmore.so: more.c $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(DYN_CFLAGS) -c more.c -o more.o
	$(DYN_CC) $(DYN_SOFLAGS) -Wl,-soname,$@ -o $@ more.o $(DYN_LIBS)

# (-rpath: where its libraries are, and not in the root: musl takes / for
# no place at all; --export-dynamic: a library sees its data)
dyn: dyn.c libgreet.so libmore.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall -c dyn.c -o dyn.o
	$(DYN_CC) $(DYN_LDFLAGS) -Wl,-rpath,'$$ORIGIN' -Wl,--export-dynamic -o $@ $(DYN_START) dyn.o libgreet.so $(DYN_END)

# (no thread-local data of its own: the libc's TLS its one module)
notls: notls.c $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall -c notls.c -o notls.o
	$(DYN_CC) $(DYN_LDFLAGS) -o $@ $(DYN_START) notls.o $(DYN_END)

# (the same, built for fixed addresses: an ET_EXEC at 0x400000, as a Linux
# program built without -pie: mynos-n1kt.1)
fixed: notls.c $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall -c notls.c -o fixed.o
	$(DYN_CC) $(subst -pie,-no-pie,$(DYN_LDFLAGS)) -o $@ $(DYN_START) fixed.o $(DYN_END)

# (much thread-local data of its own, and its library a symbolic link that
# dyn makes: mynos-8724)
bigtls: bigtls.c libgreet.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall -c bigtls.c -o bigtls.o
	$(DYN_CC) $(DYN_LDFLAGS) -Wl,-rpath,/tmp/dyn-lib -o $@ $(DYN_START) bigtls.o libgreet.so $(DYN_END)

thdyn: thdyn.c $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall -c thdyn.c -o thdyn.o
	$(DYN_CC) $(DYN_LDFLAGS) -o $@ $(DYN_START) thdyn.o $(DYN_END)

thsig: ../smp/thsig.c $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall -c ../smp/thsig.c -o thsig.o
	$(DYN_CC) $(DYN_LDFLAGS) -o $@ $(DYN_START) thsig.o $(DYN_END)

orphan: orphan.c $(DYN)/libc.mynos.2.so
	$(DYN_CC) $(DYN_CFLAGS) -Wall -c orphan.c -o orphan.o
	$(DYN_CC) $(DYN_LDFLAGS) -o $@ $(DYN_START) orphan.o $(DYN_END)

plain: dyn.c ../../mynos-lib/lib/libmynos.a
	$(CC) -Wall -O2 -DPLAIN -I../../mynos-lib/include -c dyn.c -o plain.o
	$(CC) plain.o -o $@ -L../../mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)
	$(STRIP) $@

init.byte: init.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	$(OCAMLC) mynos.cma -o $@ init.ml

ocamlrun: ../../mynos-runtime/ocamlrun
	$(STRIP) -o $@ $<

ramdisk.dsk: init.byte ocamlrun dyn orphan notls fixed bigtls thdyn thsig plain $(DRIVERS) ../../services/mount/mountd ../../loader/ld-mynos
	../../services/fs/memrofs/tool/createDisk init.byte ocamlrun plain \
	  dyn/dyn=dyn dyn/orphan=orphan dyn/notls=notls dyn/fixed=fixed dyn/bigtls=bigtls dyn/thdyn=thdyn dyn/thsig=thsig dyn/libgreet.so=libgreet.so dyn/libmore.so=libmore.so \
	  lib/ld-mynos=../../loader/ld-mynos lib/libc.mynos.2.so=$(DYN)/libc.mynos.2.so \
	  $(DRIVERS) ../../services/mount/mountd etc/fstab=../../system/fstab >/dev/null

clean:
	rm -f *~ *.o *.so *.cm[io] *.byte dyn orphan notls fixed bigtls thdyn thsig plain ocamlrun ramdisk.dsk
