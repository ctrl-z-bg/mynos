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
    $remoteVideoTrack = g.__private("__remoteVideoTrack");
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
      if (t && t.kind !== "audio") return Promise.reject(new TypeError("replaceTrack: an audio track"));
      if (st(s.pc).closed) return Promise.reject(DE("the connection is closed", "InvalidStateError"));
      s.track = t;
      sendState(s.pc);
      return Promise.resolve();
    }
    getParameters() { return { transactionId: "", encodings: [{ active: true }], headerExtensions: [], rtcp: { cname: "", reducedSize: true },
                               codecs: [{ payloadType: 111, mimeType: "audio/opus", clockRate: 48000, channels: 2, sdpFmtpLine: "minptime=10;useinbandfec=1" }] }; }
    setParameters() { return Promise.resolve(); }
    setStreams(...streams) { st(this).streams = streams; }
    getStats() { return st(this).pc.getStats(); }
    static getCapabilities(kind) {
      if (kind !== "audio") return null;                // (no video sent: no camera, no encoder)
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
    S.set(sender, { pc, track: null, streams: [] });
    S.set(receiver, { pc, track: kind === "video" ? g[$remoteVideoTrack]() : g[$remoteTrack](call ? s.token : -1) });
    S.set(t, { pc, kind, sender, receiver, direction: direction || "sendrecv", current: null, mid: null, stopping: false, call });
    s.transceivers.push(t);
    return t;
  };
  const primaryOf = pc => st(pc).transceivers.find(x => st(x).call && !st(x).stopping);
  const transceiverOf = pc => primaryOf(pc) || newTransceiver(pc, "audio");
  // (a transceiver's mid: its own, or the first number no other has, in
  // the transceivers' order: the same at createOffer and at
  // setLocalDescription)
  const midsOf = pc => {
    const ts = st(pc).transceivers, used = new Set(ts.map(t => st(t).mid).filter(m => m !== null)), out = new Map();
    let k = 0;
    for (const t of ts) {
      if (st(t).mid !== null) { out.set(t, st(t).mid); continue; }
      if (st(t).stopping) continue;
      while (used.has(String(k))) k++;
      used.add(String(k)); out.set(t, String(k));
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
        const t = l.t;
        const dir = !t || st(t).stopping || l.port === 0 ? "reject" : both(st(t).direction, REVERSE[l.dir] || "inactive");
        return l.kind + " " + l.mid + " " + dir;
      });
    } else {
      const mids = midsOf(pc);
      lines = s.transceivers.filter(t => mids.has(t)).map(t => st(t).kind + " " + mids.get(t) + " " + (st(t).stopping ? "reject" : st(t).direction));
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
    const h = /^(\S+) (\d+)/.exec(m) || [, "", "0"];
    return { kind: h[1], port: +h[2], mid: (/^a=mid:(\S+)/m.exec(m) || [, String(i)])[1],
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
      if (s.evq.length && !s.evTask) { s.evTask = true; g.setTimeout(() => nextEvent(pc), 0); }
    }
    if (![...conns].some(pc => !st(pc).closed)) { g.clearInterval(polling); polling = 0; }
  };
  const nextEvent = pc => {
    const s = st(pc);
    s.evTask = false;
    if (s.closed || !s.evq.length) { s.evq.length = 0; return; }
    const [kind, value] = s.evq.shift();
    if (s.evq.length) { s.evTask = true; g.setTimeout(() => nextEvent(pc), 0); }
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
        if (value === "connected") for (const t of s.transceivers) { const tr = st(st(t).receiver).track; if (tr) tr.dispatchEvent(new g.Event("unmute")); }
      }
    } else if (kind === "error") {
      try { g.console.warn("RTCPeerConnection: " + value); } catch (e) {}
    }
  };
  const startPolling = () => { if (!polling) polling = g.setInterval(poll, 50); };
  // (the operations chain: one at a time, in order)
  const chain = (pc, f) => {
    const s = st(pc);
    if (s.closed) return Promise.reject(DE("the connection is closed", "InvalidStateError"));
    const p = s.ops.then(() => { if (s.closed) throw DE("the connection is closed", "InvalidStateError"); return f(); });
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
                    needed: false, neededQueued: false, described: false, evq: [], evTask: false, localCands: [], sinkOf: new Set(), lastOffer: null, lastAnswer: null,
                    config: { iceServers: servers, iceTransportPolicy: pol, bundlePolicy: bundle, rtcpMuxPolicy: "require", iceCandidatePoolSize: 0,
                              certificates: [] } });
      conns.add(this);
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
      });
    }
    createAnswer() {
      return chain(this, () => {
        const s = st(this);
        if (s.signaling !== "have-remote-offer" && s.signaling !== "have-local-pranswer")
          throw DE("createAnswer without a remote offer", "InvalidStateError");
        const sdp = text(R("answer", [handle(this)], [layoutOf(this, true)])[1][0]);
        s.lastAnswer = sdp;
        return { type: "answer", sdp };
      });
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
        // (ICE's candidates: from now on, host ones after the permission)
        if (!s.described) {
          s.described = true;
          R("gather", [handle(this), g[$micGranted]() ? 1 : 0]);
          startPolling();
        }
        sendState(this);
      });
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
      });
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
      });
    }
    restartIce() { needNegotiation(this); }
    addTrack(track, ...streams) {
      const s = st(this);
      if (s.closed) throw DE("the connection is closed", "InvalidStateError");
      if (!(track instanceof g.MediaStreamTrack)) throw new TypeError("addTrack: not a MediaStreamTrack");
      if (track.kind !== "audio") throw DE("no video sent (no camera, no encoder)", "NotSupportedError");
      for (const t of s.transceivers) if (st(st(t).sender).track === track) throw DE("the track has a sender already", "InvalidAccessError");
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
      if (track && kind === "video") throw DE("no video sent (no camera, no encoder)", "NotSupportedError");
      // (the call's sound: the first audio transceiver's; another's track not sent)
      if (track && primaryOf(this)) throw DE("one audio track a connection", "NotSupportedError");
      const t = newTransceiver(this, kind, dir);
      if (track) { st(st(t).sender).track = track; st(st(t).sender).streams = init.streams || []; }
      needNegotiation(this);
      sendState(this);
      return t;
    }
    getSenders() { return st(this).transceivers.map(t => st(t).sender); }
    getReceivers() { return st(this).transceivers.map(t => st(t).receiver); }
    getTransceivers() { return st(this).transceivers.slice(); }
    createDataChannel() { throw DE("data channels: not yet", "NotSupportedError"); }
    getStats() {
      const s = st(this);
      const m = new Map();
      const now = g.performance.now() + g.performance.timeOrigin;
      if (s.id && !s.closed) {
        let n = [0, 0, 0, 0, 0];
        try { n = R("stats", [s.id])[0]; } catch (e) {}
        m.set("OT", { id: "OT", type: "outbound-rtp", timestamp: now, kind: "audio", mid: "0", packetsSent: n[0] });
        m.set("IT", { id: "IT", type: "inbound-rtp", timestamp: now, kind: "audio", mid: "0", packetsReceived: n[1], packetsLost: n[2],
                      concealmentEvents: n[3] });
        m.set("T", { id: "T", type: "transport", timestamp: now, dtlsState: n[4] ? "connected" : "new", iceState: s.ice });
      }
      m.set("P", { id: "P", type: "peer-connection", timestamp: now, dataChannelsOpened: 0, dataChannelsClosed: 0 });
      return Promise.resolve(new RTCStatsReport(m));
    }
    close() {
      const s = st(this);
      if (s.closed) return;
      s.closed = true;
      s.signaling = "closed";
      for (const t of s.transceivers) { st(t).stopping = true; st(t).direction = "stopped"; st(t).current = "stopped"; const tr = st(st(t).receiver).track; if (tr) tr.stop(); }
      s.ice = "closed"; s.conn = "closed";
      if (s.id) { try { R("close", [s.id]); } catch (e) {} }
      conns.delete(this);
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
  const setTransceiversMid = pc => { for (const [t, m] of midsOf(pc)) st(t).mid = m; };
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
      RTCError, RTCErrorEvent })) {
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
