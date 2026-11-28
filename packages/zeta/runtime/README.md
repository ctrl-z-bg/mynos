# Zeta's runtime

The Z80 routines Zeta's compiler links into a game, a routine at a time
(the `;@@ name` chunks, with `;@deps`, `;@ram`, `;@provides` and the
`;@if MACHINE` blocks).

The `.asm` files and `bios.inc` are msxdsl's runtime
(the sibling checkout `../msx/msxdsl`, its `msxdsl/runtime/`), under the MIT
licence in `LICENSE.msxdsl`, copied at msxdsl commit 03e0fed (2026-10-12).
Zeta's own routines are in `zeta.asm`. Changes to the copied files are
listed here:

- none yet.
