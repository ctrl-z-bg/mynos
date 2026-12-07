# Starvein: the art's sources

Starvein's pictures are made from free asset packs by `convert.py`
(the originals it reads are in `src/`): colours brought to the TMS9918's,
two colours a row of 8 pixels in the tiles, the sprites one or two
colours, the bosses brought to 48 x 48.

| File in `src/` | What Starvein makes of it | Author | Licence | Source |
|---|---|---|---|---|
| `master484_ships.png` | the player's ship, the enemies (three kinds, flipped to face left), the explosion, the power-up | Master484 (M484 Games), "16*16 Ship Collection" | CC0 (public domain) | <https://opengameart.org/content/1616-ship-collection> |
| `ansimuz_warped_caves.png` | the caves' tiles (the rock, its edges above and below, the crystals), coloured for each stage | Luis Zuno (@ansimuz), "Warped Caves Pixel Art Pack" | CC0 on OpenGameArt; the pack's own file says CC-BY 3.0: credited here either way | <https://opengameart.org/content/warped-caves-pixel-art-pack> |
| `mieki256_enemy03_48x48.png` | the first boss (the Warden) | mieki256, "Sci-Fi Shoot 'em up object images" | CC0 | <https://opengameart.org/content/sci-fi-shoot-em-up-object-images> |
| `mieki256_enemy_large_canon.png` | the second boss (the Maw), halved | mieki256, as above | CC0 | as above |
| `mieki256_enemy01.png` | the third boss (the Queen), to 48 x 48 | mieki256, as above | CC0 | as above |

## The music

The songs are Jan125's, made SCC songs (`*.mml`) by `midi2mml.py` from
the pack's MIDI sources (`src/music/`): the doubled parts taken once, a
lead, a second part, the bass and the drums on the SCC's five channels.

| File in `src/music/` | Starvein's song | Author | Licence | Source |
|---|---|---|---|---|
| `jan125_intro.mid` | the title (`title.mml`) | Jan125, "Stereotypical 90's space shooter music" | OGA-BY 3.0: credit, and a link to the page | <https://opengameart.org/content/stereotypical-90s-space-shooter-music> |
| `jan125_level1.mid` | stage 1 (`stage1.mml`) | as above | as above | as above |
| `jan125_level3.mid` | stage 2 (`stage2.mml`) | as above | as above | as above |
| `jan125_level5.mid` | stage 3 (`stage3.mml`) | as above | as above | as above |
| `jan125_boss.mid` | the bosses (`boss.mml`) | as above | as above | as above |
| `jan125_start.mid` | a stage cleared (`clear.mml`) | as above | as above | as above |
| `jan125_death.mid` | game over (`over.mml`, its first 16 beats) | as above | as above | as above |

Made for Starvein (MIT, as the other examples): the caves' maps
(`caves.py`: `map1.txt` to `map3.txt`), the waves of enemies, the hud's
tiles, the shot, the star field, the converters.
