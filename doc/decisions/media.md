# Decision: media, sound and video that play (mediad)

- **Issues:** none yet
- **Date:** 2026-12-02
- **Status:** draft, for the owner to review. Nothing is built. Open
  choices are marked **(open)**, each with a recommendation.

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
| Vorbis | stb_vorbis (the stb family is already used by imaged) | public domain or MIT |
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
2017. For H.264 and AAC, see choice 9.

**Assembly code:**

- First, every library is built with its plain C code only:
  - libvpx: `--target=generic-gnu`;
  - dav1d: `-Denable_asm=false`.

  That way it builds and behaves the same on i386, x86-64 and AArch64.
- Each library's SIMD code (x86's SSE and AVX, AArch64's NEON) is added
  later, one architecture at a time, when a measurement in MyNOS shows it
  is needed.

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

**Later or never:**

- `AudioWorklet`, which runs JavaScript in the audio thread: QuickJS
  cannot meet its deadlines;
- `ScriptProcessorNode`, which is deprecated;
- `PannerNode`'s HRTF spatialization, and `ConvolverNode` with long
  impulse responses.

### 9. H.264 and AAC (open)

Much of the web serves only these: most HLS streams, many sites' MP4
files, and some of YouTube's formats. Both are still covered by patents.

- **(a) Not included:** only the royalty-free formats of choice 2. The
  browser says so honestly:
  - `canPlayType("video/mp4; codecs=avc1…")` is `""`;
  - a site with alternatives picks another format;
  - a site with only H.264 shows its error;
  - YouTube works (VP9, AV1 and Opus).
- **(b) Included:**
  - H.264 with openh264 (BSD-2). Cisco's patent licence covers only
    Cisco's own binaries, not builds from source.
  - AAC with FAAD2 (GPL-2.0-or-later, so compatible with MyNOS's
    licence), or with fdk-aac, whose licence is not a free-software
    licence.
  - Building and distributing either decoder may need patent licences,
    depending on the country.

**Recommendation:** (a) now. Decide (b) once the rest works, when there
is a measure of how many of the sites that matter need it.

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
| A1 | mediad: MP3, Vorbis, Opus, FLAC, WAV; Ogg, WebM and MP4 audio; `play` uses it | `play song.mp3` (and .ogg, .opus, .flac) in MyNOS, checked through the recording |
| A2 | Ariadne: `<audio>`, `new Audio()`, the events, seeking with `Range`, native controls | WPT's `media-elements` tests that use audio; a podcast page plays |
| A3 | Streamed bodies (mynos-3a9g.28); internet radio | an Icecast MP3 or Ogg stream plays for an hour, its memory flat |
| A4 | Web Audio, the subset of choice 8 | WPT's `webaudio`, the nodes of choice 8; a game's sound effects |
| A5 | virtio-sound | sound on AArch64's `virt` and with `VIRTIO=1` |
| V1 | Video: VP8, VP9 and AV1 in WebM and MP4, frames in a shared ring, kept in step with the sound; full screen; WebVTT | WPT's `media-elements` tests with video; a WebM file plays in step with its sound |
| V2 | Media Source Extensions | WPT's `media-source`; a YouTube video plays |
| V3 | SIMD code in the decoders where measurements ask for it | the targets of "Architectures" |
| later | `playbackRate`; the Media Session API; Clear Key; H.264 and AAC if (b) | — |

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

- WebRTC: `getUserMedia`, the camera and microphone, peer connections.
- `MediaRecorder`, and recording from the microphone. soundd plays, it
  does not record.
- Picture-in-picture.
- Hardware video decoding, for example virtio-video, which QEMU does not
  ship.
- Surround sound: more than two channels are mixed down to stereo.

## Open questions

1. H.264 and AAC: (a) or (b) (choice 9).
2. The card's rate: 44100 Hz everywhere, or 48000 Hz where the card has
   it (choice 5).
3. The autoplay policy (choice 6).
4. Whether Web Audio's graph is rendered in mediad, as proposed, or in a
   service of its own. One service keeps `MediaElementAudioSourceNode`
   simple; two would keep a slow graph from delaying a video.
5. The branch: soundd and mediad are system services, so their milestones
   (A0, A1, A5) could go to `next`, and Ariadne's to `browser`.
