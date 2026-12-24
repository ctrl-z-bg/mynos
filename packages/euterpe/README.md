# Euterpe

A digital audio workstation for MyNOS, for mixing and mastering, in
OCaml (doc/decisions/daw.md). Named for the muse of music.

    pkg install euterpe
    pkg optimize euterpe         its signal processing as native code
    euterpe                      an empty project (File, Open audio)
    euterpe gig.wav ...          those files, a track each

## What it does (version 0.1)

- **WAV recordings** of any length (RF64 past 4 GB), 16, 24, 32-bit or
  float, any channels: read where they are, never copied; their
  waveforms computed once and kept in /home/user/.euterpe.
- **A timeline:** tracks of clips, their waveforms at any zoom (the
  wheel scrolls, Ctrl and the wheel zooms), a selection dragged across
  tracks. Editing never changes the files: cut, copy, paste, delete,
  split, with undo and redo.
- **A mixer** under the transport: a strip a track (mute, solo, pan, a
  fader in dB, a double click for 0 dB, its meter) and the master's
  (fader, peak meters, loudness: momentary, short-term, integrated LUFS,
  as EBU R128 measures it).
- **Regions:** Find songs (F) proposes where a gig's songs are, from its
  silences; Export regions writes each to its own WAV in /home/user.
- **Rendering** the selection (or everything) to a 24-bit WAV, through
  the same mix that plays.

## Keys

Space plays and stops; Home goes to the start; Ctrl+Z, Ctrl+Y undo and
redo; Ctrl+X, Ctrl+C, Ctrl+V cut, copy, paste (at the playhead); Delete;
S splits at the playhead; F finds the songs.

## The splash

Euterpe, a Roman marble statue in the Museo Chiaramonti, Vatican
Museums; photograph by Daderot, released into the public domain (CC0 1.0):
https://commons.wikimedia.org/wiki/File:Euterpe_-_Museo_Chiaramonti_-_Vatican_Museums_-_DSC00889.jpg
The title set in DejaVu Serif.
