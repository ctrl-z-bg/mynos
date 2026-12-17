# Decision: calls in the browser (WebRTC), rtcd

- **Issues:** mynos-3a9g.116.2 (audio calls), .116.3 (video), .116.4 (the
  microphone's rest)
- **Date:** 2026-12-09
- **Status:** decided by the owner (2026-12-09): built as proposed,
  milestone 1 first (milestones 1 to 3 done, 2026-12-10); host candidates only after the microphone's
  permission (choice 6); a headset first, speex's echo canceller after
  (choice 9); a headless Chrome on the host for milestone 3. Data
  channels (choice 10, 2026-12-10): rtcd's own SCTP; SRTP's AES-GCM
  with the two profile numbers added to mbedTLS (choice 11).

## Why

Gmail says it cannot handle calls, and Meet does not start: Ariadne has
no `RTCPeerConnection`. Since 2026-12-09 it has the microphone
(`getUserMedia`'s audio, mynos-3a9g.116.1), and MyNOS plays sound: what a
call needs beyond that is the call itself, the WebRTC stack between two
browsers.

## What there is

- **The microphone:** mediad records it from soundd (one recording, for
  every page) while something hears it; a page's `MediaStreamTrack` is
  heard through Web Audio's `MediaStreamAudioSourceNode` or an element's
  `srcObject` (`media.md`, mediad's webaudio.c).
- **Sound out:** mediad's Web Audio contexts and media sessions, soundd.
- **Opus** (`third_party/opus`): the decoder mediad uses, and the
  encoder, not built yet.
- **mbedTLS** (`third_party/mbedtls`): DTLS 1.2 and its SRTP extension
  (`use_srtp`) are in its sources; netd's build leaves DTLS out.
- **netd:** UDP for programs (net/1's `Udp_bind`, `Send_to`, `Recv_from`,
  `Poll`; datagrams up to 8192 bytes, 32 waiting), TCP and TLS. IPv4 only.
- **Ariadne:** no `RTCPeerConnection`, `RTCSessionDescription`,
  `RTCIceCandidate` or `RTCRtp*`.

## What a call is

1. **Signaling** is the page's: it sends its SDP offer and answer, and its
   ICE candidates, through its own server (JSEP, RFC 9429). The browser
   makes and reads the SDP.
2. **ICE** (RFC 8445) finds a path between the two ends: the host's own
   addresses, its public one seen by a STUN server, a TURN relay's; each
   pair checked with STUN; consent kept every few seconds (RFC 7675).
3. **DTLS** (RFC 6347) over that path, each end's certificate checked
   against the fingerprint in the other's SDP; its `use_srtp` extension
   (RFC 5764) gives the SRTP keys.
4. **SRTP** (RFC 3711, 7714): the RTP packets encrypted and
   authenticated. RTP and RTCP share the path (BUNDLE, `rtcp-mux`).
5. **Opus** (RFC 7587) in RTP, 20 ms a packet; a jitter buffer at the
   other end, Opus's concealment for packets lost.
6. **Data channels** (SCTP over DTLS, RFC 8831), if the page opens any.

## The choices

1. **rtcd, a service in C** (`browser.md`: C only in services for specific
   jobs), registered as `rtc`, protocol `rtc/1`. A call lives there:
   ICE, DTLS, SRTP, RTP, Opus, its timing (a packet each 20 ms), whatever
   the page's scripts are doing. Untrusted packets from the network are
   parsed outside Ariadne's process. *Not* in Ariadne in OCaml: a call
   must not stop while the page lock is held or the GC runs, and the
   crypto is C's already (mbedTLS).
2. **Sound through mediad.** mediad stays the only program that records
   (soundd allows one) and the one that plays a page's sound:
   - **out:** mediad gives rtcd the microphone's frames (48 kHz) through
     a ring they share, for each track a connection sends;
   - **in:** rtcd gives mediad the frames it decoded, a ring for each
     remote track; mediad makes it a source, as the microphone is: the
     remote `MediaStreamTrack`, heard through Web Audio or an element's
     `srcObject`.
3. **The page's API in the prelude** (W3C's WebRTC 1.0):
   - `RTCPeerConnection`: `createOffer`, `createAnswer`,
     `setLocalDescription`, `setRemoteDescription`, `addIceCandidate`,
     `addTrack`, `removeTrack`, `addTransceiver`, `getSenders`,
     `getReceivers`, `getTransceivers`, `restartIce`, `close`, `getStats`
     (a subset), the state attributes and their events (`icecandidate`,
     `track`, `negotiationneeded`, the state changes);
   - `RTCSessionDescription`, `RTCIceCandidate`, `RTCRtpSender`
     (`replaceTrack`), `RTCRtpReceiver`, `RTCRtpTransceiver`,
     `RTCCertificate` (`generateCertificate`), `RTCError`.
   The JSEP state machine (signaling states, the transceivers) is the
   prelude's; the SDP is rtcd's to make and read (it knows the codecs,
   the fingerprints, the candidates).
4. **The way between them:** as media elements reach mediad. The prelude
   calls the DOM service (`rtc*` operations); Ariadne asks rtcd (a client
   `Rtc` in mynos-lib, typed IPC); rtcd's events (a candidate found, a
   state changed, a remote track) are taken by the prelude every 50 ms
   while a connection is open, as a media element polls mediad. A call
   is a page's: it ends with the page.
5. **ICE:**
   - host candidates, server reflexive ones from the page's STUN servers,
     relayed ones from its TURN servers over UDP, TCP and TLS (port 443:
     where UDP is blocked, Meet's servers offer it);
   - full ICE, controlling or controlled; trickle; consent freshness;
     ICE restarts;
   - IPv4 only (netd's).
6. **The host's addresses in candidates** (decided: after the permission). Browsers hide them
   behind mDNS names (`….local`) so that a page cannot learn the local
   network. MyNOS has no mDNS. **Recommended:** host candidates only for
   a page the user let use the microphone (Chrome does the same), else
   server reflexive and relayed ones only.
   - Since milestone 2: without the permission the host candidate is
     still given, its address hidden behind a random name
     (`UUID.local`, draft-ietf-mmusic-mdns-ice-candidates, as the other
     browsers do), never the address. rtcd resolves the names of its own
     connections (two in one page, two pages of one machine); another
     machine's are dropped (no mDNS queries on the network yet). WPT's
     tests make their tracks from Web Audio, without the permission:
     without these names none of their connections could connect.
7. **DTLS and SRTP:**
   - mbedTLS built for rtcd with DTLS 1.2 and `use_srtp`; an ECDSA P-256
     certificate a connection, self-signed; the peer's checked against
     the SDP's SHA-256 fingerprint;
   - SRTP written in rtcd on mbedTLS's AES and HMAC: AES_CM_128_HMAC_SHA1_80
     (every browser has it) and AEAD_AES_128_GCM; its replay window;
   - no RTP ever unencrypted.
8. **RTP and Opus:**
   - BUNDLE, `rtcp-mux`; RTCP's sender and receiver reports;
   - Opus at 48 kHz, mono, 20 ms, about 32 kbit/s, in-band FEC on;
   - an adaptive jitter buffer (40 to 200 ms), Opus's concealment for
     what is lost.
9. **Echo cancellation** (decided: a headset first). Without it, the far end hears itself
   through a speaker and a microphone. **Recommended:** none at first, a
   headset (the owner's); then speex's AEC (small, BSD) in rtcd, rather
   than a port of WebRTC's AEC3 (large, C++).
10. **Data channels** (SCTP). **Decided (2026-12-10): rtcd's own SCTP**,
    what WebRTC uses of it (RFC 8831, 8832's DCEP, 8261 over DTLS, 4960's
    association, DATA and SACK, ordered and unordered, RFC 3758's partial
    reliability), single-threaded as the rest of rtcd; not usrsctp (about
    80,000 lines, its own threads and timers). Meet needs them: right
    after connecting it opens ten (media-director, media-session,
    audio-mesh, captions_v2, reactions...), most negotiated with fixed
    ids.
11. **SRTP's AES-GCM** (RFC 7714). Meet's media servers take only
    AEAD_AES_256_GCM (offered with the others, the server chose 0x0008;
    offered AES128_CM_HMAC_SHA1_80 alone, no profile agreed). **Decided
    (2026-12-10):** mbedTLS's use_srtp knows four profiles; the two
    AEAD ones' numbers (0x0007, 0x0008, IANA's) added to it (its one
    switch and two constants, noted in third_party/mbedtls/README.md);
    the SRTP itself rtcd's (srtp.c, mbedTLS's GCM). Offered as Chrome
    does: AES-256-GCM, AES-128-GCM, then AES128_CM_HMAC_SHA1_80.
12. **Received video** (mynos-3a9g.116.5, the owner's go 2026-12-10),
    as the sound's way (choice 2), decoding where YouTube's VP8 is:
    - **rtcd** rebuilds VP8's frames (RFC 7741) for each video line
      bound (its SSRCs a=ssrc-group:FID's, RTX's unwrapped, RFC 4588):
      the packets held by sequence number, a frame given once whole,
      in order, from a key frame. A missing packet asked again (NACK,
      RFC 4585, each 40 ms, ten times at most); a frame not recovered
      in 400 ms lost: a key frame asked for (FIR, RFC 5104, if the remote
      takes it and not PLI, Meet's; else PLI), the frames dropped until
      it comes. The frames go into a ring lent to mediad (rtc_vring.h:
      a megabyte, whole frames), written only while mediad reads it.
    - **mediad** plays a session attached to that ring (rtc_attach):
      VP8 through vcodec (libvpx), live (each picture shown once
      decoded, none dropped as late), into the vring Ariadne blits.
    - **Ariadne:** a video transceiver's remote track carries the
      stream's token; a `<video>` whose `srcObject` has it opens that
      session, ready (loadedmetadata, videoWidth) at its first picture,
      resize when the pictures' size changes (another layer); the track
      unmuted while packets come, muted after 3 s without; `getStats`'
      inbound-rtp for video (frames, key frames, size, NACK, PLI, FIR,
      packets lost).
    - Not sent: transport-cc, REMB (the sender's estimate its own);
      VP9, AV1, H.264 received (VP8 only answered).
13. **The camera and video sent** (mynos-3a9g.116.3; the owner's
    choices 2026-12-10: VP8 encoded in rtcd, camera/1 read by mediad
    alone, 640x360 at 15 a second):
    - **camera/1** (`mynos_camera.h`): a camera's driver registers
      `camera`; only the process that registered `media` may open it.
      Open gives a ring of three I420 pictures, the driver's, lent to
      mediad, filled while its `wanted` is 1. `tests/camera/testcam` is
      a test camera (as `tonemic` a test microphone): colour bars, a
      square, the picture's number. `services/uvc/uvcd` is a USB camera's
      (the USB Video Class, YUY2 and MJPEG; doc/decisions/usb.md, choice 4b).
    - **mediad** opens the camera at 640x360, 15 a second, while
      something wants its pictures, and closes it two seconds after the
      last is done: a session showing it (`camera_attach`: a raw I420
      picture through the video path, live), or a call's ring of rtcd's
      (rtcring/1 kinds 5 and 6, the same layout) it fills with the
      newest picture. A camera faster than 15 a second (a USB camera's
      30, the least some have at that size) has its pictures given at 15
      all the same, to both (every other of 30): what a call encodes and
      the track's settings say. Its pictures are 640x360 to both,
      whatever the camera's: the middle of a picture of another shape
      cropped, then scaled (a 4:3 camera's 640x480 not squashed).
    - **Ariadne:** `getUserMedia({video})` asks the user (the same bar:
      "wants to use your camera", or "camera and microphone"; a choice
      per origin and device, for the session); a `videoinput` device;
      the video track's settings 640x360 at 15; a `<video>` whose
      `srcObject` has it shows the camera (the track stopped or
      disabled: its session dropped, the camera off when nothing else
      wants it); a sign "Camera in use".
    - **rtcd** encodes VP8 (libvpx 1.17.0's encoder, real-time only:
      `third_party/libvpx/vp8enc-*.txt`, `config-vp8enc`; `venc.c`: no
      frames held back, constant rate, 500 kbit/s, cpu-used -6, a key
      frame only when asked) in a thread of its own, outside the lock
      (the call's sound goes on meanwhile). A video line that sends (its
      SSRCs and RTX's in offers and answers, a=ssrc-group:FID) is given
      the camera by `vsend [id, on] [mid]`: a ring of rtcd's lent to
      mediad, filled while on. RFC 7741's packets (a 15-bit picture ID,
      1100 bytes of VP8 at most), the last 512 kept for NACK, sent again
      as RTX (RFC 4588) if the line has it; a key frame for PLI or FIR.
      `getStats`' outbound-rtp for video.
    - Not yet: the rate adapted (REMB, transport-cc), simulcast, the
      track disabled sending black pictures (it stops sending).

## Milestones and tests

1. **A call in one page:** two `RTCPeerConnection`s exchanging their
   descriptions directly, as WPT's tests do. The tone microphone
   (`tests/sound/tonemic`) into one, an analyser on the other's remote
   track: 440 Hz. ICE between host candidates, DTLS, SRTP, Opus both
   ways, the jitter buffer.
2. **WPT's `webrtc`** (with `ARIADNE_TRUSTWORTHY` and the permission
   answered by the test driver: its `set_permission`, the runner's only;
   the tone microphone on the test machine's disk, a sound card that
   plays to nothing). Their tracks: Web Audio's
   `MediaStreamAudioDestinationNode`, which a call sends as it sends the
   microphone (mediad's node writes the call's ring; the microphone is
   not recorded for it).
3. **Against another browser** (decided: yes): Ariadne in QEMU and a headless
   Chrome on the host (its fake microphone), a page of the test server
   passing their descriptions: Chrome's DTLS, SRTP and Opus.
   **Recommended:** yes, Chrome headless on the host for this test only,
   with nothing of the owner's (no profile, no account).
4. **Meet**, Gmail's calls: the owner's to try, on the Pi with the
   headset; then what they need (data channels, TURN over TLS).

Each milestone: the time rtcd takes a second of a call, on the PC and on
the Pi.

## Speed

- Opus, mono at 48 kHz: encoding and decoding take a few percent of a
  Pi 400's core.
- SRTP: an AES block and an HMAC a packet, fifty packets a second each
  way.
- The DTLS handshake: an ECDSA signature and an ECDH, once a call (tens of
  milliseconds on the Pi).
- Nothing of it runs without a call: rtcd is started at boot (init has
  no starting on demand) and waits, no thread but its requests', until a
  page makes one.
- Measured (milestone 1, 2026-12-09): a call in one page, both ends in
  rtcd (an Opus encoding and a decoding every 20 ms, SRTP, ICE's
  consent): rtcd's call thread about 6 ms of processor a second of call on
  the PC (QEMU, KVM; `ps -t`, the kernel's ticks); webrtc.js, run in every
  page's context, 0.08 to 0.14 ms a page (jsd keeps it compiled); rtcd's
  program 1.3 MB on the RAM disk.
- Milestone 2 (2026-12-09): webrtc.js 0.23 to 0.27 ms a page on the PC
  (0.1 ms of it WebIDL's enumerable members, done the cheapest way
  measured); rtcd takes a UDP socket only when a connection gathers.
- Milestone 3 (2026-12-10): a call with Chrome, rtcd's call thread 4 to
  6 ms of processor a second of call on the PC (QEMU, KVM; `ps -t`);
  mediad's player 2 ms. The Pi's not measured yet.

## Where it is

- **Milestone 1, done (2026-12-09):** `services/rtc` (rtcd: `pc.c` the
  call, `stun.c`, `dtls.c` on mbedTLS, `srtp.c`, `rtcd.c` the service and
  its sockets), `rtc_ring.h` (the sound with mediad: its node
  `K_RTCSRC`, the microphone's frames to the calls that send it), jsd's
  `__rtc`, Ariadne's `webrtc.js` (`ariadne/js_webrtc.ml`). Checked on the
  host (`make -C tests/rtc host`: RFC 3711's and 5769's vectors, a
  DTLS-SRTP handshake, a whole call with a packet in ten lost) and in
  MyNOS: two connections in one page, tonemic's 440 Hz into one, the
  other's remote track at 441 Hz (the analyser's bin) and the tone's
  level, 50 packets a second, none lost.
- **Milestone 2, done (2026-12-09):** WPT's `webrtc` and
  `mediacapture-streams` (250 files) on aleforce2: webrtc 847 of 1,909
  subtests (493 of 1,781 before), mediacapture-streams 234 of 414 (130
  of 375). What it took: `MediaStreamAudioDestinationNode` (mediad's
  node `K_STREAMDST` writes the call's ring, the microphone not
  recorded), mDNS names for the host candidate without the permission
  (choice 6), a socket only when a connection gathers (and 64
  connections, netd 32 UDP sockets), rtcd's events one task each,
  `iceServers`' URLs and credentials checked, `rtcpMuxPolicy`,
  `RTCIceCandidate`'s grammar (RFC 8839), `RTCError` and its event,
  `generateCertificate`'s algorithms, the descriptions the same objects,
  WebIDL's enumerable members; for the runner, testdriver's
  `set_permission` (the microphone's) and its asks allowed, as the other
  browsers' runners have them.
- **Milestone 3, done (2026-12-10):** against Chrome 158 (headless on
  the host, a fresh profile, its fake microphone a 660 Hz tone, only the
  test server's page): `tests/rtc/chrome/run.sh OUT offer|answer
  [mic|osc]`, the two pages passing their descriptions through the test
  server. Both ways (Ariadne offering, answering) and both of Ariadne's
  sources (tonemic's 440 Hz after the permission, an oscillator through
  `MediaStreamAudioDestinationNode` without it, a `.local` candidate
  only): Chrome hears 445 Hz (its analyser's bin) or 551 Hz, Ariadne
  660 Hz at 657, 50 packets a second each way, none lost. Chrome's
  stats: DTLS 1.2, TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, SRTP
  AES128_CM_HMAC_SHA1_80, Opus 48000/2 with in-band FEC, Chrome's DTLS
  role client or server as the offer goes, 0 samples concealed of
  1,138,560 (23.7 s), a jitter of 5 ms, its buffer 60 to 75 ms. The pair:
  Chrome's host candidate and Ariadne's peer reflexive address (QEMU's
  NAT: Ariadne's checks make it). rtcd's call thread 4 to 6 ms of
  processor a second of call on the PC (one end: an Opus encoding and a
  decoding every 20 ms). Nothing changed in rtcd for it; the one fix
  was tonemic's, paced by the monotonic clock (timed's step of the clock
  made it write a second ahead: a burst of 60 packets).
- **Milestone 4, Meet, under way (2026-12-10):** a meeting of the
  owner's, Ariadne in QEMU with a Google account made for the tests (an
  anonymous guest is refused by Meet's servers: ResolveMeetingSpace's
  403, its anti-abuse check; not worked around). What it took so far:
  Origin on same-origin POSTs (Meet's signed-in calls answered 401
  without it), Intl.Collator's compare bound (Google's account pages);
  several transceivers, audio and video, each an m-line bundled on one
  transport, the first audio one the call's, the others negotiated
  without media (video's packets dropped before decrypting; one remote
  audio stream played at a time, another taken after 300 ms of quiet, an
  SFU's speakers); a description changed by the page taken (Meet adds
  rtcp-fb lines) if ICE's credentials, the fingerprint and the lines
  stand, as the other browsers do; rtcd's errors in the log. Meet's
  shape: two connections (one sending: audio, video with three simulcast
  layers; one receiving: three audio, four video lines), its offers
  answered by its media server (ICE connected through QEMU's NAT).
  Then (2026-12-10): SRTP's AES-256-GCM (choice 11; RFC 7714's vectors);
  data channels (choice 10: sctp.c, DCEP, RTCDataChannel; with Chrome
  both ways, text and 100,000 bytes, negotiated and DCEP channels,
  closed by stream resets; SCTP packets at most 1191 bytes, Chrome's,
  DTLS's limit widened after the handshake for them). With Meet: its
  eleven channels open (media-session, media-director, dcrpc...), its
  server's messages in, "Ask to join", the owner admitted the test
  account: in the call, Meet's tiles shown. Not yet: no sound either way
  (Meet's renegotiation, its receiving lines, never answered: its
  offers after CreateMediaSession's go by the dcrpc channel, under
  study; muting threw in webaudio.js, fixed), the call dropped after a
  minute; Meet's icon font's ligatures shown as words (EXPAND_MORE);
  data channel events reach the page slowly under Meet's load.
  Then (2026-12-10, mynos-3a9g.116.2.4): Meet's own log read (its log
  manager, from the test's script; Meet's scripts saved with
  ARIADNE_SAVE): its renegotiations are answered (Meet builds the answer
  itself; the "never answered" was Ariadne's trace dropping lines: 500
  console lines a run with ARIADNE_DEBUG now). What stopped it: its
  speakers' audio comes on its own receiving lines, a fixed SSRC each
  (rtcd: a stream, decoder and ring for each audio line, bound by the
  remote's a=ssrc); it judges the transport by getStats' candidate pair
  and transport (now there: ICE's checks and answers, bytes, round
  trips, the selected pair, SRTP's profile, DTLS's role); rtcd's events
  reached it seconds late (now all in one task, a microtask turn between
  them); its local streams come from the offer's SSRCs, Chrome's form
  (a sending video line: VP8 and RTX, an FID group, its SSRCs and msid;
  without them "INVALID_ARGUMENT", the call ended). With those: Ariadne
  joined and stayed, knocking until admitted. Then the owner, admitting
  it, was warned by Meet that it might be unsafe: Meet's reCAPTCHA
  ("grecaptcha failed to generate a token"), Google's anti-abuse check;
  not worked around (as the anonymous join's), the owner's to decide.
  The microphone (2026-12-10): no fault of Ariadne's. Meet asks for it
  late, about 50 s into a page in QEMU; the tests had clicked "Allow"
  before the prompt came, so Meet had no stream and joined muted. The
  prompt answered when shown: Meet's getUserMedia (again with deviceId
  "default") gets the live track, and the call carried sound both ways
  (Ariadne already admitted in that conference: "Join now"): the owner
  heard tonemic's 440 Hz, and Ariadne's sound card played the owner's
  voice (recorded: speech's levels and pauses, silence before joining).
  Then (2026-12-10): Meet's icons drawn (fonts: GSUB's ligatures for web
  fonts, fontd's new request); the call view drawn (its toolbar, the
  tiles). reCAPTCHA, the owner's way ("the legitimate way": its script's
  failures debugged as any page's, nothing faked): Google's public v3
  demo gives Ariadne a token its backend verifies; on a fresh meeting the
  test account knocked, Meet's reCAPTCHA Enterprise token resolved, no
  error in its frame, the owner admitted it with no warning, and heard
  the tone. The earlier "failed to generate a token" not seen again
  (before the event, getStats and SSRC fixes; that session since signed
  out by Google). Milestone 4's call works: join, knock, sound both ways.
- Not yet: STUN and TURN servers (server reflexive and relayed
  candidates), ICE restarts, RTCP's reports, data channels (choice 10),
  the descriptions' directions (an offer is always `sendrecv`), more than
  one m-line (video ones negotiated without media: mynos-3a9g.116.2.2),
  `RTCDtlsTransport` and `RTCIceTransport`, `getStats` beyond the
  packets (mynos-3a9g.116.2.3), the Permissions Policy's
  `microphone` (a frame never has it; the header is not read).

## Not now

- A USB camera's driver (the video class); screen sharing; simulcast.
  (Received video: choice 12; the camera and video sent: 13.)
- DTMF, insertable streams, `RTCRtpScriptTransform`.
- IPv6; mDNS on the network (another machine's `.local` candidates).

## Open questions

- None open (choice 10 decided 2026-12-10).

(Decided 2026-12-09: the order of the milestones as above; choices 6 and
9 as recommended; Chrome headless on the host for milestone 3, a
temporary profile, only the local test server.)
