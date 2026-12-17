# Searches for the games' recorded runs

Some scenarios of `tests/zeta/games` play a whole game with a recorded
input (`# input:`), found by a search over the game's moves. A recorded
input belongs to one implementation and one machine: when the game, the
compiler or the emulator changes its timing, the run desyncs and must be
found again. These are the searches, kept here so that it can be done
again (mynos-qe3k).

    tests/zeta/search/run.sh adventure      # adventure.zt, scenario run2 (MSX2)
    tests/zeta/search/run.sh archipelago    # archipelago.zt, scenario run
    tests/zeta/search/run.sh moonbolt       # moonbolt.zt, scenario run (128K)
    BEAM=16 tests/zeta/search/run.sh archipelago

`run.sh` builds the game's ROMs (a Spectrum's snapshot) as
`tests/zeta/game.sh` does (zt, in the dev container), asks run_rom for
its offset (the MSX2's later start), compiles the search to native code
(the dev-x86_64 container's ocamlopt) with packages/msx's modules or
packages/zxspectrum's, and runs it. At the end the run is replayed from
the start as run_rom (run_zx) plays it; the output's last lines
are the scenario's `# frames:` and `# input:`, and what the replay
logged. Then run `ONLY=GAME tests/zeta/run.sh` with the new lines.

`beam.ml` is the beam search, `common.ml` its MSX (each kept run's
machine a state in memory, `Msx.state`), `zx.ml` its Spectrum (a state a
.z80 file and its .ft in `_b/states`, `Spectrum.save_state`, deleted
when no longer kept); every move is played from it for a segment; runs
the game's judge drops (a life lost) are gone, the best ranked are kept,
one for each place (so that a jump and a walk to the same x are not one
run); a segment where none survives backs up a few segments and searches
wider. A state loaded into the machine must resume exactly as the
machine would have run on (mynos-kwex: the Z80's HALT was not in a
state): `tests/msx` checks it.

- `adventure.ml`: segments of 12 frames, nine ways (or standing) or a
  sword stroke (SPACE for 4 frames) standing or facing four ways, runs
  that lose a heart dropped (msxdsl's adventure kit's find_run.py). Its
  guide is the MSX1's run (scenario run), which still wins: the hero's
  room and place after each of its segments. A run ranks by its score,
  its keys, the boss's damage, the waypoints passed, and nearness to the
  next.
- `archipelago.ml`: a move every 16 frames (nine ways or none), fire
  held, runs that lose a life dropped; ranked by lap, stage, phase, the
  boss's damage, power and score; one run kept a place of the ship.
- `moonbolt.ml`: a move every 12 frames (walk right or left, jump,
  fire, both, or stand), runs that lose a life dropped, done at the third
  level's exit; ranked by level, then progress (the view's x and the
  hero's) plus 3 pixels a point of score; one run kept a place (progress,
  height).

Lessons of the earlier searches (doc/JOURNAL-apps.md, 2026-12-05/06):
verify every found run by replaying it from the start; a search that
cannot get on points at a bug in the game or the tools first.
