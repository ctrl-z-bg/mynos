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
    $micGranted = g.__private("__micGranted"), $remoteTrack = g.__private("__remoteTrack");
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
  // (an a=candidate value's fields, as RTCIceCandidate reads them)
  const candFields = c => {
    const m = /^(?:a=)?candidate:(\S+) (\d+) (\S+) (\d+) (\S+) (\d+) typ (\S+)(.*)$/.exec(c);
    if (!m) return null;
    const rest = m[8], rel = /raddr (\S+)/.exec(rest), rport = /rport (\d+)/.exec(rest), tt = /tcptype (\S+)/.exec(rest), uf = /ufrag (\S+)/.exec(rest);
    return { foundation: m[1], component: m[2] === "1" ? "rtp" : "rtcp", protocol: m[3].toLowerCase(), priority: +m[4], address: m[5],
             port: +m[6], type: m[7], relatedAddress: rel ? rel[1] : null, relatedPort: rport ? +rport[1] : null,
             tcpType: tt ? tt[1] : null, usernameFragment: uf ? uf[1] : null };
  };
  class RTCIceCandidate {
    constructor(init) {
      init = dict(init, "candidateInitDict");
      const sdpMid = init.sdpMid === undefined || init.sdpMid === null ? null : String(init.sdpMid);
      const sdpMLineIndex = init.sdpMLineIndex === undefined || init.sdpMLineIndex === null ? null : Number(init.sdpMLineIndex) & 0xFFFF;
      if (sdpMid === null && sdpMLineIndex === null) throw new TypeError("RTCIceCandidate: sdpMid or sdpMLineIndex is required");
      const candidate = init.candidate === undefined ? "" : String(init.candidate);
      S.set(this, { candidate, sdpMid, sdpMLineIndex, f: candFields(candidate) || {},
                    usernameFragment: init.usernameFragment === undefined ? null : init.usernameFragment === null ? null : String(init.usernameFragment) });
    }
    get candidate() { return st(this).candidate; }
    get sdpMid() { return st(this).sdpMid; }
    get sdpMLineIndex() { return st(this).sdpMLineIndex; }
    get usernameFragment() { return st(this).usernameFragment !== null ? st(this).usernameFragment : st(this).f.usernameFragment || null; }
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
      if (kind !== "audio") return null;
      return { codecs: [{ mimeType: "audio/opus", clockRate: 48000, channels: 2, sdpFmtpLine: "minptime=10;useinbandfec=1" }], headerExtensions: [] };
    }
  }
  tag(RTCRtpSender, "RTCRtpSender");
  class RTCRtpReceiver {
    constructor() { throw new TypeError("Illegal constructor"); }
    get track() { return st(this).track; }
    get transport() { return null; }
    getParameters() { return { headerExtensions: [], rtcp: { cname: "", reducedSize: true },
                               codecs: [{ payloadType: 111, mimeType: "audio/opus", clockRate: 48000, channels: 2 }] }; }
    getContributingSources() { return []; }
    getSynchronizationSources() { return []; }
    getStats() { return st(this).pc.getStats(); }
    static getCapabilities(kind) { return RTCRtpSender.getCapabilities(kind); }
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
  const transceiverOf = pc => {
    const s = st(pc);
    let t = s.transceivers.find(x => !st(x).stopping);
    if (t) return t;
    t = Object.create(RTCRtpTransceiver.prototype);
    const sender = Object.create(RTCRtpSender.prototype), receiver = Object.create(RTCRtpReceiver.prototype);
    handle(pc);
    S.set(sender, { pc, track: null, streams: [] });
    S.set(receiver, { pc, track: g[$remoteTrack](s.token) });
    S.set(t, { pc, sender, receiver, direction: "sendrecv", current: null, mid: null, stopping: false });
    s.transceivers.push(t);
    return t;
  };
  // (the microphone sent while a sender has a live track and its
  // transceiver sends; the track disabled: silence)
  const sendState = pc => {
    const s = st(pc);
    if (s.closed || !s.id) return;
    const t = s.transceivers.find(x => !st(x).stopping);
    const tr = t && st(st(t).sender).track;
    const on = !!(tr && tr.readyState === "live" && !tr[$trk].remote && /send/.test(st(t).direction));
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
  // rtcd's events, every 50 ms while a connection is open
  const poll = () => {
    for (const pc of conns) {
      const s = st(pc);
      if (s.closed || !s.id || !s.described) continue;
      let ev;
      try { ev = R("events", [s.id])[1]; } catch (e) { continue; }
      for (let i = 0; i + 1 < ev.length; i += 2) {
        const kind = text(ev[i]), value = text(ev[i + 1]);
        if (kind === "icecandidate") {
          if (s.gathering === "new") { s.gathering = "gathering"; fire(pc, new g.Event("icegatheringstatechange")); }
          const c = new RTCIceCandidate({ candidate: value, sdpMid: "0", sdpMLineIndex: 0 });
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
      }
    }
    if (![...conns].some(pc => !st(pc).closed)) { g.clearInterval(polling); polling = 0; }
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
  // (the descriptions' text: their candidates with them, as gathered)
  const withCandidates = (sdp, cands) => cands.length ? sdp + cands.map(c => "a=" + c + "\r\n").join("") : sdp;

  class RTCPeerConnection extends g.EventTarget {
    constructor(configuration) {
      super();
      configuration = dict(configuration, "configuration");
      const servers = configuration.iceServers === undefined ? [] : configuration.iceServers;
      if (!Array.isArray(servers)) throw new TypeError("iceServers: a sequence");
      for (const sv of servers) {
        const urls = typeof (sv || {}).urls === "string" ? [sv.urls] : (sv || {}).urls;
        if (!Array.isArray(urls)) throw new TypeError("an RTCIceServer's urls are required");
        for (const u of urls) if (!/^(stun|stuns|turn|turns):/.test(String(u))) throw DE("not a STUN or TURN URL: " + u, "SyntaxError");
      }
      const pol = configuration.iceTransportPolicy === undefined ? "all" : String(configuration.iceTransportPolicy);
      if (!["all", "relay"].includes(pol)) throw new TypeError("iceTransportPolicy: all or relay");
      const bundle = configuration.bundlePolicy === undefined ? "balanced" : String(configuration.bundlePolicy);
      if (!["balanced", "max-compat", "max-bundle"].includes(bundle)) throw new TypeError("bundlePolicy: balanced, max-compat or max-bundle");
      S.set(this, { on: {}, id: 0, token: 0, closed: false, signaling: "stable", gathering: "new", ice: "new", conn: "new",
                    local: null, remote: null, pendingLocal: null, pendingRemote: null, transceivers: [], ops: Promise.resolve(),
                    needed: false, neededQueued: false, described: false, localCands: [], sinkOf: new Set(), lastOffer: null, lastAnswer: null,
                    config: { iceServers: servers, iceTransportPolicy: pol, bundlePolicy: bundle, rtcpMuxPolicy: "require", iceCandidatePoolSize: 0,
                              certificates: [] } });
      conns.add(this);
    }
    get signalingState() { return st(this).signaling; }
    get iceGatheringState() { return st(this).gathering; }
    get iceConnectionState() { return st(this).ice; }
    get connectionState() { return st(this).conn; }
    get canTrickleIceCandidates() { return st(this).remote || st(this).pendingRemote ? true : null; }
    get localDescription() { const s = st(this), d = s.pendingLocal || s.local; return d ? new RTCSessionDescription({ type: d.type, sdp: withCandidates(d.sdp, s.localCands) }) : null; }
    get currentLocalDescription() { const s = st(this), d = s.local; return d ? new RTCSessionDescription({ type: d.type, sdp: withCandidates(d.sdp, s.localCands) }) : null; }
    get pendingLocalDescription() { const s = st(this), d = s.pendingLocal; return d ? new RTCSessionDescription({ type: d.type, sdp: withCandidates(d.sdp, s.localCands) }) : null; }
    get remoteDescription() { const s = st(this), d = s.pendingRemote || s.remote; return d ? new RTCSessionDescription(d) : null; }
    get currentRemoteDescription() { const d = st(this).remote; return d ? new RTCSessionDescription(d) : null; }
    get pendingRemoteDescription() { const d = st(this).pendingRemote; return d ? new RTCSessionDescription(d) : null; }
    getConfiguration() { return Object.assign({}, st(this).config); }
    setConfiguration(c) {
      if (st(this).closed) throw DE("the connection is closed", "InvalidStateError");
      c = dict(c, "configuration");
      if (c.iceServers !== undefined) st(this).config.iceServers = c.iceServers;
    }
    createOffer() {
      return chain(this, () => {
        const s = st(this);
        if (!s.transceivers.length) transceiverOf(this);          // (rtcd's offers have their audio)
        const sdp = text(R("offer", [handle(this)])[1][0]);
        s.lastOffer = sdp;
        return { type: "offer", sdp };
      });
    }
    createAnswer() {
      return chain(this, () => {
        const s = st(this);
        if (s.signaling !== "have-remote-offer" && s.signaling !== "have-local-pranswer")
          throw DE("createAnswer without a remote offer", "InvalidStateError");
        const sdp = text(R("answer", [handle(this)])[1][0]);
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
          if (!s.transceivers.length) transceiverOf(this);
          sdp = text(R(type === "offer" ? "offer" : "answer", [handle(this)])[1][0]);
        } else if (type === "offer" && s.lastOffer !== null && sdp !== s.lastOffer)
          throw DE("the offer is not the last createOffer gave", "InvalidModificationError");
        else if (type === "answer" && s.lastAnswer !== null && sdp !== s.lastAnswer)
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
        const audio = /^m=audio /m.test(sdp);
        try { R("remote", [handle(this), type === "offer" ? 1 : 0], [sdp]); }
        catch (e) { throw DE(String(e && e.message || e), "OperationError"); }
        const t = audio ? transceiverOf(this) : null;
        if (type === "offer") {
          s.pendingRemote = { type, sdp };
          if (t) st(t).mid = (/^a=mid:(\S+)/m.exec(sdp) || [, "0"])[1];
          setSignaling(this, "have-remote-offer");
        } else if (type === "answer") {
          s.remote = { type, sdp }; s.local = s.pendingLocal; s.pendingLocal = s.pendingRemote = null;
          for (const x of s.transceivers) st(x).current = st(x).direction;
          setSignaling(this, "stable");
        } else { s.pendingRemote = { type, sdp }; setSignaling(this, "have-remote-pranswer"); }
        // (the remote track, once: its event; the stream the remote's msid names)
        if (t && !st(t).fired && /^a=(sendrecv|sendonly)/m.test(sdp)) {
          st(t).fired = true;
          const track = st(st(t).receiver).track;
          const ms = /^a=msid:(\S+)/m.exec(sdp);
          const stream = new g.MediaStream([track]);
          if (ms && ms[1] !== "-") Object.defineProperty(stream, "id", { configurable: true, value: ms[1] });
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
      if (track.kind !== "audio") throw DE("only audio calls", "NotSupportedError");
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
      if (kind !== "audio") throw DE("only audio calls", "NotSupportedError");
      if (s.transceivers.some(x => !st(x).stopping)) throw DE("one audio transceiver a connection", "NotSupportedError");
      const dir = init.direction === undefined ? "sendrecv" : String(init.direction);
      if (!DIRECTIONS.includes(dir) || dir === "stopped") throw new TypeError("direction: sendrecv, sendonly, recvonly or inactive");
      const t = transceiverOf(this);
      st(t).direction = dir;
      if (trackOrKind instanceof g.MediaStreamTrack) { st(st(t).sender).track = trackOrKind; st(st(t).sender).streams = init.streams || []; }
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
    static generateCertificate(alg) {
      return Promise.resolve(Object.create(RTCCertificate.prototype, { [Symbol.for("rtc.expires")]: { value: Date.now() + 30 * 86400e3 } }));
    }
  }
  handler(RTCPeerConnection, "negotiationneeded", "icecandidate", "icecandidateerror", "signalingstatechange", "iceconnectionstatechange",
          "icegatheringstatechange", "connectionstatechange", "track", "datachannel");
  tag(RTCPeerConnection, "RTCPeerConnection");
  const setTransceiversMid = pc => { st(pc).transceivers.forEach((t, i) => { if (st(t).mid === null) st(t).mid = String(i); }); };
  class RTCCertificate {
    constructor() { throw new TypeError("Illegal constructor"); }
    get expires() { return this[Symbol.for("rtc.expires")]; }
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
  for (const [n, C] of Object.entries({ RTCPeerConnection, RTCSessionDescription, RTCIceCandidate, RTCPeerConnectionIceEvent,
      RTCPeerConnectionIceErrorEvent, RTCRtpSender, RTCRtpReceiver, RTCRtpTransceiver, RTCTrackEvent, RTCCertificate, RTCStatsReport }))
    Object.defineProperty(g, n, { configurable: true, writable: true, value: C });
})();
|js}
