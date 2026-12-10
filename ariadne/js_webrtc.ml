(* WebRTC for a page's scripts (W3C WebRTC 1.0; doc/decisions/webrtc.md):
   RTCPeerConnection and its objects, JSEP's state machine (the signaling
   states, the transceivers), in JavaScript; the call itself is rtcd's
   (services/rtc: ICE, DTLS-SRTP, RTP, Opus, the SDP made and read),
   reached through jsd's __rtc(op, numbers, blobs). rtcd's events (a
   candidate, a state) are taken every 50 ms while a connection is open.
   Audio only, one transceiver (an m-line) a connection. Run in a window's
   context after webaudio.js. *)

let source = {js|
(function () {
  "use strict";
  const g = globalThis;
  if (typeof g.__private !== "function") return;
  const $rtc = g.__private("__rtc"), $trk = g.__private("__trk"), $trackSinks = g.__private("__trackSinks"),
    $micGranted = g.__private("__micGranted"), $remoteTrack = g.__private("__remoteTrack"),
    $remoteVideoTrack = g.__private("__remoteVideoTrack"), $debugging = g.__private("__debugging"),
    $rtcLive = g.__private("__rtcLive"), $trackMuted = g.__private("__trackMuted");
  if (typeof g[$rtc] !== "function" || typeof g.MediaStreamTrack !== "function") return;
  // (strings sent as their UTF-8 bytes)
  const utf8 = x => {
    if (typeof x !== "string") return x;
    const o = [];
    for (const ch of x) {
      let c = ch.codePointAt(0);
      if (c >= 0xD800 && c <= 0xDFFF) c = 0xFFFD;
      if (c < 0x80) o.push(c);
      else if (c < 0x800) o.push(0xC0 | c >> 6, 0x80 | c & 63);
      else if (c < 0x10000) o.push(0xE0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63);
      else o.push(0xF0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63);
    }
    return new Uint8Array(o);
  };
  const R = (op, nums, blobs) => g[$rtc](op, nums || [], (blobs || []).map(utf8));
  const text = b => { const u = new Uint8Array(b); let s = ""; for (let i = 0; i < u.length; i += 8192) s += String.fromCharCode.apply(null, u.subarray(i, i + 8192)); return s; };
  const DE = (m, n) => new g.DOMException(m, n);
  const S = new WeakMap();
  const st = o => S.get(o);
  const key = {};
  const dict = (o, what) => { if (o === undefined || o === null) return {}; if (typeof o !== "object" && typeof o !== "function") throw new TypeError(what + " is not a dictionary"); return o; };
  const handler = (C, ...names) => { for (const h of names) Object.defineProperty(C.prototype, "on" + h, { configurable: true, enumerable: true,
    get() { const s = st(this); return (s && s.on[h]) || null; },
    set(v) { const s = st(this); if (s) s.on[h] = typeof v === "function" ? v : null; } }); };
  const fire = (t, e) => { t.dispatchEvent(e); };
  const tag = (C, n) => Object.defineProperty(C.prototype, Symbol.toStringTag, { configurable: true, value: n });

  // ---- descriptions and candidates
  const SDP_TYPES = ["offer", "pranswer", "answer", "rollback"];
  class RTCSessionDescription {
    constructor(init) {
      init = dict(init, "descriptionInitDict");
      if (!SDP_TYPES.includes(init.type)) throw new TypeError("RTCSessionDescription: type is one of " + SDP_TYPES.join(", "));
      S.set(this, { type: init.type, sdp: init.sdp === undefined ? "" : String(init.sdp) });
    }
    get type() { return st(this).type; }
    get sdp() { return st(this).sdp; }
    toJSON() { return { type: this.type, sdp: this.sdp }; }
  }
  tag(RTCSessionDescription, "RTCSessionDescription");
  // (a candidate-attribute's fields, RFC 8839's grammar, as RTCIceCandidate
  // reads them: none (all null) if it does not parse)
  const candFields = c => {
    const m = /^candidate:([A-Za-z0-9+\/]{1,32}) (\d{1,3}) ([A-Za-z0-9!#$%&'*+\-.^_`{|}~]+) (\d{1,10}) (\S+) (\d{1,5}) typ ([A-Za-z0-9!#$%&'*+\-.^_`{|}~]+)((?: \S+ \S+)*)$/.exec(c);
    if (!m) return null;
    const comp = +m[2], prio = +m[4], port = +m[6], protocol = m[3].toLowerCase(), type = m[7].toLowerCase();
    if (comp < 1 || comp > 256 || prio < 1 || prio > 0x7FFFFFFF || port > 65535) return null;
    const ext = m[8].trim() ? m[8].trim().split(" ") : [];
    let i = 0, raddr = null, rport = null, tcpType = null;
    if (ext[i] === "raddr") {
      if (ext[i + 2] !== "rport" || !/^\d{1,5}$/.test(ext[i + 3] || "") || +ext[i + 3] > 65535) return null;
      raddr = ext[i + 1]; rport = +ext[i + 3]; i += 4;
    }
    if (type !== "host" && raddr === null) return null;
    if (protocol === "tcp" && ext[i] && ext[i].toLowerCase() === "tcptype") {
      tcpType = String(ext[i + 1]).toLowerCase();
      if (!["active", "passive", "so"].includes(tcpType)) return null;
      i += 2;
    } else if (protocol === "tcp" && type !== "relay") return null;
    return { foundation: m[1], component: comp === 1 ? "rtp" : comp === 2 ? "rtcp" : null, protocol, priority: prio, address: m[5],
             port, type, relatedAddress: raddr, relatedPort: rport, tcpType };
  };
  class RTCIceCandidate {
    constructor(init) {
      init = dict(init, "candidateInitDict");
      const sdpMid = init.sdpMid === undefined || init.sdpMid === null ? null : String(init.sdpMid);
      const sdpMLineIndex = init.sdpMLineIndex === undefined || init.sdpMLineIndex === null ? null : Number(init.sdpMLineIndex) & 0xFFFF;
      if (sdpMid === null && sdpMLineIndex === null) throw new TypeError("RTCIceCandidate: sdpMid or sdpMLineIndex is required");
      const candidate = init.candidate === undefined ? "" : String(init.candidate);
      const opt = v => v === undefined || v === null ? null : String(v);
      S.set(this, { candidate, sdpMid, sdpMLineIndex, f: candFields(candidate) || {}, usernameFragment: opt(init.usernameFragment),
                    relayProtocol: opt(init.relayProtocol), url: opt(init.url) });
    }
    get candidate() { return st(this).candidate; }
    get sdpMid() { return st(this).sdpMid; }
    get sdpMLineIndex() { return st(this).sdpMLineIndex; }
    get usernameFragment() { return st(this).usernameFragment; }
    get relayProtocol() { return st(this).relayProtocol; }
    get url() { return st(this).url; }
    toJSON() { return { candidate: this.candidate, sdpMid: this.sdpMid, sdpMLineIndex: this.sdpMLineIndex, usernameFragment: this.usernameFragment }; }
  }
  for (const k of ["foundation", "component", "priority", "address", "protocol", "port", "type", "tcpType", "relatedAddress", "relatedPort"])
    Object.defineProperty(RTCIceCandidate.prototype, k, { configurable: true, enumerable: true, get() { const v = st(this).f[k]; return v === undefined ? null : v; } });
  tag(RTCIceCandidate, "RTCIceCandidate");
  class RTCPeerConnectionIceEvent extends g.Event {
    constructor(type, init) {
      super(type, init);
      init = dict(init, "eventInitDict");
      S.set(this, { candidate: init.candidate instanceof RTCIceCandidate ? init.candidate : null, url: init.url === undefined ? null : init.url });
    }
    get candidate() { return st(this).candidate; }
    get url() { return st(this).url; }
  }
  class RTCPeerConnectionIceErrorEvent extends g.Event {
    constructor(type, init) {
      super(type, init);
      init = dict(init, "eventInitDict");
      S.set(this, { address: init.address || null, port: init.port || null, url: String(init.url || ""), errorCode: +init.errorCode || 0,
                    errorText: String(init.errorText || "") });
    }
    get address() { return st(this).address; }
    get port() { return st(this).port; }
    get url() { return st(this).url; }
    get errorCode() { return st(this).errorCode; }
    get errorText() { return st(this).errorText; }
  }
  // RTCError (an OperationError with the WebRTC's details) and its event
  const ERROR_DETAILS = ["data-channel-failure", "dtls-failure", "fingerprint-failure", "sctp-failure", "sdp-syntax-error",
                         "hardware-encoder-not-available", "hardware-encoder-error"];
  class RTCError extends g.DOMException {
    constructor(init, message) {
      if (init === undefined || init === null || typeof init !== "object") throw new TypeError("RTCError: an RTCErrorInit is required");
      if (init.errorDetail === undefined) throw new TypeError("RTCError: errorDetail is required");
      const detail = String(init.errorDetail);
      if (!ERROR_DETAILS.includes(detail)) throw new TypeError("RTCError: no errorDetail " + detail);
      const n = (v, lo, hi) => { if (v === undefined || v === null) return null; v = Number(v); if (!isFinite(v)) throw new TypeError("RTCError: not a number"); v = Math.trunc(v); return v < lo || v > hi ? ((v % 2 ** 32) + 2 ** 32) % 2 ** 32 : v; };
      super(message === undefined ? "" : String(message), "OperationError");
      S.set(this, { errorDetail: detail, sdpLineNumber: n(init.sdpLineNumber, -(2 ** 31), 2 ** 31 - 1), sctpCauseCode: n(init.sctpCauseCode, -(2 ** 31), 2 ** 31 - 1),
                    receivedAlert: n(init.receivedAlert, 0, 2 ** 32 - 1), sentAlert: n(init.sentAlert, 0, 2 ** 32 - 1) });
    }
    get errorDetail() { return st(this).errorDetail; }
    get sdpLineNumber() { return st(this).sdpLineNumber; }
    get sctpCauseCode() { return st(this).sctpCauseCode; }
    get receivedAlert() { return st(this).receivedAlert; }
    get sentAlert() { return st(this).sentAlert; }
  }
  class RTCErrorEvent extends g.Event {
    constructor(type, init) {
      if (arguments.length < 2 || !init || !(init.error instanceof RTCError)) throw new TypeError("RTCErrorEvent: an error is required");
      super(type, init);
      S.set(this, { error: init.error });
    }
    get error() { return st(this).error; }
  }

  // ---- senders, receivers, transceivers
  const DIRECTIONS = ["sendrecv", "sendonly", "recvonly", "inactive", "stopped"];
  class RTCRtpSender {
    constructor() { throw new TypeError("Illegal constructor"); }
    get track() { return st(this).track; }
    get transport() { return null; }
    get dtmf() { return null; }
    replaceTrack(t) {
      const s = st(this);
      if (t !== null && !(t instanceof g.MediaStreamTrack)) return Promise.reject(new TypeError("replaceTrack: not a MediaStreamTrack"));
      const tx = st(s.pc).transceivers.find(x => st(x).sender === this), kind = tx ? st(tx).kind : "audio";
      if (t && t.kind !== kind) return Promise.reject(new TypeError("replaceTrack: a track of the sender's kind (" + kind + ")"));
      if (t && kind === "video" && !t[$trk].camera) return Promise.reject(DE("only the camera's video is sent", "NotSupportedError"));
      if (st(s.pc).closed) return Promise.reject(DE("the connection is closed", "InvalidStateError"));
      s.track = t;
      sendState(s.pc);
      return Promise.resolve();
    }
    getParameters() {
      const s = st(this), tx = st(s.pc).transceivers.find(x => st(x).sender === this);
      return { transactionId: "", encodings: [{ active: true }], headerExtensions: [], rtcp: { cname: "", reducedSize: true },
               codecs: tx && st(tx).kind === "video" ? [{ payloadType: 96, mimeType: "video/VP8", clockRate: 90000 }]
                 : [{ payloadType: 111, mimeType: "audio/opus", clockRate: 48000, channels: 2, sdpFmtpLine: "minptime=10;useinbandfec=1" }] };
    }
    setParameters() { return Promise.resolve(); }
    setStreams(...streams) { st(this).streams = streams; }
    getStats() { return st(this).pc.getStats(); }
    static getCapabilities(kind) {
      // (video sent: VP8, the camera's; webrtc.md, choice 13)
      if (kind === "video") return { codecs: [{ mimeType: "video/VP8", clockRate: 90000 }], headerExtensions: [] };
      if (kind !== "audio") return null;
      return { codecs: [{ mimeType: "audio/opus", clockRate: 48000, channels: 2, sdpFmtpLine: "minptime=10;useinbandfec=1" }], headerExtensions: [] };
    }
  }
  tag(RTCRtpSender, "RTCRtpSender");
  class RTCRtpReceiver {
    constructor() { throw new TypeError("Illegal constructor"); }
    get track() { return st(this).track; }
    get transport() { return null; }
    getParameters() {
      return { headerExtensions: [], rtcp: { cname: "", reducedSize: true },
               codecs: st(this).track.kind === "video" ? [{ payloadType: 96, mimeType: "video/VP8", clockRate: 90000 }]
                 : [{ payloadType: 111, mimeType: "audio/opus", clockRate: 48000, channels: 2 }] };
    }
    getContributingSources() { return []; }
    getSynchronizationSources() { return []; }
    getStats() { return st(this).pc.getStats(); }
    // (a video line received: negotiated, its packets dropped, VP8 named)
    static getCapabilities(kind) {
      return kind === "video" ? { codecs: [{ mimeType: "video/VP8", clockRate: 90000 }], headerExtensions: [] } : RTCRtpSender.getCapabilities(kind);
    }
  }
  tag(RTCRtpReceiver, "RTCRtpReceiver");
  class RTCRtpTransceiver {
    constructor() { throw new TypeError("Illegal constructor"); }
    get mid() { return st(this).mid; }
    get sender() { return st(this).sender; }
    get receiver() { return st(this).receiver; }
    get direction() { return st(this).direction; }
    set direction(v) {
      v = String(v);
      if (!DIRECTIONS.includes(v) || v === "stopped") throw new TypeError("direction: sendrecv, sendonly, recvonly or inactive");
      const s = st(this);
      if (st(s.pc).closed) throw DE("the connection is closed", "InvalidStateError");
      if (s.stopping) throw DE("the transceiver is stopped", "InvalidStateError");
      if (s.direction !== v) { s.direction = v; needNegotiation(s.pc); sendState(s.pc); }
    }
    get currentDirection() { return st(this).current; }
    stop() {
      const s = st(this);
      if (st(s.pc).closed) throw DE("the connection is closed", "InvalidStateError");
      if (s.stopping) return;
      s.stopping = true; s.direction = "stopped";
      st(s.sender).track = null;
      sendState(s.pc);
      needNegotiation(s.pc);
    }
    setCodecPreferences() {}
  }
  tag(RTCRtpTransceiver, "RTCRtpTransceiver");
  class RTCTrackEvent extends g.Event {
    constructor(type, init) {
      super(type, init);
      init = dict(init, "eventInitDict");
      if (!(init.receiver instanceof RTCRtpReceiver) || !(init.track instanceof g.MediaStreamTrack) || !(init.transceiver instanceof RTCRtpTransceiver))
        throw new TypeError("RTCTrackEvent: receiver, track and transceiver are required");
      S.set(this, { receiver: init.receiver, track: init.track, streams: Object.freeze([...(init.streams || [])]), transceiver: init.transceiver });
    }
    get receiver() { return st(this).receiver; }
    get track() { return st(this).track; }
    get streams() { return st(this).streams; }
    get transceiver() { return st(this).transceiver; }
  }

  // ---- data channels (RFC 8831, 8832: rtcd's SCTP over the call's DTLS)
  const MAX_CHANNELS = 1024, MAX_MESSAGE = 262144, dcKey = {};
  const ushort = (v, what) => {
    const n = Number(v);
    if (!Number.isFinite(n) || n < 0 || n > 65535) throw new TypeError(what + ": an unsigned short");
    return Math.trunc(n);
  };
  const bytesOf = str => { const u = new Uint8Array(str.length); for (let i = 0; i < str.length; i++) u[i] = str.charCodeAt(i); return u; };
  class RTCDataChannel extends g.EventTarget {
    constructor(key, pc, init) {
      if (key !== dcKey) throw new TypeError("Illegal constructor");
      super();
      S.set(this, Object.assign({ on: {}, pc, state: "connecting", buffered: 0, low: 0, binaryType: "arraybuffer", openFired: false }, init));
    }
    get label() { return st(this).label; }
    get ordered() { return st(this).ordered; }
    get maxPacketLifeTime() { return st(this).maxLife; }
    get maxRetransmits() { return st(this).maxRtx; }
    get protocol() { return st(this).protocol; }
    get negotiated() { return st(this).negotiated; }
    get id() { return st(this).id; }
    get readyState() { return st(this).state; }
    get bufferedAmount() { return st(this).buffered; }
    get bufferedAmountLowThreshold() { return st(this).low; }
    set bufferedAmountLowThreshold(v) { const n = Number(v); st(this).low = Number.isFinite(n) ? Math.trunc(Math.abs(n)) % 4294967296 : 0; }
    get binaryType() { return st(this).binaryType; }
    set binaryType(v) {
      v = String(v);
      if (v !== "blob" && v !== "arraybuffer") throw DE("binaryType: blob or arraybuffer", "SyntaxError");
      st(this).binaryType = v;
    }
    get priority() { return "low"; }
    send(data) {
      const c = st(this);
      if (c.state !== "open") throw DE("the channel is not open", "InvalidStateError");
      let bin = 1, bytes;
      if (typeof data === "string") { bin = 0; bytes = data; }
      else if (data instanceof ArrayBuffer) bytes = new Uint8Array(data.slice(0));
      else if (ArrayBuffer.isView(data)) bytes = new Uint8Array(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
      else if (g.Blob && data instanceof g.Blob) {
        // (a Blob's bytes read first; its size buffered meanwhile)
        if (data.size > MAX_MESSAGE) throw new TypeError("send: the message is bigger than the channel's maxMessageSize");
        c.buffered += data.size;
        data.arrayBuffer().then(b => { c.buffered -= data.size; if (c.state === "open") this.send(b); });
        return;
      } else { bin = 0; bytes = String(data); }
      const n = bin ? bytes.length : utf8(bytes).length;
      if (n > MAX_MESSAGE) throw new TypeError("send: the message is bigger than the channel's maxMessageSize");
      const r = R("dc.send", [st(c.pc).id, c.handle, bin], [bytes])[0];
      if (r[0] < 0) throw DE("send: the message could not be queued", "OperationError");
      c.buffered = r[1];
    }
    close() {
      const c = st(this);
      if (c.state === "closing" || c.state === "closed") return;
      c.state = "closing";
      try { R("dc.close", [st(c.pc).id, c.handle]); } catch (e) {}
    }
  }
  handler(RTCDataChannel, "open", "bufferedamountlow", "error", "closing", "close", "message");
  tag(RTCDataChannel, "RTCDataChannel");
  class RTCDataChannelEvent extends g.Event {
    constructor(type, init) {
      super(type, init);
      init = dict(init, "eventInitDict");
      if (!(init.channel instanceof RTCDataChannel)) throw new TypeError("RTCDataChannelEvent: a channel is required");
      S.set(this, { channel: init.channel });
    }
    get channel() { return st(this).channel; }
  }
  tag(RTCDataChannelEvent, "RTCDataChannelEvent");
  class RTCSctpTransport extends g.EventTarget {
    constructor(key) { if (key !== dcKey) throw new TypeError("Illegal constructor"); super(); S.set(this, { on: {}, state: "connecting" }); }
    get transport() { return null; }
    get state() { return st(this).state; }
    get maxMessageSize() { return MAX_MESSAGE; }
    get maxChannels() { return st(this).state === "connected" ? MAX_CHANNELS : null; }
  }
  handler(RTCSctpTransport, "statechange");
  tag(RTCSctpTransport, "RTCSctpTransport");
  const newSctp = () => new RTCSctpTransport(dcKey);
  // (rtcd's data channel events: the handle, 4 bytes, then pc.h's data)
  const dcEvent = (pc, kind, v) => {
    const s = st(pc), h = (v.charCodeAt(0) << 24 | v.charCodeAt(1) << 16 | v.charCodeAt(2) << 8 | v.charCodeAt(3)) >>> 0, d = v.slice(4);
    const dec = x => new g.TextDecoder().decode(bytesOf(x));
    if (kind === "dc.channel") {
      const i32 = k => d.charCodeAt(k) << 24 | d.charCodeAt(k + 1) << 16 | d.charCodeAt(k + 2) << 8 | d.charCodeAt(k + 3);
      const ll = d.charCodeAt(12) << 8 | d.charCodeAt(13), rtx = i32(3), life = i32(7);
      const ch = new RTCDataChannel(dcKey, pc, { label: dec(d.slice(14, 14 + ll)), protocol: dec(d.slice(14 + ll)), ordered: !!d.charCodeAt(2),
        maxRtx: rtx < 0 ? null : rtx, maxLife: life < 0 ? null : life, negotiated: false, id: d.charCodeAt(0) << 8 | d.charCodeAt(1),
        handle: h, state: "open" });
      s.dcs.set(h, ch);
      fire(pc, new RTCDataChannelEvent("datachannel", { channel: ch }));
      return;
    }
    const ch = s.dcs.get(h);
    if (!ch) return;
    const c = st(ch);
    if (kind === "dc.open") {
      c.id = d.charCodeAt(0) << 8 | d.charCodeAt(1);
      if (c.state === "connecting") c.state = "open";
      if (c.state === "open" && !c.openFired) { c.openFired = true; fire(ch, new g.Event("open")); }
    } else if (kind === "dc.message") {
      if (c.state !== "open") return;
      const body = d.slice(1);
      const data = d.charCodeAt(0) !== 1 ? dec(body) : c.binaryType === "blob" ? new g.Blob([bytesOf(body)]) : bytesOf(body).buffer;
      fire(ch, new g.MessageEvent("message", { data }));
    } else if (kind === "dc.close") {
      if (c.state === "closed") return;
      if (c.state !== "closing") { c.state = "closing"; fire(ch, new g.Event("closing")); }
      c.state = "closed";
      c.buffered = 0;
      s.dcs.delete(h);
      fire(ch, new g.Event("close"));
    }
  };

  // ---- the connection
  const SIGNALING = ["stable", "have-local-offer", "have-remote-offer", "have-local-pranswer", "have-remote-pranswer", "closed"];
  const conns = new Set();
  let polling = 0;
  // rtcd's connection, made at first use (its remote track's ring's token too)
  const handle = pc => {
    const s = st(pc);
    if (s.id === 0) { const r = R("new")[0]; s.id = r[0]; s.token = r[1]; }
    return s.id;
  };
  // (the transceivers: the first audio one is the call's, rtcd's sound
  // both ways; the others, audio or video, negotiated without media,
  // their remote tracks silent, a video one's muted)
  const newTransceiver = (pc, kind, direction) => {
    const s = st(pc);
    const t = Object.create(RTCRtpTransceiver.prototype);
    const sender = Object.create(RTCRtpSender.prototype), receiver = Object.create(RTCRtpReceiver.prototype);
    handle(pc);
    const call = kind === "audio" && !primaryOf(pc);
    // (another audio line: its own received stream at rtcd, its ring a
    // remote track's, bound to the line's mid once known: an SFU's
    // speakers each on a line)
    let token = call ? s.token : -1, rx = 0, vx = 0;
    if (kind === "audio" && !call) { try { const r = R("ring", [s.id])[0]; rx = r[0]; token = r[1]; } catch (e) {} }
    // (a video line: its received stream at rtcd, VP8's frames into a
    // ring lent to mediad, the remote track's token; vx its number + 1)
    if (kind === "video") { try { const r = R("vring", [s.id])[0]; vx = r[0] + 1; token = r[1]; } catch (e) {} }
    S.set(sender, { pc, track: null, streams: [] });
    S.set(receiver, { pc, track: kind === "video" ? g[$remoteVideoTrack](token) : g[$remoteTrack](token) });
    S.set(t, { pc, kind, sender, receiver, direction: direction || "sendrecv", current: null, mid: null, stopping: false, call, rx, bound: null, vx });
    s.transceivers.push(t);
    return t;
  };
  // (the extra audio lines' streams bound to their mids at rtcd)
  const bindStreams = pc => {
    const s = st(pc);
    for (const t of s.transceivers) {
      const x = st(t);
      if ((!x.rx && !x.vx) || x.mid === null || x.bound === x.mid) continue;
      try { if (x.rx) R("bind", [s.id, x.rx], [x.mid]); else R("vbind", [s.id, x.vx - 1], [x.mid]); x.bound = x.mid; } catch (e) {}
    }
  };
  const primaryOf = pc => st(pc).transceivers.find(x => st(x).call && !st(x).stopping);
  const transceiverOf = pc => primaryOf(pc) || newTransceiver(pc, "audio");
  // (a transceiver's mid: its own, or the first number no other has, in
  // the transceivers' order: the same at createOffer and at
  // setLocalDescription)
  // (the m-lines' things in their order: the transceivers, the data
  // channels' line where it came; a thing's mid)
  const linesIn = pc => {
    const s = st(pc), a = s.transceivers.slice();
    if (s.dataLine) a.splice(Math.min(s.dataLine.at, a.length), 0, s.dataLine);
    return a;
  };
  const midOf = (pc, e) => e === st(pc).dataLine ? e.mid : st(e).mid;
  const midsOf = pc => {
    const es = linesIn(pc), used = new Set(es.map(e => midOf(pc, e)).filter(m => m !== null)), out = new Map();
    let k = 0;
    for (const e of es) {
      if (midOf(pc, e) !== null) { out.set(e, midOf(pc, e)); continue; }
      if (e !== st(pc).dataLine && st(e).stopping) continue;
      while (used.has(String(k))) k++;
      used.add(String(k)); out.set(e, String(k));
    }
    return out;
  };
  // (rtcd's layout of a description: "KIND MID DIRECTION" a line; an
  // offer's, the transceivers'; an answer's, the remote offer's lines in
  // their order, each one's direction the transceiver's against the
  // offer's, a line rtcd cannot carry (a data channel's) or stopped refused)
  const REVERSE = { sendrecv: "sendrecv", sendonly: "recvonly", recvonly: "sendonly", inactive: "inactive" };
  const both = (a, b) => {
    const send = /send/.test(a) && /send/.test(b), recv = /recv/.test(a) && /recv/.test(b);
    return send && recv ? "sendrecv" : send ? "sendonly" : recv ? "recvonly" : "inactive";
  };
  const layoutOf = (pc, answer) => {
    const s = st(pc);
    let lines;
    if (answer) {
      lines = (s.remoteLines || []).map(l => {
        if (l.kind === "application") return "application " + l.mid + (l.port !== 0 && /SCTP/.test(l.proto) ? " sendrecv" : " reject");
        const t = l.t;
        const dir = !t || st(t).stopping || l.port === 0 ? "reject" : both(st(t).direction, REVERSE[l.dir] || "inactive");
        return l.kind + " " + l.mid + " " + dir;
      });
    } else {
      const mids = midsOf(pc);
      lines = linesIn(pc).filter(e => mids.has(e)).map(e => e === s.dataLine ? "application " + mids.get(e) + " sendrecv"
        : st(e).kind + " " + mids.get(e) + " " + (st(e).stopping ? "reject" : st(e).direction));
    }
    const first = lines.find(l => !/ reject$/.test(l));
    s.firstMid = first ? first.split(" ")[1] : "0";
    return lines.join("\n") + "\n";
  };
  // (a description changed by the page before setLocalDescription, as
  // Meet adds its rtcp-fb lines: taken as the other browsers take it, if
  // what rtcd made stands, ICE's credentials, the fingerprint, the lines'
  // kinds and mids; rtcd's own description is the one used, the page's
  // the one shown. The Standard's InvalidModificationError otherwise)
  const sameCall = (a, b) => {
    if (a === b) return true;
    const key = sdp => {
      const l = linesOf(sdp).map(x => x.kind + " " + x.mid).join(",");
      const v = k => (sdp.match(new RegExp("^a=" + k + ":.*$", "gm")) || []).map(x => x.trim()).sort().join(" ");
      return l + "|" + v("ice-ufrag") + "|" + v("ice-pwd") + "|" + v("fingerprint");
    };
    return key(a) === key(b);
  };
  // (a description's m-lines: kind, port, mid, direction)
  const linesOf = sdp => sdp.split(/\r?\nm=/).slice(1).map((m, i) => {
    const h = /^(\S+) (\d+) (\S+)/.exec(m) || [, "", "0", ""];
    return { kind: h[1], port: +h[2], proto: h[3], mid: (/^a=mid:(\S+)/m.exec(m) || [, String(i)])[1],
             dir: (/^a=(sendrecv|sendonly|recvonly|inactive)\s*$/m.exec(m) || [, "sendrecv"])[1],
             msid: (/^a=msid:(\S+)/m.exec(m) || [, null])[1] };
  });
  // (the track's sound sent while a sender has a live track and its
  // transceiver sends; the track disabled: silence. The microphone's, or
  // a MediaStreamAudioDestinationNode's: its node writes the ring, told
  // before rtcd is, so mediad never records for it)
  const sendState = pc => {
    const s = st(pc);
    if (s.closed || !s.id) return;
    const t = primaryOf(pc);
    const tr = t && st(st(t).sender).track;
    const on = !!(tr && tr.readyState === "live" && !tr[$trk].remote && /send/.test(st(t).direction));
    const fed = on && tr[$trk].feed ? tr : null;
    if (s.fed !== fed) {
      try { if (s.fed) s.fed[$trk].feed(s.token, false); if (fed) fed[$trk].feed(s.token, true); } catch (e) {}
      s.fed = fed;
    }
    try { R("send", [s.id, on ? 1 : 0, on && !tr.enabled ? 1 : 0]); } catch (e) {}
    if (tr && !s.sinkOf.has(tr)) {
      s.sinkOf.add(tr);
      tr[$trackSinks].add({ mute: () => sendState(pc), end: () => sendState(pc) });
    }
    // (each video line whose sender has the camera's track, live and
    // enabled, and sends, once its mid is known: rtcd encodes the
    // camera's pictures for it, mediad giving them; else not)
    for (const t of s.transceivers) {
      const x = st(t);
      if (x.kind !== "video" || x.mid === null) continue;
      const vt = st(x.sender).track;
      const von = !!(vt && vt.readyState === "live" && vt.enabled && vt[$trk].camera && !x.stopping && /send/.test(x.direction));
      if (!!x.vsent !== von) { try { R("vsend", [s.id, von ? 1 : 0], [x.mid]); x.vsent = von; } catch (e) {} }
      if (vt && !s.sinkOf.has(vt)) {
        s.sinkOf.add(vt);
        vt[$trackSinks].add({ mute: () => sendState(pc), end: () => sendState(pc) });
      }
    }
  };
  // (negotiationneeded: once stable, as a task)
  const needNegotiation = pc => {
    const s = st(pc);
    if (s.closed) return;
    s.needed = true;
    if (s.signaling !== "stable" || s.neededQueued) return;
    s.neededQueued = true;
    g.setTimeout(() => {
      s.neededQueued = false;
      if (s.closed || !s.needed || s.signaling !== "stable") return;
      s.needed = false;
      fire(pc, new g.Event("negotiationneeded"));
    }, 0);
  };
  const setSignaling = (pc, v) => {
    const s = st(pc);
    if (s.signaling === v) return;
    s.signaling = v;
    fire(pc, new g.Event("signalingstatechange"));
    if (v === "stable" && s.needed) { s.needed = false; needNegotiation(pc); }
  };
  const ICE_STATES = { "new": "new", checking: "checking", connected: "connected", completed: "completed", failed: "failed",
                       disconnected: "disconnected", closed: "closed" };
  // rtcd's events, every 50 ms while a connection is open; each one its
  // own task (the Standard's "queue a task": a candidate's handler's
  // promises settled before the next one fires)
  const poll = () => {
    for (const pc of conns) {
      const s = st(pc);
      if (s.closed || !s.id || !s.described) continue;
      let ev;
      try { ev = R("events", [s.id])[1]; } catch (e) { continue; }
      for (let i = 0; i + 1 < ev.length; i += 2) s.evq.push([text(ev[i]), text(ev[i + 1])]);
      // (the data channels' bufferedAmount, while some is buffered)
      for (const ch of s.dcs.values()) {
        const c = st(ch);
        if (c.buffered <= 0 || c.handle < 0) continue;
        let n = 0;
        try { n = R("dc.buffered", [s.id, c.handle])[0][0]; } catch (e) {}
        const was = c.buffered;
        c.buffered = n;
        if (was > c.low && n <= c.low) g.setTimeout(() => fire(ch, new g.Event("bufferedamountlow")), 0);
      }
      if (s.evq.length && !s.evTask) { s.evTask = true; g.setTimeout(() => nextEvent(pc), 0); }
    }
    if (![...conns].some(pc => !st(pc).closed)) { g.clearInterval(polling); polling = 0; }
  };
  // (the events waiting, all in one task, each after the last one's
  // promises have settled (a microtask turn between them): a busy page's
  // tasks wait long, Meet's ICE "connected" came to it seconds late)
  const nextEvent = async pc => {
    const s = st(pc);
    while (s.evq.length && !s.closed) {
      oneEvent(pc, ...s.evq.shift());
      for (let k = 0; k < 8; k++) await null;     // (a handler's promise chains settled)
    }
    s.evq.length = 0;
    s.evTask = false;
  };
  const oneEvent = (pc, kind, value) => {
    const s = st(pc);
    if (kind === "icecandidate") {
      if (s.gathering === "new") { s.gathering = "gathering"; fire(pc, new g.Event("icegatheringstatechange")); }
      const c = new RTCIceCandidate({ candidate: value, sdpMid: s.firstMid || "0", sdpMLineIndex: 0 });
      s.localCands.push(value);
      fire(pc, new RTCPeerConnectionIceEvent("icecandidate", { candidate: c }));
    } else if (kind === "gathered") {
      if (s.gathering === "new") { s.gathering = "gathering"; fire(pc, new g.Event("icegatheringstatechange")); }
      s.gathering = "complete";
      fire(pc, new g.Event("icegatheringstatechange"));
      fire(pc, new RTCPeerConnectionIceEvent("icecandidate", { candidate: null }));
    } else if (kind === "iceconnectionstate") {
      const v = ICE_STATES[value] || value;
      if (s.ice !== v) { s.ice = v; fire(pc, new g.Event("iceconnectionstatechange")); }
    } else if (kind === "connectionstate") {
      if (s.conn !== value) {
        s.conn = value;
        fire(pc, new g.Event("connectionstatechange"));
        if (value === "connected") for (const t of s.transceivers) { const tr = st(st(t).receiver).track; if (tr && tr.kind === "audio") tr.dispatchEvent(new g.Event("unmute")); }
        if (s.sctp && value === "connected" && st(s.sctp).state !== "connected") { st(s.sctp).state = "connected"; fire(s.sctp, new g.Event("statechange")); }
      }
    } else if (kind === "vlive" || kind === "vdead") {
      // (a video stream's packets flowing, or none for a while: its
      // remote track unmuted, muted)
      const k = +value;
      for (const t of s.transceivers) {
        const x = st(t), tr = st(x.receiver).track;
        if (x.vx === k + 1 && tr) g[$trackMuted](tr, kind === "vdead");
      }
    } else if (kind === "error") {
      try { g.console.warn("RTCPeerConnection: " + value); } catch (e) {}
    } else if (kind.startsWith("dc.")) dcEvent(pc, kind, value);
  };
  const startPolling = () => { if (!polling) polling = g.setInterval(poll, 50); };
  // (the operations chain: one at a time, in order)
  // (ARIADNE_DEBUG: each operation's start and end on the console, its
  // connection's rtcd id)
  let debugOn = null, opSeq = 0;
  const debugging = () => {
    // (the private names resolved as webrtc.js loads: __private is gone after)
    if (debugOn === null) { const f = g[$debugging]; debugOn = typeof f === "function" && !!f(); }
    return debugOn;
  };
  const chain = (pc, f, name) => {
    const s = st(pc), dbg = debugging();
    if (s.closed) return Promise.reject(DE("the connection is closed", "InvalidStateError"));
    const n = ++opSeq;
    if (dbg) g.console.log("webrtc: pc " + s.id + " op " + n + " " + name + " queued (" + s.signaling + ")");
    const p = s.ops.then(() => {
      if (dbg) g.console.log("webrtc: pc " + s.id + " op " + n + " " + name + " runs");
      if (s.closed) throw DE("the connection is closed", "InvalidStateError");
      return f();
    });
    if (dbg) p.then(() => g.console.log("webrtc: pc " + s.id + " op " + n + " " + name + " done (" + s.signaling + ")"),
                          e => g.console.log("webrtc: pc " + s.id + " op " + n + " " + name + " failed: " + (e && e.name) + ": " + (e && e.message)));
    s.ops = p.catch(() => {});
    return p;
  };
  // (the descriptions' text: their candidates with them, as gathered; the
  // same object until a candidate is added)
  // (the candidates in the first bundled m-line, its port not 0)
  const withCandidates = (sdp, cands) => {
    if (!cands.length) return sdp;
    const parts = sdp.split(/(?=\r?\nm=)/), add = cands.map(c => "a=" + c + "\r\n").join("");
    const i = parts.findIndex((p, k) => k > 0 && !/^\r?\nm=\S+ 0 /.test(p));
    if (i < 0) return sdp + add;
    if (i === parts.length - 1) parts[i] = parts[i] + add;
    else parts[i] = parts[i] + "\r\n" + add.slice(0, -2);
    return parts.join("");
  };
  const descObject = (d, cands) => {
    if (!d) return null;
    if (!d.obj || d.objCands !== cands.length) { d.obj = new RTCSessionDescription({ type: d.type, sdp: withCandidates(d.sdp, cands) }); d.objCands = cands.length; }
    return d.obj;
  };

  // (the configuration's ICE servers, validated (4.4.1.4): RFC 7064's
  // and 7065's URLs (host, port, a TURN one's transport), a TURN server's
  // username and credential; a copy, urls a list)
  const HOST = "(?:[A-Za-z0-9\\-._~!$&'()*+,;=%]+|\\[[0-9A-Fa-f:.]+\\])";
  const STUN_URL = new RegExp("^(stuns?):" + HOST + "(?::(\\d{1,5}))?$"), TURN_URL = new RegExp("^(turns?):" + HOST + "(?::(\\d{1,5}))?(?:\\?transport=(udp|tcp))?$");
  const iceServers = list => {
    if (list === undefined) return [];
    if (list === null || typeof list !== "object" || typeof list[Symbol.iterator] !== "function") throw new TypeError("iceServers: a sequence");
    const out = [];
    for (const sv of list) {
      if (sv !== undefined && sv !== null && typeof sv !== "object") throw new TypeError("an RTCIceServer is a dictionary");
      const d = sv || {};
      if (d.urls === undefined) throw new TypeError("an RTCIceServer's urls are required");
      const urls = typeof d.urls === "string" ? [d.urls] : d.urls !== null && typeof d.urls === "object" && typeof d.urls[Symbol.iterator] === "function"
        ? [...d.urls].map(String) : [String(d.urls)];
      if (!urls.length) throw DE("an RTCIceServer without URLs", "SyntaxError");
      const user = d.username === undefined ? undefined : String(d.username), cred = d.credential === undefined ? undefined : String(d.credential);
      for (const u of urls) {
        const m = STUN_URL.exec(u) || TURN_URL.exec(u);
        if (!m || (m[2] !== undefined && +m[2] > 65535)) throw DE("not a STUN or TURN URL: " + u, "SyntaxError");
        if (m[1].startsWith("turn")) {
          if (user === undefined || cred === undefined) throw DE("a TURN server's username and credential are required", "InvalidAccessError");
          if (cred === "") throw DE("a TURN server's credential is empty", "InvalidAccessError");
          if (utf8(user).length > 509) throw DE("a TURN server's username is longer than 509 bytes", "InvalidAccessError");
        }
      }
      const o = { urls };
      if (user !== undefined) o.username = user;
      if (cred !== undefined) o.credential = cred;
      out.push(o);
    }
    return out;
  };

  class RTCPeerConnection extends g.EventTarget {
    constructor(configuration) {
      super();
      configuration = dict(configuration, "configuration");
      const servers = iceServers(configuration.iceServers);
      const pol = configuration.iceTransportPolicy === undefined ? "all" : String(configuration.iceTransportPolicy);
      if (!["all", "relay"].includes(pol)) throw new TypeError("iceTransportPolicy: all or relay");
      const bundle = configuration.bundlePolicy === undefined ? "balanced" : String(configuration.bundlePolicy);
      if (!["balanced", "max-compat", "max-bundle"].includes(bundle)) throw new TypeError("bundlePolicy: balanced, max-compat or max-bundle");
      if (configuration.rtcpMuxPolicy !== undefined && String(configuration.rtcpMuxPolicy) !== "require") throw new TypeError("rtcpMuxPolicy: require");
      S.set(this, { on: {}, id: 0, token: 0, closed: false, signaling: "stable", gathering: "new", ice: "new", conn: "new",
                    local: null, remote: null, pendingLocal: null, pendingRemote: null, transceivers: [], ops: Promise.resolve(),
                    needed: false, neededQueued: false, dcs: new Map(), dataLine: null, sctp: null, described: false, evq: [], evTask: false, localCands: [], sinkOf: new Set(), lastOffer: null, lastAnswer: null,
                    config: { iceServers: servers, iceTransportPolicy: pol, bundlePolicy: bundle, rtcpMuxPolicy: "require", iceCandidatePoolSize: 0,
                              certificates: [] } });
      conns.add(this);
      // (a call open: the page busy, not one to discard when memory is short)
      if (conns.size === 1 && g[$rtcLive]) g[$rtcLive](true);
    }
    get signalingState() { return st(this).signaling; }
    get iceGatheringState() { return st(this).gathering; }
    get iceConnectionState() { return st(this).ice; }
    get connectionState() { return st(this).conn; }
    get canTrickleIceCandidates() { return st(this).remote || st(this).pendingRemote ? true : null; }
    get localDescription() { const s = st(this); return descObject(s.pendingLocal || s.local, s.localCands); }
    get currentLocalDescription() { const s = st(this); return descObject(s.local, s.localCands); }
    get pendingLocalDescription() { const s = st(this); return descObject(s.pendingLocal, s.localCands); }
    get remoteDescription() { const s = st(this); return descObject(s.pendingRemote || s.remote, []); }
    get currentRemoteDescription() { return descObject(st(this).remote, []); }
    get pendingRemoteDescription() { return descObject(st(this).pendingRemote, []); }
    getConfiguration() {
      const c = st(this).config;
      return Object.assign({}, c, { iceServers: c.iceServers.map(x => Object.assign({}, x, { urls: x.urls.slice() })), certificates: c.certificates.slice() });
    }
    setConfiguration(c) {
      if (st(this).closed) throw DE("the connection is closed", "InvalidStateError");
      c = dict(c, "configuration");
      const cf = st(this).config;
      if (c.bundlePolicy !== undefined && String(c.bundlePolicy) !== cf.bundlePolicy) throw DE("bundlePolicy cannot change", "InvalidModificationError");
      if (c.rtcpMuxPolicy !== undefined && String(c.rtcpMuxPolicy) !== "require") throw new TypeError("rtcpMuxPolicy: require");
      if (c.iceTransportPolicy !== undefined) {
        const pol = String(c.iceTransportPolicy);
        if (!["all", "relay"].includes(pol)) throw new TypeError("iceTransportPolicy: all or relay");
        cf.iceTransportPolicy = pol;
      }
      cf.iceServers = iceServers(c.iceServers);
    }
    createOffer() {
      return chain(this, () => {
        const s = st(this);
        if (!s.transceivers.length) transceiverOf(this);          // (an offer without a transceiver: the call's audio)
        const sdp = text(R("offer", [handle(this)], [layoutOf(this, false)])[1][0]);
        s.lastOffer = sdp;
        return { type: "offer", sdp };
      }, "createOffer");
    }
    createAnswer() {
      return chain(this, () => {
        const s = st(this);
        if (s.signaling !== "have-remote-offer" && s.signaling !== "have-local-pranswer")
          throw DE("createAnswer without a remote offer", "InvalidStateError");
        const sdp = text(R("answer", [handle(this)], [layoutOf(this, true)])[1][0]);
        s.lastAnswer = sdp;
        return { type: "answer", sdp };
      }, "createAnswer");
    }
    setLocalDescription(desc) {
      return chain(this, () => {
        const s = st(this);
        let type = desc && desc.type !== undefined ? String(desc.type) : "";
        let sdp = desc && desc.sdp !== undefined ? String(desc.sdp) : "";
        if (!type) type = s.signaling === "have-remote-offer" || s.signaling === "have-local-pranswer" ? "answer" : "offer";
        if (type === "rollback") {
          if (s.signaling !== "have-local-offer") throw DE("nothing to roll back", "InvalidStateError");
          s.pendingLocal = null;
          setSignaling(this, "stable");
          return;
        }
        if (!sdp) {
          if (type === "offer" && !s.transceivers.length) transceiverOf(this);
          sdp = text(R(type === "offer" ? "offer" : "answer", [handle(this)], [layoutOf(this, type !== "offer")])[1][0]);
        } else if (type === "offer" && s.lastOffer !== null && !sameCall(sdp, s.lastOffer))
          throw DE("the offer is not the last createOffer gave", "InvalidModificationError");
        else if (type === "answer" && s.lastAnswer !== null && !sameCall(sdp, s.lastAnswer))
          throw DE("the answer is not the last createAnswer gave", "InvalidModificationError");
        if (type === "offer") {
          if (s.signaling !== "stable" && s.signaling !== "have-local-offer") throw DE("an offer in state " + s.signaling, "InvalidStateError");
          s.pendingLocal = { type, sdp };
          setTransceiversMid(this);
          setSignaling(this, "have-local-offer");
        } else if (type === "answer" || type === "pranswer") {
          if (s.signaling !== "have-remote-offer" && s.signaling !== "have-local-pranswer") throw DE("an answer in state " + s.signaling, "InvalidStateError");
          if (type === "answer") {
            s.local = { type, sdp }; s.remote = s.pendingRemote; s.pendingLocal = s.pendingRemote = null;
            for (const t of s.transceivers) st(t).current = st(t).direction;
            setSignaling(this, "stable");
          } else { s.pendingLocal = { type, sdp }; setSignaling(this, "have-local-pranswer"); }
        } else throw new TypeError("setLocalDescription: offer, answer, pranswer or rollback");
        bindStreams(this);
        // (ICE's candidates: from now on, host ones after the permission)
        if (!s.described) {
          s.described = true;
          R("gather", [handle(this), g[$micGranted]() ? 1 : 0]);
          startPolling();
        }
        sendState(this);
      }, "setLocalDescription");
    }
    setRemoteDescription(desc) {
      return chain(this, () => {
        const s = st(this);
        if (!desc || typeof desc !== "object") throw new TypeError("setRemoteDescription: a description");
        const type = String(desc.type), sdp = desc.sdp === undefined ? "" : String(desc.sdp);
        if (type === "rollback") {
          if (s.signaling !== "have-remote-offer") throw DE("nothing to roll back", "InvalidStateError");
          s.pendingRemote = null;
          setSignaling(this, "stable");
          return;
        }
        if (!SDP_TYPES.includes(type)) throw new TypeError("setRemoteDescription: offer, answer, pranswer or rollback");
        if (type === "offer" && s.signaling !== "stable" && s.signaling !== "have-remote-offer") throw DE("an offer in state " + s.signaling, "InvalidStateError");
        if ((type === "answer" || type === "pranswer") && s.signaling !== "have-local-offer" && s.signaling !== "have-remote-pranswer")
          throw DE("an answer in state " + s.signaling, "InvalidStateError");
        // (rtcpMuxPolicy "require": every media section muxes RTCP)
        const sections = sdp.split(/\r?\nm=/).slice(1);
        if (sections.some(m => !/^(application|[^ ]+ 0 )/.test(m) && !/^a=rtcp-mux\s*$/m.test(m)))
          throw DE("a media section without rtcp-mux (rtcpMuxPolicy require)", "InvalidAccessError");
        try { R("remote", [handle(this), type === "offer" ? 1 : 0], [sdp]); }
        catch (e) { throw DE(String(e && e.message || e), "OperationError"); }
        // (each audio or video line its transceiver: the one of its mid; an
        // offer's, else one of its kind without a mid (the call's first for
        // audio), else a new one, recvonly (JSEP 5.10))
        const lines = linesOf(sdp);
        lines.forEach((l, i) => {
          // (a data channels' line: ours, at its place among the lines)
          if (l.kind !== "application" || l.port === 0 || type !== "offer") return;
          if (!s.dataLine) s.dataLine = { mid: l.mid, at: lines.slice(0, i).filter(x => x.kind === "audio" || x.kind === "video").length };
          else if (s.dataLine.mid === null) s.dataLine.mid = l.mid;
        });
        if (lines.some(l => l.kind === "application" && l.port !== 0) && !s.sctp) s.sctp = newSctp();
        for (const l of lines) {
          if (l.kind !== "audio" && l.kind !== "video") continue;
          l.t = s.transceivers.find(x => st(x).mid === l.mid) || null;
          if (!l.t && type === "offer" && l.port !== 0) {
            const free = x => st(x).kind === l.kind && st(x).mid === null && !st(x).stopping;
            l.t = (l.kind === "audio" && primaryOf(this) && free(primaryOf(this)) ? primaryOf(this) : s.transceivers.find(free))
              || newTransceiver(this, l.kind, "recvonly");
            st(l.t).mid = l.mid;
          }
        }
        if (type === "offer") {
          s.pendingRemote = { type, sdp };
          s.remoteLines = lines;
          setSignaling(this, "have-remote-offer");
        } else if (type === "answer") {
          s.remote = { type, sdp }; s.local = s.pendingLocal; s.pendingLocal = s.pendingRemote = null;
          for (const x of s.transceivers) st(x).current = st(x).direction;
          setSignaling(this, "stable");
        } else { s.pendingRemote = { type, sdp }; setSignaling(this, "have-remote-pranswer"); }
        bindStreams(this);
        // (each remote track, once: its event; the stream its line's msid
        // names, one for the lines naming the same)
        const streams = new Map();
        for (const l of lines) {
          const t = l.t;
          if (!t || l.port === 0 || st(t).fired || !/send/.test(l.dir)) continue;
          st(t).fired = true;
          const track = st(st(t).receiver).track;
          let stream = l.msid && l.msid !== "-" ? streams.get(l.msid) : null;
          if (!stream) {
            stream = new g.MediaStream([track]);
            if (l.msid && l.msid !== "-") { Object.defineProperty(stream, "id", { configurable: true, value: l.msid }); streams.set(l.msid, stream); }
          } else stream.addTrack(track);
          fire(this, new RTCTrackEvent("track", { receiver: st(t).receiver, track, streams: [stream], transceiver: t }));
        }
      }, "setRemoteDescription");
    }
    addIceCandidate(c) {
      return chain(this, () => {
        const s = st(this);
        if (!s.remote && !s.pendingRemote) throw DE("addIceCandidate before a remote description", "InvalidStateError");
        const line = c === undefined || c === null ? "" : typeof c.candidate === "string" ? c.candidate : "";
        if (c && c.candidate !== undefined && c.sdpMid == null && c.sdpMLineIndex == null && line)
          throw new TypeError("addIceCandidate: sdpMid or sdpMLineIndex is required");
        try { R("candidate", [handle(this)], [line]); }
        catch (e) { throw DE(String(e && e.message || e), "OperationError"); }
      }, "addIceCandidate");
    }
    restartIce() { needNegotiation(this); }
    addTrack(track, ...streams) {
      const s = st(this);
      if (s.closed) throw DE("the connection is closed", "InvalidStateError");
      if (!(track instanceof g.MediaStreamTrack)) throw new TypeError("addTrack: not a MediaStreamTrack");
      if (track.kind === "video" && !track[$trk].camera) throw DE("only the camera's video is sent", "NotSupportedError");
      for (const t of s.transceivers) if (st(st(t).sender).track === track) throw DE("the track has a sender already", "InvalidAccessError");
      if (track.kind === "video") {
        // (a video transceiver never used to send, else a new one)
        let t = s.transceivers.find(x => st(x).kind === "video" && !st(x).stopping && !st(st(x).sender).track && !st(x).usedToSend);
        if (!t) t = newTransceiver(this, "video", "sendrecv");
        const sender = st(t).sender;
        st(sender).track = track; st(sender).streams = streams; st(t).usedToSend = true;
        if (st(t).direction === "recvonly") st(t).direction = "sendrecv";
        if (st(t).direction === "inactive") st(t).direction = "sendonly";
        needNegotiation(this);
        sendState(this);
        return sender;
      }
      const t = transceiverOf(this), sender = st(t).sender;
      if (st(sender).track) throw DE("one audio track a connection", "NotSupportedError");
      st(sender).track = track; st(sender).streams = streams;
      if (st(t).direction === "recvonly") st(t).direction = "sendrecv";
      if (st(t).direction === "inactive") st(t).direction = "sendonly";
      needNegotiation(this);
      sendState(this);
      return sender;
    }
    removeTrack(sender) {
      const s = st(this);
      if (!(sender instanceof RTCRtpSender)) throw new TypeError("removeTrack: not an RTCRtpSender");
      if (s.closed) throw DE("the connection is closed", "InvalidStateError");
      const t = s.transceivers.find(x => st(x).sender === sender);
      if (!t) throw DE("not this connection's sender", "InvalidAccessError");
      if (!st(sender).track) return;
      st(sender).track = null;
      st(t).direction = st(t).direction === "sendrecv" ? "recvonly" : st(t).direction === "sendonly" ? "inactive" : st(t).direction;
      needNegotiation(this);
      sendState(this);
    }
    addTransceiver(trackOrKind, init) {
      const s = st(this);
      if (s.closed) throw DE("the connection is closed", "InvalidStateError");
      init = dict(init, "init");
      const kind = trackOrKind instanceof g.MediaStreamTrack ? trackOrKind.kind : String(trackOrKind);
      if (kind !== "audio" && kind !== "video") throw new TypeError("addTransceiver: audio or video");
      const dir = init.direction === undefined ? "sendrecv" : String(init.direction);
      if (!DIRECTIONS.includes(dir) || dir === "stopped") throw new TypeError("direction: sendrecv, sendonly, recvonly or inactive");
      const track = trackOrKind instanceof g.MediaStreamTrack ? trackOrKind : null;
      if (track && kind === "video" && !track[$trk].camera) throw DE("only the camera's video is sent", "NotSupportedError");
      // (the call's sound: the first audio transceiver's; another's track not sent)
      if (track && kind === "audio" && primaryOf(this)) throw DE("one audio track a connection", "NotSupportedError");
      const t = newTransceiver(this, kind, dir);
      if (track) { st(st(t).sender).track = track; st(st(t).sender).streams = init.streams || []; st(t).usedToSend = true; }
      needNegotiation(this);
      sendState(this);
      return t;
    }
    getSenders() { return st(this).transceivers.map(t => st(t).sender); }
    getReceivers() { return st(this).transceivers.map(t => st(t).receiver); }
    getTransceivers() { return st(this).transceivers.slice(); }
    get sctp() { return st(this).sctp; }
    // (a data channel: rtcd's, its handle; the first one a data channels'
    // line in the next offer)
    createDataChannel(label, init) {
      const s = st(this);
      if (s.closed) throw DE("the connection is closed", "InvalidStateError");
      init = dict(init, "dataChannelDict");
      label = String(label);
      const protocol = init.protocol === undefined ? "" : String(init.protocol);
      if (utf8(label).length > 65535) throw new TypeError("createDataChannel: the label is longer than 65,535 bytes");
      if (utf8(protocol).length > 65535) throw new TypeError("createDataChannel: the protocol is longer than 65,535 bytes");
      const ordered = init.ordered === undefined ? true : !!init.ordered;
      const maxRtx = init.maxRetransmits == null ? null : ushort(init.maxRetransmits, "maxRetransmits");
      const maxLife = init.maxPacketLifeTime == null ? null : ushort(init.maxPacketLifeTime, "maxPacketLifeTime");
      if (maxRtx !== null && maxLife !== null) throw new TypeError("createDataChannel: maxPacketLifeTime and maxRetransmits, one at most");
      const negotiated = !!init.negotiated;
      const id = init.id == null ? null : ushort(init.id, "id");
      if (negotiated && id === null) throw new TypeError("createDataChannel: a negotiated channel needs its id");
      if (id !== null && id > 65534) throw new TypeError("createDataChannel: id at most 65534");
      if (id !== null && id >= MAX_CHANNELS) throw DE("createDataChannel: id at most " + (MAX_CHANNELS - 1) + " here", "OperationError");
      if (utf8(label).length > 255 || utf8(protocol).length > 255) throw DE("createDataChannel: label and protocol at most 255 bytes here", "OperationError");
      const h = R("dc.open", [handle(this), id === null ? -1 : id, ordered ? 1 : 0, maxRtx === null ? -1 : maxRtx, maxLife === null ? -1 : maxLife, negotiated ? 1 : 0],
                  [label, protocol])[0][0];
      if (h < 0) throw DE("createDataChannel: the id is taken", "OperationError");
      const ch = new RTCDataChannel(dcKey, this, { label, protocol, ordered, maxRtx, maxLife, negotiated, id, handle: h });
      s.dcs.set(h, ch);
      if (!s.dataLine) { s.dataLine = { mid: null, at: s.transceivers.length }; needNegotiation(this); }
      if (!s.sctp) s.sctp = newSctp();
      startPolling();
      return ch;
    }
    // (webrtc-stats: the transport, its selected candidate pair and their
    // candidates, from rtcd's counts: call pages read their state there,
    // Meet its "transport writable"; the RTP streams; the codecs)
    getStats() {
      const s = st(this);
      const m = new Map();
      const now = g.performance.now() + g.performance.timeOrigin;
      if (s.id && !s.closed) {
        let n = [];
        try { n = R("stats", [s.id])[0]; } catch (e) {}
        const v = k => n[k] || 0;
        const ip = x => [x >>> 24, x >>> 16 & 255, x >>> 8 & 255, x & 255].join(".");
        const TYPES = ["host", "prflx", "srflx", "relay"];
        const selected = v(17) > 0;
        m.set("OT", { id: "OT", type: "outbound-rtp", timestamp: now, kind: "audio", mid: "0", transportId: "T", codecId: "CO",
                      packetsSent: v(0) });
        m.set("IT", { id: "IT", type: "inbound-rtp", timestamp: now, kind: "audio", mid: "0", transportId: "T", codecId: "CI",
                      packetsReceived: v(1), packetsLost: v(2), concealmentEvents: v(3) });
        m.set("CO", { id: "CO", type: "codec", timestamp: now, transportId: "T", payloadType: 111, mimeType: "audio/opus", clockRate: 48000,
                      channels: 2, sdpFmtpLine: "minptime=10;useinbandfec=1" });
        m.set("CI", Object.assign({}, m.get("CO"), { id: "CI" }));
        // (each received video stream: rtcd's counts, mediad's pictures
        // dropped for a full ring among the frames received)
        for (const tr of s.transceivers) {
          const x = st(tr);
          if (!x.vx || x.mid === null) continue;
          let w = [];
          try { w = R("vstats", [s.id, x.vx - 1])[0]; } catch (e) { continue; }
          const u = k => w[k] || 0;
          if (!u(1)) continue;
          const id = "IV" + x.mid;
          m.set(id, { id, type: "inbound-rtp", timestamp: now, kind: "video", mid: x.mid, ssrc: u(0), transportId: "T", codecId: "CV",
                      trackIdentifier: st(x.receiver).track ? st(x.receiver).track.id : "",
                      packetsReceived: u(1), bytesReceived: u(2), framesReceived: u(3), framesDecoded: Math.max(0, u(3) - u(11)),
                      keyFramesDecoded: u(4), framesDropped: u(11), packetsLost: u(12), nackCount: u(6), pliCount: u(7), firCount: u(8),
                      frameWidth: u(9), frameHeight: u(10) });
          if (!m.has("CV")) m.set("CV", { id: "CV", type: "codec", timestamp: now, transportId: "T", payloadType: 96, mimeType: "video/VP8", clockRate: 90000 });
        }
        // (each video line sending the camera: rtcd's counts)
        for (const tr of s.transceivers) {
          const x = st(tr);
          if (x.kind !== "video" || x.mid === null || !x.vsent) continue;
          let w = [];
          try { w = R("vtstats", [s.id], [x.mid])[0]; } catch (e) { continue; }
          const u = k => w[k] || 0;
          const id = "OV" + x.mid;
          m.set(id, { id, type: "outbound-rtp", timestamp: now, kind: "video", mid: x.mid, ssrc: u(0), transportId: "T", codecId: "CV",
                      packetsSent: u(1), bytesSent: u(2), framesEncoded: u(3), framesSent: u(3), keyFramesEncoded: u(4),
                      nackCount: u(5), pliCount: u(6), firCount: u(7), retransmittedPacketsSent: u(8),
                      frameWidth: u(9), frameHeight: u(10), framesPerSecond: 15, encoderImplementation: "libvpx" });
          if (!m.has("CV")) m.set("CV", { id: "CV", type: "codec", timestamp: now, transportId: "T", payloadType: 96, mimeType: "video/VP8", clockRate: 90000 });
        }
        const srtp = { 1: "AES_CM_128_HMAC_SHA1_80", 7: "AEAD_AES_128_GCM", 8: "AEAD_AES_256_GCM" }[v(24)];
        const t = { id: "T", type: "transport", timestamp: now, dtlsState: v(4) ? "connected" : "new", iceState: s.ice,
                    iceRole: "controlling", packetsSent: v(12), packetsReceived: v(13), bytesSent: v(10), bytesReceived: v(11),
                    selectedCandidatePairChanges: selected ? 1 : 0 };
        if (srtp) t.srtpCipher = srtp;
        if (v(25)) t.dtlsRole = v(25) === 2 ? "server" : "client";
        if (v(4)) t.tlsVersion = "FEFD";
        if (selected) t.selectedCandidatePairId = "CP";
        m.set("T", t);
        if (v(5) || selected) {
          // (the local candidate as the page was told it: its mDNS name, or its address)
          const lc = s.localCands.find(c => c.split(" ")[5] === String(v(19))) || s.localCands[0] || "";
          m.set("CL", { id: "CL", type: "local-candidate", timestamp: now, transportId: "T", address: lc.split(" ")[4] || null,
                        port: v(19), protocol: "udp", candidateType: TYPES[v(20)] || "host", priority: +(lc.split(" ")[3] || 0) });
          m.set("CR", { id: "CR", type: "remote-candidate", timestamp: now, transportId: "T", address: selected ? ip(v(21)) : null,
                        port: v(22), protocol: "udp", candidateType: TYPES[v(23)] || "host" });
          m.set("CP", { id: "CP", type: "candidate-pair", timestamp: now, transportId: "T", localCandidateId: "CL", remoteCandidateId: "CR",
                        state: selected ? "succeeded" : "in-progress", nominated: selected, writable: v(6) > 0,
                        requestsSent: v(5) - v(7), responsesReceived: v(6), requestsReceived: v(8), responsesSent: v(9),
                        consentRequestsSent: v(7), bytesSent: v(10), bytesReceived: v(11), packetsSent: v(12), packetsReceived: v(13),
                        totalRoundTripTime: v(14), currentRoundTripTime: v(15) });
        }
      }
      m.set("P", { id: "P", type: "peer-connection", timestamp: now, dataChannelsOpened: s.dcs.size, dataChannelsClosed: 0 });
      return Promise.resolve(new RTCStatsReport(m));
    }
    close() {
      const s = st(this);
      if (s.closed) return;
      s.closed = true;
      s.signaling = "closed";
      for (const t of s.transceivers) { st(t).stopping = true; st(t).direction = "stopped"; st(t).current = "stopped"; const tr = st(st(t).receiver).track; if (tr) tr.stop(); }
      s.ice = "closed"; s.conn = "closed";
      // (its data channels closed, without events: the Standard's)
      for (const ch of s.dcs.values()) { st(ch).state = "closed"; st(ch).buffered = 0; }
      s.dcs.clear();
      if (s.sctp) st(s.sctp).state = "closed";
      if (s.id) { try { R("close", [s.id]); } catch (e) {} }
      conns.delete(this);
      if (conns.size === 0 && g[$rtcLive]) g[$rtcLive](false);
    }
    // (the algorithms WebRTC asks for: ECDSA P-256, RSASSA-PKCS1-v1_5 with
    // SHA-256; expires: at most a year, 30 days by default. rtcd makes a
    // connection's own still, an ECDSA P-256 one)
    static generateCertificate(alg) {
      try {
        const a = typeof alg === "string" ? { name: alg } : dict(alg, "keygenAlgorithm");
        const name = String(a.name === undefined ? "" : a.name).toUpperCase();
        const hash = a.hash === undefined ? "" : String(typeof a.hash === "object" && a.hash ? a.hash.name : a.hash).toUpperCase();
        const ok = name === "ECDSA" ? String(a.namedCurve) === "P-256"
          : name === "RSASSA-PKCS1-V1_5" ? hash === "SHA-256" && [1024, 2048, 3072, 4096].includes(+a.modulusLength) : false;
        if (!ok) throw DE("generateCertificate: ECDSA P-256 or RSASSA-PKCS1-v1_5 with SHA-256", "NotSupportedError");
        let life = 30 * 86400e3;
        if (a.expires !== undefined) {
          const e = Number(a.expires);
          if (!isFinite(e) || e < 0) throw new TypeError("generateCertificate: expires, milliseconds");
          life = Math.min(Math.trunc(e), 365 * 86400e3);
        }
        const c = Object.create(RTCCertificate.prototype);
        S.set(c, { expires: Date.now() + life, alg: name });
        return Promise.resolve(c);
      } catch (e) { return Promise.reject(e); }
    }
  }
  handler(RTCPeerConnection, "negotiationneeded", "icecandidate", "icecandidateerror", "signalingstatechange", "iceconnectionstatechange",
          "icegatheringstatechange", "connectionstatechange", "track", "datachannel");
  tag(RTCPeerConnection, "RTCPeerConnection");
  const setTransceiversMid = pc => { for (const [e, m] of midsOf(pc)) { if (e === st(pc).dataLine) e.mid = m; else st(e).mid = m; } };
  class RTCCertificate {
    constructor() { throw new TypeError("Illegal constructor"); }
    get expires() { return st(this).expires; }
    getFingerprints() { return []; }
  }
  tag(RTCCertificate, "RTCCertificate");
  class RTCStatsReport {
    constructor(m) { if (!(m instanceof Map)) throw new TypeError("Illegal constructor"); S.set(this, m); }
    get size() { return st(this).size; }
    get(k) { return st(this).get(k); }
    has(k) { return st(this).has(k); }
    keys() { return st(this).keys(); }
    values() { return st(this).values(); }
    entries() { return st(this).entries(); }
    forEach(f, t) { st(this).forEach((v, k) => f.call(t, v, k, this)); }
    [Symbol.iterator]() { return st(this).entries(); }
  }
  tag(RTCStatsReport, "RTCStatsReport");
  tag(RTCError, "RTCError"); tag(RTCErrorEvent, "RTCErrorEvent"); tag(RTCTrackEvent, "RTCTrackEvent");
  tag(RTCPeerConnectionIceEvent, "RTCPeerConnectionIceEvent"); tag(RTCPeerConnectionIceErrorEvent, "RTCPeerConnectionIceErrorEvent");
  for (const [n, C] of Object.entries({ RTCPeerConnection, RTCSessionDescription, RTCIceCandidate, RTCPeerConnectionIceEvent,
      RTCPeerConnectionIceErrorEvent, RTCRtpSender, RTCRtpReceiver, RTCRtpTransceiver, RTCTrackEvent, RTCCertificate, RTCStatsReport,
      RTCError, RTCErrorEvent, RTCDataChannel, RTCDataChannelEvent, RTCSctpTransport })) {
    Object.defineProperty(g, n, { configurable: true, writable: true, value: C });
    // (WebIDL: operations and attributes enumerable on the prototype)
    for (const k of Object.getOwnPropertyNames(C.prototype)) {
      if (k === "constructor") continue;
      const d = Object.getOwnPropertyDescriptor(C.prototype, k);
      if (d.configurable && !d.enumerable) { d.enumerable = true; Object.defineProperty(C.prototype, k, d); }
    }
  }
})();
|js}
