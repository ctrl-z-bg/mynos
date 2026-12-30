# Decision: Euterpe, a digital audio workstation in OCaml

- **Issues:** mynos-dchy (the epic): mynos-dchy.1 (its sources: WAV, FLAC; MP3 through mediad as it is), mynos-dchy.2 (milestone 1)
- **Date:** 2026-12-24
- **Status:** accepted (the owner, 2026-12-24: "YES")

## What it is for

The owner's own: mixing and mastering more than recording (for now).
Audio processing (cut, copy, paste, normalize...), effects applied as it
plays (EQ, pan, compression, reverb, modulation, limiter), automation,
regions (a whole gig's recording cut into its songs), rendering; later
perhaps plugins. Low-latency recording is not a goal unless it turns out
impossible: it is not (below), only work in soundd.

Named for the muse of music, as MyNOS's programs are for the myths
(Orpheus, the media player; the Minotaur).

## Written, not ported

- **Ardour:** about a million lines of C++ on GTK2 (its own fork),
  glibmm, cairo, pango, boost, the LV2 stack (lilv, serd, sord, suil),
  Lua, fftw, rubberband, aubio, libsndfile, over JACK or ALSA. MyNOS has
  no GTK, no X11-like layer for GDK to draw on, no JACK or ALSA: a
  desktop stack to port before the first line of a DAW.
- **LMMS:** smaller, and it can already play through SDL (ported:
  DOSBox, ScummVM), but built on Qt5 Widgets: Qt for MyNOS first (a
  platform plugin over display/1, fonts, threads, a large cross-build),
  worth it only if more Qt programs were to follow. Its synths' plugins
  (ZynAddSubFX on FLTK, Carla, LV2) mostly left out.
- **Written in OCaml,** on what MyNOS has: soundd mixes streams through
  shared rings (no copies), mediad decodes MP3, FLAC, Ogg, WAV, AAC; the
  `Gui` library (Orpheus, Paint, Studio); native code by package (`pkg
  optimize`, doc/decisions/ocaml-native.md) for the signal processing.
  Tens of thousands of lines, all MyNOS's (an estimate, not measured).

## The design

- **An application, not a part of the system** (the owner,
  2026-12-24): packages/euterpe, `pkg install euterpe`, as Orpheus. It
  changes nothing in the system's services: it uses them as they are.
- **Non-destructive editing.** A project is tracks of clips; a clip is a
  range of a source (offset, length), a gain, fades. Cut, copy, paste,
  split, move, trim change that list only, with unlimited undo.
  Normalize is a clip's gain, from a scan of its peaks. What must change
  the samples themselves writes a new source.
- **Time stretch and transpose** (the owner's, 2026-12-26,
  mynos-dchy.21): a clip's stretch and pitch are its own (projects keep
  them); its start and length count the source made so. The source made
  once, in a thread, cached by name: a phase vocoder (stretch.ml: frames
  of 4096, hop 1024, identity phase locking done as rotations, mid and
  side in one complex FFT each way, a phase reset at transients)
  stretches by stretch times the pitch's ratio into a float WAV whose
  rate is the project's times that ratio; opened as any file, resampling
  makes it the project's rate: the length kept, the pitch moved. Until
  it is made the clip is silent (the status says how far). Measured: 20 s
  at 330 Hz, 150% and +12: rendered 30.00 s at 660.0 Hz, its RMS kept,
  330 Hz at -125 dB; 10 s of stereo stretched in 8.7 s by the bytecode
  on a PC (the natives far faster; in QEMU's bytecode about 9 s a second
  made).
- **A session on the Pi 400** (2026-12-27, its kernel with the
  page-table barrier fix; Euterpe 0.3, mda-vst3, guitarix-lv2 installed
  by pkg from the real repository, aarch64 natives; driven through vncd
  with tools/vncdrive.py): a 3-minute recording with a compressor and a
  reverb, a MIDI piano with a delay and MIDI drums (TimGM6mb, test
  material, removed after), a drum track's pattern clicked in, the
  master's multiband and maximizer: a minute played in real time (the
  playhead 1:00.9 after a minute), no buffer looked at late in soundd's
  log, -14.8 LUFS integrated and the true peak at the maximizer's
  -1.0 dBTP; then mda Ambience (VST3) and GxTubeScreamer (LV2) on the
  recording: vst3host and lv2host as Euterpe's processes, the same pids
  through a minute of playing, no exit in the log. Not tried there:
  recording (no interface), plugins' own windows, hours of use.
- **What the effects cost on a Pi** (euterpe/fxbench.ml, `make fxbench`
  in the dev-aarch64 container; the Pi 500, 2026-12-26, its kernel with
  the page-table barrier fix): 10 s of stereo at 48 kHz in blocks of 256,
  natively, times real time (share of one core): EQ 170 (0.6%),
  compressor 217 (0.5%), multiband 36 (2.8%), limiter 128 (0.8%),
  maximizer 40 (2.5%), reverb 19 (5.4%), convolution 11 (8.9%), delay,
  chorus, flanger about 150 (0.65%), gate 500 (0.2%), de-esser 147
  (0.7%), exciter 64 (1.6%), cabinet 26 (3.9%), imager 53 (1.9%), width
  5000; all sixteen in a row 3.2 (32%); the stretch 14.8 seconds of
  input a second. So eight tracks with an EQ, a compressor and a
  de-esser each, two reverbs and a master of multiband, imager and
  maximizer come to about a third of one core.
- **Parallel** (the owner's, 2026-12-27: "before we port, make it
  parallel! Tracks, chains, send/return fx"; mynos-dchy.32). OCaml's
  threads share one domain's lock: until then the whole mix, every
  built-in effect, ran on one core, and the window, playing and the jobs
  took turns on it. Now (pool.ml) a pool of domains (as many as
  Domain.recommended_domain_count, at most 8; EUTERPE_DOMAINS=N) works
  each block: the tracks side by side (clips, instrument, inserts,
  fader, sends), then the buses and returns in waves (a bus after the
  earlier buses that send to it; independent returns together), then
  the master's chain. Each path writes its own buffers (kept in the
  mixing's state); the sums are made after, in the order of one domain:
  the very samples, checked (test_fx: six tracks, sends before and after
  faders, a return, a bus into a later bus, blocks of 2048 and 64, 8
  domains). The state's tables (effects, delays, synthesizers) under a
  lock; the FFT's tables, the plugin table, the masking spectra made
  safe; the stretch's scratch each voice's own. Waiting workers spin
  some 100 microseconds before sleeping (a batch every block). Playing,
  recording, the stretch's making and the jobs (export, align, gain
  staging, riding) each in a domain of their own (Play.apart): not
  sharing a core with the window. One processor (the i386, mynos-dchy.31)
  or EUTERPE_DOMAINS=1: all in one domain, as before. The minor heap:
  32k words a domain. The mix allocates fast (some 130 words a track a
  frame: floats boxed in the effects, mynos-dchy.33); with the default
  2 MB a domain, four domains thrashed the Pi 5's caches (512 KB L2 a
  core, 2 MB L3) and were slower than one. euterpe/mixbench.ml, the Pi
  500 natively, 16 tracks (EQ, compressor, one more each), two returns,
  a bus, an export's blocks of 2048, times real time: default heap 1
  domain 1.82, 4 domains 1.25; 32k words: 1 domain 1.97, 2 3.2, 3 3.9,
  4 4.2 to 4.4 (2.2x); blocks of 64 (automation's): 1.81 and 4.1.
  x86-64 MyNOS (QEMU, KVM, 4 processors): 1 domain 5.3, 2 9.5, 3 12.2,
  4 15.4 (2.9x); blocks of 64: 4.7 and 12.8. In the window (QEMU):
  playing with the masking view on (fed by the workers), gain staging
  run in its own domain while it played, the playhead going on.
- **32-bit MyNOS** (the owner's, 2026-12-27: "as bytecode, even";
  mynos-dchy.31). Euterpe was 64-bit only (WORD_SIZE=64): a 31-bit int
  cannot hold a long recording's byte offsets, a WAV's 32-bit sizes or
  RF64's, FLAC's 36-bit lengths or its prediction sums. Now one source
  for both: file offsets and sizes in Int64 (Source.read_at64,
  frame_at; Wav.parse's sizes; the headers written), the waveform cache
  and SoundFonts read and written a piece at a time (a 32-bit OCaml's
  strings stop at 16 MB: two hours of stereo's waveform, FluidR3's 141
  MB of samples), FLAC's bit reader in two reads past 24 bits (a 24-bit
  stream's side channel has 25), the arrays of align, gain staging,
  riding and impulse responses within Sys.max_floatarray_length (2^21
  floats there). What must differ by word size is in wide_32.ml and
  wide_64.ml (VARIANTS='wide.ml'): FLAC's prediction (an int on 64-bit,
  as before; an exact float on 32-bit, its 45-bit sums within 53) and
  the 32-bit masks. The package is built once (64-bit); a pkg on an
  i386 compiles its sources with wide_32.ml (mynos-nqm5's way; pkg-build
  now takes a variant not generated in the source tree from its word
  size's file). Checked: the tests on a 32-bit OCaml (the dev
  container's) as on a 64-bit one; York Minster's 24-bit FLAC decoded
  to the same samples, and a render of it with a tone, effects and a
  return to the same loudness to four decimals (-15.5834 LUFS) on both;
  on i386 MyNOS (QEMU, KVM) the x86-64-built package installed by pkg,
  compiled there in 64 s, opening a WAV and that FLAC and measuring
  the mix as on 64-bit. Bytecode is 20 to 40 times slower than native
  (fxbench on x86-64): EQ, compressor, delay, reverb play live on a
  few tracks; convolution and the cabinet do not keep up. The plugin
  hosts (mynos-dchy.34) are native programs, which the bytecode package
  cannot carry: on the i386 they are the euterpe-hosts package (claphost,
  lv2host, vst3host with libstdc++ and libgcc_s; ports/euterpe-hosts),
  and Clap.host_for looks in its bin/ after Euterpe's own. pkg installs
  it with Euterpe there (the spec's DEPENDS_i386, pkg's machine_depends:
  packages.md); an older pkg does not, and Euterpe then says "pkg
  install euterpe-hosts". The ports' build.sh take i386
  (the checkout's own tree, the dev container, the i686 musl cross
  compilers; vst3host's bundles in Contents/i386-linux), and so do xlibs
  (meson's x86), guitarix-lv2 (SSE2) and mda-vst3: their packages have
  an i386 archive (guitarix's and xlibs' once pkg on the i386 took
  archives past 16 MB, mynos-7wqy.44: mynos-dchy.35; checked on i386
  MyNOS: Euterpe native, guitarix's Tube Screamer through lv2host took a
  tone from -15.5 to -23.2 LUFS, and its own window opened, drawn
  through xlibs and Xmynos). Checked on i386 MyNOS (QEMU, KVM): pkg installed
  euterpe (compiled), euterpe-hosts and mda-vst3; a tone through mda
  Degrade in vst3host measured -14.7 LUFS, peak -14.1 dB, against the
  tone's own -15.5 LUFS, -14.75 dB (its name in the strip: the scan
  through vst3host too).
- **The window to the screen** (the owner's, 2026-12-28; mynos-bowg,
  mynos-dchy.36): it opens at 1360 x 840 or the screen's room (displayd
  refuses one wider than the screen's and 1280); the mixer's height is
  the user's (the transport bar's top edge dragged; the strips' faders
  and the master's rows follow), compact under 240 pixels (96 high: a
  strip's name, M S Ø, an encoder for its volume, a light, green with
  sound and red, held 1.5 s, when it clipped, its effects' button),
  hidden (View, X); kept in the options; a window under 700 pixels high
  begins compact. An effect's or the sends' panel takes 300 at least
  while open, and on a window under 1200 wide the master's room too.
  The strips scroll sideways (a bar, the wheel over them), the tracks
  up and down (a bar at the right, the wheel over their names: the
  wheel elsewhere stays the time's, Shift the amplitude's, Ctrl the
  zoom's). Seen at 1024 x 600 with ten tracks in QEMU. While playing
  or recording the view follows the playhead a page at a time (at the
  right edge it turns the page, the playhead 2% in; out of view, back to
  it; not while a button is held), in Options and kept: seen paging
  from 0:07-0:09 to 0:11.7-0:14 as it played.
- **Undo for everything** (the owner's, 2026-12-28; mynos-dchy.37):
  every edit and each gesture (a fader, knob or slider from press to
  release) was one step; three things escaped. The master's fader is in
  the project now (Edit.project.master_gain, saved as before): undone,
  and it marks the project changed. A change made with no button held
  (the wheel on a knob or encoder, a plugin's own window, a key) that no
  step was taken for gets one at the frame's end, back to how the frame
  began; such changes less than 0.8 s apart are one step, unless another
  came between. What Euterpe changes by itself (plugins' settings fitted
  to their parameters) is not a step. Checked in QEMU: two turns of an
  encoder undone one by one, the master's undone.
- **What it costs the display** (the owner's, 2026-12-28: "TOO MUCH";
  mynos-dchy.38; found by the Js and browser optimizations session):
  Gui.run without ~back damaged the whole window each 0.05 s tick, so
  displayd copied 1360 x 840 pixels ~17 times a second, playing or not.
  Now ~back (only the changed 16-row bands go) and ~settle 0.25 (idle
  ticks spaced out). The Pi 500, natively, two 90 s tracks, three runs
  each, share of a core, displayd + Euterpe: stopped 18.5 + 8.5 before,
  0.1 + 2.2 after; playing 19 + 15 before, 11.6 + 19.7 after (Gui's
  compare of frames is Euterpe's now; the 1-pixel playhead the whole
  height still makes every band differ: Gui's per-band x range,
  mynos-r3lm, the Js session's, takes it to a few pixels). With both
  (Euterpe relinked with dad8a1b5), alternating with 0.5.1: stopped 0.0
  + 2.4 (from 18.7 + 8.5); playing 2.0-2.6 + ~20 (from 20.1 + 16.6).
  displayd is nearly free; Euterpe's own ~20% playing is its drawing of
  the whole window each frame (waveforms included) and Gui's compare:
  mynos-dchy.39. Timed on the Pi 500 (a frame 8.2 ms: Euterpe's drawing
  3.3, tracks 2.05 of it; its other code 1.1; Gui's after it 3.8;
  playing and the pool the rest): the pool's workers, and its caller,
  spin only while batches come close together (playing's every 43 ms:
  spinning for them was ~2 points); each clip's waveform lines kept while
  the clip, its source's waveform and the view are the same (tracks 2.05
  -> 1.0 ms). Euterpe playing: ~20.5% -> ~15.3% of a core. Its native
  builds link Display_buffers (NATIVE_LINKS, as Ariadne's), so Gui's band
  search runs in the runtime's routine (the Js session's ffb12f4b):
  three alternating runs each, the whole frame 7.5 -> 6.75 ms, Euterpe
  ~16.1% -> ~14.5% (mynos-dchy.41).
- **No clicks at clips' edges** (the owner's, 2026-12-26: "there should be
  clickless joins"): where clips overlap, an equal-power crossfade over
  the overlap; where two are butted together (a split, a delete with
  ripple), a crossfade of 10 ms centred on the joint, each read 5 ms
  past its edge in its file (silence past the file's ends; a clip at its
  file's very start: both fade, a dip of 3 ms); an edge with no fade of
  its own and no neighbour fades over 3 ms; a split that left the file
  continuous is left alone. In the mix, so a render is the same. Options
  can turn it off. A clip's gain (before its track's effects and fader)
  is a line in its body, dragged.
- **Long recordings from the disk.** Two hours of stereo at 48 kHz are
  1.4 GB in 16 bits, 2.8 GB as floats: no source is held in memory. Each
  file is decoded once into a cache of samples on the disk (32-bit
  floats, the file's rate and channels) and a peaks file (the waveform at
  every zoom without reading the samples); playing reads ahead from the
  disk in a thread of its own.
- **Decoding: its own, mediad's as it is.** WAV read by Euterpe itself
  (16, 24, 32-bit integers or floats, any channels: what recorders and
  mixers write, a gig's whole length); FLAC by a decoder of its own in
  OCaml (simple and documented). MP3, Ogg, AAC through mediad as it is:
  Web Audio's decodeAudioData, a whole file in memory (256 MB at most,
  some 20 minutes of stereo), enough for a song. A mediad request
  streaming a file's samples was proposed and left out: the system is not
  changed for an application.
- **Effects as it plays,** in native OCaml on 64-bit floats, a block of
  frames at a time: EQ (biquads), compressor, limiter (look-ahead, true
  peak), a maximizer (a threshold's gain into a limiter whose detector
  sees the peaks between samples, 4 times over, 3 ms ahead, the gain
  coming down over that time, its release longer while it keeps
  reducing; Match: the threshold moved by what the master's integrated
  loudness lacks of a target; mynos-dchy.19), reverb, delay, chorus,
  flanger, phaser, gate, a multiband
  compressor (three bands by Linkwitz-Riley crossovers, 4th order, the
  low band through the upper crossover's all-pass: they add up flat; a
  compressor a band; mynos-dchy.15), an imager (the same bands, each's
  side scaled, the correlation over 300 ms; mynos-dchy.16), a denoiser
  (frames of 2048, hop 512; a profile learned from a selection, what
  reaches the insert there rendered through the inserts before it; each
  bin toward a floor by 1 - noise/level, smoothed over five bins and in
  time, both channels one gain; the profile saved as the insert's state
  in projects, chains and presets; 2048 frames late, told; mynos-dchy.22)
  and a dehum (notches at 50 or 60 Hz and up to 12 harmonics), an exciter
  (the band above a frequency through a waveshaper at twice the rate,
  only the harmonics it adds kept and high-passed; mynos-dchy.17), a
  cabinet (a response file, or three made from a speaker's curve through
  biquads, not recordings: no IRs of unclear licence shipped; the input
  mono, fully wet; mynos-dchy.18),
  de-esser (a high
  shelf at its frequency, its gain the band's reduction: subtracting a
  high-passed band barely lowered a tone near the corner, its phase
  turned), stereo width; the dynamics' static curves drawn with the
  detector's level a dot, their gain reduction a reverse meter, the
  curve dragged (threshold, ratio, ceiling; the knee by the wheel), each
  part and its knob one colour (the owner's, 2026-12-26), the panel only
  as wide as curve, meter and knobs; a
  track's gain, pan, mute, solo; sends, buses, the master's chain.
  Meters for mastering: peak and true peak, RMS, loudness (EBU R128:
  momentary, short-term, integrated LUFS).
- **Playing** through a shared-ring stream of soundd's at the project's
  rate; soundd resamples to the card's (44.1 kHz, linear: for listening
  only; a render is at the project's rate). A knob turned is heard a
  fraction of a second later: soundd's periods (1024 frames, 23 ms) do
  for mixing.
- **Rendering** goes through the same code as playing, faster than real
  time: what is rendered is what was heard. WAV first (16 or 24-bit,
  32-bit float); FLAC once there is an encoder.
- **Regions:** markers and named ranges; a silence finder that proposes
  where a gig's songs start and end; "export each region", through the
  master's chain, each to its own file, its loudness matched if wished.
- **Automation** (later): a parameter's envelope, read every few dozen
  frames.
- **A channel's effects** (the owner's, 2026-12-25): a chain of inserts,
  any number, in order; and an FX bank: FX returns (buses, their effects
  wet only: a hall, a plate, a room, a cathedral by convolution, a delay,
  a chorus...), each channel choosing which of them it feeds and how much
  (a send knob a return, before or after its fader). Any effect is both:
  an insert in a chain, or a return's. A channel's page (its name
  clicked) shows its chain as tabs and its send knobs. One picker for
  both (the owner's, 2026-12-29): Add FX return opens the effects'
  picker, the chosen effect made all wet (its "mix" at 1; a plugin keeps
  its own), and a track's picker lists its sends first (to each return,
  to a new one), a send placed where an insert is.
- **Mono tracks stay mono** (the owner's, 2026-12-30, mynos-dchy.73): a
  track whose clips are mono runs its chain on one channel until
  something makes it stereo: an effect treating both channels alike
  (EQ, dynamics, delay, exciter, imager...) runs its left half alone;
  Width passes; the others (a reverb, a chorus, a convolution, a
  ping-pong delay, a plugin) get the signal doubled, the track mono after
  them while their left and right are the same. Where it turns stereo it
  stays so for that playing or render, the inserts that ran on one
  channel given their right half first (no click). The same samples as
  every chain in stereo (test_fx); a third less work for 16 mono tracks
  with three effects each (mixbench, EUTERPE_MONO=1). A track's chain
  window marks each effect's output mono or stereo, and "to mono" where
  a one-input plugin (or the cabinet, all wet) sums stereo. The delay's
  ping-pong puts its input on the left alone, its repeats crossing
  (before, each side took its own input: a mono signal got no
  ping-pong).
- **No work for silence** (mynos-dchy.74): a track with nothing to play
  skips its effects once their tails are over (each effect's: a delay's
  repeats to -120 dB, a reverb's decay, a convolution's response, the
  dynamics' release; their sum along the chain), their states kept as
  they were (a chorus's wave turning on): within 3e-6 of running them
  all along (test_fx). A track with a plugin always runs (its tail not
  known). A stereo file whose two channels are the same in every sample
  (found as its waveform is made, kept beside it) is a mono source: one
  waveform, a mono track.
- **A track's input** (the owner's, 2026-12-30, mynos-dchy.75): each
  armed track records its own take from its own input: In 1, In 2 (mono)
  or In 1+2 (stereo), chosen by holding its R or with the right button
  (a menu of the card's inputs); new tracks In 1; kept in the project
  ("input TID N"). A microphone with one channel: every take from it.
  Monitoring hears each track's own input. Before, one take (stereo from
  a card with two inputs) went to every armed track. soundd carries two
  input channels: an interface with more is a further step.
- **A gig's size** (the owner's, 2026-12-30, mynos-dchy.77, .78): 14
  tracks of 2 h, 48 kHz 24 bit (14.5 GB). Measured in QEMU (x86_64, 4
  processors, 4 GB as a Pi 400, the native build): 182 MB held; playing in
  real time. A WAV's track comes at once, in the order the files were
  given, its clip saying "Computing waveform..." where its waveform is not
  yet, drawn as it comes (REAPER's way): the waveforms made on domains of
  their own, a processor fewer than the machine's, each its next file
  (in threads they shared one processor with the window, which the native
  build left blank for minutes); kept beside the recordings in a hidden
  .peaks folder (where the drive goes), else in ~/.euterpe. A render of
  the whole: 27x real time into /tmp, 12x onto FAT32 (2x before: a
  clip's gain a frame boxed its float, and each read made an array, the
  collectors stopping every domain all the time; and fatfs walked every
  read file's chain again at each cluster the render's file took,
  mynos-4ugm).
- **MIDI tracks and a SoundFont player** (the owner's, 2026-12-26,
  mynos-dchy.23, .24): a track may have an instrument (a SoundFont's
  preset) and MIDI clips: on the timeline in frames as audio clips,
  their notes in ticks (960 a quarter) so the tempo moves them. The
  mixer plays a track's notes through its own synthesizer (Mix.slot),
  each event at its frame within the block; a jump: all notes off, the
  sounding ones started again. Sf2 (sf2.ml, written for mynos-e35k.10's
  synthesizer too): presets, instruments, zones by key and velocity
  (preset generators adding to the instrument's), cubic interpolation,
  loops, the volume and modulation envelopes, the vibrato LFO, the
  low-pass, pan, exclusive classes, SoundFont 2.01's default modulators
  fixed (a file's own not read yet), 64 voices. Tried on TimGM6mb and
  FluidR3_GM (test material, not shipped): their presets read, the
  piano at 262.3 and 440.4 Hz for C4 and A4, the drums heard; 8 notes
  held for 10 s in 1.9 to 3.7 s of bytecode. Smf (smf.ml): Standard MIDI
  Files read (formats 0 and 1) and written (format 1). A piano roll for
  a clip's notes. Live input from USB MIDI keyboards: mynos-e35k.10.
- **A drum sequencer** (the owner's, 2026-12-26, mynos-dchy.25): a
  MIDI clip may loop (its notes in [0, loop) repeated across it) and
  swing (the off-beat sixteenths later by up to half a sixteenth);
  Edit.sounding gives the notes as they sound, used by the mixer, the
  lane and the step view alike. A drum track is a MIDI track on the
  SoundFont's bank 128; its clips open in a step grid (a row a GM drum,
  a step a cell), a view of the same notes, so the piano roll and MIDI
  export see them too. A kit of one's own samples: not yet.
- **Mixing aids** (the owner's, 2026-12-27): a track's polarity
  (inverted before its inserts; mynos-dchy.27); tracks aligned (align.ml:
  GCC-PHAT over the selection or the first 10 s of each track's own
  sound, no inserts, unity, centred; both faded in and out first, a
  Tukey window, for their cut ends, at one moment in both, are clicks
  that whitening raises above music's thin top and drew the peak to 0 on
  a real gig; the peak's sign the polarity; a confidence, peak over the
  mean, at least 6) and moved by their lag, cut at 0. Gain staging
  (mynos-dchy.28): each audio track's own sound in 50 ms windows, those
  under -50 dBFS and then those 20 dB under the rest left out, its
  clips' gains moved to -18 dBFS RMS (24 dB at most). Measured on a gig
  and a copy of it 25 ms late, inverted, 12 dB down: -25.0 ms, inverted;
  -13.8 and -25.8 dBFS, moved by -4.2 and +7.8 dB. The masking view
  (mynos-dchy.29): the mixer, live only, keeps each track's spectrum
  after its fader in sixth-octave bands from 25 Hz (a 4096-frame FFT,
  falling 3 dB a look) under a lock the EQ panel reads; behind the curve
  the other tracks' loudest, this one's a line, a band lit where both
  are above -60 dBFS within 6 dB, the track scoring most (6 dB less the
  difference, summed over its bands) named. Off by default; nothing
  computed for it but the FFT, about 12 a second a track.
- **Vocal riding** (the owner's, 2026-12-27; mynos-dchy.30): written on
  the track's volume lane, not an insert: visible and editable, the same
  every play, free at playback, and no key input needed (inserts have
  none). ride.ml: the vocal after its inserts (their lanes kept), before
  its fader, and the rest of the mix as heard (the master's chain left
  out), in 50 ms windows; a word's level over 150 ms, the music's bed
  over a second; sung where above -50 dBFS and 20 dB under the mean of
  the loud part; the target the music plus a distance (typed, or the
  median as it sits) or the vocal's own median; the moves clamped to the
  range, joined on a line across gaps, smoothed both ways (no lag; 50,
  150 or 400 ms), reduced to points by Ramer-Douglas-Peucker (0.3 dB).
  Written over the selection or the whole track on top of the lane or
  the fader already there, anchors at the ends keeping the rest. On the
  fader, after the inserts: a compressor still does its part, the rider
  the phrase-to-phrase level. QEMU x86_64: phrases at -10 and -24 dBFS
  over 20 s of a gig: 52 points, -6 to +6 dB, 3.1 dB under the music.
- **Chains and presets of one's own** (the owner's, 2026-12-26): a
  chain saved by itself (Project.chain_to_string: the inserts' keys,
  bypass, settings, plugins' states in base64) in ~/.euterpe/chains,
  offered in the picker with the ready-made ones; an effect's presets
  the same, one insert, in ~/.euterpe/presets/KIND. A plugin takes a
  preset's state only as it starts: the mixer starts it again
  (Mix.restart_insert).
- **Plugins (CLAP)** (the owner's, 2026-12-25: "Clap plugin!"): VST
  binaries are Windows', macOS' or a Linux desktop's: not loadable without
  that desktop (or Wine, doc/decisions/wine.md, only proposed). Open
  plugins compiled for MyNOS can be: CLAP (MIT, a small C interface;
  ports/clap carries its headers, 1.2.11).
  - **A process a plugin:** `claphost FILE NAME` (ports/clap, C, a
    dynamic program: loader.md's dlopen) loads the plugin, registers NAME
    and serves Euterpe on one channel kept open: a list of what the file
    holds, a plugin created, its parameters, audio processed a block at a
    time (float stereo; parameter changes as CLAP events), its state saved
    and loaded. A plugin that crashes takes its process down, not the
    mix: Euterpe passes the sound through that insert and says so. Euterpe
    gone, the channel breaks and claphost ends.
  - **Plugin windows** (2026-12-25, mynos-coe7): Euterpe draws a
    plugin's parameters as knobs (the params extension), as it does its
    own effects'; a plugin's own window, X11's (CLAP's gui extension,
    embedded; LV2's X11UI with ui:parent), opens by the panel's Window
    button through the X server (the xserver package's Xmynos, started on
    :1 if no DISPLAY) and the xlibs package. It is another instance of
    the plugin in a host of its own, without sound: its host makes a
    top-level X window (`ports/clap/host/xwin.c`, libxcb loaded only
    then, so the hosts run without X) and keeps the plugin's timers, fds
    and idle going between requests. Settings go both ways once a frame
    (requests G, E, H): what is turned in the window becomes an edit of
    the project (one undo step per burst), so it is saved, undone and
    automated as Euterpe's knobs are; Euterpe's knobs and automation move
    the window's. Win32's and Cocoa's windows: none.
  - **Where plugins are:** /home/user/.euterpe/clap and the packages'
    /usr/local/pkg/NAME/clap (a plugin collection is a native package of
    its own, its own license), then pkgsrc's shared prefix's
    /usr/local/lib/clap, lv2, vst3 (as on other Unix systems; 2026-12-28,
    mynos-dchy.40: checked with guitarix's Tube Screamer put there, found
    in QEMU); found when Euterpe starts, in a thread.
    Everything of Euterpe's in the user's home is in /home/user/.euterpe
    (the owner's, 2026-12-25): its cache, autosave, clap/, lv2/, irs/.
  - **In the mix:** an insert like the others: its settings the plugin's
    parameters by number (in the project, its file and id: `clap:FILE#ID`),
    automated alike; each mixing (playing, a render) its own instance.
    Latency compensated (mynos-dchy.11): a plugin's latency as its host
    reports it (asked once it is active), the limiter's look-ahead; each
    bus waits for its slowest sender, the master for its slowest path, and
    the sources are read that far ahead, so what is heard is the timeline
    where the playhead is. A plugin's own state is kept in the project
    (base64 of its host's bytes; LV2's through lilv: mynos-dchy.10). Not
    yet: notes and instruments.
  - **C++ plugins** (2026-12-25): built with musl's g++ (the mynos-dosbox
    container's cross compilers), libstdc++.so.6 and libgcc_s.so.1
    shipped beside them; their libc.so is the libc running (musl's
    loader). Proven on x86_64 (QEMU) and the Pi 500.
- **LV2 plugins** (the owner's, 2026-12-25: Guitarix's effects, which
  Reaper shows from guitarix's LV2 set): `lv2host`, built as claphost
  is and speaking its messages, so Euterpe treats both alike; lilv and
  its libraries (serd, sord, sratom, zix; ISC) inside it to read the
  bundles' Turtle. LV2 keeps a plugin's DSP and its UI in separate
  libraries: the DSP alone is loaded for the sound, its control ports
  become knobs; the UI library only for its window (above).
  The features guitarix's plugins ask for are given: URID map, options,
  bounded block length, worker (impulse responses loaded off the audio
  path), log. Bundles from /home/user/.euterpe/lv2 and the packages'
  /usr/local/pkg/NAME/lv2. Guitarix's set built for MyNOS (its Faust-
  generated C++, zita-convolver and zita-resampler, fftw3 under them) is
  a native package of its own (GPL), their windows too (xputty, cairo on
  Xlib, built against xlibs).
- **VST3 plugins** (the owner's, 2026-12-25, mynos-lggz): `vst3host`, a
  third host speaking claphost's messages, on the VST3 SDK 3.8.1 (MIT
  since 3.8): its hosting classes (PlugProvider: component and controller
  connected, the processor's state told to the controller), parameters in
  their plain values (normalizedParamToPlain), Euterpe's changes as each
  parameter's queue, states saved as the component's and the controller's,
  windows as IPlugView X11 embedded views with the run loop they ask for.
  VST2 has no SDK any more: none. Linux VST3 downloads are glibc programs:
  plugins are built from source with musl's g++, as C++ plugins are;
  vst3host links MyNOS's libc and carries libstdc++/libgcc_s beside it,
  which the plugins share. The SDK's mda set is a package (mda-vst3, MIT).
  Not yet: windows of a real plugin (VSTGUI needs more X libraries and
  fonts; JUCE ones too), instruments.
- **Recording** (mynos-nxp9, 2026-12-25): on soundd's duplex stream
  (sound.md's 9: the card's input and output on its clock, periods of 256
  frames, rings shared with soundd, its round trip known). A track is
  armed (its R); Rec (Shift+R) opens the stream, plays silence for a
  pre-roll of 20 periods (the stream's lead settles), then plays the
  timeline through it from the playhead and writes the input to a take
  (a float WAV beside the project, or in /home/user/.euterpe/takes);
  armed tracks are heard through their own inserts, fader and pan
  meanwhile (Options: hear armed tracks). Stopped, the take is opened
  (its waveform) and placed on each armed track at the frame the
  recording began, its first lead periods (the round trip) left out, so
  what was played lands where it was heard. The card's rate must be the
  project's (no resampling in the loop). Options: a metronome (clicks of
  20 ms on the tempo's beats, mixed into what plays, never into the take),
  a bar counted in (the timeline played from a bar earlier, clicks
  before the start), punch in and out on the selection (from a bar before
  it when the playhead is past its start; the take placed on the
  selection alone; stopped when what is heard passes its end). Euterpe reaches the stream
  through runtime primitives called by name (Caps' way): on an older
  MyNOS it says it cannot record. USB interfaces too (sound.md's 9).
  The latency measured (Mix, a cable from output to input): six clicks
  half a second apart found in the input, the median less soundd's round
  trip kept per rate (~/.euterpe/latency), added where takes go. In QEMU
  (fakedev's loop): the six within the same frame, 163.3 ms (soundd said
  107.7); a take in a later session landed 3.4 ms late: the offset at a
  stream's start varies by some milliseconds there (QEMU's usb-redir,
  fakedev's own clock, or what is queued when the counts begin: a real
  interface will tell, mynos-nxp9.2). With a cable, monitoring feeds back
  (each click again a round trip later). Not yet: inputs chosen per
  track; USB MIDI for instruments.

## Milestones

1. **The gig, cut into songs:** WAV opened (then FLAC, and MP3 through
   decodeAudioData), its cache and peaks; tracks and clips on a timeline,
   waveforms; cut, copy, paste, split, move, undo; a track's gain, pan,
   mute, solo, live; the master's meters (peak, LUFS); markers and
   regions; a region rendered to WAV. Measured on the Pi 500: a full gig
   loaded, split, each song exported.
2. **Effects and the master's chain:** EQ, compressor, limiter, reverb,
   delay, modulation; buses and sends; normalize to a loudness.
3. **Automation**, then the silence finder and batch export polished.
4. **Plugins (CLAP)** (wanted: 2026-12-25), then effects of our own
   (convolution).

## Not now

Recording with monitoring, MIDI, instruments and a piano roll, video.

## The tempo map (mynos-dchy.62, 2026-12-29)

The owner: BPM, beats per bar, shortened bars, and tempo changes. The
project keeps its start's tempo and meter and a list of changes, each at
a bar's start (`tchange`: bar, BPM, meter); a shortened (or longer) bar
is a meter for one bar and the next bar's change back. Everything that
counts beats goes through the map's segments (each from a change: where
it begins in frames and in MIDI ticks): the grid on the time bar and over
the tracks, snapping to beats, the metronome (its count-in before 0 at
the start's tempo), the count-in bar, and MIDI notes (ticks from a clip's
start converted through the map, so a change inside a clip moves the
notes after it). Edited by a right-click on the time bar in bars: tempo
and meter from that bar, that bar alone in another meter, the change
taken away; the Grid fields set the start's. The piano roll's grid, the
step editor's pattern and a new drum clip go by the meter where their
clip is; a MIDI file's tempos and time signatures come in with it (into
an empty project: each change at the nearest bar's start) and go out
with an export (mynos-dchy.63).
