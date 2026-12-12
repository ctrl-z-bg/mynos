# Measures for the external pager (mynos-0ho), built like the services (musl, libmynos, 0x40000000)
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: bench ramdisk.dsk

bench: bench.o ../../mynos-lib/lib/libmynos.a
	$(CC) bench.o -o bench $(LDFLAGS)

clean:
	rm -f *~ *.o bench ramdisk.dsk

# a RAM disk with bench itself, for its spawn's measure (run as a module
# beside it: tools/run-qemu.sh services/registry/registry
# services/fs/memrofs/memrofsd "tests/bench/bench /bench" tests/bench/ramdisk.dsk)
ramdisk.dsk: bench
	../../services/fs/memrofs/tool/createDisk bench >/dev/null
