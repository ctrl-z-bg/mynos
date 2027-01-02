# Several processors at once (mynos-btq.5; heap: malloc and IPC, mynos-m1hr), built like the services (musl, libmynos, 0x40000000);
# kcount and smpwork: the kernel's counters around bench's system measures (mynos-23lz);
# gsbase: GS's base for each thread, x86-64 (mynos-m3mx.5); thsig: signals sent to
# threads under load, x86-64 (mynos-m3mx.9); sigflood: one thread flooded
# with signals, the kernel's counters meanwhile (mynos-m3mx.11); lateness: how late
# a sleeping thread runs again, beside another program (mynos-m3mx.36); compat32:
# 32-bit code in a 64-bit program, the process's LDT, x86-64 (mynos-m3mx.31);
# dmapages: devices' memory, in one piece and scattered (mynos-9t3u); pairs: N pairs
# exchanging messages at once, the big lock's cost (a measure, tools/bench-pairs.sh, mynos-mg23)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -lpthread -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink

all: smp kcount heap clock argrace ipchigh gsbase thsig sigflood lateness compat32 dmapages rusage rss pairs

smp: smp.o ../../mynos-lib/lib/libmynos.a
	$(CC) smp.o -o smp $(LDFLAGS)

heap: heap.o ../../mynos-lib/lib/libmynos.a
	$(CC) heap.o -o heap $(LDFLAGS)

ipchigh: ipchigh.o ../../mynos-lib/lib/libmynos.a
	$(CC) ipchigh.o -o ipchigh $(LDFLAGS)

clock: clock.o ../../mynos-lib/lib/libmynos.a
	$(CC) clock.o -o clock $(LDFLAGS)

gsbase: gsbase.o ../../mynos-lib/lib/libmynos.a
	$(CC) gsbase.o -o gsbase $(LDFLAGS)

thsig: thsig.o ../../mynos-lib/lib/libmynos.a
	$(CC) thsig.o -o thsig $(LDFLAGS)

sigflood: sigflood.o ../../mynos-lib/lib/libmynos.a
	$(CC) sigflood.o -o sigflood $(LDFLAGS)

lateness: lateness.o ../../mynos-lib/lib/libmynos.a
	$(CC) lateness.o -o lateness $(LDFLAGS)

compat32: compat32.o ../../mynos-lib/lib/libmynos.a
	$(CC) compat32.o -o compat32 $(LDFLAGS)

dmapages: dmapages.o ../../mynos-lib/lib/libmynos.a
	$(CC) dmapages.o -o dmapages $(LDFLAGS)

# its child is in it, as a table of bytes: there is no file system in its boot
argchild.h: argchild.c ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) argchild.c -o argchild $(LDFLAGS)
	(echo "static unsigned char argchild_elf[] __attribute__((aligned(16))) = {"; \
	 od -An -v -tu1 argchild | sed 's/  */,/g; s/^,//; s/$$/,/'; echo "};") > $@

argrace.o: argrace.c argchild.h

argrace: argrace.o ../../mynos-lib/lib/libmynos.a
	$(CC) argrace.o -o argrace $(LDFLAGS)

kcount: kcount.o ../../mynos-lib/lib/libmynos.a
	$(CC) kcount.o -o kcount $(LDFLAGS)

# getrusage(RUSAGE_THREAD) with a large address space (mynos-5xe5):
# tools/run-tests.sh, lane a
rusage: rusage.o ../../mynos-lib/lib/libmynos.a
	$(CC) rusage.o -o rusage $(LDFLAGS)

# a process's pages in memory, as procstat says them (mynos-1ryo):
# tools/run-tests.sh, lane a
rss: rss.o ../../mynos-lib/lib/libmynos.a
	$(CC) rss.o -o rss $(LDFLAGS)

pairs: pairs.o ../../mynos-lib/lib/libmynos.a
	$(CC) pairs.o -o pairs $(LDFLAGS)

smpwork.byte: smpwork.ml ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ smpwork.ml

clean:
	rm -f *~ *.o *.cm[io] smp kcount rusage rss pairs heap clock argrace ipchigh gsbase thsig sigflood argchild argchild.h smpwork.byte
