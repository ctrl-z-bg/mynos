# Decision: media, sound and video that play (mediad)

- **Issues:** none yet
- **Date:** 2026-12-02
- **Status:** draft, for the owner to review. Nothing is built. Open
  choices are marked **(open)**, each with a recommendation. Decided by
  the owner (2026-12-02): H.264 and AAC are in (choice 9); hardware
  decoding is to be investigated (choice 11).

## Why

Ariadne plays no media. `<audio>` and `<video>` get a box on the page,
but the media element answers as the HTML Standard says a user agent
that plays nothing must answer:

- `canPlayType()` is `""` and `play()` rejects with `NotSupportedError`;
- a source fails with `MediaError` 4.

That is correct, but a large part of the web stops there:

- podcasts and internet radio;
- the sound effects and music of games, through `<audio>` and Web Audio;
- video, from a page's own `<video src>` to the streaming players
  (YouTube, Twitch, the HLS and DASH players).

The rest of MyNOS cannot play them either. `play` and the module `Sound`
read WAV files only, and the system has no decoder for any compressed
audio or video format.

## What there is

- **soundd** (`sound.md`) is the sound server and driver, in C.
  - Up to 8 streams, mixed at one fixed format: 22050 Hz, 16-bit stereo.
    That is enough for tones and emulators, but too low for music.
  - Each stream queues up to a second; a write waits while it is full,
    so the card sets the pace.
  - One volume for everything, and no request that tells a client how
    much of its stream has been played.
  - Cards: the Sound Blaster 16 on the PC; HDMI on a Pi 4 or 400. QEMU's
    AArch64 `virt` machine has no sound.
- **imaged and compd** are the pattern to follow:
  - C that parses untrusted bytes runs in a service of its own, with the
    reference libraries vendored unchanged;
  - an OCaml client lives in mynos-lib;
  - Ariadne uses the service and is not linked against it.
- **Shared pixels**: a window's pixels are a message that stays shared
  between the program and displayd (`display/1`'s `attach`). `Gfx.blit`
  copies pixels in C.
- **Ariadne's network**:
  - its Loader fetches whole bodies;
  - streamed bodies are not done yet (mynos-3a9g.28);
  - it sends no `Range` requests.
- **displayd** gives a window the whole screen (`display/1`'s
  `fullscreen`, from `next`). That is what `requestFullscreen()` on a
  video needs.

## The choices proposed

### 1. A service: mediad

- **mediad**, a C service registered as `media`, with protocol
  `media/1`, in `services/media/`.
- **What it does:** it reads containers, decodes audio and video,
  resamples sound, converts and scales pictures.
- **Why one service:**
  - media bytes come from servers, so their parsing is untrusted and
    belongs in a process of its own (`browser.md`: "C only in services
    for specific jobs");
  - the work is per sample and per pixel, which bytecode does worst
    (`browser.md`, rule 1).
- **Who uses it:**
  - Ariadne;
  - `play`, which plays MP3, Ogg and FLAC files from the shell;
  - later, a player app and any program that wants sound from files.
- **When it runs:** started at boot (init.rc), after compd, so that the
  other programs keep their pids.

### 2. The decoders: reference libraries, unchanged

Each library is vendored under `third_party/`, with a `README.mynos`
naming its release and commit, as libwebp has.

| Format | Library | Licence |
|---|---|---|
| MP3 | minimp3 | CC0 |
| Vorbis | libvorbis, its decoder (Xiph's reference) | BSD-3 |
| Opus | libopus | BSD-3 |
| FLAC | dr_flac | public domain or MIT-0 |
| WAV | mediad's own code (PCM, μ-law, A-law, IEEE float) | — |
| VP8, VP9 | libvpx, its decoder only | BSD-3, with a patent grant |
| AV1 | dav1d | BSD-2 |

Containers:

- **Ogg:** libogg (BSD-3).
- **WebM and Matroska, MP4 (ISO BMFF, plain and fragmented):** readers
  of mediad's own, in C. Only the parts that the formats above need:
  - EBML elements, clusters and cues;
  - `moov`, `moof`, `trak`, `stsd`, `sidx`.

  Large libraries such as libavformat bring far more than this needs.
- **MPEG-2 transport streams:** none. HLS players in JavaScript (hls.js)
  convert TS to fragmented MP4 themselves before handing it to Media
  Source Extensions.

Every one of these formats is royalty-free; MP3's patents expired in
2017. H.264 and AAC are added by choice 9.

**Vorbis: libvorbis, not stb_vorbis** (changed while building A1,
2026-12-02). stb_vorbis reads Vorbis only inside Ogg; WebM and MP4 give
mediad bare Vorbis packets, which libvorbis's decoder takes as they are,
from any container. libvorbis is also the format's reference decoder.

**Assembly code:**

- First, every library is built with its plain C code only:
  - libvpx: `--target=generic-gnu`;
  - dav1d: `-Denable_asm=false`.

  That way it builds and behaves the same on i386, x86-64 and AArch64.
- Each library's SIMD code (x86's SSE and AVX, AArch64's NEON) is added
  later, one architecture at a time, when a measurement in MyNOS shows it
  is needed. **Replaced (the owner's, 2026-12-03):** efficiency is a goal
  of its own, so each library's SIMD is used on every architecture that
  has it, "fast enough" or not: no wasted cycles (V3, below).

### 3. The protocol: media/1

A **session** is one media resource:

- `open hint`: the MIME type, or `""` for mediad to sniff it, following
  the MIME Sniffing Standard's rules for audio and video.
- `feed session bytes`: the resource's bytes, in order. A whole file, or
  a piece as it arrives.
- `info session`: the container, the tracks (codec, rate, channels,
  picture size) and the duration, once known.
- `seek session time`: mediad answers with the byte offset to continue
  from. The client fetches from there with a `Range` request.
- `play session`, `pause session`, `volume session v`.
- `frame session`: the picture due now, as described in section 4.
- `close session`.

Plus:

- `can_play type`: for `canPlayType()` and `isTypeSupported()`. It
  answers `"probably"`, `"maybe"` or `""` from the type and its `codecs`
  parameter.
- `describe`, as every service.

**As built in A1** (`services/media/mediad.c`, appendix E.15): `open`,
`feed`, `info`, `play`, `pause`, `volume`, `close` and `can_play` as
above, and three more that playing showed were needed:

- `end session`: all the bytes have been fed. Until then, a decoder
  that runs out of bytes waits for more; after it, the media ends there.
- `status session`: the state (not played yet, playing, paused, ended,
  failed), the time played and the error, for `currentTime` and the
  events.
- `wait session`: answers once the media has ended or failed (`play`
  waits with it).

`frame` comes with V1. **As built (V1, first part):** not a `frame`
request but a ring of pictures, which mediad fills at their times:

- `vinfo session`: the video's codec (`""` none) and picture size, from
  the container.
- `vring session width height slots`, then the ring on the same
  connection as a shared message (as soundd's `open_shared`): a header of
  16 words of 24 bits in its first rows of `width` words (the picture
  shown's sequence number, its slot, its time in ms, the pictures shown
  and dropped, the picture's own size), then each slot's pixels
  (0xRRGGBB, `width` x `height`). A Gfx buffer is such a ring: Ariadne
  reads its header with `Gfx.get` and blits the slot shown. Another
  `vring` (the box resized) replaces it.

**Seeking, as built in A2:** `seek session time` answers the byte offset
to feed from next. That is the end of the bytes fed so far when the
place is in them or comes in order, otherwise the place itself: mediad
drops what it holds and the client fetches from there with `Range`. A
seek that waits for its bytes shows as state 5 (seeking) in `status`.
Each format places the decoder before the target, resets its codec, and
drops the frames before the target:

- **Exact:** WAV, MP3 and ADTS (their frame headers counted), FLAC
  (dr_flac's own seek), Ogg (a page primes the decoder and its granule
  gives the place), MP4 (`stts` and the sample table).
- **To the millisecond:** WebM, whose timestamps are milliseconds.
- **Estimated:** an MP3 place past the bytes held (the Info header's
  average frame, Xing's table, or the first frame's size).
- **Not yet jumps:** FLAC waits for all its bytes, a fragmented MP4
  decodes from its start, Ogg and WebM wait for their bytes in order.

`mediatool FILE OUT PIECE SEEK_MS [AFTER_MS]` checks this against a full
decode.

**Ariadne's `<audio>`, as built in A2:** each media element's resource is
a mediad session and a thread of Ariadne's that fetches its bytes
(`Loader.stream`: a `Range` request, `bytes=0-` at first, from mediad's
offset after a seek; a server that answers 200 is read from its start)
and feeds them (`ariadne/media_element.ml`). The element itself is the
prelude's: the HTML Standard's load and resource selection algorithms
(`src`, else `source` children in order, their `type` asked of
`canPlayType`), the resource fetch (its ready states and events,
`progress`, `stalled`, `suspend`), `play()` and `pause()` with their
promises, seeking, the end and `loop`, `volume` and `muted`, `buffered`,
`played`, `seekable`. `preload=none` fetches nothing until it plays;
`preload=metadata` holds the fetch once the headers are read. Autoplay
(the `autoplay` attribute, `play()` before the user has used the page)
is allowed when muted, after the user's first click, or with
`ARIADNE_AUTOPLAY` set (WPT runs). A `playbackRate` other than 1 throws
`NotSupportedError`, as the Standard allows: mediad plays at the media's
own speed. Without a sound card mediad plays on a clock, so a page's
media still advance, end and fire their events. `ariadne --check-media`
(lane g) checks an `<audio>`'s events, a seek and its end.

The session opens once the response's head is in: its `Content-Type`
is the supplied MIME type that mediad's sniffing falls back to (the MIME
Sniffing Standard's rules for audio and video: an `isom` MP4 has no
signature), a file's name says it for `file:`, a `source`'s `type` when
neither does. An element selecting a resource delays the window's `load`
(its delaying-the-load-event flag: until `loadeddata`, a failure, a
suspend, or a wait for a `source`); `source` children are walked with the
Standard's pointer, which moves with the children inserted and removed
around it; an element removed from its document pauses at the next stable
state; a URL's `#t=` (Media Fragments) sets where it starts. The prelude's
timers are each a task: the microtask checkpoint runs after each one.
A page without scripts that has media elements gets its session all the
same (their steps are the prelude's): the episode pages of Hacker Public
Radio have none.
WPT's media-elements and the-audio-element (but text tracks): 472 of
670 subtests (2026-12-02); text tracks, `loading=lazy`, `playbackRate`,
`moveBefore`, MediaSource and video are their own work.

**Live streams (A3):** internet radio is a `200` with no length and no
`Accept-Ranges` (Icecast's; SHOUTcast's `ICY 200 OK` read as HTTP/1.0,
as browsers do). Ariadne tells mediad so (media/1's `live`): mediad then
holds only a window of its bytes, those more than 256 KB behind the
reader's place dropped once they make a MB, and at most 8 MB ahead of it
(a long-paused stream skips there when it plays again); its duration
stays unknown (`Infinity`, nothing seekable) and it does not seek. An
Ogg station is a chain of logical streams, one a song (RFC 3533, 4):
read on from link to link, at the same rate and channels. A slow stream's
bytes go to mediad at least every quarter of a second, so the element
progresses and does not stall.

A media above soundd's 96000 Hz (a 192 kHz Vorbis, as HPR's are) plays at
a k-th of its rate: mediad averages each k frames into one; times stay
the media's.

**Limits:**

- a session's memory, its buffered bytes and its decoded frames are each
  capped;
- a stream that exceeds a cap fails that session, with a decode error,
  and nothing else.

### 4. The data's way

- **Sound does not pass through the browser.** mediad opens a soundd
  stream for each session that has sound and writes the decoded samples
  to soundd itself. Ariadne sends only the controls: play, pause, seek
  and volume.
- **Pictures:**
  - mediad decodes and converts YUV to RGB, scaled to the size of the
    element's box (which Ariadne sends);
  - the result goes into a ring of a few frames, in one message that
    stays shared with Ariadne, as a window's pixels are with displayd;
  - at each animation frame, Ariadne blits the frame that is due with
    `Gfx.blit`, in C;
  - no OCaml code touches a pixel.
- **The clock:**
  - with sound, the time is soundd's count of frames played (choice 5);
  - without sound, the system clock;
  - video frames follow it: one late by more than a frame is dropped;
  - `currentTime`, `timeupdate` and `ended` come from the same clock.
- **Bytes in:**
  - Ariadne's Loader fetches the resource and feeds it to mediad;
  - large files are fetched in pieces with `Range` requests (new in
    `Http`), which also serve seeking;
  - for internet radio, the bytes are fed as they arrive, which needs
    streamed bodies (mynos-3a9g.28);
  - with Media Source Extensions, the bytes come from JavaScript
    (`appendBuffer`), through jsd and Ariadne (choice 7).

### 5. soundd: real music rates, a clock, a card for virtual machines

- **The card's rate is 44100 Hz.**
  - The SB16 plays it (DSP 4.xx).
  - HDMI takes it directly, so `hdmi.c` no longer doubles each sample.
  - **(open)** 48000 Hz suits Opus and video better, but the SB16 cannot
    play it. Recommendation: 44100 Hz on the SB16; 48000 Hz on the cards
    that have it (virtio, HDMI).
- **A stream has a rate.**
  - `sound/1`'s `open` stays at 22050 Hz, so `zxspectrum`, the
    emulators and `play` keep working unchanged.
  - A new request opens a stream at any rate, and soundd resamples it to
    the card's.
- **Each stream gets its own volume**, as well as the mix's: a media
  element's `volume` and `muted`.
- **`position stream`** gives the number of frames of that stream that
  the card has played. This is the clock that audio and video follow.
- **Samples in a shared ring.** Each stream has a ring of samples shared
  between the client and soundd, instead of a copy in every request:
  176 KB a second at 44.1 kHz, more with several streams. Requests then
  only say how far the ring is filled.
- **virtio-sound**, a third card for soundd, through libmynos's virtio
  transport (`virtio.md`):
  - it gives sound to AArch64's `virt` and to x86-64 virtual machines;
  - QEMU 8.2 and later have it as `virtio-sound-pci`;
  - `run-qemu.sh`'s `VIRTIO=1` adds it, like the disk and the network
    card.

### 6. Ariadne: the media element as the HTML Standard says

Built on mediad, in `js_prelude.ml` and Ariadne's OCaml.

**What it gets:**

- choosing a source, from `src` or from the `<source>` children in
  order, with their `type`s;
- `networkState`, `readyState`, `buffered`, `seekable`, `played`;
- the events, in their order: `loadstart`, `durationchange`,
  `loadedmetadata`, `loadeddata`, `canplay`, `canplaythrough`, `play`,
  `playing`, `waiting`, `timeupdate`, `pause`, `seeking`, `seeked`,
  `ended`, `volumechange`, `error`;
- `currentTime` and `fastSeek()`, `duration`, `loop`, `volume`, `muted`,
  `preload`;
- `videoWidth` and `videoHeight`, as the video's natural size for
  layout, with `object-fit` and `object-position`, and the `poster`
  image.

**Native controls** for the `controls` attribute, drawn by Ariadne:
play and pause, a timeline, the time, volume, and full screen through
displayd's `fullscreen`.

**Autoplay (open).** The HTML Standard leaves the policy to the browser.
Recommendation, as other browsers do:

- an element plays without a user activation only if it is muted;
- otherwise `play()` rejects with `NotAllowedError` until the page has
  had a click or a key;
- `navigator.getAutoplayPolicy()` says the same.

**A hidden tab** keeps playing sound and stops drawing video.

**Text tracks:**

- WebVTT parsed in OCaml: it is text;
- `<track>`, `TextTrack`, and cues drawn over the video.

**`playbackRate`:** later, as resampling in mediad, without keeping the
pitch.

### 7. Media Source Extensions

Streaming players (YouTube, Twitch, hls.js, dash.js) do not give the
browser a URL to play. They fetch pieces of the stream themselves and
append them to a `SourceBuffer`.

**What is built:**

- `MediaSource` and `SourceBuffer`, as the specification describes:
  - `isTypeSupported()`, through `can_play`;
  - `appendBuffer`;
  - `remove`;
  - `abort`;
  - `timestampOffset`;
  - `appendWindowStart` and `appendWindowEnd`;
  - `buffered`;
  - `endOfStream`.
- The byte stream formats: WebM and fragmented MP4.
- **Eviction:** a SourceBuffer's quota, with the coded frame eviction
  algorithm, and `QuotaExceededError` past it.
- `ManagedMediaSource`, later.

**The bytes' way:** an `ArrayBuffer` goes from QuickJS to jsd's DOM IPC,
then to Ariadne, then to mediad's `feed`:

- a large message travels in pages, mapped, not copied (`compd.md`, "The
  data's way");
- the OCaml binding copies each message once, which is about 50 µs for
  500 KB;
- a stream's few MB a second cost little.

**What it makes possible:** YouTube serves VP9 or AV1 video with Opus
audio to a browser that announces those, so with choices 2 and 7 it is
within reach.

### 8. Web Audio, a subset

Games and many sites play their sounds through an `AudioContext`.

- **The audio graph is computed in mediad, in C.** QuickJS would have to
  compute 44100 samples a second, which it cannot do reliably.
- **JavaScript holds handles to the nodes** (`browser.md`, rule 2).
  Creating a node, connecting it, and setting or scheduling an
  `AudioParam` are messages to mediad.
- **mediad renders the graph** in blocks of 128 frames, as the
  specification defines them, into a soundd stream.

The first nodes:

- `AudioBufferSourceNode`, with `decodeAudioData` through mediad's
  decoders;
- `GainNode`, `StereoPannerNode`, `OscillatorNode`, `BiquadFilterNode`,
  `DelayNode`, `DynamicsCompressorNode`;
- `AnalyserNode`, for visualisers;
- `MediaElementAudioSourceNode`;
- `AudioParam`'s automation: `setValueAtTime`, the ramps,
  `setTargetAtTime`, `setValueCurveAtTime`;
- `OfflineAudioContext`, the same graph rendered as fast as it can be.

**As built in A4** (2026-12-02):

- **The path:** jsd's native `__audio(op, numbers, blobs)` speaks
  `webaudio/1` to mediad directly (one request, `call (op:S, group:I,
  numbers:L<F>, blobs:L<S>) -> (numbers:L<F>, blobs:L<S>)`, as `dom/1`
  is one), its blobs the bytes of typed arrays: samples never become
  strings, nor pass through Ariadne. The group is jsd's context: its
  objects are freed when the page goes. Errors are plain `Error`s
  (QuickJS-ng's `InternalError` cannot be caught).
- **The samples stay in mediad.** An `AudioBuffer` is a buffer of
  mediad's, the script holding its handle: `decodeAudioData` sends the
  file's bytes once (decoded by mediad's decoders, resampled with a
  windowed sinc), an `OfflineAudioContext`'s rendering is one; a
  channel's samples go to the script only when it reads them
  (`getChannelData`), and back when a source acquires the contents (the
  arrays then no longer the buffer's, not detached: as the engines do,
  and as WPT expects). A game's sounds never leave mediad.
  `decodeAudioData` keeps every channel of the file (the decoders' floats,
  before the players' stereo mix), and refuses what would be over 256 MB
  of samples.
- **The engine** (`services/media/webaudio.c`, no input or output: a
  host program drives it) pulls the graph from the destination once a
  quantum; AudioParams' timelines as 1.6.3 has them, frame times
  computed as `frame / rate`; the channels' mixing of 6; cycles found
  again when the connections change (Tarjan's), muted without a
  DelayNode, a DelayNode in one clamped to a quantum (it reads first,
  its input written once the quantum is rendered). Nodes: gain,
  buffer source (the specification's playback algorithm, sub-sample
  starts), oscillator (band-limited tables, a third of an octave each),
  constant source, stereo panner, delay, channel merger and splitter,
  biquad (the specification's coefficients and limits), analyser,
  wave shaper (oversampled 2x and 4x by windowed-sinc filters, 24 frames
  of latency), IIR filter, panner (equal power; HRTF the same for now)
  with its listener, dynamics compressor, media element source, and the
  convolver (uniformly partitioned FFT convolution, a quantum a
  partition; 1, 2 or 4 response channels). A host program checks the
  engine (`watest`, lane g on each architecture).
- **`ScriptProcessorNode`** (the owner's, 2026-12-03: deprecated, but
  Emscripten's SDL2 audio and older pages play through it, and WPT
  measures with it): mediad gathers its input a buffer at a time while
  its script listens; each buffer is an `audioprocess` event in jsd (a
  task), its `outputBuffer` sent back and played two buffers after the
  input (offline, as WPT's simple-input-output has it; an offline
  rendering stops at each buffer for the script), a realtime context's
  a fifth of a second at least (jsd polls every 20 ms; `playbackTime`
  says when). The event's buffers are the script's own arrays.
- **Realtime contexts** render ahead into a soundd ring of a tenth of a
  second (without a card, a clock), in mediad's player thread, paced
  (20 ms of frames a turn, a turn each 10 ms, while the ring is more than
  half full: `currentTime` moves evenly, what a script schedules a little
  after it is still ahead of the rendering); an
  `AudioContext` runs at once when the page may play sound (the user
  has used it, or `ARIADNE_AUTOPLAY`; its state "running" from a task
  after, 1.2.1), else from `resume()` after that.
- **A media element's sound into the graph**: its mediad session, routed
  by its owner (Ariadne, media/1's `route`), writes into the node's feed
  (half a second) instead of soundd's ring; the node takes it at the
  context's rate; the element's time is what the graph took.
- **WPT** `webaudio` (but AudioWorklet and MediaStream):
  4132 of 4216 subtests, 227 tests (2026-12-02, four processors). Lane
  g hears a page's game sounds on the card (`ariadne --check-media`: an
  effect decoded, a beep). What fails: tests that need
  `ScriptProcessorNode` or `MediaStream`; render quanta of other sizes
  (`renderSizeHint`, an offline context rendered in chunks:
  mynos-gyzz.14); HRTF; exact-equality checks of k-rate inputs and of
  far panner distances (float rounding of another order).

**Later or never:**

- `AudioWorklet`, which runs JavaScript in the audio thread: QuickJS
  cannot meet its deadlines;
- `PannerNode`'s HRTF spatialization; long convolver responses cost a
  multiply-add per partition and bin each quantum (non-uniform
  partitions would be cheaper).

### 9. H.264 and AAC: in (the owner's, 2026-12-02)

Much of the web serves only these: most HLS streams, many sites' MP4
files, and some of YouTube's formats. The owner's choice: MyNOS plays
them.

| Format | Library | Licence |
|---|---|---|
| H.264 (AVC), Constrained Baseline, Main and High profiles | openh264, its decoder only | BSD-2 |
| AAC (LC, HE-AAC v1 and v2) | FAAD2 | GPL-2.0-or-later, so compatible with MyNOS's licence |

- **Not fdk-aac:** its licence is not a free-software licence, and is
  not compatible with the GPL.
- **Patents:** both formats are still covered by patents in some
  countries. Cisco's patent licence for H.264 covers only Cisco's own
  binaries, not builds from source. Building and distributing these
  decoders may need patent licences, depending on the country. The
  documentation says so, and the build has a switch that leaves the two
  decoders out (`MEDIA_PATENTED=0`), for whoever needs an image without
  them.
- **Consequences:**
  - `canPlayType()` and `isTypeSupported()` answer for `avc1.*` and
    `mp4a.40.*` codec strings;
  - the MP4 reader of choice 2 reads `avc1`/`avcC` and `mp4a`/`esds`;
  - MPEG-2 transport streams still need no reader: hls.js converts them
    to fragmented MP4.
- **openh264's assembly code** (x86 and AArch64) follows the same rule
  as the others' (choice 2): plain C first.
- HEVC (H.265) has no decoder of ours: few browsers play it on the web,
  and its free decoders (libde265, LGPL) and patent pools are a decision
  of their own. It is played where a driver decodes it (choice 11), and
  there only do `canPlayType()` and `isTypeSupported()` say so.

### 10. DRM: Clear Key only

- Encrypted Media Extensions are a W3C standard, but the key systems
  that streaming services use (Widevine, PlayReady, FairPlay) are closed
  and licensed only to large browser vendors.
- Netflix, Disney+, Spotify's web player and similar services can
  therefore never play in Ariadne.
- **What can be done** is the standard part:
  - `requestMediaKeySystemAccess` rejects every key system except
    `org.w3.clearkey`;
  - Clear Key, which EME requires every implementation to support, is
    AES-128 in CTR or CBCS mode on the samples, with keys that the page
    gives;
  - mediad decrypts with the AES of mbedTLS (`third_party/mbedtls`, as
    netd uses it).
- Clear Key is used mostly in tests (WPT's `encrypted-media`), seldom by
  real sites. It comes last, if at all.

### 11. Hardware decoding (to investigate, the owner's, 2026-12-02)

Software decoding is the baseline everywhere (choices 2 and 9).
Hardware decoding would take the work off the processors, above all
for H.264 and HEVC at 720p and more, and on the Raspberry Pi. What
exists, as of 2026-12-02:

- **Virtual machines: virtio-media.**
  - VIRTIO 1.4 defines a media device (device ID 48): V4L2's interface
    carried over virtio. A decoder is V4L2's stateful memory-to-memory
    decoder: the guest gives compressed buffers, the host gives
    pictures.
  - QEMU's side is `vhost-user-media` (Albert Esteve's series, June to
    September 2026, pulled into the virtio maintainer's tree in
    September 2026). The decoding is done by a vhost-user daemon on the
    host, such as rust-vmm's `vhost-device-media`, which can use the
    host's own decoders.
  - The QEMU installed here (11.0.3) has neither virtio-media nor a
    video device. Which QEMU release ships it, and which of the
    daemon's back ends decode H.264 on the host's GPU, must be checked.
  - The older proposal, virtio-video (its specification at v10 in
    February 2026), is being overtaken by virtio-media.
  - For MyNOS: a virtio driver like vblkd and netd, through libmynos's
    virtio transport (`virtio.md`), speaking V4L2's structures as
    virtio messages. One driver gives every codec that the host
    decodes, on x86-64 and AArch64 alike.
- **virtio-gpu.** Its video paths (virglrenderer's VA-API, Vulkan Video
  through "native contexts") are experimental, tied to Mesa's drivers in
  a Linux guest, and not in QEMU's releases. Not a path for MyNOS.
- **Raspberry Pi 4 and 400 (BCM2711).**
  - H.264: a hardware block that the VideoCore firmware drives. Linux
    reaches it through VCHIQ and MMAL (the `bcm2835-codec` V4L2
    driver), not through registers. MyNOS would need a VCHIQ driver;
    Circle has one for its sound, which is a starting point.
  - HEVC: a separate block ("rpivid"), a stateless decoder driven
    through its registers. Linux's driver is under review (v5 in
    February 2026); its source is the documentation. A stateless decoder
    needs the stream parsed by the driver (slice headers, reference
    lists), so it is more work than a stateful one.
- **Raspberry Pi 5 (BCM2712).** Only the HEVC block: no H.264 hardware
  at all. Its Cortex-A76 decodes 1080p H.264 in software (about 15% of
  the processor at 1080p30, as reported for Linux).
- **PCs without a virtual machine (Intel, AMD).** Their decoders are
  part of the GPU (Intel's media engine, AMD's VCN), driven with the
  GPU's command buffers and signed firmware. That means a GPU driver,
  which MyNOS does not have. Out of reach, short of a GPU driver.

**The shape, if it pays:**

- a hardware decoder is a **driver**, a process like the others:
  `vmediad` for virtio-media, later a Pi's;
- it serves a small protocol, `decode/1` (a stream's parameters,
  compressed buffers in, pictures out in a shared message);
- mediad is its client. It uses a hardware decoder when one is
  registered and can do the stream's codec and profile, and its own
  software decoders otherwise, or when the hardware fails;
- Ariadne sees no difference.

**The investigation (milestone H0):**

1. Measure the software decoders first (V1, with choice 9's), in MyNOS
   under KVM and on a Pi 4: what resolution and frame rate each reaches,
   at what share of the processors.
2. virtio-media: a QEMU with `vhost-user-media`, `vhost-device-media`
   on the host, and what it decodes; then a minimal MyNOS driver that
   asks the device what it can do (V4L2's `QUERYCAP` and its formats).
3. The Pi 4: whether VCHIQ and MMAL can be driven from MyNOS with the
   firmware that MyNOS's Pi image already boots, for H.264.
4. A short report with each path's cost and gain, for the owner to
   choose from.

**As found (2026-12-04):**

- **virtio-media:** QEMU's master (11.2.0-rc3) has `vhost-user-media-pci`
  and the shared memory it needs; rust-vmm's `vhost-device-media` is in
  its main branch (its `v4l2-proxy` back end hands a host's V4L2 device
  to the guest: on a Pi host, `bcm2835-codec-decode`). It serves MyNOS
  as a virtual machine only (the host decodes), not a native Pi; the
  owner waits for a QEMU with it in Ubuntu's packages.
- **The Pi 4 and 400, natively: the owner's choice.** The Pi's hardware
  decodes H.264 and HEVC only, not VP9 or AV1: YouTube must be offered
  H.264 for it to help. The driver, `vchiqd` (services/vc), in stages:
  1. **VCHIQ's handshake (done):** its slots in DMA memory below the
     VideoCore's 1 GB window (bus address 0xC0000000 + physical), slot
     zero as Linux's (`vchiq_core.c`, the layout byte for byte), the
     firmware given them (the mailbox's VCHIQ_INIT, tag 0x48010), its
     side waited for, a CONNECT sent (the doorbell, BELL2) and its
     CONNECT received. On a Pi 400: connected. The slots stay the
     firmware's: `vchiqd` never ends once it gave them.
  2. **the firmware's `mmal` service opened (done):** VCHIQ's OPEN
     (fourcc `mmal`, versions 15 and 10), its OPENACK; then MMAL's
     GET_VERSION as a DATA message between the two ports. A slot of the
     firmware's goes back to it once read (its recycle queue and event),
     one of ours is taken once given back. On a Pi 400: the service
     opened, MMAL 16.1 answered;
  3. MMAL's `ril.video_decode`: 3a and 3b done (the component created,
     its two ports read, its input set to H.264 and its output to I420,
     the component and both ports enabled: every status 0 on a Pi 400);
     3c done: the buffers through VCHIQ's bulk transfers (page lists;
     at most 4 outstanding each way, the firmware's queue; every length a
     whole number of words, or the firmware aborts it), three output
     buffers (one, as recommended, stalled the decoder on B-frames). On a
     Pi 400: a 1280x720 High-profile stream with B-frames, all 60
     pictures. They match ffmpeg's within 1 (the chroma rounds by 1 in
     about 0.1% of its bytes): a test compares within 1, not checksums
     (measured again on 360 pictures of 480p and 720p, 2026-12-31: 4% of
     the chroma off by 1, five samples in a million by more, up to 14);
  4. a decoder service (`decode/1`) mediad uses for H.264 when there is
     one (done: on a Pi 400, mediatool and
     Orpheus decode H.264 through it, 2026-12-05): vchiqd's, one session at a
     time (a second is told the decoder is busy: openh264 for it), up to
     1920x1088. mediad's vcodec.c opens it with the container's size,
     shares a ring of 4 picture slots (the message after the request,
     MYNOS_IPC_SHARED), sends its packets as Annex B (as for openh264) and
     takes the pictures in display order: a slot is mediad's until its next
     request. A thread of vchiqd's keeps the firmware fed between
     requests: packets wait in a queue for an input buffer (a packet larger
     than one in several, the last marked the frame's end), a picture goes
     into a free slot and its buffer straight back to the decoder. A seek
     is the ports disabled and enabled again; the session's end, the
     component destroyed. The buffers are allocated once, for 1920x1088
     (no dmaFree), and kept. vchiqd gone mid-stream: openh264 from the next
     key frame; MEDIA_HW=0: openh264 always. mediatool decodes through it
     too (on a Pi: the hardware's speed); mediad's log says whose decoder
     it was;
  5. Ariadne offering YouTube H.264 on a Pi with the decoder
     (mynos-gyzz.30): sites are told what is decoded in hardware, as
     the Media Capabilities API says it. mediad's media/1 `hw_video`
     (request 29) lists it, hardware-neutral: each registered driver's
     caps (decode/1's request 7, on `decode/1` and `decode-hevc/1`): its
     codec, largest picture, H.264's profiles, and the pixels a second it
     keeps up with (caps' `rate`, at its end: vchiqd 1920x1088 at 60,
     hevcd 3840x2160 at 30); none under MEDIA_HW=0. Ariadne asks it once
     a page (again after a minute) and `mediaCapabilities.decodingInfo`
     answers from it: a video whose codec, profile and size a driver
     takes is `powerEfficient`, and `smooth` up to that rate (the size by
     30 when not said); others keep software's answer (smooth up to
     854x480 at 30, never powerEfficient). `canPlayType` and
     `isTypeSupported` do not change: H.264 always plays (openh264
     behind), HEVC only where its driver is (mediad's can_play). A PC
     without a driver answers as before.
  The slots and the page lists are DMA memory mapped uncached
  (`MYNOS_DMA_UNCACHED`, dmaAlloc's option; AArch64's only, x86's DMA
  being coherent): both sides write the same cache lines, and a cached
  line written back could put the firmware's older values back. The
  pictures' buffers stay cached, kept right by hand (cleaned before the
  firmware reads, invalidated before we do).

**decode/1, hardware-neutral (2026-12-29, mynos-rawl.2).** Its messages
in `services/media/decode1.h`; the service's side, for any decoder, in
`decode1srv.c`. vchiqd's first form still holds (the fields added are at
the messages' ends):
- open carries the codec (`h264`), its profile and level (avcC's) and
  the layouts the client takes (I420, NV12); the reply the layout, the
  slots the service wants (2 to 8) and its name for the logs. A caps
  request (what it decodes, up to what size) and a quit (its hardware
  given back) are a connection's first request, as open is;
- mediad (vcodec.c) leaves the service at any failure, mid-stream too:
  an error, a request without an answer in 2 s, 48 packets without a
  picture, the service gone. The packets since the last IDR are kept (up
  to 300, 16 MB) and decoded again by openh264, the pictures already
  shown left out: the video goes on where it was (past the bound, from
  the next key frame). NV12's chroma is made two planes in mediad;
- `vdectest` serves it with mediad's own openh264 (I420 or NV12, an
  error, a silence or its end on request): the lanes prove the client,
  the fallback and decode1srv.c without hardware (lane g;
  `MEDIATOOL_CHECK=1 mediatool FILE` compares a hardware decoder's
  pictures with openh264's, picture by picture, and times both).

**The Radeon Palm (2026-12-29, mynos-rawl.2): UVD 2.2**, the Samsung
305U's and the ASUS X501U's video decoder, a module of gpud
(`services/gpud/uvd.c`; mynos-rawl's principle: one service owns the
GPU's engines). Linux's radeon (uvd_v2_2, uvd_v1_0, radeon_uvd.c) for
the hardware, Mesa's r600 legacy path for the messages, both MIT. The
UVD is stateless as far as the stream goes: it takes the slices, but
the SPS, PPS, the picture order counts and the reference frames come in
its decode message, as VA-API's drivers get them from FFmpeg:
`services/media/h264parse.c` parses them (SPS, PPS, slice header, 8.2.1,
8.2.5's marking, frame_num gaps), checked against FFmpeg (trace_headers
and its decoder's DPB) on 113 JVT conformance streams and 16 x264 clips
(`tests/media/h264parse-check.py`; interlaced and FMO streams refused, the
caller decodes them in software). The module (`radeon_uvd.c`,
`rc_module_uvd`) sees the GPU through gpud's core only
(`radeon_core.h`: registers journaled and given back, video memory for
the VCPU and the DPB, system pages in the GART for the bitstream and the
decoded picture, which the processor then reads cached) and serves
decode/1 from gpud; up with `/etc/drivers/uvd` (gpud again cycles it).
`tests/uvd/uvd-sim` runs it on the host against a simulated UVD that
checks its commands as Linux's radeon_uvd_cs_parse would, and the
pictures' display order: 115 streams, 16335 pictures. Its unknown: the
UVD's clocks, which Linux sets through AtomBIOS (the DFS dividers in
CG_VCLK_CNTL and CG_DCLK_CNTL); MyNOS keeps the firmware's, or takes
`/etc/drivers/uvdclk`'s, read off a Linux on the same machine
(`tests/hwround/uvd-linux-dump.sh`). MEDIA_PATENTED=0 builds leave it
out.

**Intel's media engine (2026-12-31, mynos-rawl.6):** Ivy Bridge's and
Gen9's, in gpud too, `/etc/drivers/gpumfx`: gpu.md, "The media engine".

**The Raspberry Pi 4's and 5's HEVC block (2026-12-31, mynos-gyzz.25):**
`hevcd` (services/vc), a driver of its own: the block is not the
VideoCore's, the firmware only gives its clock. Programs talk to mediad
alone, as for H.264; mediad to hevcd through decode/1.
- **A name of its own**, `decode-hevc/1`: a Pi 4 has two decoders, in two
  drivers, and a service one name. The protocol is the same, the codec
  `hevc`. mediad reads HEVC from MP4 (`hvc1`, `hev1`), Matroska and MSE,
  and only offers it while that name is registered. There is no software
  behind it: a driver that fails ends the video.
- **Stateless, as the UVD:** `services/media/hevcparse.c` parses the
  VPS, SPS, PPS and slice headers and keeps the reference pictures and
  the output order. Checked against FFmpeg on 184 conformance streams,
  its output decoded by a PC's GPU through VA-API
  (`tests/media/hevcparse-va.c`), and on damaged ones
  (`tests/media/hevc-fuzz.c`).
- **The command list** (`services/vc/pihevc.c`) follows the Linux
  driver's, the block's only documentation; `tests/media/pihevc-check.py`
  compares them word for word on a PC. No register is touched there.
- **The pictures** come in columns 128 bytes wide; hevcd makes I420 of
  them, 10 bits brought to 8. Up to 4096x4096 (at 10 bits, pictures of at
  most 16 MB: 3840x2160), 4:2:0; tiles and wavefronts, not both together.
- **Not there:** HDR's colours (a BT.2020 picture is shown as BT.709),
  the block's two phases overlapped, and its columns shown as they are by
  displayd.
- **On a Pi 400 (2026-12-31):** every conformance stream within its limits
  (170: 8 and 10 bits, tiles, wavefronts, weighted prediction, scaling
  lists), each picture the same as FFmpeg's or as the stream's own
  checksum. 1080p in 7 ms a picture, 3840x2160 in 25 ms, one after the
  other.
- **On a Pi 500 (2026-12-31):** the same 170 right; the block is the same
  version (00000202), its clock 910 MHz for 500. 1080p in under 5 ms a
  picture, 3840x2160 in 18 ms. Its memory accesses pass an address
  translator (the IOMMU 2), found off: the driver reads its control
  register at the first session and decodes nothing if it is on.
- **Its memory** (about 100 MB for a 3840x2160 stream) is a session's: given
  back at its end by `munmap`, a DMA piece's mapping being its only
  reference (mynos-gyzz.29). Kept if the block hangs: it may still write.
- `hevcd --test FILE` sends a raw stream through the service;
  `tests/media/hevcd-check.py` compares its checksums with FFmpeg's.
  `/etc/drivers/hevc` with `off`: not offered.

### 12. Orpheus: the media player (the owner's, 2026-12-03)

MyNOS's media player, for the files on its disks: music first, and the
videos mediad decodes. `play` stays as it is, for the shell and the
tests.

- **A package, as Ariadne is.** Its sources are a folder of their own,
  `orpheus/` (a Makefile; the part with no input or output built and
  checked on the host too); `packages/orpheus/` holds its `spec` and
  `README.md`, and `tools/pkg-build.sh` makes the package from them. It
  is installed from the package repository, not on the system's RAM disk.
  Its licence is MIT, as the applications'.
- **Gui, not Graphics.** It is written with MyNOS's own toolkit (module
  `Gui`, as `view` and Ariadne are): its buttons, lists and file picker,
  and its window a `Gfx` image, which mediad's video ring
  (`Media.vring`) fills directly. The OCaml Graphics module has no place
  for a video's pictures. (The plan's bead said Graphics; this replaces
  it.)
- **mediad does the work, through module `Media`.** Orpheus reads a
  file and feeds its bytes to a media session in a thread of its own (as
  `Media.play_file` does); a seek asks mediad for the byte offset to feed
  from (`Media.seek`). Sound goes to soundd from mediad; a video's
  pictures to the window through the ring, in step with the sound as in
  Ariadne.
- **The window.**
  - Above: the video's picture, fitted to the window (black bars), or,
    for music, the file's name and later its tags.
  - Below, a bar: play/pause, stop, previous and next (Orpheus 3), the
    position and the duration, a seek bar (Orpheus 2) and the volume.
  - Keys: Space plays or pauses, S stops, the arrows seek five seconds
    or change the volume, F toggles a video's full window, O opens a
    file, Q quits.
- **What it opens.** `orpheus FILE` plays FILE; `orpheus DIR`, or none,
  shows the folder's media (the extensions mediad plays) to choose from.
- **Tested in a lane.** `orpheus --check FILE` plays a test file without
  a window and prints its states and position (as `play check`); the
  lane also opens the window on a test video and checks its screenshot.

Its three steps:

1. **Orpheus 1:** the window: play and pause, stop, volume, position and
   duration, a video's pictures; a file from the command line or chosen
   among a folder's.
2. **Orpheus 2:** a seek bar (`Media.seek`, already in media/1); the
   tags (a new media/1 request, `tags`: ID3v2, Vorbis comments in Ogg and
   FLAC, MP4's `ilst`, Matroska's Tags): title, artist and album shown.
3. **Orpheus 3:** a playlist: a folder, or an M3U file; next and
   previous; the list in the window.

As built (Orpheus 1, 2026-12-03): `orpheus/` (core.ml, the part checked
on the host; player.ml, the session and its feeding thread, a seek
starting a new feed from mediad's offset, each piece fed under the lock
so that no older feed's piece follows a seek; orpheus.ml, the window and
`--check`), the package orpheus 0.1 (`PRIMITIVES=tree`: the video ring).
The position's bar already seeks on a click, and Left and Right go five
seconds back or on (the seek of Orpheus 2 without its tags). Lane g
installs it and checks a VP9 video (its format, its first picture in
the ring, its end) and a FLAC file. A fragmented MP4 file (MSE's kind,
DASH's segments saved whole) plays through mse.c (V2's leftover,
2026-12-03): mp4.c, finding its moov's mvex, hands the session to
`mse_file`, a MediaSource of mediad's own whose one SourceBuffer gets the
file's bytes as they arrive (its video, every track's times and key
frames, seeks; the duration the highest end time once all are in).

Orpheus 2 (2026-12-03): media/1's `tags` (19): title, artist and album
from ID3v2 (2.2 to 2.4, its text encodings), Vorbis comments (Ogg
Vorbis, Opus, FLAC), MP4's ilst, Matroska's Info Title and Tags, WAV's
LIST INFO; Orpheus shows them. Orpheus 3: the list is a folder's media
or an M3U playlist (its relative and whole paths, its #EXTINF titles);
|< and >| (P, N); at a file's end the next plays, the list's last ends
it. Orpheus 4 (the owner's wish): a spectrum while music plays: media/1's
`spectrum` (20): mediad keeps, once asked (Orpheus asks as it opens a
file), the last 65536 frames it gave the ring (mono), and answers 32
log-spaced bands (40 Hz to 16 kHz, -72 dB to full scale) of an FFT of the
2048 before the card's place; Orpheus draws them as bars falling slowly,
30 frames a second. The package carries a sample to play at once
(samples/, opened when /disk has no media).

### 13. Media of any length: a window of bytes (the owner's, 2026-12-03)

mediad holds every byte of a media from its start (or a seek's jump),
64 MB at most (`MEDIA_MAX_BYTES`): a two-hour podcast, a film, does not
fit, and what has played stays in memory (mynos-gyzz.13, mynos-gyzz.10).
Internet radio already has a window of its own (A3's `live`).

- **A window, not the file.** Each session's bytes are a window: what
  its readers still need, and what is fed ahead of them, at most 32 MB
  ahead and 64 MB in all. Bytes before the lowest offset its readers
  need are dropped as more come.
- **The readers say where they are.** Each reader of a session (the
  sound's, the video's) tells the source the lowest offset it still
  needs (`source_keep(src, reader, off)`), as it moves on. What a reader
  copied (MP4's moov, Matroska's tracks) it keeps itself.
- **The readers say where they want to read.** A reader that needs bytes
  elsewhere (MP4's moov after its mdat, Matroska's Cues at its end, Ogg's
  last page for its length, a seek back past the window) asks for them
  (`source_want(src, off)`): the bytes held are dropped, and the client
  feeds from there, as a seek's jump does today.
- **media/1: one request more, `Room` (17).** `Room session` answers
  `(offset, bytes)`: the offset mediad wants fed next, and how many bytes
  it takes now (0: full, ask again later). A client feeds while there is
  room, from the offset it says (another than its own: it seeks there,
  `Range` over HTTP). A `Feed` past the room is refused (`full`), as
  `too large` is today. `Feed` itself does not change: mediad answers
  its requests in one loop, so a `Feed` cannot wait for room.
- **Fragmented MP4 (choice 12's `mse_file`):** its track buffers drop
  the frames played (as MSE's eviction does), and keep an index of its
  fragments (each moof's offset and first time) to seek back by.
- **The clients:** `Media.play_file` and Orpheus (a file: `seek_in`),
  Ariadne's loader (the HTML Standard's suspend: the fetch held while
  mediad is full; a `Range` request when it wants another place).

In steps:

1. The window, `Room`, `source_keep`/`source_want`; the clients; the
   files read in order (MP3, ADTS, WAV, FLAC, Ogg, WebM and Matroska),
   their seeks back by jumps.
2. MP4: a plain file's sound and video (two readers), its moov after its
   mdat; a fragmented file's eviction and index.
3. Ariadne's loader: held while full, `Range` where mediad wants.

How players do it (asked by the owner): FFmpeg, GStreamer and the
browsers pull: the demuxer reads at an offset from an I/O layer that
fetches (Range) and caches blocks, with a bounded read-ahead and the
fetch held when far enough ahead. mediad's media/1 pushes; `room` makes
it a pull of sorts (mediad says where, the client feeds), and the source
holds a few stretches of the file rather than one window, so that a
file's start or index stays while its middle streams by (as their block
caches keep them). The pull proper (mediad reading files itself, asking
Ariadne for a network media's bytes) stays possible later.

As built (step 1, 2026-12-03):

- `struct source` (media.h): up to 4 stretches (`extent`s), one fed;
  `source_keep` (reader 0 the sound's, 1 the video's), `source_want`,
  `source_room` (32 MB ahead of the readers at most, 64 MB in all),
  `source_length` (the client's length, from `room`). Nothing is dropped,
  and no reader jumps, unless the client follows the source (`jumps`:
  it has asked `room` or fed with `feed_at`): Ariadne, still feeding with
  `feed`, behaves as before until step 3.
- media/1: `room` (17) and `feed_at` (18); `Media.follow`, `play_file`
  and Orpheus feed by them. A seek that waits may now jump on its
  retries (a search in several steps).
- The readers: WAV, MP3, ADTS (a seek past the bytes held estimated from
  the bytes a frame averages), FLAC (a seek: an estimated place, a
  frame's header found and checked by its CRC-8, a few tries nearer,
  dr_flac reopened on its STREAMINFO then the file from that frame),
  Ogg (its length read at its end once, the reading resumed; a seek by
  halves of the file, by its pages' granules), Matroska (two readers; a
  seek by halves, by its Clusters' times; a reader whose bytes are gone
  asks for them).
- Checked on the host (mediatool feeds as a client: from where the
  source says, what it takes; `MEDIATOOL_HELD` says the most held):
  100 MB of WAV, 69 MB of MP3 (30 min), 77 MB of AAC, 71 MB of FLAC,
  76 MB of Vorbis, 74 MB of Opus, a 20-minute WebM with its video, each
  decoded whole holding at most 5 MB, and sought to 10 minutes and back
  to 5 seconds after 5 minutes (at most 15 MB held). In Orpheus on a
  512 MB disk: the MP3, the FLAC and the WebM play and seek both ways.

As built (step 2, 2026-12-03):

- Plain MP4: its sound's and its video's walks say their next sample's
  place (the next chunk's past a chunk's end); a sample not held is
  wanted from its first byte not held (`source_want_range`): a moov after
  its mdat read first, then the mdat. Bytes a little past what is fed
  (16 MB) count as on their way: two interleaved readers do not jump.
- Fragmented MP4 (`mse_file`): its index read once, a sidx among its
  first boxes or the mfra its last 16 bytes (mfro) point to; the
  fragments parsed 20 s ahead of the slower reader at most, the frames
  10 s behind it evicted (to its last random access point); a seek
  outside the frames buffered puts the parser at the index's fragment
  before it (none: a place estimated, the next moof found there, a few
  tries back); the duration exact once all is read.
- Checked on the host: a 76 MB M4A (its moov at its end), 60 MB H.264
  films with the moov at either end and fragmented (all 30000 pictures),
  decoded holding at most 5 MB, sought both ways.

As built (step 3, 2026-12-03): Ariadne's media loader follows mediad
when the resource takes Range requests (or is a file) and says its
length: each piece fed with `feed_at`; a reply elsewhere, a Range
request from there; no room, the piece held and `room` asked every
0.1 s, the connection kept (suspend); a connection the server closes
meanwhile, fetched again from where it was; all fed, `room` asked every
0.2 s for a later jump (a seek's search). Live streams and resources
without Range are fed whole, as before. In MyNOS: a 51 MB WebM and a
71 MB FLAC in Ariadne, sought to 15:00 (Range jumps to the place) and
back to 0:30 (held: no request). Bytes past what is fed count as on
their way only if the room reaches them (else a seek's search waited
for bytes the full window would never take).

### 14. Encoding (the owner's, 2026-12-24; mynos-103v)

Programs that write media files (Euterpe's exports, `record`, a page's
`MediaRecorder` one day) have one encoder, mediad's, not one each:

- **In media/1**, four requests: `encode_open` (format, samples, rate,
  channels, quality, tags), `encode` (samples, answered with the bytes
  that came out), `encode_end`, `encode_close`. The program writes its
  file itself: mediad opens no file. The end's answer says also which
  bytes to write again, and where: a format's length, known only then
  (MP3's Info frame; FLAC's STREAMINFO, when there is FLAC).
- **What plays does not wait for it.** Each encoding is a thread of
  mediad's (`services/media/encode.c`) and takes nothing of the player's,
  its lock neither. So several files are encoded at once, one a processor.
- **MP3 by LAME 4.1**, LGPL, vendored unchanged as the decoders are, with
  its SSE2, AVX2, AVX-512 and NEON routines. Not Shine: smaller, simpler,
  and well behind it in quality.
- **The samples are encoded as they are given.** Another rate, or the
  dither from more bits to 16, is a choice of who masters: the program's.
  A rate the format has not is refused, not converted.
- **FLAC and Opus** (mynos-dchy.65, 2026-12-29, the owner: Euterpe's render
  box): the same requests, `format` "flac" or "opus". FLAC by an encoder
  of mediad's own (`flacenc.c`): blocks of 4096 frames, each channel the
  best of FLAC's fixed predictors (orders 0 to 4) or verbatim, its
  residual Rice coded in up to 64 partitions, stereo as left/right,
  left/side, side/right or mid/side, whichever costs least; 16 bits from
  `s16`, 24 from `f32`; the tags as Vorbis comments (no cover); the end
  writes STREAMINFO again (its length, frame sizes; its MD5 zeros: "not
  known"). Opus by libopus (`opusenc.c`): 48000 Hz only, 20 ms packets,
  `Constant` kbit/s (6 to 510) or libopus' own, in Ogg pages (RFC 7845:
  OpusHead, OpusTags, the last granule trimming the padding). Checked by
  `enctest` (host: FLAC back bit for bit through dr_flac, Opus through
  libopus by length and likeness) and by ffmpeg reading Euterpe's renders.
- **Ogg Vorbis** (mynos-dchy.66, 2026-12-31): `format` "vorbis", by
  libvorbis 1.3.7's own encoder (its vorbisenc.c and mode and book
  tables imported beside the decoder, the same commit, unchanged;
  `oggvorbis.c`): `Variable q` its quality (q 0, the best, Vorbis's q10;
  9, q1), `Constant` kbit/s an average bit rate (vorbis_encode_init, up
  to 500); 8000 to 192000 Hz; the three header packets flushed to pages
  of their own, then the audio as libvorbis gives its packets; the tags as
  Vorbis comments. Checked by `enctest` (decoded by libvorbis out of its
  pages: as many frames, the comment, the tone's likeness) and by ffmpeg
  reading a render of Euterpe's.

The command `encode` makes an MP3 file of a WAV file.

### 15. Sound somewhere else (the owner's, 2026-12-25; mynos-b4mg)

A program whose sound goes to another service than this machine's soundd
(`MYNOS_SOUND`: the X screen's of an `ssh -X`, another MyNOS's through ipcd)
had there what it wrote itself, not what mediad played for it. On Linux the
question does not come: the decoder is a library in the program's process,
with its environment and its rights. Here mediad has to be told where, and
the service there has to know who let it in.

- **A pass** (sound/1's `pass`, `open_pass`, `pass_over`), as displayd's token
  for a video's layer: the program asks its sound service for one,
  `Media.open_session` gives it to mediad with the service's name (`play_on`),
  mediad opens its streams with it. 16 random bytes; bound to who first shows
  it; one stream at a time (a seek opens another); over with the program.
  Without it xbridge, which serves one ssh session, would have to let mediad
  in for anybody. In soundd too, so that two MyNOS machines work alike.
- **The samples do not go back to the program,** which would need no pass: a
  busy page would make the sound stutter (choice 4).
- **mediad waits for nobody** (`services/media/farsound.c`): its ring stays, of
  its own memory; a thread for each session sends from it with `write`, half
  a second ahead, and the time is a clock here, set right by `position` three
  times a second. That service lost, or refusing, the media goes on silently
  to its end, as without a card.
- **`position` may never say the end:** a PulseAudio's last frames stay in its
  latency. All sent and nothing moving for half a second: played.
- **The first call through ipcd showed 300 to 600 ms:** each small packet
  waited for the acknowledgement of the one before (Nagle's algorithm against
  a delayed ACK). net/1 has `nodelay` now, which nettools' connections ask:
  2 ms.
- **The pictures shown early** (mynos-tuot). The clock is the sound's as heard
  there; a picture is seen later than mediad shows it, by the program's frame
  and the pixels' way (50 to 100 ms over `ssh -X`, more on a slow network). The
  ring's header has two words for it: when mediad showed the picture, and,
  written by the program, what its pictures take, the median of the last nine
  (`Media.vring_drawn`, `vrings_seen`). mediad shows them that much earlier,
  half a second at most; never on this machine's display. The sound's position
  is not touched, so `currentTime` stays true. xbridge answers a large `put`
  only when the X server has drawn it: before, a video's pictures queued in
  ssh, each seen later than the last (400 ms after 12 seconds), and nobody
  could know. In a video that mostly stands still the median is a small
  picture's, and a sudden whole one comes some 50 ms late.
- **Not in it:** a page's Web Audio, the microphone (mediad's one graph for all
  pages: its own ring stays soundd's).

Measured (x86-64 in QEMU, a FLAC of 400 numbered pulses, 10 ms apart): all
400 on PipeWire and between MyNOS and itself through ipcd; on PulseAudio's
null sink all 400, or its usual 60 to 110 ms missing at the start. A 640x360
video of 8 s in Orpheus: 200 pictures shown, none dropped.

## Architectures

- **mediad and soundd** are C and build everywhere: i386, x86-64 and
  AArch64.
- **The i386** gets sound from files (`play`), but not Ariadne's media,
  because Ariadne is 64-bit only for now (`browser.md`, rule 7).
- **The decoders' plain C code** is the baseline on all three (choice 2).
- **Targets to check by measurement, not promises:**
  - MP3, Vorbis, Opus and FLAC in a small fraction of one processor;
  - VP9 at 480p and 30 frames a second, under KVM on x86-64, with the
    plain C code;
  - AV1 at 360p.
- mediad decodes video in its own threads (libvpx and dav1d have them),
  on the processors that Ariadne does not use.

## Milestones

| | What | Done when |
|---|---|---|
| A0 | soundd: 44100 Hz, a stream's rate and volume, `position`, the shared ring | `play` plays a 44.1 kHz WAV file; the recording made with `SOUND=wav:FILE` has its frequencies |
| A1 | mediad: MP3, Vorbis, Opus, FLAC, AAC, WAV; Ogg, WebM and MP4 audio; `play` uses it | `play song.mp3` (and .ogg, .opus, .flac, .m4a) in MyNOS, checked through the recording |
| A2 | Ariadne: `<audio>`, `new Audio()`, the events, seeking with `Range`, native controls | WPT's `media-elements` tests that use audio; a podcast page plays |
| A3 | Streamed bodies (mynos-3a9g.28); internet radio | an Icecast MP3 or Ogg stream plays for an hour, its memory flat |
| A4 | Web Audio, the subset of choice 8 | WPT's `webaudio`, the nodes of choice 8; a game's sound effects |
| A5 | virtio-sound | sound on AArch64's `virt` and with `VIRTIO=1` |
| V1 | Video: VP8, VP9, AV1 and H.264 in WebM and MP4, frames in a shared ring, kept in step with the sound; full screen; WebVTT | WPT's `media-elements` tests with video; a WebM file plays in step with its sound |
| V2 | Media Source Extensions | WPT's `media-source`; a YouTube video plays |
| V3 | SIMD code in the decoders where measurements ask for it | the targets of "Architectures" |
| H0 | Hardware decoding: the investigation of choice 11 | its report, with each path's measurements |
| later | `playbackRate`; the Media Session API; Clear Key; hardware decoders, as H0 decides | — |

**Done:** A0 and A1 (2026-12-02). `run-tests.sh` (lane g) plays a file of
each format in MyNOS and finds its tone in what the card played. Under
QEMU without KVM, an i386 decodes MP3, Opus and AAC at 1.1 to 1.7 times
the speed they play, and an x86-64 at 5 to 10 times (mediad logs each
media's decoding time). On the i386 that is enough, with a ring that
starts once it holds a quarter of a second, but it leaves little margin,
so V3's SIMD work may be needed for sound as well as for video.

**A2** (2026-12-02): `<audio>` with its native controls (play, pause, the
bar's seek, mute) on real pages: Hacker Public Radio's episode hpr4000
plays its Ogg (`preload="none"`, two `source`s, a 302 to a mirror,
Range requests for the seek), at 192 kHz.

**A3** (2026-12-02): internet radio for an hour, in Ariadne, a VM each
(aleforce2): Radio Paradise (MP3 over HTTPS) 1:01:31, an Ogg chain of
3-second links (about 1200 songs' changes) 1:01:30, a 192 kbit/s MP3 over
`ICY` 1:01:29 (86 MB in the hour: past the 64 MB a file may have; on one
processor, a known SMP fault having ended a first try). mediad's bytes
held stayed 0.3 to 1.3 MB (2 MB allocated), nothing skipped. The
system's free memory fell 20 MB in the first ten minutes (the page
loading), then about 1 MB each ten minutes, Ariadne's heap 8 to 13 MB
(mynos-6ujq). Its MP3 found that a Xing header's frame count stopped a
live stream at the first file's length (a live stream has no end now).

**A4** (2026-12-02): the Web Audio API in mediad (choice 8, "As built"):
WPT `webaudio` 4132 of 4216 subtests; a page's game sounds heard on the
card in lane g.

**V1, first part** (2026-12-03): VP8 and VP9 in WebM, shown in step with
the sound.

- libvpx 1.17.0's decoders (`third_party/libvpx`, plain C) behind
  `vcodec.c`, which also converts a picture (4:2:0 to 4:4:4, BT.601 or
  BT.709, studio or full range) to pixels, scaled to the ring's size
  (bilinear).
- WebM's video track is read by a reader of its own (`mkv.c`: the same
  steps, its own place in the file), apart from the sound's; a seek
  places both. A WebM without sound plays on a timeline of
  milliseconds.
- A session with video and a ring gets a thread of its own: it decodes
  the packets, converts each picture into a slot not shown, and shows it
  when the media's time reaches its own. The time is the sound's (the
  card's frames played; once the sound has all played, on by the
  system's clock), or the system's without sound. A picture late by more
  than a frame is dropped. The first one after the start or a seek is
  shown at once, playing or not. The session ends when its sound and its
  last picture have played.
- `mediatool` decodes a file's video too (each run of colour, its
  time). `vtest` plays a video through mediad and a ring, as Ariadne
  will, and checks each picture against the sound's time. Lane g runs
  both on the i386, the x86-64 and AArch64, with `tests/media/video-vp9.webm`
  and `video-vp8.webm`: a quarter of a second each of red, green, blue
  and white at 12 frames a second, with a tone. Each colour was seen
  within 10 ms of its time, none dropped.

**Ariadne's `<video>`** (V1, first part, 2026-12-03):

- The element's resource is its node's (Dom_api's `videos`): the layout
  gives its box the video's own size once known (300 x 150 before; one
  side given in CSS or its attributes, the other in its ratio), its
  picture the window's (`video:` and the node's id).
- The window asks Media_element for a ring at the box's size
  (`video_ring`: a Gfx buffer, sent with `vring`; again when the box is
  resized) and blits the slot shown; the picture's sequence number is in
  the painted page's key, so a new one paints again. While a video
  plays, the window ticks every 20 ms (`Gui.set_tick`).
- `videoWidth`, `videoHeight` (0 before the metadata), and `resize` when
  they change after it.
- `ariadne --check-media` plays lane g's test video as a data: URL, reads
  its pictures through a ring as the window does, and checks its size,
  its events and its colours in turn. In the GUI under KVM, a 640 x 360
  VP9 or VP8 video at 25 frames a second plays all its 250 pictures in
  10 s, none dropped: 0.4 s of decoding and 0.7 s of conversion in
  mediad's log.

**AV1** (V1, 2026-12-03): dav1d 1.5.5 (`third_party/dav1d`), its plain
C code, 8-bit pictures, a frame's delay of one (a picture out for each
packet). `tests/media/video-av1.webm` in lane g on the three
architectures; a 640 x 360 AV1 at 25 frames a second in the GUI under
KVM: 250 pictures, none dropped, 0.5 s of decoding in 10 s. Not yet:
10- and 12-bit AV1 (dav1d's 16-bit templates, a conversion of their
planes).

**H.264 and MP4's video** (V1, 2026-12-03):

- openh264 2.7.0's decoder (`third_party/openh264`), C++ compiled
  without a C++ library: the dev images have g++ (`MYNOS_GXX`, a last
  layer of each), run through `musl-gcc` with `-nostdinc++
  -fno-exceptions -fno-rtti`; `cxxrt.cpp` gives its `new` and `delete`.
  Its packets' length-prefixed NAL units become Annex B's, avcC's SPS
  and PPS first; it reorders the pictures (B-frames), which come out
  with their packets' times; the last ones held back come out at the end
  (`vdec_flush`). Colours: BT.709 from 720 lines up, else BT.601, as
  browsers do when a stream does not say.
- `mp4.c` reads the first video track (`avc1`/`avc3`, `av01`, `vp09`,
  `vp08`) by a walk of its own sample table: times from `stts` and
  `ctts` less the edit list's start, key frames from `stss`; a seek
  places it at the sync sample before the place. Not yet a fragmented
  MP4's video (with Media Source Extensions, V2).
- `tests/media/video-h264.mp4` (High profile, B-frames, AAC): lane g
  decodes it on the three architectures.

**WPT** (2026-12-03): media-elements, the-video-element and
the-audio-element (but the manual ones, crash tests and references):
478 of 699 subtests. Since then: the default object size (300 x 150,
each side its own until the video's size is known), the poster (its
size until the video's, drawn until the first picture), the video's
size forgotten when its resource goes, `videoTracks` and `audioTracks`
with the resource's track, `loading` reflected. What fails: text tracks
(WebVTT, V1's last part), `loading=lazy` for video, a picture size that
changes during playback (`resize`), `playbackRate`, MediaSource.

**Controls and full screen** (V1, 2026-12-03):

- A video's native controls (`controls`): a translucent bar over the
  bottom of its box, an audio's parts (play or pause, the time, the bar
  that seeks, mute) and a full screen button; shown while it is paused
  and for 3 s after the pointer moves. A click on the picture plays or
  pauses it. The window draws and answers them (a `Control` item over
  the picture), the element's own steps doing the rest
  (`__mediaControl`). An audio or a video laid out as a block has its
  controls too.
- `object-fit` and `object-position` (CSS Images 3) for images and
  videos: the picture placed in its box by its natural size, cut to the
  box (`cover`, `none`); a video's `contain` (the HTML Standard's UA
  style), so its ring is the size of the picture shown, not of the box.
- The Fullscreen API (the Fullscreen Standard) in the prelude:
  `requestFullscreen()` (the ready check, the user's activation,
  consumed), `exitFullscreen()`, `fullscreenElement` (a shadow root's
  retargeted), `fullscreenEnabled`, `fullscreen`; the requests' and
  exits' steps in the next animation frame, the `fullscreenchange` and
  `fullscreenerror` events there before its callbacks; an element
  removed leaves the top layer at once and exits. `:fullscreen` is the
  layout's (`Nodes.fullscreen`), with the standard's UA rules; the top
  layer is approximated as a modal dialog's is (fixed, the highest
  `z-index`), `::backdrop` as black under the element. A same-origin
  frame's request makes its iframe fullscreen in its parent too; a
  cross-origin frame may not yet (`fullscreenEnabled` false).
- The window: while the page's document has a fullscreen element,
  Ariadne asks displayd for the whole screen (`Display.fullscreen`) and
  gives the page all of it, without tabs, bar or status line (their
  clicks and keys held from them); Escape fully exits. A new viewport
  size runs the page's resize steps (`resize` at the next frame), which
  Ariadne had not done for any resize before.
- WPT's `testdriver.js` gets a vendor file from our runner (`serve.py`):
  `test_driver.click` is the user's press, release and click on the
  element, with their activation (`__ariadneClick`, only with
  `ARIADNE_TESTDRIVER=1`, which `run.sh` sets; the activation
  notification's windows: the element's, its ancestors', its same-origin
  descendants'). The tests that need the user's act (fullscreen, and
  others) can run. A test left fullscreen hides the address bar the
  runner types in: it presses Escape first.
- Found on the way: a same-origin frame without scripts of its own gets
  its realm when its parent's script first reaches into it, after the
  frame was attached; its page loop was never started, so its timers,
  animation frames and tasks never ran. It is attached again then.
- **WPT** `fullscreen` (testharness tests): 172 of 207 subtests. What
  fails: cross-origin frames (their iframe is not seen from them: not
  yet), testdriver's keys and permissions (not in our vendor file), the
  top layer's own order (`fullscreen-reordering`: the approximation
  paints by tree order), a document whose frame navigated away (its realm
  has no DOM any more), `SVGRectElement`. `media-elements` with video:
  481 of 699 (478 before).

**Text tracks and WebVTT** (V1, 2026-12-03):

- WebVTT's parser in Ariadne (`webvtt.ml`, W3C WebVTT 6.1 to 6.4): a
  file's signature, its blocks (cues, `REGION`s, `STYLE` sheets), each
  cue's timings and settings (vertical, line, position, size, align,
  region), a cue's text's tokenizer and tree (`c`, `i`, `b`, `u`, `ruby`,
  `rt`, `v`, `lang`, timestamps; HTML's character references). The
  prelude asks for it (`vttParse`, `vttCueText`); Ariadne's host tests
  check it.
- The prelude's text tracks (the HTML Standard's 4.8.11.11): a media
  element's list (`textTracks`: its track elements' tracks in tree order,
  then `addTextTrack()`'s), `TextTrack` (its mode, `cues`,
  `activeCues`, `addCue`, `removeCue`, `cuechange`), `TextTrackCueList`,
  `VTTCue` (`getCueAsHTML()`), `VTTRegion`, `TrackEvent`;
  `HTMLTrackElement` (`kind`, `src`, `srclang`, `label`, `default`,
  `readyState`, `track`), its resource fetched as its media element's
  `crossorigin` says, parsed, `load` or `error`; the automatic selection
  (the first default captions or subtitles shown); "time marches on"
  (enter, exit, missed cues in normal playback, pause-on-exit,
  `cuechange`), the show poster flag (nothing active until it plays or
  seeks).
- Shown: a video's showing captions and subtitles, their active cues,
  told to the window (`videoCues`), which draws them over the picture:
  white on translucent black, 5% of its height, placed by their line,
  position, size and alignment (horizontal ones; not yet regions,
  vertical text, `::cue` styles).
- Found on the way: mediad's `canPlayType` knew no video codec (VP8, VP9,
  AV1, H.264 now), so pages that ask before choosing chose none; and a
  paused video's picture was lost when its box changed size (a new ring
  stayed empty until it played): mediad scales the picture shown into
  the new ring.
- **WPT**: `media-elements/track` and `webvtt`: 314 of 364 subtests;
  of the rest, 44 are the CORS tests, which need WPT's Python handlers
  (our runner's copy has none). `media-elements` with video: 631 of 734
  (481 of 699 before `canPlayType`).

**Media Source Extensions** (V2, 2026-12-03):

- mediad's `mse.c`: a page's MediaSources and SourceBuffers (protocol
  mse/1, as webaudio/1: an operation, numbers and blobs, the page's
  script context the group whose objects go with it; jsd's `__mse`, the
  bytes appended straight from the script, as they are). Each
  SourceBuffer's byte stream (WebM: the EBML header, Info and Tracks,
  Clusters of SimpleBlocks and BlockGroups; ISO BMFF: ftyp and moov with
  mvex, then moof and mdat, styp, sidx and emsg passed over) goes through
  the segment parser loop into track buffers of coded frames (times in
  microseconds from the container's ticks; MP4's leading empty edits put
  a track later, a video's first edit's media time taken off as the
  reordering's delay), by the coded frame processing (timestampOffset,
  the append window, sequence mode, random access points, the frames
  overlapped and those decoded after them removed). Ranges: frames
  closer than twice the longest of their track's one range (a WebM
  block's duration is the next one's start; a cluster's last, estimated).
  Removal, eviction past a quota (48 MB, 12 for sound alone: from the
  start up to the frames playing, then from the far end), changeType.
- A session attached to a MediaSource (media/1 `mse_attach`) plays from
  the track buffers (`format_mse`): its tracks chosen when the page's
  element has its metadata (`msReady`); the sound in time order, a gap of
  half a second at most played as silence (the clock right), a longer
  one waited for; the video in decode order from the key frame before a
  seek, a new decoder at a new configuration (a stream's switch of size);
  its end once `endOfStream` was called and all is played.
- The prelude's MediaSource, SourceBuffer and SourceBufferList, as the
  specification's algorithms say (prepare append, the buffer append in a
  task, the append error, the range removal, the end of stream, the
  duration change); `URL.createObjectURL(mediaSource)` and a media
  element attached through it (its MediaSource taken as its `src` is
  set); its readyState from what is buffered at its position, waiting
  when there is none, a seek done once its place is buffered; buffered,
  seekable (a live range), duration the MediaSource's.
- Found on the way: `document.body`'s setter; mediad's sessions 64, not
  16 (a page's elements each hold one while it lives).
- `mediatool --mse` (the host's and lane g's): fragmented MP4 (H.264,
  AV1, AAC, Opus) and WebM (VP9, Opus) streams of `tests/media`,
  appended, played from the track buffers, removed from the middle on.

- The page's AudioTrackList and VideoTrackList are event targets now; a
  SourceBuffer's tracks (their language its initialization segment's)
  in its lists and its element's (addtrack, removetrack, change);
  `getVideoPlaybackQuality()` (mediad's pictures shown and dropped).
- **WPT** `media-source`: 333 of 492 subtests (the worker and
  ManagedMediaSource tests, MPEG audio and ADTS byte streams not yet).
  `media-elements` 639 of 734, text tracks 314 of 364: none lost.
- **dash.js** 5.3.0 plays Akamai's Big Buck Bunny DASH stream (H.264 and
  AAC in fragmented MP4, from the internet) in Ariadne under KVM: 30
  frames a second, none dropped over half a minute, its buffer window
  moving (appended ahead, removed behind).

- **YouTube** plays (2026-12-03): Big Buck Bunny's watch page in
  Ariadne under KVM, AV1 at 854 x 480 with Opus through MediaSource
  (YouTube's own streaming requests), 43 s played 90 s after the page was
  asked for, 24 of 1421 pictures dropped. That needed
  `navigator.mediaCapabilities` (decodingInfo: supported as
  isTypeSupported says, smooth up to 480p at 30 frames a second, not
  power efficient), without which a third were dropped, and a cheaper
  window: a new picture alone repaints only the videos' boxes over the
  page kept (YouTube's own interface still changes its page several
  times a second, so most frames there are painted whole).

- **WPT `media-source`'s tail** (2026-12-03): 333 to 420 of 516
  subtests. MPEG audio and ADTS byte streams (`audio/mpeg`,
  `audio/aac`: ID3 tags and an Icecast header skipped, timestamps
  generated, mode sequence); the byte stream errors (a WebM block of an
  unknown track, an MP4 box no byte stream has); a fragment's frames in
  decode order, the earliest presented of the tracks' first frames
  first (sequence mode's offset); the highest end time per track buffer
  (`sbEnd`); update and updateend queued after the element's metadata
  events, canplay, canplaythrough and a seek's end after them, seeked
  before playing; a position a tenth of a second before a range (or
  before a first one within a second of 0) counts as in it, as
  browsers' fudge room; activeSourceBuffers following enabled and
  selected tracks; transferred ArrayBuffers detached by
  window.postMessage, a detached one appending nothing; a blob: URL not
  held back by preload=none.
  Left: MSE in workers, ManagedMediaSource, FLAC in MP4, the last
  frame's size after a 2 µs frame, the quota test's gap, the events
  order test's readyState after an initialization segment.

Next: the rest above, as issues.

**A5** (2026-12-02): virtio-sound in soundd (`services/sound/vsnd.c`):
the first output stream that plays 44100 Hz, 16-bit stereo, four periods
of 1024 frames (23 ms each) offered on its txq, each the card gives back
mixed again; stopped after 20 s of silence (its periods kept), started
with the next sound. soundd takes a virtio card if there is one, else
HDMI or the Sound Blaster. `run-qemu.sh` adds `virtio-sound-pci` (output
only) on AArch64 and, with `VIRTIO=1`, on the x86-64; the i386 keeps its
Sound Blaster 16 (`SOUNDCARD=` chooses). Lane g hears every tone through
it on AArch64's `virt` and the x86-64, as on the i386's SB16.

### V3 as built (2026-12-03): SIMD, and the conversion

The owner's principle: efficiency is a goal of its own; SIMD wherever a
library has it, "fast enough" or not (choice 2's rule replaced).

Measured with `MEDIATOOL_TIME=WxH` (mediatool: each picture decoded,
then converted to WxH as mediad does for a window; a checksum of the
pictures), 10 s of moving test pattern at 30 frames a second, one
decoding thread, the conversion to a 1280x720 window:

| | x86-64, KVM, plain C | AArch64 (Pi 4), KVM, plain C |
|---|---|---|
| VP8 480p / 720p / 1080p | 767 / 464 / 288 fps | 128 / 92 / 55 fps |
| VP9 | 370 / 191 / 90 | 86 / 44 / 20 |
| AV1 | 344 / 139 / 63 | 68 / 27 / 10 |
| H.264 | 553 / 251 / 114 | 92 / 47 / 22 |
| the conversion (a picture) | 5.3-6.2 ms | 24-34 ms |

- **The conversion** (vcodec.c, `vpicture_rgb`) first: each column's
  places and weights computed once a picture, each row's once a row, the
  rows blended, then the columns, then the matrix, in passes a compiler
  vectorizes; the same sums, regrouped: every picture's checksum equal.
  15.8 -> 5.1 ms (720p, the host), 36 -> 10 ms to 1920x1080.
- **The decoders' SIMD on the x86-64** (the host, the same tests): their
  pictures bit-exact with the plain C's:
  - dav1d's assembly (SSE2 to AVX-512, run-time choice): AV1 232 -> 688
    fps (480p), 102 -> 337 (720p), 46 -> 133 (1080p);
  - libvpx's (SSE2 to AVX2, run-time choice): VP9 1080p 60 -> 142,
    VP8 1080p 184 -> 429;
  - openh264's (SSE2, AVX2): H.264 1080p 76 -> 97 (its CABAC parsing,
    C, the rest).
- **AArch64:** the three libraries' NEON (dav1d's arm/64 assembly,
  libvpx's NEON intrinsics, openh264's arm64 assembly), plain NEON (since
  2026-12-30 dav1d's dot product and i8mm too, by AT_HWCAP: mynos-3709;
  libvpx is still built without). In MyNOS on the Pi
  (KVM), every checksum equal to the plain C's:
  VP8 128/92/55 -> 273/181/114 fps (480p/720p/1080p), VP9 86/44/20 ->
  157/85/41, AV1 68/27/10 -> 110/55/25, H.264 92/47/22 -> 105/50/23
  (openh264's NEON covers little of its decoding).
- **i386:** the same libraries' 32-bit x86 code (dav1d's SSE2 to SSSE3:
  its AVX2 and AVX-512 are x86-64's; libvpx's x86-linux-gcc
  configuration; openh264's -DX86_32), chosen at run time. MyNOS's i386
  threads now start on a stack aligned as the ABI wants it (16 bytes, as
  on the other two): the SIMD code keeps its 16-byte values there. In
  MyNOS (KVM, aleforce2), every checksum equal to the plain C's:
  VP8 713/409/248 -> 1485/1167/732 fps, VP9 329/164/77 -> 833/458/220,
  AV1 306/125/59 -> 393/167/77, H.264 455/207/96 -> 492/220/100.
- The libraries' objects depend on services/media/Makefile: a change of
  flags or lists rebuilds them (stale objects kept the plain C's
  configuration once).
- **The conversion in SSE2 and NEON** (`vpicture_rgb`): the rows blended
  in 16-bit sums, one 32-bit load per pixel giving a sample and its
  right neighbour, the matrix in multiply-adds (32-bit coefficients in
  two halves, exact), the clamps by saturating packs; bit-exact with
  the plain C (19440 pictures). To 1280x720: 4.3 -> 2.4 ms (x86-64),
  7.9 -> 3.1 (i386), 24 -> 14 (the Pi).
- **XSAVE** (mynos-gyzz.18): the kernel turns it on where the processor
  has it, and keeps each thread's AVX (and AVX-512) registers; programs
  see OSXSAVE and use AVX2: in MyNOS with the host's CPU, dav1d's AVX2
  takes AV1 1080p from 60 to 160 fps. The test machines' CPU models
  (qemu64, qemu32) have no AVX: `CPU=host` runs the lanes with it.
- **AVX2 in the conversion** (mynos-gyzz.19, 2026-12-04): per block of 8
  columns, when its samples lie within 16 (scales down to about a half),
  two loads and two permutes (vpermd) replace the 8 per-pixel loads,
  which took most of the time. In MyNOS (x86-64, host CPU): 2.5-2.9 ->
  1.7-2.1 ms a picture to 1280x720, every checksum equal.
- **Around it** (mynos-gyzz.19): libmynos's memcpy and memmove in AVX2
  or SSE2 for every x86 program (small copies 3-4x faster than musl's);
  imaged's JPEG (stb_image) and WebP (libwebp) decoders with their SIMD
  on every architecture (bit-exact; JPEG 1.55x, WebP on i386 1.64x);
  displayd's pixel loops vectorized.
- **The kernel at -O2** (mynos-gyzz.20, 2026-12-04): the kernel,
  libmynos and the services and tests that had no optimization were
  built at -O0. Now -O2 (the kernel with -fno-strict-aliasing
  -fno-delete-null-pointer-checks, as Linux); `KERNEL_OPT=-O0` builds
  the kernel as before. Measured (tests/bench, KVM): IPC round trip
  -20% (x86) to -36% (Pi), a switch between threads -23% (i386) to -41%
  (Pi), a system call -32% (x86-64) to -56% (Pi). What -O0 had hidden,
  fixed: i386's task switch (one asm routine), its fork (the child
  starts on a frame of its own, as on x86-64 and AArch64), its system
  call entry (C gets a copy of the registers, never the saved ones);
  the x86 delay loop (no longer dropped); AArch64's device registers
  (plain ldr and str, which KVM can emulate: DEVICE()); the Pi 3's GPIO
  wait (1 us by the timer, not 150 turns of a loop).

## Testing

- **WPT in MyNOS** (`ariadne/wpt/run.sh`, with `VIRTIO=1`):
  - `html/semantics/embedded-content/media-elements`;
  - `webaudio`;
  - `media-source`;
  - `webvtt`;
  - `encrypted-media`, for Clear Key.
- **Sound as the card plays it:** `run-tests.sh` already records the
  card with `SOUND=wav:FILE` and checks the recording's frequencies.
  - The test files are tones of known frequencies in each format, made
    on the host with ffmpeg and kept small (a second each) in
    `tests/media/`.
  - The check is that each file sounds right, not just that it plays.
  - On every architecture, even one without a sound card (a Raspberry
    Pi under QEMU), `mediatool` is built for MyNOS. It decodes each test
    file with mediad's own code, and the test checks the exact frame
    count and the tone, within 1%. The float decoders round differently
    on each architecture, so the samples are not compared bit for bit.
- **Live streams:** `tools/live-stream.py FILE PORT RATE [--icy]` serves
  a file again and again at a fixed byte rate, as Icecast serves a
  station (no length, no Range; `--icy`: SHOUTcast's status line). An
  hour of it in Ariadne shows mediad's held bytes and the system's free
  memory flat (mediad logs a live session's bytes every ten minutes;
  `ARIADNE_DEBUG`'s window line, Ariadne's heap and the free memory).
  Lane g plays `tests/media/tone-chain.ogg`, an Ogg chain, through its
  links as a live stream (`MEDIATOOL_LIVE`).
- **Pictures:**
  - a test video whose frames are solid colours, numbered;
  - screenshots taken at known times check the colour and its timing
    against the sound.
- **Hostile files:** fuzzed and truncated files for each container and
  codec. mediad must fail the session and stay up.
- **Speed:**
  - each milestone measures decoding time and dropped frames in MyNOS
    under KVM, with `VIRTIO=1`;
  - `bench` gets a media measure.

## Not now

- WebRTC: peer connections, the camera (`webrtc.md`: calls, rtcd; the
  microphone's `getUserMedia` since 2026-12-09, mynos-3a9g.116.1).
- `MediaRecorder`. (soundd records since 2026-12-07, `sound.md`'s 8: the
  command `record`; no page can yet, mynos-3a9g.116.)
- Picture-in-picture.
- Surround sound: more than two channels are mixed down to stereo.

## Open questions

1. The card's rate: 44100 Hz everywhere, or 48000 Hz where the card has
   it (choice 5).
2. The autoplay policy (choice 6).
3. Whether Web Audio's graph is rendered in mediad, as proposed, or in a
   service of its own. One service keeps `MediaElementAudioSourceNode`
   simple; two would keep a slow graph from delaying a video.
4. The branch: soundd and mediad are system services, so their milestones
   (A0, A1, A5) could go to `next`, and Ariadne's to `browser`.
