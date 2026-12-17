# lwIP's own behaviour checked on the build host (make -C tests/lwip check):
# a simulated wire and clock, no MyNOS
LWIP = ../../third_party/lwip/src
SRC = $(filter-out %/altcp%,$(wildcard $(LWIP)/core/*.c)) $(wildcard $(LWIP)/core/ipv4/*.c)
HOSTCC ?= gcc
check: ackheld
	./ackheld
ackheld: ackheld.c lwipopts.h $(SRC)
	$(HOSTCC) -O1 -g -w -I. -I$(LWIP)/include -o $@ ackheld.c $(SRC)
clean:
	rm -f ackheld
.PHONY: check clean
