# Orpheus

MyNOS's media player, in OCaml: named for the musician of the myths,
whose songs moved stones and trees, and who went down to the underworld
for Eurydice.

    pkg install orpheus
    orpheus                      the media of /disk, to choose from
    orpheus /disk/Music          a folder's media
    orpheus song.mp3             a file, playing

## What it plays

What MyNOS's media service, mediad, decodes: MP3, Ogg (Vorbis, Opus,
FLAC), Opus, FLAC, AAC (M4A), WAV; and video in WebM and MP4 (VP8, VP9,
AV1, H.264), its pictures in the window, in step with the sound.

## Using it

- **Play** and **Pause** (Space), **Stop** (S: back to the start).
- The bar above the buttons shows where it is; a click there goes there.
  Left and Right go five seconds back or on.
- The volume: **-** and **+**, a click on its bar, or Up and Down.
- **List** (L) shows or hides the folder's media; a click plays one.
- **Open** (O) chooses a file anywhere.
- F shows a video alone, without the controls; Q quits.

## How it works

Orpheus reads the file and feeds its bytes to mediad in a thread of its
own; mediad decodes them, plays the sound through soundd, and puts a
video's pictures, each at its time, in a ring that Orpheus's window
shares. A seek asks mediad where to feed from. Files are held whole by
mediad, so they can be 64 MB at most for now.
