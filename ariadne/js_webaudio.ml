(* The Web Audio API for a page's scripts (W3C Web Audio API 1.0;
   doc/decisions/media.md, choice 8): its interfaces, their checks and
   events, in JavaScript; the graph itself is mediad's (services/media/
   webaudio.c), reached through jsd's __audio(op, numbers, blobs). An
   object holds its handle (a number of mediad's); an AudioBuffer's
   samples stay in mediad until the script reads them. Run in a window's
   context after the prelude. *)

let source = {js|
(function () {
  "use strict";
  const g = globalThis;
  // jsd's functions and the prelude's, by their private names (__private:
  // the window's until __init, which runs after this)
  if (typeof g.__private !== "function") return;
  const $audio = g.__private("__audio"), $dom = g.__private("__dom"), $sid = g.__private("__sid"),
    $mediaRoute = g.__private("__mediaRoute");
  if (typeof g[$audio] !== "function" || typeof g.EventTarget !== "function") return;
  const A = (op, nums, blobs) => g[$audio](op, nums || [], blobs || []);
  const DE = (m, n) => new g.DOMException(m, n);
  const S = new WeakMap();                 // an object's state
  const st = o => S.get(o);
  const key = {};                          // (the constructors' own key)
  const FLT_MAX = 3.4028234663852886e38;

  // ---- WebIDL conversions
  const num = (v, what) => { const x = Number(v); if (!Number.isFinite(x)) throw new TypeError(what + " is not a finite number"); return x; };
  const fl = (v, what) => { const x = Math.fround(num(v, what)); if (!Number.isFinite(x)) throw new TypeError(what + " is out of a float's range"); return x; };
  const ufl = v => Math.fround(Number(v));
  const ulong = v => { let x = Number(v); if (!Number.isFinite(x)) return 0; x = Math.trunc(x) % 4294967296; return x < 0 ? x + 4294967296 : x; };
  const enforce = (v, what) => { const x = Number(v); if (!Number.isFinite(x)) throw new TypeError(what + " is not a finite number"); const t = Math.trunc(x); if (t < 0 || t > 4294967295) throw new TypeError(what + " is out of range"); return t; };
  const dict = (o, what) => { if (o === undefined || o === null) return {}; if (typeof o !== "object" && typeof o !== "function") throw new TypeError(what + " is not a dictionary"); return o; };
  const f32 = v => {
    if (v instanceof Float32Array) { for (const x of v) if (!Number.isFinite(x)) throw new TypeError("a value is not finite"); return v; }
    if (v === null || typeof v !== "object" || typeof v[Symbol.iterator] !== "function") throw new TypeError("not a sequence of floats");
    return Float32Array.from(Array.from(v, x => fl(x, "a value")));
  };
  const isCtx = c => c instanceof BaseAudioContext;
  const needCtx = c => { if (!isCtx(c)) throw new TypeError("the first argument is not a BaseAudioContext"); return c; };

  const MODES = ["max", "clamped-max", "explicit"], INTERPS = ["speakers", "discrete"];
  const OSC = ["sine", "square", "sawtooth", "triangle", "custom"];
  const K = { dest: 0, gain: 1, bufsrc: 2, osc: 3, constant: 4, stereo: 5, delay: 6, merger: 7, splitter: 8, biquad: 9, shaper: 10, iir: 11, analyser: 12, compressor: 13, panner: 14, mediasrc: 16, convolver: 17, script: 18, micsrc: 19, rtcsrc: 20, streamdst: 21 };
  const BQ = ["lowpass", "highpass", "bandpass", "lowshelf", "highshelf", "peaking", "notch", "allpass"];

  // ---- events
  class OfflineAudioCompletionEvent extends g.Event {
    constructor(type, init) {
      super(type, init);
      init = dict(init, "init");
      if (!("renderedBuffer" in init)) throw new TypeError("renderedBuffer is required");
      if (!(init.renderedBuffer instanceof AudioBuffer)) throw new TypeError("renderedBuffer is not an AudioBuffer");
      S.set(this, { buffer: init.renderedBuffer });
    }
    get renderedBuffer() { return st(this).buffer; }
  }
  // AudioProcessingEvent (1.30)
  class AudioProcessingEvent extends g.Event {
    constructor(type, init) {
      super(type, init);
      init = dict(init, "init");
      for (const k of ["inputBuffer", "outputBuffer", "playbackTime"]) if (init[k] === undefined) throw new TypeError(k + " is required");
      if (!(init.inputBuffer instanceof AudioBuffer)) throw new TypeError("inputBuffer is not an AudioBuffer");
      if (!(init.outputBuffer instanceof AudioBuffer)) throw new TypeError("outputBuffer is not an AudioBuffer");
      S.set(this, { input: init.inputBuffer, output: init.outputBuffer, time: num(init.playbackTime, "playbackTime") });
    }
    get playbackTime() { return st(this).time; }
    get inputBuffer() { return st(this).input; }
    get outputBuffer() { return st(this).output; }
  }
  const task = f => g.setTimeout(f, 0);
  const fire = (t, type) => t.dispatchEvent(new g.Event(type));

  // ---- AudioBuffer: its samples mediad's (its handle), a channel's read
  // when the script asks (getChannelData: the same array each time, until
  // a source acquires the contents: then sent back, and read again later)
  class AudioBuffer {
    constructor(options) {
      if (options === key) return;
      options = dict(options, "options");
      if (options.length === undefined) throw new TypeError("length is required");
      if (options.sampleRate === undefined) throw new TypeError("sampleRate is required");
      const nch = options.numberOfChannels === undefined ? 1 : ulong(options.numberOfChannels);
      const len = ulong(options.length), rate = fl(options.sampleRate, "sampleRate");
      makeBuffer(this, nch, len, rate);
    }
    get sampleRate() { return st(this).rate; }
    get length() { return st(this).len; }
    get duration() { return st(this).len / st(this).rate; }
    get numberOfChannels() { return st(this).nch; }
    getChannelData(ch) {
      const s = st(this);
      ch = ulong(ch);
      if (ch >= s.nch) throw DE("no channel " + ch, "IndexSizeError");
      if (!s.data[ch]) {
        const r = A("buffer.read", [s.id, ch, 0, s.len]);
        s.data[ch] = new Float32Array(r[1][0]);
      }
      return s.data[ch];
    }
    copyFromChannel(dest, ch, start) {
      if (!(dest instanceof Float32Array)) throw new TypeError("not a Float32Array");
      const s = st(this);
      ch = ulong(ch); start = start === undefined ? 0 : ulong(start);
      if (ch >= s.nch) throw DE("no channel " + ch, "IndexSizeError");
      if (start >= s.len) return;
      const n = Math.min(dest.length, s.len - start);
      if (s.data[ch]) dest.set(s.data[ch].subarray(start, start + n));
      else dest.set(new Float32Array(A("buffer.read", [s.id, ch, start, n])[1][0]));
    }
    copyToChannel(src, ch, start) {
      if (!(src instanceof Float32Array)) throw new TypeError("not a Float32Array");
      const s = st(this);
      ch = ulong(ch); start = start === undefined ? 0 : ulong(start);
      if (ch >= s.nch) throw DE("no channel " + ch, "IndexSizeError");
      if (start >= s.len) return;
      const n = Math.min(src.length, s.len - start);
      if (s.data[ch]) s.data[ch].set(src.subarray(0, n), start);
      else A("buffer.write", [s.id, ch, start], [src.subarray(0, n)]);
    }
  }
  const makeBuffer = (b, nch, len, rate) => {
    if (nch < 1 || nch > 32) throw DE("1 to 32 channels", "NotSupportedError");
    if (len < 1) throw DE("a length of at least 1", "NotSupportedError");
    if (rate < 3000 || rate > 768000) throw DE("a sample rate of 3000 to 768000 Hz", "NotSupportedError");
    const id = A("buffer.new", [nch, len, rate])[0][0];
    S.set(b, { id, nch, len, rate, data: [] });
    return b;
  };
  // a buffer of the script's own (a ScriptProcessorNode's event's): its
  // arrays here, a buffer of mediad's made only if a source acquires it
  const localBuffer = (nch, len, rate, data) => {
    const b = new AudioBuffer(key);
    S.set(b, { id: null, nch, len, rate, data });
    return b;
  };
  const bufferOf = (id) => {
    const r = A("buffer.info", [id])[0];
    const b = new AudioBuffer(key);
    S.set(b, { id, nch: r[0], len: r[1], rate: r[2], data: [] });
    return b;
  };
  // the contents acquired (1.4.3): the arrays the script has, sent; they
  // are no longer the buffer's (getChannelData reads it again). Not
  // detached: as the engines do, and WPT's analyser-output expects
  const acquire = b => {
    const s = st(b);
    if (s.id === null) s.id = A("buffer.new", [Math.max(1, s.nch), s.len, s.rate])[0][0];
    // (an array of its detached: its contents not acquired, silence
    // instead: 1.4.3's "return false")
    if (s.data.some(d => d && d.buffer.detached === true)) {
      s.data = s.data.map(d => d && d.buffer.detached === true ? undefined : d);
      return A("buffer.new", [s.nch, s.len, s.rate])[0][0];
    }
    for (let ch = 0; ch < s.nch; ch++) {
      const d = s.data[ch];
      if (!d) continue;
      A("buffer.write", [s.id, ch, 0], [d]);
      s.data[ch] = undefined;
    }
    return s.id;
  };

  // ---- AudioParam (1.6): its events kept here too, for the checks (a
  // curve's overlaps) and for the ramps' starts
  const EV = { set: 0, linear: 1, exp: 2, target: 3, curve: 4 };
  class AudioParam {
    constructor() { throw new TypeError("Illegal constructor"); }
    get value() {
      const s = st(this);
      if (st(st(s.node).ctx).rendered) { try { return A("param.value", [st(s.node).id, s.index])[0][0]; } catch (e) {} }
      return s.current;
    }
    set value(v) {
      const s = st(this);
      v = fl(v, "value");
      // ([[current value]] in its nominal range, as WPT's nominal-range
      // reads it back)
      s.current = Math.min(Math.max(Math.fround(v), s.min), s.max);
      A("param.base", [st(s.node).id, s.index, v]);
      if (s.events.length) this.setValueAtTime(v, st(s.node).ctx.currentTime);
    }
    get defaultValue() { return st(this).def; }
    get minValue() { return st(this).min; }
    get maxValue() { return st(this).max; }
    get automationRate() { return st(this).rate; }
    set automationRate(v) {
      v = String(v);
      if (v !== "a-rate" && v !== "k-rate") return;
      const s = st(this);
      if (s.fixedRate && v !== s.rate) throw DE("this AudioParam's automationRate is fixed", "InvalidStateError");
      s.rate = v;
      A("param.rate", [st(s.node).id, s.index, v === "a-rate" ? 1 : 0]);
    }
    setValueAtTime(v, t) { return schedule(this, EV.set, fl(v, "value"), num(t, "startTime"), 0); }
    linearRampToValueAtTime(v, t) { return schedule(this, EV.linear, fl(v, "value"), num(t, "endTime"), 0); }
    exponentialRampToValueAtTime(v, t) {
      v = fl(v, "value"); t = num(t, "endTime");
      if (v === 0) throw new RangeError("an exponential ramp's value must not be 0");
      return schedule(this, EV.exp, v, t, 0);
    }
    setTargetAtTime(target, t, tau) {
      target = fl(target, "target"); t = num(t, "startTime"); tau = fl(tau, "timeConstant");
      if (tau < 0) throw new RangeError("timeConstant must not be negative");
      return schedule(this, EV.target, target, t, tau);
    }
    setValueCurveAtTime(values, t, d) {
      values = f32(values);
      for (const x of values) if (!Number.isFinite(x)) throw new TypeError("a curve's values must be finite");
      t = num(t, "startTime"); d = num(d, "duration");
      if (t < 0) throw new RangeError("startTime must not be negative");
      if (d <= 0) throw new RangeError("duration must be positive");
      if (values.length < 2) throw DE("a curve has at least 2 values", "InvalidStateError");
      return schedule(this, EV.curve, values[values.length - 1], t, d, Float32Array.from(values));
    }
    cancelScheduledValues(t) {
      t = num(t, "cancelTime");
      if (t < 0) throw new RangeError("cancelTime must not be negative");
      const s = st(this);
      s.events = s.events.filter(e => e.time < t && !(e.type === EV.curve && e.time + e.dur > t));
      A("param.cancel", [st(s.node).id, s.index, t, 0]);
      return this;
    }
    cancelAndHoldAtTime(t) {
      t = num(t, "cancelTime");
      if (t < 0) throw new RangeError("cancelTime must not be negative");
      const s = st(this);
      // (a curve starting at t gone; one going at t cut there)
      s.events = s.events.filter(e => e.time < t || (e.time === t && e.type !== EV.curve));
      for (const e of s.events) if (e.type === EV.curve && e.time + e.dur > t) e.dur = t - e.time;
      A("param.cancel", [st(s.node).id, s.index, t, 1]);
      return this;
    }
  }
  const schedule = (p, type, v, t, extra, curve) => {
    const s = st(p);
    if (t < 0) throw new RangeError("the time must not be negative");
    // (a time already past: now, 1.6.2)
    const now = st(s.node).ctx.currentTime;
    if (t < now) t = now;
    // a curve overlaps nothing, nothing overlaps a curve (1.6.2)
    const end = type === EV.curve ? t + extra : t;
    for (const e of s.events) {
      if (e.type === EV.curve && t >= e.time && t < e.time + e.dur) throw DE("an event inside a curve", "NotSupportedError");
      if (type === EV.curve && e.time > t && e.time < end) throw DE("a curve over another event", "NotSupportedError");
      if (type === EV.curve && e.type === EV.curve && e.time === t) throw DE("a curve over another curve", "NotSupportedError");
    }
    s.events.push({ type, time: t, dur: type === EV.curve ? extra : 0 });
    A("param.event", [st(s.node).id, s.index, type, t, v, extra, now], curve ? [curve] : []);
    return p;
  };
  const makeParam = (node, index, def, min, max, rate, fixedRate) => {
    const p = Object.create(AudioParam.prototype);
    // (its values floats: 1.6)
    def = Math.fround(def); min = Math.fround(min); max = Math.fround(max);
    S.set(p, { node, index, def, min, max, rate, fixedRate, current: def, events: [] });
    return p;
  };
  const initParam = (p, v) => {
    if (v === undefined) return;
    v = fl(v, "an AudioParam's value");
    st(p).current = Math.fround(v);
    A("param.base", [st(st(p).node).id, st(p).index, v]);
  };

  // ---- AudioNode (1.5)
  class AudioNode extends g.EventTarget {
    constructor() { if (new.target === AudioNode) throw new TypeError("Illegal constructor"); super(); }
    get context() { return st(this).ctx; }
    get numberOfInputs() { return st(this).nin; }
    get numberOfOutputs() { return st(this).nout; }
    get channelCount() { return st(this).count; }
    set channelCount(v) {
      const s = st(this);
      v = ulong(v);
      if (s.checkCount) s.checkCount(v);
      if (v < 1 || v > 32) throw DE("a channelCount of 1 to 32", "NotSupportedError");
      s.count = v;
      A("node.set", [s.id, 0, v]);
    }
    get channelCountMode() { return st(this).mode; }
    set channelCountMode(v) {
      v = String(v);
      if (!MODES.includes(v)) return;
      const s = st(this);
      if (s.checkMode) s.checkMode(v);
      s.mode = v;
      A("node.set", [s.id, 1, MODES.indexOf(v)]);
    }
    get channelInterpretation() { return st(this).interp; }
    set channelInterpretation(v) {
      v = String(v);
      if (!INTERPS.includes(v)) return;
      const s = st(this);
      if (s.checkInterp) s.checkInterp(v);
      s.interp = v;
      A("node.set", [s.id, 2, INTERPS.indexOf(v)]);
    }
    connect(dest, output, input) {
      const s = st(this);
      output = output === undefined ? 0 : ulong(output);
      if (dest instanceof AudioParam) {
        if (output >= s.nout) throw DE("no output " + output, "IndexSizeError");
        const p = st(dest);
        if (st(p.node).ctx !== s.ctx) throw DE("an AudioParam of another context", "InvalidAccessError");
        A("connect.param", [s.id, output, st(p.node).id, p.index]);
        s.conns.add("p" + output + ":" + st(p.node).id + ":" + p.index);
        return undefined;
      }
      if (!(dest instanceof AudioNode)) throw new TypeError("not an AudioNode or an AudioParam");
      input = input === undefined ? 0 : ulong(input);
      if (dest.context !== s.ctx) throw DE("a node of another context", "InvalidAccessError");
      if (output >= s.nout) throw DE("no output " + output, "IndexSizeError");
      if (input >= st(dest).nin) throw DE("no input " + input, "IndexSizeError");
      A("connect", [s.id, output, st(dest).id, input]);
      s.conns.add("n" + output + ":" + st(dest).id + ":" + input);
      return dest;
    }
    disconnect(a, b, c) {
      const s = st(this);
      const drop = pred => { for (const k of [...s.conns]) if (pred(k.split(/[:]/))) s.conns.delete(k); };
      if (a === undefined) { A("disconnect", [s.id, -1, -1, -1]); s.conns.clear(); return; }
      if (typeof a === "number" || (typeof a !== "object" && typeof a !== "function")) {
        const out = ulong(a);
        if (out >= s.nout) throw DE("no output " + out, "IndexSizeError");
        A("disconnect", [s.id, out, -1, -1]);
        drop(k => +k[0].slice(1) === out);
        return;
      }
      if (a instanceof AudioParam) {
        const p = st(a), tid = st(p.node).id;
        const out = b === undefined ? -1 : ulong(b);
        if (out >= s.nout) throw DE("no output " + out, "IndexSizeError");
        const n = A("disconnect.param", [s.id, out, tid, p.index])[0][0];
        if (n === 0) throw DE("not connected to this AudioParam", "InvalidAccessError");
        drop(k => k[0][0] === "p" && +k[1] === tid && +k[2] === p.index && (out < 0 || +k[0].slice(1) === out));
        return;
      }
      if (!(a instanceof AudioNode)) throw new TypeError("not an AudioNode or an AudioParam");
      const tid = st(a).id;
      const out = b === undefined ? -1 : ulong(b), inp = c === undefined ? -1 : ulong(c);
      if (out >= s.nout) throw DE("no output " + out, "IndexSizeError");
      if (inp >= 0 && inp >= st(a).nin) throw DE("no input " + inp, "IndexSizeError");
      const n = A("disconnect", [s.id, out, tid, inp])[0][0];
      if (n === 0) throw DE("not connected to this node", "InvalidAccessError");
      drop(k => k[0][0] === "n" && +k[1] === tid && (out < 0 || +k[0].slice(1) === out) && (inp < 0 || +k[2] === inp));
    }
  }
  // a node's state; its options' channelCount, mode, interpretation
  const makeNode = (node, ctx, kind, arg, io, options) => {
    const id = A("node.new", [st(ctx).id, kind, arg || 0])[0][0];
    const s = Object.assign({ ctx, id, kind, nin: 1, nout: 1, count: 2, mode: "max", interp: "speakers", conns: new Set() }, io || {});
    S.set(node, s);
    if (s.count !== 2) A("node.set", [id, 0, s.count]);
    if (s.mode !== "max") A("node.set", [id, 1, MODES.indexOf(s.mode)]);
    if (s.interp !== "speakers") A("node.set", [id, 2, INTERPS.indexOf(s.interp)]);
    if (options) {
      if (options.channelCount !== undefined) node.channelCount = options.channelCount;
      if (options.channelCountMode !== undefined) {
        const v = String(options.channelCountMode);
        if (!MODES.includes(v)) throw new TypeError("no channelCountMode " + v);
        node.channelCountMode = v;
      }
      if (options.channelInterpretation !== undefined) {
        const v = String(options.channelInterpretation);
        if (!INTERPS.includes(v)) throw new TypeError("no channelInterpretation " + v);
        node.channelInterpretation = v;
      }
    }
    st(ctx).nodes.set(id, node);
    return s;
  };

  class AudioDestinationNode extends AudioNode {
    constructor() { throw new TypeError("Illegal constructor"); }
    get maxChannelCount() { return st(this).max; }
  }

  class AudioScheduledSourceNode extends AudioNode {
    constructor() { if (new.target === AudioScheduledSourceNode) throw new TypeError("Illegal constructor"); super(); }
    get onended() { return st(this).onended || null; }
    set onended(f) { st(this).onended = typeof f === "function" ? f : null; }  // (dispatch calls it)
    start(when) {
      when = when === undefined ? 0 : num(when, "when");
      return startSource(this, when, 0, -1);
    }
    stop(when) {
      const s = st(this);
      when = when === undefined ? 0 : num(when, "when");
      if (!s.started) throw DE("stop() before start()", "InvalidStateError");
      if (when < 0) throw new RangeError("when must not be negative");
      A("stop", [s.id, when]);
    }
  }
  const startSource = (node, when, offset, duration) => {
    const s = st(node);
    if (s.started) throw DE("start() once only", "InvalidStateError");
    if (when < 0) throw new RangeError("when must not be negative");
    s.started = true;
    st(s.ctx).sources.set(s.id, node);
    A("start", [s.id, when, offset, duration]);
    kick(s.ctx);
  };

  class AudioBufferSourceNode extends AudioScheduledSourceNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const s = makeNode(this, ctx, K.bufsrc, 0, { nin: 0 }, options);
      s.playbackRate = makeParam(this, 0, 1, -FLT_MAX, FLT_MAX, "k-rate", true);
      s.detune = makeParam(this, 1, 0, -FLT_MAX, FLT_MAX, "k-rate", true);
      s.buffer = null; s.loop = false; s.loopStart = 0; s.loopEnd = 0;
      if (options.buffer !== undefined && options.buffer !== null) this.buffer = options.buffer;
      initParam(s.playbackRate, options.playbackRate);
      initParam(s.detune, options.detune);
      if (options.loop !== undefined) this.loop = options.loop;
      if (options.loopStart !== undefined) this.loopStart = options.loopStart;
      if (options.loopEnd !== undefined) this.loopEnd = options.loopEnd;
    }
    get buffer() { return st(this).buffer; }
    set buffer(b) {
      const s = st(this);
      if (b !== null && !(b instanceof AudioBuffer)) throw new TypeError("not an AudioBuffer");
      if (b !== null && s.bufferSet) throw DE("the buffer is set once", "InvalidStateError");
      if (b !== null) s.bufferSet = true;
      s.buffer = b;
      // (acquired at once if started: else at start)
      if (s.started) A("node.set", [s.id, 7, b ? acquire(b) : -1]);
    }
    get playbackRate() { return st(this).playbackRate; }
    get detune() { return st(this).detune; }
    get loop() { return st(this).loop; }
    set loop(v) { st(this).loop = !!v; A("node.set", [st(this).id, 4, v ? 1 : 0]); }
    get loopStart() { return st(this).loopStart; }
    set loopStart(v) { v = num(v, "loopStart"); st(this).loopStart = v; A("node.set", [st(this).id, 5, v]); }
    get loopEnd() { return st(this).loopEnd; }
    set loopEnd(v) { v = num(v, "loopEnd"); st(this).loopEnd = v; A("node.set", [st(this).id, 6, v]); }
    start(when, offset, duration) {
      const s = st(this);
      when = when === undefined ? 0 : num(when, "when");
      offset = offset === undefined ? 0 : num(offset, "offset");
      if (duration !== undefined) duration = num(duration, "duration");
      if (offset < 0) throw new RangeError("offset must not be negative");
      if (duration !== undefined && duration < 0) throw new RangeError("duration must not be negative");
      if (s.started) throw DE("start() once only", "InvalidStateError");
      if (s.buffer) A("node.set", [s.id, 7, acquire(s.buffer)]);
      startSource(this, when, offset, duration === undefined ? -1 : duration);
    }
  }

  class OscillatorNode extends AudioScheduledSourceNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const s = makeNode(this, ctx, K.osc, 0, { nin: 0 }, options);
      const nyq = st(ctx).rate / 2;
      s.frequency = makeParam(this, 0, 440, -nyq, nyq, "a-rate");
      s.detune = makeParam(this, 1, 0, -153600, 153600, "a-rate");
      s.type = "sine";
      if (options.type !== undefined) {
        const t = String(options.type);
        if (!OSC.includes(t)) throw new TypeError("no OscillatorType " + t);
        if (t === "custom" && !options.periodicWave) throw DE("a custom oscillator needs its periodicWave", "InvalidStateError");
        if (t !== "custom") this.type = t;
      }
      if (options.periodicWave !== undefined) {
        if (!(options.periodicWave instanceof PeriodicWave)) throw new TypeError("not a PeriodicWave");
        this.setPeriodicWave(options.periodicWave);
      }
      initParam(s.frequency, options.frequency);
      initParam(s.detune, options.detune);
    }
    get type() { return st(this).type; }
    set type(t) {
      t = String(t);
      if (!OSC.includes(t)) return;
      if (t === "custom") throw DE("set a custom wave with setPeriodicWave()", "InvalidStateError");
      st(this).type = t;
      A("node.set", [st(this).id, 3, OSC.indexOf(t)]);
    }
    get frequency() { return st(this).frequency; }
    get detune() { return st(this).detune; }
    setPeriodicWave(w) {
      if (!(w instanceof PeriodicWave)) throw new TypeError("not a PeriodicWave");
      const p = st(w);
      A("node.wave", [st(this).id, p.normalize ? 1 : 0], [p.real, p.imag]);
      st(this).type = "custom";
    }
  }

  class PeriodicWave {
    constructor(ctx, options) {
      needCtx(ctx);
      options = dict(options, "options");
      let real = options.real === undefined ? undefined : f32(options.real);
      let imag = options.imag === undefined ? undefined : f32(options.imag);
      if (real && imag && real.length !== imag.length) throw DE("real and imag of different lengths", "IndexSizeError");
      if ((real && real.length < 2) || (imag && imag.length < 2)) throw DE("at least 2 coefficients", "IndexSizeError");
      if (!real && !imag) { real = new Float32Array(2); imag = Float32Array.of(0, 1); }
      else if (!real) real = new Float32Array(imag.length);
      else if (!imag) imag = new Float32Array(real.length);
      S.set(this, { real: Float32Array.from(real), imag: Float32Array.from(imag), normalize: !options.disableNormalization });
    }
  }

  class ConstantSourceNode extends AudioScheduledSourceNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const s = makeNode(this, ctx, K.constant, 0, { nin: 0 }, options);
      s.offset = makeParam(this, 0, 1, -FLT_MAX, FLT_MAX, "a-rate");
      initParam(s.offset, options.offset);
    }
    get offset() { return st(this).offset; }
  }

  class GainNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const s = makeNode(this, ctx, K.gain, 0, null, options);
      s.gain = makeParam(this, 0, 1, -FLT_MAX, FLT_MAX, "a-rate");
      initParam(s.gain, options.gain);
    }
    get gain() { return st(this).gain; }
  }

  class DelayNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const max = options.maxDelayTime === undefined ? 1 : num(options.maxDelayTime, "maxDelayTime");
      if (!(max > 0 && max < 180)) throw DE("maxDelayTime must be more than 0 and less than 180", "NotSupportedError");
      const s = makeNode(this, ctx, K.delay, max, null, options);
      s.delayTime = makeParam(this, 0, 0, 0, max, "a-rate");
      initParam(s.delayTime, options.delayTime);
    }
    get delayTime() { return st(this).delayTime; }
  }

  class StereoPannerNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const io = {
        mode: "clamped-max",
        checkCount: v => { if (v > 2) throw DE("a StereoPannerNode has at most 2 channels", "NotSupportedError"); },
        checkMode: v => { if (v === "max") throw DE("a StereoPannerNode's mode is not max", "NotSupportedError"); },
      };
      const s = makeNode(this, ctx, K.stereo, 0, io, options);
      s.pan = makeParam(this, 0, 0, -1, 1, "a-rate");
      initParam(s.pan, options.pan);
    }
    get pan() { return st(this).pan; }
  }

  class ChannelMergerNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const n = options.numberOfInputs === undefined ? 6 : ulong(options.numberOfInputs);
      if (n < 1 || n > 32) throw DE("1 to 32 inputs", "IndexSizeError");
      makeNode(this, ctx, K.merger, n, {
        nin: n, count: 1, mode: "explicit",
        checkCount: v => { if (v !== 1) throw DE("a ChannelMergerNode's channelCount is 1", "InvalidStateError"); },
        checkMode: v => { if (v !== "explicit") throw DE("a ChannelMergerNode's mode is explicit", "InvalidStateError"); },
      }, options);
    }
  }

  class ChannelSplitterNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const n = options.numberOfOutputs === undefined ? 6 : ulong(options.numberOfOutputs);
      if (n < 1 || n > 32) throw DE("1 to 32 outputs", "IndexSizeError");
      makeNode(this, ctx, K.splitter, n, {
        nout: n, count: n, mode: "explicit", interp: "discrete",
        checkCount: v => { if (v !== n) throw DE("a ChannelSplitterNode's channelCount is its outputs", "InvalidStateError"); },
        checkMode: v => { if (v !== "explicit") throw DE("a ChannelSplitterNode's mode is explicit", "InvalidStateError"); },
        checkInterp: v => { if (v !== "discrete") throw DE("a ChannelSplitterNode's interpretation is discrete", "InvalidStateError"); },
      }, options);
    }
  }

  // BiquadFilterNode (1.13): mediad filters; its frequency response here,
  // the same coefficients (webaudio.c's bq_coef)
  const bqCoef = (type, f, q, gain) => {
    const A = Math.pow(10, gain / 40), w0 = Math.PI * f, k = Math.cos(w0);
    const n = (b0, b1, b2, a0, a1, a2) => [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0];
    f = Math.min(1, Math.max(0, f));
    let al, k2;
    switch (type) {
      case "lowpass": if (f === 1) return n(1, 0, 0, 1, 0, 0); al = Math.sin(w0) / (2 * Math.pow(10, q / 20)); return n((1 - k) / 2, 1 - k, (1 - k) / 2, 1 + al, -2 * k, 1 - al);
      case "highpass": if (f === 1) return n(0, 0, 0, 1, 0, 0); if (f === 0) return n(1, 0, 0, 1, 0, 0); al = Math.sin(w0) / (2 * Math.pow(10, q / 20)); return n((1 + k) / 2, -(1 + k), (1 + k) / 2, 1 + al, -2 * k, 1 - al);
      case "bandpass": if (f > 0 && f < 1) { if (q > 0) { al = Math.sin(w0) / (2 * q); return n(al, 0, -al, 1 + al, -2 * k, 1 - al); } return n(1, 0, 0, 1, 0, 0); } return n(0, 0, 0, 1, 0, 0);
      case "lowshelf": if (f === 1) return n(A * A, 0, 0, 1, 0, 0); if (f === 0) return n(1, 0, 0, 1, 0, 0);
        al = 0.5 * Math.sin(w0) * Math.sqrt(2); k2 = 2 * Math.sqrt(A) * al;
        return n(A * ((A + 1) - (A - 1) * k + k2), 2 * A * ((A - 1) - (A + 1) * k), A * ((A + 1) - (A - 1) * k - k2), (A + 1) + (A - 1) * k + k2, -2 * ((A - 1) + (A + 1) * k), (A + 1) + (A - 1) * k - k2);
      case "highshelf": if (f === 1) return n(1, 0, 0, 1, 0, 0); if (f === 0) return n(A * A, 0, 0, 1, 0, 0);
        al = 0.5 * Math.sin(w0) * Math.sqrt(2); k2 = 2 * Math.sqrt(A) * al;
        return n(A * ((A + 1) + (A - 1) * k + k2), -2 * A * ((A - 1) + (A + 1) * k), A * ((A + 1) + (A - 1) * k - k2), (A + 1) - (A - 1) * k + k2, 2 * ((A - 1) - (A + 1) * k), (A + 1) - (A - 1) * k - k2);
      case "peaking": if (f > 0 && f < 1) { if (q > 0) { al = Math.sin(w0) / (2 * q); return n(1 + al * A, -2 * k, 1 - al * A, 1 + al / A, -2 * k, 1 - al / A); } return n(A * A, 0, 0, 1, 0, 0); } return n(1, 0, 0, 1, 0, 0);
      case "notch": if (f > 0 && f < 1) { if (q > 0) { al = Math.sin(w0) / (2 * q); return n(1, -2 * k, 1, 1 + al, -2 * k, 1 - al); } return n(0, 0, 0, 1, 0, 0); } return n(1, 0, 0, 1, 0, 0);
      default: if (f > 0 && f < 1) { if (q > 0) { al = Math.sin(w0) / (2 * q); return n(1 - al, -2 * k, 1 + al, 1 + al, -2 * k, 1 - al); } return n(-1, 0, 0, 1, 0, 0); } return n(1, 0, 0, 1, 0, 0);
    }
  };
  // a filter's response at each frequency: H(e^jw) = B(z) / A(z), z = e^jw
  const response = (b, a, nyq, freqs, mag, phase) => {
    for (let i = 0; i < freqs.length; i++) {
      const f = freqs[i];
      if (!(f >= 0 && f <= nyq)) { mag[i] = NaN; phase[i] = NaN; continue; }
      const w = Math.PI * f / nyq;
      let br = 0, bi = 0, ar = 0, ai = 0;
      for (let k = 0; k < b.length; k++) { br += b[k] * Math.cos(k * w); bi -= b[k] * Math.sin(k * w); }
      for (let k = 0; k < a.length; k++) { ar += a[k] * Math.cos(k * w); ai -= a[k] * Math.sin(k * w); }
      const d = ar * ar + ai * ai;
      const hr = (br * ar + bi * ai) / d, hi = (bi * ar - br * ai) / d;
      mag[i] = Math.hypot(hr, hi);
      phase[i] = Math.atan2(hi, hr);
    }
  };
  const threeArrays = (f, m, p) => {
    for (const x of [f, m, p]) if (!(x instanceof Float32Array)) throw new TypeError("not a Float32Array");
    if (m.length !== f.length || p.length !== f.length) throw DE("arrays of different lengths", "InvalidAccessError");
  };

  class BiquadFilterNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const s = makeNode(this, ctx, K.biquad, 0, null, options);
      const nyq = st(ctx).rate / 2;
      s.type = "lowpass";
      s.frequency = makeParam(this, 0, 350, 0, nyq, "a-rate");
      s.detune = makeParam(this, 1, 0, -153600, 153600, "a-rate");
      s.Q = makeParam(this, 2, 1, -FLT_MAX, FLT_MAX, "a-rate");
      s.gain = makeParam(this, 3, 0, -FLT_MAX, Math.fround(40 * Math.fround(Math.log10(FLT_MAX))), "a-rate");
      if (options.type !== undefined) {
        const t = String(options.type);
        if (!BQ.includes(t)) throw new TypeError("no BiquadFilterType " + t);
        this.type = t;
      }
      initParam(s.Q, options.Q);
      initParam(s.detune, options.detune);
      initParam(s.frequency, options.frequency);
      initParam(s.gain, options.gain);
    }
    get type() { return st(this).type; }
    set type(t) { t = String(t); if (!BQ.includes(t)) return; st(this).type = t; A("node.set", [st(this).id, 3, BQ.indexOf(t)]); }
    get frequency() { return st(this).frequency; }
    get detune() { return st(this).detune; }
    get Q() { return st(this).Q; }
    get gain() { return st(this).gain; }
    getFrequencyResponse(freqs, mag, phase) {
      threeArrays(freqs, mag, phase);
      const s = st(this), nyq = st(s.ctx).rate / 2;
      const f0 = this.frequency.value * Math.pow(2, this.detune.value / 1200) / nyq;
      const c = bqCoef(s.type, f0, this.Q.value, this.gain.value);
      response([c[0], c[1], c[2]], [1, c[3], c[4]], nyq, freqs, mag, phase);
    }
  }

  // AnalyserNode (1.11): its data mediad's, asked for when the script reads
  class AnalyserNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const s = makeNode(this, ctx, K.analyser, 0, null, options);
      s.fft = 2048; s.min = -100; s.max = -30; s.tau = 0.8;
      if (options.fftSize !== undefined) this.fftSize = options.fftSize;
      const mn = options.minDecibels === undefined ? -100 : num(options.minDecibels, "minDecibels");
      const mx = options.maxDecibels === undefined ? -30 : num(options.maxDecibels, "maxDecibels");
      if (mn >= mx) throw DE("minDecibels must be less than maxDecibels", "IndexSizeError");
      s.min = mn; s.max = mx;
      if (options.smoothingTimeConstant !== undefined) this.smoothingTimeConstant = options.smoothingTimeConstant;
    }
    get fftSize() { return st(this).fft; }
    set fftSize(v) {
      v = ulong(v);
      if (v < 32 || v > 32768 || (v & (v - 1))) throw DE("fftSize is a power of 2 from 32 to 32768", "IndexSizeError");
      st(this).fft = v;
    }
    get frequencyBinCount() { return st(this).fft / 2; }
    get minDecibels() { return st(this).min; }
    set minDecibels(v) { v = num(v, "minDecibels"); if (v >= st(this).max) throw DE("minDecibels must be less than maxDecibels", "IndexSizeError"); st(this).min = v; }
    get maxDecibels() { return st(this).max; }
    set maxDecibels(v) { v = num(v, "maxDecibels"); if (v <= st(this).min) throw DE("maxDecibels must be more than minDecibels", "IndexSizeError"); st(this).max = v; }
    get smoothingTimeConstant() { return st(this).tau; }
    set smoothingTimeConstant(v) { v = num(v, "smoothingTimeConstant"); if (v < 0 || v > 1) throw DE("smoothingTimeConstant is from 0 to 1", "IndexSizeError"); st(this).tau = v; }
    getFloatFrequencyData(a) {
      if (!(a instanceof Float32Array)) throw new TypeError("not a Float32Array");
      const s = st(this);
      const d = new Float32Array(A("analyser.freq", [s.id, s.fft, s.tau])[1][0]);
      a.set(d.subarray(0, Math.min(a.length, d.length)));
    }
    getByteFrequencyData(a) {
      if (!(a instanceof Uint8Array)) throw new TypeError("not a Uint8Array");
      const s = st(this);
      const d = new Float32Array(A("analyser.freq", [s.id, s.fft, s.tau])[1][0]);
      const n = Math.min(a.length, d.length), k = 255 / (s.max - s.min);
      for (let i = 0; i < n; i++) a[i] = Math.max(0, Math.min(255, Math.floor(k * (d[i] - s.min))));
    }
    getFloatTimeDomainData(a) {
      if (!(a instanceof Float32Array)) throw new TypeError("not a Float32Array");
      const s = st(this);
      const d = new Float32Array(A("analyser.time", [s.id, s.fft])[1][0]);
      a.set(d.subarray(0, Math.min(a.length, d.length)));
    }
    getByteTimeDomainData(a) {
      if (!(a instanceof Uint8Array)) throw new TypeError("not a Uint8Array");
      const s = st(this);
      const d = new Float32Array(A("analyser.time", [s.id, s.fft])[1][0]);
      const n = Math.min(a.length, d.length);
      for (let i = 0; i < n; i++) a[i] = Math.max(0, Math.min(255, Math.floor(128 * (1 + d[i]))));
    }
  }

  // WaveShaperNode (1.32)
  const OVERSAMPLE = ["none", "2x", "4x"];
  class WaveShaperNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const s = makeNode(this, ctx, K.shaper, 0, null, options);
      s.curve = null; s.oversample = "none";
      if (options.curve !== undefined && options.curve !== null) this.curve = Float32Array.from(f32(options.curve));
      if (options.oversample !== undefined) {
        const v = String(options.oversample);
        if (!OVERSAMPLE.includes(v)) throw new TypeError("no OverSampleType " + v);
        this.oversample = v;
      }
    }
    get curve() { return st(this).curve; }
    set curve(c) {
      const s = st(this);
      if (c === null) { s.curve = null; A("node.curve", [s.id]); return; }
      if (!(c instanceof Float32Array)) throw new TypeError("not a Float32Array");
      if (s.curve) throw DE("the curve is set once", "InvalidStateError");
      if (c.length < 2) throw DE("a curve has at least 2 values", "InvalidStateError");
      s.curve = c;
      A("node.curve", [s.id], [Float32Array.from(c)]);
    }
    get oversample() { return st(this).oversample; }
    set oversample(v) {
      v = String(v);
      if (!OVERSAMPLE.includes(v)) return;
      const s = st(this);
      s.oversample = v;
      A("node.set", [s.id, 17, v === "4x" ? 4 : v === "2x" ? 2 : 1]);
    }
  }

  // ConvolverNode (1.19): its response's spectra made in mediad when it
  // is set (normalized then, if asked: 1.19.3), the samples acquired
  // ScriptProcessorNode (1.29, deprecated; Emscripten's SDL2 audio and
  // older pages play through it): mediad gathers its input a buffer at a
  // time; each buffer is an audioprocess event here (a task), its
  // outputBuffer sent back, played two buffers after its input (offline;
  // a realtime context's more: its playbackTime says when)
  class ScriptProcessorNode extends AudioNode {
    constructor() { throw new TypeError("Illegal constructor"); }
    get bufferSize() { return st(this).size; }
    get onaudioprocess() { return st(this).onaudioprocess || null; }
    set onaudioprocess(f) {                      // (dispatch calls it)
      const s = st(this);
      s.onaudioprocess = typeof f === "function" ? f : null;
      listen(this);
    }
    addEventListener(type, f, o) {
      super.addEventListener(type, f, o);
      if (String(type) === "audioprocess" && f) { st(this).listener = true; listen(this); }
    }
  }
  // its script listens (or no longer): mediad keeps its buffers for it
  const listen = node => {
    const s = st(node), on = !!(s.onaudioprocess || s.listener);
    if (on === !!s.listening) return;
    s.listening = on;
    A("node.set", [s.id, 19, on ? 1 : 0]);
    if (on) kick(s.ctx);
  };
  const SP_SIZES = [256, 512, 1024, 2048, 4096, 8192, 16384];
  const makeScript = (ctx, size, nin, nout) => {
    size = size === undefined ? 0 : ulong(size);
    nin = nin === undefined ? 2 : ulong(nin);
    nout = nout === undefined ? 2 : ulong(nout);
    if (size === 0) size = 1024;                 // (the implementation's choice)
    if (!SP_SIZES.includes(size)) throw DE("a bufferSize of 0 or a power of two from 256 to 16384", "IndexSizeError");
    if (nin === 0 && nout === 0) throw DE("no input nor output channels", "IndexSizeError");
    if (nin > 32 || nout > 32) throw DE("more than 32 channels", "IndexSizeError");
    if (size % st(ctx).quantum !== 0) throw DE("a bufferSize not a multiple of the render quantum", "NotSupportedError");
    const node = Reflect.construct(AudioNode, [], ScriptProcessorNode);
    const io = {
      count: nin, mode: "explicit",
      checkCount: v => { if (v !== nin) throw DE("a ScriptProcessorNode's channelCount is fixed", "NotSupportedError"); },
      checkMode: v => { if (v !== "explicit") throw DE("a ScriptProcessorNode's channelCountMode is explicit", "NotSupportedError"); },
    };
    const s = makeNode(node, ctx, K.script, size, io, null);
    s.size = size; s.chans = nout;
    A("node.set", [s.id, 18, nin * 64 + nout]);
    st(ctx).scripts.set(s.id, node);
    return node;
  };
  // the buffers mediad gathered for the context's script processors:
  // their events queued (tasks, in time order), their outputs sent back
  // once dispatched. How many
  const scriptEvents = c => {
    const s = st(c);
    let n = 0;
    if (s.scripts.size === 0) return 0;
    for (;;) {
      const r = A("script.take", [s.id]);
      if (r[0].length < 4) break;
      const [id, frame, nin, size] = r[0];
      const node = s.scripts.get(id);
      if (!node) continue;
      const nout = st(node).chans;
      const input = localBuffer(nin, size, s.rate, r[1].map(b => new Float32Array(b)));
      const output = localBuffer(nout, size, s.rate, Array.from({ length: nout }, () => new Float32Array(size)));
      n++;
      task(() => {
        node.dispatchEvent(new AudioProcessingEvent("audioprocess", { playbackTime: frame / s.rate, inputBuffer: input, outputBuffer: output }));
        const chans = [];
        for (let ch = 0; ch < nout; ch++) chans.push(output.getChannelData(ch));
        try { A("script.put", [id, frame], chans); } catch (e) {}
      });
    }
    return n;
  };

  class ConvolverNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const io = {
        mode: "clamped-max",
        checkCount: v => { if (v > 2) throw DE("a ConvolverNode has at most 2 channels", "NotSupportedError"); },
        checkMode: v => { if (v === "max") throw DE("a ConvolverNode's mode is not max", "NotSupportedError"); },
      };
      const s = makeNode(this, ctx, K.convolver, 0, io, options);
      s.buffer = null;
      s.normalize = !options.disableNormalization;
      if (!s.normalize) A("node.set", [s.id, 16, 0]);
      if (options.buffer !== undefined && options.buffer !== null) this.buffer = options.buffer;
    }
    get buffer() { return st(this).buffer; }
    set buffer(b) {
      const s = st(this);
      if (b === null) { s.buffer = null; A("node.set", [s.id, 7, -1]); return; }
      if (!(b instanceof AudioBuffer)) throw new TypeError("not an AudioBuffer");
      if (![1, 2, 4].includes(b.numberOfChannels)) throw DE("a response of 1, 2 or 4 channels", "NotSupportedError");
      if (b.sampleRate !== st(s.ctx).rate) throw DE("a response at the context's sample rate", "NotSupportedError");
      A("node.set", [s.id, 7, acquire(b)]);
      s.buffer = b;
    }
    get normalize() { return st(this).normalize; }
    set normalize(v) { const s = st(this); s.normalize = !!v; A("node.set", [s.id, 16, s.normalize ? 1 : 0]); }
  }

  // IIRFilterNode (1.21)
  class IIRFilterNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      if (options.feedforward === undefined || options.feedback === undefined) throw new TypeError("feedforward and feedback are required");
      const ff = Float64Array.from(Array.from(options.feedforward, x => num(x, "a coefficient")));
      const fb = Float64Array.from(Array.from(options.feedback, x => num(x, "a coefficient")));
      if (ff.length < 1 || ff.length > 20 || fb.length < 1 || fb.length > 20) throw DE("1 to 20 coefficients", "NotSupportedError");
      if (ff.every(x => x === 0)) throw DE("feedforward is all zeros", "InvalidStateError");
      if (fb[0] === 0) throw DE("feedback[0] is 0", "InvalidStateError");
      const s = makeNode(this, ctx, K.iir, 0, null, options);
      s.ff = ff; s.fb = fb;
      A("node.iir", [s.id], [ff, fb]);
    }
    getFrequencyResponse(freqs, mag, phase) {
      threeArrays(freqs, mag, phase);
      const s = st(this);
      response(Array.from(s.ff, x => x / s.fb[0]), Array.from(s.fb, x => x / s.fb[0]), st(s.ctx).rate / 2, freqs, mag, phase);
    }
  }

  // AudioListener (1.29): its context's, its params mediad's listener's
  class AudioListener {
    constructor() { throw new TypeError("Illegal constructor"); }
    get positionX() { return st(this).p[0]; }
    get positionY() { return st(this).p[1]; }
    get positionZ() { return st(this).p[2]; }
    get forwardX() { return st(this).p[3]; }
    get forwardY() { return st(this).p[4]; }
    get forwardZ() { return st(this).p[5]; }
    get upX() { return st(this).p[6]; }
    get upY() { return st(this).p[7]; }
    get upZ() { return st(this).p[8]; }
    setPosition(x, y, z) { x = fl(x, "x"); y = fl(y, "y"); z = fl(z, "z"); const p = st(this).p; p[0].value = x; p[1].value = y; p[2].value = z; }
    setOrientation(x, y, z, ux, uy, uz) {
      x = fl(x, "x"); y = fl(y, "y"); z = fl(z, "z"); ux = fl(ux, "xUp"); uy = fl(uy, "yUp"); uz = fl(uz, "zUp");
      const p = st(this).p;
      p[3].value = x; p[4].value = y; p[5].value = z; p[6].value = ux; p[7].value = uy; p[8].value = uz;
    }
  }
  const makeListener = (ctx, id) => {
    const l = Object.create(AudioListener.prototype);
    S.set(l, { ctx, id, p: [] });
    [0, 0, 0, 0, 0, -1, 0, 1, 0].forEach((d, i) => st(l).p.push(makeParam(l, i, d, -FLT_MAX, FLT_MAX, "a-rate")));
    return l;
  };

  // PannerNode (1.28)
  const PANNING = ["equalpower", "HRTF"], DISTANCE = ["linear", "inverse", "exponential"];
  class PannerNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const io = {
        mode: "clamped-max",
        checkCount: v => { if (v > 2) throw DE("a PannerNode has at most 2 channels", "NotSupportedError"); },
        checkMode: v => { if (v === "max") throw DE("a PannerNode's mode is not max", "NotSupportedError"); },
      };
      const s = makeNode(this, ctx, K.panner, 0, io, options);
      s.p = [0, 0, 0, 1, 0, 0].map((d, i) => makeParam(this, i, d, -FLT_MAX, FLT_MAX, "a-rate"));
      Object.assign(s, { panning: "equalpower", distance: "inverse", ref: 1, max: 10000, rolloff: 1, cin: 360, cout: 360, cgain: 0 });
      for (const k of ["panningModel", "distanceModel"]) if (options[k] !== undefined) {
        const v = String(options[k]);
        if (!(k === "panningModel" ? PANNING : DISTANCE).includes(v)) throw new TypeError("no " + k + " " + v);
        this[k] = v;
      }
      ["positionX", "positionY", "positionZ", "orientationX", "orientationY", "orientationZ"].forEach((k, i) => initParam(s.p[i], options[k]));
      for (const k of ["refDistance", "maxDistance", "rolloffFactor", "coneInnerAngle", "coneOuterAngle", "coneOuterGain"])
        if (options[k] !== undefined) this[k] = options[k];
    }
    get positionX() { return st(this).p[0]; }
    get positionY() { return st(this).p[1]; }
    get positionZ() { return st(this).p[2]; }
    get orientationX() { return st(this).p[3]; }
    get orientationY() { return st(this).p[4]; }
    get orientationZ() { return st(this).p[5]; }
    get panningModel() { return st(this).panning; }
    set panningModel(v) { v = String(v); if (!PANNING.includes(v)) return; st(this).panning = v; A("node.set", [st(this).id, 8, PANNING.indexOf(v)]); }
    get distanceModel() { return st(this).distance; }
    set distanceModel(v) { v = String(v); if (!DISTANCE.includes(v)) return; st(this).distance = v; A("node.set", [st(this).id, 9, DISTANCE.indexOf(v)]); }
    get refDistance() { return st(this).ref; }
    set refDistance(v) { v = num(v, "refDistance"); if (v < 0) throw new RangeError("refDistance must not be negative"); st(this).ref = v; A("node.set", [st(this).id, 10, v]); }
    get maxDistance() { return st(this).max; }
    set maxDistance(v) { v = num(v, "maxDistance"); if (v <= 0) throw new RangeError("maxDistance must be positive"); st(this).max = v; A("node.set", [st(this).id, 11, v]); }
    get rolloffFactor() { return st(this).rolloff; }
    set rolloffFactor(v) { v = num(v, "rolloffFactor"); if (v < 0) throw new RangeError("rolloffFactor must not be negative"); st(this).rolloff = v; A("node.set", [st(this).id, 12, v]); }
    get coneInnerAngle() { return st(this).cin; }
    set coneInnerAngle(v) { v = num(v, "coneInnerAngle"); st(this).cin = v; A("node.set", [st(this).id, 13, v]); }
    get coneOuterAngle() { return st(this).cout; }
    set coneOuterAngle(v) { v = num(v, "coneOuterAngle"); st(this).cout = v; A("node.set", [st(this).id, 14, v]); }
    get coneOuterGain() { return st(this).cgain; }
    set coneOuterGain(v) { v = num(v, "coneOuterGain"); if (v < 0 || v > 1) throw DE("coneOuterGain is from 0 to 1", "InvalidStateError"); st(this).cgain = v; A("node.set", [st(this).id, 15, v]); }
    // (its arguments converted first, all: one out of range changes none)
    setPosition(x, y, z) { x = fl(x, "x"); y = fl(y, "y"); z = fl(z, "z"); const p = st(this).p; p[0].value = x; p[1].value = y; p[2].value = z; }
    setOrientation(x, y, z) { x = fl(x, "x"); y = fl(y, "y"); z = fl(z, "z"); const p = st(this).p; p[3].value = x; p[4].value = y; p[5].value = z; }
  }

  // DynamicsCompressorNode (1.20): its params k-rate, fixed
  class DynamicsCompressorNode extends AudioNode {
    constructor(ctx, options) {
      super();
      needCtx(ctx);
      options = dict(options, "options");
      const io = {
        mode: "clamped-max",
        checkCount: v => { if (v > 2) throw DE("a DynamicsCompressorNode has at most 2 channels", "NotSupportedError"); },
        checkMode: v => { if (v === "max") throw DE("a DynamicsCompressorNode's mode is not max", "NotSupportedError"); },
      };
      const s = makeNode(this, ctx, K.compressor, 0, io, options);
      s.p = [[-24, -100, 0], [30, 0, 40], [12, 1, 20], [0.003, 0, 1], [0.25, 0, 1]]
        .map(([d, mn, mx], i) => makeParam(this, i, d, mn, mx, "k-rate", true));
      ["threshold", "knee", "ratio", "attack", "release"].forEach((k, i) => initParam(s.p[i], options[k]));
    }
    get threshold() { return st(this).p[0]; }
    get knee() { return st(this).p[1]; }
    get ratio() { return st(this).p[2]; }
    get attack() { return st(this).p[3]; }
    get release() { return st(this).p[4]; }
    get reduction() { return Math.fround(A("node.reduction", [st(this).id])[0][0]); }
  }

  // MediaElementAudioSourceNode (1.22): the element's sound into the graph
  // (its mediad session's, routed by Ariadne, the session's owner)
  const routed = new WeakSet();
  // MediaStreamAudioSourceNode (1.24): a stream's first audio track (by
  // its id's order), the microphone's: mediad's node records while it is
  // there; the track disabled, silence; ended (stop()), the microphone no
  // more its
  const $trackSinks = g.__private("__trackSinks"), $trk = g.__private("__trk");
  class MediaStreamAudioSourceNode extends AudioNode {
    constructor(ctx, options) {
      super();
      if (!(ctx instanceof AudioContext)) throw new TypeError("the first argument is not an AudioContext");
      options = dict(options, "options");
      const stream = options.mediaStream;
      if (!(stream instanceof g.MediaStream)) throw new TypeError("mediaStream is not a MediaStream");
      const tracks = stream.getAudioTracks().sort((a, b) => a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
      if (!tracks.length) throw DE("the stream has no audio track", "InvalidStateError");
      const track = tracks[0];
      // (a call's remote track: its ring's samples, rtcd's; a
      // MediaStreamAudioDestinationNode's: silence, not yet its sound
      // (no ring has token -1); else the microphone's)
      const remote = track[$trk].remote || (track[$trk].feed ? -1 : 0);
      const s = remote ? makeNode(this, ctx, K.rtcsrc, remote, { nin: 0 }, null) : makeNode(this, ctx, K.micsrc, 0, { nin: 0 }, null);
      s.stream = stream;
      if (track.readyState === "ended") A("mic.end", [s.id]);
      else {
        if (!track.enabled) A("mic.mute", [s.id, 1]);
        // (the node gone, its context closed: its hook goes too)
        const sink = { mute: m => { try { A("mic.mute", [s.id, m ? 1 : 0]); } catch (e) { track[$trackSinks].delete(sink); } },
                       end: () => { try { A("mic.end", [s.id]); } catch (e) {} } };
        track[$trackSinks].add(sink);
      }
    }
    get mediaStream() { return st(this).stream; }
  }
  // MediaStreamAudioDestinationNode (1.25): its input, a track's sound:
  // mediad's node writes it (mono, 48 kHz) into the rings of the calls
  // that send the track (webrtc.js: feed(token, on)); no output
  const $feedTrack = g.__private("__feedTrack");
  class MediaStreamAudioDestinationNode extends AudioNode {
    constructor(ctx, options) {
      super();
      if (!(ctx instanceof AudioContext)) throw new TypeError("the first argument is not an AudioContext");
      options = dict(options, "options");
      const s = makeNode(this, ctx, K.streamdst, 0, { nout: 0, mode: "explicit" }, options);
      s.stream = new g.MediaStream([g[$feedTrack]((token, on) => { A("rtc.feed", [s.id, token, on ? 1 : 0]); })]);
    }
    get stream() { return st(this).stream; }
  }
  class MediaElementAudioSourceNode extends AudioNode {
    constructor(ctx, options) {
      super();
      if (!(ctx instanceof AudioContext)) throw new TypeError("the first argument is not an AudioContext");
      options = dict(options, "options");
      const el = options.mediaElement;
      if (!(el instanceof g.HTMLMediaElement)) throw new TypeError("mediaElement is not an HTMLMediaElement");
      if (routed.has(el)) throw DE("this element has a MediaElementAudioSourceNode already", "InvalidStateError");
      const s = makeNode(this, ctx, K.mediasrc, 0, { nin: 0 }, null);
      s.el = el;
      routed.add(el);
      g[$mediaRoute](el, s.id);
    }
    get mediaElement() { return st(this).el; }
  }

  // ---- contexts (1.1, 1.2, 1.3)
  class BaseAudioContext extends g.EventTarget {
    constructor() { if (new.target === BaseAudioContext) throw new TypeError("Illegal constructor"); super(); }
    get destination() { return st(this).dest; }
    get listener() { return st(this).listener; }
    get sampleRate() { return st(this).rate; }
    // (a realtime context's: what mediad has rendered, from its
    // construction when it may play, its state "running" a task later)
    get currentTime() { const s = st(this); if (!s.offline && s.state !== "closed") poll(this); return s.frame / s.rate; }
    get state() { return st(this).state; }
    get renderQuantumSize() { return st(this).quantum; }
    get onstatechange() { return st(this).onstatechange || null; }
    set onstatechange(f) { st(this).onstatechange = typeof f === "function" ? f : null; }  // (dispatch calls it)
    createBuffer(nch, len, rate) { return makeBuffer(new AudioBuffer(key), ulong(nch), ulong(len), fl(rate, "sampleRate")); }
    createBufferSource() { return new AudioBufferSourceNode(this); }
    createConstantSource() { return new ConstantSourceNode(this); }
    createGain() { return new GainNode(this); }
    createDelay(max) { return new DelayNode(this, { maxDelayTime: max === undefined ? 1 : max }); }
    createOscillator() { return new OscillatorNode(this); }
    createStereoPanner() { return new StereoPannerNode(this); }
    createBiquadFilter() { return new BiquadFilterNode(this); }
    createAnalyser() { return new AnalyserNode(this); }
    createWaveShaper() { return new WaveShaperNode(this); }
    createIIRFilter(feedforward, feedback) { return new IIRFilterNode(this, { feedforward, feedback }); }
    createPanner() { return new PannerNode(this); }
    createDynamicsCompressor() { return new DynamicsCompressorNode(this); }
    createConvolver() { return new ConvolverNode(this); }
    createScriptProcessor(size, nin, nout) { return makeScript(this, size, nin, nout); }
    // (1.1.8): the bytes to mediad (the ArrayBuffer detached), decoded and
    // resampled there; the buffer's handle back
    decodeAudioData(data, ok, bad) {
      const rate = st(this).rate;
      const refuse = e => { if (typeof bad === "function") task(() => bad(e)); return Promise.reject(e); };
      if (!fullyActive()) return Promise.reject(DE("the document is not fully active", "InvalidStateError"));
      if (!isArrayBuffer(data)) return Promise.reject(new TypeError("not an ArrayBuffer"));
      if (data.detached === true) return refuse(DE("the ArrayBuffer is detached", "DataCloneError"));
      const bytes = new Uint8Array(data).slice();
      try { if (typeof data.transfer === "function") data.transfer(); } catch (e) {}
      return new Promise((resolve, reject) => task(() => {
        let b;
        try { b = bufferOf(A("decode", [rate], [bytes])[0][0]); }
        catch (e) {
          const err = DE("Unable to decode audio data", "EncodingError");
          if (typeof bad === "function") task(() => bad(err));
          reject(err);
          return;
        }
        if (typeof ok === "function") task(() => ok(b));
        resolve(b);
      }));
    }
    createChannelMerger(n) { return new ChannelMergerNode(this, { numberOfInputs: n === undefined ? 6 : n }); }
    createChannelSplitter(n) { return new ChannelSplitterNode(this, { numberOfOutputs: n === undefined ? 6 : n }); }
    createPeriodicWave(real, imag, constraints) {
      real = f32(real); imag = f32(imag);
      constraints = dict(constraints, "constraints");
      return new PeriodicWave(this, { real, imag, disableNormalization: !!constraints.disableNormalization });
    }
  }
  const makeContext = (c, rate, nch, length) => {
    const r = A("ctx.new", [rate, nch, length])[0];
    const s = { id: r[0], rate, nch, length, frame: 0, quantum: 128, state: "suspended", offline: length > 0, nodes: new Map(), sources: new Map(), scripts: new Map() };
    S.set(c, s);
    const d = Reflect.construct(g.EventTarget, [], AudioDestinationNode);
    S.set(d, { ctx: c, id: r[1], kind: K.dest, nin: 1, nout: 1, count: nch, mode: "explicit", interp: "speakers", conns: new Set(), max: length > 0 ? nch : 2,
      checkCount: v => { if (length > 0 && v !== nch) throw DE("an OfflineAudioContext's destination has its channels", "InvalidStateError"); if (v > (length > 0 ? nch : 2)) throw DE("more than maxChannelCount", "IndexSizeError"); },
      checkMode: v => { if (length > 0 && v !== "explicit") throw DE("an OfflineAudioContext's destination's mode is explicit", "InvalidStateError"); } });
    s.dest = d;
    s.listener = makeListener(c, r[2]);
    return s;
  };
  // the ended sources told: their events, as tasks
  const told = (c, ids) => {
    const s = st(c);
    for (const id of ids) {
      const n = s.sources.get(id);
      if (!n) continue;
      s.sources.delete(id);
      task(() => fire(n, "ended"));
    }
  };
  const poll = c => {
    const s = st(c);
    const r = A("ctx.time", [s.id])[0];
    s.frame = r[0];
    told(c, r.slice(1));
    scriptEvents(c);
  };
  // a realtime context's sources' ends, watched while some play; its
  // script processors' buffers, while their scripts listen (more often)
  const listening = s => { for (const n of s.scripts.values()) if (st(n).listening) return true; return false; };
  const kick = c => {
    const s = st(c);
    if (s.offline || s.watching) return;
    s.watching = true;
    const watch = () => {
      if (s.state === "closed") { s.watching = false; return; }
      poll(c);
      const scripts = listening(s);
      if (s.sources.size === 0 && !scripts) { s.watching = false; return; }
      g.setTimeout(watch, scripts ? 20 : 50);
    };
    g.setTimeout(watch, 20);
  };
  const setState = (c, v) => {
    const s = st(c);
    if (s.state === v) return;
    s.state = v;
    if (v === "running") s.ran = true;
    task(() => fire(c, "statechange"));
  };

  class OfflineAudioContext extends BaseAudioContext {
    constructor(a, b, c) {
      super();
      let nch, len, rate, hint;
      if (typeof a === "object" && a !== null) {
        if (a.length === undefined) throw new TypeError("length is required");
        if (a.sampleRate === undefined) throw new TypeError("sampleRate is required");
        nch = a.numberOfChannels === undefined ? 1 : ulong(a.numberOfChannels);
        len = ulong(a.length); rate = fl(a.sampleRate, "sampleRate");
        hint = a.renderSizeHint;
      }
      else {
        if (arguments.length < 3) throw new TypeError("OfflineAudioContext(numberOfChannels, length, sampleRate)");
        nch = ulong(a); len = ulong(b); rate = fl(c, "sampleRate");
      }
      if (nch < 1 || nch > 32) throw DE("1 to 32 channels", "NotSupportedError");
      if (len < 1) throw DE("a length of at least 1", "NotSupportedError");
      if (rate < 3000 || rate > 768000) throw DE("a sample rate of 3000 to 768000 Hz", "NotSupportedError");
      const quantum = renderSize(hint, rate);
      const s = makeContext(this, rate, nch, len);
      s.quantum = quantum;
      s.suspends = new Map();               // frame -> its promise's resolve
    }
    get length() { return st(this).length; }
    get oncomplete() { return st(this).oncomplete || null; }
    set oncomplete(f) { st(this).oncomplete = typeof f === "function" ? f : null; }  // (dispatch calls it)
    startRendering() {
      const s = st(this);
      if (s.renderStarted) return Promise.reject(DE("startRendering() once only", "InvalidStateError"));
      s.renderStarted = true;
      return new Promise((resolve, reject) => {
        s.resolveRender = resolve;
        setState(this, "running");
        task(() => renderOn(this, reject));
      });
    }
    suspend(t) {
      const s = st(this);
      try { t = num(t, "suspendTime"); } catch (e) { return Promise.reject(e); }
      if (s.state === "closed") return Promise.reject(DE("closed", "InvalidStateError"));
      if (t < 0) return Promise.reject(DE("a negative suspend time", "InvalidStateError"));
      const frame = Math.ceil(t * s.rate / 128) * 128;     // (rounded up to a quantum)
      if (frame >= s.length) return Promise.reject(DE("a suspend time past the end", "InvalidStateError"));
      if (s.renderStarted && frame <= s.frame) return Promise.reject(DE("a suspend time already rendered", "InvalidStateError"));
      if (s.suspends.has(frame)) return Promise.reject(DE("a suspend already at that time", "InvalidStateError"));
      return new Promise(resolve => s.suspends.set(frame, resolve));
    }
    resume() {
      const s = st(this);
      if (!s.renderStarted) return Promise.reject(DE("not rendering yet", "InvalidStateError"));
      if (s.state === "closed") return Promise.reject(DE("closed", "InvalidStateError"));
      if (s.state === "suspended") { setState(this, "running"); task(() => renderOn(this)); }
      return Promise.resolve();
    }
  }
  // an offline context rendered on to its next suspend, or its end
  const renderOn = (c, reject) => {
    const s = st(c);
    const next = [...s.suspends.keys()].filter(f => f >= s.frame).sort((x, y) => x - y)[0];
    let r;
    try { r = A("ctx.render", [s.id, next === undefined ? -1 : next])[0]; }
    catch (e) { if (reject) reject(e); return; }
    s.frame = r[0];
    s.rendered = true;
    told(c, r.slice(2));
    // (stopped at a script processor's buffer: its events, then on)
    if (scriptEvents(c) && !r[1] && (next === undefined || s.frame < next)) { task(() => renderOn(c, reject)); return; }
    if (r[1]) {                              // the end: its buffer
      // (the promise resolved, then statechange and complete: 1.3.4)
      const b = bufferOf(r[1]);
      s.state = "closed";
      task(() => {
        s.resolveRender(b);
        task(() => {
          fire(c, "statechange");
          c.dispatchEvent(new OfflineAudioCompletionEvent("complete", { renderedBuffer: b }));
        });
      });
      return;
    }
    const resolve = s.suspends.get(next);
    if (!resolve) { task(() => renderOn(c, reject)); return; }
    s.suspends.delete(next);
    s.state = "suspended";
    task(() => { fire(c, "statechange"); resolve(); });
  };

  class AudioContext extends BaseAudioContext {
    constructor(options) {
      super();
      options = dict(options, "options");
      let rate = 44100;
      if (options.sampleRate !== undefined) {
        rate = fl(options.sampleRate, "sampleRate");
        if (rate < 3000 || rate > 768000) throw DE("a sample rate of 3000 to 768000 Hz", "NotSupportedError");
      }
      if (options.latencyHint !== undefined && typeof options.latencyHint !== "number") {
        const h = String(options.latencyHint);
        if (!["balanced", "interactive", "playback"].includes(h)) throw new TypeError("no AudioContextLatencyCategory " + h);
      }
      const quantum = renderSize(options.renderSizeHint, options.sampleRate === undefined ? 48000 : rate);
      if (!fullyActive()) throw DE("the document is not fully active", "InvalidStateError");
      const s = makeContext(this, rate, 2, 0);
      s.quantum = quantum;
      // it runs if the page may play sound (the user has used it, or asked
      // for autoplay): rendering starts now, its state "running" in a task
      // (1.2.1: the control message sent); else once resume() is called
      if (allowed()) {
        A("ctx.resume", [s.id]);
        s.starting = true;
        task(() => { if (s.starting) { s.starting = false; setState(this, "running"); } });
      }
    }
    get baseLatency() { return st(this).quantum / st(this).rate; }
    get outputLatency() { return 0.5; }
    get playbackStats() { const s = st(this); return s.stats || (s.stats = makeStats(this)); }
    resume() {
      const s = st(this);
      if (!fullyActive()) return Promise.reject(DE("the document is not fully active", "InvalidStateError"));
      if (s.state === "closed") return Promise.reject(DE("closed", "InvalidStateError"));
      if (!allowed()) return new Promise(() => {});      // (once the user acts: the HTML's rule)
      s.starting = false;
      A("ctx.resume", [s.id]);
      return new Promise(resolve => task(() => { if (s.state !== "closed") setState(this, "running"); resolve(); }));
    }
    suspend() {
      const s = st(this);
      if (!fullyActive()) return Promise.reject(DE("the document is not fully active", "InvalidStateError"));
      if (s.state === "closed") return Promise.reject(DE("closed", "InvalidStateError"));
      s.starting = false;
      A("ctx.suspend", [s.id]);
      return new Promise(resolve => task(() => { if (s.state !== "closed") setState(this, "suspended"); resolve(); }));
    }
    close() {
      const s = st(this);
      if (!fullyActive()) return Promise.reject(DE("the document is not fully active", "InvalidStateError"));
      if (s.state === "closed") return Promise.reject(DE("closed", "InvalidStateError"));
      s.starting = false;
      A("ctx.close", [s.id]);
      return new Promise(resolve => task(() => { setState(this, "closed"); resolve(); }));
    }
    createMediaElementSource(el) { return new MediaElementAudioSourceNode(this, { mediaElement: el }); }
    createMediaStreamSource(stream) { return new MediaStreamAudioSourceNode(this, { mediaStream: stream }); }
    createMediaStreamDestination(options) { return new MediaStreamAudioDestinationNode(this, options); }
    getOutputTimestamp() { const t = this.currentTime; return { contextTime: t, performanceTime: g.performance ? g.performance.now() : 0 }; }
  }
  // renderSizeHint (1.2.2): "default" 128, "hardware" the device's (128
  // here), a number from 1 to 6 seconds' frames. Honored as 128: the
  // engine renders 128-frame quanta (mynos-gyzz.14 to vary)
  const renderSize = (h, rate) => {
    if (h === undefined || h === "default" || h === "hardware") return 128;
    if (typeof h === "string") throw new TypeError("no AudioContextRenderSizeCategory " + h);
    const n = Number(h);
    if (!Number.isFinite(n)) throw new TypeError("renderSizeHint is not finite");
    const v = n >>> 0;                    // (unsigned long: -1 wraps)
    if (v < 1 || v > Math.floor(6 * rate)) throw DE("a renderSizeHint from 1 to 6 seconds' frames", "NotSupportedError");
    return 128;
  };
  // AudioPlaybackStats: the time played; no underruns counted (soundd's
  // ring is rendered ahead); the latencies the context's. Its values the
  // same within a task (run-to-completion): taken once, kept until the
  // microtasks run
  const makeStats = c => {
    let snap = null, reset = null;
    const take = () => {
      if (snap) return snap;
      const s = st(c);
      // (the time played: none before its state is "running", though
      // mediad has rendered ahead from its construction)
      const total = s.state === "closed" ? (s.lastTotal || 0) : s.ran ? c.currentTime : 0;
      s.lastTotal = total;
      const lat = c.baseLatency + c.outputLatency;
      snap = { totalDuration: total, underrunDuration: 0, underrunEvents: 0,
               minimumLatency: total > 0 ? lat : 0, maximumLatency: total > 0 ? lat : 0, averageLatency: total > 0 ? lat : 0 };
      g.queueMicrotask(() => { snap = null; });
      return snap;
    };
    const o = Object.create(AudioPlaybackStats.prototype);
    S.set(o, { take });
    return o;
  };
  class AudioPlaybackStats {
    constructor() { throw new TypeError("Illegal constructor"); }
    get totalDuration() { return st(this).take().totalDuration; }
    get underrunDuration() { return st(this).take().underrunDuration; }
    get underrunEvents() { return st(this).take().underrunEvents; }
    get minimumLatency() { return st(this).take().minimumLatency; }
    get maximumLatency() { return st(this).take().maximumLatency; }
    get averageLatency() { return st(this).take().averageLatency; }
    resetLatency() { st(this).take(); }
    toJSON() { const t = st(this).take(); return Object.assign({}, t); }
  }
  // the relevant global's document fully active (HTML): a frame's, while
  // its iframe element is in its parent's document, and so up
  // an ArrayBuffer of any realm (a frame's script may pass its parent's)
  const abLength = Object.getOwnPropertyDescriptor(ArrayBuffer.prototype, "byteLength").get;
  const isArrayBuffer = x => { try { abLength.call(x); return true; } catch (e) { return false; } };
  const fullyActive = () => {
    try {
      let w = g;
      for (let i = 0; i < 32; i++) {
        const fe = w.frameElement;
        if (fe === null || fe === undefined) return true;
        if (!fe.isConnected) return false;
        w = w.parent;
        if (!w || w === g) return true;
      }
    } catch (e) {}
    return true;
  };
  let autoplay = null;
  const allowed = () => {
    try { if (g.navigator.userActivation.hasBeenActive) return true; } catch (e) {}
    if (autoplay === null) { try { autoplay = g[$dom]("mediaAutoplay", g[$sid])[0] === "1"; } catch (e) { autoplay = false; } }
    return autoplay;
  };

  const ifaces = { BaseAudioContext, AudioContext, OfflineAudioContext, OfflineAudioCompletionEvent, AudioBuffer,
    AudioParam, AudioNode, AudioDestinationNode, AudioScheduledSourceNode, AudioBufferSourceNode, OscillatorNode,
    PeriodicWave, ConstantSourceNode, GainNode, DelayNode, StereoPannerNode, ChannelMergerNode, ChannelSplitterNode,
    BiquadFilterNode, AnalyserNode, WaveShaperNode, IIRFilterNode, AudioListener, PannerNode,
    DynamicsCompressorNode, MediaElementAudioSourceNode, MediaStreamAudioSourceNode, MediaStreamAudioDestinationNode, AudioPlaybackStats, ConvolverNode,
    ScriptProcessorNode, AudioProcessingEvent };
  for (const [n, c] of Object.entries(ifaces)) {
    Object.defineProperty(g, n, { value: c, writable: true, configurable: true, enumerable: false });
    // (WebIDL: attributes and operations enumerable on the prototype)
    for (const k of Object.getOwnPropertyNames(c.prototype)) {
      if (k === "constructor") continue;
      const d = Object.getOwnPropertyDescriptor(c.prototype, k);
      d.enumerable = true;
      Object.defineProperty(c.prototype, k, d);
    }
  }
})();
|js}
