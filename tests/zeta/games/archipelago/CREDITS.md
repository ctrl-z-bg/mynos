# Archipelago: the sources

The pictures are made from Kenney's Pixel Shmup by `convert.py` (the
originals it reads are in `src/`): a palette of 15 of the V9938's 512
colours from the pack's 22 (`palette.pal`, with `dusk.pal` and
`night.pal` the same art at dusk and at night), the terrain's cells, the
planes (32 x 16, two sprites wide), the bosses (the big planes at twice
their size, on a margin of sea), the shots, bullets, explosions,
power-ups, ground units and digits.

| File in `src/` | What Archipelago makes of it | Author | Licence | Source |
|---|---|---|---|---|
| `kenney_tiles.png` | the terrain (sea, islands of grass and sand, trees, houses, flags), the shots, bullets, explosions, power-ups, tanks, turrets, the hud's digits | Kenney (www.kenney.nl), "Pixel Shmup" | CC0 | <https://www.kenney.nl/assets/pixel-shmup> (also <https://opengameart.org/content/pixel-shmup>) |
| `kenney_ships.png` | the player's plane, the enemies' planes (turned to fly down), the bosses | as above | CC0 | as above |
| `kenney_license.txt` | the pack's licence | | | |

## The music

The songs are Jan125's, made SCC songs (`*.mml`) by `midi2mml.py`
(Starvein's) from the pack's MIDI sources (`src/music/`).

| File in `src/music/` | Archipelago's song | Author | Licence | Source |
|---|---|---|---|---|
| `jan125_credits.mid` | the title (`title.mml`) | Jan125, "Stereotypical 90's space shooter music" | OGA-BY 3.0: credit, and a link to the page | <https://opengameart.org/content/stereotypical-90s-space-shooter-music> |
| `jan125_level2.mid` | stage 1 (`stage1.mml`) | as above | as above | as above |
| `jan125_level4.mid` | stage 2 (`stage2.mml`) | as above | as above | as above |
| `jan125_finished_long.mid` | stage 3 (`stage3.mml`) | as above | as above | as above |
| `jan125_boss.mid` | the bosses (`boss.mml`) | as above | as above | as above |
| `jan125_start.mid` | a stage cleared (`clear.mml`) | as above | as above | as above |
| `jan125_death.mid` | game over (`over.mml`, its first 16 beats) | as above | as above | as above |

Made for Archipelago (MIT, as the other examples): the map (`islands.py`:
`level.csv`), the waves (`waves.py`: `waves.csv`), the sea's glints (the
cells after Kenney's in `cells.png`: marks on his sea in palette entries
14 and 15), the clouds (`clouds.png`), the converters. To make room for
the glints the pack's colours are merged into 13 (one red and one dark
yellow fewer).
