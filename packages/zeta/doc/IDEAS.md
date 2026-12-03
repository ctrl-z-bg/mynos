# Zeta: ideas

Forms that SPEC and LIBRARY described but that no game has needed, taken
out of the design when Zeta 0.6 was checked against what zt builds (the
owner's choice, 2026-12-03: 0.6 builds what the ports of msxdsl's games
and kits need; what none of them uses comes here). Each entry says what
it was, where it was described, and why it left. A port that needs one
brings it back into SPEC or LIBRARY with its implementation.

## Tools

- **A static estimate of each frame's cost** (`zt build --report`: the
  cost per frame of every object, actor and behaviour declared, per
  machine, with LIBRARY's (m) and (s) figures; a warning when a frame
  does not fit). SPEC Part C ("The cost changes from machine to
  machine"), LIBRARY's head. Left 2026-12-03: costs are measured, by
  `zt profile` (T-states a frame by routine) and the scenarios'
  `# cost: N`.
- **`--report`'s warnings from that estimate:** a Scroller cells on the
  ZX asked by `follow … max` or `auto` for more than its step (SPEC Part
  C, LIBRARY L5); how many of the Spectrum's software sprites keep ahead
  of the beam, by y (LIBRARY L27). Left with the estimate.
