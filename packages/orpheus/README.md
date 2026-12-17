# Orpheus

MyNOS's media player, in OCaml: named for the musician of the myths,
whose songs moved stones and trees, and who went down to the underworld
for Eurydice.

    pkg install orpheus
    orpheus                      the media of /home/user, to choose from (none
                                 there: the package's sample)
    orpheus /home/user/Music          a folder's media
    orpheus song.mp3             a file, playing (its folder the list)
    orpheus party.m3u            a playlist, from its first

## What it plays

What MyNOS's media service, mediad, decodes: MP3, Ogg (Vorbis, Opus,
FLAC), Opus, FLAC, AAC (M4A), WAV; and video in WebM and MP4 (VP8, VP9,
AV1, H.264), its pictures in the window, in step with the sound.

## Using it

- **Play** and **Pause** (Space), **Stop** (S: back to the start).
- The bar above the buttons shows where it is; a click there goes there.
  Left and Right go five seconds back or on.
- The volume: **-** and **+**, a click on its bar, or Up and Down.
- **|<** and **>|** (P and N, or Page Up and Page Down): the previous and
  the next of the list. At a file's end, the next one plays.
- **List** (L) shows or hides the list: the folder's media, or the
  playlist's (M3U: its paths, relative to it or whole, and its
  `#EXTINF` titles); a click plays one.
- **Open** (O) chooses a file, or a playlist, anywhere.
- The title, the artist and the album are the file's own (ID3, Vorbis
  comments, MP4's, Matroska's), or else its name.
- F shows a video alone, without the controls; Q quits.

## How it works

Orpheus reads the file and feeds its bytes to mediad in a thread of its
own; mediad decodes them, plays the sound through soundd, and puts a
video's pictures, each at its time, in a ring that Orpheus's window
shares. mediad holds only a window of a long file, and says where it
wants the bytes next (a seek, an index at the file's end): files of any
length play, and seek.

Where the display controller can show a video itself (a Raspberry Pi 5,
from MyNOS 2.1: displayd's video layers), Orpheus asks for a layer over
its picture and mediad sends it the pictures as decoded: the controller
scales them and turns them into colours, and Orpheus draws only its
controls. Elsewhere, or on an older system, the ring, as before.

## The sample

`samples/the-minotaur-has-come-home.mp3`, "The Minotaur Has Come Home", by
mixedupacidjazz301, MyNOS's owner, who gives it with Orpheus: what Orpheus
opens when `/home/user` has no media.
