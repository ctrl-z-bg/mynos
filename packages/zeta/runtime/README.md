# Zeta's runtime

The Z80 routines Zeta's compiler links into a game, a routine at a time
(the `;@@ name` chunks, with `;@deps`, `;@ram`, `;@provides` and the
`;@if MACHINE` blocks).

The `.asm` files and `bios.inc` are msxdsl's runtime
(the sibling checkout `../msx/msxdsl`, its `msxdsl/runtime/`), under the MIT
licence in `LICENSE.msxdsl`, copied at msxdsl commit 03e0fed (2026-10-12).
Zeta's own routines are in `zeta.asm`; the ZX Spectrum's in `zx.asm`
(with `zx.inc`), which a ZX target reads with `math.asm` and `zeta.asm`
instead of the MSX's files. Changes to the copied files are
listed here:

- `music.asm`, `rt_music_update`, the parked channel (0x99): msxdsl wrote 0
  into the high byte of the channel's stream pointer (HL is +8 there, not
  +5), so a channel that had stopped read the BIOS ROM 256 ticks later and
  played noise on its tone (a song with an empty channel C does it after
  ~4.7 seconds at T150). The pointer now stays on the parking byte
  (2026-11-29; the same bug is in msxdsl's own copy).
