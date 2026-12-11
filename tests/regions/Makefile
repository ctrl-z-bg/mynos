# The kernel's map of regions, checked on the host (no MyNOS): make test
# (OPERATIONS=3000000 SEED=2 for more)
OPERATIONS = 300000
SEED = 1

test: regions_test
	./regions_test $(OPERATIONS) $(SEED)

regions_test: regions_test.c ../../mynos-core/kernel/mem/regions.c ../../mynos-core/kernel/mem/regions.h
	gcc -O2 -Wall -I../../mynos-core/kernel -o $@ regions_test.c

clean:
	rm -f regions_test
