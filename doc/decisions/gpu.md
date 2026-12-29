# Decision: a GPU's engines in one service (gpud), displayd its client

- **Issues:** mynos-rawl.1, in the epic mynos-rawl (gpud and gpu/1); from
  mynos-6hp8 (the Radeon backend, its DMA engine parked after round 15)
- **Date:** 2026-12-29
- **Status:** built on the worktree branch of mynos-rawl.1, not yet tried
  on the machines (QEMU has no Radeon: a hardware round decides). The
  split between displayd and gpud is the owner's (mynos-rawl's notes,
  2026-12-21).

## Why

The Samsung 305U (E-450, Radeon HD 6320) and the ASUS X501U (C-60,
Radeon HD 6290, 1002:9807) have a Radeon Palm: Evergreen's 3D engine,
DCE 4.1 for the display, UVD 2.2. DCE 4.1 has no overlay plane and no YUV
formats (gui.md, "A Radeon's copy engine"): the display controller
cannot take a window or a video off the processor, as the Pis' and
Intel's planes do. The GPU's engines can: displayd composes and copies
in 6 to 215 ms per 10 s on the 305U, mediad converts every picture in
software, and the C-60 runs at 1 GHz.

## The split: one PCI device, two owners

displayd owns the screen, gpud the rest (mynos-rawl). On a Radeon both
are the one PCI device, so each register range has one owner:

| Who | Registers (byte offsets in the registers' BAR) | Memory |
|---|---|---|
| displayd (`services/display/radeon.c`) | VGA 0x0300-0x033F, the display FIFO 0x0BF0-0x0CBF, CRTC0's blocks 0x6800-0x6FFF, CRTC1's 0x7400-0x7BFF (surface, cursor, line buffer, scaler, viewport, timing) | the video memory from the firmware's picture to 16 MB after it (its picture at the panel's size, its cursor) |
| gpud (`services/gpud`) | PCI config's command register (bus mastering only); the memory controller's VM 0x1400-0x15FF and its apertures and L1 TLBs in 0x2000-0x2FFF; the host data path 0x2C00-0x2FFF and its flush 0x5480; SRBM 0x0E00-0x0EFF; the graphics block 0x8000-0xAFFF and its context registers 0x28000-0x28FFF; the RLC 0x3F00-0x3FFF; the CP 0xC000-0xC1FF; the DMA engine 0xD000-0xD0FF; UVD 0xEF00-0xF7FF (its module's) | the video memory after displayd's, to the aperture's end; the GART's window (128 MB after the video memory's, VM context 0) |

Read only by gpud from displayd's: the CRTCs' surface addresses and
enables, to find where displayd's part starts. Read only by displayd from
gpud's: the memory controller's window (MC_VM_FB_LOCATION,
HDP_NONSURFACE_BASE, CONFIG_MEMSIZE), as before. The memory controller's
window itself is never moved (Linux moves it to 0 under evergreen_mc_stop;
displayd's picture lives in it): gpud keeps the firmware's, and changes
only the system aperture (made the video memory's window if it was not,
as Linux's evergreen_mc_program) and AGP's (off if it covers the GART).
evergreen_gpu_init's DMIF_ADDR_CONFIG is displayd's and UVD's address
registers the UVD module's: gpud's core writes neither.

## gpud

One driver process (`services/gpud`, started by init after displayd)
owning a GPU's shared parts; for the Radeon:

- **The core** (`radeon_core.c`): the GPU found, its registers mapped
  (64 KB; those past it through MM_INDEX, as Linux does), what the firmware left logged; a journal of registers (each
  one's value before gpud's first write, given back at gpud's end, the
  last written first; bus mastering as found); the GART (a page table of
  32768 entries in gpud's video memory, the dummy page for the rest); an
  allocator of video memory and of system memory mapped in the GART; waits
  on a calibrated cycle counter (MyNOS's clock has 1 ms ticks:
  mynos-7pzz), every one bounded; firmware from
  `/usr/local/firmware/radeon`; the log, `gpud.txt` in the machine's
  hwinfo folder and the kernel's log.
- **Its interface for modules** (`radeon_core.h`): what the UVD decoder's
  module (another session) is written against: register reads and
  journaled writes (and pulses, never given back: triggers, data ports),
  a lock for sequences the core touches too, video memory, system memory
  in the GART, another process's pages in the GART, the host path's
  flush, delays and bounded waits on a register or a fence in memory,
  firmware and the video BIOS (ACPI's VFCT, else the legacy ROM), the
  log; a module is a `struct rc_module` (its switch, up, down), linked in
  as a weak symbol. Small and stable: additions at the end.
- **The engines**, each behind its switch in `/etc/drivers` (read at
  gpud's start and at `gpud again`), each brought up as a ladder of
  self-tests that logs every register before and after, so that a round
  says where it breaks:
  - `gpudma`, the async DMA engine (`radeon_dma.c`): its soft reset
    (Linux 3.9's r600_dma_resume), Palm's golden DMA_CNTL; its ring in
    video memory writing a word into video memory (no GART at all); the
    same word through the GART into system memory; the ring in system
    memory (Linux's place); copies between the two, compared; its speed.
  - `gpucp`, the command processor (`radeon_cp.c`): evergreen_gpu_init's
    values for Palm, the microcode (linux-firmware's PALM_pfp.bin and
    PALM_me.bin), read back; the ring in video memory writing a scratch
    register, then in system memory; a fence by EVENT_WRITE_EOP (else a
    scratch register after the 3D engine is idle).
  - `gpu3d`, the 3D engine: Linux 3.9's blit shaders and default state
    (its removed evergreen_blit_kms.c), a textured RECTLIST: a copy in
    video memory compared texel by texel, from and into system memory,
    scaled, blended at a constant alpha.
  - `gpuyuv`, its converter: a pixel shader of gpud's own, assembled word
    by word in the R800 ISA (`radeon_shaders.c`; Mesa's eg_sq.h and
    r600_isa.c give the fields): YUV 4:2:0 in three planes or NV12,
    BT.601 or BT.709, studio or full range, the matrix in literals,
    sampled bilinearly (scaled for free), and keyed: another picture's
    pixels where they are not the key colour. Checked against the
    processor's sums (within 3 of 255) in both layouts and both matrices.
  A job not done in 200 ms marks the engine hung: no more jobs.
- Without a switch, gpud only finds and logs the GPU: nothing written.
- `gpud status`, `gpud again` (the switches read again: everything given
  back, then up), `gpud stop` (the GPU given back as the firmware left it,
  gpud ends). Killed (`service stop`), it cannot give back: hwround asks
  `again` with no switches instead.

## gpu/1's first requests

Served as `gpu`, hardware-neutral (a later backend serves the same:
virtio-gpu's Venus, the Pis' V3D, Intel's): memory and rectangles, a
capability query; WebGPU's objects (mynos-rawl) come as later requests.

- `caps`: what is in hardware here: copy, scaled blit, YUV 4:2:0 to RGB
  convert-and-scale, blend, keyed convert; the engines up.
- `import (phys, bytes)`: memory the GPU reads and writes by its
  physical pages (one piece: a driver's DMA memory, or the screen's video
  memory, which needs no GART): a handle. Drivers only for now (the io
  privilege); a program's display/1 buffers by a token displayd confirms
  come later (mynos-rawl's buffers).
- `release`, `submit (jobs)`: jobs in order, a fence; a picture is
  (handle, offset, pitch, width, height) at 32 bits; jobs: copy, blit,
  convert (with a clip, and keyed on an under picture), blend (a constant
  alpha over an opaque source, the source's alpha, or premultiplied).
- `wait (fence, ms)`: bounded (2 s at most). `status`, `again`, `stop`.

Every request a connection of its own, as MyNOS's other services; a
frame is two (submit, wait).

## displayd as a client (`services/display/gpuc.c`)

- `gpuscreen`: the composed rows copied into the screen by the GPU (the
  DMA engine; the CP's DMA without it) instead of the processor's memcpy
  through the aperture. The back buffer is then one piece of DMA memory;
  displayd waits for the last fence before drawing into it again.
- `gpuvideo`: video layers on a controller with no planes. A backend of
  vlayer.h (`into_screen`): displayd leaves HOLE pixels in back where a
  layer shows, as for planes; its copy into the screen leaves the layers'
  rectangles out; the GPU converts and scales the picture into the screen
  there, keyed on back's HOLE (what is drawn over the video, a menu, the
  pointer, stays: those pixels are back's). A new picture redraws only the
  layer. back's rows (1366 pixels apart) are not a texture the 3D engine
  reads (its rows a multiple of 8 texels, on 256 bytes): the layer's
  rectangle of back is staged in video memory by the CP's DMA first, in
  the same ring. mediad's software conversion is not needed: video_layer
  is accepted, the pictures go to the layer.
- Without gpud, on an error, a fence not reached in a second: the GPU is
  given up for the session, the layers dropped (mediad goes back to its
  ring), displayd in software as before. QEMU, with no Radeon, sees no
  change (no gpud, no switch).
- displaytimes' line says the time waiting for the GPU.

## Round 15's DMA engine

On the ASUS (round 15) the engine's first write was never done, and the
display's updates stayed stuck in the session after. What changed, each
logged:

0. **The ring's padding.** Linux pads every hand-over of a ring (the DMA
   engine's, the CP's, UVD's) with NOPs to 16 dwords, "to match fetch
   size" (radeon_ring_commit, r600_ring_init's align_mask 15). displayd's
   first write was a packet of 4 dwords, its write pointer 16 bytes on:
   an engine that fetches 64 bytes at a time may wait for the rest for
   good. gpud pads; `/etc/drivers/gpunopad` leaves it out, and the round
   tries that first, so that one round tells whether this was it.
1. **Bus mastering.** The GPU reads its ring and writes its fence in
   system memory by itself; a UEFI GOP never needs it and may leave it off
   (the PCI command's bit 2). displayd's code never set it.
2. **The system aperture.** The L1 TLBs were put in Linux's mode, "not in
   the system aperture: translated by VM context 0", without the system
   aperture made the video memory's window (Linux's evergreen_mc_program
   does): a firmware's narrower aperture sends the display's own reads of
   its picture to the GART, the dummy page: a plausible stuck display.
3. **AGP's aperture**, in 64 KB units on Evergreen (displayd's check took
   4 MB, r600's).
4. **The engine's soft reset** first, and Palm's golden DMA_CNTL.
5. **The ladder**: the ring and the word in video memory first, so a
   failure says whether the engine or the GART's path is at fault.

## What a Linux on the same machine would settle

The 305U has Lubuntu on its disk. Read-only, as root, twice: booted with
`nomodeset` on the kernel's line (the radeon driver not loaded: the
registers as the firmware leaves them, what gpud finds) and booted
normally (Linux's radeon running: what works):

    lspci -nn -vvv -s 00:01.0              # the BARs' sizes, the command register (BusMaster)
    setpci -s 00:01.0 COMMAND
    python3 -c '
    import mmap, os
    f = os.open("/sys/bus/pci/devices/0000:00:01.0/resource2", os.O_RDONLY | os.O_SYNC)
    r = memoryview(mmap.mmap(f, 0x10000, mmap.MAP_SHARED, mmap.PROT_READ)).cast("I")   # (32-bit reads)
    for a in (0x2024, 0x2028, 0x202c, 0x2030, 0x2034, 0x2038, 0x203c, 0x2898, 0x5428, 0x2c04,
              0x1400, 0x1404, 0x1408, 0x140c, 0x1410, 0x1414, 0x153c, 0x155c, 0x157c, 0x1518,
              0x2234, 0x2238, 0x223c, 0x2240, 0x265c, 0x2660, 0x2664, 0x2f4c,
              0xd000, 0xd004, 0xd008, 0xd00c, 0xd024, 0xd02c, 0xd034, 0xd0b8, 0xd0bc, 0x0e50, 0x0ec4,
              0x98f4, 0x98f8, 0x98fc, 0x8950, 0x8c00, 0x86d8, 0xc104, 0x3f00, 0x6810, 0x6818, 0x6e70):
        print(hex(a), hex(r[a // 4]))'

(the device's address from `lspci -nn | grep 1002`). With radeon loaded,
also `cat /sys/kernel/debug/dri/0/radeon_ring_dma` and
`radeon_ring_gfx` (the rings' pointers and contents), `radeon_fence_info`,
and `dmesg | grep -i -E "radeon|drm"` (the GART's place, the rings'
tests). Those say: whether the firmware leaves bus mastering off, the
system aperture and AGP's as gpud found them, the TLBs' and VM's values
that work, DMA_CNTL's and GB_ADDR_CONFIG's, and the BAR's size.

## Not done (yet)

- Window composition by the GPU (blends of faded windows, shadows):
  displayd still composes them; the jobs are there (blend), the use is a
  follow-up, when the round's figures say where it pays.
- Interrupts (the IH ring needs the RLC's microcode on Evergreen): every
  wait is polled, bounded. SUMO_rlc.bin is on the stick, unused.
- Tiled surfaces, the GART for programs, a GPU address space per client,
  WebGPU's objects, Mesa's drivers over a shim (mynos-rawl).
- The UVD decoder: its module, another session's (decode/1, mediad as its
  client), on this core.

## Licences

Ported from Linux's radeon (MIT, AMD's and Red Hat's): the registers
(`radeon_regs.h`), evergreen_gpu_init's values, the GART's and the CP's
bring-up, the blit shaders and default state (Linux 3.9). The ISA's
fields and opcodes from Mesa's r600 driver (MIT). The microcode is AMD's
(linux-firmware's radeon/, LICENSE.radeon: redistributable in binary form
with its notice): `tools/make-usb-pc.sh` puts PALM_pfp.bin, PALM_me.bin,
SUMO_rlc.bin and SUMO_uvd.bin in the stick's `/usr/local/firmware/radeon`
with LICENSE.radeon.txt beside them (RADEON_FW, or /lib/firmware/radeon),
as Broadcom's and Ralink's; not in MyNOS's repository nor its packages.
gpud's own files are GPL-2.0-or-later, as displayd's.
