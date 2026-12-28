# Knossos, what I did

Dec 28, 2026 · Alessandro Tommasi

Knossos is an isometric adventure for the ZX Spectrum 128K, made between 28 November and 24 December 2026 with an AI coding assistant, Claude. The first ten days went into Zeta, Cesare’s and my game language, in which it is written; Zeta’s isometric engine followed on 9 December, and the game itself took the sixteen days after.

I designed the game and its mechanics, down to the duel frame by frame. I directed its art to the pixel and its sound to the note, and I pointed to the techniques that made it all fit in 128K. The AI wrote most of the code, to my direction.

In the game, Theseus enters the Minotaur’s labyrinth with Ariadne’s thread, finds how to fight the beast, duels it and flees the falling palace. It follows the tradition of Ultimate’s Filmation games (Knight Lore), and it is free on itch.io as a snapshot, a tape and a turbo tape, with a printed-style manual.

This document sets out who did what. It draws on the project’s own records: 172 commits on the game, each naming whose idea it carries out, the issue tracker, and the conversations in which the game was made.

## Who did what

The game design and the art direction are all mine. On the itch.io page’s AI disclosure I put the code at about 20% mine and the art (pictures, music and sound) at about half and half. My 20% of the code is direction: what to build, how to store it, how to make it fast. The AI designed and wrote the rest. The pictures and tunes I supplied were made with generative AI tools from my prompts and briefs, then retouched and edited by me.

| Area | My part | The AI’s part |
| --- | --- | --- |
| Concept and design | The story, the three parts (labyrinth, duel, escape), every mechanic chosen and shaped by me, some first proposed by the AI: the close-ups, Hermes, the bones, the gates and their maps, the map, the pool, the captives | Options when I asked for them and proposals of its own (the first duel ideas, the crane dance, Daedalus’s shell), worked out in numbers |
| The duel | Its mechanics frame by frame: parries and blows high and low, the openings, the timings and windows, the Minotaur’s moves | The code, and the duel tests run with my values |
| Faithfulness to the myth | Accuracy to the legend and to Minoan art: Ariadne’s clew, not a spool; the Minotaur’s hooves; black-figure on terracotta | Research when I asked what the legend offered |
| Pictures | Direction for every picture, reviewed pixel by pixel: colours and attributes, outlines, proportions, the font letter by letter, the HUD’s layout almost to the pixel. I supplied the loading and end screens, the close-ups, the duel’s fighters and Theseus’s walk there, his swimming frames, Ariadne in the courtyard and the captives, generated with an image tool from my prompts and retouched by me pixel by pixel | Drawing the labyrinth’s blocks and objects and Theseus walking in it, to my notes, and redrawing until I approved |
| Music | The death and victory cues, the underwater tune and the labyrinth tune’s revisions, generated with an AI music tool from my briefs and edited by me. For every tune: which voice on which channel, the instruments, how they fade in and by how much, the echo played on the AY | The first labyrinth tune, the duel, escape and close-up tunes, from my briefs; the player that plays them |
| Sound effects | Every one retouched by ear, saying what each should sound like and what was wrong | Making them on the AY chip until I approved them |
| Memory and speed | The techniques: compression, run-length encoding of the duel’s frames (they were so similar), Knight Lore’s way of storing pictures, the dark rooms’ light done with attributes alone | Carrying them out and measuring the savings |
| Words | Many of the messages and cards, every line approved | Drafts of the rest |
| Manual | Its style, what it tells and hides, its pictures, many lines | The text drafted to my direction, the layout, the PDF |
| Code | The big technical choices I steered: Knight Lore’s ways, compression, light by attributes, what may move between banks | Designing and writing the rest: the labyrinth generator, the isometric engine, the bank layout, the turbo loader, the test harness, in Zeta and Z80 assembly |
| Testing | The playtests that found most gameplay problems | 92 automatic test scenarios, kept passing after every change |
| Release | The decisions, the itch.io page and its text | The builds, the uploads, the devlog post on my word |

Knossos is written in Zeta, our language for 8-bit games inside the MyNOS project, Cesare’s and mine, begun on 28 November 2026. Cesare’s work in its first ten days laid its foundations: the language’s design (its SPEC and LIBRARY), its Z80 assembler, the compiler and its MSX and Spectrum targets. Zeta, like the game, was designed by us and implemented with AI. Its isometric engine and the 128K features the game uses were added to it for Knossos.

## Development history

Knossos grew in three steps over four weeks. First Zeta, our language for 8-bit games, from 28 November: about ten days building and honing it. Then, on 9 December, Zeta’s isometric engine and a six-room demo called Lore. On 10 December I turned Lore into Theseus’s story, and every part after that grew out of my requests and my playtests.

| Dates | Work |
| --- | --- |
| 28 Nov to 7 Dec | Zeta, our game language |
| 9 Dec | Zeta’s isometric engine, the Lore demo |
| 10 Dec | Lore becomes Knossos |
| 10 to 12 Dec | The labyrinth, the duel, the escape |
| 12 to 13 Dec | Gates and close-ups |
| 13 to 15 Dec | Music and sound |
| 16 Dec | The manual, the turbo loader |
| 17 to 18 Dec | Dark rooms, captives, the pool |
| 19 to 20 Dec | The map and the balance |
| 21 Dec | The escape reworked |
| 22 Dec | Released on itch.io |
| 24 Dec | The first bugfix, and a devlog post |

My playtests: 10, 13, 18, 20, 21, 23 and 24 December.

Each playtest set the work that followed: the 13 December one moved the Minotaur’s chamber and changed his call, the 18 December ones brought the harder labyrinths and the map, and the 24 December one found the first bug after release.

## The decisions I took

Each row is a decision we reached through rounds of proposals, builds, playtests and corrections. These are not all of them or as detailed as they were, but they cover the main things. Example of “minor things”: how scrolls appear in the HUD, pixel by pixel, or what ornament to give the maps. These were all determined by me.

| Date | Part | What we decided |
| --- | --- | --- |
| 24 Dec | Labyrinth | The map opens only from the floor; on top of a larnax, holding FIRE jumps instead. Fixed, tested, uploaded and announced in a devlog |
| 23 Dec | Title | The title’s call in two lines: EXPLORE AND FIND HOW TO FIGHT / THE MINOTAUR AT ITS HEART |
| 22 Dec | Release | Free on itch.io, downloads only; CRT screenshots; the AI disclosure and its figures; the manual shipped with the game files |
| 22 Dec | Duel | A hint when the right blow meets the wrong kind of Minotaur |
| 18 to 22 Dec | HUD | Its layout, icons and colours, nearly to the pixel: Ariadne’s clew for the spool, the tablet in dark red clay with a cyan seal, the sword, Hecate’s torch as a bronze cup with its flame, Minos’s ring, every message white |
| 21 Dec | Escape | Rubble on the thread’s own door; ways round planned into the labyrinth instead of digging; Athena’s spear showing the way round and gone once back on the thread; captives met there following Theseus out; the rooms dark as on the way in |
| 19 to 21 Dec | Duel | The balance: the scrolls widen Theseus’s windows, Athena opens the Minotaur during his wind-up; every window, stagger and timing set and set again after play |
| 19 to 20 Dec | Testing | Figures over 1,000 labyrinths; bots playing as a speedrunner, an explorer and a fighter, with targets for how often each thing is found |
| 18 to 19 Dec | Labyrinth | The map: what it shows (where Theseus is, the rooms visited, marks for things of interest), the thread as his memory, what the captives, Poseidon and Daedalus add, opened standing still, none in the escape; the Minotaur moved to the left half |
| 18 Dec | Labyrinth | Harder labyrinths after each win; a life for every four captives; the sword under a hero’s bones and Hecate’s torch, how each is found and shown |
| 17 to 18 Dec | Dark rooms | The light round Theseus: its shape and size, its fringe (a chequer, then a red ring), its colours, attributes alone for speed and memory, at most 5% slower, where the dark begins and how it deepens |
| 17 to 18 Dec | Pool | The underwater section: the pool’s shape and size, water on all four sides, ripples in each block for walls, blue for yellow, a beam of light from above, Theseus swimming, Minos’s ring, its tune and its channels, no Minotaur underwater |
| 17 to 18 Dec | Captives | The thirteen (six youths, seven maidens), what each gives, Ariadne’s crown from one of them, their close-ups and their music, their faces fixed pixel by pixel |
| 16 to 23 Dec | Manual | Its style (Knight Lore’s and Fairlight’s: a story, not instructions), what it reveals and hides, vase paintings instead of screenshots, its cover, many lines rewritten |
| 16 to 17 Dec | Memory | How to fit more: the duel’s similar frames stored as differences, then as runs (RLE); pictures stored and flipped as Knight Lore does, measured before it went in |
| 16 Dec | Labyrinth | 128 rooms instead of 64; a quicker Theseus and jump |
| 16 Dec | Loading | A turbo loader that draws a labyrinth being solved as the game loads |
| 15 Dec | Sound | Every effect reworked by ear: the parry’s clang, the thud, the Minotaur’s cry as a short roar, Theseus’s cry, a Wilhelm-like scream, the rusty lever, the stones’ roll and thud |
| 13 to 15 Dec | Music | The labyrinth tune revised: the bass an octave up on strings, the heartbeat’s attack, the echo on the AY’s third channel, the volumes and fades; the close-up tunes’ mood and level; the victory cue’s bass |
| 13 to 14 Dec | Duel art | The arena as a black-figure vase on terracotta (dotted gradient, curved bands, squiggles, a curtain reveal); new fighters from my sheets; their poses, walk and leap frames |
| 12 Dec | Labyrinth | Close-ups (a quarter screen, the text at once): the fresco, the bones, Hermes’s idol and his winged altar; gates and levers with Minoan maps; Theseus sliding round corners; nothing hidden behind columns |
| 11 Dec | Labyrinth | A new labyrinth each game and a thread sized to it; four scrolls that teach the fight; four kinds of Minotaur; messages letter by letter in a corner; the loading, death and victory pictures; the bones. The duel’s leap over the charging bull, after the bull-leaping frescoes, an idea I had from the start (the AI happened to work it in before I asked), made smoother with more frames |
| 10 to 11 Dec | Duel | The fight: parries and blows high and low, the Minotaur hurt only after a parry, the openings, smoother animation, his hooves as on the vases |
| 10 to 11 Dec | Font | Vase lettering, letter by letter |
| 10 Dec | Courtyard | The courtyard, Ariadne’s place, dress and height, Theseus’s outlined helmet and his walk, the spool that runs out |
| 10 Dec | Design | The game: find the Minotaur, fight him in a section of his own, follow the thread out as the palace crumbles; the colour scheme kept |
| 28 Nov to 9 Dec | Zeta | Our language for 8-bit games, then its isometric engine (see the timeline) |

## How we worked

I directed and the AI built, in a loop repeated hundreds of times over the four weeks:

1. I described what I wanted, in plain words, sometimes with a picture or an example, a tune or a sketch of the numbers.
2. The AI wrote the code, ran the game’s automatic tests and built a snapshot for me.
3. I played it, in the Fuse emulator and on a real Spectrum, and adjusted what was wrong.
4. The AI fixed it, and the loop started again. Nothing stayed in the game without my approval.

A lot of the work was me turning things down -- some of the things AI did itself, or some of those I proposed. Some of the things I told it:

- On the duel, after my new art went in: “OMG we have RUINED the duel. It’s a HOT MESS now.”
- On the Minotaur’s shadow for the chamber’s card: “Nope. Too cartoonish. I just want the shade, no details.”
- On balance figures: “wait a minute: are you computing these numbers on ONE labyrinth layout?!?” After that, every figure came from 1,000 labyrinths.
- On the manual: “why the heck would a diminishing light effect be mentioned in the manual??!”
- On Athena’s help in the escape, which at first sent Theseus “BACK THE WAY I CAME IN”. That of course made no sense.

My direction went down to single pixels, attributes and notes. A few of countless examples:

- “Give her a 1-pixel nose protruding from the slate her face is now, a chin, removing a pixel from the bottom of the slate, and a 1-pixel mouth.”
- The font, letter by letter: “Let’s make the A sides a little more straight... The ‘E’ crossbar, let’s put it in the middle and longer. The F’s crossbar, lower and more straight.”
- Attributes: “Less red on his helmet”, the maiden’s face yellow and not red, the HUD’s tablet “dark red for the tablet, cyan for the symbol”.
- The pool’s walls: “I did not mean long continuous waves I mean small ripples in each block.”
- Sound: the parry was to sound like a clang against his shield; the Minotaur’s cry, which sounded like a laser gun, became his roar shortened, which also saved bytes.
- Memory, on the dark rooms: “I think 1.4kb for darkness is madness. There \*HAS\* to be a better way to achieve the same.” and “I mean, it’s attribute work.”

Ideas also went the other way. When I asked, the AI listed what the legend offered (Ariadne’s crown, the captives, the crane dance, Hecate, Minos’s ring), and I chose which went in and how each works. Daedalus’s false lever came from both of us.

I also set the rules it worked under:

- My pictures are never traced, altered or used to derive new ones. A new picture gets new art.
- Memory on the Spectrum is tight, but a change goes in only if it fits without moving anything else (moving stuff across banks required a lot of testing, so I wanted to have explicit control of that).
- “Make sure you test WELL!!!” Every change was tested before it reached me, and no slower game without figures.

## What the AI did

The AI designed and wrote the implementation: about 9,900 lines of Zeta and Z80 assembly for the game, and 3,300 lines of Python tools for its pictures, music and labyrinths. All of it was written to my direction and checked against my playtests.

- **The game’s code.** The labyrinth generator (128 rooms, new each game), the rooms and their objects, the duel, the escape, the map, the messages, the close-ups, the HUD.
- **Zeta’s new features for the game.** The isometric engine, large sprites, the 128K’s memory banks, the AY music and sound player, the turbo tape loader, and cheats with a poke file for emulators.
- **Fitting it in 128K.** Carrying out the techniques I pointed to (e.g. compression, run-length frames, Knight Lore’s storage, light by attributes) and measuring what each saved, plus packing of its own, such as the messages in byte pairs, as 8-bit games did: 1,671 letters in 1,236 bytes.
- **Tests.** 92 scenarios that play parts of the game and check its memory, run after every change, plus bots that play whole games as a speedrunner, an explorer and a fighter, to check that what we added is actually found.
- **Some of the art.** The labyrinth’s blocks and objects, several tunes and the sound effects, always to my brief and reworked until I approved each one.
- **The manual’s drafts and layout.** It wrote the draft text to my direction and built the PDF; the style, the story and the pictures were my choices.
- **The release chores.** The builds, the uploads to itch.io and the devlog post, each on my word.

## Credits and disclosure

The game is credited to the MyNOS team: Alessandro Tommasi and Cesare Zavattari, as the manual’s last page says. The itch.io page says plainly that AI was used, and how much: the game design is human, about 20% of the code is human, and the art, music and sound are about half and half. I am happy to call the AI a co-author. On a machine like the Spectrum, a game is not only what it does but the clever ways it gets round the machine’s limits. I found some of those ways myself, but the AI found more of them, the way a very smart 1980s coder on the team would have.

The game: [Knossos on itch.io](https://aaaaale.itch.io/knossos). The first bugfix, found by me while playing on 24 December, is in its [devlog](https://aaaaale.itch.io/knossos/devlog/1905703/bugfix-the-map-on-top-of-a-larnax).
