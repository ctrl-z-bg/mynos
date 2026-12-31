# Decision: a GPU's engines in one service (gpud), displayd its client

- **Issues:** mynos-rawl.1, in the epic mynos-rawl (gpud and gpu/1); from
  mynos-6hp8 (the Radeon backend, its DMA engine parked after round 15);
  mynos-rawl.5 (the Intel backend: "Intel" below)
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
    video memory compared texel by texel (the 3D state's variants in turn:
    "Round 29c's 3D copy" below), from and into system memory,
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
  convert-and-scale, blend, keyed convert, fill (bit 32); the engines up.
  Bit 64 says the GPU does not see the processor's caches: a client writes
  back (cleans) what it wrote before a submit that reads it, and drops its
  cached lines of what the GPU wrote before reading them. Added for the
  Intel backend (an Atom's GT where snooping is not on), general (the Pis'
  V3D sees no caches either); a GPU that does not set it is coherent.
- `import (phys, bytes)`: memory the GPU reads and writes by its
  physical pages (one piece: a driver's DMA memory, or the screen's video
  memory, which needs no GART): a handle. Drivers only for now (the io
  privilege); a program's display/1 buffers by a token displayd confirms
  come later (mynos-rawl's buffers).
- `release`, `submit (jobs)`: jobs in order, a fence; a picture is
  (handle, offset, pitch, width, height) at 32 bits; jobs: copy, blit,
  convert (with a clip, and keyed on an under picture), blend (a constant
  alpha over an opaque source, the source's alpha, or premultiplied), fill
  (a rectangle in one colour: job 4, Intel's blitter's; the Radeon's caps
  do not have it yet). Each job only where caps has its bit: a backend
  refuses the others, the client does them in software.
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

## Round 29c's 3D copy

On both Palms (the 305U, 1002:9806, and the ASUS, 1002:9807, with other
memory sizes and GART bases) the DMA engine and the CP passed, and the 3D
engine's first copy (rung 5, 64x64 in video memory) came out with "3072
of 4096 pixels wrong, the first at 0,0: 04a94e1c, not 00a55a00":
04a94e1c is the source's texel (4,0). Deterministic, so a setting, not
the hardware. gpud's state is Linux 3.9's blit's (its default state,
shaders, texture, render target, vertex buffer, scissors, evergreen_gpu_init's
values for Palm: compared word by word) but for two things:

- **The array modes.** Linux's blit drew 1D-tiled on both sides (a copy
  of whole tiles is a copy of the memory, whatever the tiles' order);
  gpud draws linear aligned on both, as displayd's pictures are. In a
  linear-to-linear copy a texture unit and a colour buffer that agreed on
  any address function would still copy the memory exactly: so the two
  disagree on linear addressing, one of them (or both) off.
- **The state after CLEAR_STATE.** gpud gave the default state only in
  the CP's preamble (evergreen_cp_start), trusting CLEAR_STATE to give it
  back; Linux's blit emitted it again after its CLEAR_STATE
  (set_default_state).

Rung 5 is now a ladder of the 3D state's variants, each logged, until one
copies right: A as round 29c; B Linux's blit state after CLEAR_STATE; C B
1D-tiled on both sides (Linux's blit exactly); D linear general; E only
the target 1D-tiled, F only the texture (each checked against the 8x8
tiles' two orders, displayable and thin): which side's linear mode is
wrong; G the texture's request size of Mesa's r600 (word 4's bits 14-15).
Each wrong one logs its pixels: how many never written, how many hold
another texel and by which offsets, a map of the first 16 rows and 32
columns, the 8x8 tiles' right pixels, the first pixels with the texel
each holds; then "rung 5's ladder:" the verdict. The engine's copies use
the first of A, B, D, G that is right (displayd's pictures are linear);
with none, the 3D engine is not up, the lines say why.
`/etc/drivers/gpu3dvariant` (a letter) takes one at once. A host
simulator (`tests/gpud3d`, r3d-sim) runs gpud's CP and 3D code against a
reference of the engine: every packet decoded, the copy's words checked
against evergreen_cs.c's rules, and round 29c's picture reproduced to
check the ladder and its lines.

Also from round 29c: gpud's status said the DMA engine and the CP "up"
after `gpud again` with no switches (gpud had brought nothing up: their
strings were not reset at their end; now they are, and hwround says
"gpud: given back: yes"). And the UVD module came up at every gpud start
(4 s) with no `/etc/drivers/uvd`: the round's clips are in the folder
`/home/user/uvd`, which mynos_switch took for the switch in its old place;
a folder of the name is no switch now.

### Round 30: the CB's linear target

On the 305U the ladder said "B wrong, C right: the linear modes; D wrong;
G wrong; E right (displayable); F wrong: the target's (CB's) linear mode
is wrong": C (both sides 1D-tiled) and E (the texture linear aligned, the
target 1D-tiled, displayable) copied exactly in 27-28 us; every variant
with a linear target (A, B, D, F, G: aligned or general) came out alike,
in each 8 pixels of a row `aa0000..`: pixels 0-1 the texels 4-5, 2-5
never written, 6-7 right (16 right in every 8x8 tile). The texture unit
reads linear memory right; the CB writes it wrong.

gpud's CB words against Mesa's r600 (evergreen_set_color_surface_common,
_buffer) and Linux's evergreen_cs.c: CB_COLOR0_INFO's ARRAY_MODE is bits
8-11 (linear general 0, aligned 1, 1D 2), FORMAT 2-7 (8_8_8_8 0x1A),
NUMBER_TYPE 12-14 (UNORM 0), COMP_SWAP 15-16 (standard: the copy is
exact in C), BLEND_CLAMP 19, SOURCE_FORMAT 24-25 (1: Mesa's
EXPORT_4C_16BPC for 8-bit UNORM), all as Mesa's; PITCH's TILE_MAX
(pitch / 8 - 1), SLICE's (pitch x height / 64 - 1) and VIEW 0 as Mesa's;
the base 256-byte aligned and the pitch a multiple of 64 pixels (Linux's
linear aligned rules: max(64, 256 / 4), the group size), both met. The
difference is CB_COLOR0_ATTRIB: gpud wrote 0; Mesa sets its
NON_DISP_TILING_ORDER (bit 4) on every linear render target
(`non_disp_tiling = 1` for LINEAR_ALIGNED; `_buffer`'s targets too),
and leaves the 2D tiles' fields (TILE_SPLIT, NUM_BANKS, BANK_WIDTH and
HEIGHT, MACRO_TILE_ASPECT) unused there. For 1D tiles the bit is the
tiles' order (0 displayable: E's right order says so); for a linear
target the documentation is silent, Mesa's choice is the evidence.
Mesa's other differences: SIMPLE_FLOAT 1, DIM 0 (a RAT's only), CMASK and
FMASK at the target's base, FMASK_SLICE its slice.

The picture's law: x's bit 2 taken from its bit 1 within each 8 pixels
(x 0-1 and 4-5 at 0-1, 2-3 and 6-7 at 6-7, the later 4-7 kept, 2-5 never
written): rows intact, half the pixels lost. No pure reordering of a
tile's bits gives it (a bit used twice, one dropped): an address the CB
builds wrong, not a wrong order of whole pixels; why the bit mends it is
not documented (Mesa's practice). r3d-sim models it so (a linear target without the bit) and
reproduces the round's lines to the pixel.

So rung 5 tries H first: B with NON_DISP_TILING_ORDER 1 on the linear
target, the default now; right, then B, I and J once each for the
verdict ("H right: B wrong: the CB's linear target needs CB_COLOR0_ATTRIB's
NON_DISP_TILING_ORDER (Mesa's); I ... ; J ..."); wrong, round 29c's ladder
A-G, then I (H and Mesa's other CB words) and J (H with the target linear
general), its verdict beginning "H wrong; I ..; J ..". The engine's
copies use the first of H, A, B, D, G, I, J that is right.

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

## Intel (mynos-rawl.5)

A second backend in the same gpud, serving the same gpu/1
(`services/gpud/intel_core.c`, `intel_blt.c`, `intel_regs.h`,
`intel_int.h`; x86_64 only, as displayd's igfx.c). gpud.c picks it when
there is no Radeon Palm: `ig_probe` after `rc_probe`, and a flag
(`intel`) in gpud.c's up, down, can, import, release, submit, the fences
and the status: one branch each, nothing of the Radeon's path changed.
Not yet tried on the machines (QEMU has no Intel GPU: the rounds decide).

- **The Acer TravelMate P253-M:** i3-3110M, HD 4000, 8086:0166, Ivy
  Bridge (Gen7): legacy ring buffers, the GT in the processor's LLC.
  GMCH_CTRL 0221: a GTT of 2 MB (512K 32-bit entries, 2 GB of addresses),
  128 MB stolen.
- **The BMAX Y11:** Celeron N4120, UHD 600, 8086:3185, Gemini Lake
  (Gen9.5): execlists (no GuC: none is needed for them), no LLC (an
  Atom's GT snoops the processor's caches only as the PPAT's entry 0
  says), 64-bit GTT entries.

### The split with igfx.c: one PCI device (00:02.0), two owners

| Who | Registers (BAR0) | The global GTT |
|---|---|---|
| displayd (`services/display/igfx.c`) | the display engine: the pipes, planes, cursors, sprites and scalers 0x60000-0x7FFFF (PIPESRC 0x6001C, PIPECONF 0x70008, the cursors 0x70080-, the planes 0x70180- and their watermarks and display buffer shares, Gen7's sprite 0x70280-, the pipe scalers 0x68000-0x68FFF, the transcoders and DDI 0x6F000-0x6F8FF, 0x7F000-), the display's interrupts 0x44000-0x444FF (DE_PIPE_IMR/IIR, ERR_INT), the watermarks 0x45000-0x452FF, FBC_CTL 0x43208, CDCLK 0x46000 and the DE PLL 0x46070 (read), the clock gating 0x46520-, the panel's power 0xC7200-, the backlight's PWM 0x48250-0x48254 and 0xC8250-0xC8358, the pcode mailbox 0x138124-0x13812C | from igfx_first to the top: the cursor (the last 4 entries), the video's 8 slots, the windows' slots, the second screen buffer's (Gen9: from (N - 512 - 8192 - 24576 - 4096 - 512) & ~511; Gen7: 13312 entries under the top); the firmware's screen (its entries in the aperture's bottom: igfx and gpud only read them) |
| gpud (`services/gpud/intel_*.c`) | PCI command's bus mastering (only if off); forcewake (Gen7 FORCEWAKE_MT 0xA188 or FORCEWAKE 0xA18C; Gen9 render 0xA278, GT 0xA188, media 0xA270; their acks read: 0x130040, 0x130090, 0x0D84, 0x130044, 0x0D88; ECOBUS 0xA180 and the GT's thread status 0x13805C read); Gen9 Atom's PPAT entry 0 (GEN8_PRIVATE_PAT_LO 0x40E0: its snoop bit); the blitter 0x22000-0x223FF (its ring, MI_MODE, HWSTAM, INSTPM, RING_MODE, Gen9's ELSP, CSB, CONTEXT_CONTROL, RESET_CTL, HWS_PGA); Gen7's blitter status page BLT_HWS_PGA_GEN7 0x4280; GDRST 0x941C (the blitter's bit only: its reset); the faults' registers 0x4094/0x4294 and 0x4B10 (read); the GT's power and clock, read (RPNSWREQ 0xA008, RPSTAT1 0xA01C, RP_CONTROL 0xA024, RC_STATE 0xA094, Gen9's PG_ENABLE 0xA210 and power wells' status 0xA2A0, GT_CORE_STATUS 0x138060, RC6's residency 0x138108, RP_STATE_CAP 0x145998 or Atom's 0x138170), written only under the round's switches, journaled: RC_CONTROL 0xA090 (gpubltrc6), PG_ENABLE (gpubltpg); later the video engine 0x12000-0x123FF and BSD_HWS_PGA_GEN7 0x4180 (MFX, below) | its window: 32768 entries (128 MB) from the GTT's half (at least 512 MB: above any aperture), entries 262144-294911 on the TravelMate (1-1.125 GB), 524288-557055 on the Y11 if its GTT is 8 MB (2-2.125 GB; its probe logs it); saved at its start, every entry the dummy page, given back at the end. And, for the GTT's test only, one aperture entry 2 MB above the screen's end, given back at once |

Both write GFX_FLSH_CNTL (0x101008, the GTT's TLBs flushed: a trigger).
gpud reads displayd's plane registers (DSPCNTR, DSPSURF, DSPSTRIDE,
PIPESRC) only to find the screen in the GTT. igfx.c needs no change:
neither reaches the other's range. If igfx's slots ever grow downwards,
gpud's probe refuses a window that would reach them (it computes
igfx_first as igfx.c does).

### gpud's Intel core

- **The probe** (no switch: nothing written): the device, BAR0 (registers
  in its first 2 MB, the GTT at +2 MB on Gen7, +8 MB on Gen9), BAR2 (the
  aperture), GMCH_CTRL decoded (Gen6/7: GTT 9:8 in MB, stolen 7:3 x 32 MB;
  Gen8+: GTT 7:6 as 1 << n MB, stolen 15:8), BDSM (the stolen memory's
  base), the shown planes' surfaces (where the screen is in the GTT, its
  first entry: valid, in stolen memory), the window and igfx's part, the
  window's entries as found, forcewake's registers and the blitter's as
  found (read without forcewake: their values may read 0 under RC6).
- **Forcewake** for every register of the GT, held only from a batch's
  hand-over to its end (the GT may sleep in RC6 between): Gen7 the
  multi-threaded register when the firmware set it up (ECOBUS' bit 5),
  else the single one (i915's intel_uncore_fw_domains_init); Gen9 its
  three domains, i915's fallback pulse if an ack does not come; every wait
  50 ms at most.
- **The journal**: each register's value before gpud's first write, given
  back at the end, the last written first; masked registers (the bits'
  mask in their top half) by their bits, written back as masked writes.
- **The window**: its entries saved, then each the dummy page. A page is
  mapped as Gen7's 32-bit entry (address 31:12, 39:32 in 11:4; LLC-cached
  for RAM, the GT coherent with the processor through the LLC; uncached
  for the screen's stolen memory, which the display reads from memory) or
  Gen8+'s 64-bit (address | present: the global GTT has no cache bits,
  the PPAT's entry 0 applies, Atom's made snooped). On Gen9 a PPGTT
  aliases the window (execlists run in one: i915's legacy 32-bit layout,
  4 directories, every other entry a scratch table onto the dummy page,
  the tables flushed from the caches: page walks never snoop).
- **Imports**: RAM by its pages; the aperture (the screen) through the
  firmware's entries (each must be valid), its physical pages mapped again
  in the window with gpud's own cache bits (so the firmware's choice for
  the screen does not matter).
- **The GTT's test** (`gpugtt`): a page of RAM in one aperture entry above
  the screen, written through the aperture and read in RAM, then the
  other way; the entry given back at once. It says the entries' format is
  right before any engine reads one.
- Waits on the cycle counter calibrated against the 1 ms clock
  (mynos-7pzz); the log is radeon_core.c's (one gpud.txt).

### The blitter (`gpublt`)

- **Gen7**: its legacy ring (256 KB of RAM in the window: RING_START,
  RING_CTL, HEAD, TAIL; xcs_resume's sequence: stopped, the status page at
  BLT_HWS_PGA_GEN7, HWSTAM masked, INSTPM's sync flush, the ring taken,
  STOP_RING cleared). Refused if the firmware left its PPGTT on.
- **Gen9**: execlists: reset first if not as after one (RESET_CTL's
  handshake, GDRST's blitter bit), RING_MODE's run list on, the status page
  at RING_HWS_PGA, the CSB's pointers reset (entry 0 next); a context of 4
  pages (its status page, then its register state as i915's
  gen8_xcs_offsets: the ring's head, tail, start and control, the batch
  buffers' state, the PPGTT's four directories; CONTEXT_CONTROL with the
  engine context's restore inhibited), its descriptor (valid, privileged,
  legacy 32-bit addressing, its address, id 1) written to the ELSP.
- **A batch** is one gpu/1 submit: an MI_FLUSH_DW invalidating the TLBs,
  its jobs (XY_SRC_COPY_BLT, XY_COLOR_BLT: 32 bits, linear, 8 or 10
  dwords; a 4 KB aligned base and x, y from it, pitches under 32 KB), an
  MI_FLUSH_DW whose post-sync write is the barrier, then the fence, an
  MI_STORE_DATA_IMM through the global GTT into the status page (the
  wait takes the barrier's post-sync word too, whichever the processor
  sees first: both are written once the flush is done, as i915's
  breadcrumb; a batch's first flush writes the fence before, so both
  only grow); the ring's bytes flushed from the caches; the tail (Gen7's register, Gen9's
  context image then the ELSP). A batch is handed over only when the one
  before has ended (its fence, Gen9 the CSB's active-to-idle event): no
  lite restore, so the context's tail is never raced by its own save.
- **A hang**: a batch not done in 200 ms: its state logged, the engine
  stopped and reset, no more jobs; gpu/1's submits refused, waits false:
  displayd gives the GPU up for the session (its own waits are bounded: a
  second) and copies in software.
- **The ladder** (each step logged; a failure stops it, the engine reset,
  nothing offered): the ring (a batch of the barrier and the fence); a 4
  KB fill compared; a 4 KB copy compared; a 100x20 copy between pitches
  512 and 1024, off the pages' starts, compared in and around it; whether
  the GT sees the processor's caches (a source in the cache only, a
  destination's stale lines; caps' bit 64 if not); 2 MB copied four times,
  the best time, against the processor's memcpy of the same.
- **The waits** (the CSB's idle event, a register): spun on the cycle
  counter for their first 400 us, then the 1 ms clock's sleeps
  (`ig_pause`); a batch's fence by its length (`batch_pause`, below).
- **The probe** (after the ladder, forcewake let go; round 29c's ~7 ms a
  batch on the Y11, against 4 us on the TravelMate): six batches of a 4
  KB fill, 20 ms apart (the GT may sleep between, as between displayd's
  frames), each phase on the cycle counter and on the GT's
  RING_TIMESTAMP (calibrated against it; read by the processor at its
  points, and stored by the GT itself with MI_STORE_REGISTER_MEM when the
  batch begins and when its job and barrier are done): the GT's RC state
  before, forcewake asked to acked, ELSP (Gen7: the tail), the GT's
  stamps, then what the processor saw when (active: the CSB, Gen7 the head
  moved; the barrier's word; the fence; idle: the CSB, Gen7 the head at
  the tail); three batches watched spinning, three sleeping 1 ms between
  looks. A line each. Then the service path, gpu/1's own (from the job's
  call to gpud's wait seeing the fence): a 4 KB fill after 20 ms idle,
  two back to back, three 2 MB copies after 20 ms idle each. The GT's
  power and clock logged before and after (read only: the RC state and
  RC6's residency, the power gating, CAGF and RP_STATE_CAP in MHz).
- **Awake while there is work** (rounds 31 and 42: a 4 KB job after 20 ms
  idle in 326 us on the Y11 and 354 on the TravelMate, 6 to 23 with the GT
  awake; both at their lowest clock, 200 and 350 MHz, as the firmware
  leaves them): forcewake is let go 25 ms after its last use, not at once
  (more than a frame at 60 Hz: awake while something moves, asleep on a
  still screen), and until then the GT's highest clock is asked for
  (RPNSWREQ, as i915's gen6_rps_set; the hardware's own limits stay), the
  one found asked for again after. `gpubltslow`: as before, for a round to
  compare. The logic is checked on a PC over registers in memory
  (`tests/gpu/intel-hold-check.c`). A batch is waited for by its bytes and
  the speed the ladder measured: a sleep ends a tick or two of the 1 ms
  clock late, which hid a 0.4 ms copy behind 3. **On the TravelMate**
  (2026-12-31), before and after: a 4 KB fill 15 ms after the last 351 us
  and 5; 2 MB copied in 1239 us and 410 (4.9 GB/s; the processor's memcpy
  8.3). On the Y11 not yet.
- **The variants**, each its own switch so one round compares them,
  everything given back at gpud's end: `gpubltspin` (a word: us, 5000 if
  none: every wait spun that long before sleeping), `gpubltfw` (forcewake
  held from the blitter's up to its end: the GT never in RC6 between
  batches), `gpubltrc6` (RC6 off, RC_CONTROL 0, while gpud's engines are
  up), `gpubltpg` (Gen9: the render's and media's power gating off,
  PG_ENABLE 0). None is on by default until a round says which helps.
- **caps**: copy and fill. The blitter does not scale, convert YUV nor
  blend: those bits stay off (the 3D engine would be another backend's
  work).
- At gpud's end (`again`, `stop`): the engine stopped (Gen9: reset, which
  alone leaves execlists' mode), the window's entries given back, every
  register as found, forcewake let go, bus mastering as found.

### displayd's gpuscreen on Intel

gpuc.c needs nothing Intel's: it imports back (RAM) and the screen (the
aperture: gpud maps the firmware's pages), and copies with job 0. Two
differences, both measured by the round before anything is on by
default:

- **What it saves.** On the Radeon the processor's copy crossed the
  aperture to video memory; on Intel the screen is stolen RAM, written
  through the aperture write-combining: the processor's copy is a memcpy
  into RAM at the memory's speed, so the blitter frees the processor's
  time (displayd's "copying into the screen" in displaytimes) but may not
  make the frame much shorter. The round measures both sessions.
- **Where it applies.** With Intel's planes ready (igfx's video layers,
  the Y11's NV12 plane, the TravelMate's sprite) displayd's copy into the
  screen sets the alpha (the desktop on an alpha plane) or the sprite's
  key colour: not a plain copy, so it stays the processor's and gpuscreen
  changes nothing there. gpuscreen copies only where displayd copies
  plainly (no planes backend: igfxvideo "off", noigfx). The round compares
  the two sessions so.
- On a GT that does not see the caches (bit 64), displayd writes back the
  rows it asks copied (clflush) first: `gscreen_back_cpu`, gpuc.c's
  clean_rows.

Without gpud, without the switches, on a failure or a hang, displayd
copies as before; in QEMU there is no Intel GPU: gpud ends at once, and
displayd's behaviour there does not change.

### The round (tests/hwround/hwround.ml, `gpud_intel_round`)

Where gpud's status says "Intel" (the Radeon's rungs and the UVD's step
left out there): the probe; gpugtt; gpugtt and gpublt; each `gpud again`
and gpud's lines in round.txt ("the GTT's test: ... right", "the
blitter's ring: a batch's fence ... in N us", the fill's, the copies',
the caches' and the 2 MB copy's lines with MB/s against memcpy; the
probe's phases and service path). Then the variants' rungs, each with
the blitter's lines: gpubltspin, gpubltfw, gpubltrc6, gpubltpg (Gen9
only: "not applicable" on Gen7), all of them at once. With the
blitter up and displaytimes on the stick: two sessions with igfxvideo
"off", without the GPU and with gpuscreen, displayd's "times (10 s)"
lines in each (and its "gpud:" lines: the imports, "its copies by the
GPU"); igfxvideo given back; then no switch, gpud again, a session.

### The media engine: H.264 decode (MFX) for mediad (the plan)

decode/1 (services/media/decode1.h, its server decode1srv.c) and the
H.264 parser (h264parse.c) are mediad's session's (media.md, choice 11);
the Radeon's UVD is their first hardware backend (radeon_uvd.c, a gpud
module). Intel's MFX is a second, on this core, after the blitter's round:

- **A module of the Intel backend**, `intel_mfx.c` (switch `gpumfx`), as
  radeon_uvd.c is the Radeon's: gpud.c's Intel branch gets a module table
  like the Radeon's (`ig_module_mfx`, weak), up after the blitter, down
  before the core gives back. It serves decode/1 from its own thread
  (decode1srv.c's d1_serve), includes h264parse.c, and is left out with
  MEDIA_PATENTED=0 (as the UVD's module). Layout NV12, Baseline (the
  constrained one), Main and High, 8 bits, 4:2:0, progressive frames,
  1920x1088 at most on both.
- **The engine**: the video command streamer (VCS, 0x12000), as the
  blitter's code with the engine's base and status page a parameter
  (Gen7: its legacy ring, BSD_HWS_PGA_GEN7 0x4180; Gen9: execlists, a VCS
  context in the same layout, the media forcewake domain), MI_FLUSH_DW
  with MI_INVALIDATE_BSD. First rung: its ring's fence alone, as the
  blitter's.
- **A picture** (intel-vaapi-driver's gen7_mfd.c and gen9_mfd.c, MIT, and
  the Ivy Bridge Vol. 2 part 3 "MFX", Kaby Lake's Vol. 2a and Vol. 8
  media: the same commands, Gen9's longer, 64-bit addresses and their
  MOCS): in VLD (long) mode, MFX_PIPE_MODE_SELECT; MFX_SURFACE_STATE (the
  target NV12, Y-major tiled: the MFX writes no linear surface; pitch on
  128 bytes, the chroma's rows on 32); MFX_PIPE_BUF_ADDR_STATE (the
  target as the post-deblocking output, the intra and deblocking row
  stores, the 16 references' surfaces); MFX_IND_OBJ_BASE_ADDR_STATE (the
  bitstream); MFX_BSP_BUF_BASE_ADDR_STATE (the BSD/MPC and MPR row
  stores); MFX_QM_STATE (the SPS's and PPS's scaling lists, h264parse's
  sl4, sl8); MFX_AVC_IMG_STATE (the frame's size in macroblocks, the
  PPS's flags); MFX_AVC_DIRECTMODE_STATE (each reference's direct
  motion-vector buffer, the POCs); then for each slice MFX_AVC_REF_IDX_STATE
  (lists 0 and 1, from the slice header and h264_references),
  MFX_AVC_WEIGHTOFFSET_STATE (explicit weighted prediction),
  MFX_AVC_SLICE_STATE, MFD_AVC_BSD_OBJECT (the slice's data, the first
  macroblock's bit offset); the barrier and the fence, 500 ms at most.
- **The DPB** in gpud's memory (the window: 17 surfaces of NV12 tiled
  plus their direct-MV buffers, ~3.2 MB each at 1080p: 56 MB, which the
  128 MB window holds beside displayd's ~16 MB), the parser's references
  mapped to them; pictures out in display order as the UVD's module does
  (its reorder logic reused: the same parser, the same server).
- **Into the client's slot**: the tiled NV12 detiled into the slot
  (linear NV12, decode/1's) by the blitter, which reads Y-major tiles on
  Gen6+ (BCS_SWCTRL's source-tiling bit, 0x22200: one more register of
  gpud's), the Y plane at 8 bits, the chroma at 16; by the processor where
  the blitter is not up. Then mediad shows it: the Y11's NV12 plane takes
  it as it is; the TravelMate's sprite takes YUYV (mediad converts, as
  today).
- **Checked** as the UVD's: mediatool's MEDIATOOL_CHECK picture by
  picture against openh264 on the round's clips, then Orpheus through
  mediad; a hang or a wrong picture: decode/1's error, mediad back to
  openh264 for the stream.
- Its own bead, after the blitter's round says the engines' common path
  (forcewake, the window, the ring or execlists, the fences) works on both
  machines.

### What a round may say first

The least sure, in order: Gen9's execlists without a lite restore (that
the CSB says idle after each batch, and that the context image's ring
registers load with the engine context's restore inhibited); the PPGTT
(that the directories in the image are loaded, and the scratch tables);
whether Atom's GT snoops with the PPAT's entry 0 so (the caches' test
says); forcewake on the TravelMate (multi-threaded or not); the
blitter's 4 KB aligned bases with x, y offsets. Each has its line in
gpud.txt.

## The Pis' V3D (mynos-rawl.7)

A Raspberry Pi's 3D engine is a part of its own: the V3D, 4.2 on a Pi 4
or 400, 7.1 on a Pi 5 or 500, apart from the display's hardware (the HVS,
displayd's), which scales and combines windows already. So gpu/1's copies
and fills are worth little on a Pi: what the V3D is for is 3D. This is its
first step, in gpud as the PCs' engines (one service owns a GPU), as its
third backend: `v3d.c`, `v3d_cl.h`.

**On by default** (the owner, 2026-12-30), on a Pi 4, 400, 5 or 500, its tests at
the first program's use, not at gpud's start: a V3D that stopped the board
would do it at every start otherwise, and the disk with the switch is not
there yet then. `/etc/drivers/gpuv3d` with the word `off` turns it off,
read at each use.

**Its tests** (`gpud again` runs them at once), 89 ms on a Pi 500: a
ladder, each rung logged and every wait bounded:
the clock and the power; its identity; its MMU; a tile filled; a picture
whose edges are not tiles', in a wider one; one through the binner; a
whole screen, timed; a write outside its memory, that must be caught, and
a reset. Every pixel is compared, those around the picture too. Then it is
off again, until a program's session; `caps` (gpu/1's) says no jobs. Until
then it is only named: none of its registers is touched.

**A filled picture, no shader.** The V3D draws tile by tile in a memory of
its own: a clear is that memory filled and stored. The control lists are
Mesa's for a clear; `v3d_cl.h` has no hardware in it, so a PC can build
them and decode them against Mesa's `v3d_packet.xml`.

**Its MMU is ours.** The V3D sees 4 GB of its own addresses by a table of
4 KB pages: a job reaches only what was mapped for it. An address not
mapped ends the job; a reset brings the V3D back. Programs' command lists,
later, rest on this. Memory is shared uncached: it sees no processor's
cache.

**A board that would stop.** A register read without clock or power may
never end, and the whole board with it. The ladder runs with the Pi's own
watchdog set to 15 s: the board restarts by itself, and tries again only
when a program wants 3D again. A new board: from a one-time start
(`pistatd tryboot`).

**On a Pi 500** (2026-12-30): V3D 7.1, 12 QPUs, 1150 MHz; all the rungs
passed; 1920 x 1080 filled in 1.57 ms, 5.3 GB/s. The interrupts are not
used yet: the ladder polls.

**On a Pi 400** (2026-12-31): V3D 4.2, 8 QPUs, 500 MHz; all the rungs passed
at the first try; 1920 x 1080 in 1.53 ms, 5.4 GB/s. Then, off after its tests
and on again for the first program, it stopped the board, the watchdog off
by then. A Pi 4's V3D is behind two bus bridges, and they must be closed
before its power goes (as Linux does), not only before a reset. Now also the
first reads after each start are done with the watchdog on.

The interrupts are not used by programs' jobs either, yet (render/1 below).

## render/1: a GPU's 3D engine for programs (mynos-rawl.8)

gpu/1 is rectangles, for drivers. Programs draw in 3D through Mesa, whose
driver for each GPU is user space: it compiles the shaders and writes the
GPU's own commands. What it wants of the system is small: memory the GPU
sees, jobs, fences. That is `render/1`, served by gpud (`render.c`) as
`render`; a GPU gives it a backend (`render.h`), the V3D's is `v3d.c`.

**What is common, what is the GPU's.** Common: sessions, buffers, addresses,
jobs, fences. The GPU's own: a job's words, opaque here, and the identity
numbers Mesa's driver asks for; `open` says the device's name, by which
Mesa takes its driver. The common interface for programs is OpenGL (or
Vulkan), above Mesa, never render/1.

**The requests.** A connection is a session; its end gives all back.

| | |
|---|---|
| 0 `open ()` | a token, the device, its identity, the addresses' end; then a shared page: the last fence done, the jobs lost |
| 1 `create (bytes, address or 0)` | a buffer, zeroed, at the address asked or one chosen: a handle, its address |
| 2 `map (handle)` | then its memory, shared and uncached (`MYNOS_IPC_SHARED`, `MYNOS_IPC_UNCACHED`) |
| 3 `close (handle)` | once the jobs asked before are done |
| 4 `submit (engine, fences to wait for, words)` | a fence: a number, rising |
| 5 `wait (token, fence, ms)` | done or not, jobs lost; on any connection: one thread waits, another draws |

**An address space each.** Every session has its own GPU page table: its
jobs reach its buffers and nothing else, whatever their words say, so gpud
checks no commands. (Linux's v3d has one table for all.) Between two
sessions' jobs the caches are emptied by the first's table, then the table
is changed.

**Pages do not go from a program to another that lives.** What a program
has mapped cannot be taken from it: the pages of a buffer it closed are
its own to have again, and others' only after its end. (A child it forked
keeps them mapped after it: known, not closed.)

**A job that hangs** or faults (an address not its own; a second without
progress; ten seconds in all): the engine is reset, the fence is done, the
count of jobs lost rises: Mesa sees it as Linux's reset counter.

**For other GPUs.** Checked against Mesa's Intel driver (iris: its
`iris_kmd_backend`, whose newest kernel side, xe, is create, map, bind at
an address the program chose, submit on a queue, fences): the same shape.
What will be added when a backend needs it, not before: where a buffer
lives (video memory or not) and whether it sees the processor's caches, as
arguments of a new create; a buffer of several pieces of memory, over the
16 MB one piece has now (inside gpud: the protocol says nothing of
pieces); a queue for each engine, for which submit names the fences
already. A GPU with no page table for each program (a Radeon Palm's
generation, as far as known) cannot serve render/1 to every program: its
commands would have to be checked, or its programs trusted.

**The program's side**: `ports/mesa/mynos_drm.c` in the place of Linux's
libdrm. The package `mesa` (`ports/mesa/package`) is shared libraries, one
Mesa for all programs.

**Windows without X.** `eglCreateWindowSurface` takes a `struct
mynos_egl_window` (`mynos_egl.h`): the size, the pixels, a call that shows
them. The window stays the program's or its toolkit's, made with display/1
as any other; Mesa (a patch of its smallest platform, "surfaceless") knows
nothing of display/1, and copies each picture to those pixels. Turning a
triangle at the screen's rate on a Pi 500, resized (2026-12-30).

**X programs** have their GLX from `libGL` (VirtualGL, over the same
Mesa), Xmynos unchanged: Mesa's `glxgears`, as it is, turns on a Pi 500 at
some 240 frames a second, each copied to its window (2026-12-30).
Mesa's Vulkan driver asks more of the fences: later.

**Now**: after the self-tests (above); the engine has its clock only while a program has a session. gpud looks at the V3D's
registers for a job's end (spinning a millisecond, then each millisecond):
its interrupts are to come (mynos-rawl.10).

**Run on a Pi 500 (2026-12-30, V3D 7.1)**, Mesa 26.3.3 unmodified, OpenGL
ES 3.1 (`tests/render`, `ports/mesa`): a triangle, the same picture to the
last bit as Mesa's under Linux on a Pi 4 (V3D 4.2); a texture and its
smaller copies, a compute shader, a scene of 2 million triangles, every
result right; two programs' windows turning together, one alone at the
screen's rate, its pictures copied to the window (2 ms at 480 x 480); a
third program's jobs outside its memory lost, the two others going on.

**And on a Pi 400 (2026-12-31, V3D 4.2)**: the same triangle to the last bit,
`more` and `rendertest` all right, a window at the screen's rate, glxgears at
95 frames a second (a Pi 500: 225 to 247).

**Uncached for the program too.** The first drawings were lost: the kernel
gave the receiver of a shared page a cached mapping of the driver's
uncached one, and what Mesa wrote stayed in the processor's caches. mediad
relies on that (a video decoder reads its pictures again, and writes the
caches back itself), so it stays what `MYNOS_IPC_SHARED` does; a sender
asks for the other with `MYNOS_IPC_UNCACHED`.

## Licences

The V3D backend: the registers and the order of things from Linux's v3d
and bcm2835-power (GPL-2.0-or-later), the packets from Mesa's
src/broadcom (MIT); rewritten, no firmware of its own.


The Intel backend from Intel's public PRMs (Ivy Bridge, Skylake, Kaby
Lake) and Linux's i915 (MIT): the registers' and commands' names and
values (`intel_regs.h`), forcewake's sequence, the PTE encodings, the
private PPAT's snoop bit, the legacy ring's and execlists' bring-up, the
context image's layout; no firmware.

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
