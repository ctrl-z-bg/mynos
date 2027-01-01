(* The Z80 core's build for the MSX (packages/retro/z80.ml): without
   contention, which an MSX never has; ocamlopt drops its tests from
   every memory cycle (2% of msx 2.16's time, mynos-frmu.1). The M1 wait
   states are msx.ml's, counted by the instruction. *)
let contention = false
