# MyNOS: acpid, a PC's ACPI through ACPICA (mynos-gx3x.14)

include ../../mynos.mk
CC = $(MYNOS_CC)

TP = ../../third_party/acpica/source
# ACPICA's interpreter (README.mynos: not the debugger nor the disassembler);
# its own caches (ACPI_USE_LOCAL_CACHE), its mutexes on our semaphores (its
# default); quiet: third-party code, built as it comes
# (rsdump.c only with the debugger: left out, as Linux does)
ACPICA_SRC := $(filter-out %/rsdump.c,$(wildcard $(addprefix $(TP)/components/,$(addsuffix /*.c,dispatcher events executer hardware namespace parser resources tables utilities))))
ACPICA_OBJ := $(patsubst $(TP)/components/%.c,obj/%.o,$(ACPICA_SRC))
ACPICA_FLAGS = -O2 -w -fno-strict-aliasing -DACPI_USE_LOCAL_CACHE -include acmynos.h -I$(TP)/include

CFLAGS = -Wall -O2 -fno-strict-aliasing -DACPI_USE_LOCAL_CACHE -include acmynos.h -I../../mynos-lib/include -I$(TP)/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: acpid

acpid: acpid.o osmynos.o libacpica.a ../../mynos-lib/lib/libmynos.a
	$(CC) acpid.o osmynos.o libacpica.a -o $@ $(LDFLAGS)

libacpica.a: $(ACPICA_OBJ)
	rm -f $@
	ar rcs $@ $^

obj/%.o: $(TP)/components/%.c acmynos.h
	@mkdir -p $(dir $@)
	$(CC) $(ACPICA_FLAGS) -c $< -o $@

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -rf *~ *.o obj libacpica.a acpid
