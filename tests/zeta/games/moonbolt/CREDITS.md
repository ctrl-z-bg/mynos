# Moonbolt: the art's sources

Moonbolt's pictures are Kenney's: `levels.py` builds the levels and the
tile sheet (`tiles.png`, the tiles the levels use), `convert.py` the
sprites, from the originals in `src/`.

| File in `src/` | What Moonbolt makes of it | Author | Licence | Source |
|---|---|---|---|---|
| `kenney_1bit_platformer.png` (the pack's `monochrome_tilemap_transparent_packed.png`) | the ground (the rock), the floating platforms, the crates, the spikes, the trees and grass, the sign, the exit door; the hero (the round-eared creature), the crabs, the blobs, the bats, the gems, the puffs | Kenney (www.kenney.nl), "1-Bit Platformer Pack" | CC0 (public domain); `kenney_license.txt` | <https://kenney.nl/assets/1-bit-platformer-pack> |

Made for Moonbolt (MIT, as the other examples): the levels (`levels.py`:
`level1.csv` to `level3.csv`, `spawns.csv`, `flags.csv`; the title scene
`title.csv` and its big letters), the moonbolt
(`bolt.png`), the converters.

## The music

The songs are AureolusOmicron's, made AY songs (`*.mml`, three channels:
the lead, a second part, the bass) by `midi2mml.py` from the pack's MIDI
files (`src/music/`).

| File in `src/music/` | Moonbolt's song | Author | Licence | Source |
|---|---|---|---|---|
| `rpgchip01_title_screen.mid` | the title (`title.mml`) | AureolusOmicron, "15 Melodic RPG Chiptunes" | CC0 | <https://opengameart.org/content/15-melodic-rpg-chiptunes> |
| `rpgchip11_airship.mid` | level 1 (`level1.mml`) | as above | CC0 | as above |
| `rpgchip08_castle_on_the_mountain.mid` | level 2 (`level2.mml`) | as above | CC0 | as above |
| `rpgchip13_battle_1.mid` | level 3 (`level3.mml`) | as above | CC0 | as above |
| `rpgchip15_game_over.mid` | game over (`over.mml`) | as above | CC0 | as above |
