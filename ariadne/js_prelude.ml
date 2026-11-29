(* The DOM's API for a page's scripts, in JavaScript, over jsd's __dom(op,
   ...args) (Dom_api's operations, served by Ariadne): run in each page's
   context before its scripts. Nodes are objects holding a handle (an
   integer as a string), one object a handle (a === b holds, and
   properties put on a node stay). Then __init(url, title) is called;
   after the scripts, Ariadne calls __afterScripts() (DOMContentLoaded,
   load) and __runTimers(ms) (setTimeout, setInterval). *)

let source = {js|
(function () {
  "use strict";
  const raw = globalThis.__dom;
  // the page's session first; the DOM's errors thrown as the DOMExceptions
  // they are ("DOMException:Name:message", or "Name: message")
  const exceptionNames = new Set(["IndexSizeError", "HierarchyRequestError", "WrongDocumentError", "InvalidCharacterError",
    "NoModificationAllowedError", "NotFoundError", "NotSupportedError", "InUseAttributeError", "InvalidStateError",
    "SyntaxError", "InvalidModificationError", "NamespaceError", "InvalidAccessError", "TypeMismatchError", "SecurityError",
    "NetworkError", "AbortError", "URLMismatchError", "QuotaExceededError", "TimeoutError", "InvalidNodeTypeError",
    "DataCloneError", "EncodingError", "NotReadableError", "UnknownError", "ConstraintError", "DataError",
    "TransactionInactiveError", "ReadOnlyError", "VersionError", "OperationError", "NotAllowedError", "OptOutError"]);
  // the operations that change the tree: after them, mutation observers'
  // records (a microtask: the Standard's "notify mutation observers")
  const mutating = new Set(["insert", "replaceChild", "removeChild", "remove", "replaceAll", "setHtml", "insertHtml",
    "setText", "setAttr", "setAttrNS", "removeAttr", "removeAttrNS", "adopt", "setTitle"]);
  let observing = false, notifyQueued = false;   // MutationObserver's (below)
  // the tree's clock: one more at each change a script makes (a same-origin
  // frame's realm shares its parent's): live collections' caches are kept
  // against it
  let clock = { n: 0 };
  const D = (op, ...a) => {
    if (mutating.has(op)) { clock.n++; if (observing) queueNotify(); }
    try { return raw(op, g.__sid, ...a); }
    catch (e) {
      const m = e && typeof e.message === "string" ? e.message : "";
      const k = /^DOMException:(\w+):([\s\S]*)$/.exec(m) || /^(\w+): ([\s\S]*)$/.exec(m);
      if (k && exceptionNames.has(k[1])) throw new g.DOMException(k[2], k[1]);
      throw e;
    }
  };
  const objects = new Map();
  const g = globalThis;

  // a node's object: made here only (internal: its interface's
  // constructor, which a script may not call, lets it be). The type: an
  // element's with its namespace (1: HTML, 1s: SVG, 1m: MathML, 1n: other)
  let internal = false;
  function wrap(h, type, name) {
    let o = objects.get(h);
    if (o) return o;
    const ns = type.length > 1 ? type.slice(1) : "";
    type = parseInt(type);
    internal = true;
    try { o = make(h, type, name, ns); } finally { internal = false; }
    objects.set(h, o);
    return o;
  }
  function make(h, type, name, ns) {
    return type === 1 ? new (interfaceOf(name, ns))(h, type, name)
      : type === 3 ? new Text(h, type, name)
      : type === 8 ? new Comment(h, type, name)
      : type === 9 ? new Document(h, type, name)
      : type === 10 ? new DocumentType(h, type, name)
      : type === 11 ? new DocumentFragment(h, type, name)
      : type === 4 ? new CDATASection(h, type, name)
      : type === 7 ? new ProcessingInstruction(h, type, name)
      : new Node(h, type, name);
  }
  // a node a script makes with new (Text, Comment, DocumentFragment,
  // Document): the node made by the DOM's operation [r], this its object
  function adoptObject(obj, r) {
    obj.__h = r[0]; obj.nodeType = parseInt(r[1]); obj.nodeName = r[2];
    objects.set(r[0], obj);
    return obj;
  }
  // NodeList and HTMLCollection (the DOM Standard's): not arrays; static
  // (querySelectorAll's) or live (childNodes, children, getElementsBy*:
  // their items asked again once the tree changed); indexes, and an
  // HTMLCollection's names, as properties (a proxy)
  class NodeList {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return this.__items().length; }
    item(i) { const a = this.__items(); i = i >>> 0; return i < a.length ? a[i] : null; }
    forEach(f, thisArg) { const a = this.__items(); for (let i = 0; i < a.length; i++) f.call(thisArg, a[i], i, this); }
    keys() { return this.__items().keys(); }
    values() { return this.__items().values(); }
    entries() { return this.__items().entries(); }
    [Symbol.iterator]() { return this.__items().values(); }
  }
  class HTMLCollection {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return this.__items().length; }
    item(i) { const a = this.__items(); i = i >>> 0; return i < a.length ? a[i] : null; }
    namedItem(name) {
      name = String(name);
      if (name === "") return null;
      return this.__items().find(e => e.getAttribute("id") === name || (e.namespaceURI === XHTML_NS && e.getAttribute("name") === name)) || null;
    }
    [Symbol.iterator]() { return this.__items().values(); }
  }
  const XHTML_NS = "http://www.w3.org/1999/xhtml";
  const isIndexKey = k => typeof k === "string" && /^(0|[1-9]\d*)$/.test(k) && +k < 4294967295;
  const collectionNames = t => {
    const out = [];
    for (const e of t.__items()) {
      const id = e.getAttribute("id"), nm = e.namespaceURI === XHTML_NS ? e.getAttribute("name") : null;
      if (id && !out.includes(id)) out.push(id);
      if (nm && !out.includes(nm)) out.push(nm);
    }
    return out;
  };
  function listHandler(named) {
    return {
      get(t, k, r) {
        if (isIndexKey(k)) { const a = t.__items(); return +k < a.length ? a[+k] : undefined; }
        if (named && typeof k === "string" && !(k in t)) { const v = t.namedItem(k); if (v) return v; }
        return Reflect.get(t, k, r);
      },
      has(t, k) {
        if (isIndexKey(k)) return +k < t.__items().length;
        if (named && typeof k === "string" && !(k in t) && t.namedItem(k)) return true;
        return k in t;
      },
      ownKeys(t) {
        const keys = t.__items().map((_, i) => String(i));
        if (named) for (const n of collectionNames(t)) if (!isIndexKey(n)) keys.push(n);
        return keys.concat(Reflect.ownKeys(t));
      },
      getOwnPropertyDescriptor(t, k) {
        if (isIndexKey(k)) { const a = t.__items(); return +k < a.length ? { value: a[+k], enumerable: true, configurable: true, writable: false } : undefined; }
        if (named && typeof k === "string" && !Object.prototype.hasOwnProperty.call(t, k)) {
          const v = t.namedItem(k);
          if (v) return { value: v, enumerable: false, configurable: true, writable: false };
        }
        return Reflect.getOwnPropertyDescriptor(t, k);
      },
      set(t, k, v, r) { if (isIndexKey(k)) return false; return Reflect.set(t, k, v, t); },
      defineProperty(t, k, d) { if (isIndexKey(k)) return false; return Reflect.defineProperty(t, k, d); },
      deleteProperty(t, k) { if (isIndexKey(k)) return !(+k < t.__items().length); return Reflect.deleteProperty(t, k); },
    };
  }
  const nodeListHandler = listHandler(false), collectionHandler = listHandler(true);
  // a collection of kind C: its items from get(), asked once (static) or
  // again after a change of the tree (live)
  function collection(C, get, live) {
    internal = true;
    let t; try { t = new C(); } finally { internal = false; }
    let cache = null, at = -1;
    // live: asked again after the tree changed; "always": at each use (a
    // state that is not the tree's, as options' selectedness)
    Object.defineProperty(t, "__items", { value: live === "always" ? get
      : live ? () => { if (cache === null || at !== clock.n) { cache = get(); at = clock.n; } return cache; }
      : () => cache || (cache = get()) });
    return new Proxy(t, C === HTMLCollection ? collectionHandler : nodeListHandler);
  }
  // the nodes of an operation's answer (handle, type, name triples)
  function nodesOf(r) {
    const out = [];
    for (let i = 0; i + 2 < r.length; i += 3) out.push(wrap(r[i], r[i + 1], r[i + 2]));
    return out;
  }
  function list(r, kind) { const a = nodesOf(r); return collection(kind || NodeList, () => a, false); }
  const elementsOf = r => list(r, HTMLCollection);
  const liveList = (kind, f) => collection(kind, () => nodesOf(f()), true);
  function one(r) { return r.length >= 3 ? wrap(r[0], r[1], r[2]) : null; }
  function boxOf(el) { const r = D("box", el.__h); return r.length ? r.map(Number) : null; }
  function view() { const v = D("viewport").map(Number); return { sx: v[0], sy: v[1], w: v[2], h: v[3], ph: v[4] }; }
  // ---- Geometry Interfaces (points, rectangles, quads, 4x4 matrices) ----
  class DOMRectReadOnly {
    constructor(x = 0, y = 0, w = 0, h = 0) { this.__r = [+x, +y, +w, +h]; }
    get x() { return this.__r[0]; } get y() { return this.__r[1]; }
    get width() { return this.__r[2]; } get height() { return this.__r[3]; }
    get left() { return Math.min(this.x, this.x + this.width); } get right() { return Math.max(this.x, this.x + this.width); }
    get top() { return Math.min(this.y, this.y + this.height); } get bottom() { return Math.max(this.y, this.y + this.height); }
    toJSON() { return { x: this.x, y: this.y, width: this.width, height: this.height, top: this.top, right: this.right, bottom: this.bottom, left: this.left }; }
    static fromRect(r) { r = r || {}; return new this(r.x || 0, r.y || 0, r.width || 0, r.height || 0); }
  }
  class DOMRect extends DOMRectReadOnly {
    get x() { return this.__r[0]; } set x(v) { this.__r[0] = +v; }
    get y() { return this.__r[1]; } set y(v) { this.__r[1] = +v; }
    get width() { return this.__r[2]; } set width(v) { this.__r[2] = +v; }
    get height() { return this.__r[3]; } set height(v) { this.__r[3] = +v; }
  }
  class DOMPointReadOnly {
    constructor(x = 0, y = 0, z = 0, w = 1) { this.__p = [+x, +y, +z, +w]; }
    get x() { return this.__p[0]; } get y() { return this.__p[1]; } get z() { return this.__p[2]; } get w() { return this.__p[3]; }
    static fromPoint(p) { p = p || {}; return new this(p.x || 0, p.y || 0, p.z || 0, p.w === undefined ? 1 : p.w); }
    matrixTransform(m) { return DOMMatrixReadOnly.fromMatrix(m).transformPoint(this); }
    toJSON() { return { x: this.x, y: this.y, z: this.z, w: this.w }; }
  }
  class DOMPoint extends DOMPointReadOnly {
    get x() { return this.__p[0]; } set x(v) { this.__p[0] = +v; }
    get y() { return this.__p[1]; } set y(v) { this.__p[1] = +v; }
    get z() { return this.__p[2]; } set z(v) { this.__p[2] = +v; }
    get w() { return this.__p[3]; } set w(v) { this.__p[3] = +v; }
  }
  class DOMQuad {
    constructor(p1, p2, p3, p4) { this.p1 = DOMPoint.fromPoint(p1); this.p2 = DOMPoint.fromPoint(p2); this.p3 = DOMPoint.fromPoint(p3); this.p4 = DOMPoint.fromPoint(p4); }
    static fromRect(r) { r = r || {}; const x = r.x || 0, y = r.y || 0, w = r.width || 0, h = r.height || 0; return new DOMQuad({ x, y }, { x: x + w, y }, { x: x + w, y: y + h }, { x, y: y + h }); }
    static fromQuad(q) { q = q || {}; return new DOMQuad(q.p1, q.p2, q.p3, q.p4); }
    getBounds() {
      const xs = [this.p1.x, this.p2.x, this.p3.x, this.p4.x], ys = [this.p1.y, this.p2.y, this.p3.y, this.p4.y];
      const l = Math.min(...xs), t = Math.min(...ys);
      return new DOMRect(l, t, Math.max(...xs) - l, Math.max(...ys) - t);
    }
    toJSON() { return { p1: this.p1, p2: this.p2, p3: this.p3, p4: this.p4 }; }
  }
  // a matrix: 16 numbers in column-major order (m11 m12 m13 m14 m21...),
  // as CSS and the Geometry spec have them; is2D kept as the spec says
  const ident = () => [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];
  const mul = (a, b) => {   // a x b, column-major
    const r = new Array(16).fill(0);
    for (let i = 0; i < 4; i++) for (let j = 0; j < 4; j++) {
      let v = 0; for (let k = 0; k < 4; k++) v += a[k * 4 + j] * b[i * 4 + k];
      r[i * 4 + j] = v;
    }
    return r;
  };
  const deg = d => d * Math.PI / 180;
  // a transform list ("translate(10px, 5px) rotate(45deg) matrix(...)") as one matrix
  const parseTransform = text => {
    let m = ident(), is2D = true;
    const t = String(text).trim();
    if (t === "" || t === "none") return { m, is2D };
    const re = /([a-zA-Z0-9]+)\(([^)]*)\)/g;
    let f, seen = 0;
    while ((f = re.exec(t))) {
      seen++;
      const name = f[1].toLowerCase(), args = f[2].split(/[\s,]+/).filter(Boolean);
      const n = i => parseFloat(args[i]) || 0;
      const a = i => { const v = args[i] || "0"; const x = parseFloat(v); return /turn$/.test(v) ? x * 360 : /rad$/.test(v) ? x * 180 / Math.PI : /grad$/.test(v) ? x * 0.9 : x; };
      let o = ident();
      switch (name) {
        case "matrix": o = [n(0), n(1), 0, 0, n(2), n(3), 0, 0, 0, 0, 1, 0, n(4), n(5), 0, 1]; break;
        case "matrix3d": o = args.map((_, i) => n(i)); is2D = false; break;
        case "translate": o[12] = n(0); o[13] = n(1); break;
        case "translatex": o[12] = n(0); break;
        case "translatey": o[13] = n(0); break;
        case "translatez": o[14] = n(0); is2D = false; break;
        case "translate3d": o[12] = n(0); o[13] = n(1); o[14] = n(2); is2D = false; break;
        case "scale": o[0] = n(0); o[5] = args.length > 1 ? n(1) : n(0); break;
        case "scalex": o[0] = n(0); break;
        case "scaley": o[5] = n(0); break;
        case "scale3d": o[0] = n(0); o[5] = n(1); o[10] = n(2); is2D = false; break;
        case "rotate": case "rotatez": { const r = deg(a(0)); o[0] = Math.cos(r); o[1] = Math.sin(r); o[4] = -Math.sin(r); o[5] = Math.cos(r); break; }
        case "skew": o[4] = Math.tan(deg(a(0))); o[1] = Math.tan(deg(a(1))); break;
        case "skewx": o[4] = Math.tan(deg(a(0))); break;
        case "skewy": o[1] = Math.tan(deg(a(0))); break;
        default: throw new g.DOMException("DOMMatrix: cannot parse " + t, "SyntaxError");
      }
      m = mul(m, o);
    }
    if (!seen) throw new g.DOMException("DOMMatrix: cannot parse " + t, "SyntaxError");
    return { m, is2D };
  };
  const names = ["m11", "m12", "m13", "m14", "m21", "m22", "m23", "m24", "m31", "m32", "m33", "m34", "m41", "m42", "m43", "m44"];
  class DOMMatrixReadOnly {
    constructor(init) {
      this.__is2D = true;
      if (init === undefined) this.__m = ident();
      else if (typeof init === "string") { const r = parseTransform(init); this.__m = r.m; this.__is2D = r.is2D; }
      else if (init.length === 6) this.__m = [init[0], init[1], 0, 0, init[2], init[3], 0, 0, 0, 0, 1, 0, init[4], init[5], 0, 1].map(Number);
      else if (init.length === 16) { this.__m = Array.from(init, Number); this.__is2D = false; }
      else throw new TypeError("DOMMatrix: 6 or 16 numbers, or a transform");
    }
    static fromMatrix(o) {
      if (o instanceof DOMMatrixReadOnly) { const r = new this(); r.__m = o.__m.slice(); r.__is2D = o.__is2D; return r; }
      o = o || {};
      const r = new this();
      const v = (k, alt, d) => o[k] !== undefined ? o[k] : o[alt] !== undefined ? o[alt] : d;
      r.__m = [v("m11", "a", 1), v("m12", "b", 0), o.m13 || 0, o.m14 || 0, v("m21", "c", 0), v("m22", "d", 1), o.m23 || 0, o.m24 || 0,
               o.m31 || 0, o.m32 || 0, o.m33 === undefined ? 1 : o.m33, o.m34 || 0, v("m41", "e", 0), v("m42", "f", 0), o.m43 || 0, o.m44 === undefined ? 1 : o.m44];
      r.__is2D = o.is2D !== undefined ? !!o.is2D : !(o.m13 || o.m14 || o.m23 || o.m24 || o.m31 || o.m32 || o.m34 || o.m43 || (o.m33 !== undefined && o.m33 !== 1) || (o.m44 !== undefined && o.m44 !== 1));
      return r;
    }
    static fromFloat32Array(a) { return new this(Array.from(a)); }
    static fromFloat64Array(a) { return new this(Array.from(a)); }
    get a() { return this.__m[0]; } get b() { return this.__m[1]; } get c() { return this.__m[4]; }
    get d() { return this.__m[5]; } get e() { return this.__m[12]; } get f() { return this.__m[13]; }
    get is2D() { return this.__is2D; }
    get isIdentity() { const i = ident(); return this.__m.every((v, k) => v === i[k]); }
    __new(m, is2D) { const r = new DOMMatrix(); r.__m = m; r.__is2D = is2D; return r; }
    multiply(o) { const b = DOMMatrixReadOnly.fromMatrix(o); return this.__new(mul(this.__m, b.__m), this.__is2D && b.__is2D); }
    translate(x = 0, y = 0, z = 0) { const t = ident(); t[12] = x; t[13] = y; t[14] = z; return this.__new(mul(this.__m, t), this.__is2D && !z); }
    scale(sx = 1, sy = sx, sz = 1, ox = 0, oy = 0, oz = 0) {
      const t = ident(); t[0] = sx; t[5] = sy; t[10] = sz;
      return this.translate(ox, oy, oz).multiply(this.__new(t, sz === 1)).translate(-ox, -oy, -oz);
    }
    scaleNonUniform(sx = 1, sy = 1) { return this.scale(sx, sy); }
    scale3d(s = 1, ox = 0, oy = 0, oz = 0) { return this.scale(s, s, s, ox, oy, oz); }
    rotate(rx = 0, ry, rz) {
      if (ry === undefined && rz === undefined) { rz = rx; rx = 0; ry = 0; }
      let m = this;
      if (rz) m = m.rotateAxisAngle(0, 0, 1, rz);
      if (ry) m = m.rotateAxisAngle(0, 1, 0, ry);
      if (rx) m = m.rotateAxisAngle(1, 0, 0, rx);
      return m === this ? this.__new(this.__m.slice(), this.__is2D) : m;
    }
    rotateFromVector(x = 0, y = 0) { return this.rotate(x === 0 && y === 0 ? 0 : Math.atan2(y, x) * 180 / Math.PI); }
    rotateAxisAngle(x = 0, y = 0, z = 0, angle = 0) {
      const len = Math.hypot(x, y, z);
      if (!len) return this.__new(this.__m.slice(), this.__is2D);
      x /= len; y /= len; z /= len;
      const r = deg(angle), s = Math.sin(r / 2), sc = s * Math.cos(r / 2), sq = s * s;
      const t = [1 - 2 * (y * y + z * z) * sq, 2 * (x * y * sq + z * sc), 2 * (x * z * sq - y * sc), 0,
                 2 * (x * y * sq - z * sc), 1 - 2 * (x * x + z * z) * sq, 2 * (y * z * sq + x * sc), 0,
                 2 * (x * z * sq + y * sc), 2 * (y * z * sq - x * sc), 1 - 2 * (x * x + y * y) * sq, 0, 0, 0, 0, 1];
      return this.__new(mul(this.__m, t), this.__is2D && x === 0 && y === 0);
    }
    skewX(a = 0) { const t = ident(); t[4] = Math.tan(deg(a)); return this.__new(mul(this.__m, t), this.__is2D); }
    skewY(a = 0) { const t = ident(); t[1] = Math.tan(deg(a)); return this.__new(mul(this.__m, t), this.__is2D); }
    flipX() { return this.multiply([-1, 0, 0, 1, 0, 0]); }
    flipY() { return this.multiply([1, 0, 0, -1, 0, 0]); }
    inverse() {
      const m = this.__m, inv = new Array(16);
      inv[0] = m[5]*m[10]*m[15] - m[5]*m[11]*m[14] - m[9]*m[6]*m[15] + m[9]*m[7]*m[14] + m[13]*m[6]*m[11] - m[13]*m[7]*m[10];
      inv[4] = -m[4]*m[10]*m[15] + m[4]*m[11]*m[14] + m[8]*m[6]*m[15] - m[8]*m[7]*m[14] - m[12]*m[6]*m[11] + m[12]*m[7]*m[10];
      inv[8] = m[4]*m[9]*m[15] - m[4]*m[11]*m[13] - m[8]*m[5]*m[15] + m[8]*m[7]*m[13] + m[12]*m[5]*m[11] - m[12]*m[7]*m[9];
      inv[12] = -m[4]*m[9]*m[14] + m[4]*m[10]*m[13] + m[8]*m[5]*m[14] - m[8]*m[6]*m[13] - m[12]*m[5]*m[10] + m[12]*m[6]*m[9];
      inv[1] = -m[1]*m[10]*m[15] + m[1]*m[11]*m[14] + m[9]*m[2]*m[15] - m[9]*m[3]*m[14] - m[13]*m[2]*m[11] + m[13]*m[3]*m[10];
      inv[5] = m[0]*m[10]*m[15] - m[0]*m[11]*m[14] - m[8]*m[2]*m[15] + m[8]*m[3]*m[14] + m[12]*m[2]*m[11] - m[12]*m[3]*m[10];
      inv[9] = -m[0]*m[9]*m[15] + m[0]*m[11]*m[13] + m[8]*m[1]*m[15] - m[8]*m[3]*m[13] - m[12]*m[1]*m[11] + m[12]*m[3]*m[9];
      inv[13] = m[0]*m[9]*m[14] - m[0]*m[10]*m[13] - m[8]*m[1]*m[14] + m[8]*m[2]*m[13] + m[12]*m[1]*m[10] - m[12]*m[2]*m[9];
      inv[2] = m[1]*m[6]*m[15] - m[1]*m[7]*m[14] - m[5]*m[2]*m[15] + m[5]*m[3]*m[14] + m[13]*m[2]*m[7] - m[13]*m[3]*m[6];
      inv[6] = -m[0]*m[6]*m[15] + m[0]*m[7]*m[14] + m[4]*m[2]*m[15] - m[4]*m[3]*m[14] - m[12]*m[2]*m[7] + m[12]*m[3]*m[6];
      inv[10] = m[0]*m[5]*m[15] - m[0]*m[7]*m[13] - m[4]*m[1]*m[15] + m[4]*m[3]*m[13] + m[12]*m[1]*m[7] - m[12]*m[3]*m[5];
      inv[14] = -m[0]*m[5]*m[14] + m[0]*m[6]*m[13] + m[4]*m[1]*m[14] - m[4]*m[2]*m[13] - m[12]*m[1]*m[6] + m[12]*m[2]*m[5];
      inv[3] = -m[1]*m[6]*m[11] + m[1]*m[7]*m[10] + m[5]*m[2]*m[11] - m[5]*m[3]*m[10] - m[9]*m[2]*m[7] + m[9]*m[3]*m[6];
      inv[7] = m[0]*m[6]*m[11] - m[0]*m[7]*m[10] - m[4]*m[2]*m[11] + m[4]*m[3]*m[10] + m[8]*m[2]*m[7] - m[8]*m[3]*m[6];
      inv[11] = -m[0]*m[5]*m[11] + m[0]*m[7]*m[9] + m[4]*m[1]*m[11] - m[4]*m[3]*m[9] - m[8]*m[1]*m[7] + m[8]*m[3]*m[5];
      inv[15] = m[0]*m[5]*m[10] - m[0]*m[6]*m[9] - m[4]*m[1]*m[10] + m[4]*m[2]*m[9] + m[8]*m[1]*m[6] - m[8]*m[2]*m[5];
      const det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8] + m[3] * inv[12];
      if (!det) return this.__new(new Array(16).fill(NaN), false);
      return this.__new(inv.map(v => v / det), this.__is2D);
    }
    transformPoint(p) {
      p = p || {};
      const m = this.__m, x = p.x || 0, y = p.y || 0, z = p.z || 0, w = p.w === undefined ? 1 : p.w;
      return new DOMPoint(m[0] * x + m[4] * y + m[8] * z + m[12] * w, m[1] * x + m[5] * y + m[9] * z + m[13] * w,
                          m[2] * x + m[6] * y + m[10] * z + m[14] * w, m[3] * x + m[7] * y + m[11] * z + m[15] * w);
    }
    toFloat32Array() { return new Float32Array(this.__m); }
    toFloat64Array() { return new Float64Array(this.__m); }
    toString() {
      const m = this.__m;
      return this.__is2D ? "matrix(" + [m[0], m[1], m[4], m[5], m[12], m[13]].join(", ") + ")" : "matrix3d(" + m.join(", ") + ")";
    }
    toJSON() { const o = { a: this.a, b: this.b, c: this.c, d: this.d, e: this.e, f: this.f, is2D: this.is2D, isIdentity: this.isIdentity }; names.forEach((k, i) => o[k] = this.__m[i]); return o; }
  }
  names.forEach((k, i) => Object.defineProperty(DOMMatrixReadOnly.prototype, k, { configurable: true, enumerable: true, get() { return this.__m[i]; } }));
  class DOMMatrix extends DOMMatrixReadOnly {
    __self(r) { this.__m = r.__m; this.__is2D = r.__is2D; return this; }
    multiplySelf(o) { return this.__self(this.multiply(o)); }
    preMultiplySelf(o) { return this.__self(DOMMatrixReadOnly.fromMatrix(o).multiply(this)); }
    translateSelf(x, y, z) { return this.__self(this.translate(x, y, z)); }
    scaleSelf(sx, sy, sz, ox, oy, oz) { return this.__self(this.scale(sx, sy, sz, ox, oy, oz)); }
    scale3dSelf(s, ox, oy, oz) { return this.__self(this.scale3d(s, ox, oy, oz)); }
    rotateSelf(x, y, z) { return this.__self(this.rotate(x, y, z)); }
    rotateFromVectorSelf(x, y) { return this.__self(this.rotateFromVector(x, y)); }
    rotateAxisAngleSelf(x, y, z, a) { return this.__self(this.rotateAxisAngle(x, y, z, a)); }
    skewXSelf(a) { return this.__self(this.skewX(a)); }
    skewYSelf(a) { return this.__self(this.skewY(a)); }
    invertSelf() { return this.__self(this.inverse()); }
    setMatrixValue(t) { const r = parseTransform(t); this.__m = r.m; this.__is2D = r.is2D; return this; }
  }
  names.forEach((k, i) => Object.defineProperty(DOMMatrix.prototype, k, { configurable: true, enumerable: true,
    get() { return this.__m[i]; }, set(v) { this.__m[i] = +v; if (![0, 1, 4, 5, 12, 13].includes(i) && +v !== (i === 10 || i === 15 ? 1 : 0)) this.__is2D = false; } }));
  [["a", 0], ["b", 1], ["c", 4], ["d", 5], ["e", 12], ["f", 13]].forEach(([k, i]) => Object.defineProperty(DOMMatrix.prototype, k, { configurable: true, enumerable: true,
    get() { return this.__m[i]; }, set(v) { this.__m[i] = +v; } }));
  function str(v) { return v === null || v === undefined ? "" : String(v); }

  // ---- events (the DOM Standard): listeners with their options, a path
  // from the target up to the window, the capture phase down it, the
  // target, then bubbling up; stopping, cancelling ----
  class EventTarget {
    addEventListener(type, callback, options) {
      if (typeof callback !== "function" && !(callback && typeof callback.handleEvent === "function")) return;
      const o = typeof options === "boolean" ? { capture: options } : (options || {});
      const capture = !!o.capture, signal = o.signal;
      if (signal && signal.aborted) return;
      const l = this.__listeners || (this.__listeners = {});
      const list = l[type] || (l[type] = []);
      if (list.some(x => x.f === callback && x.capture === capture)) return;
      const entry = { f: callback, capture, once: !!o.once, passive: !!o.passive, removed: false };
      list.push(entry);
      if (signal) signal.addEventListener("abort", () => this.removeEventListener(type, callback, { capture }));
    }
    removeEventListener(type, callback, options) {
      const capture = !!(typeof options === "boolean" ? options : options && options.capture);
      const l = this.__listeners && this.__listeners[type];
      if (!l) return;
      for (const x of l) if (x.f === callback && x.capture === capture) x.removed = true;
      this.__listeners[type] = l.filter(x => !x.removed);
    }
    dispatchEvent(ev) {
      if (!(ev instanceof Event)) throw new TypeError("dispatchEvent: not an Event");
      if (ev.__dispatching) throw new g.DOMException("dispatchEvent: the event is being dispatched", "InvalidStateError");
      ev.__dispatching = true;
      ev.__trusted = !!ev.__byUser;
      ev.target = this;
      // the path: the target, its ancestors, the document, the window (not
      // for a load event at a node: the window's own load is another)
      const path = [this];
      if (this !== g) {
        let n = this.parentNode;
        while (n) { path.push(n); n = n.parentNode; }
        if (path[path.length - 1] === g.document && ev.type !== "load") path.push(g);
      }
      ev.__path = path;
      // window.event: the event being dispatched
      const outer = g.__currentEvent;
      g.__currentEvent = ev;
      const invoke = (n, phase) => {
        ev.currentTarget = n;
        ev.eventPhase = n === this ? 2 : phase;
        const l = n.__listeners && n.__listeners[ev.type];
        if (l) for (const x of l.slice()) {
          if (x.removed) continue;
          if (phase === 1 && !x.capture && n !== this) continue;
          if (phase === 3 && x.capture) continue;
          if (n === this && ((phase === 1) !== x.capture)) continue;
          if (x.once) n.removeEventListener(ev.type, x.f, { capture: x.capture });
          ev.__passive = x.passive;
          try { typeof x.f === "function" ? x.f.call(n, ev) : x.f.handleEvent(ev); }
          catch (e) { console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
          ev.__passive = false;
          if (ev.__stopNow) return;
        }
        // the event handler (onclick, onload...): with the bubbling listeners
        if (phase !== 1) {
          const on = n["on" + ev.type];
          if (typeof on === "function") {
            try { if (on.call(n, ev) === false) ev.preventDefault(); } catch (e) { console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
          } else if (n.nodeType === 1 && typeof n.getAttribute === "function") {
            const code = n.getAttribute("on" + ev.type);
            if (code) {
              try { if (new Function("event", code).call(n, ev) === false) ev.preventDefault(); }
              catch (e) { console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
            }
          }
        }
      };
      // capture: from the window down to the target (the target's capture
      // listeners there); then the target's others; then bubbling up
      for (let i = path.length - 1; i >= 0 && !ev.__stopped; i--) invoke(path[i], 1);
      if (!ev.__stopped) invoke(this, 3);
      if (ev.bubbles) for (let i = 1; i < path.length && !ev.__stopped; i++) invoke(path[i], 3);
      ev.__dispatching = false;
      g.__currentEvent = outer;
      ev.eventPhase = 0; ev.currentTarget = null; ev.__path = null;
      ev.__stopped = false; ev.__stopNow = false;
      return !ev.defaultPrevented;
    }
  }

  const pageStart = Date.now();
  class Event {
    constructor(type, init) {
      if (type === undefined) throw new TypeError("Event: a type is needed");
      init = init || {};
      this.type = String(type); this.bubbles = !!init.bubbles; this.cancelable = !!init.cancelable;
      this.composed = !!init.composed;
      this.defaultPrevented = false; this.target = null; this.currentTarget = null; this.eventPhase = 0;
      this.timeStamp = typeof performance === "object" ? performance.now() : Date.now() - pageStart;
    }
    get isTrusted() { return !!this.__trusted; }
    get srcElement() { return this.target; }
    get returnValue() { return !this.defaultPrevented; }
    set returnValue(v) { if (!v) this.preventDefault(); }
    get cancelBubble() { return !!this.__stopped; }
    set cancelBubble(v) { if (v) this.__stopped = true; }
    preventDefault() { if (this.cancelable && !this.__passive) this.defaultPrevented = true; }
    stopPropagation() { this.__stopped = true; }
    stopImmediatePropagation() { this.__stopped = true; this.__stopNow = true; }
    composedPath() { return this.__path ? this.__path.slice() : []; }
    initEvent(type, bubbles, cancelable) {
      if (this.__dispatching) return;
      this.type = String(type); this.bubbles = !!bubbles; this.cancelable = !!cancelable;
      this.defaultPrevented = false; this.__stopped = false; this.__stopNow = false;
    }
  }
  for (const [k, v] of [["NONE", 0], ["CAPTURING_PHASE", 1], ["AT_TARGET", 2], ["BUBBLING_PHASE", 3]]) {
    Object.defineProperty(Event, k, { value: v, enumerable: true });
    Object.defineProperty(Event.prototype, k, { value: v, enumerable: true });
  }
  // the events' family (UI Events, Pointer Events, HTML): their fields
  const initOf = (init, k, d) => init && init[k] !== undefined ? init[k] : d;
  class UIEvent extends Event {
    constructor(type, init) { super(type, init); this.view = initOf(init, "view", null); this.detail = initOf(init, "detail", 0); this.which = initOf(init, "which", 0); }
  }
  const modifiers = ["ctrlKey", "shiftKey", "altKey", "metaKey"];
  const modifierState = function (k) { return { Control: this.ctrlKey, Shift: this.shiftKey, Alt: this.altKey, Meta: this.metaKey }[k] || false; };
  class MouseEvent extends UIEvent {
    constructor(type, init) {
      super(type, init);
      for (const k of ["screenX", "screenY", "clientX", "clientY", "button", "buttons", "movementX", "movementY"]) this[k] = initOf(init, k, 0);
      for (const k of modifiers) this[k] = !!initOf(init, k, false);
      this.relatedTarget = initOf(init, "relatedTarget", null);
      if (!init || init.which === undefined) this.which = this.button + 1;
    }
    get x() { return this.clientX; } get y() { return this.clientY; }
    get pageX() { return this.clientX + (g.scrollX || 0); } get pageY() { return this.clientY + (g.scrollY || 0); }
    get offsetX() { const t = this.target; const r = t && t.getBoundingClientRect ? t.getBoundingClientRect() : null; return r ? this.clientX - r.left : this.clientX; }
    get offsetY() { const t = this.target; const r = t && t.getBoundingClientRect ? t.getBoundingClientRect() : null; return r ? this.clientY - r.top : this.clientY; }
    get layerX() { return this.offsetX; } get layerY() { return this.offsetY; }
    getModifierState(k) { return modifierState.call(this, k); }
    initMouseEvent(type, bubbles, cancelable, view, detail, sx, sy, cx, cy, ctrl, alt, shift, meta, button, related) {
      this.initEvent(type, bubbles, cancelable);
      Object.assign(this, { view, detail, screenX: sx, screenY: sy, clientX: cx, clientY: cy, ctrlKey: !!ctrl, altKey: !!alt,
                            shiftKey: !!shift, metaKey: !!meta, button, relatedTarget: related || null });
    }
  }
  class PointerEvent extends MouseEvent {
    constructor(type, init) {
      super(type, init);
      this.pointerId = initOf(init, "pointerId", 0); this.width = initOf(init, "width", 1); this.height = initOf(init, "height", 1);
      this.pressure = initOf(init, "pressure", 0); this.tangentialPressure = initOf(init, "tangentialPressure", 0);
      this.tiltX = initOf(init, "tiltX", 0); this.tiltY = initOf(init, "tiltY", 0); this.twist = initOf(init, "twist", 0);
      this.altitudeAngle = initOf(init, "altitudeAngle", Math.PI / 2); this.azimuthAngle = initOf(init, "azimuthAngle", 0);
      this.pointerType = initOf(init, "pointerType", ""); this.isPrimary = !!initOf(init, "isPrimary", false);
    }
    getCoalescedEvents() { return []; } getPredictedEvents() { return []; }
  }
  class WheelEvent extends MouseEvent {
    constructor(type, init) {
      super(type, init);
      this.deltaX = initOf(init, "deltaX", 0); this.deltaY = initOf(init, "deltaY", 0); this.deltaZ = initOf(init, "deltaZ", 0);
      this.deltaMode = initOf(init, "deltaMode", 0);
    }
  }
  for (const [k, v] of [["DOM_DELTA_PIXEL", 0], ["DOM_DELTA_LINE", 1], ["DOM_DELTA_PAGE", 2]]) {
    Object.defineProperty(WheelEvent, k, { value: v, enumerable: true });
    Object.defineProperty(WheelEvent.prototype, k, { value: v, enumerable: true });
  }
  class KeyboardEvent extends UIEvent {
    constructor(type, init) {
      super(type, init);
      this.key = initOf(init, "key", ""); this.code = initOf(init, "code", ""); this.location = initOf(init, "location", 0);
      for (const k of modifiers) this[k] = !!initOf(init, k, false);
      this.repeat = !!initOf(init, "repeat", false); this.isComposing = !!initOf(init, "isComposing", false);
      this.charCode = initOf(init, "charCode", 0); this.keyCode = initOf(init, "keyCode", 0);
      if (!init || init.which === undefined) this.which = this.keyCode || this.charCode;
    }
    getModifierState(k) { return modifierState.call(this, k); }
    initKeyboardEvent(type, bubbles, cancelable, view, key, location, ctrl, alt, shift, meta) {
      this.initEvent(type, bubbles, cancelable);
      Object.assign(this, { view, key, location, ctrlKey: !!ctrl, altKey: !!alt, shiftKey: !!shift, metaKey: !!meta });
    }
  }
  for (const [k, v] of [["DOM_KEY_LOCATION_STANDARD", 0], ["DOM_KEY_LOCATION_LEFT", 1], ["DOM_KEY_LOCATION_RIGHT", 2], ["DOM_KEY_LOCATION_NUMPAD", 3]]) {
    Object.defineProperty(KeyboardEvent, k, { value: v, enumerable: true });
    Object.defineProperty(KeyboardEvent.prototype, k, { value: v, enumerable: true });
  }
  class FocusEvent extends UIEvent { constructor(type, init) { super(type, init); this.relatedTarget = initOf(init, "relatedTarget", null); } }
  class InputEvent extends UIEvent {
    constructor(type, init) {
      super(type, init); this.data = initOf(init, "data", null); this.inputType = initOf(init, "inputType", "");
      this.isComposing = !!initOf(init, "isComposing", false); this.dataTransfer = initOf(init, "dataTransfer", null);
    }
    getTargetRanges() { return []; }
  }
  class CompositionEvent extends UIEvent {
    constructor(type, init) { super(type, init); this.data = initOf(init, "data", ""); }
    initCompositionEvent(type, bubbles, cancelable, view, data) { this.initEvent(type, bubbles, cancelable); this.view = view; this.data = data; }
  }
  const simpleEvent = (name, fields) => ({ [name]: class extends Event {
    constructor(type, init) { super(type, init); for (const [k, d] of fields) this[k] = initOf(init, k, d); }
  } })[name];
  const HashChangeEvent = simpleEvent("HashChangeEvent", [["oldURL", ""], ["newURL", ""]]);
  const PopStateEvent = simpleEvent("PopStateEvent", [["state", null], ["hasUAVisualTransition", false]]);
  const PageTransitionEvent = simpleEvent("PageTransitionEvent", [["persisted", false]]);
  const SubmitEvent = simpleEvent("SubmitEvent", [["submitter", null]]);
  const FormDataEvent = simpleEvent("FormDataEvent", [["formData", null]]);
  const ProgressEvent = simpleEvent("ProgressEvent", [["lengthComputable", false], ["loaded", 0], ["total", 0]]);
  const ErrorEvent = simpleEvent("ErrorEvent", [["message", ""], ["filename", ""], ["lineno", 0], ["colno", 0], ["error", null]]);
  const StorageEvent = simpleEvent("StorageEvent", [["key", null], ["oldValue", null], ["newValue", null], ["url", ""], ["storageArea", null]]);
  const ToggleEvent = simpleEvent("ToggleEvent", [["oldState", ""], ["newState", ""], ["source", null]]);
  const MediaQueryListEvent = simpleEvent("MediaQueryListEvent", [["media", ""], ["matches", false]]);
  const TransitionEvent = simpleEvent("TransitionEvent", [["propertyName", ""], ["elapsedTime", 0], ["pseudoElement", ""]]);
  const AnimationEvent = simpleEvent("AnimationEvent", [["animationName", ""], ["elapsedTime", 0], ["pseudoElement", ""]]);
  const BeforeUnloadEvent = simpleEvent("BeforeUnloadEvent", [["returnValue", ""]]);
  const DragEvent = ({ DragEvent: class extends MouseEvent { constructor(t, i) { super(t, i); this.dataTransfer = initOf(i, "dataTransfer", null); } } }).DragEvent;
  const ClipboardEvent = simpleEvent("ClipboardEvent", [["clipboardData", null]]);
  const CloseEvent = simpleEvent("CloseEvent", [["wasClean", false], ["code", 0], ["reason", ""]]);
  const eventFamily = { UIEvent, MouseEvent, PointerEvent, WheelEvent, KeyboardEvent, FocusEvent, InputEvent, CompositionEvent,
    HashChangeEvent, PopStateEvent, PageTransitionEvent, SubmitEvent, FormDataEvent, ProgressEvent, ErrorEvent, StorageEvent,
    ToggleEvent, MediaQueryListEvent, TransitionEvent, AnimationEvent, BeforeUnloadEvent, DragEvent, ClipboardEvent, CloseEvent };
  class CustomEvent extends Event { constructor(type, init) { super(type, init); this.detail = init ? init.detail : null; } }
  class MessageEvent extends Event {
    constructor(type, init) {
      super(type, init); init = init || {};
      this.data = init.data === undefined ? null : init.data; this.origin = init.origin || "";
      this.lastEventId = init.lastEventId || ""; this.source = init.source || null; this.ports = init.ports || [];
    }
  }

  // ---- scripts put in the page by scripts (the HTML Standard): an inline
  // one runs as it is put in; one with a src is fetched from then (Ariadne
  // fetches ahead) and runs when its answer is in: an async one (those
  // scripts make are, unless told not) as soon as it is, those not async
  // in the order they were put in; then its load (or error) event. Never
  // twice, and not those innerHTML made ----
  const jsTypes = ["", "text/javascript", "application/javascript", "application/ecmascript", "text/ecmascript",
                   "application/x-javascript"];
  const waitingAsync = new Set(), waitingOrdered = [];
  let polling = false;
  function execute(s, code, failed, src) {
    if (!failed) {
      const before = g.__currentScript;
      g.__currentScript = s;
      try { (0, eval)(code); }
      catch (e) { console.error("script " + (src || "inline") + ": " + String(e) + (e && e.stack ? "\n" + e.stack : "")); }
      g.__currentScript = before;
    }
    if (src !== null) s.dispatchEvent(new Event(failed ? "error" : "load"));
  }
  function fetchAndRun(s) {
    let code, failed = false;
    try {
      const r = request("GET", s.__url, null, null, "script");
      if (r.status >= 400) failed = true; else code = r.body;
    } catch (e) { failed = true; console.warn("script " + s.__url + ": " + (e && e.message)); }
    execute(s, code, failed, s.__url);
  }
  const isReady = s => D("ready", s.__url)[0] === "1";
  function poll() {
    if (polling) return;
    polling = true;
    g.setTimeout(function tick() {
      polling = false;
      for (const s of [...waitingAsync]) if (isReady(s)) { waitingAsync.delete(s); fetchAndRun(s); }
      while (waitingOrdered.length && isReady(waitingOrdered[0])) fetchAndRun(waitingOrdered.shift());
      if (waitingAsync.size || waitingOrdered.length) { polling = true; g.setTimeout(tick, 20); }
    }, 0);
  }
  function runScript(s) {
    if (s.__started) return;
    s.__started = true;
    const type = (s.getAttribute("type") || "").trim().toLowerCase();
    if (!jsTypes.includes(type)) return;
    const src = s.getAttribute("src");
    if (src === null) { execute(s, s.textContent, false, null); return; }
    try { s.__url = new URL(src, (g.document && g.document.baseURI) || g.location.href).href; }
    catch (e) { g.setTimeout(() => s.dispatchEvent(new Event("error")), 0); return; }
    D("prefetch", s.__url);
    if (s.async) waitingAsync.add(s); else waitingOrdered.push(s);
    poll();
  }
  // a node about to be put in: its scripts (a fragment's, before it
  // empties into the page); then, once in, run if it is in the page now
  function scriptsOf(n) {
    if (n.nodeType === 1 && n.nodeName === "SCRIPT") return [n];
    if (n.nodeType === 1 || n.nodeType === 11) return nodesOf(D("queryAll", n.__h, "script"));
    return [];
  }
  function inserted(scripts) {
    const todo = scripts.filter(s => !s.__started);
    if (todo.length && todo[0].isConnected) todo.forEach(runScript);
  }
  function markStarted(el) { for (const s of list(D("queryAll", el.__h, "script"))) s.__started = true; }

  // the DOM's nodes: their objects over Ariadne's tree (a handle each);
  // their members the DOM Standard's, below ("the DOM Standard's core")
  class Node extends EventTarget {
    constructor(h, type, name) { super(); if (constructed(this)) return; this.__h = h; this.nodeType = type; this.nodeName = name; }
    get parentNode() { return one(D("parent", this.__h)); }
    get childNodes() { return this.__cn || (this.__cn = liveList(NodeList, () => D("children", this.__h))); }
    get firstChild() { return this.childNodes.item(0); }
    get lastChild() { const c = this.childNodes; return c.item(c.length - 1); }
    get nextSibling() { return one(D("next", this.__h)); }
    get previousSibling() { return one(D("prev", this.__h)); }
  }
  const XHTML = "http://www.w3.org/1999/xhtml";
  const nodeConstants = [["ELEMENT_NODE", 1], ["ATTRIBUTE_NODE", 2], ["TEXT_NODE", 3], ["CDATA_SECTION_NODE", 4],
    ["ENTITY_REFERENCE_NODE", 5], ["ENTITY_NODE", 6], ["PROCESSING_INSTRUCTION_NODE", 7], ["COMMENT_NODE", 8],
    ["DOCUMENT_NODE", 9], ["DOCUMENT_TYPE_NODE", 10], ["DOCUMENT_FRAGMENT_NODE", 11], ["NOTATION_NODE", 12],
    ["DOCUMENT_POSITION_DISCONNECTED", 1], ["DOCUMENT_POSITION_PRECEDING", 2], ["DOCUMENT_POSITION_FOLLOWING", 4],
    ["DOCUMENT_POSITION_CONTAINS", 8], ["DOCUMENT_POSITION_CONTAINED_BY", 16], ["DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC", 32]];
  for (const [k, v] of nodeConstants) {
    Object.defineProperty(Node, k, { value: v, enumerable: true });
    Object.defineProperty(Node.prototype, k, { value: v, enumerable: true });
  }
  const ancestors = n => { const a = []; for (; n; n = n.parentNode) a.push(n); return a; };
  // CharacterData (Text, Comment, ProcessingInstruction): its data
  class CharacterData extends Node {
    get previousElementSibling() { let n = this.previousSibling; while (n && n.nodeType !== 1) n = n.previousSibling; return n; }
    get nextElementSibling() { let n = this.nextSibling; while (n && n.nodeType !== 1) n = n.nextSibling; return n; }
  }
  // the nodes a script may make with new: in the window's document
  class Text extends CharacterData {
    constructor(...a) {
      const user = !internal; super(...a);
      if (user) adoptObject(this, D("createText", g.document.__h, a.length && a[0] !== undefined ? String(a[0]) : ""));
    }
    get wholeText() {
      let a = this; while (a.previousSibling && a.previousSibling.nodeType === 3) a = a.previousSibling;
      let t = ""; for (let n = a; n && n.nodeType === 3; n = n.nextSibling) t += n.data;
      return t;
    }
    get assignedSlot() { return null; }
  }
  class CDATASection extends Text {}
  class Comment extends CharacterData {
    constructor(...a) {
      const user = !internal; super(...a);
      if (user) adoptObject(this, D("createComment", g.document.__h, a.length && a[0] !== undefined ? String(a[0]) : ""));
    }
  }
  class ProcessingInstruction extends CharacterData { get target() { return this.nodeName; } }
  class DocumentType extends Node {}
  class DocumentFragment extends Node {
    constructor(...a) {
      const user = !internal; super(...a);
      if (user) adoptObject(this, D("createFragment", g.document.__h));
    }
    getElementById(id) { return one(D("byId", this.__h, String(id))); }
    querySelector(s) { return one(D("query", this.__h, String(s))); }
    querySelectorAll(s) { return list(D("queryAll", this.__h, String(s))); }
  }

  function camelToKebab(k) { return k.replace(/[A-Z]/g, c => "-" + c.toLowerCase()); }
  // CSSStyleDeclaration (CSSOM §6.6): a declaration block, its values the
  // grammar's (Cssgrammar: an invalid one is not set), serialized; an
  // element's inline style is its style attribute's (parsed at each use,
  // written back); a computed style is the cascade's, read-only
  let cssProps = null;
  function cssPropertyList() {
    if (!cssProps) {
      const r = D("cssProperties");
      cssProps = new Map();
      for (let i = 0; i + 1 < r.length; i += 2) cssProps.set(r[i], r[i + 1] ? r[i + 1].split(" ") : []);
    }
    return cssProps;
  }
  const webkitAliases = new Set(["align-content", "align-items", "align-self", "animation", "animation-delay", "animation-direction",
    "animation-duration", "animation-fill-mode", "animation-iteration-count", "animation-name", "animation-play-state",
    "animation-timing-function", "appearance", "backface-visibility", "background-clip", "background-origin", "background-size",
    "border-bottom-left-radius", "border-bottom-right-radius", "border-image", "border-radius", "border-top-left-radius",
    "border-top-right-radius", "box-shadow", "box-sizing", "filter", "flex", "flex-basis", "flex-direction", "flex-flow",
    "flex-grow", "flex-shrink", "flex-wrap", "justify-content", "mask", "mask-clip", "mask-composite", "mask-image",
    "mask-origin", "mask-position", "mask-repeat", "mask-size", "order", "perspective", "perspective-origin", "text-size-adjust",
    "transform", "transform-origin", "transform-style", "transition", "transition-delay", "transition-duration",
    "transition-property", "transition-timing-function", "user-select"]);
  const supportedProperty = p => p.startsWith("--") || cssPropertyList().has(p)
    || (p.startsWith("-webkit-") && webkitAliases.has(p.slice(8)));
  const normProperty = p => { p = String(p); return p.startsWith("--") ? p : p.toLowerCase(); };
  const camel = p => p.replace(/-([a-z])/g, (m, c) => c.toUpperCase());
  class CSSStyleDeclaration {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    // its declarations: [{ name, value, important }]
    __decls() {
      if (this.__computed) return [];
      if (this.__el) {
        const r = D("cssParseDecls", this.__el.getAttribute("style") || "");
        const out = [];
        for (let i = 0; i + 2 < r.length; i += 3) {
          const d = { name: r[i], value: r[i + 1], important: r[i + 2] === "1" };
          const j = out.findIndex(x => x.name === d.name);
          if (j >= 0) out.splice(j, 1);
          out.push(d);
        }
        return out;
      }
      return this.__list || (this.__list = []);
    }
    __write(decls) {
      if (this.__el) this.__el.setAttribute("style", serializeDecls(decls));
      else { this.__list = decls; if (this.__changed) this.__changed(); }
    }
    __writable() { if (this.__computed || this.__readonly) throw new g.DOMException("this declaration block is read-only", "NoModificationAllowedError"); }
    get cssText() { return this.__computed ? "" : serializeDecls(this.__decls()); }
    set cssText(v) {
      this.__writable();
      const r = D("cssParseDecls", v === null ? "" : String(v)), out = [];
      for (let i = 0; i + 2 < r.length; i += 3) {
        const d = { name: r[i], value: r[i + 1], important: r[i + 2] === "1" };
        const j = out.findIndex(x => x.name === d.name);
        if (j >= 0) out.splice(j, 1);
        out.push(d);
      }
      this.__write(out);
    }
    get length() { return this.__computed ? computedNames().length : this.__decls().length; }
    item(i) {
      i = i >>> 0;
      if (this.__computed) return computedNames()[i] || "";
      const d = this.__decls()[i]; return d ? d.name : "";
    }
    getPropertyValue(p) {
      p = normProperty(p);
      if (this.__computed) return supportedProperty(p) ? (D("computed", this.__computed.__h, p)[0] || "") : "";
      const d = this.__decls().find(x => x.name === p); return d ? d.value : "";
    }
    getPropertyPriority(p) {
      p = normProperty(p);
      const d = this.__decls().find(x => x.name === p); return d && d.important ? "important" : "";
    }
    setProperty(p, value, priority = "") {
      this.__writable();
      p = normProperty(p);
      if (!supportedProperty(p)) return;
      value = value === null ? "" : String(value);
      if (value === "") { this.removeProperty(p); return; }
      priority = String(priority);
      if (priority !== "" && priority.toLowerCase() !== "important") return;
      const r = D("cssParseValue", p, value);
      if (!r.length) return;
      const decls = this.__decls(), d = { name: p, value: r[0], important: priority !== "" };
      const i = decls.findIndex(x => x.name === p);
      if (i >= 0) decls[i] = d; else decls.push(d);
      this.__write(decls);
    }
    removeProperty(p) {
      this.__writable();
      p = normProperty(p);
      const decls = this.__decls(), i = decls.findIndex(x => x.name === p);
      if (i < 0) return "";
      const v = decls[i].value;
      decls.splice(i, 1);
      this.__write(decls);
      return v;
    }
    get cssFloat() { return this.getPropertyValue("float"); }
    set cssFloat(v) { this.setProperty("float", v === null ? "" : v); }
    get parentRule() { return this.__rule || null; }
    *[Symbol.iterator]() { for (let i = 0; i < this.length; i++) yield this.item(i); }
  }
  const serializeDecls = decls => decls.map(d => d.name + ": " + d.value + (d.important ? " !important" : "") + ";").join(" ");
  let computedList = null;
  const computedNames = () => computedList || (computedList = [...cssPropertyList().keys()].filter(n => !n.startsWith("-")).sort());
  // every property's attributes (marginTop, margin-top, webkitTransform...)
  // on the prototype, made with the first declaration block
  let accessorsMade = false;
  function makeAccessors() {
    if (accessorsMade) return;
    accessorsMade = true;
    const define = (attr, name) => {
      if (attr in CSSStyleDeclaration.prototype) return;
      Object.defineProperty(CSSStyleDeclaration.prototype, attr, { configurable: true, enumerable: true,
        get() { return this.getPropertyValue(name); },
        set(v) { this.setProperty(name, v === null ? "" : v); } });
    };
    for (const [name, attrs] of cssPropertyList()) { define(name, name); define(camel(name), name); for (const a of attrs) define(a, name); }
    for (const a of webkitAliases) { const n = "-webkit-" + a; define(n, n); define("webkit" + camel("-" + a), n); define(camel(n), n); }
  }
  function declarationBlock(o) {
    makeAccessors();
    internal = true;
    let d; try { d = new CSSStyleDeclaration(); } finally { internal = false; }
    return Object.assign(d, o);
  }

  // DOMTokenList (the DOM Standard's §7.1): an attribute's tokens, an
  // ordered set (parsed at each use: the attribute is the truth), written
  // back by the update steps; one object an element and attribute
  const tokenSet = v => { const out = []; for (const t of (v || "").split(/[\t\n\f\r ]+/)) if (t && !out.includes(t)) out.push(t); return out; };
  function checkToken(t) {
    if (t === "") throw new g.DOMException("an empty token", "SyntaxError");
    if (/[\t\n\f\r ]/.test(t)) throw new g.DOMException("a token with whitespace", "InvalidCharacterError");
  }
  class DOMTokenList {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get __set() { return tokenSet(this.__el.getAttribute(this.__attr)); }
    __update(set) {
      if (!this.__el.hasAttribute(this.__attr) && set.length === 0) return;
      this.__el.setAttribute(this.__attr, set.join(" "));
    }
    get length() { return this.__set.length; }
    item(i) { const l = this.__set; i = i >>> 0; return i < l.length ? l[i] : null; }
    contains(t) { return this.__set.includes(String(t)); }
    add(...ts) {
      ts = ts.map(String); ts.forEach(checkToken);
      const set = this.__set;
      for (const t of ts) if (!set.includes(t)) set.push(t);
      this.__update(set);
    }
    remove(...ts) {
      ts = ts.map(String); ts.forEach(checkToken);
      this.__update(this.__set.filter(t => !ts.includes(t)));
    }
    toggle(t, force) {
      t = String(t); checkToken(t);
      const set = this.__set;
      if (set.includes(t)) {
        if (force === undefined || !force) { this.__update(set.filter(x => x !== t)); return false; }
        return true;
      }
      if (force === undefined || force) { set.push(t); this.__update(set); return true; }
      return false;
    }
    replace(t, n) {
      t = String(t); n = String(n);
      if (t === "" || n === "") throw new g.DOMException("an empty token", "SyntaxError");
      if (/[\t\n\f\r ]/.test(t) || /[\t\n\f\r ]/.test(n)) throw new g.DOMException("a token with whitespace", "InvalidCharacterError");
      const set = this.__set;
      if (!set.includes(t)) return false;
      // the ordered set's replace: the first of the two becomes n, the rest go
      const i = set.findIndex(x => x === t || x === n);
      const out = set.filter((x, j) => j === i || (x !== t && x !== n));
      out[out.indexOf(set[i])] = n;
      this.__update(out);
      return true;
    }
    supports(t) {
      const ok = this.__supported;
      if (!ok) throw new TypeError("DOMTokenList: " + this.__attr + " has no supported tokens");
      return ok.includes(String(t).toLowerCase());
    }
    get value() { return this.__el.getAttribute(this.__attr) ?? ""; }
    set value(v) { this.__el.setAttribute(this.__attr, String(v)); }
    toString() { return this.value; }
    forEach(f, thisArg) { const l = this.__set; for (let i = 0; i < l.length; i++) f.call(thisArg, l[i], i, this); }
    keys() { return this.__set.keys(); }
    values() { return this.__set.values(); }
    entries() { return this.__set.entries(); }
    [Symbol.iterator]() { return this.__set.values(); }
  }
  const isIndex = k => typeof k === "string" && /^(0|[1-9]\d*)$/.test(k);
  function tokenList(el, attr, supported) {
    const key = "__tokens_" + attr;
    if (el[key]) return el[key];
    internal = true;
    let t; try { t = new DOMTokenList(); } finally { internal = false; }
    t.__el = el; t.__attr = attr; t.__supported = supported || null;
    const p = new Proxy(t, {
      get(o, k) {
        if (isIndex(k)) { const l = o.__set; return +k < l.length ? l[+k] : undefined; }
        const v = Reflect.get(o, k, o);
        return typeof v === "function" && k !== "constructor" ? v.bind(o) : v;
      },
      set(o, k, v) { if (isIndex(k)) return true; return Reflect.set(o, k, v, o); },
      has(o, k) { return isIndex(k) ? +k < o.__set.length : k in o; },
      ownKeys(o) { return [...o.__set.keys()].map(String).concat(Reflect.ownKeys(o)); },
      getOwnPropertyDescriptor(o, k) {
        if (isIndex(k)) { const l = o.__set; return +k < l.length ? { value: l[+k], enumerable: true, configurable: true, writable: false } : undefined; }
        return Reflect.getOwnPropertyDescriptor(o, k);
      },
    });
    Object.defineProperty(el, key, { value: p, configurable: true });
    return p;
  }

  // Element: its names and attributes, the DOM Standard's core's below
  class Element extends Node {
    get id() { return this.getAttribute("id") || ""; } set id(v) { this.setAttribute("id", v); }
    get className() { return this.getAttribute("class") || ""; } set className(v) { this.setAttribute("class", v); }
    get classList() { return tokenList(this, "class"); }
    set classList(v) { this.classList.value = v; }
    get style() { return this.__style || (this.__style = declarationBlock({ __el: this })); }
    set style(v) { this.style.cssText = v; }
    get dataset() {
      const el = this;
      const key = k => "data-" + camelToKebab(String(k));
      return new Proxy({}, {
        get(_, k) { return typeof k === "string" ? (el.getAttribute(key(k)) ?? undefined) : undefined; },
        set(_, k, v) { el.setAttribute(key(k), v); return true; },
        deleteProperty(_, k) { el.removeAttribute(key(k)); return true; }
      });
    }
    get hidden() { return this.hasAttribute("hidden"); } set hidden(v) { this.toggleAttribute("hidden", !!v); }
    get title() { return this.getAttribute("title") || ""; } set title(v) { this.setAttribute("title", v); }
    get children() { return this.__ch || (this.__ch = liveList(HTMLCollection, () => D("elements", this.__h))); }
    get childElementCount() { return this.children.length; }
    get firstElementChild() { return this.children[0] || null; }
    get lastElementChild() { const c = this.children; return c[c.length - 1] || null; }
    get nextElementSibling() { let n = this.nextSibling; while (n && n.nodeType !== 1) n = n.nextSibling; return n; }
    get previousElementSibling() { let n = this.previousSibling; while (n && n.nodeType !== 1) n = n.previousSibling; return n; }
    get innerHTML() { return D("html", this.__h)[0]; }
    set innerHTML(v) { D("setHtml", this.__h, str(v)); markStarted(this); }
    get outerHTML() { return D("outerHtml", this.__h)[0]; }
    set outerHTML(v) { this.insertAdjacentHTML("beforebegin", v); this.remove(); }
    get innerText() { return this.textContent; } set innerText(v) { this.textContent = v; }
    insertAdjacentHTML(w, s) { D("insertHtml", this.__h, w, str(s)); markStarted(this.parentNode || this); }
    insertAdjacentElement(w, el) {
      const p = this.parentNode;
      switch (String(w).toLowerCase()) {
        case "beforebegin": if (p) p.insertBefore(el, this); break;
        case "afterbegin": this.insertBefore(el, this.firstChild); break;
        case "beforeend": this.appendChild(el); break;
        case "afterend": if (p) p.insertBefore(el, this.nextSibling); break;
      }
      return el;
    }
    insertAdjacentText(w, t) { this.insertAdjacentElement(w, g.document.createTextNode(t)); }
    querySelector(s) { return one(D("query", this.__h, s)); }
    querySelectorAll(s) { return list(D("queryAll", this.__h, s)); }
    getElementsByClassName(c) { c = String(c); return liveList(HTMLCollection, () => D("byClass", this.__h, c)); }
    matches(s) { return D("matches", this.__h, s)[0] === "1"; }
    closest(s) { return one(D("closest", this.__h, s)); }
    focus() {} blur() {}
    click() { this.dispatchEvent(new Event("click", { bubbles: true, cancelable: true })); }
    // the layout (the browser's, of the page as it is now): border box on
    // the page [x, y, w, h, top, right, bottom, left borders], or null
    getBoundingClientRect() {
      const b = boxOf(this);
      if (!b) return new DOMRect(0, 0, 0, 0);
      const v = view();
      return new DOMRect(b[0] - v.sx, b[1] - v.sy, b[2], b[3]);
    }
    getClientRects() { return boxOf(this) ? [this.getBoundingClientRect()] : []; }
    get offsetParent() { return one(D("offsetParent", this.__h)); }
    get offsetWidth() { const b = boxOf(this); return b ? b[2] : 0; }
    get offsetHeight() { const b = boxOf(this); return b ? b[3] : 0; }
    get offsetLeft() {
      const b = boxOf(this); if (!b) return 0;
      const p = this.offsetParent, pb = p && boxOf(p);
      return b[0] - (pb ? pb[0] + pb[7] : 0);
    }
    get offsetTop() {
      const b = boxOf(this); if (!b) return 0;
      const p = this.offsetParent, pb = p && boxOf(p);
      return b[1] - (pb ? pb[1] + pb[4] : 0);
    }
    get clientWidth() {
      if (this === g.document.documentElement) return view().w;
      const b = boxOf(this); return b ? b[2] - b[5] - b[7] : 0;
    }
    get clientHeight() {
      if (this === g.document.documentElement) return view().h;
      const b = boxOf(this); return b ? b[3] - b[4] - b[6] : 0;
    }
    get clientTop() { const b = boxOf(this); return b ? b[4] : 0; }
    get clientLeft() { const b = boxOf(this); return b ? b[7] : 0; }
    // elements do not scroll in Ariadne: only the page
    get scrollWidth() { return this === g.document.documentElement ? view().w : this.clientWidth; }
    get scrollHeight() { return this === g.document.documentElement ? view().ph : this.clientHeight; }
    get scrollTop() { return this === g.document.documentElement || this === g.document.body ? view().sy : 0; }
    set scrollTop(v) { if (this === g.document.documentElement || this === g.document.body) g.scrollTo(0, v); }
    get scrollLeft() { return 0; } set scrollLeft(v) {}
    scrollIntoView() { const b = boxOf(this); if (b) g.scrollTo(0, b[1]); }
  }

  // Document: the page's (g.document), or another (new Document(),
  // DOMImplementation's); its members the DOM Standard's core's below
  class Document extends Node {
    constructor(...a) {
      const user = !internal; super(...a);
      if (user) adoptObject(this, D("newDocument", "application/xml"));
    }
    querySelector(s) { return one(D("query", this.__h, String(s))); }
    querySelectorAll(s) { return list(D("queryAll", this.__h, String(s))); }
    getElementsByClassName(c) { c = String(c); return liveList(HTMLCollection, () => D("byClass", this.__h, c)); }
    getElementsByName(n) { n = String(n); return liveList(NodeList, () => D("queryAll", this.__h, "[name=\"" + n.replace(/["\\]/g, "\\$&") + "\"]")); }
    get baseURI() {
      if (this !== g.document) return this.URL;
      const b = this.querySelector("base[href]");
      try { return b ? new URL(b.getAttribute("href"), g.location.href).href : g.location.href; }
      catch (e) { return g.location.href; }
    }
    get readyState() { return g.__readyState; }
    // the page is shown (a background tab's too: Ariadne runs them alike)
    get visibilityState() { return "visible"; }
    get hidden() { return false; }
    hasFocus() { return true; }
    get currentScript() { return g.__currentScript || null; }
    get cookie() { return D("cookie")[0]; } set cookie(v) { D("setCookie", str(v)); }
    get referrer() { return ""; }
    get defaultView() { return g; }
    // a document with no browsing context (another than the window's) has none
    get location() { return this === g.document ? g.location : null; }
    set location(v) { if (this === g.document) g.location = v; }
    // the document's collections: live, the same object each time
    get forms() { return this.__forms || (this.__forms = this.getElementsByTagName("form")); }
    get images() { return this.__images || (this.__images = this.getElementsByTagName("img")); }
    get links() { return this.__links || (this.__links = liveList(HTMLCollection, () => D("queryAll", this.__h, "a[href], area[href]"))); }
    get scripts() { return this.__scripts || (this.__scripts = this.getElementsByTagName("script")); }
    get activeElement() { return this.body; }
    hasFocus() { return true; }
    // after the page was parsed: what it writes goes at the end of the body
    write(...s) { const b = this.body; if (b) b.insertAdjacentHTML("beforeend", s.join("")); }
    writeln(...s) { this.write(...s, "\n"); }
  }

  // ---- the window ----
  const timers = [];
  let timerId = 0, now = 0;
  g.setTimeout = (f, ms, ...a) => { const id = ++timerId; timers.push({ id, f, at: now + (+ms || 0), a }); return id; };
  g.setInterval = (f, ms, ...a) => { const id = ++timerId; timers.push({ id, f, at: now + Math.max(+ms || 0, 1), every: Math.max(+ms || 0, 1), a }); return id; };
  g.clearTimeout = g.clearInterval = id => { const i = timers.findIndex(t => t.id === id); if (i >= 0) timers.splice(i, 1); };
  g.requestAnimationFrame = f => g.setTimeout(() => f(now), 16);
  g.cancelAnimationFrame = g.clearTimeout;
  g.queueMicrotask = f => Promise.resolve().then(f);
  // the timers due within [ms] of the page's time, in order (Ariadne calls it)
  // a run's worth (10 callbacks at most: each run of jsd is limited in
  // time): the window is [ms] from now, or the last one's (ms = 0, its
  // rest); "due waiting": those still due in the window, and in all
  let until = 0;
  g.__pendingTimers = () => timers.length;
  g.__runTimers = function (ms) {
    if (ms > 0 || until < now) until = now + ms;
    let n = 0;
    while (n < 10) {
      timers.sort((a, b) => a.at - b.at || a.id - b.id);
      const t = timers[0];
      if (!t || t.at > until) break;
      now = Math.max(now, t.at);
      if (t.every) t.at = now + t.every; else timers.shift();
      try { typeof t.f === "function" ? t.f(...t.a) : (0, eval)(String(t.f)); }
      catch (e) { console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
      n++;
    }
    const due = timers.filter(t => t.at <= until).length;
    if (due === 0) now = until;
    return due + " " + timers.length;
  };

  // ---- the network: fetch, XMLHttpRequest (the browser's, through __dom) ----
  class Headers {
    constructor(init) {
      this.__h = new Map();
      if (init instanceof Headers) init.forEach((v, k) => this.append(k, v));
      else if (Array.isArray(init)) for (const [k, v] of init) this.append(k, v);
      else if (init) for (const k of Object.keys(init)) this.append(k, init[k]);
    }
    append(k, v) { k = String(k).toLowerCase(); const o = this.__h.get(k); this.__h.set(k, o === undefined ? String(v) : o + ", " + v); }
    set(k, v) { this.__h.set(String(k).toLowerCase(), String(v)); }
    get(k) { const v = this.__h.get(String(k).toLowerCase()); return v === undefined ? null : v; }
    has(k) { return this.__h.has(String(k).toLowerCase()); }
    delete(k) { this.__h.delete(String(k).toLowerCase()); }
    forEach(f) { this.__h.forEach((v, k) => f(v, k, this)); }
    entries() { return this.__h.entries(); } keys() { return this.__h.keys(); } values() { return this.__h.values(); }
    [Symbol.iterator]() { return this.__h.entries(); }
  }
  // URLSearchParams: the URL Standard's (url.js)
  const URLSearchParams = g.URLSearchParams;
  // FormData (the XHR Standard): an entry list, its values strings or
  // Files; from a form, the HTML Standard's "constructing the entry list"
  class FormData {
    constructor(form, submitter) {
      this.__list = [];
      if (form === undefined) return;
      if (!(form instanceof Element) || form.localName !== "form") throw new TypeError("FormData: not a form");
      for (const el of form.querySelectorAll("button, input, select, textarea")) {
        if (el.disabled || el.closest("datalist")) continue;
        const t = el.localName === "input" ? (el.getAttribute("type") || "text").toLowerCase() : el.localName;
        const name = el.getAttribute("name");
        if (t === "image") {
          if (el !== submitter) continue;
          const n = name ? name + "." : "";
          this.__list.push([n + "x", "0"], [n + "y", "0"]);
          continue;
        }
        if (name === null || name === "") continue;
        if ((t === "button" || t === "submit" || t === "reset") && el !== submitter) continue;
        if (el.localName === "button" && el !== submitter) continue;
        if ((t === "checkbox" || t === "radio") && !el.checked) continue;
        if (el.localName === "select") { for (const o of el.querySelectorAll("option")) if (o.selected && !o.disabled) this.__list.push([name, o.value]); continue; }
        if (t === "checkbox" || t === "radio") { this.__list.push([name, el.hasAttribute("value") ? el.getAttribute("value") : "on"]); continue; }
        if (t === "file") { this.__list.push([name, new File([], "", { type: "application/octet-stream" })]); continue; }
        this.__list.push([name, String(el.value)]);
        const dir = el.getAttribute("dirname");
        if (dir && (t === "text" || t === "search" || el.localName === "textarea")) this.__list.push([dir, "ltr"]);
      }
    }
    // an entry: a string, or a Blob made a File (its name: filename, its own, "blob")
    static __entry(name, value, filename, n) {
      name = String(name);
      if (value instanceof Blob) {
        if (!(value instanceof File) || filename !== undefined)
          value = new File([value], filename !== undefined ? String(filename) : value instanceof File ? value.name : "blob", { type: value.type });
        return [name, value];
      }
      if (n > 2) throw new TypeError("FormData: a filename for a value that is not a Blob");
      return [name, String(value)];
    }
    append(name, value, filename) { this.__list.push(FormData.__entry(name, value, filename, arguments.length)); }
    delete(name) { name = String(name); this.__list = this.__list.filter(e => e[0] !== name); }
    get(name) { name = String(name); const e = this.__list.find(x => x[0] === name); return e ? e[1] : null; }
    getAll(name) { name = String(name); return this.__list.filter(x => x[0] === name).map(x => x[1]); }
    has(name) { name = String(name); return this.__list.some(x => x[0] === name); }
    set(name, value, filename) {
      const e = FormData.__entry(name, value, filename, arguments.length);
      const i = this.__list.findIndex(x => x[0] === e[0]);
      if (i < 0) this.__list.push(e);
      else { this.__list[i] = e; this.__list = this.__list.filter((x, j) => j <= i || x[0] !== e[0]); }
    }
    forEach(f, thisArg) { for (let i = 0; i < this.__list.length; i++) f.call(thisArg, this.__list[i][1], this.__list[i][0], this); }
    *entries() { for (let i = 0; i < this.__list.length; i++) yield [this.__list[i][0], this.__list[i][1]]; }
    *keys() { for (let i = 0; i < this.__list.length; i++) yield this.__list[i][0]; }
    *values() { for (let i = 0; i < this.__list.length; i++) yield this.__list[i][1]; }
    [Symbol.iterator]() { return this.entries(); }
    get [Symbol.toStringTag]() { return "FormData"; }
  }
  // the HTML Standard's multipart/form-data encoding (strings' newlines
  // made CRLF; names' and filenames' quotes and newlines escaped)
  function multipart(fd) {
    const bytes = new Uint8Array(16); g.crypto.getRandomValues(bytes);
    const boundary = "----AriadneFormBoundary" + Array.from(bytes, b => (b & 15).toString(16)).join("");
    const esc = s => s.replace(/\n/g, "%0A").replace(/\r/g, "%0D").replace(/"/g, "%22");
    const crlf = s => s.replace(/\r\n|\r|\n/g, "\r\n");
    let out = "";
    for (const [name, v] of fd.__list) {
      out += "--" + boundary + "\r\nContent-Disposition: form-data; name=\"" + esc(crlf(name)) + "\"";
      if (v instanceof File) out += "; filename=\"" + esc(v.name) + "\"\r\nContent-Type: " + (v.type || "application/octet-stream") + "\r\n\r\n" + v.__text();
      else out += "\r\n\r\n" + crlf(v);
      out += "\r\n";
    }
    return { text: out + "--" + boundary + "--\r\n", type: "multipart/form-data; boundary=" + boundary };
  }
  // the Fetch Standard's "extract a body": its text, its content type
  function extractBody(o) {
    if (o === undefined || o === null) return null;
    if (o instanceof URLSearchParams) return { text: o.toString(), type: "application/x-www-form-urlencoded;charset=UTF-8" };
    if (o instanceof FormData) return multipart(o);
    if (o instanceof Blob) return { text: o.__text(), type: o.type || null };
    if (o instanceof ArrayBuffer || ArrayBuffer.isView(o)) return { text: new TextDecoder().decode(o), type: null };
    return { text: String(o), type: "text/plain;charset=UTF-8" };
  }
  // the content type a body gives, if the author set none
  function withType(headers, b) {
    const h = new Headers(headers);
    if (b && b.type !== null && !h.has("content-type")) h.set("content-type", b.type);
    return h;
  }
  // DOMException (WebIDL), if the engine has none
  if (typeof g.DOMException !== "function") {
    const codes = { IndexSizeError: 1, NotFoundError: 8, NotSupportedError: 9, InvalidStateError: 11,
                    SyntaxError: 12, NetworkError: 19, AbortError: 20, TimeoutError: 23, DataCloneError: 25 };
    g.DOMException = class DOMException extends Error {
      constructor(message, name) {
        super(message === undefined ? "" : String(message));
        this.name = name === undefined ? "Error" : String(name);
        this.code = codes[this.name] || 0;
      }
    };
  }
  // TextEncoder, TextDecoder (the Encoding Standard): UTF-8, and decoding
  // UTF-16 and windows-1252 too
  class TextEncoder {
    get encoding() { return "utf-8"; }
    encode(input = "") {
      const s = String(input), out = [];
      for (let i = 0; i < s.length; i++) {
        let c = s.charCodeAt(i);
        if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
          const d = s.charCodeAt(i + 1);
          if (d >= 0xDC00 && d <= 0xDFFF) { c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00); i++; }
          else c = 0xFFFD;
        } else if (c >= 0xD800 && c <= 0xDFFF) c = 0xFFFD;
        if (c < 0x80) out.push(c);
        else if (c < 0x800) out.push(0xC0 | c >> 6, 0x80 | c & 63);
        else if (c < 0x10000) out.push(0xE0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63);
        else out.push(0xF0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63);
      }
      return new Uint8Array(out);
    }
    encodeInto(input, dest) {
      const b = this.encode(input), n = Math.min(b.length, dest.length);
      // whole characters only
      let k = n; while (k > 0 && k < b.length && (b[k] & 0xC0) === 0x80) k--;
      dest.set(b.subarray(0, k));
      return { read: new TextDecoder().decode(b.subarray(0, k)).length, written: k };
    }
  }
  class TextDecoder {
    constructor(label = "utf-8", opts) {
      const l = String(label).trim().toLowerCase();
      this.encoding = ["utf8", "unicode-1-1-utf-8", "utf-8"].includes(l) ? "utf-8"
        : ["utf-16", "utf-16le"].includes(l) ? "utf-16le" : l === "utf-16be" ? "utf-16be"
        : ["latin1", "iso-8859-1", "ascii", "us-ascii", "windows-1252", "cp1252"].includes(l) ? "windows-1252" : null;
      if (!this.encoding) throw new RangeError("TextDecoder: the encoding " + label + " is not supported");
      this.fatal = !!(opts && opts.fatal); this.ignoreBOM = !!(opts && opts.ignoreBOM);
    }
    decode(input) {
      if (input === undefined) return "";
      const b = input instanceof ArrayBuffer ? new Uint8Array(input)
        : new Uint8Array(input.buffer, input.byteOffset || 0, input.byteLength);
      let out = "", i = 0;
      const bad = () => { if (this.fatal) throw new TypeError("TextDecoder: invalid data"); out += "�"; };
      if (this.encoding === "windows-1252") {
        for (; i < b.length; i++) out += String.fromCharCode(b[i]);
        return out;
      }
      if (this.encoding !== "utf-8") {
        const be = this.encoding === "utf-16be";
        if (!this.ignoreBOM && b.length >= 2 && (be ? b[0] === 0xFE && b[1] === 0xFF : b[0] === 0xFF && b[1] === 0xFE)) i = 2;
        for (; i + 1 < b.length; i += 2) out += String.fromCharCode(be ? b[i] << 8 | b[i + 1] : b[i] | b[i + 1] << 8);
        if (i < b.length) bad();
        return out;
      }
      if (!this.ignoreBOM && b[0] === 0xEF && b[1] === 0xBB && b[2] === 0xBF) i = 3;
      while (i < b.length) {
        const c = b[i];
        let n = c < 0x80 ? 0 : c >= 0xC2 && c < 0xE0 ? 1 : c >= 0xE0 && c < 0xF0 ? 2 : c >= 0xF0 && c < 0xF5 ? 3 : -1;
        if (n < 0) { bad(); i++; continue; }
        if (n === 0) { out += String.fromCharCode(c); i++; continue; }
        let cp = c & (0x3F >> n), j = 1;
        for (; j <= n && i + j < b.length && (b[i + j] & 0xC0) === 0x80; j++) cp = cp << 6 | b[i + j] & 63;
        if (j <= n || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)
            || (n === 2 && cp < 0x800) || (n === 3 && cp < 0x10000)) { bad(); i += Math.max(1, j); continue; }
        out += String.fromCodePoint(cp); i += n + 1;
      }
      return out;
    }
  }
  g.TextEncoder = TextEncoder; g.TextDecoder = TextDecoder;
  // Intl (ECMA-402), for English (en-US) only, if the engine has none: the
  // date and number formats, plurals, collation, relative times, lists.
  // MyNOS's clock is UTC: the time zone is UTC
  if (typeof g.Intl !== "object") (function () {
    const locale = "en-US";
    const months = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                    "October", "November", "December"];
    const days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    const pad = (n, w) => String(n).padStart(w, "0");
    const group = s => s.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
    class DateTimeFormat {
      constructor(locales, options) {
        const o = Object.assign({}, options);
        const has = ["weekday", "era", "year", "month", "day", "hour", "minute", "second", "dateStyle", "timeStyle"]
          .some(k => o[k] !== undefined);
        if (!has) { o.year = "numeric"; o.month = "numeric"; o.day = "numeric"; }
        if (o.dateStyle) {
          const d = { full: { weekday: "long", year: "numeric", month: "long", day: "numeric" },
                      long: { year: "numeric", month: "long", day: "numeric" },
                      medium: { year: "numeric", month: "short", day: "numeric" },
                      short: { year: "2-digit", month: "numeric", day: "numeric" } }[o.dateStyle] || {};
          Object.assign(o, d);
        }
        if (o.timeStyle) Object.assign(o, { hour: "numeric", minute: "2-digit" }, o.timeStyle === "short" ? {} : { second: "2-digit" });
        this.__o = o;
        this.__h12 = o.hour12 !== undefined ? !!o.hour12 : o.hourCycle ? /h1[12]/.test(o.hourCycle) : true;
      }
      resolvedOptions() {
        return Object.assign({ locale, calendar: "gregory", numberingSystem: "latn", timeZone: "UTC" },
                             this.__o, { hour12: this.__o.hour !== undefined ? this.__h12 : undefined });
      }
      formatToParts(date) {
        const d = date === undefined ? new Date() : new Date(date);
        if (isNaN(d)) throw new RangeError("Invalid time value");
        const o = this.__o, parts = [];
        const lit = v => parts.push({ type: "literal", value: v });
        const add = (type, value) => parts.push({ type, value: String(value) });
        const y = d.getUTCFullYear(), m = d.getUTCMonth(), day = d.getUTCDate(), wd = d.getUTCDay();
        const date_ = [];
        if (o.weekday) date_.push(() => add("weekday", o.weekday === "long" ? days[wd] : o.weekday === "short" ? days[wd].slice(0, 3) : days[wd][0]));
        const textMonth = o.month === "long" || o.month === "short" || o.month === "narrow";
        const mtext = o.month === "long" ? months[m] : o.month === "short" ? months[m].slice(0, 3) : o.month === "narrow" ? months[m][0]
                    : o.month === "2-digit" ? pad(m + 1, 2) : String(m + 1);
        const dtext = o.day === "2-digit" ? pad(day, 2) : String(day);
        const ytext = o.year === "2-digit" ? pad(y % 100, 2) : String(y);
        if (o.weekday) { date_[0](); if (o.month || o.day || o.year) lit(", "); }
        if (textMonth) {
          // "November 28, 2026", "Nov 28"
          add("month", mtext);
          if (o.day) { lit(" "); add("day", dtext); }
          if (o.year) { lit(o.day ? ", " : " "); add("year", ytext); }
        } else if (o.month || o.day || o.year) {
          const seq = [];
          if (o.month) seq.push(["month", mtext]);
          if (o.day) seq.push(["day", dtext]);
          if (o.year) seq.push(["year", ytext]);
          seq.forEach(([t, v], i) => { if (i) lit("/"); add(t, v); });
        }
        if (o.hour !== undefined || o.minute !== undefined || o.second !== undefined) {
          if (parts.length) lit(", ");
          let h = d.getUTCHours();
          const pm = h >= 12;
          if (this.__h12) h = h % 12 || 12;
          if (o.hour !== undefined) add("hour", o.hour === "2-digit" || !this.__h12 ? pad(h, 2) : h);
          if (o.minute !== undefined) { if (o.hour !== undefined) lit(":"); add("minute", pad(d.getUTCMinutes(), 2)); }
          if (o.second !== undefined) { lit(":"); add("second", pad(d.getUTCSeconds(), 2)); }
          if (this.__h12 && o.hour !== undefined) { lit(" "); add("dayPeriod", pm ? "PM" : "AM"); }
          if (o.timeZoneName) { lit(" "); add("timeZoneName", "UTC"); }
        }
        return parts;
      }
      format(date) { return this.formatToParts(date).map(p => p.value).join(""); }
      formatRange(a, b) { return this.format(a) + " – " + this.format(b); }
      static supportedLocalesOf(l) { return [].concat(l || []).filter(x => /^en\b/i.test(x)); }
    }
    class NumberFormat {
      constructor(locales, options) {
        const o = Object.assign({ style: "decimal", useGrouping: true }, options);
        const cur = o.style === "currency";
        if (o.minimumFractionDigits === undefined) o.minimumFractionDigits = cur ? 2 : 0;
        if (o.maximumFractionDigits === undefined)
          o.maximumFractionDigits = Math.max(o.minimumFractionDigits, cur ? 2 : o.style === "percent" ? 0 : 3);
        this.__o = o;
      }
      resolvedOptions() { return Object.assign({ locale, numberingSystem: "latn" }, this.__o); }
      formatToParts(n) {
        const o = this.__o;
        let x = Number(n);
        const parts = [];
        if (isNaN(x)) return [{ type: "nan", value: "NaN" }];
        const neg = x < 0 || Object.is(x, -0) && false;
        x = Math.abs(x);
        if (o.style === "percent") x *= 100;
        let suffix = "";
        if (o.notation === "compact" && x >= 1000) {
          const units = [[1e12, "T"], [1e9, "B"], [1e6, "M"], [1e3, "K"]];
          const [div, u] = units.find(([d]) => x >= d);
          x = x / div; suffix = u;
          if (options_max(o) === 3) x = Math.round(x * (x < 10 ? 10 : 1)) / (x < 10 ? 10 : 1);
        }
        if (!isFinite(x)) { if (neg) parts.push({ type: "minusSign", value: "-" }); parts.push({ type: "infinity", value: "∞" }); return parts; }
        let s = x.toFixed(o.maximumFractionDigits);
        // the fraction's trailing zeros beyond the minimum
        if (s.includes(".")) {
          let [i, f] = s.split(".");
          while (f.length > o.minimumFractionDigits && f.endsWith("0")) f = f.slice(0, -1);
          s = f ? i + "." + f : i;
        }
        let [int, frac] = s.split(".");
        if (o.minimumIntegerDigits) int = int.padStart(o.minimumIntegerDigits, "0");
        if (neg && Number(s) !== 0) parts.push({ type: "minusSign", value: "-" });
        if (o.style === "currency") {
          const sym = { USD: "$", EUR: "€", GBP: "£", JPY: "¥" }[String(o.currency).toUpperCase()];
          parts.push({ type: "currency", value: o.currencyDisplay === "code" || !sym ? String(o.currency).toUpperCase() + " " : sym });
        }
        const grouped = o.useGrouping !== false && o.useGrouping !== "false" ? group(int) : int;
        grouped.split(",").forEach((g_, i) => { if (i) parts.push({ type: "group", value: "," }); parts.push({ type: "integer", value: g_ }); });
        if (frac !== undefined) { parts.push({ type: "decimal", value: "." }); parts.push({ type: "fraction", value: frac }); }
        if (suffix) parts.push({ type: "compact", value: suffix });
        if (o.style === "percent") parts.push({ type: "percentSign", value: "%" });
        if (o.style === "unit" && o.unit) parts.push({ type: "literal", value: " " }, { type: "unit", value: o.unit });
        return parts;
      }
      format(n) { return this.formatToParts(n).map(p => p.value).join(""); }
      static supportedLocalesOf(l) { return [].concat(l || []).filter(x => /^en\b/i.test(x)); }
    }
    const options_max = o => o.maximumFractionDigits;
    class PluralRules {
      constructor(locales, options) { this.__type = (options && options.type) || "cardinal"; }
      select(n) {
        n = Number(n);
        if (this.__type === "ordinal") {
          const t = n % 10, h = n % 100;
          return t === 1 && h !== 11 ? "one" : t === 2 && h !== 12 ? "two" : t === 3 && h !== 13 ? "few" : "other";
        }
        return n === 1 ? "one" : "other";
      }
      resolvedOptions() { return { locale, type: this.__type,
        pluralCategories: this.__type === "ordinal" ? ["few", "one", "two", "other"] : ["one", "other"] }; }
    }
    class Collator {
      constructor(locales, options) { this.__o = Object.assign({ sensitivity: "variant", numeric: false }, options); }
      compare(a, b) {
        a = String(a); b = String(b);
        if (this.__o.sensitivity === "base" || this.__o.sensitivity === "accent") { a = a.toLowerCase(); b = b.toLowerCase(); }
        if (this.__o.numeric) {
          const re = /(\d+)|(\D+)/g, xa = a.match(re) || [], xb = b.match(re) || [];
          for (let i = 0; i < Math.min(xa.length, xb.length); i++) {
            const na = /^\d/.test(xa[i]) && /^\d/.test(xb[i]);
            const c = na ? Number(xa[i]) - Number(xb[i]) : xa[i].localeCompare(xb[i]);
            if (c) return c < 0 ? -1 : 1;
          }
          return xa.length - xb.length < 0 ? -1 : xa.length > xb.length ? 1 : 0;
        }
        const c = a.localeCompare(b);
        return c < 0 ? -1 : c > 0 ? 1 : 0;
      }
      resolvedOptions() { return Object.assign({ locale, usage: "sort", collation: "default" }, this.__o); }
    }
    class RelativeTimeFormat {
      constructor(locales, options) { this.__o = Object.assign({ numeric: "always", style: "long" }, options); }
      format(v, unit) {
        v = Number(v);
        unit = String(unit).replace(/s$/, "");
        if (this.__o.numeric === "auto") {
          const words = { day: { "-1": "yesterday", 0: "today", 1: "tomorrow" },
                          year: { "-1": "last year", 0: "this year", 1: "next year" },
                          month: { "-1": "last month", 0: "this month", 1: "next month" },
                          week: { "-1": "last week", 0: "this week", 1: "next week" },
                          second: { 0: "now" } };
          if (words[unit] && words[unit][v] !== undefined) return words[unit][v];
        }
        const a = Math.abs(v), n = new NumberFormat().format(a) + " " + unit + (a === 1 ? "" : "s");
        return v < 0 || Object.is(v, -0) ? n + " ago" : "in " + n;
      }
    }
    class ListFormat {
      constructor(locales, options) { this.__o = Object.assign({ type: "conjunction", style: "long" }, options); }
      format(list) {
        const l = [...list].map(String), w = this.__o.type === "disjunction" ? "or" : "and";
        if (this.__o.type === "unit") return l.join(", ");
        return l.length <= 1 ? (l[0] || "") : l.length === 2 ? l[0] + " " + w + " " + l[1]
          : l.slice(0, -1).join(", ") + ", " + w + " " + l[l.length - 1];
      }
    }
    g.Intl = { DateTimeFormat, NumberFormat, PluralRules, Collator, RelativeTimeFormat, ListFormat,
               getCanonicalLocales: l => [].concat(l || []).map(String),
               supportedValuesOf: k => k === "timeZone" ? ["UTC"] : k === "calendar" ? ["gregory"] : [] };
  })();

  // Blob and File (the File API): their bytes; blob: URLs (this context's)
  const blobs = new Map();
  const utf8 = s => new TextEncoder().encode(s);
  class Blob {
    constructor(parts, options) {
      const chunks = [];
      for (const p of parts || []) {
        if (p instanceof Blob) chunks.push(p.__bytes);
        else if (p instanceof ArrayBuffer) chunks.push(new Uint8Array(p));
        else if (ArrayBuffer.isView(p)) chunks.push(new Uint8Array(p.buffer, p.byteOffset, p.byteLength));
        else chunks.push(utf8(String(p)));
      }
      const n = chunks.reduce((a, c) => a + c.length, 0), all = new Uint8Array(n);
      let at = 0;
      for (const c of chunks) { all.set(c, at); at += c.length; }
      this.__bytes = all;
      this.type = options && options.type ? String(options.type).toLowerCase() : "";
    }
    get size() { return this.__bytes.length; }
    __text() { return new TextDecoder().decode(this.__bytes); }
    text() { return Promise.resolve(this.__text()); }
    arrayBuffer() { return Promise.resolve(this.__bytes.slice().buffer); }
    bytes() { return Promise.resolve(this.__bytes.slice()); }
    slice(a, b, type) {
      const n = this.size, at = i => i === undefined ? undefined : i < 0 ? Math.max(n + i, 0) : Math.min(i, n);
      const r = new Blob([], { type: type || "" });
      r.__bytes = this.__bytes.slice(at(a) || 0, b === undefined ? n : at(b));
      return r;
    }
  }
  class File extends Blob {
    constructor(parts, name, options) {
      super(parts, options);
      this.name = String(name);
      this.lastModified = options && options.lastModified !== undefined ? Number(options.lastModified) : Date.now();
    }
  }
  g.Blob = Blob; g.File = File;
  if (g.URL) {
    g.URL.createObjectURL = function (b) {
      const u = "blob:" + (g.location && g.location.origin && g.location.origin !== "null" ? g.location.origin : "null")
        + "/" + g.crypto.randomUUID();
      blobs.set(u, b);
      return u;
    };
    g.URL.revokeObjectURL = function (u) { blobs.delete(String(u)); };
  }

  // Worker (the HTML Standard's dedicated workers): its script in a
  // context of its own, run by Ariadne; messages as JSON both ways
  const workers = new Map();
  class Worker extends EventTarget {
    constructor(url, options) {
      super();
      if (options && options.type === "module") throw new TypeError("Worker: module workers are not in Ariadne yet");
      const u = new URL(String(url), (g.document && g.document.baseURI) || g.location.href).href;
      // a blob: URL's script: given (it is this context's)
      const b = u.startsWith("blob:") ? blobs.get(u) : null;
      if (u.startsWith("blob:") && !b) throw new g.DOMException("Worker: no such blob", "SecurityError");
      this.__id = D("worker", u, b ? b.__text() : "")[0];
      this.onmessage = null; this.onerror = null;
      workers.set(this.__id, this);
    }
    postMessage(data, transfer) { D("postMessage", "worker:" + this.__id, envelope(data, transfer), "*"); }
    terminate() { D("workerEnd", this.__id); workers.delete(this.__id); }
  }
  g.Worker = Worker;
  g.__workerMessage = function (id, json) {
    const w = workers.get(id);
    if (w) { const { data, ports } = unwrap(json); w.dispatchEvent(new MessageEvent("message", { data, ports })); }
  };
  g.__workerError = function (id, message) {
    const w = workers.get(id);
    if (!w) return;
    const e = new Event("error", { cancelable: true });
    e.message = message; e.filename = ""; e.lineno = 0; e.colno = 0; e.error = null;
    w.dispatchEvent(e);
  };
  // in a worker: the global a worker's (the WorkerGlobalScope: self, its
  // location, postMessage to its page, importScripts, close; no window, no
  // document)
  g.__initWorker = function (url, sid) {
    g.__sid = String(sid);
    for (const k of ["window", "document", "parent", "top", "frames", "frameElement", "alert", "confirm", "prompt", "open",
                     "localStorage", "sessionStorage", "getComputedStyle", "scrollTo", "scrollBy", "scroll", "innerWidth",
                     "innerHeight", "outerWidth", "outerHeight", "scrollX", "scrollY", "pageXOffset", "pageYOffset",
                     "screen", "devicePixelRatio", "matchMedia", "requestAnimationFrame", "cancelAnimationFrame",
                     "IntersectionObserver", "ResizeObserver", "MutationObserver", "Image", "Option", "Audio", "DOMParser"])
      { try { delete g[k]; } catch (e) {} }
    const u = new URL(url);
    const loc = { get href() { return u.href; }, get origin() { return u.origin; }, get protocol() { return u.protocol; },
                  get host() { return u.host; }, get hostname() { return u.hostname; }, get port() { return u.port; },
                  get pathname() { return u.pathname; }, get search() { return u.search; }, get hash() { return u.hash; },
                  toString() { return u.href; } };
    Object.defineProperty(g, "location", { configurable: true, enumerable: true, get() { return loc; } });
    g.self = g;
    g.postMessage = function (data, transfer) { D("postMessage", "parent", envelope(data, transfer), "*"); };
    g.close = function () { D("workerEnd", "self"); };
    g.importScripts = function (...urls) {
      for (const x of urls) {
        const r = request("GET", new URL(String(x), u.href).href, null, null, "script");
        if (r.status >= 400) throw new g.DOMException("importScripts: " + x + ": " + r.status, "NetworkError");
        (0, eval)(r.body);
      }
    };
    g.__message = function (json) {
      const { data, ports } = unwrap(json);
      g.dispatchEvent(new MessageEvent("message", { data, ports }));
    };
    g.WorkerGlobalScope = g.DedicatedWorkerGlobalScope = function WorkerGlobalScope() {};
    g.__readyState = "complete";
  };

  // crypto (Web Cryptography's): getRandomValues and randomUUID, from
  // the kernel's random numbers (jsd's __random); subtle not here
  const intArrays = [Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array,
                     typeof BigInt64Array === "function" ? BigInt64Array : Int8Array,
                     typeof BigUint64Array === "function" ? BigUint64Array : Uint8Array];
  class Crypto {
    getRandomValues(a) {
      if (!intArrays.some(t => a instanceof t))
        throw new g.DOMException("getRandomValues: an integer array is needed", "TypeMismatchError");
      if (a.byteLength > 65536)
        throw new g.DOMException("getRandomValues: at most 65536 bytes", "QuotaExceededError");
      new Uint8Array(a.buffer, a.byteOffset, a.byteLength).set(new Uint8Array(__random(a.byteLength)));
      return a;
    }
    randomUUID() {
      const b = new Uint8Array(__random(16));
      b[6] = (b[6] & 0x0f) | 0x40; b[8] = (b[8] & 0x3f) | 0x80;   // version 4, RFC 4122's variant
      const h = [...b].map(x => x.toString(16).padStart(2, "0")).join("");
      return h.slice(0, 8) + "-" + h.slice(8, 12) + "-" + h.slice(12, 16) + "-" + h.slice(16, 20) + "-" + h.slice(20);
    }
  }
  g.Crypto = Crypto; g.crypto = new Crypto();
  // AbortController and AbortSignal (the DOM Standard): a signal is an
  // event target, aborted once (its reason, an "abort" event); abort(),
  // timeout() and any() make signals of their own
  class AbortSignal extends EventTarget {
    constructor(key) {
      super();
      if (key !== signalKey) throw new TypeError("Illegal constructor");
      this.aborted = false; this.reason = undefined; this.onabort = null; this.__followers = [];
    }
    throwIfAborted() { if (this.aborted) throw this.reason; }
    __abort(reason) {
      if (this.aborted) return;
      this.aborted = true;
      this.reason = reason === undefined ? new g.DOMException("signal is aborted without reason", "AbortError") : reason;
      const fs = this.__followers; this.__followers = [];
      this.dispatchEvent(new Event("abort"));
      for (const f of fs) f.__abort(this.reason);
    }
    static abort(reason) { const s = new AbortSignal(signalKey); s.__abort(reason); return s; }
    static timeout(ms) {
      const s = new AbortSignal(signalKey);
      g.setTimeout(() => s.__abort(new g.DOMException("signal timed out", "TimeoutError")), ms);
      return s;
    }
    static any(signals) {
      const s = new AbortSignal(signalKey);
      for (const x of signals) {
        if (x.aborted) { s.__abort(x.reason); return s; }
      }
      for (const x of signals) x.__followers.push(s);
      return s;
    }
  }
  const signalKey = {};
  class AbortController {
    constructor() { this.signal = new AbortSignal(signalKey); }
    abort(reason) { this.signal.__abort(reason); }
  }

  // one request: [status, reason, url, body, headers...]; a NetworkError thrown
  function request(method, url, headers, body, mode) {
    // a blob: URL, this context's (URL.createObjectURL)
    if (String(url).startsWith("blob:")) {
      const b = blobs.get(String(url).split("#")[0]);
      const hs = new Headers();
      if (b) { hs.append("content-type", b.type || "application/octet-stream"); hs.append("content-length", String(b.size)); }
      return { status: b ? 200 : 404, statusText: b ? "OK" : "Not Found", url: String(url), body: b ? b.__text() : "", headers: hs };
    }
    const h = [];
    if (headers) new Headers(headers).forEach((v, k) => h.push(k + ": " + v));
    const hasBody = body !== undefined && body !== null && method !== "GET" && method !== "HEAD";
    const r = D("fetch", method, String(url), h.join("\n"), hasBody ? "1" : "0", hasBody ? String(body) : "",
                mode || "cors");
    const hs = new Headers();
    for (let i = 4; i + 1 < r.length; i += 2) hs.append(r[i], r[i + 1]);
    return { status: +r[0], statusText: r[1], url: r[2], body: r[3], headers: hs };
  }

  class Response {
    constructor(body, init) {
      init = init || {};
      this.__body = body === undefined || body === null ? "" : String(body);
      this.status = init.status === undefined ? 200 : init.status;
      this.statusText = init.statusText || "";
      this.headers = init.headers instanceof Headers ? init.headers : new Headers(init.headers);
      this.url = init.url || ""; this.ok = this.status >= 200 && this.status < 300;
      this.redirected = false; this.type = "basic"; this.bodyUsed = false;
    }
    text() { this.bodyUsed = true; return Promise.resolve(this.__body); }
    json() { this.bodyUsed = true; try { return Promise.resolve(JSON.parse(this.__body)); } catch (e) { return Promise.reject(e); } }
    blob() { return this.text(); }
    // the body as Ariadne holds it (text), in UTF-8
    arrayBuffer() { return this.text().then(t => new g.TextEncoder().encode(t).buffer); }
    clone() { return new Response(this.__body, this); }
  }

  // Request (the Fetch Standard): a request's parts, its body readable once
  class Request {
    constructor(input, init) {
      init = init || {};
      const from = input instanceof Request ? input : null;
      this.url = new URL(from ? from.url : String(input), (g.document && g.document.baseURI) || g.location.href).href;
      this.method = String(init.method || (from ? from.method : "GET")).toUpperCase();
      const b = init.body !== undefined ? extractBody(init.body) : null;
      this.headers = withType(init.headers || (from ? from.headers : undefined), b);
      this.__body = b ? b.text : from ? from.__body : null;
      if (this.__body !== null && (this.method === "GET" || this.method === "HEAD")) throw new TypeError("Request: a GET or HEAD request has no body");
      for (const [k, d] of [["mode", "cors"], ["credentials", "same-origin"], ["cache", "default"], ["redirect", "follow"],
                            ["referrer", "about:client"], ["referrerPolicy", ""], ["integrity", ""], ["keepalive", false],
                            ["priority", "auto"], ["duplex", "half"]])
        this[k] = init[k] !== undefined ? init[k] : from ? from[k] : d;
      this.signal = init.signal || (from ? from.signal : new AbortController().signal);
      this.destination = ""; this.bodyUsed = false;
    }
    get body() { return null; }
    clone() { if (this.bodyUsed) throw new TypeError("Request: its body is read already"); return new Request(this); }
    __read() { if (this.bodyUsed) return Promise.reject(new TypeError("Request: its body is read already")); this.bodyUsed = true; return Promise.resolve(this.__body || ""); }
    text() { return this.__read(); }
    json() { return this.__read().then(t => JSON.parse(t)); }
    arrayBuffer() { return this.__read().then(t => new TextEncoder().encode(t).buffer); }
    blob() { return this.__read().then(t => new Blob([t], { type: this.headers.get("content-type") || "" })); }
    formData() { return this.__read().then(t => { const f = new FormData(); for (const [k, v] of new URLSearchParams(t)) f.append(k, v); return f; }); }
  }
  g.Request = Request;
  g.fetch = function (input, init) {
    // a Request's parts, under what init says
    if (input instanceof Request) {
      init = Object.assign({ method: input.method, headers: input.headers, body: input.__body === null ? undefined : input.__body, signal: input.signal }, init || {});
      input = input.url;
    }
    init = init || {};
    return new Promise((resolve, reject) => {
      try {
        const signal = init.signal || (input && input.signal);
        if (signal && signal.aborted) { reject(signal.reason); return; }
        const url = new URL(typeof input === "string" ? input : (input.url || String(input)), g.location.href).href;
        const method = String(init.method || (input && input.method) || "GET").toUpperCase();
        const b = extractBody(init.body);
        const r = request(method, url, withType(init.headers, b), b === null ? undefined : b.text);
        resolve(new Response(r.body, { status: r.status, statusText: r.statusText, headers: r.headers, url: r.url }));
      } catch (e) { reject(new TypeError("Failed to fetch: " + (e && e.message))); }
    });
  };

  class XMLHttpRequest extends EventTarget {
    constructor() {
      super();
      this.readyState = 0; this.status = 0; this.statusText = ""; this.responseText = ""; this.responseType = "";
      this.response = null; this.responseURL = ""; this.timeout = 0; this.withCredentials = false;
      this.__headers = {}; this.__answer = null; this.upload = new EventTarget();
    }
    open(method, url, async) {
      this.__method = String(method).toUpperCase();
      this.__url = new URL(String(url), g.location.href).href;
      this.__async = async !== false;
      this.readyState = 1;
    }
    setRequestHeader(k, v) { this.__headers[k] = v; }
    getResponseHeader(k) { return this.__answer ? this.__answer.headers.get(k) : null; }
    getAllResponseHeaders() {
      if (!this.__answer) return "";
      let s = ""; this.__answer.headers.forEach((v, k) => { s += k + ": " + v + "\r\n"; }); return s;
    }
    overrideMimeType() {}
    abort() { this.__aborted = true; }
    __fire(type) { const ev = new Event(type); this.dispatchEvent(ev); }
    send(body) {
      // its body, its content type (the author's, else the body's)
      const b = this.__method === "GET" || this.__method === "HEAD" ? null : extractBody(body);
      if (b && b.type !== null && !Object.keys(this.__headers).some(k => k.toLowerCase() === "content-type")) this.__headers["Content-Type"] = b.type;
      body = b ? b.text : undefined;
      const done = () => {
        if (this.__aborted) return;
        let ok = true;
        try {
          const r = request(this.__method, this.__url, this.__headers, body);
          this.__answer = r;
          this.status = r.status; this.statusText = r.statusText; this.responseURL = r.url;
          this.responseText = r.body;
          if (this.responseType === "json") { try { this.response = JSON.parse(r.body); } catch (e) { this.response = null; } }
          else this.response = r.body;
        } catch (e) { ok = false; this.status = 0; console.warn("XMLHttpRequest: " + (e && e.message)); }
        this.readyState = 4;
        this.__fire("readystatechange");
        this.__fire(ok ? "load" : "error");
        this.__fire("loadend");
      };
      if (this.__async) g.setTimeout(done, 0); else done();
    }
  }
  XMLHttpRequest.UNSENT = 0; XMLHttpRequest.OPENED = 1; XMLHttpRequest.HEADERS_RECEIVED = 2;
  XMLHttpRequest.LOADING = 3; XMLHttpRequest.DONE = 4;

  // IntersectionObserver: an element's box against the viewport (grown by
  // rootMargin, in px), its state reported when first observed, then when
  // it changes as the page scrolls (Ariadne calls __scrolled). Thresholds:
  // the crossing of 0 (in view or not)
  const observers = new Set();
  class IntersectionObserver {
    constructor(cb, opts) {
      this.__cb = cb; this.__targets = new Map(); this.root = null;
      this.rootMargin = (opts && opts.rootMargin) || "0px"; this.thresholds = [0];
      const m = this.rootMargin.split(/\s+/).map(x => parseFloat(x) || 0);
      const [t, r = t, b = t, l = r] = m;
      this.__margin = { t, r, b, l };
    }
    observe(el) {
      if (this.__targets.has(el)) return;
      this.__targets.set(el, undefined);
      observers.add(this);
      g.setTimeout(() => this.__check([el]), 0);
    }
    unobserve(el) { this.__targets.delete(el); }
    disconnect() { this.__targets.clear(); observers.delete(this); }
    takeRecords() { return []; }
    __check(els) {
      const v = view(), m = this.__margin;
      const top = v.sy - m.t, bottom = v.sy + v.h + m.b, left = v.sx - m.l, right = v.sx + v.w + m.r;
      const entries = [];
      for (const el of els || [...this.__targets.keys()]) {
        if (!this.__targets.has(el)) continue;
        const b = boxOf(el);
        let ratio = 0, inter = false;
        if (b) {
          const iw = Math.min(b[0] + b[2], right) - Math.max(b[0], left);
          const ih = Math.min(b[1] + b[3], bottom) - Math.max(b[1], top);
          inter = iw >= 0 && ih >= 0 && (iw > 0 || b[2] === 0) && (ih > 0 || b[3] === 0);
          ratio = inter && b[2] * b[3] > 0 ? (iw * ih) / (b[2] * b[3]) : (inter ? 1 : 0);
        }
        if (this.__targets.get(el) !== inter) {
          this.__targets.set(el, inter);
          const r = b ? new DOMRect(b[0] - v.sx, b[1] - v.sy, b[2], b[3]) : new DOMRect(0, 0, 0, 0);
          entries.push({ target: el, isIntersecting: inter, intersectionRatio: ratio, time: Date.now(),
                         boundingClientRect: r, intersectionRect: inter ? r : new DOMRect(0, 0, 0, 0),
                         rootBounds: new DOMRect(0, 0, v.w, v.h) });
        }
      }
      if (entries.length) {
        try { this.__cb(entries, this); }
        catch (e) { console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
      }
    }
  }
  // the page scrolled: the observers, and scroll events (the document's,
  // bubbling to the window)
  g.__scrolled = function () {
    for (const o of [...observers]) o.__check();
    if (g.document) g.document.dispatchEvent(new Event("scroll", { bubbles: true }));
  };
  // ---- the element interfaces (the HTML Standard's): each element's
  // object is of its tag's interface, which reflects its content attributes
  // as properties (link.rel, script.async, img.loading, input.type...)
  const baseUrl = () => (g.document && g.document.baseURI) || g.location.href;
  // [property, kind, attribute (default: the property in lower case), default]
  // kinds: s string, u URL, b boolean, n integer, e enumerated ([values,
  // missing, invalid]), c CORS setting (null when absent)
  function reflect(cls, spec) {
    for (const [prop, kind, attr0, def] of spec) {
      const a = attr0 || prop.toLowerCase();
      let get, set = function (v) { this.setAttribute(a, v); };
      switch (kind) {
        case "s": get = function () { const v = this.getAttribute(a); return v === null ? (def ?? "") : v; }; break;
        case "u": get = function () {
          const v = this.getAttribute(a);
          if (v === null) return def === "document" ? g.location.href : "";
          try { return new URL(v, baseUrl()).href; } catch (e) { return v; }
        }; break;
        case "b": get = function () { return this.hasAttribute(a); };
          set = function (v) { this.toggleAttribute(a, !!v); }; break;
        case "n": get = function () {
          const v = parseInt(this.getAttribute(a), 10);
          return isNaN(v) ? (def ?? 0) : v;
        }; set = function (v) { this.setAttribute(a, String(Math.trunc(Number(v)) || 0)); }; break;
        case "e": get = function () {
          const [values, missing, invalid] = def, v = this.getAttribute(a);
          if (v === null) return missing;
          const l = v.toLowerCase();
          return values.includes(l) ? l : invalid;
        }; break;
        case "c": get = function () {
          const v = this.getAttribute(a);
          return v === null ? null : v.toLowerCase() === "use-credentials" ? "use-credentials" : "anonymous";
        }; set = function (v) { if (v === null) this.removeAttribute(a); else this.setAttribute(a, v); }; break;
      }
      Object.defineProperty(cls.prototype, prop, { get, set, configurable: true, enumerable: true });
    }
  }
  class HTMLElement extends Element {}
  reflect(HTMLElement, [["lang", "s"], ["dir", "s"], ["accessKey", "s", "accesskey"], ["translate", "b"],
                        ["draggable", "b"], ["inert", "b"], ["nonce", "s"], ["autofocus", "b"]]);
  Object.defineProperty(HTMLElement.prototype, "tabIndex", { configurable: true, enumerable: true,
    get() {
      const v = parseInt(this.getAttribute("tabindex"), 10);
      if (!isNaN(v)) return v;
      return /^(A|AREA|BUTTON|INPUT|SELECT|TEXTAREA|IFRAME|SUMMARY)$/.test(this.nodeName) ? 0 : -1;
    },
    set(v) { this.setAttribute("tabindex", String(Math.trunc(Number(v)) || 0)); } });
  class SVGElement extends Element {}
  const ifaces = { HTMLElement, SVGElement };
  const byTag = {};
  function iface(name, tags, spec, extend) {
    const cls = ({ [name]: class extends (extend || HTMLElement) {} })[name];
    if (spec) reflect(cls, spec);
    for (const t of tags) byTag[t] = cls;
    ifaces[name] = cls;
    return cls;
  }
  // an element's interface, by its namespace ("": HTML's, s: SVG's, m:
  // MathML's, n: another) and its local name (nodeName: maybe prefixed)
  // the HTML Standard's elements whose interface is HTMLElement itself
  const plainElements = new Set(("abbr acronym address article aside b basefont bdi bdo big center cite code dd dfn dt em " +
    "figcaption figure footer header hgroup i kbd main mark nav nobr noembed noframes noscript plaintext rb rp rt rtc ruby " +
    "s samp search section small strike strong sub summary sup tt u var wbr").split(" "));
  function interfaceOf(name, ns) {
    const local = name.slice(name.indexOf(":") + 1);
    if (ns === "s") return local === "svg" ? ifaces.SVGSVGElement : SVGElement;
    if (ns === "m") return g.MathMLElement || Element;
    if (ns === "n") return Element;
    // HTML's: by the local name as it is (in lower case: its own interface;
    // a valid custom element name: HTMLElement; anything else unknown)
    if (local !== local.toLowerCase()) return ifaces.HTMLUnknownElement || HTMLElement;
    if (plainElements.has(local)) return byTag[local.toUpperCase()] || HTMLElement;
    return byTag[local.toUpperCase()] || (/^[a-z][^A-Z\t\n\f\r \/>]*-[^A-Z\t\n\f\r \/>]*$/.test(local) ? HTMLElement : ifaces.HTMLUnknownElement || HTMLElement);
  }
  // a link's URL, in parts (HTMLHyperlinkElementUtils)
  function urlParts(cls) {
    for (const k of ["protocol", "username", "password", "host", "hostname", "port", "pathname", "search", "hash", "origin"])
      Object.defineProperty(cls.prototype, k, { configurable: true, enumerable: true,
        get() { const h = this.href; if (!h) return ""; try { return new URL(h)[k]; } catch (e) { return ""; } },
        set(v) { if (k === "origin") return; const u = new URL(this.href || baseUrl()); u[k] = v; this.href = u.href; } });
    cls.prototype.toString = function () { return this.href; };
  }
  // the rel attribute's supported tokens (the HTML Standard's link types)
  const linkRels = ["alternate", "dns-prefetch", "expect", "icon", "manifest", "modulepreload", "next", "preconnect",
                    "prefetch", "preload", "search", "stylesheet"];
  const anchorRels = ["noreferrer", "noopener", "opener"];
  const relList = cls => Object.defineProperty(cls.prototype, "relList", { configurable: true,
    get() { return tokenList(this, "rel", this.localName === "link" ? linkRels : anchorRels); },
    set(v) { this.relList.value = v; } });
  const controlValue = cls => Object.defineProperty(cls.prototype, "value", { configurable: true, enumerable: true,
    get() { return D("value", this.__h)[0]; }, set(v) { D("setValue", this.__h, str(v)); } });
  const formOwner = cls => Object.defineProperty(cls.prototype, "form", { configurable: true,
    get() { const id = this.getAttribute("form"); return id ? g.document.getElementById(id) : this.closest("form"); } });
  const ref = ["referrerPolicy", "s", "referrerpolicy"], co = ["crossOrigin", "c", "crossorigin"];
  urlParts(iface("HTMLAnchorElement", ["A"], [["href", "u"], ["target", "s"], ["download", "s"], ["rel", "s"],
    ["hreflang", "s"], ["type", "s"], ["ping", "s"], ref]));
  Object.defineProperty(ifaces.HTMLAnchorElement.prototype, "text", { configurable: true,
    get() { return this.textContent; }, set(v) { this.textContent = v; } });
  relList(ifaces.HTMLAnchorElement);
  urlParts(iface("HTMLAreaElement", ["AREA"], [["href", "u"], ["target", "s"], ["download", "s"], ["rel", "s"],
    ["alt", "s"], ["coords", "s"], ["shape", "s"], ref]));
  relList(iface("HTMLLinkElement", ["LINK"], [["href", "u"], ["rel", "s"], ["media", "s"], ["hreflang", "s"],
    ["type", "s"], ["as", "s"], ["sizes", "s"], ["integrity", "s"], ["imageSrcset", "s", "imagesrcset"],
    ["imageSizes", "s", "imagesizes"], ["disabled", "b"], ["fetchPriority", "s", "fetchpriority"], co, ref]));
  iface("HTMLScriptElement", ["SCRIPT"], [["src", "u"], ["type", "s"], ["defer", "b"], ["noModule", "b", "nomodule"],
    ["integrity", "s"], ["charset", "s"], ["event", "s"], ["htmlFor", "s", "for"], co, ref]);
  Object.defineProperties(ifaces.HTMLScriptElement.prototype, {
    text: { configurable: true, get() { return this.textContent; }, set(v) { this.textContent = v; } },
    // a script made by a script is async unless told otherwise ("force async")
    async: { configurable: true, enumerable: true,
      get() { return this.hasAttribute("async") || (!!this.__made && this.__async !== false); },
      set(v) { this.__async = !!v; this.toggleAttribute("async", !!v); } } });
  ifaces.HTMLScriptElement.supports = t => t === "classic";
  iface("HTMLImageElement", ["IMG"], [["src", "u"], ["alt", "s"], ["srcset", "s"], ["sizes", "s"], ["useMap", "s", "usemap"],
    ["isMap", "b", "ismap"], ["loading", "e", null, [["lazy", "eager"], "eager", "eager"]],
    ["decoding", "e", null, [["sync", "async", "auto"], "auto", "auto"]], ["fetchPriority", "s", "fetchpriority"], co, ref]);
  Object.defineProperties(ifaces.HTMLImageElement.prototype, {
    width: { configurable: true, get() { const b = boxOf(this); return b ? b[2] : parseInt(this.getAttribute("width"), 10) || 0; },
             set(v) { this.setAttribute("width", String(v)); } },
    height: { configurable: true, get() { const b = boxOf(this); return b ? b[3] : parseInt(this.getAttribute("height"), 10) || 0; },
              set(v) { this.setAttribute("height", String(v)); } },
    currentSrc: { configurable: true, get() { return this.src; } },
    complete: { configurable: true, get() { return true; } },
    decode: { configurable: true, value() { return Promise.resolve(); } } });
  iface("HTMLIFrameElement", ["IFRAME"], [["src", "u"], ["srcdoc", "s"], ["name", "s"], ["allow", "s"],
    ["allowFullscreen", "b", "allowfullscreen"], ["width", "s"], ["height", "s"], ["loading", "s"], ref]);
  Object.defineProperties(ifaces.HTMLIFrameElement.prototype, {
    // a same-origin frame with no document asked for: its initial
    // about:blank document's realm, made now in this runtime (its real
    // window); another frame: a proxy that carries postMessage
    // its window: a same-origin page's real one (a realm of this runtime:
    // the HTML Standard's similar-origin window agent); a fresh iframe's
    // initial about:blank, made now in this runtime; another's, a proxy
    // that carries what crosses origins (postMessage)
    contentWindow: { configurable: true, get() {
      if (!this.isConnected) return null;
      // a realm made now: its prelude, its init (the frame's page's, or a
      // fresh iframe's initial about:blank)
      const made = ([sid, url, w, h]) => {
        const cw = g.__realm();
        for (const src of prelude()) cw.eval(src);
        cw.__init(url, +w, +h, +sid, true, g.__ctxId, this.__h);
        D("frameRealmCx", sid, String(cw.__ctxId));
        return cw;
      };
      const r = D("frameWindow", this.__h);
      if (r[0] === "ctx" && typeof g.__realmGlobal === "function") { const w = g.__realmGlobal(+r[1]); if (w) return w; }
      if (r[0] === "new" && typeof g.__realm === "function") return made(r.slice(1));
      const b = D("frameRealm", this.__h);
      if (b.length >= 4 && typeof g.__realm === "function") return made(b);
      return proxyFor("frame:" + this.__h);
    } },
    contentDocument: { configurable: true, get() { const w = this.contentWindow; return w && w.__ctxId !== undefined && w.document ? w.document : null; } } });
  const field = [["name", "s"], ["disabled", "b"], ["autocomplete", "s"], ["required", "b"], ["readOnly", "b", "readonly"],
    ["placeholder", "s"]];
  const input = iface("HTMLInputElement", ["INPUT"], field.concat([["accept", "s"], ["alt", "s"], ["src", "u"],
    ["defaultValue", "s", "value"], ["defaultChecked", "b", "checked"], ["max", "s"], ["min", "s"], ["step", "s"],
    ["maxLength", "n", "maxlength", -1], ["minLength", "n", "minlength", -1], ["multiple", "b"], ["pattern", "s"],
    ["size", "n", null, 20], ["inputMode", "s", "inputmode"],
    ["type", "e", null, [["hidden", "text", "search", "tel", "url", "email", "password", "date", "month", "week",
      "time", "datetime-local", "number", "range", "color", "checkbox", "radio", "file", "submit", "image", "reset",
      "button"], "text", "text"]]]));
  controlValue(input); formOwner(input);
  Object.defineProperty(input.prototype, "checked", { configurable: true, enumerable: true,
    get() { return D("checked", this.__h)[0] === "1"; }, set(v) { D("setChecked", this.__h, v ? "1" : "0"); } });
  input.prototype.select = function () {}; input.prototype.setSelectionRange = function () {};
  const textarea = iface("HTMLTextAreaElement", ["TEXTAREA"], field.concat([["rows", "n", null, 2], ["cols", "n", null, 20],
    ["maxLength", "n", "maxlength", -1], ["wrap", "s"]]));
  controlValue(textarea); formOwner(textarea);
  Object.defineProperty(textarea.prototype, "defaultValue", { configurable: true,
    get() { return this.textContent; }, set(v) { this.textContent = v; } });
  const button = iface("HTMLButtonElement", ["BUTTON"], [["name", "s"], ["disabled", "b"], ["value", "s"],
    ["formAction", "u", "formaction"], ["formMethod", "s", "formmethod"], ["formTarget", "s", "formtarget"],
    ["type", "e", null, [["submit", "reset", "button"], "submit", "submit"]]]);
  formOwner(button);
  const option = iface("HTMLOptionElement", ["OPTION"], [["disabled", "b"], ["label", "s"],
    ["defaultSelected", "b", "selected"]]);
  Object.defineProperties(option.prototype, {
    value: { configurable: true, enumerable: true,
      get() { const v = this.getAttribute("value"); return v === null ? this.text : v; },
      set(v) { this.setAttribute("value", v); } },
    text: { configurable: true, get() { return this.textContent.replace(/\s+/g, " ").trim(); },
            set(v) { this.textContent = v; } },
    selected: { configurable: true, get() { const s = this.closest("select"); return !!s && s.value === this.value; },
                set(v) { const s = this.closest("select"); if (s && v) s.value = this.value; } },
    index: { configurable: true, get() { const s = this.closest("select"); return s ? [...s.options].indexOf(this) : 0; } } });
  formOwner(option);
  const select = iface("HTMLSelectElement", ["SELECT"], [["name", "s"], ["disabled", "b"], ["required", "b"],
    ["multiple", "b"], ["size", "n", null, 0], ["autocomplete", "s"]]);
  controlValue(select); formOwner(select);
  Object.defineProperties(select.prototype, {
    // the HTML Standard's: live, the same object each time
    options: { configurable: true, get() { return liveOf(this, "__options", () => [...this.querySelectorAll("option")]); } },
    length: { configurable: true, get() { return this.options.length; } },
    type: { configurable: true, get() { return this.multiple ? "select-multiple" : "select-one"; } },
    selectedIndex: { configurable: true,
      get() { const v = this.value; return [...this.options].findIndex(o => o.value === v); },
      set(i) { const o = this.options[i]; if (o) this.value = o.value; } },
    selectedOptions: { configurable: true, get() {
      return this.__selected || (this.__selected = collection(HTMLCollection, () => [...this.options].filter(o => o.selected), "always")); } } });
  select.prototype.item = function (i) { return this.options[i] || null; };
  const form = iface("HTMLFormElement", ["FORM"], [["action", "u", null, "document"], ["target", "s"], ["name", "s"],
    ["noValidate", "b", "novalidate"], ["acceptCharset", "s", "accept-charset"], ["autocomplete", "s"],
    ["method", "e", null, [["get", "post", "dialog"], "get", "get"]],
    ["enctype", "e", null, [["application/x-www-form-urlencoded", "multipart/form-data", "text/plain"],
      "application/x-www-form-urlencoded", "application/x-www-form-urlencoded"]]]);
  Object.defineProperties(form.prototype, {
    elements: { configurable: true, get() { return this.querySelectorAll("input, select, textarea, button, fieldset, output, object"); } },
    length: { configurable: true, get() { return this.elements.length; } } });
  form.prototype.checkValidity = form.prototype.reportValidity = function () { return true; };
  // submit(): sent, no submit event; requestSubmit(): as a click on its
  // button (the event, which may cancel it); reset(): the controls' first
  // values, and the reset event
  form.prototype.submit = function () { D("submitForm", this.__h, "", "0"); };
  form.prototype.requestSubmit = function (submitter) {
    if (submitter && submitter.form !== this) throw new g.DOMException("requestSubmit: not this form's button", "NotFoundError");
    D("submitForm", this.__h, submitter ? submitter.__h : "", "1");
  };
  form.prototype.reset = function () {
    if (!this.dispatchEvent(new Event("reset", { bubbles: true, cancelable: true }))) return;
    for (const c of this.elements) {
      if (c.nodeName === "INPUT" && (c.type === "checkbox" || c.type === "radio")) c.checked = c.defaultChecked;
      else if (c.nodeName === "INPUT") c.value = c.defaultValue;
      else if (c.nodeName === "TEXTAREA") c.value = c.defaultValue;
      else if (c.nodeName === "SELECT") { const d = [...c.options].find(o => o.defaultSelected) || c.options[0]; if (d) c.value = d.value; }
    }
  };
  iface("HTMLFieldSetElement", ["FIELDSET"], [["disabled", "b"], ["name", "s"]]);
  iface("HTMLOutputElement", ["OUTPUT"], [["name", "s"], ["htmlFor", "s", "for"]]);
  iface("HTMLLabelElement", ["LABEL"], [["htmlFor", "s", "for"]]);
  Object.defineProperty(ifaces.HTMLLabelElement.prototype, "control", { configurable: true,
    get() { const f = this.htmlFor; return f ? g.document.getElementById(f) : this.querySelector("input, select, textarea, button"); } });
  iface("HTMLMetaElement", ["META"], [["name", "s"], ["content", "s"], ["httpEquiv", "s", "http-equiv"], ["media", "s"]]);
  iface("HTMLBaseElement", ["BASE"], [["href", "u", null, "document"], ["target", "s"]]);
  iface("HTMLStyleElement", ["STYLE"], [["media", "s"], ["type", "s"], ["disabled", "b"]]);
  iface("HTMLTitleElement", ["TITLE"]);
  Object.defineProperty(ifaces.HTMLTitleElement.prototype, "text", { configurable: true,
    get() { return this.textContent; }, set(v) { this.textContent = v; } });
  const media = iface("HTMLMediaElement", [], [["src", "u"], ["autoplay", "b"], ["loop", "b"], ["controls", "b"],
    ["defaultMuted", "b", "muted"], ["preload", "s"], co]);
  Object.assign(media.prototype, { play() { return Promise.resolve(); }, pause() {}, load() {}, canPlayType() { return ""; } });
  Object.defineProperties(media.prototype, { paused: { configurable: true, get() { return true; } },
    muted: { configurable: true, get() { return this.hasAttribute("muted"); }, set(v) {} } });
  iface("HTMLVideoElement", ["VIDEO"], [["poster", "u"], ["playsInline", "b", "playsinline"], ["width", "n"], ["height", "n"]], media);
  iface("HTMLAudioElement", ["AUDIO"], null, media);
  iface("HTMLSourceElement", ["SOURCE"], [["src", "u"], ["type", "s"], ["srcset", "s"], ["sizes", "s"], ["media", "s"]]);
  iface("HTMLCanvasElement", ["CANVAS"], [["width", "n", null, 300], ["height", "n", null, 150]]);
  Object.assign(ifaces.HTMLCanvasElement.prototype, { getContext() { return null; }, toDataURL() { return "data:,"; } });
  iface("HTMLTableCellElement", ["TD", "TH"], [["colSpan", "n", "colspan", 1], ["rowSpan", "n", "rowspan", 1],
    ["headers", "s"], ["scope", "s"], ["abbr", "s"]]);
  iface("HTMLTableElement", ["TABLE"]);
  iface("HTMLTableRowElement", ["TR"]);
  iface("HTMLTableSectionElement", ["TBODY", "THEAD", "TFOOT"]);
  iface("HTMLOListElement", ["OL"], [["start", "n", null, 1], ["reversed", "b"], ["type", "s"]]);
  iface("HTMLUListElement", ["UL"]);
  iface("HTMLLIElement", ["LI"], [["value", "n"]]);
  iface("HTMLDetailsElement", ["DETAILS"], [["open", "b"], ["name", "s"]]);
  iface("HTMLDialogElement", ["DIALOG"], [["open", "b"]]);
  Object.assign(ifaces.HTMLDialogElement.prototype, {
    show() { this.open = true; }, showModal() { this.open = true; },
    close(v) { if (this.open) { this.open = false; if (v !== undefined) this.returnValue = String(v); this.dispatchEvent(new Event("close")); } } });
  iface("HTMLTemplateElement", ["TEMPLATE"]);
  iface("HTMLObjectElement", ["OBJECT"], [["data", "u"], ["type", "s"], ["name", "s"], ["width", "s"], ["height", "s"]]);
  iface("HTMLEmbedElement", ["EMBED"], [["src", "u"], ["type", "s"], ["width", "s"], ["height", "s"]]);
  iface("HTMLDataElement", ["DATA"], [["value", "s"]]);
  iface("HTMLTimeElement", ["TIME"], [["dateTime", "s", "datetime"]]);
  iface("HTMLQuoteElement", ["Q", "BLOCKQUOTE"], [["cite", "u"]]);
  iface("HTMLModElement", ["INS", "DEL"], [["cite", "u"], ["dateTime", "s", "datetime"]]);
  for (const [n, tags] of [["HTMLDivElement", ["DIV"]], ["HTMLSpanElement", ["SPAN"]], ["HTMLParagraphElement", ["P"]],
       ["HTMLHeadingElement", ["H1", "H2", "H3", "H4", "H5", "H6"]], ["HTMLBodyElement", ["BODY"]],
       ["HTMLHtmlElement", ["HTML"]], ["HTMLHeadElement", ["HEAD"]], ["HTMLPreElement", ["PRE", "LISTING", "XMP"]],
       ["HTMLBRElement", ["BR"]], ["HTMLHRElement", ["HR"]], ["HTMLPictureElement", ["PICTURE"]],
       ["HTMLDListElement", ["DL"]], ["HTMLMenuElement", ["MENU"]], ["HTMLMapElement", ["MAP"]],
       ["HTMLOptGroupElement", ["OPTGROUP"]], ["HTMLProgressElement", ["PROGRESS"]], ["HTMLMeterElement", ["METER"]],
       ["HTMLSlotElement", ["SLOT"]], ["HTMLTableCaptionElement", ["CAPTION"]], ["HTMLTableColElement", ["COL", "COLGROUP"]],
       ["HTMLUnknownElement", []]])
    iface(n, tags);
  // another frame's window (each frame is a context of its own): what a
  // cross-origin window offers, postMessage (the data as JSON: the
  // structured clone's plain values); Ariadne carries it
  Object.defineProperty(g, "__nodeObject", { configurable: true, value: h => one(D("node", String(h))) });
  Object.defineProperty(g, "__clock", { configurable: true, get() { return clock; } });
  // the prelude's texts (Ariadne's), for a new realm to run; asked once
  let preludeTexts = null;
  const prelude = () => preludeTexts || (preludeTexts = D("preludeSource"));
  // the HTML Standard's cross-origin members: window, self, frames (it),
  // parent, top, opener, closed, length, postMessage, focus, blur, close.
  // One proxy a target ("parent", "top", "frame:" an iframe's handle,
  // "opened"), so that w === w.parent compares as it should
  const proxies = new Map();
  function proxyFor(target) {
    let w = proxies.get(target);
    if (w) return w;
    w = {
      postMessage(data, targetOrigin, transfer) {
        const opts = targetOrigin && typeof targetOrigin === "object" ? targetOrigin : null;
        const o = opts ? opts.targetOrigin : targetOrigin;
        D("postMessage", target, envelope(data, opts ? opts.transfer : transfer), o === undefined ? "/" : String(o));
      },
      focus() {}, blur() {}, close() {},
      get closed() { return false; },
      get length() { return 0; },
      get opener() { return null; },
      // the top's parent is itself; a frame of this window: this window;
      // the parent's parent: the top (Ariadne's frames nest once, mostly)
      get top() { return target.startsWith("frame:") ? g.top : target === "opened" ? w : proxyFor("top"); },
      get parent() { return target.startsWith("frame:") ? g : target === "opened" ? w : proxyFor("top"); },
    };
    w.window = w.self = w.frames = w;
    proxies.set(target, w);
    return w;
  }
  const windowProxy = proxyFor;
  // MessageChannel (the HTML Standard): two entangled ports in this
  // context; a message reaches the other port soon (a task), once it is
  // started (start(), or setting onmessage); ports are not carried to
  // other frames yet
  // a port whose partner lives in another context (a frame, a worker) has
  // [__remote], the partner's global id: its messages go through Ariadne
  const portsById = new Map();
  let portSeq = 0;
  const portId = p => p.__gid || (p.__gid = (g.__sid || "0") + "." + (++portSeq));
  class MessagePort extends EventTarget {
    constructor() { super(); this.__other = null; this.__remote = null; this.__started = false; this.__queue = []; this.__onmessage = null; this.__closed = false; }
    get onmessage() { return this.__onmessage; }
    set onmessage(f) { this.__onmessage = f; this.start(); }
    postMessage(data, transfer) {
      if (this.__closed) return;
      if (this.__remote) { D("postMessage", "port:" + this.__remote, envelope(data, transfer), "*"); return; }
      const to = this.__other;
      if (!to || to.__closed) return;
      let copy;
      try { copy = data === undefined ? undefined : JSON.parse(JSON.stringify(data)); }
      catch (e) { throw new g.DOMException("postMessage: the data cannot be cloned", "DataCloneError"); }
      to.__queue.push({ data: copy, ports: [] });
      if (to.__started) to.__flush();
    }
    start() { if (!this.__started) { this.__started = true; this.__flush(); } }
    close() { this.__closed = true; }
    __flush() {
      if (!this.__queue.length || this.__scheduled) return;
      this.__scheduled = true;
      g.setTimeout(() => {
        this.__scheduled = false;
        const q = this.__queue; this.__queue = [];
        for (const m of q) {
          if (this.__closed) break;
          // its listeners, and onmessage (dispatchEvent calls it)
          this.dispatchEvent(new MessageEvent("message", { data: m.data, ports: m.ports }));
        }
      }, 0);
    }
  }
  class MessageChannel {
    constructor() {
      this.port1 = new MessagePort(); this.port2 = new MessagePort();
      this.port1.__other = this.port2; this.port2.__other = this.port1;
    }
  }
  g.MessageChannel = MessageChannel; g.MessagePort = MessagePort;
  // a message for another context: its data (JSON) and the ports it
  // carries (the HTML Standard's transfer: each moves there; its partner,
  // left here, now speaks to it through Ariadne)
  function envelope(data, transfer) {
    const list = transfer && !Array.isArray(transfer) && transfer.transfer ? transfer.transfer : transfer;
    const ports = [];
    for (const p of list || []) {
      if (!(p instanceof MessagePort)) continue;
      const other = p.__other;
      let partner = p.__remote;
      if (other) {
        partner = portId(other);
        portsById.set(partner, other);
        D("portClaim", partner);
        other.__remote = portId(p); other.__other = null;
      }
      ports.push([portId(p), partner || ""]);
      portsById.delete(portId(p));
      p.__closed = true;
    }
    let json;
    try { json = JSON.stringify({ d: data === undefined ? null : data, p: ports }); }
    catch (e) { throw new g.DOMException("postMessage: the data cannot be cloned", "DataCloneError"); }
    return json;
  }
  // a message from another context: its data, and its ports (made here)
  function unwrap(json) {
    const m = JSON.parse(json);
    const ports = (m.p || []).map(([gid, partner]) => {
      const port = new MessagePort();
      port.__gid = gid; port.__remote = partner || null;
      portsById.set(gid, port);
      D("portClaim", gid);
      return port;
    });
    return { data: m.d, ports };
  }
  // a message for one of this context's ports
  g.__portMessage = function (gid, json) {
    const port = portsById.get(gid);
    if (!port || port.__closed) return;
    const { data, ports } = unwrap(json);
    port.__queue.push({ data, ports });
    if (port.__started) port.__flush();
  };
  // window.open: a tab, if the user just clicked (else null: blocked, as
  // browsers' popup blockers); _self, _top, _parent: this page goes there
  g.open = function (url, target) {
    const t = target === undefined ? "_blank" : String(target).toLowerCase();
    const u = new URL(url === undefined || url === "" ? "about:blank" : String(url),
                      (g.document && g.document.baseURI) || g.location.href).href;
    if (t === "_self" || t === "_top" || t === "_parent") { g.location.assign(u); return g; }
    return D("open", u)[0] === "1" ? windowProxy("opened") : null;
  };
  // a promise rejected and not handled (jsd tells after the run's jobs):
  // the unhandledrejection event (the HTML Standard's), then the console
  // unless a handler cancelled it
  class PromiseRejectionEvent extends Event {
    constructor(type, init) { super(type, init); this.promise = init && init.promise; this.reason = init && init.reason; }
  }
  g.PromiseRejectionEvent = PromiseRejectionEvent;
  g.__unhandledRejection = function (promise, reason) {
    const e = new PromiseRejectionEvent("unhandledrejection", { cancelable: true, promise, reason });
    if (g.dispatchEvent(e))
      console.error("Uncaught (in promise) " + String(reason) + (reason && reason.stack ? "\n" + reason.stack : ""));
  };
  // structuredClone (the HTML Standard's): plain values, objects, arrays,
  // Date, RegExp, Map, Set, ArrayBuffer and typed arrays, Blob, Error;
  // cycles kept; functions and DOM nodes refused (DataCloneError)
  g.structuredClone = function (value) {
    const seen = new Map();
    const clone = v => {
      if (v === null || typeof v !== "object") {
        if (typeof v === "function" || typeof v === "symbol") throw new g.DOMException("structuredClone: " + typeof v + " cannot be cloned", "DataCloneError");
        return v;
      }
      if (seen.has(v)) return seen.get(v);
      let r;
      if (v instanceof Date) r = new Date(v.getTime());
      else if (v instanceof RegExp) r = new RegExp(v.source, v.flags);
      else if (v instanceof ArrayBuffer) r = v.slice(0);
      else if (ArrayBuffer.isView(v)) r = new v.constructor(v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength));
      else if (v instanceof Map) { r = new Map(); seen.set(v, r); for (const [k, x] of v) r.set(clone(k), clone(x)); return r; }
      else if (v instanceof Set) { r = new Set(); seen.set(v, r); for (const x of v) r.add(clone(x)); return r; }
      else if (v instanceof Blob) { r = v.slice(0, v.size, v.type); }
      else if (v instanceof Error) { r = new (g[v.name] || Error)(v.message); }
      else if (v instanceof Node || v instanceof EventTarget) throw new g.DOMException("structuredClone: a platform object cannot be cloned", "DataCloneError");
      else {
        r = Array.isArray(v) ? [] : {};
        seen.set(v, r);
        for (const k of Object.keys(v)) r[k] = clone(v[k]);
        return r;
      }
      seen.set(v, r);
      return r;
    };
    return clone(value);
  };
  // requestIdleCallback: soon, its deadline generous (Ariadne's timers
  // run between frames anyway)
  let idleSeq = 0;
  const idles = new Map();
  g.requestIdleCallback = function (f, options) {
    const id = ++idleSeq, start = Date.now();
    idles.set(id, g.setTimeout(() => {
      idles.delete(id);
      f({ didTimeout: false, timeRemaining: () => Math.max(0, 50 - (Date.now() - start)) });
    }, 1));
    return id;
  };
  g.cancelIdleCallback = function (id) { const t = idles.get(id); if (t !== undefined) { g.clearTimeout(t); idles.delete(id); } };
  // reportError: the error event at the window, then the console
  g.reportError = function (e) {
    const ev = new Event("error", { cancelable: true });
    ev.error = e; ev.message = String(e && e.message || e); ev.filename = ""; ev.lineno = 0; ev.colno = 0;
    if (g.dispatchEvent(ev)) console.error(String(e) + (e && e.stack ? "\n" + e.stack : ""));
  };
  g.crossOriginIsolated = false;
  g.closed = false; g.opener = null;
  // the performance timeline (QuickJS-ng's performance has now and
  // timeOrigin): marks and measures kept, no resource entries
  if (typeof g.performance === "object") {
    const marks = [];
    const P = g.performance;
    P.mark = (name, opts) => { const e = { name: String(name), entryType: "mark", startTime: opts && opts.startTime !== undefined ? opts.startTime : P.now(), duration: 0, detail: opts && opts.detail || null }; marks.push(e); return e; };
    P.measure = (name, start, end) => {
      const t = x => typeof x === "string" ? ((marks.filter(m => m.name === x).pop() || {}).startTime || 0) : x === undefined ? undefined : Number(x);
      const s0 = typeof start === "object" && start ? t(start.start) || 0 : t(start) || 0;
      const e0 = typeof start === "object" && start ? (t(start.end) ?? P.now()) : (t(end) ?? P.now());
      const e = { name: String(name), entryType: "measure", startTime: s0, duration: e0 - s0, detail: null };
      marks.push(e); return e;
    };
    P.getEntries = () => marks.slice();
    P.getEntriesByType = type => marks.filter(m => m.entryType === type);
    P.getEntriesByName = (name, type) => marks.filter(m => m.name === name && (!type || m.entryType === type));
    P.clearMarks = name => { for (let i = marks.length - 1; i >= 0; i--) if (marks[i].entryType === "mark" && (name === undefined || marks[i].name === name)) marks.splice(i, 1); };
    P.clearMeasures = name => { for (let i = marks.length - 1; i >= 0; i--) if (marks[i].entryType === "measure" && (name === undefined || marks[i].name === name)) marks.splice(i, 1); };
    P.toJSON = () => ({ timeOrigin: P.timeOrigin });
    P.timing = { navigationStart: Math.round(P.timeOrigin) };
    P.navigation = { type: 0, redirectCount: 0 };
  }

  // posted to this window itself: a message event, soon
  g.postMessage = function (data, targetOrigin) {
    const e = new MessageEvent("message", { data, origin: g.location.origin, source: g });
    g.setTimeout(() => g.dispatchEvent(e), 0);
  };
  // a message from another frame: [source] "parent", "top", or
  // "frame:" + the iframe's handle here
  g.__message = function (json, origin, source) {
    const { data, ports } = unwrap(json);
    let src = null;
    if (source === "parent") src = g.parent;
    else if (source === "top") src = g.top;
    else if (source.startsWith("frame:")) {
      const el = wrap(source.slice(6), 1, "IFRAME");
      src = el.contentWindow;
    }
    g.dispatchEvent(new MessageEvent("message", { data, origin, source: src, ports }));
  };

  // constraint validation (the HTML Standard's): each control's validity,
  // checkValidity (an invalid event), a custom message; its labels
  class ValidityState {
    constructor(el) { this.__el = el; }
    get __v() { return validityOf(this.__el); }
  }
  const flags = ["valueMissing", "typeMismatch", "patternMismatch", "tooLong", "tooShort", "rangeUnderflow", "rangeOverflow",
                 "stepMismatch", "badInput", "customError"];
  for (const f of flags) Object.defineProperty(ValidityState.prototype, f, { configurable: true, enumerable: true, get() { return !!this.__v[f]; } });
  Object.defineProperty(ValidityState.prototype, "valid", { configurable: true, enumerable: true, get() { const v = this.__v; return !flags.some(f => v[f]); } });
  const barred = el => el.disabled || el.hasAttribute("readonly") && el.nodeName !== "SELECT"
    || (el.nodeName === "INPUT" && ["hidden", "button", "reset", "submit", "image"].includes(el.type) && el.type !== "submit")
    || (el.nodeName === "BUTTON" && el.type !== "submit") || ["FIELDSET", "OUTPUT", "OBJECT"].includes(el.nodeName)
    || !!el.closest("datalist");
  function validityOf(el) {
    const v = {};
    if (el.__customError) v.customError = true;
    if (barred(el)) return v;
    const value = el.value === undefined ? "" : String(el.value), type = el.nodeName === "INPUT" ? el.type : "";
    if (el.required || el.hasAttribute && el.hasAttribute("required")) {
      if (type === "checkbox" || type === "radio") {
        if (type === "checkbox" && !el.checked) v.valueMissing = true;
        if (type === "radio" && ![...(el.form || g.document).querySelectorAll("input[type=radio][name=\"" + el.name + "\"]")].some(r => r.checked)) v.valueMissing = true;
      } else if (value === "") v.valueMissing = true;
    }
    if (value !== "" && el.nodeName !== "SELECT") {
      if (type === "email" && !value.split(el.multiple ? "," : "\u0000").every(x => /^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/.test(x.trim()))) v.typeMismatch = true;
      if (type === "url") { try { new URL(value); } catch (e) { v.typeMismatch = true; } }
      const pat = el.getAttribute("pattern");
      if (pat !== null && ["text", "search", "url", "tel", "email", "password"].includes(type)) {
        try { if (!new RegExp("^(?:" + pat + ")$", "v").test(value)) v.patternMismatch = true; } catch (e) {}
      }
      const max = parseInt(el.getAttribute("maxlength"), 10), min = parseInt(el.getAttribute("minlength"), 10);
      if (el.__dirty && !isNaN(max) && value.length > max) v.tooLong = true;
      if (el.__dirty && !isNaN(min) && value.length < min) v.tooShort = true;
      if (type === "number" || type === "range") {
        const n = parseFloat(value);
        if (isNaN(n)) v.badInput = true;
        else {
          const lo = parseFloat(el.getAttribute("min")), hi = parseFloat(el.getAttribute("max"));
          if (!isNaN(lo) && n < lo) v.rangeUnderflow = true;
          if (!isNaN(hi) && n > hi) v.rangeOverflow = true;
          const st = el.getAttribute("step");
          if (st !== "any") { const step = parseFloat(st) || 1, base = isNaN(lo) ? 0 : lo; if (Math.abs((n - base) / step - Math.round((n - base) / step)) > 1e-9) v.stepMismatch = true; }
        }
      }
    }
    return v;
  }
  const validation = {
    willValidate: { get() { return !barred(this); } },
    validity: { get() { return new ValidityState(this); } },
    validationMessage: { get() {
      const v = validityOf(this);
      if (v.customError) return this.__customError;
      if (v.valueMissing) return "Please fill in this field.";
      if (v.typeMismatch) return this.type === "email" ? "Please enter an email address." : "Please enter a URL.";
      if (v.patternMismatch) return "Please match the requested format.";
      if (v.rangeUnderflow) return "Value must be greater than or equal to " + this.getAttribute("min") + ".";
      if (v.rangeOverflow) return "Value must be less than or equal to " + this.getAttribute("max") + ".";
      if (v.stepMismatch) return "Please enter a valid value.";
      if (v.badInput) return "Please enter a number.";
      if (v.tooLong || v.tooShort) return "Please change the length of this text.";
      return "";
    } },
    labels: { get() {
      const out = [];
      if (this.id) for (const l of g.document.querySelectorAll("label[for=\"" + this.id.replace(/"/g, "") + "\"]")) out.push(l);
      for (let n = this.parentNode; n && n.nodeType === 1; n = n.parentNode) if (n.nodeName === "LABEL" && !out.includes(n) && !n.hasAttribute("for")) out.push(n);
      Object.setPrototypeOf(out, NodeList.prototype);
      return out;
    } },
  };
  const validationMethods = {
    checkValidity() {
      if (barred(this) || new ValidityState(this).valid) return true;
      this.dispatchEvent(new Event("invalid", { cancelable: true }));
      return false;
    },
    reportValidity() { return this.checkValidity(); },
    setCustomValidity(m) { this.__customError = String(m) || ""; if (!this.__customError) delete this.__customError; },
  };
  for (const C of [ifaces.HTMLInputElement, ifaces.HTMLTextAreaElement, ifaces.HTMLSelectElement, ifaces.HTMLButtonElement,
                   ifaces.HTMLFieldSetElement, ifaces.HTMLOutputElement, ifaces.HTMLObjectElement]) {
    if (!C) continue;
    for (const [k, d] of Object.entries(validation)) if (!(k === "labels" && ["HTMLFieldSetElement", "HTMLObjectElement"].includes(C.name)))
      Object.defineProperty(C.prototype, k, Object.assign({ configurable: true, enumerable: true }, d));
    Object.assign(C.prototype, validationMethods);
  }
  ifaces.HTMLFormElement.prototype.checkValidity = function () {
    let ok = true;
    for (const c of this.elements) if (typeof c.checkValidity === "function" && !c.checkValidity()) ok = false;
    return ok;
  };
  ifaces.HTMLFormElement.prototype.reportValidity = ifaces.HTMLFormElement.prototype.checkValidity;
  // inputs' numbers and dates, their text's selection
  const typedValue = {
    valueAsNumber: { get() {
      const v = this.value;
      if (["number", "range"].includes(this.type)) { const n = parseFloat(v); return isNaN(n) ? NaN : n; }
      if (["date", "month", "week", "time", "datetime-local"].includes(this.type)) { const t = Date.parse(this.type === "time" ? "1970-01-01T" + v + "Z" : v + (this.type === "datetime-local" ? "" : "")); return isNaN(t) ? NaN : t; }
      return NaN;
    }, set(n) { if (["number", "range"].includes(this.type)) this.value = String(n); else if (this.type === "date") this.value = new Date(n).toISOString().slice(0, 10); } },
    valueAsDate: { get() { if (this.type !== "date" && this.type !== "datetime-local" && this.type !== "time") return null; const t = this.valueAsNumber; return isNaN(t) ? null : new Date(t); },
                   set(d) { if (this.type === "date") this.value = d ? d.toISOString().slice(0, 10) : ""; } },
    files: { get() { if (this.type !== "file") return null; const f = []; f.item = i => f[i] || null; return f; } },
    list: { get() { const id = this.getAttribute("list"); return id ? g.document.getElementById(id) : null; } },
    indeterminate: { get() { return !!this.__indeterminate; }, set(v) { this.__indeterminate = !!v; } },
    selectionStart: { get() { return this.__selStart ?? String(this.value || "").length; }, set(v) { this.__selStart = v; } },
    selectionEnd: { get() { return this.__selEnd ?? String(this.value || "").length; }, set(v) { this.__selEnd = v; } },
    selectionDirection: { get() { return "none"; }, set(v) {} },
    textLength: { get() { return String(this.value || "").length; } },
  };
  for (const C of [ifaces.HTMLInputElement, ifaces.HTMLTextAreaElement])
    for (const [k, d] of Object.entries(typedValue)) if (!(C === ifaces.HTMLTextAreaElement && ["valueAsNumber", "valueAsDate", "files", "list", "indeterminate"].includes(k)))
      Object.defineProperty(C.prototype, k, Object.assign({ configurable: true, enumerable: true }, d));
  for (const C of [ifaces.HTMLInputElement, ifaces.HTMLTextAreaElement])
    Object.assign(C.prototype, {
      select() { this.__selStart = 0; this.__selEnd = String(this.value || "").length; },
      setSelectionRange(a, b) { this.__selStart = a; this.__selEnd = b; },
      setRangeText(t, a, b) { const v = String(this.value || ""); a = a ?? this.selectionStart; b = b ?? this.selectionEnd; this.value = v.slice(0, a) + t + v.slice(b); },
    });
  Object.assign(ifaces.HTMLInputElement.prototype, {
    stepUp(n = 1) { const s = parseFloat(this.getAttribute("step")) || 1; this.value = String((parseFloat(this.value) || 0) + n * s); },
    stepDown(n = 1) { this.stepUp(-n); },
    showPicker() {},
  });
  // tables (the HTML Standard's table model): rows, sections, cells
  const tableKids = (el, names) => [...el.children].filter(c => names.includes(c.nodeName));
  // a live collection, the same one each time (kept on the element by key)
  const liveOf = (el, key, f) => el[key] || (Object.defineProperty(el, key, { value: collection(HTMLCollection, f, true) }), el[key]);
  const tableRows = t => {
    const out = [];
    const heads = tableKids(t, ["THEAD"]), feet = tableKids(t, ["TFOOT"]);
    for (const h of heads) out.push(...tableKids(h, ["TR"]));
    for (const c of t.children) if (c.nodeName === "TR") out.push(c); else if (c.nodeName === "TBODY") out.push(...tableKids(c, ["TR"]));
    for (const f of feet) out.push(...tableKids(f, ["TR"]));
    return out;
  };
  const insertRowIn = (parent, rows, i, where) => {
    const tr = g.document.createElement("tr");
    if (i === undefined || i === -1 || i === rows.length) {
      if (rows.length && rows[rows.length - 1].parentNode !== parent && where) rows[rows.length - 1].parentNode.appendChild(tr);
      else (where || parent).appendChild(tr);
    } else if (i < -1 || i > rows.length) throw new g.DOMException("insertRow: no such index", "IndexSizeError");
    else rows[i].parentNode.insertBefore(tr, rows[i]);
    return tr;
  };
  Object.defineProperties(ifaces.HTMLTableElement.prototype, {
    caption: { configurable: true, get() { return tableKids(this, ["CAPTION"])[0] || null; } },
    tHead: { configurable: true, get() { return tableKids(this, ["THEAD"])[0] || null; } },
    tFoot: { configurable: true, get() { return tableKids(this, ["TFOOT"])[0] || null; } },
    tBodies: { configurable: true, get() { return liveOf(this, "__tbodies", () => tableKids(this, ["TBODY"])); } },
    rows: { configurable: true, get() { return liveOf(this, "__rows", () => tableRows(this)); } },
  });
  Object.assign(ifaces.HTMLTableElement.prototype, {
    createCaption() { return this.caption || this.insertBefore(g.document.createElement("caption"), this.firstChild); },
    deleteCaption() { const c = this.caption; if (c) c.remove(); },
    createTHead() { return this.tHead || this.insertBefore(g.document.createElement("thead"), tableKids(this, ["CAPTION", "COLGROUP"]).pop()?.nextSibling || this.firstChild); },
    deleteTHead() { const h = this.tHead; if (h) h.remove(); },
    createTFoot() { return this.tFoot || this.appendChild(g.document.createElement("tfoot")); },
    deleteTFoot() { const f = this.tFoot; if (f) f.remove(); },
    createTBody() { const b = g.document.createElement("tbody"), last = tableKids(this, ["TBODY"]).pop(); return last ? this.insertBefore(b, last.nextSibling) : this.appendChild(b); },
    insertRow(i) {
      const rows = tableRows(this);
      const body = tableKids(this, ["TBODY"]).pop();
      return insertRowIn(this, rows, i, body || (rows.length ? null : this.appendChild(g.document.createElement("tbody"))));
    },
    deleteRow(i) { const rows = tableRows(this); const r = rows[i === -1 ? rows.length - 1 : i]; if (r) r.remove(); else if (i !== -1) throw new g.DOMException("deleteRow: no such index", "IndexSizeError"); },
  });
  Object.defineProperty(ifaces.HTMLTableSectionElement.prototype, "rows", { configurable: true, get() { return liveOf(this, "__rows", () => tableKids(this, ["TR"])); } });
  Object.assign(ifaces.HTMLTableSectionElement.prototype, {
    insertRow(i) { return insertRowIn(this, tableKids(this, ["TR"]), i, this); },
    deleteRow(i) { const rows = tableKids(this, ["TR"]); const r = rows[i === -1 ? rows.length - 1 : i]; if (r) r.remove(); },
  });
  Object.defineProperties(ifaces.HTMLTableRowElement.prototype, {
    cells: { configurable: true, get() { return liveOf(this, "__cells", () => tableKids(this, ["TD", "TH"])); } },
    rowIndex: { configurable: true, get() { const t = this.closest("table"); return t ? tableRows(t).indexOf(this) : -1; } },
    sectionRowIndex: { configurable: true, get() { const p = this.parentNode; return p ? tableKids(p, ["TR"]).indexOf(this) : -1; } },
  });
  Object.assign(ifaces.HTMLTableRowElement.prototype, {
    insertCell(i) {
      const td = g.document.createElement("td"), cells = tableKids(this, ["TD", "TH"]);
      if (i === undefined || i === -1 || i === cells.length) this.appendChild(td);
      else if (i < -1 || i > cells.length) throw new g.DOMException("insertCell: no such index", "IndexSizeError");
      else this.insertBefore(td, cells[i]);
      return td;
    },
    deleteCell(i) { const cells = tableKids(this, ["TD", "TH"]); const c = cells[i === -1 ? cells.length - 1 : i]; if (c) c.remove(); },
  });
  Object.defineProperty(ifaces.HTMLTableCellElement.prototype, "cellIndex", { configurable: true, get() { const p = this.parentNode; return p && p.nodeName === "TR" ? tableKids(p, ["TD", "TH"]).indexOf(this) : -1; } });
  g.ValidityState = ValidityState;

  // BroadcastChannel (the HTML Standard's): to the other channels of this
  // name in every context of this origin (frames, tabs, workers: Ariadne
  // carries them), this context's included; not to itself
  const channels = new Set();
  class BroadcastChannel extends EventTarget {
    constructor(name) { super(); this.name = String(name); this.__closed = false; this.onmessage = null; this.onmessageerror = null; channels.add(this); }
    postMessage(data) {
      if (this.__closed) throw new g.DOMException("BroadcastChannel: closed", "InvalidStateError");
      const json = envelope(data, []);
      for (const c of channels) if (c !== this && c.name === this.name && !c.__closed)
        g.setTimeout(() => { if (!c.__closed) c.dispatchEvent(new MessageEvent("message", { data: unwrap(json).data, origin: g.location.origin })); }, 0);
      D("postMessage", "bc:" + this.name, json, "*");
    }
    close() { this.__closed = true; channels.delete(this); }
  }
  g.BroadcastChannel = BroadcastChannel;
  g.__broadcast = function (name, json, origin) {
    for (const c of channels) if (c.name === name && !c.__closed)
      c.dispatchEvent(new MessageEvent("message", { data: unwrap(json).data, origin }));
  };

  // the legacy constructors (named constructors): Image, Option, Audio
  g.Image = function Image(width, height) {
    const img = g.document.createElement("img");
    if (width !== undefined) img.setAttribute("width", String(width));
    if (height !== undefined) img.setAttribute("height", String(height));
    return img;
  };
  g.Image.prototype = ifaces.HTMLImageElement.prototype;
  g.Option = function Option(text, value, defaultSelected, selected) {
    const o = g.document.createElement("option");
    if (text !== undefined && text !== "") o.textContent = String(text);
    if (value !== undefined) o.setAttribute("value", String(value));
    if (defaultSelected) o.setAttribute("selected", "");
    if (selected) o.__selected = true;
    return o;
  };
  g.Option.prototype = option.prototype;
  g.Audio = function Audio(src) {
    const a = g.document.createElement("audio");
    a.setAttribute("preload", "auto");
    if (src !== undefined) a.setAttribute("src", String(src));
    return a;
  };
  g.Audio.prototype = ifaces.HTMLAudioElement.prototype;
  ifaces.SVGSVGElement = ({ SVGSVGElement: class extends SVGElement {} }).SVGSVGElement;
  ifaces.SVGGraphicsElement = SVGElement;
  // an SVG element's href (SVGAnimatedString), href or xlink:href
  Object.defineProperty(SVGElement.prototype, "href", { configurable: true,
    get() { const v = this.getAttribute("href") ?? this.getAttribute("xlink:href") ?? ""; return { baseVal: v, animVal: v }; } });

  // ---- the rest of the DOM's and HTML's core ----
  // ParentNode (elements, documents, fragments): their element children
  const parentNode = {
    children: { get() { return this.__ch || (this.__ch = liveList(HTMLCollection, () => D("elements", this.__h))); } },
    firstElementChild: { get() { return this.children[0] || null; } },
    lastElementChild: { get() { const c = this.children; return c[c.length - 1] || null; } },
    childElementCount: { get() { return this.children.length; } },
  };
  for (const C of [Document, DocumentFragment]) {
    for (const [k, d] of Object.entries(parentNode)) Object.defineProperty(C.prototype, k, Object.assign({ configurable: true }, d));
  }
  // NodeFilter, TreeWalker, NodeIterator: walking a tree in document order
  const NodeFilter = { FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3, SHOW_ALL: 0xFFFFFFFF, SHOW_ELEMENT: 0x1,
    SHOW_ATTRIBUTE: 0x2, SHOW_TEXT: 0x4, SHOW_CDATA_SECTION: 0x8, SHOW_PROCESSING_INSTRUCTION: 0x40, SHOW_COMMENT: 0x80,
    SHOW_DOCUMENT: 0x100, SHOW_DOCUMENT_TYPE: 0x200, SHOW_DOCUMENT_FRAGMENT: 0x400 };
  const accepts = (w, n) => {
    if (!(w.whatToShow & (1 << (n.nodeType - 1)))) return 3;
    const f = w.filter;
    if (!f) return 1;
    return typeof f === "function" ? f(n) : f.acceptNode(n);
  };
  const following = (n, root) => {
    if (n.firstChild) return n.firstChild;
    for (; n && n !== root; n = n.parentNode) if (n.nextSibling) return n.nextSibling;
    return null;
  };
  const preceding = (n, root) => {
    if (n === root) return null;
    let p = n.previousSibling;
    if (!p) return n.parentNode;
    while (p.lastChild) p = p.lastChild;
    return p;
  };
  class TreeWalker {
    constructor(root, whatToShow, filter) { this.root = root; this.whatToShow = whatToShow >>> 0; this.filter = filter || null; this.currentNode = root; }
    __move(step) {
      for (let n = step(this.currentNode, this.root); n; n = step(n, this.root))
        if (accepts(this, n) === 1) { this.currentNode = n; return n; }
      return null;
    }
    nextNode() { return this.__move(following); }
    previousNode() { return this.__move(preceding); }
    parentNode() { for (let n = this.currentNode; n && n !== this.root; ) { n = n.parentNode; if (n && accepts(this, n) === 1) { this.currentNode = n; return n; } } return null; }
    firstChild() { for (let n = this.currentNode.firstChild; n; n = n.nextSibling) if (accepts(this, n) === 1) { this.currentNode = n; return n; } return null; }
    lastChild() { for (let n = this.currentNode.lastChild; n; n = n.previousSibling) if (accepts(this, n) === 1) { this.currentNode = n; return n; } return null; }
    nextSibling() { for (let n = this.currentNode.nextSibling; n; n = n.nextSibling) if (accepts(this, n) === 1) { this.currentNode = n; return n; } return null; }
    previousSibling() { for (let n = this.currentNode.previousSibling; n; n = n.previousSibling) if (accepts(this, n) === 1) { this.currentNode = n; return n; } return null; }
  }
  class NodeIterator {
    constructor(root, whatToShow, filter) { this.root = root; this.whatToShow = whatToShow >>> 0; this.filter = filter || null; this.referenceNode = root; this.pointerBeforeReferenceNode = true; }
    nextNode() {
      let n = this.referenceNode, first = this.pointerBeforeReferenceNode;
      for (;;) {
        if (!first) n = following(n, this.root);
        first = false;
        if (!n) return null;
        if (accepts(this, n) === 1) { this.referenceNode = n; this.pointerBeforeReferenceNode = false; return n; }
      }
    }
    previousNode() {
      let n = this.referenceNode, first = !this.pointerBeforeReferenceNode;
      for (;;) {
        if (!first) n = preceding(n, this.root);
        first = false;
        if (!n) return null;
        if (accepts(this, n) === 1) { this.referenceNode = n; this.pointerBeforeReferenceNode = true; return n; }
      }
    }
    detach() {}
  }
  // Range (the DOM Standard's boundary points), the common parts; Selection
  // (none: Ariadne selects no text in a page yet)
  class AbstractRange {}
  class Range extends AbstractRange {
    constructor() { super(); const d = g.document; this.startContainer = d; this.startOffset = 0; this.endContainer = d; this.endOffset = 0; }
    get collapsed() { return this.startContainer === this.endContainer && this.startOffset === this.endOffset; }
    get commonAncestorContainer() { const a = ancestors(this.startContainer); for (let n = this.endContainer; n; n = n.parentNode) if (a.includes(n)) return n; return null; }
    setStart(n, o) { this.startContainer = n; this.startOffset = o; if (this.endContainer.compareDocumentPosition && n.compareDocumentPosition(this.endContainer) & 2) this.collapse(true); }
    setEnd(n, o) { this.endContainer = n; this.endOffset = o; if (n.compareDocumentPosition(this.startContainer) & 4) this.collapse(false); }
    setStartBefore(n) { const p = n.parentNode; this.setStart(p, [...p.childNodes].indexOf(n)); }
    setStartAfter(n) { const p = n.parentNode; this.setStart(p, [...p.childNodes].indexOf(n) + 1); }
    setEndBefore(n) { const p = n.parentNode; this.setEnd(p, [...p.childNodes].indexOf(n)); }
    setEndAfter(n) { const p = n.parentNode; this.setEnd(p, [...p.childNodes].indexOf(n) + 1); }
    collapse(toStart) { if (toStart) { this.endContainer = this.startContainer; this.endOffset = this.startOffset; } else { this.startContainer = this.endContainer; this.startOffset = this.endOffset; } }
    selectNode(n) { this.setStartBefore(n); this.setEndAfter(n); }
    selectNodeContents(n) { this.startContainer = this.endContainer = n; this.startOffset = 0; this.endOffset = n.nodeType === 1 || n.nodeType === 9 || n.nodeType === 11 ? n.childNodes.length : n.textContent.length; }
    cloneRange() { const r = new Range(); Object.assign(r, { startContainer: this.startContainer, startOffset: this.startOffset, endContainer: this.endContainer, endOffset: this.endOffset }); return r; }
    detach() {}
    __nodes() {
      // the children of the common ancestor wholly inside the range (the common case: one parent)
      const c = this.commonAncestorContainer;
      if (this.startContainer === c && this.endContainer === c && c.nodeType !== 3) return [...c.childNodes].slice(this.startOffset, this.endOffset);
      return [];
    }
    toString() {
      if (this.startContainer === this.endContainer && this.startContainer.nodeType === 3) return this.startContainer.data.slice(this.startOffset, this.endOffset);
      return this.__nodes().map(n => n.textContent).join("");
    }
    cloneContents() { const f = g.document.createDocumentFragment(); for (const n of this.__nodes()) f.appendChild(n.cloneNode(true)); return f; }
    extractContents() { const f = g.document.createDocumentFragment(); for (const n of this.__nodes()) f.appendChild(n); this.collapse(true); return f; }
    deleteContents() {
      if (this.startContainer === this.endContainer && this.startContainer.nodeType === 3) this.startContainer.deleteData(this.startOffset, this.endOffset - this.startOffset);
      else for (const n of this.__nodes()) n.remove();
      this.collapse(true);
    }
    insertNode(n) {
      const c = this.startContainer;
      if (c.nodeType === 3) { const rest = c.splitText(this.startOffset); c.parentNode.insertBefore(n, rest); }
      else c.insertBefore(n, c.childNodes[this.startOffset] || null);
    }
    surroundContents(n) { const f = this.extractContents(); this.insertNode(n); n.appendChild(f); this.selectNode(n); }
    compareBoundaryPoints(how, r) {
      const [a, ao] = how === 0 || how === 3 ? [this.startContainer, this.startOffset] : [this.endContainer, this.endOffset];
      const [b, bo] = how === 0 || how === 1 ? [r.startContainer, r.startOffset] : [r.endContainer, r.endOffset];
      if (a === b) return Math.sign(ao - bo);
      return a.compareDocumentPosition(b) & 4 ? -1 : 1;
    }
    isPointInRange(n, o) { return this.comparePoint(n, o) === 0; }
    comparePoint(n, o) {
      const before = (x, xo, y, yo) => x === y ? xo < yo : !!(x.compareDocumentPosition(y) & 4);
      if (before(n, o, this.startContainer, this.startOffset)) return -1;
      if (before(this.endContainer, this.endOffset, n, o)) return 1;
      return 0;
    }
    intersectsNode(n) { const p = n.parentNode; if (!p) return true; const i = [...p.childNodes].indexOf(n); return this.comparePoint(p, i) <= 0 && this.comparePoint(p, i + 1) >= 0; }
    getBoundingClientRect() { const c = this.startContainer.nodeType === 1 ? this.startContainer : this.startContainer.parentElement; return c ? c.getBoundingClientRect() : new DOMRect(0, 0, 0, 0); }
    getClientRects() { return [this.getBoundingClientRect()]; }
    createContextualFragment(html) { const t = g.document.createElement("template"); t.innerHTML = String(html); const f = g.document.createDocumentFragment(); for (const n of [...t.childNodes]) f.appendChild(n); return f; }
  }
  for (const [k, v] of [["START_TO_START", 0], ["START_TO_END", 1], ["END_TO_END", 2], ["END_TO_START", 3]]) {
    Object.defineProperty(Range, k, { value: v, enumerable: true }); Object.defineProperty(Range.prototype, k, { value: v, enumerable: true });
  }
  class StaticRange extends AbstractRange {
    constructor(i) { super(); Object.assign(this, { startContainer: i.startContainer, startOffset: i.startOffset, endContainer: i.endContainer, endOffset: i.endOffset }); }
    get collapsed() { return this.startContainer === this.endContainer && this.startOffset === this.endOffset; }
  }
  class Selection {
    constructor() { this.__ranges = []; }
    get rangeCount() { return this.__ranges.length; }
    get anchorNode() { const r = this.__ranges[0]; return r ? r.startContainer : null; }
    get anchorOffset() { const r = this.__ranges[0]; return r ? r.startOffset : 0; }
    get focusNode() { const r = this.__ranges[0]; return r ? r.endContainer : null; }
    get focusOffset() { const r = this.__ranges[0]; return r ? r.endOffset : 0; }
    get isCollapsed() { const r = this.__ranges[0]; return !r || r.collapsed; }
    get type() { return !this.__ranges.length ? "None" : this.isCollapsed ? "Caret" : "Range"; }
    get direction() { return this.__ranges.length ? "forwards" : "none"; }
    getRangeAt(i) { if (!this.__ranges[i]) throw new g.DOMException("getRangeAt: no such range", "IndexSizeError"); return this.__ranges[i]; }
    addRange(r) { if (!this.__ranges.length) this.__ranges.push(r); }
    removeRange(r) { this.__ranges = this.__ranges.filter(x => x !== r); }
    removeAllRanges() { this.__ranges = []; }
    empty() { this.__ranges = []; }
    collapse(n, o) { if (!n) { this.__ranges = []; return; } const r = new Range(); r.setStart(n, o || 0); r.collapse(true); this.__ranges = [r]; }
    setPosition(n, o) { this.collapse(n, o); }
    selectAllChildren(n) { const r = new Range(); r.selectNodeContents(n); this.__ranges = [r]; }
    setBaseAndExtent(a, ao, f, fo) { const r = new Range(); r.setStart(a, ao); r.setEnd(f, fo); this.__ranges = [r]; }
    collapseToStart() { const r = this.__ranges[0]; if (r) r.collapse(true); }
    collapseToEnd() { const r = this.__ranges[0]; if (r) r.collapse(false); }
    extend(n, o) { const r = this.__ranges[0]; if (r) r.setEnd(n, o); }
    containsNode(n) { const r = this.__ranges[0]; return !!r && r.intersectsNode(n); }
    deleteFromDocument() { const r = this.__ranges[0]; if (r) r.deleteContents(); }
    modify() {}
    toString() { return this.__ranges.map(r => r.toString()).join(""); }
  }
  const selection = new Selection();
  g.getSelection = () => selection;
  // FontFaceSet (document.fonts): the faces a page adds; none to load (no
  // web fonts in Ariadne yet), so all of them ready
  class FontFace {
    constructor(family, source, descriptors) {
      this.family = String(family); this.status = "unloaded";
      Object.assign(this, { style: "normal", weight: "normal", stretch: "normal", unicodeRange: "U+0-10FFFF", display: "auto" }, descriptors || {});
      this.loaded = Promise.resolve(this);
    }
    load() { this.status = "loaded"; return Promise.resolve(this); }
  }
  class FontFaceSet extends EventTarget {
    constructor() { super(); this.__faces = new Set(); this.ready = Promise.resolve(this); this.status = "loaded"; this.onloading = this.onloadingdone = this.onloadingerror = null; }
    get size() { return this.__faces.size; }
    add(f) { this.__faces.add(f); return this; }
    delete(f) { return this.__faces.delete(f); }
    has(f) { return this.__faces.has(f); }
    clear() { this.__faces.clear(); }
    forEach(fn, t) { this.__faces.forEach(f => fn.call(t, f, f, this)); }
    values() { return this.__faces.values(); } keys() { return this.__faces.values(); } entries() { return this.__faces.entries(); }
    [Symbol.iterator]() { return this.__faces.values(); }
    check() { return true; }
    load() { return Promise.resolve([]); }
  }
  const fonts = new FontFaceSet();
  // Document's other members (the DOM's, HTML's, CSSOM View's)
  Object.defineProperties(Document.prototype, {
    characterSet: { configurable: true, get() { return "UTF-8"; } },
    charset: { configurable: true, get() { return "UTF-8"; } },
    inputEncoding: { configurable: true, get() { return "UTF-8"; } },
    domain: { configurable: true, get() { return g.location.hostname; }, set(v) {} },
    lastModified: { configurable: true, get() {
      const d = new Date(), p = n => String(n).padStart(2, "0");
      return p(d.getMonth() + 1) + "/" + p(d.getDate()) + "/" + d.getFullYear() + " " + p(d.getHours()) + ":" + p(d.getMinutes()) + ":" + p(d.getSeconds());
    } },
    dir: { configurable: true, get() { const e = this.documentElement; return e ? e.dir : ""; }, set(v) { const e = this.documentElement; if (e) e.dir = v; } },
    scrollingElement: { configurable: true, get() { return this.documentElement; } },
    fonts: { configurable: true, get() { return fonts; } },
    designMode: { configurable: true, get() { return "off"; }, set(v) {} },
    embeds: { configurable: true, get() { return this.getElementsByTagName("embed"); } },
    plugins: { configurable: true, get() { return this.getElementsByTagName("embed"); } },
    anchors: { configurable: true, get() { return this.__anchors || (this.__anchors = liveList(HTMLCollection, () => D("queryAll", this.__h, "a[name]"))); } },
  });
  Object.assign(Document.prototype, {
    elementFromPoint(x, y) { return one(D("elementAt", String(Math.round(+x || 0)), String(Math.round(+y || 0)))); },
    elementsFromPoint(x, y) {
      const out = [];
      for (let n = this.elementFromPoint(x, y); n && n.nodeType === 1; n = n.parentNode) out.push(n);
      return out;
    },
    caretPositionFromPoint(x, y) { const n = this.elementFromPoint(x, y); return n ? { offsetNode: n, offset: 0, getClientRect() { return n.getBoundingClientRect(); } } : null; },
  });
  Object.assign(Document.prototype, {
    createRange() { return new Range(); },
    createTreeWalker(root, what, filter) { return new TreeWalker(root, what === undefined ? 0xFFFFFFFF : what, filter); },
    createNodeIterator(root, what, filter) { return new NodeIterator(root, what === undefined ? 0xFFFFFFFF : what, filter); },
    getSelection() { return selection; },
    open() { const b = this.body; if (b) b.replaceChildren(); return this; },
    close() {},
    execCommand() { return false; },
    queryCommandEnabled() { return false; }, queryCommandIndeterm() { return false; }, queryCommandState() { return false; },
    queryCommandSupported() { return false; }, queryCommandValue() { return ""; },
    clear() {}, captureEvents() {}, releaseEvents() {},
    getAnimations() { return []; },
  });
  // Element's other members
  Object.assign(Element.prototype, {
    scroll(x, y) { if (this === g.document.documentElement || this === g.document.body) g.scrollTo(x, y); },
    scrollTo(x, y) { this.scroll(x, y); },
    scrollBy(x, y) { if (this === g.document.documentElement || this === g.document.body) g.scrollBy(x, y); },
    checkVisibility() { return !!boxOf(this) && g.getComputedStyle(this).visibility !== "hidden"; },
    webkitMatchesSelector(s) { return this.matches(s); },
    getAnimations() { return []; },
    animate() { return { play() {}, pause() {}, cancel() {}, finish() {}, reverse() {}, playState: "finished", finished: Promise.resolve(), ready: Promise.resolve(), onfinish: null, oncancel: null }; },
  });
  Object.defineProperties(Element.prototype, {
    slot: { configurable: true, get() { return this.getAttribute("slot") || ""; }, set(v) { this.setAttribute("slot", v); } },
    assignedSlot: { configurable: true, get() { return null; } },
    shadowRoot: { configurable: true, get() { return null; } },
    role: { configurable: true, get() { return this.getAttribute("role"); }, set(v) { if (v === null) this.removeAttribute("role"); else this.setAttribute("role", v); } },
  });
  // ---- the DOM Standard's core (§4: nodes, documents, elements,
  // attributes), its algorithms Ariadne's (Nodes), these its interfaces ----
  const XML_NS = "http://www.w3.org/XML/1998/namespace", XMLNS_NS = "http://www.w3.org/2000/xmlns/";
  const SVG_NS = "http://www.w3.org/2000/svg", MATHML_NS = "http://www.w3.org/1998/Math/MathML";
  const isNode = n => n instanceof Node;
  const needNode = (n, what) => { if (!isNode(n)) throw new TypeError(what + ": the argument is not a Node"); return n; };
  const nullable = v => v === undefined || v === null ? null : String(v);
  const u32 = v => v >>> 0;
  // the node's document, for a node a method makes
  const docOf = n => n.nodeType === 9 ? n : n.ownerDocument;
  // which nodes a script may construct (new Text()...), the others' constructors throwing
  function constructed(obj) {
    if (internal) return false;
    if (obj instanceof Text || obj instanceof Comment || obj instanceof DocumentFragment || obj instanceof Document) return true;
    throw new TypeError("Illegal constructor");
  }
  // Node
  Object.defineProperties(Node.prototype, {
    ownerDocument: { configurable: true, get() { return this.nodeType === 9 ? null : one(D("ownerDocument", this.__h)); } },
    isConnected: { configurable: true, get() { return this.getRootNode().nodeType === 9; } },
    textContent: { configurable: true,
      get() { const r = D("text", this.__h); return r.length ? r[0] : null; },
      set(v) { D("setText", this.__h, v === null || v === undefined ? "" : String(v)); } },
    nodeValue: { configurable: true,
      get() { const t = this.nodeType; return t === 3 || t === 4 || t === 7 || t === 8 ? this.textContent : null; },
      set(v) { const t = this.nodeType; if (t === 3 || t === 4 || t === 7 || t === 8) this.textContent = v === null ? "" : v; } },
    parentElement: { configurable: true, get() { const p = this.parentNode; return p && p.nodeType === 1 ? p : null; } },
    baseURI: { configurable: true, get() { const d = docOf(this); return d && d !== g.document ? d.URL : (g.document ? g.document.baseURI : g.location.href); } },
  });
  Object.assign(Node.prototype, {
    getRootNode() { let n = this; for (let p = n.parentNode; p; p = p.parentNode) n = p; return n; },
    hasChildNodes() { return this.firstChild !== null; },
    appendChild(c) {
      needNode(c, "appendChild");
      const sc = scriptsOf(c); D("insert", this.__h, c.__h, ""); inserted(sc); return c;
    },
    insertBefore(c, ref) {
      needNode(c, "insertBefore");
      if (ref !== null && ref !== undefined) needNode(ref, "insertBefore");
      const sc = scriptsOf(c); D("insert", this.__h, c.__h, ref ? ref.__h : ""); inserted(sc); return c;
    },
    replaceChild(n, o) {
      needNode(n, "replaceChild"); needNode(o, "replaceChild");
      const sc = scriptsOf(n); D("replaceChild", this.__h, n.__h, o.__h); inserted(sc); return o;
    },
    removeChild(c) { needNode(c, "removeChild"); D("removeChild", this.__h, c.__h); return c; },
    contains(o) { if (o === null || o === undefined) return false; needNode(o, "contains"); for (let n = o; n; n = n.parentNode) if (n === this) return true; return false; },
    cloneNode(deep = false) { return one(D("clone", this.__h, deep ? "1" : "0")); },
    isEqualNode(o) { if (o === null || o === undefined) return false; needNode(o, "isEqualNode"); return D("isEqual", this.__h, o.__h)[0] === "1"; },
    isSameNode(o) { return this === o; },
    compareDocumentPosition(o) {
      needNode(o, "compareDocumentPosition");
      if (o === this) return 0;
      // attributes: by their elements (the Standard's steps 3-5)
      let n1 = o, n2 = this, a1 = null, a2 = null;
      if (n1.nodeType === 2) { a1 = n1; n1 = a1.ownerElement; }
      if (n2.nodeType === 2) {
        a2 = n2; n2 = a2.ownerElement;
        if (a1 && n1 && n2 === n1) {
          for (const a of n2.attributes) {
            if (a.__same(a1)) return 32 | 2;
            if (a.__same(a2)) return 32 | 4;
          }
        }
      }
      if (!n1 || !n2) return 1 | 32 | (a1 === null || a2 === null ? 2 : 4);
      // the attribute's own element: it contains it (steps 7, 8)
      if (n1 === n2) return a2 ? 8 | 2 : 16 | 4;
      let r = +D("position", n2.__h, n1.__h)[0];
      // an attribute's element containing the other node: the bits change
      if (a1 && (r & 8)) r = r & ~8;
      if (a2 && (r & 16)) r = r & ~16;
      return r;
    },
    lookupNamespaceURI(prefix) {
      prefix = nullable(prefix); if (prefix === "") prefix = null;
      return locateNamespace(this, prefix);
    },
    lookupPrefix(ns) {
      ns = nullable(ns); if (ns === null || ns === "") return null;
      let n = this;
      if (n.nodeType === 2) { n = n.ownerElement; if (!n) return null; }
      const r = D("lookupPrefix", n.__h, ns); return r.length ? r[0] : null;
    },
    isDefaultNamespace(ns) { ns = nullable(ns); if (ns === "") ns = null; return locateNamespace(this, null) === ns; },
    normalize() {
      // adjacent Text nodes joined, the empty ones out (CDATA sections apart)
      const walk = n => {
        for (let c = n.firstChild; c; ) {
          const next = c.nextSibling;
          if (c.nodeType === 3) {
            if (c.data === "") { c.remove(); c = next; continue; }
            let d = c.data;
            for (let x = c.nextSibling; x && x.nodeType === 3; x = c.nextSibling) { d += x.data; x.remove(); }
            if (d !== c.data) c.data = d;
          } else walk(c);
          c = c.nextSibling;
        }
      };
      walk(this);
    },
  });
  function locateNamespace(n, prefix) {
    if (n.nodeType === 2) { n = n.ownerElement; if (!n) return null; }
    const r = D("lookupNs", n.__h, prefix === null ? "0" : "1" + prefix);
    return r.length ? r[0] : null;
  }
  // ParentNode, ChildNode (the mixins): strings made Text nodes, several
  // nodes one fragment (the Standard's "convert nodes into a node")
  function convertNodes(parent, nodes) {
    const doc = docOf(parent);
    const ns = nodes.map(n => isNode(n) ? n : doc.createTextNode(String(n)));
    if (ns.length === 1) return ns[0];
    const f = doc.createDocumentFragment();
    for (const n of ns) f.appendChild(n);
    return f;
  }
  const parentMixin = {
    prepend(...nodes) { const n = convertNodes(this, nodes); this.insertBefore(n, this.firstChild); },
    append(...nodes) { const n = convertNodes(this, nodes); this.appendChild(n); },
    replaceChildren(...nodes) {
      const n = convertNodes(this, nodes);
      const sc = scriptsOf(n);
      D("replaceAll", this.__h, n.__h);
      inserted(sc);
    },
  };
  const childMixin = {
    before(...nodes) {
      const parent = this.parentNode; if (!parent) return;
      let prev = this.previousSibling;
      while (prev && nodes.includes(prev)) prev = prev.previousSibling;
      const n = convertNodes(this, nodes);
      parent.insertBefore(n, prev ? prev.nextSibling : parent.firstChild);
    },
    after(...nodes) {
      const parent = this.parentNode; if (!parent) return;
      let next = this.nextSibling;
      while (next && nodes.includes(next)) next = next.nextSibling;
      parent.insertBefore(convertNodes(this, nodes), next);
    },
    replaceWith(...nodes) {
      const parent = this.parentNode; if (!parent) return;
      let next = this.nextSibling;
      while (next && nodes.includes(next)) next = next.nextSibling;
      const n = convertNodes(this, nodes);
      if (this.parentNode === parent) parent.replaceChild(n, this); else parent.insertBefore(n, next);
    },
    remove() { if (this.parentNode) D("remove", this.__h); },
  };
  for (const k of ["prepend", "append", "replaceChildren", "before", "after", "replaceWith", "remove"]) delete Node.prototype[k];
  for (const C of [Document, DocumentFragment, Element]) Object.assign(C.prototype, parentMixin);
  for (const C of [CharacterData, DocumentType, Element]) Object.assign(C.prototype, childMixin);
  // CharacterData: offsets and counts in UTF-16 code units, as the Standard's
  Object.defineProperties(CharacterData.prototype, {
    data: { configurable: true, get() { return D("text", this.__h)[0]; },
            set(v) { D("setText", this.__h, v === null ? "" : String(v)); } },
    length: { configurable: true, get() { return this.data.length; } },
  });
  Object.assign(CharacterData.prototype, {
    substringData(offset, count) {
      offset = u32(offset); count = u32(count);
      const d = this.data;
      if (offset > d.length) throw new g.DOMException("the offset is past the data", "IndexSizeError");
      return d.substring(offset, offset + count);
    },
    appendData(t) { this.replaceData(this.length, 0, t); },
    insertData(offset, t) { this.replaceData(offset, 0, t); },
    deleteData(offset, count) { this.replaceData(offset, count, ""); },
    replaceData(offset, count, t) {
      offset = u32(offset); count = u32(count); t = String(t);
      const d = this.data;
      if (offset > d.length) throw new g.DOMException("the offset is past the data", "IndexSizeError");
      if (offset + count > d.length) count = d.length - offset;
      this.data = d.slice(0, offset) + t + d.slice(offset + count);
    },
  });
  Object.assign(Text.prototype, {
    splitText(offset) {
      offset = u32(offset);
      const d = this.data;
      if (offset > d.length) throw new g.DOMException("the offset is past the data", "IndexSizeError");
      const rest = docOf(this).createTextNode(d.slice(offset));
      const p = this.parentNode;
      if (p) p.insertBefore(rest, this.nextSibling);
      this.data = d.slice(0, offset);
      return rest;
    },
  });
  // Document: an HTML document or an XML one, the page's or another
  Object.defineProperties(Document.prototype, {
    documentElement: { configurable: true, get() { return one(D("documentElement", this.__h)); } },
    body: { configurable: true, get() { return one(D("body", this.__h)); } },
    head: { configurable: true, get() { return one(D("head", this.__h)); } },
    title: { configurable: true, get() { return D("title", this.__h)[0]; }, set(v) { D("setTitle", this.__h, String(v)); } },
    URL: { configurable: true, get() { return this === g.document ? g.location.href : (this.__url || "about:blank"); } },
    documentURI: { configurable: true, get() { return this.URL; } },
    contentType: { configurable: true, get() { return D("docInfo", this.__h)[0]; } },
    compatMode: { configurable: true, get() { return D("docInfo", this.__h)[1]; } },
    doctype: { configurable: true, get() { return [...this.childNodes].find(n => n.nodeType === 10) || null; } },
    implementation: { configurable: true, get() { return this.__impl || (this.__impl = makeImplementation(this)); } },
    defaultView: { configurable: true, get() { return this === g.document ? g : null; } },
  });
  // the IDL's names (the qualified names of a document's elements: HTML's
  // in lower case in an HTML document)
  function byTagName(root, qname) {
    qname = String(qname);
    if (qname === "*") return liveList(HTMLCollection, () => D("byTag", root.__h, "*"));
    return liveList(HTMLCollection, () => D("byTagName", root.__h, qname));
  }
  Object.assign(Document.prototype, {
    getElementById(id) { return one(D("byId", this.__h, String(id))); },
    getElementsByTagName(q) { return byTagName(this, q); },
    getElementsByTagNameNS(ns, local) { ns = nullable(ns) ?? ""; local = String(local); return liveList(HTMLCollection, () => D("byTagNameNS", this.__h, ns, local)); },
    createElement(local, options) {
      const el = one(D("create", this.__h, String(local)));
      if (el && this === g.document) el.__made = true;
      return el;
    },
    createElementNS(ns, qname, options) {
      const el = one(D("createNS", this.__h, nullable(ns) ?? "", String(qname)));
      if (el && this === g.document) el.__made = true;
      return el;
    },
    createTextNode(s) { return one(D("createText", this.__h, String(s))); },
    createComment(s) { return one(D("createComment", this.__h, String(s))); },
    createDocumentFragment() { return one(D("createFragment", this.__h)); },
    createProcessingInstruction(target, data) { return one(D("createPi", this.__h, String(target), String(data))); },
    createCDATASection(data) {
      if (D("docInfo", this.__h)[0] === "text/html") throw new g.DOMException("no CDATA sections in an HTML document", "NotSupportedError");
      data = String(data);
      if (data.includes("]]>")) throw new g.DOMException("the data has ]]>", "InvalidCharacterError");
      return one(D("createCdata", this.__h, data));
    },
    importNode(n, deep = false) {
      needNode(n, "importNode");
      if (n.nodeType === 9) throw new g.DOMException("a document cannot be imported", "NotSupportedError");
      if (n.nodeType === 2) return new Attr(internalAttr, { doc: this, ns: n.namespaceURI, prefix: n.prefix, local: n.localName, value: n.value });
      return one(D("import", this.__h, n.__h, deep ? "1" : "0"));
    },
    adoptNode(n) {
      needNode(n, "adoptNode");
      if (n.nodeType === 9) throw new g.DOMException("a document cannot be adopted", "NotSupportedError");
      if (n.nodeType === 2) { if (n.ownerElement) n.ownerElement.removeAttributeNode(n); n.__doc = this; return n; }
      D("adopt", this.__h, n.__h);
      return n;
    },
    createAttribute(local) {
      local = String(local);
      if (!validAttrLocal(local)) throw new g.DOMException("'" + local + "' is not a valid attribute name", "InvalidCharacterError");
      if (this.contentType === "text/html") local = local.toLowerCase();
      return new Attr(internalAttr, { doc: this, ns: null, prefix: null, local, value: "" });
    },
    createAttributeNS(ns, qname) {
      const [n, prefix, local] = validateAndExtract(nullable(ns), String(qname), "attribute");
      return new Attr(internalAttr, { doc: this, ns: n, prefix, local, value: "" });
    },
    createEvent(name) {
      const C = eventInterfaces[String(name).toLowerCase()];
      if (!C) throw new g.DOMException("no event interface " + name, "NotSupportedError");
      const e = new C("");
      e.__uninit = true;
      return e;
    },
  });
  // the Standard's createEvent's table
  const eventInterfaces = {};
  for (const [k, n] of [["beforeunloadevent", "BeforeUnloadEvent"], ["compositionevent", "CompositionEvent"],
      ["customevent", "CustomEvent"], ["devicemotionevent", "DeviceMotionEvent"], ["deviceorientationevent", "DeviceOrientationEvent"],
      ["dragevent", "DragEvent"], ["event", "Event"], ["events", "Event"], ["focusevent", "FocusEvent"],
      ["hashchangeevent", "HashChangeEvent"], ["htmlevents", "Event"], ["keyboardevent", "KeyboardEvent"],
      ["messageevent", "MessageEvent"], ["mouseevent", "MouseEvent"], ["mouseevents", "MouseEvent"],
      ["storageevent", "StorageEvent"], ["svgevents", "Event"], ["textevent", "TextEvent"], ["touchevent", "TouchEvent"],
      ["uievent", "UIEvent"], ["uievents", "UIEvent"]])
    Object.defineProperty(eventInterfaces, k, { enumerable: true, get() { return g[n]; } });
  // name validation (the Standard's §1.4), for the attributes made here
  const validAttrLocal = s => s.length > 0 && !/[\t\n\f\r \u0000\/=>]/.test(s);
  const validPrefix = s => s.length > 0 && !/[\t\n\f\r \u0000\/>]/.test(s);
  function validateAndExtract(ns, qname, context) {
    if (ns === "") ns = null;
    let prefix = null, local = qname;
    const i = qname.indexOf(":");
    if (i >= 0) {
      prefix = qname.slice(0, i); local = qname.slice(i + 1);
      if (!validPrefix(prefix)) throw new g.DOMException("'" + prefix + "' is not a valid prefix", "InvalidCharacterError");
    }
    if (context === "attribute" && !validAttrLocal(local)) throw new g.DOMException("'" + local + "' is not a valid attribute name", "InvalidCharacterError");
    if (prefix !== null && ns === null) throw new g.DOMException("a prefix with no namespace", "NamespaceError");
    if (prefix === "xml" && ns !== XML_NS) throw new g.DOMException("the prefix xml in another namespace", "NamespaceError");
    if ((qname === "xmlns" || prefix === "xmlns") && ns !== XMLNS_NS) throw new g.DOMException("xmlns outside the XMLNS namespace", "NamespaceError");
    if (ns === XMLNS_NS && qname !== "xmlns" && prefix !== "xmlns") throw new g.DOMException("the XMLNS namespace without xmlns", "NamespaceError");
    return [ns, prefix, local];
  }
  // new Document(): an XML document; XMLDocument, what createDocument makes
  class XMLDocument extends Document {}
  g.XMLDocument = XMLDocument;
  function newDocument(ctype, C) {
    const r = D("newDocument", ctype);
    internal = true;
    let d; try { d = make(r[0], 9, "#document", ""); if (C !== Document) Object.setPrototypeOf(d, C.prototype); } finally { internal = false; }
    objects.set(r[0], d);
    return d;
  }
  // DOMImplementation: a document's
  class DOMImplementation {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    createDocumentType(qname, publicId, systemId) {
      return one(D("createDoctype", this.__doc.__h, String(qname), String(publicId), String(systemId)));
    }
    createDocument(ns, qname, doctype = null) {
      if (arguments.length < 2) throw new TypeError("createDocument: a namespace and a qualified name");
      ns = nullable(ns); qname = qname === null ? "" : String(qname);
      if (doctype !== null) needNode(doctype, "createDocument");
      const ctype = ns === XHTML ? "application/xhtml+xml" : ns === SVG_NS ? "image/svg+xml" : "application/xml";
      const d = newDocument(ctype, XMLDocument);
      const el = qname !== "" ? d.createElementNS(ns, qname) : null;
      if (doctype) d.appendChild(doctype);
      if (el) d.appendChild(el);
      return d;
    }
    createHTMLDocument(title) {
      const d = newDocument("text/html", Document);
      d.appendChild(d.implementation.createDocumentType("html", "", ""));
      const html = d.createElement("html"), head = d.createElement("head");
      d.appendChild(html); html.appendChild(head);
      if (title !== undefined) { const t = d.createElement("title"); t.appendChild(d.createTextNode(String(title))); head.appendChild(t); }
      html.appendChild(d.createElement("body"));
      return d;
    }
    hasFeature() { return true; }
  }
  g.DOMImplementation = DOMImplementation;
  function makeImplementation(doc) {
    internal = true;
    try { const i = new DOMImplementation(); i.__doc = doc; return i; } finally { internal = false; }
  }
  // DocumentType
  Object.defineProperties(DocumentType.prototype, {
    name: { configurable: true, get() { return D("doctypeInfo", this.__h)[0]; } },
    publicId: { configurable: true, get() { return D("doctypeInfo", this.__h)[1]; } },
    systemId: { configurable: true, get() { return D("doctypeInfo", this.__h)[2]; } },
  });
  // Element: its names, its namespace
  const nsInfo = el => el.__nsi || (el.__nsi = D("elementNs", el.__h));
  Object.defineProperties(Element.prototype, {
    namespaceURI: { configurable: true, get() { const r = nsInfo(this)[0]; return r[0] === "1" ? r.slice(1) : null; } },
    prefix: { configurable: true, get() { const p = nsInfo(this)[1]; return p === "" ? null : p; } },
    localName: { configurable: true, get() { return nsInfo(this)[2]; } },
    tagName: { configurable: true, get() { return this.nodeName; } },
    attributes: { configurable: true, get() { return this.__map || (this.__map = makeNamedNodeMap(this)); } },
  });
  // attributes, by qualified name or by namespace and local name (ns: "" null)
  Object.assign(Element.prototype, {
    getAttribute(q) { const r = D("getAttr", this.__h, String(q)); return r.length ? r[0] : null; },
    getAttributeNS(ns, local) { const r = D("getAttrNS", this.__h, nullable(ns) ?? "", String(local)); return r.length ? r[0] : null; },
    setAttribute(q, v) { D("setAttr", this.__h, String(q), String(v)); },
    setAttributeNS(ns, q, v) { D("setAttrNS", this.__h, nullable(ns) ?? "", String(q), String(v)); },
    removeAttribute(q) { const a = this.__attrObj(String(q)); D("removeAttr", this.__h, String(q)); if (a) a.__detach(); },
    removeAttributeNS(ns, local) {
      const a = this.__attrObjNS(nullable(ns), String(local));
      D("removeAttrNS", this.__h, nullable(ns) ?? "", String(local)); if (a) a.__detach();
    },
    hasAttribute(q) { return D("getAttr", this.__h, String(q)).length > 0; },
    hasAttributeNS(ns, local) { return D("getAttrNS", this.__h, nullable(ns) ?? "", String(local)).length > 0; },
    hasAttributes() { return D("attrNames", this.__h).length > 0; },
    getAttributeNames() { return D("attrNames", this.__h); },
    toggleAttribute(q, force) {
      q = String(q);
      if (!validAttrLocal(q)) throw new g.DOMException("'" + q + "' is not a valid attribute name", "InvalidCharacterError");
      const has = this.hasAttribute(q);
      if (!has) { if (force === undefined || force) { this.setAttribute(q, ""); return true; } return false; }
      if (force === undefined || !force) { this.removeAttribute(q); return false; }
      return true;
    },
    getAttributeNode(q) { return this.__attrNode(String(q)); },
    getAttributeNodeNS(ns, local) { return this.__attrNodeNS(nullable(ns), String(local)); },
    setAttributeNode(a) { return setAttrNode(this, a); },
    setAttributeNodeNS(a) { return setAttrNode(this, a); },
    removeAttributeNode(a) {
      if (!(a instanceof Attr) || a.__el !== this) throw new g.DOMException("not this element's attribute", "NotFoundError");
      const v = a.value;
      D("removeAttrNS", this.__h, a.namespaceURI ?? "", a.localName);
      a.__detach(v);
      return a;
    },
    getElementsByTagName(q) { return byTagName(this, q); },
    getElementsByTagNameNS(ns, local) { ns = nullable(ns) ?? ""; local = String(local); return liveList(HTMLCollection, () => D("byTagNameNS", this.__h, ns, local)); },
    // the Attr objects: one for each attribute, while it is there
    __attrs() {
      const r = D("attrList", this.__h), out = [];
      const cache = this.__attrCache || (this.__attrCache = new Map());
      for (let i = 0; i + 3 < r.length; i += 4) {
        const key = r[i] + "\u0000" + r[i + 2];
        let a = cache.get(key);
        if (!a) { a = new Attr(internalAttr, { el: this, ns: r[i] || null, prefix: r[i + 1] || null, local: r[i + 2] }); cache.set(key, a); }
        else a.__prefix = r[i + 1] || null;
        out.push(a);
      }
      return out;
    },
    __attrNode(q) {
      const r = D("getAttrNode", this.__h, q);
      return r.length ? this.__attrs().find(a => a.namespaceURI === (r[0] || null) && a.localName === r[2]) || null : null;
    },
    __attrNodeNS(ns, local) { return this.__attrs().find(a => a.namespaceURI === (ns === "" ? null : ns) && a.localName === local) || null; },
    __attrObj(q) { return this.__attrCache ? this.__attrNode(q) : null; },
    __attrObjNS(ns, local) { return this.__attrCache ? this.__attrNodeNS(ns, local) : null; },
  });
  function setAttrNode(el, a) {
    if (!(a instanceof Attr)) throw new TypeError("setAttributeNode: not an Attr");
    if (a.__el && a.__el !== el) throw new g.DOMException("the attribute is another element's", "InUseAttributeError");
    if (a.__el === el) return a;
    const old = el.__attrNodeNS(a.namespaceURI, a.localName);
    const oldValue = old ? old.value : null;
    const q = a.prefix ? a.prefix + ":" + a.localName : a.localName;
    if (a.namespaceURI === null && !a.prefix) D("setAttrNS", el.__h, "", q, a.value);
    else D("setAttrNS", el.__h, a.namespaceURI ?? "", q, a.value);
    if (old) { old.__detach(oldValue); }
    const cache = el.__attrCache || (el.__attrCache = new Map());
    cache.set((a.namespaceURI ?? "") + "\u0000" + a.localName, a);
    a.__el = el; a.__value = undefined;
    return old;
  }
  // Attr: a node of its own (no handle: an attribute is its element's)
  const internalAttr = Symbol("attr");
  class Attr extends Node {
    constructor(key, o) {
      if (key !== internalAttr) throw new TypeError("Illegal constructor");
      internal = true;
      try { super(undefined, 2, ""); } finally { internal = false; }
      this.__el = o.el || null; this.__doc = o.doc || null;
      this.__ns = o.ns ?? null; this.__prefix = o.prefix ?? null; this.__local = o.local;
      this.__value = o.el ? undefined : (o.value ?? "");
    }
    get nodeName() { return this.name; } set nodeName(v) {}
    get nodeType() { return 2; } set nodeType(v) {}
    get namespaceURI() { return this.__ns; }
    get prefix() { return this.__prefix; }
    get localName() { return this.__local; }
    get name() { return this.__prefix ? this.__prefix + ":" + this.__local : this.__local; }
    get value() {
      if (!this.__el) return this.__value;
      const r = D("getAttrNS", this.__el.__h, this.__ns ?? "", this.__local);
      return r.length ? r[0] : "";
    }
    set value(v) {
      v = String(v);
      if (!this.__el) { this.__value = v; return; }
      D("setAttrNS", this.__el.__h, this.__ns ?? "", this.name, v);
    }
    get ownerElement() { return this.__el; }
    get specified() { return true; }
    get ownerDocument() { return this.__el ? this.__el.ownerDocument : this.__doc; }
    get parentNode() { return null; }
    get childNodes() { return list([]); }
    get firstChild() { return null; } get lastChild() { return null; }
    get nextSibling() { return null; } get previousSibling() { return null; }
    get textContent() { return this.value; } set textContent(v) { this.value = v === null ? "" : v; }
    get nodeValue() { return this.value; } set nodeValue(v) { this.value = v === null ? "" : v; }
    get isConnected() { return false; }
    getRootNode() { return this; }
    hasChildNodes() { return false; }
    appendChild() { throw new g.DOMException("an attribute has no children", "HierarchyRequestError"); }
    insertBefore() { throw new g.DOMException("an attribute has no children", "HierarchyRequestError"); }
    replaceChild() { throw new g.DOMException("an attribute has no children", "HierarchyRequestError"); }
    removeChild() { throw new g.DOMException("an attribute has no children", "NotFoundError"); }
    cloneNode() { return new Attr(internalAttr, { doc: this.ownerDocument, ns: this.__ns, prefix: this.__prefix, local: this.__local, value: this.value }); }
    isEqualNode(o) { return o instanceof Attr && o.__ns === this.__ns && o.__local === this.__local && o.value === this.value; }
    normalize() {}
    __same(o) { return this === o; }
    // its element lets it go: it keeps its value
    __detach(v) {
      if (!this.__el) return;
      const el = this.__el;
      this.__value = v !== undefined ? v : this.__value ?? "";
      this.__doc = el.ownerDocument;
      if (el.__attrCache) el.__attrCache.delete((this.__ns ?? "") + "\u0000" + this.__local);
      this.__el = null;
    }
  }
  g.Attr = Attr;
  // NamedNodeMap: an element's attributes, live (indexes, names)
  class NamedNodeMap {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return D("attrNames", this.__el.__h).length; }
    item(i) { return this.__el.__attrs()[u32(i)] || null; }
    getNamedItem(q) { return this.__el.getAttributeNode(q); }
    getNamedItemNS(ns, local) { return this.__el.getAttributeNodeNS(ns, local); }
    setNamedItem(a) { return this.__el.setAttributeNode(a); }
    setNamedItemNS(a) { return this.__el.setAttributeNodeNS(a); }
    removeNamedItem(q) {
      const a = this.__el.getAttributeNode(q);
      if (!a) throw new g.DOMException("no attribute " + q, "NotFoundError");
      return this.__el.removeAttributeNode(a);
    }
    removeNamedItemNS(ns, local) {
      const a = this.__el.getAttributeNodeNS(ns, local);
      if (!a) throw new g.DOMException("no attribute " + local, "NotFoundError");
      return this.__el.removeAttributeNode(a);
    }
    *[Symbol.iterator]() { yield* this.__el.__attrs(); }
  }
  g.NamedNodeMap = NamedNodeMap;
  function makeNamedNodeMap(el) {
    internal = true;
    let m; try { m = new NamedNodeMap(); } finally { internal = false; }
    m.__el = el;
    // indexes and names as properties (a proxy: they change as the attributes do)
    return new Proxy(m, {
      get(t, k, r) {
        if (typeof k === "string") {
          if (/^(0|[1-9]\d*)$/.test(k)) return t.item(+k) ?? undefined;
          if (!(k in t)) { const a = t.__el.getAttributeNode(k); if (a) return a; }
        }
        const v = Reflect.get(t, k, t);
        return typeof v === "function" ? v.bind(t) : v;
      },
      has(t, k) {
        if (typeof k === "string" && /^(0|[1-9]\d*)$/.test(k)) return +k < t.length;
        return k in t || (typeof k === "string" && t.__el.hasAttribute(k));
      },
      ownKeys(t) {
        const n = t.length, keys = [];
        for (let i = 0; i < n; i++) keys.push(String(i));
        for (const q of D("attrNames", t.__el.__h)) if (!keys.includes(q)) keys.push(q);
        return keys;
      },
      getOwnPropertyDescriptor(t, k) {
        if (typeof k === "string" && /^(0|[1-9]\d*)$/.test(k)) { const v = t.item(+k); return v ? { value: v, enumerable: true, configurable: true, writable: false } : undefined; }
        if (typeof k === "string" && t.__el.hasAttribute(k)) return { value: t.__el.getAttributeNode(k), enumerable: false, configurable: true, writable: false };
        return Reflect.getOwnPropertyDescriptor(t, k);
      },
    });
  }
  // a template's contents
  Object.defineProperty(Element.prototype, "content", { configurable: true, get() { return one(D("content", this.__h)) || undefined; } });
  // DOMParser: a document of its own, parsed by the HTML or the XML parser
  g.DOMParser = class DOMParser {
    parseFromString(text, type) {
      type = String(type);
      if (!["text/html", "text/xml", "application/xml", "application/xhtml+xml", "image/svg+xml"].includes(type))
        throw new TypeError("DOMParser: '" + type + "' is not a type it parses");
      const r = D("parseDocument", String(text), type);
      return one(r);
    }
  };
  // ---- CSSOM: style sheets and their rules (§6). A sheet's rules are
  // Ariadne's parse of its text (cssParseSheet: their declarations the
  // grammar's); a sheet a script changes is written back as text, which the
  // cascade then uses instead of its element's (setSheetText) ----
  const inst = C => { internal = true; try { return new C(); } finally { internal = false; } };
  class MediaList {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get mediaText() { return this.__list.join(", "); }
    set mediaText(v) { this.__list = String(v ?? "").split(",").map(x => x.trim().replace(/\s+/g, " ")).filter(Boolean); this.__changed && this.__changed(); }
    get length() { return this.__list.length; }
    item(i) { return this.__list[i >>> 0] ?? null; }
    appendMedium(m) { m = String(m).trim(); if (m && !this.__list.includes(m)) { this.__list.push(m); this.__changed && this.__changed(); } }
    deleteMedium(m) {
      const i = this.__list.indexOf(String(m).trim());
      if (i < 0) throw new g.DOMException("no medium " + m, "NotFoundError");
      this.__list.splice(i, 1); this.__changed && this.__changed();
    }
    toString() { return this.mediaText; }
  }
  const mediaList = (text, changed) => { const m = inst(MediaList); m.__list = []; m.mediaText = text; m.__changed = changed; return m; };
  class CSSRuleList {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return this.__items().length; }
    item(i) { return this.__items()[i >>> 0] ?? null; }
    [Symbol.iterator]() { return this.__items().values(); }
  }
  const ruleList = owner => {
    const t = inst(CSSRuleList);
    Object.defineProperty(t, "__items", { value: () => owner.__rules });
    return new Proxy(t, nodeListHandler);
  };
  class CSSRule {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get type() { return 0; }
    get parentRule() { return this.__parent || null; }
    get parentStyleSheet() { return this.__sheet || null; }
    get cssText() { return this.__text || ""; }
    set cssText(v) {}
  }
  const ruleTypes = [["STYLE_RULE", 1], ["CHARSET_RULE", 2], ["IMPORT_RULE", 3], ["MEDIA_RULE", 4], ["FONT_FACE_RULE", 5],
    ["PAGE_RULE", 6], ["KEYFRAMES_RULE", 7], ["KEYFRAME_RULE", 8], ["MARGIN_RULE", 9], ["NAMESPACE_RULE", 10],
    ["COUNTER_STYLE_RULE", 11], ["SUPPORTS_RULE", 12], ["FONT_FEATURE_VALUES_RULE", 14]];
  for (const [k, v] of ruleTypes) { Object.defineProperty(CSSRule, k, { value: v, enumerable: true }); Object.defineProperty(CSSRule.prototype, k, { value: v, enumerable: true }); }
  const indent = s => s.split("\n").map(l => "  " + l).join("\n");
  const blockText = (head, rules) => head + " {" + (rules.length ? "\n" + rules.map(r => indent(r.cssText)).join("\n") + "\n" : " ") + "}";
  // a rule with rules inside (media, supports, layer, container): grouping
  class CSSGroupingRule extends CSSRule {
    get cssRules() { return this.__list || (this.__list = ruleList(this)); }
    insertRule(rule, index = 0) { return insertInto(this, this.__sheet, String(rule), index, false); }
    deleteRule(index) { deleteFrom(this, index); }
  }
  class CSSConditionRule extends CSSGroupingRule { get conditionText() { return this.__cond; } }
  class CSSMediaRule extends CSSConditionRule {
    get type() { return 4; }
    get media() { return this.__media || (this.__media = mediaList(this.__cond, () => { this.__cond = this.__media.mediaText; changed(this); })); }
    get conditionText() { return this.media.mediaText; }
    get cssText() { return blockText("@media " + this.media.mediaText, this.__rules); }
  }
  class CSSSupportsRule extends CSSConditionRule {
    get type() { return 12; }
    get cssText() { return blockText("@supports " + this.__cond, this.__rules); }
  }
  class CSSContainerRule extends CSSConditionRule {
    get containerName() { const m = /^([^\s(]+)\s/.exec(this.__cond); return m && m[1] !== "not" ? m[1] : ""; }
    get containerQuery() { return this.containerName ? this.__cond.slice(this.containerName.length).trim() : this.__cond; }
    get cssText() { return blockText("@container " + this.__cond, this.__rules); }
  }
  class CSSLayerBlockRule extends CSSGroupingRule {
    get name() { return this.__cond; }
    get cssText() { return blockText("@layer" + (this.__cond ? " " + this.__cond : ""), this.__rules); }
  }
  class CSSScopeRule extends CSSGroupingRule { get cssText() { return blockText("@scope " + this.__cond, this.__rules); } }
  class CSSStartingStyleRule extends CSSGroupingRule { get cssText() { return blockText("@starting-style", this.__rules); } }
  class CSSLayerStatementRule extends CSSRule {
    get nameList() { return Object.freeze(this.__cond.split(",").map(s => s.trim()).filter(Boolean)); }
    get cssText() { return "@layer " + this.nameList.join(", ") + ";"; }
  }
  class CSSStyleRule extends CSSGroupingRule {
    get type() { return 1; }
    get selectorText() { return this.__sel; }
    set selectorText(v) {
      v = String(v);
      // a selector list the selector parser takes, else nothing changes
      try { g.document.createDocumentFragment().querySelector(v); } catch (e) { return; }
      this.__sel = v.trim(); changed(this);
    }
    get style() { return this.__style; }
    set style(v) { this.__style.cssText = v; }
    get cssText() { const d = this.__style.cssText; return this.__sel + " {" + (d ? " " + d : "") + " }"; }
  }
  class CSSPageRule extends CSSGroupingRule {
    get type() { return 6; }
    get selectorText() { return this.__cond; } set selectorText(v) { this.__cond = String(v).trim(); changed(this); }
    get style() { return this.__style; }
    get cssText() { const d = this.__style.cssText; return "@page" + (this.__cond ? " " + this.__cond : "") + " {" + (d ? " " + d : "") + " }"; }
  }
  class CSSFontFaceRule extends CSSRule {
    get type() { return 5; }
    get style() { return this.__style; }
    get cssText() { const d = this.__style.cssText; return "@font-face {" + (d ? " " + d : "") + " }"; }
  }
  class CSSKeyframeRule extends CSSRule {
    get type() { return 8; }
    get keyText() { return this.__sel; } set keyText(v) { this.__sel = String(v).trim(); changed(this); }
    get style() { return this.__style; }
    get cssText() { const d = this.__style.cssText; return this.__sel + " {" + (d ? " " + d : "") + " }"; }
  }
  class CSSKeyframesRule extends CSSRule {
    get type() { return 7; }
    get name() { return this.__cond; } set name(v) { this.__cond = String(v); changed(this); }
    get cssRules() { return this.__list || (this.__list = ruleList(this)); }
    get length() { return this.__rules.length; }
    appendRule(text) {
      const r = JSON.parse(D("cssParseSheet", "@keyframes x { " + String(text) + " }")[0]);
      const k = r[0] && r[0].rules && r[0].rules[0];
      if (!k) return;
      this.__rules.push(makeRule(k, this.__sheet, this)); changed(this);
    }
    deleteRule(key) { const i = this.__rules.findIndex(r => r.keyText === String(key)); if (i >= 0) { this.__rules.splice(i, 1); changed(this); } }
    findRule(key) { return this.__rules.find(r => r.keyText === String(key)) || null; }
    get cssText() { return blockText("@keyframes " + this.__cond, this.__rules); }
  }
  class CSSImportRule extends CSSRule {
    get type() { return 3; }
    get href() { const m = /^(?:url\(\s*)?["']?([^"')\s]*)["']?\)?/.exec(this.__cond); return m ? m[1] : ""; }
    get media() { return this.__media || (this.__media = mediaList(this.__cond.replace(/^(url\([^)]*\)|"[^"]*"|'[^']*')\s*/, ""), () => changed(this))); }
    get styleSheet() { return null; }
    get layerName() { return null; }
    get supportsText() { return null; }
    get cssText() { const m = this.media.mediaText; return "@import url(\"" + this.href + "\")" + (m ? " " + m : "") + ";"; }
  }
  class CSSNamespaceRule extends CSSRule {
    get type() { return 10; }
    get namespaceURI() { const m = /(?:url\(\s*["']?|["'])([^"')]*)/.exec(this.__cond); return m ? m[1] : ""; }
    get prefix() { const m = /^([^\s"'(]+)\s/.exec(this.__cond); return m && m[1] !== "url" ? m[1] : ""; }
    get cssText() { return "@namespace " + (this.prefix ? this.prefix + " " : "") + "url(\"" + this.namespaceURI + "\");"; }
  }
  class CSSCounterStyleRule extends CSSRule { get type() { return 11; } get name() { return this.__cond; } get cssText() { return "@counter-style " + this.__cond + " { " + this.__style.cssText + " }"; } }
  class CSSPropertyRule extends CSSRule { get name() { return this.__cond; } get cssText() { return "@property " + this.__cond + " { " + this.__style.cssText + " }"; } }
  const ruleClasses = { style: CSSStyleRule, media: CSSMediaRule, supports: CSSSupportsRule, container: CSSContainerRule,
    layer: CSSLayerBlockRule, "layer-stmt": CSSLayerStatementRule, scope: CSSScopeRule, "starting-style": CSSStartingStyleRule,
    page: CSSPageRule, "font-face": CSSFontFaceRule, keyframes: CSSKeyframesRule, keyframe: CSSKeyframeRule,
    import: CSSImportRule, namespace: CSSNamespaceRule, "counter-style": CSSCounterStyleRule, property: CSSPropertyRule };
  // a rule object from the parse's JSON
  function makeRule(j, sheet, parent) {
    const C = ruleClasses[j.t];
    if (!C) return null;
    const r = inst(C);
    r.__sheet = sheet; r.__parent = parent || null; r.__cond = j.cond || ""; r.__sel = j.sel || "";
    if (j.decls) r.__style = declarationBlock({ __list: j.decls.map(([name, value, important]) => ({ name, value, important })),
                                                __changed: () => changed(r), __rule: r });
    if (j.rules) r.__rules = j.rules.map(x => makeRule(x, sheet, r)).filter(Boolean);
    else if (C.prototype instanceof CSSGroupingRule) r.__rules = [];
    return r;
  }
  const parseRules = (text, sheet, parent) => JSON.parse(D("cssParseSheet", String(text))[0]).map(j => makeRule(j, sheet, parent)).filter(Boolean);
  // a rule changed: its sheet written back
  const changed = r => { if (r && r.__sheet) r.__sheet.__changed(); };
  function insertInto(owner, sheet, text, index, top) {
    index = index >>> 0;
    if (index > owner.__rules.length) throw new g.DOMException("the index is past the rules", "IndexSizeError");
    const j = JSON.parse(D("cssParseRule", text)[0])[0];
    if (!j) throw new g.DOMException("not a rule Ariadne knows", "SyntaxError");
    if (sheet && sheet.__constructed && j.t === "import") throw new g.DOMException("@import in a constructed sheet", "SyntaxError");
    if (!top && (j.t === "import" || j.t === "namespace")) throw new g.DOMException("@" + j.t + " only at the top", "HierarchyRequestError");
    // @import and @namespace before the others (the hierarchy's constraints)
    const kinds = owner.__rules.map(r => r instanceof CSSImportRule ? 0 : r instanceof CSSNamespaceRule ? 1 : 2);
    const k = j.t === "import" ? 0 : j.t === "namespace" ? 1 : 2;
    if (kinds.slice(0, index).some(x => x > k) || kinds.slice(index).some(x => x < k))
      throw new g.DOMException("a rule out of place", "HierarchyRequestError");
    owner.__rules.splice(index, 0, makeRule(j, sheet, top ? null : owner));
    changed(owner.__rules[index]);
    return index;
  }
  function deleteFrom(owner, index) {
    index = index >>> 0;
    if (index >= owner.__rules.length) throw new g.DOMException("the index is past the rules", "IndexSizeError");
    const [r] = owner.__rules.splice(index, 1);
    r.__parent = null;
    if (owner.__sheet || owner instanceof CSSStyleSheet) (owner.__sheet || owner).__changed();
    r.__sheet = null;
  }
  class StyleSheet {
    constructor() { if (!internal && !(this instanceof CSSStyleSheet)) throw new TypeError("Illegal constructor"); }
    get type() { return "text/css"; }
    get href() { return this.__href || null; }
    get ownerNode() { return this.__owner || null; }
    get parentStyleSheet() { return null; }
    get title() { const o = this.__owner; return o && o.getAttribute("title") || null; }
    get media() { return this.__media || (this.__media = mediaList((this.__owner && this.__owner.getAttribute("media")) || this.__mediaText || "", () => {})); }
    get disabled() { return !!this.__disabled; }
    set disabled(v) { this.__disabled = !!v; this.__changed(); }
  }
  class CSSStyleSheet extends StyleSheet {
    constructor(options = {}) {
      super();
      if (internal) return;
      // a constructed sheet (constructable stylesheets)
      this.__constructed = true; this.__rules = []; this.__disabled = !!options.disabled;
      this.__mediaText = typeof options.media === "string" ? options.media : options.media ? String(options.media.mediaText || "") : "";
      this.__docs = new Set();
    }
    get ownerRule() { return null; }
    __origin() {
      // a sheet of another origin: its rules hidden (CSSOM's origin-clean flag)
      if (this.__href && !this.__clean) throw new g.DOMException("the sheet is another origin's", "SecurityError");
    }
    get cssRules() { this.__origin(); return this.__list || (this.__list = ruleList(this)); }
    get rules() { return this.cssRules; }
    insertRule(rule, index = 0) { this.__origin(); return insertInto(this, this, String(rule), index, true); }
    deleteRule(index) { this.__origin(); deleteFrom(this, index); }
    addRule(selector = "undefined", style = "undefined", index) {
      this.insertRule(String(selector) + " { " + String(style) + " }", index === undefined ? this.__rules.length : index);
      return -1;
    }
    removeRule(index = 0) { this.deleteRule(index); }
    replaceSync(text) {
      if (!this.__constructed) throw new g.DOMException("not a constructed sheet", "NotAllowedError");
      this.__rules = parseRules(text, this, null).filter(r => !(r instanceof CSSImportRule));
      this.__changed();
    }
    replace(text) {
      try { this.replaceSync(text); return Promise.resolve(this); } catch (e) { return Promise.reject(e); }
    }
    get __text() { return this.__disabled ? "" : this.__rules.map(r => r.cssText).join("\n"); }
    // its text to the cascade: its element's sheet, or the documents' adopting it
    __changed() {
      if (this.__constructed) { for (const d of this.__docs) d.__syncAdopted(); return; }
      if (this.__owner) D("setSheetText", this.__owner.__h, this.__base, this.__text);
    }
  }
  // an element's sheet: a <style>'s, made again when its text changes; a
  // <link>'s, once fetched (another origin's: its rules hidden)
  function elementSheet(el) {
    if (!el.isConnected) return null;
    const isLink = el.localName === "link";
    let base;
    if (isLink) {
      const rel = (el.getAttribute("rel") || "").toLowerCase().split(/\s+/);
      if (!rel.includes("stylesheet") || !el.hasAttribute("href")) return null;
      base = el.getAttribute("href");
    } else {
      const ty = el.getAttribute("type");
      if (ty !== null && ty !== "" && ty.toLowerCase() !== "text/css") return null;
      base = el.textContent;
    }
    if (el.__sheet && el.__sheet.__base === base) return el.__sheet;
    let text = base;
    if (isLink) { const r = D("sheetText", el.__h); if (!r.length) return null; text = r[0]; }
    if (el.__sheet) D("clearSheetText", el.__h);
    const s = inst(CSSStyleSheet);
    s.__owner = el; s.__base = base; s.__docs = new Set();
    if (isLink) {
      let u = null;
      try { u = new URL(base, el.ownerDocument.baseURI); } catch (e) {}
      s.__href = u ? u.href : base;
      s.__clean = !u || u.origin === g.location.origin || el.hasAttribute("crossorigin");
    }
    s.__rules = parseRules(text, s, null);
    el.__sheet = s;
    return s;
  }
  for (const k of ["HTMLStyleElement", "HTMLLinkElement"])
    if (ifaces[k]) Object.defineProperty(ifaces[k].prototype, "sheet", { configurable: true, get() { return elementSheet(this); } });
  // StyleSheetList: the document's sheets, in tree order, live
  class StyleSheetList {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return this.__items().length; }
    item(i) { return this.__items()[i >>> 0] ?? null; }
    [Symbol.iterator]() { return this.__items().values(); }
  }
  Object.defineProperty(Document.prototype, "styleSheets", { configurable: true, get() {
    if (this.__sheets) return this.__sheets;
    const t = inst(StyleSheetList), doc = this;
    Object.defineProperty(t, "__items", { value: () =>
      [...doc.querySelectorAll("style, link")].map(elementSheet).filter(Boolean) });
    return (this.__sheets = new Proxy(t, nodeListHandler));
  } });
  // adoptedStyleSheets: constructed sheets only, after the document's own
  Object.defineProperty(Document.prototype, "adoptedStyleSheets", { configurable: true,
    get() {
      if (this.__adopted) return this.__adopted;
      const doc = this, list = [];
      this.__adopted = new Proxy(list, {
        set(t, k, v) { t[k] = v; doc.__adoptedChanged(); return true; },
        deleteProperty(t, k) { delete t[k]; doc.__adoptedChanged(); return true; },
      });
      return this.__adopted;
    },
    set(v) {
      const a = Array.from(v);
      for (const s of a) if (!(s instanceof CSSStyleSheet) || !s.__constructed)
        throw new g.DOMException("only constructed sheets can be adopted", "NotAllowedError");
      const cur = this.adoptedStyleSheets;
      cur.length = 0;
      for (const s of a) cur.push(s);
    } });
  Object.assign(Document.prototype, {
    __adoptedChanged() {
      const list = this.__adopted || [];
      for (const s of list) if (s && s.__docs) s.__docs.add(this);
      this.__syncAdopted();
    },
    __syncAdopted() { D("setAdopted", this.__h, ...[...(this.__adopted || [])].filter(Boolean).map(s => s.__text)); },
  });
  Object.assign(g, { MediaList, CSSRuleList, CSSRule, CSSGroupingRule, CSSConditionRule, CSSMediaRule, CSSSupportsRule,
    CSSContainerRule, CSSLayerBlockRule, CSSLayerStatementRule, CSSScopeRule, CSSStartingStyleRule, CSSStyleRule, CSSPageRule,
    CSSFontFaceRule, CSSKeyframeRule, CSSKeyframesRule, CSSImportRule, CSSNamespaceRule, CSSCounterStyleRule, CSSPropertyRule,
    StyleSheet, CSSStyleSheet, StyleSheetList });
  // the event handlers as properties (onclick...: their own; a page's
  // onclick="..." still answers when none is set)
  const handlerNames = ["abort", "auxclick", "beforeinput", "beforematch", "beforetoggle", "blur", "cancel", "canplay",
    "canplaythrough", "change", "click", "close", "contextlost", "contextmenu", "contextrestored", "copy", "cuechange", "cut",
    "dblclick", "drag", "dragend", "dragenter", "dragleave", "dragover", "dragstart", "drop", "durationchange", "emptied",
    "ended", "error", "focus", "formdata", "input", "invalid", "keydown", "keypress", "keyup", "load", "loadeddata",
    "loadedmetadata", "loadstart", "mousedown", "mouseenter", "mouseleave", "mousemove", "mouseout", "mouseover", "mouseup",
    "paste", "pause", "play", "playing", "progress", "ratechange", "reset", "resize", "scroll", "scrollend",
    "securitypolicyviolation", "seeked", "seeking", "select", "slotchange", "stalled", "submit", "suspend", "timeupdate",
    "toggle", "volumechange", "waiting", "wheel", "pointerover", "pointerenter", "pointerdown", "pointermove", "pointerup",
    "pointercancel", "pointerout", "pointerleave", "gotpointercapture", "lostpointercapture", "animationstart",
    "animationiteration", "animationend", "animationcancel", "transitionrun", "transitionstart", "transitionend",
    "transitioncancel", "selectstart", "selectionchange", "touchstart", "touchend", "touchmove", "touchcancel"];
  const windowHandlers = ["afterprint", "beforeprint", "beforeunload", "hashchange", "languagechange", "message",
    "messageerror", "offline", "online", "pagehide", "pagereveal", "pageshow", "pageswap", "popstate", "rejectionhandled",
    "storage", "unhandledrejection", "unload"];
  const handler = name => ({ configurable: true, enumerable: true,
    get() { return (this.__on && this.__on[name]) || null; },
    set(v) { (this.__on || (this.__on = {}))[name] = typeof v === "function" ? v : null; } });
  for (const h of handlerNames) {
    for (const C of [Element, Document]) Object.defineProperty(C.prototype, "on" + h, handler(h));
    if (!Object.getOwnPropertyDescriptor(g, "on" + h)) Object.defineProperty(g, "on" + h, handler(h));
  }
  for (const h of windowHandlers) if (!Object.getOwnPropertyDescriptor(g, "on" + h)) Object.defineProperty(g, "on" + h, handler(h));
  for (const h of ["readystatechange", "visibilitychange", "fullscreenchange", "fullscreenerror", "pointerlockchange", "pointerlockerror", "freeze", "resume"])
    Object.defineProperty(Document.prototype, "on" + h, handler(h));
  // Screen, its orientation; the visual viewport; the window's bars
  class ScreenOrientation extends EventTarget {
    get type() { const v = view(); return v.w >= v.h ? "landscape-primary" : "portrait-primary"; }
    get angle() { return 0; }
    lock() { return Promise.reject(new g.DOMException("screen.orientation.lock: not here", "NotSupportedError")); }
    unlock() {}
  }
  class Screen extends EventTarget {
    get width() { return view().w; } get height() { return view().h; }
    get availWidth() { return view().w; } get availHeight() { return view().h; }
    get availLeft() { return 0; } get availTop() { return 0; }
    get colorDepth() { return 24; } get pixelDepth() { return 24; }
    get orientation() { return this.__o || (this.__o = new ScreenOrientation()); }
    get isExtended() { return false; }
  }
  class VisualViewport extends EventTarget {
    get width() { return view().w; } get height() { return view().h; } get scale() { return 1; }
    get offsetLeft() { return 0; } get offsetTop() { return 0; }
    get pageLeft() { return view().sx; } get pageTop() { return view().sy; }
  }
  for (const h of ["resize", "scroll", "scrollend"]) Object.defineProperty(VisualViewport.prototype, "on" + h, handler(h));
  class BarProp { get visible() { return true; } }
  // XMLSerializer, DOMTokenList, CSS
  class XMLSerializer { serializeToString(n) { return n.nodeType === 9 ? (n.documentElement ? n.documentElement.outerHTML : "") : n.nodeType === 1 ? n.outerHTML : n.textContent; } }
  const CSS = {
    // CSS.escape (CSSOM's serialize an identifier)
    escape(v) {
      const s = String(v), n = s.length;
      let out = "";
      for (let i = 0; i < n; i++) {
        const c = s.charCodeAt(i);
        if (c === 0) out += "�";
        else if ((c >= 1 && c <= 31) || c === 127 || (i === 0 && c >= 48 && c <= 57) || (i === 1 && c >= 48 && c <= 57 && s.charCodeAt(0) === 45))
          out += "\\" + c.toString(16) + " ";
        else if (i === 0 && n === 1 && c === 45) out += "\\" + s[i];
        else if (c >= 128 || c === 45 || c === 95 || (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122)) out += s[i];
        else out += "\\" + s[i];
      }
      return out;
    },
    // CSS.supports(property, value) or (conditionText): the cascade's own @supports
    supports(a, b) { return (b === undefined ? D("cssSupports", String(a)) : D("cssSupports", String(a), String(b)))[0] === "1"; },
  };
  Object.assign(g, { NodeList, HTMLCollection, CharacterData, Comment, CDATASection, ProcessingInstruction, DocumentType,
    DocumentFragment, NodeFilter, TreeWalker, NodeIterator, AbstractRange, Range, StaticRange, Selection, FontFace, FontFaceSet,
    Screen, ScreenOrientation, VisualViewport, BarProp, XMLSerializer, DOMTokenList, CSS });
  g.screen = new Screen();
  g.visualViewport = new VisualViewport();
  for (const b of ["locationbar", "menubar", "personalbar", "scrollbars", "statusbar", "toolbar"]) g[b] = new BarProp();
  Object.defineProperty(g, "length", { configurable: true, enumerable: true, get() { return g.document ? g.document.getElementsByTagName("iframe").length : 0; } });
  if (g.name === undefined) g.name = "";
  Object.assign(g, { screenX: 0, screenY: 0, screenLeft: 0, screenTop: 0, status: "", originAgentCluster: false });
  if (!("frameElement" in g)) g.frameElement = null;
  Object.assign(g, { stop() {}, focus() {}, blur() {}, close() {}, moveTo() {}, moveBy() {}, resizeTo() {}, resizeBy() {},
                     print() {}, captureEvents() {}, releaseEvents() {} });

  class ResizeObserver { constructor() {} observe() {} unobserve() {} disconnect() {} }
  // MutationObserver (the DOM Standard's §4.3): registrations and records
  // are Ariadne's (Nodes: every change of the tree makes its records); the
  // callbacks called in a microtask after changes, in the observers' order
  class MutationRecord {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
  }
  // records from the operation's strings, from index i: [records, next index]
  function readRecords(r, i, n) {
    const out = [];
    const node = j => r[j] === "" ? null : wrap(r[j], r[j + 1], r[j + 2]);
    const opt = v => v[0] === "1" ? v.slice(1) : null;
    for (let k = 0; k < n && i < r.length; k++) {
      internal = true;
      let rec; try { rec = new MutationRecord(); } finally { internal = false; }
      const def = (name, value) => Object.defineProperty(rec, name, { value, enumerable: true });
      def("type", r[i]); def("target", node(i + 1)); i += 4;
      let c = +r[i++]; const added = list(r.slice(i, i + 3 * c)); i += 3 * c;
      c = +r[i++]; const removed = list(r.slice(i, i + 3 * c)); i += 3 * c;
      def("addedNodes", added); def("removedNodes", removed);
      def("previousSibling", node(i)); i += 3;
      def("nextSibling", node(i)); i += 3;
      def("attributeName", opt(r[i])); def("attributeNamespace", opt(r[i + 1])); def("oldValue", opt(r[i + 2])); i += 3;
      out.push(rec);
    }
    return [out, i];
  }
  const mutationObservers = [];      // this realm's, in the order made
  function queueNotify() {
    if (notifyQueued) return;
    notifyQueued = true;
    Promise.resolve().then(notifyObservers);
  }
  function notifyObservers() {
    notifyQueued = false;
    if (!mutationObservers.length) return;
    const r = D("moNotify", ...mutationObservers.map(o => o.__id));
    const byId = new Map();
    for (let i = 0; i < r.length; ) {
      const id = r[i], n = +r[i + 1];
      const [recs, next] = readRecords(r, i + 2, n);
      byId.set(id, recs); i = next;
    }
    for (const mo of mutationObservers.slice()) {
      const recs = byId.get(mo.__id);
      if (!recs || !recs.length) continue;
      try { mo.__cb.call(mo, recs, mo); } catch (e) { g.reportError(e); }
    }
  }
  class MutationObserver {
    constructor(callback) {
      if (typeof callback !== "function") throw new TypeError("MutationObserver: the callback is not a function");
      this.__cb = callback; this.__id = D("moNew")[0];
      mutationObservers.push(this);
    }
    observe(target, options = {}) {
      needNode(target, "observe");
      const o = Object.assign({}, options);
      if ((o.attributeOldValue !== undefined || o.attributeFilter !== undefined) && o.attributes === undefined) o.attributes = true;
      if (o.characterDataOldValue !== undefined && o.characterData === undefined) o.characterData = true;
      if (!o.childList && !o.attributes && !o.characterData) throw new TypeError("observe: childList, attributes or characterData must be true");
      if (o.attributeOldValue && !o.attributes) throw new TypeError("observe: attributeOldValue without attributes");
      if (o.attributeFilter !== undefined && !o.attributes) throw new TypeError("observe: attributeFilter without attributes");
      if (o.characterDataOldValue && !o.characterData) throw new TypeError("observe: characterDataOldValue without characterData");
      const flags = (o.childList ? "c" : "") + (o.attributes ? "a" : "") + (o.characterData ? "d" : "") + (o.subtree ? "s" : "")
        + (o.attributeOldValue ? "A" : "") + (o.characterDataOldValue ? "D" : "");
      const filter = o.attributeFilter === undefined ? "-" : Array.from(o.attributeFilter, String).join(" ");
      D("moObserve", this.__id, target.__h, flags, filter);
      observing = true;
    }
    disconnect() { D("moDisconnect", this.__id); }
    takeRecords() { const r = D("moTake", this.__id); return readRecords(r, 0, Infinity)[0]; }
  }
  g.MutationRecord = MutationRecord;
  g.IntersectionObserver = IntersectionObserver; g.ResizeObserver = ResizeObserver; g.MutationObserver = MutationObserver;
  g.Headers = Headers; g.Response = Response; g.XMLHttpRequest = XMLHttpRequest;
  g.URLSearchParams = URLSearchParams; g.FormData = FormData; g.AbortController = AbortController; g.AbortSignal = AbortSignal;

  g.window = g; g.self = g; g.top = g; g.parent = g; g.frames = g;
  Object.setPrototypeOf(g, EventTarget.prototype);
  // the window's methods called bare (addEventListener("load", ...) at a
  // script's top level): the window is their this, as in browsers
  for (const k of ["addEventListener", "removeEventListener", "dispatchEvent"]) {
    const f = EventTarget.prototype[k];
    g[k] = function (...a) { return f.apply(this === undefined || this === null ? g : this, a); };
  }
  g.Node = Node; g.Element = Element; g.Text = Text; g.Document = Document;
  for (const k in ifaces) g[k] = ifaces[k];
  g.EventTarget = EventTarget; g.Event = Event; g.CustomEvent = CustomEvent; g.MessageEvent = MessageEvent; g.DOMRect = DOMRect;
  Object.assign(g, { DOMRectReadOnly, DOMPoint, DOMPointReadOnly, DOMQuad, DOMMatrix, DOMMatrixReadOnly, WebKitCSSMatrix: DOMMatrix });
  Object.assign(g, eventFamily);
  Object.defineProperty(g, "event", { configurable: true, enumerable: true, get() { return g.__currentEvent; }, set(v) {} });
  // Navigator (the HTML Standard's): the compatibility values every browser
  // gives (appCodeName, appName, appVersion, product, productSub; vendor
  // may be ""), the language, the platform, no plugins; sendBeacon: a POST
  // sent after this run, its answer unread
  const ua = "Mozilla/5.0 (MyNOS) Ariadne/0.1";
  class Navigator {
    get userAgent() { return ua; }
    get appCodeName() { return "Mozilla"; }
    get appName() { return "Netscape"; }
    get appVersion() { return ua.slice("Mozilla/".length); }
    get product() { return "Gecko"; }
    get productSub() { return "20030107"; }
    get vendor() { return ""; }
    get vendorSub() { return ""; }
    get platform() { return "MyNOS"; }
    get language() { return "en"; }
    get languages() { return ["en"]; }
    get cookieEnabled() { return true; }
    get onLine() { return true; }
    get hardwareConcurrency() { return 1; }
    get maxTouchPoints() { return 0; }
    get webdriver() { return false; }
    get pdfViewerEnabled() { return false; }
    get doNotTrack() { return null; }
    // the user's activation (the HTML Standard's): clicked ever, and lately
    get userActivation() {
      const a = D("activation");
      return { hasBeenActive: a[0] === "1", isActive: a[1] === "1" };
    }
    get plugins() { const p = []; p.item = () => null; p.namedItem = () => null; p.refresh = () => {}; return p; }
    get mimeTypes() { const m = []; m.item = () => null; m.namedItem = () => null; return m; }
    javaEnabled() { return false; }
    sendBeacon(url, data) {
      const u = new URL(String(url), (g.document && g.document.baseURI) || g.location.href).href;
      const b = extractBody(data);
      g.setTimeout(() => { try { request("POST", u, withType(null, b), b ? b.text : "", "no-cors"); } catch (e) {} }, 0);
      return true;
    }
  }
  g.Navigator = Navigator;
  g.navigator = new Navigator();
  g.clientInformation = g.navigator;
  g.devicePixelRatio = 1;
  for (const [k, f] of [["innerWidth", v => v.w], ["innerHeight", v => v.h], ["outerWidth", v => v.w],
                        ["outerHeight", v => v.h], ["scrollX", v => v.sx], ["scrollY", v => v.sy],
                        ["pageXOffset", v => v.sx], ["pageYOffset", v => v.sy]])
    Object.defineProperty(g, k, { get: () => f(view()), configurable: true });
  // getComputedStyle: the cascade's computed values (the browser's)
  g.getComputedStyle = function (el, pseudo) {
    if (!(el instanceof Element)) throw new TypeError("getComputedStyle: not an Element");
    return declarationBlock({ __computed: el, __readonly: true });
  };
  g.CSSStyleDeclaration = CSSStyleDeclaration;
  // matchMedia: a MediaQueryList, its query evaluated by the cascade's own
  // test against the viewport as it is now
  class MediaQueryList extends EventTarget {
    constructor(q) { super(); this.media = String(q); this.onchange = null; }
    get matches() { return D("matchMedia", this.media)[0] === "1"; }
    addListener(f) { this.addEventListener("change", f); }
    removeListener(f) { this.removeEventListener("change", f); }
  }
  g.MediaQueryList = MediaQueryList;
  g.matchMedia = q => new MediaQueryList(q);
  // Storage (the HTML Standard's): localStorage the origin's (Ariadne
  // keeps it for every page of the origin), sessionStorage this page's;
  // its items as properties too (localStorage.theme)
  class Storage {
    constructor(back) { Object.defineProperty(this, "__b", { value: back }); }
    get length() { return this.__b.keys().length; }
    key(i) { const k = this.__b.keys(); return i >= 0 && i < k.length ? k[i] : null; }
    getItem(k) { return this.__b.get(String(k)); }
    setItem(k, v) { this.__b.set(String(k), String(v)); }
    removeItem(k) { this.__b.remove(String(k)); }
    clear() { this.__b.clear(); }
  }
  const storageProxy = st => new Proxy(st, {
    get(t, k) { if (typeof k !== "string" || k in t) return Reflect.get(t, k, t); const v = t.getItem(k); return v === null ? undefined : v; },
    set(t, k, v) { if (typeof k !== "string" || k in t) return Reflect.set(t, k, v, t); t.setItem(k, v); return true; },
    deleteProperty(t, k) { if (typeof k === "string" && !(k in t)) t.removeItem(k); return true; },
    has(t, k) { return k in t || (typeof k === "string" && t.getItem(k) !== null); },
    ownKeys(t) { return t.__b.keys(); },
    getOwnPropertyDescriptor(t, k) { const v = typeof k === "string" ? t.getItem(k) : null; return v === null ? undefined : { value: v, writable: true, enumerable: true, configurable: true }; },
  });
  const local = { get: k => { const r = D("storage", "get", k); return r.length ? r[0] : null; },
                  set: (k, v) => D("storage", "set", k, v), remove: k => D("storage", "remove", k),
                  clear: () => D("storage", "clear"), keys: () => D("storage", "keys") };
  const session = (() => { const m = new Map(); return { get: k => m.has(k) ? m.get(k) : null, set: (k, v) => m.set(k, v),
    remove: k => m.delete(k), clear: () => m.clear(), keys: () => [...m.keys()] }; })();
  g.Storage = Storage;
  g.localStorage = storageProxy(new Storage(local));
  g.sessionStorage = storageProxy(new Storage(session));
  g.alert = m => console.log("alert: " + m);
  g.confirm = () => false; g.prompt = () => null;
  g.scrollTo = g.scroll = function (x, y) {
    if (typeof x === "object" && x) { y = x.top; x = x.left; }
    D("scrollTo", String(Math.round(+x || 0)), String(Math.round(+y || 0)));
  };
  g.scrollBy = function (dx, dy) {
    if (typeof dx === "object" && dx) { dy = dx.top; dx = dx.left; }
    const v = view(); g.scrollTo(v.sx + (+dx || 0), v.sy + (+dy || 0));
  };
  g.__readyState = "loading";

  g.__init = function (url, width, height, sid, framed, parentCtx, frameHandle) {
    g.__sid = String(sid);
    // in a frame: its parent and the top, a same-origin parent's real
    // window (a realm of this runtime), else proxies; its iframe element,
    // the parent's, if it may see it
    if (framed) {
      const p = parentCtx >= 0 && typeof g.__realmGlobal === "function" ? g.__realmGlobal(parentCtx) : undefined;
      if (p) {
        g.parent = p; g.top = p.top;
        // one agent: one tree clock (the live collections' caches)
        if (p.__clock) clock = p.__clock;
        Object.defineProperty(g, "frameElement", { configurable: true, get() { return frameHandle ? p.__nodeObject(frameHandle) : null; } });
      } else {
        g.parent = proxyFor("parent"); g.top = proxyFor("top");
        g.frameElement = null;
      }
    }
    // Location (the HTML Standard): its URL, and navigating: Ariadne goes
    // there after this run (navigation is asynchronous); a change of the
    // fragment alone stays in the page (a scroll, hashchange)
    let here = new URL(url);
    const navigate = (to, replace) => {
      const u = new URL(String(to), (g.document && g.document.baseURI) || here.href);
      const same = u.href.split("#")[0] === here.href.split("#")[0];
      if (same && u.href.includes("#")) {
        const old = here.href;
        here = u;
        const id = decodeURIComponent(u.hash.slice(1));
        const el = id && (g.document.getElementById(id) || g.document.querySelector("a[name=\"" + id.replace(/"/g, "") + "\"]"));
        if (el) el.scrollIntoView(); else if (id === "" || id === "top") g.scrollTo(0, 0);
        const e = new Event("hashchange"); e.oldURL = old; e.newURL = u.href;
        g.setTimeout(() => g.dispatchEvent(e), 0);
        return;
      }
      D("navigate", u.href, replace ? "1" : "0");
    };
    class Location {
      get href() { return here.href; } set href(v) { navigate(v, false); }
      assign(v) { navigate(v, false); }
      replace(v) { navigate(v, true); }
      reload() { D("navigate", here.href, "1"); }
      toString() { return here.href; }
      get origin() { return here.origin; }
      get ancestorOrigins() { return []; }
    }
    for (const k of ["protocol", "host", "hostname", "port", "pathname", "search", "hash"])
      Object.defineProperty(Location.prototype, k, { enumerable: true, configurable: true,
        get() { return here[k]; },
        set(v) { const u = new URL(here.href); u[k] = v; navigate(u.href, false); } });
    const loc = new Location();
    Object.defineProperty(g, "location", { configurable: true, enumerable: true,
      get() { return loc; }, set(v) { navigate(v, false); } });
    g.Location = Location;
    // History (the HTML Standard's session history, this document's
    // entries): pushState and replaceState change the URL and the state
    // without loading; back, forward, go move among them (popstate)
    const entries = [{ url: here.href, state: null }];
    let at = 0;
    const sameOrigin = u => u.origin === here.origin || (here.origin === "null" && u.href.split("#")[0] === here.href.split("#")[0]);
    const setEntry = (url, state, push) => {
      const u = url === undefined || url === null ? here : new URL(String(url), here.href);
      if (!sameOrigin(u)) throw new g.DOMException("history: another origin's URL", "SecurityError");
      const clone = state === undefined ? null : g.structuredClone(state);
      if (push) { entries.splice(at + 1); entries.push({ url: u.href, state: clone }); at = entries.length - 1; }
      else entries[at] = { url: u.href, state: clone };
      here = u;
    };
    class History {
      get length() { return entries.length; }
      get state() { return entries[at].state; }
      get scrollRestoration() { return "auto"; } set scrollRestoration(v) {}
      pushState(state, title, url) { setEntry(url, state, true); }
      replaceState(state, title, url) { setEntry(url, state, false); }
      go(n) {
        n = Math.trunc(Number(n) || 0);
        if (n === 0) { loc.reload(); return; }
        const to = at + n;
        if (to < 0 || to >= entries.length) return;
        g.setTimeout(() => {
          at = to; here = new URL(entries[at].url);
          g.dispatchEvent(Object.assign(new Event("popstate"), { state: entries[at].state }));
        }, 0);
      }
      back() { this.go(-1); }
      forward() { this.go(1); }
    }
    g.History = History;
    g.history = new History();
    g.origin = here.origin;
    g.isSecureContext = here.protocol === "https:" || here.hostname === "localhost" || here.protocol === "about:";
    g.document = one(D("document"));
    // the page's own scripts: Ariadne runs them
    markStarted(g.document);
  };
  // an event from the user (Ariadne): whether its default action stays
  // an event from the user (or Ariadne: an iframe's load): trusted, of its
  // kind; a click a PointerEvent at its place in the viewport
  g.__event = function (h, type, name, what, x, y) {
    const n = wrap(h, type, name);
    let ev;
    if (what === "click")
      ev = new PointerEvent("click", { bubbles: true, cancelable: true, composed: true, view: g, detail: 1,
                                       clientX: x || 0, clientY: y || 0, screenX: x || 0, screenY: y || 0,
                                       pointerType: "mouse", isPrimary: true, pointerId: 1 });
    else if (what === "input") ev = new InputEvent("input", { bubbles: true, composed: true, inputType: "insertText" });
    else if (what === "submit") ev = new SubmitEvent("submit", { bubbles: true, cancelable: true });
    else if (what === "focus" || what === "blur") ev = new FocusEvent(what, { composed: true, view: g });
    else ev = new Event(what, { bubbles: what !== "load", cancelable: false });
    ev.__byUser = true;
    return n.dispatchEvent(ev);
  };
  // the document's readiness (the HTML Standard's "the end"): interactive
  // (readystatechange, then DOMContentLoaded), complete (readystatechange,
  // then the window's load)
  g.__afterScripts = function () {
    g.__readyState = "interactive";
    g.document.dispatchEvent(new Event("readystatechange"));
    g.document.dispatchEvent(new Event("DOMContentLoaded", { bubbles: true }));
    // the load event: now, unless iframes delay it (Ariadne calls
    // __windowLoad once they have loaded)
    if (!g.document.querySelector("iframe")) g.__windowLoad();
  };
  let windowLoaded = false;
  g.__windowLoad = function () {
    if (windowLoaded) return;
    windowLoaded = true;
    g.__readyState = "complete";
    g.document.dispatchEvent(new Event("readystatechange"));
    g.dispatchEvent(new Event("load"));
    const ps = new Event("pageshow"); ps.persisted = false;
    g.dispatchEvent(ps);
  };
})();
|js}

(* URL: QuickJS has none (it is the browser's): a small one, for the
   prelude's location and links *)
let url_polyfill = {js|
(function () {
  // The URL Standard (url.spec.whatwg.org): its basic URL parser (the state
  // machine), host parsing (domains, IPv4, IPv6, opaque hosts), the
  // serializer, URL and URLSearchParams. IDNA: an approximation of UTS #46
  // (NFKC, case folding, then Punycode), without its full mapping table
  "use strict";
  const G = globalThis;
  // ---- code points, percent-encoding ----
  const SPECIAL = { "ftp": 21, "file": null, "http": 80, "https": 443, "ws": 80, "wss": 443 };
  const isSpecialScheme = s => Object.prototype.hasOwnProperty.call(SPECIAL, s);
  const isAlpha = c => (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
  const isDigit = c => c >= 0x30 && c <= 0x39;
  const isHex = c => isDigit(c) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66);
  const c0Set = c => c <= 0x1F || c > 0x7E;
  const fragmentSet = c => c0Set(c) || c === 0x20 || c === 0x22 || c === 0x3C || c === 0x3E || c === 0x60;
  const querySet = c => c0Set(c) || c === 0x20 || c === 0x22 || c === 0x23 || c === 0x3C || c === 0x3E;
  const specialQuerySet = c => querySet(c) || c === 0x27;
  const pathSet = c => querySet(c) || c === 0x3F || c === 0x5E || c === 0x60 || c === 0x7B || c === 0x7D;
  const userinfoSet = c => pathSet(c) || c === 0x2F || c === 0x3A || c === 0x3B || c === 0x3D || c === 0x40 ||
    (c >= 0x5B && c <= 0x5D) || c === 0x7C;
  const componentSet = c => userinfoSet(c) || (c >= 0x24 && c <= 0x26) || c === 0x2B || c === 0x2C;
  const formSet = c => componentSet(c) || c === 0x21 || (c >= 0x27 && c <= 0x29) || c === 0x7E;
  function utf8Bytes(c) {
    if (c < 0x80) return [c];
    if (c < 0x800) return [0xC0 | c >> 6, 0x80 | c & 63];
    if (c < 0x10000) return [0xE0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63];
    return [0xF0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63];
  }
  const hex2 = b => "%" + (b < 16 ? "0" : "") + b.toString(16).toUpperCase();
  function pctEncode(c, set, spaceAsPlus) {
    if (spaceAsPlus && c === 0x20) return "+";
    if (!set(c)) return String.fromCodePoint(c);
    let s = "";
    for (const b of utf8Bytes(c)) s += hex2(b);
    return s;
  }
  // a scalar value string: lone surrogates made U+FFFD (WebIDL's USVString)
  function usv(s) {
    s = String(s);
    let out = "";
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      if (c >= 0xD800 && c <= 0xDBFF) {
        const d = s.charCodeAt(i + 1);
        if (d >= 0xDC00 && d <= 0xDFFF) { out += s[i] + s[i + 1]; i++; } else out += "�";
      } else if (c >= 0xDC00 && c <= 0xDFFF) out += "�";
      else out += s[i];
    }
    return out;
  }
  const encodeAll = (s, set, plus) => { let o = ""; for (const ch of s) o += pctEncode(ch.codePointAt(0), set, plus); return o; };
  // percent-decode: the bytes
  function pctDecodeBytes(s) {
    const bytes = [];
    for (const ch of s) for (const b of utf8Bytes(ch.codePointAt(0))) bytes.push(b);
    const out = [];
    for (let i = 0; i < bytes.length; i++) {
      const b = bytes[i];
      if (b === 0x25 && i + 2 < bytes.length && isHex(bytes[i + 1]) && isHex(bytes[i + 2])) {
        out.push(parseInt(String.fromCharCode(bytes[i + 1], bytes[i + 2]), 16)); i += 2;
      } else out.push(b);
    }
    return out;
  }
  // UTF-8 decode without BOM, errors as U+FFFD (the Encoding Standard's)
  function utf8Decode(bytes) {
    let s = "", i = 0;
    while (i < bytes.length) {
      const b = bytes[i];
      let need = 0, cp = 0, lower = 0x80, upper = 0xBF;
      if (b < 0x80) { s += String.fromCharCode(b); i++; continue; }
      else if (b >= 0xC2 && b <= 0xDF) { need = 1; cp = b & 0x1F; }
      else if (b >= 0xE0 && b <= 0xEF) { need = 2; cp = b & 0xF; if (b === 0xE0) lower = 0xA0; if (b === 0xED) upper = 0x9F; }
      else if (b >= 0xF0 && b <= 0xF4) { need = 3; cp = b & 0x7; if (b === 0xF0) lower = 0x90; if (b === 0xF4) upper = 0x8F; }
      else { s += "�"; i++; continue; }
      let j = 1, ok = true;
      for (; j <= need; j++) {
        const x = bytes[i + j];
        if (x === undefined || x < lower || x > upper) { ok = false; break; }
        lower = 0x80; upper = 0xBF;
        cp = (cp << 6) | (x & 0x3F);
      }
      if (!ok) { s += "�"; i += j; continue; }
      s += String.fromCodePoint(cp); i += need + 1;
    }
    return s;
  }
  // ---- hosts ----
  const forbiddenHost = c => c === 0 || c === 9 || c === 0xA || c === 0xD || c === 0x20 || c === 0x23 || c === 0x2F ||
    c === 0x3A || c === 0x3C || c === 0x3E || c === 0x3F || c === 0x40 || c === 0x5B || c === 0x5C || c === 0x5D ||
    c === 0x5E || c === 0x7C;
  const forbiddenDomain = c => forbiddenHost(c) || c <= 0x1F || c === 0x25 || c === 0x7F;
  // Punycode (RFC 3492)
  function punycode(label) {
    const cps = Array.from(label, ch => ch.codePointAt(0));
    const base = 36, tmin = 1, tmax = 26, skew = 38, damp = 700;
    let n = 128, delta = 0, bias = 72, out = "";
    for (const c of cps) if (c < 0x80) out += String.fromCharCode(c);
    const b = out.length;
    let h = b;
    if (b > 0) out += "-";
    const digit = d => String.fromCharCode(d + 22 + 75 * (d < 26));
    const adapt = (delta, num, first) => {
      delta = first ? Math.floor(delta / damp) : delta >> 1;
      delta += Math.floor(delta / num);
      let k = 0;
      for (; delta > ((base - tmin) * tmax) >> 1; k += base) delta = Math.floor(delta / (base - tmin));
      return k + Math.floor((base - tmin + 1) * delta / (delta + skew));
    };
    while (h < cps.length) {
      let m = Infinity;
      for (const c of cps) if (c >= n && c < m) m = c;
      delta += (m - n) * (h + 1); n = m;
      for (const c of cps) {
        if (c < n) delta++;
        if (c === n) {
          let q = delta;
          for (let k = base; ; k += base) {
            const t = k <= bias ? tmin : k >= bias + tmax ? tmax : k - bias;
            if (q < t) break;
            out += digit(t + (q - t) % (base - t));
            q = Math.floor((q - t) / (base - t));
          }
          out += digit(q);
          bias = adapt(delta, h + 1, h === b);
          delta = 0; h++;
        }
      }
      delta++; n++;
    }
    return out;
  }
  // domain to ASCII (beStrict false): an ASCII domain lower-cased; else
  // mapped (approximately UTS #46's), each non-ASCII label Punycode
  function domainToASCII(domain) {
    let result;
    if (/^[\x00-\x7F]*$/.test(domain)) result = domain.toLowerCase();
    else {
      let mapped = domain.replace(/[­͏᠋-᠍​⁠︀-️﻿]/g, "");
      mapped = mapped.normalize("NFKC").toLowerCase().normalize("NFKC").replace(/[。．｡]/g, ".");
      // UTS #46's disallowed classes this approximation knows: controls,
      // noncharacters, U+FFFD, private use
      for (const ch of mapped) {
        const c = ch.codePointAt(0);
        if ((c >= 0x80 && c <= 0x9F) || (c >= 0xFDD0 && c <= 0xFDEF) || (c & 0xFFFE) === 0xFFFE || c === 0xFFFD ||
            (c >= 0xE000 && c <= 0xF8FF) || c >= 0xF0000) return null;
      }
      result = mapped.split(".").map(l => /^[\x00-\x7F]*$/.test(l) ? l : "xn--" + punycode(l)).join(".");
    }
    if (result === "") return null;
    for (const ch of result) if (forbiddenDomain(ch.codePointAt(0))) return null;
    return result;
  }
  // IPv4: a number in a part (0x: hex, 0: octal)
  function ipv4Number(s) {
    if (s === "") return null;
    let r = 10;
    if (s.length >= 2 && (s.startsWith("0x") || s.startsWith("0X"))) { s = s.slice(2); r = 16; }
    else if (s.length >= 2 && s[0] === "0") { s = s.slice(1); r = 8; }
    if (s === "") return 0;
    const re = r === 10 ? /^[0-9]+$/ : r === 16 ? /^[0-9a-fA-F]+$/ : /^[0-7]+$/;
    if (!re.test(s)) return null;
    return parseInt(s, r);
  }
  function endsInNumber(s) {
    const parts = s.split(".");
    if (parts[parts.length - 1] === "") { if (parts.length === 1) return false; parts.pop(); }
    const last = parts[parts.length - 1];
    if (last !== "" && /^[0-9]+$/.test(last)) return true;
    return ipv4Number(last) !== null;
  }
  function ipv4Parse(s) {
    const parts = s.split(".");
    if (parts[parts.length - 1] === "" && parts.length > 1) parts.pop();
    if (parts.length > 4) return null;
    const nums = [];
    for (const p of parts) { const n = ipv4Number(p); if (n === null) return null; nums.push(n); }
    for (let i = 0; i < nums.length - 1; i++) if (nums[i] > 255) return null;
    if (nums[nums.length - 1] >= Math.pow(256, 5 - nums.length)) return null;
    let ip = nums[nums.length - 1];
    for (let i = 0; i < nums.length - 1; i++) ip += nums[i] * Math.pow(256, 3 - i);
    return ip;
  }
  const ipv4Serialize = ip => [ip >>> 24 & 255, ip >>> 16 & 255, ip >>> 8 & 255, ip & 255].join(".");
  function ipv6Parse(input) {
    const a = [0, 0, 0, 0, 0, 0, 0, 0];
    let piece = 0, compress = null, p = 0;
    const c = Array.from(input, ch => ch.codePointAt(0));
    if (c[p] === 0x3A) { if (c[p + 1] !== 0x3A) return null; p += 2; piece++; compress = piece; }
    while (p < c.length) {
      if (piece === 8) return null;
      if (c[p] === 0x3A) { if (compress !== null) return null; p++; piece++; compress = piece; continue; }
      let value = 0, length = 0;
      while (length < 4 && p < c.length && isHex(c[p])) { value = value * 16 + parseInt(String.fromCharCode(c[p]), 16); p++; length++; }
      if (c[p] === 0x2E) {
        if (length === 0) return null;
        p -= length;
        if (piece > 6) return null;
        let seen = 0;
        while (p < c.length) {
          let v4 = null;
          if (seen > 0) { if (c[p] === 0x2E && seen < 4) p++; else return null; }
          if (!isDigit(c[p])) return null;
          while (isDigit(c[p])) {
            const n = c[p] - 0x30;
            if (v4 === null) v4 = n; else if (v4 === 0) return null; else v4 = v4 * 10 + n;
            if (v4 > 255) return null;
            p++;
          }
          a[piece] = a[piece] * 0x100 + v4;
          seen++;
          if (seen === 2 || seen === 4) piece++;
        }
        if (seen !== 4) return null;
        break;
      } else if (c[p] === 0x3A) { p++; if (p >= c.length) return null; }
      else if (p < c.length) return null;
      a[piece] = value; piece++;
    }
    if (compress !== null) {
      let swaps = piece - compress;
      piece = 7;
      while (piece !== 0 && swaps > 0) { const t = a[compress + swaps - 1]; a[compress + swaps - 1] = a[piece]; a[piece] = t; piece--; swaps--; }
    } else if (piece !== 8) return null;
    return a;
  }
  function ipv6Serialize(a) {
    // the first longest run of two or more zeros, compressed
    let best = null, bestLen = 1;
    for (let i = 0; i < 8; ) {
      if (a[i] !== 0) { i++; continue; }
      let j = i; while (j < 8 && a[j] === 0) j++;
      if (j - i > bestLen) { best = i; bestLen = j - i; }
      i = j;
    }
    let out = "", ignore0 = false;
    for (let i = 0; i < 8; i++) {
      if (ignore0 && a[i] === 0) continue;
      ignore0 = false;
      if (best === i) { out += i === 0 ? "::" : ":"; ignore0 = true; continue; }
      out += a[i].toString(16);
      if (i !== 7) out += ":";
    }
    return out;
  }
  // the host parser: the host serialized, or null (failure)
  function parseHost(input, notSpecial) {
    if (input.startsWith("[")) {
      if (!input.endsWith("]")) return null;
      const a = ipv6Parse(input.slice(1, -1));
      return a ? "[" + ipv6Serialize(a) + "]" : null;
    }
    if (notSpecial) {
      for (const ch of input) if (forbiddenHost(ch.codePointAt(0))) return null;
      return encodeAll(input, c0Set);
    }
    const domain = utf8Decode(pctDecodeBytes(input));
    const ascii = domainToASCII(domain);
    if (ascii === null) return null;
    if (endsInNumber(ascii)) { const ip = ipv4Parse(ascii); return ip === null ? null : ipv4Serialize(ip); }
    return ascii;
  }
  // ---- the URL record and the basic URL parser ----
  const newRecord = () => ({ scheme: "", username: "", password: "", host: null, port: null, path: [], opaque: false, query: null, fragment: null });
  const copyRecord = u => Object.assign(newRecord(), u, { path: u.opaque ? u.path : u.path.slice() });
  const isWinLetter = (s, normalized) => s.length === 2 && isAlpha(s.charCodeAt(0)) && (s[1] === ":" || (!normalized && s[1] === "|"));
  function startsWithWinLetter(c, p) {
    if (c.length - p < 2) return false;
    if (!isAlpha(c[p]) || (c[p + 1] !== 0x3A && c[p + 1] !== 0x7C)) return false;
    if (c.length - p === 2) return true;
    const n = c[p + 2];
    return n === 0x2F || n === 0x5C || n === 0x3F || n === 0x23;
  }
  function shortenPath(u) {
    if (u.scheme === "file" && u.path.length === 1 && isWinLetter(u.path[0], true)) return;
    u.path.pop();
  }
  const singleDot = s => s === "." || s.toLowerCase() === "%2e";
  const doubleDot = s => { s = s.toLowerCase(); return s === ".." || s === ".%2e" || s === "%2e." || s === "%2e%2e"; };
  const includesCredentials = u => u.username !== "" || u.password !== "";
  const cannotHaveCreds = u => u.host === null || u.host === "" || u.scheme === "file";
  const S = { schemeStart: 1, scheme: 2, noScheme: 3, specialRelativeOrAuthority: 4, pathOrAuthority: 5, relative: 6,
              relativeSlash: 7, specialAuthoritySlashes: 8, specialAuthorityIgnoreSlashes: 9, authority: 10, host: 11,
              hostname: 12, port: 13, file: 14, fileSlash: 15, fileHost: 16, pathStart: 17, path: 18, opaquePath: 19,
              query: 20, fragment: 21 };
  // the basic URL parser: a record, or null (failure); with [url] and
  // [override], the setters' (true/false: done or not)
  function basicParse(input, base, url, override) {
    if (!url) {
      url = newRecord();
      input = input.replace(/^[\u0000- ]+|[\u0000- ]+$/g, "");
    }
    input = input.replace(/[\t\n\r]/g, "");
    let state = override || S.schemeStart;
    let buffer = "", atSign = false, insideBrackets = false, passwordToken = false;
    const c = Array.from(input, ch => ch.codePointAt(0));
    const EOF = -1;
    for (let p = 0; ; p++) {
      const ch = p < c.length ? c[p] : EOF;
      const chs = ch === EOF ? "" : String.fromCodePoint(ch);
      switch (state) {
        case S.schemeStart:
          if (ch !== EOF && isAlpha(ch)) { buffer += chs.toLowerCase(); state = S.scheme; }
          else if (!override) { state = S.noScheme; p--; }
          else return false;
          break;
        case S.scheme:
          if (ch !== EOF && (isAlpha(ch) || isDigit(ch) || ch === 0x2B || ch === 0x2D || ch === 0x2E)) buffer += chs.toLowerCase();
          else if (ch === 0x3A) {
            if (override) {
              if (isSpecialScheme(url.scheme) !== isSpecialScheme(buffer)) return false;
              if ((includesCredentials(url) || url.port !== null) && buffer === "file") return false;
              if (url.scheme === "file" && url.host === "") return false;
            }
            url.scheme = buffer;
            if (override) {
              if (url.port === SPECIAL[url.scheme]) url.port = null;
              return true;
            }
            buffer = "";
            if (url.scheme === "file") state = S.file;
            else if (isSpecialScheme(url.scheme) && base && base.scheme === url.scheme) state = S.specialRelativeOrAuthority;
            else if (isSpecialScheme(url.scheme)) state = S.specialAuthoritySlashes;
            else if (c[p + 1] === 0x2F) { state = S.pathOrAuthority; p++; }
            else { url.path = ""; url.opaque = true; state = S.opaquePath; }
          } else if (!override) { buffer = ""; state = S.noScheme; p = -1; }
          else return false;
          break;
        case S.noScheme:
          if (!base || (base.opaque && ch !== 0x23)) return null;
          else if (base.opaque && ch === 0x23) {
            url.scheme = base.scheme; url.path = base.path; url.opaque = true; url.query = base.query;
            url.fragment = ""; state = S.fragment;
          } else if (base.scheme !== "file") { state = S.relative; p--; }
          else { state = S.file; p--; }
          break;
        case S.specialRelativeOrAuthority:
          if (ch === 0x2F && c[p + 1] === 0x2F) { state = S.specialAuthorityIgnoreSlashes; p++; }
          else { state = S.relative; p--; }
          break;
        case S.pathOrAuthority:
          if (ch === 0x2F) state = S.authority; else { state = S.path; p--; }
          break;
        case S.relative:
          url.scheme = base.scheme;
          if (ch === 0x2F) state = S.relativeSlash;
          else if (isSpecialScheme(url.scheme) && ch === 0x5C) state = S.relativeSlash;
          else {
            url.username = base.username; url.password = base.password; url.host = base.host; url.port = base.port;
            url.path = base.path.slice(); url.query = base.query;
            if (ch === 0x3F) { url.query = ""; state = S.query; }
            else if (ch === 0x23) { url.fragment = ""; state = S.fragment; }
            else if (ch !== EOF) { url.query = null; shortenPath(url); state = S.path; p--; }
          }
          break;
        case S.relativeSlash:
          if (isSpecialScheme(url.scheme) && (ch === 0x2F || ch === 0x5C)) state = S.specialAuthorityIgnoreSlashes;
          else if (ch === 0x2F) state = S.authority;
          else {
            url.username = base.username; url.password = base.password; url.host = base.host; url.port = base.port;
            state = S.path; p--;
          }
          break;
        case S.specialAuthoritySlashes:
          if (ch === 0x2F && c[p + 1] === 0x2F) { state = S.specialAuthorityIgnoreSlashes; p++; }
          else { state = S.specialAuthorityIgnoreSlashes; p--; }
          break;
        case S.specialAuthorityIgnoreSlashes:
          if (ch !== 0x2F && ch !== 0x5C) { state = S.authority; p--; }
          break;
        case S.authority:
          if (ch === 0x40) {
            if (atSign) buffer = "%40" + buffer;
            atSign = true;
            for (const bc of buffer) {
              const cp = bc.codePointAt(0);
              if (cp === 0x3A && !passwordToken) { passwordToken = true; continue; }
              const enc = pctEncode(cp, userinfoSet);
              if (passwordToken) url.password += enc; else url.username += enc;
            }
            buffer = "";
          } else if (ch === EOF || ch === 0x2F || ch === 0x3F || ch === 0x23 || (isSpecialScheme(url.scheme) && ch === 0x5C)) {
            if (atSign && buffer === "") return null;
            p -= Array.from(buffer).length + 1;
            buffer = "";
            state = S.host;
          } else buffer += chs;
          break;
        case S.host:
        case S.hostname:
          if (override && url.scheme === "file") { p--; state = S.fileHost; }
          else if (ch === 0x3A && !insideBrackets) {
            if (buffer === "") return override ? false : null;
            if (override === S.hostname) return false;
            const host = parseHost(buffer, !isSpecialScheme(url.scheme));
            if (host === null) return override ? false : null;
            url.host = host; buffer = ""; state = S.port;
          } else if (ch === EOF || ch === 0x2F || ch === 0x3F || ch === 0x23 || (isSpecialScheme(url.scheme) && ch === 0x5C)) {
            p--;
            if (isSpecialScheme(url.scheme) && buffer === "") return override ? false : null;
            else if (override && buffer === "" && (includesCredentials(url) || url.port !== null)) return false;
            const host = parseHost(buffer, !isSpecialScheme(url.scheme));
            if (host === null) return override ? false : null;
            url.host = host; buffer = ""; state = S.pathStart;
            if (override) return true;
          } else {
            if (ch === 0x5B) insideBrackets = true;
            if (ch === 0x5D) insideBrackets = false;
            buffer += chs;
          }
          break;
        case S.port:
          if (ch !== EOF && isDigit(ch)) buffer += chs;
          else if (ch === EOF || ch === 0x2F || ch === 0x3F || ch === 0x23 || (isSpecialScheme(url.scheme) && ch === 0x5C) || override) {
            if (buffer !== "") {
              const port = parseInt(buffer, 10);
              if (port > 65535) return override ? false : null;
              url.port = SPECIAL[url.scheme] === port ? null : port;
              buffer = "";
              if (override) return true;
            }
            if (override) return false;
            state = S.pathStart; p--;
          } else return override ? false : null;
          break;
        case S.file:
          url.scheme = "file"; url.host = "";
          if (ch === 0x2F || ch === 0x5C) state = S.fileSlash;
          else if (base && base.scheme === "file") {
            url.host = base.host; url.path = base.path.slice(); url.query = base.query;
            if (ch === 0x3F) { url.query = ""; state = S.query; }
            else if (ch === 0x23) { url.fragment = ""; state = S.fragment; }
            else if (ch !== EOF) {
              url.query = null;
              if (!startsWithWinLetter(c, p)) shortenPath(url);
              else url.path = [];
              state = S.path; p--;
            }
          } else { state = S.path; p--; }
          break;
        case S.fileSlash:
          if (ch === 0x2F || ch === 0x5C) state = S.fileHost;
          else {
            if (base && base.scheme === "file") {
              url.host = base.host;
              if (!startsWithWinLetter(c, p) && base.path.length > 0 && isWinLetter(base.path[0], true)) url.path.push(base.path[0]);
            }
            state = S.path; p--;
          }
          break;
        case S.fileHost:
          if (ch === EOF || ch === 0x2F || ch === 0x5C || ch === 0x3F || ch === 0x23) {
            p--;
            if (!override && isWinLetter(buffer, false)) state = S.path;
            else if (buffer === "") {
              url.host = "";
              if (override) return true;
              state = S.pathStart;
            } else {
              let host = parseHost(buffer, false);
              if (host === null) return override ? false : null;
              if (host === "localhost") host = "";
              url.host = host;
              if (override) return true;
              buffer = ""; state = S.pathStart;
            }
          } else buffer += chs;
          break;
        case S.pathStart:
          if (isSpecialScheme(url.scheme)) { state = S.path; if (ch !== 0x2F && ch !== 0x5C) p--; }
          else if (!override && ch === 0x3F) { url.query = ""; state = S.query; }
          else if (!override && ch === 0x23) { url.fragment = ""; state = S.fragment; }
          else if (ch !== EOF) { state = S.path; if (ch !== 0x2F) p--; }
          else if (override && url.host === null) url.path.push("");
          break;
        case S.path:
          if (ch === EOF || ch === 0x2F || (isSpecialScheme(url.scheme) && ch === 0x5C) || (!override && (ch === 0x3F || ch === 0x23))) {
            const slash = ch === 0x2F || (isSpecialScheme(url.scheme) && ch === 0x5C);
            if (doubleDot(buffer)) {
              shortenPath(url);
              if (!slash) url.path.push("");
            } else if (singleDot(buffer) && !slash) url.path.push("");
            else if (!singleDot(buffer)) {
              if (url.scheme === "file" && url.path.length === 0 && isWinLetter(buffer, false)) buffer = buffer[0] + ":";
              url.path.push(buffer);
            }
            buffer = "";
            if (ch === 0x3F) { url.query = ""; state = S.query; }
            if (ch === 0x23) { url.fragment = ""; state = S.fragment; }
          } else buffer += pctEncode(ch, pathSet);
          break;
        case S.opaquePath:
          if (ch === 0x3F) { url.query = ""; state = S.query; }
          else if (ch === 0x23) { url.fragment = ""; state = S.fragment; }
          else if (ch === 0x20) {
            const n = c[p + 1];
            if (n === 0x3F || n === 0x23) url.path += "%20"; else url.path += " ";
          } else if (ch !== EOF) url.path += pctEncode(ch, c0Set);
          break;
        case S.query:
          if ((!override && ch === 0x23) || ch === EOF) {
            const set = isSpecialScheme(url.scheme) ? specialQuerySet : querySet;
            url.query += encodeAll(buffer, set);
            buffer = "";
            if (ch === 0x23) { url.fragment = ""; state = S.fragment; }
          } else if (ch !== EOF) buffer += chs;
          break;
        case S.fragment:
          if (ch !== EOF) url.fragment += pctEncode(ch, fragmentSet);
          break;
      }
      // the Standard's: after a run, at the EOF code point (and not moved back), done
      if (p >= c.length) break;
    }
    return override ? true : url;
  }
  // ---- serializing ----
  function serializePath(u) {
    if (u.opaque) return u.path;
    let out = "";
    for (const seg of u.path) out += "/" + seg;
    return out;
  }
  function serialize(u, noFragment) {
    let out = u.scheme + ":";
    if (u.host !== null) {
      out += "//";
      if (includesCredentials(u)) { out += u.username; if (u.password !== "") out += ":" + u.password; out += "@"; }
      out += u.host;
      if (u.port !== null) out += ":" + u.port;
    } else if (!u.opaque && u.path.length > 1 && u.path[0] === "") out += "/.";
    out += serializePath(u);
    if (u.query !== null) out += "?" + u.query;
    if (!noFragment && u.fragment !== null) out += "#" + u.fragment;
    return out;
  }
  function originOf(u) {
    if (u.scheme === "blob") {
      const inner = basicParse(serializePath(u), null);
      if (inner && (inner.scheme === "http" || inner.scheme === "https")) return originOf(inner);
      return "null";
    }
    if (["ftp", "http", "https", "ws", "wss"].includes(u.scheme))
      return u.scheme + "://" + u.host + (u.port !== null ? ":" + u.port : "");
    return "null";
  }
  // ---- application/x-www-form-urlencoded ----
  function formParse(s) {
    const out = [];
    for (const seq of s.split("&")) {
      if (seq === "") continue;
      const i = seq.indexOf("=");
      const name = i >= 0 ? seq.slice(0, i) : seq, value = i >= 0 ? seq.slice(i + 1) : "";
      const dec = x => utf8Decode(pctDecodeBytes(x.replace(/\+/g, " ")));
      out.push([dec(name), dec(value)]);
    }
    return out;
  }
  const formSerialize = list => list.map(([k, v]) => encodeAll(k, formSet, true) + "=" + encodeAll(v, formSet, true)).join("&");
  // ---- URLSearchParams ----
  const urlOf = new WeakMap(), paramsOf = new WeakMap();
  class URLSearchParams {
    constructor(init = "") {
      this.__list = [];
      if (init !== null && typeof init === "object" || typeof init === "function") {
        if (typeof init[Symbol.iterator] === "function") {
          for (const pair of init) {
            const p = Array.from(pair);
            if (p.length !== 2) throw new TypeError("URLSearchParams: a pair must have two items");
            this.__list.push([usv(p[0]), usv(p[1])]);
          }
        } else {
          for (const k of Reflect.ownKeys(init)) {
            if (typeof k !== "string") continue;
            const d = Reflect.getOwnPropertyDescriptor(init, k);
            if (d && d.enumerable) this.__list.push([usv(k), usv(init[k])]);
          }
        }
      } else {
        let s = usv(init);
        if (s.startsWith("?")) s = s.slice(1);
        this.__list = formParse(s);
      }
    }
    __update() {
      const u = urlOf.get(this);
      if (!u) return;
      const s = formSerialize(this.__list);
      u.__u.query = s === "" ? null : s;
      if (s === "") stripTrailingSpaces(u.__u);
    }
    get size() { return this.__list.length; }
    append(k, v) { this.__list.push([usv(k), usv(v)]); this.__update(); }
    delete(k, v) {
      k = usv(k); if (v !== undefined) v = usv(v);
      this.__list = this.__list.filter(([a, b]) => !(a === k && (v === undefined || b === v)));
      this.__update();
    }
    get(k) { k = usv(k); const e = this.__list.find(([a]) => a === k); return e ? e[1] : null; }
    getAll(k) { k = usv(k); return this.__list.filter(([a]) => a === k).map(e => e[1]); }
    has(k, v) { k = usv(k); if (v !== undefined) v = usv(v); return this.__list.some(([a, b]) => a === k && (v === undefined || b === v)); }
    set(k, v) {
      k = usv(k); v = usv(v);
      const i = this.__list.findIndex(([a]) => a === k);
      if (i < 0) this.__list.push([k, v]);
      else { this.__list[i][1] = v; this.__list = this.__list.filter(([a], j) => j <= i || a !== k); }
      this.__update();
    }
    sort() {
      // by code units, stable
      this.__list = this.__list.map((e, i) => [e, i]).sort((x, y) => x[0][0] < y[0][0] ? -1 : x[0][0] > y[0][0] ? 1 : x[1] - y[1]).map(x => x[0]);
      this.__update();
    }
    forEach(f, thisArg) { for (let i = 0; i < this.__list.length; i++) f.call(thisArg, this.__list[i][1], this.__list[i][0], this); }
    *entries() { for (let i = 0; i < this.__list.length; i++) yield [this.__list[i][0], this.__list[i][1]]; }
    *keys() { for (let i = 0; i < this.__list.length; i++) yield this.__list[i][0]; }
    *values() { for (let i = 0; i < this.__list.length; i++) yield this.__list[i][1]; }
    [Symbol.iterator]() { return this.entries(); }
    toString() { return formSerialize(this.__list); }
    get [Symbol.toStringTag]() { return "URLSearchParams"; }
  }
  // a URL with no query nor fragment: an opaque path's trailing spaces go
  function stripTrailingSpaces(u) {
    if (!u.opaque || u.fragment !== null || u.query !== null) return;
    u.path = u.path.replace(/ +$/, "");
  }
  // ---- URL ----
  function parseOrNull(url, base) {
    let b = null;
    if (base !== undefined) { b = basicParse(usv(base), null); if (!b) return null; }
    return basicParse(usv(url), b);
  }
  class URL {
    constructor(url, base) {
      const u = parseOrNull(url, base);
      if (!u) throw new TypeError("Invalid URL: " + String(url));
      this.__u = u;
      const q = new URLSearchParams(u.query || "");
      urlOf.set(q, this);
      this.__q = q;
    }
    static parse(url, base) { try { return new URL(url, base); } catch (e) { return null; } }
    static canParse(url, base) { return parseOrNull(url, base) !== null; }
    get href() { return serialize(this.__u); }
    set href(v) {
      const u = basicParse(usv(v), null);
      if (!u) throw new TypeError("Invalid URL: " + String(v));
      this.__u = u;
      this.__q.__list = u.query ? formParse(u.query) : [];
    }
    get origin() { return originOf(this.__u); }
    get protocol() { return this.__u.scheme + ":"; }
    set protocol(v) { basicParse(usv(v) + ":", null, this.__u, S.schemeStart); }
    get username() { return this.__u.username; }
    set username(v) { if (cannotHaveCreds(this.__u)) return; this.__u.username = encodeAll(usv(v), userinfoSet); }
    get password() { return this.__u.password; }
    set password(v) { if (cannotHaveCreds(this.__u)) return; this.__u.password = encodeAll(usv(v), userinfoSet); }
    get host() { const u = this.__u; return u.host === null ? "" : u.port === null ? u.host : u.host + ":" + u.port; }
    set host(v) { if (this.__u.opaque) return; basicParse(usv(v), null, this.__u, S.host); }
    get hostname() { return this.__u.host === null ? "" : this.__u.host; }
    set hostname(v) { if (this.__u.opaque) return; basicParse(usv(v), null, this.__u, S.hostname); }
    get port() { return this.__u.port === null ? "" : String(this.__u.port); }
    set port(v) {
      const u = this.__u;
      if (cannotHaveCreds(u)) return;
      v = usv(v);
      if (v === "") u.port = null; else basicParse(v, null, u, S.port);
    }
    get pathname() { return serializePath(this.__u); }
    set pathname(v) {
      const u = this.__u;
      if (u.opaque) return;
      u.path = [];
      basicParse(usv(v), null, u, S.pathStart);
    }
    get search() { const q = this.__u.query; return q === null || q === "" ? "" : "?" + q; }
    set search(v) {
      const u = this.__u;
      v = usv(v);
      if (v === "") { u.query = null; this.__q.__list = []; stripTrailingSpaces(u); return; }
      const input = v[0] === "?" ? v.slice(1) : v;
      u.query = "";
      basicParse(input, null, u, S.query);
      this.__q.__list = formParse(input);
    }
    get searchParams() { return this.__q; }
    get hash() { const f = this.__u.fragment; return f === null || f === "" ? "" : "#" + f; }
    set hash(v) {
      const u = this.__u;
      v = usv(v);
      if (v === "") { u.fragment = null; stripTrailingSpaces(u); return; }
      const input = v[0] === "#" ? v.slice(1) : v;
      u.fragment = "";
      basicParse(input, null, u, S.fragment);
    }
    toString() { return this.href; }
    toJSON() { return this.href; }
    get [Symbol.toStringTag]() { return "URL"; }
  }
  for (const k of ["href", "origin", "protocol", "username", "password", "host", "hostname", "port", "pathname",
                   "search", "searchParams", "hash"])
    Object.defineProperty(URL.prototype, k, Object.assign(Object.getOwnPropertyDescriptor(URL.prototype, k), { enumerable: true }));
  G.URL = URL;
  G.URLSearchParams = URLSearchParams;
  // for the prelude (forms, location): the parser's pieces
  G.__urlStd = { basicParse, serialize, formParse, formSerialize, pctEncode, encodeAll, formSet };
})();

|js}
