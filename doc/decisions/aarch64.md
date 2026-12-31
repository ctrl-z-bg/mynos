# Decision: MyNOS on AArch64 (QEMU virt)

- **Issues:** mynos-btq.6, in the version 2 line (mynos-btq); the step
  before the Raspberry Pis (btq.7, btq.8)
- **Date:** 2026-11-25
- **Status:** accepted (the plan, `tmp/mynos-64bit-multicore-arm.md`,
  approved by the owner on 2026-11-25); in progress on branch `aarch64`.

## What changes, and what does not

As for x86-64 (`doc/decisions/x86-64.md`): above the kernel almost
nothing. OCaml's bytecode is the same, the C services are rebuilt by an
AArch64 toolchain. The kernel's architecture layer (`arch/aarch64`),
`libmynos`'s calls and the start code are new. What has no AArch64
counterpart goes: I/O ports (the PC's drivers: ATA, PS/2, NE2000, Sound
Blaster, the VGA and the Bochs display), the 8259, the PIT. On QEMU's
`virt` machine the devices are virtio (btq.2 wrote the drivers), behind
PCI Express.

## Choices

**1. The toolchain.** A container `dev-aarch64` (amd64, so it runs at the
host's speed): Debian's cross gcc 14 for aarch64, musl 1.2.5 built for
AArch64 (`/opt/musl-aarch64`, its `musl-gcc`), the OCaml 5.5.2 compiler
for the host (bytecode does not depend on the processor) and the
bytecode runtime cross-built for AArch64 with musl. QEMU's AArch64
system emulator is in the image too: the host has none.

**2. The machine.** QEMU `virt`, a Cortex-A72 (the Raspberry Pi 4's and
the Pi 400's core: ARMv8.0, no hardware dirty bits, no permission
indirection), GICv2, the generic timer, one PL011 UART. QEMU's `-kernel`
loads the kernel's ELF image at its physical addresses and starts it at
EL1 with the MMU off; the device tree is at the start of RAM; the
modules come as one archive through `-initrd` (no multiboot): the start
code reads the device tree (memory, the initrd, the command line) and
fills the same `multiboot_info_t` that `mynos_main` reads on the PC.

**3. Physical memory starts at 0, for the kernel.** On `virt` RAM begins
at 1 GB; on a Raspberry Pi at 0. The generic kernel, from the i386,
reads its boot data at "physical == linear" addresses in its low
gigabyte, keeps its memory bitmap at 0x32000 and its image at 2 MB.
Rather than change that, the AArch64 layer numbers physical pages from
the start of RAM: the kernel's "physical" address is the real one minus
the RAM's base. A page table entry of RAM carries the base back in an
address bit (bit 30: RAM's base is 1 GB, and RAM is at most 1 GB on
`virt`, so the OR is exact and doing it twice changes nothing);
`PTE_FRAME` takes it away. On the Pis the base is 0 and the bit is not
used. Devices' entries (marked as such) carry their real address.

  Trade-off: at most 1 GB of RAM on `virt` with this trick (enough for
  the tests; the Pi 400 has 4 GB at address 0 and needs no trick).
  A Pi's RAM is several regions (btq.13, 2026-11-28): a Pi 4's first GB
  below the VideoCore's memory, then from 1 GB to the peripherals at
  0xFC000000 (and past 4 GB on 8 GB boards); the kernel reads them all
  from the device tree, counts the pages up to the last region's end (at
  most 6 GB, the page bitmap's room), marks the holes used for ever (a
  page there is a device's: the framebuffer is in one), adds the regions
  past the first GB to the direct map, and gives drivers DMA memory from
  the first GB only (the legacy DMA and the PCIe's window reach no
  further). QEMU's `raspi4b` names only its first GB: `ram=1024+1024` on
  the kernel's line adds its second.

**4. The address space**, as on x86-64: the kernel's gigabyte at linear
0 (its image at 2 MB), shared by every process (TTBR0's first level-1
entry points at the same table); the processes from 1 GB, the program at
1 GB as everywhere; all of RAM mapped once in the higher half through
TTBR1 (the direct map, at 0xFFFF800000000000); the devices' registers
mapped in TTBR1 too, as device memory. 4 KB pages, 48-bit addresses,
four levels: the same shape as x86-64's, so `paging.h`'s walk is the
same with other bits.

**5. Entries' bits.** ARM's entry says "read-only" where x86's says
"writable", and a page's entry needs bits x86 has not (the access flag,
shareability, the memory type). The generic code (`mem/`, the pager,
`mmap`) builds and changes entries with x86's bit names: those writes go
through `pte_set`, which on AArch64 sets the hardware bits from MyNOS's
(software "writable" bit, valid, access flag, the RAM's base bit); on
x86 it is a plain store. MyNOS's own bits (copy-on-write, shared, "to
allocate on use", pager) are in the bits the hardware leaves to
software (55-58).

**6. Ways into the kernel.** An exception vector table (`VBAR_EL1`):
from EL0 and EL1, synchronous (calls, faults) and IRQ; the same `struct
frame` on the thread's kernel stack, the same `kernel_enter`,
`trap_return`, big lock as x86-64. Linux's calls are `svc #0` with the
number in x8 (AArch64's "generic" numbers: `openat`, not `open`; `clone`,
not `fork`); MyNOS's own calls `svc #0x90` (the immediate, read from the
exception's syndrome). The processor's `struct cpu` is in `TPIDR_EL1`,
the thread's TLS in `TPIDR_EL0` (saved per thread, as FS's base).

**7. Interrupts and time.** GICv2; the generic timer's virtual timer at
1000 Hz in place of the PIT (the ticks by its counter, not by its
interrupts, since 2026-12-07: mynos-rver); the kernel's log
on the PL011 (the PC's COM2: the suite reads it). One processor first;
SMP (PSCI's `CPU_ON`, SGIs as IPIs) after the system runs.

  GICv3 (2026-12-28, Tommaso Schiavinotto's pull request #1): `virt` can
  have one instead, and must with Apple's processors under macOS's
  Hypervisor.framework. `dtb.c` reads which from the device tree
  (`arm,gic-v3`), and `pic.c` has both: the GICv3's distributor, a
  redistributor for each processor (at the addresses of `virt`, 128 KB
  apart, not read from the tree), the processor's interface in the
  `ICC_*` system registers, IPIs through `ICC_SGI1R_EL1` (one group of
  affinity: up to 16 processors). `tools/run-qemu.sh` asks for a GICv3
  whenever QEMU has it, but under KVM, where it is the host's (a Pi 4's is
  a GICv2); `GIC=2` asks for the other, and the suite boots with both
  (lane a, `sec_smp`). The Raspberry Pis' kernel has its own controllers,
  as before.

  SMP (2026-11-26), as x86-64's (doc/decisions/smp.md): four processors
  by default (`SMP=N`), started by PSCI's `CPU_ON` before the first
  process (`_start_secondary` in start.S, `ap_main` in smp.c). Each has
  its GIC interface (the distributor's registers of interrupts 0-31 are
  banked), its virtual timer (a slice every 10 ms; processor 0's keeps
  the time at 1000 Hz), its idle thread. Software interrupt 0 is the
  IPI (a thread ready, a process ended). No TLB shootdown: `TLBI ...IS`
  reaches every processor; on a Cortex-A76 (a Pi 5) and later cores a
  second TLBI and DSB follow, or a frame freed could still get another
  processor's late write (Arm's erratum 4193800, CVE-2025-10263;
  mynos-5p8k). Device interrupts stay on processor 0. A
  processor started switches to the kernel's tables before it touches
  its stack: the stack is a page of those tables, elsewhere in the
  boot's.

**8. Devices** (btq.2's drivers, in user space): virtio over PCI
Express. Without firmware nobody assigns the PCI devices' memory
windows: the kernel does, once at boot before any driver
(`arch/aarch64/pci.c`; until 2026-11-26 each driver did it for every
device it looked at, under the owner's feet). The configuration space
is memory (ECAM), not the ports 0xCF8/0xCFC.
Console and log on the UART; disk, network, keyboard and mouse, display
(virtio-gpu or ramfb) as on x86 with virtio.

  The UART plays the PC's COM2, the log's port and the serial console's
  (doc/decisions/console.md): the kernel answers COM2's registers with
  the PL011's (`arch/aarch64/io.c`: the data, the line status, the
  scratch register, the "byte received" interrupt). A driver's
  `inportb` and `outportb`, which on ARM cannot reach ports, are a
  native call (102) that the kernel answers from the same table, the
  rest reading 0xFF as an empty bus: consoled reads a terminal's keys
  from it unchanged, the PC's drivers (ata, keyboardd, seriald) find
  nothing and end. Without the io privilege the call ends the process,
  as `in` does on the PC (signal 11). The
  PL011's interrupt is the GIC's 33, line 1 (free: no PS/2 keyboard),
  level-triggered: consoled registers it as a PCI line's, masked at each
  interrupt until it has read the bytes.

**8b. What the processor has (2026-12-30, mynos-3709).** A program cannot
read the ID registers (EL0 traps), so the kernel tells it, as Linux does:
AT_HWCAP and AT_HWCAP2 in the initial stack's auxiliary vector, Linux's
bits, read from the ID registers (`arch/aarch64/hwcap.c`). Only what needs
nothing of the kernel is told: AES, PMULL, SHA, CRC32, LSE atomics, the dot
product, half precision, i8mm and their like; not SVE, SME, pointer
authentication, MTE nor DC CVAP. On the x86 both are 0: programs there have
cpuid. Before, every library took its plainest code: a Pi 5's AES was
never used. A Pi 4's Cortex-A72 has neither AES nor LSE nor the dot product.
Since then libgcc's atomics are LSE's in every program on a Pi 5: **no
read-modify-write atomic on uncached memory** (`MYNOS_DMA_UNCACHED`: a
driver's rings), which the architecture lets fault; today's drivers do none.

**9. Running.** `ARCH=aarch64` for `tools/run-qemu.sh`,
`tools/run-demo.sh`: the modules made into one archive
(`tools/mkmodules.py`), `-M virt -cpu cortex-a72`, virtio devices only,
RAM from 128 MB (the archive at 64 MB) to 1 GB (choice 3); of a caller's
two `-serial` the second (COM2's) is the UART; a virtio GPU (displayd's)
and a tablet (`POINTER=mouse`: a relative mouse, as the PC's PS/2 one,
for QEMU's monitor's `mouse_move`). No text screen: `run-demo.sh` makes
the terminal the console, QEMU's window shows the graphical session. QEMU's AArch64 emulator
is the host's, or the `dev-aarch64` container's (the tree, `/tmp` and the
disk's folder mounted at their own paths, the host's network for
`HTTP`'s forwarding).

**10. The test suite** runs on AArch64 (`tools/run-tests-all.sh
aarch64`, or `ARCH=aarch64 tools/run-tests.sh` in `build/aarch64/tree`),
the same boots as on the PC: `run-qemu.sh` drops a caller's PC options
(`-machine`, `-vga`), the checks of what `virt` has not (the PS/2
keyboard, COM1, IDE, the Sound Blaster, VGA's text screen) are replaced
by what it has (`vblkd` where the PC has `ata`) or left out, and some
waits are doubled (emulated). The PC's ways to turn the machine off and
restart it, which `init` uses (ACPI's sleep state 5 at 0x604, the reset
control register 0xCF9), are PSCI's `SYSTEM_OFF` and `SYSTEM_RESET` in the
kernel's port table; its CMOS clock is a PC's (BCD).

**11. The Raspberry Pis' base (btq.7).** The same sources make a second
kernel, `kernel8.img` (`MYNOS_RASPI`: `tools/build-kernel-aarch64.sh`
builds both), for the Pi 3 and the Zero 2 W (BCM2837), on QEMU `raspi3b`
(`MACHINE=raspi3b` for `run-qemu.sh`) and `raspi3ap` (a Pi 3 A+: 512 MB,
448 of them the ARM's, as a Zero 2 W's with `gpu_mem=64`; mynos-b66o.1;
lane j runs both). One image per platform rather than
one that finds out: RAM's base is a constant of the kernel's numbering
(choice 3), 0 on a Pi. What differs, in `raspi.c` and `fbcon.c`:

- the firmware starts the image's bytes where it put them (0x80000), at
  EL2, the device tree in x0; the image moves itself to 2 MB, where it is
  linked. The RAM's size comes from the device tree or the mailbox. The
  RAM's maps (the direct map, the boot's kernel gigabyte) stop at the
  peripherals (0x3F000000): no normal memory over device registers;
- the interrupts: each processor's local controller (its timer, its
  mailbox 0 as the IPI, the GPU's interrupts routed to processor 0) and
  the BCM2835's, behind the GIC's names and numbers (`pic.h`); MyNOS's
  line 1 is the UART again (consoled as on `virt`);
- the other processors: the firmware's spin tables, not PSCI;
- restart and power off: the watchdog (power off as Linux does, the
  firmware's halt partition; QEMU ends);
- no real-time clock: the time starts at the build's last commit;
- `mapPhysical` maps only the platform's device ranges (on `virt` too):
  a driver looking for the other platform's devices (PCI on a Pi) is
  told no and ends, rather than faulting on an address with nothing;
- the screen: the VideoCore's framebuffer, from the mailbox. The
  kernel's terminal keeps its cells as on the PC and draws them
  (Terminus 8x16, 640 x 400, the firmware scales it); `displayd` asks
  for a framebuffer of its size with native call 104 (`piScreen`) and
  draws in it directly, mapped normal non-cacheable (device memory
  faults unaligned copies); the console is drawn again when the session
  ends.

**The Pi 4 and 400 (btq.8)** run the same `kernel8.img`: the kernel
tells the boards apart by the processor (MIDR's part number: a
Cortex-A72 is a BCM2711, a Pi 4 or 400; a Cortex-A53 a BCM2837). On a
Pi 4 the peripherals are at 0xFE000000 (the firmware's "low peripheral"
mode), the interrupt controller a GIC-400 (`pic.c`'s GICv2, at its own
addresses; its numbers translated to MyNOS's lines as on the Pi 3), the
SD card on EMMC2 (an SDHCI: `sdhcid`). One SD card boots every model
(each one's firmware files, device trees and `config.txt` side by side).
QEMU's `raspi4b` (`MACHINE=raspi4b`) has no PCIe, so no USB and no
Ethernet: those (the VL805's xHCI behind PCIe, GENET) are written on the
board; and it puts the SD card on the Arasan controller, as a Pi 3's
(`sdhcid` tries EMMC2 first, then that).

The SD card is served by `sdhcid` (the block service `sd0`): the card's
protocol (`services/sd/sdcard.c`) apart from the controller that carries
it (`sd.h`'s `struct sd_host`; mynos-b66o.3, 2026-12-09), so that another
one (the BCM2712's) is one more. A Pi 4's card is on its EMMC2, an SDHCI
(`sdhci.c`). A Pi 3's or Zero 2 W's is on the Broadcom SDHOST
(`sdhost.c`), as on Linux: the Wi-Fi's SDIO is wired to GPIO 34-39,
which only the Arasan SDHCI reaches, so the Arasan is left to `wifid`;
if the SDHOST finds no card and the device tree has no Wi-Fi, the
Arasan is tried. The card's pins go to the controller chosen (GPIO 48-53:
ALT0 the SDHOST, ALT3 the SDHCI; QEMU's raspi3b moves its card between
the two by them). The SDHOST does not stop a multi-block transfer nor
say when a busy card is done: `sdhost.c` sends CMD12 and asks the card's
status (CMD13) until it no longer programs. Sectors move by the CPU, polled (no DMA, no interrupt: no cache
maintenance to get wrong on real hardware). A real card has a partition
table: fatfs takes the first FAT partition of an MBR (MyNOS's own
images stay whole-disk volumes).

For a real Pi, `tools/make-sd-raspi.sh` makes a card: the Pi's firmware
at a fixed version (downloaded once, its files' SHA-256 checked),
`config.txt` (64 bits, the archive loaded at 64 MB with `initramfs`,
the PL011 on GPIO 14 and 15), the kernel and the archive, on one FAT32
partition that is also `/disk`. QEMU checks what it can of that path:
the firmware's device tree (`-dtb`), the archive as the device tree's
initrd, the card's partition.

## Risks

- **The amount**: the plan's estimate is 15-25 days for `virt` and the
  suite. Each step leaves something that runs: the banner, the timer,
  a C program in EL0, `ocamlrun`, the shell on the UART, the drivers,
  the suite.
- **Memory ordering**: ARM reorders memory accesses where x86 does not.
  The kernel's locks and the user-space ones (musl's are right; MyNOS's
  own, `safe_alloc.c`'s, and the IPC rings) need barriers.
- **Caches and DMA**: on QEMU coherent; on a real Pi, buffers shared
  with devices need cache maintenance (btq.7/8).
