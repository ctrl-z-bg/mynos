# Euterpe

A digital audio workstation for MyNOS, for mixing and mastering, in
OCaml (doc/decisions/daw.md). Named for the muse of music.

    pkg install euterpe
    pkg optimize euterpe         its signal processing as native code
    euterpe                      an empty project (File, Open audio)
    euterpe gig.wav ...          those files, a track each
    euterpe song.eut             a project saved before
    euterpe --plugins            the plugins found (and what failed), no window

## What it does (version 0.6.2)

- **Recordings** of any length: WAV (RF64 past 4 GB; 16, 24, 32-bit or
  float, any channels) read where they are, never copied; FLAC decoded
  once; MP3, Ogg, Opus, AAC through mediad. Their waveforms computed
  once and kept in ~/.euterpe. A file at another rate than the
  project's (the first file's) resampled to it once, kept there too.
- **A timeline:** tracks of clips, zoomed in time and amplitude, a
  selection dragged across tracks. Editing never changes the files:
  cut, copy, paste, delete, split, move, trim, fades, clip gain,
  normalize (peak or -14 LUFS), with undo and redo (a slider's or a
  fader's whole gesture one step). Several clips chosen at once
  (Shift/Ctrl+click, Ctrl+drag) move, nudge, normalize and go together;
  Snap (G) brings moves, trims and selections onto clips' edges, markers
  and the playhead; Ripple on or off (a gap, or what follows moved back),
  and on all tracks at once. Clips that overlap crossfade (equal power)
  over the overlap, an X shows where; clips butted together (after a
  split and a delete, say) crossfade over 10 ms around the joint, and an
  edge with no fade of its own fades over 3 ms: no clicks (Options,
  Clickless edges). A clip's volume (before the track's effects and
  fader): its yellow line dragged up or down, or . and ,. Stretch and
  transpose (T, or Edit): a clip's length from 25 to 400% with its pitch
  kept, its pitch up or down 24 semitones with its length kept (a phase
  vocoder; the original untouched, the result cached); Shift and a drag
  of its right edge stretches it. A grid of bars and beats (Grid,
  or Shift+G: its tempo and meter, Enter sets them) on the ruler and
  over the clips, its beats snapping targets; markers dragged by their
  flags, regions by their edges or whole, snapping too. The Options menu
  says what snaps to what (the grid, clips' edges, markers and regions,
  the playhead), shows the grid, sets ripple; kept from one session to
  the next (~/.euterpe/options).
- **A mixer** under the transport: a strip a track (mute, solo, pan,
  fader, meter, its effects, its sends), buses, and the master (fader,
  its effects, peak, true peak, momentary, short-term and integrated
  LUFS as EBU R 128 measures them).
- **Tracks and clips by the mouse:** a click on a track's header
  chooses it (Shift or Ctrl: several), a chosen track's name clicked
  again renames it; dragged up or down it moves (the mixer too); its
  lower edge dragged sizes it. Its right-click menu: rename, duplicate,
  split a stereo track into two mono ones, join two chosen into one
  stereo track, remove. A clip's right-click menu (for all the chosen
  clips, across tracks): normalize, gain, stretch, split, remove.
- **Each channel's effects in a window of their own:** its FX button
  opens the chain, in order (a dot bypasses one, a click shows its
  settings beside the list, a drag moves it), Add effect opens the
  picker (a window too). The picker says how many effects each format
  has; plugins come after the built-in ones. `euterpe --plugins` lists
  the plugins found and what failed; ~/.euterpe/scan.log says what the
  last scan did (found ones are kept: the next start lists them at once).
- **The mixer's strips:** FX green while an effect of the channel is
  heard, grey else (its effects window on a click); Sends green while the
  track sends to an FX return; a return's In green while something comes
  in, its window saying who sends it (a knob a track, pre- or post-fader).
  Mix, Add FX return opens that window at once.
- **Opening audio:** File, Open audio picks one file or several (Ctrl
  and a click: one more or one less; Shift: a run; Ctrl+A: all), a track
  each, placed at the playhead.
- **Mono tracks stay mono:** a mono track's effects run on one channel
  until one makes it stereo (a reverb, a chorus, a ping-pong delay...):
  less work, the same sound. Its chain window marks each effect's output
  mono or stereo, and "to mono" where a one-input plugin sums stereo.
  A silent track's effects stop once their tails have died away; a
  stereo file whose two channels are the same plays as mono.
- **Big sessions:** a gig of 14 tracks of 2 hours opens at once, its
  tracks in order and playable while their waveforms fill in ("Computing
  waveform..."); the waveforms kept beside the recordings (a hidden .peaks
  folder), so the next opening is instant.
- **Faders:** moved by their knob alone (a click on the track no jump),
  Shift for fine moves; a double click, 0 dB.
- **Each track its input:** hold a track's R (or right-click it) to
  choose In 1, In 2 or In 1+2 (stereo); every armed track records its own
  take, mono unless it takes the pair.
- **Rendering** in a box of its own (File, Render..., or R; Export
  regions): the selection (or the whole song) or chosen regions; WAV
  (24 bits, 16 dithered, 32-bit float), MP3 (VBR or 128 to 320 kbps),
  FLAC (24 or 16 bits), Opus (64 to 256 kbps) or Ogg Vorbis (q3 to q10;
  FLAC and Opus need a MyNOS whose mediad encodes them, from next of
  2026-12-29, Ogg Vorbis from next of 2026-12-31); the
  project's rate or 44.1, 48, 88.2, 96 kHz; a loudness target; folder
  and name.
- **Bars and tempo:** the time bar in time or bars and beats (its label);
  a drag on it selects across all tracks; a tempo map: a right-click on
  a bar sets the tempo and meter from there, or one bar alone in another
  meter (a shortened bar); the grid, snapping, metronome and MIDI follow
  it, and MIDI files bring and take their tempo and meter changes. A
  clip's menu also splits at the selection's edges and removes splits.
  Lists scroll as lists do (the wheel, a bar, the keys); playback stops
  with the last clip; a channel's sends are in its effects window.
- **Effects** on tracks, buses and the master, heard as they are
  changed, rendered the same: a six-band EQ (its graph: a dot a band,
  dragged for frequency and gain, the wheel for Q, an analyser behind
  it), compressor, look-ahead limiter, reverb, delay, chorus, flanger,
  gate, maximizer (louder by its threshold into a true-peak limiter:
  the peaks between samples kept under its ceiling; its character the
  release; Match sets the threshold for a loudness target from the
  master's integrated loudness), multiband compressor (three bands on draggable crossovers, a
  compressor each, each band's reduction shown in its region; a band
  clicked shows its knobs, in its colour), imager (three bands' stereo
  width, from mono to twice as wide, each band dragged up or down; the
  correlation shown), denoise (a noise learned from a pause: select it,
  Learn the noise; then lowered everywhere by up to its reduction, or
  heard alone), dehum (50 or 60 Hz and its harmonics notched out),
  exciter (harmonics added above a frequency: tube,
  even ones, or tape, odd ones), cabinet (a guitar speaker by its
  impulse response: your WAV or FLAC files, or three made from speakers'
  curves; fully wet, low and high cut), de-esser (the sibilance above a frequency lowered alone, or the
  whole; its band heard alone to find it), stereo width; the dynamics'
  curves drawn (input against output, the level now a dot on it; the
  threshold's point dragged, a compressor's ratio by its line above it,
  its knee by the wheel, a limiter's ceiling; each part in the colour of
  the knob that moves it) and their gain reduction on a reverse meter; dragged to reorder;
  ready-made chains (Mastering, Vocal, Live recording), and your own:
  the picker's "Save this chain..." keeps a track's or the master's
  chain (settings, bypass, plugins' states) in ~/.euterpe/chains, listed
  then under Chains (From: Yours); an effect's Presets button saves its
  settings or loads them (~/.euterpe/presets).
- **A channel's effects:** a chain of inserts (any number; its page,
  the channel's name clicked, shows them as tabs) and an FX bank: Mix,
  Add FX return opens the same picker as the effects (any effect or
  plugin, set all wet; or an empty return). A track's Add effect offers
  its sends there too: Send to each return, or to a new one; each
  channel's page has a send knob for each return.
- **A convolution reverb** of its own, with no latency: spaces made
  (hall, room, plate, chamber, cathedral), real spaces that come with it
  (York Minster, Hamilton Mausoleum, Elveden Hall, a typing room, from
  OpenAIR, CC BY 4.0; Aula Carolina, a lecture room, a meeting room, an
  office, a stairway, from RWTH Aachen's AIR database, MIT: irs/CREDITS.txt),
  or your own WAV or FLAC impulse responses (in ~/.euterpe/irs).
- **Plugins:** CLAP, LV2 and VST3 plugins built for MyNOS, yours in
  ~/.euterpe/clap, .euterpe/lv2 and .euterpe/vst3, or packages'
  (guitarix-lv2: guitarix's effects; mda-vst3: mda's), or those pkgsrc
  installs (in /usr/local/lib/clap, lv2 and vst3); each in a process
  of its own (claphost, lv2host, vst3host, in this package): one that crashes stops only itself. A plugin's own
  window opens from its panel's Window button (with the xserver and
  xlibs packages): what is turned there is part of the project (undo,
  saving, automation), and Euterpe's knobs move it.
- **Recording** (a card that records and plays on one clock: soundd's
  duplex stream): a track's R arms it, Rec (or Shift+R) records from the
  playhead while the project plays, the armed tracks heard through their
  effects; the take is placed where it was played, the round trip
  taken into account. + Track under the tracks (or Mix, Add track)
  gives an empty track, armed. A microphone alone (a USB one, the
  sound going out through HDMI: no one clock) records too, against the
  ordinary playing: no metronome or monitoring then, the microphone
  started first, the take placed from where recording began. While it
  records, the take shows on its tracks, its waveform as it comes. Options, Sound
  input and Sound output: which device records and which plays
  (soundd's devices; Automatic, the last plugged in), kept in
  ~/.euterpe/devices; the output is every program's (soundd has one
  mix).
  Options: a metronome while recording (on the project's tempo and
  meter, the bar's first beat higher; heard, not recorded), a bar counted
  in, and punch in and out on the selection (a bar of pre-roll before it,
  only the selection kept, the recording stopped at its end). Mix,
  Measure the latency: with a cable from the output to the input, six
  clicks played and found again; the round trip kept for that rate and
  used where takes go from then on.
- **MIDI tracks** (Mix, Add MIDI track; or a .mid file opened: a
  track a part, channel 10 the drums): MIDI clips on the timeline
  (dragged by their header, sized by their right edge; a double click
  on an empty part of the lane adds one of a bar), played by a
  SoundFont (SF2) of yours (the first one asked for, kept for the next;
  its presets chosen under the track's name, drums in bank 128),
  through the track's effects and fader as any track. A double click on
  a clip opens its piano roll: a click adds a note (dragged: its
  length), a note dragged moves, its right edge sizes it, the right
  button takes it away, the wheel on it its velocity; the grid from 1/4
  to 1/32 and triplets; Quantize. File, Export MIDI writes them as a
  Standard MIDI File.
- **Mixing aids:** each channel's Ø inverts its polarity. Mix, Align
  tracks: tracks recorded of one sound (a board's feed and the room's
  microphones, say) lined up with the first chosen (or the first
  track): the delay found (up to 200 ms) and the clips moved by it, the
  polarity flipped where it is reversed; only where the match is
  clear. Mix, Gain staging: every audio track brought to -18 dBFS RMS
  (its clips' gains, before its effects), measured where it plays.
  The EQ's Masking button: while playing, the other tracks' spectra
  drawn behind its curve (the loudest of them in each sixth of an
  octave), this track's as a line, and red at the foot where it and
  another are both loud and within 6 dB, the track it meets most named
  with the range.
- **Vocal riding:** choose the vocal's track (drag across it), then Mix,
  Ride vocal. Its volume lane is written so quiet words come up and loud
  ones go down: it keeps the vocal the same distance over the rest of
  the mix (typed, or where it sits now), or with Follow the music off
  just makes it even. Range (6 dB) and speed (Fast, Medium, Slow) are
  set in the dialog; gaps and breaths are not pushed up. The points can
  be edited by hand afterwards; Undo takes them all back.
- **The mixer to your screen:** drag the top edge of the transport bar
  to make the mixer taller or shorter (its faders follow); below a
  height it turns compact (each channel: its name, M S, a volume
  encoder, a light that shows sound, red when it clipped, and its
  effects); View, Show or hide the mixer (X) takes it away. Kept between
  sessions; a small screen begins compact. The channels scroll sideways
  (the wheel over them) and the tracks up and down (the wheel over their
  names, or the bar at the right) when they do not all fit. While it
  plays or records, the view follows the playhead a page at a time
  (Options, Follow the playhead while playing).
- **Undo** (Ctrl+Z, Ctrl+Y) takes back everything you change: edits,
  each move of a fader or knob, a turn of the wheel on one, the master's
  volume, a plugin's settings changed in its own window.
- **Several cores:** the tracks, the buses and FX returns are mixed side
  by side on all the processor's cores (up to 8), and playing,
  recording and the background jobs (export, stretch, align) each run on
  a core of their own; on a Raspberry Pi 5 a mix of 16 tracks with
  effects plays and exports about 2.2 times faster than on one core.
  EUTERPE_DOMAINS=1 keeps it to one.
- **32-bit MyNOS too:** on an i386, pkg compiles Euterpe from its
  sources when it installs it (bytecode: the lighter effects play live,
  the convolution reverb and the cabinet are for rendering). Its plugin
  hosts are a package of their own there, euterpe-hosts, installed with
  it;
  the plugins (guitarix-lv2, mda-vst3) are built for the i386 too, and
  run natively in their own processes.
- **SoundFonts:** MIDI and drum tracks play through a SoundFont
  (.sf2) of yours: copy one to `~/soundfonts/` (not into
  `/usr/local/pkg/euterpe`, which `pkg` replaces), then choose it in a
  track's instrument picker (under its name). The one Euterpe suggests:
  FluidR3_GM (by Frank Wen, MIT licence, 141 MB), every General MIDI
  instrument and drum kit: on a PC with Debian or Ubuntu,
  `sudo apt install fluid-soundfont-gm` puts it in
  `/usr/share/sounds/sf2/FluidR3_GM.sf2` (other distributions: their
  fluid-soundfont package); copy it over (a USB stick, or scp).
  Smaller ones work too (GeneralUser GS, TimGM6mb); a SoundFont's own
  modulators are not read yet. None comes with Euterpe.
- **A drum sequencer** (Mix, Add drum track): a MIDI track on the
  SoundFont's drums (its kit chosen under its name: Standard, Room,
  Power...), its clip a pattern of 1, 2 or 4 bars repeated across it.
  A double click on the clip opens the steps: a row a drum (the usual
  ones, or all of General MIDI's), 8, 16 or 32 steps a bar (or 12 and
  24, triplets); a click turns a step on or off, the wheel its
  velocity; swing; the step playing lit; the piano roll for the same
  notes.
- **Automation:** a track's volume, pan or any effect setting drawn as
  points over the track (its A button), read every 64 frames.
- **Regions:** Find songs (F) proposes where a gig's songs are, from its
  silences; Export regions writes the chosen ones each to its own file:
  WAV 24 or 16 bits (dithered), 32-bit float or MP3, each brought to a
  loudness if wished (-14, -16, -23 LUFS; true peak at -1 dBTP at most).
- **Projects** saved and opened (File; Ctrl+S), saved by themselves
  every two minutes; Measure loudness (L) through everything.

## Keys

Space plays and stops; Home goes to the start, End to the end, Ctrl+Left
and Ctrl+Right a bar back and on (these in an effects window too, which
stays above the main one: adjust while listening); Ctrl+Z, Ctrl+Y undo and
redo; Ctrl+X, Ctrl+C, Ctrl+V cut, copy, paste (at the playhead); Delete;
S splits at the playhead; F finds the songs; Ctrl+S saves; R renders
the selection; L measures its loudness; M adds a marker, PgUp and PgDn
go to the marks; B bypasses the effect shown, Shift+B its whole chain
(A/B); N normalizes the chosen clips, . and , their gain, Left and
Right nudge them; G turns snapping on and off (Ctrl held while dragging:
none for that drag), Shift+G the grid of bars and beats; + - 0
Z zoom, Up and Down the amplitude, [ and ] the tracks' height.

## The splash

Euterpe playing the double flute (aulos), in the manner of an Attic
red-figure vase: a generated image (no license applies), from the
owner, cropped; the title set in DejaVu
Serif.
