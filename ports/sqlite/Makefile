# SQLite's programs for MyNOS, made in build/sqlite-ARCH by build.sh, which
# gives TOP (that architecture's tree), A (the amalgamation), S (the whole
# sources), P (ports/sqlite)
include $(TOP)/mynos.mk
include $(TOP)/mynos-dynamic.mk
CC = $(MYNOS_CC)
STRIP ?= strip
# (no memory-mapped I/O: it wants write() seen at once by who has the file
# mapped, which MyNOS does not do (doc/decisions/pager.md); off by default
# anyway. WAL's shared memory is another thing, and works)
OPTS = -DSQLITE_THREADSAFE=1 -DSQLITE_MAX_MMAP_SIZE=0 -DHAVE_USLEEP=1 -DHAVE_FDATASYNC=1 -DHAVE_LOCALTIME_R=1 -DHAVE_GMTIME_R=1 \
	-DSQLITE_ENABLE_MATH_FUNCTIONS -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_DBSTAT_VTAB
CFLAGS = -O2 -I$(A) -I$(TOP)/mynos-lib/include $(OPTS)
LIBS = -L$(TOP)/mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)

all: readcost sqlite3 speedtest1 mptester threadtest3 killtest dyn/sqlite3 dyn/series.so

sqlite3.o: $(A)/sqlite3.c
	$(CC) $(CFLAGS) -c $< -o $@

sqlite3: $(A)/shell.c sqlite3.o
	$(CC) $(CFLAGS) $^ -o $@ $(LIBS)
	$(STRIP) $@

speedtest1: $(S)/test/speedtest1.c sqlite3.o
	$(CC) $(CFLAGS) $^ -o $@ $(LIBS)
	$(STRIP) $@

# (its waits, 10 s and 30, made 120: they are for a Linux machine's speed, not
# for an emulated one's. What it checks is the same)
mptest.c: $(S)/mptest/mptest.c
	sed -e 's/DEFAULT_TIMEOUT 10000/DEFAULT_TIMEOUT 120000/' -e 's/atoi(azArg\[1\]) : 10000/atoi(azArg[1]) : 120000/' \
	  -e 's/totalTime>30000/totalTime>120000/' $< > $@
	grep -c 120 $@ | grep -qx 3

mptester: mptest.c sqlite3.o
	$(CC) $(CFLAGS) $^ -o $@ $(LIBS)
	$(STRIP) $@

threadtest3: $(S)/test/threadtest3.c $(S)/src/test_multiplex.c $(P)/test/log.c sqlite3.o
	$(CC) $(CFLAGS) -I$(S)/src $^ -o $@ $(LIBS)
	$(STRIP) $@

killtest: $(P)/test/killtest.c sqlite3.o
	$(CC) -Wall $(CFLAGS) $^ -o $@ $(LIBS)
	$(STRIP) $@

# dynamic (doc/decisions/loader.md)
dyn/libsqlite3.so.0: $(A)/sqlite3.c
	$(DYN_CC) $(DYN_CFLAGS) $(OPTS) -c $< -o dyn/sqlite3.o
	$(DYN_CC) $(DYN_SOFLAGS) -Wl,-soname,libsqlite3.so.0 -o $@ dyn/sqlite3.o $(DYN_LIBS)

dyn/sqlite3: $(A)/shell.c dyn/libsqlite3.so.0
	$(DYN_CC) $(DYN_CFLAGS) $(OPTS) -I$(A) -c $< -o dyn/shell.o
	$(DYN_CC) $(DYN_LDFLAGS) -Wl,-rpath,'$$ORIGIN' -o $@ $(DYN_START) dyn/shell.o dyn/libsqlite3.so.0 $(DYN_END)

dyn/series.so: $(S)/ext/misc/series.c dyn/libsqlite3.so.0
	$(DYN_CC) $(DYN_CFLAGS) -I$(A) -c $< -o dyn/series.o
	$(DYN_CC) $(DYN_SOFLAGS) -o $@ dyn/series.o $(DYN_LIBS)

readcost: $(P)/test/readcost.c
	$(CC) $(CFLAGS) $^ -o $@ $(LIBS)
