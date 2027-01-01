/* kcount: the kernel's counters around a command (mynos-23lz,
   mynos-core/kernel/kstat.h): where the processors' time went besides
   the programs' work. Its counts are the whole system's while the
   command ran (the services' too).
     kcount COMMAND...     runs it with sh -c (system), then prints them
   Built like the services (musl, libmynos, 0x40000000). */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "mynos.h"

#define CPUS 16

/* as the kernel's kstat.h */
struct kstat_cpu {
  uint64_t lock_enter, lock_wait, lock_cycles;
  uint64_t ipi_sent, ipi_tlb, ipi_recv;
  uint64_t switches, to_idle, idle_cycles, migrated, wakee, idle_since, kind;
};
#define KINDS 5
static const char * kinds[KINDS] = { "other", "send", "recv", "futex", "port" };
struct kstat {
  uint64_t size, ncpus, cycles, ticks;
  uint64_t wakes, wake_local, wake_local_cycles, wake_remote, wake_remote_cycles;
  uint64_t shoot_kernel, shoot_user, shoot_cycles;
  struct kstat_cpu cpu[CPUS];
  uint64_t kind_local[KINDS], kind_remote[KINDS], kind_remote_cycles[KINDS];
};

static void read_counters(struct kstat * k)
{
  int n = mynos_trace(MYNOS_TRACE_COUNTERS, k, sizeof *k);
  if (n != (int)sizeof *k) {
    fprintf(stderr, "kcount: the kernel's counters: %d bytes, not %d\n", n, (int)sizeof *k);
    exit(1);
  }
}

int main(int argc, char ** argv)
{
  static struct kstat a, b;
  char cmd[1024] = "";
  double per_us, ms;
  uint64_t lock_enter = 0, lock_wait = 0, lock_cycles = 0, ipi = 0, ipi_tlb = 0,
           ipi_recv = 0, sw = 0, idle = 0, mig = 0, wakee = 0;
  uint32_t i;
  int status;
  if (argc < 2) {
    fprintf(stderr, "usage: kcount COMMAND...\n");
    return 2;
  }
  for (i = 1; i < (uint32_t)argc; i++) {
    if (i > 1) strncat(cmd, " ", sizeof cmd - strlen(cmd) - 1);
    strncat(cmd, argv[i], sizeof cmd - strlen(cmd) - 1);
  }
  read_counters(&a);
  status = system(cmd);
  read_counters(&b);
  ms = (double)(b.ticks - a.ticks);
  per_us = ms > 0 ? (double)(b.cycles - a.cycles) / (ms * 1000.) : 1.;
#define D(f) (b.f - a.f)
#define US(c) ((double)(c) / per_us)
  for (i = 0; i < b.ncpus && i < CPUS; i++) {
    lock_enter += D(cpu[i].lock_enter); lock_wait += D(cpu[i].lock_wait);
    lock_cycles += D(cpu[i].lock_cycles); ipi += D(cpu[i].ipi_sent);
    ipi_tlb += D(cpu[i].ipi_tlb); ipi_recv += D(cpu[i].ipi_recv);
    sw += D(cpu[i].switches); idle += D(cpu[i].to_idle);
    mig += D(cpu[i].migrated); wakee += D(cpu[i].wakee);
  }
  printf("kcount: %s: status %d, %.0f ms, %u processors, %.0f cycles a us\n",
         cmd, status, ms, (unsigned)b.ncpus, per_us);
  printf("kc lock_enter %llu\nkc lock_wait %llu\nkc lock_wait_us %.0f\n",
         (unsigned long long)lock_enter, (unsigned long long)lock_wait, US(lock_cycles));
  printf("kc ipi_sent %llu\nkc ipi_tlb %llu\nkc ipi_recv %llu\n", (unsigned long long)ipi,
         (unsigned long long)ipi_tlb, (unsigned long long)ipi_recv);
  printf("kc shoot_kernel %llu\nkc shoot_user %llu\nkc shoot_wait_us %.0f\n",
         (unsigned long long)D(shoot_kernel), (unsigned long long)D(shoot_user),
         US(D(shoot_cycles)));
  printf("kc switches %llu\nkc to_idle %llu\nkc migrated %llu\nkc wakee %llu\n",
         (unsigned long long)sw, (unsigned long long)idle, (unsigned long long)mig,
         (unsigned long long)wakee);
  printf("kc wakes %llu\nkc wake_local %llu\nkc wake_local_us %.0f\n"
         "kc wake_remote %llu\nkc wake_remote_us %.0f\n",
         (unsigned long long)D(wakes), (unsigned long long)D(wake_local),
         US(D(wake_local_cycles)), (unsigned long long)D(wake_remote),
         US(D(wake_remote_cycles)));
  for (i = 0; i < KINDS; i++)
    printf("kc kind %s local %llu remote %llu remote_us %.0f\n", kinds[i],
           (unsigned long long)D(kind_local[i]), (unsigned long long)D(kind_remote[i]),
           US(D(kind_remote_cycles[i])));
  for (i = 0; i < b.ncpus && i < CPUS; i++)
    printf("kc cpu%u idle_ms %.0f switches %llu lock_wait %llu lock_wait_us %.0f ipi_recv %llu\n", i,
           US(D(cpu[i].idle_cycles)) / 1000., (unsigned long long)D(cpu[i].switches),
           (unsigned long long)D(cpu[i].lock_wait), US(D(cpu[i].lock_cycles)),
           (unsigned long long)D(cpu[i].ipi_recv));
  return status == 0 ? 0 : 1;
}
