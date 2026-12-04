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
  // the engine's own globals (ECMAScript's Object, Array, Error...), as
  // they are before this prelude: not WebIDL's, so not given a class string
  const intrinsicNames = new Set(Object.getOwnPropertyNames(globalThis));
  // the engine's eval and Function, for the prelude's own use (a page's
  // Content Security Policy may take the page's away)
  const realEval = globalThis.eval, RealFunction = Function;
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
    "setText", "setAttr", "setAttrNS", "removeAttr", "removeAttrNS", "adopt", "setTitle", "replaceData", "setData",
    "splitText", "rangeExtract", "rangeDelete", "rangeInsert", "rangeSurround", "slotAssign", "setValue", "setChecked",
    "setSelected", "formReset", "docWrite", "docResume", "docOpen", "docClose", "docUnblock"]);
  let observing = false, notifyQueued = false;   // MutationObserver's (below)
  let customConstruct = null, ceAfter = null, ceAttrBefore = null, ceAttrAfter = null;   // custom elements' (below)
  let slotCheck = null;                           // shadow trees' slotchange (below)
  let mediaHook = null, mediaWrapped = null, mediaScan = null;   // media elements' (below)
  // the tree's clock: one more at each change a script makes (a same-origin
  // frame's realm shares its parent's): live collections' caches are kept
  // against it
  let clock = { n: 0 };
  // ... and the tree's structure's: one more at each change of a node's
  // parent, children or siblings (not an attribute's, a text's data, a
  // form control's state). A node's parent, siblings and children, and the
  // collections that only the structure makes (children, by tag name), are
  // kept against it: a script that sets attributes as it walks the tree
  // (classList, setAttribute, textContent of a text, frameworks' updates)
  // read them anew at each step, all of children's for one child, 2 ms
  // each on a list of 2000 (mynos-3a9g.89)
  let treeClock = { n: 0 };
  const flatOps = new Set(["setAttr", "setAttrNS", "removeAttr", "removeAttrNS", "replaceData", "setData",
                           "setValue", "setChecked", "setSelected", "formReset"]);
  const cachedTree = (n, key, f) => {
    let c = n.__tc;
    if (!c || c.at !== treeClock.n) { c = { at: treeClock.n }; Object.defineProperty(n, "__tc", { value: c, writable: true, configurable: true }); }
    return key in c ? c[key] : (c[key] = f());
  };
  // a node's reads, kept until the tree changes (every change goes through
  // D, which moves the clock): its parent, siblings, text, attributes
  const cached = (n, key, f) => {
    let c = n.__c;
    if (!c || c.at !== clock.n) { c = { at: clock.n }; Object.defineProperty(n, "__c", { value: c, writable: true, configurable: true }); }
    return key in c ? c[key] : (c[key] = f());
  };
  // a node's tree as the DOM has it: the platform's own accessors read
  // it so, never through the node's public properties, which a page or a
  // polyfill may override (ShadyDOM's shady roots: a fragment whose
  // prototype it changed, childNodes and the rest its own)
  const parentOf = n => cachedTree(n, "p", () => one(D("parent", n.__h)));
  const nextOf = n => cachedTree(n, "n", () => one(D("next", n.__h)));
  const prevOf = n => cachedTree(n, "v", () => one(D("prev", n.__h)));
  const kidsOf = n => n.__cn || (n.__cn = liveTreeList(NodeList, () => D("children", n.__h)));
  const elKidsOf = n => n.__ch || (n.__ch = liveTreeList(HTMLCollection, () => D("elements", n.__h)));
  const firstOf = n => kidsOf(n).item(0);
  const elNext = n => { for (n = nextOf(n); n && n.nodeType !== 1; n = nextOf(n)); return n; };
  const elPrev = n => { for (n = prevOf(n); n && n.nodeType !== 1; n = prevOf(n)); return n; };
  let treeRoot;   // getRootNode's (below)
  const attrOps = new Set(["setAttr", "setAttrNS", "removeAttr", "removeAttrNS"]);
  // imgs that were loading=lazy before a script changed it (the load
  // event does not wait for them: their request started lazily)
  const lazyOnce = new Set();
  // (the window's named properties, defined as a change may add them: set
  // below, with them)
  let namesAdded = null;
  // CSSOM's changes to an element's sheet (insertRule, deleteRule, a rule's
  // text), sent to Ariadne at once: before any other call to the tree (one
  // that may see the styles) or at the next microtask; a sheet's whole text
  // was sent at each change, its rules serialized and parsed again (bsky.app:
  // thousands of insertRule, 18 s of its scripts, mynos-3a9g.89)
  // (a sheet's top-level rules inserted and deleted: those changes alone,
  // Ariadne keeping its rules' texts (sheetRules, then sheetOps), its new
  // rules alone parsed; any other change, the rules' texts all again.
  // bsky.app's 456 KB sheet sent and cut into its rules again at each:
  // 70 ms, 11 s a minute)
  const pendingSheets = new Map();
  let sheetFlushQueued = false;
  const parseOps = new Set(["cssParseRule", "cssParseDecls", "cssParseValue", "cssParseSheet", "cssMediaList"]);
  const flushSheets = () => {
    sheetFlushQueued = false;
    if (!pendingSheets.size) return;
    const l = [...pendingSheets];
    pendingSheets.clear();
    // (what was read before, styles and boxes, not kept)
    clock.n++;
    for (const [sh, ops] of l) {
      if (!sh.__owner) continue;
      try {
        if (ops && sh.__synced) {
          const a = [];
          for (const o of ops) if (o.t !== undefined) a.push("i", String(o.i), o.t); else a.push("d", String(o.i));
          if (raw("sheetOps", g.__sid, sh.__owner.__h, sh.__base, ...a)[0] === "1") continue;
        }
        if (sh.__disabled) { sh.__synced = false; raw("setSheetText", g.__sid, sh.__owner.__h, sh.__base, ""); }
        else { raw("sheetRules", g.__sid, sh.__owner.__h, sh.__base, ...sh.__rules.map(r => r.cssText)); sh.__synced = true; }
      } catch (e) {}
    }
  };
  // [op]: {i, t} a rule's text inserted at i, {i} the rule at i deleted;
  // none: another change
  const sheetChanged = (sh, op) => {
    if (!pendingSheets.has(sh)) pendingSheets.set(sh, op ? [op] : null);
    else { const l = pendingSheets.get(sh); if (l && op) l.push(op); else pendingSheets.set(sh, null); }
    if (!sheetFlushQueued) { sheetFlushQueued = true; Promise.resolve().then(flushSheets); }
  };
  const D = (op, ...a) => {
    if (pendingSheets.size && !parseOps.has(op)) flushSheets();
    const changes = mutating.has(op), structural = changes && !flatOps.has(op);
    if (changes) { clock.n++; if (structural) treeClock.n++; if (observing) queueNotify(); }
    // a custom element's observed attribute: its value before (its reaction after)
    const ceRec = ceAttrBefore && attrOps.has(op) ? ceAttrBefore(op, a) : null;
    // an input's type: a selection again from the start, when its new type
    // has one and its old did not
    const typed = attrOps.has(op) ? objects.get(a[0]) : undefined;
    if (typed && typed.localName === "img" && /^loading$/i.test(String(op.endsWith("NS") ? a[2] : a[1]))
        && String(typed.getAttribute("loading")).toLowerCase() === "lazy") lazyOnce.add(a[0]);
    const selBefore = typed && typed.localName === "input" ? selApplies(typed) : null;
    let r;
    try { r = raw(op, g.__sid, ...a); }
    catch (e) {
      const m = e && typeof e.message === "string" ? e.message : "";
      const k = /^DOMException:(\w+):([\s\S]*)$/.exec(m) || /^(\w+): ([\s\S]*)$/.exec(m);
      if (k && exceptionNames.has(k[1])) throw new g.DOMException(k[2], k[1]);
      throw e;
    }
    // (and after it: what was read meanwhile, before the change, is not kept)
    finally { if (changes) clock.n++; if (structural) treeClock.n++; }
    // the names it may have added to the window's: there as the call returns
    // (the HTML Standard's named properties are live: a script reads an
    // iframe by name right after inserting it)
    if (changes && namesAdded) { try { namesAdded(op, a); } catch (e) {} }
    // custom elements' reactions, before the call returns (CEReactions)
    if (ceRec) ceAttrAfter(ceRec);
    if (selBefore === false && selApplies(typed)) typed.__sel = { s: 0, e: 0, d: "none" };
    // (the custom elements' observer has the child lists alone: after a
    // change of attributes, text or values it has nothing; asked anyway it
    // was a call each, 6 000-10 000 a 10 s on YouTube's loading. The
    // parser's insertions are taken at its checkpoints, __beginScript's)
    if (structural && ceAfter) ceAfter();
    if (changes && slotCheck) slotCheck();
    if (changes && mediaHook) mediaHook(op, a);
    return r;
  };
  // the document's active sandboxing flags (the HTML Standard's, an
  // iframe's sandbox attribute's: Dom_api.sandbox_flags), fixed for its life
  let sandboxFlags = null;
  const sandboxed = f => (sandboxFlags || (sandboxFlags = D("sandboxFlags"))).includes(f);
  // (one object a node, for all the realms of a runtime: a same-origin
  // frame's realm is given its maker's map before its prelude runs; a node
  // made by the page and moved into the frame, its listeners and its
  // onsubmit with it, is the same object to both: the HTML Standard's
  // similar-origin window agent, as browsers have it)
  const g = globalThis;
  // (another realm's Map: not an instance of this realm's)
  const objects = Object.prototype.toString.call(g.__sharedObjects) === "[object Map]" ? g.__sharedObjects : new Map();
  Object.defineProperty(g, "__sharedObjects", { value: objects, configurable: true, writable: true, enumerable: false });
  // the Console Standard's namespace (jsd's console has log, warn, error):
  // the rest, written through those (pages bind them: console.assert.bind)
  (function () {
    const c = g.console;
    if (!c) return;
    const log = c.log, warn = c.warn, error = c.error;
    const counts = new Map(), timers = new Map();
    const clockNow = () => typeof g.performance === "object" ? g.performance.now() : Date.now();
    const def = (name, f) => {
      if (typeof c[name] !== "function")
        Object.defineProperty(c, name, { value: f, writable: true, enumerable: true, configurable: true });
    };
    // an Error among error's and warn's arguments: its stack too, as
    // browsers' consoles show it
    const withStack = a => a.map(x => x instanceof Error && typeof x.stack === "string" ? String(x) + "\n" + x.stack : x);
    try {
      Object.defineProperty(c, "error", { value: (...a) => error.apply(c, withStack(a)), writable: true, enumerable: true, configurable: true });
      Object.defineProperty(c, "warn", { value: (...a) => warn.apply(c, withStack(a)), writable: true, enumerable: true, configurable: true });
    } catch (e) {}
    def("debug", (...a) => log.apply(c, a));
    def("info", (...a) => log.apply(c, a));
    def("dir", (x) => log.call(c, x));
    def("dirxml", (...a) => log.apply(c, a));
    def("table", (d, ...a) => log.call(c, d, ...a));
    def("trace", (...a) => log.apply(c, ["Trace" + (a.length ? ":" : ""), ...a]));
    def("assert", (cond, ...a) => { if (!cond) error.apply(c, ["Assertion failed" + (a.length ? ":" : ""), ...a]); });
    def("clear", () => {});
    def("count", (label = "default") => {
      label = String(label);
      const n = (counts.get(label) || 0) + 1;
      counts.set(label, n);
      log.call(c, label + ": " + n);
    });
    def("countReset", (label = "default") => {
      label = String(label);
      if (counts.has(label)) counts.set(label, 0); else warn.call(c, "Count for '" + label + "' does not exist");
    });
    def("group", (...a) => { if (a.length) log.apply(c, a); });
    def("groupCollapsed", (...a) => { if (a.length) log.apply(c, a); });
    def("groupEnd", () => {});
    def("time", (label = "default") => {
      label = String(label);
      if (timers.has(label)) warn.call(c, "Timer '" + label + "' already exists"); else timers.set(label, clockNow());
    });
    def("timeLog", (label = "default", ...a) => {
      label = String(label);
      if (!timers.has(label)) { warn.call(c, "Timer '" + label + "' does not exist"); return; }
      log.call(c, label + ": " + (clockNow() - timers.get(label)) + " ms", ...a);
    });
    def("timeEnd", (label = "default") => {
      label = String(label);
      if (!timers.has(label)) { warn.call(c, "Timer '" + label + "' does not exist"); return; }
      log.call(c, label + ": " + (clockNow() - timers.get(label)) + " ms");
      timers.delete(label);
    });
  })();

  // a node's object: made here only (internal: its interface's
  // constructor, which a script may not call, lets it be). The type: an
  // element's with its namespace (1: HTML, 1s: SVG, 1m: MathML, 1n: other)
  let internal = false;
  function isNodeObject(n) {
    return n !== null && typeof n === "object" && (typeof n.__h === "string" || (n.nodeType === 2 && "__local" in n));
  }
  // an Element of any realm (WebIDL's check is the platform object's
  // interface, not this realm's prototype: a frame's element given to its
  // parent's getComputedStyle, or the other way round)
  const isElementObject = n => isNodeObject(n) && typeof n.__h === "string" && n.nodeType === 1;
  function wrap(h, type, name) {
    let o = objects.get(h);
    if (o) return o;
    // its tag after the number: an element's namespace, a shadow root's "s"
    const t = parseInt(type), ns = String(type).slice(String(t).length);
    type = t;
    internal = true;
    try { o = make(h, type, name, ns); } finally { internal = false; }
    objects.set(h, o);
    if (type === 1 && mediaWrapped && (name === "AUDIO" || name === "VIDEO" || name === "audio" || name === "video"
                                       || name === "TRACK" || name === "track")) mediaWrapped(o);
    return o;
  }
  function make(h, type, name, ns) {
    if (type === 1 && ns === "" && (name === "FORM" || name === "form")) return new Proxy(new (interfaceOf(name, ns))(h, type, name), formHandler);
    return type === 1 ? new (interfaceOf(name, ns))(h, type, name)
      : type === 3 ? new Text(h, type, name)
      : type === 8 ? new Comment(h, type, name)
      : type === 9 ? new Document(h, type, name)
      : type === 10 ? new DocumentType(h, type, name)
      : type === 11 ? (ns === "s" ? new ShadowRoot(h, type, name) : new DocumentFragment(h, type, name))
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
  // ---- a form's collections (the HTML Standard's): HTMLFormControlsCollection,
  // RadioNodeList; the form's own indexed and named properties (a proxy;
  // its names over its members: [LegacyOverrideBuiltIns]) ----
  function formControls(f) {
    if (f.__controls) return f.__controls;
    internal = true;
    let t; try { t = new HTMLFormControlsCollection(); } finally { internal = false; }
    let cache = null, at = -1;
    Object.defineProperty(t, "__items", { value: () => {
      if (cache === null || at !== clock.n) { cache = nodesOf(D("formElements", f.__h)); at = clock.n; }
      return cache; } });
    return (f.__controls = new Proxy(t, collectionHandler));
  }
  function radioList(items) {
    internal = true;
    let t; try { t = new RadioNodeList(); } finally { internal = false; }
    Object.defineProperty(t, "__items", { value: items, configurable: true });
    return new Proxy(t, nodeListHandler);
  }
  // the form's names: name -> [elements] (its listed elements first)
  function formNames(f) {
    return cached(f, "formNames", () => {
      const r = D("formNames", f.__h), m = new Map();
      let imgs = false;
      for (let i = 0; i < r.length; ) {
        if (r[i] === "") { imgs = true; i++; continue; }
        const name = r[i], el = wrap(r[i + 1], r[i + 2], r[i + 3]);
        i += 4;
        if (!m.has(name)) m.set(name, { listed: [], imgs: [] });
        const e = m.get(name), a = imgs ? e.imgs : e.listed;
        if (!a.includes(el)) a.push(el);
      }
      return m;
    });
  }
  function formNamed(f, name) {
    const e = formNames(f).get(name);
    const past = f.__past || (f.__past = new Map());
    if (e) {
      const a = e.listed.length ? e.listed : e.imgs;
      if (a.length === 1) { past.set(name, a[0]); return a[0]; }
      if (e.listed.length) return formControls(f).namedItem(name);
      return radioList(() => formNames(f).get(name) ? formNames(f).get(name).imgs : []);
    }
    // the past names map: an element once found by this name, still the form's
    const p = past.get(name);
    if (p && p.form === f) return p;
    return undefined;
  }
  const formHandler = {
    get(t, k, r) {
      if (isIndexKey(k)) { const a = formControls(t).__items(); return +k < a.length ? a[+k] : undefined; }
      if (typeof k === "string" && !k.startsWith("__")) { const v = formNamed(t, k); if (v !== undefined) return v; }
      return Reflect.get(t, k, r);
    },
    has(t, k) {
      if (isIndexKey(k)) return +k < formControls(t).__items().length;
      if (typeof k === "string" && !k.startsWith("__") && formNamed(t, k) !== undefined) return true;
      return k in t;
    },
    ownKeys(t) { return formControls(t).__items().map((_, i) => String(i)).concat(Reflect.ownKeys(t)); },
    getOwnPropertyDescriptor(t, k) {
      if (isIndexKey(k)) { const a = formControls(t).__items(); return +k < a.length ? { value: a[+k], enumerable: true, configurable: true, writable: false } : undefined; }
      if (typeof k === "string" && !k.startsWith("__")) { const v = formNamed(t, k); if (v !== undefined) return { value: v, enumerable: false, configurable: true, writable: false }; }
      return Reflect.getOwnPropertyDescriptor(t, k);
    },
    defineProperty(t, k, d) { if (isIndexKey(k)) return false; return Reflect.defineProperty(t, k, d); },
    set(t, k, v, r) { if (isIndexKey(k)) return false; return Reflect.set(t, k, v, r); },
  };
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
  // a form's elements: a name many share, a RadioNodeList (live)
  class HTMLFormControlsCollection extends HTMLCollection {
    namedItem(name) {
      name = String(name);
      if (name === "") return null;
      const match = e => e.getAttribute("id") === name || e.getAttribute("name") === name;
      const a = this.__items().filter(match);
      if (!a.length) return null;
      if (a.length === 1) return a[0];
      return radioList(() => this.__items().filter(match));
    }
  }
  // a radio group's value: the checked one's; set, the one of that value checked
  class RadioNodeList extends NodeList {
    get value() {
      for (const e of this.__items())
        if (e.localName === "input" && e.type === "radio" && e.checked) return e.hasAttribute("value") ? e.value : "on";
      return "";
    }
    set value(v) {
      v = String(v);
      for (const e of this.__items())
        if (e.localName === "input" && e.type === "radio" && (e.hasAttribute("value") ? e.value : "on") === v) { e.checked = true; return; }
    }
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
      : live === "tree" ? () => { if (cache === null || at !== treeClock.n) { cache = get(); at = treeClock.n; } return cache; }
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
  // (one the structure alone makes: kept against treeClock)
  const liveTreeList = (kind, f) => collection(kind, () => nodesOf(f()), "tree");
  function one(r) { return r.length >= 3 ? wrap(r[0], r[1], r[2]) : null; }
  // a scroll container's offsets set (null: kept); its scroll event, in a
  // task, if they changed (CSSOM View)
  function elementScroll(el, left, top) {
    const i = D("scrollInfo", el.__h);
    if (!i.length) return;
    const l0 = Number(i[0]), t0 = Number(i[1]);
    const l = left === null || Number.isNaN(left) ? l0 : Math.round(left), t = top === null || Number.isNaN(top) ? t0 : Math.round(top);
    D("setScroll", el.__h, String(l), String(t));
    const j = D("scrollInfo", el.__h);
    if (j.length && (Number(j[0]) !== l0 || Number(j[1]) !== t0))
      g.setTimeout(() => el.dispatchEvent(new Event("scroll")), 0);
  }
  // the user scrolled one (Ariadne): its scroll event
  g.__elementScrolled = function (h, type, name) { wrap(h, type, name).dispatchEvent(new Event("scroll")); };
  // the offsets ([axis] 0: left, 1: top) of the scroll containers from an
  // element's parent up to [upto] (the root's not counted)
  function scrolledBetween(el, upto, axis) {
    let sum = 0;
    for (let a = el.parentElement; a && a !== g.document.body && a !== g.document.documentElement; a = a.parentElement) {
      const i = D("scrollInfo", a.__h);
      if (i.length) sum += Number(i[axis]);
      if (a === upto) break;
    }
    return sum;
  }
  function boxOf(el) { const r = D("box", el.__h); return r.length ? r.map(Number) : null; }
  // several elements' boxes, one call (each as boxOf's)
  function boxesOf(els) {
    if (els.length === 0) return [];
    if (els.length === 1) return [boxOf(els[0])];
    const r = D("boxes", ...els.map(el => el.__h)), out = [];
    for (let i = 0; i < r.length; ) {
      const n = Number(r[i]);
      out.push(n ? r.slice(i + 1, i + 1 + n).map(Number) : null);
      i += 1 + n;
    }
    return out;
  }
  // (the box as laid out, before transforms: CSSOM View's offset and
  // client sizes and offsets; getBoundingClientRect's is boxOf's)
  function laidBoxOf(el) { const b = boxOf(el); return b && b.length > 8 ? b.slice(8, 12).concat(b.slice(4, 8)) : b; }
  // the scroll and the window's size (no layout); the page's height only
  // when asked (it needs one)
  function view() {
    const v = D("viewport").map(Number);
    return { sx: v[0], sy: v[1], w: v[2], h: v[3], get ph() { return Number(D("pageHeight")[0]); } };
  }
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
  // the DOM Standard's default passive value: a touchstart, touchmove,
  // wheel or mousewheel listener on the window, a document, its document
  // element or its body, passive unless it says (its preventDefault() not
  // stopping the scroll)
  const passiveTypes = new Set(["touchstart", "touchmove", "wheel", "mousewheel"]);
  function defaultPassive(type, t) {
    if (!passiveTypes.has(String(type))) return false;
    if (t === g || (t && t.nodeType === 9)) return true;
    const d = t && t.nodeType === 1 && t.ownerDocument;
    return !!d && (t === d.documentElement || t === d.body);
  }
  class EventTarget {
    addEventListener(type, callback, options) {
      if (typeof callback !== "function" && !(callback && typeof callback.handleEvent === "function")) return;
      const o = typeof options === "boolean" ? { capture: options } : (options || {});
      const capture = !!o.capture, signal = o.signal;
      if (signal && signal.aborted) return;
      const l = this.__listeners || (this.__listeners = {});
      const list = l[type] || (l[type] = []);
      if (list.some(x => x.f === callback && x.capture === capture)) return;
      const passive = o.passive === undefined ? defaultPassive(type, this) : !!o.passive;
      const entry = { f: callback, capture, once: !!o.once, passive, removed: false };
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
      // an Event (any realm's: their brand)
      if (!(ev instanceof Event) && !(ev && ev.__isEvent === true)) throw new TypeError("dispatchEvent: not an Event");
      if (ev.__dispatching) throw new g.DOMException("dispatchEvent: the event is being dispatched", "InvalidStateError");
      ev.__dispatching = true;
      ev.__trusted = !!ev.__byUser;
      const target = this;
      // an element's resource fetched (loaded, or an error status): its
      // Resource Timing entry, first
      if ((ev.type === "load" || ev.type === "error") && g.__perfElementLoad && isNodeObject(this)) g.__perfElementLoad(this, ev.type === "error");
      ev.target = target;
      // the path: each node's parent as the DOM Standard gets it (a slotted
      // node's slot, a shadow root's host unless the event stays in its
      // tree, the document's window but for load events)
      const tRoot = shadows > 0 && isNodeObject(target) ? rootOf(target) : null;
      const path = [this];
      if (this !== g) for (let n = eventParent(this, ev, tRoot); n; n = eventParent(n, ev, tRoot)) path.push(n);
      ev.__path = path; ev.__target = target;
      // a script's click (a MouseEvent): its activation target
      let act = null, actState = null;
      if (ev.type === "click" && !ev.__byUser && (ev instanceof MouseEvent || ev.__isMouse)) {
        for (const n of path) if (isNodeObject(n) && hasActivation(n)) { act = n; break; }
        if (act) actState = preActivate(act);
      }
      // the target as each listener sees it (retargeted out of shadow trees);
      // at the target: it, and the hosts of the trees it is in
      const seen = n => shadows > 0 ? retarget(target, n) : target;
      const atTarget = n => seen(n) === n;
      // window.event: the event being dispatched
      const outer = g.__currentEvent;
      g.__currentEvent = ev;
      const invoke = (n, phase) => {
        const at = atTarget(n);
        ev.currentTarget = n;
        ev.target = seen(n);
        ev.eventPhase = at ? 2 : phase;
        const l = n.__listeners && n.__listeners[ev.type];
        if (l) for (const x of l.slice()) {
          if (x.removed) continue;
          if (phase === 1 && !x.capture && !at) continue;
          if (phase === 3 && x.capture) continue;
          if (at && ((phase === 1) !== x.capture)) continue;
          if (x.once) n.removeEventListener(ev.type, x.f, { capture: x.capture });
          ev.__passive = x.passive;
          try { typeof x.f === "function" ? x.f.call(n, ev) : x.f.handleEvent(ev); }
          catch (e) { ev.__threw = true; console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
          ev.__passive = false;
          if (ev.__stopNow) return;
        }
        // the event handler (onclick, onload...): with the bubbling listeners
        if (phase !== 1) {
          let on = n["on" + ev.type];
          // the window's: <body>'s (or <frameset>'s) content attribute too
          // (the HTML Standard's Window-reflecting body element event handlers)
          if (n === g && typeof on !== "function" && windowReflecting.has(ev.type)) on = bodyHandler(ev.type);
          // (an event handler is a listener too: its passive, the default)
          ev.__passive = defaultPassive(ev.type, n);
          if (typeof on === "function") {
            try { if (on.call(n, ev) === false) ev.preventDefault(); } catch (e) { ev.__threw = true; console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
          } else if (n.nodeType === 1 && typeof n.getAttribute === "function" && !sandboxed("scripts")) {
            // (a content attribute's: none in a document whose scripting is
            // disabled, a sandboxed one's without allow-scripts, though its
            // parent's script dispatches the event)
            const code = n.getAttribute("on" + ev.type);
            if (code) {
              try { if (new RealFunction("event", code).call(n, ev) === false) ev.preventDefault(); }
              catch (e) { console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
            }
          }
          ev.__passive = false;
        }
      };
      // capture: from the window down to the target (the target's capture
      // listeners there); then the target's others; then bubbling up
      for (let i = path.length - 1; i >= 0 && !ev.__stopped; i--) invoke(path[i], 1);
      // bubbling: the targets (the target, its hosts) always, the others if it bubbles
      for (let i = 0; i < path.length && !ev.__stopped; i++) if (atTarget(path[i]) || ev.bubbles) invoke(path[i], 3);
      ev.__dispatching = false;
      g.__currentEvent = outer;
      // a target in a shadow tree is not told after (the Standard's clearTargets)
      ev.target = tRoot instanceof ShadowRoot ? null : target;
      ev.eventPhase = 0; ev.currentTarget = null; ev.__path = null;
      ev.__stopped = false; ev.__stopNow = false;
      if (act) { if (!ev.defaultPrevented) activate(act, ev, actState); else canceledActivation(act, actState); }
      return !ev.defaultPrevented;
    }
  }

  const pageStart = Date.now();
  // WebIDL attributes: accessors on the interface's prototype (enumerable),
  // their values in the object's slots (set by the constructors, and by
  // the dispatch); read on the prototype itself, a TypeError
  const slotted = (C, names) => {
    for (const k of names) Object.defineProperty(C.prototype, k, { configurable: true, enumerable: true,
      get() { const s = this.__s; if (s === undefined) throw new TypeError("Illegal invocation"); return s[k]; },
      set(v) { let s = this.__s; if (s === undefined) { s = {}; Object.defineProperty(this, "__s", { value: s, configurable: true }); } s[k] = v; } });
  };
  // list interfaces (DOMRectList, FileList, PluginArray...): indexed,
  // length, item(i), iterable; not constructible by scripts; [make] makes one
  const listInterface = (name, methods = {}) => {
    const C = ({ [name]: function () { throw new TypeError("Illegal constructor"); } })[name];
    Object.defineProperties(C.prototype, {
      length: { configurable: true, enumerable: true, get() { return this.__items.length; } },
      item: { configurable: true, enumerable: true, writable: true, value(i) { return this.__items[i >>> 0] ?? null; } },
      [Symbol.iterator]: { configurable: true, writable: true, value() { return this.__items[Symbol.iterator](); } },
      [Symbol.toStringTag]: { configurable: true, value: name } });
    for (const k of Object.keys(methods))
      Object.defineProperty(C.prototype, k, { configurable: true, enumerable: true, writable: true, value: methods[k] });
    const make = items => {
      const o = Object.create(C.prototype);
      Object.defineProperty(o, "__items", { value: items, configurable: true });
      items.forEach((v, i) => Object.defineProperty(o, i, { value: v, enumerable: true, configurable: true }));
      return o;
    };
    g[name] = C;
    return make;
  };
  // an interface object scripts cannot construct (instances made inside)
  const opaqueInterface = name => {
    const C = ({ [name]: function () { throw new TypeError("Illegal constructor"); } })[name];
    Object.defineProperty(C.prototype, Symbol.toStringTag, { configurable: true, value: name });
    g[name] = C;
    return C;
  };
  const makeRectList = listInterface("DOMRectList");
  const makeFileList = listInterface("FileList");
  const makePluginArray = listInterface("PluginArray", { namedItem() { return null; }, refresh() {} });
  const makeMimeTypeArray = listInterface("MimeTypeArray", { namedItem() { return null; } });
  opaqueInterface("Plugin"); opaqueInterface("MimeType");
  const TextMetricsI = opaqueInterface("TextMetrics");
  const UserActivationI = opaqueInterface("UserActivation");
  const DOMStringMapI = opaqueInterface("DOMStringMap");
  class Event {
    constructor(type, init) {
      if (type === undefined) throw new TypeError("Event: a type is needed");
      init = init || {};
      Object.defineProperty(this, "__isEvent", { value: true, configurable: true });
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
    // the path, less what the current target may not see (closed shadow trees)
    composedPath() {
      if (!this.__path) return [];
      const ct = this.currentTarget;
      if (shadows === 0 || !ct) return this.__path.slice();
      return this.__path.filter(n => !(isNodeObject(n)) || n === ct || retarget(n, ct) === n || !closedFrom(n, ct));
    }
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
  slotted(Event, ["type", "bubbles", "cancelable", "composed", "defaultPrevented", "target", "currentTarget", "eventPhase", "timeStamp"]);
  class UIEvent extends Event {
    constructor(type, init) { super(type, init); this.view = initOf(init, "view", null); this.detail = initOf(init, "detail", 0); this.which = initOf(init, "which", 0); }
    // (UI Events' legacy initializer: document.createEvent("UIEvents") then
    // this; CryptPad's resize)
    initUIEvent(type, bubbles = false, cancelable = false, view = null, detail = 0) {
      if (arguments.length < 1) throw new TypeError("initUIEvent: a type is needed");
      if (this.__dispatching) return;
      this.initEvent(type, bubbles, cancelable);
      this.view = view; this.detail = Number(detail) | 0;
    }
  }
  slotted(UIEvent, ["view", "detail", "which"]);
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
    static __fields() { return ["screenX", "screenY", "clientX", "clientY", "button", "buttons", "movementX", "movementY",
                                "ctrlKey", "shiftKey", "altKey", "metaKey", "relatedTarget"]; }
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
    static __fields() { return ["key", "code", "location", "ctrlKey", "shiftKey", "altKey", "metaKey", "repeat", "isComposing", "charCode", "keyCode"]; }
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
  slotted(MouseEvent, MouseEvent.__fields()); slotted(KeyboardEvent, KeyboardEvent.__fields());
  // (each member converted as WebIDL does by its type, which its default
  // tells: DOMString, boolean, a number; or by its own converter)
  const memberOf = (d, conv) => conv || (typeof d === "string" ? String : typeof d === "boolean" ? Boolean
    : typeof d === "number" ? Number : null);
  const simpleEvent = (name, fields) => {
    const C = ({ [name]: class extends Event {
      constructor(type, init) {
        super(type, init);
        for (const [k, d, conv] of fields) { const v = initOf(init, k, d), c = memberOf(d, conv); this[k] = c ? c(v) : v; }
      }
    } })[name];
    slotted(C, fields.map(f => f[0]));
    return C;
  };
  const HashChangeEvent = simpleEvent("HashChangeEvent", [["oldURL", ""], ["newURL", ""]]);
  const PopStateEvent = simpleEvent("PopStateEvent", [["state", null], ["hasUAVisualTransition", false]]);
  const PageTransitionEvent = simpleEvent("PageTransitionEvent", [["persisted", false]]);
  const SubmitEvent = simpleEvent("SubmitEvent", [["submitter", null]]);
  const FormDataEvent = simpleEvent("FormDataEvent", [["formData", null]]);
  const ProgressEvent = simpleEvent("ProgressEvent", [["lengthComputable", false], ["loaded", 0], ["total", 0]]);
  const ErrorEvent = simpleEvent("ErrorEvent", [["message", ""], ["filename", ""], ["lineno", 0], ["colno", 0], ["error", null]]);
  const StorageEvent = simpleEvent("StorageEvent", [["key", null], ["oldValue", null], ["newValue", null], ["url", ""], ["storageArea", null]]);
  const ToggleEvent = simpleEvent("ToggleEvent", [["oldState", ""], ["newState", ""], ["source", null, v => {
    if (v === null || v === undefined) return null;
    if (!(isNodeObject(v) && v.nodeType === 1)) throw new TypeError("ToggleEvent: source is not an Element");
    return v; }]]);
  const MediaQueryListEvent = simpleEvent("MediaQueryListEvent", [["media", ""], ["matches", false]]);
  const TransitionEvent = simpleEvent("TransitionEvent", [["propertyName", ""], ["elapsedTime", 0], ["pseudoElement", ""]]);
  const AnimationEvent = simpleEvent("AnimationEvent", [["animationName", ""], ["elapsedTime", 0], ["pseudoElement", ""]]);
  const BeforeUnloadEvent = simpleEvent("BeforeUnloadEvent", [["returnValue", ""]]);
  const DragEvent = ({ DragEvent: class extends MouseEvent { constructor(t, i) { super(t, i); this.dataTransfer = initOf(i, "dataTransfer", null); } } }).DragEvent;
  const ClipboardEvent = simpleEvent("ClipboardEvent", [["clipboardData", null]]);
  // DataTransfer (the HTML Standard's drag and drop data store, which the
  // clipboard's events carry): its items by format (lower case; "text" as
  // text/plain, "url" as text/uri-list), in the order set
  const dtFormat = f => { f = String(f).toLowerCase(); return f === "text" ? "text/plain" : f === "url" ? "text/uri-list" : f; };
  class DataTransfer {
    constructor() { Object.defineProperty(this, "__data", { value: new Map() }); this.dropEffect = "none"; this.effectAllowed = "uninitialized"; }
    get types() { return Object.freeze([...this.__data.keys()]); }
    getData(f) { return this.__data.get(dtFormat(f)) ?? ""; }
    setData(f, d) { const k = dtFormat(f); this.__data.delete(k); this.__data.set(k, String(d)); }
    clearData(f) { if (f === undefined) this.__data.clear(); else this.__data.delete(dtFormat(f)); }
    get files() { return Object.freeze([]); }
    get items() {
      const dt = this, list = [...this.__data].map(([type, v]) => ({ kind: "string", type, getAsString(cb) { if (typeof cb === "function") g.setTimeout(() => cb(v), 0); }, getAsFile() { return null; } }));
      return Object.assign(list, { add(data, type) { dt.setData(type, data); }, remove(i) { const k = [...dt.__data.keys()][i]; if (k !== undefined) dt.__data.delete(k); }, clear() { dt.__data.clear(); } });
    }
    setDragImage() {}
  }
  const CloseEvent = simpleEvent("CloseEvent", [["wasClean", false], ["code", 0], ["reason", ""]]);
  const eventFamily = { UIEvent, MouseEvent, PointerEvent, WheelEvent, KeyboardEvent, FocusEvent, InputEvent, CompositionEvent,
    HashChangeEvent, PopStateEvent, PageTransitionEvent, SubmitEvent, FormDataEvent, ProgressEvent, ErrorEvent, StorageEvent,
    ToggleEvent, MediaQueryListEvent, TransitionEvent, AnimationEvent, BeforeUnloadEvent, DragEvent, ClipboardEvent, CloseEvent, DataTransfer };
  class CustomEvent extends Event {
    constructor(type, init) { super(type, init); this.detail = init ? init.detail : null; }
    // (the DOM Standard's legacy initializer: createEvent("CustomEvent")'s)
    initCustomEvent(type, bubbles, cancelable, detail) {
      if (this.__dispatching) return;
      this.initEvent(type, bubbles, cancelable);
      this.detail = detail === undefined ? null : detail;
    }
  }
  slotted(CustomEvent, ["detail"]);
  class MessageEvent extends Event {
    constructor(type, init) {
      super(type, init); init = init || {};
      this.data = init.data === undefined ? null : init.data; this.origin = init.origin || "";
      this.lastEventId = init.lastEventId || ""; this.source = init.source || null; this.ports = init.ports || [];
    }
  }
  slotted(MessageEvent, ["data", "origin", "lastEventId", "source", "ports"]);
  // a message delivered (postMessage's): its data as sent, undefined too
  // (the constructor's dictionary makes an undefined member null)
  const messageEvent = init => {
    const e = new MessageEvent("message", init);
    if (init.data === undefined) e.__s.data = undefined;
    return e;
  };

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
      g.__refreshNames();
      // (run as a script, the HTML Standard's classic script: its global
      // declarations the realm's; its bytecode from jsd's cache when met before)
      try { if (typeof __evalScript === "function") __evalScript(code, src || (g.location ? g.location.href : "inline")); else (0, realEval)(code); }
      catch (e) { console.error("script " + (src || "inline") + ": " + String(e) + (e && e.stack ? "\n" + e.stack : "")); }
      g.__currentScript = before;
    }
    if (src !== null) s.dispatchEvent(new Event(failed ? "error" : "load"));
  }
  function fetchAndRun(s) {
    if (s.__module) { runModuleScript(s, s.__url); return; }
    D("ignoreWrites", "1");
    try { fetchAndRun1(s); } finally { D("ignoreWrites", "-1"); }
  }
  function fetchAndRun1(s) {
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
    if (type === "importmap") { g.__importMapScript(s.__h); return; }
    if (type === "module") {
      // a module script a script put in: as soon as it can (in order, if
      // not async)
      const msrc = s.getAttribute("src");
      if (msrc === null) { g.setTimeout(() => runModuleScript(s, null), 0); return; }
      try { s.__url = new URL(msrc, (g.document && g.document.baseURI) || g.location.href).href; }
      catch (e) { g.setTimeout(() => s.dispatchEvent(new Event("error")), 0); return; }
      s.__module = true;
      D("prefetch", s.__url);
      if (s.async) waitingAsync.add(s); else waitingOrdered.push(s);
      poll();
      return;
    }
    if (!jsTypes.includes(type)) return;
    // nomodule: a classic script for browsers without modules (not this one)
    if (s.hasAttribute("nomodule")) return;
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
  // the scripts document.write wrote: run as the parser reaches them (then
  // its parse goes on: "docResume")
  // "the end" of a parse document.close finished: interactive
  // (DOMContentLoaded), then complete (the window's load, a frame's
  // element's load)
  function parseEnded(doc) {
    doc.__readyState = "interactive";
    doc.dispatchEvent(new Event("readystatechange"));
    doc.dispatchEvent(new Event("DOMContentLoaded", { bubbles: true }));
    g.setTimeout(() => {
      doc.__readyState = "complete";
      doc.dispatchEvent(new Event("readystatechange"));
      const w = doc.defaultView;
      if (w && w.document === doc) {
        w.dispatchEvent(new Event("load"));
        const fe = w.frameElement;
        if (fe) fe.dispatchEvent(new Event("load"));
      }
    }, 0);
  }
  function writtenScripts(doc, r) {
    if (r[0] === "done") { if (r[1] === "1") parseEnded(doc); return; }
    if (r[0] === "block") {
      // the parser blocked on a script: it goes on once that is fetched
      const sc = one(r.slice(1));
      let url = null;
      try { url = new URL(sc.getAttribute("src").trim(), doc.baseURI).href; } catch (e) {}
      if (url) D("prefetch", url);
      const go = () => writtenScripts(doc, D("docUnblock", doc.__h));
      const wait = () => { if (!url || D("ready", url)[0] === "1") go(); else g.setTimeout(wait, 10); };
      g.setTimeout(wait, 0);
      return;
    }
    while (r[0] === "run" || r[0] === "later") {
      const sc = one(r.slice(1));
      try {
        if (r[0] === "later") runScript(sc);
        else if (!sc.__started) {
          sc.__started = true;
          const src = sc.getAttribute("src");
          if (src === null || src.trim() === "") execute(sc, sc.textContent, false, null);
          else {
            try { sc.__url = new URL(src, doc.baseURI).href; } catch (e) { sc.__url = null; }
            if (sc.__url === null) execute(sc, null, true, src);
            else { D("ignoreWrites", "1"); try { fetchAndRun(sc); } finally { D("ignoreWrites", "-1"); } }
          }
        }
      } finally { r = D("docResume", doc.__h); }
      if (r[0] === "block") return writtenScripts(doc, r);
    }
    if (r[0] === "done" && r[1] === "1") parseEnded(doc);
  }
  function documentWrite(doc, text) {
    if (D("docInfo", doc.__h)[0] !== "text/html") throw new g.DOMException("write: not an HTML document", "InvalidStateError");
    if (doc.__throwOnWrite) throw new g.DOMException("write: not while a custom element is constructed", "InvalidStateError");
    let r = D("docWrite", doc.__h, text);
    if (r[0] === "open") { doc.open(); r = D("docWrite", doc.__h, text); }
    writtenScripts(doc, r);
  }
  let realWindowOpen = null;
  // ---- module scripts (the HTML Standard's 8.1.3, 8.1.5): import maps,
  // specifiers resolved, modules fetched (a JavaScript MIME type), their
  // import.meta; jsd's QuickJS links and runs them (__runModule) ----
  const jsMimes = ["application/ecmascript", "application/javascript", "application/x-ecmascript", "application/x-javascript",
    "text/ecmascript", "text/javascript", "text/javascript1.0", "text/javascript1.1", "text/javascript1.2", "text/javascript1.3",
    "text/javascript1.4", "text/javascript1.5", "text/jscript", "text/livescript", "text/x-ecmascript", "text/x-javascript"];
  const importMap = { imports: [], scopes: [] };       // [key, address|null], longest keys first
  let moduleSeq = 0;
  const inlineMark = /#__inline-module-\d+$/;
  function urlLike(spec, base) {
    if (spec.startsWith("/") || spec.startsWith("./") || spec.startsWith("../")) {
      try { return new URL(spec, base).href; } catch (e) { return null; }
    }
    try { return new URL(spec).href; } catch (e) { return null; }
  }
  function mapMatch(normalized, asURL, entries) {
    for (const [k, v] of entries) {
      if (k === normalized) {
        if (v === null) throw new TypeError("module specifier " + k + ": blocked by the import map");
        return v;
      }
      if (k.endsWith("/") && normalized.startsWith(k) && (asURL === null || /^(https?|ftp|wss?|file):/.test(asURL))) {
        if (v === null) throw new TypeError("module specifier " + k + ": blocked by the import map");
        let u;
        try { u = new URL(normalized.slice(k.length), v).href; } catch (e) { throw new TypeError("module specifier " + normalized + ": no URL"); }
        if (!u.startsWith(v)) throw new TypeError("module specifier " + normalized + ": backtracks above its prefix");
        return u;
      }
    }
    return null;
  }
  g.__resolveModule = function (spec, base) {
    const ref = String(base).replace(inlineMark, "");
    const asURL = urlLike(spec, ref), normalized = asURL !== null ? asURL : spec;
    for (const [scope, entries] of importMap.scopes)
      if (scope === ref || (scope.endsWith("/") && ref.startsWith(scope))) {
        const r = mapMatch(normalized, asURL, entries);
        if (r !== null) return r;
      }
    const r = mapMatch(normalized, asURL, importMap.imports);
    if (r !== null) return r;
    if (asURL !== null) return asURL;
    throw new TypeError("module specifier \"" + spec + "\": a bare specifier, and no import map maps it");
  };
  // a module's static imports (import ... from "x", import "x", export
  // ... from "x"), resolved and fetched ahead at once: QuickJS asks for
  // each as it links its importer, one after the other (Ariadne's
  // prefetchModule: the same request, its answer kept for that ask)
  const modulesAsked = new Set();
  const importRe = /(?:^|[;}\n])\s*(?:import\s*(?:[\w$*{}\s,]+?\s*from\s*)?|export\s*(?:\*(?:\s*as\s+[\w$]+)?|\{[^}]*\})\s*from\s*)(["'])([^"'\n]+)\1/g;
  const prefetchImports = (code, url) => {
    importRe.lastIndex = 0;
    let m, n = 0;
    while ((m = importRe.exec(code)) !== null && n < 64) {
      let u;
      try { u = g.__resolveModule(m[2], url); } catch (e) { continue; }
      if (typeof u !== "string" || !/^https?:/.test(u) || modulesAsked.has(u)) continue;
      modulesAsked.add(u); n++;
      try { D("prefetchModule", u); } catch (e) {}
    }
  };
  g.__fetchModule = function (url) {
    modulesAsked.add(String(url));
    const r = request("GET", url, null, null, "cors");
    if (!(r.status >= 200 && r.status < 300)) throw new TypeError("module " + url + ": " + r.status + " " + r.statusText);
    const mime = (r.headers.get("content-type") || "").split(";")[0].trim().toLowerCase();
    if (!String(url).startsWith("data:") && !jsMimes.includes(mime))
      throw new TypeError("module " + url + ": not JavaScript (" + (mime || "no type") + ")");
    prefetchImports(r.body, String(url));
    return r.body;
  };
  g.__importMeta = function (meta, url) {
    meta.url = url;
    meta.resolve = spec => g.__resolveModule(String(spec), url);
  };
  // an import map's text, parsed (its keys and addresses normalized), then
  // merged into the window's (what it has already stays)
  function sortedEntries(o, base) {
    const out = [];
    if (o === null || typeof o !== "object" || Array.isArray(o)) throw new TypeError("import map: imports must be an object");
    for (const k of Object.keys(o)) {
      if (k === "") continue;
      const key = urlLike(k, base) ?? k;
      const v = o[k];
      let addr = typeof v === "string" ? urlLike(v, base) : null;
      if (addr !== null && key.endsWith("/") && !addr.endsWith("/")) addr = null;
      out.push([key, addr]);
    }
    return out.sort((a, b) => a[0] < b[0] ? 1 : a[0] > b[0] ? -1 : 0);
  }
  function registerImportMap(text, base) {
    const m = JSON.parse(text);
    if (m === null || typeof m !== "object" || Array.isArray(m)) throw new TypeError("import map: not an object");
    const imports = "imports" in m ? sortedEntries(m.imports, base) : [];
    const scopes = [];
    if ("scopes" in m) {
      if (m.scopes === null || typeof m.scopes !== "object" || Array.isArray(m.scopes)) throw new TypeError("import map: scopes must be an object");
      for (const k of Object.keys(m.scopes)) {
        let prefix;
        try { prefix = new URL(k, base).href; } catch (e) { continue; }
        scopes.push([prefix, sortedEntries(m.scopes[k], base)]);
      }
    }
    const have = new Set(importMap.imports.map(e => e[0]));
    for (const e of imports) if (!have.has(e[0])) importMap.imports.push(e);
    importMap.imports.sort((a, b) => a[0] < b[0] ? 1 : a[0] > b[0] ? -1 : 0);
    for (const [prefix, entries] of scopes) {
      const old = importMap.scopes.find(x => x[0] === prefix);
      if (!old) importMap.scopes.push([prefix, entries]);
      else { const h = new Set(old[1].map(e => e[0])); for (const e of entries) if (!h.has(e[0])) old[1].push(e); old[1].sort((a, b) => a[0] < b[0] ? 1 : a[0] > b[0] ? -1 : 0); }
    }
    importMap.scopes.sort((a, b) => a[0] < b[0] ? 1 : a[0] > b[0] ? -1 : 0);
  }
  g.__importMapScript = function (h) {
    const s = one(D("node", h));
    s.__started = true;
    if (s.hasAttribute("src")) { g.setTimeout(() => s.dispatchEvent(new Event("error")), 0); return; }
    try { registerImportMap(s.textContent, (s.ownerDocument || g.document).baseURI); }
    catch (e) { g.reportError(e); }
  };
  // a module script run: fetched (an external one), linked, evaluated; its
  // errors reported; an external one's load (or error) event
  function runModuleScript(s, url) {
    s.__started = true;
    let code, name, metaUrl;
    if (url) {
      try { code = g.__fetchModule(url); }
      catch (e) { console.warn(String(e && e.message || e)); s.dispatchEvent(new Event("error")); return; }
      name = metaUrl = url;
    } else {
      code = s.textContent;
      metaUrl = (s.ownerDocument || g.document).baseURI;
      name = metaUrl.split("#")[0] + "#__inline-module-" + (++moduleSeq);
    }
    const before = g.__currentScript;
    g.__currentScript = null;
    try {
      const p = g.__runModule(code, name, metaUrl);
      if (p && typeof p.then === "function") p.then(null, e => g.reportError(e));
    } catch (e) { g.reportError(e); }
    finally { g.__currentScript = before; }
    if (url) s.dispatchEvent(new Event("load"));
  }
  g.__runModuleScript = function (h, url) {
    clock.n++; treeClock.n++;
    if (mutationObservers.length) notifyObservers();
    ceAfterMutation();
    runModuleScript(one(D("node", h)), url);
  };
  // the parser's scripts, as Ariadne runs them: started, the current one
  // the parse ended (Ariadne): interactive, while defer scripts run
  // a CSS animation's event on its element (CSS Animations 3), as the
  // window's restyle met it
  g.__animationEvent = function (h, type, name, elapsed) {
    const el = one(D("node", h));
    if (!el) return;
    // (a transition's: a TransitionEvent, its propertyName the property)
    if (type.startsWith("transition"))
      el.dispatchEvent(new g.TransitionEvent(type, { bubbles: true, cancelable: false, propertyName: name, elapsedTime: elapsed }));
    else
      el.dispatchEvent(new g.AnimationEvent(type, { bubbles: true, cancelable: false, animationName: name, elapsedTime: elapsed }));
  };
  g.__parseEnded = function () {
    // (the parser changed the tree since its last script: the reads kept
    // and the window's names made again, observers told)
    clock.n++; treeClock.n++;
    if (mutationObservers.length) notifyObservers();
    ceAfterMutation();
    g.__refreshNames();
    if (mediaScan) mediaScan(null);
    if (g.__readyState === "loading") g.__readyState = "interactive";
  };
  g.__beginScript = function (h) {
    // the parser changed the tree meanwhile; then the microtask checkpoint
    // before a parser's script: observers told of its insertions
    clock.n++; treeClock.n++;
    if (mutationObservers.length) notifyObservers();
    ceAfterMutation();
    // (media elements the parser put in: their resource selection, whose
    // stable state is this checkpoint)
    if (mediaScan) mediaScan(null);
    const s = one(D("node", h));
    s.__started = true;
    g.__currentScript = s;
    g.__refreshNames();
  };
  g.__endScript = function (h, ev) {
    g.__currentScript = null;
    if (ev) one(D("node", h)).dispatchEvent(new Event(ev));
  };
  function markStarted(el) { for (const s of list(D("queryAll", el.__h, "script"))) s.__started = true; }

  // the DOM's nodes: their objects over Ariadne's tree (a handle each);
  // their members the DOM Standard's, below ("the DOM Standard's core")
  class Node extends EventTarget {
    constructor(h, type, name) {
      super();
      const c = constructed(this);
      if (c === true) return;
      if (c) return c;          // a custom element: the element made, or the one upgraded
      this.__h = h; this.nodeType = type; this.nodeName = name;
    }
    get parentNode() { return parentOf(this); }
    get childNodes() { return kidsOf(this); }
    get firstChild() { return firstOf(this); }
    get lastChild() { const c = kidsOf(this); return c.item(c.length - 1); }
    get nextSibling() { return nextOf(this); }
    get previousSibling() { return prevOf(this); }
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
    get previousElementSibling() { return elPrev(this); }
    get nextElementSibling() { return elNext(this); }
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
  // a declaration block's parse (CSSOM's parse a CSS declaration block):
  // a later declaration of a property replaces the earlier, at the end,
  // unless the earlier is important and the later not (as the cascade
  // would order them)
  const addDecl = (out, d) => {
    const j = out.findIndex(x => x.name === d.name);
    if (j >= 0) { if (out[j].important && !d.important) return; out.splice(j, 1); }
    out.push(d);
  };
  class CSSStyleDeclaration {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    // its declarations: [{ name, value, important }]
    __decls() {
      if (this.__computed) return [];
      if (this.__el) {
        const r = D("cssParseDecls", this.__el.getAttribute("style") || "");
        const out = [];
        for (let i = 0; i + 2 < r.length; i += 3) addDecl(out, { name: r[i], value: r[i + 1], important: r[i + 2] === "1" });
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
      for (let i = 0; i + 2 < r.length; i += 3) addDecl(out, { name: r[i], value: r[i + 1], important: r[i + 2] === "1" });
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
      return new Proxy(Object.create(DOMStringMapI.prototype), {
        get(t, k) { return typeof k === "string" ? (el.getAttribute(key(k)) ?? undefined) : t[k]; },
        set(_, k, v) { el.setAttribute(key(k), v); return true; },
        deleteProperty(_, k) { el.removeAttribute(key(k)); return true; }
      });
    }
    get hidden() { return this.hasAttribute("hidden"); } set hidden(v) { this.toggleAttribute("hidden", !!v); }
    get title() { return this.getAttribute("title") || ""; } set title(v) { this.setAttribute("title", v); }
    get children() { return elKidsOf(this); }
    get childElementCount() { return elKidsOf(this).length; }
    get firstElementChild() { return elKidsOf(this)[0] || null; }
    get lastElementChild() { const c = elKidsOf(this); return c[c.length - 1] || null; }
    get nextElementSibling() { return elNext(this); }
    get previousElementSibling() { return elPrev(this); }
    get innerHTML() { return D("html", this.__h)[0]; }
    set innerHTML(v) { D("setHtml", this.__h, str(v)); markStarted(this); }
    get outerHTML() { return D("outerHtml", this.__h)[0]; }
    set outerHTML(v) { this.insertAdjacentHTML("beforebegin", v); this.remove(); }
    get innerText() { return this.textContent; } set innerText(v) { this.textContent = v; }
    insertAdjacentHTML(w, s) { D("insertHtml", this.__h, w, str(s)); markStarted(parentOf(this) || this); }
    insertAdjacentElement(w, el) {
      const p = parentOf(this);
      switch (String(w).toLowerCase()) {
        case "beforebegin": if (p) nodeInsert.call(p, el, this); break;
        case "afterbegin": nodeInsert.call(this, el, firstOf(this)); break;
        case "beforeend": nodeInsert.call(this, el, null); break;
        case "afterend": if (p) nodeInsert.call(p, el, nextOf(this)); break;
      }
      return el;
    }
    insertAdjacentText(w, t) { this.insertAdjacentElement(w, g.document.createTextNode(t)); }
    querySelector(s) { return one(D("query", this.__h, s)); }
    querySelectorAll(s) { return list(D("queryAll", this.__h, s)); }
    getElementsByClassName(c) { c = String(c); return liveList(HTMLCollection, () => D("byClass", this.__h, c)); }
    matches(s) { return D("matches", this.__h, s)[0] === "1"; }
    closest(s) { return one(D("closest", this.__h, s)); }
    click() {
      if (["button", "input", "select", "textarea"].includes(this.localName) && this.namespaceURI === XHTML_NS && this.matches(":disabled")) return;
      if (this.__clicking) return;
      this.__clicking = true;
      try { this.dispatchEvent(new (g.PointerEvent || MouseEvent)("click", { bubbles: true, cancelable: true, composed: true, view: g })); }
      finally { this.__clicking = false; }
    }
    // the layout (the browser's, of the page as it is now): border box on
    // the page [x, y, w, h, top, right, bottom, left borders], or null
    getBoundingClientRect() {
      const b = boxOf(this);
      if (!b) return new DOMRect(0, 0, 0, 0);
      const v = view();
      return new DOMRect(b[0] - v.sx, b[1] - v.sy, b[2], b[3]);
    }
    getClientRects() { return makeRectList(boxOf(this) ? [this.getBoundingClientRect()] : []); }
    get offsetParent() { return one(D("offsetParent", this.__h)); }
    get offsetWidth() { const b = laidBoxOf(this); return b ? b[2] : 0; }
    get offsetHeight() { const b = laidBoxOf(this); return b ? b[3] : 0; }
    // (CSSOM View: relative to the offsetParent's padding edge; to the
    // initial containing block's origin when it is null or the body)
    // (as laid out, not as scrolled: the scroll containers' offsets from
    // its parent up to its offsetParent added back)
    get offsetLeft() {
      const b = laidBoxOf(this); if (!b) return 0;
      const p = this.offsetParent;
      const x = b[0] + scrolledBetween(this, p, 0);
      if (!p || p === g.document.body) return x;
      const pb = laidBoxOf(p);
      return x - (pb ? pb[0] + pb[7] : 0);
    }
    get offsetTop() {
      const b = laidBoxOf(this); if (!b) return 0;
      const p = this.offsetParent;
      const y = b[1] + scrolledBetween(this, p, 1);
      if (!p || p === g.document.body) return y;
      const pb = laidBoxOf(p);
      return y - (pb ? pb[1] + pb[4] : 0);
    }
    get clientWidth() {
      if (this === g.document.documentElement) return view().w;
      const b = laidBoxOf(this); return b ? b[2] - b[5] - b[7] : 0;
    }
    get clientHeight() {
      if (this === g.document.documentElement) return view().h;
      const b = laidBoxOf(this); return b ? b[3] - b[4] - b[6] : 0;
    }
    get clientTop() { const b = boxOf(this); return b ? b[4] : 0; }
    get clientLeft() { const b = boxOf(this); return b ? b[7] : 0; }
    // elements do not scroll in Ariadne: only the page
    // a scroll container's (overflow auto, scroll: CSSOM View, Ariadne's
    // offsets and scrollable overflow); the root's: the viewport's
    get scrollWidth() {
      if (this === g.document.documentElement) return view().w;
      const i = D("scrollInfo", this.__h); return i.length ? Number(i[2]) : this.clientWidth;
    }
    get scrollHeight() {
      if (this === g.document.documentElement) return view().ph;
      const i = D("scrollInfo", this.__h); return i.length ? Number(i[3]) : this.clientHeight;
    }
    get scrollTop() {
      if (this === g.document.documentElement || this === g.document.body) return view().sy;
      const i = D("scrollInfo", this.__h); return i.length ? Number(i[1]) : 0;
    }
    set scrollTop(v) {
      if (this === g.document.documentElement || this === g.document.body) { g.scrollTo(view().sx, v); return; }
      elementScroll(this, null, +v);
    }
    get scrollLeft() {
      if (this === g.document.documentElement || this === g.document.body) return view().sx;
      const i = D("scrollInfo", this.__h); return i.length ? Number(i[0]) : 0;
    }
    set scrollLeft(v) {
      if (this === g.document.documentElement || this === g.document.body) { g.scrollTo(v, view().sy); return; }
      elementScroll(this, +v, null);
    }
    // CSSOM View's scrollIntoView (the viewport): true or block "start", false
    // or "end", "center", "nearest" (only what it takes to show it)
    scrollIntoView(arg) {
      const block = arg === false ? "end" : arg && typeof arg === "object" && arg.block ? String(arg.block) : "start";
      scrollToShow(this, block);
    }
  }

  function scrollToShow(el, block) {
    const b = boxOf(el);
    if (!b) return;
    const v = view(), top = b[1], h = b[3], bottom = top + h;
    let y;
    if (block === "if-needed") {
      if (top >= v.sy && bottom <= v.sy + v.h) return;
      y = top + (h - v.h) / 2;
    } else if (block === "end") y = bottom - v.h;
    else if (block === "center") y = top + (h - v.h) / 2;
    else if (block === "nearest") {
      if (top >= v.sy && bottom <= v.sy + v.h) return;
      if (h > v.h) { if (top <= v.sy && bottom >= v.sy + v.h) return; y = top < v.sy ? bottom - v.h : top; }
      else y = top < v.sy ? top : bottom - v.h;
    } else y = top;
    g.scrollTo(v.sx, Math.max(0, Math.round(y)));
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
    // its current readiness (the window's document: as its parse goes; one
    // document.open opened: its own; another: complete)
    get readyState() {
      if (this.__readyState !== undefined) return this.__readyState;
      if (this !== g.document) return "complete";
      // a realm made after its document's parse (a frame's page with no
      // scripts of its own): complete, unless its parser is still active
      if (g.__readyState === "loading" && D("docParsing", this.__h)[0] !== "1") return "complete";
      return g.__readyState;
    }
    // the page is shown (a background tab's too: Ariadne runs them alike)
    get visibilityState() { return "visible"; }
    get hidden() { return false; }
    get currentScript() { return g.__currentScript || null; }
    // (an opaque origin's document: a SecurityError)
    get cookie() { if (sandboxed("origin")) throw new g.DOMException("cookie: an opaque origin's document", "SecurityError"); return D("cookie")[0]; }
    set cookie(v) { if (sandboxed("origin")) throw new g.DOMException("cookie: an opaque origin's document", "SecurityError"); D("setCookie", str(v)); }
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
    // the focused element (retargeted out of shadow trees), else the body
    get activeElement() {
      const f = this.__focused;
      if (f && f.isConnected && f.ownerDocument === this) return retargetTo(f, this);
      return this.body || this.documentElement;
    }
    // the HTML Standard's document.write: at the parser's insertion point
    // (parsed there, now); none: the document opened first (unless an
    // external script writes: ignored); a script written runs now
    write(...s) { documentWrite(this, s.map(String).join("")); }
    writeln(...s) { documentWrite(this, s.map(String).join("") + "\n"); }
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
  // The clock follows real time: a callback's own running time moves it
  // on too (counted once: the next window, which Ariadne measures in real
  // time, less what the callbacks already moved it), and an interval's
  // next run is its interval after this one ended. So a slow interval
  // (a 10 ms one whose callback takes 150 ms) runs back to back but lets
  // the other timers, due meanwhile, have their turn, as in browsers.
  let until = 0, advanced = 0;
  g.__pendingTimers = () => timers.length;
  g.__runTimers = function (ms) {
    if (g.__refreshNames) g.__refreshNames();
    if (ms > 0) { const more = Math.max(0, ms - advanced); advanced = 0; until = Math.max(until, now) + more; }
    else if (until < now) until = now;
    let n = 0;
    const began = Date.now();
    // (10 callbacks at most, and 100 ms: the tree is held meanwhile)
    while (n < 10 && (n === 0 || Date.now() - began < 100)) {
      timers.sort((a, b) => a.at - b.at || a.id - b.id);
      const t = timers[0];
      if (!t || t.at > until) break;
      now = Math.max(now, t.at);
      if (t.every) t.at = now + t.every; else timers.shift();
      const t0 = Date.now();
      try { typeof t.f === "function" ? t.f(...t.a) : (0, realEval)(String(t.f)); }
      catch (e) { console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
      // (each callback a task: the microtask checkpoint after it, before
      // the next one, as HTML's event loop has it)
      if (typeof g.__microtaskCheckpoint === "function") g.__microtaskCheckpoint();
      const spent = Date.now() - t0;
      if (spent > 0) {
        now += spent; advanced += spent;
        if (until < now) until = now;
        if (t.every) t.at = now + t.every;
      }
      n++;
    }
    const due = timers.filter(t => t.at <= until).length;
    if (due === 0) now = Math.max(now, until);
    return due + " " + timers.length;
  };

  // ---- the network: fetch, XMLHttpRequest (the browser's, through __dom) ----
  // Headers (the Fetch Standard): a header list (names compared in lower
  // case, values combined with ", "), a guard (none, request,
  // request-no-cors, response, immutable); names and values validated;
  // iterated sorted, set-cookie's each on its own
  const tokenRe = /^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/;
  // WebIDL's ByteString: code points 0-255 only
  const byteString = (v, what) => {
    v = String(v);
    if (/[^\u0000-\u00ff]/.test(v)) throw new TypeError(what + ": not a ByteString (a character above U+00FF)");
    return v;
  };
  const httpTrim = v => String(v).replace(/^[\t\n\r ]+|[\t\n\r ]+$/g, "");
  const forbiddenRequest = new Set(["accept-charset", "accept-encoding", "access-control-request-headers",
    "access-control-request-method", "connection", "content-length", "cookie", "cookie2", "date", "dnt", "expect", "host",
    "keep-alive", "origin", "referer", "set-cookie", "te", "trailer", "transfer-encoding", "upgrade", "via"]);
  const forbiddenRequestHeader = (n, v) => {
    n = n.toLowerCase();
    if (forbiddenRequest.has(n) || n.startsWith("proxy-") || n.startsWith("sec-")) return true;
    if (["x-http-method", "x-http-method-override", "x-method-override"].includes(n))
      return String(v).split(",").some(m => ["connect", "trace", "track"].includes(httpTrim(m).toLowerCase()));
    return false;
  };
  const corsSafelisted = (n, v) => {
    n = n.toLowerCase();
    if (v.length > 128) return false;
    if (n === "accept" || n === "accept-language" || n === "content-language") return true;
    if (n === "content-type") { const m = v.split(";")[0].trim().toLowerCase(); return ["application/x-www-form-urlencoded", "multipart/form-data", "text/plain"].includes(m); }
    return false;
  };
  class Headers {
    constructor(init) { this.__list = []; this.__guard = "none"; this.__fill(init); }
    __fill(init) {
      if (init === undefined || init === null) return;
      if (typeof init !== "object" && typeof init !== "function") throw new TypeError("Headers: not a sequence or a record");
      if (init instanceof Headers) { for (const [k, v] of init.__list) this.append(k, v); return; }
      if (typeof init[Symbol.iterator] === "function") {
        for (const pair of init) {
          const p = Array.from(pair);
          if (p.length !== 2) throw new TypeError("Headers: a pair must have two items");
          this.append(p[0], p[1]);
        }
      } else for (const k of Reflect.ownKeys(init)) {
        if (typeof k !== "string") continue;
        const d = Reflect.getOwnPropertyDescriptor(init, k);
        if (d && d.enumerable) this.append(k, init[k]);
      }
    }
    __check(n, v) {
      if (!tokenRe.test(n)) throw new TypeError("Headers: '" + n + "' is not a header name");
      if (v !== undefined && /[\0\r\n]/.test(v)) throw new TypeError("Headers: a value with NUL, CR or LF");
      if (this.__guard === "immutable") throw new TypeError("Headers: these headers are immutable");
    }
    __skip(n, v) {
      if (this.__guard === "request" && forbiddenRequestHeader(n, v)) return true;
      if (this.__guard === "request-no-cors" && !corsSafelisted(n, v)) return true;
      if (this.__guard === "response" && ["set-cookie", "set-cookie2"].includes(n.toLowerCase())) return true;
      return false;
    }
    append(n, v) {
      n = byteString(n, "Headers"); v = httpTrim(byteString(v, "Headers"));
      this.__check(n, v);
      if (this.__skip(n, v)) return;
      // (its name as given: the list keeps it; compared ignoring case)
      this.__list.push([n, v]);
    }
    delete(n) {
      n = String(n); this.__check(n);
      if (this.__skip(n, "")) return;
      const l = n.toLowerCase();
      this.__list = this.__list.filter(([k]) => k.toLowerCase() !== l);
    }
    get(n) {
      n = String(n);
      if (!tokenRe.test(n)) throw new TypeError("Headers: '" + n + "' is not a header name");
      const l = n.toLowerCase(), vs = this.__list.filter(([k]) => k.toLowerCase() === l).map(([, v]) => v);
      return vs.length ? vs.join(", ") : null;
    }
    getSetCookie() { return this.__list.filter(([k]) => k.toLowerCase() === "set-cookie").map(([, v]) => v); }
    has(n) {
      n = String(n);
      if (!tokenRe.test(n)) throw new TypeError("Headers: '" + n + "' is not a header name");
      const l = n.toLowerCase(); return this.__list.some(([k]) => k.toLowerCase() === l);
    }
    set(n, v) {
      n = byteString(n, "Headers"); v = httpTrim(byteString(v, "Headers"));
      this.__check(n, v);
      if (this.__skip(n, v)) return;
      const l = n.toLowerCase(), i = this.__list.findIndex(([k]) => k.toLowerCase() === l);
      if (i < 0) this.__list.push([n, v]);
      else { this.__list[i][1] = v; this.__list = this.__list.filter(([k], j) => j <= i || k.toLowerCase() !== l); }
    }
    // the sorted and combined list (set-cookie's apart)
    __sorted() {
      const names = [...new Set(this.__list.map(([k]) => k.toLowerCase()))].sort(), out = [];
      for (const n of names) {
        if (n === "set-cookie") for (const v of this.getSetCookie()) out.push([n, v]);
        else out.push([n, this.get(n)]);
      }
      return out;
    }
    forEach(f, thisArg) { for (const [k, v] of this.__sorted()) f.call(thisArg, v, k, this); }
    *entries() { yield* this.__sorted(); }
    *keys() { for (const [k] of this.__sorted()) yield k; }
    *values() { for (const [, v] of this.__sorted()) yield v; }
    [Symbol.iterator]() { return this.entries(); }
  }
  // headers of a guard: its rules for what init holds (immutable: set after)
  const guarded = (init, guard) => {
    const h = new Headers();
    if (guard !== "immutable") h.__guard = guard;
    h.__fill(init);
    h.__guard = guard;
    return h;
  };
  // URLSearchParams: the URL Standard's (url.js)
  const URLSearchParams = g.URLSearchParams;
  // FormData (the XHR Standard): an entry list, its values strings or
  // Files; from a form, the HTML Standard's "constructing the entry list"
  // ---- forms' submission (the HTML Standard's 4.10.21): the entry list,
  // its encodings, the submission algorithm; activation behavior ----
  const isSubmitButton = el => isNodeObject(el) && el.nodeType === 1 && el.namespaceURI === XHTML_NS
    && ((el.localName === "button" && el.type === "submit") || (el.localName === "input" && (el.type === "submit" || el.type === "image")));
  const isButton = el => el.localName === "button" || (el.localName === "input" && ["submit", "reset", "button", "image"].includes(el.type));
  function dirOf(el) {
    for (let n = el; n && n.nodeType === 1; n = n.parentNode) {
      const d = (n.getAttribute("dir") || "").toLowerCase();
      if (d === "rtl" || d === "ltr") return d;
    }
    return "ltr";
  }
  function constructEntryList(form, submitter) {
    if (form.__constructing) return null;
    form.__constructing = true;
    try {
      const list = [];
      for (const el of nodesOf(D("formSubmittable", form.__h))) {
        if (el.closest("datalist") || el.matches(":disabled")) continue;
        const ln = el.localName, t = ln === "input" ? el.type : ln;
        const face = !!(el.__ceDef && el.__ceDef.formAssociated);
        if (!face && isButton(el) && el !== submitter) continue;
        if ((t === "checkbox" || t === "radio") && !el.checked) continue;
        const name = el.getAttribute("name");
        if (t === "image") {
          const p = name ? name + "." : "", c = el.__coords || [0, 0];
          list.push([p + "x", String(c[0])], [p + "y", String(c[1])]);
          continue;
        }
        if (face) {
          // its form value (a FormData's entries, or one value under its name)
          const v = el.__internals && el.__internals.__value;
          if (v instanceof FormData) for (const [k, x] of v) list.push([k, x]);
          else if (v !== undefined && v !== null && name) list.push([name, v instanceof File ? v : String(v)]);
          continue;
        }
        if (name === null || name === "") continue;
        if (ln === "select") { for (const o of [...el.options]) if (o.selected && !o.disabled) list.push([name, o.value]); }
        else if (t === "checkbox" || t === "radio") list.push([name, el.hasAttribute("value") ? el.getAttribute("value") : "on"]);
        else if (t === "file") {
          const fs = el.files;
          if (!fs || !fs.length) list.push([name, new File([], "", { type: "application/octet-stream" })]);
          else for (const f of fs) list.push([name, f]);
        }
        else if (t === "hidden" && name.toLowerCase() === "_charset_") list.push([name, "UTF-8"]);
        else list.push([name, String(el.value)]);
        const dn = el.getAttribute("dirname");
        if (dn && (ln === "textarea" || ["text", "search", "tel", "url", "email", "password", "submit", "reset", "button", "hidden"].includes(t)))
          list.push([dn, dirOf(el)]);
      }
      const fd = new FormData();
      fd.__list = list;
      form.dispatchEvent(new FormDataEvent("formdata", { bubbles: true, formData: fd }));
      return fd.__list.slice();
    } finally { form.__constructing = false; }
  }
  // newlines made CRLF; a file: its name (urlencoded, text/plain)
  const crlfOf = s => String(s).replace(/\r\n|\r|\n/g, "\r\n");
  const pairsOf = list => list.map(([n, v]) => [crlfOf(n), v instanceof File ? v.name : crlfOf(v)]);
  // interactive validation: an invalid event at each invalid control
  function validates(form) {
    let ok = true;
    for (const c of nodesOf(D("formSubmittable", form.__h)))
      if (typeof c.checkValidity === "function" && !c.checkValidity()) ok = false;
    return ok;
  }
  // the form submission algorithm (form, submitter: a submit button or the
  // form itself; from submit(): no events, no validation)
  function submitForm(form, submitter, fromSubmitMethod) {
    if (!form.isConnected || form.__constructing) return;
    // (a sandboxed document without allow-forms: none, before its events)
    if (sandboxed("forms")) return;
    if (!fromSubmitMethod) {
      if (form.__firing) return;
      form.__firing = true;
      try {
        const noValidate = (submitter !== form && submitter.hasAttribute("formnovalidate")) || form.hasAttribute("novalidate");
        if (!noValidate && !validates(form)) return;
        const go = form.dispatchEvent(new SubmitEvent("submit", { bubbles: true, cancelable: true, submitter: submitter === form ? null : submitter }));
        if (!go) return;
      } finally { form.__firing = false; }
      if (!form.isConnected) return;
    }
    const list = constructEntryList(form, submitter);
    if (list === null || !form.isConnected) return;
    const own = k => submitter !== form && isSubmitButton(submitter) && submitter.hasAttribute("form" + k)
      ? submitter.getAttribute("form" + k) : form.getAttribute(k);
    let method = (own("method") || "").toLowerCase();
    if (!["get", "post", "dialog"].includes(method)) method = "get";
    if (method === "dialog") {
      const d = form.closest("dialog");
      if (!d) return;
      let result;
      if (submitter !== form && submitter.localName === "input" && submitter.type === "image") result = (submitter.__coords || [0, 0]).join(",");
      else if (submitter !== form && submitter.hasAttribute("value")) result = submitter.value;
      if (typeof d.close === "function") d.close(result);
      return;
    }
    let action = own("action");
    const doc = form.ownerDocument;
    if (action === null || action === "") action = doc.URL;
    let u;
    try { u = new URL(action, doc.baseURI); } catch (e) { return; }
    let enctype = (own("enctype") || "").toLowerCase();
    if (!["application/x-www-form-urlencoded", "multipart/form-data", "text/plain"].includes(enctype)) enctype = "application/x-www-form-urlencoded";
    const scheme = u.protocol.slice(0, -1);
    let url = u.href, body = "", ctype = "";
    const mutateAction = () => {
      const frag = u.hash;
      u.hash = ""; u.search = "";
      url = u.href + "?" + new URLSearchParams(pairsOf(list)).toString() + frag;
    };
    if (scheme === "http" || scheme === "https") {
      if (method === "get") mutateAction();
      else if (enctype === "multipart/form-data") {
        const fd = new FormData(); fd.__list = list;
        const m = multipart(fd);
        body = wireOf(m.bytes); ctype = m.type;
      } else if (enctype === "text/plain") {
        body = wireOf(utf8Of(pairsOf(list).map(([n, v]) => n + "=" + v + "\r\n").join(""))); ctype = "text/plain";
      } else {
        body = wireOf(utf8Of(new URLSearchParams(pairsOf(list)).toString())); ctype = "application/x-www-form-urlencoded";
      }
    } else if (scheme === "data") { if (method === "get") mutateAction(); }
    else if (scheme === "javascript") { g.setTimeout(() => { g.location.href = url; }, 0); return; }
    else if (scheme !== "file" && scheme !== "about") return;
    const send = () => D("submitNav", form.__h, submitter === form ? "" : submitter.__h, method, url, ctype, body);
    // (this document's own browsing context: navigate fired at its
    // navigation first, a POST's entries its formData; another's: sent)
    const target = (own("target") || (doc.querySelector("base[target]") || { getAttribute: () => "" }).getAttribute("target") || "").trim().toLowerCase();
    if ((target === "" || target === "_self") && typeof g.__navigateForm === "function" && doc === g.document) {
      let fd = null;
      if (method === "post") { fd = new FormData(); fd.__list = list; }
      g.__navigateForm(new URL(url), fd, !fromSubmitMethod, submitter === form ? null : submitter, send);
    } else send();
  }
  // the window's: a submit button the user activated; Enter in a field
  g.__submitFrom = function (h) {
    const b = one(D("node", h));
    const f = b && b.form;
    if (f && !b.matches(":disabled")) submitForm(f, b, false);
  };
  g.__implicitSubmit = function (h) {
    const field = one(D("node", h)), f = field && field.form;
    if (!f) return;
    // its default button (the first submit button), clicked; none: the form
    // itself, unless more than one field blocks implicit submission
    const def = nodesOf(D("formSubmittable", f.__h)).find(isSubmitButton);
    if (def) { if (!def.matches(":disabled")) def.click(); return; }
    const blocking = nodesOf(D("formSubmittable", f.__h)).filter(e => e.localName === "input"
      && ["text", "search", "url", "tel", "email", "password", "date", "month", "week", "time", "datetime-local", "number"].includes(e.type));
    if (blocking.length <= 1) submitForm(f, f, false);
  };
  // the DOM Standard's activation behavior (a script's clicks; the user's
  // the window does): the activation target, its legacy pre-activation
  // (a check box's change, undone if the click is canceled), its activation
  function hasActivation(el) {
    if (el.nodeType !== 1 || el.namespaceURI !== XHTML_NS) return false;
    switch (el.localName) {
      case "a": case "area": return el.hasAttribute("href");
      case "button": case "label": return true;
      case "input": return ["checkbox", "radio", "submit", "image", "reset", "button"].includes(el.type);
      case "summary": { const d = el.parentNode; return !!d && d.localName === "details" && d.querySelector(":scope > summary") === el; }
    }
    return false;
  }
  function preActivate(el) {
    if (el.localName !== "input") return null;
    if (el.type === "checkbox") { const s = { checked: el.checked, ind: el.indeterminate }; el.checked = !s.checked; el.indeterminate = false; return s; }
    if (el.type === "radio") {
      const name = el.name, root = el.form || el.getRootNode();
      const group = name === "" ? [el] : [...(root.querySelectorAll ? root.querySelectorAll("input") : [])]
        .filter(r => r.type === "radio" && r.name === name && r.form === el.form);
      const s = { prev: group.find(r => r.checked) || null, was: el.checked };
      el.checked = true;
      return s;
    }
    return null;
  }
  function canceledActivation(el, s) {
    if (!s) return;
    if (el.type === "checkbox") { el.checked = s.checked; el.indeterminate = s.ind; }
    else if (el.type === "radio") { if (s.prev) s.prev.checked = true; else el.checked = false; }
  }
  const interactive = n => n.nodeType === 1 && (["button", "details", "embed", "iframe", "label", "select", "textarea"].includes(n.localName)
    || (n.localName === "a" && n.hasAttribute("href")) || (n.localName === "input" && n.type !== "hidden")
    || ((n.localName === "audio" || n.localName === "video") && n.hasAttribute("controls")) || (n.localName === "img" && n.hasAttribute("usemap")));
  function downloadHyperlink(href, name) {
    let u;
    try { u = new URL(href); } catch (e) { return false; }
    if (u.protocol === "blob:") {
      const b = blobs.get(u.href.split("#")[0]);
      if (!b) return false;
      D("saveDownload", u.href, name || "", wireOf(b.__bytes));
      return true;
    }
    if (u.protocol === "data:" || u.origin === g.location.origin) { D("download", u.href, name || ""); return true; }
    return false;
  }
  g.__downloadHyperlink = (href, name) => downloadHyperlink(href, name);
  function activate(el, ev, s) {
    const ln = el.localName;
    if (ln === "input") {
      if (el.type === "checkbox" || (el.type === "radio" && s && !s.was)) {
        if (!el.isConnected) return;
        el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
        el.dispatchEvent(new Event("change", { bubbles: true }));
      } else if ((el.type === "submit" || el.type === "image") && !el.matches(":disabled")) { const f = el.form; if (f && el.isConnected) submitForm(f, el, false); }
      else if (el.type === "reset" && !el.matches(":disabled")) { const f = el.form; if (f && el.isConnected) f.reset(); }
      if (el.type === "button") popoverTargetActivation(el);
    } else if (ln === "button") {
      if (el.matches(":disabled")) return;
      const f = el.form;
      if (f && el.isConnected) { if (el.type === "submit") submitForm(f, el, false); else if (el.type === "reset") f.reset(); }
      popoverTargetActivation(el);
    } else if (ln === "label") {
      const c = el.control;
      if (!c) return;
      for (let n = ev.__target; n && n !== el; n = n.parentNode) if (n === c || interactive(n)) return;
      c.click();
    } else if (ln === "a" || ln === "area") {
      const href = el.href, target = el.getAttribute("target") || "";
      if (!href) return;
      // a download attribute: the hyperlink downloaded (same origin, blob:
      // and data: URLs; another origin's: followed)
      if (el.hasAttribute("download") && downloadHyperlink(href, el.getAttribute("download"))) return;
      if (target === "_blank" || (target && target !== "_self" && target !== "_parent" && target !== "_top")) g.open(href, target);
      else if ((target === "" || target === "_self") && typeof g.__navigateLink === "function" && el.ownerDocument === g.document) g.__navigateLink(href, el, ev.isTrusted);
      else g.location.href = href;
    } else if (ln === "summary") { const d = el.parentNode; d.open = !d.open; }
  }
  class FormData {
    // with a form: its entry list (the HTML Standard's), as submitted by
    // [submitter]
    constructor(form, submitter) {
      this.__list = [];
      if (form === undefined) return;
      if (!isNodeObject(form) || form.localName !== "form" || form.namespaceURI !== XHTML_NS) throw new TypeError("FormData: not a form");
      if (submitter !== undefined && submitter !== null) {
        if (!isSubmitButton(submitter)) throw new TypeError("FormData: the submitter is not a submit button");
        if (submitter.form !== form) throw new g.DOMException("FormData: the submitter is not this form's", "NotFoundError");
      }
      const l = constructEntryList(form, submitter === undefined ? null : submitter);
      if (l === null) throw new g.DOMException("FormData: the form's entry list is being built", "InvalidStateError");
      this.__list = l;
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
  // bodies as bytes: UTF-8 for text; the wire a string of code points 0-255
  const utf8Of = s => new TextEncoder().encode(String(s));
  function joinBytes(parts) {
    const n = parts.reduce((a, c) => a + c.length, 0), all = new Uint8Array(n);
    let at = 0;
    for (const c of parts) { all.set(c, at); at += c.length; }
    return all;
  }
  const wireOf = bytes => { let s = ""; for (let i = 0; i < bytes.length; i += 8192) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192)); return s; };
  const bytesOfWire = s => { const b = new Uint8Array(s.length); for (let i = 0; i < s.length; i++) b[i] = s.charCodeAt(i); return b; };
  // the HTML Standard's multipart/form-data encoding (strings' newlines
  // made CRLF; names' and filenames' quotes and newlines escaped); files'
  // bytes as they are
  function multipart(fd) {
    const rnd = new Uint8Array(16); g.crypto.getRandomValues(rnd);
    const boundary = "----AriadneFormBoundary" + Array.from(rnd, b => (b & 15).toString(16)).join("");
    const esc = s => s.replace(/\n/g, "%0A").replace(/\r/g, "%0D").replace(/"/g, "%22");
    const crlf = s => s.replace(/\r\n|\r|\n/g, "\r\n");
    const parts = [];
    for (const [name, v] of fd.__list) {
      let head = "--" + boundary + "\r\nContent-Disposition: form-data; name=\"" + esc(crlf(name)) + "\"";
      if (v instanceof File) {
        head += "; filename=\"" + esc(v.name) + "\"\r\nContent-Type: " + (v.type || "application/octet-stream") + "\r\n\r\n";
        parts.push(utf8Of(head), v.__bytes, utf8Of("\r\n"));
      } else parts.push(utf8Of(head + "\r\n\r\n" + crlf(v) + "\r\n"));
    }
    parts.push(utf8Of("--" + boundary + "--\r\n"));
    return { bytes: joinBytes(parts), type: "multipart/form-data; boundary=" + boundary };
  }
  // the Fetch Standard's "extract a body": its bytes, its content type
  function extractBody(o) {
    if (o === undefined || o === null) return null;
    if (o instanceof URLSearchParams) return { bytes: utf8Of(o.toString()), type: "application/x-www-form-urlencoded;charset=UTF-8" };
    if (o instanceof FormData) return multipart(o);
    if (o instanceof Blob) return { bytes: o.__bytes, type: o.type || null };
    if (o instanceof ArrayBuffer) return { bytes: new Uint8Array(o.slice(0)), type: null };
    if (ArrayBuffer.isView(o)) return { bytes: new Uint8Array(o.buffer.slice(o.byteOffset, o.byteOffset + o.byteLength)), type: null };
    return { bytes: utf8Of(o), type: "text/plain;charset=UTF-8" };
  }
  // the content type a body gives, if the author set none
  function withType(headers, b) {
    const h = headers instanceof Headers ? headers : new Headers(headers);
    if (b && b.type !== null && !h.has("content-type")) h.append("content-type", b.type);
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
  // TextDecoder (the Encoding Standard): every encoding of the Standard,
  // decoded by Ariadne's decoders (Encoding), a stream's state kept
  // between chunks; fatal: an error a TypeError; the byte order mark
  // dropped unless ignoreBOM
  class TextDecoder {
    constructor(label = "utf-8", options = {}) {
      options = options || {};
      const r = D("decoderNew", String(label), options.fatal ? "1" : "", options.ignoreBOM ? "1" : "");
      if (!r.length) throw new RangeError("TextDecoder: '" + label + "' is not an encoding");
      this.__id = r[0]; this.__enc = r[1]; this.__fatal = !!options.fatal; this.__ignoreBOM = !!options.ignoreBOM;
    }
    get encoding() { return this.__enc; }
    get fatal() { return this.__fatal; }
    get ignoreBOM() { return this.__ignoreBOM; }
    decode(input, options) {
      let bytes = "";
      if (input !== undefined && input !== null) {
        const b = input instanceof ArrayBuffer || (typeof SharedArrayBuffer !== "undefined" && input instanceof SharedArrayBuffer)
          ? new Uint8Array(input)
          : ArrayBuffer.isView(input) ? new Uint8Array(input.buffer, input.byteOffset, input.byteLength) : null;
        if (!b) throw new TypeError("TextDecoder.decode: not a buffer");
        for (let i = 0; i < b.length; i += 8192) bytes += String.fromCharCode.apply(null, b.subarray(i, i + 8192));
      }
      try { return D("decode", this.__id, bytes, options && options.stream ? "1" : "")[0]; }
      catch (e) { throw new TypeError(String(e && e.message || "TextDecoder: invalid data").replace(/^TypeError: /, "")); }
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
    // DateTimeFormat, NumberFormat and Collator: called without new too
    // (ECMA-402), as functions with their classes' prototypes
    const callable = C => {
      const F = { [C.name]: function (...a) { return new C(...a); } }[C.name];
      F.prototype = C.prototype;
      Object.defineProperty(C.prototype, "constructor", { value: F, writable: true, configurable: true });
      for (const k of Object.getOwnPropertyNames(C)) if (!["length", "name", "prototype"].includes(k)) Object.defineProperty(F, k, Object.getOwnPropertyDescriptor(C, k));
      return F;
    };
    g.Intl = { DateTimeFormat: callable(DateTimeFormat), NumberFormat: callable(NumberFormat), PluralRules, Collator: callable(Collator),
               RelativeTimeFormat, ListFormat,
               getCanonicalLocales: l => [].concat(l || []).map(String),
               supportedValuesOf: k => k === "timeZone" ? ["UTC"] : k === "calendar" ? ["gregory"] : [] };
  })();
  // Intl.Segmenter (ECMA-402 §18): text split into graphemes (extended
  // grapheme clusters: marks, emoji modifiers and ZWJ sequences, flags,
  // CRLF), words (letters, marks, digits and _ in runs, joined by ' or .
  // inside: "It's", "3.14"; the others one by one, isWordLike false) or
  // sentences (to a terminal mark and its closing quotes and spaces); one
  // set of rules, every locale's (GitHub's text effects ask for it)
  if (g.Intl && !g.Intl.Segmenter) {
    const rules = {
      grapheme: () => /\r\n|\p{Regional_Indicator}{2}|[\s\S](?:[\p{M}\uFE0E\uFE0F\u{1F3FB}-\u{1F3FF}]|\u200D[\s\S][\p{M}\uFE0F\u{1F3FB}-\u{1F3FF}]*)*/gu,
      word: () => /[\p{L}\p{M}\p{N}_]+(?:['’.][\p{L}\p{M}\p{N}_]+)*|\r\n|\s|[\s\S]/gu,
      sentence: () => /[^.!?。！？]*(?:[.!?。！？]+["'”’)\]]*\s*|$)/gu,
    };
    const wordLike = /[\p{L}\p{N}]/u;
    const segmentsOf = (gran, input) => {
      const out = [];
      for (const m of input.matchAll(rules[gran]())) {
        if (m[0] === "") continue;
        const d = { segment: m[0], index: m.index, input };
        if (gran === "word") d.isWordLike = wordLike.test(m[0]);
        out.push(d);
      }
      return out;
    };
    class Segments {
      constructor(gran, input) { Object.defineProperty(this, "__all", { value: segmentsOf(gran, input) }); }
      containing(index) {
        let i = index === undefined ? 0 : Math.trunc(Number(index));
        if (Number.isNaN(i)) i = 0;
        return this.__all.find(d => i >= d.index && i < d.index + d.segment.length);
      }
      [Symbol.iterator]() { return this.__all[Symbol.iterator](); }
    }
    class Segmenter {
      constructor(locales, options) {
        const o = options === undefined ? {} : Object(options);
        const gran = o.granularity === undefined ? "grapheme" : String(o.granularity);
        if (!(gran in rules)) throw new RangeError("Intl.Segmenter: granularity " + gran);
        const ls = [].concat(locales === undefined ? [] : locales).map(String);
        Object.defineProperty(this, "__opts", { value: { locale: ls[0] || "en-US", granularity: gran } });
      }
      segment(input) { return new Segments(this.__opts.granularity, String(input)); }
      resolvedOptions() { return { ...this.__opts }; }
      static supportedLocalesOf(l) { return [].concat(l === undefined ? [] : l).map(String); }
    }
    Object.defineProperty(Segmenter.prototype, Symbol.toStringTag, { value: "Intl.Segmenter", configurable: true });
    g.Intl.Segmenter = Segmenter;
  }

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

  // ---- atob, btoa (the HTML Standard's: forgiving-base64) ----
  const b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  function base64Of(bytes) {
    let out = "";
    for (let i = 0; i < bytes.length; i += 3) {
      const a = bytes[i], b = bytes[i + 1], c = bytes[i + 2];
      out += b64[a >> 2] + b64[((a & 3) << 4) | ((b || 0) >> 4)]
        + (i + 1 < bytes.length ? b64[((b & 15) << 2) | ((c || 0) >> 6)] : "=")
        + (i + 2 < bytes.length ? b64[c & 63] : "=");
    }
    return out;
  }
  g.btoa = function btoa(data) {
    if (arguments.length < 1) throw new TypeError("btoa: 1 argument required");
    data = String(data);
    const bytes = new Uint8Array(data.length);
    for (let i = 0; i < data.length; i++) {
      const c = data.charCodeAt(i);
      if (c > 255) throw new g.DOMException("btoa: the string has a character outside Latin-1", "InvalidCharacterError");
      bytes[i] = c;
    }
    return base64Of(bytes);
  };
  g.atob = function atob(data) {
    if (arguments.length < 1) throw new TypeError("atob: 1 argument required");
    // ASCII whitespace removed; a length of 4n with one or two "=" at the end
    let s = String(data).replace(/[\t\n\f\r ]/g, "");
    if (s.length % 4 === 0) s = s.replace(/==?$/, "");
    if (s.length % 4 === 1 || /[^A-Za-z0-9+\/]/.test(s))
      throw new g.DOMException("atob: not base64", "InvalidCharacterError");
    let out = "", buf = 0, bits = 0;
    for (const ch of s) {
      buf = (buf << 6) | b64.indexOf(ch); bits += 6;
      if (bits >= 8) { bits -= 8; out += String.fromCharCode((buf >> bits) & 255); }
    }
    return out;
  };

  // ---- FileReader (the File API): a blob read as an ArrayBuffer, a
  // binary string, text (an encoding, else the BOM's, else UTF-8) or a
  // data: URL; its events (loadstart, progress, load, loadend; abort,
  // error) each in a task ----
  class FileReader extends EventTarget {
    constructor() { super(); this.__state = 0; this.__result = null; this.__error = null; this.__gen = 0; }
    get readyState() { return this.__state; }
    get result() { return this.__result; }
    get error() { return this.__error; }
    __read(blob, kind, encoding) {
      if (!(blob instanceof Blob)) throw new TypeError("FileReader: not a Blob");
      if (this.__state === 1) throw new g.DOMException("FileReader: a read is under way", "InvalidStateError");
      this.__state = 1; this.__result = null; this.__error = null;
      const gen = ++this.__gen, bytes = blob.__bytes.slice(), type = blob.type;
      const ev = (t, loaded) => this.dispatchEvent(new ProgressEvent(t, { lengthComputable: true, loaded, total: bytes.length }));
      g.setTimeout(() => {
        if (gen !== this.__gen) return;
        ev("loadstart", 0);
        g.setTimeout(() => {
          if (gen !== this.__gen) return;
          if (bytes.length) ev("progress", bytes.length);
          if (gen !== this.__gen) return;
          let r;
          if (kind === "buffer") r = bytes.slice().buffer;
          else if (kind === "binary") { r = ""; for (let i = 0; i < bytes.length; i += 8192) r += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192)); }
          else if (kind === "url") r = "data:" + (type || "application/octet-stream") + ";base64," + base64Of(bytes);
          else {
            let label = encoding;
            if (bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) label = "utf-8";
            else if (bytes[0] === 0xfe && bytes[1] === 0xff) label = "utf-16be";
            else if (bytes[0] === 0xff && bytes[1] === 0xfe) label = "utf-16le";
            let d;
            try { d = new TextDecoder(label || undefined); } catch (e) { d = null; }
            if (!d) { const m = /charset=([^;]+)/i.exec(type || ""); try { d = new TextDecoder(m ? m[1].trim() : "utf-8"); } catch (e) { d = new TextDecoder(); } }
            r = d.decode(bytes);
          }
          this.__state = 2; this.__result = r;
          ev("load", bytes.length);
          if (this.__state !== 1) ev("loadend", bytes.length);
        }, 0);
      }, 0);
    }
    readAsArrayBuffer(blob) { this.__read(blob, "buffer"); }
    readAsBinaryString(blob) { this.__read(blob, "binary"); }
    readAsText(blob, encoding) { this.__read(blob, "text", encoding === undefined ? undefined : String(encoding)); }
    readAsDataURL(blob) { this.__read(blob, "url"); }
    abort() {
      if (this.__state === 0 || this.__state === 2) { this.__result = null; return; }
      this.__state = 2; this.__result = null; this.__gen++;
      this.dispatchEvent(new ProgressEvent("abort"));
      if (this.__state !== 1) this.dispatchEvent(new ProgressEvent("loadend"));
    }
  }
  for (const [k, v] of [["EMPTY", 0], ["LOADING", 1], ["DONE", 2]]) {
    Object.defineProperty(FileReader, k, { value: v, enumerable: true });
    Object.defineProperty(FileReader.prototype, k, { value: v, enumerable: true });
  }
  for (const h of ["loadstart", "progress", "load", "abort", "error", "loadend"])
    Object.defineProperty(FileReader.prototype, "on" + h, { configurable: true, enumerable: true,
      get() { return (this.__on && this.__on[h]) || null; },
      set(v) { (this.__on || (this.__on = {}))[h] = typeof v === "function" ? v : null; } });
  g.FileReader = FileReader;
  if (g.URL) {
    g.URL.createObjectURL = function (b) {
      if (!(g.Blob && b instanceof g.Blob) && !(g.MediaSource && b instanceof g.MediaSource))
        throw new TypeError("createObjectURL: not a Blob or a MediaSource");
      const u = "blob:" + (g.location && g.location.origin && g.location.origin !== "null" ? g.location.origin : "null")
        + "/" + g.crypto.randomUUID();
      if (g.__mseRegister && g.__mseRegister(u, b)) return u;
      blobs.set(u, b);
      return u;
    };
    g.URL.revokeObjectURL = function (u) { blobs.delete(String(u)); if (g.__mseRevoke) g.__mseRevoke(String(u)); };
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
    if (w) { const { data, ports } = unwrap(json); w.dispatchEvent(messageEvent({ data, ports })); }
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
                     "IntersectionObserver", "IntersectionObserverEntry", "ResizeObserver", "MutationObserver", "Image", "Option",
                     "Audio", "DOMParser"])
      { try { delete g[k]; } catch (e) {} }
    const u = new URL(url);
    const loc = { get href() { return u.href; }, get origin() { return u.origin; }, get protocol() { return u.protocol; },
                  get host() { return u.host; }, get hostname() { return u.hostname; }, get port() { return u.port; },
                  get pathname() { return u.pathname; }, get search() { return u.search; }, get hash() { return u.hash; },
                  toString() { return u.href; } };
    Object.defineProperty(g, "location", { configurable: true, enumerable: true, get() { return loc; } });
    g.self = g;
    g.postMessage = function (data, transfer) { D("postMessage", "parent", envelope(data, transfer), "*"); };
    // (the HTML Standard: the closing flag set, the running script goes on
    // to its end; Ariadne ends the worker after it)
    g.close = function () { if (!g.__closing) { g.__closing = true; D("workerEnd", "self"); } };
    g.importScripts = function (...urls) {
      for (const x of urls) {
        const r = request("GET", new URL(String(x), u.href).href, null, null, "script");
        if (r.status >= 400) throw new g.DOMException("importScripts: " + x + ": " + r.status, "NetworkError");
        (0, realEval)(r.body);
      }
    };
    g.__message = function (json) {
      const { data, ports } = unwrap(json);
      g.dispatchEvent(messageEvent({ data, ports }));
    };
    // (WebIDL: the global's prototype DedicatedWorkerGlobalScope's, then
    // WorkerGlobalScope's, then EventTarget's; neither constructible. A
    // bundle that serves pages, workers and shared workers asks "self
    // instanceof WorkerGlobalScope": CryptPad's store)
    const iface = (name, parent) => {
      const C = { [name]: function () { throw new TypeError("Illegal constructor"); } }[name];
      C.prototype = Object.create(parent.prototype, {
        constructor: { value: C, writable: true, configurable: true },
        [Symbol.toStringTag]: { value: name, configurable: true } });
      Object.setPrototypeOf(C, parent);
      Object.defineProperty(C, "prototype", { writable: false, enumerable: false, configurable: false });
      Object.defineProperty(g, name, { value: C, writable: true, configurable: true, enumerable: false });
      return C;
    };
    const WGS = iface("WorkerGlobalScope", EventTarget);
    const DWGS = iface("DedicatedWorkerGlobalScope", WGS);
    for (const k of ["postMessage", "close"]) {
      Object.defineProperty(DWGS.prototype, k, { value: g[k], writable: true, configurable: true, enumerable: true });
      delete g[k];
    }
    Object.defineProperty(WGS.prototype, "importScripts", { value: g.importScripts, writable: true, configurable: true, enumerable: true });
    delete g.importScripts;
    try { delete g.Window; } catch (e) {}
    Object.setPrototypeOf(g, DWGS.prototype);
    g.__readyState = "complete";
  };

  // crypto (Web Cryptography's): getRandomValues and randomUUID, from
  // the kernel's random numbers (jsd's __random); subtle below
  const intArrays = [Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array,
                     typeof BigInt64Array === "function" ? BigInt64Array : Int8Array,
                     typeof BigUint64Array === "function" ? BigUint64Array : Uint8Array];
  class Crypto {
    getRandomValues(a) {
      if (!(this instanceof Crypto)) throw new TypeError("Illegal invocation");
      if (arguments.length < 1) throw new TypeError("getRandomValues: 1 argument needed");
      if (!ArrayBuffer.isView(a)) throw new TypeError("getRandomValues: an ArrayBufferView is needed");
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
  {
    const cryptoObj = new Crypto();
    Object.defineProperty(g, "Crypto", { value: Crypto, writable: true, configurable: true });
    Object.defineProperty(g, "crypto", { configurable: true, enumerable: true, get: function crypto() { return cryptoObj; } });
    Object.defineProperty(Object.getOwnPropertyDescriptor(g, "crypto").get, "name", { value: "get crypto" });
  }
  // ---- Web Cryptography (Level 2, and its secure curves' X25519):
  // SubtleCrypto and CryptoKey, by the spec's steps; the arithmetic is
  // jsd's (__crypto: mbedTLS). The keys' formats (raw, spki, pkcs8 in
  // DER, jwk) are read and written here ----
  const wcErr = (name, msg) => new g.DOMException(msg, name);
  // a failure of jsd's: its message names the DOMException
  const wcCall = (...a) => {
    try { return __crypto(...a); }
    catch (e) {
      const m = /^(\w+Error): (.*)$/.exec(e && e.message || "");
      throw m ? wcErr(m[1], m[2]) : e;
    }
  };
  const u8 = b => new Uint8Array(b);
  // a BufferSource's bytes, copied (the spec's "a copy of the bytes held")
  const wcBytes = (v, what) => {
    // (a detached buffer's: none, WebIDL's "get a copy of the bytes")
    const buffer = v instanceof ArrayBuffer ? v : ArrayBuffer.isView(v) ? v.buffer : null;
    if (buffer && buffer.detached) return new Uint8Array(0);
    if (v instanceof ArrayBuffer || (typeof SharedArrayBuffer === "function" && v instanceof SharedArrayBuffer)) return new Uint8Array(v.slice(0));
    if (ArrayBuffer.isView(v)) return new Uint8Array(v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength));
    throw new TypeError(what + ": not a BufferSource");
  };
  const usageOrder = ["encrypt", "decrypt", "sign", "verify", "deriveKey", "deriveBits", "wrapKey", "unwrapKey",
                      "encapsulateKey", "encapsulateBits", "decapsulateKey", "decapsulateBits"];
  // WebIDL's [EnforceRange] integers
  const enforce = (v, max, what) => {
    const n = Number(v);
    if (!Number.isFinite(n)) throw new TypeError(what + ": not a finite number");
    const t = Math.trunc(n);
    if (t < 0 || t > max) throw new TypeError(what + ": out of range");
    return t;
  };
  // ---- algorithms: names, and the dictionaries their parameters are ----
  const recognised = {
    encrypt: ["RSA-OAEP", "AES-CTR", "AES-CBC", "AES-GCM"],
    decrypt: ["RSA-OAEP", "AES-CTR", "AES-CBC", "AES-GCM"],
    sign: ["RSASSA-PKCS1-v1_5", "RSA-PSS", "ECDSA", "HMAC", "Ed25519"],
    verify: ["RSASSA-PKCS1-v1_5", "RSA-PSS", "ECDSA", "HMAC", "Ed25519"],
    digest: ["SHA-1", "SHA-256", "SHA-384", "SHA-512"],
    generateKey: ["RSASSA-PKCS1-v1_5", "RSA-PSS", "RSA-OAEP", "ECDSA", "ECDH", "AES-CTR", "AES-CBC", "AES-GCM", "AES-KW", "HMAC", "X25519", "Ed25519"],
    deriveBits: ["ECDH", "HKDF", "PBKDF2", "X25519"],
    importKey: ["RSASSA-PKCS1-v1_5", "RSA-PSS", "RSA-OAEP", "ECDSA", "ECDH", "AES-CTR", "AES-CBC", "AES-GCM", "AES-KW", "HMAC", "HKDF", "PBKDF2", "X25519", "Ed25519"],
    exportKey: ["RSASSA-PKCS1-v1_5", "RSA-PSS", "RSA-OAEP", "ECDSA", "ECDH", "AES-CTR", "AES-CBC", "AES-GCM", "AES-KW", "HMAC", "X25519", "Ed25519"],
    wrapKey: ["AES-KW"], unwrapKey: ["AES-KW"],
    "get key length": ["AES-CTR", "AES-CBC", "AES-GCM", "AES-KW", "HMAC", "HKDF", "PBKDF2"],
  };
  // each parameter: its type (bytes, hash, octet, ulong, ushort, string,
  // bigint, key) and whether it is required
  const rsaGen = { modulusLength: ["ulong", 1], publicExponent: ["bigint", 1], hash: ["hash", 1] };
  const paramsOf = {
    encrypt: { "RSA-OAEP": { label: ["bytes", 0] }, "AES-CTR": { counter: ["bytes", 1], length: ["octet", 1] },
               "AES-CBC": { iv: ["bytes", 1] }, "AES-GCM": { iv: ["bytes", 1], additionalData: ["bytes", 0], tagLength: ["octet", 0] } },
    sign: { "RSA-PSS": { saltLength: ["ulong", 1] }, "ECDSA": { hash: ["hash", 1] } },
    generateKey: { "RSASSA-PKCS1-v1_5": rsaGen, "RSA-PSS": rsaGen, "RSA-OAEP": rsaGen,
                   "ECDSA": { namedCurve: ["string", 1] }, "ECDH": { namedCurve: ["string", 1] },
                   "AES-CTR": { length: ["ushort", 1] }, "AES-CBC": { length: ["ushort", 1] }, "AES-GCM": { length: ["ushort", 1] },
                   "AES-KW": { length: ["ushort", 1] }, "HMAC": { hash: ["hash", 1], length: ["ulong", 0] } },
    deriveBits: { "ECDH": { public: ["key", 1] }, "X25519": { public: ["key", 1] },
                  "HKDF": { hash: ["hash", 1], salt: ["bytes", 1], info: ["bytes", 1] },
                  "PBKDF2": { salt: ["bytes", 1], iterations: ["ulong", 1], hash: ["hash", 1] } },
    importKey: { "RSASSA-PKCS1-v1_5": { hash: ["hash", 1] }, "RSA-PSS": { hash: ["hash", 1] }, "RSA-OAEP": { hash: ["hash", 1] },
                 "ECDSA": { namedCurve: ["string", 1] }, "ECDH": { namedCurve: ["string", 1] },
                 "HMAC": { hash: ["hash", 1], length: ["ulong", 0] } },
    "get key length": { "AES-CTR": { length: ["ushort", 1] }, "AES-CBC": { length: ["ushort", 1] }, "AES-GCM": { length: ["ushort", 1] },
                        "AES-KW": { length: ["ushort", 1] }, "HMAC": { hash: ["hash", 1], length: ["ulong", 0] } },
  };
  paramsOf.decrypt = paramsOf.encrypt; paramsOf.verify = paramsOf.sign;
  // the spec's "normalize an algorithm"
  function normalize(alg, op) {
    if (typeof alg === "string") return normalize({ name: alg }, op);
    if (alg === null || (typeof alg !== "object" && typeof alg !== "function")) throw new TypeError(op + ": an algorithm is an object or a string");
    if (alg.name === undefined) throw new TypeError(op + ": the algorithm has no name");
    const asked = String(alg.name);
    const lower = t => t.replace(/[A-Z]/g, c => String.fromCharCode(c.charCodeAt(0) + 32));
    const name = (recognised[op] || []).find(n => lower(n) === lower(asked));
    if (!name) throw wcErr("NotSupportedError", op + ": " + asked + " is not supported");
    const spec = (paramsOf[op] || {})[name] || {};
    const out = { name };
    // (a dictionary's members in lexicographic order, as WebIDL converts them)
    for (const k of Object.keys(spec).sort()) {
      const [type, required] = spec[k], v = alg[k];
      if (v === undefined) { if (required) throw new TypeError(op + ": " + name + "'s " + k + " is required"); continue; }
      switch (type) {
        case "bytes": out[k] = wcBytes(v, k); break;
        case "hash": out[k] = normalize(v, "digest"); break;
        case "octet": out[k] = enforce(v, 255, k); break;
        case "ushort": out[k] = enforce(v, 65535, k); break;
        case "ulong": out[k] = enforce(v, 4294967295, k); break;
        case "string": out[k] = String(v); break;
        case "bigint": if (!(v instanceof Uint8Array)) throw new TypeError(k + ": a BigInteger is a Uint8Array"); out[k] = new Uint8Array(v); break;
        case "key": if (!(v instanceof CryptoKey)) throw new TypeError(k + ": not a CryptoKey"); out[k] = v; break;
      }
    }
    return out;
  }
  // ---- CryptoKey ----
  const keyMaking = { on: false };
  class CryptoKey {
    constructor() { if (!keyMaking.on) throw new TypeError("Illegal constructor"); }
    get type() { return this.__s.type; }
    get extractable() { return this.__s.extractable; }
    get algorithm() { return this.__s.algoObj; }
    get usages() { return this.__s.usagesObj; }
  }
  const keyAlgObject = a => {
    const o = { name: a.name };
    if (a.length !== undefined) o.length = a.length;
    if (a.hash) o.hash = { name: a.hash.name };
    if (a.namedCurve !== undefined) o.namedCurve = a.namedCurve;
    if (a.modulusLength !== undefined) { o.modulusLength = a.modulusLength; o.publicExponent = new Uint8Array(a.publicExponent); }
    return o;
  };
  // a key: its type, extractable, algorithm (a KeyAlgorithm dictionary's
  // values), usages, and its material (handle)
  function makeKey(type, extractable, alg, usages, handle) {
    keyMaking.on = true;
    let k;
    try { k = new CryptoKey(); } finally { keyMaking.on = false; }
    const ordered = usageOrder.filter(u => usages.includes(u));
    Object.defineProperty(k, "__s", { value: { type, extractable, alg, usages: ordered, handle,
      algoObj: keyAlgObject(alg), usagesObj: ordered.slice() } });
    return k;
  }
  const keyUsagesOf = (usages, what) => {
    if (usages === null || typeof usages !== "object" || typeof usages[Symbol.iterator] !== "function") throw new TypeError(what + ": usages is a sequence");
    return [...usages].map(u => { u = String(u); if (!usageOrder.includes(u)) throw new TypeError(what + ": '" + u + "' is not a KeyUsage"); return u; });
  };
  const checkUsages = (usages, allowed) => {
    for (const u of usages) if (!allowed.includes(u)) throw wcErr("SyntaxError", "the usage " + u + " is not allowed for this key");
  };
  const wantUsage = (key, u) => { if (!key.__s.usages.includes(u)) throw wcErr("InvalidAccessError", "the key's usages do not have " + u); };
  // ---- DER: what the spki and pkcs8 formats are written in ----
  function derRead(b, at = 0, end = b.length) {
    if (at + 2 > end) throw wcErr("DataError", "truncated DER");
    const tag = b[at];
    let len = b[at + 1], p = at + 2;
    if (len & 0x80) {
      const n = len & 0x7f;
      if (n === 0 || n > 4 || p + n > end) throw wcErr("DataError", "a bad DER length");
      len = 0;
      for (let i = 0; i < n; i++) len = len * 256 + b[p + i];
      if (b[p] === 0 || len < 128) throw wcErr("DataError", "a DER length not in its shortest form");
      p += n;
    }
    if (p + len > end) throw wcErr("DataError", "truncated DER");
    return { tag, start: p, end: p + len, next: p + len, bytes: b.subarray(p, p + len) };
  }
  const derKids = (b, el) => { const out = []; for (let p = el.start; p < el.end;) { const k = derRead(b, p, el.end); out.push(k); p = k.next; } return out; };
  const derTLV = (tag, body) => {
    const n = body.length;
    const len = n < 128 ? [n] : n < 256 ? [0x81, n] : n < 65536 ? [0x82, n >> 8, n & 255] : [0x83, n >> 16, (n >> 8) & 255, n & 255];
    const out = new Uint8Array(1 + len.length + n);
    out[0] = tag; out.set(len, 1); out.set(body, 1 + len.length);
    return out;
  };
  const cat = (...parts) => { const n = parts.reduce((s, p) => s + p.length, 0), o = new Uint8Array(n); let i = 0; for (const p of parts) { o.set(p, i); i += p.length; } return o; };
  const derSeq = (...kids) => derTLV(0x30, cat(...kids));
  const derInt = v => { let i = 0; while (i < v.length - 1 && v[i] === 0) i++; v = v.subarray(i); return derTLV(0x02, v.length && v[0] & 0x80 ? cat([0], v) : v.length ? v : new Uint8Array([0])); };
  const derOid = s => {
    const p = s.split(".").map(Number), out = [p[0] * 40 + p[1]];
    for (const n of p.slice(2)) { const b = [n & 127]; for (let v = Math.floor(n / 128); v > 0; v = Math.floor(v / 128)) b.unshift((v & 127) | 128); out.push(...b); }
    return derTLV(0x06, new Uint8Array(out));
  };
  const oidOf = el => {
    if (el.tag !== 0x06) throw wcErr("DataError", "not an OID");
    const b = el.bytes, out = [Math.floor(b[0] / 40), b[0] % 40];
    let v = 0;
    for (let i = 1; i < b.length; i++) { v = v * 128 + (b[i] & 127); if (!(b[i] & 128)) { out.push(v); v = 0; } }
    return out.join(".");
  };
  const intOf = el => { if (el.tag !== 0x02) throw wcErr("DataError", "not an INTEGER"); let b = el.bytes; while (b.length > 1 && b[0] === 0) b = b.subarray(1); return new Uint8Array(b); };
  const OID = { rsa: "1.2.840.113549.1.1.1", ec: "1.2.840.10045.2.1", ecdh: "1.3.132.1.12", x25519: "1.3.101.110", ed25519: "1.3.101.112",
                "P-256": "1.2.840.10045.3.1.7", "P-384": "1.3.132.0.34", "P-521": "1.3.132.0.35" };
  const curveOfOid = o => ["P-256", "P-384", "P-521"].find(c => OID[c] === o);
  const NULL_DER = new Uint8Array([5, 0]);
  // SubjectPublicKeyInfo: [algorithm OID, its parameters element, the key's bytes]
  function readSpki(b) {
    const top = derRead(b);
    if (top.tag !== 0x30 || top.next !== b.length) throw wcErr("DataError", "not a SubjectPublicKeyInfo");
    const [alg, key, ...rest] = derKids(b, top);
    if (!alg || !key || rest.length || alg.tag !== 0x30 || key.tag !== 0x03) throw wcErr("DataError", "not a SubjectPublicKeyInfo");
    const [oid, params] = derKids(b, alg);
    if (key.bytes[0] !== 0) throw wcErr("DataError", "a BIT STRING with unused bits");
    return { oid: oidOf(oid), params, key: key.bytes.subarray(1) };
  }
  function readPkcs8(b) {
    const top = derRead(b);
    if (top.tag !== 0x30 || top.next !== b.length) throw wcErr("DataError", "not a PrivateKeyInfo");
    const [ver, alg, key] = derKids(b, top);
    if (!ver || !alg || !key || ver.tag !== 0x02 || alg.tag !== 0x30 || key.tag !== 0x04) throw wcErr("DataError", "not a PrivateKeyInfo");
    const [oid, params] = derKids(b, alg);
    return { oid: oidOf(oid), params, key: key.bytes };
  }
  const spki = (algDer, key) => derSeq(algDer, derTLV(0x03, cat([0], key)));
  const pkcs8 = (algDer, key) => derSeq(derInt(new Uint8Array([0])), algDer, derTLV(0x04, key));
  // ---- JWK: base64url ----
  const b64u = b => g.btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const unb64u = (s, what) => {
    if (typeof s !== "string" || /[^A-Za-z0-9_-]/.test(s) || s.length % 4 === 1) throw wcErr("DataError", "the JWK's " + what + " is not base64url");
    const t = s.replace(/-/g, "+").replace(/_/g, "/");
    return Uint8Array.from(g.atob(t + "===".slice((t.length + 3) % 4)), c => c.charCodeAt(0));
  };
  // a JsonWebKey dictionary's checks common to every key type
  function jwkCommon(jwk, usages, extractable, use) {
    if (use && usages.length && jwk.use !== undefined && jwk.use !== use) throw wcErr("DataError", "the JWK's use is not " + use);
    if (jwk.key_ops !== undefined) {
      if (!Array.isArray(jwk.key_ops) || new Set(jwk.key_ops).size !== jwk.key_ops.length) throw wcErr("DataError", "the JWK's key_ops");
      for (const u of usages) if (!jwk.key_ops.includes(u)) throw wcErr("DataError", "the JWK's key_ops lack " + u);
    }
    if (jwk.ext === false && extractable) throw wcErr("DataError", "the JWK is not extractable");
  }
  const jwkOf = v => {
    if (v === null || typeof v !== "object" || ArrayBuffer.isView(v) || v instanceof ArrayBuffer) throw new TypeError("importKey: a JsonWebKey is an object");
    const o = {};
    for (const k of ["kty", "use", "key_ops", "alg", "ext", "crv", "x", "y", "d", "n", "e", "p", "q", "dp", "dq", "qi", "oth", "k"])
      if (v[k] !== undefined) o[k] = k === "ext" ? !!v[k] : k === "key_ops" ? [...v[k]].map(String) : k === "oth" ? v[k] : String(v[k]);
    return o;
  };
  // ---- the algorithms ----
  const hashBits = { "SHA-1": 512, "SHA-256": 512, "SHA-384": 1024, "SHA-512": 1024 };   // block sizes
  const hashSize = { "SHA-1": 160, "SHA-256": 256, "SHA-384": 384, "SHA-512": 512 };
  const jwkHashSuffix = { "SHA-1": "1", "SHA-256": "256", "SHA-384": "384", "SHA-512": "512" };
  const isAes = n => /^AES-/.test(n);
  const isRsa = n => n === "RSASSA-PKCS1-v1_5" || n === "RSA-PSS" || n === "RSA-OAEP";
  const isEc = n => n === "ECDSA" || n === "ECDH";
  const aesUsages = n => n === "AES-KW" ? ["wrapKey", "unwrapKey"] : ["encrypt", "decrypt", "wrapKey", "unwrapKey"];
  const aesJwkAlg = (n, bits) => "A" + bits + (n === "AES-KW" ? "KW" : n.slice(4));
  const rsaJwkAlg = (n, h) => n === "RSASSA-PKCS1-v1_5" ? "RS" + jwkHashSuffix[h] : n === "RSA-PSS" ? "PS" + jwkHashSuffix[h]
    : h === "SHA-1" ? "RSA-OAEP" : "RSA-OAEP-" + jwkHashSuffix[h];
  const rsaUsages = n => n === "RSA-OAEP" ? [["encrypt", "wrapKey"], ["decrypt", "unwrapKey"]] : [["verify"], ["sign"]];
  const ecUsages = n => n === "ECDSA" ? [["verify"], ["sign"]] : [[], ["deriveKey", "deriveBits"]];
  const curves = ["P-256", "P-384", "P-521"];
  const bigIntOf = b => { let v = 0; for (const x of b) v = v * 256 + x; return v; };

  function generate(a, extractable, usages) {
    const n = a.name;
    if (isAes(n)) {
      checkUsages(usages, aesUsages(n));
      if (![128, 192, 256].includes(a.length)) throw wcErr("OperationError", "an AES key is 128, 192 or 256 bits");
      return makeKey("secret", extractable, { name: n, length: a.length }, usages, { raw: u8(__random(a.length / 8)) });
    }
    if (n === "HMAC") {
      checkUsages(usages, ["sign", "verify"]);
      let len = a.length;
      if (len === undefined) len = hashBits[a.hash.name];
      else if (len === 0) throw wcErr("OperationError", "an HMAC key of 0 bits");
      const raw = u8(__random(Math.ceil(len / 8)));
      if (len % 8) raw[raw.length - 1] &= 0xff << (8 - len % 8);
      return makeKey("secret", extractable, { name: n, hash: a.hash, length: len }, usages, { raw });
    }
    if (isRsa(n)) {
      const [pubU, privU] = rsaUsages(n);
      checkUsages(usages, pubU.concat(privU));
      const e = bigIntOf(a.publicExponent);
      if (a.publicExponent.length > 4 || (e !== 3 && e !== 65537)) throw wcErr("OperationError", "the public exponent (3 or 65537)");
      if (a.modulusLength < 256 || a.modulusLength > 16384 || a.modulusLength % 8) throw wcErr("OperationError", "the modulus length");
      const [nn, ee, d, p, q, dp, dq, qi] = wcCall("rsa_generate", a.modulusLength, e).map(u8);
      const alg = { name: n, modulusLength: a.modulusLength, publicExponent: a.publicExponent, hash: a.hash };
      const pub = makeKey("public", true, alg, usages.filter(u => pubU.includes(u)), { n: nn, e: ee });
      const priv = makeKey("private", extractable, alg, usages.filter(u => privU.includes(u)), { n: nn, e: ee, d, p, q, dp, dq, qi });
      return { publicKey: pub, privateKey: priv };
    }
    if (n === "Ed25519") {
      checkUsages(usages, ["sign", "verify"]);
      const d = u8(__random(32)), Q = u8(wcCall("ed_public", d)), alg = { name: n };
      return { publicKey: makeKey("public", true, alg, usages.filter(u => u === "verify"), { crv: n, Q }),
               privateKey: makeKey("private", extractable, alg, usages.filter(u => u === "sign"), { crv: n, d, Q }) };
    }
    if (isEc(n) || n === "X25519") {
      const [pubU, privU] = n === "X25519" ? [[], ["deriveKey", "deriveBits"]] : ecUsages(n);
      checkUsages(usages, pubU.concat(privU));
      const crv = n === "X25519" ? "X25519" : a.namedCurve;
      if (n !== "X25519" && !curves.includes(crv)) throw wcErr("NotSupportedError", "the curve " + crv);
      const [d, Q] = wcCall("ec_generate", crv).map(u8);
      const alg = n === "X25519" ? { name: n } : { name: n, namedCurve: crv };
      return { publicKey: makeKey("public", true, alg, usages.filter(u => pubU.includes(u)), { crv, Q }),
               privateKey: makeKey("private", extractable, alg, usages.filter(u => privU.includes(u)), { crv, d, Q }) };
    }
    throw wcErr("NotSupportedError", n);
  }

  function importK(format, data, a, extractable, usages) {
    const n = a.name;
    if (isAes(n) || n === "HMAC") {
      checkUsages(usages, n === "HMAC" ? ["sign", "verify"] : aesUsages(n));
      let raw;
      if (format === "raw") raw = data;
      else if (format === "jwk") {
        if (data.kty !== "oct") throw wcErr("DataError", "the JWK's kty is not oct");
        if (data.k === undefined) throw wcErr("DataError", "the JWK has no k");
        raw = unb64u(data.k, "k");
        if (n === "HMAC") {
          if (data.alg !== undefined && data.alg !== "HS" + jwkHashSuffix[a.hash.name]) throw wcErr("DataError", "the JWK's alg");
        } else if (data.alg !== undefined && data.alg !== aesJwkAlg(n, raw.length * 8)) throw wcErr("DataError", "the JWK's alg");
        jwkCommon(data, usages, extractable, n === "HMAC" ? "sig" : "enc");
      } else throw wcErr("NotSupportedError", "the format " + format + " for " + n);
      if (n === "HMAC") {
        let len = raw.length * 8;
        if (len === 0) throw wcErr("DataError", "an empty HMAC key");
        if (a.length !== undefined) {
          if (a.length > len || a.length <= len - 8) throw wcErr("DataError", "the length does not fit the key's bytes");
          len = a.length;
        }
        return makeKey("secret", extractable, { name: n, hash: a.hash, length: len }, usages, { raw });
      }
      if (![16, 24, 32].includes(raw.length)) throw wcErr("DataError", "an AES key is 128, 192 or 256 bits");
      return makeKey("secret", extractable, { name: n, length: raw.length * 8 }, usages, { raw });
    }
    if (n === "HKDF" || n === "PBKDF2") {
      if (format !== "raw") throw wcErr("NotSupportedError", "the format " + format + " for " + n);
      checkUsages(usages, ["deriveKey", "deriveBits"]);
      if (extractable) throw wcErr("SyntaxError", n + " keys are not extractable");
      return makeKey("secret", false, { name: n }, usages, { raw: data });
    }
    if (isRsa(n)) {
      const [pubU, privU] = rsaUsages(n);
      let h;
      if (format === "spki") {
        checkUsages(usages, pubU);
        const s = readSpki(data);
        if (s.oid !== OID.rsa) throw wcErr("DataError", "not an RSA key");
        const k = derRead(s.key);
        if (k.tag !== 0x30 || k.next !== s.key.length) throw wcErr("DataError", "not an RSAPublicKey");
        const [nn, ee] = derKids(s.key, k);
        h = { n: intOf(nn), e: intOf(ee) };
      } else if (format === "pkcs8") {
        checkUsages(usages, privU);
        const s = readPkcs8(data);
        if (s.oid !== OID.rsa) throw wcErr("DataError", "not an RSA key");
        const k = derRead(s.key);
        if (k.tag !== 0x30 || k.next !== s.key.length) throw wcErr("DataError", "not an RSAPrivateKey");
        const f = derKids(s.key, k).map(intOf);
        if (f.length < 9) throw wcErr("DataError", "not an RSAPrivateKey");
        h = { n: f[1], e: f[2], d: f[3], p: f[4], q: f[5], dp: f[6], dq: f[7], qi: f[8] };
      } else if (format === "jwk") {
        if (data.kty !== "RSA") throw wcErr("DataError", "the JWK's kty is not RSA");
        checkUsages(usages, data.d !== undefined ? privU : pubU);
        jwkCommon(data, usages, extractable, n === "RSA-OAEP" ? "enc" : "sig");
        if (data.alg !== undefined && data.alg !== rsaJwkAlg(n, a.hash.name)) throw wcErr("DataError", "the JWK's alg");
        h = { n: unb64u(data.n, "n"), e: unb64u(data.e, "e") };
        if (data.d !== undefined) {
          if (data.oth !== undefined) throw wcErr("NotSupportedError", "multi-prime RSA keys");
          for (const k of ["d", "p", "q", "dp", "dq", "qi"]) h[k] = unb64u(data[k], k);
        }
      } else throw wcErr("NotSupportedError", "the format " + format + " for " + n);
      const priv = h.d !== undefined;
      const crt = wcCall("rsa_check", h.n, h.e, ...(priv ? [h.d, h.p, h.q] : [])).map(u8);
      if (priv) { h.dp = crt[0]; h.dq = crt[1]; h.qi = crt[2]; }
      let nn = h.n; while (nn.length > 1 && nn[0] === 0) nn = nn.subarray(1);
      const bits = nn.length * 8 - Math.clz32(nn[0]) + 24;
      let ee = h.e; while (ee.length > 1 && ee[0] === 0) ee = ee.subarray(1);
      if (priv && !usages.length) throw wcErr("SyntaxError", "a private key with no usages");
      return makeKey(priv ? "private" : "public", extractable,
                     { name: n, modulusLength: bits, publicExponent: new Uint8Array(ee), hash: a.hash }, usages, h);
    }
    if (isEc(n) || n === "X25519" || n === "Ed25519") {
      const ed = n === "Ed25519", x = n === "X25519" || ed;
      const [pubU, privU] = ed ? [["verify"], ["sign"]] : x ? [[], ["deriveKey", "deriveBits"]] : ecUsages(n);
      const crv = x ? n : a.namedCurve;
      if (!x && !curves.includes(crv)) throw wcErr("NotSupportedError", "the curve " + crv);
      const alg = x ? { name: n } : { name: n, namedCurve: crv };
      const pubKey = Q => {
        if (ed) { if (Q.length !== 32 || !wcCall("ed_check", Q)) throw wcErr("DataError", "not an Ed25519 public key"); return makeKey("public", extractable, alg, usages, { crv, Q: new Uint8Array(Q) }); }
        return makeKey("public", extractable, alg, usages, { crv, Q: u8(wcCall("ec_point", crv, Q)) });
      };
      const algOk = (oid, params) => {
        if (x) { if (oid !== (ed ? OID.ed25519 : OID.x25519)) throw wcErr("DataError", "not an " + n + " key"); return; }
        if (oid !== OID.ec && !(n === "ECDH" && oid === OID.ecdh)) throw wcErr("DataError", "not an EC key");
        const c = params && curveOfOid(oidOf(params));
        if (!c) throw wcErr(params ? "NotSupportedError" : "DataError", "the key's curve");
        if (c !== crv) throw wcErr("DataError", "the key's curve is " + c + ", not " + crv);
      };
      if (format === "raw") {
        checkUsages(usages, pubU);
        return pubKey(data);
      }
      if (format === "spki") {
        checkUsages(usages, pubU);
        const s = readSpki(data);
        algOk(s.oid, s.params);
        return pubKey(s.key);
      }
      if (format === "pkcs8") {
        checkUsages(usages, privU);
        const s = readPkcs8(data);
        algOk(s.oid, s.params);
        let d;
        if (x) {
          const k = derRead(s.key);
          if (k.tag !== 0x04 || k.bytes.length !== 32) throw wcErr("DataError", "not a CurvePrivateKey");
          d = new Uint8Array(k.bytes);
        } else {
          const k = derRead(s.key);
          if (k.tag !== 0x30) throw wcErr("DataError", "not an ECPrivateKey");
          const f = derKids(s.key, k);
          if (!f[1] || f[1].tag !== 0x04) throw wcErr("DataError", "not an ECPrivateKey");
          for (const e of f.slice(2)) if (e.tag === 0xa0 && curveOfOid(oidOf(derKids(s.key, e)[0])) !== crv) throw wcErr("DataError", "the key's curve");
          d = new Uint8Array(f[1].bytes);
        }
        const Q = u8(ed ? wcCall("ed_public", d) : wcCall("ec_public", crv, d));
        if (!usages.length) throw wcErr("SyntaxError", "a private key with no usages");
        return makeKey("private", extractable, alg, usages, { crv, d, Q });
      }
      if (format === "jwk") {
        if (data.kty !== (x ? "OKP" : "EC")) throw wcErr("DataError", "the JWK's kty");
        if (data.crv !== crv) throw wcErr("DataError", "the JWK's crv is not " + crv);
        checkUsages(usages, data.d !== undefined ? privU : pubU);
        jwkCommon(data, usages, extractable, n === "ECDSA" || ed ? "sig" : "enc");
        if (ed && data.alg !== undefined && data.alg !== "Ed25519" && data.alg !== "EdDSA") throw wcErr("DataError", "the JWK's alg");
        if (n === "ECDSA" && data.alg !== undefined && data.alg !== { "P-256": "ES256", "P-384": "ES384", "P-521": "ES512" }[crv])
          throw wcErr("DataError", "the JWK's alg");
        const size = x ? 32 : { "P-256": 32, "P-384": 48, "P-521": 66 }[crv];
        const xs = unb64u(data.x, "x");
        if (xs.length !== size) throw wcErr("DataError", "the JWK's x");
        let Q = xs;
        if (!x) { const ys = unb64u(data.y, "y"); if (ys.length !== size) throw wcErr("DataError", "the JWK's y"); Q = cat([4], xs, ys); }
        if (data.d === undefined) return pubKey(Q);
        const d = unb64u(data.d, "d");
        if (d.length !== size) throw wcErr("DataError", "the JWK's d");
        if (ed ? b64u(u8(wcCall("ed_public", d))) !== b64u(Q) : !wcCall("ec_check", crv, Q, d)) throw wcErr("DataError", "the JWK's d does not give its x and y");
        if (!usages.length) throw wcErr("SyntaxError", "a private key with no usages");
        return makeKey("private", extractable, alg, usages, { crv, d, Q });
      }
      throw wcErr("NotSupportedError", "the format " + format + " for " + n);
    }
    throw wcErr("NotSupportedError", n);
  }

  function exportK(format, key) {
    const s = key.__s, n = s.alg.name, h = s.handle;
    const jwkEnd = o => { o.key_ops = s.usages.slice(); o.ext = s.extractable; return o; };
    if (s.type === "secret") {
      if (format === "raw") { if (n === "HKDF" || n === "PBKDF2") throw wcErr("NotSupportedError", "raw " + n); return h.raw.slice().buffer; }
      if (format === "jwk") {
        const o = { kty: "oct", k: b64u(h.raw) };
        if (n === "HMAC") o.alg = "HS" + jwkHashSuffix[s.alg.hash.name];
        else if (isAes(n)) o.alg = aesJwkAlg(n, h.raw.length * 8);
        else throw wcErr("NotSupportedError", "jwk " + n);
        return jwkEnd(o);
      }
      throw wcErr("NotSupportedError", "the format " + format + " for " + n);
    }
    if (isRsa(n)) {
      if (format === "spki") {
        if (s.type !== "public") throw wcErr("InvalidAccessError", "spki is a public key's");
        return spki(derSeq(derOid(OID.rsa), NULL_DER), derSeq(derInt(h.n), derInt(h.e))).buffer;
      }
      if (format === "pkcs8") {
        if (s.type !== "private") throw wcErr("InvalidAccessError", "pkcs8 is a private key's");
        return pkcs8(derSeq(derOid(OID.rsa), NULL_DER),
                     derSeq(derInt(new Uint8Array([0])), ...["n", "e", "d", "p", "q", "dp", "dq", "qi"].map(k => derInt(h[k])))).buffer;
      }
      if (format === "jwk") {
        const o = { kty: "RSA", alg: rsaJwkAlg(n, s.alg.hash.name), n: b64u(h.n), e: b64u(h.e) };
        if (s.type === "private") for (const k of ["d", "p", "q", "dp", "dq", "qi"]) o[k] = b64u(h[k]);
        return jwkEnd(o);
      }
      throw wcErr("NotSupportedError", "the format " + format + " for " + n);
    }
    if (isEc(n) || n === "X25519" || n === "Ed25519") {
      const x = n === "X25519" || n === "Ed25519", crv = h.crv;
      const algDer = x ? derSeq(derOid(n === "Ed25519" ? OID.ed25519 : OID.x25519)) : derSeq(derOid(OID.ec), derOid(OID[crv]));
      if (format === "raw") {
        if (s.type !== "public") throw wcErr("InvalidAccessError", "raw is a public key's");
        return h.Q.slice().buffer;
      }
      if (format === "spki") {
        if (s.type !== "public") throw wcErr("InvalidAccessError", "spki is a public key's");
        return spki(algDer, h.Q).buffer;
      }
      if (format === "pkcs8") {
        if (s.type !== "private") throw wcErr("InvalidAccessError", "pkcs8 is a private key's");
        if (x) return pkcs8(algDer, derTLV(0x04, h.d)).buffer;
        return pkcs8(algDer, derSeq(derInt(new Uint8Array([1])), derTLV(0x04, h.d), derTLV(0xa1, derTLV(0x03, cat([0], h.Q))))).buffer;
      }
      if (format === "jwk") {
        let o;
        if (x) { o = { kty: "OKP", crv: n, x: b64u(h.Q) }; if (n === "Ed25519") o.alg = "Ed25519"; }
        else { const size = (h.Q.length - 1) / 2; o = { kty: "EC", crv, x: b64u(h.Q.subarray(1, 1 + size)), y: b64u(h.Q.subarray(1 + size)) }; }
        if (s.type === "private") o.d = b64u(h.d);
        return jwkEnd(o);
      }
      throw wcErr("NotSupportedError", "the format " + format + " for " + n);
    }
    throw wcErr("NotSupportedError", n);
  }

  const rsaPriv = h => [h.n, h.e, h.d, h.p, h.q];
  function encryptWith(a, key, data, enc) {
    const n = a.name, h = key.__s.handle;
    if (n === "RSA-OAEP") {
      if (key.__s.type !== (enc ? "public" : "private")) throw wcErr("InvalidAccessError", "an RSA-OAEP " + (enc ? "public" : "private") + " key is needed");
      return wcCall("rsa_oaep", enc ? 1 : 0, key.__s.alg.hash.name, a.label || new Uint8Array(0), ...(enc ? [h.n, h.e] : rsaPriv(h)), data);
    }
    if (n === "AES-CTR") {
      if (a.counter.length !== 16) throw wcErr("OperationError", "the counter is 16 bytes");
      if (a.length === 0 || a.length > 128) throw wcErr("OperationError", "the counter's length is 1 to 128 bits");
      return wcCall("aes", "CTR", enc ? 1 : 0, h.raw, a.counter, data, a.length);
    }
    if (n === "AES-CBC") {
      if (a.iv.length !== 16) throw wcErr("OperationError", "the iv is 16 bytes");
      return wcCall("aes", "CBC", enc ? 1 : 0, h.raw, a.iv, data, 0);
    }
    if (n === "AES-GCM") {
      const t = a.tagLength === undefined ? 128 : a.tagLength;
      if (![32, 64, 96, 104, 112, 120, 128].includes(t)) throw wcErr("OperationError", "a bad tag length");
      return wcCall("aes", "GCM", enc ? 1 : 0, h.raw, a.iv, data, t, a.additionalData || new Uint8Array(0));
    }
    throw wcErr("NotSupportedError", n);
  }
  function signWith(a, key, data, sig) {
    const n = a.name, s = key.__s, h = s.handle, verify = sig !== undefined;
    if (n === "HMAC") {
      const mac = u8(wcCall("hmac", s.alg.hash.name, h.raw, data));
      if (!verify) return mac.buffer;
      return sig.length === mac.length && mac.every((v, i) => v === sig[i]);
    }
    if (s.type !== (verify ? "public" : "private")) throw wcErr("InvalidAccessError", "a " + (verify ? "public" : "private") + " key is needed");
    if (n === "Ed25519") return verify ? wcCall("ed_verify", h.Q, sig, data) : wcCall("ed_sign", h.d, data);
    if (n === "ECDSA") return verify ? wcCall("ecdsa_verify", h.crv, a.hash.name, h.Q, sig, data) : wcCall("ecdsa_sign", h.crv, a.hash.name, h.d, data);
    if (n === "RSASSA-PKCS1-v1_5" || n === "RSA-PSS") {
      const scheme = n === "RSA-PSS" ? "PSS" : "PKCS1", salt = n === "RSA-PSS" ? a.saltLength : 0;
      return verify ? wcCall("rsa_verify", scheme, s.alg.hash.name, salt, h.n, h.e, sig, data)
                    : wcCall("rsa_sign", scheme, s.alg.hash.name, salt, ...rsaPriv(h), data);
    }
    throw wcErr("NotSupportedError", n);
  }
  function deriveBitsWith(a, key, length) {
    const n = a.name, s = key.__s;
    if (n === "ECDH" || n === "X25519") {
      const pub = a.public;
      if (s.type !== "private") throw wcErr("InvalidAccessError", "the base key is not a private key");
      if (pub.__s.type !== "public") throw wcErr("InvalidAccessError", "the public member is not a public key");
      if (pub.__s.alg.name !== s.alg.name) throw wcErr("InvalidAccessError", "the public key is not a " + s.alg.name + " key");
      if (pub.__s.handle.crv !== s.handle.crv) throw wcErr("InvalidAccessError", "the public key's curve");
      const secret = u8(wcCall("ecdh", s.handle.crv, s.handle.d, pub.__s.handle.Q));
      if (length === null) return secret.buffer;
      if (length > secret.length * 8) throw wcErr("OperationError", "longer than the shared secret");
      const out = secret.slice(0, Math.ceil(length / 8));
      if (length % 8) out[out.length - 1] &= 0xff << (8 - length % 8);
      return out.buffer;
    }
    if (n === "HKDF" || n === "PBKDF2") {
      if (length === null || length % 8) throw wcErr("OperationError", "the length is a multiple of 8");
      if (n === "PBKDF2") {
        if (a.iterations === 0) throw wcErr("OperationError", "0 iterations");
        if (length === 0) return new ArrayBuffer(0);
        return wcCall("pbkdf2", a.hash.name, s.handle.raw, a.salt, a.iterations, length / 8);
      }
      if (length === 0) return new ArrayBuffer(0);
      return wcCall("hkdf", a.hash.name, s.handle.raw, a.salt, a.info, length / 8);
    }
    throw wcErr("NotSupportedError", n);
  }
  function keyLength(a) {
    if (isAes(a.name)) { if (![128, 192, 256].includes(a.length)) throw wcErr("OperationError", "an AES key is 128, 192 or 256 bits"); return a.length; }
    if (a.name === "HMAC") { if (a.length === undefined) return hashBits[a.hash.name]; if (a.length === 0) throw new TypeError("an HMAC length of 0"); return a.length; }
    return null;
  }
  const keyOf = (k, what) => { if (!(k instanceof CryptoKey)) throw new TypeError(what + ": not a CryptoKey"); return k; };
  const sameAlg = (a, key) => { if (a.name !== key.__s.alg.name) throw wcErr("InvalidAccessError", "the key is a " + key.__s.alg.name + " key, not " + a.name); };
  const checkResult = k => {
    const keys = k instanceof CryptoKey ? [k] : [k.privateKey];
    for (const x of keys) if ((x.__s.type === "secret" || x.__s.type === "private") && !x.__s.usages.length)
      throw wcErr("SyntaxError", "a secret or private key with no usages");
    return k;
  };
  const formats = ["raw", "spki", "pkcs8", "jwk"];
  const formatOf = f => { f = String(f); if (!formats.includes(f)) throw new TypeError("'" + f + "' is not a KeyFormat"); return f; };
  const keyDataOf = (format, data) => format === "jwk" ? jwkOf(data) : wcBytes(data, "keyData");
  // each method: its arguments converted and normalized at once (an error,
  // a rejected promise), its work in a task of its own
  // (in parallel, then its promise settled: here a job after the call)
  const later = f => Promise.resolve().then(f);
  const promised = f => { try { return f(); } catch (e) { return Promise.reject(e); } };
  class SubtleCrypto {
    constructor() { if (!keyMaking.on) throw new TypeError("Illegal constructor"); }
    encrypt(algorithm, key, data) {
      return promised(() => {
        if (arguments.length < 3) throw new TypeError("encrypt: 3 arguments needed");
        const a = normalize(algorithm, "encrypt"); keyOf(key, "encrypt"); const d = wcBytes(data, "data");
        return later(() => { sameAlg(a, key); wantUsage(key, "encrypt"); return encryptWith(a, key, d, true); });
      });
    }
    decrypt(algorithm, key, data) {
      return promised(() => {
        if (arguments.length < 3) throw new TypeError("decrypt: 3 arguments needed");
        const a = normalize(algorithm, "decrypt"); keyOf(key, "decrypt"); const d = wcBytes(data, "data");
        return later(() => { sameAlg(a, key); wantUsage(key, "decrypt"); return encryptWith(a, key, d, false); });
      });
    }
    sign(algorithm, key, data) {
      return promised(() => {
        if (arguments.length < 3) throw new TypeError("sign: 3 arguments needed");
        const a = normalize(algorithm, "sign"); keyOf(key, "sign"); const d = wcBytes(data, "data");
        return later(() => { sameAlg(a, key); wantUsage(key, "sign"); return signWith(a, key, d); });
      });
    }
    verify(algorithm, key, signature, data) {
      return promised(() => {
        if (arguments.length < 4) throw new TypeError("verify: 4 arguments needed");
        const a = normalize(algorithm, "verify"); keyOf(key, "verify");
        const sig = wcBytes(signature, "signature"), d = wcBytes(data, "data");
        return later(() => { sameAlg(a, key); wantUsage(key, "verify"); return signWith(a, key, d, sig); });
      });
    }
    digest(algorithm, data) {
      return promised(() => {
        if (arguments.length < 2) throw new TypeError("digest: 2 arguments needed");
        const a = normalize(algorithm, "digest"), d = wcBytes(data, "data");
        return later(() => wcCall("digest", a.name, d));
      });
    }
    generateKey(algorithm, extractable, keyUsages) {
      return promised(() => {
        if (arguments.length < 3) throw new TypeError("generateKey: 3 arguments needed");
        const usages = keyUsagesOf(keyUsages, "generateKey"), a = normalize(algorithm, "generateKey");
        return later(() => checkResult(generate(a, !!extractable, usages)));
      });
    }
    deriveKey(algorithm, baseKey, derivedKeyType, extractable, keyUsages) {
      return promised(() => {
        if (arguments.length < 5) throw new TypeError("deriveKey: 5 arguments needed");
        const usages = keyUsagesOf(keyUsages, "deriveKey");
        const a = normalize(algorithm, "deriveBits"); keyOf(baseKey, "deriveKey");
        const imp = normalize(derivedKeyType, "importKey"), len = normalize(derivedKeyType, "get key length");
        return later(() => {
          sameAlg(a, baseKey); wantUsage(baseKey, "deriveKey");
          const length = keyLength(len);
          const secret = u8(deriveBitsWith(a, baseKey, length));
          return checkResult(importK("raw", secret, imp, !!extractable, usages));
        });
      });
    }
    deriveBits(algorithm, baseKey, length = null) {
      return promised(() => {
        if (arguments.length < 2) throw new TypeError("deriveBits: 2 arguments needed");
        const a = normalize(algorithm, "deriveBits"); keyOf(baseKey, "deriveBits");
        const l = length === null ? null : enforce(length, 4294967295, "length");
        return later(() => { sameAlg(a, baseKey); wantUsage(baseKey, "deriveBits"); return deriveBitsWith(a, baseKey, l); });
      });
    }
    importKey(format, keyData, algorithm, extractable, keyUsages) {
      return promised(() => {
        if (arguments.length < 5) throw new TypeError("importKey: 5 arguments needed");
        const f = formatOf(format), usages = keyUsagesOf(keyUsages, "importKey");
        if (f === "jwk") jwkOf(keyData); else wcBytes(keyData, "keyData");   // (its type checked first)
        const a = normalize(algorithm, "importKey"), d = keyDataOf(f, keyData);
        return later(() => checkResult(importK(f, d, a, !!extractable, usages)));
      });
    }
    exportKey(format, key) {
      return promised(() => {
        if (arguments.length < 2) throw new TypeError("exportKey: 2 arguments needed");
        const f = formatOf(format); keyOf(key, "exportKey");
        return later(() => {
          if (!recognised.exportKey.includes(key.__s.alg.name)) throw wcErr("NotSupportedError", "exporting " + key.__s.alg.name);
          if (!key.__s.extractable) throw wcErr("InvalidAccessError", "the key is not extractable");
          return exportK(f, key);
        });
      });
    }
    wrapKey(format, key, wrappingKey, wrapAlgorithm) {
      return promised(() => {
        if (arguments.length < 4) throw new TypeError("wrapKey: 4 arguments needed");
        const f = formatOf(format); keyOf(key, "wrapKey"); keyOf(wrappingKey, "wrapKey");
        let a;
        try { a = normalize(wrapAlgorithm, "wrapKey"); }
        catch (e) { if (e instanceof g.DOMException && e.name === "NotSupportedError") a = normalize(wrapAlgorithm, "encrypt"); else throw e; }
        return later(() => {
          sameAlg(a, wrappingKey); wantUsage(wrappingKey, "wrapKey");
          if (!recognised.exportKey.includes(key.__s.alg.name)) throw wcErr("NotSupportedError", "exporting " + key.__s.alg.name);
          if (!key.__s.extractable) throw wcErr("InvalidAccessError", "the key is not extractable");
          const ex = exportK(f, key);
          const bytes = f === "jwk" ? utf8Of(JSON.stringify(ex)) : u8(ex);
          if (a.name === "AES-KW") return wcCall("aes", "KW", 1, wrappingKey.__s.handle.raw, new Uint8Array(0), bytes, 0);
          return encryptWith(a, wrappingKey, bytes, true);
        });
      });
    }
    unwrapKey(format, wrappedKey, unwrappingKey, unwrapAlgorithm, unwrappedKeyAlgorithm, extractable, keyUsages) {
      return promised(() => {
        if (arguments.length < 7) throw new TypeError("unwrapKey: 7 arguments needed");
        const f = formatOf(format), w = wcBytes(wrappedKey, "wrappedKey"); keyOf(unwrappingKey, "unwrapKey");
        const usages = keyUsagesOf(keyUsages, "unwrapKey");
        let a;
        try { a = normalize(unwrapAlgorithm, "unwrapKey"); }
        catch (e) { if (e instanceof g.DOMException && e.name === "NotSupportedError") a = normalize(unwrapAlgorithm, "decrypt"); else throw e; }
        const imp = normalize(unwrappedKeyAlgorithm, "importKey");
        return later(() => {
          sameAlg(a, unwrappingKey); wantUsage(unwrappingKey, "unwrapKey");
          const bytes = a.name === "AES-KW" ? u8(wcCall("aes", "KW", 0, unwrappingKey.__s.handle.raw, new Uint8Array(0), w, 0))
            : u8(encryptWith(a, unwrappingKey, w, false));
          let data = bytes;
          if (f === "jwk") {
            let o;
            try { o = JSON.parse(new g.TextDecoder().decode(bytes)); } catch (e) { throw wcErr("DataError", "the unwrapped JWK is not JSON"); }
            data = jwkOf(o);
          }
          return checkResult(importK(f, data, imp, !!extractable, usages));
        });
      });
    }
  }
  for (const C of [CryptoKey, SubtleCrypto]) Object.defineProperty(g, C.name, { value: C, writable: true, configurable: true });
  const cloneKey = k => makeKey(k.__s.type, k.__s.extractable, k.__s.alg, k.__s.usages, k.__s.handle);
  {
    keyMaking.on = true;
    let subtle;
    try { subtle = new SubtleCrypto(); } finally { keyMaking.on = false; }
    Object.defineProperty(Crypto.prototype, "subtle", { configurable: true, enumerable: true, get() {
      if (!(this instanceof Crypto)) throw new TypeError("Illegal invocation");
      return subtle;
    } });
    Object.defineProperty(Object.getOwnPropertyDescriptor(Crypto.prototype, "subtle").get, "name", { value: "get subtle" });
  }
  // (WebIDL: operations and attributes enumerable; the class string)
  for (const C of [Crypto, SubtleCrypto, CryptoKey]) {
    for (const k of Object.getOwnPropertyNames(C.prototype)) {
      if (k === "constructor") continue;
      const d = Object.getOwnPropertyDescriptor(C.prototype, k);
      if (d.configurable && !d.enumerable) { d.enumerable = true; Object.defineProperty(C.prototype, k, d); }
    }
    Object.defineProperty(C.prototype, Symbol.toStringTag, { value: C.name, configurable: true });
  }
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
  // a request, synchronous (a classic script's src, a synchronous XHR): its
  // answer's status, statusText, url, headers and body (text; raw: bytes)
  function request(method, url, headers, body, mode, raw) {
    // a blob: URL, this context's (URL.createObjectURL)
    if (String(url).startsWith("blob:")) {
      // the Fetch Standard's blob: scheme fetch: GET only, the blob, or a
      // range of it (a single range; else a network error)
      const b = blobs.get(String(url).split("#")[0]);
      if (!b || method !== "GET") throw new TypeError("NetworkError: " + url + ": no such blob, or not a GET");
      const hs = new Headers(), all = b.__bytes;
      let rangeH = null;
      if (headers) for (const [k, v] of (headers instanceof Headers ? headers : new Headers(headers)).__list) if (k.toLowerCase() === "range") rangeH = v;
      let bytes = all, status = 200, statusText = "OK";
      if (rangeH !== null) {
        const m = /^bytes[\t ]*=[\t ]*(\d*)[\t ]*-[\t ]*(\d*)$/.exec(rangeH);
        if (!m || (m[1] === "" && m[2] === "")) throw new TypeError("NetworkError: a bad Range header: " + rangeH);
        let start, end;
        if (m[1] === "") { const n = +m[2]; start = Math.max(0, all.length - n); end = all.length - 1; }
        else { start = +m[1]; end = m[2] === "" ? all.length - 1 : Math.min(+m[2], all.length - 1); if (m[2] !== "" && +m[2] < start) throw new TypeError("NetworkError: a bad Range header: " + rangeH); }
        if (start >= all.length) throw new TypeError("NetworkError: a range past the blob: " + rangeH);
        bytes = all.subarray(start, end + 1);
        status = 206; statusText = "Partial Content";
        hs.append("content-range", "bytes " + start + "-" + end + "/" + all.length);
      }
      hs.append("content-type", b.type || "");
      hs.append("content-length", String(bytes.length));
      const text = () => new TextDecoder().decode(bytes);
      return { status, statusText, url: String(url), headers: hs, body: raw ? bytes.slice() : text() };
    }
    const r = D("fetch", ...wireArgs(method, url, headers, body, mode, raw));
    return answerOf(r, raw);
  }
  function wireArgs(method, url, headers, body, mode, raw) {
    const h = [];
    // the header list as it is (names as given, each header on its own)
    if (headers) for (const [k, v] of (headers instanceof Headers ? headers : new Headers(headers)).__list) h.push(k + ": " + v);
    const hasBody = body !== undefined && body !== null && method !== "GET" && method !== "HEAD";
    const bytes = !hasBody ? null : body instanceof Uint8Array ? body : utf8Of(body);
    return [method, String(url), h.join("\n"), hasBody ? "2" : "0", hasBody ? wireOf(bytes) : "", mode || "cors", raw ? "1" : ""];
  }
  function answerOf(r, raw) {
    const hs = new Headers();
    for (let i = 4; i + 1 < r.length; i += 2) hs.append(r[i], r[i + 1]);
    // (an odd item past the header pairs: the body was cut, Ariadne's limit)
    return { status: +r[0], statusText: r[1], url: r[2], headers: hs, body: raw ? bytesOfWire(r[3]) : r[3], truncated: (r.length - 4) % 2 === 1 };
  }
  // a request in a thread of its own (the page goes on): done(error,
  // answer) once it is in; the function returned cancels
  // an XHR's mode: cors; its credentials (withCredentials); a preflight in
  // any case when its upload has listeners
  const xhrMode = x => "cors|" + (x.withCredentials ? "include" : "same-origin") + (hasListeners(x.__upload) ? "|preflight" : "");
  function requestAsync(method, url, headers, body, mode, done) {
    if (String(url).startsWith("blob:")) {
      const t = g.setTimeout(() => done(null, request(method, url, headers, body, mode, true)), 0);
      return () => g.clearTimeout(t);
    }
    let cancelled = false, timer = 0, wait = 5;
    const id = D("fetchStart", ...wireArgs(method, url, headers, body, mode, true))[0];
    // polled, less and less often (the page's other work, and the window's
    // own, take the tree meanwhile)
    const poll = () => {
      if (cancelled) return;
      const r = D("fetchPoll", id);
      if (!r.length) { timer = g.setTimeout(poll, wait); wait = Math.min(50, wait * 2); return; }
      if (r[0] === "!") done(new TypeError(r[1]), null);
      else done(null, answerOf(r, true));
    };
    timer = g.setTimeout(poll, 0);
    return () => { cancelled = true; g.clearTimeout(timer); };
  }
  const baseUrl = () => (g.document && g.document.baseURI) || g.location.href;
  const nullBodyStatus = [101, 103, 204, 205, 304];

  // Body (the Fetch Standard's mixin): its bytes read once
  const bodyMixin = {
    get bodyUsed() { return !!this.__used; },
    get body() { return null; },
    __consume() {
      if (this.__used) return Promise.reject(new TypeError("the body is read already"));
      if (this.__bytes === null) return Promise.resolve(new Uint8Array(0));
      this.__used = true;
      // a body cut (past what Ariadne reads): a network error, as one that
      // failed as it came
      if (this.__cut) return Promise.reject(new TypeError("NetworkError: the body is larger than Ariadne reads"));
      return Promise.resolve(this.__bytes);
    },
    arrayBuffer() { return this.__consume().then(b => b.slice().buffer); },
    bytes() { return this.__consume().then(b => b.slice()); },
    blob() { return this.__consume().then(b => new Blob([b], { type: this.headers.get("content-type") || "" })); },
    text() { return this.__consume().then(b => new TextDecoder().decode(b)); },
    json() { return this.text().then(t => JSON.parse(t)); },
    formData() {
      const ct = (this.headers.get("content-type") || "").toLowerCase();
      return this.text().then(t => {
        if (!ct.startsWith("application/x-www-form-urlencoded")) throw new TypeError("formData: not an urlencoded body");
        const f = new FormData(); for (const [k, v] of new URLSearchParams(t)) f.append(k, v); return f;
      });
    },
  };
  const defineBody = C => { for (const k of Object.getOwnPropertyNames(bodyMixin)) Object.defineProperty(C.prototype, k, Object.getOwnPropertyDescriptor(bodyMixin, k)); };

  // Response (the Fetch Standard)
  class Response {
    constructor(body = null, init = {}) {
      init = init || {};
      const status = init.status === undefined ? 200 : Number(init.status) & 0xFFFF;
      if (status < 200 || status > 599) throw new RangeError("Response: the status " + status + " is not 200 to 599");
      const st = init.statusText === undefined ? "" : String(init.statusText);
      if (!/^[\t\x20-\x7E\x80-\xFF]*$/.test(st)) throw new TypeError("Response: the statusText is not a reason phrase");
      this.__status = status; this.__statusText = st; this.__type = "default"; this.__url = ""; this.__redirected = false;
      this.__used = false; this.__bytes = null;
      this.__headers = guarded(init.headers, "response");
      if (body !== null && body !== undefined) {
        if (nullBodyStatus.includes(status)) throw new TypeError("Response: a body with the status " + status);
        const b = extractBody(body);
        this.__bytes = b.bytes;
        if (b.type !== null && !this.__headers.has("content-type")) this.__headers.__list.push(["content-type", b.type]);
      }
    }
    static error() { return makeResponse({ __type: "error", __status: 0, __statusText: "", __headers: guarded(null, "immutable") }); }
    static redirect(url, status = 302) {
      let u;
      try { u = new URL(String(url), baseUrl()).href; } catch (e) { throw new TypeError("Response.redirect: not a URL"); }
      if (![301, 302, 303, 307, 308].includes(status)) throw new RangeError("Response.redirect: not a redirect status");
      const h = guarded([["location", u]], "immutable");
      return makeResponse({ __status: status, __headers: h });
    }
    static json(data, init = {}) {
      const t = JSON.stringify(data);
      if (t === undefined) throw new TypeError("Response.json: the data is not JSON");
      const r = new Response(t, init);
      if (!(init && init.headers && new Headers(init.headers).has("content-type"))) r.__headers.set("content-type", "application/json");
      return r;
    }
    get type() { return this.__type; }
    get url() { return this.__url; }
    get redirected() { return this.__redirected; }
    get status() { return this.__status; }
    get ok() { return this.__status >= 200 && this.__status <= 299; }
    get statusText() { return this.__statusText; }
    get headers() { return this.__headers; }
    clone() {
      if (this.__used) throw new TypeError("Response.clone: the body is read already");
      return makeResponse(Object.assign({}, this, { __headers: guarded(this.__headers, this.__headers.__guard), __used: false }));
    }
  }
  defineBody(Response);
  function makeResponse(fields) {
    const r = Object.create(Response.prototype);
    return Object.assign(r, { __status: 200, __statusText: "", __type: "default", __url: "", __redirected: false,
                              __used: false, __bytes: null, __headers: new Headers() }, fields);
  }

  // Request (the Fetch Standard): its method (normalized; forbidden ones
  // refused), URL, headers (guarded), body's bytes, modes. One made from
  // another takes that one's request (its slots), never what its
  // properties say: a page's getters on it change nothing (YouTube's
  // check of fetch: a data: URL's Request, its url, method and body
  // getters saying a POST to its player API)
  class Request {
    constructor(input, init = {}) {
      init = init || {};
      const from = input instanceof Request ? input : null;
      const fs = from ? from.__s : null;
      let url;
      if (from) url = fs.url;
      else {
        try { url = new URL(String(input), baseUrl()).href; } catch (e) { throw new TypeError("Request: '" + input + "' is not a URL"); }
        if (/^[a-z]+:\/\/[^\/]*@/i.test(url) && new URL(url).username) throw new TypeError("Request: a URL with credentials");
      }
      let method = init.method !== undefined ? String(init.method) : from ? fs.method : "GET";
      if (!tokenRe.test(method)) throw new TypeError("Request: '" + method + "' is not a method");
      if (["CONNECT", "TRACE", "TRACK"].includes(method.toUpperCase())) throw new TypeError("Request: the method " + method + " is forbidden");
      if (["DELETE", "GET", "HEAD", "OPTIONS", "POST", "PUT"].includes(method.toUpperCase())) method = method.toUpperCase();
      this.url = url; this.method = method;
      for (const [k, d] of [["mode", "cors"], ["credentials", "same-origin"], ["cache", "default"], ["redirect", "follow"],
                            ["referrer", "about:client"], ["referrerPolicy", ""], ["integrity", ""], ["keepalive", false],
                            ["priority", "auto"], ["duplex", "half"]])
        this[k] = init[k] !== undefined ? init[k] : from ? fs[k] : d;
      if (this.mode === "navigate") throw new TypeError("Request: the mode navigate");
      this.__headers = guarded(init.headers !== undefined ? init.headers : from ? from.__headers : undefined,
                               this.mode === "no-cors" ? "request-no-cors" : "request");
      this.__bytes = null; this.__used = false;
      const body = init.body !== undefined ? init.body : null;
      if ((body !== null || (from && from.__bytes !== null && init.body === undefined)) && (method === "GET" || method === "HEAD"))
        throw new TypeError("Request: a GET or HEAD request has no body");
      if (body !== null) {
        const b = extractBody(body);
        this.__bytes = b.bytes;
        if (b.type !== null && !this.__headers.has("content-type")) this.__headers.append("content-type", b.type);
      } else if (from) {
        if (from.__used) throw new TypeError("Request: its body is read already");
        this.__bytes = from.__bytes;
      }
      this.__signal = init.signal || (from && from.__signal) || new AbortController().signal;
    }
    get headers() { return this.__headers; }
    clone() {
      if (this.__used) throw new TypeError("Request.clone: its body is read already");
      // (its request copied: its slots, not its own properties)
      const r = Object.create(Request.prototype);
      Object.defineProperty(r, "__s", { value: Object.assign({}, this.__s), configurable: true });
      return Object.assign(r, { __headers: guarded(this.__headers, this.__headers.__guard), __bytes: this.__bytes,
                                __used: false, __signal: this.__signal });
    }
    // (the Fetch Standard's: a script's request has no destination; not a
    // history or reload navigation)
    get destination() { return ""; }
    get isHistoryNavigation() { return false; }
    get isReloadNavigation() { return false; }
    get signal() { if (!this.__signal) this.__signal = new g.AbortController().signal; return this.__signal; }
  }
  slotted(Request, ["url", "method", "mode", "credentials", "cache", "redirect", "referrer", "referrerPolicy",
                    "integrity", "keepalive", "priority", "duplex"]);
  defineBody(Request);
  g.Request = Request;
  // fetch: the request in a thread of its own; the promise once the answer
  // is in (its body whole); an abort rejects it
  g.fetch = function (input, init) {
    return new Promise((resolve, reject) => {
      let req;
      try { req = new Request(input, init); } catch (e) { reject(e); return; }
      const signal = req.signal;
      if (signal && signal.aborted) { reject(signal.reason); return; }
      if (req.__bytes !== null) req.__used = true;
      let finished = false;
      const perfStart = typeof g.performance === "object" ? g.performance.now() : 0;
      // (its cache mode for the HTTP cache: the Fetch Standard's)
      const cancel = requestAsync(req.method, req.url, req.headers, req.__bytes,
        (["no-cors", "same-origin"].includes(req.mode) ? req.mode : "cors") + "|" + req.credentials
        + (req.cache && req.cache !== "default" ? "|cache=" + req.cache : ""), (err, r) => {
        if (finished) return;
        finished = true;
        if (err) { reject(new TypeError("Failed to fetch: " + err.message)); return; }
        if (g.__perfResource) g.__perfResource(r.url, "fetch", perfStart, { status: r.status, size: r.body ? r.body.length : 0, type: r.headers.get("content-type") || "" });
        resolve(makeResponse({ __status: r.status, __statusText: r.statusText, __url: r.url, __type: "basic",
                               __redirected: r.url.split("#")[0] !== req.url.split("#")[0],
                               __bytes: nullBodyStatus.includes(r.status) || req.method === "HEAD" ? null : r.body,
                               __headers: guarded(r.headers, "immutable"), __cut: !!r.truncated }));
      });
      if (signal) signal.addEventListener("abort", () => { if (finished) return; finished = true; cancel(); reject(signal.reason); }, { once: true });
    });
  };

  // XMLHttpRequest (the XHR Standard): its states and their events, its
  // request in a thread of its own (async) or not, its response as each
  // responseType has it, upload events, timeout, abort
  class XMLHttpRequestEventTarget extends EventTarget {}
  class XMLHttpRequestUpload extends XMLHttpRequestEventTarget {}
  const progress = (target, type, loaded, total) =>
    target.dispatchEvent(new ProgressEvent(type, { lengthComputable: total > 0, loaded, total }));
  const hasListeners = t => t.__listeners && Object.values(t.__listeners).some(l => l.length);
  // a MIME type's essence and its charset
  const mimeOf = m => {
    const parts = String(m).split(";"), essence = parts[0].trim().toLowerCase();
    let charset = null;
    for (const p of parts.slice(1)) { const i = p.indexOf("="); if (i > 0 && p.slice(0, i).trim().toLowerCase() === "charset") charset = p.slice(i + 1).trim().replace(/^"|"$/g, ""); }
    return { essence, charset };
  };
  class XMLHttpRequest extends XMLHttpRequestEventTarget {
    constructor() {
      super();
      this.__state = 0; this.__sending = false; this.__method = "GET"; this.__url = null; this.__async = true;
      this.__headers = []; this.__timeout = 0; this.__cred = false; this.__rtype = ""; this.__res = null;
      this.__override = null; this.__upload = new XMLHttpRequestUpload();
      this.__cancel = null; this.__gen = 0; this.__cache = null;
    }
    get readyState() { return this.__state; }
    get upload() { return this.__upload; }
    __ready(n) { this.__state = n; this.dispatchEvent(new Event("readystatechange")); }
    open(method, url, async, username, password) {
      method = String(method);
      if (!tokenRe.test(method)) throw new g.DOMException("open: '" + method + "' is not a method", "SyntaxError");
      if (["CONNECT", "TRACE", "TRACK"].includes(method.toUpperCase())) throw new g.DOMException("open: the method " + method + " is forbidden", "SecurityError");
      if (["DELETE", "GET", "HEAD", "OPTIONS", "POST", "PUT"].includes(method.toUpperCase())) method = method.toUpperCase();
      let u;
      try { u = new URL(String(url), baseUrl()); } catch (e) { throw new g.DOMException("open: '" + url + "' is not a URL", "SyntaxError"); }
      const isAsync = arguments.length < 3 ? true : !!async;
      if (!isAsync && (this.__timeout !== 0 || this.__rtype !== "")) throw new g.DOMException("open: a synchronous request with a timeout or a responseType", "InvalidAccessError");
      if (u.host) {
        if (username !== undefined && username !== null) u.username = String(username);
        if (password !== undefined && password !== null) u.password = String(password);
      }
      this.__gen++;
      if (this.__cancel) { this.__cancel(); this.__cancel = null; }
      this.__sending = false; this.__method = method; this.__url = u.href; this.__async = isAsync;
      this.__headers = []; this.__res = null; this.__cache = null;
      if (this.__state !== 1) this.__ready(1);
    }
    setRequestHeader(name, value) {
      if (arguments.length < 2) throw new TypeError("setRequestHeader: a name and a value are needed");
      name = byteString(name, "setRequestHeader"); value = byteString(value, "setRequestHeader");
      if (this.__state !== 1 || this.__sending) throw new g.DOMException("setRequestHeader: not opened", "InvalidStateError");
      value = httpTrim(value);
      if (!tokenRe.test(name)) throw new g.DOMException("setRequestHeader: '" + name + "' is not a header name", "SyntaxError");
      if (/[\0\r\n]/.test(value)) throw new g.DOMException("setRequestHeader: a value with NUL, CR or LF", "SyntaxError");
      if (forbiddenRequestHeader(name, value)) return;
      const e = this.__headers.find(([k]) => k.toLowerCase() === name.toLowerCase());
      if (e) e[1] = e[1] + ", " + value; else this.__headers.push([name, value]);
    }
    get timeout() { return this.__timeout; }
    set timeout(v) {
      if (!this.__async && this.__state === 1) throw new g.DOMException("timeout: a synchronous request", "InvalidAccessError");
      this.__timeout = Number(v) >>> 0;
      // under way: measured from send() still
      if (this.__sending && this.__async && this.__rearm) this.__rearm();
    }
    get withCredentials() { return this.__cred; }
    set withCredentials(v) {
      if ((this.__state !== 0 && this.__state !== 1) || this.__sending) throw new g.DOMException("withCredentials: sent already", "InvalidStateError");
      this.__cred = !!v;
    }
    send(body = null) {
      if (this.__state !== 1 || this.__sending) throw new g.DOMException("send: not opened, or sent already", "InvalidStateError");
      if (this.__method === "GET" || this.__method === "HEAD") body = null;
      const hs = new Headers(this.__headers);
      let bytes = null;
      if (body !== null && body !== undefined) {
        if (body instanceof Document) {
          bytes = utf8Of(new XMLSerializer().serializeToString(body));
          if (!hs.has("content-type")) hs.append("content-type", body.contentType === "text/html" ? "text/html;charset=UTF-8" : "application/xml;charset=UTF-8");
        } else {
          const b = extractBody(body);
          bytes = b.bytes;
          if (hs.has("content-type")) {
            // a string's or a document's charset is UTF-8, whatever the author said
            if (typeof body === "string") hs.set("content-type", hs.get("content-type").replace(/charset=[^;]*/i, "charset=UTF-8"));
          } else if (b.type !== null) hs.append("content-type", b.type);
        }
      }
      this.__sending = true;
      const uploadDone = bytes === null;
      const gen = this.__gen;
      if (!this.__async) {
        const syncStart = typeof g.performance === "object" ? g.performance.now() : 0;
        try { this.__res = request(this.__method, this.__url, hs, bytes, xhrMode(this), true); }
        catch (e) { this.__res = null; this.__sending = false; this.__ready(4); throw new g.DOMException("send: " + (e && e.message), "NetworkError"); }
        const r = this.__res;
        if (r && g.__perfResource) g.__perfResource(r.url, "xmlhttprequest", syncStart, { status: r.status, size: r.body ? r.body.length : 0 });
        this.__sending = false; this.__cache = null;
        this.__ready(4);
        progress(this, "load", this.__res.body.length, this.__res.body.length);
        progress(this, "loadend", this.__res.body.length, this.__res.body.length);
        return;
      }
      progress(this, "loadstart", 0, 0);
      if (!uploadDone && hasListeners(this.__upload)) progress(this.__upload, "loadstart", 0, bytes.length);
      if (this.__state !== 1 || !this.__sending || gen !== this.__gen) return;
      let timer = 0;
      const started = Date.now();
      const expire = () => { if (gen !== this.__gen) return; this.__gen++; if (this.__cancel) this.__cancel(); this.__fail("timeout", uploadDone); };
      this.__rearm = () => {
        g.clearTimeout(timer); timer = 0;
        if (this.__timeout) timer = g.setTimeout(expire, Math.max(0, started + this.__timeout - Date.now()));
      };
      this.__rearm();
      const perfStart = typeof g.performance === "object" ? g.performance.now() : 0;
      this.__cancel = requestAsync(this.__method, this.__url, hs, bytes, xhrMode(this), (err, r) => {
        if (gen !== this.__gen) return;
        if (!err && r && g.__perfResource) g.__perfResource(r.url, "xmlhttprequest", perfStart, { status: r.status, size: r.body ? r.body.length : 0 });
        g.clearTimeout(timer);
        this.__cancel = null;
        // (a cut body: a network error, XHR's)
        if (err || r.truncated) { this.__fail("error", uploadDone); return; }
        if (!uploadDone && hasListeners(this.__upload)) {
          progress(this.__upload, "progress", bytes.length, bytes.length);
          progress(this.__upload, "load", bytes.length, bytes.length);
          progress(this.__upload, "loadend", bytes.length, bytes.length);
        }
        this.__res = r; this.__cache = null;
        this.__ready(2);
        if (gen !== this.__gen) return;
        this.__ready(3);
        const n = r.body.length;
        progress(this, "progress", n, n);
        if (gen !== this.__gen) return;
        this.__sending = false;
        this.__ready(4);
        progress(this, "load", n, n);
        progress(this, "loadend", n, n);
      });
    }
    // a request error (the XHR Standard's): done, the event, loadend
    __fail(type, uploadDone) {
      this.__res = null; this.__sending = false;
      this.__ready(4);
      if (!uploadDone) { progress(this.__upload, type, 0, 0); progress(this.__upload, "loadend", 0, 0); }
      progress(this, type, 0, 0);
      progress(this, "loadend", 0, 0);
    }
    abort() {
      this.__gen++;
      if (this.__cancel) { this.__cancel(); this.__cancel = null; }
      if ((this.__state === 1 && this.__sending) || this.__state === 2 || this.__state === 3) this.__fail("abort", true);
      if (this.__state === 4) { this.__state = 0; this.__res = null; }
    }
    get responseURL() { return this.__res ? this.__res.url.split("#")[0] : ""; }
    get status() { return this.__res ? this.__res.status : 0; }
    get statusText() { return this.__res ? this.__res.statusText : ""; }
    getResponseHeader(name) {
      if (!this.__res || this.__state < 2) return null;
      const n = String(name).toLowerCase();
      if (n === "set-cookie" || n === "set-cookie2") return null;
      const vs = this.__res.headers.__list.filter(([k]) => k.toLowerCase() === n).map(([, v]) => v);
      return vs.length ? vs.join(", ") : null;
    }
    getAllResponseHeaders() {
      if (!this.__res || this.__state < 2) return "";
      return this.__res.headers.__sorted().filter(([k]) => k !== "set-cookie" && k !== "set-cookie2").map(([k, v]) => k + ": " + v + "\r\n").join("");
    }
    overrideMimeType(m) {
      if (this.__state === 3 || this.__state === 4) throw new g.DOMException("overrideMimeType: loading already", "InvalidStateError");
      const p = mimeOf(m);
      this.__override = /^[^\s\/]+\/[^\s\/]+$/.test(p.essence) ? String(m) : "application/octet-stream";
    }
    get responseType() { return this.__rtype; }
    set responseType(v) {
      v = String(v);
      if (!["", "arraybuffer", "blob", "document", "json", "text"].includes(v)) return;
      if (this.__state === 3 || this.__state === 4) throw new g.DOMException("responseType: loading already", "InvalidStateError");
      if (!this.__async && this.__state === 1) throw new g.DOMException("responseType: a synchronous request", "InvalidAccessError");
      this.__rtype = v;
    }
    // the final MIME type: the override's, else the answer's content-type
    __mime() { return mimeOf(this.__override || (this.__res && this.__res.headers.get("content-type")) || "text/xml"); }
    __text() {
      if (!this.__res) return "";
      if (this.__cache && "text" in this.__cache) return this.__cache.text;
      const m = this.__mime();
      let label = m.charset || "utf-8";
      let dec;
      try { dec = new TextDecoder(label); } catch (e) { dec = new TextDecoder("utf-8"); }
      const t = dec.decode(this.__res.body);
      (this.__cache || (this.__cache = {})).text = t;
      return t;
    }
    __document() {
      if (!this.__res) return null;
      const m = this.__mime();
      const html = m.essence === "text/html", xml = m.essence === "text/xml" || m.essence === "application/xml" || m.essence.endsWith("+xml");
      if (!(html && this.__rtype === "document") && !xml) return null;
      if (this.__cache && "doc" in this.__cache) return this.__cache.doc;
      const d = new DOMParser().parseFromString(this.__text(), html ? "text/html" : "application/xml");
      const out = d && d.documentElement && d.documentElement.localName === "parsererror" ? null : d;
      if (out) out.__url = this.__res.url;
      (this.__cache || (this.__cache = {})).doc = out;
      return out;
    }
    get response() {
      const t = this.__rtype;
      if (t === "" || t === "text") return this.__state === 3 || this.__state === 4 ? this.__text() : "";
      if (this.__state !== 4 || !this.__res) return null;
      const c = this.__cache || (this.__cache = {});
      if ("obj" in c) return c.obj;
      if (t === "arraybuffer") c.obj = this.__res.body.slice().buffer;
      else if (t === "blob") c.obj = new Blob([this.__res.body], { type: this.__override ? this.__mime().essence : (this.__res.headers.get("content-type") || "") });
      else if (t === "document") c.obj = this.__document();
      else { try { c.obj = JSON.parse(new TextDecoder().decode(this.__res.body)); } catch (e) { c.obj = null; } }
      return c.obj;
    }
    get responseText() {
      if (this.__rtype !== "" && this.__rtype !== "text") throw new g.DOMException("responseText: the responseType is " + this.__rtype, "InvalidStateError");
      return this.__state === 3 || this.__state === 4 ? this.__text() : "";
    }
    get responseXML() {
      if (this.__rtype !== "" && this.__rtype !== "document") throw new g.DOMException("responseXML: the responseType is " + this.__rtype, "InvalidStateError");
      return this.__state === 4 ? this.__document() : null;
    }
  }
  for (const [k, v] of [["UNSENT", 0], ["OPENED", 1], ["HEADERS_RECEIVED", 2], ["LOADING", 3], ["DONE", 4]]) {
    Object.defineProperty(XMLHttpRequest, k, { value: v, enumerable: true });
    Object.defineProperty(XMLHttpRequest.prototype, k, { value: v, enumerable: true });
  }
  Object.assign(g, { XMLHttpRequestEventTarget, XMLHttpRequestUpload });
  // ---- the Streams Standard: readable, writable and transform streams,
  // their readers, writers and controllers, pipes, tee, queuing
  // strategies (byte streams: their chunks Uint8Arrays; a BYOB reader
  // reads into the view it is given) ----
  const promiseParts = () => { let resolve, reject; const promise = new Promise((a, b) => { resolve = a; reject = b; }); return { promise, resolve, reject }; };
  const markHandled = p => { p.catch(() => {}); return p; };
  const sizeOf = (strategy) => {
    if (strategy && strategy.size !== undefined && typeof strategy.size !== "function") throw new TypeError("a strategy's size is not a function");
    return strategy && typeof strategy.size === "function" ? strategy.size : () => 1;
  };
  const hwmOf = (strategy, d) => {
    const h = strategy && strategy.highWaterMark !== undefined ? Number(strategy.highWaterMark) : d;
    if (Number.isNaN(h) || h < 0) throw new RangeError("a strategy's highWaterMark is not a non-negative number");
    return h;
  };
  class CountQueuingStrategy {
    constructor(init) { if (!init || init.highWaterMark === undefined) throw new TypeError("CountQueuingStrategy: a highWaterMark"); this.__hwm = Number(init.highWaterMark); }
    get highWaterMark() { return this.__hwm; }
    get size() { return function size() { return 1; }; }
  }
  class ByteLengthQueuingStrategy {
    constructor(init) { if (!init || init.highWaterMark === undefined) throw new TypeError("ByteLengthQueuingStrategy: a highWaterMark"); this.__hwm = Number(init.highWaterMark); }
    get highWaterMark() { return this.__hwm; }
    get size() { return function size(chunk) { return chunk.byteLength; }; }
  }

  // ReadableStream
  class ReadableStreamDefaultController {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get desiredSize() { return rsDesired(this); }
    close() {
      if (!rsCanClose(this)) throw new TypeError("close: the stream cannot be closed");
      this.__closeRequested = true;
      if (!this.__queue.length) { rsClearAlgorithms(this); rsClose(this.__stream); }
    }
    enqueue(chunk) {
      if (!rsCanClose(this)) throw new TypeError("enqueue: the stream cannot take chunks");
      const s = this.__stream;
      if (this.__byob && !ArrayBuffer.isView(chunk)) throw new TypeError("enqueue: a byte stream's chunk is an ArrayBufferView");
      if (s.__reader && s.__reader.__reads && s.__reader.__reads.length) {
        const r = s.__reader.__reads.shift();
        r.resolve({ value: chunk, done: false });
      } else {
        let size;
        try { size = this.__size(chunk); } catch (e) { rsError(this, e); throw e; }
        if (!(size >= 0) || size === Infinity) { const e = new RangeError("enqueue: a chunk's size is not a finite non-negative number"); rsError(this, e); throw e; }
        this.__queue.push({ chunk, size }); this.__total += size;
      }
      rsPull(this);
    }
    error(e) { rsError(this, e); }
  }
  class ReadableByteStreamController extends ReadableStreamDefaultController {
    get byobRequest() { return null; }
  }
  const rsCanClose = c => !c.__closeRequested && c.__stream.__state === "readable";
  const rsDesired = c => {
    const st = c.__stream.__state;
    if (st === "errored") return null;
    if (st === "closed") return 0;
    return c.__hwm - c.__total;
  };
  const rsClearAlgorithms = c => { c.__pullAlg = null; c.__cancelAlg = null; c.__size = () => 1; };
  function rsError(c, e) {
    const s = c.__stream;
    if (s.__state !== "readable") return;
    c.__queue = []; c.__total = 0; rsClearAlgorithms(c);
    s.__state = "errored"; s.__storedError = e;
    const r = s.__reader;
    if (!r) return;
    r.__closed.reject(e); markHandled(r.__closed.promise);
    for (const q of r.__reads || []) q.reject(e);
    r.__reads = [];
    for (const q of r.__intos || []) q.reject(e);
    r.__intos = [];
  }
  function rsClose(s) {
    if (s.__state !== "readable") return;
    s.__state = "closed";
    const r = s.__reader;
    if (!r) return;
    r.__closed.resolve();
    for (const q of r.__reads || []) q.resolve({ value: undefined, done: true });
    r.__reads = [];
    for (const q of r.__intos || []) q.resolve({ value: q.view ? new q.view.constructor(q.view.buffer, q.view.byteOffset, 0) : undefined, done: true });
    r.__intos = [];
  }
  function rsShouldPull(c) {
    const s = c.__stream;
    if (!rsCanClose(c) || !c.__started) return false;
    if (s.__reader && ((s.__reader.__reads && s.__reader.__reads.length) || (s.__reader.__intos && s.__reader.__intos.length))) return true;
    return rsDesired(c) > 0;
  }
  function rsPull(c) {
    if (!rsShouldPull(c)) return;
    if (c.__pulling) { c.__pullAgain = true; return; }
    c.__pulling = true;
    let p;
    try { p = Promise.resolve(c.__pullAlg ? c.__pullAlg(c) : undefined); } catch (e) { p = Promise.reject(e); }
    p.then(() => { c.__pulling = false; if (c.__pullAgain) { c.__pullAgain = false; rsPull(c); } }, e => rsError(c, e));
  }
  function rsSetup(s, source, hwm, size, bytes) {
    internal = true;
    let c; try { c = bytes ? new ReadableByteStreamController() : new ReadableStreamDefaultController(); } finally { internal = false; }
    Object.assign(c, { __stream: s, __queue: [], __total: 0, __started: false, __closeRequested: false, __pulling: false,
                       __pullAgain: false, __hwm: hwm, __size: size, __byob: bytes });
    c.__pullAlg = source.pull ? (ctl => source.pull.call(source.__self || source, ctl)) : null;
    c.__cancelAlg = source.cancel ? (r => source.cancel.call(source.__self || source, r)) : null;
    s.__controller = c;
    let started;
    try { started = source.start ? source.start.call(source.__self || source, c) : undefined; } catch (e) { throw e; }
    Promise.resolve(started).then(() => { c.__started = true; rsPull(c); }, e => rsError(c, e));
  }
  class ReadableStream {
    constructor(underlying = undefined, strategy = {}) {
      const src = underlying === undefined || underlying === null ? {} : underlying;
      if (typeof src !== "object" && typeof src !== "function") throw new TypeError("ReadableStream: the source is not an object");
      for (const k of ["start", "pull", "cancel"]) if (src[k] !== undefined && typeof src[k] !== "function") throw new TypeError("ReadableStream: " + k + " is not a function");
      this.__state = "readable"; this.__reader = null; this.__storedError = undefined; this.__disturbed = false;
      const type = src.type === undefined ? undefined : String(src.type);
      if (type !== undefined && type !== "bytes") throw new TypeError("ReadableStream: the type " + type);
      if (type === "bytes" && strategy && strategy.size !== undefined) throw new RangeError("ReadableStream: a byte stream has no size");
      const source = { start: src.start, pull: src.pull, cancel: src.cancel, __self: src };
      rsSetup(this, source, hwmOf(strategy, type === "bytes" ? 0 : 1), type === "bytes" ? (ch => ch.byteLength) : sizeOf(strategy), type === "bytes");
    }
    get locked() { return this.__reader !== null; }
    cancel(reason) {
      if (this.__reader) return Promise.reject(new TypeError("cancel: the stream is locked"));
      return rsCancel(this, reason);
    }
    getReader(options = {}) {
      const mode = options && options.mode !== undefined ? String(options.mode) : undefined;
      if (mode === "byob") {
        if (!this.__controller.__byob) throw new TypeError("getReader: a BYOB reader needs a byte stream");
        return makeReader(ReadableStreamBYOBReader, this);
      }
      if (mode !== undefined) throw new TypeError("getReader: the mode " + mode);
      return makeReader(ReadableStreamDefaultReader, this);
    }
    pipeThrough(transform, options = {}) {
      if (!transform || !(transform.readable instanceof ReadableStream) || !(transform.writable instanceof WritableStream))
        throw new TypeError("pipeThrough: not a { readable, writable } pair");
      if (this.locked) throw new TypeError("pipeThrough: the stream is locked");
      if (transform.writable.locked) throw new TypeError("pipeThrough: the writable is locked");
      markHandled(pipe(this, transform.writable, options));
      return transform.readable;
    }
    pipeTo(dest, options = {}) {
      if (!(dest instanceof WritableStream)) return Promise.reject(new TypeError("pipeTo: not a WritableStream"));
      if (this.locked) return Promise.reject(new TypeError("pipeTo: the stream is locked"));
      if (dest.locked) return Promise.reject(new TypeError("pipeTo: the destination is locked"));
      return pipe(this, dest, options || {});
    }
    tee() {
      const reader = this.getReader();
      let canceled = [false, false], reasons = [], reading = false, cancelDone = promiseParts();
      let branches;
      const pullAlg = () => {
        if (reading) return Promise.resolve();
        reading = true;
        reader.read().then(({ value, done }) => {
          reading = false;
          if (done) { for (let i = 0; i < 2; i++) if (!canceled[i]) branches[i].__controller.close(); cancelDone.resolve(); return; }
          for (let i = 0; i < 2; i++) if (!canceled[i]) branches[i].__controller.enqueue(value);
        }, e => { reading = false; for (let i = 0; i < 2; i++) rsError(branches[i].__controller, e); cancelDone.resolve(); });
        return Promise.resolve();
      };
      const cancelOf = i => reason => {
        canceled[i] = true; reasons[i] = reason;
        if (canceled[0] && canceled[1]) rsCancel(this, reasons).then(cancelDone.resolve, cancelDone.reject);
        return cancelDone.promise;
      };
      branches = [0, 1].map(i => new ReadableStream({ pull: pullAlg, cancel: cancelOf(i) }, { highWaterMark: 0 }));
      reader.closed.catch(e => { for (const b of branches) rsError(b.__controller, e); cancelDone.resolve(); });
      return branches;
    }
    values(options = {}) {
      const reader = this.getReader(), prevent = !!(options && options.preventCancel);
      const it = {
        next() { return reader.read().then(r => { if (r.done) reader.releaseLock(); return r; }, e => { reader.releaseLock(); throw e; }); },
        return(value) {
          if (!prevent) { const p = reader.cancel(value); reader.releaseLock(); return p.then(() => ({ value, done: true })); }
          reader.releaseLock(); return Promise.resolve({ value, done: true });
        },
        [Symbol.asyncIterator]() { return this; },
      };
      return it;
    }
    [Symbol.asyncIterator](options) { return this.values(options); }
    static from(iterable) {
      const it = iterable && typeof iterable[Symbol.asyncIterator] === "function" ? iterable[Symbol.asyncIterator]()
        : iterable && typeof iterable[Symbol.iterator] === "function" ? iterable[Symbol.iterator]() : null;
      if (!it) throw new TypeError("ReadableStream.from: not an iterable");
      return new ReadableStream({
        pull(c) { return Promise.resolve(it.next()).then(r => { if (typeof r !== "object" || r === null) throw new TypeError("from: a result is not an object"); if (r.done) c.close(); else return Promise.resolve(r.value).then(v => c.enqueue(v)); }); },
        cancel(reason) { return typeof it.return === "function" ? Promise.resolve(it.return(reason)).then(r => { if (typeof r !== "object" || r === null) throw new TypeError("from: return's result is not an object"); }) : undefined; },
      }, { highWaterMark: 0 });
    }
  }
  function rsCancel(s, reason) {
    s.__disturbed = true;
    if (s.__state === "closed") return Promise.resolve();
    if (s.__state === "errored") return Promise.reject(s.__storedError);
    rsClose(s);
    const c = s.__controller;
    c.__queue = []; c.__total = 0;
    let p;
    try { p = Promise.resolve(c.__cancelAlg ? c.__cancelAlg(reason) : undefined); } catch (e) { p = Promise.reject(e); }
    rsClearAlgorithms(c);
    return p.then(() => undefined);
  }
  function makeReader(C, s) {
    if (s.__reader) throw new TypeError("getReader: the stream is locked");
    internal = true;
    let r; try { r = new C(s); } finally { internal = false; }
    return r;
  }
  class ReadableStreamGenericReader {
    __init(s) {
      if (!(s instanceof ReadableStream)) throw new TypeError("a reader needs a ReadableStream");
      if (s.__reader) throw new TypeError("the stream is locked");
      this.__stream = s; s.__reader = this; this.__closed = promiseParts(); this.__reads = []; this.__intos = [];
      if (s.__state === "closed") this.__closed.resolve();
      else if (s.__state === "errored") { this.__closed.reject(s.__storedError); markHandled(this.__closed.promise); }
    }
    get closed() { return this.__closed.promise; }
    cancel(reason) {
      if (!this.__stream) return Promise.reject(new TypeError("cancel: the reader is released"));
      return rsCancel(this.__stream, reason);
    }
    releaseLock() {
      const s = this.__stream;
      if (!s) return;
      const e = new TypeError("the reader was released");
      if (s.__state === "readable") this.__closed.reject(e); else this.__closed = { promise: Promise.reject(e) };
      markHandled(this.__closed.promise);
      for (const q of this.__reads) q.reject(e);
      for (const q of this.__intos) q.reject(e);
      this.__reads = []; this.__intos = [];
      s.__reader = null; this.__stream = null;
    }
  }
  class ReadableStreamDefaultReader extends ReadableStreamGenericReader {
    constructor(s) { super(); this.__init(s); }
    read() {
      const s = this.__stream;
      if (!s) return Promise.reject(new TypeError("read: the reader is released"));
      s.__disturbed = true;
      if (s.__state === "closed") return Promise.resolve({ value: undefined, done: true });
      if (s.__state === "errored") return Promise.reject(s.__storedError);
      const c = s.__controller;
      if (c.__queue.length) {
        const { chunk, size } = c.__queue.shift();
        c.__total -= size;
        if (c.__closeRequested && !c.__queue.length) { rsClearAlgorithms(c); rsClose(s); }
        else rsPull(c);
        return Promise.resolve({ value: chunk, done: false });
      }
      const q = promiseParts();
      this.__reads.push(q);
      rsPull(c);
      return q.promise;
    }
  }
  // (the default reader's read, as it is before WebIDL's brand checks
  // wrap it: a BYOB reader reads through it, its this not a default reader)
  const defaultReaderRead = ReadableStreamDefaultReader.prototype.read;
  class ReadableStreamBYOBReader extends ReadableStreamGenericReader {
    constructor(s) {
      super();
      if (!(s instanceof ReadableStream) || !s.__controller.__byob) throw new TypeError("ReadableStreamBYOBReader: not a byte stream");
      this.__init(s);
    }
    // a chunk's bytes into the view (the rest kept for the next read)
    read(view) {
      if (!ArrayBuffer.isView(view)) return Promise.reject(new TypeError("read: not an ArrayBufferView"));
      if (view.byteLength === 0) return Promise.reject(new TypeError("read: an empty view"));
      const s = this.__stream;
      if (!s) return Promise.reject(new TypeError("read: the reader is released"));
      const take = chunk => {
        const src = new Uint8Array(chunk.buffer, chunk.byteOffset, chunk.byteLength);
        const n = Math.min(src.length, view.byteLength);
        new Uint8Array(view.buffer, view.byteOffset, n).set(src.subarray(0, n));
        if (n < src.length) s.__controller.__queue.unshift({ chunk: src.subarray(n), size: src.length - n });
        return { value: new view.constructor(view.buffer, view.byteOffset, n / (view.BYTES_PER_ELEMENT || 1)), done: false };
      };
      return defaultReaderRead.call(this).then(r => r.done ? { value: new view.constructor(view.buffer, view.byteOffset, 0), done: true } : take(r.value));
    }
  }

  // WritableStream
  class WritableStreamDefaultController {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get signal() { return this.__abort.signal; }
    error(e) { if (this.__stream.__state === "writable") wsErrorController(this, e); }
  }
  function wsErrorController(c, e) { wsClear(c); wsStartErroring(c.__stream, e); }
  const wsClear = c => { c.__writeAlg = null; c.__closeAlg = null; c.__abortAlg = null; c.__size = () => 1; };
  function wsStartErroring(s, e) {
    s.__state = "erroring"; s.__storedError = e;
    const w = s.__writer;
    if (w) wsWriterEnsureReadyRejected(w, e);
    if (!s.__inFlightWrite && !s.__inFlightClose && s.__controller.__started) wsFinishErroring(s);
  }
  function wsFinishErroring(s) {
    s.__state = "errored";
    for (const q of s.__writeReqs) q.reject(s.__storedError);
    s.__writeReqs = [];
    const ab = s.__pendingAbort;
    if (!ab) { wsRejectCloseAndClosed(s); return; }
    s.__pendingAbort = null;
    if (ab.wasAlreadyErroring) { ab.reject(s.__storedError); wsRejectCloseAndClosed(s); return; }
    let p;
    try { p = Promise.resolve(s.__controller.__abortAlg ? s.__controller.__abortAlg(ab.reason) : undefined); } catch (e) { p = Promise.reject(e); }
    wsClear(s.__controller);
    p.then(() => { ab.resolve(); wsRejectCloseAndClosed(s); }, e => { ab.reject(e); wsRejectCloseAndClosed(s); });
  }
  function wsRejectCloseAndClosed(s) {
    if (s.__closeReq) { s.__closeReq.reject(s.__storedError); s.__closeReq = null; }
    const w = s.__writer;
    if (w) { w.__closed.reject(s.__storedError); markHandled(w.__closed.promise); }
  }
  function wsWriterEnsureReadyRejected(w, e) {
    if (w.__readySettled) w.__ready = Object.assign(promiseParts(), {});
    w.__ready.reject(e); markHandled(w.__ready.promise); w.__readySettled = true;
  }
  function wsBackpressure(s) {
    const c = s.__controller, bp = c.__hwm - c.__total <= 0;
    if (bp !== s.__backpressure && s.__state === "writable" && s.__writer) {
      const w = s.__writer;
      if (bp) { w.__ready = promiseParts(); w.__readySettled = false; } else { w.__ready.resolve(); w.__readySettled = true; }
    }
    s.__backpressure = bp;
  }
  function wsAdvance(c) {
    const s = c.__stream;
    if (!c.__started || s.__inFlightWrite) return;
    if (s.__state === "erroring") { wsFinishErroring(s); return; }
    if (!c.__queue.length) return;
    const head = c.__queue[0];
    if (head.close) {
      c.__queue.shift();
      s.__inFlightClose = s.__closeReq; s.__closeReq = null;
      let p;
      try { p = Promise.resolve(c.__closeAlg ? c.__closeAlg() : undefined); } catch (e) { p = Promise.reject(e); }
      wsClear(c);
      p.then(() => {
        s.__inFlightClose.resolve(); s.__inFlightClose = null;
        if (s.__state === "erroring") { s.__storedError = undefined; if (s.__pendingAbort) { s.__pendingAbort.resolve(); s.__pendingAbort = null; } }
        s.__state = "closed";
        if (s.__writer) s.__writer.__closed.resolve();
      }, e => {
        s.__inFlightClose.reject(e); s.__inFlightClose = null;
        if (s.__pendingAbort) { s.__pendingAbort.reject(e); s.__pendingAbort = null; }
        wsDealWithRejection(s, e);
      });
      return;
    }
    s.__inFlightWrite = s.__writeReqs.shift();
    let p;
    try { p = Promise.resolve(c.__writeAlg ? c.__writeAlg(head.chunk) : undefined); } catch (e) { p = Promise.reject(e); }
    p.then(() => {
      s.__inFlightWrite.resolve(); s.__inFlightWrite = null;
      c.__queue.shift(); c.__total -= head.size;
      if (!wsCloseQueuedOrInFlight(s) && s.__state === "writable") wsBackpressure(s);
      wsAdvance(c);
    }, e => {
      s.__inFlightWrite.reject(e); s.__inFlightWrite = null;
      if (s.__state === "writable") wsClear(c);
      wsDealWithRejection(s, e);
    });
  }
  const wsCloseQueuedOrInFlight = s => !!(s.__closeReq || s.__inFlightClose);
  function wsDealWithRejection(s, e) { if (s.__state === "writable") { wsStartErroring(s, e); return; } wsFinishErroring(s); }
  function wsAbort(s, reason) {
    if (s.__state === "closed" || s.__state === "errored") return Promise.resolve();
    s.__controller.__abort.abort(reason);
    if (s.__state === "closed" || s.__state === "errored") return Promise.resolve();
    if (s.__pendingAbort) return s.__pendingAbort.promise;
    const was = s.__state === "erroring";
    const ab = Object.assign(promiseParts(), { reason: was ? undefined : reason, wasAlreadyErroring: was });
    s.__pendingAbort = ab;
    if (!was) wsStartErroring(s, reason);
    return ab.promise;
  }
  function wsClose(s) {
    if (s.__state === "closed" || s.__state === "errored") return Promise.reject(new TypeError("close: the stream is closed or errored"));
    const q = promiseParts();
    s.__closeReq = q;
    const w = s.__writer;
    if (w && s.__backpressure && s.__state === "writable") { w.__ready.resolve(); w.__readySettled = true; }
    s.__controller.__queue.push({ close: true, size: 0 });
    wsAdvance(s.__controller);
    return q.promise;
  }
  class WritableStream {
    constructor(sink = undefined, strategy = {}) {
      const s = sink === undefined || sink === null ? {} : sink;
      if (typeof s !== "object" && typeof s !== "function") throw new TypeError("WritableStream: the sink is not an object");
      if (s.type !== undefined) throw new RangeError("WritableStream: a type");
      for (const k of ["start", "write", "close", "abort"]) if (s[k] !== undefined && typeof s[k] !== "function") throw new TypeError("WritableStream: " + k + " is not a function");
      Object.assign(this, { __state: "writable", __storedError: undefined, __writer: null, __writeReqs: [], __inFlightWrite: null,
                            __closeReq: null, __inFlightClose: null, __pendingAbort: null, __backpressure: false });
      internal = true;
      let c; try { c = new WritableStreamDefaultController(); } finally { internal = false; }
      Object.assign(c, { __stream: this, __queue: [], __total: 0, __started: false, __hwm: hwmOf(strategy, 1), __size: sizeOf(strategy),
                         __abort: new AbortController() });
      c.__writeAlg = s.write ? (ch => s.write.call(s, ch, c)) : null;
      c.__closeAlg = s.close ? (() => s.close.call(s)) : null;
      c.__abortAlg = s.abort ? (r => s.abort.call(s, r)) : null;
      this.__controller = c;
      wsBackpressure(this);
      const started = s.start ? s.start.call(s, c) : undefined;
      Promise.resolve(started).then(() => { c.__started = true; wsAdvance(c); }, e => { c.__started = true; wsDealWithRejection(this, e); });
    }
    get locked() { return this.__writer !== null; }
    abort(reason) { if (this.locked) return Promise.reject(new TypeError("abort: the stream is locked")); return wsAbort(this, reason); }
    close() {
      if (this.locked) return Promise.reject(new TypeError("close: the stream is locked"));
      if (wsCloseQueuedOrInFlight(this)) return Promise.reject(new TypeError("close: closing already"));
      return wsClose(this);
    }
    getWriter() {
      if (this.__writer) throw new TypeError("getWriter: the stream is locked");
      return new WritableStreamDefaultWriter(this);
    }
  }
  class WritableStreamDefaultWriter {
    constructor(s) {
      if (!(s instanceof WritableStream)) throw new TypeError("WritableStreamDefaultWriter: not a WritableStream");
      if (s.__writer) throw new TypeError("the stream is locked");
      this.__stream = s; s.__writer = this;
      this.__ready = promiseParts(); this.__closed = promiseParts(); this.__readySettled = false;
      const st = s.__state;
      if (st === "writable") { if (!wsCloseQueuedOrInFlight(s) && s.__backpressure) {} else { this.__ready.resolve(); this.__readySettled = true; } }
      else if (st === "erroring") { this.__ready.reject(s.__storedError); markHandled(this.__ready.promise); this.__readySettled = true; }
      else if (st === "closed") { this.__ready.resolve(); this.__readySettled = true; this.__closed.resolve(); }
      else { this.__ready.reject(s.__storedError); markHandled(this.__ready.promise); this.__closed.reject(s.__storedError); markHandled(this.__closed.promise); this.__readySettled = true; }
    }
    get closed() { return this.__closed.promise; }
    get ready() { return this.__ready.promise; }
    get desiredSize() {
      const s = this.__stream;
      if (!s) throw new TypeError("desiredSize: the writer is released");
      if (s.__state === "errored" || s.__state === "erroring") return null;
      if (s.__state === "closed") return 0;
      return s.__controller.__hwm - s.__controller.__total;
    }
    abort(reason) { if (!this.__stream) return Promise.reject(new TypeError("abort: released")); return wsAbort(this.__stream, reason); }
    close() {
      const s = this.__stream;
      if (!s) return Promise.reject(new TypeError("close: released"));
      if (wsCloseQueuedOrInFlight(s)) return Promise.reject(new TypeError("close: closing already"));
      return wsClose(s);
    }
    releaseLock() {
      const s = this.__stream;
      if (!s) return;
      const e = new TypeError("the writer was released");
      wsWriterEnsureReadyRejected(this, e);
      this.__closed = promiseParts(); this.__closed.reject(e); markHandled(this.__closed.promise);
      s.__writer = null; this.__stream = null;
    }
    write(chunk) {
      const s = this.__stream;
      if (!s) return Promise.reject(new TypeError("write: released"));
      const c = s.__controller;
      let size;
      try { size = c.__size(chunk); } catch (e) { if (s.__state === "writable") wsErrorController(c, e); return Promise.reject(e); }
      if (s.__state === "errored" || s.__state === "erroring") return Promise.reject(s.__storedError);
      if (wsCloseQueuedOrInFlight(s) || s.__state === "closed") return Promise.reject(new TypeError("write: the stream is closing or closed"));
      const q = promiseParts();
      s.__writeReqs.push(q);
      c.__queue.push({ chunk, size }); c.__total += size;
      if (!wsCloseQueuedOrInFlight(s) && s.__state === "writable") wsBackpressure(s);
      wsAdvance(c);
      return q.promise;
    }
  }
  // pipeTo: chunks read, written; the ends and errors carried as the
  // options say
  function pipe(src, dest, options) {
    const preventClose = !!options.preventClose, preventAbort = !!options.preventAbort, preventCancel = !!options.preventCancel;
    const signal = options.signal;
    if (signal !== undefined && !(signal instanceof AbortSignal)) return Promise.reject(new TypeError("pipeTo: signal is not an AbortSignal"));
    const reader = src.getReader(), writer = dest.getWriter();
    src.__disturbed = true;
    const done = promiseParts();
    let shuttingDown = false, pendingWrite = Promise.resolve();
    const finish = (isError, error) => {
      writer.releaseLock(); reader.releaseLock();
      if (signal) signal.removeEventListener("abort", onAbort);
      if (isError) done.reject(error); else done.resolve();
    };
    const shutdown = (action, isError, error) => {
      if (shuttingDown) return;
      shuttingDown = true;
      const after = () => action ? action().then(() => finish(isError, error), e => finish(true, e)) : finish(isError, error);
      pendingWrite.then(after, after);
    };
    const onAbort = () => {
      const e = signal.reason;
      const actions = [];
      if (!preventAbort) actions.push(() => dest.__state === "writable" ? wsAbort(dest, e) : Promise.resolve());
      if (!preventCancel) actions.push(() => src.__state === "readable" ? rsCancel(src, e) : Promise.resolve());
      shutdown(() => Promise.all(actions.map(a => a())), true, e);
    };
    if (signal) { if (signal.aborted) { onAbort(); return done.promise; } signal.addEventListener("abort", onAbort); }
    const loop = () => {
      if (shuttingDown) return;
      writer.ready.then(() => {
        if (shuttingDown) return;
        return reader.read().then(({ value, done: end }) => {
          if (end) {
            if (!preventClose) shutdown(() => writer.close(), false);
            else shutdown(null, false);
            return;
          }
          pendingWrite = writer.write(value).catch(() => {});
          loop();
        });
      }).catch(() => {});
    };
    reader.closed.then(() => {}, e => { if (!preventAbort) shutdown(() => wsAbort(dest, e), true, e); else shutdown(null, true, e); });
    writer.closed.then(() => {}, e => { if (!preventCancel) shutdown(() => rsCancel(src, e), true, e); else shutdown(null, true, e); });
    if (src.__state === "errored") { const e = src.__storedError; if (!preventAbort) shutdown(() => wsAbort(dest, e), true, e); else shutdown(null, true, e); }
    else if (dest.__state === "errored" || dest.__state === "erroring") { const e = dest.__storedError; if (!preventCancel) shutdown(() => rsCancel(src, e), true, e); else shutdown(null, true, e); }
    else if (src.__state === "closed") { if (!preventClose) shutdown(() => writer.close(), false); else shutdown(null, false); }
    else if (wsCloseQueuedOrInFlight(dest) || dest.__state === "closed") {
      const e = new TypeError("pipeTo: the destination is closing or closed");
      if (!preventCancel) shutdown(() => rsCancel(src, e), true, e); else shutdown(null, true, e);
    }
    else loop();
    return done.promise;
  }
  // TransformStream
  class TransformStreamDefaultController {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get desiredSize() { return rsDesired(this.__ts.__readable.__controller); }
    enqueue(chunk) {
      const rc = this.__ts.__readable.__controller;
      if (!rsCanClose(rc)) throw new TypeError("enqueue: the readable side cannot take chunks");
      try { rc.enqueue(chunk); } catch (e) { tsErrorWritable(this.__ts, e); throw this.__ts.__readable.__storedError; }
    }
    error(e) { tsError(this.__ts, e); }
    terminate() {
      const rc = this.__ts.__readable.__controller;
      if (rsCanClose(rc)) rc.close();
      tsErrorWritable(this.__ts, new TypeError("the transform stream was terminated"));
    }
  }
  function tsError(ts, e) { rsError(ts.__readable.__controller, e); tsErrorWritable(ts, e); }
  function tsErrorWritable(ts, e) { const wc = ts.__writable.__controller; if (ts.__writable.__state === "writable") wsErrorController(wc, e); }
  class TransformStream {
    constructor(transformer = undefined, writableStrategy = {}, readableStrategy = {}) {
      const t = transformer === undefined || transformer === null ? {} : transformer;
      if (t.readableType !== undefined) throw new RangeError("TransformStream: a readableType");
      if (t.writableType !== undefined) throw new RangeError("TransformStream: a writableType");
      internal = true;
      let c; try { c = new TransformStreamDefaultController(); } finally { internal = false; }
      c.__ts = this;
      const startP = promiseParts();
      this.__writable = new WritableStream({
        start: () => startP.promise,
        write: chunk => {
          let r;
          try { r = t.transform ? t.transform.call(t, chunk, c) : c.enqueue(chunk); } catch (e) { tsError(this, e); throw e; }
          return Promise.resolve(r).catch(e => { tsError(this, e); throw e; });
        },
        close: () => {
          let r;
          try { r = t.flush ? t.flush.call(t, c) : undefined; } catch (e) { tsError(this, e); throw e; }
          return Promise.resolve(r).then(() => { const rc = this.__readable.__controller; if (rsCanClose(rc)) rc.close(); },
                                         e => { tsError(this, e); throw e; });
        },
        abort: reason => {
          const r = t.cancel ? t.cancel.call(t, reason) : undefined;
          return Promise.resolve(r).then(() => rsError(this.__readable.__controller, reason));
        },
      }, writableStrategy);
      this.__readable = new ReadableStream({
        start: () => startP.promise,
        pull: () => undefined,
        cancel: reason => {
          const r = t.cancel ? t.cancel.call(t, reason) : undefined;
          return Promise.resolve(r).then(() => tsErrorWritable(this, reason));
        },
      }, readableStrategy);
      let started;
      try { started = t.start ? t.start.call(t, c) : undefined; } catch (e) { startP.reject(e); throw e; }
      startP.resolve(started);
    }
    get readable() { return this.__readable; }
    get writable() { return this.__writable; }
  }
  // TextDecoderStream, TextEncoderStream (the Encoding Standard's)
  class TextDecoderStream {
    constructor(label = "utf-8", options = {}) {
      const d = new TextDecoder(label, options);
      this.__d = d;
      const ts = new TransformStream({
        transform(chunk, c) { const t = d.decode(chunk, { stream: true }); if (t) c.enqueue(t); },
        flush(c) { const t = d.decode(); if (t) c.enqueue(t); },
      });
      this.__ts = ts;
    }
    get encoding() { return this.__d.encoding; } get fatal() { return this.__d.fatal; } get ignoreBOM() { return this.__d.ignoreBOM; }
    get readable() { return this.__ts.readable; } get writable() { return this.__ts.writable; }
  }
  class TextEncoderStream {
    constructor() {
      const e = new TextEncoder();
      let pending = "";
      this.__ts = new TransformStream({
        transform(chunk, c) {
          let s = pending + String(chunk); pending = "";
          const last = s.charCodeAt(s.length - 1);
          if (last >= 0xD800 && last <= 0xDBFF) { pending = s[s.length - 1]; s = s.slice(0, -1); }
          if (s) c.enqueue(e.encode(s));
        },
        flush(c) { if (pending) c.enqueue(e.encode("�")); },
      });
    }
    get encoding() { return "utf-8"; }
    get readable() { return this.__ts.readable; } get writable() { return this.__ts.writable; }
  }
  // bodies as streams: a Response's, a Request's, a Blob's
  const bytesStream = bytes => new ReadableStream({ type: "bytes", start(c) { if (bytes.length) c.enqueue(bytes.slice()); c.close(); } });
  // a cut body: what came, then (read past it) a network error
  const cutStream = bytes => new ReadableStream({ type: "bytes", start(c) { if (bytes.length) c.enqueue(bytes.slice()); },
    pull(c) { c.error(new TypeError("NetworkError: the body is larger than Ariadne reads")); } });
  for (const C of [Response, Request]) Object.defineProperty(C.prototype, "body", { configurable: true, get() {
    if (this.__bytes === null) return null;
    if (!this.__stream) {
      this.__stream = this.__cut ? cutStream(this.__bytes) : bytesStream(this.__bytes);
      const s = this.__stream;
      // reading it is the body's use
      Object.defineProperty(this, "__used", { configurable: true, get() { return s.__disturbed; }, set(v) { if (v) s.__disturbed = true; } });
    }
    return this.__stream;
  } });
  Blob.prototype.stream = function () { return bytesStream(this.__bytes); };
  Object.assign(g, { ReadableStream, ReadableStreamDefaultReader, ReadableStreamBYOBReader, ReadableStreamDefaultController,
    ReadableByteStreamController, WritableStream, WritableStreamDefaultWriter, WritableStreamDefaultController, TransformStream,
    TransformStreamDefaultController, CountQueuingStrategy, ByteLengthQueuingStrategy, TextDecoderStream, TextEncoderStream });

  // IntersectionObserver: an element's box against the viewport (grown by
  // rootMargin, in px), its state reported when first observed, then when
  // it changes as the page scrolls (Ariadne calls __scrolled). Thresholds:
  // the crossing of 0 (in view or not)
  const observers = new Set();
  // Intersection Observer, 3.2: IntersectionObserverEntry, what an
  // observer reports: its attributes its prototype's (as an interface's),
  // read-only, a brand check each. (The w3c polyfill, which YouTube loads,
  // takes the native observer for one only if this interface is there,
  // with intersectionRatio on its prototype; else it puts its own in its
  // place, which polls each target's ancestors' styles and boxes: some
  // 10 000 DOM calls a second while a video plays)
  const ioEntries = new WeakMap();
  const ioRect = r => r == null ? null : DOMRectReadOnly.fromRect(r);
  class IntersectionObserverEntry {
    constructor(init) {
      if (init === null || typeof init !== "object")
        throw new TypeError("IntersectionObserverEntry: an IntersectionObserverEntryInit is required");
      for (const k of ["time", "rootBounds", "boundingClientRect", "intersectionRect", "isIntersecting", "intersectionRatio", "target"])
        if (init[k] === undefined) throw new TypeError("IntersectionObserverEntry: " + k + " is required");
      ioEntries.set(this, {
        time: Number(init.time), rootBounds: ioRect(init.rootBounds),
        boundingClientRect: ioRect(init.boundingClientRect), intersectionRect: ioRect(init.intersectionRect),
        isIntersecting: !!init.isIntersecting, intersectionRatio: Number(init.intersectionRatio), target: init.target });
    }
  }
  for (const k of ["time", "rootBounds", "boundingClientRect", "intersectionRect", "isIntersecting", "intersectionRatio", "target"]) {
    const get = { [k]: function () {
      const d = ioEntries.get(this);
      if (!d) throw new TypeError("Illegal invocation");
      return d[k];
    } }[k];
    Object.defineProperty(get, "name", { value: "get " + k, configurable: true });
    Object.defineProperty(IntersectionObserverEntry.prototype, k, { get, enumerable: true, configurable: true });
  }
  Object.defineProperty(IntersectionObserverEntry.prototype, Symbol.toStringTag,
                        { value: "IntersectionObserverEntry", configurable: true });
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
      const targets = (els || [...this.__targets.keys()]).filter(el => this.__targets.has(el));
      // (their boxes in one call: a call each was most of a page's DOM
      // calls, YouTube's watch page's)
      const boxes = boxesOf(targets);
      for (let i = 0; i < targets.length; i++) {
        const el = targets[i], b = boxes[i];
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
          entries.push(new IntersectionObserverEntry({
            target: el, isIntersecting: inter, intersectionRatio: ratio,
            time: g.performance ? g.performance.now() : Date.now(),
            boundingClientRect: r, intersectionRect: inter ? r : new DOMRect(0, 0, 0, 0),
            rootBounds: new DOMRect(0, 0, v.w, v.h) }));
        }
      }
      if (entries.length) {
        try { this.__cb(entries, this); }
        catch (e) { console.error(String(e) + (e && e.stack ? "\n" + e.stack : "")); }
      }
    }
  }
  // the page laid out anew (Ariadne calls it): the observers look again,
  // as at each of the Standard's rendering updates
  g.__relaid = function () {
    if (g.__flushAutofocus) g.__flushAutofocus();
    if (!observers.size) return;
    for (const o of [...observers]) o.__check();
  };
  // the page scrolled: the observers, and scroll events (the document's,
  // bubbling to the window)
  g.__scrolled = function () {
    for (const o of [...observers]) o.__check();
    if (g.document) g.document.dispatchEvent(new Event("scroll", { bubbles: true }));
  };
  // ---- the element interfaces (the HTML Standard's): each element's
  // object is of its tag's interface, which reflects its content attributes
  // as properties (link.rel, script.async, img.loading, input.type...)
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
    // HTML's, by its local name: not in lower case (ns "u"): unknown; else
    // its own interface; a valid custom element name: HTMLElement; anything
    // else unknown (nodeName may be in upper case: the local name is not)
    if (ns === "u") return ifaces.HTMLUnknownElement || HTMLElement;
    const ln = local.toLowerCase();
    if (plainElements.has(ln)) return byTag[ln.toUpperCase()] || HTMLElement;
    return byTag[ln.toUpperCase()] || (/^[a-z][^\t\n\f\r \/>]*-[^\t\n\f\r \/>]*$/.test(ln) ? HTMLElement : ifaces.HTMLUnknownElement || HTMLElement);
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
    get() { return D("value", this.__h)[0]; },
    set(v) {
      v = v === null ? "" : String(v);
      // a file input's value: only "" (it empties the chosen files)
      if (this.localName === "input" && (this.getAttribute("type") || "").toLowerCase() === "file" && v !== "")
        throw new g.DOMException("value: a file input's value can only be emptied", "InvalidStateError");
      const old = this.localName === "select" ? null : String(D("value", this.__h)[0]);
      D("setValue", this.__h, v);
      if (old !== null) valueSetSelection(this, old);
    } });
  // the form owner (the HTML Standard's: Ariadne's form_of)
  const formOwner = cls => Object.defineProperty(cls.prototype, "form", { configurable: true, enumerable: true,
    get() { return one(D("formOwner", this.__h)); } });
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
  const imgSize = (img, v) => {
    const b = laidBoxOf(img);
    if (b) {
      const cs = typeof g.getComputedStyle === "function" ? g.getComputedStyle(img) : null;
      const pad = k => cs ? parseFloat(cs[k]) || 0 : 0;
      return Math.max(0, Math.round(v ? b[3] - b[4] - b[6] - pad("paddingTop") - pad("paddingBottom")
                                     : b[2] - b[5] - b[7] - pad("paddingLeft") - pad("paddingRight")));
    }
    // (not rendered: its width or height attribute, by the rules for
    // non-negative integers, else its picture's own size)
    const m = /^[\t\n\f\r ]*([-+]?)(\d+)/.exec(img.getAttribute(v ? "height" : "width") || "");
    if (m && !(m[1] === "-" && +m[2] > 0)) return Math.min(2147483647, parseInt(m[2], 10));
    return Number(D("imageState", img.__h)[1 + v]) || 0;
  };
  iface("HTMLImageElement", ["IMG"], [["src", "u"], ["alt", "s"], ["srcset", "s"], ["sizes", "s"], ["useMap", "s", "usemap"],
    ["isMap", "b", "ismap"], ["loading", "e", null, [["lazy", "eager"], "eager", "eager"]],
    ["decoding", "e", null, [["sync", "async", "auto"], "auto", "auto"]], ["fetchPriority", "s", "fetchpriority"], co, ref]);
  Object.defineProperties(ifaces.HTMLImageElement.prototype, {
    // the HTML Standard's: rendered, its content box's size; else its
    // picture's own (density-corrected), else 0
    width: { configurable: true, get() { return imgSize(this, 0); }, set(v) { this.setAttribute("width", String(v)); } },
    height: { configurable: true, get() { return imgSize(this, 1); }, set(v) { this.setAttribute("height", String(v)); } },
    // the current request's URL: the source Ariadne picked (a picture's
    // source, the srcset's candidate, the src)
    currentSrc: { configurable: true, enumerable: true, get() { const u = D("imageState", this.__h)[3]; return u === undefined ? this.src : u; } },
    // the image request's state, Ariadne's (its picture fetched and sized)
    complete: { configurable: true, enumerable: true, get() { return D("imageState", this.__h)[0] === "1"; } },
    naturalWidth: { configurable: true, enumerable: true, get() { return Number(D("imageState", this.__h)[1]); } },
    naturalHeight: { configurable: true, enumerable: true, get() { return Number(D("imageState", this.__h)[2]); } },
    // decode(): once the picture is in (an EncodingError if it is broken
    // or the img has none)
    decode: { configurable: true, value() {
      const broken = () => new g.DOMException("The image could not be decoded", "EncodingError");
      return new Promise((resolve, reject) => {
        const settle = () => { const st = D("imageState", this.__h); if (st[0] === "1" && Number(st[1]) > 0) resolve(); else reject(broken()); };
        if (D("imageState", this.__h)[0] === "1") { g.queueMicrotask(settle); return; }
        const done = () => { this.removeEventListener("load", done); this.removeEventListener("error", done); settle(); };
        this.addEventListener("load", done); this.addEventListener("error", done);
      });
    } } });
  iface("HTMLIFrameElement", ["IFRAME"], [["src", "u"], ["srcdoc", "s"], ["name", "s"], ["allow", "s"],
    ["allowFullscreen", "b", "allowfullscreen"], ["width", "s"], ["height", "s"], ["loading", "s"], ref]);
  // sandbox (the HTML Standard's: a DOMTokenList of the attribute, its
  // supported tokens the allow-* keywords. Ariadne does not restrict a
  // sandboxed frame yet (mynos-3a9g.78): each permission is as if given)
  const sandboxTokens = ["allow-downloads", "allow-forms", "allow-modals", "allow-orientation-lock", "allow-pointer-lock",
    "allow-popups", "allow-popups-to-escape-sandbox", "allow-presentation", "allow-same-origin", "allow-scripts",
    "allow-top-navigation", "allow-top-navigation-by-user-activation", "allow-top-navigation-to-custom-protocols"];
  Object.defineProperty(ifaces.HTMLIFrameElement.prototype, "sandbox", { configurable: true, enumerable: true,
    get() { return tokenList(this, "sandbox", sandboxTokens); },
    set(v) { this.sandbox.value = v; } });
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
        Object.defineProperty(cw, "__sharedObjects", { value: objects, configurable: true, writable: true, enumerable: false });
        for (const src of prelude()) cw.eval(src);
        cw.__init(url, +w, +h, +sid, true, g.__ctxId, this.__h, this.getAttribute("name") || "");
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
    contentDocument: { configurable: true, get() { const w = this.contentWindow; return w && !crossOriginWindows.has(w) && w.__ctxId !== undefined && w.document ? w.document : null; } } });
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
    // its selectedness (the attribute's until set)
    selected: { configurable: true, get() { return D("selected", this.__h)[0] === "1"; },
                set(v) { D("setSelected", this.__h, v ? "1" : "0"); } },
    index: { configurable: true, get() { const s = this.closest("select"); return s ? [...s.options].indexOf(this) : 0; } } });
  Object.defineProperty(option.prototype, "form", { configurable: true, enumerable: true, get() {
    let p = this.parentNode;
    if (p && p.localName === "optgroup") p = p.parentNode;
    return p && p.localName === "select" && p.namespaceURI === XHTML_NS ? p.form : null;
  } });
  const select = iface("HTMLSelectElement", ["SELECT"], [["name", "s"], ["disabled", "b"], ["required", "b"],
    ["multiple", "b"], ["size", "n", null, 0], ["autocomplete", "s"]]);
  controlValue(select); formOwner(select);
  Object.defineProperties(select.prototype, {
    // the HTML Standard's: live, the same object each time
    options: { configurable: true, get() { return liveOf(this, "__options", () => [...this.querySelectorAll("option")]); } },
    length: { configurable: true, get() { return this.options.length; } },
    type: { configurable: true, get() { return this.multiple ? "select-multiple" : "select-one"; } },
    selectedIndex: { configurable: true,
      get() { return [...this.options].findIndex(o => o.selected); },
      set(i) {
        i = i | 0;
        const opts = [...this.options];
        if (opts[i]) opts[i].selected = true;
        else for (const o of opts) o.selected = false;
      } },
    selectedOptions: { configurable: true, get() {
      return this.__selected || (this.__selected = collection(HTMLCollection, () => [...this.options].filter(o => o.selected), "always")); } } });
  select.prototype.item = function (i) { return this.options[i] || null; };
  const form = iface("HTMLFormElement", ["FORM"], [["action", "u", null, "document"], ["target", "s"], ["name", "s"],
    ["noValidate", "b", "novalidate"], ["acceptCharset", "s", "accept-charset"], ["autocomplete", "s"],
    ["method", "e", null, [["get", "post", "dialog"], "get", "get"]],
    ["enctype", "e", null, [["application/x-www-form-urlencoded", "multipart/form-data", "text/plain"],
      "application/x-www-form-urlencoded", "application/x-www-form-urlencoded"]]]);
  // its listed elements (HTMLFormControlsCollection: live; a name many
  // share: a RadioNodeList)
  Object.defineProperties(form.prototype, {
    elements: { configurable: true, enumerable: true, get() { return formControls(this); } },
    length: { configurable: true, enumerable: true, get() { return D("formElements", this.__h).length / 3; } } });

  // submit(): sent, no submit event; requestSubmit(): as a click on its
  // button (the event, which may cancel it); reset(): the controls' first
  // values, and the reset event
  form.prototype.submit = function () { submitForm(this, this, true); };
  form.prototype.requestSubmit = function (submitter) {
    if (submitter !== undefined && submitter !== null) {
      if (!isSubmitButton(submitter)) throw new TypeError("requestSubmit: not a submit button");
      if (submitter.form !== this) throw new g.DOMException("requestSubmit: not this form's button", "NotFoundError");
    } else submitter = this;
    submitForm(this, submitter, false);
  };
  // the HTML Standard's reset: the event, then each control's reset
  // algorithm (its dirty state dropped: its default value, checkedness,
  // selectedness again)
  form.prototype.reset = function () {
    if (this.__resetting) return;
    this.__resetting = true;
    try {
      if (this.dispatchEvent(new Event("reset", { bubbles: true, cancelable: true }))) D("formReset", this.__h);
    } finally { this.__resetting = false; }
  };
  formOwner(iface("HTMLFieldSetElement", ["FIELDSET"], [["disabled", "b"], ["name", "s"]]));
  formOwner(iface("HTMLOutputElement", ["OUTPUT"], [["name", "s"], ["htmlFor", "s", "for"]]));
  iface("HTMLLabelElement", ["LABEL"], [["htmlFor", "s", "for"]]);
  // a label's labeled control: its for's element (the first of that id in
  // its tree), if labelable; else its first labelable descendant
  const labelable = e => e && e.nodeType === 1 && e.namespaceURI === XHTML_NS
    && (["button", "meter", "output", "progress", "select", "textarea"].includes(e.localName)
        || (e.localName === "input" && e.type !== "hidden") || (e.__internals && e.__internals.__formAssociated));
  Object.defineProperties(ifaces.HTMLLabelElement.prototype, {
    control: { configurable: true, enumerable: true, get() {
      if (this.hasAttribute("for")) {
        const id = this.getAttribute("for"), root = this.getRootNode();
        if (id === "") return null;
        const e = root.querySelector ? root.querySelector("[id=\"" + CSS.escape(id) + "\"]") : null;
        return labelable(e) ? e : null;
      }
      for (const e of this.querySelectorAll("*")) if (labelable(e)) return e;
      return null;
    } },
    // its control's form owner
    form: { configurable: true, enumerable: true, get() {
      const c = this.control;
      return c && ["button", "input", "select", "textarea", "output", "fieldset", "object"].includes(c.localName) ? c.form : null;
    } } });
  // a legend's: its fieldset's
  iface("HTMLLegendElement", ["LEGEND"], [["align", "s"]]);
  Object.defineProperty(ifaces.HTMLLegendElement.prototype, "form", { configurable: true, enumerable: true,
    get() { const p = this.parentNode; return p && p.nodeType === 1 && p.localName === "fieldset" && p.namespaceURI === XHTML_NS ? p.form : null; } });
  iface("HTMLMetaElement", ["META"], [["name", "s"], ["content", "s"], ["httpEquiv", "s", "http-equiv"], ["media", "s"]]);
  iface("HTMLBaseElement", ["BASE"], [["href", "u", null, "document"], ["target", "s"]]);
  iface("HTMLStyleElement", ["STYLE"], [["media", "s"], ["type", "s"], ["disabled", "b"]]);
  iface("HTMLTitleElement", ["TITLE"]);
  Object.defineProperty(ifaces.HTMLTitleElement.prototype, "text", { configurable: true,
    get() { return this.textContent; }, set(v) { this.textContent = v; } });
  // AudioTrackList and VideoTrackList: event targets (addtrack,
  // removetrack, change), indexed, made here
  const trackListKey = {};
  const trackListClass = name => {
    const C = ({ [name]: class extends EventTarget {
      constructor(key) { if (key !== trackListKey) throw new TypeError("Illegal constructor"); super(); Object.defineProperty(this, "__items", { value: [] }); }
      get length() { return this.__items.length; }
      getTrackById(id) { id = String(id); return this.__items.find(t => t.id === id) || null; }
      [Symbol.iterator]() { return this.__items[Symbol.iterator](); }
    } })[name];
    Object.defineProperty(C.prototype, Symbol.toStringTag, { configurable: true, value: name });
    for (const h of ["change", "addtrack", "removetrack"])
      Object.defineProperty(C.prototype, "on" + h, { configurable: true, enumerable: true,
        get() { return (this.__on && this.__on[h]) || null; },
        set(v) { (this.__on || (this.__on = {}))[h] = typeof v === "function" ? v : null; } });
    g[name] = C;
    return items => {
      const l = new C(trackListKey);
      for (const t of items) { l.__items.push(t); Object.defineProperty(l, l.__items.length - 1, { value: t, enumerable: true, configurable: true }); }
      return l;
    };
  };
  const makeAudioTrackList = trackListClass("AudioTrackList");
  const makeVideoTrackList = trackListClass("VideoTrackList");
  Object.defineProperty(g.VideoTrackList.prototype, "selectedIndex", { configurable: true, enumerable: true,
    get() { return this.__items.findIndex(t => t.__on === true); } });
  // a resource's audio and video tracks (4.8.11.10): mediad plays the
  // first of each, so a list holds one or none; each element's lists are
  // its own ([SameObject]), their track made again with each resource
  const AudioTrack = opaqueInterface("AudioTrack"), VideoTrack = opaqueInterface("VideoTrack");
  const VideoPlaybackQuality = opaqueInterface("VideoPlaybackQuality");
  // (a track's own properties, __p: a MediaSource's tracks', its
  // initialization segment's; its SourceBuffer, __sb)
  for (const [C, flag] of [[AudioTrack, "enabled"], [VideoTrack, "selected"]]) {
    const ro = (k, v) => ({ configurable: true, enumerable: true, get() { return this.__p && this.__p[k] !== undefined ? this.__p[k] : v; } });
    Object.defineProperties(C.prototype, { id: ro("id", ""), kind: ro("kind", "main"), label: ro("label", ""), language: ro("language", ""),
      sourceBuffer: { configurable: true, enumerable: true, get() { return this.__sb || null; } },
      [flag]: { configurable: true, enumerable: true, get() { return this.__on; },
        set(v) {
          v = !!v;
          if (this.__on === v) return;
          // (a video selected: the others of its list not; a change at the
          // lists it is in)
          if (flag === "selected" && v && this.__lists) for (const l of this.__lists) for (const t of l.__items) if (t !== this) t.__on = false;
          this.__on = v;
          if (this.__lists) for (const l of this.__lists) g.setTimeout(() => l.dispatchEvent(new Event("change")), 0);
          // (a MediaSource's: its SourceBuffers' activity, MSE's "changes
          // to selected/enabled track state")
          if (this.__lists) {
            const sbs = new Set();
            for (const l of this.__lists) for (const t of l.__items) if (t.__sb) sbs.add(t.__sb);
            for (const sb of sbs) mseActiveUpdate(sb);
          }
        } } });
  }
  const mediaTrackList = (s, key, make, C, has) => {
    const list = s[key] || (s[key] = make([]));
    const items = list.__items;
    if (has !== (items.length === 1)) {
      if (items.length) { delete list[0]; items.length = 0; }
      if (has) {
        const t = Object.create(C.prototype);
        Object.defineProperty(t, "__on", { value: true, writable: true });
        items.push(t);
        Object.defineProperty(list, 0, { value: t, enumerable: true, configurable: true });
      }
    }
    return list;
  };
  const media = iface("HTMLMediaElement", [], [["src", "u"], ["autoplay", "b"], ["loop", "b"], ["controls", "b"],
    ["defaultMuted", "b", "muted"], ["preload", "s"], co]);
  // ---- media elements: the HTML Standard's (4.8.11). The resource is
  // Ariadne's (Media_element: a mediad session that decodes and plays it,
  // its bytes fetched in a thread of their own); its states, its events
  // and its algorithms are here: load, resource selection (a src, else
  // source children, in order), the resource fetch (metadata, ready
  // states, progress, the end of the bytes), play() and pause(), seeking,
  // ending (or looping), volume. Its events are the native resource's,
  // polled (100 ms while it plays, loads or seeks)
  class TimeRanges {
    constructor() { throw new TypeError("Illegal constructor"); }
    get length() { return this.__r.length; }
    start(i) { if (!(i >= 0 && i < this.__r.length)) throw new g.DOMException("TimeRanges: no range " + i, "IndexSizeError"); return this.__r[i >>> 0][0]; }
    end(i) { if (!(i >= 0 && i < this.__r.length)) throw new g.DOMException("TimeRanges: no range " + i, "IndexSizeError"); return this.__r[i >>> 0][1]; }
  }
  g.TimeRanges = TimeRanges;
  // (normalized: in order, apart, none empty)
  const timeRanges = (list) => {
    const r = Object.create(TimeRanges.prototype);
    const l = list.filter(([a, b]) => b > a).sort((x, y) => x[0] - y[0]), out = [];
    for (const [a, b] of l) { const last = out[out.length - 1]; if (last && a <= last[1]) last[1] = Math.max(last[1], b); else out.push([a, b]); }
    Object.defineProperty(r, "__r", { value: out });
    return r;
  };
  class MediaError {
    constructor() { throw new TypeError("Illegal constructor"); }
    get code() { return this.__code; } get message() { return this.__message; }
  }
  Object.entries({ MEDIA_ERR_ABORTED: 1, MEDIA_ERR_NETWORK: 2, MEDIA_ERR_DECODE: 3, MEDIA_ERR_SRC_NOT_SUPPORTED: 4 }).forEach(([k, v]) => {
    Object.defineProperty(MediaError, k, { value: v, enumerable: true }); Object.defineProperty(MediaError.prototype, k, { value: v, enumerable: true }); });
  g.MediaError = MediaError;
  const newMediaError = (code, message) => { const e = Object.create(MediaError.prototype); e.__code = code; e.__message = message || ""; return e; };
  Object.entries({ NETWORK_EMPTY: 0, NETWORK_IDLE: 1, NETWORK_LOADING: 2, NETWORK_NO_SOURCE: 3, HAVE_NOTHING: 0,
                   HAVE_METADATA: 1, HAVE_CURRENT_DATA: 2, HAVE_FUTURE_DATA: 3, HAVE_ENOUGH_DATA: 4 }).forEach(([k, v]) => {
    Object.defineProperty(media, k, { value: v, enumerable: true }); Object.defineProperty(media.prototype, k, { value: v, enumerable: true }); });
  const isMediaElement = el => el && el.nodeType === 1 && el.namespaceURI === XHTML_NS && (el.localName === "audio" || el.localName === "video");
  // an element's state (the Standard's attributes and flags)
  const mediaOf = (el) => el.__media || (Object.defineProperty(el, "__media", { value: {
    network: 0, ready: 0, paused: true, seeking: false, error: null, src: "", duration: NaN,
    time: 0, official: 0, defaultStart: 0, rate: 1, defaultRate: 1, volume: 1, muted: null, pitch: true,
    autoplayOk: true, promises: [], tasks: new Set(), gen: 0, res: null, timer: 0, ended: false,
    played: [], playFrom: null, total: -1, fed: 0, fedFrom: 0, fromTime: 0, loaded: false, lastProgress: 0,
    lastBytes: 0, lastProgressBytes: 0, stalled: false, lastUpdate: 0, seekGen: 0, waitNone: null, srcSeen: false,
    pointer: null, waitSource: null, mode: null, connected: false, everPlayed: false, held: false,
    vw: 0, vh: 0, showPoster: true }, configurable: true }), el.__media);
  const mfire = (el, type) => { el.dispatchEvent(new Event(type)); mediaShow(el); };
  // its state, for its native controls (the window draws them)
  const mediaShow = (el) => {
    if (!el.hasAttribute("controls")) return;
    const s = mediaOf(el);
    try { D("mediaShow", el.__h, s.paused ? "1" : "0", String(s.ready === 0 ? s.defaultStart : s.official), String(s.duration),
            mediaMuted(el) ? "1" : "0"); } catch (e) {}
  };
  // a click on its controls (the window's): its own steps, as the user's
  g.__mediaControl = function (h, action, frac) {
    const el = one(D("node", h));
    if (!isMediaElement(el)) return;
    if (action === "toggle") { if (el.paused) el.play().catch(() => {}); else el.pause(); }
    else if (action === "mute") el.muted = !el.muted;
    else if (action === "seek" && isFinite(el.duration)) el.currentTime = frac * el.duration;
    else if (action === "fullscreen" && el.localName === "video") g.__fsToggle(el);
    mediaShow(el);
  };
  // a media element task (its own task source: load() drops those queued)
  // (a task that settles play promises: [settle] does only that, for
  // load(), which settles them at once and drops the task; else [f] does)
  let mediaQueued = 0;
  const mediaTask = (el, f, promises, settle) => {
    const s = mediaOf(el), t = { f, promises, settle: settle || f, done: false };
    s.tasks.add(t);
    mediaQueued++;
    g.setTimeout(() => { mediaQueued--; if (t.done) return; t.done = true; s.tasks.delete(t); f(); }, 0);
  };
  // the delaying-the-load-event flag: the window's load waits for the
  // elements selecting a resource (until loadeddata, a failure, a suspend,
  // or a wait for a source); it comes after their tasks queued so far
  const mediaDelaying = new Set();
  let mediaLoadWanted = false;
  const mediaDelay = (el, on) => {
    if (on) { mediaDelaying.add(el); return; }
    if (!mediaDelaying.delete(el) || mediaDelaying.size > 0 || !mediaLoadWanted) return;
    g.setTimeout(() => { if (mediaDelaying.size === 0 && mediaLoadWanted) { mediaLoadWanted = false; g.__windowLoad(); } }, 0);
  };
  // (the load event a task too: after the media tasks queued before it,
  // once: those queued later, by a playing element's polls, come after it)
  let mediaLoadQueued = false;
  g.__mediaHoldsLoad = () => {
    if (mediaDelaying.size > 0) return (mediaLoadWanted = true);
    if (mediaQueued > 0 && !mediaLoadQueued) {
      mediaLoadQueued = true;
      g.setTimeout(() => g.__windowLoad(), 0);
      return true;
    }
    return false;
  };
  const takePlayPromises = (s) => { const p = s.promises; s.promises = []; return p; };
  const msettle = (list, err) => { for (const p of list) err ? p.reject(err) : p.resolve(undefined); };
  const resolvePlayPromises = (el, list) => mediaTask(el, () => msettle(list), list);
  const rejectPlayPromises = (el, list, err) => mediaTask(el, () => msettle(list, err), list);
  const playAborted = () => new g.DOMException("The play() request was interrupted.", "AbortError");
  const MR = (op, ...a) => D(op, ...a);
  // allowed to play: muted, or the user has used the page (sticky
  // activation), or a user who asked for autoplay (ARIADNE_AUTOPLAY)
  let mediaAutoplayOk = null;
  const mediaAllowed = (el) => {
    const s = mediaOf(el);
    if (mediaMuted(el) || s.volume === 0) return true;
    try { if (D("activation")[0] === "1") return true; } catch (e) {}
    if (mediaAutoplayOk === null) { try { mediaAutoplayOk = D("mediaAutoplay")[0] === "1"; } catch (e) { mediaAutoplayOk = false; } }
    return mediaAutoplayOk;
  };
  const mediaMuted = (el) => { const m = mediaOf(el).muted; return m === null ? el.hasAttribute("muted") : m; };
  const mediaApplyVolume = (el) => {
    const s = mediaOf(el);
    if (s.res !== null) MR("mediaVolume", s.res, String(mediaMuted(el) ? 0 : Math.round(s.volume * 100)));
  };
  // the fetch ended (or never began): the resource dropped
  // the elements with a resource (a removal looks at them)
  const mediaWithRes = new Map();
  // Media Fragments URI's temporal dimension, its start: t=10, t=npt:10,
  // t=1:02:03.5, t=10,20 (0: none)
  const mediaFragmentStart = (url) => {
    const h = String(url || "").split("#")[1];
    if (!h) return 0;
    for (const part of h.split("&")) {
      let m;
      try { m = /^t=(?:npt:)?([^,]*)/.exec(decodeURIComponent(part)); } catch (e) { continue; }
      if (!m) continue;
      const v = m[1].split(":").map(Number);
      if (v.length > 3 || v.some(x => !isFinite(x) || x < 0)) return 0;
      return v.reduce((a, x) => a * 60 + x, 0);
    }
    return 0;
  };
  const mediaDropRes = (s) => {
    // (its video's size forgotten: the default object size again)
    const el = mediaWithRes.get(s);
    if (el && (s.vw || s.vh)) { s.vw = s.vh = 0; try { D("mediaVideo", el.__h, "0", "0"); } catch (e) {} }
    s.hasAudio = false;
    if (s.res !== null) { try { MR("mediaDrop", s.res); } catch (e) {} s.res = null; mediaWithRes.delete(s); }
    if (s.timer) { g.clearTimeout(s.timer); s.timer = 0; }
    // (a MediaSource attached: detached)
    if (s.msrc) mseDetach(s);
  };
  const mediaMarches = (el, s) => {
    // (the played ranges: from where it started playing to now)
    if (s.playFrom !== null) s.played.push([s.playFrom, s.time]), s.playFrom = s.paused ? null : s.time;
  };
  // ---- the load algorithm
  const mediaLoad = (el) => {
    const s = mediaOf(el);
    s.gen++; s.waitNone = null; s.waitSource = null;
    s.showPoster = true; s.ttLast = undefined;
    // (its cues active no more: nothing shown while it loads)
    if (s.ttList && s.ttList.__items.length) ttMarch(el, false, true);
    // the queued tasks: their play promises settled now, the rest dropped
    for (const t of s.tasks) { t.done = true; if (t.promises && t.promises.length) t.settle(); }
    s.tasks.clear();
    if (s.network === 2 || s.network === 1) mediaTask(el, () => mfire(el, "abort"));
    if (s.network !== 0) {
      mediaTask(el, () => mfire(el, "emptied"));
      mediaDropRes(s);
      s.ready = 0;
      if (!s.paused) { s.paused = true; rejectPlayPromises(el, takePlayPromises(s), playAborted()); }
      s.seeking = false;
      const was = s.official;
      s.time = 0; s.official = 0; s.ended = false; s.played = []; s.playFrom = null;
      if (was !== 0) mediaTask(el, () => mfire(el, "timeupdate"));
      s.duration = NaN;
    }
    s.rate = s.defaultRate;
    s.error = null;
    s.autoplayOk = true;
    s.loaded = false; s.total = -1; s.fed = 0; s.fedFrom = 0; s.fromTime = 0;
    mediaSelect(el);
  };
  // ---- the resource selection algorithm
  const mediaSelect = (el) => {
    const s = mediaOf(el), gen = s.gen;
    s.network = 3;
    mediaDelay(el, true);
    // (awaiting a stable state)
    Promise.resolve().then(() => {
      if (s.gen !== gen) return;
      let mode = null, candidate = null;
      if (el.hasAttributeNS(null, "src")) mode = "attribute";
      else {
        for (let c = el.firstChild; c; c = c.nextSibling) if (c.nodeType === 1 && c.localName === "source" && c.namespaceURI === XHTML_NS) { candidate = c; break; }
        if (candidate) mode = "children";
      }
      if (mode === null) { s.network = 0; mediaDelay(el, false); return; }
      s.mode = mode;
      s.network = 2;
      mediaTask(el, () => mfire(el, "loadstart"));
      if (mode === "attribute") {
        const v = el.getAttributeNS(null, "src");
        let url = null;
        if (v !== "") { try { url = new URL(v, el.ownerDocument.baseURI).href; } catch (e) {} }
        if (url === null) { mediaSrcFailure(el, "no URL to load"); return; }
        s.src = url;
        mediaFetch(el, url, "", why => { if (s.gen === gen) mediaSrcFailure(el, "the media could not be loaded or played" + (why ? ": " + why : "")); });
        return;
      }
      s.pointer = { before: null, after: el.firstChild };
      mediaSources(el, gen);
    });
  };
  // children: each source in turn, from the pointer
  // the pointer: between two of the element's children (null: the start,
  // the end), moving with the nodes around it; the node after it, now
  // (the node before gone: the one that was after it)
  const mediaAfterPointer = (el, p) => {
    if (p.before === null) return el.firstChild;
    if (p.before.parentNode === el) return p.before.nextSibling;
    return p.after && p.after.parentNode === el ? p.after : null;
  };
  // the next source from the pointer (null: the end), the pointer past it
  const mediaNextCandidate = (el, s) => {
    for (let n = mediaAfterPointer(el, s.pointer); n; n = n.nextSibling) {
      s.pointer = { before: n, after: n.nextSibling };
      if (n.nodeType === 1 && n.localName === "source" && n.namespaceURI === XHTML_NS) return n;
    }
    return null;
  };
  const mediaSources = (el, gen) => {
    const s = mediaOf(el);
    for (;;) {
      if (s.gen !== gen) return;
      const c = mediaNextCandidate(el, s);
      if (!c) {
        // none left: waiting for a node after the pointer
        s.network = 3;
        s.waitSource = gen;
        mediaDelay(el, false);
        return;
      }
      // (failed with elements: an error at the candidate, unless it has
      // left the element meanwhile)
      const failed = () => { if (c.parentNode === el) mediaTask(el, () => mfire(c, "error")); };
      const v = c.getAttributeNS(null, "src");
      if (v === null || v === "") { failed(); continue; }
      let url = null;
      try { url = new URL(v, el.ownerDocument.baseURI).href; } catch (e) {}
      if (url === null) { failed(); continue; }
      const type = c.getAttribute("type");
      if (type !== null && el.canPlayType(type) === "") { failed(); continue; }
      const mq = c.getAttribute("media");
      if (mq !== null && mq.trim() !== "" && g.matchMedia) { try { if (!g.matchMedia(mq).matches) { failed(); continue; } } catch (e) {} }
      s.src = url;
      s.network = 2;
      mediaFetch(el, url, type || "", () => {
        // this one failed: the next
        if (s.gen !== gen) return;
        mediaDropRes(s);
        failed();
        mediaSources(el, gen);
      });
      return;
    }
  };
  // a source put in: a selection waiting for one goes on, an empty element begins one
  const mediaSourceIn = (el) => {
    const s = mediaOf(el);
    if (s.waitSource !== null && s.waitSource === s.gen) {
      // a node after the pointer now: the next candidate looked for
      if (mediaAfterPointer(el, s.pointer) !== null) {
        s.waitSource = null; s.network = 2;
        mediaDelay(el, true);
        mediaSources(el, s.gen);
      }
    } else if (s.network === 0 && !el.hasAttributeNS(null, "src")) {
      for (let c = el.firstChild; c; c = c.nextSibling)
        if (c.nodeType === 1 && c.localName === "source" && c.namespaceURI === XHTML_NS) { mediaSelect(el); break; }
    }
  };
  // the dedicated media source failure steps: their state at once, their
  // event and the play promises' rejection in a task (as browsers do, and
  // as whatwg/html#11155 proposes the Standard say; WPT's error-sequence)
  const mediaSrcFailure = (el, message) => {
    const s = mediaOf(el);
    mediaDropRes(s);
    s.error = newMediaError(4, message);
    s.network = 3;
    const p = takePlayPromises(s), err = () => new g.DOMException("The element has no supported sources.", "NotSupportedError");
    mediaTask(el, () => {
      mfire(el, "error");
      msettle(p, err());
      mediaDelay(el, false);
    }, p, () => msettle(p, err()));
  };
  // ---- the resource fetch algorithm (Media_element's resource)
  const mediaPreload = (el) => {
    const v = (el.getAttribute("preload") || "").toLowerCase();
    return v === "none" ? "none" : v === "metadata" ? "metadata" : el.hasAttribute("preload") ? "auto" : "metadata";
  };
  const mediaFetch = (el, url, hint, fail) => {
    const s = mediaOf(el), gen = s.gen;
    // (a MediaSource's object URL: attached, nothing fetched)
    const ms = mseUrls.get(String(url)) || (s.mseCapture && s.mseCapture[0] === String(url) ? s.mseCapture[1] : undefined);
    if (ms) { mseAttach(el, ms, fail); return; }
    // preload=none: suspended until it is played or seeks (a blob: URL,
    // nothing to fetch from the network, not: as browsers, its error now)
    if (mediaPreload(el) === "none" && !el.hasAttribute("autoplay") && s.paused && s.waitNone === null
        && !/^blob:/i.test(String(url))) {
      s.network = 1;
      mediaTask(el, () => mfire(el, "suspend"));
      mediaDelay(el, false);
      s.waitNone = () => { s.waitNone = null; if (s.gen !== gen) return; mediaDelay(el, true); s.network = 2; mediaFetch(el, url, hint, fail); };
      return;
    }
    s.waitNone = null;
    let cred = "1";
    const co = el.getAttribute("crossorigin");
    try { if (co !== null && co.toLowerCase() !== "use-credentials" && new URL(url).origin !== g.location.origin) cred = "0"; } catch (e) {}
    // (a video's node: the window draws its pictures in its box)
    const r = el.localName === "video" ? MR("mediaOpen", url, hint, cred, "1", el.__h) : MR("mediaOpen", url, hint, cred, "0");
    if (r[0] === "") { fail(r[1]); return; }
    s.res = r[0]; s.fail = fail;
    mediaWithRes.set(s, el); s.connected = el.isConnected;
    s.lastBytes = Date.now(); s.stalled = false;
    mediaApplyVolume(el);
    if (s.route) MR("mediaRoute", s.res, String(s.route));
    if (!s.paused) MR("mediaPlay", s.res);
    mediaPolling(el);
  };
  // the readiness: metadata, then the data for now and ahead (mediad
  // decodes as it plays: once its headers are read, it has all three)
  const mediaReady = (el, s, to) => {
    const was = s.ready;
    if (to === was) return;
    s.ready = to;
    if (was === 0 && to >= 1) {
      mediaTask(el, () => mfire(el, "durationchange"));
      mediaTask(el, () => mfire(el, "loadedmetadata"));
    }
    if (was < 2 && to >= 2) mediaTask(el, () => { mfire(el, "loadeddata"); mediaDelay(el, false); });
    if (was < 3 && to >= 3) {
      mediaTask(el, () => mfire(el, "canplay"));
      if (!s.paused) mediaPlaying(el);
    }
    if (to === 4) {
      mediaTask(el, () => mfire(el, "canplaythrough"));
      // autoplay (after canplaythrough, as the standard has it)
      if (s.paused && s.autoplayOk && el.hasAttribute("autoplay") && mediaAllowed(el)) {
        s.paused = false; s.autoplayOk = false; s.everPlayed = true;
        s.playFrom = s.time;
        if (s.res !== null) MR("mediaPlay", s.res);
        mediaTask(el, () => mfire(el, "play"));
        mediaPlaying(el);
      }
    }
  };
  // "notify about playing": playing, its promises resolved
  const mediaPlaying = (el) => {
    const s = mediaOf(el), p = takePlayPromises(s);
    mediaTask(el, () => { mfire(el, "playing"); msettle(p); }, p, () => msettle(p));
  };
  // the resource's events and status
  const mediaPolling = (el) => {
    const s = mediaOf(el);
    if (s.timer || s.res === null) return;
    const gen = s.gen;
    s.timer = g.setTimeout(() => {
      s.timer = 0;
      if (s.gen !== gen || s.res === null) return;
      let r;
      try { r = MR("mediaPoll", s.res); } catch (e) { r = ["status", "4", "0", String(e && e.message)]; }
      mediaPolled(el, s, r);
      if (s.gen === gen && s.res !== null && (!s.paused || s.seeking || s.network === 2)) mediaPolling(el);
    }, s.paused && !s.seeking ? 250 : 100);
  };
  const mediaPolled = (el, s, r) => {
    const now = Date.now();
    for (let i = 0; i < r.length;) {
      const k = r[i];
      if (k === "total") { s.total = +r[i + 1]; i += 2; }
      else if (k === "from") {
        s.fedFrom = s.fed = +r[i + 1]; i += 2;
        s.fromTime = s.total > 0 && isFinite(s.duration) ? s.duration * s.fedFrom / s.total : 0;
      }
      else if (k === "bytes") { s.fed = +r[i + 1]; s.lastBytes = now; s.stalled = false; i += 2; }
      else if (k === "video") {
        // a video's own size (before its metadata's events: videoWidth
        // known at loadedmetadata); a change later fires resize
        const w = +r[i + 1], h = +r[i + 2]; i += 3;
        if (w !== s.vw || h !== s.vh) {
          const later = s.ready > 0;
          s.vw = w; s.vh = h;
          try { D("mediaVideo", el.__h, String(w), String(h)); } catch (e) {}
          if (later) mediaTask(el, () => mfire(el, "resize"));
        }
      }
      else if (k === "meta") {
        const ms = +r[i + 1]; s.hasAudio = r[i + 3] !== ""; i += 6;
        // (a MediaSource's readiness its SourceBuffers')
        if (s.ready === 0 && !s.msrc) {
          s.duration = ms < 0 ? Infinity : ms / 1000;
          mediaReady(el, s, 1);
          if (s.defaultStart > 0) { const t = s.defaultStart; s.defaultStart = 0; mediaSeekTo(el, t); }
          else {
            // a start time the URL says (a temporal media fragment, #t=)
            const t = mediaFragmentStart(s.src);
            if (t > 0) mediaSeekTo(el, Math.min(t, isFinite(s.duration) ? s.duration : t));
          }
          mediaReady(el, s, 4);
          // preload=metadata: no more bytes until it plays
          if (s.paused && mediaPreload(el) === "metadata" && !el.hasAttribute("autoplay")) mediaHolding(el, s, true);
        }
      } else if (k === "duration") {
        // (learned later: an Ogg's, from its last page)
        const d = +r[i + 1] / 1000; i += 2;
        if (s.ready > 0 && d !== s.duration && !s.msrc) { s.duration = d; mediaTask(el, () => mfire(el, "durationchange")); }
      } else if (k === "loaded") {
        i += 1; s.loaded = true;
        // (progress while it loads; then idle, and suspend)
        mediaTask(el, () => { mfire(el, "progress"); if (s.network === 2) s.network = 1; mfire(el, "suspend"); });
      } else if (k === "neterror") {
        i += 2;
        if (s.ready === 0) { const f = s.fail; mediaDropRes(s); if (f) f(r[i - 1]); return; }
        // after its metadata: MEDIA_ERR_NETWORK
        mediaDropRes(s);
        s.error = newMediaError(2, r[i - 1]);
        s.network = 1;
        mediaTask(el, () => { mfire(el, "error"); mediaDelay(el, false); });
        return;
      } else if (k === "status") {
        const st = +r[i + 1], t = +r[i + 2] / 1000, err = r[i + 3]; i += 4;
        if (st === 4) {
          if (s.ready === 0) { const f = s.fail; mediaDropRes(s); if (f) f(err); return; }
          // corrupted (or not playable after all): MEDIA_ERR_DECODE
          mediaDropRes(s);
          s.error = newMediaError(3, err);
          s.network = 1;
          mediaTask(el, () => { mfire(el, "error"); mediaDelay(el, false); });
          return;
        }
        if (s.seeking && st !== 5) mediaSeekDone(el, s);
        if (!s.seeking && s.ready > 0 && (st === 1 || st === 3)) s.time = s.official = Math.min(t, isFinite(s.duration) ? s.duration : t);
        if (st === 3 && !s.seeking && !s.ended && s.ready > 0) mediaEnded(el, s);
      } else i++;
    }
    // (a MediaSource's: its readiness as its position moves)
    if (s.msrc) mseUpdateReady(el);
    // progress (every 350 ms or so while bytes come), stalled (none for 3 s)
    if (s.network === 2 && !s.msrc && s.fed !== s.lastProgressBytes && now - s.lastProgress >= 350) {
      s.lastProgress = now; s.lastProgressBytes = s.fed;
      mediaTask(el, () => mfire(el, "progress"));
    }
    if (s.network === 2 && !s.msrc && !s.held && !s.stalled && now - s.lastBytes > 3000) { s.stalled = true; mediaTask(el, () => mfire(el, "stalled")); }
    // (the current position moved: time marches on, normal playback)
    if (!s.showPoster && !s.seeking && s.ttList && s.ttList.__items.length) ttMarch(el, !s.paused);
    // timeupdate while it plays (every 250 ms)
    if (!s.paused && !s.seeking && s.ready >= 3 && now - s.lastUpdate >= 250) { s.lastUpdate = now; mediaTask(el, () => mfire(el, "timeupdate")); }
    // taken out of the document: paused
    if (s.connected && !el.isConnected) {
      s.connected = false;
      Promise.resolve().then(() => { if (!el.isConnected) mediaInternalPause(el); });
    } else if (el.isConnected) s.connected = true;
  };
  // preload=metadata's suspension (its bytes again once it plays or seeks)
  const mediaHolding = (el, s, on) => {
    if (s.held === on || s.res === null || s.loaded) return;
    s.held = on;
    MR("mediaHold", s.res, on ? "1" : "0");
    if (on) { s.network = 1; mediaTask(el, () => mfire(el, "suspend")); mediaDelay(el, false); }
    else s.network = 2;
  };
  // reached the end, forwards
  const mediaEnded = (el, s) => {
    if (el.hasAttribute("loop")) { mediaSeekTo(el, 0); if (!s.paused && s.res !== null) MR("mediaPlay", s.res); return; }
    s.ended = true;
    if (isFinite(s.duration) && s.duration > 0) s.time = s.official = s.duration;
    mediaMarches(el, s);
    mediaTask(el, () => {
      mfire(el, "timeupdate");
      if (!s.paused) {
        s.paused = true; s.playFrom = null;
        mfire(el, "pause");
        msettle(takePlayPromises(s), playAborted());
      }
      mfire(el, "ended");
    });
  };
  // ---- seeking
  const mediaSeekTo = (el, t, approximate) => {
    const s = mediaOf(el);
    if (s.ready === 0) return;
    s.seekGen++;
    s.seeking = true;
    s.showPoster = false;
    if (isFinite(s.duration) && t > s.duration) t = s.duration;
    if (t < 0) t = 0;
    // (no seekable range: a stream of unknown length)
    if (!isFinite(s.duration) || s.res === null) { s.seeking = false; return; }
    mediaMarches(el, s);
    mediaTask(el, () => mfire(el, "seeking"));
    s.time = t; s.official = t; s.ended = false;
    if (!s.paused) s.playFrom = t;
    if (s.waitNone) s.waitNone();
    mediaHolding(el, s, false);
    MR("mediaSeek", s.res, String(Math.round(t * 1000)));
    if (!s.paused) MR("mediaPlay", s.res);
    mediaPolling(el);
  };
  const mediaSeekDone = (el, s) => {
    // (a MediaSource's: once its media at the new place is buffered)
    if (s.msrc && !mseHas(el, s.official)) return;
    const gen = s.seekGen;
    Promise.resolve().then(() => {
      if (s.seekGen !== gen || !s.seeking) return;
      s.seeking = false;
      if (s.ttList && s.ttList.__items.length) ttMarch(el, false);
      mediaTask(el, () => { mfire(el, "timeupdate"); mfire(el, "seeked"); });
    });
  };
  // ---- play and pause
  const mediaInternalPlay = (el) => {
    const s = mediaOf(el);
    if (s.network === 0) mediaSelect(el);
    if (s.ended || (isFinite(s.duration) && s.official >= s.duration && s.ready > 0)) { s.ended = false; mediaSeekTo(el, 0); }
    if (s.paused) {
      s.paused = false; s.everPlayed = true;
      // (the show poster flag: off, time marches on)
      if (s.showPoster) { s.showPoster = false; if (s.ttList && s.ttList.__items.length) ttMarch(el, false); }
      s.playFrom = s.time;
      mediaTask(el, () => mfire(el, "play"));
      if (s.ready <= 2) mediaTask(el, () => mfire(el, "waiting"));
      else mediaPlaying(el);
    } else if (s.ready >= 3) resolvePlayPromises(el, takePlayPromises(s));
    s.autoplayOk = false;
    if (s.waitNone) s.waitNone();
    if (s.res !== null) { mediaHolding(el, s, false); MR("mediaPlay", s.res); mediaPolling(el); }
  };
  const mediaInternalPause = (el) => {
    const s = mediaOf(el);
    s.autoplayOk = false;
    if (!s.paused) {
      s.paused = true;
      mediaMarches(el, s); s.playFrom = null;
      const p = takePlayPromises(s);
      mediaTask(el, () => { mfire(el, "timeupdate"); mfire(el, "pause"); msettle(p, playAborted()); }, p, () => msettle(p, playAborted()));
      s.official = s.time;
      if (s.res !== null) MR("mediaPause", s.res);
    }
  };
  Object.assign(media.prototype, {
    load() { mediaLoad(this); },
    canPlayType(type) { return D("mediaCanPlay", String(type))[0] || ""; },
    play() {
      const el = this, s = mediaOf(el);
      if (!mediaAllowed(el)) return Promise.reject(new g.DOMException("play() is not allowed: the user has not used the page yet.", "NotAllowedError"));
      if (s.error && s.error.code === 4) return Promise.reject(new g.DOMException("The element has no supported sources.", "NotSupportedError"));
      let resolve, reject;
      const p = new Promise((a, b) => { resolve = a; reject = b; });
      s.promises.push({ resolve, reject });
      mediaInternalPlay(el);
      return p;
    },
    pause() {
      const s = mediaOf(this);
      if (s.network === 0) mediaSelect(this);
      mediaInternalPause(this);
    },
    fastSeek(t) { mediaSeekTo(this, Number(t), true); },
    getStartDate() { return new Date(NaN); } });
  Object.defineProperties(media.prototype, {
    paused: { configurable: true, enumerable: true, get() { return mediaOf(this).paused; } },
    // (ended playback: at its end, forwards, not looping)
    ended: { configurable: true, enumerable: true, get() {
      const s = mediaOf(this);
      return s.ready > 0 && !this.hasAttribute("loop") && (s.ended || (isFinite(s.duration) && s.official >= s.duration)); } },
    seeking: { configurable: true, enumerable: true, get() { return mediaOf(this).seeking; } },
    error: { configurable: true, enumerable: true, get() { return mediaOf(this).error; } },
    currentSrc: { configurable: true, enumerable: true, get() { return mediaOf(this).src; } },
    networkState: { configurable: true, enumerable: true, get() { return mediaOf(this).network; } },
    readyState: { configurable: true, enumerable: true, get() { return mediaOf(this).ready; } },
    buffered: { configurable: true, enumerable: true, get() {
      const s = mediaOf(this);
      if (s.msrc) {
        const r = mseBuffered(this), key = JSON.stringify(r);
        if (s.bufKey !== key) { s.bufKey = key; s.bufObj = timeRanges(r); }
        return s.bufObj;
      }
      if (s.ready === 0) return timeRanges([]);
      if (s.loaded && s.fedFrom === 0) return timeRanges([[0, s.duration]]);
      if (!(s.total > 0 && isFinite(s.duration))) return timeRanges([]);
      return timeRanges([[s.fromTime, Math.min(s.duration, s.duration * s.fed / s.total)]]); } },
    played: { configurable: true, enumerable: true, get() {
      const s = mediaOf(this), l = s.played.slice();
      if (s.playFrom !== null) l.push([s.playFrom, s.time]);
      return timeRanges(l); } },
    seekable: { configurable: true, enumerable: true, get() {
      const s = mediaOf(this);
      // (a MediaSource's: to its duration; infinite: its live range, or
      // what is buffered)
      if (s.msrc) {
        const M = s.msrc.__m, d = M.duration;
        if (isNaN(d)) return timeRanges([]);
        if (d === Infinity) {
          const b = mseBuffered(this);
          if (M.live) return timeRanges([[Math.min(M.live[0], b.length ? b[0][0] : M.live[0]), Math.max(M.live[1], b.length ? b[b.length - 1][1] : M.live[1])]]);
          return timeRanges(b.length ? [[0, b[b.length - 1][1]]] : []);
        }
        return timeRanges([[0, d]]);
      }
      return timeRanges(s.ready > 0 && isFinite(s.duration) ? [[0, s.duration]] : []); } },
    duration: { configurable: true, enumerable: true, get() { return mediaOf(this).duration; } },
    currentTime: { configurable: true, enumerable: true, get() {
      const s = mediaOf(this); return s.ready === 0 ? s.defaultStart : s.official; },
      set(v) {
        v = Number(v);
        if (!isFinite(v)) throw new TypeError("currentTime: not a finite number");
        const s = mediaOf(this);
        if (s.ready === 0) s.defaultStart = v; else { s.official = v; mediaSeekTo(this, v); }
      } },
    playbackRate: { configurable: true, enumerable: true, get() { return mediaOf(this).rate; }, set(v) {
      v = Number(v);
      if (!isFinite(v)) throw new TypeError("playbackRate: not a finite number");
      // (mediad plays at the media's own speed)
      if (v !== 1 && v !== mediaOf(this).rate) throw new g.DOMException("playbackRate: only 1 is played here", "NotSupportedError");
      if (mediaOf(this).rate !== v) { mediaOf(this).rate = v; mediaTask(this, () => mfire(this, "ratechange")); } } },
    defaultPlaybackRate: { configurable: true, enumerable: true, get() { return mediaOf(this).defaultRate; }, set(v) {
      v = Number(v);
      if (!isFinite(v)) throw new TypeError("defaultPlaybackRate: not a finite number");
      if (mediaOf(this).defaultRate !== v) { mediaOf(this).defaultRate = v; mediaTask(this, () => mfire(this, "ratechange")); } } },
    preservesPitch: { configurable: true, enumerable: true, get() { return mediaOf(this).pitch; }, set(v) { mediaOf(this).pitch = !!v; } },
    volume: { configurable: true, enumerable: true, get() { return mediaOf(this).volume; }, set(v) {
      v = Number(v);
      if (!isFinite(v)) throw new TypeError("volume: not a finite number");
      if (!(v >= 0 && v <= 1)) throw new g.DOMException("volume: out of 0 to 1", "IndexSizeError");
      const s = mediaOf(this);
      if (s.volume !== v) { s.volume = v; mediaApplyVolume(this); mediaTask(this, () => mfire(this, "volumechange")); } } },
    muted: { configurable: true, enumerable: true, get() { return mediaMuted(this); },
             set(v) {
               v = !!v;
               const s = mediaOf(this);
               if (mediaMuted(this) !== v) {
                 s.muted = v; mediaApplyVolume(this); mediaTask(this, () => mfire(this, "volumechange"));
                 if (!v && !s.paused && !mediaAllowed(this)) mediaInternalPause(this);
               } else s.muted = v;
             } },
    crossOrigin: { configurable: true, enumerable: true, get() {
      const v = this.getAttribute("crossorigin"); return v === null ? null : v.toLowerCase() === "use-credentials" ? "use-credentials" : "anonymous"; },
      set(v) { if (v === null) this.removeAttribute("crossorigin"); else this.setAttribute("crossorigin", v); } },
    audioTracks: { configurable: true, enumerable: true, get() {
      const s = mediaOf(this);
      if (s.msrc) return s.msAlist;
      return mediaTrackList(s, "alist", makeAudioTrackList, AudioTrack, s.ready > 0 && s.hasAudio); } },
    videoTracks: { configurable: true, enumerable: true, get() {
      const s = mediaOf(this);
      if (s.msrc) return s.msVlist;
      return mediaTrackList(s, "vlist", makeVideoTrackList, VideoTrack, this.localName === "video" && s.ready > 0 && s.vw > 0); } } });
  // ---- text tracks (the HTML Standard's 4.8.11.11, WebVTT's API): a
  // media element's list of text tracks (its track elements', in tree
  // order, then addTextTrack's), TextTrack, its cues (TextTrackCueList,
  // in text track cue order), VTTCue, VTTRegion, TrackEvent; a track
  // element's resource fetched and parsed (Ariadne's Webvtt: vttParse),
  // the automatic track selection, "time marches on" (enter, exit,
  // cuechange; activeCues), a cue's text as HTML (vttCueText). A video's
  // showing captions and subtitles: their active cues told to the window
  // (videoCues), which draws them over its picture ----
  const ttKinds = ["subtitles", "captions", "descriptions", "chapters", "metadata"];
  // (an EventTarget's on<event> property)
  const onProp = (C, h) => Object.defineProperty(C.prototype, "on" + h, { configurable: true, enumerable: true,
    get() { return (this.__on && this.__on[h]) || null; },
    set(v) { (this.__on || (this.__on = {}))[h] = typeof v === "function" ? v : null; } });
  // a live indexed list: its items as own properties again
  const syncIndexed = (o, items) => {
    const old = o.__n || 0;
    for (let i = items.length; i < old; i++) delete o[i];
    items.forEach((v, i) => Object.defineProperty(o, i, { value: v, enumerable: true, configurable: true }));
    Object.defineProperty(o, "__n", { value: items.length, configurable: true, writable: true });
  };
  class TrackEvent extends Event {
    constructor(type, init) {
      super(type, init);
      const t = init && init.track !== undefined ? init.track : null;
      if (t !== null && !(t instanceof TextTrack) && !(t instanceof AudioTrack) && !(t instanceof VideoTrack))
        throw new TypeError("TrackEvent: track is not a track");
      Object.defineProperty(this, "__track", { value: t });
    }
    get track() { return this.__track; }
  }
  g.TrackEvent = TrackEvent;
  const TextTrackCueList = ({ TextTrackCueList: function () { throw new TypeError("Illegal constructor"); } }).TextTrackCueList;
  Object.defineProperties(TextTrackCueList.prototype, {
    length: { configurable: true, enumerable: true, get() { return this.__items.length; } },
    getCueById: { configurable: true, enumerable: true, writable: true, value(id) {
      id = String(id);
      return id === "" ? null : this.__items.find(c => c.__c.id === id) || null; } },
    [Symbol.iterator]: { configurable: true, writable: true, value() { return this.__items[Symbol.iterator](); } },
    [Symbol.toStringTag]: { configurable: true, value: "TextTrackCueList" } });
  g.TextTrackCueList = TextTrackCueList;
  // (its indices the cues', not to be set: a legacy platform object's)
  const cueIndex = k => typeof k === "string" && /^(0|[1-9][0-9]*)$/.test(k) && +k < 4294967295;
  const cueListTraps = {
    get(t, k, r) { return cueIndex(k) ? t.__items[+k] : Reflect.get(t, k, r); },
    set(t, k, v, r) { return cueIndex(k) ? false : Reflect.set(t, k, v, r); },
    has(t, k) { return cueIndex(k) ? +k < t.__items.length : Reflect.has(t, k); },
    defineProperty(t, k, d) { return cueIndex(k) ? false : Reflect.defineProperty(t, k, d); },
    deleteProperty(t, k) { return cueIndex(k) ? !(+k < t.__items.length) : Reflect.deleteProperty(t, k); },
    getOwnPropertyDescriptor(t, k) {
      if (!cueIndex(k)) return Reflect.getOwnPropertyDescriptor(t, k);
      return +k < t.__items.length ? { value: t.__items[+k], writable: false, enumerable: true, configurable: true } : undefined;
    },
    ownKeys(t) { return [...t.__items.keys()].map(String).concat(Reflect.ownKeys(t)); } };
  const newCueList = () => {
    const o = Object.create(TextTrackCueList.prototype);
    Object.defineProperty(o, "__items", { value: [], configurable: true, writable: true });
    return new Proxy(o, cueListTraps);
  };
  const setCueList = (o, items) => { o.__items = items; };
  class TextTrackList extends EventTarget {
    constructor(key) { if (key !== ttKey) throw new TypeError("Illegal constructor"); super(); Object.defineProperty(this, "__items", { value: [] }); }
    get length() { return this.__items.length; }
    getTrackById(id) { id = String(id); return this.__items.find(t => t.id === id) || null; }
    [Symbol.iterator]() { return this.__items[Symbol.iterator](); }
  }
  Object.defineProperty(TextTrackList.prototype, Symbol.toStringTag, { configurable: true, value: "TextTrackList" });
  for (const h of ["change", "addtrack", "removetrack"]) onProp(TextTrackList, h);
  g.TextTrackList = TextTrackList;
  const ttKey = {};
  // a text track's state (the Standard's): kind, label, language, mode,
  // readiness (0 not loaded, 1 loading, 2 loaded, 3 failed), its cues
  class TextTrack extends EventTarget {
    constructor(key, init) {
      if (key !== ttKey) throw new TypeError("Illegal constructor");
      super();
      Object.defineProperty(this, "__t", { value: Object.assign({ kind: "subtitles", label: "", language: "", mode: "disabled",
        readiness: 0, cues: [], cueList: newCueList(), activeList: newCueList(), el: null, media: null, gen: 0,
        running: false, region: [] }, init) });
    }
    get kind() { const T = this.__t; if (T.el) return trackKind(T.el); return T.kind; }
    get label() { const T = this.__t; return T.el ? T.el.getAttribute("label") || "" : T.label; }
    get language() { const T = this.__t; return T.el ? T.el.getAttribute("srclang") || "" : T.language; }
    get id() { const T = this.__t; return T.el ? T.el.getAttribute("id") || "" : ""; }
    get inBandMetadataTrackDispatchType() { return ""; }
    get mode() { return this.__t.mode; }
    set mode(v) {
      v = String(v);
      if (!["disabled", "hidden", "showing"].includes(v)) return;
      ttSetMode(this, v);
    }
    get cues() { const T = this.__t; return T.mode === "disabled" ? null : T.cueList; }
    get activeCues() { const T = this.__t; return T.mode === "disabled" ? null : T.activeList; }
    addCue(cue) {
      if (!(cue instanceof TextTrackCue)) throw new TypeError("addCue: not a TextTrackCue");
      const c = cue.__c;
      if (c.track) ttRemove(c.track, cue);
      c.track = this;
      c.order = ++ttCueSeq;
      this.__t.cues.push(cue);
      ttSort(this);
      ttCuesChanged(this);
    }
    removeCue(cue) {
      if (!(cue instanceof TextTrackCue)) throw new TypeError("removeCue: not a TextTrackCue");
      if (!this.__t.cues.includes(cue)) throw new g.DOMException("removeCue: the cue is not this track's", "NotFoundError");
      ttRemove(this, cue);
      ttCuesChanged(this);
    }
  }
  onProp(TextTrack, "cuechange");
  g.TextTrack = TextTrack;
  let ttCueSeq = 0;
  // text track cue order: start time, then end time (later first), then
  // the order they were added in
  const ttSort = t => {
    t.__t.cues.sort((a, b) => a.__c.start - b.__c.start || b.__c.end - a.__c.end || a.__c.order - b.__c.order);
    setCueList(t.__t.cueList, t.__t.cues.slice());
  };
  const ttRemove = (t, cue) => {
    const T = t.__t, i = T.cues.indexOf(cue);
    if (i >= 0) T.cues.splice(i, 1);
    cue.__c.track = null; cue.__c.active = false;
    setCueList(T.cueList, T.cues.slice());
  };
  // (its cues changed: time marches on, as a task, if its element shows
  // what it plays, not its poster)
  const ttCuesChanged = t => {
    const m = t.__t.media;
    if (!m) return;
    // (playing or seeked: the active cues at once, their events queued)
    if (!mediaOf(m).showPoster) ttMarch(m, false); else ttSoon(m);
  };
  const ttSoon = m => {
    const s = mediaOf(m);
    if (s.ttSoon) return;
    s.ttSoon = true;
    g.setTimeout(() => { s.ttSoon = false; if (!s.showPoster) ttMarch(m, false); else ttDisplay(m); }, 0);
  };
  const ttSetMode = (t, v) => {
    const T = t.__t;
    if (T.mode === v) return;
    T.mode = v;
    if (v === "disabled") for (const c of T.cues) c.__c.active = false;
    if (T.mode === "disabled") setCueList(T.activeList, []);
    const m = T.media;
    if (m) {
      const s = mediaOf(m);
      if (!s.ttChange) {
        s.ttChange = true;
        g.setTimeout(() => { s.ttChange = false; ttListOf(m).dispatchEvent(uaEvent(new Event("change"))); }, 0);
      }
      ttSoon(m);
    }
    // (a track element's, not loaded: its resource now)
    if (T.el && v !== "disabled" && T.readiness === 0) trackStart(T.el);
  };
  // a media element's list (its TextTrackList: the same object always)
  const ttListOf = m => { const s = mediaOf(m); return s.ttList || (s.ttList = new TextTrackList(ttKey)); };
  const ttTracks = m => ttListOf(m).__items;
  const ttListSync = m => syncIndexed(ttListOf(m), ttTracks(m));
  const ttAdd = (m, t) => {
    const items = ttTracks(m);
    if (items.includes(t)) return;
    t.__t.media = m;
    if (t.__t.el) {
      // (track elements' first, in tree order)
      let i = 0;
      while (i < items.length && items[i].__t.el
             && (items[i].__t.el.compareDocumentPosition(t.__t.el) & 4)) i++;
      items.splice(i, 0, t);
    } else items.push(t);
    ttListSync(m);
    // (in tasks of their own: a load of the element does not drop them)
    g.setTimeout(() => ttListOf(m).dispatchEvent(uaEvent(new TrackEvent("addtrack", { track: t }))), 0);
  };
  const ttDrop = (m, t) => {
    const items = ttTracks(m), i = items.indexOf(t);
    if (i < 0) return;
    items.splice(i, 1);
    t.__t.media = null;
    for (const c of t.__t.cues) c.__c.active = false;
    ttListSync(m);
    g.setTimeout(() => ttListOf(m).dispatchEvent(uaEvent(new TrackEvent("removetrack", { track: t }))), 0);
    ttSoon(m);
  };
  // honor user preferences for automatic text track selection: the
  // first default subtitles or captions track shown (no preferences
  // here); default chapters and metadata tracks hidden
  const ttAutoSelect = m => {
    const s = mediaOf(m);
    if (s.ttSelected) return;
    const tracks = ttTracks(m);
    const cands = tracks.filter(t => t.kind === "subtitles" || t.kind === "captions");
    if (cands.length && !cands.some(t => t.__t.mode === "showing")) {
      const d = cands.find(t => t.__t.el && t.__t.el.hasAttribute("default") && t.__t.mode === "disabled");
      if (d) ttSetMode(d, "showing");
    }
    for (const t of tracks)
      if ((t.kind === "chapters" || t.kind === "metadata") && t.__t.el && t.__t.el.hasAttribute("default") && t.__t.mode === "disabled")
        ttSetMode(t, "hidden");
    s.ttSelected = true;
  };
  // ---- the track element
  const trackKind = el => {
    const v = el.getAttribute("kind");
    if (v === null) return "subtitles";
    const l = v.toLowerCase();
    return ttKinds.includes(l) ? l : "metadata";
  };
  const trackEls = new Set();
  const trackOf = el => el.__track || (Object.defineProperty(el, "__track", { value: new TextTrack(ttKey, { el }) }), el.__track);
  // its parent a media element (or no more): its track in that list
  const trackSync = el => {
    const t = trackOf(el), T = t.__t, p = el.parentNode;
    const m = isMediaElement(p) ? p : null;
    if (m === T.media) return;
    if (T.media) ttDrop(T.media, t);
    if (m) {
      ttAdd(m, t);
      g.setTimeout(() => ttAutoSelect(m), 0);
      if (T.mode !== "disabled" && T.readiness === 0) trackStart(el);
    }
  };
  // the track processing model: its resource fetched (CORS as its media
  // element says), parsed, its cues added; load or error at the element
  const trackStart = el => {
    const t = trackOf(el), T = t.__t;
    if (T.running) return;
    if (!isMediaElement(el.parentNode)) return;
    T.running = true;
    const gen = ++T.gen;
    Promise.resolve().then(() => {
      if (gen !== T.gen) return;
      T.readiness = 1;
      const m = el.parentNode;
      const cors = isMediaElement(m) ? m.getAttribute("crossorigin") : null;
      const src = el.getAttribute("src");
      let url = null;
      if (src !== null && src !== "") { try { url = new URL(src, baseUrl()).href; } catch (e) {} }
      T.url = url;
      const done = (ok, parsed) => {
        const fin = () => {
          if (gen !== T.gen) return;
          if (ok) { ttLoaded(t, parsed); T.readiness = 2; }
          else T.readiness = 3;
          T.running = false;
          el.dispatchEvent(new Event(ok ? "load" : "error"));
        };
        g.setTimeout(fin, 0);
      };
      if (url === null) { done(false); return; }
      const mode = cors === null ? "same-origin|same-origin"
        : cors.toLowerCase() === "use-credentials" ? "cors|include" : "cors|same-origin";
      T.cancel = requestAsync("GET", url, null, null, mode, (err, r) => {
        if (gen !== T.gen) return;
        if (err || !r || r.status < 200 || r.status > 299) { done(false); return; }
        let parsed;
        try {
          // (UTF-8; a byte order mark kept: the parser takes one off)
          const text = typeof r.body === "string" ? r.body : new TextDecoder("utf-8", { ignoreBOM: true }).decode(r.body);
          parsed = D("vttParse", text);
        } catch (e) { done(false); return; }
        done(parsed[0] !== "X", parsed);
      });
    });
  };
  // a parsed file's regions and cues, into the track
  const ttLoaded = (t, r) => {
    const regions = [];
    for (let i = 0; i < r.length;) {
      if (r[i] === "R") {
        const g2 = new VTTRegion();
        const R = g2.__r;
        Object.assign(R, { id: r[i + 2], width: +r[i + 3], lines: +r[i + 4], rax: +r[i + 5], ray: +r[i + 6],
                           vax: +r[i + 7], vay: +r[i + 8], scroll: r[i + 9] });
        regions.push(g2);
        i += 10;
      } else if (r[i] === "S") i += 2;
      else if (r[i] === "C") {
        const cue = new VTTCue(+r[i + 2], +r[i + 3], r[i + 4]);
        const c = cue.__c;
        c.id = r[i + 1];
        const ri = +r[i + 5];
        c.region = ri >= 0 ? regions[ri] || null : null;
        c.vertical = r[i + 6]; c.snap = r[i + 7] === "1";
        c.line = r[i + 8] === "auto" ? "auto" : +r[i + 8]; c.lineAlign = r[i + 9];
        c.position = r[i + 10] === "auto" ? "auto" : +r[i + 10]; c.positionAlign = r[i + 11];
        c.size = +r[i + 12]; c.align = r[i + 13];
        c.track = t; c.order = ++ttCueSeq;
        t.__t.cues.push(cue);
        i += 14;
      } else i++;
    }
    ttSort(t);
    ttCuesChanged(t);
  };
  iface("HTMLTrackElement", ["TRACK"], [["src", "u"], ["srclang", "s"], ["label", "s"], ["default", "b"],
    ["kind", "e", null, [ttKinds, "subtitles", "metadata"]]]);
  Object.defineProperties(ifaces.HTMLTrackElement.prototype, {
    readyState: { configurable: true, enumerable: true, get() { return trackOf(this).__t.readiness; } },
    track: { configurable: true, enumerable: true, get() { trackEls.add(this); return trackOf(this); } } });
  Object.entries({ NONE: 0, LOADING: 1, LOADED: 2, ERROR: 3 }).forEach(([k, v]) => {
    Object.defineProperty(ifaces.HTMLTrackElement, k, { value: v, enumerable: true });
    Object.defineProperty(ifaces.HTMLTrackElement.prototype, k, { value: v, enumerable: true }); });
  // its attributes changed: src (its cues emptied, its resource again if
  // shown or hidden)
  const trackAttr = (el, name) => {
    if (name !== "src") return;
    const t = trackOf(el), T = t.__t;
    // (the same URL again: nothing to do)
    const v = el.getAttribute("src");
    let url = null;
    if (v !== null && v !== "") { try { url = new URL(v, baseUrl()).href; } catch (e) {} }
    if (T.url !== undefined && url === T.url && url !== null) return;
    T.gen++; T.running = false;
    if (T.cancel) { try { T.cancel(); } catch (e) {} T.cancel = null; }
    for (const c of T.cues) { c.__c.track = null; c.__c.active = false; }
    T.cues = [];
    setCueList(T.cueList, []);
    if (T.media) ttSoon(T.media);
    if (T.mode !== "disabled") trackStart(el);
  };
  // ---- cues
  const TextTrackCue = ({ TextTrackCue: function () { throw new TypeError("Illegal constructor"); } }).TextTrackCue;
  Object.setPrototypeOf(TextTrackCue.prototype, EventTarget.prototype);
  Object.setPrototypeOf(TextTrackCue, EventTarget);
  Object.defineProperty(TextTrackCue.prototype, Symbol.toStringTag, { configurable: true, value: "TextTrackCue" });
  const finite = (v, what) => { v = Number(v); if (!isFinite(v)) throw new TypeError(what + ": not a finite number"); return v; };
  // (an end time: +Infinity, a cue to the end; not NaN nor -Infinity)
  const endT = (v, what) => { v = Number(v); if (isNaN(v) || v === -Infinity) throw new TypeError(what + ": not a time"); return v; };
  // (a cue's time changed: its place in its track's order, time marches on)
  const cueMoved = cue => { const t = cue.__c.track; if (t) { ttSort(t); ttCuesChanged(t); } };
  Object.defineProperties(TextTrackCue.prototype, {
    track: { configurable: true, enumerable: true, get() { return this.__c.track; } },
    id: { configurable: true, enumerable: true, get() { return this.__c.id; }, set(v) { this.__c.id = String(v); } },
    startTime: { configurable: true, enumerable: true, get() { return this.__c.start; },
      set(v) { v = finite(v, "startTime"); if (v !== this.__c.start) { this.__c.start = v; cueMoved(this); } } },
    // (unrestricted: Infinity, a cue to the end)
    endTime: { configurable: true, enumerable: true, get() { return this.__c.end; },
      set(v) { v = endT(v, "endTime"); if (v !== this.__c.end) { this.__c.end = v; cueMoved(this); } } },
    pauseOnExit: { configurable: true, enumerable: true, get() { return this.__c.pause; }, set(v) { this.__c.pause = !!v; } } });
  onProp(TextTrackCue, "enter"); onProp(TextTrackCue, "exit");
  g.TextTrackCue = TextTrackCue;
  class VTTCue extends TextTrackCue {
    constructor(startTime, endTime, text) {
      if (arguments.length < 3) throw new TypeError("VTTCue: 3 arguments needed");
      const start = finite(startTime, "VTTCue"), end = endT(endTime, "VTTCue");
      const self = Reflect.construct(EventTarget, [], new.target || VTTCue);
      Object.defineProperty(self, "__c", { value: { track: null, id: "", start, end, pause: false, text: String(text),
        region: null, vertical: "", snap: true, line: "auto", lineAlign: "start", position: "auto",
        positionAlign: "auto", size: 100, align: "center", active: false, order: 0 } });
      return self;
    }
    getCueAsHTML() {
      const doc = g.document, frag = doc.createDocumentFragment();
      const r = D("vttCueText", this.__c.text, "");
      const stack = [frag];
      for (let i = 0; i < r.length;) {
        const top = stack[stack.length - 1];
        if (r[i] === "T") { top.appendChild(doc.createTextNode(r[i + 1])); i += 2; }
        else if (r[i] === "P") { top.appendChild(doc.createProcessingInstruction("timestamp", r[i + 1])); i += 2; }
        else if (r[i] === "E") {
          const tag = r[i + 1], classes = r[i + 2], ann = r[i + 3], lang = r[i + 4];
          const name = { c: "span", v: "span", lang: "span" }[tag] || tag;
          const e = doc.createElementNS(XHTML_NS, name);
          if (classes) e.setAttribute("class", classes);
          if (tag === "v") e.setAttribute("title", ann);
          if (tag === "lang") e.setAttribute("lang", lang);
          top.appendChild(e); stack.push(e);
          i += 5;
        } else { stack.pop(); i++; }
      }
      return frag;
    }
  }
  const enumProp = (C, prop, key, values) => Object.defineProperty(C.prototype, prop, { configurable: true, enumerable: true,
    get() { return this[key][prop]; },
    set(v) { v = String(v); if (values.includes(v) && this[key][prop] !== v) { this[key][prop] = v; if (key === "__c") ttCuesChanged2(this); } } });
  const ttCuesChanged2 = cue => { const t = cue.__c.track; if (t && t.__t.media) ttSoon(t.__t.media); };
  const pct = (v, what) => {
    v = finite(v, what);
    if (v < 0 || v > 100) throw new g.DOMException(what + ": not between 0 and 100", "IndexSizeError");
    return v;
  };
  Object.defineProperties(VTTCue.prototype, {
    region: { configurable: true, enumerable: true, get() { return this.__c.region; },
      set(v) { if (v !== null && !(v instanceof VTTRegion)) throw new TypeError("region: not a VTTRegion"); this.__c.region = v; } },
    snapToLines: { configurable: true, enumerable: true, get() { return this.__c.snap; },
      set(v) { this.__c.snap = !!v; ttCuesChanged2(this); } },
    line: { configurable: true, enumerable: true, get() { return this.__c.line; },
      set(v) { this.__c.line = v === "auto" ? "auto" : finite(v, "line"); ttCuesChanged2(this); } },
    position: { configurable: true, enumerable: true, get() { return this.__c.position; },
      set(v) { this.__c.position = v === "auto" ? "auto" : pct(v, "position"); ttCuesChanged2(this); } },
    size: { configurable: true, enumerable: true, get() { return this.__c.size; },
      set(v) { this.__c.size = pct(v, "size"); ttCuesChanged2(this); } },
    text: { configurable: true, enumerable: true, get() { return this.__c.text; },
      set(v) { this.__c.text = String(v); ttCuesChanged2(this); } } });
  enumProp(VTTCue, "vertical", "__c", ["", "rl", "lr"]);
  enumProp(VTTCue, "lineAlign", "__c", ["start", "center", "end"]);
  enumProp(VTTCue, "positionAlign", "__c", ["line-left", "center", "line-right", "auto"]);
  enumProp(VTTCue, "align", "__c", ["start", "center", "end", "left", "right"]);
  g.VTTCue = VTTCue;
  class VTTRegion {
    constructor() {
      Object.defineProperty(this, "__r", { value: { id: "", width: 100, lines: 3, rax: 0, ray: 100, vax: 0, vay: 100, scroll: "" } });
    }
    get id() { return this.__r.id; }
    set id(v) { this.__r.id = String(v); }
    get width() { return this.__r.width; }
    set width(v) { this.__r.width = pct(v, "width"); }
    get lines() { return this.__r.lines; }
    set lines(v) { this.__r.lines = Number(v) >>> 0; }
    get regionAnchorX() { return this.__r.rax; }
    set regionAnchorX(v) { this.__r.rax = pct(v, "regionAnchorX"); }
    get regionAnchorY() { return this.__r.ray; }
    set regionAnchorY(v) { this.__r.ray = pct(v, "regionAnchorY"); }
    get viewportAnchorX() { return this.__r.vax; }
    set viewportAnchorX(v) { this.__r.vax = pct(v, "viewportAnchorX"); }
    get viewportAnchorY() { return this.__r.vay; }
    set viewportAnchorY(v) { this.__r.vay = pct(v, "viewportAnchorY"); }
  }
  enumProp(VTTRegion, "scroll", "__r", ["", "up"]);
  g.VTTRegion = VTTRegion;
  // ---- time marches on (the Standard's, 4.8.11.8): the cues of the
  // shown and hidden tracks at the current position active, the others
  // not; enter and exit (and the cues passed over in normal playback),
  // in time order, then cuechange at each track changed (and at its
  // track element); pause-on-exit
  // (none: no cue current, the element loading again: nothing shown)
  const ttMarch = (m, normal, none) => {
    const s = mediaOf(m);
    const now = s.ready === 0 ? s.defaultStart : s.official;
    const last = s.ttLast === undefined ? now : s.ttLast;
    s.ttLast = now;
    // (normal playback: forwards, a poll's step; a jump, a seek's)
    if (normal && !(now >= last && now - last < 1)) normal = false;
    const tracks = ttTracks(m).filter(t => t.__t.mode !== "disabled");
    const current = [], other = [];
    for (const t of tracks)
      for (const c of t.__t.cues) (!none && c.__c.start <= now && c.__c.end > now ? current : other).push(c);
    // (a cue's end before its start: its start, as browsers take it)
    const endOf = c => Math.max(c.__c.start, c.__c.end);
    const missed = normal ? other.filter(c => c.__c.start >= last && endOf(c) <= now) : [];
    if (current.every(c => c.__c.active) && other.every(c => !c.__c.active) && missed.length === 0) { ttDisplay(m); return; }
    if (normal && other.some(c => c.__c.active && c.__c.pause)) mediaInternalPause(m);
    const events = [];
    for (const c of missed) events.push([c.__c.start, "enter", c]);
    for (const c of other) if (c.__c.active || missed.includes(c)) events.push([endOf(c), "exit", c]);
    for (const c of current) if (!c.__c.active) events.push([c.__c.start, "enter", c]);
    const order = c => c.__c;
    events.sort((a, b) => a[0] - b[0]
      || order(a[2]).start - order(b[2]).start || order(b[2]).end - order(a[2]).end || order(a[2]).order - order(b[2]).order
      || (a[1] === "enter" ? 0 : 1) - (b[1] === "enter" ? 0 : 1));
    for (const [, type, c] of events) mediaTask(m, () => c.dispatchEvent(uaEvent(new Event(type))));
    const affected = [];
    for (const [, , c] of events) if (c.__c.track && !affected.includes(c.__c.track)) affected.push(c.__c.track);
    for (const t of ttTracks(m)) if (affected.includes(t))
      mediaTask(m, () => {
        t.dispatchEvent(uaEvent(new Event("cuechange")));
        if (t.__t.el) t.__t.el.dispatchEvent(uaEvent(new Event("cuechange")));
      });
    for (const c of current) c.__c.active = true;
    for (const c of other) c.__c.active = false;
    for (const t of tracks) setCueList(t.__t.activeList, t.__t.cues.filter(c => c.__c.active));
    ttDisplay(m);
  };
  // a video's captions and subtitles shown: their active cues' text (as
  // plain lines: ruby's text and timestamps left out) and settings, for
  // the window to draw over the picture
  const ttDisplay = m => {
    if (m.localName !== "video") return;
    const s = mediaOf(m);
    const out = [];
    for (const t of ttTracks(m)) {
      const T = t.__t;
      if (T.mode !== "showing" || !(t.kind === "subtitles" || t.kind === "captions")) continue;
      for (const c of T.cues) {
        const C = c.__c;
        if (!C.active || !(c instanceof VTTCue)) continue;
        if (C.plain === undefined || C.plainOf !== C.text) {
          const r = D("vttCueText", C.text, "");
          let text = "", skip = 0;
          for (let i = 0; i < r.length;) {
            if (r[i] === "T") { if (!skip) text += r[i + 1]; i += 2; }
            else if (r[i] === "P") i += 2;
            else if (r[i] === "E") { if (skip || r[i + 1] === "rt") skip++; i += 5; }
            else { if (skip) skip--; i++; }
          }
          C.plain = text; C.plainOf = C.text;
        }
        out.push(C.plain, String(C.line), C.snap ? "1" : "0", C.lineAlign, String(C.position), C.positionAlign,
                 String(C.size), C.align, C.vertical);
      }
    }
    const key = out.join("\u0001");
    if (key === (s.ttShown || "")) return;
    s.ttShown = key;
    try { D("videoCues", m.__h, ...out); } catch (e) {}
  };
  Object.assign(media.prototype, {
    addTextTrack(kind, label, language) {
      if (arguments.length < 1) throw new TypeError("addTextTrack: a kind needed");
      kind = String(kind);
      if (!ttKinds.includes(kind)) throw new TypeError("addTextTrack: " + kind + " is not a text track kind");
      const t = new TextTrack(ttKey, { kind, label: label === undefined ? "" : String(label),
                                       language: language === undefined ? "" : String(language), mode: "hidden", readiness: 2 });
      ttAdd(this, t);
      return t;
    } });
  Object.defineProperty(media.prototype, "textTracks", { configurable: true, enumerable: true, get() { return ttListOf(this); } });
  // ---- Media Source Extensions (W3C, V2: doc/decisions/media.md,
  // choice 7): MediaSource, SourceBuffer, SourceBufferList. The byte
  // streams and their track buffers are mediad's (mse/1: __mse, the bytes
  // straight from here); the objects' states, events and exceptions are
  // here, as the specification's algorithms say. A media element given a
  // MediaSource's object URL attaches it (its session plays from the
  // track buffers); its readyState, buffered, seekable and duration follow
  // the SourceBuffers ----
  const MS = (op, nums, blobs) => g.__mse(op, nums || [], blobs || []);
  const mseKey = {};
  const mseUrls = new Map();               // object URL -> MediaSource
  const msTask = f => g.setTimeout(f, 0);
  const msFire = (t, type) => t.dispatchEvent(uaEvent(new Event(type)));
  // (a type a SourceBuffer takes: WebM or MP4, its codecs named, each
  // one the container carries (no video in an audio type), mediad's)
  // (relaxed: addSourceBuffer's and changeType's, a WebM without its
  // codecs taken as browsers do; isTypeSupported wants them)
  const mseTypeOk = (type, relaxed) => {
    type = String(type);
    const m = /^\s*(video|audio)\/(webm|mp4|mpeg|aac)\s*(;.*)?$/i.exec(type);
    if (!m) return false;
    // (MPEG audio and ADTS: audio, their one codec)
    const raw = /^(mpeg|aac)$/i.test(m[2]);
    if (raw && m[1].toLowerCase() !== "audio") return false;
    // (their byte stream formats name no codecs: a codecs parameter is invalid)
    if (raw && /;\s*codecs\s*=/i.test(m[3] || "")) return false;
    // (a container without parameters: its usual codecs, as browsers answer)
    if (m[3] === undefined && (relaxed || m[2].toLowerCase() !== "webm")) { try { return D("mediaCanPlay", type)[0] !== ""; } catch (e) { return false; } }
    const c = /;\s*codecs\s*=\s*(?:"([^"]*)"|([^;]*))/i.exec(m[3] || "");
    if (!c) return false;
    const list = (c[1] !== undefined ? c[1] : c[2]).split(",").map(x => x.trim());
    if (!list.length || list.some(x => x === "")) return false;
    const webm = m[2].toLowerCase() === "webm", audio = m[1].toLowerCase() === "audio";
    const video = x => /^(vp8|vp8\.0|vp9|vp9\.0|vp0[89]\..+|av01\..+|avc[13]\..+)$/.test(x);
    const ok = x => raw ? (m[2].toLowerCase() === "mpeg" ? /^(mp3|mp4a\.6[9B]|mp4a\.40\.34)$/.test(x) : /^mp4a\.40\.(2|5|29)$/.test(x))
      : webm ? /^(opus|vorbis|vp8|vp8\.0|vp9|vp9\.0|vp09\..+|av01\..+)$/.test(x)
      : /^(mp4a\.40\.(2|5|29)|mp4a\.6[6-9]|mp4a\.6B|mp3|opus|Opus|avc[13]\..+|vp0[89]\..+|av01\..+)$/.test(x);
    if (list.some(x => !ok(x) || (audio && video(x)))) return false;
    try { return D("mediaCanPlay", type)[0] === "probably"; } catch (e) { return false; }
  };
  // a SourceBuffer in activeSourceBuffers while one of its tracks is
  // enabled or selected (addsourcebuffer, removesourcebuffer)
  const mseActiveUpdate = sb => {
    const S = sb.__s, M = S.ms.__m;
    if (S.removed || !S.firstInit) return;
    const on = sb.audioTracks.__items.some(t => t.__on === true) || sb.videoTracks.__items.some(t => t.__on === true);
    const i = M.active.__items.indexOf(sb);
    if (on && i < 0) {
      M.active.__items.push(sb);
      M.active.__items.sort((a, b) => M.sbs.__items.indexOf(a) - M.sbs.__items.indexOf(b));
      syncIndexed(M.active, M.active.__items);
      msTask(() => msFire(M.active, "addsourcebuffer"));
    } else if (!on && i >= 0) {
      M.active.__items.splice(i, 1);
      syncIndexed(M.active, M.active.__items);
      msTask(() => msFire(M.active, "removesourcebuffer"));
    }
  };
  const mseGenerates = type => /^\s*audio\/(mpeg|aac)\s*(;|$)/i.test(type);
  const rangesOf = blob => {
    const d = new Float64Array(blob), l = [];
    for (let i = 0; i + 1 < d.length; i += 2) l.push([d[i], d[i + 1]]);
    return l;
  };
  const intersectRanges = (a, b) => {
    const r = [];
    let i = 0, j = 0;
    while (i < a.length && j < b.length) {
      const lo = Math.max(a[i][0], b[j][0]), hi = Math.min(a[i][1], b[j][1]);
      if (lo < hi) r.push([lo, hi]);
      if (a[i][1] < b[j][1]) i++; else j++;
    }
    return r;
  };
  class SourceBufferList extends EventTarget {
    constructor(key) { if (key !== mseKey) throw new TypeError("Illegal constructor"); super(); Object.defineProperty(this, "__items", { value: [] }); }
    get length() { return this.__items.length; }
    [Symbol.iterator]() { return this.__items[Symbol.iterator](); }
  }
  for (const h of ["addsourcebuffer", "removesourcebuffer"]) onProp(SourceBufferList, h);
  const sblAdd = (l, sb) => { l.__items.push(sb); syncIndexed(l, l.__items); msTask(() => msFire(l, "addsourcebuffer")); };
  const sblRemove = (l, sb) => {
    const i = l.__items.indexOf(sb);
    if (i < 0) return false;
    l.__items.splice(i, 1); syncIndexed(l, l.__items);
    msTask(() => msFire(l, "removesourcebuffer"));
    return true;
  };
  g.SourceBufferList = SourceBufferList;
  class MediaSource extends EventTarget {
    constructor() {
      super();
      const id = MS("msNew")[0][0];
      Object.defineProperty(this, "__m", { value: { id, readyState: "closed", duration: NaN, el: null,
        sbs: new SourceBufferList(mseKey), active: new SourceBufferList(mseKey), live: null } });
    }
    static isTypeSupported(type) { return mseTypeOk(type); }
    static get canConstructInDedicatedWorker() { return false; }
    get sourceBuffers() { return this.__m.sbs; }
    get activeSourceBuffers() { return this.__m.active; }
    get readyState() { return this.__m.readyState; }
    get duration() { return this.__m.readyState === "closed" ? NaN : this.__m.duration; }
    set duration(v) {
      v = Number(v);
      if (isNaN(v) || v < 0) throw new TypeError("duration: not a time");
      const M = this.__m;
      if (M.readyState !== "open") throw new g.DOMException("duration: the MediaSource is not open", "InvalidStateError");
      if (M.sbs.__items.some(sb => sb.__s.updating)) throw new g.DOMException("duration: a SourceBuffer is updating", "InvalidStateError");
      msDurationChange(this, v);
    }
    addSourceBuffer(type) {
      type = String(type);
      if (type === "") throw new TypeError("addSourceBuffer: an empty type");
      if (!mseTypeOk(type, true)) throw new g.DOMException("addSourceBuffer: " + type + " is not supported", "NotSupportedError");
      const M = this.__m;
      if (M.readyState !== "open") throw new g.DOMException("addSourceBuffer: the MediaSource is not open", "InvalidStateError");
      let r;
      try { r = MS("sbAdd", [M.id], [new TextEncoder().encode(type)]); }
      catch (e) {
        const m = String(e && e.message || e);
        throw new g.DOMException(m, /^QuotaExceededError/.test(m) ? "QuotaExceededError" : "NotSupportedError");
      }
      const sb = Reflect.construct(EventTarget, [], SourceBuffer);
      // (the generate timestamps flag: MPEG audio's and ADTS's; their mode sequence)
      const generate = mseGenerates(type);
      Object.defineProperty(sb, "__s", { value: { id: r[0][0], ms: this, updating: false, mode: generate ? "sequence" : "segments", ts: 0, generate,
        winStart: 0, winEnd: Infinity, removed: false, firstInit: false, parsingMedia: false, pending: 0,
        audio: [], video: [], ranges: [] } });
      sblAdd(M.sbs, sb);
      return sb;
    }
    removeSourceBuffer(sb) {
      const M = this.__m;
      if (!(sb instanceof SourceBuffer)) throw new TypeError("removeSourceBuffer: not a SourceBuffer");
      if (!M.sbs.__items.includes(sb)) throw new g.DOMException("removeSourceBuffer: not this MediaSource's", "NotFoundError");
      const S = sb.__s;
      if (S.updating) {
        S.pending++;                        // (the append's task dropped)
        S.updating = false;
        msTask(() => { msFire(sb, "abort"); msFire(sb, "updateend"); });
      }
      mseTracksRemove(sb, M.el ? mediaOf(M.el) : null);
      sblRemove(M.active, sb);
      sblRemove(M.sbs, sb);
      S.removed = true;
      try { MS("sbRemove", [S.id]); } catch (e) {}
      if (M.el) mseUpdateReady(M.el);
    }
    endOfStream(error) {
      const M = this.__m;
      if (error !== undefined && error !== "network" && error !== "decode") throw new TypeError("endOfStream: network or decode");
      if (M.readyState !== "open") throw new g.DOMException("endOfStream: the MediaSource is not open", "InvalidStateError");
      if (M.sbs.__items.some(sb => sb.__s.updating)) throw new g.DOMException("endOfStream: a SourceBuffer is updating", "InvalidStateError");
      msEndOfStream(this, error);
    }
    setLiveSeekableRange(start, end) {
      const M = this.__m;
      if (M.readyState !== "open") throw new g.DOMException("setLiveSeekableRange: the MediaSource is not open", "InvalidStateError");
      start = Number(start); end = Number(end);
      if (!(start >= 0) || !(start <= end)) throw new TypeError("setLiveSeekableRange: a bad range");
      M.live = [start, end];
    }
    clearLiveSeekableRange() {
      const M = this.__m;
      if (M.readyState !== "open") throw new g.DOMException("clearLiveSeekableRange: the MediaSource is not open", "InvalidStateError");
      M.live = null;
    }
  }
  for (const h of ["sourceopen", "sourceended", "sourceclose"]) onProp(MediaSource, h);
  g.MediaSource = MediaSource;
  // (ended, a change: open again, sourceopen)
  const msReopen = ms => {
    const M = ms.__m;
    if (M.readyState !== "ended") return;
    M.readyState = "open";
    try { MS("msEnded", [M.id, 0]); } catch (e) {}
    msTask(() => msFire(ms, "sourceopen"));
  };
  // the highest end time of the SourceBuffers' ranges
  // (the track buffers' ranges', each track's own: not the intersection)
  const msHighest = ms => {
    let hi = 0;
    for (const sb of ms.__m.sbs.__items) {
      let e = NaN;
      try { e = MS("sbEnd", [sb.__s.id])[0][0]; } catch (x) {}
      if (e > hi && isFinite(e)) hi = e;
    }
    return hi;
  };
  // the duration change algorithm
  const msDurationChange = (ms, v) => {
    const M = ms.__m;
    if (M.duration === v) return;
    // (not below the start of the last frame buffered)
    for (const sb of M.sbs.__items) {
      let hi = NaN;
      try { hi = MS("sbHighest", [sb.__s.id])[0][0]; } catch (e) {}
      if (v < hi) throw new g.DOMException("duration: less than the start of a frame buffered", "InvalidStateError");
    }
    if (v < msHighest(ms)) v = msHighest(ms);
    M.duration = v;
    try { MS("msDuration", [M.id, v]); } catch (e) {}
    if (M.el) {
      const s = mediaOf(M.el);
      s.duration = v;
      if (s.ready > 0) mediaTask(M.el, () => mfire(M.el, "durationchange"));
      if (s.ready > 0 && v < s.official) mediaSeekTo(M.el, v);
    }
  };
  // the end of stream algorithm
  const msEndOfStream = (ms, error) => {
    const M = ms.__m;
    M.readyState = "ended";
    msTask(() => msFire(ms, "sourceended"));
    if (error === undefined) {
      const hi = msHighest(ms);
      try { msDurationChange(ms, hi); } catch (e) {}
      try { MS("msEnded", [M.id, 1]); } catch (e) {}
      if (M.el) mseUpdateReady(M.el);
      return;
    }
    if (!M.el) return;
    const el = M.el, s = mediaOf(el);
    if (s.ready === 0) { if (s.fail) s.fail(error === "network" ? "a network error (endOfStream)" : "a decode error (endOfStream)"); return; }
    s.error = newMediaError(error === "network" ? 2 : 3, "endOfStream(\"" + error + "\")");
    mediaTask(el, () => mfire(el, "error"));
  };
  class SourceBuffer extends EventTarget {
    constructor() { throw new TypeError("Illegal constructor"); }
    get mode() { return this.__s.mode; }
    set mode(v) {
      v = String(v);
      if (v !== "segments" && v !== "sequence") return;
      const S = this.__s;
      if (S.removed) throw new g.DOMException("mode: removed from its MediaSource", "InvalidStateError");
      if (S.updating) throw new g.DOMException("mode: updating", "InvalidStateError");
      if (S.generate && v === "segments") throw new TypeError("mode: segments, for a byte stream without timestamps");
      msReopen(S.ms);
      if (S.parsingMedia) throw new g.DOMException("mode: a media segment is being parsed", "InvalidStateError");
      S.mode = v;
      try { MS("sbMode", [S.id, v === "sequence" ? 1 : 0, NaN]); } catch (e) {}
    }
    get updating() { return this.__s.updating; }
    get buffered() {
      const S = this.__s;
      if (S.removed) throw new g.DOMException("buffered: removed from its MediaSource", "InvalidStateError");
      try { S.ranges = rangesOf(MS("sbBuffered", [S.id])[1][0]); } catch (e) {}
      // (the same object while its ranges stay the same)
      const key = JSON.stringify(S.ranges);
      if (S.bufKey !== key) { S.bufKey = key; S.bufObj = timeRanges(S.ranges); }
      return S.bufObj;
    }
    get timestampOffset() { return this.__s.ts; }
    set timestampOffset(v) {
      v = Number(v);
      if (!isFinite(v)) throw new TypeError("timestampOffset: not a finite number");
      const S = this.__s;
      if (S.removed) throw new g.DOMException("timestampOffset: removed from its MediaSource", "InvalidStateError");
      if (S.updating) throw new g.DOMException("timestampOffset: updating", "InvalidStateError");
      msReopen(S.ms);
      if (S.parsingMedia) throw new g.DOMException("timestampOffset: a media segment is being parsed", "InvalidStateError");
      S.ts = v;
      // (sequence: the next coded frame group's start)
      if (S.mode === "sequence") try { MS("sbMode", [S.id, 1, v]); } catch (e) {}
    }
    get appendWindowStart() { return this.__s.winStart; }
    set appendWindowStart(v) {
      v = Number(v);
      if (!isFinite(v)) throw new TypeError("appendWindowStart: not a finite number");
      const S = this.__s;
      if (S.removed) throw new g.DOMException("appendWindowStart: removed from its MediaSource", "InvalidStateError");
      if (S.updating) throw new g.DOMException("appendWindowStart: updating", "InvalidStateError");
      if (v < 0 || v >= S.winEnd) throw new TypeError("appendWindowStart: out of range");
      S.winStart = v;
    }
    get appendWindowEnd() { return this.__s.winEnd; }
    set appendWindowEnd(v) {
      v = Number(v);
      const S = this.__s;
      if (S.removed) throw new g.DOMException("appendWindowEnd: removed from its MediaSource", "InvalidStateError");
      if (S.updating) throw new g.DOMException("appendWindowEnd: updating", "InvalidStateError");
      if (isNaN(v)) throw new TypeError("appendWindowEnd: NaN");
      if (v <= S.winStart) throw new TypeError("appendWindowEnd: not after appendWindowStart");
      S.winEnd = v;
    }
    get audioTracks() { const S = this.__s; return S.alist || (S.alist = makeAudioTrackList([])); }
    get videoTracks() { const S = this.__s; return S.vlist || (S.vlist = makeVideoTrackList([])); }
    get textTracks() { const S = this.__s; return S.tlist || (S.tlist = new TextTrackList(ttKey)); }
    appendBuffer(data) {
      const sb = this, S = sb.__s;
      let bytes;
      // (a detached buffer: no bytes, as WebIDL has it)
      if (data instanceof ArrayBuffer || (typeof SharedArrayBuffer === "function" && data instanceof SharedArrayBuffer)) bytes = data.detached === true ? new Uint8Array(0) : new Uint8Array(data);
      else if (ArrayBuffer.isView(data)) bytes = data.buffer.detached === true ? new Uint8Array(0) : new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
      else throw new TypeError("appendBuffer: not a BufferSource");
      // the prepare append algorithm
      if (S.removed) throw new g.DOMException("appendBuffer: removed from its MediaSource", "InvalidStateError");
      if (S.updating) throw new g.DOMException("appendBuffer: updating", "InvalidStateError");
      const M = S.ms.__m;
      if (M.el && mediaOf(M.el).error) throw new g.DOMException("appendBuffer: the media element has an error", "InvalidStateError");
      msReopen(S.ms);
      const now = M.el ? M.el.currentTime : 0;
      let room = 1;
      try { room = MS("sbEvict", [S.id, now, bytes.length])[0][0]; } catch (e) {}
      if (!room) throw new g.DOMException("appendBuffer: the SourceBuffer is full", "QuotaExceededError");
      bytes = bytes.slice();
      S.updating = true;
      const ticket = ++S.pending;
      msTask(() => msFire(sb, "updatestart"));
      // the buffer append algorithm (in a task: the segment parser loop)
      msTask(() => {
        if (ticket !== S.pending || S.removed) return;
        let r;
        try { r = MS("sbAppend", [S.id, S.ts, S.winStart, S.winEnd, S.mode === "sequence" ? 1 : 0], [bytes]); }
        catch (e) { r = [[0, 0, S.ts, 0, NaN, NaN, NaN], [new ArrayBuffer(0), new TextEncoder().encode(String(e && e.message || e)).buffer]]; }
        const [n, b] = r;
        if (n[1]) S.ts = n[2];
        S.parsingMedia = !!n[7];
        S.ranges = rangesOf(b[0]);
        const desc = new TextDecoder().decode(b[1] || new ArrayBuffer(0));
        if (!n[0]) { sbAppendError(sb, desc); return; }
        if (n[3] > 0) sbInitReceived(sb, desc, n[4]);
        // (frames past the duration: the duration grows)
        // (none before the first initialization segment: the duration NaN)
        if (!isNaN(n[5]) && !isNaN(M.duration) && n[5] > M.duration) { try { msDurationChange(S.ms, n[5]); } catch (e) {} }
        // (the element's metadata and current data first: their events
        // queued before update and updateend, as the buffer append
        // algorithm has them; enough data, and a seek's end, after, as
        // browsers' pipelines tell them)
        if (M.el) mseUpdateReady(M.el, true);
        S.updating = false;
        msTask(() => { msFire(sb, "update"); msFire(sb, "updateend"); if (M.el) mseUpdateReady(M.el); });
      });
    }
    abort() {
      const S = this.__s;
      if (S.removed) throw new g.DOMException("abort: removed from its MediaSource", "InvalidStateError");
      if (S.ms.__m.readyState !== "open") throw new g.DOMException("abort: the MediaSource is not open", "InvalidStateError");
      if (S.removing) throw new g.DOMException("abort: a removal is running", "InvalidStateError");
      if (S.updating) {
        S.pending++;
        S.updating = false;
        msTask(() => { msFire(this, "abort"); msFire(this, "updateend"); });
      }
      try { MS("sbAbort", [S.id, S.mode === "sequence" ? 1 : 0]); } catch (e) {}
      S.winStart = 0;
      S.winEnd = Infinity;
    }
    changeType(type) {
      type = String(type);
      const S = this.__s;
      if (type === "") throw new TypeError("changeType: an empty type");
      if (S.removed) throw new g.DOMException("changeType: removed from its MediaSource", "InvalidStateError");
      if (S.updating) throw new g.DOMException("changeType: updating", "InvalidStateError");
      if (!mseTypeOk(type, true)) throw new g.DOMException("changeType: " + type + " is not supported", "NotSupportedError");
      msReopen(S.ms);
      try { MS("sbChangeType", [S.id], [new TextEncoder().encode(type)]); }
      catch (e) { throw new g.DOMException("changeType: " + type + " is not supported", "NotSupportedError"); }
      // (the generate timestamps flag, the new type's; set: mode sequence)
      S.generate = mseGenerates(type);
      if (S.generate) S.mode = "sequence";
    }
    remove(start, end) {
      const sb = this, S = sb.__s;
      start = Number(start); end = Number(end);
      if (S.removed) throw new g.DOMException("remove: removed from its MediaSource", "InvalidStateError");
      if (S.updating) throw new g.DOMException("remove: updating", "InvalidStateError");
      const M = S.ms.__m;
      if (isNaN(M.duration)) throw new TypeError("remove: the duration is NaN");
      if (isNaN(start) || start < 0 || start > M.duration) throw new TypeError("remove: a bad start");
      if (isNaN(end) || end <= start) throw new TypeError("remove: a bad end");
      msReopen(S.ms);
      S.updating = true; S.removing = true;
      const ticket = ++S.pending;
      msTask(() => msFire(sb, "updatestart"));
      msTask(() => {
        if (ticket !== S.pending || S.removed) { S.removing = false; return; }
        try { S.ranges = rangesOf(MS("sbRemoveRange", [S.id, start, end])[1][0]); } catch (e) {}
        S.updating = false; S.removing = false;
        msFire(sb, "update");
        msFire(sb, "updateend");
        if (M.el) mseUpdateReady(M.el);
      });
    }
  }
  for (const h of ["updatestart", "update", "updateend", "error", "abort"]) onProp(SourceBuffer, h);
  g.SourceBuffer = SourceBuffer;
  // the append error algorithm: the parser reset (mediad's), error and
  // updateend, then the end of stream with a decode error
  const sbAppendError = (sb, why) => {
    const S = sb.__s;
    S.updating = false;
    msFire(sb, "error");
    msFire(sb, "updateend");
    if (S.ms.__m.readyState === "open") msEndOfStream(S.ms, "decode");
  };
  // the initialization segment received: the duration (if NaN), the
  // SourceBuffer active, its tracks; the element's metadata once every
  // SourceBuffer has had its first
  const sbInitReceived = (sb, desc, duration) => {
    const S = sb.__s, M = S.ms.__m;
    // (one it does not say: positive Infinity; not before the frames the
    // same append has buffered after it)
    if (isNaN(M.duration)) {
      let d = isNaN(duration) ? Infinity : duration;
      const hi = msHighest(S.ms);
      if (d < hi) d = hi;
      try { msDurationChange(S.ms, d); } catch (e) {}
    }
    if (!S.firstInit) {
      S.firstInit = true;
      for (const t of desc.split(";")) { const [k] = t.split(","); if (k === "a") S.audio.push(t); else if (k === "v") S.video.push(t); }
      mseTracksAdd(sb, desc);
      if (!M.active.__items.includes(sb)) {
        // (in sourceBuffers' order)
        M.active.__items.push(sb);
        M.active.__items.sort((a, b) => M.sbs.__items.indexOf(a) - M.sbs.__items.indexOf(b));
        syncIndexed(M.active, M.active.__items);
        msTask(() => msFire(M.active, "addsourcebuffer"));
      }
    }
    if (M.el) {
      const s = mediaOf(M.el);
      if (S.audio.length) s.hasAudio = true;
      if (s.ready === 0 && M.sbs.__items.every(x => x.__s.firstInit)) {
        s.duration = M.duration;

        try { MS("msReady", [M.id]); } catch (e) {}   // (mediad's session: its tracks now)
        mediaReady(M.el, s, 1);
      }
    }
  };
  // a SourceBuffer's tracks (its first initialization segment's): in its
  // lists and its element's, addtrack at each; the first audio track
  // enabled, the first video track selected (none before)
  const mseTracksAdd = (sb, desc) => {
    const S = sb.__s, M = S.ms.__m, s = M.el ? mediaOf(M.el) : null;
    for (const t of desc.split(";")) {
      const [k, id, lang] = t.split(",");
      if (k !== "a" && k !== "v") continue;
      const audio = k === "a";
      const tr = Object.create((audio ? AudioTrack : VideoTrack).prototype);
      Object.defineProperty(tr, "__p", { value: { id: String(id), kind: "main", label: "", language: !lang || lang === "und" ? "" : lang } });
      const sbList = audio ? sb.audioTracks : sb.videoTracks;
      const lists = [sbList];
      if (s) lists.push(audio ? s.msAlist : s.msVlist);
      const others = s ? (audio ? s.msAlist : s.msVlist).__items : sbList.__items;
      Object.defineProperty(tr, "__on", { value: !others.some(x => x.__on === true), writable: true });
      Object.defineProperty(tr, "__sb", { value: sb, writable: true });
      Object.defineProperty(tr, "__lists", { value: lists, writable: true });
      for (const l of lists) {
        l.__items.push(tr);
        Object.defineProperty(l, l.__items.length - 1, { value: tr, enumerable: true, configurable: true });
        msTask(() => l.dispatchEvent(uaEvent(new TrackEvent("addtrack", { track: tr }))));
      }
    }
  };
  // a SourceBuffer's tracks out of the lists (removed, detached):
  // removetrack, and change where one enabled or selected went
  const mseTracksRemove = (sb, s) => {
    for (const sbList of [sb.audioTracks, sb.videoTracks]) {
      for (const tr of sbList.__items.slice()) {
        for (const l of tr.__lists || [sbList]) {
          const i = l.__items.indexOf(tr);
          if (i < 0) continue;
          l.__items.splice(i, 1);
          delete l[l.__items.length];
          l.__items.forEach((v, j) => Object.defineProperty(l, j, { value: v, enumerable: true, configurable: true }));
          msTask(() => l.dispatchEvent(uaEvent(new TrackEvent("removetrack", { track: tr }))));
          if (l !== sbList && tr.__on === true) msTask(() => l.dispatchEvent(uaEvent(new Event("change"))));
        }
        tr.__sb = null;
        tr.__lists = null;
      }
    }
  };
  // the element's buffered: its active SourceBuffers' intersection (ended:
  // each one's last range to the highest end)
  const mseBuffered = el => {
    const M = mediaOf(el).msrc.__m;
    const sbs = M.active.__items;
    if (!sbs.length) return [];
    const hi = msHighest(mediaOf(el).msrc);
    let acc = null;
    for (const sb of sbs) {
      void sb.buffered;                     // (its ranges as mediad has them now)
      const r = sb.__s.ranges.map(x => x.slice());
      if (M.readyState === "ended" && r.length) r[r.length - 1][1] = Math.max(r[r.length - 1][1], hi);
      acc = acc === null ? r : intersectRanges(acc, r);
    }
    return acc || [];
  };
  // the element's readyState from what is buffered at its position: none
  // (HAVE_METADATA, waiting while it plays), up to the position, a little
  // after it, or two seconds or the end (HAVE_ENOUGH_DATA)
  const mseUpdateReady = (el, early) => {
    const s = mediaOf(el);
    if (!s.msrc || s.ready === 0) return;
    const M = s.msrc.__m, pos = s.seeking ? s.official : (s.ready === 0 ? 0 : s.official);
    const r = mseRangeAt(el, pos);
    let to = 1;
    if (r) {
      const ahead = r[1] - pos;
      const atEnd = M.readyState === "ended" && r[1] >= msHighest(s.msrc) - 0.0005;
      to = atEnd || ahead >= 2 ? 4 : ahead > 0.05 ? 3 : 2;
      if (early && to > 2) to = Math.max(2, s.ready);
    }
    // (a seek whose place is buffered now: it ends (seeked) before the
    // readiness climbs (canplay, playing))
    if (s.seeking && r && !early && to > s.ready) {
      mediaSeekDone(el, s);
      Promise.resolve().then(() => { if (!s.seeking) mseUpdateReady(el); });
      return;
    }
    if (to < s.ready) {
      const was = s.ready;
      s.ready = to;
      if (was >= 3 && to < 3 && !s.paused) mediaTask(el, () => { mfire(el, "timeupdate"); mfire(el, "waiting"); });
    } else if (to > s.ready) mediaReady(el, s, to);
    if (s.seeking && r && !early) mediaSeekDone(el, s);
  };
  // attaching (MSE 2.4.1): open, sourceopen; the element's session
  // attached to the MediaSource
  const mseAttach = (el, ms, fail) => {
    const M = ms.__m, s = mediaOf(el);
    // (detached a moment ago: attached again after its sourceclose)
    if (M.closing) { const gen = s.gen; msTask(() => { if (s.gen === gen) mseAttach(el, ms, fail); }); return; }
    if (M.readyState !== "closed") { fail("the MediaSource is attached already"); return; }
    let r;
    try { r = MR("mediaOpenMse", String(M.id), el.localName === "video" ? "1" : "0", el.__h); }
    catch (e) { fail(String(e && e.message || e)); return; }
    if (!r[0]) { fail("no media service"); return; }
    s.res = r[0]; s.fail = fail; s.msrc = ms;
    s.msAlist = makeAudioTrackList([]); s.msVlist = makeVideoTrackList([]);
    M.el = el;
    M.readyState = "open";
    mediaWithRes.set(s, el); s.connected = el.isConnected;
    s.lastBytes = Date.now(); s.stalled = false;
    mediaApplyVolume(el);
    if (s.route) MR("mediaRoute", s.res, String(s.route));
    if (!s.paused) MR("mediaPlay", s.res);
    mediaDelay(el, false);
    msTask(() => msFire(ms, "sourceopen"));
    mediaPolling(el);
  };
  // detaching (MSE 2.4.2): closed, its SourceBuffers removed, sourceclose
  const mseDetach = s => {
    const ms = s.msrc;
    if (!ms) return;
    s.msrc = null;
    const M = ms.__m;
    M.el = null;
    M.readyState = "closed";
    M.duration = NaN;
    for (const sb of M.active.__items.slice()) sblRemove(M.active, sb);
    for (const sb of M.sbs.__items.slice()) {
      mseTracksRemove(sb, s);
      sblRemove(M.sbs, sb);
      sb.__s.removed = true;
      try { MS("sbRemove", [sb.__s.id]); } catch (e) {}
    }
    M.closing = true;
    msTask(() => { M.closing = false; msFire(ms, "sourceclose"); });
  };
  // (an object URL of a MediaSource: URL.createObjectURL's)
  g.__mseRegister = (u, b) => { if (!(b instanceof MediaSource)) return false; mseUrls.set(u, b); return true; };
  g.__mseRevoke = u => mseUrls.delete(u);
  // (the range at t; a range starting a moment after t, that one, as
  // browsers have it (their fudge room): a tenth of a second, or before a
  // first range that starts within a second of 0 (a stream's start: its
  // first frames a moment after it))
  const mseRangeAt = (el, t) => {
    const l = mseBuffered(el);
    return l.find(x => x[0] <= t + 0.0005 && t < x[1] + 0.0005)
      || l.find((x, i) => t >= 0 && t < x[0] && (x[0] - t <= 0.1 || (i === 0 && x[0] < 1)));
  };
  const mseHas = (el, t) => mseRangeAt(el, t) !== undefined;
  // a src set (a script's, the parser's: once the element has its object),
  // a source put in: the algorithms above
  // (for the Web Audio API's MediaElementAudioSourceNode: the element's
  // sound into its node, mediad's, now and for each resource after)
  g.__mediaRoute = (el, node) => {
    const s = mediaOf(el);
    s.route = node;
    if (s.res !== null) MR("mediaRoute", s.res, String(node));
  };
  mediaHook = (op, a) => {
    if (attrOps.has(op)) {
      const el = objects.get(a[0]);
      if (el && trackEls.has(el)) {
        const name = String(op.endsWith("NS") ? a[2] : a[1]).toLowerCase();
        if (!op.endsWith("NS") || a[1] === "" || a[1] === null) trackAttr(el, name);
        return;
      }
      if (!isMediaElement(el)) return;
      const ns = op.endsWith("NS") ? a[1] : "", name = String(op.endsWith("NS") ? a[2] : a[1]).toLowerCase();
      if ((op === "setAttr" || op === "setAttrNS") && ns === "" && name === "src") {
        const s = mediaOf(el);
        // (a MediaSource's object URL: the MediaSource as the URL is parsed
        // now, revoked or not by the time it loads)
        try { const u = new URL(el.getAttribute("src"), baseUrl()).href; s.mseCapture = [u, mseUrls.get(u)]; } catch (e) { s.mseCapture = null; }
        s.srcSeen = true; mediaLoad(el);
      }
      return;
    }
    // removed from a document: at the stable state, still out of it, paused
    if (mediaWithRes.size && (op === "remove" || op === "removeChild" || op === "replaceChild" || op === "replaceAll"
                              || op === "setHtml" || op === "insertHtml" || op === "insert")) {
      for (const [s, el] of mediaWithRes)
        if (s.connected && !el.isConnected) {
          s.connected = false;
          Promise.resolve().then(() => { if (!el.isConnected) mediaInternalPause(el); });
        }
    }
    // (track elements moved: in their media element's list, or out)
    if (trackEls.size && (op === "insert" || op === "remove" || op === "removeChild" || op === "replaceChild"
                          || op === "replaceAll" || op === "setHtml" || op === "insertHtml"))
      for (const t of trackEls) trackSync(t);
    if (op === "insert" || op === "replaceChild" || op === "replaceAll" || op === "setHtml" || op === "insertHtml") {
      const p = objects.get(a[0]);
      if (isMediaElement(p)) mediaSourceIn(p);
      if (op === "setHtml" || op === "insertHtml") mediaScan(p && p.nodeType === 1 ? p : null);
    }
  };
  // media elements made without a script's src (the parser's, innerHTML's):
  // their src, else their sources
  mediaWrapped = (el) => {
    // (a track element: known, its parent looked at)
    if (el.localName === "track" && el.namespaceURI === XHTML_NS) { trackEls.add(el); trackSync(el); return; }
    if (!isMediaElement(el)) return;
    const s = mediaOf(el);
    if (!s.srcSeen && el.hasAttributeNS(null, "src")) { s.srcSeen = true; mediaLoad(el); }
  };
  mediaScan = (root) => {
    const r = root || g.document;
    if (!r || !r.__h) return;
    for (const el of nodesOf(D("queryAll", r.__h, "audio, video, track"))) {
      mediaWrapped(el);
      if (el.localName === "track") continue;
      const s = mediaOf(el);
      if (s.network === 0 && !el.hasAttributeNS(null, "src")) mediaSourceIn(el);
    }
  };
  iface("HTMLVideoElement", ["VIDEO"], [["poster", "u"], ["playsInline", "b", "playsinline"], ["width", "n"], ["height", "n"],
    ["loading", "e", null, [["lazy", "eager"], "eager", "eager"]]], media);
  // its video's own size (0 before its metadata: the Standard's 4.8.9)
  Object.defineProperties(ifaces.HTMLVideoElement.prototype, {
    videoWidth: { configurable: true, enumerable: true, get() { const s = mediaOf(this); return s.ready === 0 ? 0 : s.vw; } },
    videoHeight: { configurable: true, enumerable: true, get() { const s = mediaOf(this); return s.ready === 0 ? 0 : s.vh; } },
    // (Media Playback Quality: the pictures mediad has shown and dropped)
    getVideoPlaybackQuality: { configurable: true, enumerable: true, writable: true, value() {
      const s = mediaOf(this);
      let r = ["0", "0"];
      if (s.res !== null) { try { r = MR("mediaQuality", s.res); } catch (e) {} }
      const q = Object.create(VideoPlaybackQuality.prototype);
      const ro = v => ({ value: v, enumerable: true });
      Object.defineProperties(q, { creationTime: ro(g.performance ? g.performance.now() : 0),
        totalVideoFrames: ro(+r[0] + +r[1]), droppedVideoFrames: ro(+r[1]), corruptedVideoFrames: ro(0) });
      return q;
    } },
  });
  iface("HTMLAudioElement", ["AUDIO"], null, media);
  iface("HTMLSourceElement", ["SOURCE"], [["src", "u"], ["type", "s"], ["srcset", "s"], ["sizes", "s"], ["media", "s"]]);
  iface("HTMLCanvasElement", ["CANVAS"], [["width", "n", null, 300], ["height", "n", null, 150]]);
  // ---- canvas: the HTML Standard's 2D context (4.12.5). Its bitmap is
  // here, RGBA (not premultiplied); drawn by these functions: paths
  // (flattened to lines as they are added, in the bitmap's coordinates),
  // filled by scanlines (4 to a row of pixels, the coverage across exact),
  // strokes made into outlines (joins, caps, dashes) and filled, colours,
  // gradients, patterns, globalAlpha, compositing (Porter-Duff's operators
  // and the blend modes), clipping, shadows, text (Ariadne's fonts: a mask
  // of the run), images (img, canvas, ImageBitmap, OffscreenCanvas). The
  // window draws a canvas's bitmap: sent to Ariadne after the task that
  // drew on it (a microtask). No WebGL (getContext answers null, as a
  // browser without it) ----
  const CanvasGradientI = opaqueInterface("CanvasGradient");
  const CanvasPatternI = opaqueInterface("CanvasPattern");
  const ImageBitmapI = opaqueInterface("ImageBitmap");
  const ctxColorCache = new Map();
  // a CSS colour: [r, g, b, a] (0-255), null if not one; currentcolor:
  // the canvas element's colour (black out of a document)
  function canvasColor(s, el) {
    const k = String(s).trim().toLowerCase();
    if (k === "currentcolor") {
      if (el && el.isConnected && typeof g.getComputedStyle === "function") {
        const c = canvasColor(g.getComputedStyle(el).color);
        if (c) return c;
      }
      return [0, 0, 0, 255];
    }
    let c = ctxColorCache.get(k);
    if (c !== undefined) return c;
    let m;
    if ((m = /^#([0-9a-f]{3,8})$/.exec(k))) {
      let h = m[1];
      if (h.length === 3 || h.length === 4) h = h.replace(/./g, x => x + x);
      c = h.length === 6 || h.length === 8 ? [0, 2, 4, 6].map(i => i < h.length ? parseInt(h.slice(i, i + 2), 16) : 255) : null;
    }
    else if (k === "" || /^(inherit|initial|unset|revert|revert-layer)$/.test(k) || k.includes("var(")) c = null;
    else if ((m = /^(rgba?|hsla?|hwb)\(([^()]*)\)$/.exec(k))) c = colorFunction(m[1], m[2].trim());
    else { const r = D("cssColor", k); c = r.length === 4 ? r.map(Number) : null; }
    if (ctxColorCache.size > 1000) ctxColorCache.clear();
    ctxColorCache.set(k, c);
    return c;
  }
  // rgb(), hsl(), hwb() (CSS Color 4: the legacy syntax, by commas, or
  // the modern, by spaces and a slash); null if not valid
  function colorFunction(fn, body) {
    const NUM = /^[-+]?(?:\d+(?:\.\d+)?|\.\d+)(?:e[-+]?\d+)?$/;
    const tok = t => {
      if (t === "none") return { k: "none", v: 0 };
      if (NUM.test(t)) return { k: "n", v: +t };
      let m;
      if ((m = /^(.*)%$/.exec(t)) && NUM.test(m[1])) return { k: "p", v: +m[1] };
      if ((m = /^(.*?)(deg|rad|grad|turn)$/.exec(t)) && NUM.test(m[1]))
        return { k: "a", v: +m[1] * { deg: 1, rad: 180 / Math.PI, grad: 0.9, turn: 360 }[m[2]] };
      return null;
    };
    let parts, alpha, legacy = body.includes(",");
    if (legacy) {
      parts = body.split(",").map(x => x.trim());
      if (parts.length !== 3 && parts.length !== 4) return null;
      if (parts.some(x => !x || /\s/.test(x))) return null;
      alpha = parts.length === 4 ? parts[3] : null;
      parts = parts.slice(0, 3);
    } else {
      const sl = body.split("/");
      if (sl.length > 2) return null;
      parts = sl[0].trim().split(/\s+/);
      if (parts.length !== 3) return null;
      alpha = sl.length === 2 ? sl[1].trim() : null;
      if (alpha !== null && (!alpha || /\s/.test(alpha))) return null;
    }
    const t = parts.map(tok);
    if (t.some(x => !x)) return null;
    let a = 255;
    if (alpha !== null) {
      const at = tok(alpha);
      if (!at || at.k === "a" || (legacy && at.k === "none")) return null;
      const v = at.k === "p" ? at.v / 100 : at.v;
      a = Math.round(Math.min(1, Math.max(0, v)) * 255);
    }
    if (legacy && t.some(x => x.k === "none")) return null;
    const clamp = v => Math.min(255, Math.max(0, Math.round(v)));
    if (fn === "rgb" || fn === "rgba") {
      if (t.some(x => x.k === "a")) return null;
      if (legacy && !(t.every(x => x.k === "n") || t.every(x => x.k === "p"))) return null;
      return [...t.map(x => clamp(x.k === "p" ? x.v * 2.55 : x.v)), a];
    }
    // hsl, hwb: a hue (a number: degrees), then two percentages (numbers, modern)
    if (t[0].k === "p" || t.slice(1).some(x => x.k === "a")) return null;
    if (legacy && (fn === "hwb" || t.slice(1).some(x => x.k !== "p"))) return null;
    const h = ((t[0].v % 360) + 360) % 360, p1 = t[1].v / 100, p2 = t[2].v / 100;
    let r, gg, b;
    const hue2 = (sat, lig) => {
      const f = n => { const k = (n + h / 30) % 12, am = sat * Math.min(lig, 1 - lig); return lig - am * Math.max(-1, Math.min(k - 3, 9 - k, 1)); };
      return [f(0), f(8), f(4)];
    };
    if (fn === "hwb") {
      let w = Math.max(0, p1), bl = Math.max(0, p2);
      if (w + bl >= 1) { const gray = w / (w + bl); r = gg = b = gray; }
      else { const [R, G, B] = hue2(1, 0.5); [r, gg, b] = [R, G, B].map(v => v * (1 - w - bl) + w); }
    } else [r, gg, b] = hue2(Math.min(1, Math.max(0, p1)), Math.min(1, Math.max(0, p2)));
    return [clamp(r * 255), clamp(gg * 255), clamp(b * 255), a];
  }
  // its serialization (HTML's: #rrggbb when opaque, else rgba() with the
  // shortest alpha that gives the same byte)
  function canvasColorString(c) {
    const h = v => (v < 16 ? "0" : "") + v.toString(16);
    if (c[3] === 255) return "#" + h(c[0]) + h(c[1]) + h(c[2]);
    let s = "0";
    if (c[3] > 0) for (let d = 1; d <= 6; d++) { s = String(+(c[3] / 255).toFixed(d)); if (Math.round(+s * 255) === c[3]) break; }
    return "rgba(" + c[0] + ", " + c[1] + ", " + c[2] + ", " + s + ")";
  }
  const fin = (...a) => { for (const v of a) if (!Number.isFinite(v)) return false; return true; };
  const needArgs = (args, n, what) => {
    if (args.length < n) throw new TypeError(what + ": " + n + " arguments needed, " + args.length + " given");
  };
  // ---- matrices: [a, b, c, d, e, f] (x' = a x + c y + e, y' = b x + d y + f) ----
  const mMul = (m, n) => [m[0] * n[0] + m[2] * n[1], m[1] * n[0] + m[3] * n[1], m[0] * n[2] + m[2] * n[3],
                          m[1] * n[2] + m[3] * n[3], m[0] * n[4] + m[2] * n[5] + m[4], m[1] * n[4] + m[3] * n[5] + m[5]];
  const mInv = m => {
    const det = m[0] * m[3] - m[1] * m[2];
    if (!det || !Number.isFinite(det)) return null;
    return [m[3] / det, -m[1] / det, -m[2] / det, m[0] / det,
            (m[2] * m[5] - m[3] * m[4]) / det, (m[1] * m[4] - m[0] * m[5]) / det];
  };
  const mScale = m => Math.sqrt(Math.max(Math.abs(m[0] * m[3] - m[1] * m[2]), 1e-12));
  const IDENT = [1, 0, 0, 1, 0, 0];
  // ---- paths: subpaths of points (flat [x0, y0, x1, y1...]), in the
  // coordinates of the matrix they were added through ----
  class PathData {
    constructor() { this.subs = []; }
    clone() { const p = new PathData(); p.subs = this.subs.map(s => ({ p: s.p.slice(), closed: s.closed })); return p; }
    last() { return this.subs.length ? this.subs[this.subs.length - 1] : null; }
    moveTo(m, x, y) { this.subs.push({ p: [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]], closed: false }); }
    ensure(m, x, y) { if (!this.subs.length) this.moveTo(m, x, y); }
    lineTo(m, x, y) {
      const s = this.last();
      if (!s) return this.moveTo(m, x, y);
      s.p.push(m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
    }
    addDev(X, Y) { this.last().p.push(X, Y); }
    close() {
      const s = this.last();
      if (!s || s.closed) return;
      s.closed = true;
      this.subs.push({ p: [s.p[0], s.p[1]], closed: false, start: true });
    }
    // the last point, in the matrix's coordinates (null: none, or a matrix with no inverse)
    point(m) {
      const s = this.last();
      if (!s) return null;
      const i = mInv(m);
      if (!i) return null;
      const X = s.p[s.p.length - 2], Y = s.p[s.p.length - 1];
      return [i[0] * X + i[2] * Y + i[4], i[1] * X + i[3] * Y + i[5]];
    }
    // a cubic Bézier from the last point (both in the bitmap's coordinates)
    cubicDev(x0, y0, x1, y1, x2, y2, x3, y3) {
      const len = Math.hypot(x1 - x0, y1 - y0) + Math.hypot(x2 - x1, y2 - y1) + Math.hypot(x3 - x2, y3 - y2);
      const n = Math.max(1, Math.min(200, Math.ceil(Math.sqrt(len) * 1.5)));
      for (let i = 1; i <= n; i++) {
        const t = i / n, u = 1 - t;
        const a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t;
        this.addDev(a * x0 + b * x1 + c * x2 + d * x3, a * y0 + b * y1 + c * y2 + d * y3);
      }
    }
    quadraticCurveTo(m, cx, cy, x, y) {
      this.ensure(m, cx, cy);
      const s = this.last(), X0 = s.p[s.p.length - 2], Y0 = s.p[s.p.length - 1];
      const CX = m[0] * cx + m[2] * cy + m[4], CY = m[1] * cx + m[3] * cy + m[5];
      const X = m[0] * x + m[2] * y + m[4], Y = m[1] * x + m[3] * y + m[5];
      this.cubicDev(X0, Y0, X0 + 2 / 3 * (CX - X0), Y0 + 2 / 3 * (CY - Y0), X + 2 / 3 * (CX - X), Y + 2 / 3 * (CY - Y), X, Y);
    }
    bezierCurveTo(m, c1x, c1y, c2x, c2y, x, y) {
      this.ensure(m, c1x, c1y);
      const s = this.last(), X0 = s.p[s.p.length - 2], Y0 = s.p[s.p.length - 1];
      const t = (x, y) => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]];
      const [A, B] = t(c1x, c1y), [C, E] = t(c2x, c2y), [X, Y] = t(x, y);
      this.cubicDev(X0, Y0, A, B, C, E, X, Y);
    }
    // an ellipse's arc (HTML's ellipse(): a line to its start, then the arc)
    ellipse(m, x, y, rx, ry, rot, a0, a1, ccw) {
      const TAU = 2 * Math.PI;
      // (the end angle reached going the arc's way: a whole turn past a
      // multiple of one, as browsers draw arc(x, y, r, 0, 2 * PI, true))
      let sweep;
      if (!ccw && a1 - a0 >= TAU) sweep = TAU;
      else if (ccw && a0 - a1 >= TAU) sweep = -TAU;
      else if (!ccw && a0 > a1) sweep = TAU - ((a0 - a1) % TAU);
      else if (ccw && a0 < a1) sweep = -(TAU - ((a1 - a0) % TAU));
      else sweep = a1 - a0;
      const cr = Math.cos(rot), sr = Math.sin(rot);
      const pt = a => { const ex = rx * Math.cos(a), ey = ry * Math.sin(a); return [x + ex * cr - ey * sr, y + ex * sr + ey * cr]; };
      const [sx, sy] = pt(a0);
      if (this.subs.length) this.lineTo(m, sx, sy); else this.moveTo(m, sx, sy);
      const r = Math.max(rx, ry) * mScale(m);
      const step = Math.min(0.03, r > 0.5 ? 2 * Math.acos(Math.max(-1, 1 - 0.2 / r)) : Math.PI / 2);
      const n = Math.max(1, Math.min(2000, Math.ceil(Math.abs(sweep) / step)));
      for (let i = 1; i <= n; i++) { const [px, py] = pt(a0 + sweep * i / n); this.lineTo(m, px, py); }
    }
    arcTo(m, x1, y1, x2, y2, r) {
      this.ensure(m, x1, y1);
      const p0 = this.point(m);
      if (!p0) return;
      const [x0, y0] = p0;
      const ax = x0 - x1, ay = y0 - y1, bx = x2 - x1, by = y2 - y1;
      const la = Math.hypot(ax, ay), lb = Math.hypot(bx, by);
      const cross = ax * by - ay * bx;
      if ((x0 === x1 && y0 === y1) || (x1 === x2 && y1 === y2) || r === 0 || la === 0 || lb === 0 || Math.abs(cross) < 1e-9 * la * lb)
        return this.lineTo(m, x1, y1);
      const ux = ax / la, uy = ay / la, vx = bx / lb, vy = by / lb;
      const cos = Math.max(-1, Math.min(1, ux * vx + uy * vy)), th = Math.acos(cos);
      const d = r / Math.tan(th / 2);
      const t1x = x1 + ux * d, t1y = y1 + uy * d, t2x = x1 + vx * d, t2y = y1 + vy * d;
      const bxs = ux + vx, bys = uy + vy, bl = Math.hypot(bxs, bys);
      const h = r / Math.sin(th / 2);
      const cx = x1 + bxs / bl * h, cy = y1 + bys / bl * h;
      const s0 = Math.atan2(t1y - cy, t1x - cx), s1 = Math.atan2(t2y - cy, t2x - cx);
      this.lineTo(m, t1x, t1y);
      this.ellipse(m, cx, cy, r, r, 0, s0, s1, cross > 0);
    }
    rect(m, x, y, w, h) {
      this.moveTo(m, x, y); this.lineTo(m, x + w, y); this.lineTo(m, x + w, y + h); this.lineTo(m, x, y + h); this.close();
    }
    roundRect(m, x, y, w, h, radii) {
      const w0 = w, h0 = h;
      // the corners' radii: [x, y] each, upper left, upper right, lower right, lower left
      const n = radii.length;
      const pick = n === 1 ? [0, 0, 0, 0] : n === 2 ? [0, 1, 0, 1] : n === 3 ? [0, 1, 2, 1] : [0, 1, 2, 3];
      let c = pick.map(i => radii[i].slice());
      if (w < 0) { x += w; w = -w; c = [c[1], c[0], c[3], c[2]]; }
      if (h < 0) { y += h; h = -h; c = [c[3], c[2], c[1], c[0]]; }
      const f = Math.min(1, w / (c[0][0] + c[1][0]) || Infinity, h / (c[1][1] + c[2][1]) || Infinity,
                         w / (c[2][0] + c[3][0]) || Infinity, h / (c[3][1] + c[0][1]) || Infinity);
      if (f < 1) c = c.map(([a, b]) => [a * f, b * f]);
      // (a negative width or height, not both: drawn the other way round)
      const back = (w0 < 0) !== (h0 < 0), from = this.subs.length;
      const [ul, ur, lr, ll] = c, P = Math.PI;
      this.moveTo(m, x + ul[0], y);
      this.lineTo(m, x + w - ur[0], y);
      if (ur[0] && ur[1]) this.ellipse(m, x + w - ur[0], y + ur[1], ur[0], ur[1], 0, -P / 2, 0, false);
      this.lineTo(m, x + w, y + h - lr[1]);
      if (lr[0] && lr[1]) this.ellipse(m, x + w - lr[0], y + h - lr[1], lr[0], lr[1], 0, 0, P / 2, false);
      this.lineTo(m, x + ll[0], y + h);
      if (ll[0] && ll[1]) this.ellipse(m, x + ll[0], y + h - ll[1], ll[0], ll[1], 0, P / 2, P, false);
      this.lineTo(m, x, y + ul[1]);
      if (ul[0] && ul[1]) this.ellipse(m, x + ul[0], y + ul[1], ul[0], ul[1], 0, P, 1.5 * P, false);
      this.close();
      if (back) {
        const sub = this.subs[from], q = sub.p, r = [];
        for (let i = q.length - 2; i >= 0; i -= 2) r.push(q[i], q[i + 1]);
        sub.p = r;
      }
    }
    // the path through a matrix (a Path2D drawn with the context's)
    mapped(m) {
      if (m === IDENT || (m[0] === 1 && m[1] === 0 && m[2] === 0 && m[3] === 1 && m[4] === 0 && m[5] === 0)) return this;
      const p = new PathData();
      p.subs = this.subs.map(s => {
        const q = new Array(s.p.length);
        for (let i = 0; i < s.p.length; i += 2) {
          const x = s.p[i], y = s.p[i + 1];
          q[i] = m[0] * x + m[2] * y + m[4]; q[i + 1] = m[1] * x + m[3] * y + m[5];
        }
        return { p: q, closed: s.closed, start: s.start };
      });
      return p;
    }
  }
  // roundRect's radii (HTML's steps): [x, y] each; null: not finite (nothing drawn)
  function roundRadii(radii) {
    const list = radii === undefined ? [0] : (typeof radii === "object" && radii !== null && typeof radii[Symbol.iterator] === "function") ? [...radii] : [radii];
    if (list.length < 1 || list.length > 4) throw new RangeError("roundRect: 1 to 4 radii");
    const out = [];
    for (const r of list) {
      if (typeof r === "object" && r !== null) {
        const x = Number(r.x === undefined ? 0 : r.x), y = Number(r.y === undefined ? 0 : r.y);
        if (!fin(x, y)) return null;
        if (x < 0 || y < 0) throw new RangeError("roundRect: a negative radius");
        out.push([x, y]);
      } else {
        const v = Number(r);
        if (!fin(v)) return null;
        if (v < 0) throw new RangeError("roundRect: a negative radius");
        out.push([v, v]);
      }
    }
    return out;
  }
  // the path-building methods, shared by the context and Path2D (this.__p,
  // this.__m(): the matrix points go through)
  const pathMethods = {
    closePath() { this.__p.close(); },
    moveTo(x, y) { needArgs(arguments, 2, "moveTo"); x = +x; y = +y; if (fin(x, y)) this.__p.moveTo(this.__m(), x, y); },
    lineTo(x, y) { needArgs(arguments, 2, "lineTo"); x = +x; y = +y; if (fin(x, y)) this.__p.lineTo(this.__m(), x, y); },
    quadraticCurveTo(cx, cy, x, y) {
      needArgs(arguments, 4, "quadraticCurveTo"); cx = +cx; cy = +cy; x = +x; y = +y;
      if (fin(cx, cy, x, y)) this.__p.quadraticCurveTo(this.__m(), cx, cy, x, y);
    },
    bezierCurveTo(a, b, c, d, x, y) {
      needArgs(arguments, 6, "bezierCurveTo"); a = +a; b = +b; c = +c; d = +d; x = +x; y = +y;
      if (fin(a, b, c, d, x, y)) this.__p.bezierCurveTo(this.__m(), a, b, c, d, x, y);
    },
    arcTo(x1, y1, x2, y2, r) {
      needArgs(arguments, 5, "arcTo"); x1 = +x1; y1 = +y1; x2 = +x2; y2 = +y2; r = +r;
      if (!fin(x1, y1, x2, y2, r)) return;
      if (r < 0) throw new g.DOMException("arcTo: a negative radius", "IndexSizeError");
      this.__p.arcTo(this.__m(), x1, y1, x2, y2, r);
    },
    rect(x, y, w, h) {
      needArgs(arguments, 4, "rect"); x = +x; y = +y; w = +w; h = +h;
      if (fin(x, y, w, h)) this.__p.rect(this.__m(), x, y, w, h);
    },
    roundRect(x, y, w, h, radii) {
      needArgs(arguments, 4, "roundRect"); x = +x; y = +y; w = +w; h = +h;
      const r = roundRadii(radii);
      if (fin(x, y, w, h) && r) this.__p.roundRect(this.__m(), x, y, w, h, r);
    },
    arc(x, y, r, a0, a1, ccw = false) {
      needArgs(arguments, 5, "arc"); x = +x; y = +y; r = +r; a0 = +a0; a1 = +a1;
      if (!fin(x, y, r, a0, a1)) return;
      if (r < 0) throw new g.DOMException("arc: a negative radius", "IndexSizeError");
      this.__p.ellipse(this.__m(), x, y, r, r, 0, a0, a1, !!ccw);
    },
    ellipse(x, y, rx, ry, rot, a0, a1, ccw = false) {
      needArgs(arguments, 7, "ellipse"); x = +x; y = +y; rx = +rx; ry = +ry; rot = +rot; a0 = +a0; a1 = +a1;
      if (!fin(x, y, rx, ry, rot, a0, a1)) return;
      if (rx < 0 || ry < 0) throw new g.DOMException("ellipse: a negative radius", "IndexSizeError");
      this.__p.ellipse(this.__m(), x, y, rx, ry, rot, a0, a1, !!ccw);
    }
  };
  // a DOMMatrix2DInit's numbers (HTML's setTransform(transform), Path2D's addPath)
  function matrix2D(o) {
    if (o === undefined || o === null) return IDENT.slice();
    if (typeof o !== "object") throw new TypeError("not a DOMMatrix2DInit");
    const pick = (a, b, d) => { const v = o[a] !== undefined ? o[a] : o[b] !== undefined ? o[b] : d; return +v; };
    if (o.a !== undefined && o.m11 !== undefined && !Object.is(+o.a, +o.m11)) throw new TypeError("a and m11 differ");
    if (o.b !== undefined && o.m12 !== undefined && !Object.is(+o.b, +o.m12)) throw new TypeError("b and m12 differ");
    if (o.c !== undefined && o.m21 !== undefined && !Object.is(+o.c, +o.m21)) throw new TypeError("c and m21 differ");
    if (o.d !== undefined && o.m22 !== undefined && !Object.is(+o.d, +o.m22)) throw new TypeError("d and m22 differ");
    if (o.e !== undefined && o.m41 !== undefined && !Object.is(+o.e, +o.m41)) throw new TypeError("e and m41 differ");
    if (o.f !== undefined && o.m42 !== undefined && !Object.is(+o.f, +o.m42)) throw new TypeError("f and m42 differ");
    return [pick("a", "m11", 1), pick("b", "m12", 0), pick("c", "m21", 0), pick("d", "m22", 1), pick("e", "m41", 0), pick("f", "m42", 0)];
  }
  class Path2D {
    constructor(p) {
      Object.defineProperty(this, "__p", { value: p instanceof Path2D ? p.__p.clone() : new PathData(), writable: true, configurable: true });
      if (typeof p === "string") svgPathInto(this, p);
    }
    __m() { return IDENT; }
    addPath(p, tr) {
      needArgs(arguments, 1, "addPath");
      if (!(p instanceof Path2D)) throw new TypeError("addPath: not a Path2D");
      const m = matrix2D(tr);
      if (!fin(...m)) return;
      for (const s of p.__p.mapped(m).subs) this.__p.subs.push({ p: s.p.slice(), closed: s.closed, start: s.start });
    }
  }
  Object.assign(Path2D.prototype, pathMethods);
  g.Path2D = Path2D;
  // an SVG path's data into a Path2D (SVG 2's grammar; at its first error,
  // what came before it)
  function svgPathInto(P, d) {
    const toks = String(d).match(/[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/g) || [];
    let i = 0, cmd = null, cx = 0, cy = 0, sx = 0, sy = 0, lc = null, lq = null;
    const num = () => { if (i >= toks.length || /[a-z]/i.test(toks[i])) throw 0; return +toks[i++]; };
    const flag = () => { const t = toks[i]; if (t === "0" || t === "1") { i++; return t === "1"; } if (t && /^[01]/.test(t)) { toks[i] = t.slice(1); return t[0] === "1"; } throw 0; };
    try {
      while (i < toks.length) {
        if (/[a-z]/i.test(toks[i])) cmd = toks[i++];
        else if (!cmd) break;
        const rel = cmd === cmd.toLowerCase(), C = cmd.toUpperCase();
        const ox = rel ? cx : 0, oy = rel ? cy : 0;
        switch (C) {
          case "M": { const x = num() + ox, y = num() + oy; P.moveTo(x, y); cx = sx = x; cy = sy = y; cmd = rel ? "l" : "L"; lc = lq = null; break; }
          case "L": { const x = num() + ox, y = num() + oy; P.lineTo(x, y); cx = x; cy = y; lc = lq = null; break; }
          case "H": { cx = num() + ox; P.lineTo(cx, cy); lc = lq = null; break; }
          case "V": { cy = num() + oy; P.lineTo(cx, cy); lc = lq = null; break; }
          case "C": { const a = num() + ox, b = num() + oy, c = num() + ox, e = num() + oy, x = num() + ox, y = num() + oy;
                      P.bezierCurveTo(a, b, c, e, x, y); lc = [c, e]; lq = null; cx = x; cy = y; break; }
          case "S": { const a = lc ? 2 * cx - lc[0] : cx, b = lc ? 2 * cy - lc[1] : cy;
                      const c = num() + ox, e = num() + oy, x = num() + ox, y = num() + oy;
                      P.bezierCurveTo(a, b, c, e, x, y); lc = [c, e]; lq = null; cx = x; cy = y; break; }
          case "Q": { const a = num() + ox, b = num() + oy, x = num() + ox, y = num() + oy;
                      P.quadraticCurveTo(a, b, x, y); lq = [a, b]; lc = null; cx = x; cy = y; break; }
          case "T": { const a = lq ? 2 * cx - lq[0] : cx, b = lq ? 2 * cy - lq[1] : cy, x = num() + ox, y = num() + oy;
                      P.quadraticCurveTo(a, b, x, y); lq = [a, b]; lc = null; cx = x; cy = y; break; }
          case "A": {
            const rx0 = Math.abs(num()), ry0 = Math.abs(num()), rot = num() * Math.PI / 180, large = flag(), sweep = flag();
            const x = num() + ox, y = num() + oy;
            svgArc(P, cx, cy, rx0, ry0, rot, large, sweep, x, y); cx = x; cy = y; lc = lq = null; break;
          }
          case "Z": P.closePath(); cx = sx; cy = sy; lc = lq = null; break;
        }
      }
    } catch (e) { if (e !== 0) throw e; }
  }
  // SVG's arc (its endpoint parameters to the centre's: SVG 2's B.2.4)
  function svgArc(P, x1, y1, rx, ry, phi, large, sweep, x2, y2) {
    if (rx === 0 || ry === 0 || (x1 === x2 && y1 === y2)) { P.lineTo(x2, y2); return; }
    const c = Math.cos(phi), s = Math.sin(phi);
    const dx = (x1 - x2) / 2, dy = (y1 - y2) / 2;
    const xp = c * dx + s * dy, yp = -s * dx + c * dy;
    const lam = xp * xp / (rx * rx) + yp * yp / (ry * ry);
    if (lam > 1) { rx *= Math.sqrt(lam); ry *= Math.sqrt(lam); }
    let k = Math.sqrt(Math.max(0, (rx * rx * ry * ry - rx * rx * yp * yp - ry * ry * xp * xp) / (rx * rx * yp * yp + ry * ry * xp * xp)));
    if (large === sweep) k = -k;
    const cxp = k * rx * yp / ry, cyp = -k * ry * xp / rx;
    const cx = c * cxp - s * cyp + (x1 + x2) / 2, cy = s * cxp + c * cyp + (y1 + y2) / 2;
    const ang = (ux, uy, vx, vy) => Math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
    const a0 = ang(1, 0, (xp - cxp) / rx, (yp - cyp) / ry);
    let da = ang((xp - cxp) / rx, (yp - cyp) / ry, (-xp - cxp) / rx, (-yp - cyp) / ry);
    if (!sweep && da > 0) da -= 2 * Math.PI; else if (sweep && da < 0) da += 2 * Math.PI;
    P.ellipse(cx, cy, rx, ry, phi, a0, a0 + da, !sweep);
  }
  // ---- filling: a path's coverage of the bitmap's pixels (0 to 1), in the
  // box its points span (within W x H): 4 scanlines to a row of pixels,
  // each span's ends exact across; null if it covers nothing ----
  function rasterize(polys, W, H, evenodd, R) {
    let minx = Infinity, miny = Infinity, maxx = -Infinity, maxy = -Infinity;
    const E = [];
    for (const p of polys) {
      const n = p.length >> 1;
      if (n < 2) continue;
      for (let i = 0; i < n; i++) {
        const x0 = p[2 * i], y0 = p[2 * i + 1], j = (i + 1) % n, x1 = p[2 * j], y1 = p[2 * j + 1];
        if (!(Number.isFinite(x0) && Number.isFinite(y0) && Number.isFinite(x1) && Number.isFinite(y1))) continue;
        if (x0 < minx) minx = x0; if (x0 > maxx) maxx = x0; if (y0 < miny) miny = y0; if (y0 > maxy) maxy = y0;
        if (y0 === y1) continue;
        if (y0 < y1) E.push([y0, y1, x0, (x1 - x0) / (y1 - y0), 1]);
        else E.push([y1, y0, x1, (x0 - x1) / (y0 - y1), -1]);
      }
    }
    if (!E.length) return null;
    // (within the bitmap, or the region R: more around it for a shadow)
    const bx0 = Math.max(R ? R.x0 : 0, Math.floor(minx)), by0 = Math.max(R ? R.y0 : 0, Math.floor(miny));
    const bx1 = Math.min(R ? R.x1 : W, Math.ceil(maxx)), by1 = Math.min(R ? R.y1 : H, Math.ceil(maxy));
    if (bx1 <= bx0 || by1 <= by0) return null;
    const bw = bx1 - bx0, bh = by1 - by0;
    const cov = new Float32Array(bw * bh), row = new Float32Array(bw + 1), run = new Float32Array(bw + 1);
    E.sort((a, b) => a[0] - b[0]);
    const S = 4, wgt = 1 / S;
    let next = 0, active = [];
    const xs = [], ds = [];
    // (rows above the box's top: edges that end before it are passed)
    for (let y = by0; y < by1; y++) {
      for (let k = 0; k < S; k++) {
        const sy = y + (k + 0.5) / S;
        while (next < E.length && E[next][0] <= sy) active.push(E[next++]);
        if (active.length && active.some(e => e[1] <= sy)) active = active.filter(e => e[1] > sy);
        xs.length = 0; ds.length = 0;
        for (const e of active) {
          if (e[0] > sy) continue;
          const x = e[2] + (sy - e[0]) * e[3];
          // (in order of x: insertion, the lists are short)
          let i = xs.length;
          while (i > 0 && xs[i - 1] > x) { xs[i] = xs[i - 1]; ds[i] = ds[i - 1]; i--; }
          xs[i] = x; ds[i] = e[4];
        }
        let w = 0;
        for (let i = 0; i + 1 < xs.length; i++) {
          w += ds[i];
          if (evenodd ? (w & 1) === 0 : w === 0) continue;
          let xa = xs[i] - bx0, xb = xs[i + 1] - bx0;
          if (xa < 0) xa = 0; if (xb > bw) xb = bw;
          if (xb <= xa) continue;
          const ia = Math.floor(xa), ib = Math.floor(xb);
          if (ia === ib) { row[ia] += (xb - xa) * wgt; continue; }
          row[ia] += (ia + 1 - xa) * wgt;
          if (ib > ia + 1) { run[ia + 1] += wgt; run[ib] -= wgt; }
          if (ib < bw) row[ib] += (xb - ib) * wgt;
        }
      }
      let acc = 0;
      const o = (y - by0) * bw;
      for (let i = 0; i < bw; i++) {
        acc += run[i];
        const v = row[i] + acc;
        cov[o + i] = v > 1 ? 1 : v < 1e-6 ? 0 : v;
        row[i] = 0; run[i] = 0;
      }
      run[bw] = 0; row[bw] = 0;
    }
    return { x0: bx0, y0: by0, w: bw, h: bh, cov };
  }
  // a point inside a path's polygons (by its fill rule)
  function pointInPolys(polys, x, y, evenodd) {
    let w = 0;
    for (const p of polys) {
      const n = p.length >> 1;
      for (let i = 0; i < n; i++) {
        const x0 = p[2 * i], y0 = p[2 * i + 1], j = (i + 1) % n, x1 = p[2 * j], y1 = p[2 * j + 1];
        // (a point on an edge is in)
        const cr = (x1 - x0) * (y - y0) - (x - x0) * (y1 - y0);
        if (Math.abs(cr) < 1e-9 && x >= Math.min(x0, x1) && x <= Math.max(x0, x1) && y >= Math.min(y0, y1) && y <= Math.max(y0, y1)) return true;
        if (y0 <= y) { if (y1 > y && cr > 0) w++; }
        else if (y1 <= y && cr < 0) w--;
      }
    }
    return evenodd ? (w & 1) !== 0 : w !== 0;
  }
  const polysOf = P => P.subs.filter(s => s.p.length >= 4).map(s => s.p);
  // ---- strokes: a path's outline, as polygons of the same orientation
  // (filled by the nonzero rule: their union), in the bitmap's coordinates:
  // made where the line's width is, the user's space (the matrix's) ----
  function strokePolys(P, st, m) {
    const inv = mInv(m);
    if (!inv) return [];
    const hw = st.lineWidth / 2, out = [];
    const toUser = (X, Y) => [inv[0] * X + inv[2] * Y + inv[4], inv[1] * X + inv[3] * Y + inv[5]];
    const toDev = (x, y) => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]];
    const poly = pts => {
      // positively oriented (the nonzero union), in the bitmap's coordinates
      let a = 0;
      for (let i = 0; i < pts.length; i += 2) { const j = (i + 2) % pts.length; a += pts[i] * pts[j + 1] - pts[j] * pts[i + 1]; }
      const q = [];
      if (a < 0) for (let i = pts.length - 2; i >= 0; i -= 2) q.push(pts[i], pts[i + 1]);
      else q.push(...pts);
      for (let i = 0; i < q.length; i += 2) { const [X, Y] = toDev(q[i], q[i + 1]); q[i] = X; q[i + 1] = Y; }
      out.push(q);
    };
    const nCircle = Math.max(8, Math.min(128, Math.ceil(hw * mScale(m) * 1.2)));
    const circle = (x, y) => {
      const q = [];
      for (let i = 0; i < nCircle; i++) { const a = 2 * Math.PI * i / nCircle; q.push(x + hw * Math.cos(a), y + hw * Math.sin(a)); }
      poly(q);
    };
    // the subpaths in user space, consecutive equal points as one
    let lines = [];
    for (const s of P.subs) {
      if (s.p.length < 4) continue;
      const q = [];
      for (let i = 0; i < s.p.length; i += 2) {
        const [x, y] = toUser(s.p[i], s.p[i + 1]);
        if (q.length && Math.abs(q[q.length - 2] - x) < 1e-9 && Math.abs(q[q.length - 1] - y) < 1e-9) continue;
        q.push(x, y);
      }
      if (s.closed && q.length >= 4 && Math.abs(q[0] - q[q.length - 2]) < 1e-9 && Math.abs(q[1] - q[q.length - 1]) < 1e-9) q.length -= 2;
      lines.push({ q, closed: s.closed && q.length >= 4 });
    }
    // dashes: each "on" stretch a line of its own
    if (st.dash.length) lines = dashed(lines, st.dash, st.dashOffset);
    for (const { q, closed } of lines) {
      const n = q.length >> 1;
      if (n === 1) {
        // a zero-length subpath: its caps alone (none with butt; HTML prunes
        // zero-length segments, browsers draw round and square caps)
        continue;
      }
      const segs = closed ? n : n - 1;
      for (let i = 0; i < segs; i++) {
        const j = (i + 1) % n;
        const x0 = q[2 * i], y0 = q[2 * i + 1], x1 = q[2 * j], y1 = q[2 * j + 1];
        const len = Math.hypot(x1 - x0, y1 - y0);
        if (!len) continue;
        let ux = (x1 - x0) / len, uy = (y1 - y0) / len;
        const nx = -uy * hw, ny = ux * hw;
        let ax = x0, ay = y0, bx = x1, by = y1;
        // (a hair longer where another segment follows: no slivers between them)
        const eps = 1e-3 / mScale(m);
        if (closed || i > 0) { ax -= ux * eps; ay -= uy * eps; }
        if (closed || i < segs - 1) { bx += ux * eps; by += uy * eps; }
        if (!closed && st.lineCap === "square") {
          if (i === 0) { ax -= ux * hw; ay -= uy * hw; }
          if (i === segs - 1) { bx += ux * hw; by += uy * hw; }
        }
        poly([ax + nx, ay + ny, bx + nx, by + ny, bx - nx, by - ny, ax - nx, ay - ny]);
      }
      // joins: at each inner point (and every point of a closed line)
      const joinAt = i => {
        const p = (i - 1 + n) % n, k = (i + 1) % n;
        const x = q[2 * i], y = q[2 * i + 1];
        let ax = x - q[2 * p], ay = y - q[2 * p + 1], bx = q[2 * k] - x, by = q[2 * k + 1] - y;
        const la = Math.hypot(ax, ay), lb = Math.hypot(bx, by);
        if (!la || !lb) return;
        ax /= la; ay /= la; bx /= lb; by /= lb;
        const cross = ax * by - ay * bx, dot = ax * bx + ay * by;
        if (Math.abs(cross) < 1e-12 && dot > 0) return;
        if (st.lineJoin === "round" && !(dot > 0.999)) return circle(x, y);
        // the outer side: the normals away from the turn
        const s = cross > 0 ? -1 : 1;
        const n1x = -ay * hw * s, n1y = ax * hw * s, n2x = -by * hw * s, n2y = bx * hw * s;
        if (st.lineJoin === "miter") {
          const cosH = Math.sqrt(Math.max(0, (1 + dot) / 2));
          if (cosH > 1e-9 && 1 / cosH <= st.miterLimit) {
            const mx = n1x + n2x, my = n1y + n2y, ml = Math.hypot(mx, my);
            if (ml > 1e-12) {
              const d = hw / cosH;
              poly([x, y, x + n1x, y + n1y, x + mx / ml * d, y + my / ml * d, x + n2x, y + n2y]);
              return;
            }
          }
        }
        poly([x, y, x + n1x, y + n1y, x + n2x, y + n2y]);
      };
      if (closed) for (let i = 0; i < n; i++) joinAt(i);
      else for (let i = 1; i < n - 1; i++) joinAt(i);
      if (!closed && st.lineCap === "round") { circle(q[0], q[1]); circle(q[2 * n - 2], q[2 * n - 1]); }
    }
    return out;
  }
  // a line's dashes (lineDash, lineDashOffset): its "on" stretches, open lines
  function dashed(lines, dash, offset) {
    const total = dash.reduce((a, b) => a + b, 0);
    if (!(total > 0)) return lines;
    const out = [];
    for (const { q, closed } of lines) {
      const n = q.length >> 1;
      let idx = 0, left = dash[0], on = true;
      // the offset: as far into the pattern
      let off = ((offset % total) + total) % total;
      while (off > 0) {
        if (off >= left) { off -= left; idx = (idx + 1) % dash.length; left = dash[idx]; on = idx % 2 === 0; }
        else { left -= off; off = 0; }
      }
      let cur = on ? [q[0], q[1]] : null;
      const segs = closed ? n : n - 1;
      for (let i = 0; i < segs; i++) {
        const j = (i + 1) % n;
        let x0 = q[2 * i], y0 = q[2 * i + 1];
        const x1 = q[2 * j], y1 = q[2 * j + 1];
        let len = Math.hypot(x1 - x0, y1 - y0);
        const ux = len ? (x1 - x0) / len : 0, uy = len ? (y1 - y0) / len : 0;
        while (len > 0) {
          if (left > len) {
            left -= len; len = 0;
            if (cur) cur.push(x1, y1);
          } else {
            x0 += ux * left; y0 += uy * left; len -= left;
            if (cur) { cur.push(x0, y0); out.push({ q: cur, closed: false }); cur = null; }
            idx = (idx + 1) % dash.length; left = dash[idx]; on = idx % 2 === 0;
            if (on) cur = [x0, y0];
          }
        }
      }
      if (cur && cur.length >= 4) out.push({ q: cur, closed: false });
    }
    return out;
  }
  // ---- paint: a gradient's colours, by t (0 to 1), a table of them ----
  function gradientTable(stops) {
    const N = 1024, tab = new Uint8ClampedArray(N * 4);
    const s = stops;
    for (let i = 0; i < N; i++) {
      const t = i / (N - 1);
      let c;
      if (t <= s[0][0]) c = s[0][1];
      else if (t >= s[s.length - 1][0]) c = s[s.length - 1][1];
      else {
        let k = 0;
        while (k + 1 < s.length && s[k + 1][0] < t) k++;
        // (stops at one offset: the last of them from there on)
        while (k + 1 < s.length && s[k + 1][0] === s[k][0]) k++;
        const a = s[k], b = s[Math.min(k + 1, s.length - 1)];
        const f = b[0] > a[0] ? (t - a[0]) / (b[0] - a[0]) : 1;
        c = [0, 1, 2, 3].map(q => a[1][q] + (b[1][q] - a[1][q]) * f);
      }
      tab[4 * i] = c[0]; tab[4 * i + 1] = c[1]; tab[4 * i + 2] = c[2]; tab[4 * i + 3] = c[3];
    }
    return tab;
  }
  // the source's colours over a box (non-premultiplied RGBA, 0-255, a
  // Float32Array), or one colour for all ([r, g, b, a]); null: nothing
  function paintOf(style, box, m, ctx) {
    if (Array.isArray(style)) return style;
    const inv = mInv(m);
    if (!inv) return null;
    const { x0, y0, w, h } = box;
    const out = new Float32Array(w * h * 4);
    if (style instanceof CanvasGradientI) {
      const st = style.__stops;
      if (!st.length) return null;
      const stops = st.map((s, i) => [s[0], s[1], i]).sort((a, b) => a[0] - b[0] || a[2] - b[2]);
      const tab = gradientTable(stops), a = style.__args;
      for (let j = 0; j < h; j++)
        for (let i = 0; i < w; i++) {
          const X = x0 + i + 0.5, Y = y0 + j + 0.5;
          const x = inv[0] * X + inv[2] * Y + inv[4], y = inv[1] * X + inv[3] * Y + inv[5];
          let t;
          if (style.__kind === "linear") {
            const dx = a[2] - a[0], dy = a[3] - a[1], l2 = dx * dx + dy * dy;
            if (!l2) return null;
            t = ((x - a[0]) * dx + (y - a[1]) * dy) / l2;
          } else if (style.__kind === "radial") {
            const [cx0, cy0, r0, cx1, cy1, r1] = a;
            if (cx0 === cx1 && cy0 === cy1 && r0 === r1) return null;
            const cdx = cx1 - cx0, cdy = cy1 - cy0, dr = r1 - r0, px = x - cx0, py = y - cy0;
            const A = cdx * cdx + cdy * cdy - dr * dr, B = px * cdx + py * cdy + r0 * dr, C = px * px + py * py - r0 * r0;
            t = NaN;
            if (Math.abs(A) < 1e-9) { if (B) { const u = C / (2 * B); if (r0 + u * dr >= 0) t = u; } }
            else {
              const disc = B * B - A * C;
              if (disc >= 0) {
                const sq = Math.sqrt(disc), u1 = (B + sq) / A, u2 = (B - sq) / A;
                const hi = Math.max(u1, u2), lo = Math.min(u1, u2);
                if (r0 + hi * dr >= 0) t = hi; else if (r0 + lo * dr >= 0) t = lo;
              }
            }
            if (Number.isNaN(t)) continue;
          } else {
            const ang = Math.atan2(y - a[2], x - a[1]) - a[0];
            t = ang / (2 * Math.PI); t -= Math.floor(t);
          }
          const k = t <= 0 ? 0 : t >= 1 ? 1023 : Math.round(t * 1023), o = 4 * (j * w + i);
          out[o] = tab[4 * k]; out[o + 1] = tab[4 * k + 1]; out[o + 2] = tab[4 * k + 2]; out[o + 3] = tab[4 * k + 3];
        }
      return out;
    }
    if (style instanceof CanvasPatternI) {
      const src = style.__img;
      const pm = mInv(mMul(m, style.__m || IDENT));
      if (!pm) return null;
      const rx = style.__rep === "repeat" || style.__rep === "repeat-x", ry = style.__rep === "repeat" || style.__rep === "repeat-y";
      const smooth = ctx && ctx.__s.smoothing;
      for (let j = 0; j < h; j++)
        for (let i = 0; i < w; i++) {
          const X = x0 + i + 0.5, Y = y0 + j + 0.5;
          const u = pm[0] * X + pm[2] * Y + pm[4], v = pm[1] * X + pm[3] * Y + pm[5];
          sampleInto(src, u, v, rx, ry, smooth, out, 4 * (j * w + i));
        }
      return out;
    }
    return null;
  }
  // a picture's colour at (u, v) (its pixels' coordinates): the nearest
  // pixel, or the four around it (smoothing; premultiplied as they mix);
  // repeated or not across each axis (not: transparent out of it)
  function sampleInto(src, u, v, rx, ry, smooth, out, o) {
    const W = src.w, H = src.h, d = src.d;
    const wrap = (k, n, rep) => rep ? ((k % n) + n) % n : k;
    if (!smooth) {
      let x = wrap(Math.floor(u), W, rx), y = wrap(Math.floor(v), H, ry);
      if (x < 0 || y < 0 || x >= W || y >= H) { out[o] = out[o + 1] = out[o + 2] = out[o + 3] = 0; return; }
      const s = 4 * (y * W + x);
      out[o] = d[s]; out[o + 1] = d[s + 1]; out[o + 2] = d[s + 2]; out[o + 3] = d[s + 3];
      return;
    }
    const fx = u - 0.5, fy = v - 0.5, ix = Math.floor(fx), iy = Math.floor(fy), tx = fx - ix, ty = fy - iy;
    let r = 0, gg = 0, b = 0, a = 0;
    for (let k = 0; k < 4; k++) {
      let x = ix + (k & 1), y = iy + (k >> 1);
      const wgt = ((k & 1) ? tx : 1 - tx) * ((k >> 1) ? ty : 1 - ty);
      if (!wgt) continue;
      x = rx ? wrap(x, W, true) : x; y = ry ? wrap(y, H, true) : y;
      if (x < 0 || y < 0 || x >= W || y >= H) {
        // (without repetition the picture's own edge, to its border, then nothing)
        if (rx || ry || u < 0 || v < 0 || u > W || v > H) continue;
        x = Math.max(0, Math.min(W - 1, x)); y = Math.max(0, Math.min(H - 1, y));
      }
      const s = 4 * (y * W + x), al = d[s + 3] * wgt;
      r += d[s] * al; gg += d[s + 1] * al; b += d[s + 2] * al; a += al;
    }
    if (a > 0) { out[o] = r / a; out[o + 1] = gg / a; out[o + 2] = b / a; out[o + 3] = a; }
    else out[o] = out[o + 1] = out[o + 2] = out[o + 3] = 0;
  }
  // ---- compositing (Compositing and Blending 1): the operators ----
  const compositeOps = new Set(["clear", "plus-lighter", "source-over", "source-in", "source-out", "source-atop", "destination-over",
    "destination-in", "destination-out", "destination-atop", "lighter", "copy", "xor", "multiply", "screen",
    "overlay", "darken", "lighten", "color-dodge", "color-burn", "hard-light", "soft-light", "difference",
    "exclusion", "hue", "saturation", "color", "luminosity"]);
  // (those that change the bitmap where the source has nothing: all of it, within the clip)
  const unbounded = new Set(["source-in", "source-out", "destination-in", "destination-atop", "copy"]);
  const blendSep = {
    multiply: (s, d) => s * d, screen: (s, d) => s + d - s * d,
    overlay: (s, d) => d <= 0.5 ? 2 * s * d : 1 - 2 * (1 - s) * (1 - d),
    darken: Math.min, lighten: Math.max,
    "color-dodge": (s, d) => d === 0 ? 0 : s >= 1 ? 1 : Math.min(1, d / (1 - s)),
    "color-burn": (s, d) => d >= 1 ? 1 : s <= 0 ? 0 : 1 - Math.min(1, (1 - d) / s),
    "hard-light": (s, d) => s <= 0.5 ? 2 * s * d : 1 - 2 * (1 - s) * (1 - d),
    "soft-light": (s, d) => {
      if (s <= 0.5) return d - (1 - 2 * s) * d * (1 - d);
      const D = d <= 0.25 ? ((16 * d - 12) * d + 4) * d : Math.sqrt(d);
      return d + (2 * s - 1) * (D - d);
    },
    difference: (s, d) => Math.abs(s - d), exclusion: (s, d) => s + d - 2 * s * d
  };
  const lum = (r, gg, b) => 0.3 * r + 0.59 * gg + 0.11 * b;
  const clipColor = c => {
    const l = lum(...c), n = Math.min(...c), x = Math.max(...c);
    if (n < 0) c = c.map(v => l + (v - l) * l / (l - n));
    if (x > 1) c = c.map(v => l + (v - l) * (1 - l) / (x - l));
    return c;
  };
  const setLum = (c, l) => { const d = l - lum(...c); return clipColor(c.map(v => v + d)); };
  const sat = c => Math.max(...c) - Math.min(...c);
  const setSat = (c, s) => {
    const x = Math.max(...c), n = Math.min(...c);
    return c.map(v => x > n ? (v === x ? s : v === n ? 0 : (v - n) * s / (x - n)) : 0);
  };
  const blendNonSep = {
    hue: (s, d) => setLum(setSat(s, sat(d)), lum(...d)),
    saturation: (s, d) => setLum(setSat(d, sat(s)), lum(...d)),
    color: (s, d) => setLum(s, lum(...d)),
    luminosity: (s, d) => setLum(d, lum(...s))
  };
  // a layer (its box: alpha a, 0-1, per pixel; its colours: one, or per
  // pixel, 0-255) composited onto the bitmap px (W x H) by the operator,
  // within the clip (a mask of W x H, or null)
  function compositeLayer(px, W, H, L, op, clip) {
    const bounded = !unbounded.has(op);
    let x0 = 0, y0 = 0, x1 = W, y1 = H;
    if (bounded) { x0 = Math.max(0, L.x0); y0 = Math.max(0, L.y0); x1 = Math.min(W, L.x0 + L.w); y1 = Math.min(H, L.y0 + L.h); }
    if (clip) { x0 = Math.max(x0, clip.x0); y0 = Math.max(y0, clip.y0); x1 = Math.min(x1, clip.x1); y1 = Math.min(y1, clip.y1); }
    const one = !(L.c instanceof Float32Array) ? L.c : null;
    const sep = blendSep[op], nonsep = blendNonSep[op];
    for (let y = y0; y < y1; y++) {
      const ly = y - L.y0, inY = ly >= 0 && ly < L.h;
      for (let x = x0; x < x1; x++) {
        const k = clip ? clip.m[y * W + x] : 1;
        if (k <= 0) continue;
        const lx = x - L.x0, li = inY && lx >= 0 && lx < L.w ? ly * L.w + lx : -1;
        let sa = li >= 0 ? L.a[li] : 0, sr, sg, sb;
        if (one) { sr = one[0]; sg = one[1]; sb = one[2]; }
        else if (li >= 0) { const o = 4 * li; sr = L.c[o]; sg = L.c[o + 1]; sb = L.c[o + 2]; }
        else { sr = sg = sb = 0; }
        if (sa <= 0 && bounded) continue;
        const o = 4 * (y * W + x);
        const da = px[o + 3] / 255;
        sr /= 255; sg /= 255; sb /= 255;
        const dr = px[o] / 255, dg = px[o + 1] / 255, db = px[o + 2] / 255;
        // premultiplied: source and destination
        const Sr = sr * sa, Sg = sg * sa, Sb = sb * sa, Dr = dr * da, Dg = dg * da, Db = db * da;
        let rr, rg, rb, ra;
        switch (op) {
          case "source-over": rr = Sr + Dr * (1 - sa); rg = Sg + Dg * (1 - sa); rb = Sb + Db * (1 - sa); ra = sa + da * (1 - sa); break;
          case "source-in": rr = Sr * da; rg = Sg * da; rb = Sb * da; ra = sa * da; break;
          case "source-out": rr = Sr * (1 - da); rg = Sg * (1 - da); rb = Sb * (1 - da); ra = sa * (1 - da); break;
          case "source-atop": rr = Sr * da + Dr * (1 - sa); rg = Sg * da + Dg * (1 - sa); rb = Sb * da + Db * (1 - sa); ra = da; break;
          case "destination-over": rr = Sr * (1 - da) + Dr; rg = Sg * (1 - da) + Dg; rb = Sb * (1 - da) + Db; ra = sa * (1 - da) + da; break;
          case "destination-in": rr = Dr * sa; rg = Dg * sa; rb = Db * sa; ra = da * sa; break;
          case "destination-out": rr = Dr * (1 - sa); rg = Dg * (1 - sa); rb = Db * (1 - sa); ra = da * (1 - sa); break;
          case "destination-atop": rr = Sr * (1 - da) + Dr * sa; rg = Sg * (1 - da) + Dg * sa; rb = Sb * (1 - da) + Db * sa; ra = sa; break;
          case "clear": { const kk = L.k && li >= 0 ? L.k[li] : sa; rr = Dr * (1 - kk); rg = Dg * (1 - kk); rb = Db * (1 - kk); ra = da * (1 - kk); break; }
          case "lighter": case "plus-lighter": rr = Math.min(1, Sr + Dr); rg = Math.min(1, Sg + Dg); rb = Math.min(1, Sb + Db); ra = Math.min(1, sa + da); break;
          case "copy": rr = Sr; rg = Sg; rb = Sb; ra = sa; break;
          case "xor": rr = Sr * (1 - da) + Dr * (1 - sa); rg = Sg * (1 - da) + Dg * (1 - sa); rb = Sb * (1 - da) + Db * (1 - sa); ra = sa * (1 - da) + da * (1 - sa); break;
          default: {
            let br, bg, bb;
            if (sep) { br = sep(sr, dr); bg = sep(sg, dg); bb = sep(sb, db); }
            else [br, bg, bb] = nonsep([sr, sg, sb], [dr, dg, db]);
            ra = sa + da * (1 - sa);
            rr = Sr * (1 - da) + Dr * (1 - sa) + sa * da * br;
            rg = Sg * (1 - da) + Dg * (1 - sa) + sa * da * bg;
            rb = Sb * (1 - da) + Db * (1 - sa) + sa * da * bb;
          }
        }
        if (k < 1) { rr = rr * k + Dr * (1 - k); rg = rg * k + Dg * (1 - k); rb = rb * k + Db * (1 - k); ra = ra * k + da * (1 - k); }
        if (ra <= 0) { px[o] = px[o + 1] = px[o + 2] = px[o + 3] = 0; continue; }
        px[o] = rr / ra * 255; px[o + 1] = rg / ra * 255; px[o + 2] = rb / ra * 255; px[o + 3] = ra * 255;
      }
    }
  }
  // a box blur three times over an alpha mask: about a Gaussian of
  // deviation sigma (HTML's shadows: shadowBlur / 2)
  function blurAlpha(a, w, h, sigma) {
    if (sigma < 0.5) return a;
    const r = Math.max(1, Math.round(Math.sqrt(12 * sigma * sigma / 3 + 1) / 2 - 0.5));
    let src = a, tmp = new Float32Array(w * h);
    for (let pass = 0; pass < 3; pass++) {
      for (let y = 0; y < h; y++) {
        let acc = 0;
        const o = y * w;
        for (let x = -r; x <= r; x++) if (x >= 0 && x < w) acc += src[o + x];
        for (let x = 0; x < w; x++) {
          tmp[o + x] = acc / (2 * r + 1);
          const xo = x - r, xi = x + r + 1;
          if (xo >= 0) acc -= src[o + xo];
          if (xi < w) acc += src[o + xi];
        }
      }
      const dst = src === a ? new Float32Array(w * h) : src;
      for (let x = 0; x < w; x++) {
        let acc = 0;
        for (let y = -r; y <= r; y++) if (y >= 0 && y < h) acc += tmp[y * w + x];
        for (let y = 0; y < h; y++) {
          dst[y * w + x] = acc / (2 * r + 1);
          const yo = y - r, yi = y + r + 1;
          if (yo >= 0) acc -= tmp[yo * w + x];
          if (yi < h) acc += tmp[yi * w + x];
        }
      }
      src = dst;
    }
    return src;
  }
  // ---- the font attribute: CSS's font shorthand, as canvases read it ----
  const fontSizeWords = { "xx-small": 9, "x-small": 10, small: 13, medium: 16, large: 18, "x-large": 24, "xx-large": 32, "xxx-large": 48 };
  const fontStretchWords = ["ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "semi-expanded", "expanded", "extra-expanded", "ultra-expanded"];
  function parseCanvasFont(s, el) {
    s = String(s).trim();
    if (!s || /^(inherit|initial|unset|revert|revert-layer)$/i.test(s) || /var\(/i.test(s)) return null;
    if (/^(caption|icon|menu|message-box|small-caption|status-bar)$/i.test(s))
      return { style: "normal", variant: "normal", weight: "normal", stretch: "normal", size: 13, family: "system-ui" };
    const m = /^((?:[\w-]+\s+)*?)((?:[\d.]+(?:e[-+]?\d+)?)(?:[a-z]+|%)|xx-small|x-small|small|medium|large|x-large|xx-large|xxx-large|larger|smaller)(\s*\/\s*(?:normal|[\d.]+(?:[a-z]+|%)?))?\s+(.+)$/i.exec(s);
    if (!m) return null;
    const f = { style: "normal", variant: "normal", weight: "normal", stretch: "normal" };
    const seen = new Set();
    for (const w0 of m[1].trim().split(/\s+/).filter(Boolean)) {
      const w = w0.toLowerCase();
      if (w === "normal") continue;
      if ((w === "italic" || w === "oblique") && !seen.has("style")) { f.style = w; seen.add("style"); }
      else if (w === "small-caps" && !seen.has("variant")) { f.variant = w; seen.add("variant"); }
      else if (/^(bold|bolder|lighter)$/.test(w) && !seen.has("weight")) { f.weight = w; seen.add("weight"); }
      else if (/^\d+(\.\d+)?$/.test(w) && +w >= 1 && +w <= 1000 && !seen.has("weight")) { f.weight = +w === 400 ? "normal" : String(+w); seen.add("weight"); }
      else if (fontStretchWords.includes(w) && !seen.has("stretch")) { f.stretch = w; seen.add("stretch"); }
      else return null;
    }
    // the size: em and % of the canvas's font (10px out of a document)
    const base = () => {
      if (el && el.isConnected && typeof g.getComputedStyle === "function") { const v = parseFloat(g.getComputedStyle(el).fontSize); if (v > 0) return v; }
      return 10;
    };
    const sz = m[2].toLowerCase();
    let px;
    if (sz in fontSizeWords) px = fontSizeWords[sz];
    else if (sz === "larger") px = base() * 1.2;
    else if (sz === "smaller") px = base() / 1.2;
    else {
      const u = /^([\d.]+(?:e[-+]?\d+)?)([a-z]+|%)$/.exec(sz);
      if (!u) return null;
      const v = +u[1], unit = u[2];
      const vw = g.innerWidth || 0, vh = g.innerHeight || 0;
      const units = { px: 1, pt: 4 / 3, pc: 16, in: 96, cm: 96 / 2.54, mm: 96 / 25.4, q: 96 / 101.6 };
      if (unit in units) px = v * units[unit];
      else if (unit === "em") px = v * base();
      else if (unit === "%") px = v / 100 * base();
      else if (unit === "rem") { const r = g.document && g.document.documentElement && g.getComputedStyle ? parseFloat(g.getComputedStyle(g.document.documentElement).fontSize) : 16; px = v * (r > 0 ? r : 16); }
      else if (unit === "ex" || unit === "ch") px = v * base() / 2;
      else if (unit === "vw") px = v * vw / 100;
      else if (unit === "vh") px = v * vh / 100;
      else if (unit === "vmin") px = v * Math.min(vw, vh) / 100;
      else if (unit === "vmax") px = v * Math.max(vw, vh) / 100;
      else return null;
    }
    if (!(px >= 0) || !Number.isFinite(px)) return null;
    // the families: names (several words) or quoted, by commas
    const fams = [];
    for (const part of m[4].split(",")) {
      const p = part.trim();
      if (/^"[^"]*"$|^'[^']*'$/.test(p)) fams.push(p);
      else if (/^-?[a-z_][\w-]*(\s+-?[a-z_][\w-]*)*$/i.test(p) && !/^(inherit|initial|unset|revert|revert-layer|default)$/i.test(p))
        fams.push(/^(serif|sans-serif|monospace|cursive|fantasy|system-ui|ui-serif|ui-sans-serif|ui-monospace|ui-rounded|math|emoji|fangsong)$/i.test(p) ? p.toLowerCase() : p.replace(/\s+/g, " "));
      else return null;
    }
    if (!fams.length) return null;
    f.size = px;
    f.family = fams.join(", ");
    return f;
  }
  const fontString = f => [f.style, f.variant === "small-caps" ? f.variant : "normal", f.weight, f.stretch]
    .filter(v => v !== "normal").concat([+f.size.toFixed(4) + "px", f.family]).join(" ");
  const fontWeightNumber = w => w === "bold" || w === "bolder" ? 700 : w === "lighter" ? 300 : w === "normal" ? 400 : +w;
  // a run's metrics and ink (Ariadne's fonts): kept, the last few hundred
  const textCache = new Map();
  function textRun(f, text, mask) {
    const key = [f.family, f.weight, f.style, f.size, mask ? 1 : 0, text].join("\u0000");
    let r = textCache.get(key);
    if (r) return r;
    const size = Math.max(1, Math.round(f.size));
    const a = D("canvasText", f.family, String(fontWeightNumber(f.weight)), f.style === "normal" ? "0" : "1", String(size), text, mask ? "1" : "0");
    // (Ariadne's font is drawn at whole pixels: scaled to the size asked)
    const k = f.size / Math.max(1, +a[1]);
    r = { width: +a[0] * k, ascent: +a[2] * k, descent: +a[3] * k, k };
    if (mask) {
      r.x0 = +a[4]; r.y0 = +a[5]; r.mw = +a[6]; r.mh = +a[7];
      const s = a[8] || "", ink = new Float32Array(s.length);
      for (let i = 0; i < s.length; i++) ink[i] = s.charCodeAt(i) / 255;
      r.ink = ink;
    }
    if (textCache.size > 300) textCache.clear();
    textCache.set(key, r);
    return r;
  }
  // ---- gradients, patterns ----
  CanvasGradientI.prototype.addColorStop = function (offset, color) {
    needArgs(arguments, 2, "addColorStop");
    offset = +offset;
    if (!Number.isFinite(offset)) throw new TypeError("addColorStop: an offset not finite");
    if (offset < 0 || offset > 1) throw new g.DOMException("addColorStop: an offset out of 0 to 1", "IndexSizeError");
    const c = canvasColor(color, null);
    if (!c) throw new g.DOMException("addColorStop: not a colour: " + color, "SyntaxError");
    this.__stops.push([offset, c]);
  };
  const newGradient = (kind, args, el) => {
    const gr = Object.create(CanvasGradientI.prototype);
    Object.defineProperties(gr, { __kind: { value: kind }, __args: { value: args }, __stops: { value: [] }, __el: { value: el } });
    return gr;
  };
  CanvasPatternI.prototype.setTransform = function (m) {
    const t = matrix2D(m);
    if (fin(...t)) this.__m = t;
  };
  // ---- ImageData ----
  class ImageData {
    constructor(a, b, c, d) {
      needArgs(arguments, 2, "ImageData");
      if (typeof a === "number" || !(a instanceof Uint8ClampedArray)) {
        if (arguments.length >= 3 && c !== undefined && c !== null && typeof c !== "object") throw new TypeError("ImageData: not a settings dictionary");
        const w = Math.trunc(+a) >>> 0, h = Math.trunc(+b) >>> 0;
        if (!w || !h) throw new g.DOMException("ImageData: a zero size", "IndexSizeError");
        if (w * h * 4 > 0x7fffffff) throw new RangeError("ImageData: too large");
        this.__w = w; this.__h = h; this.__d = new Uint8ClampedArray(w * h * 4);
      } else {
        const len = a.length;
        if (!len || len % 4) throw new g.DOMException("ImageData: not a multiple of 4 bytes", "InvalidStateError");
        const w = Math.trunc(+b) >>> 0;
        if (!w) throw new g.DOMException("ImageData: a zero width", "IndexSizeError");
        if ((len / 4) % w) throw new g.DOMException("ImageData: not whole rows", "IndexSizeError");
        const h = c === undefined || c === null ? len / 4 / w : Math.trunc(+c) >>> 0;
        if (h * w * 4 !== len) throw new g.DOMException("ImageData: a bad height", "IndexSizeError");
        this.__w = w; this.__h = h; this.__d = a;
      }
    }
    get width() { return this.__w; } get height() { return this.__h; } get data() { return this.__d; }
    get colorSpace() { return "srgb"; }
    get pixelFormat() { return "rgba-unorm8"; }
  }
  g.ImageData = ImageData;
  // ---- pictures to draw: an img's (its pixels from Ariadne, once in),
  // a canvas's, an ImageBitmap's: {w, h, d} (RGBA); null: nothing to draw
  // (not in yet); errors as HTML's "check the usability of the image" ----
  function pictureOf(img, self) {
    const HI = ifaces.HTMLImageElement, HC = ifaces.HTMLCanvasElement, HV = ifaces.HTMLVideoElement;
    if ((HI && img instanceof HI) || (g.SVGImageElement && img instanceof g.SVGImageElement)) {
      const st = D("imageState", img.__h);
      const src = img.getAttribute("src") || img.getAttribute("srcset") || (img.getAttribute("href") || "");
      if (st[0] !== "1") return null;
      if (!(+st[1] > 0) || !(+st[2] > 0)) {
        if (!src || +st[1] > 0 || +st[2] > 0) return null;
        throw new g.DOMException("drawImage: a broken image", "InvalidStateError");
      }
      const url = st[3] || src;
      let p = img.__pixels;
      if (!p || p.url !== url) {
        const r = D("imagePixels", img.__h);
        if (r.length < 3) return null;
        const w = +r[0], h = +r[1], s = r[2], d = new Uint8ClampedArray(w * h * 4);
        for (let i = 0; i < d.length; i++) d[i] = s.charCodeAt(i);
        p = { url, w, h, d };
        Object.defineProperty(img, "__pixels", { value: p, writable: true, configurable: true });
      }
      return p;
    }
    if ((HC && img instanceof HC) || img instanceof OffscreenCanvas) {
      const w = img.width, h = img.height;
      if (!w || !h) throw new g.DOMException("drawImage: a canvas of no size", "InvalidStateError");
      const c = img.__ctx;
      const d = c && c.__buf ? c.__buf() : new Uint8ClampedArray(w * h * 4);
      return { w, h, d: c === self ? d.slice() : d };
    }
    if (img instanceof ImageBitmapI) {
      if (!img.__d) throw new g.DOMException("drawImage: a closed ImageBitmap", "InvalidStateError");
      return { w: img.__w, h: img.__h, d: img.__d };
    }
    if (HV && img instanceof HV) return null;
    if (g.VideoFrame && img instanceof g.VideoFrame) return null;
    throw new TypeError("drawImage: not an image, a canvas, or an ImageBitmap");
  }
  // WebIDL's [EnforceRange] long: a number not finite, a TypeError
  const canvasRange = (...a) => { for (const v of a) if (!Number.isFinite(+v)) throw new TypeError("not a finite number"); };
  const freshState = () => ({
    m: [1, 0, 0, 1, 0, 0], fill: [0, 0, 0, 255], stroke: [0, 0, 0, 255], alpha: 1, op: "source-over",
    lineWidth: 1, lineCap: "butt", lineJoin: "miter", miterLimit: 10, dash: [], dashOffset: 0,
    shadowBlur: 0, shadowColor: [0, 0, 0, 0], shadowX: 0, shadowY: 0,
    font: { style: "normal", variant: "normal", weight: "normal", stretch: "normal", size: 10, family: "sans-serif" },
    textAlign: "start", textBaseline: "alphabetic", direction: "inherit", smoothing: true, smoothingQuality: "low",
    filter: "none", clip: null, letterSpacing: "0px", wordSpacing: "0px", fontKerning: "auto", fontStretch: "normal",
    fontVariantCaps: "normal", textRendering: "auto", lang: "inherit"
  });
  const copyState = s => Object.assign({}, s, { m: s.m.slice(), dash: s.dash.slice(), font: Object.assign({}, s.font) });
  const styleValue = v => Array.isArray(v) ? canvasColorString(v) : v;
  const fillRule = r => {
    r = String(r);
    if (r !== "nonzero" && r !== "evenodd") throw new TypeError("not a fill rule: " + r);
    return r === "evenodd";
  };
  class CanvasRenderingContext2D {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get canvas() { return this.__canvas; }
    __init(canvas, attrs) {
      const a = attrs && typeof attrs === "object" ? attrs : {};
      Object.defineProperties(this, {
        __canvas: { value: canvas }, __s: { value: freshState(), writable: true }, __stack: { value: [], writable: true },
        __p: { value: new PathData(), writable: true }, __px: { value: null, writable: true },
        __w: { value: 0, writable: true }, __h: { value: 0, writable: true }, __queued: { value: false, writable: true },
        __pushed: { value: 0, writable: true }, __huge: { value: false, writable: true },
        __opaque: { value: a.alpha === false }, __attrs: { value: { alpha: a.alpha !== false, colorSpace: a.colorSpace === "display-p3" ? "display-p3" : "srgb",
          desynchronized: !!a.desynchronized, willReadFrequently: !!a.willReadFrequently } }
      });
    }
    __m() { return this.__s.m; }
    // where a drawing is made: the bitmap, and around it as far as a
    // shadow brings into it
    __region() {
      const s = this.__s, c = s.clip;
      const b = c ? { x0: c.x0, y0: c.y0, x1: c.x1, y1: c.y1 } : { x0: 0, y0: 0, x1: this.__w, y1: this.__h };
      if (!(s.shadowColor[3] > 0 && (s.shadowBlur > 0 || s.shadowX || s.shadowY))) return b;
      const pad = Math.ceil(s.shadowBlur * 1.5) + 1, dx = Math.round(s.shadowX), dy = Math.round(s.shadowY);
      return { x0: Math.min(b.x0, b.x0 - dx - pad), y0: Math.min(b.y0, b.y0 - dy - pad), x1: Math.max(b.x1, b.x1 - dx + pad), y1: Math.max(b.y1, b.y1 - dy + pad) };
    }
    // the bitmap, the canvas's size (a new size: a new, blank one, and the
    // context's state anew: HTML's "reset the rendering context")
    __buf() {
      const c = this.__canvas, w = c.width, h = c.height;
      if (!this.__px) this.__blank();
      else if (this.__w !== w || this.__h !== h) this.__reset();
      return this.__px;
    }
    __blank() {
      const c = this.__canvas, w = c.width, h = c.height;
      this.__w = w; this.__h = h;
      this.__huge = w * h > 64 * 1024 * 1024;
      this.__px = new Uint8ClampedArray(this.__huge ? 0 : Math.max(0, w * h * 4));
      if (this.__opaque) for (let i = 3; i < this.__px.length; i += 4) this.__px[i] = 255;
    }
    __reset() {
      this.__blank();
      this.__s = freshState(); this.__stack = []; this.__p = new PathData();
      this.__dirty();
    }
    // drawn: shown by the window after this task (a canvas in a document;
    // one that keeps drawing, at most every 100 ms: its bitmap goes across)
    __dirty() {
      const c = this.__canvas;
      if (this.__queued || !(ifaces.HTMLCanvasElement && c instanceof ifaces.HTMLCanvasElement)) return;
      this.__queued = true;
      let tries = 0;
      const push = () => {
        if (!c.isConnected) { if (++tries < 20) g.setTimeout(push, 250); else this.__queued = false; return; }
        this.__queued = false;
        this.__pushed = Date.now();
        const px = this.__buf();
        try { D("canvasPixels", c.__h, String(this.__w), String(this.__h), wireOf(px)); } catch (e) {}
      };
      const since = Date.now() - (this.__pushed || 0);
      if (since < 100) g.setTimeout(push, 100 - since); else g.queueMicrotask(push);
    }
    // a layer (coverage r: rasterize's) in a paint, composited (its shadow first)
    __fillCoverage(r, style) {
      const s = this.__s;
      let L;
      if (!r) L = { x0: 0, y0: 0, w: 0, h: 0, a: new Float32Array(0), c: [0, 0, 0] };
      else {
        const p = paintOf(style, r, s.m, this) || [0, 0, 0, 0];
        const a = new Float32Array(r.w * r.h), ga = s.alpha;
        if (Array.isArray(p)) { const pa = p[3] / 255 * ga; for (let i = 0; i < a.length; i++) a[i] = r.cov[i] * pa; }
        else for (let i = 0; i < a.length; i++) a[i] = r.cov[i] * p[4 * i + 3] / 255 * ga;
        L = { x0: r.x0, y0: r.y0, w: r.w, h: r.h, a, c: p, k: r.cov };
      }
      this.__composite(L);
    }
    __composite(L) {
      const s = this.__s, px = this.__buf();
      if (this.__huge) return;
      if (s.shadowColor[3] > 0 && (s.shadowBlur > 0 || s.shadowX || s.shadowY) && L.w > 0) {
        const sigma = s.shadowBlur / 2, pad = Math.ceil(sigma * 3);
        const w = L.w + 2 * pad, h = L.h + 2 * pad, a = new Float32Array(w * h), sa = s.shadowColor[3] / 255;
        for (let j = 0; j < L.h; j++) for (let i = 0; i < L.w; i++) a[(j + pad) * w + i + pad] = L.a[j * L.w + i] * sa;
        const b = blurAlpha(a, w, h, sigma);
        compositeLayer(px, this.__w, this.__h, { x0: L.x0 - pad + Math.round(s.shadowX), y0: L.y0 - pad + Math.round(s.shadowY), w, h, a: b, c: s.shadowColor },
                       s.op, s.clip);
      }
      compositeLayer(px, this.__w, this.__h, L, s.op, s.clip);
      if (this.__opaque) for (let i = 3; i < px.length; i += 4) px[i] = 255;
      this.__dirty();
    }
    // a picture (pixels {w, h, d}, or an alpha mask {w, h, ink} in a
    // paint) through T (its pixels' coordinates to the bitmap's), its
    // source rectangle
    __picture(src, T, sx, sy, sw, sh, style) {
      const s = this.__s, inv = mInv(T);
      if (!inv) return;
      const pts = [[sx, sy], [sx + sw, sy], [sx + sw, sy + sh], [sx, sy + sh]].flatMap(([u, v]) => [T[0] * u + T[2] * v + T[4], T[1] * u + T[3] * v + T[5]]);
      this.__buf();
      const r = rasterize([pts], this.__w, this.__h, false, this.__region());
      if (!r) return;
      const n = r.w * r.h, a = new Float32Array(n), ga = s.alpha;
      // (whole pixels, unscaled: each its own; else the four around, if smoothing)
      const exact = T[0] === 1 && T[3] === 1 && T[1] === 0 && T[2] === 0 && Number.isInteger(T[4]) && Number.isInteger(T[5]);
      const smooth = s.smoothing && !exact;
      const u0 = sx + 0.5, u1 = sx + sw - 0.5, v0 = sy + 0.5, v1 = sy + sh - 0.5;
      const tmp = new Float32Array(4);
      let c;
      if (src.ink) {
        c = paintOf(style, r, s.m, this) || [0, 0, 0, 0];
        const one = Array.isArray(c) ? c[3] / 255 : 0;
        for (let j = 0; j < r.h; j++)
          for (let i = 0; i < r.w; i++) {
            const k = j * r.w + i;
            if (!r.cov[k]) continue;
            const X = r.x0 + i + 0.5, Y = r.y0 + j + 0.5;
            let u = inv[0] * X + inv[2] * Y + inv[4], v = inv[1] * X + inv[3] * Y + inv[5];
            let ink;
            if (!smooth) {
              const x = Math.floor(u), y = Math.floor(v);
              ink = x >= 0 && y >= 0 && x < src.w && y < src.h ? src.ink[y * src.w + x] : 0;
            } else {
              const fx = u - 0.5, fy = v - 0.5, ix = Math.floor(fx), iy = Math.floor(fy), tx = fx - ix, ty = fy - iy;
              const at = (x, y) => x >= 0 && y >= 0 && x < src.w && y < src.h ? src.ink[y * src.w + x] : 0;
              ink = (at(ix, iy) * (1 - tx) + at(ix + 1, iy) * tx) * (1 - ty) + (at(ix, iy + 1) * (1 - tx) + at(ix + 1, iy + 1) * tx) * ty;
            }
            a[k] = r.cov[k] * ink * ga * (Array.isArray(c) ? one : c[4 * k + 3] / 255);
          }
      } else {
        c = new Float32Array(n * 4);
        for (let j = 0; j < r.h; j++)
          for (let i = 0; i < r.w; i++) {
            const k = j * r.w + i;
            if (!r.cov[k]) continue;
            const X = r.x0 + i + 0.5, Y = r.y0 + j + 0.5;
            let u = inv[0] * X + inv[2] * Y + inv[4], v = inv[1] * X + inv[3] * Y + inv[5];
            if (smooth) { u = u < u0 ? u0 : u > u1 ? Math.max(u0, u1) : u; v = v < v0 ? v0 : v > v1 ? Math.max(v0, v1) : v; }
            else { u = Math.min(Math.max(u, sx), sx + sw - 1e-6); v = Math.min(Math.max(v, sy), sy + sh - 1e-6); }
            sampleInto(src, u, v, false, false, smooth, tmp, 0);
            c[4 * k] = tmp[0]; c[4 * k + 1] = tmp[1]; c[4 * k + 2] = tmp[2]; c[4 * k + 3] = tmp[3];
            a[k] = r.cov[k] * tmp[3] / 255 * ga;
          }
      }
      this.__composite({ x0: r.x0, y0: r.y0, w: r.w, h: r.h, a, c, k: r.cov });
    }
    // ---- the state ----
    save() { this.__stack.push(copyState(this.__s)); }
    restore() { if (this.__stack.length) this.__s = this.__stack.pop(); }
    reset() { this.__reset(); }
    isContextLost() { return false; }
    getContextAttributes() { return Object.assign({}, this.__attrs); }
    // ---- transformations ----
    scale(x, y) { needArgs(arguments, 2, "scale"); x = +x; y = +y; if (fin(x, y)) this.__s.m = mMul(this.__s.m, [x, 0, 0, y, 0, 0]); }
    rotate(a) { needArgs(arguments, 1, "rotate"); a = +a; if (fin(a)) this.__s.m = mMul(this.__s.m, [Math.cos(a), Math.sin(a), -Math.sin(a), Math.cos(a), 0, 0]); }
    translate(x, y) { needArgs(arguments, 2, "translate"); x = +x; y = +y; if (fin(x, y)) this.__s.m = mMul(this.__s.m, [1, 0, 0, 1, x, y]); }
    transform(a, b, c, d, e, f) {
      needArgs(arguments, 6, "transform"); const m = [+a, +b, +c, +d, +e, +f];
      if (fin(...m)) this.__s.m = mMul(this.__s.m, m);
    }
    setTransform(a, b, c, d, e, f) {
      let m;
      if (arguments.length === 0) m = IDENT.slice();
      else if (arguments.length === 1) m = matrix2D(a);
      else { needArgs(arguments, 6, "setTransform"); m = [+a, +b, +c, +d, +e, +f]; }
      if (fin(...m)) this.__s.m = m;
    }
    resetTransform() { this.__s.m = IDENT.slice(); }
    getTransform() { return new g.DOMMatrix(this.__s.m.slice()); }
    // ---- paths ----
    beginPath() { this.__p = new PathData(); }
    __path(a) { return a instanceof Path2D ? a.__p.mapped(this.__s.m) : this.__p; }
    fill(a, b) {
      let P = this.__p, rule = "nonzero";
      if (a instanceof Path2D) { P = this.__path(a); if (b !== undefined) rule = b; }
      else if (a !== undefined) rule = a;
      const eo = fillRule(rule);
      this.__buf();
      this.__fillCoverage(rasterize(polysOf(P), this.__w, this.__h, eo, this.__region()), this.__s.fill);
    }
    stroke(a) {
      const P = this.__path(a);
      this.__buf();
      this.__fillCoverage(rasterize(strokePolys(P, this.__s, this.__s.m), this.__w, this.__h, false, this.__region()), this.__s.stroke);
    }
    clip(a, b) {
      let P = this.__p, rule = "nonzero";
      if (a instanceof Path2D) { P = this.__path(a); if (b !== undefined) rule = b; }
      else if (a !== undefined) rule = a;
      const eo = fillRule(rule);
      this.__buf();
      if (this.__huge) return;
      const W = this.__w, H = this.__h, r = rasterize(polysOf(P), W, H, eo), old = this.__s.clip;
      const m = new Float32Array(W * H);
      let x0 = W, y0 = H, x1 = 0, y1 = 0;
      if (r)
        for (let j = 0; j < r.h; j++)
          for (let i = 0; i < r.w; i++) {
            const X = r.x0 + i, Y = r.y0 + j, k = Y * W + X;
            const v = r.cov[j * r.w + i] * (old ? old.m[k] : 1);
            if (v > 0) { m[k] = v; if (X < x0) x0 = X; if (X >= x1) x1 = X + 1; if (Y < y0) y0 = Y; if (Y >= y1) y1 = Y + 1; }
          }
      this.__s.clip = { m, x0, y0, x1: Math.max(x0, x1), y1: Math.max(y0, y1) };
    }
    isPointInPath(a, b, c, d) {
      let P = this.__p, x = a, y = b, rule = c;
      if (a instanceof Path2D) { needArgs(arguments, 3, "isPointInPath"); P = this.__path(a); x = b; y = c; rule = d; }
      else needArgs(arguments, 2, "isPointInPath");
      const eo = fillRule(rule === undefined ? "nonzero" : rule);
      x = +x; y = +y;
      if (!fin(x, y)) return false;
      return pointInPolys(polysOf(P), x, y, eo);
    }
    isPointInStroke(a, b, c) {
      let P = this.__p, x = a, y = b;
      if (a instanceof Path2D) { needArgs(arguments, 3, "isPointInStroke"); P = this.__path(a); x = b; y = c; }
      else needArgs(arguments, 2, "isPointInStroke");
      x = +x; y = +y;
      if (!fin(x, y)) return false;
      return pointInPolys(strokePolys(P, this.__s, this.__s.m), x, y, false);
    }
    drawFocusIfNeeded() {}
    scrollPathIntoView() {}
    // ---- rectangles ----
    fillRect(x, y, w, h) {
      needArgs(arguments, 4, "fillRect"); x = +x; y = +y; w = +w; h = +h;
      if (!fin(x, y, w, h) || !w || !h) return;
      const P = new PathData(); P.rect(this.__s.m, x, y, w, h);
      this.__buf();
      this.__fillCoverage(rasterize(polysOf(P), this.__w, this.__h, false, this.__region()), this.__s.fill);
    }
    strokeRect(x, y, w, h) {
      needArgs(arguments, 4, "strokeRect"); x = +x; y = +y; w = +w; h = +h;
      if (!fin(x, y, w, h) || (!w && !h)) return;
      const P = new PathData(), m = this.__s.m;
      // (one of them zero: a line there and back, closed, no caps)
      if (!w || !h) { P.moveTo(m, x, y); P.lineTo(m, x + w, y + h); P.close(); } else P.rect(m, x, y, w, h);
      this.__buf();
      this.__fillCoverage(rasterize(strokePolys(P, this.__s, m), this.__w, this.__h, false, this.__region()), this.__s.stroke);
    }
    clearRect(x, y, w, h) {
      needArgs(arguments, 4, "clearRect"); x = +x; y = +y; w = +w; h = +h;
      if (!fin(x, y, w, h) || !w || !h) return;
      const P = new PathData(); P.rect(this.__s.m, x, y, w, h);
      const px = this.__buf(), W = this.__w, clip = this.__s.clip;
      if (this.__huge) return;
      const r = rasterize(polysOf(P), W, this.__h, false);
      if (!r) return;
      for (let j = 0; j < r.h; j++)
        for (let i = 0; i < r.w; i++) {
          const k = (r.y0 + j) * W + r.x0 + i, v = r.cov[j * r.w + i] * (clip ? clip.m[k] : 1);
          if (v <= 0) continue;
          const o = 4 * k;
          if (v >= 0.999) { px[o] = px[o + 1] = px[o + 2] = 0; px[o + 3] = this.__opaque ? 255 : 0; }
          else if (!this.__opaque) px[o + 3] = px[o + 3] * (1 - v);
        }
      this.__dirty();
    }
    // ---- text ----
    __font() { return this.__s.font; }
    __dir() {
      const d = this.__s.direction;
      if (d !== "inherit") return d;
      const c = this.__canvas;
      if (c && c.isConnected && typeof g.getComputedStyle === "function") return g.getComputedStyle(c).direction === "rtl" ? "rtl" : "ltr";
      return "ltr";
    }
    // letterSpacing, wordSpacing in pixels (em: the font's)
    __spacing(key) {
      const v = this.__s[key], m = /^(.*?)([a-z]+)$/.exec(v), n = parseFloat(v), f = this.__s.font.size;
      if (!m || !n) return 0;
      const vw = g.innerWidth || 0, vh = g.innerHeight || 0;
      const u = { px: 1, em: f, rem: 16, ex: f / 2, ch: f / 2, in: 96, cm: 96 / 2.54, mm: 96 / 25.4, q: 96 / 101.6, pt: 4 / 3, pc: 16,
                  vw: vw / 100, vh: vh / 100, vmin: Math.min(vw, vh) / 100, vmax: Math.max(vw, vh) / 100 }[m[2]];
      return u === undefined ? 0 : n * u;
    }
    // a run, with the spacing: its width, and its characters' places (null without spacing)
    __spaced(text) {
      const ls = this.__spacing("letterSpacing"), ws = this.__spacing("wordSpacing");
      const r = textRun(this.__s.font, text, true);
      if (!ls && !ws) return { r, width: r.width, places: null };
      const places = [];
      let x = 0;
      for (const ch of text) {
        places.push([ch, x]);
        x += textRun(this.__s.font, ch, false).width + ls + (ch === " " ? ws : 0);
      }
      return { r, width: x, places };
    }
    __textGeometry(text, r) {
      const s = this.__s;
      let align = s.textAlign;
      const rtl = this.__dir() === "rtl";
      if (align === "start") align = rtl ? "right" : "left"; else if (align === "end") align = rtl ? "left" : "right";
      const ax = align === "left" ? 0 : align === "right" ? -r.width : -r.width / 2;
      const b = s.textBaseline;
      const dy = b === "top" ? r.ascent : b === "hanging" ? r.ascent * 0.8 : b === "middle" ? (r.ascent - r.descent) / 2
        : b === "ideographic" || b === "bottom" ? -r.descent : 0;
      return { ax, dy };
    }
    __text(text, x, y, maxW, hasMax, style) {
      x = +x; y = +y;
      if (hasMax) { maxW = +maxW; if (!fin(maxW) || maxW <= 0) return; }
      if (!fin(x, y)) return;
      text = String(text).replace(/[\t\n\f\r\v]/g, " ");
      const { r, width, places } = this.__spaced(text);
      let sx = 1;
      if (hasMax && width > maxW) sx = maxW / width;
      const { ax, dy } = this.__textGeometry(text, Object.assign({}, r, { width: width * sx }));
      // (spaced: each character on its own)
      for (const [t, px] of places || [[text, 0]]) {
        const q = places ? textRun(this.__s.font, t, true) : r;
        if (!q.mw || !q.mh) continue;
        const T = mMul(this.__s.m, [q.k * sx, 0, 0, q.k, x + ax + px * sx + q.x0 * q.k * sx, y + dy + q.y0 * q.k]);
        this.__picture({ w: q.mw, h: q.mh, ink: q.ink }, T, 0, 0, q.mw, q.mh, style);
      }
    }
    fillText(text, x, y, maxWidth) { needArgs(arguments, 3, "fillText"); this.__text(text, x, y, maxWidth, arguments.length > 3 && maxWidth !== undefined, this.__s.fill); }
    strokeText(text, x, y, maxWidth) { needArgs(arguments, 3, "strokeText"); this.__text(text, x, y, maxWidth, arguments.length > 3 && maxWidth !== undefined, this.__s.stroke); }
    measureText(text) {
      needArgs(arguments, 1, "measureText");
      text = String(text).replace(/[\t\n\f\r\v]/g, " ");
      const sp = this.__spaced(text), r = Object.assign({}, sp.r, { width: sp.width });
      const { ax, dy } = this.__textGeometry(text, r);
      const has = r.mw > 0 && r.mh > 0;
      const left = has ? -(ax + r.x0 * r.k) : -ax, right = has ? ax + (r.x0 + r.mw) * r.k : ax + r.width;
      const top = has ? -(dy + r.y0 * r.k) : 0, bottom = has ? dy + (r.y0 + r.mh) * r.k : 0;
      const tm = Object.create(TextMetricsI.prototype);
      const v = { width: r.width, actualBoundingBoxLeft: left, actualBoundingBoxRight: right,
        actualBoundingBoxAscent: top, actualBoundingBoxDescent: bottom,
        fontBoundingBoxAscent: r.ascent - dy, fontBoundingBoxDescent: r.descent + dy,
        emHeightAscent: r.ascent - dy, emHeightDescent: r.descent + dy,
        hangingBaseline: r.ascent * 0.8 - dy, alphabeticBaseline: -dy, ideographicBaseline: -r.descent - dy };
      for (const k in v) Object.defineProperty(tm, k, { value: v[k], enumerable: true });
      return tm;
    }
    // ---- line styles ----
    setLineDash(segs) {
      needArgs(arguments, 1, "setLineDash");
      if (segs === null || typeof segs !== "object" || typeof segs[Symbol.iterator] !== "function") throw new TypeError("setLineDash: not a sequence");
      const l = [...segs].map(Number);
      if (l.some(v => !Number.isFinite(v) || v < 0)) return;
      this.__s.dash = l.length % 2 ? l.concat(l) : l;
    }
    getLineDash() { return this.__s.dash.slice(); }
    // ---- styles ----
    createLinearGradient(x0, y0, x1, y1) {
      needArgs(arguments, 4, "createLinearGradient"); const a = [+x0, +y0, +x1, +y1];
      if (!fin(...a)) throw new TypeError("createLinearGradient: a number not finite");
      return newGradient("linear", a, this.__canvas);
    }
    createRadialGradient(x0, y0, r0, x1, y1, r1) {
      needArgs(arguments, 6, "createRadialGradient"); const a = [+x0, +y0, +r0, +x1, +y1, +r1];
      if (!fin(...a)) throw new TypeError("createRadialGradient: a number not finite");
      if (a[2] < 0 || a[5] < 0) throw new g.DOMException("createRadialGradient: a negative radius", "IndexSizeError");
      return newGradient("radial", a, this.__canvas);
    }
    createConicGradient(angle, x, y) {
      needArgs(arguments, 3, "createConicGradient"); const a = [+angle, +x, +y];
      if (!fin(...a)) throw new TypeError("createConicGradient: a number not finite");
      return newGradient("conic", a, this.__canvas);
    }
    createPattern(img, rep) {
      needArgs(arguments, 2, "createPattern");
      const p = pictureOf(img, this);
      rep = rep === null ? "" : String(rep);
      if (rep === "") rep = "repeat";
      if (!["repeat", "repeat-x", "repeat-y", "no-repeat"].includes(rep))
        throw new g.DOMException("createPattern: not a repetition: " + rep, "SyntaxError");
      if (!p) return null;
      const pat = Object.create(CanvasPatternI.prototype);
      Object.defineProperties(pat, { __img: { value: { w: p.w, h: p.h, d: p.d.slice() } }, __rep: { value: rep }, __m: { value: null, writable: true } });
      return pat;
    }
    // ---- images ----
    drawImage(img, a, b, c, d, e, f, gg, h) {
      const n = arguments.length;
      if (n < 3) needArgs(arguments, 3, "drawImage");
      if (n !== 3 && n !== 5 && n !== 9) throw new TypeError("drawImage: 3, 5 or 9 arguments");
      const p = pictureOf(img, this);
      let sx = 0, sy = 0, sw, sh, dx, dy, dw, dh;
      if (n === 9) { sx = +a; sy = +b; sw = +c; sh = +d; dx = +e; dy = +f; dw = +gg; dh = +h; }
      else { dx = +a; dy = +b; if (n === 5) { dw = +c; dh = +d; } }
      if (!p) return;
      if (n !== 9) { sw = p.w; sh = p.h; if (n === 3) { dw = sw; dh = sh; } }
      if (!fin(sx, sy, sw, sh, dx, dy, dw, dh)) return;
      if (!sw || !sh || !dw || !dh) return;
      if (sw < 0) { sx += sw; sw = -sw; } if (sh < 0) { sy += sh; sh = -sh; }
      if (dw < 0) { dx += dw; dw = -dw; } if (dh < 0) { dy += dh; dh = -dh; }
      // the source rectangle within the picture: the destination as cut
      const fx = dw / sw, fy = dh / sh;
      if (sx < 0) { dx -= sx * fx; sw += sx; sx = 0; }
      if (sy < 0) { dy -= sy * fy; sh += sy; sy = 0; }
      if (sx + sw > p.w) sw = p.w - sx;
      if (sy + sh > p.h) sh = p.h - sy;
      if (sw <= 0 || sh <= 0) return;
      const T = mMul(this.__s.m, [fx, 0, 0, fy, dx - sx * fx, dy - sy * fy]);
      this.__picture(p, T, sx, sy, sw, sh, null);
    }
    // ---- pixels ----
    createImageData(a, b) {
      needArgs(arguments, 1, "createImageData");
      if (a instanceof ImageData) return new ImageData(a.width, a.height);
      needArgs(arguments, 2, "createImageData");
      canvasRange(a, b);
      const w = Math.abs(Math.trunc(+a) || 0), h = Math.abs(Math.trunc(+b) || 0);
      if (!w || !h) throw new g.DOMException("createImageData: a zero size", "IndexSizeError");
      return new ImageData(w, h);
    }
    getImageData(x, y, w, h) {
      needArgs(arguments, 4, "getImageData");
      canvasRange(x, y, w, h);
      x = Math.trunc(+x) || 0; y = Math.trunc(+y) || 0; w = Math.trunc(+w) || 0; h = Math.trunc(+h) || 0;
      if (!w || !h) throw new g.DOMException("getImageData: a zero size", "IndexSizeError");
      if (w < 0) { x += w; w = -w; } if (h < 0) { y += h; h = -h; }
      const px = this.__buf(), W = this.__huge ? 0 : this.__w, H = this.__huge ? 0 : this.__h, out = new ImageData(w, h), d = out.data;
      const i0 = Math.max(0, x), i1 = Math.min(W, x + w), j0 = Math.max(0, y), j1 = Math.min(H, y + h);
      if (i1 > i0)
        for (let j = j0; j < j1; j++) d.set(px.subarray(4 * (j * W + i0), 4 * (j * W + i1)), 4 * ((j - y) * w + (i0 - x)));
      return out;
    }
    putImageData(img, dx, dy, dirtyX, dirtyY, dirtyW, dirtyH) {
      const n = arguments.length;
      needArgs(arguments, 3, "putImageData");
      if (n !== 3 && n < 7) throw new TypeError("putImageData: 3 or 7 arguments");
      if (!(img instanceof ImageData)) throw new TypeError("putImageData: not an ImageData");
      canvasRange(...[...arguments].slice(1));
      dx = Math.trunc(+dx) || 0; dy = Math.trunc(+dy) || 0;
      let x0 = 0, y0 = 0, w = img.width, h = img.height;
      if (n >= 7) {
        x0 = Math.trunc(+dirtyX) || 0; y0 = Math.trunc(+dirtyY) || 0; w = Math.trunc(+dirtyW) || 0; h = Math.trunc(+dirtyH) || 0;
        if (w < 0) { x0 += w; w = -w; } if (h < 0) { y0 += h; h = -h; }
        if (x0 < 0) { w += x0; x0 = 0; } if (y0 < 0) { h += y0; y0 = 0; }
        if (x0 + w > img.width) w = img.width - x0;
        if (y0 + h > img.height) h = img.height - y0;
        if (w <= 0 || h <= 0) return;
      }
      const px = this.__buf(), W = this.__w, H = this.__h, s = img.data, IW = img.width;
      if (this.__huge) return;
      for (let j = y0; j < y0 + h; j++) {
        const Y = dy + j;
        if (Y < 0 || Y >= H) continue;
        const i0 = Math.max(x0, -dx), i1 = Math.min(x0 + w, W - dx);
        if (i1 <= i0) continue;
        px.set(s.subarray(4 * (j * IW + i0), 4 * (j * IW + i1)), 4 * (Y * W + dx + i0));
      }
      if (this.__opaque) for (let i = 3; i < px.length; i += 4) px[i] = 255;
      this.__dirty();
    }
  }
  Object.assign(CanvasRenderingContext2D.prototype, pathMethods);
  // (WebIDL: an operation on another object, a TypeError)
  for (const k of Object.getOwnPropertyNames(CanvasRenderingContext2D.prototype)) {
    if (k === "constructor" || k.startsWith("__")) continue;
    const d = Object.getOwnPropertyDescriptor(CanvasRenderingContext2D.prototype, k);
    if (typeof d.value !== "function") continue;
    const f = d.value;
    const w = { [k]() { if (this === null || typeof this !== "object" || !this.__s) throw new TypeError("Illegal invocation"); return f.apply(this, arguments); } }[k];
    Object.defineProperty(w, "length", { value: f.length });
    Object.defineProperty(CanvasRenderingContext2D.prototype, k, Object.assign(d, { value: w }));
  }
  // the attributes: each set only to a value it takes (else as it was)
  const ctxAttr = (name, get, set) => Object.defineProperty(CanvasRenderingContext2D.prototype, name, { configurable: true, enumerable: true, get, set });
  const enumAttr = (name, key, values) => ctxAttr(name, function () { return this.__s[key]; },
    function (v) { v = String(v); if (values.includes(v)) this.__s[key] = v; });
  const numAttr = (name, key, ok) => ctxAttr(name, function () { return this.__s[key]; },
    function (v) { v = +v; if (Number.isFinite(v) && ok(v)) this.__s[key] = v; });
  const styleAttr = (name, key) => ctxAttr(name, function () { return styleValue(this.__s[key]); },
    function (v) {
      if (v instanceof CanvasGradientI || v instanceof CanvasPatternI) { this.__s[key] = v; return; }
      const c = canvasColor(v, this.__canvas);
      if (c) this.__s[key] = c;
    });
  styleAttr("fillStyle", "fill"); styleAttr("strokeStyle", "stroke");
  numAttr("globalAlpha", "alpha", v => v >= 0 && v <= 1);
  ctxAttr("globalCompositeOperation", function () { return this.__s.op; }, function (v) { v = String(v); if (compositeOps.has(v)) this.__s.op = v; });
  numAttr("lineWidth", "lineWidth", v => v > 0); numAttr("miterLimit", "miterLimit", v => v > 0);
  numAttr("lineDashOffset", "dashOffset", () => true);
  enumAttr("lineCap", "lineCap", ["butt", "round", "square"]); enumAttr("lineJoin", "lineJoin", ["round", "bevel", "miter"]);
  numAttr("shadowBlur", "shadowBlur", v => v >= 0); numAttr("shadowOffsetX", "shadowX", () => true); numAttr("shadowOffsetY", "shadowY", () => true);
  ctxAttr("shadowColor", function () { return canvasColorString(this.__s.shadowColor); },
    function (v) { const c = canvasColor(v, this.__canvas); if (c) this.__s.shadowColor = c; });
  ctxAttr("font", function () { return fontString(this.__s.font); },
    function (v) { const f = parseCanvasFont(v, this.__canvas); if (f) this.__s.font = f; });
  enumAttr("textAlign", "textAlign", ["start", "end", "left", "right", "center"]);
  enumAttr("textBaseline", "textBaseline", ["top", "hanging", "middle", "alphabetic", "ideographic", "bottom"]);
  enumAttr("direction", "direction", ["ltr", "rtl", "inherit"]);
  enumAttr("fontKerning", "fontKerning", ["auto", "normal", "none"]);
  enumAttr("fontStretch", "fontStretch", ["ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "normal", "semi-expanded", "expanded", "extra-expanded", "ultra-expanded"]);
  enumAttr("fontVariantCaps", "fontVariantCaps", ["normal", "small-caps", "all-small-caps", "petite-caps", "all-petite-caps", "unicase", "titling-caps"]);
  enumAttr("textRendering", "textRendering", ["auto", "optimizeSpeed", "optimizeLegibility", "geometricPrecision"]);
  enumAttr("imageSmoothingQuality", "smoothingQuality", ["low", "medium", "high"]);
  ctxAttr("imageSmoothingEnabled", function () { return this.__s.smoothing; }, function (v) { this.__s.smoothing = !!v; });
  for (const [name, key] of [["letterSpacing", "letterSpacing"], ["wordSpacing", "wordSpacing"]])
    ctxAttr(name, function () { return this.__s[key]; }, function (v) {
      v = String(v).trim().toLowerCase();
      const m = /^([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)(px|em|rem|ex|ch|in|cm|mm|q|pt|pc|vw|vh|vmin|vmax)$/.exec(v);
      if (m) this.__s[key] = +m[1] + m[2];
    });
  ctxAttr("filter", function () { return this.__s.filter; }, function (v) { v = String(v); if (v.trim()) this.__s.filter = v; });
  ctxAttr("lang", function () { return this.__s.lang; }, function (v) { this.__s.lang = String(v); });
  g.CanvasRenderingContext2D = CanvasRenderingContext2D;
  // ---- OffscreenCanvas, ImageBitmap (HTML's) ----
  class OffscreenCanvasRenderingContext2D {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get canvas() { return this.__canvas; }
  }
  for (const k of Object.getOwnPropertyNames(CanvasRenderingContext2D.prototype))
    if (k !== "constructor" && k !== "canvas") Object.defineProperty(OffscreenCanvasRenderingContext2D.prototype, k, Object.getOwnPropertyDescriptor(CanvasRenderingContext2D.prototype, k));
  g.OffscreenCanvasRenderingContext2D = OffscreenCanvasRenderingContext2D;
  const pngBlob = (w, h, px) => dataUrlBlob(w && h ? pngOf(w, h, px) : "data:image/png;base64,");
  class OffscreenCanvas extends EventTarget {
    constructor(w, h) {
      super();
      needArgs(arguments, 2, "OffscreenCanvas");
      Object.defineProperties(this, { __cw: { value: Math.trunc(+w) >>> 0, writable: true }, __ch: { value: Math.trunc(+h) >>> 0, writable: true },
        __ctx: { value: null, writable: true } });
    }
    get width() { return this.__cw; }
    set width(v) { this.__cw = Math.trunc(+v) >>> 0; if (this.__ctx) this.__ctx.__reset(); }
    get height() { return this.__ch; }
    set height(v) { this.__ch = Math.trunc(+v) >>> 0; if (this.__ctx) this.__ctx.__reset(); }
    getContext(type, attrs) {
      type = String(type);
      if (type !== "2d") { if (["webgl", "webgl2", "bitmaprenderer", "webgpu"].includes(type)) return null; throw new TypeError("getContext: not a context type: " + type); }
      if (!this.__ctx) {
        internal = true;
        try { this.__ctx = new OffscreenCanvasRenderingContext2D(); } finally { internal = false; }
        CanvasRenderingContext2D.prototype.__init.call(this.__ctx, this, attrs);
      }
      return this.__ctx;
    }
    convertToBlob() {
      const w = this.__cw, h = this.__ch;
      if (!w || !h) return Promise.reject(new g.DOMException("convertToBlob: no size", "IndexSizeError"));
      return Promise.resolve(pngBlob(w, h, this.__ctx ? this.__ctx.__buf() : new Uint8ClampedArray(w * h * 4)));
    }
    transferToImageBitmap() {
      const w = this.__cw, h = this.__ch;
      if (!w || !h) throw new g.DOMException("transferToImageBitmap: no size", "InvalidStateError");
      const d = this.__ctx ? this.__ctx.__buf().slice() : new Uint8ClampedArray(w * h * 4);
      if (this.__ctx) this.__ctx.__reset();
      return newBitmap(w, h, d);
    }
  }
  g.OffscreenCanvas = OffscreenCanvas;
  function newBitmap(w, h, d) {
    const b = Object.create(ImageBitmapI.prototype);
    Object.defineProperties(b, { __w: { value: w, writable: true }, __h: { value: h, writable: true }, __d: { value: d, writable: true } });
    return b;
  }
  Object.defineProperties(ImageBitmapI.prototype, {
    width: { configurable: true, enumerable: true, get() { return this.__d ? this.__w : 0; } },
    height: { configurable: true, enumerable: true, get() { return this.__d ? this.__h : 0; } },
    close: { configurable: true, writable: true, value() { this.__d = null; } }
  });
  // createImageBitmap(image [, sx, sy, sw, sh] [, options]): its pixels now
  // (a Blob's: decoded as an img's)
  g.createImageBitmap = function (img, ...rest) {
    return (async () => {
      if (arguments.length < 1) throw new TypeError("createImageBitmap: an image needed");
      let p;
      if (img instanceof ImageData) p = { w: img.width, h: img.height, d: img.data.slice() };
      else if (g.Blob && img instanceof g.Blob) {
        const bytes = img.__bytes || new Uint8Array(await img.arrayBuffer());
        const r = D("decodePicture", wireOf(bytes));
        if (r.length < 3) throw new g.DOMException("createImageBitmap: not a picture", "InvalidStateError");
        const w = +r[0], h = +r[1], str = r[2], d = new Uint8ClampedArray(w * h * 4);
        for (let i = 0; i < d.length; i++) d[i] = str.charCodeAt(i);
        p = { w, h, d };
      } else p = pictureOf(img, null);
      if (!p) throw new g.DOMException("createImageBitmap: an image not in", "InvalidStateError");
      let sx = 0, sy = 0, sw = p.w, sh = p.h;
      if (rest.length >= 4) {
        [sx, sy, sw, sh] = rest.slice(0, 4).map(v => Math.trunc(+v) || 0);
        if (!sw || !sh) throw new RangeError("createImageBitmap: a zero size");
        if (sw < 0) { sx += sw; sw = -sw; } if (sh < 0) { sy += sh; sh = -sh; }
      }
      const opts = (rest.length >= 4 ? rest[4] : rest[0]) || {};
      let ow = sw, oh = sh;
      if (opts.resizeWidth !== undefined) ow = opts.resizeWidth >>> 0;
      if (opts.resizeHeight !== undefined) oh = opts.resizeHeight >>> 0;
      if (opts.resizeWidth !== undefined && opts.resizeHeight === undefined) oh = Math.ceil(sh * ow / sw);
      if (opts.resizeHeight !== undefined && opts.resizeWidth === undefined) ow = Math.ceil(sw * oh / sh);
      if (!ow || !oh) throw new g.DOMException("createImageBitmap: a zero size", "InvalidStateError");
      const d = new Uint8ClampedArray(ow * oh * 4);
      const flip = opts.imageOrientation === "flipY";
      for (let j = 0; j < oh; j++)
        for (let i = 0; i < ow; i++) {
          const x = sx + Math.floor((i + 0.5) * sw / ow), y = sy + Math.floor((j + 0.5) * sh / oh);
          if (x < 0 || y < 0 || x >= p.w || y >= p.h) continue;
          const s = 4 * (y * p.w + x), o = 4 * ((flip ? oh - 1 - j : j) * ow + i);
          d[o] = p.d[s]; d[o + 1] = p.d[s + 1]; d[o + 2] = p.d[s + 2]; d[o + 3] = p.d[s + 3];
        }
      return newBitmap(ow, oh, d);
    })();
  };
  // Notifications API: none shown here, the permission denied (as a user
  // who said no); a notification made fires its error event
  class Notification extends EventTarget {
    constructor(title, options = {}) {
      super();
      if (arguments.length < 1) throw new TypeError("Notification: a title is needed");
      this.title = String(title); this.body = String(options.body || ""); this.tag = String(options.tag || "");
      this.icon = String(options.icon || ""); this.data = options.data === undefined ? null : options.data;
      this.onclick = this.onshow = this.onerror = this.onclose = null;
      g.setTimeout(() => this.dispatchEvent(new Event("error")), 0);
    }
    close() {}
    static get permission() { return "denied"; }
    static get maxActions() { return 0; }
    static requestPermission(cb) { if (typeof cb === "function") g.setTimeout(() => cb("denied"), 0); return Promise.resolve("denied"); }
  }
  g.Notification = Notification;
  // a PNG of RGBA pixels (deflate's stored blocks: no compression)
  function pngOf(w, h, px) {
    const crcTable = pngOf.t || (pngOf.t = Array.from({ length: 256 }, (_, n) => {
      let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; }));
    const crc = (bytes) => { let c = 0xffffffff; for (const b of bytes) c = crcTable[(c ^ b) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
    const u32 = n => [(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255];
    const chunk = (type, data) => { const t = Array.from(type, ch => ch.charCodeAt(0)); return [...u32(data.length), ...t, ...data, ...u32(crc([...t, ...data]))]; };
    const raw = [];
    for (let y = 0; y < h; y++) { raw.push(0); for (let i = 0; i < w * 4; i++) raw.push(px[y * w * 4 + i]); }
    const z = [0x78, 0x01];
    for (let i = 0; i < raw.length || i === 0; i += 65535) {
      const n = Math.min(65535, raw.length - i), last = i + 65535 >= raw.length ? 1 : 0;
      z.push(last, n & 255, n >>> 8, ~n & 255, (~n >>> 8) & 255);
      for (let k = 0; k < n; k++) z.push(raw[i + k]);
    }
    let a = 1, b = 0; for (const v of raw) { a = (a + v) % 65521; b = (b + a) % 65521; }
    z.push(...u32(((b << 16) | a) >>> 0));
    const bytes = [137, 80, 78, 71, 13, 10, 26, 10, ...chunk("IHDR", [...u32(w), ...u32(h), 8, 6, 0, 0, 0]), ...chunk("IDAT", z), ...chunk("IEND", [])];
    let bin = ""; for (const v of bytes) bin += String.fromCharCode(v);
    return "data:image/png;base64," + g.btoa(bin);
  }
  Object.assign(ifaces.HTMLCanvasElement.prototype, {
    getContext(type, attrs) {
      needArgs(arguments, 1, "getContext");
      type = String(type);
      if (type !== "2d") return null;
      if (!this.__ctx) {
        internal = true;
        let c;
        try { c = new CanvasRenderingContext2D(); } finally { internal = false; }
        c.__init(this, attrs);
        Object.defineProperty(this, "__ctx", { value: c, configurable: true });
      }
      return this.__ctx;
    },
    toDataURL() {
      const w = this.width, h = this.height;
      if (!w || !h || w * h > 64 * 1024 * 1024) return "data:,";
      const px = this.__ctx ? this.__ctx.__buf() : new Uint8ClampedArray(w * h * 4);
      return pngOf(w, h, px);
    },
    toBlob(cb) {
      needArgs(arguments, 1, "toBlob");
      if (typeof cb !== "function") throw new TypeError("toBlob: not a function");
      const u = this.toDataURL();
      g.setTimeout(() => cb(u === "data:," ? null : dataUrlBlob(u)), 0);
    },
    transferControlToOffscreen() { throw new g.DOMException("transferControlToOffscreen: not supported", "NotSupportedError"); },
    captureStream() { throw new g.DOMException("captureStream: not supported", "NotSupportedError"); }
  });
  // width and height set (even to what they were): the bitmap anew
  for (const k of ["width", "height"]) {
    const d = Object.getOwnPropertyDescriptor(ifaces.HTMLCanvasElement.prototype, k);
    if (d && d.set) Object.defineProperty(ifaces.HTMLCanvasElement.prototype, k, Object.assign({}, d, {
      set(v) { d.set.call(this, v); if (this.__ctx) this.__ctx.__reset(); } }));
  }
  function dataUrlBlob(u) {
    const bin = g.atob(u.slice(u.indexOf(",") + 1)), bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return new g.Blob([bytes], { type: "image/png" });
  }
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
  // (its methods: with the focus's and the popovers', below)
  iface("HTMLTemplateElement", ["TEMPLATE"]);
  formOwner(iface("HTMLObjectElement", ["OBJECT"], [["data", "u"], ["type", "s"], ["name", "s"], ["width", "s"], ["height", "s"]]));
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
  Object.defineProperty(g, "__treeClock", { configurable: true, get() { return treeClock; } });
  // the prelude's texts (Ariadne's), for a new realm to run; asked once
  let preludeTexts = null;
  const prelude = () => preludeTexts || (preludeTexts = D("preludeSource"));
  // the HTML Standard's cross-origin members: window, self, frames (it),
  // parent, top, opener, closed, length, postMessage, focus, blur, close,
  // location (its href set, replace(): a navigation the window carries
  // out, as the navigable's sandboxing allows); any other a SecurityError
  // (then and the well-known symbols: undefined). One proxy a target
  // ("parent", "top", "frame:" an iframe's handle, "opened"), so that
  // w === w.parent compares as it should
  const proxies = new Map(), crossOriginWindows = new WeakSet();
  const crossOriginKeys = new Set(["window", "self", "location", "close", "closed", "focus", "blur", "frames", "length",
    "top", "opener", "parent", "postMessage"]);
  function proxyFor(target) {
    let p = proxies.get(target);
    if (p) return p;
    const go = u => {
      let url;
      try { url = new URL(String(u), baseUrl()).href; } catch (e) { throw new g.DOMException("location: '" + u + "' is not a URL", "SyntaxError"); }
      D("navigateTarget", target, url);
    };
    const loc = Object.freeze({ set href(u) { go(u); }, replace(u) { go(u); } });
    const w = {
      get location() { return loc; },
      set location(u) { go(u); },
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
      get top() { return target.startsWith("frame:") ? g.top : target === "opened" ? p : proxyFor("top"); },
      get parent() { return target.startsWith("frame:") ? g : target === "opened" ? p : proxyFor("top"); },
    };
    p = new Proxy(w, {
      get(t, k) {
        if (typeof k === "symbol" || k === "then") return undefined;
        if (k === "window" || k === "self" || k === "frames") return p;
        if (crossOriginKeys.has(k)) return t[k];
        throw new g.DOMException("Blocked a frame from accessing a cross-origin frame's " + k, "SecurityError");
      },
      set(t, k, v) {
        if (k === "location") { go(v); return true; }
        throw new g.DOMException("Blocked a frame from setting a cross-origin frame's " + String(k), "SecurityError");
      },
      getPrototypeOf() { return null; },
      setPrototypeOf(t, v) { return v === null; },
      defineProperty(t, k) { throw new g.DOMException("Blocked a frame from defining a cross-origin frame's " + String(k), "SecurityError"); },
      deleteProperty(t, k) { throw new g.DOMException("Blocked a frame from deleting a cross-origin frame's " + String(k), "SecurityError"); },
    });
    proxies.set(target, p);
    crossOriginWindows.add(p);
    return p;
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
      try { copy = g.structuredClone(data); }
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
          this.dispatchEvent(messageEvent({ data: m.data, ports: m.ports }));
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
    const buffers = (list || []).filter(b => b instanceof ArrayBuffer);
    for (const b of buffers) if (b.detached === true) throw new g.DOMException("postMessage: a detached ArrayBuffer", "DataCloneError");
    let json;
    // (undefined: a mark, JSON having none; structured cloning keeps it)
    try { json = JSON.stringify(data === undefined ? { u: 1, p: ports } : { d: data, p: ports }); }
    catch (e) { throw new g.DOMException("postMessage: the data cannot be cloned", "DataCloneError"); }
    // (its transferred ArrayBuffers are the sender's no longer: detached)
    for (const b of buffers) { try { if (typeof b.transfer === "function") b.transfer(); } catch (e) {} }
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
    return { data: m.u ? undefined : m.d, ports };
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
  // ---- WebSockets (the WHATWG WebSockets Standard): the connection
  // Ariadne's (Websocket: RFC 6455 over netd), its events polled ----
  class WebSocket extends EventTarget {
    constructor(url, protocols = []) {
      super();
      if (arguments.length < 1) throw new TypeError("WebSocket: 1 argument needed");
      let u;
      try { u = new URL(String(url), g.document ? g.document.baseURI : g.location.href); }
      catch (e) { throw new g.DOMException("WebSocket: '" + url + "' is not a URL", "SyntaxError"); }
      if (u.protocol === "http:") u.protocol = "ws:"; else if (u.protocol === "https:") u.protocol = "wss:";
      if (u.protocol !== "ws:" && u.protocol !== "wss:") throw new g.DOMException("WebSocket: not a ws: or wss: URL", "SyntaxError");
      if (u.hash !== "" || String(url).includes("#")) throw new g.DOMException("WebSocket: a URL with a fragment", "SyntaxError");
      const list = typeof protocols === "string" ? [protocols] : [...protocols].map(String);
      const token = /^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/;
      if (list.some(p => !token.test(p)) || new Set(list).size !== list.length)
        throw new g.DOMException("WebSocket: a protocol that is not a token, or one twice", "SyntaxError");
      Object.defineProperty(this, "__w", { value: { url: u.href, state: 0, protocol: "", extensions: "", binaryType: "blob",
        buffered: 0, id: null, timer: 0, wait: 20 }, configurable: true });
      const w = this.__w;
      w.id = D("wsOpen", u.href, ...list)[0];
      const poll = () => {
        w.timer = 0;
        if (w.state === 3) return;
        let r;
        try { r = D("wsPoll", w.id); } catch (e) { r = ["error", "close", "1006", "", "0"]; }
        for (let i = 0; i < r.length;) {
          const k = r[i];
          if (k === "open") {
            w.protocol = r[i + 1]; w.extensions = r[i + 2]; i += 3;
            if (w.state === 0) { w.state = 1; this.dispatchEvent(new Event("open")); }
          } else if (k === "text" || k === "binary") {
            let data = r[i + 1]; i += 2;
            if (w.state !== 1) continue;
            if (k === "binary") { const b = bytesOfWire(data); data = w.binaryType === "arraybuffer" ? b.buffer : new Blob([b]); }
            this.dispatchEvent(new MessageEvent("message", { data, origin: new URL(w.url).origin }));
          } else if (k === "sent") { w.buffered = Math.max(0, w.buffered - +r[i + 1]); i += 2; }
          else if (k === "error") { i += 1; this.dispatchEvent(new Event("error")); }
          else if (k === "close") {
            const code = +r[i + 1], reason = r[i + 2], clean = r[i + 3] === "1"; i += 4;
            w.state = 3;
            this.dispatchEvent(new CloseEvent("close", { wasClean: clean, code, reason }));
          } else i++;
        }
        if (w.state !== 3) { w.wait = r.length ? 10 : Math.min(60, w.wait + 10); w.timer = g.setTimeout(poll, w.wait); }
      };
      w.timer = g.setTimeout(poll, 0);
    }
    get url() { return this.__w.url; }
    get readyState() { return this.__w.state; }
    get bufferedAmount() { return this.__w.buffered; }
    get extensions() { return this.__w.extensions; }
    get protocol() { return this.__w.protocol; }
    get binaryType() { return this.__w.binaryType; }
    set binaryType(v) { v = String(v); if (v === "blob" || v === "arraybuffer") this.__w.binaryType = v; }
    send(data) {
      const w = this.__w;
      if (arguments.length < 1) throw new TypeError("send: 1 argument needed");
      if (w.state === 0) throw new g.DOMException("send: the connection is not open yet", "InvalidStateError");
      let kind, payload, n;
      if (data instanceof Blob) { kind = "b"; const b = data.__bytes; payload = wireOf(b); n = b.length; }
      else if (data instanceof ArrayBuffer) { kind = "b"; const b = new Uint8Array(data); payload = wireOf(b); n = b.length; }
      else if (ArrayBuffer.isView(data)) { kind = "b"; const b = new Uint8Array(data.buffer, data.byteOffset, data.byteLength); payload = wireOf(b); n = b.length; }
      else { kind = "t"; payload = String(data); n = utf8Of(payload).length; }
      // (closing or closed: counted, not sent)
      w.buffered += n;
      if (w.state === 1) D("wsSend", w.id, kind, payload);
    }
    close(code, reason) {
      const w = this.__w;
      if (code !== undefined) {
        code = Number(code);
        if (!Number.isInteger(code) || (code !== 1000 && (code < 3000 || code > 4999)))
          throw new g.DOMException("close: the code is 1000 or 3000 to 4999", "InvalidAccessError");
      }
      reason = reason === undefined ? "" : String(reason);
      if (utf8Of(reason).length > 123) throw new g.DOMException("close: the reason is over 123 bytes", "SyntaxError");
      if (w.state === 2 || w.state === 3) return;
      // (connecting: the connection failed; else the closing handshake)
      w.state = 2;
      D("wsClose", w.id, String(code === undefined ? (reason ? 1000 : 0) : code), reason);
    }
  }
  for (const [k, v] of [["CONNECTING", 0], ["OPEN", 1], ["CLOSING", 2], ["CLOSED", 3]]) {
    Object.defineProperty(WebSocket, k, { value: v, enumerable: true });
    Object.defineProperty(WebSocket.prototype, k, { value: v, enumerable: true });
  }
  for (const t of ["open", "message", "error", "close"])
    Object.defineProperty(WebSocket.prototype, "on" + t, { configurable: true, enumerable: true,
      get() { return this["__on" + t] || null; },
      set(f) { Object.defineProperty(this, "__on" + t, { value: typeof f === "function" || (typeof f === "object" && f !== null) ? f : null, writable: true, configurable: true }); } });
  g.WebSocket = WebSocket;
  // ---- EventSource (the HTML Standard's server-sent events, 9.2): its
  // request kept open, its stream parsed as it comes (9.2.6: lines ended
  // by CRLF, LF or CR, also across pieces; fields event, data, id, retry;
  // comments), a message event at each blank line; the connection
  // reestablished when it ends or fails on the network (after the retry
  // the server set, else 3 s; Last-Event-ID), failed for good on a
  // status other than 200, a type other than text/event-stream, CORS ----
  class EventSource extends EventTarget {
    constructor(url, init = {}) {
      super();
      if (arguments.length < 1) throw new TypeError("EventSource: 1 argument needed");
      let u;
      try { u = new URL(String(url), g.document ? g.document.baseURI : g.location.href); }
      catch (e) { throw new g.DOMException("EventSource: '" + url + "' is not a URL", "SyntaxError"); }
      const creds = !!(init && init.withCredentials);
      Object.defineProperty(this, "__e", { value: { url: u.href, origin: u.origin, creds, state: 0, retry: 3000,
        id: null, timer: 0, wait: 10, line: "", cr: false, data: "", type: "", lastId: "" }, configurable: true });
      this.__connect();
    }
    __connect() {
      const e = this.__e;
      e.line = ""; e.cr = false; e.data = ""; e.type = "";
      e.id = D("esOpen", e.url, e.creds ? "include" : "same-origin", e.lastId)[0];
      e.wait = 10;
      e.timer = g.setTimeout(() => this.__poll(), 0);
    }
    __poll() {
      const e = this.__e;
      e.timer = 0;
      if (e.state === 2) return;
      const r = D("esPoll", e.id);
      for (let i = 0; i < r.length && e.state !== 2;) {
        const k = r[i];
        if (k === "open") {
          const status = +r[i + 1], ok = r[i + 2] === "1"; i += 3;
          // (announce the connection; else fail it: no reconnection)
          if (ok) { e.state = 1; this.dispatchEvent(new Event("open")); }
          else { this.__fail(); return; }
        } else if (k === "data") { this.__parse(r[i + 1]); i += 2; }
        else if (k === "end") {
          i += 2;
          // (the end of the stream, or a network error: what was not
          // dispatched dropped; reestablished)
          e.line = ""; e.data = ""; e.type = "";
          this.__reestablish();
          return;
        } else i++;
      }
      if (e.state !== 2) { e.wait = r.length ? 10 : Math.min(100, e.wait + 10); e.timer = g.setTimeout(() => this.__poll(), e.wait); }
    }
    __fail() {
      const e = this.__e;
      if (e.state === 2) return;
      e.state = 2;
      if (e.id !== null) { D("esClose", e.id); e.id = null; }
      this.dispatchEvent(new Event("error"));
    }
    __reestablish() {
      const e = this.__e;
      if (e.state === 2) return;
      e.id = null;
      e.state = 0;
      this.dispatchEvent(new Event("error"));
      if (e.state === 2) return;
      e.timer = g.setTimeout(() => { e.timer = 0; if (e.state === 0) this.__connect(); }, e.retry);
    }
    // a piece of the stream: its whole lines processed, the rest kept
    __parse(text) {
      const e = this.__e;
      let i = 0;
      // (a CR ended the last piece: an LF first in this one is its CRLF's)
      if (e.cr && text[0] === "\n") i = 1;
      e.cr = false;
      let start = i;
      for (; i < text.length; i++) {
        const c = text[i];
        if (c === "\n" || c === "\r") {
          this.__line(e.line + text.slice(start, i));
          e.line = "";
          if (e.state === 2) return;
          if (c === "\r") { if (i + 1 < text.length) { if (text[i + 1] === "\n") i++; } else e.cr = true; }
          start = i + 1;
        }
      }
      e.line += text.slice(start);
    }
    __line(line) {
      const e = this.__e;
      if (line === "") { this.__dispatch(); return; }
      if (line[0] === ":") return;
      const colon = line.indexOf(":");
      let field = line, value = "";
      if (colon >= 0) { field = line.slice(0, colon); value = line.slice(colon + 1); if (value[0] === " ") value = value.slice(1); }
      if (field === "event") e.type = value;
      else if (field === "data") e.data += value + "\n";
      else if (field === "id") { if (!value.includes("\0")) e.lastId = value; }
      else if (field === "retry") { if (/^[0-9]+$/.test(value)) e.retry = parseInt(value, 10); }
    }
    __dispatch() {
      const e = this.__e;
      if (e.data === "") { e.type = ""; return; }
      const data = e.data.endsWith("\n") ? e.data.slice(0, -1) : e.data;
      const type = e.type || "message";
      e.data = ""; e.type = "";
      this.dispatchEvent(new MessageEvent(type, { data, origin: e.origin, lastEventId: e.lastId }));
    }
    get url() { return this.__e.url; }
    get withCredentials() { return this.__e.creds; }
    get readyState() { return this.__e.state; }
    close() {
      const e = this.__e;
      if (e.timer) { g.clearTimeout(e.timer); e.timer = 0; }
      if (e.id !== null) { D("esClose", e.id); e.id = null; }
      e.state = 2;
    }
  }
  for (const [k, v] of [["CONNECTING", 0], ["OPEN", 1], ["CLOSED", 2]]) {
    Object.defineProperty(EventSource, k, { value: v, enumerable: true });
    Object.defineProperty(EventSource.prototype, k, { value: v, enumerable: true });
  }
  for (const t of ["open", "message", "error"])
    Object.defineProperty(EventSource.prototype, "on" + t, { configurable: true, enumerable: true,
      get() { return this["__on" + t] || null; },
      set(f) { Object.defineProperty(this, "__on" + t, { value: typeof f === "function" || (typeof f === "object" && f !== null) ? f : null, writable: true, configurable: true }); } });
  g.EventSource = EventSource;
  // structuredClone (the HTML Standard's): plain values, objects, arrays,
  // Date, RegExp, Map, Set, ArrayBuffer and typed arrays, Blob, Error;
  // cycles kept; functions and DOM nodes refused (DataCloneError). Its
  // transfer's ArrayBuffers move to the copy (the originals detached)
  g.structuredClone = function (value, options) {
    const seen = new Map(), moved = new Set();
    const list = options !== undefined && options !== null && options.transfer !== undefined ? [...options.transfer] : [];
    for (const t of list) {
      if (!(t instanceof ArrayBuffer)) continue;
      if (moved.has(t)) throw new g.DOMException("structuredClone: an ArrayBuffer transferred twice", "DataCloneError");
      if (t.detached === true) throw new g.DOMException("structuredClone: a detached ArrayBuffer", "DataCloneError");
      moved.add(t);
    }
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
      else if (ArrayBuffer.isView(v)) {
        const b = v.buffer, off = v.byteOffset, n = v instanceof DataView ? v.byteLength : v.length;
        if (moved.has(b)) { const nb = clone(b); r = { view: v, b: nb, off, n }; seen.set(v, r); return r; }
        r = new v.constructor(b.slice(off, off + v.byteLength));
      }
      else if (v instanceof Map) { r = new Map(); seen.set(v, r); for (const [k, x] of v) r.set(clone(k), clone(x)); return r; }
      else if (v instanceof Set) { r = new Set(); seen.set(v, r); for (const x of v) r.add(clone(x)); return r; }
      else if (v instanceof Blob) { r = v.slice(0, v.size, v.type); }
      else if (v instanceof Error) { r = new (g[v.name] || Error)(v.message); }
      // (ImageData is serializable: its pixels copied)
      else if (g.ImageData && v instanceof g.ImageData) r = new g.ImageData(new Uint8ClampedArray(v.data), v.width, v.height);
      // (a CryptoKey is serializable: its slots)
      else if (v instanceof CryptoKey) r = cloneKey(v);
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
    if (moved.size === 0) return clone(value);
    // (the moved ArrayBuffers stand in as placeholders, then move, the
    // views over them made on their new buffers)
    const holders = new Map();
    for (const b of moved) holders.set(b, { moved: b });
    for (const [b, h] of holders) seen.set(b, h);
    const out = clone(value);
    const now = new Map();
    for (const [b, h] of holders) now.set(h, typeof b.transfer === "function" ? b.transfer() : b.slice(0));
    const fix = new Map();
    const resolve = x => {
      if (x === null || typeof x !== "object") return x;
      if (now.has(x)) return now.get(x);
      if (x.view !== undefined && x.b !== undefined && now.has(x.b)) {
        if (!fix.has(x)) fix.set(x, new x.view.constructor(now.get(x.b), x.off, x.n));
        return fix.get(x);
      }
      return x;
    };
    const walk = (x, done) => {
      if (x === null || typeof x !== "object" || done.has(x)) return;
      done.add(x);
      if (x instanceof Map) { for (const [k, y] of [...x]) { x.delete(k); x.set(resolve(k), resolve(y)); walk(resolve(y), done); } return; }
      if (x instanceof Set) { for (const y of [...x]) { if (resolve(y) !== y) { x.delete(y); x.add(resolve(y)); } walk(resolve(y), done); } return; }
      if (ArrayBuffer.isView(x) || x instanceof ArrayBuffer) return;
      for (const k of Object.keys(x)) { x[k] = resolve(x[k]); walk(x[k], done); }
    };
    const top = resolve(out);
    walk(top, new Set());
    return top;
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
  // the Performance Timeline and User Timing (QuickJS-ng's performance has
  // now and timeOrigin): entries of their interfaces, the buffer in time
  // order, PerformanceObserver (its entries delivered in a task)
  // the document's moments (Navigation Timing's), as "the end" passes them
  const navMarks = {};
  if (typeof g.performance === "object") {
    const P = g.performance, buffer = [];
    class PerformanceEntry {
      constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
      get name() { return this.__name; } get entryType() { return this.__type; }
      get startTime() { return this.__start; } get duration() { return this.__dur; }
      toJSON() { return { name: this.name, entryType: this.entryType, startTime: this.startTime, duration: this.duration }; }
    }
    const timingNames = ["navigationStart", "unloadEventStart", "unloadEventEnd", "redirectStart", "redirectEnd", "fetchStart",
      "domainLookupStart", "domainLookupEnd", "connectStart", "connectEnd", "secureConnectionStart", "requestStart", "responseStart",
      "responseEnd", "domLoading", "domInteractive", "domContentLoadedEventStart", "domContentLoadedEventEnd", "domComplete",
      "loadEventStart", "loadEventEnd"];
    const cloneDetail = d => d === undefined || d === null ? null : structuredClone(d);
    class PerformanceMark extends PerformanceEntry {
      constructor(name, options = {}) {
        internal = true; try { super(); } finally { internal = false; }
        name = String(name);
        if (timingNames.includes(name)) throw new g.DOMException("'" + name + "' is a timing attribute's name", "SyntaxError");
        const st = options && options.startTime !== undefined ? Number(options.startTime) : P.now();
        if (st < 0) throw new TypeError("PerformanceMark: a negative startTime");
        this.__name = name; this.__type = "mark"; this.__start = st; this.__dur = 0;
        this.__detail = cloneDetail(options && options.detail);
      }
      get detail() { return this.__detail; }
      toJSON() { return Object.assign(super.toJSON(), { detail: this.detail }); }
    }
    class PerformanceMeasure extends PerformanceEntry {
      get detail() { return this.__detail; }
      toJSON() { return Object.assign(super.toJSON(), { detail: this.detail }); }
    }
    const byTime = (x, y) => x.startTime - y.startTime;
    function record(e) {
      buffer.push(e);
      for (const o of perfObservers) if (o.__types.has(e.entryType)) { o.__queue.push(e); o.__notify(); }
      return e;
    }
    // a mark's time by name, a timing attribute's, or a number
    function markTime(x) {
      if (typeof x === "number") { if (x < 0) throw new TypeError("measure: a negative time"); return x; }
      x = String(x);
      if (timingNames.includes(x)) return x === "navigationStart" ? 0 : 0;
      const m = buffer.filter(e => e.entryType === "mark" && e.name === x).pop();
      if (!m) throw new g.DOMException("no mark '" + x + "'", "SyntaxError");
      return m.startTime;
    }
    P.mark = function (name, options) { return record(new PerformanceMark(name, options)); };
    P.measure = function (name, startOrOptions, endMark) {
      name = String(name);
      const opts = startOrOptions && typeof startOrOptions === "object" ? startOrOptions : null;
      if (opts && (opts.start !== undefined || opts.end !== undefined || opts.duration !== undefined || opts.detail !== undefined)) {
        if (endMark !== undefined) throw new TypeError("measure: an end mark with options");
        if (opts.start === undefined && opts.end === undefined) throw new TypeError("measure: options without start or end");
        if (opts.start !== undefined && opts.end !== undefined && opts.duration !== undefined) throw new TypeError("measure: start, end and duration");
      }
      let end, start;
      if (endMark !== undefined) end = markTime(endMark);
      else if (opts && opts.end !== undefined) end = markTime(opts.end);
      else if (opts && opts.start !== undefined && opts.duration !== undefined) end = markTime(opts.start) + Number(opts.duration);
      else end = P.now();
      if (opts && opts.start !== undefined) start = markTime(opts.start);
      else if (opts && opts.duration !== undefined && opts.end !== undefined) start = end - Number(opts.duration);
      else if (!opts && startOrOptions !== undefined) start = markTime(startOrOptions);
      else start = 0;
      internal = true;
      let e; try { e = new PerformanceMeasure(); } finally { internal = false; }
      e.__name = name; e.__type = "measure"; e.__start = start; e.__dur = end - start;
      e.__detail = cloneDetail(opts ? opts.detail : null);
      return record(e);
    };
    P.getEntries = () => buffer.slice().sort(byTime);
    P.getEntriesByType = type => buffer.filter(e => e.entryType === String(type)).sort(byTime);
    P.getEntriesByName = (name, type) => buffer.filter(e => e.name === String(name) && (type === undefined || e.entryType === String(type))).sort(byTime);
    const clear = type => name => { for (let i = buffer.length - 1; i >= 0; i--) if (buffer[i].entryType === type && (name === undefined || buffer[i].name === String(name))) buffer.splice(i, 1); };
    P.clearMarks = clear("mark"); P.clearMeasures = clear("measure");
    // PerformanceObserver
    const perfObservers = new Set();
    class PerformanceObserverEntryList {
      constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
      getEntries() { return this.__list.slice().sort(byTime); }
      getEntriesByType(t) { return this.__list.filter(e => e.entryType === String(t)).sort(byTime); }
      getEntriesByName(n, t) { return this.__list.filter(e => e.name === String(n) && (t === undefined || e.entryType === String(t))).sort(byTime); }
    }
    const supported = ["mark", "measure"];
    class PerformanceObserver {
      constructor(callback) {
        if (typeof callback !== "function") throw new TypeError("PerformanceObserver: the callback is not a function");
        this.__cb = callback; this.__types = new Set(); this.__queue = []; this.__queued = false; this.__mode = null;
      }
      observe(options = {}) {
        const et = options.entryTypes, ty = options.type;
        if (et === undefined && ty === undefined) throw new TypeError("observe: entryTypes or type");
        if (et !== undefined && (ty !== undefined || options.buffered !== undefined)) throw new TypeError("observe: entryTypes with type or buffered");
        const mode = et !== undefined ? "multiple" : "single";
        if (this.__mode && this.__mode !== mode) throw new g.DOMException("observe: entryTypes and type mixed", "InvalidModificationError");
        this.__mode = mode;
        const types = (et !== undefined ? Array.from(et, String) : [String(ty)]).filter(t => supported.includes(t));
        if (!types.length) { console.warn("PerformanceObserver: no supported entry types"); return; }
        if (mode === "multiple") this.__types = new Set(types); else for (const t of types) this.__types.add(t);
        perfObservers.add(this);
        if (mode === "single" && options.buffered) {
          for (const e of buffer) if (e.entryType === types[0]) this.__queue.push(e);
          if (this.__queue.length) this.__notify();
        }
      }
      __notify() {
        if (this.__queued) return;
        this.__queued = true;
        g.setTimeout(() => {
          this.__queued = false;
          if (!this.__queue.length || !perfObservers.has(this)) return;
          internal = true;
          let l; try { l = new PerformanceObserverEntryList(); } finally { internal = false; }
          l.__list = this.__queue; this.__queue = [];
          try { this.__cb.call(this, l, this, { droppedEntriesCount: 0 }); } catch (e) { g.reportError(e); }
        }, 0);
      }
      disconnect() { perfObservers.delete(this); this.__queue = []; this.__types = new Set(); this.__mode = null; }
      takeRecords() { const q = this.__queue; this.__queue = []; return q; }
      static get supportedEntryTypes() { return Object.freeze(supported.slice()); }
    }
    Object.assign(g, { PerformanceEntry, PerformanceMark, PerformanceMeasure, PerformanceObserver, PerformanceObserverEntryList });

    // ---- Resource Timing (Level 2): an entry for each resource the page
    // fetched (fetch, XHR; scripts, sheets, pictures, frames as their load
    // events come), in a buffer of its own size; Navigation Timing (Level
    // 2): the document's entry, its times as the document passes "the
    // end" (the network's: 0, its document fetched before the page's time
    // origin); Paint Timing: first-paint and first-contentful-paint ----
    const mkEntry = C => { internal = true; try { return new C(); } finally { internal = false; } };
    const netFields = ["redirectStart", "redirectEnd", "workerStart", "fetchStart", "domainLookupStart", "domainLookupEnd",
      "connectStart", "connectEnd", "secureConnectionStart", "requestStart", "firstInterimResponseStart",
      "finalResponseHeadersStart", "responseStart", "responseEnd"];
    class PerformanceResourceTiming extends PerformanceEntry {
      get initiatorType() { return this.__init; }
      get nextHopProtocol() { return this.__proto || ""; }
      get deliveryType() { return ""; }
      get renderBlockingStatus() { return this.__blocking || "non-blocking"; }
      get contentType() { return this.__ctype || ""; }
      get contentEncoding() { return this.__coding || ""; }
      get responseStatus() { return this.__status || 0; }
      get transferSize() { return this.__xfer !== undefined ? this.__xfer : this.__size || 0; }
      get encodedBodySize() { return this.__enc !== undefined ? this.__enc : this.__size || 0; }
      get decodedBodySize() { return this.__dec !== undefined ? this.__dec : this.__size || 0; }
      get serverTiming() { return Object.freeze([]); }
      toJSON() {
        const o = super.toJSON();
        for (const k of ["initiatorType", "nextHopProtocol", "deliveryType", "renderBlockingStatus", "contentType", "contentEncoding", "responseStatus",
                         "transferSize", "encodedBodySize", "decodedBodySize"].concat(netFields)) o[k] = this[k];
        o.serverTiming = [];
        return o;
      }
    }
    for (const f of netFields) Object.defineProperty(PerformanceResourceTiming.prototype, f, { configurable: true, enumerable: true,
      get() {
        if (f === "workerStart" || f === "redirectStart" || f === "redirectEnd" || f === "firstInterimResponseStart") return 0;
        if (f === "secureConnectionStart") return /^https:/.test(this.__name) ? this.__start : 0;
        return f === "responseEnd" ? this.__start + this.__dur : f === "responseStart" || f === "finalResponseHeadersStart" ? this.__start + this.__dur : this.__start;
      } });
    // the buffer (Resource Timing's "add a PerformanceResourceTiming
    // entry"): full, the entries wait in a secondary buffer while
    // resourcetimingbufferfull fires (in a task), copied in as room is
    // made, dropped if none is; observers told of each regardless
    let resourceLimit = 250, secondary = [], bufferFullPending = false;
    const resources = () => buffer.filter(e => e.entryType === "resource").length;
    const canAdd = () => resources() < resourceLimit;
    const copySecondary = () => { while (secondary.length && canAdd()) buffer.push(secondary.shift()); };
    const fireBufferFull = () => {
      while (secondary.length) {
        const before = secondary.length;
        if (!canAdd()) P.dispatchEvent(new Event("resourcetimingbufferfull"));
        copySecondary();
        if (before <= secondary.length) { secondary = []; break; }
      }
      bufferFullPending = false;
    };
    g.__perfResource = function (name, initiatorType, start, extra = {}) {
      const e = mkEntry(PerformanceResourceTiming);
      Object.assign(e, { __name: String(name), __type: "resource", __start: start,
                         __dur: Math.max(0, (extra.end !== undefined ? extra.end : P.now()) - start),
                         __init: initiatorType, __proto: "http/1.1", __status: extra.status, __size: extra.size, __ctype: extra.type,
                         __xfer: extra.transfer, __enc: extra.encoded, __dec: extra.decoded, __coding: extra.coding });
      for (const o of perfObservers) if (o.__types.has("resource")) { o.__queue.push(e); o.__notify(); }
      if (canAdd() && !bufferFullPending) buffer.push(e);
      else {
        if (!bufferFullPending) { bufferFullPending = true; g.setTimeout(fireBufferFull, 0); }
        secondary.push(e);
      }
      return e;
    };
    P.setResourceTimingBufferSize = function (n) { resourceLimit = Math.max(0, Number(n) >>> 0); };
    P.clearResourceTimings = clear("resource");
    // elements' loads: their resources
    const loadInitiators = new Set(["img", "script", "link", "iframe", "frame", "embed", "object", "video", "audio", "input", "image"]);
    const seenLoads = new WeakMap();   // element -> the URL of its last entry
    // (an error: an entry only if a fetch was made, its answer an error)
    g.__perfElementLoad = function (el, failed) {
      if (!el || !loadInitiators.has(el.localName)) return;
      const url = el.currentSrc || el.src || el.href || el.data;
      if (seenLoads.get(el) === url) return;
      if (failed && !(url && D("resourceTiming", String(url)).length)) return;
      seenLoads.set(el, url);
      loaderEntry(url, el.localName === "image" ? "img" : el.localName);
    };
    // resources the page's sheets fetched (Ariadne's: backgrounds, fonts)
    g.__perfCss = urls => { for (const u of urls) loaderEntry(u, "css"); };
    function loaderEntry(url, initiator) {
      if (!url || /^(data|blob|about|javascript):/.test(String(url))) return;
      // its times, from Ariadne's loader (ms ago, as the clocks differ);
      // fetched before this document began: from a cache, sized 0
      const now = P.now(), t = D("resourceTiming", String(url));
      let start = now, extra = {};
      if (t.length) {
        const s = now - Number(t[0]), e = now - Number(t[1]);
        const common = { status: Number(t[2]), encoded: Number(t[3]), decoded: Number(t[4]), type: t[5], coding: t[6] };
        if (s >= 0) { start = s; extra = Object.assign(common, { end: e, transfer: Number(t[3]) + 300 }); }
        else { start = now; extra = Object.assign(common, { end: now, transfer: 0 }); }
      }
      g.__perfResource(url, initiator, start, extra);
    }
    // the document's navigation entry, its times filled as it goes
    class PerformanceNavigationTiming extends PerformanceResourceTiming {
      get unloadEventStart() { return 0; } get unloadEventEnd() { return 0; }
      get domInteractive() { return navMarks.domInteractive || 0; }
      get domContentLoadedEventStart() { return navMarks.dclStart || 0; }
      get domContentLoadedEventEnd() { return navMarks.dclEnd || 0; }
      get domComplete() { return navMarks.domComplete || 0; }
      get loadEventStart() { return navMarks.loadStart || 0; }
      get loadEventEnd() { return navMarks.loadEnd || 0; }
      get type() { return navMarks.type || "navigate"; }
      get redirectCount() { return 0; }
      get criticalCHRestart() { return 0; }
      get notRestoredReasons() { return null; }
      get duration() { return navMarks.loadEnd || 0; }
      toJSON() {
        const o = super.toJSON();
        for (const k of ["unloadEventStart", "unloadEventEnd", "domInteractive", "domContentLoadedEventStart", "domContentLoadedEventEnd",
                         "domComplete", "loadEventStart", "loadEventEnd", "type", "redirectCount", "criticalCHRestart"]) o[k] = this[k];
        o.duration = this.duration;
        return o;
      }
    }
    const navEntry = mkEntry(PerformanceNavigationTiming);
    Object.assign(navEntry, { __name: String(g.location && g.location.href), __type: "navigation", __start: 0, __dur: 0,
                              __init: "navigation", __proto: "http/1.1", __status: 200, __ctype: "text/html" });
    buffer.push(navEntry);
    class PerformancePaintTiming extends PerformanceEntry {}
    g.__perfPaint = function () {
      if (navMarks.painted) return;
      navMarks.painted = true;
      const t = P.now();
      for (const name of ["first-paint", "first-contentful-paint"]) {
        const e = mkEntry(PerformancePaintTiming);
        Object.assign(e, { __name: name, __type: "paint", __start: t, __dur: 0 });
        record(e);
      }
    };
    supported.push("navigation", "resource", "paint");
    // the legacy PerformanceTiming and PerformanceNavigation (Navigation
    // Timing Level 1): times since the epoch
    const epoch = v => v ? Math.round(P.timeOrigin + v) : 0;
    class PerformanceTiming {
      constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
      get navigationStart() { return Math.round(P.timeOrigin); }
      get unloadEventStart() { return 0; } get unloadEventEnd() { return 0; }
      get redirectStart() { return 0; } get redirectEnd() { return 0; }
      get fetchStart() { return Math.round(P.timeOrigin); }
      get domainLookupStart() { return Math.round(P.timeOrigin); } get domainLookupEnd() { return Math.round(P.timeOrigin); }
      get connectStart() { return Math.round(P.timeOrigin); } get connectEnd() { return Math.round(P.timeOrigin); }
      get secureConnectionStart() { return /^https:/.test(String(g.location && g.location.href)) ? Math.round(P.timeOrigin) : 0; }
      get requestStart() { return Math.round(P.timeOrigin); }
      get responseStart() { return Math.round(P.timeOrigin); } get responseEnd() { return Math.round(P.timeOrigin); }
      get domLoading() { return Math.round(P.timeOrigin); }
      get domInteractive() { return epoch(navMarks.domInteractive); }
      get domContentLoadedEventStart() { return epoch(navMarks.dclStart); }
      get domContentLoadedEventEnd() { return epoch(navMarks.dclEnd); }
      get domComplete() { return epoch(navMarks.domComplete); }
      get loadEventStart() { return epoch(navMarks.loadStart); }
      get loadEventEnd() { return epoch(navMarks.loadEnd); }
      toJSON() { const o = {}; for (const k of timingNames) o[k] = this[k]; return o; }
    }
    class PerformanceNavigation {
      constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
      get type() { return navMarks.type === "reload" ? 1 : navMarks.type === "back_forward" ? 2 : 0; }
      get redirectCount() { return 0; }
      toJSON() { return { type: this.type, redirectCount: this.redirectCount }; }
    }
    [["TYPE_NAVIGATE", 0], ["TYPE_RELOAD", 1], ["TYPE_BACK_FORWARD", 2], ["TYPE_RESERVED", 255]].forEach(([k, v]) => {
      Object.defineProperty(PerformanceNavigation, k, { value: v, enumerable: true });
      Object.defineProperty(PerformanceNavigation.prototype, k, { value: v, enumerable: true });
    });
    const timing = mkEntry(PerformanceTiming), navigation = mkEntry(PerformanceNavigation);
    Object.defineProperty(P, "timing", { configurable: true, enumerable: true, get() { return timing; } });
    Object.defineProperty(P, "navigation", { configurable: true, enumerable: true, get() { return navigation; } });
    P.toJSON = () => ({ timeOrigin: P.timeOrigin, timing: timing.toJSON(), navigation: navigation.toJSON(), eventCounts: {} });
    Object.assign(g, { PerformanceResourceTiming, PerformanceNavigationTiming, PerformancePaintTiming, PerformanceTiming, PerformanceNavigation });
    // the Performance interface (an EventTarget: resourcetimingbufferfull),
    // its members on its prototype (QuickJS's object has them as its own)
    class Performance extends EventTarget { constructor() { throw new TypeError("Illegal constructor"); } }
    const origin = P.timeOrigin;
    Object.defineProperty(Performance.prototype, "timeOrigin", { configurable: true, enumerable: true, get() { return origin; } });
    for (const k of Object.getOwnPropertyNames(P)) {
      const d = Object.getOwnPropertyDescriptor(P, k);
      if (k === "timeOrigin" || !(typeof d.value === "function" || d.get)) continue;
      Object.defineProperty(Performance.prototype, k, { configurable: true, enumerable: true,
        ...(d.get ? { get: d.get } : { writable: true, value: d.value }) });
      if (d.configurable) delete P[k];
    }
    let onfull = null;
    Object.defineProperty(Performance.prototype, "onresourcetimingbufferfull", { configurable: true, enumerable: true,
      get() { return onfull; }, set(f) { onfull = typeof f === "function" || (f && typeof f === "object") ? f : null; } });
    Object.setPrototypeOf(P, Performance.prototype);
    g.Performance = Performance;
  }

  // the HTML Standard's window post message steps, for a window of this
  // runtime (this one, or a same-origin frame's called from its parent):
  // the target origin checked ("*", "/": the caller's, else a URL's
  // origin; no match: dropped), the data cloned with its transfer, a
  // message event queued whose source and origin are the caller's (the
  // incumbent global: the realm of the calling script)
  g.postMessage = function (data, targetOrigin, transfer) {
    const opts = targetOrigin && typeof targetOrigin === "object" ? targetOrigin : null;
    let target = opts ? opts.targetOrigin : targetOrigin;
    transfer = opts ? opts.transfer : transfer;
    target = target === undefined ? "/" : String(target);
    let caller = g;
    if (typeof g.__callerCtx === "function" && typeof g.__realmGlobal === "function") {
      const id = g.__callerCtx(1);
      if (id >= 0 && id !== g.__ctxId) caller = g.__realmGlobal(id) || g;
    }
    const callerOrigin = caller.location.origin;
    if (target !== "*") {
      let o = callerOrigin;
      if (target !== "/") {
        let u; try { u = new URL(target); } catch (e) { throw new g.DOMException("postMessage: a bad target origin " + target, "SyntaxError"); }
        o = u.origin;
      }
      if (o !== g.location.origin) return;
    }
    const list = transfer === undefined || transfer === null ? [] : Array.from(transfer);
    // (a port may be another realm's: told by its class's name)
    const ports = list.filter(p => p && p.constructor && p.constructor.name === "MessagePort");
    // (its ArrayBuffers transferred: moved to the copy, the originals
    // detached, those the data does not hold too)
    const bufs = list.filter(b => b instanceof ArrayBuffer);
    for (const b of bufs) if (b.detached === true) throw new g.DOMException("postMessage: a detached ArrayBuffer", "DataCloneError");
    let copy;
    try { copy = g.structuredClone(data, { transfer: bufs }); }
    catch (e) { throw new g.DOMException("postMessage: the data cannot be cloned", "DataCloneError"); }
    for (const b of bufs) { try { if (!b.detached && typeof b.transfer === "function") b.transfer(); } catch (e) {} }
    g.setTimeout(() => g.dispatchEvent(messageEvent({ data: copy, origin: callerOrigin, source: caller, ports })), 0);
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
    g.dispatchEvent(messageEvent({ data, origin, source: src, ports }));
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
  // being a candidate for constraint validation: not barred (disabled,
  // readonly, in a datalist, a type that is not validated)
  const barred = el => {
    const ln = el.localName;
    if (["fieldset", "output", "object"].includes(ln)) return true;
    if (ln === "button" && el.type !== "submit") return true;
    if (ln === "input" && ["hidden", "reset", "button", "image"].includes(el.type)) return true;
    if (el.matches(":disabled")) return true;
    if ((ln === "input" && readonlyApplies(el)) || ln === "textarea") { if (el.hasAttribute("readonly")) return true; }
    return !!el.closest("datalist");
  };
  const readonlyApplies = el => ["text", "search", "url", "tel", "email", "password", "date", "month", "week", "time",
                                 "datetime-local", "number"].includes(el.type);
  const mutable = el => !el.matches(":disabled") && !el.hasAttribute("readonly");
  // the HTML Standard's numbers, dates and times (2.3.4, 2.3.5): a string's
  // number for a type (NaN: none), a number's string
  const validFloat = s => /^-?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(s);
  const daysIn = (y, m) => [31, (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0 ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1];
  const utcDay = (y, m, d) => { const t = new Date(0); t.setUTCFullYear(y, m - 1, d); return t.getTime(); };
  function parseYmd(s) {
    const m = /^(\d{4,})-(\d\d)-(\d\d)$/.exec(s);
    if (!m) return null;
    const y = +m[1], mo = +m[2], d = +m[3];
    return y > 0 && mo >= 1 && mo <= 12 && d >= 1 && d <= daysIn(y, mo) ? utcDay(y, mo, d) : null;
  }
  function parseHms(s) {
    const m = /^(\d\d):(\d\d)(?::(\d\d)(?:\.(\d{1,3}))?)?$/.exec(s);
    if (!m || +m[1] > 23 || +m[2] > 59 || (m[3] !== undefined && +m[3] > 59)) return null;
    return ((+m[1] * 60 + +m[2]) * 60 + (m[3] === undefined ? 0 : +m[3])) * 1000 + (m[4] ? +(m[4] + "00").slice(0, 3) : 0);
  }
  // ISO weeks: week 1's Monday (the Monday on or before 4 January)
  const week1 = y => { const j4 = utcDay(y, 1, 4); return j4 - ((new Date(j4).getUTCDay() + 6) % 7) * 864e5; };
  const weeksIn = y => { const d = new Date(utcDay(y, 1, 1)).getUTCDay(); const leap = (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0; return d === 4 || (leap && d === 3) ? 53 : 52; };
  function toNumber(type, s) {
    s = String(s);
    switch (type) {
      case "number": case "range": return validFloat(s) ? parseFloat(s) : NaN;
      case "date": { const t = parseYmd(s); return t === null ? NaN : t; }
      case "month": { const m = /^(\d{4,})-(\d\d)$/.exec(s); return m && +m[1] > 0 && +m[2] >= 1 && +m[2] <= 12 ? (+m[1] - 1970) * 12 + (+m[2] - 1) : NaN; }
      case "week": {
        const m = /^(\d{4,})-W(\d\d)$/.exec(s);
        if (!m || +m[1] < 1 || +m[2] < 1 || +m[2] > weeksIn(+m[1])) return NaN;
        return week1(+m[1]) + (+m[2] - 1) * 6048e5;
      }
      case "time": { const t = parseHms(s); return t === null ? NaN : t; }
      case "datetime-local": {
        const m = /^([^T ]+)[T ](.+)$/.exec(s);
        if (!m) return NaN;
        const d = parseYmd(m[1]), t = parseHms(m[2]);
        return d === null || t === null ? NaN : d + t;
      }
    }
    return NaN;
  }
  const pad = (n, w) => String(n).padStart(w, "0");
  const ymd = t => { const d = new Date(t); return pad(d.getUTCFullYear(), 4) + "-" + pad(d.getUTCMonth() + 1, 2) + "-" + pad(d.getUTCDate(), 2); };
  function hms(ms) {
    ms = ((ms % 864e5) + 864e5) % 864e5;
    const h = Math.floor(ms / 36e5), mi = Math.floor(ms / 6e4) % 60, se = Math.floor(ms / 1000) % 60, f = Math.round(ms % 1000);
    let out = pad(h, 2) + ":" + pad(mi, 2);
    if (se || f) out += ":" + pad(se, 2);
    if (f) out += "." + pad(f, 3).replace(/0+$/, "");
    return out;
  }
  function fromNumber(type, n) {
    switch (type) {
      case "number": case "range": return String(n);
      case "date": return ymd(n);
      case "month": { const y = 1970 + Math.floor(n / 12), m = ((n % 12) + 12) % 12; return pad(y, 4) + "-" + pad(m + 1, 2); }
      case "week": {
        // the ISO year: the year of the week's Thursday
        const thu = new Date(n + 3 * 864e5), y = thu.getUTCFullYear();
        return pad(y, 4) + "-W" + pad(Math.floor((n - week1(y)) / 6048e5) + 1, 2);
      }
      case "time": return hms(n);
      case "datetime-local": return ymd(Math.floor(n / 864e5) * 864e5) + "T" + hms(n);
    }
    return "";
  }
  // steps: the default step, its scale, the default step base, by type
  const stepping = { number: [1, 1, 0], range: [1, 1, 0], date: [1, 864e5, 0], month: [1, 1, 0], week: [1, 6048e5, -259200000],
                     time: [60, 1000, 0], "datetime-local": [60, 1000, 0] };
  const numericType = el => el.localName === "input" && Object.prototype.hasOwnProperty.call(stepping, el.type);
  function limits(el) {
    const type = el.type;
    let min = el.hasAttribute("min") ? toNumber(type, el.getAttribute("min")) : NaN;
    let max = el.hasAttribute("max") ? toNumber(type, el.getAttribute("max")) : NaN;
    if (type === "range") { if (isNaN(min)) min = 0; if (isNaN(max)) max = 100; if (max < min) max = min; }
    return [min, max];
  }
  // the allowed value step (null: any), the step base
  function stepOf(el) {
    const [def, scale, base0] = stepping[el.type];
    const st = el.getAttribute("step");
    if (st !== null && st.trim().toLowerCase() === "any") return [null, 0];
    let step = st !== null && validFloat(st.trim()) && parseFloat(st) > 0 ? parseFloat(st) : def;
    if (el.type === "month" || el.type === "date" || el.type === "week") step = Math.max(1, Math.round(step));
    step *= scale;
    let base = el.hasAttribute("min") ? toNumber(el.type, el.getAttribute("min")) : NaN;
    if (isNaN(base) && el.hasAttribute("value")) base = toNumber(el.type, el.getAttribute("value"));
    if (isNaN(base)) base = base0;
    return [step, base];
  }
  const offStep = (n, step, base) => { const q = (n - base) / step; return Math.abs(q - Math.round(q)) > 1e-7 * Math.max(1, Math.abs(q)); };
  const emailRe = /^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/;
  // a control's validity states (the HTML Standard's 4.10.21.1), barred or not
  function validityOf(el) {
    const v = {};
    if (el.__customError) v.customError = true;
    const ln = el.localName, type = ln === "input" ? el.type : "";
    const value = ln === "input" || ln === "textarea" || ln === "select" ? String(el.value) : "";
    const required = el.hasAttribute("required");
    if (ln === "input") {
      if (required) {
        if (type === "checkbox") { if (!el.checked) v.valueMissing = true; }
        else if (type === "radio") {
          const name = el.name, root = el.form || el.getRootNode();
          const group = name === "" ? [el] : [...(root.querySelectorAll ? root.querySelectorAll("input") : [])]
            .filter(r => r.type === "radio" && r.name === name && r.form === el.form);
          if (!group.some(r => r.checked)) v.valueMissing = true;
        } else if (type === "file") { if (!el.files || !el.files.length) v.valueMissing = true; }
        else if (!["hidden", "range", "color", "submit", "image", "reset", "button"].includes(type) && mutable(el) && value === "") v.valueMissing = true;
      } else if (type === "radio" && el.name !== "") {
        // another of its group required
        const root = el.form || el.getRootNode();
        const group = [...(root.querySelectorAll ? root.querySelectorAll("input") : [])].filter(r => r.type === "radio" && r.name === el.name && r.form === el.form);
        if (group.some(r => r.hasAttribute("required")) && !group.some(r => r.checked)) v.valueMissing = true;
      }
      if (value !== "") {
        if (type === "email" && !(el.hasAttribute("multiple") ? value.split(",") : [value]).every(x => emailRe.test(x))) v.typeMismatch = true;
        if (type === "url") { try { new URL(value); } catch (e) { v.typeMismatch = true; } }
        const pat = el.getAttribute("pattern");
        if (pat !== null && ["text", "search", "url", "tel", "email", "password"].includes(type)) {
          let re = null;
          try { re = new RegExp("^(?:" + pat + ")$", "v"); } catch (e) {}
          const values = type === "email" && el.hasAttribute("multiple") ? value.split(",") : [value];
          if (re && !values.every(x => re.test(x))) v.patternMismatch = true;
        }
        if (numericType(el)) {
          const n = toNumber(type, value);
          if (!isNaN(n)) {
            const [min, max] = limits(el);
            if (type === "time" && !isNaN(min) && !isNaN(max) && min > max) {
              // a reversed range (it wraps past midnight)
              if (n > max && n < min) v.rangeUnderflow = v.rangeOverflow = true;
            } else {
              if (!isNaN(min) && n < min) v.rangeUnderflow = true;
              if (!isNaN(max) && n > max) v.rangeOverflow = true;
            }
            const [step, base] = stepOf(el);
            if (step !== null && offStep(n, step, base)) v.stepMismatch = true;
          }
        }
      }
      // too long, too short: only after the user's own edits
      if (el.__userEdited && value !== "") {
        const max = parseInt(el.getAttribute("maxlength"), 10), min = parseInt(el.getAttribute("minlength"), 10);
        if (!isNaN(max) && value.length > max) v.tooLong = true;
        if (!isNaN(min) && value.length < min) v.tooShort = true;
      }
    } else if (ln === "textarea") {
      if (required && mutable(el) && value === "") v.valueMissing = true;
      if (el.__userEdited && value !== "") {
        const max = parseInt(el.getAttribute("maxlength"), 10), min = parseInt(el.getAttribute("minlength"), 10);
        if (!isNaN(max) && value.length > max) v.tooLong = true;
        if (!isNaN(min) && value.length < min) v.tooShort = true;
      }
    } else if (ln === "select") {
      if (required) {
        const opts = [...el.options], sel = opts.filter(o => o.selected);
        // the placeholder label option: a single select's first option, value "", not in an optgroup
        const single = !el.multiple && (el.size || 1) <= 1;
        const placeholder = single && opts[0] && opts[0].value === "" && opts[0].parentNode === el ? opts[0] : null;
        if (!sel.length || (sel.length === 1 && sel[0] === placeholder)) v.valueMissing = true;
      }
    }
    return v;
  }
  const validation = {
    willValidate: { get() { return !barred(this); } },
    validity: { get() { return this.__validity || (this.__validity = new ValidityState(this)); } },
    validationMessage: { get() {
      if (barred(this)) return "";
      const v = validityOf(this);
      if (v.customError) return this.__customError;
      if (v.valueMissing) return "Please fill in this field.";
      if (v.typeMismatch) return this.type === "email" ? "Please enter an email address." : "Please enter a URL.";
      if (v.patternMismatch) return "Please match the requested format.";
      if (v.rangeUnderflow) return "Value must be greater than or equal to " + this.getAttribute("min") + ".";
      if (v.rangeOverflow) return "Value must be less than or equal to " + this.getAttribute("max") + ".";
      if (v.stepMismatch) return "Please enter a valid value.";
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
      if (barred(this) || this.validity.valid) return true;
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
    for (const c of nodesOf(D("formElements", this.__h))) if (typeof c.checkValidity === "function" && !c.checkValidity()) ok = false;
    return ok;
  };
  ifaces.HTMLFormElement.prototype.reportValidity = ifaces.HTMLFormElement.prototype.checkValidity;
  // inputs' numbers and dates, their text's selection
  // ---- the text controls' selection (the HTML Standard's 4.10.20): a
  // start, an end (UTF-16 offsets in the value), a direction; for text,
  // search, url, tel, password inputs and textareas; a change: a select
  // event ----
  const selTypes = ["text", "search", "url", "tel", "password"];
  const selApplies = el => el.localName === "textarea" || selTypes.includes(el.type);
  const selCheck = (el, what) => {
    if (!selApplies(el)) throw new g.DOMException(what + ": no selection for a " + el.type + " input", "InvalidStateError");
  };
  const selValue = el => String(el.value);
  function selOf(el) {
    const c = el.__sel || (el.__sel = { s: 0, e: 0, d: "none" });
    const n = selValue(el).length;
    if (c.e > n) c.e = n;
    if (c.s > c.e) c.s = c.e;
    return c;
  }
  function setSelection(el, start, end, dir) {
    const c = selOf(el), n = selValue(el).length;
    if (end > n) end = n;
    if (start > end) start = end;
    dir = dir === "forward" || dir === "backward" ? dir : "none";
    const changed = c.s !== start || c.e !== end || c.d !== dir;
    c.s = start; c.e = end; c.d = dir;
    if (changed) g.setTimeout(() => el.dispatchEvent(new Event("select", { bubbles: true })), 0);
  }
  // the value set: the cursor at its end, nothing selected
  function valueSetSelection(el, old) {
    if (old === String(el.value) || !selApplies(el)) return;
    const n = String(el.value).length;
    el.__sel = { s: n, e: n, d: "none" };
  }
  function stepBy(el, n, down) {
    if (!numericType(el)) throw new g.DOMException("stepUp/stepDown: not for a " + el.type + " input", "InvalidStateError");
    const [step, base] = stepOf(el);
    if (step === null) throw new g.DOMException("stepUp/stepDown: the step is any", "InvalidStateError");
    const [min, max] = limits(el);
    if (!isNaN(min) && !isNaN(max)) {
      if (min > max) return;
      // no allowed value between them
      const first = base + Math.ceil((min - base) / step) * step;
      if (first > max) return;
    }
    let value = toNumber(el.type, el.value);
    if (isNaN(value)) value = 0;
    const before = value;
    if (offStep(value, step, base)) {
      const q = (value - base) / step;
      value = base + (down ? Math.floor(q) : Math.ceil(q)) * step;
    } else value += (down ? -n : n) * step;
    if (!isNaN(min) && value < min) value = base + Math.ceil((min - base) / step) * step;
    if (!isNaN(max) && value > max) value = base + Math.floor((max - base) / step) * step;
    if ((down && before < value) || (!down && before > value)) return;
    // rounding's noise away (a float's, at the step's precision)
    const digits = (String(step).split(".")[1] || "").length + (String(base).split(".")[1] || "").length;
    if (el.type === "number" || el.type === "range") value = +value.toFixed(Math.min(20, digits + 6));
    el.value = fromNumber(el.type, value);
  }
  const typedValue = {
    // valueAsNumber, valueAsDate: the value's number (a date's time), set
    // as the type's string
    valueAsNumber: {
      get() { return numericType(this) ? toNumber(this.type, this.value) : NaN; },
      set(n) {
        if (!numericType(this)) throw new g.DOMException("valueAsNumber: not for a " + this.type + " input", "InvalidStateError");
        n = +n;
        if (n === Infinity || n === -Infinity) throw new TypeError("valueAsNumber: not a finite number");
        this.value = isNaN(n) ? "" : fromNumber(this.type, n);
      } },
    valueAsDate: {
      get() {
        if (!["date", "month", "week", "time"].includes(this.type)) return null;
        let n = toNumber(this.type, this.value);
        if (isNaN(n)) return null;
        if (this.type === "month") n = utcDay(1970 + Math.floor(n / 12), (((n % 12) + 12) % 12) + 1, 1);
        return new Date(n);
      },
      set(d) {
        if (!["date", "month", "week", "time"].includes(this.type)) throw new g.DOMException("valueAsDate: not for a " + this.type + " input", "InvalidStateError");
        if (d !== null && !(d instanceof Date)) throw new TypeError("valueAsDate: not a Date");
        if (d === null || isNaN(d.getTime())) { this.value = ""; return; }
        let n = d.getTime();
        if (this.type === "month") { const x = new Date(n); n = (x.getUTCFullYear() - 1970) * 12 + x.getUTCMonth(); }
        this.value = fromNumber(this.type, n);
      } },
    files: { get() { if (this.type !== "file") return null; return makeFileList([]); } },
    list: { get() { const id = this.getAttribute("list"); return id ? g.document.getElementById(id) : null; } },
    indeterminate: { get() { return !!this.__indeterminate; }, set(v) { this.__indeterminate = !!v; } },
    selectionStart: { get() { return selApplies(this) ? selOf(this).s : null; },
      set(v) { selCheck(this, "selectionStart"); const c = selOf(this); v = v >>> 0; setSelection(this, v, Math.max(c.e, v), c.d); } },
    selectionEnd: { get() { return selApplies(this) ? selOf(this).e : null; },
      set(v) { selCheck(this, "selectionEnd"); const c = selOf(this); setSelection(this, c.s, v >>> 0, c.d); } },
    selectionDirection: { get() { return selApplies(this) ? selOf(this).d : null; },
      set(v) { selCheck(this, "selectionDirection"); const c = selOf(this); setSelection(this, c.s, c.e, String(v)); } },
    textLength: { get() { return String(this.value || "").length; } },
  };
  for (const C of [ifaces.HTMLInputElement, ifaces.HTMLTextAreaElement])
    for (const [k, d] of Object.entries(typedValue)) if (!(C === ifaces.HTMLTextAreaElement && ["valueAsNumber", "valueAsDate", "files", "list", "indeterminate"].includes(k)))
      Object.defineProperty(C.prototype, k, Object.assign({ configurable: true, enumerable: true }, d));
  for (const C of [ifaces.HTMLInputElement, ifaces.HTMLTextAreaElement])
    Object.assign(C.prototype, {
      // select(): all of its text (a control with none to select: nothing)
      select() {
        if (!selApplies(this)) return;
        setSelection(this, 0, selValue(this).length, "none");
      },
      setSelectionRange(start, end, direction) {
        selCheck(this, "setSelectionRange");
        setSelection(this, start >>> 0, end >>> 0, direction === undefined ? "none" : String(direction));
      },
      // the HTML Standard's setRangeText: the text replaced, the selection
      // as selectMode says (select, start, end, preserve)
      setRangeText(replacement, start, end, selectMode = "preserve") {
        selCheck(this, "setRangeText");
        if (arguments.length === 0) throw new TypeError("setRangeText: a replacement is needed");
        replacement = String(replacement);
        const c = selOf(this);
        if (arguments.length < 3) { start = c.s; end = c.e; }
        else {
          start = start >>> 0; end = end >>> 0;
          if (start > end) throw new g.DOMException("setRangeText: the start is after the end", "IndexSizeError");
        }
        const mode = String(selectMode);
        if (!["select", "start", "end", "preserve"].includes(mode)) throw new TypeError("setRangeText: no such selection mode: " + mode);
        const v = selValue(this);
        start = Math.min(start, v.length); end = Math.min(end, v.length);
        let ss = c.s, se = c.e;
        const nv = v.slice(0, start) + replacement + v.slice(end);
        const newEnd = start + replacement.length;
        D("setValue", this.__h, nv);
        if (mode === "select") { ss = start; se = newEnd; }
        else if (mode === "start") ss = se = start;
        else if (mode === "end") ss = se = newEnd;
        else {
          const delta = replacement.length - (end - start);
          if (ss > end) ss += delta; else if (ss > start) ss = start;
          if (se >= end) se += delta; else if (se > start) se = newEnd;
        }
        setSelection(this, ss, se, c.d);
      },
    });
  Object.assign(ifaces.HTMLInputElement.prototype, {
    // the HTML Standard's stepUp and stepDown
    stepUp(n = 1) { stepBy(this, n | 0, false); },
    stepDown(n = 1) { stepBy(this, n | 0, true); },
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
      // (a closing worker's channel is not eligible for messaging: dropped)
      if (g.__closing) return;
      if (this.__closed) throw new g.DOMException("BroadcastChannel: closed", "InvalidStateError");
      const json = envelope(data, []);
      for (const c of channels) if (c !== this && c.name === this.name && !c.__closed)
        g.setTimeout(() => { if (!c.__closed) c.dispatchEvent(messageEvent({ data: unwrap(json).data, origin: g.location.origin })); }, 0);
      D("postMessage", "bc:" + this.name, json, "*");
    }
    close() { this.__closed = true; channels.delete(this); }
  }
  g.BroadcastChannel = BroadcastChannel;
  g.__broadcast = function (name, json, origin) {
    for (const c of channels) if (c.name === name && !c.__closed)
      c.dispatchEvent(messageEvent({ data: unwrap(json).data, origin }));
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
    // (a legacy factory function: a constructor only, as WebIDL has it)
    if (new.target === undefined) throw new TypeError("Audio: call it with new");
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
    children: { get() { return elKidsOf(this); } },
    firstElementChild: { get() { return elKidsOf(this)[0] || null; } },
    lastElementChild: { get() { const c = elKidsOf(this); return c[c.length - 1] || null; } },
    childElementCount: { get() { return elKidsOf(this).length; } },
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
  // AbstractRange, Range (the DOM Standard's §5): a live range is
  // Ariadne's (Nodes: its boundaries move as the tree changes), this its
  // number; its boundaries asked again after a change
  class AbstractRange {
    constructor() { if (new.target === AbstractRange) throw new TypeError("Illegal constructor"); }
  }
  const needRange = (r, what) => { if (!(r instanceof Range)) throw new TypeError(what + ": not a Range"); return r; };
  class Range extends AbstractRange {
    constructor() { super(); this.__id = D("rangeNew", g.document.__h)[0]; }
    __get() {
      if (!this.__b || this.__at !== clock.n) {
        const r = D("rangeGet", this.__id);
        this.__b = [wrap(r[0], r[1], r[2]), +r[3], wrap(r[4], r[5], r[6]), +r[7]];
        this.__at = clock.n;
      }
      return this.__b;
    }
    __op(...a) { const r = D(...a); this.__b = null; return r; }
    get startContainer() { return this.__get()[0]; }
    get startOffset() { return this.__get()[1]; }
    get endContainer() { return this.__get()[2]; }
    get endOffset() { return this.__get()[3]; }
    get collapsed() { const b = this.__get(); return b[0] === b[2] && b[1] === b[3]; }
    get commonAncestorContainer() { return one(D("rangeCommon", this.__id)); }
    setStart(n, o) { needNode(n, "setStart"); this.__op("rangeSet", this.__id, "start", n.__h, String(o >>> 0)); }
    setEnd(n, o) { needNode(n, "setEnd"); this.__op("rangeSet", this.__id, "end", n.__h, String(o >>> 0)); }
    setStartBefore(n) { needNode(n, "setStartBefore"); this.__op("rangeSetRel", this.__id, "startBefore", n.__h); }
    setStartAfter(n) { needNode(n, "setStartAfter"); this.__op("rangeSetRel", this.__id, "startAfter", n.__h); }
    setEndBefore(n) { needNode(n, "setEndBefore"); this.__op("rangeSetRel", this.__id, "endBefore", n.__h); }
    setEndAfter(n) { needNode(n, "setEndAfter"); this.__op("rangeSetRel", this.__id, "endAfter", n.__h); }
    collapse(toStart = false) { this.__op("rangeCollapse", this.__id, toStart ? "1" : "0"); }
    selectNode(n) { needNode(n, "selectNode"); this.__op("rangeSelect", this.__id, n.__h); }
    selectNodeContents(n) { needNode(n, "selectNodeContents"); this.__op("rangeSelectContents", this.__id, n.__h); }
    compareBoundaryPoints(how, src) {
      how = how & 0xFFFF;
      if (how > 3) throw new g.DOMException("compareBoundaryPoints: how is not one of the four", "NotSupportedError");
      needRange(src, "compareBoundaryPoints");
      return +D("rangeCompare", this.__id, String(how), src.__id)[0];
    }
    deleteContents() { this.__op("rangeDelete", this.__id); }
    extractContents() { return one(this.__op("rangeExtract", this.__id)); }
    cloneContents() { return one(D("rangeClone", this.__id)); }
    insertNode(n) { needNode(n, "insertNode"); const sc = scriptsOf(n); this.__op("rangeInsert", this.__id, n.__h); inserted(sc); }
    surroundContents(n) { needNode(n, "surroundContents"); this.__op("rangeSurround", this.__id, n.__h); }
    cloneRange() { const r = Object.create(Range.prototype); r.__id = D("rangeCopy", this.__id)[0]; return r; }
    detach() {}
    isPointInRange(n, o) {
      needNode(n, "isPointInRange");
      if (n.getRootNode() !== this.startContainer.getRootNode()) return false;
      return +D("rangeComparePoint", this.__id, n.__h, String(o >>> 0))[0] === 0;
    }
    comparePoint(n, o) { needNode(n, "comparePoint"); return +D("rangeComparePoint", this.__id, n.__h, String(o >>> 0))[0]; }
    intersectsNode(n) { needNode(n, "intersectsNode"); return D("rangeIntersects", this.__id, n.__h)[0] === "1"; }
    toString() { return D("rangeText", this.__id)[0]; }
    getBoundingClientRect() { const c = this.startContainer.nodeType === 1 ? this.startContainer : this.startContainer.parentElement; return c ? c.getBoundingClientRect() : new DOMRect(0, 0, 0, 0); }
    getClientRects() { return makeRectList([this.getBoundingClientRect()]); }
    // DOM Parsing's: the markup parsed in the context of the range's start
    createContextualFragment(html) {
      const s = this.startContainer;
      const ctx = s.nodeType === 1 ? s : s.nodeType === 3 || s.nodeType === 8 ? s.parentElement : null;
      const doc = docOf(s);
      const el = ctx && !(ctx.localName === "html" && ctx.namespaceURI === XHTML) ? ctx : doc.createElement("body");
      const t = doc.createElement("template");
      t.innerHTML = String(html);
      const f = doc.createDocumentFragment();
      for (const n of [...t.content.childNodes]) f.appendChild(n);
      return f;
    }
  }
  for (const [k, v] of [["START_TO_START", 0], ["START_TO_END", 1], ["END_TO_END", 2], ["END_TO_START", 3]]) {
    Object.defineProperty(Range, k, { value: v, enumerable: true }); Object.defineProperty(Range.prototype, k, { value: v, enumerable: true });
  }
  class StaticRange extends AbstractRange {
    constructor(i) {
      super();
      for (const k of ["startContainer", "endContainer"]) {
        const n = i[k];
        if (!(isNodeObject(n))) throw new TypeError("StaticRange: " + k + " is not a Node");
        if (n.nodeType === 10 || n.nodeType === 2) throw new g.DOMException("StaticRange: a doctype or an attribute", "InvalidNodeTypeError");
      }
      Object.assign(this, { startContainer: i.startContainer, startOffset: i.startOffset >>> 0, endContainer: i.endContainer, endOffset: i.endOffset >>> 0 });
    }
    get collapsed() { return this.startContainer === this.endContainer && this.startOffset === this.endOffset; }
  }
  // (the caret the window draws: a collapsed selection in an editing host;
  // told after each change of the selection)
  let caretShown = "";
  // (only once an editing host was used, or designMode set: a page that
  // edits nothing pays nothing for its selection's changes)
  let editingUsed = false;
  g.__editingUsed = () => { editingUsed = true; };
  // (the caret the window draws, or a selection's highlight: a collapsed
  // selection in an editing host, or the texts a range there covers)
  const tellCaret = () => {
    if (!editingUsed) return;
    const r = selection.__ranges[0];
    const host = r && typeof g.__editingHost === "function" ? g.__editingHost(r.commonAncestorContainer) || g.__editingHost(r.startContainer) : null;
    let key = "";
    if (r && host) {
      if (r.collapsed) key = "c " + r.__id;
      else key = "s " + r.startContainer.__h + " " + r.startOffset + " " + r.endContainer.__h + " " + r.endOffset;
    }
    if (key === caretShown) return;
    caretShown = key;
    try {
      if (!key) { D("caret"); D("selection"); }
      else if (r.collapsed) { D("selection"); D("caretRange", String(r.__id)); }
      else {
        D("caret");
        const segs = [];
        const walk = n => {
          for (let c = n.firstChild; c && segs.length < 600; c = c.nextSibling) {
            if (c.nodeType === 3) {
              if (!r.intersectsNode(c)) continue;
              const a = c === r.startContainer ? r.startOffset : 0, b = c === r.endContainer ? r.endOffset : c.length;
              if (b > a) segs.push(c.__h, String(a), String(b));
            } else if (c.nodeType === 1 && r.intersectsNode(c)) walk(c);
          }
        };
        walk(r.commonAncestorContainer.nodeType === 3 ? r.commonAncestorContainer.parentNode : r.commonAncestorContainer);
        D("selection", ...segs);
      }
    } catch (e) {}
  };
  // Selection (the Selection API): one range, its anchor and focus (a
  // backward one's anchor its end), extend as the standard has it
  class Selection {
    constructor() { this.__ranges = []; this.__backward = false; }
    get rangeCount() { return this.__ranges.length; }
    get anchorNode() { const r = this.__ranges[0]; return r ? (this.__backward ? r.endContainer : r.startContainer) : null; }
    get anchorOffset() { const r = this.__ranges[0]; return r ? (this.__backward ? r.endOffset : r.startOffset) : 0; }
    get focusNode() { const r = this.__ranges[0]; return r ? (this.__backward ? r.startContainer : r.endContainer) : null; }
    get focusOffset() { const r = this.__ranges[0]; return r ? (this.__backward ? r.startOffset : r.endOffset) : 0; }
    get isCollapsed() { const r = this.__ranges[0]; return !r || r.collapsed; }
    get type() { return !this.__ranges.length ? "None" : this.isCollapsed ? "Caret" : "Range"; }
    get direction() { return !this.__ranges.length || this.isCollapsed ? "none" : this.__backward ? "backward" : "forward"; }
    getRangeAt(i) { if (!this.__ranges[i]) throw new g.DOMException("getRangeAt: no such range", "IndexSizeError"); return this.__ranges[i]; }
    addRange(r) { if (!this.__ranges.length) { this.__ranges.push(r); this.__backward = false; } tellCaret(); }
    removeRange(r) { this.__ranges = this.__ranges.filter(x => x !== r); tellCaret(); }
    removeAllRanges() { this.__ranges = []; tellCaret(); }
    empty() { this.__ranges = []; tellCaret(); }
    collapse(n, o) { if (!n) { this.__ranges = []; tellCaret(); return; } const r = new Range(); r.setStart(n, o || 0); r.collapse(true); this.__ranges = [r]; this.__backward = false; tellCaret(); }
    setPosition(n, o) { this.collapse(n, o); }
    selectAllChildren(n) { const r = new Range(); r.selectNodeContents(n); this.__ranges = [r]; this.__backward = false; tellCaret(); }
    setBaseAndExtent(a, ao, f, fo) {
      const r = new Range(); r.setStart(a, ao); r.collapse(true);
      this.__ranges = [r]; this.__backward = false; this.extend(f, fo);
    }
    collapseToStart() { const r = this.__ranges[0]; if (r) { r.collapse(true); this.__backward = false; } tellCaret(); }
    collapseToEnd() { const r = this.__ranges[0]; if (r) { r.collapse(false); this.__backward = false; } tellCaret(); }
    // (the focus moved, the anchor kept: the range from the earlier to the
    // later of the two)
    extend(n, o) {
      const r = this.__ranges[0];
      if (!r) throw new g.DOMException("extend: no selection", "InvalidStateError");
      const an = this.anchorNode, ao = this.anchorOffset;
      const nr = new Range();
      nr.setStart(an, ao); nr.collapse(true);
      let before = false;
      try { before = nr.comparePoint(n, o) < 0; } catch (e) {}
      if (before) { nr.setStart(n, o); nr.setEnd(an, ao); this.__backward = true; }
      else { nr.setEnd(n, o); this.__backward = false; }
      this.__ranges = [nr];
      tellCaret();
    }
    containsNode(n) { const r = this.__ranges[0]; return !!r && r.intersectsNode(n); }
    deleteFromDocument() { const r = this.__ranges[0]; if (r) r.deleteContents(); tellCaret(); }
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
    // (an opaque origin's: ""; set, in a sandboxed document: refused)
    domain: { configurable: true, get() { return sandboxed("origin") ? "" : g.location.hostname; },
      set(v) { if (sandboxed("document-domain")) throw new g.DOMException("document.domain: a sandboxed document", "SecurityError"); } },
    lastModified: { configurable: true, get() {
      const d = new Date(), p = n => String(n).padStart(2, "0");
      return p(d.getMonth() + 1) + "/" + p(d.getDate()) + "/" + d.getFullYear() + " " + p(d.getHours()) + ":" + p(d.getMinutes()) + ":" + p(d.getSeconds());
    } },
    dir: { configurable: true, get() { const e = this.documentElement; return e ? e.dir : ""; }, set(v) { const e = this.documentElement; if (e) e.dir = v; } },
    scrollingElement: { configurable: true, get() { return this.documentElement; } },
    fonts: { configurable: true, get() { return fonts; } },
    // (designMode on: the whole document an editing host, its body's)
    designMode: { configurable: true, get() { return this.__designMode || "off"; },
      set(v) { const m = String(v).toLowerCase(); if (m === "on" || m === "off") { this.__designMode = m; if (m === "on" && g.__editingUsed) g.__editingUsed(); } } },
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
    // (CSSOM View: the text position at a point, the layout's; else the
    // element there)
    caretPositionFromPoint(x, y) {
      const r = D("caretAt", String(Math.round(+x || 0)), String(Math.round(+y || 0)));
      if (r.length >= 4) {
        const node = one(r.slice(0, 3)), offset = +r[3];
        return { offsetNode: node, offset, getClientRect() {
          const b = D("caretRect", node.__h, String(offset));
          return b.length >= 3 ? new DOMRect(+b[0], +b[1], 0, +b[2]) : node.parentElement ? node.parentElement.getBoundingClientRect() : new DOMRect(); } };
      }
      const n = this.elementFromPoint(x, y);
      return n ? { offsetNode: n, offset: 0, getClientRect() { return n.getBoundingClientRect(); } } : null;
    },
    caretRangeFromPoint(x, y) {
      const p = this.caretPositionFromPoint(x, y);
      if (!p) return null;
      const r = this.createRange(); r.setStart(p.offsetNode, p.offset); r.collapse(true); return r;
    },
  });
  Object.assign(Document.prototype, {
    // a range at (this document, 0)
    createRange() { const r = Object.create(Range.prototype); r.__id = D("rangeNew", this.__h)[0]; return r; },
    createTreeWalker(root, what, filter) { return new TreeWalker(root, what === undefined ? 0xFFFFFFFF : what, filter); },
    createNodeIterator(root, what, filter) { return new NodeIterator(root, what === undefined ? 0xFFFFFFFF : what, filter); },
    getSelection() { return selection; },
    // document.open: (three arguments: window.open's) the document emptied,
    // a parser of the script's for what it writes; document.close: its end
    open(a, b, c) {
      // three arguments: the window's own open (not one a page put there)
      if (arguments.length >= 3) return realWindowOpen.call(g, a, b, c);
      if (D("docInfo", this.__h)[0] !== "text/html") throw new g.DOMException("open: not an HTML document", "InvalidStateError");
      if (this.__throwOnWrite) throw new g.DOMException("open: not while a custom element is constructed", "InvalidStateError");
      // (a parser running a script: nothing)
      if (D("docCanOpen", this.__h)[0] !== "1") return this;
      // its nodes' event listeners and handlers erased (its window's, if
      // its window's document), then emptied, a parser of the script's
      for (const o of objects.values()) {
        if (o === this || (o.__listeners === undefined && o.__on === undefined)) continue;
        if (typeof o.getRootNode === "function" && o.getRootNode({ composed: true }) === this) { o.__listeners = {}; o.__on = {}; }
      }
      this.__listeners = {}; this.__on = {};
      if (this.defaultView && this.defaultView.document === this) { g.__listeners = {}; g.__on = {}; }
      D("docOpen", this.__h);
      this.__readyState = "loading";
      this.dispatchEvent(new Event("readystatechange"));
      return this;
    },
    close() {
      if (D("docInfo", this.__h)[0] !== "text/html") throw new g.DOMException("close: not an HTML document", "InvalidStateError");
      if (this.__throwOnWrite) throw new g.DOMException("close: not while a custom element is constructed", "InvalidStateError");
      writtenScripts(this, D("docClose", this.__h));
    },
    execCommand() { return false; },
    queryCommandEnabled() { return false; }, queryCommandIndeterm() { return false; }, queryCommandState() { return false; },
    queryCommandSupported() { return false; }, queryCommandValue() { return ""; },
    clear() {}, captureEvents() {}, releaseEvents() {},
  });
  // Element's other members
  Object.assign(Element.prototype, {
    // (x, y), or { left, top }: the viewport's for the root, else the element's
    scroll(x, y) {
      const o = x !== null && typeof x === "object" ? x : { left: x, top: y };
      if (this === g.document.documentElement || this === g.document.body) { g.scrollTo(o); return; }
      elementScroll(this, o.left === undefined ? null : +o.left, o.top === undefined ? null : +o.top);
    },
    scrollTo(x, y) { this.scroll(x, y); },
    scrollBy(x, y) {
      const o = x !== null && typeof x === "object" ? x : { left: x, top: y };
      if (this === g.document.documentElement || this === g.document.body) { g.scrollBy(o); return; }
      elementScroll(this, this.scrollLeft + (+o.left || 0), this.scrollTop + (+o.top || 0));
    },
    checkVisibility() { return !!boxOf(this) && g.getComputedStyle(this).visibility !== "hidden"; },
    webkitMatchesSelector(s) { return this.matches(s); },
  });
  Object.defineProperties(Element.prototype, {
    slot: { configurable: true, get() { return this.getAttribute("slot") || ""; }, set(v) { this.setAttribute("slot", v); } },
    role: { configurable: true, get() { return this.getAttribute("role"); }, set(v) { if (v === null) this.removeAttribute("role"); else this.setAttribute("role", v); } },
  });
  // ---- Web Animations 1: timelines, animations, keyframe effects, their
  // timing model. The objects and their times are here; an element's
  // animations go to Ariadne (animSet) whenever one changes, and its
  // cascade gives their values at each frame, as it does CSS animations' ----
  // CSS Easing: a timing function's text to a function (null: not one)
  function easingOf(text) {
    const s = String(text).trim().toLowerCase();
    const bez = (x1, y1, x2, y2) => {
      if (!(x1 >= 0 && x1 <= 1 && x2 >= 0 && x2 <= 1) || !fin(y1, y2)) return null;
      const cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx, cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by;
      const X = t => ((ax * t + bx) * t + cx) * t, Y = t => ((ay * t + by) * t + cy) * t, dX = t => (3 * ax * t + 2 * bx) * t + cx;
      return x => {
        if (x <= 0) { const k = x1 > 0 ? y1 / x1 : (!y1 && x2 > 0 ? y2 / x2 : 0); return k * x; }
        if (x >= 1) { const k = x2 < 1 ? (y2 - 1) / (x2 - 1) : (y2 === 1 && x1 < 1 ? (y1 - 1) / (x1 - 1) : 0); return 1 + k * (x - 1); }
        let t = x;
        for (let i = 0; i < 8; i++) { const e = X(t) - x, d = dX(t); if (Math.abs(e) < 1e-7) return Y(t); if (Math.abs(d) < 1e-6) break; t -= e / d; }
        let lo = 0, hi = 1; t = x;
        for (let i = 0; i < 40; i++) { const v = X(t); if (Math.abs(v - x) < 1e-7) break; if (v < x) lo = t; else hi = t; t = (lo + hi) / 2; }
        return Y(t);
      };
    };
    const steps = (n, pos) => {
      if (!Number.isInteger(n) || n < 1 || (pos === "jump-none" && n < 2)) return null;
      return (x, before) => {
        const jumps = pos === "jump-none" ? n - 1 : pos === "jump-both" ? n + 1 : n;
        let step = Math.floor(x * n);
        if (pos === "jump-start" || pos === "start" || pos === "jump-both") step++;
        if (before && Number.isInteger(x * n) && x >= 0 && x <= 1) step--;
        if (x >= 0 && step < 0) step = 0;
        if (x <= 1 && step > jumps) step = jumps;
        return step / jumps;
      };
    };
    const named = { linear: [x => x, "linear"], ease: [bez(0.25, 0.1, 0.25, 1), "ease"], "ease-in": [bez(0.42, 0, 1, 1), "ease-in"],
      "ease-out": [bez(0, 0, 0.58, 1), "ease-out"], "ease-in-out": [bez(0.42, 0, 0.58, 1), "ease-in-out"],
      "step-start": [steps(1, "jump-start"), "steps(1, start)"], "step-end": [steps(1, "jump-end"), "steps(1)"] };
    if (named[s]) return { fn: named[s][0], text: named[s][1] };
    let m;
    const N = "\\s*([-+]?(?:\\d+(?:\\.\\d+)?|\\.\\d+)(?:e[-+]?\\d+)?)\\s*";
    if ((m = new RegExp("^cubic-bezier\\(" + N + "," + N + "," + N + "," + N + "\\)$").exec(s))) {
      const v = m.slice(1, 5).map(Number), fn = bez(...v);
      return fn ? { fn, text: "cubic-bezier(" + v.join(", ") + ")" } : null;
    }
    if ((m = /^steps\(\s*(\d+)\s*(?:,\s*(jump-start|jump-end|jump-none|jump-both|start|end)\s*)?\)$/.exec(s))) {
      const n = +m[1], pos = m[2] || "end", fn = steps(n, pos);
      return fn ? { fn, text: "steps(" + n + (pos === "end" || pos === "jump-end" ? "" : ", " + pos) + ")" } : null;
    }
    if ((m = /^linear\((.*)\)$/.exec(s))) {
      // CSS Easing 2's linear(): points, each an output and its inputs (%)
      const pts = [];
      for (const part of m[1].split(",")) {
        const t = part.trim().split(/\s+/);
        if (!t[0] || !/^[-+]?(\d+(\.\d+)?|\.\d+)$/.test(t[0]) || t.length > 3) return null;
        const ins = t.slice(1).map(x => /^[-+]?(\d+(\.\d+)?|\.\d+)%$/.test(x) ? parseFloat(x) / 100 : NaN);
        if (ins.some(Number.isNaN)) return null;
        if (!ins.length) pts.push([+t[0], null]); else for (const i of ins) pts.push([+t[0], i]);
      }
      if (pts.length < 2) return null;
      if (pts[0][1] === null) pts[0][1] = 0;
      if (pts[pts.length - 1][1] === null) pts[pts.length - 1][1] = Math.max(1, ...pts.map(p => p[1] || 0));
      for (let i = 1; i < pts.length; i++) if (pts[i][1] !== null && pts[i][1] < pts[i - 1][1]) pts[i][1] = pts[i - 1][1];
      for (let i = 1; i < pts.length; i++) if (pts[i][1] === null) {
        let j = i; while (pts[j][1] === null) j++;
        const a = pts[i - 1][1], b = pts[j][1];
        for (let k = i; k < j; k++) pts[k][1] = a + (b - a) * (k - i + 1) / (j - i + 1);
      }
      return { fn: x => {
        let i = 0;
        while (i < pts.length - 2 && x > pts[i + 1][1]) i++;
        const [o0, x0] = pts[i], [o1, x1] = pts[i + 1];
        return x1 === x0 ? o1 : o0 + (o1 - o0) * (x - x0) / (x1 - x0);
      }, text: s.replace(/\s+/g, " ") };
    }
    return null;
  }
  const easingCheck = e => {
    const r = easingOf(e);
    if (!r) throw new TypeError("not an easing: " + e);
    return r;
  };
  // an effect's timing, from options (AnimationEffect's updateTiming, KeyframeEffect's constructor)
  const timingEnums = { fill: ["none", "forwards", "backwards", "both", "auto"],
                        direction: ["normal", "reverse", "alternate", "alternate-reverse"] };
  function timingFrom(o, base) {
    const t = Object.assign({ delay: 0, endDelay: 0, fill: "auto", iterationStart: 0, iterations: 1, duration: "auto",
                              direction: "normal", easing: "linear" }, base || {});
    if (o === undefined || o === null) return t;
    if (typeof o === "number" || typeof o === "string" && !base) o = { duration: o };
    if (typeof o !== "object") throw new TypeError("not a timing dictionary");
    const out = Object.assign({}, t);
    if (o.delay !== undefined) { const v = +o.delay; if (!Number.isFinite(v)) throw new TypeError("delay: not finite"); out.delay = v; }
    if (o.endDelay !== undefined) { const v = +o.endDelay; if (!Number.isFinite(v)) throw new TypeError("endDelay: not finite"); out.endDelay = v; }
    if (o.fill !== undefined) { const v = String(o.fill); if (!timingEnums.fill.includes(v)) throw new TypeError("fill: " + v); out.fill = v; }
    if (o.iterationStart !== undefined) {
      const v = +o.iterationStart;
      if (!Number.isFinite(v)) throw new TypeError("iterationStart: not finite");
      if (v < 0) throw new TypeError("iterationStart: negative");
      out.iterationStart = v;
    }
    if (o.iterations !== undefined) {
      const v = +o.iterations;
      if (Number.isNaN(v) || v < 0) throw new TypeError("iterations: negative or NaN");
      out.iterations = v;
    }
    if (o.duration !== undefined) {
      const d = o.duration;
      if (typeof d === "string") { if (d !== "auto") throw new TypeError("duration: " + d); out.duration = "auto"; }
      else { const v = +d; if (Number.isNaN(v) || v < 0) throw new TypeError("duration: negative or NaN"); out.duration = v; }
    }
    if (o.direction !== undefined) { const v = String(o.direction); if (!timingEnums.direction.includes(v)) throw new TypeError("direction: " + v); out.direction = v; }
    if (o.easing !== undefined) out.easing = easingCheck(o.easing).text;
    return out;
  }
  // the timing model (Web Animations 1, 4.5-4.11): at local time [t]
  function computedTiming(timing, t, rate) {
    const dur = timing.duration === "auto" ? 0 : timing.duration, iters = timing.iterations;
    const ad = dur === 0 || iters === 0 ? 0 : dur * iters;
    const endTime = Math.max(0, timing.delay + ad + timing.endDelay);
    const out = { endTime, activeDuration: ad, localTime: t, progress: null, currentIteration: null, phase: "idle" };
    if (t === null || t === undefined) return out;
    const beforeB = Math.max(0, Math.min(timing.delay, endTime)), afterB = Math.max(0, Math.min(timing.delay + ad, endTime));
    const phase = t < beforeB || (rate < 0 && t === beforeB) ? "before" : t > afterB || (rate >= 0 && t === afterB) ? "after" : "active";
    out.phase = phase;
    const fill = timing.fill === "auto" ? "none" : timing.fill;
    const fb = fill === "backwards" || fill === "both", ff = fill === "forwards" || fill === "both";
    let at = null;
    if (phase === "before") { if (fb) at = Math.max(t - timing.delay, 0); }
    else if (phase === "active") at = t - timing.delay;
    else if (ff) at = Math.max(Math.min(t - timing.delay, ad), 0);
    if (at === null) return out;
    let overall = dur === 0 ? (phase === "before" ? 0 : iters) : at / dur;
    overall += timing.iterationStart;
    let simple = overall === Infinity ? timing.iterationStart % 1 : overall % 1;
    if (simple === 0 && phase !== "before" && at === ad && iters !== 0 && overall !== 0) simple = 1;
    let iter = phase === "after" && iters === Infinity ? Infinity : simple === 1 ? Math.floor(overall) - 1 : Math.floor(overall);
    const odd = iter !== Infinity && iter % 2 === 1;
    const dir = timing.direction;
    const forwards = dir === "normal" || (dir === "alternate" && !odd) || (dir === "alternate-reverse" && odd);
    const directed = forwards ? simple : 1 - simple;
    const before = (phase === "before" && forwards) || (phase === "after" && !forwards);
    out.progress = easingOf(timing.easing).fn(directed, before);
    out.currentIteration = iter;
    return out;
  }
  // ---- keyframes: as the scripts give them (a list, or by property) ----
  let cssNames = null;
  const cssProperty = k => {
    if (k.startsWith("--")) return k;
    if (!cssNames) {
      cssNames = new Map();
      const r = D("cssProperties");
      for (let i = 0; i < r.length; i += 2) cssNames.set(r[i].replace(/-([a-z])/g, (_, c) => c.toUpperCase()), r[i]);
    }
    if (k === "cssFloat") return "float";
    if (k === "cssOffset") return "offset";
    if (k === "float" || k === "offset" || /[A-Z]/.test(k) === false && k.includes("-")) return null;
    return cssNames.get(k) || null;
  };
  const keyframeValue = v => Array.isArray(v) ? v.map(String).join(",") : String(v);
  function processKeyframes(kf) {
    if (kf === null || kf === undefined) return [];
    if (typeof kf !== "object") throw new TypeError("keyframes: not an object");
    const frames = [];
    const readFrame = (o, lists) => {
      const f = { offset: null, easing: "linear", composite: "auto", props: new Map() };
      // (the properties in order of their names, as the IDL's dictionary reads them)
      for (const k of Object.keys(o).sort()) {
        if (k === "offset" || k === "easing" || k === "composite") continue;
        const p = cssProperty(k);
        if (!p) continue;
        f.props.set(k, lists ? o[k] : keyframeValue(o[k]));
      }
      if (o.offset !== undefined && !lists) f.offset = o.offset === null ? null : +o.offset;
      if (o.easing !== undefined && !lists) f.easing = String(o.easing);
      if (o.composite !== undefined && !lists) {
        const c = String(o.composite);
        if (!["replace", "add", "accumulate", "auto"].includes(c)) throw new TypeError("composite: " + c);
        f.composite = c;
      }
      return f;
    };
    if (typeof kf[Symbol.iterator] === "function") {
      let last = -Infinity;
      for (const o of kf) {
        if (o === null || o === undefined) { frames.push({ offset: null, easing: "linear", composite: "auto", props: new Map() }); continue; }
        if (typeof o !== "object") throw new TypeError("a keyframe: not an object");
        const f = readFrame(o, false);
        if (f.offset !== null) {
          if (Number.isNaN(f.offset) || !Number.isFinite(f.offset)) throw new TypeError("a keyframe's offset: not finite");
          if (f.offset < 0 || f.offset > 1) throw new TypeError("a keyframe's offset: out of 0 to 1");
          if (f.offset < last) throw new TypeError("keyframes' offsets: not in order");
          last = f.offset;
        }
        frames.push(f);
      }
    } else {
      // by property: each property's values spread evenly, merged by offset
      const byOffset = new Map();
      const offs = kf.offset === undefined ? [] : Array.isArray(kf.offset) ? kf.offset : [kf.offset];
      const eases = kf.easing === undefined ? [] : Array.isArray(kf.easing) ? kf.easing : [kf.easing];
      const comps = kf.composite === undefined ? [] : Array.isArray(kf.composite) ? kf.composite : [kf.composite];
      for (const k of Object.keys(kf).sort()) {
        if (k === "offset" || k === "easing" || k === "composite") continue;
        if (!cssProperty(k)) continue;
        const vals = (Array.isArray(kf[k]) ? kf[k] : [kf[k]]).map(keyframeValue);
        vals.forEach((v, i) => {
          const off = vals.length === 1 ? 1 : i / (vals.length - 1);
          if (!byOffset.has(off)) byOffset.set(off, { offset: null, computed: off, easing: "linear", composite: "auto", props: new Map() });
          byOffset.get(off).props.set(k, v);
        });
      }
      const list = [...byOffset.values()].sort((a, b) => a.computed - b.computed);
      list.forEach((f, i) => {
        if (i < offs.length && offs[i] !== null) {
          const o = +offs[i];
          if (!Number.isFinite(o) || o < 0 || o > 1) throw new TypeError("an offset out of 0 to 1");
          f.offset = o;
        }
        if (eases.length) f.easing = String(eases[i % eases.length]);
        if (i < comps.length && comps[i] !== null) f.composite = String(comps[i]);
      });
      for (const e of eases) easingCheck(e);
      frames.push(...list);
      if (offs.length > list.length) for (let i = list.length; i < offs.length; i++) {
        const o = offs[i];
        if (o !== null && !(+o >= 0 && +o <= 1)) throw new TypeError("an offset out of 0 to 1");
        frames.push({ offset: o === null ? null : +o, easing: "linear", composite: "auto", props: new Map() });
      }
    }
    for (const f of frames) f.easing = easingCheck(f.easing).text;
    // the computed offsets: the given, and those between spread evenly
    const n = frames.length;
    frames.forEach(f => { f.computed = f.offset; });
    if (n === 1 && frames[0].computed === null) frames[0].computed = 1;
    else if (n > 1) {
      if (frames[0].computed === null) frames[0].computed = 0;
      if (frames[n - 1].computed === null) frames[n - 1].computed = 1;
      for (let i = 1; i < n; i++) if (frames[i].computed === null) {
        let j = i; while (frames[j].computed === null) j++;
        const a = frames[i - 1].computed, b = frames[j].computed;
        for (let k = i; k < j; k++) frames[k].computed = a + (b - a) * (k - i + 1) / (j - i + 1);
      }
    }
    return frames;
  }
  // ---- the objects ----
  const AnimationEffect = opaqueInterface("AnimationEffect");
  const AnimationTimeline = opaqueInterface("AnimationTimeline");
  const allAnimations = [];   // the global animation list (their composite order)
  let frameTime = null, frameStable = false, frameHeld = 0;
  // the document timeline's time: the frame's, kept through a task
  const timelineNow = () => {
    if (!frameStable && !frameHeld) {
      frameTime = g.performance.now();
      frameStable = true;
      // (through the task and its microtasks: until the next task)
      g.setTimeout(() => { frameStable = false; }, 0);
    }
    return frameTime;
  };
  class DocumentTimeline {
    constructor(options) {
      const o = options || {};
      Object.defineProperty(this, "__origin", { value: o.originTime === undefined ? 0 : +o.originTime, configurable: true });
    }
    get currentTime() { return timelineNow() - this.__origin; }
    get duration() { return null; }
  }
  Object.setPrototypeOf(DocumentTimeline.prototype, AnimationTimeline.prototype);
  g.DocumentTimeline = DocumentTimeline;
  const docTimeline = new DocumentTimeline();
  Object.defineProperty(Document.prototype, "timeline", { configurable: true, enumerable: true,
    get() { return this === g.document ? docTimeline : (this.__timeline || (this.__timeline = new DocumentTimeline())); } });
  const timelineTime = tl => tl ? tl.currentTime : null;
  // (the epoch's time of performance.now()'s zero: from Date.now(), which
  // an older jsd's timeOrigin, a monotonic reading, is not)
  const perfEpoch = Date.now() - g.performance.now();
  const timelineEpoch = tl => perfEpoch + (tl && tl.__origin || 0);
  class KeyframeEffect {
    constructor(target, keyframes, options) {
      if (target instanceof KeyframeEffect) {
        const s = target;
        Object.defineProperties(this, { __target: { value: s.__target, writable: true }, __pseudo: { value: s.__pseudo, writable: true },
          __frames: { value: s.__frames, writable: true }, __timing: { value: Object.assign({}, s.__timing), writable: true },
          __composite: { value: s.__composite, writable: true }, __anim: { value: null, writable: true } });
        return;
      }
      if (arguments.length < 2) throw new TypeError("KeyframeEffect: 2 arguments needed");
      if (target !== null && !isElementObject(target)) throw new TypeError("KeyframeEffect: not an element");
      const timing = timingFrom(typeof options === "number" ? { duration: options } : options);
      const comp = options && typeof options === "object" && options.composite !== undefined ? String(options.composite) : "replace";
      if (!["replace", "add", "accumulate"].includes(comp)) throw new TypeError("composite: " + comp);
      let pseudo = options && typeof options === "object" && options.pseudoElement !== undefined ? options.pseudoElement : null;
      if (pseudo !== null && !/^::?(before|after|marker|first-line|first-letter|placeholder|selection|backdrop)$/.test(String(pseudo)))
        throw new g.DOMException("pseudoElement: " + pseudo, "SyntaxError");
      if (pseudo !== null) pseudo = String(pseudo).replace(/^:(?!:)/, "::");
      Object.defineProperties(this, { __target: { value: target, writable: true }, __pseudo: { value: pseudo, writable: true },
        __frames: { value: processKeyframes(keyframes), writable: true }, __timing: { value: timing, writable: true },
        __composite: { value: comp, writable: true }, __anim: { value: null, writable: true } });
    }
    get target() { return this.__target; }
    set target(t) {
      if (t !== null && !isElementObject(t)) throw new TypeError("target: not an element");
      const old = this.__target;
      this.__target = t;
      if (old) animSync(old);
      if (t) animSync(t);
    }
    get pseudoElement() { return this.__pseudo; }
    set pseudoElement(p) {
      if (p !== null && !/^::?(before|after|marker|first-line|first-letter|placeholder|selection|backdrop)$/.test(String(p)))
        throw new g.DOMException("pseudoElement: " + p, "SyntaxError");
      this.__pseudo = p === null ? null : String(p).replace(/^:(?!:)/, "::");
    }
    get composite() { return this.__composite; }
    set composite(c) { c = String(c); if (["replace", "add", "accumulate"].includes(c)) this.__composite = c; }
    get iterationComposite() { return "replace"; }
    set iterationComposite(v) {}
    getKeyframes() {
      return this.__frames.map(f => {
        const o = { offset: f.offset, computedOffset: f.computed, easing: f.easing, composite: f.composite };
        for (const [k, v] of f.props) o[k] = v;
        return o;
      });
    }
    setKeyframes(kf) {
      this.__frames = processKeyframes(kf);
      Object.defineProperty(this, "__scriptFrames", { value: true, configurable: true });
      if (this.__target) animSync(this.__target);
    }
    getTiming() { return Object.assign({}, this.__timing); }
    getComputedTiming() {
      const a = this.__anim, t = this.__timing;
      const ct = computedTiming(t, a ? a.currentTime : null, a ? a.playbackRate : 1);
      return { startTime: 0, delay: t.delay, endDelay: t.endDelay, fill: t.fill === "auto" ? "none" : t.fill, iterationStart: t.iterationStart,
               iterations: t.iterations, duration: t.duration === "auto" ? 0 : t.duration, direction: t.direction, easing: t.easing,
               endTime: ct.endTime, activeDuration: ct.activeDuration, localTime: ct.localTime === undefined ? null : ct.localTime,
               progress: ct.progress, currentIteration: ct.currentIteration };
    }
    updateTiming(o) {
      this.__timing = timingFrom(o === undefined ? {} : o, this.__timing);
      if (this.__anim) this.__anim.__changed(false);
      else if (this.__target) animSync(this.__target);
    }
  }
  Object.setPrototypeOf(KeyframeEffect.prototype, AnimationEffect.prototype);
  g.KeyframeEffect = KeyframeEffect;
  class AnimationPlaybackEvent extends Event {
    constructor(type, init) {
      super(type, init);
      const i = init || {};
      Object.defineProperties(this, { __ct: { value: i.currentTime === undefined ? null : i.currentTime },
                                      __tt: { value: i.timelineTime === undefined ? null : i.timelineTime } });
    }
    get currentTime() { return this.__ct; }
    get timelineTime() { return this.__tt; }
  }
  g.AnimationPlaybackEvent = AnimationPlaybackEvent;
  // a promise with its settling functions; a rejection not left unhandled
  const deferred = () => {
    let res, rej;
    const p = new Promise((a, b) => { res = a; rej = b; });
    p.catch(() => {});
    return { p, res, rej, done: false };
  };
  let animSeq = 0, ticking = false;
  // each frame (the HTML Standard's "update animations and send events"):
  // pending tasks done, finished states, events
  const animFrame = () => {
    ticking = false;
    frameStable = false;
    timelineNow();
    let more = false;
    for (const a of allAnimations.slice()) {
      if (a.__pendingPlay || a.__pendingPause) a.__commitPending();
      a.__updateFinished(false, false);
      if (a.__needsTick()) more = true;
    }
    if (more) scheduleAnimFrame();
  };
  const scheduleAnimFrame = () => { if (!ticking) { ticking = true; g.setTimeout(animFrame, 16); } };
  class Animation extends EventTarget {
    constructor(effect = null, timeline) {
      super();
      if (effect !== null && !(effect instanceof AnimationEffect)) throw new TypeError("Animation: not an effect");
      Object.defineProperties(this, {
        __effect: { value: null, writable: true }, __timeline: { value: arguments.length < 2 ? docTimeline : timeline, writable: true },
        __start: { value: null, writable: true }, __hold: { value: null, writable: true }, __rate: { value: 1, writable: true },
        __pendingRate: { value: null, writable: true }, __pendingPlay: { value: false, writable: true }, __pendingPause: { value: false, writable: true },
        __ready: { value: deferred(), writable: true }, __finished: { value: deferred(), writable: true },
        __prevTime: { value: null, writable: true }, __finishQueued: { value: false, writable: true },
        __seq: { value: ++animSeq }, __id: { value: "", writable: true }, __replace: { value: "active", writable: true }
      });
      this.__ready.done = true; this.__ready.res(this);
      this.onfinish = null; this.oncancel = null; this.onremove = null;
      allAnimations.push(this);
      if (effect) this.effect = effect;
    }
    get id() { return this.__id; } set id(v) { this.__id = String(v); }
    get effect() { return this.__effect; }
    set effect(e) {
      if (e === this.__effect) return;
      if (e !== null && !(e instanceof AnimationEffect)) throw new TypeError("effect: not an effect");
      const old = this.__effect;
      if (old) { old.__anim = null; if (old.__target) g.queueMicrotask(() => animSync(old.__target)); }
      if (e && e.__anim) e.__anim.effect = null;
      this.__effect = e;
      if (e) e.__anim = this;
      this.__changed(false);
    }
    get timeline() { return this.__timeline; }
    set timeline(t) {
      if (t === this.__timeline) return;
      const prev = this.currentTime;
      this.__timeline = t;
      if (this.__start !== null) this.__hold = null;
      if (prev !== null) this.__setCurrent(prev);
      this.__changed(false);
    }
    get replaceState() { return this.__replace; }
    persist() { this.__replace = "persisted"; }
    get playbackRate() { return this.__rate; }
    set playbackRate(r) {
      r = +r;
      this.__pendingRate = null;
      const prev = this.currentTime;
      this.__rate = r;
      if (prev !== null) this.__setCurrent(prev);
      this.__changed(true);
    }
    get __effRate() { return this.__pendingRate !== null ? this.__pendingRate : this.__rate; }
    get startTime() { return this.__start; }
    set startTime(v) {
      const tt = timelineTime(this.__timeline);
      v = v === null ? null : +v;
      if (tt === null && v !== null) this.__hold = null;
      const prev = this.currentTime;
      this.__applyPendingRate();
      this.__start = v;
      if (v !== null) { if (this.__rate !== 0) this.__hold = null; }
      else this.__hold = prev;
      if (this.__pendingPlay || this.__pendingPause) {
        this.__pendingPlay = this.__pendingPause = false;
        this.__resolveReady();
      }
      this.__updateFinished(true, false);
      this.__changed(false);
    }
    get currentTime() {
      if (this.__hold !== null) return this.__hold;
      const tt = timelineTime(this.__timeline);
      if (tt === null || this.__start === null) return null;
      return (tt - this.__start) * this.__rate;
    }
    set currentTime(v) {
      if (v === null) { if (this.currentTime !== null) throw new TypeError("currentTime: null"); return; }
      v = +v;
      this.__setCurrent(v);
      if (this.__pendingPause) {
        this.__hold = v; this.__applyPendingRate(); this.__start = null;
        this.__pendingPause = false; this.__resolveReady();
      }
      this.__updateFinished(true, false);
      this.__changed(false);
    }
    // (silently: Web Animations' "silently set the current time")
    __setCurrent(v) {
      const tt = timelineTime(this.__timeline);
      if (this.__hold !== null || this.__start === null || tt === null || this.__rate === 0) this.__hold = v;
      else this.__start = tt - v / this.__rate;
      if (tt === null) this.__start = null;
      this.__prevTime = null;
    }
    get __endTime() { return this.__effect ? computedTiming(this.__effect.__timing, 0, 1).endTime : 0; }
    get pending() { return this.__pendingPlay || this.__pendingPause; }
    get playState() {
      const ct = this.currentTime;
      if (ct === null && this.__start === null && !this.pending) return "idle";
      if (this.__pendingPause || (this.__start === null && !this.__pendingPlay)) return "paused";
      const r = this.__effRate;
      if (ct !== null && ((r > 0 && ct >= this.__endTime) || (r < 0 && ct <= 0))) return "finished";
      return "running";
    }
    get ready() { return this.__ready.p; }
    get finished() { return this.__finished.p; }
    __resolveReady() { if (!this.__ready.done) { this.__ready.done = true; this.__ready.res(this); } }
    __newReady() { if (this.__ready.done) this.__ready = deferred(); }
    __applyPendingRate() { if (this.__pendingRate !== null) { this.__rate = this.__pendingRate; this.__pendingRate = null; } }
    __needsTick() { return this.pending || (this.playState === "running") || this.__finishQueued; }
    // the pending tasks, done at a frame (their ready time: the timeline's now)
    __commitPending() {
      const tt = timelineTime(this.__timeline);
      if (tt === null) return;
      if (this.__pendingPlay) {
        if (this.__hold !== null) {
          this.__applyPendingRate();
          this.__start = this.__rate === 0 ? tt : tt - this.__hold / this.__rate;
          if (this.__rate !== 0) this.__hold = null;
        } else if (this.__start !== null && this.__pendingRate !== null) {
          const ct = (tt - this.__start) * this.__rate;
          this.__applyPendingRate();
          this.__start = this.__rate === 0 ? tt : tt - ct / this.__rate;
        }
        this.__pendingPlay = false;
      } else if (this.__pendingPause) {
        if (this.__start !== null && this.__hold === null) this.__hold = (tt - this.__start) * this.__rate;
        this.__applyPendingRate();
        this.__start = null;
        this.__pendingPause = false;
      }
      this.__resolveReady();
      this.__updateFinished(false, false);
      this.__changed(false);
    }
    play() { this.__play(true); }
    __play(autoRewind) {
      const abortedPause = this.__pendingPause;
      let hasPending = false;
      const r = this.__effRate, ct = this.currentTime, end = this.__endTime;
      let seek = null;
      if (r > 0 && autoRewind && (ct === null || ct < 0 || ct >= end)) seek = 0;
      else if (r < 0 && autoRewind && (ct === null || ct <= 0 || ct > end)) {
        if (end === Infinity) throw new g.DOMException("play: an infinite animation in reverse", "InvalidStateError");
        seek = end;
      } else if (r === 0 && ct === null) seek = 0;
      if (seek !== null) { this.__start = null; this.__hold = seek; }
      if (this.__hold !== null) this.__start = null;
      if (this.__pendingPlay || this.__pendingPause) { this.__pendingPause = false; hasPending = true; }
      if (this.__hold === null && seek === null && !abortedPause && this.__pendingRate === null) { this.__changed(false); return; }
      if (!hasPending) this.__newReady();
      this.__pendingPlay = true;
      this.__updateFinished(false, false);
      this.__changed(false);
    }
    pause() {
      if (this.__pendingPause) return;
      if (this.playState === "paused" && !this.__pendingPlay) return;
      let seek = null;
      if (this.currentTime === null) {
        if (this.__rate >= 0) seek = 0;
        else { if (this.__endTime === Infinity) throw new g.DOMException("pause: an infinite animation in reverse", "InvalidStateError"); seek = this.__endTime; }
      }
      if (seek !== null) { this.__start = null; this.__hold = seek; }
      let hasPending = false;
      if (this.__pendingPlay) { this.__pendingPlay = false; hasPending = true; }
      if (!hasPending) this.__newReady();
      this.__pendingPause = true;
      this.__updateFinished(false, false);
      this.__changed(false);
    }
    finish() {
      const r = this.__effRate, end = this.__endTime;
      if (r === 0 || (r > 0 && end === Infinity)) throw new g.DOMException("finish: no end to go to", "InvalidStateError");
      this.__applyPendingRate();
      const limit = this.__rate > 0 ? end : 0;
      this.__setCurrent(limit);
      const tt = timelineTime(this.__timeline);
      if (this.__start === null && tt !== null) { this.__start = tt - limit / this.__rate; this.__hold = null; }
      if (this.__pendingPause && this.__start !== null) { this.__hold = null; this.__pendingPause = false; this.__resolveReady(); }
      if (this.__pendingPlay && this.__start !== null) { this.__pendingPlay = false; this.__resolveReady(); }
      this.__updateFinished(true, true);
      this.__changed(false);
    }
    cancel() {
      if (this.playState !== "idle") {
        if (this.pending) {
          this.__pendingPlay = this.__pendingPause = false;
          if (!this.__ready.done) { this.__ready.done = true; this.__ready.rej(new g.DOMException("The animation was cancelled", "AbortError")); }
        }
        this.__ready = deferred(); this.__ready.done = true; this.__ready.res(this);
        if (!this.__finished.done) { this.__finished.done = true; this.__finished.rej(new g.DOMException("The animation was cancelled", "AbortError")); }
        this.__finished = deferred();
        const tt = timelineTime(this.__timeline);
        g.setTimeout(() => this.dispatchEvent(new AnimationPlaybackEvent("cancel", { currentTime: null, timelineTime: tt })), 0);
      }
      this.__hold = null; this.__start = null;
      this.__changed(false);
    }
    updatePlaybackRate(r) {
      this.__pendingRate = +r;
      const st = this.playState;
      if (this.pending) { this.__changed(false); return; }
      if (st === "idle" || st === "paused") this.__applyPendingRate();
      else if (st === "finished") {
        const tt = timelineTime(this.__timeline);
        const ct = this.currentTime;
        this.__applyPendingRate();
        if (this.__rate === 0) this.__hold = ct;
        else if (tt !== null && ct !== null) { this.__start = tt - ct / this.__rate; }
        this.__updateFinished(false, false);
      } else this.__play(false);
      this.__changed(false);
    }
    reverse() {
      if (timelineTime(this.__timeline) === null) throw new g.DOMException("reverse: no active timeline", "InvalidStateError");
      const orig = this.__pendingRate;
      this.__pendingRate = -this.__effRate;
      try { this.__play(true); } catch (e) { this.__pendingRate = orig; throw e; }
    }
    commitStyles() {
      const el = this.__effect && this.__effect.__target;
      if (!el) return;
      if (!el.isConnected) throw new g.DOMException("commitStyles: the target is not rendered", "InvalidStateError");
      const cs = g.getComputedStyle(el), props = new Set();
      for (const f of this.__effect.__frames) for (const k of f.props.keys()) props.add(cssProperty(k));
      for (const p of props) if (p) el.style.setProperty(p, cs.getPropertyValue(p));
    }
    // Web Animations' "update an animation's finished state"
    __updateFinished(didSeek, sync) {
      const unconstrained = this.currentTime;
      const r = this.__rate, end = this.__endTime;
      if (unconstrained !== null && this.__start !== null && !this.__pendingPlay) {
        if (r > 0 && unconstrained >= end) this.__hold = didSeek ? unconstrained : Math.max(this.__prevTime === null ? end : this.__prevTime, end);
        else if (r < 0 && unconstrained <= 0) this.__hold = didSeek ? unconstrained : Math.min(this.__prevTime === null ? 0 : this.__prevTime, 0);
        else if (r !== 0) {
          const tt = timelineTime(this.__timeline);
          if (didSeek && this.__hold !== null && tt !== null) { this.__start = tt - this.__hold / r; }
          this.__hold = null;
        }
      }
      this.__prevTime = this.currentTime;
      const finished = this.playState === "finished";
      if (finished && !this.__finished.done) {
        const done = () => {
          if (this.playState !== "finished" || this.__finished.done) { this.__finishQueued = false; return; }
          this.__finished.done = true; this.__finished.res(this);
          this.__finishQueued = false;
          const tt = timelineTime(this.__timeline);
          g.setTimeout(() => this.dispatchEvent(new AnimationPlaybackEvent("finish", { currentTime: this.currentTime, timelineTime: tt })), 0);
        };
        if (sync) done();
        else if (!this.__finishQueued) { this.__finishQueued = true; g.queueMicrotask(done); }
      }
      if (!finished && this.__finished.done) this.__finished = deferred();
    }
    // its state changed: its target's animations to Ariadne, frames ticking
    __changed(rateOnly) {
      const t = this.__effect && this.__effect.__target;
      if (t) animSync(t);
      if (this.__needsTick()) scheduleAnimFrame();
    }
  }
  for (const k of ["finish", "cancel", "remove"]) {
    const key = "on" + k;
    Object.defineProperty(Animation.prototype, key, { configurable: true, enumerable: true,
      get() { return this["__" + key] || null; },
      // (dispatchEvent calls it, as every on... handler)
      set(f) { Object.defineProperty(this, "__" + key, { value: typeof f === "function" ? f : null, writable: true, configurable: true }); } });
  }
  g.Animation = Animation;
  // an animation that counts for getAnimations (relevant: current or in effect)
  const relevant = a => {
    if (!a.__effect || a.playState === "idle") return false;
    const ct = computedTiming(a.__effect.__timing, a.currentTime, a.__effRate);
    if (ct.progress !== null) return true;
    if (ct.phase === "before" && a.__effRate >= 0 || ct.phase === "after" && a.__effRate < 0) return true;
    return ct.phase === "active";
  };
  // an element's animations to Ariadne (its cascade's): those in effect,
  // in their composite order
  // (at once: a getComputedStyle that follows sees it)
  function animSync(el) {
    if (!el || !el.__h) return;
    animSyncNow(el);
  }
  function animSyncNow(el) {
    const out = [];
    for (const a of allAnimations) {
      const e = a.__effect;
      if (!e || e.__target !== el || e.__pseudo !== null || a.playState === "idle") continue;
      const t = e.__timing;
      const ct = a.currentTime;
      const running = a.__start !== null && a.__hold === null && !a.pending && timelineTime(a.__timeline) !== null;
      out.push(String(t.delay), String(t.endDelay), t.fill === "auto" ? "none" : t.fill, String(t.iterationStart),
               t.iterations === Infinity ? "inf" : String(t.iterations), String(t.duration === "auto" ? 0 : t.duration),
               t.direction, t.easing, running ? String(timelineEpoch(a.__timeline) + a.__start) : "", String(a.__rate),
               running ? "" : String(ct === null ? 0 : ct), String(e.__frames.length));
      for (const f of e.__frames) {
        out.push(String(f.computed), f.easing, String(f.props.size));
        for (const [k, v] of f.props) out.push(cssProperty(k), v);
      }
    }
    try { D("animSet", el.__h, ...out); } catch (e) {}
  }
  Element.prototype.animate = function (keyframes, options) {
    const effect = new KeyframeEffect(this, keyframes, options);
    const a = new Animation(effect, options && typeof options === "object" && options.timeline !== undefined ? options.timeline : docTimeline);
    if (options && typeof options === "object" && options.id !== undefined) a.id = options.id;
    a.play();
    return a;
  };
  const animationsOf = (root, subtree) => allAnimations.filter(a => {
    const t = a.__effect && a.__effect.__target;
    if (!t || !relevant(a)) return false;
    return subtree ? root === t || root.contains(t) : root === t;
  });
  Element.prototype.getAnimations = function (options) { return animationsOf(this, !!(options && options.subtree)); };
  Document.prototype.getAnimations = function () { return animationsOf(this, true).filter(a => a.__effect.__target.isConnected); };
  if (g.ShadowRoot) g.ShadowRoot.prototype.getAnimations = function () { return animationsOf(this, true); };
  // the HTML Standard's animation frames: a frame's callbacks together,
  // after the animations' update, each given the frame's time (the
  // document timeline's)
  const rafs = [];
  let rafTimer = 0, rafSeq = 0;
  g.requestAnimationFrame = f => {
    if (typeof f !== "function") throw new TypeError("requestAnimationFrame: not a function");
    const id = ++rafSeq;
    rafs.push({ id, f });
    if (!rafTimer) rafTimer = g.setTimeout(runFrame, 16);
    return id;
  };
  g.cancelAnimationFrame = id => { const i = rafs.findIndex(r => r.id === id); if (i >= 0) rafs.splice(i, 1); };
  // a frame wanted without a callback (the fullscreen steps, a resize)
  g.__wantFrame = () => { if (!rafTimer) rafTimer = g.setTimeout(runFrame, 16); };
  // the viewport resized (the window's): the resize steps, at the next frame
  let resizePending = false;
  g.__resized = () => { resizePending = true; g.__wantFrame(); };
  function runFrame() {
    rafTimer = 0;
    frameStable = false;
    // (the rendering's update: autofocus candidates flushed before the
    // animations and the frame's callbacks)
    if (g.__flushAutofocus) g.__flushAutofocus();
    animFrame();
    // (the fullscreen requests' and exits' steps, their promises settled;
    // with events to fire, the rest in a task of its own, after those
    // promises' reactions: the resize steps, the fullscreen steps' events,
    // then the callbacks, which their handlers may add to)
    const events = g.__fsJobs ? g.__fsJobs() : false;
    if (events || resizePending) g.setTimeout(frameRest, 0); else frameRest();
  }
  function frameRest() {
    if (resizePending) { resizePending = false; const ev = new Event("resize"); ev.__byUser = true; g.dispatchEvent(ev); }
    if (g.__fsEvents) g.__fsEvents();
    const t = timelineNow(), list = rafs.splice(0);
    frameHeld++;
    try {
      for (const r of list) {
        try { r.f(t); }
        catch (e) { if (typeof g.reportError === "function") g.reportError(e); else console.error(String(e)); }
      }
    } finally { frameHeld--; }
  }
  // ---- CSS Animations 2, CSS Transitions 2: their Web Animations objects
  // (CSSAnimation, CSSTransition), the cascade's animations as Ariadne
  // keeps them; a script's play, pause, seek and cancel held there ----
  const cssObjs = new Map();
  const nowEpoch = () => perfEpoch + timelineNow();
  function cssEntries(el) {
    const r = D("cssAnims", el.__h), out = [];
    for (let i = 0; i < r.length;) {
      if (r[i] === "T") { out.push({ kind: "T", prop: r[i + 1], start: +r[i + 2], dur: +r[i + 3] }); i += 4; }
      else {
        const e = { kind: "A", name: r[i + 1], idx: +r[i + 2], start: +r[i + 3], paused: r[i + 4] === "" ? null : +r[i + 4],
                    dur: +r[i + 5], delay: +r[i + 6], iters: r[i + 7] === "inf" ? Infinity : +r[i + 7], dir: r[i + 8],
                    fill: r[i + 9], timing: r[i + 10], cancelled: r[i + 11] === "1", frames: [] };
        const nf = +r[i + 12];
        i += 13;
        for (let k = 0; k < nf; k++) {
          const off = +r[i], nd = +r[i + 1], props = new Map();
          let easing = "ease";
          for (let j = 0; j < nd; j++) {
            const p = r[i + 2 + 2 * j], v = r[i + 3 + 2 * j];
            if (p === "animation-timing-function") { const ez = easingOf(v); if (ez) easing = ez.text; }
            else if (!p.startsWith("animation")) props.set(p.startsWith("--") ? p : p === "float" ? "cssFloat" : p.replace(/-([a-z])/g, (_, c) => c.toUpperCase()), v);
          }
          e.frames.push({ offset: off, computed: off, easing, composite: "auto", props });
          i += 2 + 2 * nd;
        }
        out.push(e);
      }
    }
    return out;
  }
  let cssMaking = false;
  class CSSAnimationBase extends Animation {
    constructor() {
      if (!cssMaking) throw new TypeError("Illegal constructor");
      super(null, docTimeline);
      const i = allAnimations.indexOf(this);
      if (i >= 0) allAnimations.splice(i, 1);
    }
    __entry() {
      const e = cssEntries(this.__el).find(x => this.__kind === "T" ? x.kind === "T" && x.prop === this.__prop
                                                : x.kind === "A" && x.name === this.__name && x.idx === this.__idx);
      return e && !e.cancelled ? e : null;
    }
    __timingOf(e) {
      return e.kind === "T"
        ? { delay: 0, endDelay: 0, fill: "backwards", iterationStart: 0, iterations: 1, duration: e.dur, direction: "normal", easing: "linear" }
        : { delay: e.delay, endDelay: 0, fill: e.fill, iterationStart: 0, iterations: e.iters, duration: e.dur, direction: e.dir,
            easing: (easingOf(e.timing) || easingOf("ease")).text };
    }
    get effect() {
      const e = this.__entry();
      if (!this.__fx) {
        this.__fx = new KeyframeEffect(this.__el, null, {});
        this.__fx.__anim = this;
      }
      if (e) { this.__fx.__timing = this.__timingOf(e); if (e.frames && !this.__fx.__scriptFrames) this.__fx.__frames = e.frames; }
      return this.__fx;
    }
    set effect(v) {}
    get startTime() { const e = this.__entry(); return !e || e.paused !== null ? null : e.start - perfEpoch; }
    set startTime(v) {
      const e = this.__entry();
      if (!e || v === null) return;
      D("cssAnimCtl", this.__el.__h, this.__name || "", String(this.__idx || 0), "seek", String(perfEpoch + +v));
      if (e.paused !== null) D("cssAnimCtl", this.__el.__h, this.__name || "", String(this.__idx || 0), "play", "");
    }
    get currentTime() { const e = this.__entry(); return e ? (e.paused !== null ? e.paused : nowEpoch()) - e.start : null; }
    set currentTime(v) {
      if (v === null) throw new TypeError("currentTime: null");
      const e = this.__entry();
      if (!e) return;
      if (this.__kind === "T") D("cssAnimCtl", this.__el.__h, this.__prop, "-1", "seek", String(nowEpoch() - +v));
      else D("cssAnimCtl", this.__el.__h, this.__name, String(this.__idx), "seek", String((e.paused !== null ? e.paused : nowEpoch()) - +v));
    }
    get playbackRate() { return 1; }
    set playbackRate(v) {}
    get pending() { return false; }
    get playState() {
      const e = this.__entry();
      if (!e) return "idle";
      if (e.paused !== null) return "paused";
      const end = computedTiming(this.__timingOf(e), 0, 1).endTime;
      return nowEpoch() - e.start >= end ? "finished" : "running";
    }
    play() { if (this.__kind === "A") D("cssAnimCtl", this.__el.__h, this.__name, String(this.__idx), "play", ""); }
    pause() { if (this.__kind === "A") D("cssAnimCtl", this.__el.__h, this.__name, String(this.__idx), "pause", ""); }
    cancel() {
      if (this.__kind !== "A" || !this.__entry()) return;
      D("cssAnimCtl", this.__el.__h, this.__name, String(this.__idx), "cancel", "");
      const tt = timelineNow();
      g.setTimeout(() => this.dispatchEvent(new AnimationPlaybackEvent("cancel", { currentTime: null, timelineTime: tt })), 0);
    }
    finish() {
      const e = this.__entry();
      if (!e || this.__kind !== "A") return;
      const end = computedTiming(this.__timingOf(e), 0, 1).endTime;
      if (end === Infinity) throw new g.DOMException("finish: no end to go to", "InvalidStateError");
      D("cssAnimCtl", this.__el.__h, this.__name, String(this.__idx), "seek", String((e.paused !== null ? e.paused : nowEpoch()) - end));
    }
    reverse() {}
    updatePlaybackRate() {}
  }
  class CSSAnimation extends CSSAnimationBase { get animationName() { return this.__name; } }
  class CSSTransition extends CSSAnimationBase { get transitionProperty() { return this.__prop; } }
  g.CSSAnimation = CSSAnimation; g.CSSTransition = CSSTransition;
  // an element's CSS transitions, then its CSS animations (their order in
  // animation-name), as objects kept while they last
  function cssAnimationsOf(el) {
    const out = [];
    for (const e of cssEntries(el)) {
      if (e.kind === "A" && e.cancelled) continue;
      const key = el.__h + (e.kind === "T" ? "|T|" + e.prop : "|A|" + e.name + "|" + e.idx);
      let a = cssObjs.get(key);
      if (!a) {
        cssMaking = true;
        try { a = e.kind === "T" ? new CSSTransition() : new CSSAnimation(); } finally { cssMaking = false; }
        Object.defineProperties(a, { __el: { value: el }, __kind: { value: e.kind }, __name: { value: e.name },
          __idx: { value: e.idx }, __prop: { value: e.prop }, __fx: { value: null, writable: true } });
        if (cssObjs.size > 2000) cssObjs.clear();
        cssObjs.set(key, a);
      }
      // (in effect: a finished one without a forwards fill is not)
      const t = a.__timingOf(e), lt = (e.kind === "A" && e.paused !== null ? e.paused : nowEpoch()) - e.start;
      const ct = computedTiming(t, lt, 1);
      if (ct.progress === null && ct.phase === "after") continue;
      out.push(a);
    }
    return out.sort((x, y) => (x.__kind === y.__kind ? 0 : x.__kind === "T" ? -1 : 1));
  }
  const allOf = (root, subtree) => {
    // (the styles first: what a script changed starts its animations)
    try { D("computed", root.__h, "animation-name"); } catch (e) {}
    const els = subtree ? D("cssAnimated", root.__h).map(h => one(D("node", h))).filter(Boolean) : [root];
    const out = [];
    for (const el of els) out.push(...cssAnimationsOf(el));
    return out.concat(animationsOf(root, subtree));
  };
  Element.prototype.getAnimations = function (options) { return allOf(this, !!(options && options.subtree)); };
  Document.prototype.getAnimations = function () { return allOf(this, true).filter(a => (a.__el || a.__effect.__target).isConnected); };
  if (g.ShadowRoot) g.ShadowRoot.prototype.getAnimations = function () { return allOf(this, true); };
  // ---- the DOM Standard's core (§4: nodes, documents, elements,
  // attributes), its algorithms Ariadne's (Nodes), these its interfaces ----
  const XML_NS = "http://www.w3.org/XML/1998/namespace", XMLNS_NS = "http://www.w3.org/2000/xmlns/";
  const SVG_NS = "http://www.w3.org/2000/svg", MATHML_NS = "http://www.w3.org/1998/Math/MathML";
  // a node of any realm (WebIDL's brand, not instanceof: a same-origin
  // frame's nodes are nodes here too)
  const isNode = isNodeObject;
  const needNode = (n, what) => { if (!isNode(n)) throw new TypeError(what + ": the argument is not a Node"); return n; };
  const nullable = v => v === undefined || v === null ? null : String(v);
  const u32 = v => v >>> 0;
  // the node's document, for a node a method makes
  const docOf = n => n.nodeType === 9 ? n : n.ownerDocument;
  // which nodes a script may construct (new Text()...), the others' constructors throwing
  function constructed(obj) {
    if (internal) return false;
    if (obj instanceof Text || obj instanceof Comment || obj instanceof DocumentFragment || obj instanceof Document) return true;
    // a custom element's constructor (the HTML element constructors' steps)
    if (obj instanceof HTMLElement && customConstruct) return customConstruct(obj);
    throw new TypeError("Illegal constructor");
  }
  // ---- shadow trees (the DOM Standard's §4.2.2, §4.8) ----
  let shadows = 0;                  // shadow roots made in this realm: none, events go as before
  class ShadowRoot extends DocumentFragment {
    constructor(...a) { if (!internal) throw new TypeError("Illegal constructor"); super(...a); }
    __info() { return this.__si || (this.__si = D("shadowInfo", this.__h)); }
    get mode() { return this.__info()[0]; }
    get delegatesFocus() { return this.__info()[1] === "1"; }
    get slotAssignment() { return this.__info()[2]; }
    get clonable() { return this.__info()[3] === "1"; }
    get serializable() { return this.__info()[4] === "1"; }
    get host() { return this.__host || (this.__host = one(D("shadowHost", this.__h))); }
    get innerHTML() { return D("html", this.__h)[0]; }
    set innerHTML(v) { D("setHtml", this.__h, v === null ? "" : String(v)); markStarted(this); }
    getHTML() { return this.innerHTML; }
    setHTMLUnsafe(v) { this.innerHTML = v; }
    // the focused element, if in this shadow tree (retargeted to it)
    get activeElement() {
      const f = this.host && this.host.ownerDocument && this.host.ownerDocument.__focused;
      if (!f || !f.isConnected) return null;
      const r = retargetTo(f, this);
      return r && r.getRootNode() === this ? r : null;
    }
    get onslotchange() { return this.__onslotchange || null; } set onslotchange(f) { this.__onslotchange = f; }
  }
  g.ShadowRoot = ShadowRoot;
  const rootOf = n => { while (n.parentNode) n = n.parentNode; return n; };
  const shadowAncestor = (a, b) => { for (let n = b; n; n = n instanceof ShadowRoot ? n.host : n.parentNode) if (n === a) return true; return false; };
  // retarget A against B: A, or the host of the shadow tree B is outside of
  function retarget(a, b) {
    for (;;) {
      if (!(isNodeObject(a))) return a;
      const r = rootOf(a);
      if (!(r instanceof ShadowRoot)) return a;
      if (isNodeObject(b) && shadowAncestor(r, b)) return a;
      a = r.host;
    }
  }
  // n inside a closed shadow tree that ct is not in
  function closedFrom(n, ct) {
    for (let r = rootOf(n); r instanceof ShadowRoot; r = rootOf(r.host))
      if (r.mode === "closed" && !shadowAncestor(r, ct)) return true;
    return false;
  }
  // the DOM Standard's "get the parent" of a node in an event's path
  function eventParent(n, ev, tRoot) {
    if (n === g) return null;
    // a platform object's own parent (IndexedDB's: a request's transaction, its database)
    if (typeof n.__getParent === "function") return n.__getParent(ev);
    if (n instanceof ShadowRoot) return (!ev.composed && n === tRoot) ? null : n.host;
    if (n.nodeType === 9) return (ev.type === "load" || n !== g.document) ? null : g;
    const p = n.parentNode;
    if (shadows > 0 && p && p.__shadow && (n.nodeType === 1 || n.nodeType === 3)) {
      const slot = one(D("assignedSlotAny", n.__h));
      if (slot) return slot;
    }
    return p;
  }
  // slotchange: once someone listens for it, the slots of the shadow roots
  // made here, their assigned nodes checked after changes (a microtask),
  // the event at each whose nodes differ
  const shadowRootList = [];
  const slotWatch = new Map();      // slot -> its assigned nodes as last seen
  let slotListening = false, slotCheckQueued = false;
  function queueSlotCheck() {
    if (slotCheckQueued || !slotListening) return;
    slotCheckQueued = true;
    Promise.resolve().then(() => {
      slotCheckQueued = false;
      for (const r of shadowRootList) for (const slot of r.querySelectorAll("slot")) {
        const now = [...slot.assignedNodes()], was = slotWatch.get(slot);
        slotWatch.set(slot, now);
        if (was && (now.length !== was.length || now.some((x, i) => x !== was[i])))
          slot.dispatchEvent(new Event("slotchange", { bubbles: true }));
      }
    });
  }
  function listenSlots() {
    if (slotListening) return;
    slotListening = true;
    for (const r of shadowRootList) for (const slot of r.querySelectorAll("slot")) slotWatch.set(slot, [...slot.assignedNodes()]);
  }
  slotCheck = queueSlotCheck;
  {
    const add = EventTarget.prototype.addEventListener;
    EventTarget.prototype.addEventListener = function (type, ...a) {
      if (type === "slotchange") listenSlots();
      return add.call(this, type, ...a);
    };
  }
  // HTMLSlotElement: its name, its assigned nodes (flattened: through
  // slots, with fallback), manual assignment
  if (ifaces.HTMLSlotElement) Object.assign(ifaces.HTMLSlotElement.prototype, {
    assignedNodes(options) { return nodesOf(D("assignedNodes", this.__h, options && options.flatten ? "1" : "0")); },
    assignedElements(options) { return this.assignedNodes(options).filter(n => n.nodeType === 1); },
    assign(...nodes) { for (const n of nodes) if (!(n instanceof Element || n instanceof Text)) throw new TypeError("assign: not an Element or a Text"); D("slotAssign", this.__h, ...nodes.map(n => n.__h)); queueSlotCheck(); },
  });
  if (ifaces.HTMLSlotElement && !("name" in ifaces.HTMLSlotElement.prototype))
    Object.defineProperty(ifaces.HTMLSlotElement.prototype, "name", { configurable: true, enumerable: true,
      get() { return this.getAttribute("name") || ""; }, set(v) { this.setAttribute("name", v); } });
  // Element's: attachShadow, shadowRoot (an open one), assignedSlot
  Object.assign(Element.prototype, {
    attachShadow(init) {
      if (!init || (init.mode !== "open" && init.mode !== "closed")) throw new TypeError("attachShadow: mode must be open or closed");
      const sa = init.slotAssignment === "manual" ? "manual" : "named";
      const r = one(D("attachShadow", this.__h, init.mode, init.delegatesFocus ? "1" : "", sa, init.clonable ? "1" : "",
                      init.serializable ? "1" : ""));
      if (!this.__shadow) { shadows++; shadowRootList.push(r); }
      this.__shadow = r;
      if (slotListening) queueSlotCheck();
      return r;
    },
  });
  Object.defineProperty(Element.prototype, "shadowRoot", { configurable: true, get() {
    const r = this.__shadow || one(D("shadowRootOf", this.__h));
    return r && r.mode === "open" ? r : null;
  } });
  for (const C of [Element, Text])
    Object.defineProperty(C.prototype, "assignedSlot", { configurable: true, get() {
      const p = this.parentNode;
      return p && p.nodeType === 1 && p.__shadow ? one(D("assignedSlot", this.__h)) : null;
    } });
  // Node
  Object.defineProperties(Node.prototype, {
    ownerDocument: { configurable: true, get() { return this.nodeType === 9 ? null : one(D("ownerDocument", this.__h)); } },
    isConnected: { configurable: true, get() { return treeRoot(this, true).nodeType === 9; } },
    textContent: { configurable: true,
      get() { return cached(this, "t", () => { const r = D("text", this.__h); return r.length ? r[0] : null; }); },
      set(v) { D("setText", this.__h, v === null || v === undefined ? "" : String(v)); } },
    nodeValue: { configurable: true,
      get() { const t = this.nodeType; return t === 3 || t === 4 || t === 7 || t === 8 ? this.textContent : null; },
      set(v) { const t = this.nodeType; if (t === 3 || t === 4 || t === 7 || t === 8) this.textContent = v === null ? "" : v; } },
    parentElement: { configurable: true, get() { const p = parentOf(this); return p && p.nodeType === 1 ? p : null; } },
    baseURI: { configurable: true, get() { const d = docOf(this); return d && d !== g.document ? d.URL : (g.document ? g.document.baseURI : g.location.href); } },
  });
  // (the DOM's insert and replace, as the platform's own methods use
  // them: not through a page's Node.prototype)
  function nodeInsert(c, ref) {
    needNode(c, "insertBefore");
    if (ref !== null && ref !== undefined) needNode(ref, "insertBefore");
    const sc = scriptsOf(c); D("insert", this.__h, c.__h, ref ? ref.__h : ""); inserted(sc); return c;
  }
  function nodeReplace(n, o) {
    needNode(n, "replaceChild"); needNode(o, "replaceChild");
    const sc = scriptsOf(n); D("replaceChild", this.__h, n.__h, o.__h); inserted(sc); return o;
  }
  // (its root in one call, Ariadne's walk; composed: through shadow roots
  // to their hosts' trees. A call a level was most of a page's DOM calls,
  // isConnected's: YouTube's loading; remembered as parentOf's are)
  treeRoot = (n, composed) => cachedTree(n, composed ? "R" : "r", () => one(D("root", n.__h, composed ? "1" : "0")));
  Object.assign(Node.prototype, {
    getRootNode(options) { return treeRoot(this, !!(options && options.composed)); },
    hasChildNodes() { return firstOf(this) !== null; },
    appendChild(c) {
      needNode(c, "appendChild");
      const sc = scriptsOf(c); D("insert", this.__h, c.__h, ""); inserted(sc); return c;
    },
    insertBefore(c, ref) { return nodeInsert.call(this, c, ref); },
    replaceChild(n, o) { return nodeReplace.call(this, n, o); },
    removeChild(c) { needNode(c, "removeChild"); D("removeChild", this.__h, c.__h); return c; },
    contains(o) { if (o === null || o === undefined) return false; needNode(o, "contains"); for (let n = o; n; n = parentOf(n)) if (n === this) return true; return false; },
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
    prepend(...nodes) { const n = convertNodes(this, nodes); nodeInsert.call(this, n, firstOf(this)); },
    append(...nodes) { const n = convertNodes(this, nodes); nodeInsert.call(this, n, null); },
    replaceChildren(...nodes) {
      const n = convertNodes(this, nodes);
      const sc = scriptsOf(n);
      D("replaceAll", this.__h, n.__h);
      inserted(sc);
    },
  };
  const childMixin = {
    before(...nodes) {
      const parent = parentOf(this); if (!parent) return;
      let prev = prevOf(this);
      while (prev && nodes.includes(prev)) prev = prevOf(prev);
      const n = convertNodes(this, nodes);
      nodeInsert.call(parent, n, prev ? nextOf(prev) : firstOf(parent));
    },
    after(...nodes) {
      const parent = parentOf(this); if (!parent) return;
      let next = nextOf(this);
      while (next && nodes.includes(next)) next = nextOf(next);
      nodeInsert.call(parent, convertNodes(this, nodes), next);
    },
    replaceWith(...nodes) {
      const parent = parentOf(this); if (!parent) return;
      let next = nextOf(this);
      while (next && nodes.includes(next)) next = nextOf(next);
      const n = convertNodes(this, nodes);
      if (parentOf(this) === parent) nodeReplace.call(parent, n, this); else nodeInsert.call(parent, n, next);
    },
    remove() { if (parentOf(this)) D("remove", this.__h); },
  };
  for (const k of ["prepend", "append", "replaceChildren", "before", "after", "replaceWith", "remove"]) delete Node.prototype[k];
  for (const C of [Document, DocumentFragment, Element]) Object.assign(C.prototype, parentMixin);
  for (const C of [CharacterData, DocumentType, Element]) Object.assign(C.prototype, childMixin);
  // CharacterData: offsets and counts in UTF-16 code units, as the Standard's
  Object.defineProperties(CharacterData.prototype, {
    data: { configurable: true, get() { return cached(this, "t", () => D("text", this.__h)[0]); },
            set(v) { D("setData", this.__h, v === null ? "" : String(v)); } },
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
    // the Standard's replace data (Nodes: the ranges in it follow)
    replaceData(offset, count, t) { D("replaceData", this.__h, String(u32(offset)), String(u32(count)), String(t)); },
  });
  Object.assign(Text.prototype, {
    splitText(offset) { return one(D("splitText", this.__h, String(u32(offset)))); },
  });
  // Document: an HTML document or an XML one, the page's or another
  Object.defineProperties(Document.prototype, {
    documentElement: { configurable: true, get() { return one(D("documentElement", this.__h)); } },
    body: { configurable: true, get() { return one(D("body", this.__h)); },
      // (the HTML Standard's setter: a body or frameset element, in place
      // of the body, else appended to the document element)
      set(v) {
        if (!(v instanceof Element) || v.namespaceURI !== XHTML_NS || (v.localName !== "body" && v.localName !== "frameset"))
          throw new g.DOMException("body: not a body or frameset element", "HierarchyRequestError");
        const cur = this.body;
        if (v === cur) return;
        if (cur) { cur.parentNode.replaceChild(v, cur); return; }
        const de = this.documentElement;
        if (!de) throw new g.DOMException("body: no document element", "HierarchyRequestError");
        de.appendChild(v);
      } },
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
    if (qname === "*") return liveTreeList(HTMLCollection, () => D("byTag", root.__h, "*"));
    return liveTreeList(HTMLCollection, () => D("byTagName", root.__h, qname));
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
  // ---- XPath 1.0 (the DOM Standard's XPathEvaluator, XPathExpression,
  // XPathResult; document.evaluate): a lexer, a recursive-descent parser
  // to a tree, an evaluator over the DOM (node-sets in document order);
  // in an HTML document a name test matches HTML elements whatever its
  // case (the HTML Standard's interactions with XPath) ----
  const xpath = (() => {
    const xerr = m => new g.DOMException("XPath: " + m, "SyntaxError");
    // tokens: [kind, value]: num, str, name (QName or *, prefix:*), op, axis, nodetype, fn, var
    function lex(src) {
      const toks = []; let i = 0;
      const nameStart = /[A-Za-z_À-￿]/, nameChar = /[A-Za-z0-9_.\-·À-￿]/;
      const prevAllowsOperator = () => {
        const t = toks[toks.length - 1];
        return t && !(t[0] === "op" && !["]", ")"].includes(t[1])) && !(t[0] === "op" && t[1] === "@") && t[0] !== "axis";
      };
      while (i < src.length) {
        const c = src[i];
        if (" \t\n\r".includes(c)) { i++; continue; }
        if (c === "\"" || c === "'") {
          const j = src.indexOf(c, i + 1);
          if (j < 0) throw xerr("an unterminated string");
          toks.push(["str", src.slice(i + 1, j)]); i = j + 1; continue;
        }
        if (/[0-9]/.test(c) || (c === "." && /[0-9]/.test(src[i + 1] || ""))) {
          const m = /^[0-9]*(\.[0-9]*)?/.exec(src.slice(i)); toks.push(["num", parseFloat(m[0])]); i += m[0].length; continue;
        }
        const two = src.slice(i, i + 2);
        if (["//", "::", "..", "!=", "<=", ">="].includes(two)) {
          if (two === "::") throw xerr("'::' without an axis");
          toks.push(["op", two]); i += 2; continue;
        }
        if ("()[]@,|+-=<>/.".includes(c)) { toks.push(["op", c]); i++; continue; }
        if (c === "*") { toks.push(prevAllowsOperator() ? ["op", "*"] : ["name", "*"]); i++; continue; }
        if (c === "$") {
          const m = /^\$([A-Za-z_][\w.\-]*(?::[A-Za-z_][\w.\-]*)?)/.exec(src.slice(i));
          if (!m) throw xerr("a bad variable"); toks.push(["var", m[1]]); i += m[0].length; continue;
        }
        if (nameStart.test(c)) {
          let j = i + 1; while (j < src.length && nameChar.test(src[j])) j++;
          let name = src.slice(i, j);
          if (src[j] === ":" && src[j + 1] === "*") { name += ":*"; j += 2; }
          else if (src[j] === ":" && src[j + 1] !== ":" && nameStart.test(src[j + 1] || "")) {
            let k = j + 2; while (k < src.length && nameChar.test(src[k])) k++; name = src.slice(i, k); j = k;
          }
          // (an operator name where an operator may stand)
          if (prevAllowsOperator() && ["and", "or", "mod", "div"].includes(name)) { toks.push(["op", name]); i = j; continue; }
          let k = j; while (k < src.length && " \t\n\r".includes(src[k])) k++;
          if (src.slice(k, k + 2) === "::") { toks.push(["axis", name]); i = k + 2; continue; }
          if (src[k] === "(") {
            toks.push([["node", "text", "comment", "processing-instruction"].includes(name) ? "nodetype" : "fn", name]);
            i = j; continue;
          }
          toks.push(["name", name]); i = j; continue;
        }
        throw xerr("an unexpected '" + c + "'");
      }
      return toks;
    }
    const axes = ["ancestor", "ancestor-or-self", "attribute", "child", "descendant", "descendant-or-self", "following",
                  "following-sibling", "namespace", "parent", "preceding", "preceding-sibling", "self"];
    function parse(src) {
      const t = lex(src); let p = 0;
      const peek = (k, v) => t[p] && t[p][0] === k && (v === undefined || t[p][1] === v);
      const take = (k, v) => { if (!peek(k, v)) throw xerr("expected " + (v || k) + (t[p] ? " at '" + t[p][1] + "'" : " at the end")); return t[p++][1]; };
      const binary = (next, ops) => () => {
        let e = next();
        while (t[p] && t[p][0] === "op" && ops.includes(t[p][1])) { const op = t[p++][1]; e = { k: "bin", op, a: e, b: next() }; }
        return e;
      };
      const unary = () => { if (peek("op", "-")) { p++; return { k: "neg", e: unary() }; } return union(); };
      const mult = binary(unary, ["*", "div", "mod"]);
      const add = binary(mult, ["+", "-"]);
      const rel = binary(add, ["<", ">", "<=", ">="]);
      const eq = binary(rel, ["=", "!="]);
      const and = binary(eq, ["and"]);
      const or = binary(and, ["or"]);
      function union() {
        let e = path();
        while (peek("op", "|")) { p++; e = { k: "union", a: e, b: path() }; }
        return e;
      }
      const predicates = () => { const ps = []; while (peek("op", "[")) { p++; ps.push(or()); take("op", "]"); } return ps; };
      function primary() {
        if (peek("var")) return { k: "var", name: t[p++][1] };
        if (peek("op", "(")) { p++; const e = or(); take("op", ")"); return e; }
        if (peek("str")) return { k: "lit", v: t[p++][1] };
        if (peek("num")) return { k: "lit", v: t[p++][1] };
        if (peek("fn")) {
          const name = t[p++][1]; take("op", "("); const args = [];
          if (!peek("op", ")")) { args.push(or()); while (peek("op", ",")) { p++; args.push(or()); } }
          take("op", ")"); return { k: "fn", name, args };
        }
        return null;
      }
      function step() {
        if (peek("op", ".")) { p++; return { axis: "self", test: { type: "node" }, preds: [] }; }
        if (peek("op", "..")) { p++; return { axis: "parent", test: { type: "node" }, preds: [] }; }
        let axis = "child";
        if (peek("axis")) { axis = t[p++][1]; if (!axes.includes(axis)) throw xerr("no axis " + axis); }
        else if (peek("op", "@")) { p++; axis = "attribute"; }
        let test;
        if (peek("nodetype")) {
          const type = t[p++][1]; take("op", "(");
          let target = null;
          if (type === "processing-instruction" && peek("str")) target = t[p++][1];
          take("op", ")"); test = { type, target };
        } else if (peek("name")) test = { type: "name", name: t[p++][1] };
        else throw xerr("a step without a node test");
        return { axis, test, preds: predicates() };
      }
      const stepStarts = () => peek("op", ".") || peek("op", "..") || peek("axis") || peek("op", "@") || peek("nodetype") || peek("name");
      const dslash = { axis: "descendant-or-self", test: { type: "node" }, preds: [] };
      function relative(steps) {
        steps.push(step());
        while (peek("op", "/") || peek("op", "//")) { if (t[p++][1] === "//") steps.push(dslash); steps.push(step()); }
        return steps;
      }
      function path() {
        if (peek("op", "/")) {
          p++; return { k: "path", abs: true, steps: stepStarts() ? relative([]) : [] };
        }
        if (peek("op", "//")) { p++; return { k: "path", abs: true, steps: relative([dslash]) }; }
        const prim = primary();
        if (prim) {
          const preds = predicates();
          let e = preds.length ? { k: "filter", e: prim, preds } : prim;
          if (peek("op", "/") || peek("op", "//")) {
            const steps = [];
            if (t[p++][1] === "//") steps.push(dslash);
            e = { k: "path", from: e, steps: relative(steps) };
          }
          return e;
        }
        return { k: "path", abs: false, steps: relative([]) };
      }
      const e = or();
      if (p < t.length) throw xerr("unexpected '" + t[p][1] + "'");
      return e;
    }
    // ---- evaluation ----
    const ELEM = 1, ATTR = 2, TEXT = 3, CDATA = 4, PI = 7, COMMENT = 8, DOC = 9, FRAG = 11;
    const rootOf = n => { if (n.nodeType === ATTR) n = n.ownerElement || n; while (n.parentNode) n = n.parentNode; return n; };
    const kids = n => { const c = n.childNodes; const out = []; if (c) for (let i = 0; i < c.length; i++) out.push(c[i]); return out; };
    const attrs = n => { const a = n.nodeType === ELEM ? n.attributes : null; const out = [];
      if (a) for (let i = 0; i < a.length; i++) if (a[i].namespaceURI !== "http://www.w3.org/2000/xmlns/") out.push(a[i]); return out; };
    function order(root) {
      const idx = new Map(); let k = 0;
      (function walk(n) { idx.set(n, k++); for (const a of attrs(n)) idx.set(a, k++); for (const c of kids(n)) walk(c); })(root);
      return idx;
    }
    const sortNodes = (nodes, ctx) => {
      if (nodes.length < 2) return nodes;
      const idx = ctx.order || (ctx.order = order(ctx.root));
      return [...new Set(nodes)].sort((a, b) => (idx.get(a) ?? 0) - (idx.get(b) ?? 0));
    };
    const textOf = n => {
      switch (n.nodeType) {
        case ELEM: case DOC: case FRAG: {
          let s = ""; (function walk(x) { for (const c of kids(x)) { if (c.nodeType === TEXT || c.nodeType === CDATA) s += c.data; else if (c.nodeType === ELEM) walk(c); } })(n);
          return s;
        }
        case ATTR: return n.value;
        default: return n.data !== undefined ? n.data : "";
      }
    };
    const toStr = v => typeof v === "string" ? v : typeof v === "boolean" ? String(v)
      : typeof v === "number" ? (Number.isNaN(v) ? "NaN" : v === Infinity ? "Infinity" : v === -Infinity ? "-Infinity"
         : Number.isInteger(v) ? String(v === 0 ? 0 : v) : String(v))
      : v.length ? textOf(v[0]) : "";
    const toNum = v => typeof v === "number" ? v : typeof v === "boolean" ? (v ? 1 : 0)
      : (s => /^\s*-?(\d+(\.\d*)?|\.\d+)\s*$/.test(s) ? parseFloat(s) : NaN)(toStr(v));
    const toBool = v => typeof v === "boolean" ? v : typeof v === "number" ? (v !== 0 && !Number.isNaN(v)) : typeof v === "string" ? v.length > 0 : v.length > 0;
    function axis(n, a) {
      switch (a) {
        case "child": return n.nodeType === ATTR ? [] : kids(n);
        case "attribute": return attrs(n);
        case "self": return [n];
        case "parent": return n.nodeType === ATTR ? (n.ownerElement ? [n.ownerElement] : []) : n.parentNode ? [n.parentNode] : [];
        case "ancestor": case "ancestor-or-self": {
          const out = a === "ancestor-or-self" ? [n] : [];
          let x = n.nodeType === ATTR ? n.ownerElement : n.parentNode;
          while (x) { out.push(x); x = x.parentNode; }
          return out;
        }
        case "descendant": case "descendant-or-self": {
          const out = a === "descendant-or-self" ? [n] : [];
          if (n.nodeType !== ATTR) (function walk(x) { for (const c of kids(x)) { out.push(c); walk(c); } })(n);
          return out;
        }
        case "following-sibling": case "preceding-sibling": {
          if (n.nodeType === ATTR) return [];
          const out = []; let x = a === "following-sibling" ? n.nextSibling : n.previousSibling;
          while (x) { out.push(x); x = a === "following-sibling" ? x.nextSibling : x.previousSibling; }
          return out;
        }
        case "following": {
          const out = []; let x = n.nodeType === ATTR ? n.ownerElement : n;
          if (n.nodeType === ATTR && x) { for (const c of kids(x)) { out.push(c); out.push(...axis(c, "descendant")); } }
          while (x) { let s = x.nextSibling; while (s) { out.push(s, ...axis(s, "descendant")); s = s.nextSibling; } x = x.parentNode; }
          return out;
        }
        case "preceding": {
          const out = []; let x = n.nodeType === ATTR ? n.ownerElement : n;
          const anc = new Set(axis(x, "ancestor"));
          while (x) {
            let s = x.previousSibling;
            while (s) { out.push(...axis(s, "descendant").reverse(), s); s = s.previousSibling; }
            x = x.parentNode; if (x && anc.has(x)) continue;
          }
          return out;
        }
        default: return [];
      }
    }
    const reverseAxis = a => ["ancestor", "ancestor-or-self", "preceding", "preceding-sibling"].includes(a);
    function testNode(n, test, a, ctx) {
      switch (test.type) {
        case "node": return true;
        case "text": return n.nodeType === TEXT || n.nodeType === CDATA;
        case "comment": return n.nodeType === COMMENT;
        case "processing-instruction": return n.nodeType === PI && (test.target === null || n.nodeName === test.target);
        case "name": {
          const principal = a === "attribute" ? ATTR : ELEM;
          if (n.nodeType !== principal) return false;
          const name = test.name;
          if (name === "*") return true;
          const colon = name.indexOf(":");
          if (colon >= 0) {
            const prefix = name.slice(0, colon), local = name.slice(colon + 1);
            const ns = ctx.resolve(prefix);
            if (ns === null || ns === undefined) throw new g.DOMException("XPath: no namespace for the prefix " + prefix, "NamespaceError");
            return n.namespaceURI === ns && (local === "*" || n.localName === local);
          }
          if (principal === ELEM && ctx.html && n.namespaceURI === "http://www.w3.org/1999/xhtml") return n.localName === name.toLowerCase();
          if (principal === ATTR && ctx.html && n.ownerElement && n.ownerElement.namespaceURI === "http://www.w3.org/1999/xhtml")
            return n.namespaceURI === null && n.localName === name.toLowerCase();
          return n.namespaceURI === null && n.localName === name;
        }
      }
      return false;
    }
    function applyPreds(nodes, preds, ctx, reverse) {
      for (const pr of preds) {
        const size = nodes.length;
        nodes = nodes.filter((n, i) => {
          const v = ev(pr, { ...ctx, node: n, pos: reverse ? size - i : i + 1, size });
          return typeof v === "number" ? v === (reverse ? size - i : i + 1) : toBool(v);
        });
      }
      return nodes;
    }
    function steps(start, ss, ctx) {
      let nodes = start;
      for (const st of ss) {
        const out = [];
        for (const n of nodes) {
          let found = axis(n, st.axis).filter(x => testNode(x, st.test, st.axis, ctx));
          // (a reverse axis: proximity order for its predicates)
          if (st.preds.length) {
            const rev = reverseAxis(st.axis);
            const ordered = sortNodes(found, ctx);
            found = applyPreds(rev ? ordered.slice().reverse() : ordered, st.preds, ctx, false);
          }
          out.push(...found);
        }
        nodes = sortNodes(out, ctx);
      }
      return nodes;
    }
    function compare(op, a, b) {
      const cmp = (x, y) => {
        switch (op) {
          case "=": return typeof x === "boolean" || typeof y === "boolean" ? toBool(x) === toBool(y)
            : typeof x === "number" || typeof y === "number" ? toNum(x) === toNum(y) : toStr(x) === toStr(y);
          case "!=": return typeof x === "boolean" || typeof y === "boolean" ? toBool(x) !== toBool(y)
            : typeof x === "number" || typeof y === "number" ? toNum(x) !== toNum(y) : toStr(x) !== toStr(y);
          case "<": return toNum(x) < toNum(y); case ">": return toNum(x) > toNum(y);
          case "<=": return toNum(x) <= toNum(y); case ">=": return toNum(x) >= toNum(y);
        }
      };
      const isSet = v => Array.isArray(v);
      if (isSet(a) && isSet(b)) return a.some(x => b.some(y => cmp(textOf(x), textOf(y))));
      if (isSet(a)) return typeof b === "boolean" ? cmp(toBool(a), b) : a.some(x => cmp(typeof b === "number" ? toNum(textOf(x)) : textOf(x), b));
      if (isSet(b)) return typeof a === "boolean" ? cmp(a, toBool(b)) : b.some(y => cmp(a, typeof a === "number" ? toNum(textOf(y)) : textOf(y)));
      return cmp(a, b);
    }
    const fns = {
      last: (c) => c.size, position: (c) => c.pos,
      count: (c, s) => need(s).length,
      id: (c, v) => {
        const ids = (Array.isArray(v) ? v.map(textOf).join(" ") : toStr(v)).split(/\s+/).filter(Boolean);
        const root = c.root; const out = [];
        const byId = id => {
          if (root.getElementById) return root.getElementById(id);
          let found = null;
          (function walk(x) { for (const k of kids(x)) { if (found) return; if (k.nodeType === ELEM && k.getAttribute("id") === id) { found = k; return; } walk(k); } })(root);
          return found;
        };
        for (const id of ids) { const el = byId(id); if (el) out.push(el); }
        return sortNodes(out, c);
      },
      "local-name": (c, s) => { const n = s === undefined ? c.node : need(s)[0]; return n && n.localName ? n.localName : n && n.nodeType === PI ? n.nodeName : ""; },
      "namespace-uri": (c, s) => { const n = s === undefined ? c.node : need(s)[0]; return (n && n.namespaceURI) || ""; },
      name: (c, s) => { const n = s === undefined ? c.node : need(s)[0];
        return !n ? "" : n.nodeType === ELEM || n.nodeType === ATTR ? (n.prefix ? n.prefix + ":" + n.localName : n.localName) : n.nodeType === PI ? n.nodeName : ""; },
      string: (c, v) => v === undefined ? textOf(c.node) : toStr(v),
      concat: (c, ...a) => { if (a.length < 2) throw xerr("concat() needs two arguments"); return a.map(toStr).join(""); },
      "starts-with": (c, a, b) => toStr(a).startsWith(toStr(b)),
      contains: (c, a, b) => toStr(a).includes(toStr(b)),
      "substring-before": (c, a, b) => { a = toStr(a); b = toStr(b); const i = a.indexOf(b); return i < 0 ? "" : a.slice(0, i); },
      "substring-after": (c, a, b) => { a = toStr(a); b = toStr(b); const i = a.indexOf(b); return i < 0 ? "" : a.slice(i + b.length); },
      substring: (c, s, start, len) => {
        s = [...toStr(s)]; const st = Math.round(toNum(start));
        const end = len === undefined ? Infinity : st + Math.round(toNum(len));
        return s.filter((ch, i) => i + 1 >= st && i + 1 < end).join("");
      },
      "string-length": (c, s) => [...(s === undefined ? textOf(c.node) : toStr(s))].length,
      // (XML's white space only: space, tab, CR, LF)
      "normalize-space": (c, s) => (s === undefined ? textOf(c.node) : toStr(s)).replace(/[ \t\r\n]+/g, " ").replace(/^ | $/g, ""),
      translate: (c, s, from, to) => { from = [...toStr(from)]; to = [...toStr(to)];
        return [...toStr(s)].map(ch => { const i = from.indexOf(ch); return i < 0 ? ch : i < to.length ? to[i] : ""; }).join(""); },
      boolean: (c, v) => toBool(v), not: (c, v) => !toBool(v), true: () => true, false: () => false,
      lang: (c, l) => {
        l = toStr(l).toLowerCase(); let n = c.node.nodeType === ATTR ? c.node.ownerElement : c.node;
        // (xml:lang only: namespaced, or an HTML document's attribute of that name)
        while (n && n.nodeType === ELEM) { const v = n.getAttributeNS("http://www.w3.org/XML/1998/namespace", "lang") ?? n.getAttribute("xml:lang");
          if (v !== null) { const lv = v.toLowerCase(); return lv === l || lv.startsWith(l + "-"); } n = n.parentNode; }
        return false;
      },
      number: (c, v) => v === undefined ? toNum(textOf(c.node)) : toNum(v),
      sum: (c, s) => need(s).reduce((a, n) => a + toNum(textOf(n)), 0),
      floor: (c, v) => Math.floor(toNum(v)), ceiling: (c, v) => Math.ceil(toNum(v)),
      round: (c, v) => { v = toNum(v); return Number.isNaN(v) || !Number.isFinite(v) ? v : (v < 0 && v >= -0.5 ? -0 : Math.floor(v + 0.5)); }
    };
    function need(v) { if (!Array.isArray(v)) throw new TypeError("XPath: a node-set was expected"); return v; }
    function ev(e, ctx) {
      switch (e.k) {
        case "lit": return e.v;
        case "neg": return -toNum(ev(e.e, ctx));
        case "var": throw xerr("no variables ($" + e.name + ")");
        case "bin": {
          if (e.op === "or") return toBool(ev(e.a, ctx)) || toBool(ev(e.b, ctx));
          if (e.op === "and") return toBool(ev(e.a, ctx)) && toBool(ev(e.b, ctx));
          const a = ev(e.a, ctx), b = ev(e.b, ctx);
          switch (e.op) {
            case "+": return toNum(a) + toNum(b); case "-": return toNum(a) - toNum(b);
            case "*": return toNum(a) * toNum(b); case "div": return toNum(a) / toNum(b);
            case "mod": return toNum(a) % toNum(b);
            default: return compare(e.op, a, b);
          }
        }
        case "union": return sortNodes([...need(ev(e.a, ctx)), ...need(ev(e.b, ctx))], ctx);
        case "fn": {
          const f = fns[e.name]; if (!f) throw xerr("no function " + e.name + "()");
          return f(ctx, ...e.args.map(a => ev(a, ctx)));
        }
        case "filter": return applyPreds(need(ev(e.e, ctx)), e.preds, ctx, false);
        case "path": {
          const start = e.from ? need(ev(e.from, ctx)) : e.abs ? [ctx.root] : [ctx.node];
          return steps(start, e.steps, ctx);
        }
      }
    }
    function evaluate(tree, node, resolver) {
      if (!node || typeof node.nodeType !== "number") throw new TypeError("XPath: the context is not a node");
      const root = rootOf(node);
      const doc = node.nodeType === DOC ? node : node.ownerDocument;
      const resolve = prefix => resolver === null || resolver === undefined ? null
        : typeof resolver === "function" ? resolver(prefix)
        : typeof resolver.lookupNamespaceURI === "function" ? resolver.lookupNamespaceURI(prefix) : null;
      const ctx = { node, pos: 1, size: 1, root, resolve, html: !!doc && doc.contentType === "text/html", order: null };
      return ev(tree, ctx);
    }
    return { parse, evaluate };
  })();
  const XRT = { ANY_TYPE: 0, NUMBER_TYPE: 1, STRING_TYPE: 2, BOOLEAN_TYPE: 3, UNORDERED_NODE_ITERATOR_TYPE: 4,
                ORDERED_NODE_ITERATOR_TYPE: 5, UNORDERED_NODE_SNAPSHOT_TYPE: 6, ORDERED_NODE_SNAPSHOT_TYPE: 7,
                ANY_UNORDERED_NODE_TYPE: 8, FIRST_ORDERED_NODE_TYPE: 9 };
  class XPathResult {
    constructor() { throw new TypeError("Illegal constructor"); }
    get resultType() { return this.__type; }
    get numberValue() { if (this.__type !== 1) throw new TypeError("XPathResult: not a number"); return this.__v; }
    get stringValue() { if (this.__type !== 2) throw new TypeError("XPathResult: not a string"); return this.__v; }
    get booleanValue() { if (this.__type !== 3) throw new TypeError("XPathResult: not a boolean"); return this.__v; }
    get singleNodeValue() { if (this.__type !== 8 && this.__type !== 9) throw new TypeError("XPathResult: not a single node"); return this.__v[0] || null; }
    get invalidIteratorState() { return (this.__type === 4 || this.__type === 5) && this.__version !== undefined && this.__version !== clock.n; }
    get snapshotLength() { if (this.__type !== 6 && this.__type !== 7) throw new TypeError("XPathResult: not a snapshot"); return this.__v.length; }
    iterateNext() {
      if (this.__type !== 4 && this.__type !== 5) throw new TypeError("XPathResult: not an iterator");
      if (this.__version !== clock.n) throw new g.DOMException("XPathResult: the document changed", "InvalidStateError");
      return this.__v[this.__i++] || null;
    }
    snapshotItem(i) { if (this.__type !== 6 && this.__type !== 7) throw new TypeError("XPathResult: not a snapshot"); return this.__v[i] || null; }
  }
  for (const [k, v] of Object.entries(XRT)) {
    Object.defineProperty(XPathResult, k, { value: v, enumerable: true });
    Object.defineProperty(XPathResult.prototype, k, { value: v, enumerable: true });
  }
  const makeXPathResult = (value, type) => {
    if (type === 0) type = typeof value === "number" ? 1 : typeof value === "string" ? 2 : typeof value === "boolean" ? 3 : 4;
    const r = Object.create(XPathResult.prototype);
    if (type >= 4 && !Array.isArray(value)) throw new TypeError("XPath: the result is not a node-set");
    const v = type === 1 ? (Array.isArray(value) ? Number(value.length ? Number(value[0].textContent) : NaN) : Number(typeof value === "boolean" ? +value : value))
      : type === 2 ? (Array.isArray(value) ? (value.length ? String(value[0].nodeType === 2 ? value[0].value : value[0].textContent) : "") : String(value))
      : type === 3 ? (Array.isArray(value) ? value.length > 0 : !!value) : value;
    Object.assign(r, { __type: type, __v: v, __i: 0, __version: type === 4 || type === 5 ? clock.n : undefined });
    return r;
  };
  class XPathExpression {
    constructor() { throw new TypeError("Illegal constructor"); }
    evaluate(contextNode, type = 0, result = null) {
      return makeXPathResult(xpath.evaluate(this.__tree, contextNode, this.__resolver), Number(type) || 0);
    }
  }
  const makeExpression = (expr, resolver) => {
    const e = Object.create(XPathExpression.prototype);
    e.__tree = xpath.parse(String(expr)); e.__resolver = resolver;
    return e;
  };
  class XPathEvaluator {
    createExpression(expr, resolver = null) { return makeExpression(expr, resolver); }
    createNSResolver(node) { return node; }
    evaluate(expr, contextNode, resolver = null, type = 0, result = null) {
      return makeExpression(expr, resolver).evaluate(contextNode, type, result);
    }
  }
  Object.assign(g, { XPathResult, XPathExpression, XPathEvaluator });
  for (const k of ["createExpression", "createNSResolver", "evaluate"])
    Object.defineProperty(Document.prototype, k, { configurable: true, enumerable: true, writable: true,
      value: XPathEvaluator.prototype[k] });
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
    getAttribute(q) { q = String(q); return cached(this, "a:" + q, () => { const r = D("getAttr", this.__h, q); return r.length ? r[0] : null; }); },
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
    hasAttributes() { return attrNamesOf(this).length > 0; },
    getAttributeNames() { return attrNamesOf(this).slice(); },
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
      const r = attrListOf(this), out = [];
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
  // an element's attributes' names and list, kept while nothing was
  // written (clock): a loop over el.attributes asked for both at each
  // step, length and item(i), Repubblica's ad script 480 000 times a minute
  function attrCacheOf(el) {
    let c = el.__ac;
    if (!c || c.at !== clock.n) { c = { at: clock.n, names: null, list: null }; Object.defineProperty(el, "__ac", { value: c, writable: true, configurable: true }); }
    return c;
  }
  function attrNamesOf(el) { const c = attrCacheOf(el); return c.names || (c.names = D("attrNames", el.__h)); }
  function attrListOf(el) { const c = attrCacheOf(el); return c.list || (c.list = D("attrList", el.__h)); }
  // NamedNodeMap: an element's attributes, live (indexes, names)
  class NamedNodeMap {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return attrNamesOf(this.__el).length; }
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
        for (const q of attrNamesOf(t.__el)) if (!keys.includes(q)) keys.push(q);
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
    set mediaText(v) { this.__list = D("cssMediaList", String(v ?? "")); this.__changed && this.__changed(); }
    get length() { return this.__list.length; }
    item(i) { return this.__list[i >>> 0] ?? null; }
    // (CSSOM: the medium parsed as one query, an invalid one "not all";
    // appended unless an equal one is there; deleted: all equal to it)
    appendMedium(m) {
      if (!arguments.length) throw new TypeError("appendMedium: a medium is required");
      const q = D("cssMediaList", String(m));
      if (q.length !== 1 || this.__list.includes(q[0])) return;
      this.__list.push(q[0]); this.__changed && this.__changed();
    }
    deleteMedium(m) {
      if (!arguments.length) throw new TypeError("deleteMedium: a medium is required");
      const q = D("cssMediaList", String(m));
      const kept = q.length === 1 ? this.__list.filter(x => x !== q[0]) : this.__list;
      if (kept.length === this.__list.length) throw new g.DOMException("no medium " + m, "NotFoundError");
      this.__list = kept; this.__changed && this.__changed();
    }
    toString() { return this.mediaText; }
  }
  const mediaList = (text, changed) => {
    const m = inst(MediaList);
    for (const k of ["__list", "__changed"]) Object.defineProperty(m, k, { value: undefined, writable: true, configurable: true });
    Object.defineProperty(m, "__items", { value: () => m.__list });
    m.__list = D("cssMediaList", String(text ?? "")); m.__changed = changed;
    return new Proxy(m, nodeListHandler);
  };
  class CSSRuleList {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return this.__items().length; }
    item(i) { return this.__items()[i >>> 0] ?? null; }
    [Symbol.iterator]() { return this.__items().values(); }
  }
  const ruleList = owner => {
    const t = inst(CSSRuleList);
    Object.defineProperty(t, "__items", { value: () => owner.__rules, configurable: true });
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
    set media(v) { this.media.mediaText = v; }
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
    set style(v) { this.__style.cssText = v; }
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
  // (CSSOM's serialize a string: in double quotes, " and \ escaped, the
  // control characters as code points)
  const cssString = s => '"' + String(s).replace(/[\0-\x1f\x7f"\\]/g, c =>
    c === '"' || c === "\\" ? "\\" + c : c === "\0" ? "\ufffd" : "\\" + c.charCodeAt(0).toString(16) + " ") + '"';
  // an @import (CSS Cascade 5's: url, layer, supports(), media), its sheet
  // made when first asked for: one per rule, though two import one URL;
  // none if its supports() does not hold (not fetched)
  class CSSImportRule extends CSSRule {
    get type() { return 3; }
    get href() { return this.__href; }
    get media() { return this.__media || (this.__media = mediaList(this.__mediaText, () => changed(this))); }
    set media(v) { this.media.mediaText = v; }
    get layerName() { return this.__layer; }
    get supportsText() { return this.__supportsText; }
    get styleSheet() {
      if (!this.__supportsOk) return null;
      if (this.__child) return this.__child;
      const s = inst(CSSStyleSheet), parent = this.__sheet;
      s.__ownerRule = this; s.__docs = new Set();
      let u = null;
      try { u = new URL(this.__href, (parent && parent.__href) || g.document.baseURI); } catch (e) {}
      s.__href = u ? u.href : this.__href;
      // (a data: URL's sheet is clean, Fetch's basic response; another origin's not)
      s.__clean = !u || u.protocol === "data:" || u.origin === g.location.origin;
      s.__importUrl = s.__href;
      s.__media = this.media;
      return (this.__child = s);
    }
    get cssText() {
      const m = this.media.mediaText, l = this.__layer, su = this.__supportsText;
      return "@import url(" + cssString(this.__href) + ")" + (l === null ? "" : l ? " layer(" + l + ")" : " layer")
        + (su === null ? "" : " supports(" + su + ")") + (m ? " " + m : "") + ";";
    }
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
    if (j.t === "import") {
      r.__href = j.href; r.__layer = j.layer; r.__supportsText = j.supports; r.__supportsOk = j.supportsOk; r.__mediaText = j.media;
    }
    if (j.decls) r.__style = declarationBlock({ __list: j.decls.reduce((out, [name, value, important]) => (addDecl(out, { name, value, important }), out), []),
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
    const kindOf = r => r instanceof CSSImportRule ? 0 : r instanceof CSSNamespaceRule ? 1 : 2;
    const k = j.t === "import" ? 0 : j.t === "namespace" ? 1 : 2;
    if (k === 2) {
      // (another rule: only not before the leading @import and @namespace
      // ones, found from the start; the kinds of all the rules made at each
      // insertRule were quadratic in their number)
      let lead = 0;
      while (lead < owner.__rules.length && kindOf(owner.__rules[lead]) < 2) lead++;
      if (index < lead) throw new g.DOMException("a rule out of place", "HierarchyRequestError");
    } else {
      const kinds = owner.__rules.map(kindOf);
      if (kinds.slice(0, index).some(x => x > k) || kinds.slice(index).some(x => x < k))
        throw new g.DOMException("a rule out of place", "HierarchyRequestError");
    }
    owner.__rules.splice(index, 0, makeRule(j, sheet, top ? null : owner));
    const r = owner.__rules[index];
    if (top && r && r.__sheet === owner) owner.__changed({ i: index, t: r.cssText });
    else changed(r);
    return index;
  }
  function deleteFrom(owner, index) {
    index = index >>> 0;
    if (index >= owner.__rules.length) throw new g.DOMException("the index is past the rules", "IndexSizeError");
    const [r] = owner.__rules.splice(index, 1);
    r.__parent = null;
    if (owner instanceof CSSStyleSheet) owner.__changed({ i: index });
    else if (owner.__sheet) owner.__sheet.__changed();
    r.__sheet = null;
  }
  class StyleSheet {
    constructor() { if (!internal && !(this instanceof CSSStyleSheet)) throw new TypeError("Illegal constructor"); }
    get type() { return "text/css"; }
    get href() { return this.__href || null; }
    // (its element removed: the sheet removed, CSSOM's remove a CSS style sheet)
    get ownerNode() { const o = this.__owner; return o && o.isConnected && o.__sheet === this ? o : null; }
    // (an @import's sheet: the sheet of its rule, until the rule is removed)
    get parentStyleSheet() { const r = this.__ownerRule; return r && r.__sheet || null; }
    get title() { const o = this.__owner; return o && o.getAttribute("title") || null; }
    get media() { return this.__media || (this.__media = mediaList((this.__owner && this.__owner.getAttribute("media")) || this.__mediaText || "", () => {})); }
    set media(v) { this.media.mediaText = v; }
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
    get ownerRule() { const r = this.__ownerRule; return r && r.__sheet ? r : null; }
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
    __changed(op) {
      if (this.__constructed) { for (const d of this.__docs) d.__syncAdopted(); return; }
      if (this.__owner) sheetChanged(this, op);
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
    if (isLink) { const r = D("sheetText", el.__h); if (!r.length) { return null; } text = r[0]; }
    if (el.__sheet) { el.__sheet.__synced = false; D("clearSheetText", el.__h); }
    const s = inst(CSSStyleSheet);
    s.__owner = el; s.__base = base; s.__docs = new Set();
    if (isLink) {
      let u = null;
      try { u = new URL(base, el.ownerDocument.baseURI); } catch (e) {}
      s.__href = u ? u.href : base;
      // (a data: URL's: Fetch's answer a basic one, as the document's own
      // origin's; its rules readable)
      s.__clean = !u || u.origin === g.location.origin || u.protocol === "data:" || el.hasAttribute("crossorigin");
    }
    s.__unparsed = text;
    el.__sheet = s;
    return s;
  }
  // (an element's sheet's rules parsed when first asked for, by cssRules,
  // a rule's insertion or deletion, its text: reading el.sheet or
  // document.styleSheets alone, as pages do to find a sheet by its href,
  // parses nothing: Amazon's results, 1.8 s of sheets parsed for nothing)
  Object.defineProperty(CSSStyleSheet.prototype, "__rules", { configurable: true,
    get() {
      // (an @import's sheet: its text once fetched, the window's)
      if (this.__importUrl !== undefined && this.__parsed === undefined && this.__unparsed === undefined) {
        const r = D("importText", this.__importUrl);
        if (!r.length) return [];
        this.__unparsed = r[0];
      }
      if (this.__unparsed !== undefined) { const t = this.__unparsed; this.__unparsed = undefined; this.__parsed = parseRules(t, this, null); }
      return this.__parsed;
    },
    set(v) { this.__unparsed = undefined; this.__parsed = v; } });
  for (const k of ["HTMLStyleElement", "HTMLLinkElement"])
    if (ifaces[k]) Object.defineProperty(ifaces[k].prototype, "sheet", { configurable: true, get() { return elementSheet(this); } });
  // StyleSheetList: the document's sheets, in tree order, live
  class StyleSheetList {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return this.__items().length; }
    item(i) { return this.__items()[i >>> 0] ?? null; }
    [Symbol.iterator]() { return this.__items().values(); }
  }
  // document.all (the HTML Standard's HTMLAllCollection): the document's
  // elements in tree order, by index, or by id or name (one element, or
  // an HTMLCollection of those), callable (its legacy caller); with
  // [[IsHTMLDDA]] (jsd's __htmlDDA): typeof "undefined", falsy, == null,
  // as browsers' (a page's !v && v !== document.all: YouTube's Polymer
  // Resin, its search results hidden). Without that slot, none (a truthy
  // document.all is old IE's to scripts)
  class HTMLAllCollection {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return this.__els().length; }
    item(nameOrIndex) {
      if (nameOrIndex === undefined) return null;
      const k = String(nameOrIndex), els = this.__els();
      // (an array index: the element there)
      if (/^(0|[1-9][0-9]*)$/.test(k) && +k < 4294967295) return els[+k] ?? null;
      return this.namedItem(k);
    }
    namedItem(name) {
      name = String(name);
      if (name === "") return null;
      const named = () => this.__els().filter(e => e.id === name || (allNamedTags.has(e.localName) && e.namespaceURI === XHTML_NS && e.getAttribute("name") === name));
      const l = named();
      return l.length === 0 ? null : l.length === 1 ? l[0] : collection(HTMLCollection, named, true);
    }
    [Symbol.iterator]() { return this.__els().values(); }
  }
  const allNamedTags = new Set(["a", "button", "embed", "form", "frame", "frameset", "iframe", "img", "input", "map", "meta", "object", "select", "textarea"]);
  const allCollections = new WeakMap();
  const allCollectionOf = doc => {
    const known = allCollections.get(doc);
    if (known) return known;
    const els = () => [...doc.getElementsByTagName("*")];
    const target = function () {};
    // (a function's own length and name: not the collection's)
    delete target.length; delete target.name;
    Object.setPrototypeOf(target, HTMLAllCollection.prototype);
    Object.defineProperty(target, "__els", { value: els });
    const isIndex = k => typeof k === "string" && /^(0|[1-9][0-9]*)$/.test(k);
    const p = new Proxy(target, {
      get(t, k, r) {
        if (isIndex(k)) return els()[+k];
        if (typeof k === "string" && !(k in t)) { const v = HTMLAllCollection.prototype.namedItem.call(r, k); return v === null ? undefined : v; }
        return Reflect.get(t, k, r);
      },
      has(t, k) { return isIndex(k) ? +k < els().length : (k in t) || (typeof k === "string" && HTMLAllCollection.prototype.namedItem.call(p, k) !== null); },
      apply(t, self, args) { return args.length ? HTMLAllCollection.prototype.item.call(p, args[0]) : null; },
    });
    g.__htmlDDA(p);
    allCollections.set(doc, p);
    return p;
  };
  if (typeof g.__htmlDDA === "function") {
    Object.defineProperty(Document.prototype, "all", { configurable: true, enumerable: true, get() { return allCollectionOf(this); } });
    g.HTMLAllCollection = HTMLAllCollection;
  }
  Object.defineProperty(Document.prototype, "styleSheets", { configurable: true, get() {
    if (this.__sheets) return this.__sheets;
    const t = inst(StyleSheetList), doc = this;
    // (the elements, and the sheets they have, kept while the tree does
    // not change: a script polling styleSheets for its link's sheet, as
    // require-css does every 10 ms, asks again only for the sheets not
    // in yet; a link's arrives without a change). Asked at each length
    // and item: jsd remembers both calls below within a run, until the
    // run writes (a loop over sheets and rules, as Google's ads make,
    // walks the tree once, not twice per sheet: mynos-3a9g.81)
    let cache = null;
    Object.defineProperty(t, "__items", { value: () => {
      // (the tree walked again only once it changed: a script's change or
      // the parser's addition; a page reading styleSheets thousands of
      // times a second, as radio24.it's, walked 7700 nodes each time)
      const v = D("domVersion")[0];
      if (!cache || cache.v !== v) {
        const els = [...doc.querySelectorAll("style, link")];
        if (!cache || cache.els.length !== els.length || cache.els.some((e, i) => e !== els[i]))
          cache = { v, els, known: new Map() };
        else cache.v = v;
      }
      const out = [];
      for (const e of cache.els) {
        let s = cache.known.get(e);
        if (!s) { s = elementSheet(e); if (s) cache.known.set(e, s); }
        if (s) out.push(s);
      }
      return out;
    } });
    return (this.__sheets = new Proxy(t, nodeListHandler));
  } });
  // adoptedStyleSheets (DocumentOrShadowRoot: a document's, a shadow
  // root's): constructed sheets only, after its own
  const adoptedDesc = { configurable: true,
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
    } };
  const adoptedMethods = {
    __adoptedChanged() {
      const list = this.__adopted || [];
      for (const s of list) if (s && s.__docs) s.__docs.add(this);
      this.__syncAdopted();
    },
    __syncAdopted() { D("setAdopted", this.__h, ...[...(this.__adopted || [])].filter(Boolean).map(s => s.__text)); },
  };
  for (const C of [Document, ShadowRoot]) {
    Object.defineProperty(C.prototype, "adoptedStyleSheets", Object.assign({ enumerable: true }, adoptedDesc));
    for (const [k, f] of Object.entries(adoptedMethods))
      Object.defineProperty(C.prototype, k, { value: f, configurable: true, writable: true, enumerable: false });
  }
  Object.assign(g, { MediaList, CSSRuleList, CSSRule, CSSGroupingRule, CSSConditionRule, CSSMediaRule, CSSSupportsRule,
    CSSContainerRule, CSSLayerBlockRule, CSSLayerStatementRule, CSSScopeRule, CSSStartingStyleRule, CSSStyleRule, CSSPageRule,
    CSSFontFaceRule, CSSKeyframeRule, CSSKeyframesRule, CSSImportRule, CSSNamespaceRule, CSSCounterStyleRule, CSSPropertyRule,
    StyleSheet, CSSStyleSheet, StyleSheetList });
  // ---- custom elements (the HTML Standard's §4.13): the registry, the
  // elements' states (undefined, failed, uncustomized, custom), upgrades,
  // and the reactions (connected, disconnected, adopted, attribute
  // changed): run before the DOM call that caused them returns (the
  // Standard's CEReactions). Insertions and removals are seen by an
  // internal mutation observer on the document; attribute changes by the
  // attribute methods themselves ----
  const reserved = new Set(["annotation-xml", "color-profile", "font-face", "font-face-src", "font-face-uri", "font-face-format",
    "font-face-name", "missing-glyph"]);
  const pcen = "\\-.0-9_a-z\\u00B7\\u00C0-\\u00D6\\u00D8-\\u00F6\\u00F8-\\u037D\\u037F-\\u1FFF\\u200C\\u200D\\u203F\\u2040" +
    "\\u2070-\\u218F\\u2C00-\\u2FEF\\u3001-\\uD7FF\\uF900-\\uFDCF\\uFDF0-\\uFFFD\\u{10000}-\\u{EFFFF}";
  const customNameRe = new RegExp("^[a-z][" + pcen + "]*-[" + pcen + "]*$", "u");
  const validCustomName = n => customNameRe.test(n) && !reserved.has(n);
  const definitions = new Map(), byConstructor = new Map(), byPrototype = new Map();
  const ALREADY = Symbol("already constructed");
  const whenDefinedMap = new Map();
  let ceObserver = null, defining = false;
  // (the HTML Standard's custom element reactions: each element's own
  // queue of reactions; the reactions stack, an element queue for each
  // [CEReactions] operation running (ceScope), its elements' reactions
  // invoked as it ends; else the backup element queue, in a microtask)
  const ceQueues = [], ceBackup = [];
  const ceIn = new WeakSet();      // custom elements last told they are connected
  let ceBackupQueued = false;
  const ceQueueOf = el => {
    if (!Object.prototype.hasOwnProperty.call(el, "__ceRQ")) Object.defineProperty(el, "__ceRQ", { value: [], writable: true, configurable: true });
    return el.__ceRQ;
  };
  function ceInvoke(q) {
    for (const el of q) {
      const rq = ceQueueOf(el);
      while (rq.length) {
        const [cb, args] = rq.shift();
        try { cb.apply(el, args); } catch (e) { g.reportError(e); }
      }
    }
  }
  function enqueueReaction(el, name, args) {
    const def = el.__ceDef;
    if (!def) return;
    const cb = def.callbacks[name];
    if (!cb) return;
    if (name === "attributeChangedCallback" && !def.observed.has(args[0])) return;
    ceQueueOf(el).push([cb, args]);
    if (ceQueues.length) ceQueues[ceQueues.length - 1].push(el);
    else {
      ceBackup.push(el);
      if (!ceBackupQueued) {
        ceBackupQueued = true;
        g.queueMicrotask(() => { ceBackupQueued = false; ceInvoke(ceBackup.splice(0)); });
      }
    }
  }
  function ceScope(f) {
    ceQueues.push([]);
    try { return f(); } finally { ceInvoke(ceQueues.pop()); }
  }
  // the upgrade of an element by its definition
  Object.defineProperty(Element.prototype, "__is", { configurable: true,
    get() { const r = D("isValue", this.__h); return r.length ? r[0] : null; },
    set(v) { D("setIs", this.__h, String(v)); } });
  const madeCustom = el => { el.__ceState = "custom"; D("ceDefined", el.__h, el.__ceDef && el.__ceDef.formAssociated ? "1" : "0"); };
  function upgradeElement(el, def) {
    if (el.__ceState === "custom" || el.__ceState === "failed" || el.__ceState === "precustomized") return;
    el.__ceDef = def; el.__ceState = "failed";
    for (const a of el.__attrs()) enqueueReaction(el, "attributeChangedCallback", [a.localName, null, a.value, a.namespaceURI]);
    if (el.isConnected) { ceIn.add(el); enqueueReaction(el, "connectedCallback", []); }
    def.stack.push(el);
    let ok = true;
    try {
      const r = Reflect.construct(def.ctor, []);
      if (r !== el) throw new TypeError("a custom element's constructor returned another object");
    } catch (e) {
      ok = false;
      ceQueueOf(el).length = 0;
      g.reportError(e);
    } finally { def.stack.pop(); }
    if (ok) madeCustom(el);
  }
  // the definition for an element: by its local name, or its is value
  function definitionFor(el) {
    if (el.namespaceURI !== XHTML_NS) return null;
    const ln = el.localName, is = el.__is;
    const d = definitions.get(is || ln);
    return d && d.localName === ln ? d : null;
  }
  function tryUpgrade(el) {
    const d = definitionFor(el);
    if (d) upgradeElement(el, d);
  }
  // after a DOM call: the nodes put in the document and taken out (the
  // internal observer's records), their custom elements' reactions
  function ceAfterMutation() {
    if (ceObserver === null || ceBusy) return;
    ceBusy = true;
    // the reactions' own changes: their records too (a few rounds at most)
    try { for (let round = 0; round < 8; round++) {
      const r = D("moTake", ceObserver);
      const [recs] = readRecords(r, 0, Infinity);
      if (!recs.length) break;
      const sel = [...definitions.values()].map(d => d.localName).join(", ");
      const each = (n, f) => {
        if (n.nodeType === 1 && (n.__ceState !== undefined || definitions.has(n.localName) || n.__is)) f(n);
        if (sel && (n.nodeType === 1 || n.nodeType === 11)) for (const e of nodesOf(D("queryAllDeep", n.__h, sel))) f(e);
      };
      // (the records in order, each element told of each change of its
      // connectedness once: a node put in a subtree that is put in the
      // document after is in both records; a node moved, removed then
      // inserted)
      ceScope(() => { for (const rec of recs) {
        for (const n of rec.removedNodes) each(n, e => {
          if (e.__ceState === "custom" && ceIn.has(e)) { ceIn.delete(e); enqueueReaction(e, "disconnectedCallback", []); }
        });
        for (const n of rec.addedNodes) if (n.isConnected) each(n, e => {
          if (e.__ceState === "custom") { if (!ceIn.has(e)) { ceIn.add(e); enqueueReaction(e, "connectedCallback", []); } }
          else tryUpgrade(e);
        });
      } });
    } } finally { ceBusy = false; }
  }
  let ceBusy = false;
  class CustomElementRegistry {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    define(name, ctor, options = {}) {
      name = String(name);
      if (typeof ctor !== "function" || !ctor.prototype) throw new TypeError("define: not a constructor");
      if (!validCustomName(name)) throw new g.DOMException("'" + name + "' is not a valid custom element name", "SyntaxError");
      if (definitions.has(name)) throw new g.DOMException("'" + name + "' is defined already", "NotSupportedError");
      if (byConstructor.has(ctor)) throw new g.DOMException("this constructor is defined already", "NotSupportedError");
      let localName = name;
      const ext = options && options.extends !== undefined ? String(options.extends) : null;
      if (ext !== null) {
        if (validCustomName(ext)) throw new g.DOMException("extends: a custom element", "NotSupportedError");
        const I = interfaceOf(ext.toUpperCase(), "");
        if (I === ifaces.HTMLUnknownElement) throw new g.DOMException("extends: not an HTML element", "NotSupportedError");
        localName = ext;
      }
      if (defining) throw new g.DOMException("a definition is running", "NotSupportedError");
      defining = true;
      let def;
      try {
        const proto = ctor.prototype;
        if (proto === null || (typeof proto !== "object" && typeof proto !== "function")) throw new TypeError("define: the prototype is not an object");
        const callbacks = {};
        for (const k of ["connectedCallback", "disconnectedCallback", "adoptedCallback", "connectedMoveCallback", "attributeChangedCallback"]) {
          const v = proto[k];
          if (v !== undefined) { if (typeof v !== "function") throw new TypeError("define: " + k + " is not a function"); callbacks[k] = v; }
        }
        let observed = new Set();
        if (callbacks.attributeChangedCallback) {
          const o = ctor.observedAttributes;
          if (o !== undefined) observed = new Set(Array.from(o, String));
        }
        const formAssociated = !!ctor.formAssociated;
        if (formAssociated)
          for (const k of ["formAssociatedCallback", "formResetCallback", "formDisabledCallback", "formStateRestoreCallback"]) {
            const v = proto[k];
            if (v !== undefined) { if (typeof v !== "function") throw new TypeError("define: " + k + " is not a function"); callbacks[k] = v; }
          }
        def = { name, localName, ctor, observed, callbacks, formAssociated, stack: [] };
      } finally { defining = false; }
      definitions.set(name, def); byConstructor.set(ctor, def); byPrototype.set(ctor.prototype, def);
      // the reactions start: the document's insertions and removals watched
      // (in shadow trees too: "x", the insertion and removal steps' shadow-including descendants)
      if (ceObserver === null) { ceObserver = D("moNew")[0]; D("moObserve", ceObserver, g.document.__h, "csx", "-"); ceAfter = ceAfterMutation; }
      // the document's elements of this name, its shadow trees' too:
      // upgraded, in shadow-including tree order
      const candidates = ext === null ? nodesOf(D("queryAllDeep", g.document.__h, localName))
        : nodesOf(D("queryAllDeep", g.document.__h, localName + "[is]")).filter(e => e.__is === name || e.getAttribute("is") === name);
      ceScope(() => { for (const e of candidates) { if (ext !== null) e.__is = name; upgradeElement(e, def); } });
      const w = whenDefinedMap.get(name);
      if (w) { whenDefinedMap.delete(name); w.resolve(ctor); }
    }
    get(name) { const d = definitions.get(String(name)); return d ? d.ctor : undefined; }
    getName(ctor) { const d = byConstructor.get(ctor); return d ? d.name : null; }
    whenDefined(name) {
      name = String(name);
      if (!validCustomName(name)) return Promise.reject(new g.DOMException("'" + name + "' is not a valid custom element name", "SyntaxError"));
      const d = definitions.get(name);
      if (d) return Promise.resolve(d.ctor);
      let w = whenDefinedMap.get(name);
      if (!w) { let resolve; const promise = new Promise(r => { resolve = r; }); w = { promise, resolve }; whenDefinedMap.set(name, w); }
      return w.promise;
    }
    upgrade(root) {
      needNode(root, "upgrade");
      // (its shadow-including inclusive descendants, in shadow-including tree order)
      const all = [root].concat(root.nodeType === 1 || root.nodeType === 11 || root.nodeType === 9 ? nodesOf(D("queryAllDeep", root.__h, "*")) : []);
      ceScope(() => { for (const e of all) if (e.nodeType === 1) tryUpgrade(e); });
    }
  }
  g.CustomElementRegistry = CustomElementRegistry;
  {
    internal = true;
    let reg; try { reg = new CustomElementRegistry(); } finally { internal = false; }
    Object.defineProperty(g, "customElements", { configurable: true, enumerable: true, get() { return reg; } });
  }
  // the HTML element constructors: an autonomous custom element's
  // constructor (new MyElement(), or an upgrade's construction)
  customConstruct = function (obj) {
    const def = byPrototype.get(Object.getPrototypeOf(obj));
    if (!def) throw new TypeError("Illegal constructor");
    if (def.stack.length === 0) {
      // new: an element made for it, in the window's document
      adoptObject(obj, D("create", g.document.__h, def.localName));
      if (def.localName !== def.name) obj.__is = def.name;
      obj.__ceDef = def; madeCustom(obj);
      return obj;
    }
    const el = def.stack[def.stack.length - 1];
    if (el === ALREADY) throw new TypeError("this element is constructed already");
    Object.setPrototypeOf(el, Object.getPrototypeOf(obj));
    def.stack[def.stack.length - 1] = ALREADY;
    return el;
  };
  // createElement: a defined autonomous element constructed at once (its
  // result checked); an undefined custom name's element "undefined"; a
  // customized built-in (is) upgraded
  const plainCreate = Document.prototype.createElement;
  Document.prototype.createElement = function (local, options) {
    local = String(local);
    const is = options && typeof options === "object" && options.is !== undefined ? String(options.is) : null;
    const name = this.contentType === "text/html" ? local.toLowerCase() : local;
    const def = definitions.get(name);
    if (def && def.localName === name && this === g.document) {
      const el = new def.ctor();
      if (!(el instanceof HTMLElement) || el.hasAttributes() || el.hasChildNodes() || el.parentNode !== null
          || el.ownerDocument !== this || el.localName !== name)
        throw new g.DOMException("the custom element's constructor broke the rules", "NotSupportedError");
      return el;
    }
    const el = plainCreate.call(this, local, options);
    if (el.namespaceURI === XHTML_NS) {
      if (is !== null) {
        el.__is = is;
        const d = definitions.get(is);
        if (d && d.localName === el.localName && this === g.document) ceScope(() => upgradeElement(el, d));
      } else if (validCustomName(el.localName)) el.__ceState = "undefined";
    }
    return el;
  };
  // attribute changes, however made (setAttribute, Attr's value, a
  // reflected property...): the attribute operations themselves (D)
  ceAttrBefore = (op, a) => {
    const el = objects.get(a[0]);
    if (!el || el.__ceState !== "custom" || !el.__ceDef.observed.size) return null;
    let ns = null, local;
    if (op === "setAttrNS" || op === "removeAttrNS") {
      ns = a[1] === "" ? null : a[1];
      local = op === "removeAttrNS" ? a[2] : String(a[2]).replace(/^[^:]*:/, "");
    } else {
      const r = D("getAttrNode", a[0], a[1]);
      if (r.length) { ns = r[0] || null; local = r[2]; }
      else local = el.namespaceURI === XHTML_NS && el.ownerDocument && el.ownerDocument.contentType === "text/html" ? String(a[1]).toLowerCase() : String(a[1]);
    }
    if (!el.__ceDef.observed.has(local)) return null;
    const old = D("getAttrNS", a[0], ns ?? "", local);
    return [el, ns, local, old.length ? old[0] : null];
  };
  ceAttrAfter = ([el, ns, local, old]) => {
    const r = D("getAttrNS", el.__h, ns ?? "", local), now = r.length ? r[0] : null;
    if (old !== null || now !== null) ceScope(() => enqueueReaction(el, "attributeChangedCallback", [local, old, now, ns]));
  };
  // cloning: the copies' custom elements upgraded before it returns
  for (const [C, m] of [[Node, "cloneNode"], [Document, "importNode"]]) {
    const f = C.prototype[m];
    C.prototype[m] = function (...a) {
      const out = f.apply(this, a);
      if (definitions.size && out && (out.nodeType === 1 || out.nodeType === 11)) {
        ceScope(() => { for (const e of [out, ...nodesOf(D("queryAll", out.__h, "*"))]) if (e.nodeType === 1) tryUpgrade(e); });
      }
      return out;
    };
  }
  // adoptNode: adoptedCallback for the custom elements moved
  {
    const f = Document.prototype.adoptNode;
    Document.prototype.adoptNode = function (n) {
      const old = n.ownerDocument;
      const out = f.call(this, n);
      if (old !== this && definitions.size) {
        const els = n.nodeType === 1 || n.nodeType === 11 ? [n, ...nodesOf(D("queryAll", n.__h, "*"))] : [];
        ceScope(() => { for (const e of els) if (e.__ceState === "custom") enqueueReaction(e, "adoptedCallback", [old, this]); });
      }
      return out;
    };
  }
  // ---- ARIA's reflection (ARIAMixin): role and the aria-* attributes, as
  // nullable strings, on elements and on ElementInternals ----
  const ariaNames = ["Atomic", "AutoComplete", "BrailleLabel", "BrailleRoleDescription", "Busy", "Checked", "ColCount",
    "ColIndex", "ColIndexText", "ColSpan", "Current", "Description", "Disabled", "Expanded", "HasPopup", "Hidden", "Invalid",
    "KeyShortcuts", "Label", "Level", "Live", "Modal", "MultiLine", "MultiSelectable", "Orientation", "Placeholder", "PosInSet",
    "Pressed", "ReadOnly", "Relevant", "Required", "RoleDescription", "RowCount", "RowIndex", "RowIndexText", "RowSpan",
    "Selected", "SetSize", "Sort", "ValueMax", "ValueMin", "ValueNow", "ValueText"];
  const ariaAttr = n => "aria-" + n.toLowerCase();
  for (const n of ariaNames)
    Object.defineProperty(Element.prototype, "aria" + n, { configurable: true, enumerable: true,
      get() { return this.getAttribute(ariaAttr(n)); },
      set(v) { if (v === null) this.removeAttribute(ariaAttr(n)); else this.setAttribute(ariaAttr(n), String(v)); } });
  // ---- ElementInternals (custom elements' own: form association,
  // validity, states, default ARIA semantics) ----
  class CustomStateSet {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); this.__set = new Set(); }
    get size() { return this.__set.size; }
    add(v) { this.__set.add(String(v)); return this; }
    delete(v) { return this.__set.delete(String(v)); }
    has(v) { return this.__set.has(String(v)); }
    clear() { this.__set.clear(); }
    forEach(f, t) { for (const v of this.__set) f.call(t, v, v, this); }
    values() { return this.__set.values(); } keys() { return this.__set.values(); } entries() { return this.__set.entries(); }
    [Symbol.iterator]() { return this.__set.values(); }
  }
  const validityFlags = ["valueMissing", "typeMismatch", "patternMismatch", "tooLong", "tooShort", "rangeUnderflow",
    "rangeOverflow", "stepMismatch", "badInput", "customError"];
  class ElementInternals {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    __fa() { if (!this.__el.__ceDef || !this.__el.__ceDef.formAssociated) throw new g.DOMException("not a form-associated custom element", "NotSupportedError"); }
    get shadowRoot() { const r = this.__el.__shadow; return r || null; }
    setFormValue(value, state) { this.__fa(); this.__value = value; this.__state = state === undefined ? value : state; }
    get form() { this.__fa(); return one(D("formOwner", this.__el.__h)); }
    setValidity(flags = {}, message, anchor) {
      this.__fa();
      const any = validityFlags.some(f => flags[f]);
      if (any && (message === undefined || message === "")) throw new TypeError("setValidity: a message is needed");
      this.__flags = Object.assign({}, flags); this.__message = any ? String(message) : "";
    }
    get willValidate() { this.__fa(); return !this.__el.hasAttribute("disabled") && !this.__el.hasAttribute("readonly"); }
    get validity() {
      this.__fa();
      const f = this.__flags || {}, out = {};
      for (const k of validityFlags) out[k] = !!f[k];
      out.valid = !validityFlags.some(k => out[k]);
      return Object.freeze(out);
    }
    get validationMessage() { this.__fa(); return this.__message || ""; }
    checkValidity() {
      this.__fa();
      if (this.validity.valid) return true;
      this.__el.dispatchEvent(new Event("invalid", { cancelable: true }));
      return false;
    }
    reportValidity() { return this.checkValidity(); }
    get labels() { this.__fa(); const id = this.__el.id; return id ? this.__el.ownerDocument.querySelectorAll("label[for=\"" + CSS.escape(id) + "\"]") : list([]); }
    get states() { if (!this.__states) { internal = true; try { this.__states = new CustomStateSet(); } finally { internal = false; } } return this.__states; }
    get role() { return this.__role ?? null; } set role(v) { this.__role = v === null ? null : String(v); }
  }
  for (const n of ariaNames)
    Object.defineProperty(ElementInternals.prototype, "aria" + n, { configurable: true, enumerable: true,
      get() { return (this.__aria || {})[n] ?? null; },
      set(v) { (this.__aria || (this.__aria = {}))[n] = v === null ? null : String(v); } });
  HTMLElement.prototype.attachInternals = function () {
    if (this.__is) throw new g.DOMException("attachInternals: a customized built-in", "NotSupportedError");
    const def = definitions.get(this.localName);
    if (!def || def.localName !== this.localName) throw new g.DOMException("attachInternals: not a custom element", "NotSupportedError");
    if (def.ctor.disabledFeatures && Array.from(def.ctor.disabledFeatures).includes("internals"))
      throw new g.DOMException("attachInternals: internals are disabled", "NotSupportedError");
    if (this.__internals) throw new g.DOMException("attachInternals: attached already", "NotSupportedError");
    const st = this.__ceState;
    if (st !== "custom" && !def.stack.includes(this) && !(def.stack.length && def.stack[def.stack.length - 1] === ALREADY))
      throw new g.DOMException("attachInternals: not constructed yet", "NotSupportedError");
    internal = true;
    let i; try { i = new ElementInternals(); } finally { internal = false; }
    i.__el = this;
    this.__internals = i;
    return i;
  };
  Object.assign(g, { ElementInternals, CustomStateSet });
  // ---- focus (the HTML Standard's §6.6): a document's focused element,
  // the focus update steps' events (blur and focusout at the old, focus
  // and focusin at the new, each the other's relatedTarget), focusable
  // areas, tabIndex; Ariadne told (its keys go there; :focus) ----
  const retargetTo = (a, b) => shadows > 0 ? retarget(a, b) : a;
  const focusableByDefault = el => {
    const ln = el.localName;
    if (el.namespaceURI === XHTML_NS) {
      if (ln === "a" || ln === "area") return el.hasAttribute("href");
      if (["button", "select", "textarea", "iframe", "embed", "object"].includes(ln)) return true;
      if (ln === "input") return (el.getAttribute("type") || "").toLowerCase() !== "hidden";
      if (ln === "summary") { const p = el.parentElement; return !!p && p.localName === "details" && p.querySelector("summary") === el; }
    }
    if (el.namespaceURI === SVG_NS && ln === "a") return el.hasAttribute("href") || el.hasAttribute("xlink:href");
    const ce = el.getAttribute("contenteditable");
    return ce !== null && ce.toLowerCase() !== "false";
  };
  const disabledControl = el => el.namespaceURI === XHTML_NS && el.hasAttribute("disabled")
    && ["button", "input", "select", "textarea", "optgroup", "option", "fieldset"].includes(el.localName);
  // inert (HTML 6.3): inside an inert subtree (the flat tree), or blocked
  // by a modal dialog (not inside the topmost one); not a focusable area
  function inert(el) {
    for (let n = el; n; n = n.assignedSlot || n.parentNode || n.host)
      if (n.nodeType === 1 && n.hasAttribute("inert")) return true;
    const blocking = g.__blockingDialog && g.__blockingDialog();
    if (blocking) {
      for (let n = el; n; n = n.assignedSlot || n.parentNode || n.host) if (n === blocking) return false;
      return true;
    }
    return false;
  }
  function focusable(el) {
    if (!el || el.nodeType !== 1 || !el.isConnected || disabledControl(el) || inert(el)) return false;
    const ti = el.getAttribute("tabindex");
    if (!(ti !== null && /^\s*[-+]?\d+/.test(ti)) && !focusableByDefault(el)) return false;
    // being rendered (a box)
    return el.getRootNode({ composed: true }) === g.document ? !!boxOf(el) || el.localName === "area" : true;
  }
  function fireFocus(target, type, related, bubbles) {
    target.dispatchEvent(new FocusEvent(type, { bubbles, composed: true, relatedTarget: related, view: g }));
  }
  // the focus update steps: from the old focused element to the new one (or none)
  function focusUpdate(doc, el) {
    const old = doc.__focused && doc.__focused.isConnected ? doc.__focused : null;
    // (already its document's focused element: no events, but the window
    // told, the system's focus moving to this document: a framed editor
    // focusing its body again, CKEditor's after a toolbar button)
    if (old === el) { if (el) try { D("setFocus", doc.__h, el.__h); } catch (e) {} return; }
    doc.__focused = el;
    D("setFocus", doc.__h, el ? el.__h : "");
    if (old) { fireFocus(old, "blur", el, false); fireFocus(old, "focusout", el, true); }
    if (el && doc.__focused === el) { fireFocus(el, "focus", old, false); fireFocus(el, "focusin", old, true); }
  }
  // a shadow host that delegates focus: its first focusable descendant
  const delegate = el => {
    const r = el.__shadow;
    if (!r || !r.delegatesFocus) return null;
    for (const c of r.querySelectorAll("*")) if (focusable(c)) return c;
    return null;
  };
  const focusMixin = {
    focus(options = {}) {
      let el = this;
      if (!focusable(el)) { el = delegate(this); if (!el) return; }
      const doc = el.ownerDocument;
      if (!doc) return;
      focusUpdate(doc, el);
      // (scrolled to it only if it is not in view: centered then)
      if (!(options && options.preventScroll)) { try { scrollToShow(el, "if-needed"); } catch (e) {} }
    },
    blur() {
      const doc = this.ownerDocument;
      if (doc && doc.__focused === this) focusUpdate(doc, null);
    },
  };
  for (const C of [HTMLElement, SVGElement, g.MathMLElement].filter(Boolean)) {
    Object.assign(C.prototype, focusMixin);
    Object.defineProperty(C.prototype, "tabIndex", { configurable: true, enumerable: true,
      get() {
        const v = parseInt(this.getAttribute("tabindex"), 10);
        if (!Number.isNaN(v)) return v;
        return focusableByDefault(this) ? 0 : -1;
      },
      set(v) { this.setAttribute("tabindex", String(v | 0)); } });
  }
  Document.prototype.hasFocus = function () { return this === g.document; };
  // the window's own: the user's click on a control (Ariadne): focused
  // there (""): nothing
  // the user pressed the main button (HTML's focus on a mousedown, its
  // default action): the pressed element's nearest focusable
  // shadow-including inclusive ancestor focused (a host that delegates
  // focus: its first focusable descendant); none: the viewport (the
  // focused element blurred)
  g.__focusTo = function (h) {
    let el = h ? one(D("node", h)) : null;
    while (el && !focusable(el)) {
      const d = delegate(el);
      if (d) { el = d; break; }
      const p = el.parentNode;
      el = p && p.nodeType === 11 && p.host ? p.host : (p && p.nodeType === 1 ? p : null);
    }
    focusUpdate(g.document, el);
  };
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
  // <body>'s and <frameset>'s handlers that are the window's
  const windowReflecting = new Set(["blur", "error", "focus", "load", "resize", "scroll", "afterprint", "beforeprint",
    "beforeunload", "hashchange", "languagechange", "message", "messageerror", "offline", "online", "pagehide",
    "pagereveal", "pageshow", "pageswap", "popstate", "rejectionhandled", "storage", "unhandledrejection", "unload"]);
  // a <body onload="...">: compiled (once per text), as the window's handler
  const bodyCompiled = new Map();
  function bodyHandler(type) {
    const d = g.document, b = d && d.body;
    if (!b || !(b.localName === "body" || b.localName === "frameset") || sandboxed("scripts")) return null;
    const code = b.getAttribute("on" + type);
    if (code === null) return null;
    const key = type + "\u0000" + code;
    if (!bodyCompiled.has(key)) {
      let f = null;
      try { f = new RealFunction("event", code); } catch (e) { g.reportError(e); }
      bodyCompiled.set(key, f);
    }
    return bodyCompiled.get(key);
  }
  const handler = name => ({ configurable: true, enumerable: true,
    get() { return (this.__on && this.__on[name]) || null; },
    set(v) { (this.__on || (this.__on = {}))[name] = typeof v === "function" ? v : null; } });
  for (const h of handlerNames) {
    for (const C of [Element, Document]) Object.defineProperty(C.prototype, "on" + h, handler(h));
    // <body>'s and <frameset>'s Window-reflecting ones: the window's (below)
    if (!Object.getOwnPropertyDescriptor(g, "on" + h)) Object.defineProperty(g, "on" + h, handler(h));
  }
  for (const h of windowHandlers) if (!Object.getOwnPropertyDescriptor(g, "on" + h)) Object.defineProperty(g, "on" + h, handler(h));
  for (const name of ["HTMLBodyElement", "HTMLFrameSetElement"]) {
    const C = ifaces[name];
    if (!C) continue;
    for (const h of windowReflecting) Object.defineProperty(C.prototype, "on" + h, { configurable: true, enumerable: true,
      get() { const w = this.ownerDocument && this.ownerDocument.defaultView; return w && w.document === this.ownerDocument ? w["on" + h] : null; },
      set(v) { const w = this.ownerDocument && this.ownerDocument.defaultView; if (w && w.document === this.ownerDocument) w["on" + h] = v; } });
  }
  for (const h of ["readystatechange", "visibilitychange", "fullscreenchange", "fullscreenerror", "pointerlockchange", "pointerlockerror", "freeze", "resume"])
    Object.defineProperty(Document.prototype, "on" + h, handler(h));
  // Screen, its orientation; the visual viewport; the window's bars
  class ScreenOrientation extends EventTarget {
    get type() { const v = view(); return v.w >= v.h ? "landscape-primary" : "portrait-primary"; }
    get angle() { return 0; }
    lock() { return Promise.reject(new g.DOMException("screen.orientation.lock: not here", "NotSupportedError")); }
    unlock() {}
  }
  // (CSSOM View: the screen's size, the display's as the window knows it
  // (else the viewport's); its available area the same, the system's bars
  // not known to Ariadne)
  const screenInfo = () => D("screenInfo").map(Number);
  class Screen extends EventTarget {
    get width() { return screenInfo()[0] || view().w; } get height() { return screenInfo()[1] || view().h; }
    get availWidth() { return screenInfo()[0] || view().w; } get availHeight() { return screenInfo()[1] || view().h; }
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
  Object.assign(g, { NodeList, HTMLCollection, HTMLFormControlsCollection, RadioNodeList, CharacterData, Comment, CDATASection, ProcessingInstruction, DocumentType,
    DocumentFragment, NodeFilter, TreeWalker, NodeIterator, AbstractRange, Range, StaticRange, Selection, FontFace, FontFaceSet,
    Screen, ScreenOrientation, VisualViewport, BarProp, XMLSerializer, DOMTokenList, CSS });
  g.screen = new Screen();
  g.visualViewport = new VisualViewport();
  for (const b of ["locationbar", "menubar", "personalbar", "scrollbars", "statusbar", "toolbar"]) g[b] = new BarProp();
  Object.defineProperty(g, "length", { configurable: true, enumerable: true, get() { return g.document ? g.document.getElementsByTagName("iframe").length : 0; } });
  if (g.name === undefined) g.name = "";
  Object.assign(g, { screenX: 0, screenY: 0, screenLeft: 0, screenTop: 0, status: "", originAgentCluster: false });
  if (!("frameElement" in g)) g.frameElement = null;
  // window.focus() (the HTML Standard's): its document focused, its focused
  // element again (else its body, the viewport's stand-in), which tells the
  // window its keys go here (a framed editor's focus(): CKEditor's)
  g.focus = function () {
    const d = g.document;
    if (!d || !d.__h) return;
    const el = d.__focused && d.__focused.isConnected ? d.__focused : d.body;
    if (el) try { D("setFocus", d.__h, el.__h); } catch (e) {}
  };
  Object.assign(g, { stop() {
      // (stop document loading: the navigation this page asked for, not
      // begun yet, dropped; the Navigation API's ongoing one aborted)
      D("stopNavigation");
      if (typeof g.__abortNavigation === "function") g.__abortNavigation();
    }, blur() {}, close() {}, moveTo() {}, moveBy() {}, resizeTo() {}, resizeBy() {},
                     print() {}, captureEvents() {}, releaseEvents() {} });

  class ResizeObserver { constructor() {} observe() {} unobserve() {} disconnect() {} }
  // MutationObserver (the DOM Standard's §4.3): registrations and records
  // are Ariadne's (Nodes: every change of the tree makes its records); the
  // callbacks called in a microtask after changes, in the observers' order
  class MutationRecord {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
  }
  slotted(MutationRecord, ["type", "target", "addedNodes", "removedNodes", "previousSibling", "nextSibling",
                           "attributeName", "attributeNamespace", "oldValue"]);
  // records from the operation's strings, from index i: [records, next index]
  function readRecords(r, i, n) {
    const out = [];
    const node = j => r[j] === "" ? null : wrap(r[j], r[j + 1], r[j + 2]);
    const opt = v => v[0] === "1" ? v.slice(1) : null;
    for (let k = 0; k < n && i < r.length; k++) {
      internal = true;
      let rec; try { rec = new MutationRecord(); } finally { internal = false; }
      const def = (name, value) => { rec[name] = value; };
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
  g.IntersectionObserver = IntersectionObserver; g.IntersectionObserverEntry = IntersectionObserverEntry; g.ResizeObserver = ResizeObserver; g.MutationObserver = MutationObserver;
  g.Headers = Headers; g.Response = Response; g.XMLHttpRequest = XMLHttpRequest;
  g.URLSearchParams = URLSearchParams; g.FormData = FormData; g.AbortController = AbortController; g.AbortSignal = AbortSignal;

  g.window = g; g.self = g; g.top = g; g.parent = g; g.frames = g;
  // window.external (the HTML Standard's: obsolete, its methods do nothing)
  const ExternalI = opaqueInterface("External");
  ExternalI.prototype.AddSearchProvider = function () {};
  ExternalI.prototype.IsSearchProviderInstalled = function () {};
  Object.defineProperty(g, "external", { configurable: true, enumerable: true, value: Object.create(ExternalI.prototype) });
  // the window's named properties (the HTML Standard's): getters on an
  // object between the window and EventTarget's prototype (its own
  // properties win), refreshed when the tree changed: before the page's
  // scripts, timers, events
  const windowProps = Object.create(EventTarget.prototype);
  // (WebIDL: the window's prototype Window.prototype, then the named
  // properties' object, then EventTarget's; Window not constructible)
  const Window = function Window() { throw new TypeError("Illegal constructor"); };
  Window.prototype = Object.create(windowProps, {
    constructor: { value: Window, writable: true, configurable: true },
    [Symbol.toStringTag]: { value: "Window", configurable: true } });
  Object.setPrototypeOf(Window, EventTarget);
  Object.defineProperty(Window, "prototype", { writable: false, enumerable: false, configurable: false });
  Object.setPrototypeOf(g, Window.prototype);
  g.Window = Window;
  let namesAt = -1;
  const namedNow = new Set();
  const defineNamed = n => {
      if (namedNow.has(n) || Object.prototype.hasOwnProperty.call(g, n) || n in EventTarget.prototype) return;
      // (WebIDL: a named property behaves as a writable data property: an
      // assignment makes the window's own, which shadows it)
      Object.defineProperty(windowProps, n, { configurable: true, enumerable: false, get() {
        // (a child navigable's target name: its window, before any element
        // of that name: the HTML Standard's named access on the Window; the
        // first frame of that name, only if its document is same origin
        // with this window: a real window of this runtime, not a proxy)
        const f = one(D("namedFrame", g.document.__h, n));
        if (f) { const w = f.contentWindow; if (w && !crossOriginWindows.has(w) && w.__ctxId !== undefined) return w; }
        const r = nodesOf(D("namedGet", g.document.__h, n));
        return r.length === 0 ? undefined : r.length === 1 ? r[0] : collection(HTMLCollection, () => r, false);
      }, set(v) {
        Object.defineProperty(this === windowProps ? g : this, n, { value: v, writable: true, enumerable: true, configurable: true });
      } });
      namedNow.add(n);
  };
  g.__refreshNames = function () {
    if (namesAt === clock.n || !g.document) return;
    namesAt = clock.n;
    const names = new Set(D("namedProps", g.document.__h));
    for (const n of namedNow) if (!names.has(n)) { delete windowProps[n]; namedNow.delete(n); }
    for (const n of names) defineNamed(n);
  };
  // a change's names, at once: those of what it inserted, or of the element
  // whose id, name or content it set (a name it took away goes at the next
  // refresh, before the next script, timer or event)
  namesAdded = (op, a) => {
    if (!g.document) return;
    const within = h => {
      // (a text node, a comment: no names)
      const o = objects.get(h);
      if (o && o.nodeType !== 1 && o.nodeType !== 11) return;
      for (const n of D("namedProps", h)) defineNamed(n);
    };
    if (op === "insert" || op === "replaceChild") within(a[1]);
    else if (op === "setHtml") within(a[0]);
    else if ((op === "setAttr" || op === "setAttrNS") && /^(id|name)$/.test(String(op === "setAttr" ? a[1] : a[2]))) within(a[0]);
    else if (op === "insertHtml" || op === "replaceAll") { namesAt = -1; g.__refreshNames(); }
  };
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
  // (Ariadne's User-Agent, its requests': loader.ml's user_agent; the
  // processor, uname's)
  let uaInfo = null;
  const uaOf = () => uaInfo || (uaInfo = D("userAgent"));
  // navigator.clipboard (the Clipboard API's text): written at any time,
  // read only during the user's activation
  const asyncClipboard = Object.freeze({
    writeText(t) { try { D("clipboardWrite", String(t)); return Promise.resolve(); } catch (e) { return Promise.reject(e); } },
    readText() {
      let active = false;
      try { active = D("activation")[1] === "1"; } catch (e) {}
      if (!active) return Promise.reject(new g.DOMException("readText: no user activation", "NotAllowedError"));
      try { return Promise.resolve(D("clipboardRead")[0] || ""); } catch (e) { return Promise.reject(e); }
    },
    write() { return Promise.reject(new g.DOMException("clipboard.write: only text", "NotAllowedError")); },
    read() { return Promise.reject(new g.DOMException("clipboard.read: only text", "NotAllowedError")); },
  });
  class Navigator {
    get clipboard() { return asyncClipboard; }
    get userAgent() { return uaOf()[0]; }
    get appCodeName() { return "Mozilla"; }
    get appName() { return "Netscape"; }
    // (the HTML Standard's navigator compatibility mode: Gecko's, as the
    // User-Agent's tokens say: appVersion, productSub, oscpu)
    get appVersion() { return "5.0 (X11)"; }
    get product() { return "Gecko"; }
    get productSub() { return "20100101"; }
    get vendor() { return ""; }
    get vendorSub() { return ""; }
    get platform() { return "MyNOS " + uaOf()[1]; }
    get oscpu() { return "MyNOS " + uaOf()[1]; }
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
    // Media Capabilities (W3C): decoding, as mediad does it (in software:
    // smooth up to 480p at 30 frames a second, not power efficient)
    get mediaCapabilities() { return mediaCaps || (mediaCaps = Object.create(MediaCapabilitiesI.prototype)); }
    get userActivation() {
      const a = D("activation");
      const u = Object.create(UserActivationI.prototype);
      Object.defineProperties(u, { hasBeenActive: { value: a[0] === "1", enumerable: true }, isActive: { value: a[1] === "1", enumerable: true } });
      return u;
    }
    get plugins() { return makePluginArray([]); }
    get mimeTypes() { return makeMimeTypeArray([]); }
    javaEnabled() { return false; }
    sendBeacon(url, data) {
      const u = new URL(String(url), (g.document && g.document.baseURI) || g.location.href).href;
      const b = extractBody(data);
      g.setTimeout(() => { try { request("POST", u, withType(null, b), b ? b.bytes : null, "no-cors"); } catch (e) {} }, 0);
      return true;
    }
  }
  g.Navigator = Navigator;
  let mediaCaps = null;
  const MediaCapabilitiesI = opaqueInterface("MediaCapabilities");
  // (a valid media MIME type with one codec at most: video/, audio/)
  const mcType = (t, kind) => {
    const m = /^\s*([a-z]+)\/([a-z0-9.+-]+)\s*(;.*)?$/i.exec(String(t));
    if (!m || m[1].toLowerCase() !== kind) return null;
    const c = /;\s*codecs\s*=\s*(?:"([^"]*)"|([^;]*))/i.exec(m[3] || "");
    if (c && (c[1] !== undefined ? c[1] : c[2]).split(",").length > 1) return null;
    return m;
  };
  Object.assign(MediaCapabilitiesI.prototype, {
    decodingInfo(config) {
      return new Promise((resolve, reject) => {
        const bad = m => reject(new TypeError("decodingInfo: " + m));
        if (!config || typeof config !== "object") return bad("not a configuration");
        if (!["file", "media-source", "webrtc"].includes(config.type)) return bad("its type");
        if (!config.video && !config.audio) return bad("neither audio nor video");
        let supported = true, smooth = true;
        const playable = t => {
          if (config.type === "media-source") return MediaSource.isTypeSupported(t);
          try { return D("mediaCanPlay", t)[0] !== ""; } catch (e) { return false; }
        };
        if (config.video) {
          const v = config.video;
          if (!mcType(v.contentType, "video")) return bad("the video's contentType");
          for (const k of ["width", "height", "bitrate"]) if (!(Number(v[k]) > 0) && v[k] !== 0) return bad("the video's " + k);
          const fps = Number(v.framerate);
          if (!(fps > 0) || !isFinite(fps)) return bad("the video's framerate");
          if (!playable(v.contentType)) supported = false;
          if (Number(v.width) * Number(v.height) * fps > 854 * 480 * 30) smooth = false;
        }
        if (config.audio) {
          if (!mcType(config.audio.contentType, "audio")) return bad("the audio's contentType");
          if (!playable(config.audio.contentType)) supported = false;
        }
        resolve({ supported, smooth: supported && smooth, powerEfficient: false, configuration: config });
      });
    },
    encodingInfo(config) {
      return Promise.resolve({ supported: false, smooth: false, powerEfficient: false, configuration: config });
    } });
  g.navigator = new Navigator();
  g.clientInformation = g.navigator;
  g.devicePixelRatio = 1;
  // (CSSOM View: outerWidth, outerHeight the browser window's, its tabs
  // and toolbar with the viewport; the window's own size, else the
  // viewport's)
  for (const [k, f] of [["innerWidth", v => v.w], ["innerHeight", v => v.h], ["outerWidth", v => screenInfo()[2] || v.w],
                        ["outerHeight", v => screenInfo()[3] || v.h], ["scrollX", v => v.sx], ["scrollY", v => v.sy],
                        ["pageXOffset", v => v.sx], ["pageYOffset", v => v.sy]])
    Object.defineProperty(g, k, { get: () => f(view()), configurable: true });
  // getComputedStyle: the cascade's computed values (the browser's)
  g.getComputedStyle = function (el, pseudo) {
    if (!isElementObject(el)) throw new TypeError("getComputedStyle: not an Element");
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
    constructor(back) { Object.defineProperty(this, "__b", { value: back, configurable: true }); }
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
  // (an opaque origin's, a sandboxed document's without allow-same-origin:
  // no storage, a SecurityError)
  for (const [k, v] of [["localStorage", local], ["sessionStorage", session]]) {
    const store = storageProxy(new Storage(v));
    Object.defineProperty(g, k, { configurable: true, enumerable: true, get() {
      if (sandboxed("origin")) throw new g.DOMException(k + ": an opaque origin's document", "SecurityError");
      return store; } });
  }
  // (alert, confirm, prompt: nothing shown; a sandboxed document's without
  // allow-modals, not even logged)
  g.alert = m => { if (!sandboxed("modals")) console.log("alert: " + m); };
  g.confirm = () => false; g.prompt = () => null;
  g.scrollTo = g.scroll = function (x, y) {
    // (options: what is not given stays)
    if (typeof x === "object" && x) { const v = view(); y = x.top === undefined ? v.sy : x.top; x = x.left === undefined ? v.sx : x.left; }
    D("scrollTo", String(Math.round(+x || 0)), String(Math.round(+y || 0)));
  };
  g.scrollBy = function (dx, dy) {
    if (typeof dx === "object" && dx) { dy = dx.top; dx = dx.left; }
    const v = view(); g.scrollTo(v.sx + (+dx || 0), v.sy + (+dy || 0));
  };
  g.__readyState = "loading";

  g.__init = function (url, width, height, sid, framed, parentCtx, frameHandle, frameName) {
    g.__sid = String(sid);
    // a frame's window.name: its browsing context's name, its iframe's name
    // when its navigable was made (the HTML Standard)
    if (framed && typeof frameName === "string") g.name = frameName;
    // in a frame: its parent and the top, a same-origin parent's real
    // window (a realm of this runtime), else proxies; its iframe element,
    // the parent's, if it may see it
    if (framed) {
      const p = parentCtx >= 0 && typeof g.__realmGlobal === "function" ? g.__realmGlobal(parentCtx) : undefined;
      if (p) {
        g.parent = p; g.top = p.top;
        // one agent: one tree clock (the live collections' caches)
        if (p.__clock) clock = p.__clock;
        if (p.__treeClock) treeClock = p.__treeClock;
        Object.defineProperty(g, "frameElement", { configurable: true, get() { return frameHandle ? p.__nodeObject(frameHandle) : null; } });
      } else {
        g.parent = proxyFor("parent"); g.top = proxyFor("top");
        g.frameElement = null;
      }
    }
    // ---- navigating (the HTML Standard's 7.4): the document's session
    // history entries, shared by History and the Navigation API (7.2.6):
    // each its URL, its classic history state, its navigation API state,
    // its key and id. A navigation fires navigate at window.navigation
    // first (cancelable, interceptable: a same-origin one made
    // same-document by its handlers); a change of the fragment alone, a
    // pushState or replaceState, a traversal among these entries stay in
    // the page; another URL Ariadne loads (after this run) ----
    let here = new URL(url);
    const uuid = () => g.crypto && g.crypto.randomUUID ? g.crypto.randomUUID()
      : Math.random().toString(16).slice(2) + Date.now().toString(16);
    const newEntry = (u, state, navState, key) => ({ url: u.href, state, navState, key: key || uuid(), id: uuid(), obj: null, gone: false });
    const entries = [newEntry(here, null, undefined)];
    let at = 0;
    const sameOrigin = u => u.origin === here.origin || (here.origin === "null" && u.href.split("#")[0] === here.href.split("#")[0]);
    // (StructuredSerializeForStorage: a copy kept; the caller's errors its own)
    const serialize = v => v === undefined ? undefined : g.structuredClone(v);
    const deferred = () => { let res, rej; const p = new Promise((a, b) => { res = a; rej = b; }); p.catch(() => {}); return { p, res, rej }; };

    class NavigationHistoryEntry extends EventTarget {
      constructor() { super(); if (!internal) throw new TypeError("Illegal constructor"); }
      get url() { return this.__e.url; }
      get key() { return this.__e.gone ? "" : this.__e.key; }
      get id() { return this.__e.gone ? "" : this.__e.id; }
      get index() { return entries.indexOf(this.__e); }
      get sameDocument() { return entries.includes(this.__e); }
      getState() { const s = this.__e.navState; return s === undefined ? undefined : g.structuredClone(s); }
    }
    const entryObj = e => {
      if (e.obj) return e.obj;
      internal = true;
      try { e.obj = new NavigationHistoryEntry(); } finally { internal = false; }
      Object.defineProperty(e.obj, "__e", { value: e });
      return e.obj;
    };
    // entries gone (forward ones a push cut off, one replaced): disposed
    const dispose = list => {
      for (const e of list) {
        e.gone = true;
        if (e.obj) { const ev = new Event("dispose"); ev.__byUser = true; e.obj.dispatchEvent(ev); }
      }
    };
    class NavigationDestination {
      constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
      get url() { return this.__d.url; }
      get key() { return this.__d.key; }
      get id() { return this.__d.id; }
      get index() { return this.__d.index; }
      get sameDocument() { return this.__d.sameDocument; }
      getState() { const s = this.__d.navState; return s === undefined ? undefined : g.structuredClone(s); }
    }
    const destinationOf = d => {
      internal = true;
      let o; try { o = new NavigationDestination(); } finally { internal = false; }
      Object.defineProperty(o, "__d", { value: d });
      return o;
    };
    class NavigateEvent extends Event {
      constructor(type, init) {
        super(type, init);
        if (!init || init.navigationType === undefined || init.destination === undefined)
          throw new TypeError("NavigateEvent: navigationType and destination are needed");
        if (!["push", "replace", "reload", "traverse"].includes(init.navigationType))
          throw new TypeError("NavigateEvent: no such navigationType");
        if (!(init.destination instanceof NavigationDestination)) throw new TypeError("NavigateEvent: destination is not a NavigationDestination");
        Object.defineProperty(this, "__n", { value: {
          navigationType: init.navigationType, destination: init.destination, canIntercept: !!init.canIntercept,
          userInitiated: !!init.userInitiated, hashChange: !!init.hashChange,
          signal: init.signal || new g.AbortController().signal, formData: init.formData ?? null,
          downloadRequest: init.downloadRequest ?? null, info: init.info, hasUAVisualTransition: !!init.hasUAVisualTransition,
          sourceElement: init.sourceElement ?? null, handlers: [], precommit: [], intercepted: false, focusReset: null,
          scrollMode: null, scrolled: false, committed: false } });
      }
      get navigationType() { return this.__n.navigationType; }
      get destination() { return this.__n.destination; }
      get canIntercept() { return this.__n.canIntercept; }
      get userInitiated() { return this.__n.userInitiated; }
      get hashChange() { return this.__n.hashChange; }
      get signal() { return this.__n.signal; }
      get formData() { return this.__n.formData; }
      get downloadRequest() { return this.__n.downloadRequest; }
      get info() { return this.__n.info; }
      get hasUAVisualTransition() { return this.__n.hasUAVisualTransition; }
      get sourceElement() { return this.__n.sourceElement; }
      intercept(options = {}) {
        const n = this.__n;
        if (!this.isTrusted) throw new g.DOMException("intercept: not the browser's navigate event", "SecurityError");
        if (!n.canIntercept) throw new g.DOMException("intercept: this navigation cannot be intercepted", "SecurityError");
        if (!this.__dispatching) throw new g.DOMException("intercept: not while the event is dispatched", "InvalidStateError");
        if (this.defaultPrevented) throw new g.DOMException("intercept: the navigation was canceled", "InvalidStateError");
        n.intercepted = true;
        if (options.handler !== undefined) {
          if (typeof options.handler !== "function") throw new TypeError("intercept: handler is not a function");
          n.handlers.push(options.handler);
        }
        if (options.precommitHandler !== undefined) {
          if (typeof options.precommitHandler !== "function") throw new TypeError("intercept: precommitHandler is not a function");
          if (!this.cancelable) throw new g.DOMException("intercept: a precommitHandler on a navigation that cannot be canceled", "InvalidStateError");
          n.precommit.push(options.precommitHandler);
        }
        if (options.focusReset !== undefined) n.focusReset = String(options.focusReset);
        if (options.scroll !== undefined) n.scrollMode = String(options.scroll);
      }
      scroll() {
        const n = this.__n;
        if (!n.intercepted || !n.committed) throw new g.DOMException("scroll: not an intercepted, committed navigation", "InvalidStateError");
        if (n.scrolled) throw new g.DOMException("scroll: already scrolled", "InvalidStateError");
        scrollFor(n);
      }
    }
    // (after an intercepted navigation: to the destination's fragment, or
    // the top for push and replace, as a load would; a traversal or a
    // reload: where it was, so nothing)
    const scrollFor = n => {
      n.scrolled = true;
      if (n.navigationType === "traverse" || n.navigationType === "reload") return;
      scrollToFragment(new URL(n.destination.url));
    };
    const scrollToFragment = u => {
      if (!g.document) return;
      const id = u.hash ? decodeURIComponent(u.hash.slice(1)) : "";
      const el = id && (g.document.getElementById(id) || g.document.querySelector("a[name=\"" + id.replace(/"/g, "") + "\"]"));
      if (el) el.scrollIntoView(); else if (id === "" || id.toLowerCase() === "top") g.scrollTo(0, 0);
    };
    const NavigationCurrentEntryChangeEvent = (() => {
      class NavigationCurrentEntryChangeEvent extends Event {
        constructor(type, init) {
          super(type, init);
          if (!init || init.from === undefined) throw new TypeError("NavigationCurrentEntryChangeEvent: from is needed");
          this.__navigationType = init.navigationType ?? null; this.__from = init.from;
        }
        get navigationType() { return this.__navigationType; }
        get from() { return this.__from; }
      }
      return NavigationCurrentEntryChangeEvent;
    })();
    class NavigationTransition {
      constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
      get navigationType() { return this.__t.type; }
      get from() { return this.__t.from; }
      get finished() { return this.__t.finished.p; }
      get committed() { return this.__t.committed.p; }
    }
    class NavigationActivation {
      constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
      get from() { return null; }
      get entry() { return entryObj(entries[at]); }
      get navigationType() {
        const t = navMarks.type || "navigate";
        return t === "reload" ? "reload" : t === "back_forward" ? "traverse" : "push";
      }
    }
    // the ongoing navigation: its navigate event, its promises (an API
    // method's), aborted by the next
    let ongoing = null, transition = null;
    const fireAt = (target, ev) => { ev.__byUser = true; return target.dispatchEvent(ev); };
    const abortOngoing = (reason) => {
      const o = ongoing;
      if (!o) return;
      ongoing = null;
      if (!o.controller.signal.aborted) o.controller.abort(reason);
      // (aborted while its navigate event is dispatched: the event canceled)
      if (o.dispatching && o.ev && o.ev.cancelable) o.ev.defaultPrevented = true;
      if (transition === o.transition) transition = null;
      const err = reason instanceof Error || (reason && reason.name) ? reason : new g.DOMException("the navigation was aborted", "AbortError");
      fireAt(navigation, new ErrorEvent("navigateerror", { error: err, message: String(err && err.message || err) }));
      if (o.tracker) { o.tracker.committed.rej(err); o.tracker.finished.rej(err); }
      if (o.transition) o.transition.__t.finished.rej(err);
    };
    // a navigation's promises, for navigate() and the others
    const newTracker = () => ({ committed: deferred(), finished: deferred() });
    const resultOf = tr => ({ committed: tr.committed.p, finished: tr.finished.p });
    const doneResult = e => { const tr = newTracker(); tr.committed.res(e); tr.finished.res(e); return resultOf(tr); };
    // fire navigate (7.2.6.11): "abort" (canceled), "intercept" (made
    // same-document: commit() run, its handlers then), "continue" (the
    // caller goes on: same-document, it commits and calls finish)
    function fireNavigate(o) {
      abortOngoing(new g.DOMException("a new navigation began", "AbortError"));
      const u = o.url, sameDoc = !!o.sameDocument;
      const rewritable = sameOrigin(u) && !(u.protocol !== here.protocol);
      const canIntercept = rewritable && (o.type !== "traverse" || sameDoc);
      const cancelable = o.type !== "traverse" || sameDoc;
      const hashChange = sameDoc && o.type !== "traverse" && u.href.split("#")[0] === here.href.split("#")[0] && u.hash !== here.hash && u.href.includes("#");
      const controller = new g.AbortController();
      const destination = destinationOf(o.destination || { url: u.href, key: "", id: "", index: -1, sameDocument: sameDoc, navState: o.navState });
      const ev = new NavigateEvent("navigate", { cancelable, canIntercept, navigationType: o.type, destination,
        userInitiated: !!o.userInitiated, hashChange, signal: controller.signal, formData: o.formData || null,
        info: o.info, sourceElement: o.sourceElement || null });
      const n = ev.__n;
      const tracker = o.tracker || null;
      // (the ongoing navigation from its event's dispatch on: a stop() or a
      // new navigation in a handler aborts it)
      const me = { controller, tracker, transition: null, ev, dispatching: true };
      ongoing = me;
      const go = fireAt(navigation, ev);
      me.dispatching = false;
      if (ongoing !== me) return "abort";
      ongoing = null;
      if (!go) {
        controller.abort(new g.DOMException("the navigation was canceled", "AbortError"));
        const err = new g.DOMException("the navigation was canceled", "AbortError");
        fireAt(navigation, new ErrorEvent("navigateerror", { error: err, message: err.message }));
        if (tracker) { tracker.committed.rej(err); tracker.finished.rej(err); }
        return "abort";
      }
      const from = entryObj(entries[at]);
      const t = { type: o.type, from, finished: deferred(), committed: deferred() };
      internal = true;
      let tr; try { tr = new NavigationTransition(); } finally { internal = false; }
      Object.defineProperty(tr, "__t", { value: t });
      me.transition = tr;
      if (n.intercepted) {
        ongoing = me; transition = tr;
        const commit = () => {
          if (ongoing !== me) return;
          o.commit();
          n.committed = true;
          t.committed.res(entryObj(entries[at]));
          if (tracker) tracker.committed.res(entryObj(entries[at]));
        };
        const run = () => {
          if (ongoing !== me) return;
          const ps = n.handlers.map(h => { try { return Promise.resolve(h.call(ev)); } catch (e) { return Promise.reject(e); } });
          Promise.all(ps).then(() => {
            if (ongoing !== me) return;
            ongoing = null;
            if (!n.scrolled && n.scrollMode !== "manual") scrollFor(n);
            fireAt(navigation, new Event("navigatesuccess"));
            t.finished.res(); if (transition === tr) transition = null;
            if (tracker) tracker.finished.res(entryObj(entries[at]));
          }, err => {
            if (ongoing !== me) return;
            ongoing = null;
            fireAt(navigation, new ErrorEvent("navigateerror", { error: err, message: String(err && err.message || err) }));
            t.finished.rej(err); if (transition === tr) transition = null;
            if (tracker) tracker.finished.rej(err);
          });
        };
        if (n.precommit.length) {
          const ps = n.precommit.map(h => { try { return Promise.resolve(h.call(ev, { redirect() {} })); } catch (e) { return Promise.reject(e); } });
          Promise.all(ps).then(() => { commit(); run(); }, err => abortOngoing(err));
        } else { commit(); run(); }
        return "intercept";
      }
      // (not intercepted: same-document, the caller commits now; the
      // navigation then succeeds at once; another document's: ongoing
      // until this one goes, a stop() or a new navigation aborting it)
      if (!sameDoc) { me.transition = null; ongoing = me; }
      if (sameDoc) {
        o.commit();
        t.committed.res(entryObj(entries[at]));
        if (tracker) tracker.committed.res(entryObj(entries[at]));
        fireAt(navigation, new Event("navigatesuccess"));
        t.finished.res();
        if (tracker) tracker.finished.res(entryObj(entries[at]));
      }
      return "continue";
    }
    // the current entry changed (a push, a replace, a traversal): the
    // event, from the entry before
    const entryChanged = (type, from) =>
      fireAt(navigation, new NavigationCurrentEntryChangeEvent("currententrychange", { navigationType: type, from }));
    // the URL and history update steps (pushState, replaceState, a
    // fragment, an intercepted navigation): a new entry pushed, or this
    // one replaced (its key kept, a new id)
    const updateEntry = (u, { push, state, navState, type, keepState }) => {
      const cur = entries[at], from = entryObj(cur);
      const ns = navState !== undefined ? navState : cur.navState;
      if (push) {
        dispose(entries.splice(at + 1));
        entries.push(newEntry(u, keepState ? cur.state : state, ns));
        at = entries.length - 1;
      } else {
        const e = newEntry(u, keepState ? cur.state : state, ns, cur.key);
        entries[at] = e;
        dispose([cur]);
      }
      here = u;
      D("urlChanged", here.href);
      entryChanged(type, from);
    };
    // navigate to [u] (7.4.2): [how] push or replace; [userInitiated],
    // [sourceElement], [info], [navState], [formData]; the cross-document
    // way: [load] (else location's: Ariadne loads it, replace or not)
    function navigateTo(u, o = {}) {
      const tracker = o.tracker || newTracker();
      // a javascript: URL (the HTML Standard's): its script, percent-decoded,
      // run in this page as a task; a string it gives, the page's new
      // document; no navigation otherwise
      if (u.protocol === "javascript:") {
        let src = u.href.slice("javascript:".length);
        try { src = decodeURIComponent(src); }
        catch (e) { src = src.replace(/%([0-9a-fA-F]{2})/g, (_, h) => String.fromCharCode(parseInt(h, 16))); }
        g.setTimeout(() => {
          let r;
          try { r = (0, g.eval)(src); } catch (e) { g.reportError(e); return; }
          if (typeof r === "string" && g.document) { g.document.open(); g.document.write(r); g.document.close(); }
        }, 0);
        return resultOf(tracker);
      }
      // (auto: replace for this same URL, a GET's; push otherwise)
      const push = o.how === "push" || (o.how === "auto" && (u.href !== here.href || !!o.formData));
      // a fragment of this document's URL: same-document (7.4.2.3.3)
      const fragment = !o.formData && u.href.split("#")[0] === here.href.split("#")[0] && u.href.includes("#") && o.how !== "reload";
      if (fragment) {
        const old = here.href;
        const r = fireNavigate({ type: push ? "push" : "replace", url: u, sameDocument: true, userInitiated: o.userInitiated,
          sourceElement: o.sourceElement, info: o.info, navState: o.navState, tracker,
          commit: () => updateEntry(u, { push, state: null, navState: o.navState, type: push ? "push" : "replace" }) });
        if (r === "abort") return resultOf(tracker);
        scrollToFragment(u);
        // (hashchange a task after, when the fragment changed)
        if (old.split("#")[1] !== u.href.split("#")[1] || !old.includes("#") !== !u.href.includes("#")) {
          const e = new HashChangeEvent("hashchange", { oldURL: old, newURL: u.href });
          g.setTimeout(() => fireAt(g, e), 0);
        }
        return resultOf(tracker);
      }
      const type = o.how === "reload" ? "reload" : push ? "push" : "replace";
      const r = fireNavigate({ type, url: u, sameDocument: false, userInitiated: o.userInitiated, sourceElement: o.sourceElement,
        info: o.info, navState: o.navState !== undefined ? o.navState : (type === "reload" ? entries[at].navState : undefined),
        formData: o.formData, tracker,
        // (intercepted: the URL and history update steps instead, a reload
        // replacing this entry with itself)
        commit: () => updateEntry(u, { push: type === "push", state: null, navState: o.navState, type,
          keepState: type === "reload" }) });
      if (r === "continue") {
        if (o.load) o.load();
        else D("navigate", u.href, type === "push" ? "0" : "1");
      }
      return resultOf(tracker);
    }
    const resolveUrl = to => new URL(String(to), (g.document && g.document.baseURI) || here.href);
    // (location's: its navigations, not the user's)
    const navigate = (to, replace) => navigateTo(resolveUrl(to), { how: replace ? "replace" : "auto" });
    class Location {
      get href() { return here.href; } set href(v) { navigate(v, false); }
      assign(v) { navigate(v, false); }
      replace(v) { navigate(v, true); }
      reload() { navigateTo(here, { how: "reload" }); }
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
    // History (7.2.5): pushState and replaceState change the URL and the
    // state without loading (a navigate event first, which may cancel
    // them); back, forward, go traverse among the entries (popstate)
    const setEntry = (url, state, push) => {
      const u = url === undefined || url === null ? here : new URL(String(url), (g.document && g.document.baseURI) || here.href);
      if (!sameOrigin(u)) throw new g.DOMException("history: another origin's URL", "SecurityError");
      const clone = state === undefined ? null : g.structuredClone(state);
      fireNavigate({ type: push ? "push" : "replace", url: u, sameDocument: true,
        commit: () => updateEntry(u, { push, state: clone, type: push ? "push" : "replace" }) });
    };
    // a traversal to entries[to] (7.4.6): navigate (cancelable, these
    // being same-document), then the entry current, popstate, hashchange
    const traverseTo = (to, tracker) => {
      const target = entries[to], cur = entries[at];
      const dest = { url: target.url, key: target.key, id: target.id, index: to, sameDocument: true, navState: target.navState };
      const r = fireNavigate({ type: "traverse", url: new URL(target.url), sameDocument: true, destination: dest, tracker,
        info: tracker && tracker.info,
        commit: () => {
          const from = entryObj(cur), old = here.href;
          at = to; here = new URL(target.url);
          D("urlChanged", here.href);
          entryChanged("traverse", from);
          fireAt(g, new PopStateEvent("popstate", { state: target.state }));
          if (old.split("#")[1] !== target.url.split("#")[1]) fireAt(g, new HashChangeEvent("hashchange", { oldURL: old, newURL: target.url }));
        } });
      return r;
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
        g.setTimeout(() => traverseTo(to, null), 0);
      }
      back() { this.go(-1); }
      forward() { this.go(1); }
    }
    g.History = History;
    g.history = new History();
    // window.navigation (the Navigation API, 7.2.6)
    class Navigation extends EventTarget {
      constructor() { super(); if (!internal) throw new TypeError("Illegal constructor"); }
      entries() { return entries.map(entryObj); }
      get currentEntry() { return entryObj(entries[at]); }
      updateCurrentEntry(options) {
        if (!options || !("state" in options)) throw new TypeError("updateCurrentEntry: a state is needed");
        const s = serialize(options.state);
        const cur = entries[at];
        cur.navState = s;
        entryChanged(null, entryObj(cur));
      }
      get transition() { return transition; }
      get activation() {
        if (!this.__activation) { internal = true; try { this.__activation = new NavigationActivation(); } finally { internal = false; } }
        return this.__activation;
      }
      get canGoBack() { return at > 0; }
      get canGoForward() { return at < entries.length - 1; }
      navigate(url, options = {}) {
        let u;
        try { u = resolveUrl(url); } catch (e) { return resultOf((tr => (tr.committed.rej(e = new g.DOMException("navigate: not a URL", "SyntaxError")), tr.finished.rej(e), tr))(newTracker())); }
        const how = options.history === undefined ? "auto" : String(options.history);
        if (!["auto", "push", "replace"].includes(how)) throw new TypeError("navigate: history is auto, push or replace");
        if (how === "push" && u.protocol === "javascript:")
          return resultOf((tr => { const e = new g.DOMException("navigate: push to a javascript: URL", "NotSupportedError"); tr.committed.rej(e); tr.finished.rej(e); return tr; })(newTracker()));
        let navState;
        try { navState = serialize(options.state); }
        catch (e) { const tr = newTracker(); tr.committed.rej(e); tr.finished.rej(e); return resultOf(tr); }
        // (auto: push, but replace for this same URL)
        const replace = how === "replace" || (how === "auto" && u.href === here.href);
        return navigateTo(u, { how: replace ? "replace" : "push", info: options.info, navState });
      }
      reload(options = {}) {
        let navState;
        if ("state" in options) {
          try { navState = serialize(options.state); }
          catch (e) { const tr = newTracker(); tr.committed.rej(e); tr.finished.rej(e); return resultOf(tr); }
        }
        return navigateTo(here, { how: "reload", info: options.info, navState });
      }
      traverseTo(key, options = {}) {
        key = String(key);
        const to = entries.findIndex(e => e.key === key);
        if (to < 0) return resultOf((tr => { const e = new g.DOMException("traverseTo: no entry with that key", "InvalidStateError"); tr.committed.rej(e); tr.finished.rej(e); return tr; })(newTracker()));
        if (to === at) return doneResult(entryObj(entries[at]));
        const tr = newTracker(); tr.info = options.info;
        // (a task, as history.go's)
        g.setTimeout(() => traverseTo(to, tr), 0);
        return resultOf(tr);
      }
      back(options = {}) {
        if (at === 0) return resultOf((tr => { const e = new g.DOMException("back: no entry before", "InvalidStateError"); tr.committed.rej(e); tr.finished.rej(e); return tr; })(newTracker()));
        return this.traverseTo(entries[at - 1].key, options);
      }
      forward(options = {}) {
        if (at >= entries.length - 1) return resultOf((tr => { const e = new g.DOMException("forward: no entry after", "InvalidStateError"); tr.committed.rej(e); tr.finished.rej(e); return tr; })(newTracker()));
        return this.traverseTo(entries[at + 1].key, options);
      }
    }
    for (const t of ["navigate", "navigatesuccess", "navigateerror", "currententrychange"])
      Object.defineProperty(Navigation.prototype, "on" + t, { configurable: true, enumerable: true,
        get() { return this["__on" + t] || null; },
        set(f) { Object.defineProperty(this, "__on" + t, { value: typeof f === "function" || (typeof f === "object" && f !== null) ? f : null, writable: true, configurable: true }); } });
    Object.defineProperty(NavigationHistoryEntry.prototype, "ondispose", { configurable: true, enumerable: true,
      get() { return this.__ondispose || null; },
      set(f) { Object.defineProperty(this, "__ondispose", { value: typeof f === "function" || (typeof f === "object" && f !== null) ? f : null, writable: true, configurable: true }); } });
    internal = true;
    let navigation; try { navigation = new Navigation(); } finally { internal = false; }
    Object.defineProperty(g, "navigation", { configurable: true, enumerable: true, get() { return navigation; } });
    Object.assign(g, { Navigation, NavigationHistoryEntry, NavigationDestination, NavigateEvent, NavigationTransition,
      NavigationActivation, NavigationCurrentEntryChangeEvent });
    // (the window's: a hyperlink the user followed in this page's own
    // browsing context, a form it submitted: the navigate algorithm here)
    g.__abortNavigation = () => abortOngoing(new g.DOMException("the navigation was stopped", "AbortError"));
    g.__followHyperlink = function (href, sourceH) {
      let u;
      try { u = resolveUrl(href); } catch (e) { return; }
      const src = sourceH ? one(D("node", sourceH)) : null;
      navigateTo(u, { how: "auto", userInitiated: true, sourceElement: src });
    };
    // (a script's click on a link: its activation behavior, the same)
    g.__navigateLink = (href, el, user) => {
      let u;
      try { u = resolveUrl(href); } catch (e) { return; }
      navigateTo(u, { how: "auto", userInitiated: !!user, sourceElement: el });
    };
    g.__navigateForm = function (u, formData, userInitiated, sourceElement, load) {
      return navigateTo(u, { how: "auto", formData, userInitiated, sourceElement, load });
    };
    g.origin = sandboxed("origin") ? "null" : here.origin;
    // (Secure Contexts: a potentially trustworthy origin: https, wss,
    // file, loopback hosts, about:'s (the creator's), or one the user
    // set as trustworthy, ARIADNE_TRUSTWORTHY)
    g.isSecureContext = ["https:", "wss:", "file:", "about:"].includes(here.protocol)
      || here.hostname === "localhost" || here.hostname.endsWith(".localhost")
      || /^127\.\d+\.\d+\.\d+$/.test(here.hostname) || here.hostname === "[::1]"
      || D("trustworthy", here.origin).length > 0;
    // ([SecureContext]: Web Cryptography's subtle, SubtleCrypto, CryptoKey)
    if (!g.isSecureContext) { delete Crypto.prototype.subtle; delete g.SubtleCrypto; delete g.CryptoKey; }
    cspCheck();
    g.document = one(D("document"));
    // (its permission to be fullscreen, as its iframe says now)
    if (g.__fsSnapshot) g.__fsSnapshot();
    // the page's own scripts: Ariadne runs them
    // (the platform's functions built-in from here: the page's own are not)
    brandNodeInterfaces();
    brandOtherInterfaces();
    markBuiltins();
    // (a developer's script first, ARIADNE_PRESCRIPT)
    // (a developer's, not the page's: its CSP's script-src not applied to it, as a browser's devtools)
    { const p = D("prescript"); if (p.length) try { (0, realEval)(p[0]); } catch (e) { g.console.error("prescript: " + e); } }
    markStarted(g.document);
  };
  // the platform's functions as built-in function objects (WebIDL: its
  // operations, attributes' getters and setters, interface objects are
  // built-in function objects; ECMAScript's Function.prototype.toString
  // gives a built-in's NativeFunction text, not its source): those the
  // prelude made, reachable from the global object, its interfaces'
  // prototypes and namespaces, written as the engine writes its own
  const builtins = new WeakSet();
  const sourceText = Function.prototype.toString;
  const nativeText = (() => {
    // (the engine's own form, from one of its built-ins: Math.max's)
    const t = sourceText.call(Math.max);
    const i = t.indexOf("max");
    return i < 0 ? (n => "function " + n + "() {\n    [native code]\n}") : (n => t.slice(0, i) + n + t.slice(i + 3));
  })();
  function toString() {
    if (typeof this === "function" && builtins.has(this)) return nativeText(typeof this.name === "string" ? this.name : "");
    return sourceText.call(this);
  }
  Object.defineProperty(Function.prototype, "toString", { value: toString, writable: true, configurable: true, enumerable: false });
  builtins.add(toString);
  // WebIDL's brand checks (3.7.6, 3.7.7): an operation or attribute of a
  // node interface called on an object that is not one of its platform
  // objects (a plain object, Object.create(Element.prototype), a Text
  // given to an Element's member) throws a TypeError; one returning a
  // promise rejects. Google's sign-in checks it: without them it refused
  // Ariadne ("This browser or app may not be secure"), as it did other
  // engines on QuickJS (nordstjernen #174, after Ladybird #928). The
  // interface of another realm (a frame's) by its name
  let brandsDone = false;
  function brandNodeInterfaces() {
    if (brandsDone) return;
    brandsDone = true;
    const promising = new Set(["decode", "play", "requestFullscreen", "exitFullscreen", "hasStorageAccess", "requestStorageAccess",
                               "requestPointerLock", "setSinkId", "setMediaKeys", "getAnimations_promise"]);
    const sameInterface = (o, name) => {
      for (let p = Object.getPrototypeOf(o); p; p = Object.getPrototypeOf(p))
        if (Object.prototype.hasOwnProperty.call(p, "constructor") && p.constructor && p.constructor.name === name) return true;
      return false;
    };
    const illegal = () => new TypeError("Illegal invocation");
    for (const k of Object.getOwnPropertyNames(g)) {
      let C;
      try { C = g[k]; } catch (e) { continue; }
      if (typeof C !== "function" || !C.prototype || (C !== Node && !(C.prototype instanceof Node))) continue;
      const P = C.prototype, name = C.name;
      // (its own fields alone: a getter read here would be this check's again)
      const ok = o => o !== null && typeof o === "object"
                      && (typeof Object.getOwnPropertyDescriptor(o, "__h")?.value === "string" || Object.prototype.hasOwnProperty.call(o, "__local"))
                      && (o instanceof C || sameInterface(o, name));
      for (const key of Reflect.ownKeys(P)) {
        // (nodeType, nodeName: read-only, Ariadne's own construction sets them)
        if (key === "constructor" || key === "nodeType" || key === "nodeName" || (typeof key === "string" && key.startsWith("__"))) continue;
        const d = Object.getOwnPropertyDescriptor(P, key);
        if (!d || !d.configurable) continue;
        const label = typeof key === "symbol" ? "" : key;
        if (typeof d.value === "function") {
          const f = d.value;
          const w = promising.has(label)
            ? { [label]: function (...a) { if (!ok(this)) return Promise.reject(illegal()); return f.apply(this, a); } }[label]
            : { [label]: function (...a) { if (!ok(this)) throw illegal(); return f.apply(this, a); } }[label];
          Object.defineProperty(w, "length", { value: f.length, configurable: true });
          Object.defineProperty(P, key, { ...d, value: w });
        } else if (d.get || d.set) {
          const gt = d.get, st = d.set;
          const nd = { ...d };
          if (gt) { nd.get = { [label]: function () { if (!ok(this)) throw illegal(); return gt.call(this); } }[label];
                    Object.defineProperty(nd.get, "name", { value: "get " + label, configurable: true }); }
          if (st) { nd.set = { [label]: function (v) { if (!ok(this)) throw illegal(); return st.call(this, v); } }[label];
                    Object.defineProperty(nd.set, "name", { value: "set " + label, configurable: true }); }
          Object.defineProperty(P, key, nd);
        }
      }
    }
  }
  // the other platform interfaces' brand checks (WebIDL 3.7.6, 3.7.7): an
  // operation or attribute called on an object that is not of its
  // interface throws (a promise's rejects); the interfaces whose objects
  // are the window's own (navigator, screen, history...): those objects
  // alone, not one made from their prototype. Google's sign-in calls
  // Navigator's webdriver getter on the window, plugins and mimeTypes on
  // a plain object (Chrome: "Illegal invocation"), seeing a navigator
  // patched by automation otherwise. EventTarget and Window: not here
  // (the global object is theirs)
  let otherBrandsDone = false;
  function brandOtherInterfaces() {
    if (otherBrandsDone) return;
    otherBrandsDone = true;
    const illegal = () => new TypeError("Illegal invocation");
    const sameInterface = (o, name) => {
      for (let p = Object.getPrototypeOf(o); p; p = Object.getPrototypeOf(p))
        if (Object.prototype.hasOwnProperty.call(p, "constructor") && p.constructor && p.constructor.name === name) return true;
      return false;
    };
    const skip = new Set(["EventTarget", "Window", "Node"]);
    // (Storage's objects: proxies, their getters called on what they wrap.
    // The window's own objects as they are at the call: a page set up
    // again in this realm, its location and history new)
    const singleInterfaces = new Map([["Navigator", ["navigator"]], ["Screen", ["screen"]], ["History", ["history"]],
      ["Location", ["location"]], ["Performance", ["performance"]], ["VisualViewport", ["visualViewport"]], ["Crypto", ["crypto"]],
      ["CustomElementRegistry", ["customElements"]],
      ["BarProp", ["locationbar", "menubar", "personalbar", "scrollbars", "statusbar", "toolbar"]]]);
    for (const k of Object.getOwnPropertyNames(g)) {
      if (!/^[A-Z]/.test(k) || skip.has(k)) continue;
      let C;
      try { C = g[k]; } catch (e) { continue; }
      if (typeof C !== "function" || !C.prototype || C.prototype === Object.prototype) continue;
      if (C.prototype instanceof Node || g instanceof C) continue;
      let src = "";
      try { src = sourceText.call(C); } catch (e) { continue; }
      if (src.includes("[native code]")) continue;
      // (an interface whose objects are the window's own: those alone, as
      // the window has them now; another realm's by the interface's name)
      const props = singleInterfaces.get(k);
      const name = C.name, P = C.prototype;
      const isOwn = o => { for (const p of props) { let v; try { v = g[p]; } catch (e) { continue; } if (v === o) return true; } return false; };
      const ok = o => o !== null && (typeof o === "object" || typeof o === "function")
                      && (props ? isOwn(o) || (!(o instanceof C) && sameInterface(o, name)) : (o instanceof C || sameInterface(o, name)));
      for (const key of Reflect.ownKeys(P)) {
        if (key === "constructor" || (typeof key === "string" && key.startsWith("__"))) continue;
        const d = Object.getOwnPropertyDescriptor(P, key);
        if (!d || !d.configurable) continue;
        const label = typeof key === "symbol" ? "" : key;
        if (typeof d.value === "function") {
          const f = d.value;
          const w = { [label]: function (...a) { if (!ok(this)) throw illegal(); return f.apply(this, a); } }[label];
          Object.defineProperty(w, "length", { value: f.length, configurable: true });
          Object.defineProperty(P, key, { ...d, value: w });
        } else if (d.get || d.set) {
          const gt = d.get, st = d.set, nd = { ...d };
          if (gt) { nd.get = { [label]: function () { if (!ok(this)) throw illegal(); return gt.call(this); } }[label];
                    Object.defineProperty(nd.get, "name", { value: "get " + label, configurable: true }); }
          if (st) { nd.set = { [label]: function (v) { if (!ok(this)) throw illegal(); return st.call(this, v); } }[label];
                    Object.defineProperty(nd.set, "name", { value: "set " + label, configurable: true }); }
          Object.defineProperty(P, key, nd);
        }
      }
    }
  }
  function markBuiltins() {
    const seen = new WeakSet();
    const visit = (o, depth) => {
      if (o === null || (typeof o !== "object" && typeof o !== "function") || seen.has(o) || depth > 3) return;
      seen.add(o);
      if (typeof o === "function") builtins.add(o);
      let keys;
      try { keys = Reflect.ownKeys(o); } catch (e) { return; }
      for (const k of keys) {
        if (typeof k === "string" && k.startsWith("__")) continue;
        let d;
        try { d = Reflect.getOwnPropertyDescriptor(o, k); } catch (e) { continue; }
        if (!d) continue;
        // (WebIDL 3.7: an operation's function is named by its identifier,
        // an attribute's getter "get" and its name, its setter "set" and
        // its name: one the prelude made anonymous, named so; fetch's
        // text "function fetch() { [native code] }", as browsers')
        const named = (f, prefix) => { if (typeof k === "string" && f.name === "") try { Object.defineProperty(f, "name", { value: prefix + k, configurable: true }); } catch (e) {} };
        if (d.get) { builtins.add(d.get); named(d.get, "get "); }
        if (d.set) { builtins.add(d.set); named(d.set, "set "); }
        if (typeof d.value === "function") {
          builtins.add(d.value);
          named(d.value, "");
          // (an interface object: its prototype's members, its statics)
          if (depth < 3) { visit(d.value, depth + 1); if (d.value.prototype) visit(d.value.prototype, depth + 1); }
        } else if (d.value && typeof d.value === "object" && depth < 2 && !(d.value instanceof g.Node)) visit(d.value, depth + 1);
      }
      const p = Object.getPrototypeOf(o);
      if (p && p !== Object.prototype && p !== Function.prototype) visit(p, depth + 1);
    };
    visit(g, 0);
  }
  // an event from the user (Ariadne): whether its default action stays
  // an event from the user (or Ariadne: an iframe's load): trusted, of its
  // kind; a click a PointerEvent at its place in the viewport
  // ---- popovers (the HTML Standard's popover attribute): auto, manual
  // and hint popovers; showPopover, hidePopover, togglePopover with their
  // beforetoggle (cancelable when showing) and toggle events; buttons'
  // popovertarget; auto popovers closed by Escape and by a press outside
  // them (light dismiss). The top layer is approximated (the UA sheet's
  // highest z-index for :popover-open) ----
  const popoverState = el => {
    if (!el.hasAttribute("popover")) return null;
    const v = el.getAttribute("popover").toLowerCase();
    return v === "" || v === "auto" ? "auto" : v === "hint" ? "hint" : "manual";
  };
  const openPopovers = [];   // in the order shown
  // (an event the browser fires: trusted)
  const uaEvent = ev => { ev.__byUser = true; return ev; };
  // the order close watchers were made in (popovers', dialogs'): Escape's
  // close request goes to the newest
  let closeWatcherSeq = 0;
  // (one taken out of its document is hidden, no events: the HTML
  // Standard's removing steps)
  const prunePopovers = () => {
    for (let i = openPopovers.length - 1; i >= 0; i--) {
      const p = openPopovers[i];
      if (!p.isConnected) { openPopovers.splice(i, 1); try { D("popoverOpen", p.__h, "0"); } catch (e) {} }
    }
  };
  const isShowing = el => { prunePopovers(); return openPopovers.includes(el); };
  const queueToggle = (el, oldState, newState, source) => {
    if (el.__toggleQueued) { el.__toggleQueued.newState = newState; el.__toggleQueued.source = source || null; return; }
    const t = { oldState, newState, source: source || null };
    el.__toggleQueued = t;
    g.setTimeout(() => { el.__toggleQueued = null; el.dispatchEvent(uaEvent(new ToggleEvent("toggle", { oldState: t.oldState, newState: t.newState, source: t.source }))); }, 0);
  };
  const checkPopover = (el, expectShowing) => {
    const kind = popoverState(el);
    if (!kind) throw new g.DOMException("not a popover", "NotSupportedError");
    if (expectShowing !== null && isShowing(el) === expectShowing) return false;
    if (!el.isConnected) throw new g.DOMException("the popover is not in a document", "InvalidStateError");
    if (el.localName === "dialog" && el.hasAttribute("open") && !isShowing(el)) throw new g.DOMException("an open dialog", "InvalidStateError");
    return true;
  };
  function hidePopover(el, fireEvents) {
    if (!isShowing(el)) return;
    // (an auto popover: the ones shown after it, inside it, first)
    if (popoverState(el) !== "manual") {
      for (const p of openPopovers.slice(openPopovers.indexOf(el) + 1).reverse())
        if (popoverState(p) !== "manual") hidePopover(p, fireEvents);
    }
    if (fireEvents) el.dispatchEvent(uaEvent(new ToggleEvent("beforetoggle", { oldState: "open", newState: "closed", source: el.__hideSource || null })));
    const i = openPopovers.indexOf(el);
    if (i < 0) return;
    openPopovers.splice(i, 1);
    D("popoverOpen", el.__h, "0");
    if (fireEvents) queueToggle(el, "open", "closed", el.__hideSource);
    el.__hideSource = null;
    const inv = el.__invoker; el.__invoker = null;
    if (inv && inv.isConnected && el.contains(g.document.activeElement)) try { inv.focus(); } catch (e) {}
  }
  function showPopover(el, invoker) {
    if (!checkPopover(el, true)) return;
    if (!el.dispatchEvent(uaEvent(new ToggleEvent("beforetoggle", { cancelable: true, oldState: "closed", newState: "open", source: invoker || null })))) return;
    if (!checkPopover(el, true)) return;
    if (popoverState(el) !== "manual") {
      // the other auto popovers close, but those it is inside (or opened
      // from): a nested menu keeps its parents
      const keep = p => p.contains(el) || (invoker && p.contains(invoker));
      for (const p of openPopovers.slice().reverse()) if (popoverState(p) !== "manual" && !keep(p)) hidePopover(p, true);
    }
    openPopovers.push(el);
    el.__cwSeq = ++closeWatcherSeq;
    el.__invoker = invoker || null;
    D("popoverOpen", el.__h, "1");
    queueToggle(el, "closed", "open", invoker);
  }
  Object.defineProperty(HTMLElement.prototype, "popover", { configurable: true, enumerable: true,
    get() { const k = popoverState(this); return k === null ? null : k; },
    set(v) { if (v === null) this.removeAttribute("popover"); else this.setAttribute("popover", String(v)); } });
  Object.assign(HTMLElement.prototype, {
    showPopover(options) { showPopover(this, options && options.source || null); },
    hidePopover() { checkPopover(this, false); hidePopover(this, true); },
    togglePopover(options) {
      const force = typeof options === "boolean" ? options : options && options.force;
      if (isShowing(this) && force !== true) this.hidePopover();
      else if (!isShowing(this) && force !== false) this.showPopover(options && typeof options === "object" ? options : undefined);
      else checkPopover(this, null);
      return isShowing(this);
    } });
  // a button's popovertarget (and an input button's): what its activation
  // does (popovertargetaction: toggle, show, hide)
  for (const C of [ifaces.HTMLButtonElement, ifaces.HTMLInputElement].filter(Boolean))
    Object.defineProperty(C.prototype, "popoverTargetElement", { configurable: true, enumerable: true,
      get() { const id = this.getAttribute("popovertarget"); return id ? (this.getRootNode().getElementById ? this.getRootNode().getElementById(id) : g.document.getElementById(id)) : (this.__popoverTarget || null); },
      set(v) { this.__popoverTarget = v; } });
  function popoverTargetActivation(el) {
    if (!el || el.nodeType !== 1) return;
    // (buttons, and inputs in the Button state; a submit button with a form
    // owner submits instead)
    const isButton = el.localName === "button" || (el.localName === "input" && el.type === "button");
    if (!isButton || el.matches(":disabled")) return;
    if (el.form && el.localName === "button" && el.type === "submit") return;
    const t = el.popoverTargetElement;
    if (!t || !popoverState(t)) return;
    const action = (el.getAttribute("popovertargetaction") || "toggle").toLowerCase();
    try {
      if (isShowing(t) && (action === "toggle" || action === "hide")) { t.__hideSource = el; hidePopover(t, true); }
      else if (!isShowing(t) && (action === "toggle" || action === "show")) showPopover(t, el);
    } catch (e) {}
  }
  g.__popoverActivate = popoverTargetActivation;
  // light dismiss: a press outside the open auto popovers (and their
  // invokers) closes those it is not inside; Escape, the last one
  g.__popoverLightDismiss = target => {
    if (!openPopovers.some(p => popoverState(p) === "auto")) return;
    for (const p of openPopovers.slice().reverse()) {
      if (popoverState(p) !== "auto") continue;
      if (target && (p.contains(target) || (p.__invoker && p.__invoker.contains(target)))) break;
      hidePopover(p, true);
    }
  };
  const escapablePopover = () => { prunePopovers(); return [...openPopovers].reverse().find(p => popoverState(p) !== "manual") || null; };
  // ---- the dialog element (the HTML Standard's 4.11.4): show(),
  // showModal(), close(), requestClose(), closedBy; their beforetoggle and
  // toggle events; the dialog focusing steps (its autofocus element, else
  // its focus delegate, else itself); the focus given back on close; close
  // in a task; close watchers: Escape (a keydown not canceled) a close
  // request to the newest open dialog or popover, closedby="none" ignoring
  // it; closedby="any": a press and release outside the topmost one
  // closes it (light dismiss). The top layer is approximated (:modal:
  // fixed, the UA sheet's highest z-index); the rest of the document is
  // inert for focus (focusable), not yet for the pointer ----
  const openDialogs = [];    // shown with show() or showModal(), in that order
  // the topmost modal dialog: the rest of its document blocked (inert)
  g.__blockingDialog = () => {
    for (let i = openDialogs.length - 1; i >= 0; i--)
      if (openDialogs[i].hasAttribute("open") && openDialogs[i].isConnected && isModal(openDialogs[i])) return openDialogs[i];
    return null;
  };
  const dialogToggle = (d, oldState, newState) => {
    if (d.__dialogToggle) { d.__dialogToggle.newState = newState; return; }
    const t = { oldState, newState };
    d.__dialogToggle = t;
    g.setTimeout(() => { d.__dialogToggle = null; d.dispatchEvent(uaEvent(new ToggleEvent("toggle", { oldState: t.oldState, newState: t.newState }))); }, 0);
  };
  // the focus delegate (focusTrigger "other"): its autofocus delegate, else
  // its first focusable descendant (a shadow host's: its own delegate)
  const focusDelegateOf = el => {
    const where = el.__shadow ? (el.__shadow.delegatesFocus ? el.__shadow : null) : el;
    if (!where) return null;
    for (const c of where.querySelectorAll("[autofocus]")) {
      if (focusable(c)) return c;
      const dd = c.__shadow ? focusDelegateOf(c) : null;
      if (dd) return dd;
    }
    for (const c of where.querySelectorAll("*")) {
      if (focusable(c)) return c;
      if (c.__shadow) { const dd = focusDelegateOf(c); if (dd) return dd; }
    }
    return null;
  };
  // (control: the dialog itself when it has autofocus, else its focus
  // delegate, else the dialog; not when it is not in a document)
  const dialogFocusingSteps = d => {
    if (!d.isConnected) return;
    const control = (d.hasAttribute("autofocus") ? d : null) || focusDelegateOf(d) || d;
    const doc = control.ownerDocument;
    if (!doc) return;
    // (an inert control: not focused; the focused element made inert (a
    // modal dialog blocking it): the focus fixup, to the document)
    if (!inert(control)) focusUpdate(doc, control);
    else if (doc.__focused && inert(doc.__focused)) focusUpdate(doc, null);
  };
  // (modal: the layout's state, which a removal from the document ends:
  // the removing steps, Nodes)
  const isModal = d => { try { return d.matches(":modal"); } catch (e) { return false; } };
  // the HTML Standard's autofocus (6.6.3: flush autofocus candidates, as
  // the rendering is updated): the first [autofocus] element focusable (or
  // its focus delegate) is focused, once; not if something is focused
  // already or the URL's fragment targets an element. A candidate that
  // cannot be focused is dropped (removed from the candidates)
  let autofocusDone = false;
  const autofocusDropped = new WeakSet();
  g.__flushAutofocus = () => {
    if (autofocusDone) return;
    const doc = g.document;
    if (!doc || !doc.documentElement) return;
    let candidates;
    try { candidates = nodesOf(D("autofocusCandidates", doc.__h)).filter(el => !autofocusDropped.has(el)); }
    catch (e) { return; }
    if (!candidates.length) return;
    const focused = doc.__focused && doc.__focused.isConnected && doc.__focused !== doc.body ? doc.__focused : null;
    let target = null;
    try {
      const frag = decodeURIComponent((g.location.hash || "").slice(1));
      if (frag) target = doc.getElementById(frag) || doc.getElementsByName(frag)[0] || null;
    } catch (e) {}
    if (focused || target) { autofocusDone = true; return; }
    for (const el of candidates) {
      autofocusDropped.add(el);
      const t = focusable(el) ? el : focusDelegateOf(el);
      if (t && focusable(t)) { autofocusDone = true; focusUpdate(doc, t); return; }
    }
  };
  const setModal = (d, on) => {
    d.__modal = on;
    try { D("dialogModal", d.__h, on ? "1" : "0"); } catch (e) {}
  };
  // its computed closed-by state: the closedby attribute's keyword, else
  // (auto) closerequest for a modal dialog, none for another
  const closedByState = d => {
    const v = (d.getAttribute("closedby") || "").toLowerCase();
    if (v === "any" || v === "closerequest" || v === "none") return v;
    return isModal(d) ? "closerequest" : "none";
  };
  const pruneDialogs = () => {
    for (let i = openDialogs.length - 1; i >= 0; i--) {
      const d = openDialogs[i];
      if (!d.hasAttribute("open")) { openDialogs.splice(i, 1); if (isModal(d)) setModal(d, false); }
    }
  };
  const showDialog = (d, modal) => {
    if (d.hasAttribute("open")) {
      if (isModal(d) === modal) return;
      throw new g.DOMException("the dialog is open already", "InvalidStateError");
    }
    if (modal && !d.isConnected) throw new g.DOMException("showModal: the dialog is not in a document", "InvalidStateError");
    if (modal && d.hasAttribute("popover") && isShowing(d)) throw new g.DOMException("showModal: the dialog is a popover showing", "InvalidStateError");
    if (!d.dispatchEvent(uaEvent(new ToggleEvent("beforetoggle", { cancelable: true, oldState: "closed", newState: "open" })))) return;
    if (d.hasAttribute("open") || (modal && (!d.isConnected || (d.hasAttribute("popover") && isShowing(d))))) return;
    dialogToggle(d, "closed", "open");
    d.setAttribute("open", "");
    if (modal) {
      setModal(d, true);
      // (the auto popovers close, but those it is inside: hide all popovers
      // until its topmost popover ancestor, else its document)
      for (const p of openPopovers.slice().reverse())
        if (popoverState(p) === "auto" && !shadowIncludingContains(p, d)) hidePopover(p, true);
    }
    pruneDialogs();
    const i = openDialogs.indexOf(d);
    if (i >= 0) openDialogs.splice(i, 1);
    openDialogs.push(d);
    d.__cwSeq = ++closeWatcherSeq;
    const doc = d.ownerDocument;
    d.__previouslyFocused = doc && doc.__focused && doc.__focused.isConnected ? doc.__focused : null;
    dialogFocusingSteps(d);
  };
  // (b a shadow-including inclusive descendant of a)
  const shadowIncludingContains = (a, b) => {
    for (let n = b; n; n = n.parentNode || (n.nodeType === 11 && n.host ? n.host : null)) if (n === a) return true;
    return false;
  };
  const closeDialog = (d, result) => {
    if (!d.hasAttribute("open")) return;
    d.dispatchEvent(uaEvent(new ToggleEvent("beforetoggle", { oldState: "open", newState: "closed" })));
    if (!d.hasAttribute("open")) return;
    dialogToggle(d, "open", "closed");
    d.removeAttribute("open");
    const wasModal = isModal(d);
    setModal(d, false);
    const i = openDialogs.indexOf(d);
    if (i >= 0) openDialogs.splice(i, 1);
    if (result !== null && result !== undefined) d.__returnValue = String(result);
    const doc = d.ownerDocument;
    const f = doc && doc.__focused;
    const inside = !!f && shadowIncludingContains(d, f);
    const prev = d.__previouslyFocused;
    d.__previouslyFocused = null;
    if (prev && (wasModal || inside)) focusUpdate(doc, prev);
    // (else the focus fixup: what is focused in it, no longer rendered,
    // loses the focus)
    if (doc && doc.__focused && shadowIncludingContains(d, doc.__focused)) focusUpdate(doc, null);
    g.setTimeout(() => d.dispatchEvent(uaEvent(new Event("close"))), 0);
  };
  // a request to close it (its close watcher's): cancel (cancelable),
  // then closed unless canceled; not while its cancel event is being
  // dispatched; not out of its document
  const requestCloseDialog = (d, result) => {
    if (!d.hasAttribute("open") || !d.isConnected || d.__cancelRunning) return;
    d.__cancelRunning = true;
    let go;
    try { go = d.dispatchEvent(uaEvent(new Event("cancel", { cancelable: true }))); }
    finally { d.__cancelRunning = false; }
    if (go) closeDialog(d, result);
  };
  Object.assign(ifaces.HTMLDialogElement.prototype, {
    show() { showDialog(this, false); },
    showModal() { showDialog(this, true); },
    close(result) { closeDialog(this, result === undefined ? null : result); },
    requestClose(result) { requestCloseDialog(this, result === undefined ? null : result); },
  });
  Object.defineProperty(ifaces.HTMLDialogElement.prototype, "returnValue", { configurable: true, enumerable: true,
    get() { return this.__returnValue === undefined ? "" : this.__returnValue; }, set(v) { this.__returnValue = String(v); } });
  Object.defineProperty(ifaces.HTMLDialogElement.prototype, "closedBy", { configurable: true, enumerable: true,
    get() { return closedByState(this); }, set(v) { this.setAttribute("closedby", String(v)); } });
  // a close request (Escape, its keydown not canceled): to the newest
  // close watcher, an open dialog's (not closedby="none") or an auto
  // popover's
  g.__closeRequest = () => {
    pruneDialogs();
    let dlg = null;
    for (let i = openDialogs.length - 1; i >= 0; i--) {
      const d = openDialogs[i];
      if (d.isConnected && closedByState(d) !== "none") { dlg = d; break; }
    }
    const pop = escapablePopover();
    if (pop && (!dlg || (pop.__cwSeq || 0) > (dlg.__cwSeq || 0))) { hidePopover(pop, true); return true; }
    if (dlg) { requestCloseDialog(dlg, null); return true; }
    return false;
  };
  // light dismiss (closedby="any"): the dialog a press, then its release,
  // fall in (the nearest open one around the target, the point in its
  // box); both the same and not the topmost: the topmost is asked to close
  const clickedDialog = (target, x, y) => {
    for (let n = target; n; n = n.parentNode || (n.nodeType === 11 && n.host ? n.host : null)) {
      if (n.nodeType === 1 && n.localName === "dialog" && n.hasAttribute("open")) {
        const r = n.getBoundingClientRect();
        return x >= r.left && x < r.right && y >= r.top && y < r.bottom ? n : null;
      }
    }
    return null;
  };
  g.__dialogLightDismiss = (kind, target, x, y) => {
    pruneDialogs();
    if (!openDialogs.length) return;
    const d = clickedDialog(target, x, y);
    if (kind === "down") { g.document.__dialogDown = d; return; }
    if (g.document.__dialogDown !== d) return;
    const top = openDialogs[openDialogs.length - 1];
    if (d === top || closedByState(top) !== "any") return;
    requestCloseDialog(top, null);
  };
  // ---- the Fullscreen API (the Fullscreen Standard): requestFullscreen(),
  // exitFullscreen(), fullscreenElement, fullscreenEnabled; their steps in
  // the next animation frame, the fullscreenchange and fullscreenerror
  // events there (the fullscreen steps), before its callbacks. A
  // document's fullscreen elements: fs.stack, in top-layer order (the top
  // layer approximated as the dialog's: the UA sheet's :fullscreen rule,
  // its highest z-index; :fullscreen the layout's, Nodes.fullscreen). The
  // window has the whole screen while the top document has one. A
  // same-origin frame's request fullscreens its iframe in its parent too
  // (one runtime: the parent's window is real); a cross-origin frame may
  // not (not yet: fullscreenEnabled false) ----
  const fs = { stack: [], pending: [], jobs: [], iframeFlag: new WeakSet() };
  g.__fs = fs;
  const fsParent = () => {
    if (g.parent === g) return null;
    try { const p = g.parent.__fs; return p && g.frameElement ? p : null; } catch (e) { return null; }
  };
  // (fully active: this realm's document, its frame not navigated away:
  // a realm left has no DOM any more)
  const fsFullyActive = doc => {
    if (!doc || doc !== g.document) return false;
    try { D("activation"); return true; } catch (e) { return false; }
  };
  // (the removing steps, done when next seen: an element taken out of its
  // document leaves the top layer, the fullscreen element's exit then;
  // one moved, out and in again, has lost its flag: the layout's,
  // Nodes.fullscreen, which a removal clears at once)
  const fsFlagged = e => { try { return e.matches(":fullscreen"); } catch (x) { return false; } };
  const fsGone = e => !e.isConnected || e.ownerDocument !== g.document || !fsFlagged(e);
  const fsPrune = () => {
    const gone = fs.stack.filter(fsGone);
    for (const e of gone) {
      if (!fs.stack.includes(e)) continue;
      if (fs.stack[fs.stack.length - 1] === e) fsExit(g.document, null);
      else fsUnfullscreen(e);
    }
  };
  fs.element = () => { fsPrune(); return fs.stack.length ? fs.stack[fs.stack.length - 1] : null; };
  const fsSet = (el, on) => { try { D("fullscreen", el.__h, on ? "1" : "0"); } catch (e) {} };
  const fsUnfullscreen = el => {
    const i = fs.stack.indexOf(el);
    if (i < 0) return;
    fs.stack.splice(i, 1);
    fs.iframeFlag.delete(el);
    fsSet(el, false);
  };
  fs.unfullscreen = fsUnfullscreen;
  fs.unfullscreenAll = () => { for (const e of fs.stack.slice()) fsUnfullscreen(e); };
  // fullscreen an element: the auto popovers it is not in hidden, its
  // fullscreen flag, the top of the top layer
  fs.within = (el, iframe) => {
    for (const p of openPopovers.slice().reverse())
      if (popoverState(p) === "auto" && !shadowIncludingContains(p, el)) hidePopover(p, true);
    const i = fs.stack.indexOf(el);
    if (i >= 0) fs.stack.splice(i, 1);
    fs.stack.push(el);
    if (iframe) fs.iframeFlag.add(el);
    fsSet(el, true);
  };
  fs.queue = (type, el) => { fs.pending.push([type, el]); g.__wantFrame(); };
  fs.later = f => { fs.jobs.push(f); g.__wantFrame(); };
  // the next frame's: the requests' and exits' steps (whether there are
  // events to fire), then the fullscreen steps (each pending event at its
  // element, if still in this document, else at the document)
  g.__fsJobs = () => {
    for (const f of fs.jobs.splice(0)) f();
    fsPrune();
    return fs.pending.length > 0;
  };
  g.__fsEvents = () => {
    for (const [type, el] of fs.pending.splice(0)) {
      const target = el.isConnected && el.ownerDocument === g.document ? el : g.document;
      target.dispatchEvent(uaEvent(new Event(type, { bubbles: true, composed: true })));
    }
    // (while fullscreen: frames go on, to see an element removed)
    if (fs.stack.length) g.__wantFrame();
  };
  // allowed to use "fullscreen" (Permissions Policy, as the document was
  // made: its iframe's attributes then; the default allowlist 'self'):
  // the top document; a same-origin frame's unless its iframe's
  // allow="fullscreen 'none'", if its parent's is (a cross-origin frame:
  // its iframe not seen here, not yet)
  let fsPolicy = null;
  g.__fsSnapshot = () => {
    fsPolicy = (() => {
      if (g.parent === g) return true;
      const f = g.frameElement;
      if (!f) return false;
      let ok = true;
      const rule = (f.getAttribute("allow") || "").split(";").map(s => s.trim().split(/\s+/)).find(a => a[0] === "fullscreen");
      if (rule) ok = !(rule.length > 1 && rule.slice(1).every(o => o === "'none'"));
      try { return ok && g.parent.document.fullscreenEnabled; } catch (e) { return false; }
    })();
  };
  const fsAllowed = () => { if (fsPolicy === null) g.__fsSnapshot(); return fsPolicy; };
  const HTML_NS = "http://www.w3.org/1999/xhtml";
  // the fullscreen element ready check
  const fsReady = el =>
    (el.namespaceURI === HTML_NS || (el.namespaceURI === "http://www.w3.org/2000/svg" && el.localName === "svg")
     || (el.namespaceURI === "http://www.w3.org/1998/Math/MathML" && el.localName === "math"))
    && !(el.namespaceURI === HTML_NS && el.localName === "dialog")
    && fsFullyActive(el.ownerDocument) && el.isConnected && fsAllowed()
    && !(el.namespaceURI === HTML_NS && isShowing(el));
  const transientActivation = () => { try { return D("activation")[1] === "1"; } catch (e) { return false; } };
  const fsRequest = (el, options, byUA) => {
    let doc = null;
    try { doc = el.ownerDocument; } catch (e) {}
    if (options !== undefined && options !== null && typeof options !== "object" && typeof options !== "function")
      return Promise.reject(new TypeError("requestFullscreen: the options are not a dictionary"));
    if (options && options.navigationUI !== undefined && !["auto", "show", "hide"].includes(String(options.navigationUI)))
      return Promise.reject(new TypeError("requestFullscreen: navigationUI is not auto, show or hide"));
    if (!fsFullyActive(doc)) return Promise.reject(new TypeError("requestFullscreen: the document is not fully active"));
    const error = !fsReady(el) || !(byUA || transientActivation());
    if (!error && !byUA) { try { D("consumeActivation"); } catch (e) {} }
    return new Promise((resolve, reject) => {
      const fail = () => {
        fs.queue("fullscreenerror", el);
        reject(new TypeError("requestFullscreen: refused (not allowed, not in the document, or not after the user's act)"));
      };
      // (refused: in a task of its own, its promise's reactions before
      // the event)
      if (error) { g.setTimeout(fail, 0); return; }
      fs.later(() => {
        if (el.ownerDocument !== doc || !fsReady(el)) { g.setTimeout(fail, 0); return; }
        if (fs.element() !== el) { fs.within(el, el.localName === "iframe"); fs.queue("fullscreenchange", el); }
        // (its iframe in the parent, and so on up: fullscreen there too)
        const p = fsParent();
        if (p) p.container(g.frameElement);
        resolve(undefined);
      });
    });
  };
  fs.container = el => {
    if (fs.element() !== el) { fs.within(el, false); fs.queue("fullscreenchange", el); }
    const p = fsParent();
    if (p) p.container(g.frameElement);
  };
  // the documents to unfullscreen: this, and up while each is a simple
  // fullscreen document (one fullscreen element) whose iframe was not
  // itself asked for
  const fsCollect = () => {
    const docs = [fs];
    for (let w = g;;) {
      const last = docs[docs.length - 1];
      if (last.stack.length !== 1) break;
      let p = null, f = null;
      try { p = w.parent !== w ? w.parent.__fs : null; f = w.frameElement; } catch (e) {}
      if (!p || !f || p.iframeFlag.has(f)) break;
      docs.push(p);
      w = w.parent;
    }
    return docs;
  };
  // the same-origin frames' documents in this one with a fullscreen element
  const fsDescendants = (win) => {
    const out = [];
    for (const f of win.document.querySelectorAll("iframe")) {
      try {
        const w = f.contentWindow, s = w && w.__fs;
        if (s && s.element()) out.push(s);
        if (w && w.document) out.push(...fsDescendants(w));
      } catch (e) {}
    }
    return out;
  };
  fs.descendants = () => fsDescendants(g);
  // exit fullscreen (resolve: its promise's, or null)
  const fsExit = (doc, settle) => {
    const top = fs.stack[fs.stack.length - 1];
    if (top && fsGone(top)) { fs.queue("fullscreenchange", top); fsUnfullscreen(top); }
    // (the top document's last one: the whole screen left, every document
    // fully exited)
    const docs = fsCollect();
    let topFs = docs[docs.length - 1];
    const resize = (() => { try { return g.top.__fs === topFs && topFs.stack.length <= 1; } catch (e) { return false; } })();
    fs.later(() => {
      if (!fs.stack.length) { if (settle) settle(); return; }
      const exitDocs = fsCollect();
      const desc = fs.descendants();
      for (const d of exitDocs) {
        const e = d.element();
        if (!e) continue;
        d.queue("fullscreenchange", e);
        if (resize) d.unfullscreenAll(); else d.unfullscreen(e);
      }
      for (const d of desc) {
        const e = d.element();
        if (e) { d.queue("fullscreenchange", e); d.unfullscreenAll(); }
      }
      if (settle) settle();
    });
  };
  fs.fullyExit = () => {
    // fully exit fullscreen: all but the fullscreen element, then its exit
    const e = fs.element();
    if (!e) return;
    for (const x of fs.stack.slice()) if (x !== e) fsUnfullscreen(x);
    fsExit(g.document, null);
  };
  // the user's exit (Escape, the window's): the top document's
  g.__fsUserExit = () => { fs.fullyExit(); };
  g.__fsActive = () => (fs.element() ? "1" : "0");
  Element.prototype.requestFullscreen = function (options) { return fsRequest(this, options, false); };
  // (the native controls' button: the user's own act)
  g.__fsToggle = el => {
    if (fs.element() === el) fs.fullyExit();
    else fsRequest(el, undefined, true).catch(() => {});
  };
  Object.defineProperties(Document.prototype, {
    fullscreenEnabled: { configurable: true, enumerable: true, get() { return fsFullyActive(this) && fsAllowed(); } },
    fullscreen: { configurable: true, enumerable: true, get() { return this.fullscreenElement !== null; } },
    exitFullscreen: { configurable: true, enumerable: true, writable: true, value: function exitFullscreen() {
      if (!fsFullyActive(this) || !fs.element()) return Promise.reject(new TypeError("exitFullscreen: no fullscreen element"));
      return new Promise(resolve => fsExit(this, () => resolve(undefined)));
    } } });
  // DocumentOrShadowRoot's fullscreenElement: the document's, retargeted
  // to this tree (a shadow host for an element in its shadow tree)
  const fsElementFor = scope => {
    if (scope.nodeType === 9 && !fsFullyActive(scope)) return null;
    if (scope.nodeType === 11 && !(scope.host && scope.host.isConnected)) return null;
    let c = fs.element();
    while (c) {
      const r = c.getRootNode();
      if (r === scope) return c;
      if (r && r.nodeType === 11 && r.host) c = r.host; else return null;
    }
    return null;
  };
  Object.defineProperty(Document.prototype, "fullscreenElement", { configurable: true, enumerable: true,
    get() { return fsElementFor(this); } });
  if (g.ShadowRoot) Object.defineProperty(g.ShadowRoot.prototype, "fullscreenElement", { configurable: true, enumerable: true,
    get() { return fsElementFor(this); } });
  for (const h of ["fullscreenchange", "fullscreenerror"])
    Object.defineProperty(Element.prototype, "on" + h, { configurable: true, enumerable: true,
      get() { return (this.__on && this.__on[h]) || null; },
      set(v) { (this.__on || (this.__on = {}))[h] = typeof v === "function" ? v : null; } });
  // WebDriver's Element Click for WPT's testdriver.js (its vendor file,
  // the runner's: ARIADNE_TESTDRIVER only): the user's press, release and
  // click at (x, y) on the element, their user activation
  g.__ariadneTestDriver = () => { try { return D("testDriver")[0] === "1"; } catch (e) { return false; } };
  // (the activation notification, the HTML Standard's: the element's
  // window, its ancestors' and its same-origin descendants', those this
  // runtime has)
  const activateDown = w => {
    for (const f of w.document.querySelectorAll("iframe")) {
      try {
        const c = f.contentWindow;
        // (a window of this runtime: same-origin; another's is a proxy)
        if (c && c !== w && typeof c.__ariadneActivateOne === "function") { c.__ariadneActivateOne(); activateDown(c); }
      } catch (e) {}
    }
  };
  g.__ariadneActivateOne = () => { try { D("testActivate"); } catch (e) {} };
  g.__ariadneActivate = () => {
    g.__ariadneActivateOne();
    for (let w = g; ;) {
      let p = null;
      try { p = w.parent !== w ? w.parent : null; if (p) p.__ariadneActivateOne(); } catch (e) { p = null; }
      if (!p) break;
      w = p;
    }
    try { activateDown(g); } catch (e) {}
  };
  g.__ariadneClick = (el, x, y) => {
    if (!g.__ariadneTestDriver()) throw new Error("not the test runner's");
    const w = el.ownerDocument && el.ownerDocument.defaultView;
    ((w && w.__ariadneActivate) || g.__ariadneActivate)();
    const base = { bubbles: true, cancelable: true, composed: true, view: g, clientX: x, clientY: y, screenX: x, screenY: y,
                   button: 0, detail: 1, pointerId: 1, pointerType: "mouse", isPrimary: true };
    const fire = ev => { ev.__byUser = true; return el.dispatchEvent(ev); };
    fire(new PointerEvent("pointerdown", { ...base, buttons: 1 }));
    fire(new MouseEvent("mousedown", { ...base, buttons: 1 }));
    fire(new PointerEvent("pointerup", { ...base, buttons: 0 }));
    fire(new MouseEvent("mouseup", { ...base, buttons: 0 }));
    fire(new PointerEvent("click", { ...base, buttons: 0 }));
  };
  g.__event = function (h, type, name, what, x, y) {
    g.__refreshNames();
    const n = wrap(h, type, name);
    let ev;
    if (what === "dblclick")
      ev = new MouseEvent("dblclick", { bubbles: true, cancelable: true, composed: true, view: g, detail: 2,
                                        clientX: x || 0, clientY: y || 0, screenX: x || 0, screenY: y || 0 });
    else if (what === "click")
      ev = new PointerEvent("click", { bubbles: true, cancelable: true, composed: true, view: g, detail: 1,
                                       clientX: x || 0, clientY: y || 0, screenX: x || 0, screenY: y || 0,
                                       pointerType: "mouse", isPrimary: true, pointerId: 1 });
    else if (what === "input") ev = new InputEvent("input", { bubbles: true, composed: true, inputType: "insertText" });
    else if (what === "submit") ev = new SubmitEvent("submit", { bubbles: true, cancelable: true });
    else if (what === "focus" || what === "blur") ev = new FocusEvent(what, { composed: true, view: g });
    else ev = new Event(what, { bubbles: what !== "load", cancelable: false });
    ev.__byUser = true;
    // the user's edit (too long, too short count only after one)
    if (what === "input") n.__userEdited = true;
    const ok = n.dispatchEvent(ev);
    // (a user's click on a popovertarget button: its activation, which
    // the window does not know)
    if (ok && what === "click") {
      let b = n;
      while (b && !(b.nodeType === 1 && (b.localName === "button" || b.localName === "input"))) b = b.parentNode;
      if (b) popoverTargetActivation(b);
    }
    return ok;
  };
  // the user's edit of a text control (Input Events 2, UI Events): before
  // it, beforeinput (cancelable: canceled, no edit), after it, input; each
  // with its inputType and data (null for a deletion or a line break)
  g.__inputEvent = function (h, type, name, before, inputType, data) {
    g.__refreshNames();
    const n = wrap(h, type, name);
    if (!before) n.__userEdited = true;
    const ev = new InputEvent(before ? "beforeinput" : "input",
                              { bubbles: true, cancelable: before, composed: true, view: g, inputType, data });
    ev.__byUser = true;
    return n.dispatchEvent(ev);
  };
  // ---- editing (the HTML Standard's contenteditable and designMode,
  // Input Events 2): the user's keys in an editing host, after a keydown
  // nobody canceled: beforeinput (cancelable), the edit at the selection,
  // input. Text, Backspace, Delete, Enter (a paragraph split). A press in
  // a host puts the caret at the end of the block pressed (not yet where
  // it was pressed) ----
  const editableValue = el => {
    const ce = el.getAttribute("contenteditable");
    if (ce === null) return null;
    const v = ce.toLowerCase();
    return v === "" || v === "true" || v === "plaintext-only" ? true : v === "false" ? false : null;
  };
  // the editing host of a node: its outermost editable ancestor
  function editingHost(n) {
    let host = null;
    for (let x = n && n.nodeType === 1 ? n : n && n.parentNode; x && x.nodeType === 1; x = x.parentNode) {
      const v = editableValue(x);
      if (v === true) host = x;
      else if (v === false) break;
    }
    if (host) return host;
    const d = n && (n.nodeType === 9 ? n : n.ownerDocument);
    if (d && d.__designMode === "on" && d.body && (n === d || d.body.contains(n) || n === d.documentElement)) return d.body;
    return null;
  }
  g.__editingHost = editingHost;
  Object.defineProperty(HTMLElement.prototype, "isContentEditable", { configurable: true, enumerable: true,
    get() { return !!editingHost(this); } });
  Object.defineProperty(HTMLElement.prototype, "contentEditable", { configurable: true, enumerable: true,
    get() { const v = this.getAttribute("contenteditable"); if (v === null) return "inherit";
      const l = v.toLowerCase(); return l === "" || l === "true" ? "true" : l === "false" ? "false" : l === "plaintext-only" ? "plaintext-only" : "inherit"; },
    set(v) { const l = String(v).toLowerCase();
      if (l === "inherit") this.removeAttribute("contenteditable");
      else if (["true", "false", "plaintext-only"].includes(l)) this.setAttribute("contenteditable", l);
      else throw new g.DOMException("contentEditable: " + v, "SyntaxError"); } });
  const blockNames = new Set(["p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "td", "th", "dd", "dt"]);
  const lastText = n => { for (let c = n.lastChild; c; c = c.previousSibling) { if (c.nodeType === 3) return c; if (c.nodeType === 1) { const t = lastText(c); if (t) return t; } } return null; };
  const textsIn = n => { const out = []; const w = x => { for (let c = x.firstChild; c; c = c.nextSibling) { if (c.nodeType === 3) out.push(c); else if (c.nodeType === 1) w(c); } }; w(n); return out; };
  // the caret at the end of an element's content (its last text, or in it)
  function caretAtEnd(sel, el) {
    const t = lastText(el);
    if (t) sel.collapse(t, t.length);
    else {
      // (an empty paragraph, a <br> its only child: in it, before the <br>)
      let b = el;
      while (b.lastElementChild && blockNames.has(b.lastElementChild.localName)) b = b.lastElementChild;
      sel.collapse(b, 0);
    }
  }
  // the selection's range inside the host (else the caret at its end)
  function editRange(host) {
    const sel = g.getSelection();
    if (!sel.rangeCount || !host.contains(sel.getRangeAt(0).startContainer)) caretAtEnd(sel, host);
    return sel.getRangeAt(0);
  }
  const fireInput = (host, type, inputType, data, cancelable) =>
    host.dispatchEvent(new InputEvent(type, { bubbles: true, cancelable, composed: true, inputType, data }));
  function insertText(host, text) {
    const sel = g.getSelection(), r = editRange(host);
    if (!r.collapsed) r.deleteContents();
    let c = r.startContainer, o = r.startOffset;
    if (c.nodeType === 3) { c.insertData(o, text); sel.collapse(c, o + text.length); return; }
    // (in an element: beside a text there, else a new text; a lone <br>,
    // an empty line's placeholder, gone)
    if (c.childNodes.length === 1 && c.firstChild.nodeType === 1 && c.firstChild.localName === "br") { c.removeChild(c.firstChild); o = 0; }
    const before = c.childNodes[o - 1];
    if (before && before.nodeType === 3) { const at = before.length; before.insertData(at, text); sel.collapse(before, at + text.length); return; }
    const t = (c.ownerDocument || g.document).createTextNode(text);
    c.insertBefore(t, c.childNodes[o] || null);
    sel.collapse(t, text.length);
  }
  function deleteChar(host, backward) {
    const sel = g.getSelection(), r = editRange(host);
    if (!r.collapsed) { r.deleteContents(); sel.collapse(r.startContainer, r.startOffset); return; }
    let c = r.startContainer, o = r.startOffset;
    if (c.nodeType !== 3) {
      // (between nodes: the text before, or after)
      const texts = textsIn(host);
      const kid = c.childNodes[backward ? o - 1 : o];
      const t = kid ? (kid.nodeType === 3 ? kid : backward ? lastText(kid) : textsIn(kid)[0]) : null;
      if (!t) return;
      c = t; o = backward ? t.length : 0;
      if (!texts.includes(t)) return;
    }
    const texts = textsIn(host), i = texts.indexOf(c);
    if (backward) {
      if (o === 0) { const p = texts[i - 1]; if (!p || !p.length) return; c = p; o = p.length; }
      const s = c.data, n = o >= 2 && /[\uDC00-\uDFFF]/.test(s[o - 1]) && /[\uD800-\uDBFF]/.test(s[o - 2]) ? 2 : 1;
      c.deleteData(o - n, n); sel.collapse(c, o - n);
    } else {
      if (o >= c.length) { const nx = texts[i + 1]; if (!nx || !nx.length) return; c = nx; o = 0; }
      const s = c.data, n = /[\uD800-\uDBFF]/.test(s[o]) && /[\uDC00-\uDFFF]/.test(s[o + 1] || "") ? 2 : 1;
      c.deleteData(o, n); sel.collapse(c, o);
    }
  }
  function insertParagraph(host) {
    const sel = g.getSelection(), r = editRange(host);
    if (!r.collapsed) r.deleteContents();
    let c = r.startContainer, o = r.startOffset;
    const doc = c.ownerDocument || g.document;
    // the block the caret is in (within the host)
    let block = c.nodeType === 1 ? c : c.parentNode;
    while (block && block !== host && !blockNames.has(block.localName)) block = block.parentNode;
    if (!block || block === host) {
      // (no block: a line break)
      const br = doc.createElement("br");
      if (c.nodeType === 3) { const after = c.splitText(o); after.parentNode.insertBefore(br, after); sel.collapse(after, 0); }
      else { c.insertBefore(br, c.childNodes[o] || null); sel.collapse(c, o + 1); }
      return;
    }
    // the block split at the caret: what follows it into a new one after
    const tail = doc.createRange();
    tail.setStart(c, o); tail.setEnd(block, block.childNodes.length);
    const moved = tail.extractContents();
    const nb = block.cloneNode(false);
    nb.appendChild(moved);
    block.parentNode.insertBefore(nb, block.nextSibling);
    // (empty texts the split left gone; an empty block its <br>, the
    // placeholder a line needs, which typing there replaces)
    for (const b of [block, nb]) for (const t of textsIn(b)) if (!t.length) t.parentNode.removeChild(t);
    for (const b of [block, nb]) if (!b.textContent && !b.querySelector("br,img")) b.appendChild(doc.createElement("br"));
    const first = textsIn(nb)[0];
    if (first) sel.collapse(first, 0); else sel.collapse(nb, 0);
  }
  // the caret moved by a key (its default action in a host): a character
  // left or right (across texts), a line up or down and a line's ends (the
  // layout's: the caret's box, then the position at a point beside it)
  // where a key moves a text position in a host: a character left or
  // right (across texts), a line up or down and a line's ends (the
  // layout's: the caret's box, then the position at a point beside it)
  function movedPosition(host, key, c, o) {
    if (key === "ArrowLeft" || key === "ArrowRight") {
      const texts = textsIn(host);
      if (c.nodeType !== 3) {
        const kid = c.childNodes[key === "ArrowLeft" ? o - 1 : o];
        const t = kid ? (kid.nodeType === 3 ? kid : key === "ArrowLeft" ? lastText(kid) : textsIn(kid)[0]) : null;
        if (!t) return null;
        c = t; o = key === "ArrowLeft" ? t.length : 0;
      }
      const i = texts.indexOf(c), s = c.data;
      if (key === "ArrowLeft") {
        if (o > 0) o -= (o >= 2 && /[\uDC00-\uDFFF]/.test(s[o - 1]) && /[\uD800-\uDBFF]/.test(s[o - 2])) ? 2 : 1;
        else { const p = texts[i - 1]; if (!p) return null; c = p; o = p.length; }
      } else {
        if (o < s.length) o += (/[\uD800-\uDBFF]/.test(s[o]) && /[\uDC00-\uDFFF]/.test(s[o + 1] || "")) ? 2 : 1;
        else { const nx = texts[i + 1]; if (!nx) return null; c = nx; o = 0; }
      }
      return [c, o];
    }
    const b = D("caretRect", c.__h, String(o));
    if (b.length < 3) return null;
    const x = +b[0], y = +b[1], h = +b[2];
    if (key === "Home" || key === "End") {
      const at = D("caretAt", String(key === "Home" ? -100000 : 100000), String(y + (h >> 1)));
      if (at.length >= 4) { const n = one(at.slice(0, 3)); if (host.contains(n)) return [n, +at[3]]; }
      return null;
    }
    // (up or down: points further away until one is on another line; the
    // gap between paragraphs has none)
    const up = key === "ArrowUp";
    for (let d = 2; d < 600; d += 6) {
      const at = D("caretAt", String(x), String(up ? y - d : y + h + d));
      if (at.length < 4) return null;
      const n = one(at.slice(0, 3));
      if (!host.contains(n)) return null;
      const rb = D("caretRect", n.__h, at[3]);
      if (rb.length >= 3 && (up ? +rb[1] + +rb[2] <= y : +rb[1] >= y + h)) return [n, +at[3]];
    }
    return null;
  }
  // the caret moved by a key; with Shift, the selection's focus (extended)
  function moveCaret(host, key, extend) {
    const sel = g.getSelection(), r = editRange(host);
    if (extend) {
      const p = movedPosition(host, key, sel.focusNode, sel.focusOffset);
      if (p) sel.extend(p[0], p[1]);
      return;
    }
    if (!r.collapsed) {
      const atStart = key === "ArrowLeft" || key === "ArrowUp" || key === "Home";
      sel.collapse(atStart ? r.startContainer : r.endContainer, atStart ? r.startOffset : r.endOffset);
      if (key === "ArrowLeft" || key === "ArrowRight") return;
    }
    const r2 = sel.getRangeAt(0);
    const p = movedPosition(host, key, r2.startContainer, r2.startOffset);
    if (p) sel.collapse(p[0], p[1]);
  }
  // the Clipboard API's events (the user's copy, cut, paste): at the
  // focused element, their clipboardData a DataTransfer; their default
  // actions the system's clipboard (the window's)
  const clipboardEvent = (target, type, data) => {
    const dt = new DataTransfer();
    if (data !== undefined) dt.setData("text/plain", data);
    const ev = new ClipboardEvent(type, { bubbles: true, cancelable: true, composed: true, clipboardData: dt });
    ev.__byUser = true;
    return { ok: target.dispatchEvent(ev), dt };
  };
  const clipboardWrite = t => { try { D("clipboardWrite", String(t)); } catch (e) {} };
  const clipboardRead = () => { try { return D("clipboardRead")[0] || ""; } catch (e) { return ""; } };
  // copy or cut: the selected text (or what the page put in clipboardData)
  // to the clipboard; cut's text then deleted (did is what deletes it)
  function copyOut(target, type, text, did) {
    const { ok, dt } = clipboardEvent(target, type);
    // (canceled: what the page put in clipboardData; the system's clipboard
    // holds text: text/plain, else text/html's text, its blocks as lines)
    if (!ok) {
      if (dt.types.includes("text/plain")) clipboardWrite(dt.getData("text/plain"));
      else if (dt.types.includes("text/html")) {
        const t = (target.ownerDocument || g.document).createElement("template");
        t.innerHTML = dt.getData("text/html").replace(/<\/(p|div|li|h[1-6]|tr)>|<br\s*\/?>/gi, m => m + "\n");
        clipboardWrite(t.content.textContent.replace(/\n+$/, ""));
      }
      return;
    }
    if (text) clipboardWrite(text);
    if (type === "cut" && text && did) did();
  }
  // a text control's keys in a frame (the window types into the top page's
  // fields itself, not a frame's): the text at its selection, Backspace and
  // Delete, Enter in a textarea, the caret moved; beforeinput and input
  // (CodeMirror's hidden textarea, in CryptPad's frame)
  const textTypes = new Set(["text", "search", "url", "tel", "email", "password", "number"]);
  const isTextControl = el => el && el.nodeType === 1 && el.namespaceURI === XHTML_NS
    && (el.localName === "textarea" || (el.localName === "input" && textTypes.has(el.type)))
    && !el.disabled && !el.readOnly;
  function controlKey(el, key, mods) {
    const v = el.value, s = el.selectionStart ?? v.length, e = el.selectionEnd ?? s;
    // (Ctrl+A, C, X, V: all selected, the clipboard's events and actions)
    if (mods.includes("c") && !mods.includes("a") && !mods.includes("m")) {
      const k = key.toLowerCase();
      const secret = el.localName === "input" && el.type === "password";
      if (k === "a") { el.setSelectionRange(0, v.length); return true; }
      if (k === "c" || k === "x") {
        copyOut(el, k === "c" ? "copy" : "cut", secret ? "" : v.slice(s, e), () => {
          if (el.dispatchEvent(new InputEvent("beforeinput", { bubbles: true, cancelable: true, composed: true, inputType: "deleteByCut" }))) {
            el.setRangeText("", s, e, "end");
            el.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, inputType: "deleteByCut" }));
          }
        });
        return true;
      }
      if (k === "v") {
        let text = clipboardRead();
        const { ok } = clipboardEvent(el, "paste", text);
        if (!ok) return true;
        if (el.localName === "input") text = text.replace(/[\r\n]+/g, " ");
        if (el.dispatchEvent(new InputEvent("beforeinput", { bubbles: true, cancelable: true, composed: true, inputType: "insertFromPaste", data: text }))) {
          el.setRangeText(text, s, e, "end");
          el.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, inputType: "insertFromPaste", data: text }));
        }
        return true;
      }
      return false;
    }
    if (mods.includes("c") || mods.includes("a") || mods.includes("m")) return false;
    // (Shift with an arrow, Home, End: the selection's focus moved, its
    // anchor kept)
    if (mods.includes("s") && ["ArrowLeft", "ArrowRight", "Home", "End"].includes(key)) {
      const back = el.selectionDirection === "backward";
      const anchor = back ? e : s, focus = back ? s : e;
      let f = focus;
      if (key === "ArrowLeft") f = Math.max(0, focus - (focus >= 2 && /[\uDC00-\uDFFF]/.test(v[focus - 1]) ? 2 : 1));
      else if (key === "ArrowRight") f = Math.min(v.length, focus + (/[\uD800-\uDBFF]/.test(v[focus]) ? 2 : 1));
      else if (key === "Home") f = el.localName === "textarea" ? v.lastIndexOf("\n", focus - 1) + 1 : 0;
      else { f = el.localName === "textarea" ? v.indexOf("\n", focus) : -1; if (f < 0) f = v.length; }
      el.setSelectionRange(Math.min(anchor, f), Math.max(anchor, f), f < anchor ? "backward" : "forward");
      return true;
    }
    const edit = (inputType, data, text, from, to, caret) => {
      if (!el.dispatchEvent(new InputEvent("beforeinput", { bubbles: true, cancelable: true, composed: true, inputType, data }))) return;
      el.setRangeText(text, from, to, "end");
      if (caret !== undefined) el.setSelectionRange(caret, caret);
      el.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, inputType, data }));
    };
    const prev = i => i - (i >= 2 && /[\uDC00-\uDFFF]/.test(v[i - 1]) && /[\uD800-\uDBFF]/.test(v[i - 2]) ? 2 : 1);
    const next = i => i + (/[\uD800-\uDBFF]/.test(v[i]) && /[\uDC00-\uDFFF]/.test(v[i + 1] || "") ? 2 : 1);
    if ([...key].length === 1) { edit("insertText", key, key, s, e); return true; }
    if (key === "Enter") { if (el.localName !== "textarea") return false; edit("insertLineBreak", null, "\n", s, e); return true; }
    if (key === "Backspace") { if (s !== e) edit("deleteContentBackward", null, "", s, e); else if (s > 0) edit("deleteContentBackward", null, "", prev(s), s); return true; }
    if (key === "Delete") { if (s !== e) edit("deleteContentForward", null, "", s, e); else if (s < v.length) edit("deleteContentForward", null, "", s, next(s)); return true; }
    if (key === "ArrowLeft") { const c = s !== e ? s : Math.max(0, prev(s)); el.setSelectionRange(c, c); return true; }
    if (key === "ArrowRight") { const c = s !== e ? e : Math.min(v.length, next(e)); el.setSelectionRange(c, c); return true; }
    if (key === "Home") { const c = el.localName === "textarea" ? v.lastIndexOf("\n", s - 1) + 1 : 0; el.setSelectionRange(c, c); return true; }
    if (key === "End") { let c = el.localName === "textarea" ? v.indexOf("\n", e) : -1; if (c < 0) c = v.length; el.setSelectionRange(c, c); return true; }
    return false;
  }
  // the default action of a key in an editing host (keydown not canceled)
  g.__editKey = function (target, key, mods) {
    if (g.parent !== g && isTextControl(target)) return controlKey(target, key, mods);
    const host = editingHost(target);
    if (!host) return false;
    g.__editingUsed();
    // (Ctrl+A, C, X, V: all of the host selected, the clipboard's events
    // and actions)
    if (mods.includes("c") && !mods.includes("a") && !mods.includes("m")) {
      const k = key.toLowerCase(), sel = g.getSelection();
      if (k === "a") { sel.selectAllChildren(host); return true; }
      if (k === "c" || k === "x") {
        copyOut(host, k === "c" ? "copy" : "cut", sel.toString(), () => {
          if (fireInput(host, "beforeinput", "deleteByCut", null, true)) {
            const r = editRange(host); r.deleteContents(); sel.collapse(r.startContainer, r.startOffset);
            fireInput(host, "input", "deleteByCut", null, false);
          }
        });
        return true;
      }
      if (k === "v") {
        const text = clipboardRead();
        const { ok } = clipboardEvent(host, "paste", text);
        if (!ok || !text) return true;
        if (!fireInput(host, "beforeinput", "insertFromPaste", text, true)) return true;
        // (its lines: paragraphs, as Enter makes them)
        const lines = text.replace(/\r\n?/g, "\n").split("\n");
        lines.forEach((l, i) => { if (i > 0) insertParagraph(host); if (l) insertText(host, l); });
        fireInput(host, "input", "insertFromPaste", text, false);
        return true;
      }
      return false;
    }
    if (mods.includes("c") || mods.includes("a") || mods.includes("m")) return false;
    if (["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End"].includes(key)) {
      moveCaret(host, key, mods.includes("s"));
      g.setTimeout(() => (host.ownerDocument || g.document).dispatchEvent(new Event("selectionchange")), 0);
      return true;
    }
    let inputType, data = null;
    if (key === "Backspace") inputType = "deleteContentBackward";
    else if (key === "Delete") inputType = "deleteContentForward";
    else if (key === "Enter") inputType = mods.includes("s") ? "insertLineBreak" : "insertParagraph";
    else if ([...key].length === 1) { inputType = "insertText"; data = key; }
    else return false;
    if (!fireInput(host, "beforeinput", inputType, data, true)) return true;
    if (inputType === "insertText") insertText(host, data);
    else if (inputType === "deleteContentBackward") deleteChar(host, true);
    else if (inputType === "deleteContentForward") deleteChar(host, false);
    else if (inputType === "insertParagraph" && editableValue(host) !== null && (host.getAttribute("contenteditable") || "").toLowerCase() === "plaintext-only") insertText(host, "\n");
    else if (inputType === "insertParagraph") insertParagraph(host);
    else insertParagraph(host);
    fireInput(host, "input", inputType, data, false);
    g.setTimeout(() => (host.ownerDocument || g.document).dispatchEvent(new Event("selectionchange")), 0);
    return true;
  };
  // a press in an editing host: the caret there (the end of the block
  // pressed), and the selection's change
  g.__editPress = function (target, x, y, mods) {
    const host = target && editingHost(target);
    // (a press out of any host: no caret drawn)
    if (!host) { pointer.editDrag = null; if (caretShown) { caretShown = ""; try { D("caret"); D("selection"); } catch (e) {} } return; }
    // (a drag from here selects, till the button is up)
    pointer.editDrag = host;
    g.__editingUsed();
    // (the text position pressed, the layout's; else the end of the block;
    // with Shift, the selection extended to it)
    const r = x === undefined ? [] : D("caretAt", String(x), String(y));
    const at = r.length >= 4 ? one(r.slice(0, 3)) : null;
    const sel = g.getSelection();
    if (at && host.contains(at)) {
      if (String(mods || "").includes("s") && sel.rangeCount && host.contains(sel.anchorNode)) sel.extend(at, +r[3]);
      else sel.collapse(at, +r[3]);
    }
    else {
      let b = target.nodeType === 1 ? target : target.parentNode;
      while (b && b !== host && !blockNames.has(b.localName)) b = b.parentNode;
      caretAtEnd(g.getSelection(), b || host);
    }
    g.setTimeout(() => (host.ownerDocument || g.document).dispatchEvent(new Event("selectionchange")), 0);
  };
  // ---- the user's pointer and keys as the page's events (UI Events,
  // Pointer Events 3): what Ariadne's window saw in a frame; each returns
  // "1" when the page prevented its default action ----
  const pointer = { over: null, capture: null, suppressMouse: false, lastX: 0, lastY: 0, editDrag: null };
  const userDispatch = (target, ev) => { ev.__byUser = true; return target.dispatchEvent(ev); };
  const ancestorsOf = n => { const out = []; for (let x = n; x; x = x.parentNode || (x.host || null)) if (x.nodeType === 1) out.push(x); return out; };
  // the hover's change (UI Events 4.3.3): out and leave from the old,
  // over and enter on the new (enter/leave: each element entered or left,
  // not bubbling)
  function hoverTo(next, base) {
    const prev = pointer.over;
    if (prev === next) return;
    const prevChain = prev && prev.isConnected ? ancestorsOf(prev) : [];
    const nextChain = next ? ancestorsOf(next) : [];
    if (prev && prev.isConnected) {
      userDispatch(prev, new PointerEvent("pointerout", { ...base, relatedTarget: next }));
      userDispatch(prev, new MouseEvent("mouseout", { ...base, relatedTarget: next }));
      for (const a of prevChain.filter(a => !nextChain.includes(a))) {
        userDispatch(a, new PointerEvent("pointerleave", { ...base, bubbles: false, cancelable: false, relatedTarget: next }));
        userDispatch(a, new MouseEvent("mouseleave", { ...base, bubbles: false, cancelable: false, relatedTarget: next }));
      }
    }
    pointer.over = next;
    if (next) {
      userDispatch(next, new PointerEvent("pointerover", { ...base, relatedTarget: prev }));
      userDispatch(next, new MouseEvent("mouseover", { ...base, relatedTarget: prev }));
      for (const a of nextChain.filter(a => !prevChain.includes(a)).reverse()) {
        userDispatch(a, new PointerEvent("pointerenter", { ...base, bubbles: false, cancelable: false, relatedTarget: prev }));
        userDispatch(a, new MouseEvent("mouseenter", { ...base, bubbles: false, cancelable: false, relatedTarget: prev }));
      }
    }
  }
  // kind: down, up, move; h: what is under the pointer ("" none); x, y:
  // in the viewport; button (0 main, 1 middle, 2 secondary), buttons (the
  // ones held, a bit each), detail (the click count), mods (s c a m)
  g.__pointer = function (kind, h, type, name, x, y, button, buttons, detail, mods) {
    g.__refreshNames();
    const hit = h ? wrap(h, type, name) : null;
    // (a press: open auto popovers it is not inside close, the light dismiss)
    if (kind === "down" && g.__popoverLightDismiss) g.__popoverLightDismiss(hit);
    if ((kind === "down" || kind === "up") && g.__dialogLightDismiss) g.__dialogLightDismiss(kind, hit, x, y);

    const m = String(mods || "");
    const base = { bubbles: true, cancelable: true, composed: true, view: g, clientX: x, clientY: y, screenX: x, screenY: y,
                   movementX: kind === "move" ? x - pointer.lastX : 0, movementY: kind === "move" ? y - pointer.lastY : 0,
                   button: kind === "move" ? -1 : button, buttons, detail: kind === "move" ? 0 : detail,
                   shiftKey: m.includes("s"), ctrlKey: m.includes("c"), altKey: m.includes("a"), metaKey: m.includes("m"),
                   pointerId: 1, pointerType: "mouse", isPrimary: true, width: 1, height: 1, pressure: buttons ? 0.5 : 0 };
    pointer.lastX = x; pointer.lastY = y;
    // (a captured pointer: its events at the capturing element; hover then
    // follows it, not the element under the pointer)
    if (pointer.capture && !pointer.capture.isConnected) pointer.capture = null;
    hoverTo(pointer.capture || hit, base);
    const target = pointer.capture || hit || g.document.body || g.document.documentElement;
    if (!target) return "0";
    const pt = { down: "pointerdown", up: "pointerup", move: "pointermove" }[kind];
    const mt = { down: "mousedown", up: "mouseup", move: "mousemove" }[kind];
    let prevented = !userDispatch(target, new PointerEvent(pt, { ...base, cancelable: kind !== "move" || true }));
    // (a pointerdown prevented: the mouse's compatibility events held back
    // till the pointer is up; Pointer Events 11)
    if (kind === "down") pointer.suppressMouse = prevented;
    if (!pointer.suppressMouse) prevented = !userDispatch(target, new MouseEvent(mt, base)) || prevented;
    if (kind === "down" && button === 2) prevented = !userDispatch(target, new PointerEvent("contextmenu", { ...base, buttons: 0 })) || prevented;
    // (a press in an editing host, not canceled: its caret, the default action)
    if (kind === "down" && button === 0 && hit && !prevented && g.__editPress) g.__editPress(hit, x, y, m);
    // (a drag from a press in an editing host: the selection's focus follows)
    if (kind === "move" && (buttons & 1) && pointer.editDrag && !prevented) {
      const r = D("caretAt", String(x), String(y));
      if (r.length >= 4) {
        const at = one(r.slice(0, 3)), sel = g.getSelection();
        if (pointer.editDrag.contains(at) && sel.rangeCount) sel.extend(at, +r[3]);
      }
    }
    if (kind === "up" && buttons === 0) pointer.editDrag = null;
    if (kind === "up" && buttons === 0) {
      pointer.suppressMouse = false;
      if (pointer.capture) {
        const c = pointer.capture;
        pointer.capture = null;
        userDispatch(c, new PointerEvent("lostpointercapture", { ...base, bubbles: true, cancelable: false }));
      }
    }
    return prevented ? "1" : "0";
  };
  // pointer capture (Pointer Events 10): the mouse's pointer, id 1
  Object.assign(Element.prototype, {
    setPointerCapture(id) {
      if (+id !== 1) throw new g.DOMException("setPointerCapture: no such pointer", "NotFoundError");
      if (!this.isConnected) throw new g.DOMException("setPointerCapture: not in the document", "InvalidStateError");
      if (pointer.capture === this) return;
      pointer.capture = this;
      const el = this;
      g.queueMicrotask(() => { if (pointer.capture === el) userDispatch(el, new PointerEvent("gotpointercapture", { bubbles: true, composed: true, pointerId: 1, pointerType: "mouse", isPrimary: true })); });
    },
    releasePointerCapture(id) {
      if (+id !== 1) throw new g.DOMException("releasePointerCapture: no such pointer", "NotFoundError");
      if (pointer.capture !== this) return;
      pointer.capture = null;
      userDispatch(this, new PointerEvent("lostpointercapture", { bubbles: true, composed: true, pointerId: 1, pointerType: "mouse", isPrimary: true }));
    },
    hasPointerCapture(id) { return +id === 1 && pointer.capture === this; },
  });
  // the wheel (UI Events 5): its event before the scroll, which it may stop
  g.__wheel = function (h, type, name, x, y, dx, dy, mods) {
    g.__refreshNames();
    const hit = h ? wrap(h, type, name) : null;
    const target = hit || g.document.body || g.document.documentElement;
    if (!target) return "0";
    const m = String(mods || "");
    const ev = new WheelEvent("wheel", { bubbles: true, cancelable: true, composed: true, view: g, clientX: x, clientY: y, screenX: x, screenY: y,
                                         deltaX: dx, deltaY: dy, deltaMode: 0, buttons: 0,
                                         shiftKey: m.includes("s"), ctrlKey: m.includes("c"), altKey: m.includes("a"), metaKey: m.includes("m") });
    return userDispatch(target, ev) ? "0" : "1";
  };
  // a key (UI Events 6): keydown (then keypress for a character, unless the
  // keydown was prevented), or keyup, at the focused element (else the body)
  g.__key = function (kind, key, code, keyCode, mods, repeat) {
    g.__refreshNames();
    const d = g.document;
    // (the focused element itself, in its shadow tree: the event's
    // retargeting shows its host outside)
    const f = d.__focused && d.__focused.isConnected ? d.__focused : null;
    const target = f || (d.activeElement && d.activeElement !== d.body ? d.activeElement : null) || d.body || d.documentElement;
    if (!target) return "0";
    const m = String(mods || "");
    const init = { bubbles: true, cancelable: true, composed: true, view: g, key, code, keyCode, which: keyCode, repeat: !!repeat,
                   shiftKey: m.includes("s"), ctrlKey: m.includes("c"), altKey: m.includes("a"), metaKey: m.includes("m") };
    if (kind === "up") return userDispatch(target, new KeyboardEvent("keyup", init)) ? "0" : "1";
    let ok = userDispatch(target, new KeyboardEvent("keydown", init));
    // (Escape, its keydown not canceled: a close request, to the newest
    // open dialog or popover)
    if (ok && key === "Escape" && g.__closeRequest && g.__closeRequest()) return "1";
    if (ok && ([...key].length === 1 || key === "Enter") && !init.ctrlKey && !init.altKey && !init.metaKey) {
      const cc = key === "Enter" ? 13 : key.codePointAt(0);
      ok = userDispatch(target, new KeyboardEvent("keypress", { ...init, keyCode: cc, charCode: cc, which: cc }));
    }
    // (in an editing host: the edit, its events; the window types nothing)
    if (ok && g.__editKey(target, key, m)) return "1";
    return ok ? "0" : "1";
  };
  // (after each of the window's calls into the scripts that may move the
  // selection, its caret told again: a range the page moved itself, or the
  // text edited around it, CKEditor's paste; once editing was used)
  for (const k of ["__runTimers", "__pointer", "__key", "__event", "__wheel"]) {
    const f = g[k];
    if (typeof f !== "function") continue;
    g[k] = function (...a) { try { return f.apply(this, a); } finally { if (editingUsed) tellCaret(); } };
  }
  // resources in (or not): their elements' load or error events (trusted,
  // not bubbling; imgs' pictures, links' sheets), [h, type, name, ok] each
  g.__loadsDone = function (list) {
    g.__refreshNames();
    for (const [h, type, name, ok] of list) {
      const ev = new Event(ok ? "load" : "error");
      ev.__byUser = true;
      const el = wrap(h, type, name);
      el.__loadSettled = true;
      el.dispatchEvent(ev);
    }
  };
  // the document's readiness (the HTML Standard's "the end"): interactive
  // (readystatechange, then DOMContentLoaded), complete (readystatechange,
  // then the window's load)
  const perfNow = () => typeof g.performance === "object" ? g.performance.now() : 0;
  // ---- Content Security Policy 3: the document's policies (its
  // response's Content-Security-Policy headers, its <meta http-equiv>s in
  // its head); script-src's (else default-src's) 'unsafe-eval' enforced:
  // without it, a string compiled as script (eval, the Function
  // constructors, a string timer) is refused ----
  const cspParse = text => text.split(",").map(policy => {
    const dirs = new Map();
    for (const part of policy.split(";")) {
      const tokens = part.trim().split(/[\t\n\f\r ]+/).filter(Boolean);
      if (!tokens.length) continue;
      const name = tokens[0].toLowerCase();
      if (!dirs.has(name)) dirs.set(name, tokens.slice(1).map(v => v.toLowerCase()));   // (a repeat ignored)
    }
    return dirs;
  });
  let evalBlocked = false;
  function cspPolicies() {
    const texts = [...D("csp")];
    const d = g.document, head = d && d.head;
    if (head) for (const m of head.querySelectorAll("meta[http-equiv]"))
      if (m.getAttribute("http-equiv").trim().toLowerCase() === "content-security-policy" && m.hasAttribute("content"))
        texts.push(m.getAttribute("content"));
    return texts.flatMap(cspParse);
  }
  function cspCheck() {
    if (evalBlocked) return;
    let policies;
    try { policies = cspPolicies(); } catch (e) { return; }
    const blocks = p => { const l = p.get("script-src") || p.get("default-src"); return l !== undefined && !l.includes("'unsafe-eval'"); };
    if (!policies.some(blocks)) return;
    evalBlocked = true;
    const refuse = () => {
      try {
        if (typeof g.SecurityPolicyViolationEvent === "function" && g.document)
          g.document.dispatchEvent(new g.SecurityPolicyViolationEvent("securitypolicyviolation", { bubbles: true, composed: true,
            blockedURI: "eval", violatedDirective: "script-src", effectiveDirective: "script-src", disposition: "enforce",
            documentURI: g.location.href }));
      } catch (e) {}
      return new EvalError("Refused to evaluate a string as JavaScript: 'unsafe-eval' is not an allowed source of script in the Content Security Policy");
    };
    Object.defineProperty(g, "eval", { value: { eval(x) { if (typeof x !== "string") return x; throw refuse(); } }.eval, writable: true, configurable: true });
    const ctors = [Function, Object.getPrototypeOf(async function () {}).constructor,
                   Object.getPrototypeOf(function* () {}).constructor, Object.getPrototypeOf(async function* () {}).constructor];
    for (const C of ctors) {
      const P = new Proxy(C, { apply() { throw refuse(); }, construct() { throw refuse(); } });
      Object.defineProperty(C.prototype, "constructor", { value: P, writable: true, configurable: true });
      if (C === Function) Object.defineProperty(g, "Function", { value: P, writable: true, configurable: true });
    }
    // (a string timer: not compiled, so never run; HTML's timer steps)
    for (const k of ["setTimeout", "setInterval"]) {
      const f = g[k];
      Object.defineProperty(g, k, { value: { [k](h, ...a) { if (typeof h !== "function") { refuse(); h = () => {}; } return f.call(this, h, ...a); } }[k],
                                    writable: true, configurable: true, enumerable: true });
    }
  }
  if (!g.SecurityPolicyViolationEvent && typeof Event === "function") {
    g.SecurityPolicyViolationEvent = class SecurityPolicyViolationEvent extends Event {
      constructor(type, init = {}) {
        super(type, init);
        for (const k of ["documentURI", "referrer", "blockedURI", "effectiveDirective", "violatedDirective", "originalPolicy", "sourceFile", "sample", "disposition"])
          Object.defineProperty(this, k, { value: init[k] === undefined ? (k === "disposition" ? "enforce" : "") : String(init[k]), enumerable: true, configurable: true });
        for (const k of ["statusCode", "lineNumber", "columnNumber"]) Object.defineProperty(this, k, { value: +init[k] || 0, enumerable: true, configurable: true });
      }
    };
  }
  g.__afterScripts = function () {
    cspCheck();
    navMarks.domInteractive = perfNow();
    g.__readyState = "interactive";
    g.document.dispatchEvent(new Event("readystatechange"));
    // (painted by now: the page is shown before its scripts end)
    if (g.__perfPaint && g.document.body && g.document.body.textContent.trim()) g.__perfPaint();
    navMarks.dclStart = perfNow();
    g.document.dispatchEvent(new Event("DOMContentLoaded", { bubbles: true }));
    navMarks.dclEnd = perfNow();
    // the load event: now, unless iframes, imgs or style sheets (a link's,
    // a <style>'s imports) still loading delay it (the HTML Standard's
    // "delay the load event": Ariadne calls __windowLoad once they are in)
    if (g.document.querySelector("iframe")) return;
    for (const e of g.document.querySelectorAll("link[href], style"))
      if (!e.__loadSettled && (e.localName === "style" || /(^|\s)stylesheet(\s|$)/i.test(e.getAttribute("rel") || ""))) return;
    for (const i of g.document.images)
      if ((i.hasAttribute("src") || i.hasAttribute("srcset")) && String(i.getAttribute("loading")).toLowerCase() !== "lazy"
          && !lazyOnce.has(i.__h) && !i.complete) return;
    g.__windowLoad();
  };
  let windowLoaded = false;
  g.__windowLoad = function () {
    if (windowLoaded) return;
    // (media elements selecting a resource: once they are done)
    if (g.__mediaHoldsLoad && g.__mediaHoldsLoad()) return;
    windowLoaded = true;
    navMarks.domComplete = perfNow();
    g.__readyState = "complete";
    g.document.dispatchEvent(new Event("readystatechange"));
    navMarks.loadStart = perfNow();
    g.dispatchEvent(new Event("load"));
    navMarks.loadEnd = perfNow();
    const ps = new Event("pageshow"); ps.persisted = false;
    g.dispatchEvent(ps);
  };
  // WebIDL's class strings: each interface's prototype its name
  // (Object.prototype.toString: "[object HTMLDivElement]"); the window's
  // Window; a document's by its kind
  for (const k of Object.getOwnPropertyNames(g)) {
    if (!/^[A-Z]/.test(k) || intrinsicNames.has(k)) continue;
    const C = Object.getOwnPropertyDescriptor(g, k).value;
    if (typeof C !== "function" || !C.prototype || C.prototype === Function.prototype) continue;
    if (Object.prototype.hasOwnProperty.call(C.prototype, Symbol.toStringTag)) continue;
    if (C.name !== k && C.name !== "") continue;
    try { Object.defineProperty(C.prototype, Symbol.toStringTag, { value: k, configurable: true }); } catch (e) {}
  }
  Object.defineProperty(Document.prototype, Symbol.toStringTag, { configurable: true,
    get() { return this.contentType === "text/html" ? "HTMLDocument" : this instanceof XMLDocument ? "XMLDocument" : "Document"; } });
  if (!g.HTMLDocument) g.HTMLDocument = Document;
  try { Object.defineProperty(g, Symbol.toStringTag, { value: "Window", configurable: true }); } catch (e) {}
  // ---- IndexedDB 3.0 (W3C): keys (numbers, dates, strings, binary,
  // arrays: their order), key paths, object stores and indexes (records
  // in key order; unique, multiEntry), key ranges, cursors, requests,
  // transactions (active while their task runs or their events are
  // dispatched; started by scope and mode, committed once nothing is
  // pending, aborted with their changes undone), connections and version
  // changes (versionchange, blocked, upgradeneeded); each origin's
  // databases, in this runtime ----
  class DOMStringList {
    constructor() { if (!internal) throw new TypeError("Illegal constructor"); }
    get length() { return this.__l.length; }
    item(i) { i = i >>> 0; return i < this.__l.length ? this.__l[i] : null; }
    contains(s) { return this.__l.includes(String(s)); }
    [Symbol.iterator]() { return this.__l.values(); }
  }
  function stringList(names) {
    internal = true;
    let l; try { l = new DOMStringList(); } finally { internal = false; }
    Object.defineProperty(l, "__l", { value: names.slice(), configurable: true });
    names.forEach((n, i) => Object.defineProperty(l, i, { value: n, enumerable: true }));
    return l;
  }
  const idbError = (name, m) => new g.DOMException(m, name);
  const make_ = C => { internal = true; try { return new C(); } finally { internal = false; } };
  const illegal = () => { if (!internal) throw new TypeError("Illegal constructor"); };

  // keys, internally: {t: 1 number, 2 date, 3 string, 4 binary, 5 array, v}
  const INVALID = null;
  function toKey(input, seen) {
    if (typeof input === "number") return isNaN(input) ? INVALID : { t: 1, v: input };
    if (typeof input === "string") return { t: 3, v: input };
    if (input instanceof Date) { const ms = input.getTime(); return isNaN(ms) ? INVALID : { t: 2, v: ms }; }
    if (input instanceof ArrayBuffer || ArrayBuffer.isView(input)) {
      if (input instanceof ArrayBuffer && input.detached) return INVALID;
      const bytes = input instanceof ArrayBuffer ? new Uint8Array(input.slice(0))
        : new Uint8Array(input.buffer.slice(input.byteOffset, input.byteOffset + input.byteLength));
      return { t: 4, v: bytes };
    }
    if (Array.isArray(input)) {
      seen = seen || new Set();
      if (seen.has(input)) return INVALID;
      seen.add(input);
      const out = [];
      for (let i = 0; i < input.length; i++) {
        if (!Object.prototype.hasOwnProperty.call(input, i)) return INVALID;
        const k = toKey(input[i], seen);
        if (k === INVALID) return INVALID;
        out.push(k);
      }
      seen.delete(input);
      return { t: 5, v: out };
    }
    return INVALID;
  }
  function fromKey(k) {
    switch (k.t) {
      case 1: case 3: return k.v;
      case 2: return new Date(k.v);
      case 4: return k.v.slice().buffer;
      default: return k.v.map(fromKey);
    }
  }
  function cmpKey(a, b) {
    if (a.t !== b.t) return a.t < b.t ? -1 : 1;
    switch (a.t) {
      case 1: case 2: return a.v === b.v ? 0 : a.v < b.v ? -1 : 1;
      case 3: return a.v === b.v ? 0 : a.v < b.v ? -1 : 1;
      case 4: {
        const n = Math.min(a.v.length, b.v.length);
        for (let i = 0; i < n; i++) if (a.v[i] !== b.v[i]) return a.v[i] < b.v[i] ? -1 : 1;
        return a.v.length === b.v.length ? 0 : a.v.length < b.v.length ? -1 : 1;
      }
      default: {
        const n = Math.min(a.v.length, b.v.length);
        for (let i = 0; i < n; i++) { const c = cmpKey(a.v[i], b.v[i]); if (c) return c; }
        return a.v.length === b.v.length ? 0 : a.v.length < b.v.length ? -1 : 1;
      }
    }
  }
  const mustKey = (v, what) => { const k = toKey(v); if (k === INVALID) throw idbError("DataError", what + ": not a valid key"); return k; };

  // key paths: "" (the value), "a.b.c", or a list of those
  const identRe = /^[A-Za-z_$ª-￿][\w$ª-￿]*$/;
  function validKeyPath(p) {
    if (typeof p === "string") return p === "" || p.split(".").every(s => identRe.test(s));
    if (Array.isArray(p)) return p.length > 0 && p.every(x => typeof x === "string" && validKeyPath(x));
    return false;
  }
  function normKeyPath(p) {
    if (p === null || p === undefined) return null;
    if (typeof p !== "string" && p && typeof p[Symbol.iterator] === "function" && typeof p !== "string") return Array.from(p, String);
    return String(p);
  }
  // a value's key at a key path (undefined: none there)
  function evalKeyPath(value, path) {
    if (Array.isArray(path)) {
      const out = [];
      for (const p of path) { const v = evalKeyPath(value, p); if (v === undefined) return undefined; out.push(v); }
      return out;
    }
    if (path === "") return value;
    for (const id of path.split(".")) {
      if (typeof value === "string" && id === "length") value = value.length;
      else if (Array.isArray(value) && id === "length") value = value.length;
      else if (value instanceof Blob && (id === "size" || id === "type")) value = value[id];
      else if (typeof File !== "undefined" && value instanceof File && (id === "name" || id === "lastModified")) value = value[id];
      else if (value !== null && typeof value === "object" && Object.prototype.hasOwnProperty.call(value, id)) value = value[id];
      else return undefined;
    }
    return value;
  }
  // a generated key put into the value, at the key path (false: it cannot be)
  function canInject(value, path) {
    const ids = path.split(".");
    ids.pop();
    for (const id of ids) {
      if (value === null || typeof value !== "object") return false;
      if (!Object.prototype.hasOwnProperty.call(value, id)) return true;
      value = value[id];
    }
    return value !== null && typeof value === "object";
  }
  function inject(value, path, key) {
    const ids = path.split(".");
    const last = ids.pop();
    for (const id of ids) {
      if (!Object.prototype.hasOwnProperty.call(value, id)) Object.defineProperty(value, id, { value: {}, writable: true, enumerable: true, configurable: true });
      value = value[id];
    }
    Object.defineProperty(value, last, { value: key, writable: true, enumerable: true, configurable: true });
  }

  // records: sorted arrays of {key, pk, value} (an object store's: pk = key)
  function lowerBound(recs, key, pk) {
    let lo = 0, hi = recs.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1, r = recs[mid];
      let c = cmpKey(r.key, key);
      if (c === 0 && pk) c = cmpKey(r.pk, pk);
      if (c < 0) lo = mid + 1; else hi = mid;
    }
    return lo;
  }
  function upperBound(recs, key, pk) {
    let lo = 0, hi = recs.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1, r = recs[mid];
      let c = cmpKey(r.key, key);
      if (c === 0 && pk) c = cmpKey(r.pk, pk);
      if (c <= 0) lo = mid + 1; else hi = mid;
    }
    return lo;
  }
  function insertRec(recs, rec) { recs.splice(lowerBound(recs, rec.key, rec.pk), 0, rec); }

  class IDBKeyRange {
    constructor() { illegal(); }
    get lower() { return this.__lo ? fromKey(this.__lo) : undefined; }
    get upper() { return this.__hi ? fromKey(this.__hi) : undefined; }
    get lowerOpen() { return this.__loOpen; }
    get upperOpen() { return this.__hiOpen; }
    includes(key) {
      if (arguments.length < 1) throw new TypeError("includes: a key is needed");
      return inRange(this, mustKey(key, "includes"));
    }
    static only(v) { return makeRange(mustKey(v, "only"), mustKey(v, "only"), false, false); }
    static lowerBound(v, open = false) { return makeRange(mustKey(v, "lowerBound"), null, !!open, true); }
    static upperBound(v, open = false) { return makeRange(null, mustKey(v, "upperBound"), true, !!open); }
    static bound(a, b, lo = false, hi = false) {
      const ka = mustKey(a, "bound"), kb = mustKey(b, "bound"), c = cmpKey(ka, kb);
      if (c > 0 || (c === 0 && (lo || hi))) throw idbError("DataError", "bound: the lower bound is above the upper");
      return makeRange(ka, kb, !!lo, !!hi);
    }
  }
  function makeRange(lo, hi, loOpen, hiOpen) {
    const r = make_(IDBKeyRange);
    Object.assign(r, { __lo: lo, __hi: hi, __loOpen: loOpen, __hiOpen: hiOpen });
    return r;
  }
  function inRange(r, k) {
    if (r.__lo) { const c = cmpKey(k, r.__lo); if (c < 0 || (c === 0 && r.__loOpen)) return false; }
    if (r.__hi) { const c = cmpKey(k, r.__hi); if (c > 0 || (c === 0 && r.__hiOpen)) return false; }
    return true;
  }
  // a query (a key, a range; null: all) to a range
  function toRange(q, nullDisallowed, what) {
    if (q instanceof IDBKeyRange) return q;
    if (q === undefined || q === null) {
      if (nullDisallowed) throw idbError("DataError", what + ": a key or a key range is needed");
      return makeRange(null, null, true, true);
    }
    const k = mustKey(q, what);
    return makeRange(k, k, false, false);
  }

  // ---- the databases (each origin's), and their connections ----
  const idbOrigins = new Map();
  const databasesOf = () => {
    const o = String(g.location && g.location.origin);
    if (!idbOrigins.has(o)) idbOrigins.set(o, new Map());
    return idbOrigins.get(o);
  };
  // a database: {name, version, stores: Map(name -> store), connections: Set, queue: [steps]}
  // a store: {name, keyPath, autoIncrement, gen, recs, indexes: Map(name -> index), deleted}
  // an index: {name, keyPath, unique, multiEntry, recs, deleted}
  function indexKeys(ix, value) {
    const v = evalKeyPath(value, ix.keyPath);
    if (v === undefined) return [];
    if (ix.multiEntry && Array.isArray(v)) {
      const out = [];
      for (const x of v) { const k = toKey(x); if (k !== INVALID && !out.some(o => cmpKey(o, k) === 0)) out.push(k); }
      return out;
    }
    const k = toKey(v);
    return k === INVALID ? [] : [k];
  }
  function removeRecord(store, i) {
    const rec = store.recs[i];
    store.recs.splice(i, 1);
    for (const ix of store.indexes.values()) ix.recs = ix.recs.filter(r => cmpKey(r.pk, rec.key) !== 0);
  }
  // store a record (no overwrite: add's): its key; a constraint: the error
  function storeRecord(store, value, key, noOverwrite) {
    if (store.autoIncrement) {
      if (!key) {
        if (!(store.gen <= 9007199254740992)) throw idbError("ConstraintError", "the key generator is exhausted");
        key = { t: 1, v: store.gen++ };
        if (store.keyPath !== null) inject(value, store.keyPath, key.v);
      } else if (key.t === 1 && key.v >= store.gen) store.gen = key.v >= 9007199254740992 ? Infinity : Math.floor(key.v) + 1;
    }
    const i = lowerBound(store.recs, key);
    const exists = i < store.recs.length && cmpKey(store.recs[i].key, key) === 0;
    if (exists && noOverwrite) throw idbError("ConstraintError", "add: a record of this key exists already");
    const keysOf = new Map();
    for (const ix of store.indexes.values()) {
      const ks = indexKeys(ix, value);
      if (ix.unique) for (const k of ks) {
        const j = lowerBound(ix.recs, k);
        if (j < ix.recs.length && cmpKey(ix.recs[j].key, k) === 0 && !(exists && cmpKey(ix.recs[j].pk, key) === 0))
          throw idbError("ConstraintError", "a unique index (" + ix.name + ") has this key already");
      }
      keysOf.set(ix, ks);
    }
    if (exists) removeRecord(store, i);
    insertRec(store.recs, { key, pk: key, value });
    for (const [ix, ks] of keysOf) for (const k of ks) insertRec(ix.recs, { key: k, pk: key });
    return key;
  }

  // ---- requests ----
  class IDBRequest extends EventTarget {
    constructor() { illegal(); super(); }
    get result() { if (this.__ready !== "done") throw idbError("InvalidStateError", "result: the request is pending"); return this.__result; }
    get error() { if (this.__ready !== "done") throw idbError("InvalidStateError", "error: the request is pending"); return this.__error; }
    get source() { return this.__source; }
    get transaction() { return this.__tx; }
    get readyState() { return this.__ready; }
    __getParent() { return this.__tx || null; }
  }
  class IDBOpenDBRequest extends IDBRequest {}
  class IDBVersionChangeEvent extends Event {
    constructor(type, init = {}) {
      super(type, init);
      this.__old = init.oldVersion === undefined ? 0 : +init.oldVersion;
      this.__new = init.newVersion === undefined || init.newVersion === null ? null : +init.newVersion;
    }
    get oldVersion() { return this.__old; }
    get newVersion() { return this.__new; }
  }
  function newRequest(C, source, tx) {
    const r = make_(C);
    Object.assign(r, { __ready: "pending", __result: undefined, __error: null, __source: source, __tx: tx || null });
    return r;
  }

  // ---- transactions ----
  class IDBTransaction extends EventTarget {
    constructor() { illegal(); super(); }
    get objectStoreNames() { return stringList(this.__mode === "versionchange" ? [...this.__db.__state.stores.keys()].sort() : this.__scope); }
    get mode() { return this.__mode; }
    get durability() { return this.__durability; }
    get db() { return this.__db; }
    get error() { return this.__error; }
    objectStore(name) {
      if (this.__state === "finished") throw idbError("InvalidStateError", "objectStore: the transaction has finished");
      name = String(name);
      const st = this.__db.__state.stores.get(name);
      if (!st || (this.__mode !== "versionchange" && !this.__scope.includes(name))) throw idbError("NotFoundError", "objectStore: no store " + name + " in its scope");
      let w = this.__stores.get(st);
      if (!w) { w = make_(IDBObjectStore); Object.assign(w, { __st: st, __tx: this, __indexes: new Map() }); this.__stores.set(st, w); }
      return w;
    }
    abort() {
      if (this.__state === "committing" || this.__state === "finished") throw idbError("InvalidStateError", "abort: the transaction has finished");
      abortTx(this, null);
    }
    commit() {
      if (this.__state !== "active") throw idbError("InvalidStateError", "commit: the transaction is not active");
      this.__commitAsked = true;
      this.__state = "committing";
      runTx(this);
    }
    __getParent() { return this.__db; }
  }
  function newTx(db, scope, mode, durability) {
    const t = make_(IDBTransaction);
    Object.assign(t, { __db: db, __scope: scope, __mode: mode, __durability: durability, __state: "active", __error: null,
                       __queue: [], __stores: new Map(), __started: false, __running: false, __undo: null, __commitAsked: false });
    db.__txs.add(t);
    const dbs = db.__state;
    dbs.txQueue.push(t);
    // inactive once the task that made it ends
    g.setTimeout(() => { if (t.__state === "active") { t.__state = "inactive"; runTx(t); } }, 0);
    g.setTimeout(() => startTxs(dbs), 0);
    return t;
  }
  const overlaps = (a, b) => a.__mode === "versionchange" || b.__mode === "versionchange" || a.__scope.some(s => b.__scope.includes(s));
  // the transactions that may start: none before them, unfinished, with an
  // overlapping scope and either of them a writer
  function startTxs(dbs) {
    const live = dbs.txQueue.filter(t => t.__state !== "finished");
    dbs.txQueue = live;
    live.forEach((t, i) => {
      if (t.__started) return;
      const blocked = live.slice(0, i).some(u => overlaps(t, u) && (t.__mode !== "readonly" || u.__mode !== "readonly"));
      if (!blocked) { t.__started = true; snapshotFor(t); runTx(t); }
    });
  }
  // what an abort restores: the stores' records, generators and indexes as
  // they were (a version change: the whole schema)
  function snapshotFor(t) {
    const dbs = t.__db.__state;
    const copyStore = s => ({ s, name: s.name, gen: s.gen, recs: s.recs.slice(), deleted: s.deleted,
                              indexes: [...s.indexes.values()].map(ix => ({ ix, name: ix.name, recs: ix.recs.slice(), deleted: ix.deleted })),
                              indexMap: new Map(s.indexes) });
    if (t.__mode === "versionchange") t.__undo = { stores: new Map(dbs.stores), each: [...dbs.stores.values()].map(copyStore) };
    else if (t.__mode === "readwrite") t.__undo = { each: t.__scope.map(n => dbs.stores.get(n)).filter(Boolean).map(copyStore) };
  }
  function restore(t) {
    const u = t.__undo, dbs = t.__db.__state;
    if (!u) return;
    if (u.stores) {
      for (const s of dbs.stores.values()) if (!u.stores.has(s.name) || u.stores.get(s.name) !== s) s.deleted = true;
      dbs.stores = u.stores;
    }
    for (const c of u.each) {
      Object.assign(c.s, { name: c.name, gen: c.gen, recs: c.recs, deleted: c.deleted, indexes: c.indexMap });
      for (const s of c.s.indexes.values()) if (!c.indexes.some(i => i.ix === s)) s.deleted = true;
      for (const i of c.indexes) Object.assign(i.ix, { name: i.name, recs: i.recs, deleted: i.deleted });
    }
  }
  // its requests, one a task, in order; then (none left, inactive) its commit
  function runTx(t) {
    if (!t.__started || t.__running || t.__state === "finished") return;
    t.__running = true;
    g.setTimeout(() => {
      t.__running = false;
      if (t.__state === "finished") return;
      const r = t.__queue.find(q => !q.done);
      if (r) { doRequest(t, r); runTx(t); return; }
      if (t.__state === "inactive" || t.__state === "committing") commitTx(t);
    }, 0);
  }
  function fire(target, ev) {
    target.dispatchEvent(ev);
    return ev;
  }
  // the jobs the listeners queued, run while the transaction is active
  // (HTML's microtask checkpoint, after a callback)
  const checkpoint = () => { if (typeof g.__microtaskCheckpoint === "function") g.__microtaskCheckpoint(); };
  // an event at a request, its transaction active meanwhile (not once
  // committing: commit()'s); a listener's exception: the transaction aborted
  function fireActive(t, req, ev) {
    const committing = t.__state === "committing";
    if (!committing) t.__state = "active";
    fire(req, ev);
    checkpoint();
    if (t.__state === "active") t.__state = "inactive";
    return !committing && ev.__threw && t.__state !== "finished";
  }
  function doRequest(t, q) {
    q.done = true;
    const req = q.req;
    let result, err = null;
    try { result = q.op(); } catch (e) { if (e instanceof g.DOMException) err = e; else throw e; }
    if (t.__state === "finished") return;
    req.__ready = "done";
    if (err) {
      req.__result = undefined; req.__error = err;
      const ev = new Event("error", { bubbles: true, cancelable: true });
      if (fireActive(t, req, ev)) abortTx(t, idbError("AbortError", "an error event's listener threw"));
      else if (!ev.defaultPrevented && t.__state !== "finished") abortTx(t, err);
    } else {
      req.__result = result; req.__error = null;
      if (q.cursor) q.cursor.__gotValue = result !== null;
      if (fireActive(t, req, new Event("success"))) abortTx(t, idbError("AbortError", "a success event's listener threw"));
    }
  }
  function finishTx(t) {
    t.__state = "finished";
    t.__db.__txs.delete(t);
    startTxs(t.__db.__state);
    connectionsMayClose(t.__db.__state);
  }
  function commitTx(t) {
    t.__state = "committing";
    t.__undo = null;
    finishTx(t);
    fire(t, new Event("complete"));
    if (t.__onDone) t.__onDone(false);
  }
  function abortTx(t, error) {
    if (t.__state === "finished") return;
    restore(t);
    t.__error = error;
    t.__state = "finished";
    // its requests not done: an AbortError each
    for (const q of t.__queue) if (!q.done) {
      q.done = true;
      Object.assign(q.req, { __ready: "done", __result: undefined, __error: idbError("AbortError", "the transaction was aborted") });
      fire(q.req, new Event("error", { bubbles: true, cancelable: true }));
    }
    t.__db.__txs.delete(t);
    startTxs(t.__db.__state);
    connectionsMayClose(t.__db.__state);
    g.setTimeout(() => {
      fire(t, new Event("abort", { bubbles: true }));
      if (t.__onDone) t.__onDone(true);
    }, 0);
  }
  // a request placed in a transaction: the checks every one has
  function placeRequest(t, source, op, opts = {}) {
    const req = opts.req || newRequest(IDBRequest, source, t);
    t.__queue.push({ req, op, done: false, cursor: opts.cursor });
    runTx(t);
    return req;
  }
  function active(t, what) {
    if (t.__state !== "active") throw idbError("TransactionInactiveError", what + ": the transaction is not active");
  }
  function writable(t, what) {
    if (t.__mode === "readonly") throw idbError("ReadOnlyError", what + ": the transaction is read-only");
  }

  // ---- object stores ----
  const clone = v => g.structuredClone(v);
  class IDBObjectStore {
    constructor() { illegal(); }
    get name() { return this.__st.name; }
    set name(v) {
      v = String(v);
      const t = this.__tx, st = this.__st;
      if (t.__mode !== "versionchange") throw idbError("InvalidStateError", "name: only in a version change");
      if (st.deleted) throw idbError("InvalidStateError", "name: the store was deleted");
      active(t, "name");
      if (v === st.name) return;
      const stores = t.__db.__state.stores;
      if (stores.has(v)) throw idbError("ConstraintError", "name: a store of that name exists");
      stores.delete(st.name); st.name = v; stores.set(v, st);
    }
    get keyPath() { const p = this.__st.keyPath; return Array.isArray(p) ? (this.__kp || (this.__kp = p.slice())) : p; }
    get indexNames() { return stringList(this.__st.deleted ? [] : [...this.__st.indexes.keys()].sort()); }
    get transaction() { return this.__tx; }
    get autoIncrement() { return this.__st.autoIncrement; }
    __check(what, write) {
      if (this.__st.deleted) throw idbError("InvalidStateError", what + ": the store was deleted");
      active(this.__tx, what);
      if (write) writable(this.__tx, what);
    }
    __put(value, key, noOverwrite, what) {
      this.__check(what, true);
      const st = this.__st;
      let k = null;
      if (st.keyPath !== null && key !== undefined) throw idbError("DataError", what + ": a key given, and the store has a key path");
      if (st.keyPath === null && !st.autoIncrement && key === undefined) throw idbError("DataError", what + ": no key, and the store has no key path nor generator");
      if (key !== undefined) k = mustKey(key, what);
      const t = this.__tx, was = t.__state;
      t.__state = "inactive";
      let v;
      try { v = clone(value); } finally { t.__state = was; }
      if (st.keyPath !== null) {
        const kv = evalKeyPath(v, st.keyPath);
        if (kv !== undefined) {
          k = toKey(kv);
          if (k === INVALID) throw idbError("DataError", what + ": the value's key is not a valid key");
        } else if (!st.autoIncrement) throw idbError("DataError", what + ": the value has no key at the key path");
        else if (!canInject(v, st.keyPath)) throw idbError("DataError", what + ": the generated key cannot be put in the value");
      }
      return placeRequest(this.__tx, this, () => fromKey(storeRecord(st, v, k, noOverwrite)));
    }
    put(value, key) { return this.__put(value, key, false, "put"); }
    add(value, key) { return this.__put(value, key, true, "add"); }
    delete(query) {
      this.__check("delete", true);
      const r = toRange(query, true, "delete"), st = this.__st;
      return placeRequest(this.__tx, this, () => {
        for (let i = st.recs.length - 1; i >= 0; i--) if (inRange(r, st.recs[i].key)) removeRecord(st, i);
        return undefined;
      });
    }
    clear() {
      this.__check("clear", true);
      const st = this.__st;
      return placeRequest(this.__tx, this, () => { st.recs = []; for (const ix of st.indexes.values()) ix.recs = []; return undefined; });
    }
    get(query) {
      this.__check("get");
      const r = toRange(query, true, "get"), st = this.__st;
      return placeRequest(this.__tx, this, () => { const rec = st.recs.find(x => inRange(r, x.key)); return rec ? clone(rec.value) : undefined; });
    }
    getKey(query) {
      this.__check("getKey");
      const r = toRange(query, true, "getKey"), st = this.__st;
      return placeRequest(this.__tx, this, () => { const rec = st.recs.find(x => inRange(r, x.key)); return rec ? fromKey(rec.key) : undefined; });
    }
    __all(query, count, what, f, records) {
      this.__check(what);
      const o = allOptions(query, count, what, records), st = this.__st;
      return placeRequest(this.__tx, this, () => collect(st.recs, o, false).map(f));
    }
    getAll(query, count) { return this.__all(query, count, "getAll", rec => clone(rec.value)); }
    getAllKeys(query, count) { return this.__all(query, count, "getAllKeys", rec => fromKey(rec.key)); }
    getAllRecords(options) { return this.__all(options, undefined, "getAllRecords", rec => idbRecord(rec.key, rec.key, clone(rec.value)), true); }
    count(query) {
      this.__check("count");
      const r = toRange(query, false, "count"), st = this.__st;
      return placeRequest(this.__tx, this, () => st.recs.filter(x => inRange(r, x.key)).length);
    }
    openCursor(query, direction = "next") { return openCursor(this, query, direction, false, "openCursor"); }
    openKeyCursor(query, direction = "next") { return openCursor(this, query, direction, true, "openKeyCursor"); }
    index(name) {
      name = String(name);
      const t = this.__tx;
      if (this.__st.deleted) throw idbError("InvalidStateError", "index: the store was deleted");
      if (t.__state === "finished") throw idbError("InvalidStateError", "index: the transaction has finished");
      const ix = this.__st.indexes.get(name);
      if (!ix) throw idbError("NotFoundError", "index: no index " + name);
      let w = this.__indexes.get(ix);
      if (!w) { w = make_(IDBIndex); Object.assign(w, { __ix: ix, __store: this }); this.__indexes.set(ix, w); }
      return w;
    }
    createIndex(name, keyPath, options = {}) {
      name = String(name);
      const t = this.__tx, st = this.__st;
      if (t.__mode !== "versionchange") throw idbError("InvalidStateError", "createIndex: only in a version change");
      if (st.deleted) throw idbError("InvalidStateError", "createIndex: the store was deleted");
      active(t, "createIndex");
      if (st.indexes.has(name)) throw idbError("ConstraintError", "createIndex: an index of that name exists");
      keyPath = normKeyPath(keyPath);
      if (!validKeyPath(keyPath)) throw idbError("SyntaxError", "createIndex: not a valid key path");
      const unique = !!(options && options.unique), multiEntry = !!(options && options.multiEntry);
      if (Array.isArray(keyPath) && multiEntry) throw idbError("InvalidAccessError", "createIndex: multiEntry with a list key path");
      const ix = { name, keyPath, unique, multiEntry, recs: [], deleted: false };
      st.indexes.set(name, ix);
      // its records, from the store's (a unique index the records break:
      // the version change aborted)
      let broken = false;
      for (const rec of st.recs) for (const k of indexKeys(ix, rec.value)) {
        if (unique && ix.recs.some(r => cmpKey(r.key, k) === 0)) broken = true;
        insertRec(ix.recs, { key: k, pk: rec.key });
      }
      if (broken) g.setTimeout(() => abortTx(t, idbError("ConstraintError", "createIndex: the records break the unique index")), 0);
      return this.index(name);
    }
    deleteIndex(name) {
      name = String(name);
      const t = this.__tx, st = this.__st;
      if (t.__mode !== "versionchange") throw idbError("InvalidStateError", "deleteIndex: only in a version change");
      if (st.deleted) throw idbError("InvalidStateError", "deleteIndex: the store was deleted");
      active(t, "deleteIndex");
      const ix = st.indexes.get(name);
      if (!ix) throw idbError("NotFoundError", "deleteIndex: no index " + name);
      st.indexes.delete(name); ix.deleted = true;
    }
  }
  // getAll's, getAllKeys' and getAllRecords' query: a key or a key range
  // (and a count), or IndexedDB 3.0's IDBGetAllOptions {query, count, direction}
  const potentialRange = q => q instanceof IDBKeyRange || typeof q === "number" || typeof q === "string" || q instanceof Date
    || Array.isArray(q) || q instanceof ArrayBuffer || ArrayBuffer.isView(q);
  function allOptions(q, count, what, records) {
    let query = q, direction = "next";
    if (records || !potentialRange(q)) {
      const o = q === undefined || q === null ? {} : q;
      if (typeof o !== "object" && typeof o !== "function") throw new TypeError(what + ": not an IDBGetAllOptions");
      query = o.query;
      count = o.count;
      direction = o.direction === undefined ? "next" : String(o.direction);
      if (!["next", "nextunique", "prev", "prevunique"].includes(direction)) throw new TypeError(what + ": no such direction: " + direction);
    }
    const range = toRange(query, false, what);
    return { range, count: count === undefined ? 0 : enforceRange(count, what), direction };
  }
  // the records in range, in the direction (unique: an index's first of
  // each key), at most count
  function collect(recs, o, isIndex) {
    const out = [], r = o.range, prev = o.direction.startsWith("prev"), unique = isIndex && o.direction.endsWith("unique");
    const inR = recs.filter(x => inRange(r, x.key));
    let list = inR;
    if (unique) list = inR.filter((x, i) => i === 0 || cmpKey(inR[i - 1].key, x.key) !== 0);
    if (prev) list = list.slice().reverse();
    for (const rec of list) { if (o.count && out.length >= o.count) break; out.push(rec); }
    return out;
  }
  class IDBRecord {
    constructor() { illegal(); }
    get key() { return this.__k; }
    get primaryKey() { return this.__pk; }
    get value() { return this.__v; }
  }
  function idbRecord(k, pk, v) {
    const r = make_(IDBRecord);
    Object.assign(r, { __k: fromKey(k), __pk: fromKey(pk), __v: v });
    return r;
  }
  function enforceRange(n, what) {
    n = Number(n);
    if (!isFinite(n) || n < 0 || n > 4294967295) throw new TypeError(what + ": count out of range");
    return Math.trunc(n);
  }

  // ---- indexes ----
  class IDBIndex {
    constructor() { illegal(); }
    get name() { return this.__ix.name; }
    set name(v) {
      v = String(v);
      const t = this.__store.__tx, ix = this.__ix, st = this.__store.__st;
      if (t.__mode !== "versionchange") throw idbError("InvalidStateError", "name: only in a version change");
      if (ix.deleted || st.deleted) throw idbError("InvalidStateError", "name: the index was deleted");
      active(t, "name");
      if (v === ix.name) return;
      if (st.indexes.has(v)) throw idbError("ConstraintError", "name: an index of that name exists");
      st.indexes.delete(ix.name); ix.name = v; st.indexes.set(v, ix);
    }
    get objectStore() { return this.__store; }
    get keyPath() { const p = this.__ix.keyPath; return Array.isArray(p) ? (this.__kp || (this.__kp = p.slice())) : p; }
    get multiEntry() { return this.__ix.multiEntry; }
    get unique() { return this.__ix.unique; }
    __check(what) {
      if (this.__ix.deleted || this.__store.__st.deleted) throw idbError("InvalidStateError", what + ": the index was deleted");
      active(this.__store.__tx, what);
    }
    __value(rec) {
      const st = this.__store.__st, i = lowerBound(st.recs, rec.pk);
      return clone(st.recs[i].value);
    }
    get(query) {
      this.__check("get");
      const r = toRange(query, true, "get"), ix = this.__ix;
      return placeRequest(this.__store.__tx, this, () => { const rec = ix.recs.find(x => inRange(r, x.key)); return rec ? this.__value(rec) : undefined; });
    }
    getKey(query) {
      this.__check("getKey");
      const r = toRange(query, true, "getKey"), ix = this.__ix;
      return placeRequest(this.__store.__tx, this, () => { const rec = ix.recs.find(x => inRange(r, x.key)); return rec ? fromKey(rec.pk) : undefined; });
    }
    __all(query, count, what, f, records) {
      this.__check(what);
      const o = allOptions(query, count, what, records), ix = this.__ix;
      return placeRequest(this.__store.__tx, this, () => collect(ix.recs, o, true).map(f));
    }
    getAll(query, count) { return this.__all(query, count, "getAll", rec => this.__value(rec)); }
    getAllKeys(query, count) { return this.__all(query, count, "getAllKeys", rec => fromKey(rec.pk)); }
    getAllRecords(options) { return this.__all(options, undefined, "getAllRecords", rec => idbRecord(rec.key, rec.pk, this.__value(rec)), true); }
    count(query) {
      this.__check("count");
      const r = toRange(query, false, "count"), ix = this.__ix;
      return placeRequest(this.__store.__tx, this, () => ix.recs.filter(x => inRange(r, x.key)).length);
    }
    openCursor(query, direction = "next") { return openCursor(this, query, direction, false, "openCursor"); }
    openKeyCursor(query, direction = "next") { return openCursor(this, query, direction, true, "openKeyCursor"); }
  }

  // ---- cursors ----
  class IDBCursor {
    constructor() { illegal(); }
    get source() { return this.__source; }
    get direction() { return this.__dir; }
    get key() { return this.__key ? (this.__keyV === undefined ? (this.__keyV = fromKey(this.__key)) : this.__keyV) : undefined; }
    get primaryKey() { return this.__pk ? (this.__pkV === undefined ? (this.__pkV = fromKey(this.__pk)) : this.__pkV) : undefined; }
    get request() { return this.__request; }
    __tx() { return this.__isIndex ? this.__source.__store.__tx : this.__source.__tx; }
    __gone() { return this.__isIndex ? (this.__source.__ix.deleted || this.__source.__store.__st.deleted) : this.__source.__st.deleted; }
    __again(what) {
      const t = this.__tx();
      active(t, what);
      if (this.__gone()) throw idbError("InvalidStateError", what + ": the source was deleted");
      if (!this.__gotValue) throw idbError("InvalidStateError", what + ": the cursor is being iterated, or is past its end");
    }
    advance(count) {
      count = Number(count);
      if (!isFinite(count) || count < 1 || count > 4294967295) throw new TypeError("advance: count must be at least 1");
      this.__again("advance");
      this.__gotValue = false;
      this.__request.__ready = "pending";
      placeRequest(this.__tx(), this.__source, () => iterate(this, null, null, Math.trunc(count)), { req: this.__request, cursor: this });
    }
    continue(key) {
      this.__again("continue");
      let k = null;
      if (key !== undefined) {
        k = mustKey(key, "continue");
        const c = cmpKey(k, this.__key);
        if ((this.__dir.startsWith("next") && c <= 0) || (this.__dir.startsWith("prev") && c >= 0))
          throw idbError("DataError", "continue: the key is not beyond the cursor's");
      }
      this.__gotValue = false;
      this.__request.__ready = "pending";
      placeRequest(this.__tx(), this.__source, () => iterate(this, k, null, 1), { req: this.__request, cursor: this });
    }
    continuePrimaryKey(key, primaryKey) {
      active(this.__tx(), "continuePrimaryKey");
      if (this.__gone()) throw idbError("InvalidStateError", "continuePrimaryKey: the source was deleted");
      if (!this.__isIndex) throw idbError("InvalidAccessError", "continuePrimaryKey: only an index's cursor");
      if (this.__dir !== "next" && this.__dir !== "prev") throw idbError("InvalidAccessError", "continuePrimaryKey: not with a unique direction");
      if (!this.__gotValue) throw idbError("InvalidStateError", "continuePrimaryKey: the cursor is being iterated, or is past its end");
      const k = mustKey(key, "continuePrimaryKey"), p = mustKey(primaryKey, "continuePrimaryKey");
      const c = cmpKey(k, this.__key), cp = cmpKey(p, this.__pk);
      if (this.__dir === "next" && (c < 0 || (c === 0 && cp <= 0))) throw idbError("DataError", "continuePrimaryKey: not beyond the cursor");
      if (this.__dir === "prev" && (c > 0 || (c === 0 && cp >= 0))) throw idbError("DataError", "continuePrimaryKey: not beyond the cursor");
      this.__gotValue = false;
      this.__request.__ready = "pending";
      placeRequest(this.__tx(), this.__source, () => iterate(this, k, p, 1), { req: this.__request, cursor: this });
    }
    update(value) {
      const t = this.__tx();
      active(t, "update");
      writable(t, "update");
      if (this.__gone()) throw idbError("InvalidStateError", "update: the source was deleted");
      if (!this.__gotValue || this.__keyOnly) throw idbError("InvalidStateError", "update: no value at the cursor");
      const store = this.__isIndex ? this.__source.__store : this.__source, st = store.__st;
      const v = clone(value);
      if (st.keyPath !== null) {
        const kv = evalKeyPath(v, st.keyPath), k = kv === undefined ? INVALID : toKey(kv);
        if (k === INVALID || cmpKey(k, this.__pk) !== 0) throw idbError("DataError", "update: the value's key is not the cursor's");
      }
      const pk = this.__pk;
      return placeRequest(t, this, () => fromKey(storeRecord(st, v, pk, false)));
    }
    delete() {
      const t = this.__tx();
      active(t, "delete");
      writable(t, "delete");
      if (this.__gone()) throw idbError("InvalidStateError", "delete: the source was deleted");
      if (!this.__gotValue || this.__keyOnly) throw idbError("InvalidStateError", "delete: no value at the cursor");
      const st = (this.__isIndex ? this.__source.__store : this.__source).__st, pk = this.__pk;
      return placeRequest(t, this, () => {
        const i = lowerBound(st.recs, pk);
        if (i < st.recs.length && cmpKey(st.recs[i].key, pk) === 0) removeRecord(st, i);
        return undefined;
      });
    }
  }
  class IDBCursorWithValue extends IDBCursor {
    get value() { return this.__value; }
  }
  function openCursor(source, query, direction, keyOnly, what) {
    const isIndex = source instanceof IDBIndex;
    source.__check(what);
    direction = String(direction);
    if (!["next", "nextunique", "prev", "prevunique"].includes(direction)) throw new TypeError(what + ": no such direction: " + direction);
    const range = toRange(query, false, what);
    const c = make_(keyOnly ? IDBCursor : IDBCursorWithValue);
    Object.assign(c, { __source: source, __dir: direction, __range: range, __keyOnly: keyOnly, __isIndex: isIndex,
                       __key: null, __pk: null, __value: undefined, __gotValue: false, __pos: null });
    const t = isIndex ? source.__store.__tx : source.__tx;
    const req = newRequest(IDBRequest, source, t);
    c.__request = req;
    return placeRequest(t, source, () => iterate(c, null, null, 1), { req, cursor: c });
  }
  // the spec's "iterate a cursor": the next (or previous) record in range,
  // beyond [key] (and [pk]), [count] times; null at the end
  function iterate(c, key, pk, count) {
    const recs = c.__isIndex ? c.__source.__ix.recs : c.__source.__st.recs, r = c.__range;
    const next = c.__dir.startsWith("next"), unique = c.__dir.endsWith("unique");
    let pos = c.__pos;
    let found = null;
    for (let n = 0; n < count; n++) {
      found = null;
      if (next) {
        // the first record at or above the lowest of the bounds
        let i = 0;
        if (r.__lo) i = r.__loOpen ? upperBound(recs, r.__lo) : lowerBound(recs, r.__lo);
        if (key) i = Math.max(i, pk ? lowerBound(recs, key, pk) : lowerBound(recs, key));
        if (pos) i = Math.max(i, unique ? upperBound(recs, pos.key) : upperBound(recs, pos.key, pos.pk));
        if (i < recs.length && inRange(r, recs[i].key)) found = recs[i];
      } else {
        let i = recs.length - 1;
        if (r.__hi) i = (r.__hiOpen ? lowerBound(recs, r.__hi) : upperBound(recs, r.__hi)) - 1;
        if (key) i = Math.min(i, (pk ? upperBound(recs, key, pk) : upperBound(recs, key)) - 1);
        if (pos) i = Math.min(i, (unique ? lowerBound(recs, pos.key) : lowerBound(recs, pos.key, pos.pk)) - 1);
        if (i >= 0 && inRange(r, recs[i].key)) {
          found = recs[i];
          // prevunique: the first record of that key
          if (unique) { const j = lowerBound(recs, found.key); if (inRange(r, recs[j].key)) found = recs[j]; }
        }
      }
      if (!found) break;
      pos = found;
      key = null; pk = null;
    }
    if (!found) {
      Object.assign(c, { __key: null, __pk: null, __value: undefined, __keyV: undefined, __pkV: undefined, __pos: null });
      return null;
    }
    c.__pos = found;
    Object.assign(c, { __key: found.key, __pk: found.pk, __keyV: undefined, __pkV: undefined });
    if (!c.__keyOnly) {
      const st = c.__isIndex ? c.__source.__store.__st : c.__source.__st;
      const rec = c.__isIndex ? st.recs[lowerBound(st.recs, found.pk)] : found;
      c.__value = rec ? clone(rec.value) : undefined;
    }
    return c;
  }

  // ---- connections ----
  class IDBDatabase extends EventTarget {
    constructor() { illegal(); super(); }
    get name() { return this.__state.name; }
    get version() { return this.__version; }
    get objectStoreNames() { return stringList([...this.__state.stores.keys()].sort()); }
    createObjectStore(name, options = {}) {
      name = String(name);
      const t = this.__upgrade;
      if (!t || t.__state === "finished") throw idbError("InvalidStateError", "createObjectStore: only in a version change");
      active(t, "createObjectStore");
      const keyPath = normKeyPath(options && options.keyPath !== undefined ? options.keyPath : null);
      const autoIncrement = !!(options && options.autoIncrement);
      if (keyPath !== null && !validKeyPath(keyPath)) throw idbError("SyntaxError", "createObjectStore: not a valid key path");
      if (this.__state.stores.has(name)) throw idbError("ConstraintError", "createObjectStore: a store of that name exists");
      if (autoIncrement && (keyPath === "" || Array.isArray(keyPath))) throw idbError("InvalidAccessError", "createObjectStore: a generator with an empty or list key path");
      const st = { name, keyPath, autoIncrement, gen: 1, recs: [], indexes: new Map(), deleted: false };
      this.__state.stores.set(name, st);
      return t.objectStore(name);
    }
    deleteObjectStore(name) {
      name = String(name);
      const t = this.__upgrade;
      if (!t || t.__state === "finished") throw idbError("InvalidStateError", "deleteObjectStore: only in a version change");
      active(t, "deleteObjectStore");
      const st = this.__state.stores.get(name);
      if (!st) throw idbError("NotFoundError", "deleteObjectStore: no store " + name);
      this.__state.stores.delete(name); st.deleted = true;
      for (const ix of st.indexes.values()) ix.deleted = true;
    }
    transaction(storeNames, mode = "readonly", options = {}) {
      if (this.__upgrade && this.__upgrade.__state !== "finished") throw idbError("InvalidStateError", "transaction: a version change is running");
      if (this.__closePending) throw idbError("InvalidStateError", "transaction: the connection is closing");
      const names = typeof storeNames === "string" ? [storeNames] : Array.from(storeNames, String);
      const scope = [...new Set(names)].sort();
      for (const n of scope) if (!this.__state.stores.has(n)) throw idbError("NotFoundError", "transaction: no store " + n);
      if (!scope.length) throw idbError("InvalidAccessError", "transaction: no stores");
      mode = String(mode);
      if (mode !== "readonly" && mode !== "readwrite") throw new TypeError("transaction: no such mode: " + mode);
      const durability = options && options.durability !== undefined ? String(options.durability) : "default";
      if (!["default", "strict", "relaxed"].includes(durability)) throw new TypeError("transaction: no such durability: " + durability);
      return newTx(this, scope, mode, durability);
    }
    close() { this.__closePending = true; connectionsMayClose(this.__state); }
  }
  // connections closing once their transactions are done; version changes
  // and deletions waiting for them
  function connectionsMayClose(dbs) {
    for (const c of [...dbs.connections]) if (c.__closePending && c.__txs.size === 0) dbs.connections.delete(c);
    if (dbs.waiting) { const w = dbs.waiting; if ([...dbs.connections].every(c => c === w.except)) { dbs.waiting = null; g.setTimeout(w.go, 0); } }
  }
  function connectionOf(dbs) {
    const c = make_(IDBDatabase);
    Object.assign(c, { __state: dbs, __version: dbs.version, __closePending: false, __txs: new Set(), __upgrade: null });
    dbs.connections.add(c);
    return c;
  }
  // a database's open and delete requests, one after the other
  function enqueue(dbs, step) {
    dbs.queue.push(step);
    if (dbs.queue.length === 1) g.setTimeout(step, 0);
  }
  function dequeue(dbs) {
    dbs.queue.shift();
    if (dbs.queue.length) g.setTimeout(dbs.queue[0], 0);
  }
  // the other connections told of a version change (versionchange), the
  // request told it waits (blocked), then [go] once they have closed
  function waitForOthers(dbs, except, request, oldV, newV, go) {
    const others = [...dbs.connections].filter(c => c !== except && !c.__closePending);
    for (const c of others) fire(c, new IDBVersionChangeEvent("versionchange", { oldVersion: oldV, newVersion: newV }));
    g.setTimeout(() => {
      if ([...dbs.connections].some(c => c !== except && !c.__closePending))
        fire(request, new IDBVersionChangeEvent("blocked", { oldVersion: oldV, newVersion: newV }));
      dbs.waiting = { except, go };
      connectionsMayClose(dbs);
    }, 0);
  }
  class IDBFactory {
    constructor() { illegal(); }
    open(name, version) {
      if (arguments.length < 1) throw new TypeError("open: a name is needed");
      name = String(name);
      if (version !== undefined) {
        version = Number(version);
        if (!isFinite(version) || version < 1 || version > 9007199254740991) throw new TypeError("open: the version must be a positive integer");
        version = Math.trunc(version);
      }
      if (String(g.location && g.location.origin) === "null") throw idbError("SecurityError", "open: an opaque origin has no databases");
      const req = newRequest(IDBOpenDBRequest, null, null);
      const dbsMap = databasesOf();
      if (!dbsMap.has(name)) dbsMap.set(name, { name, version: 0, stores: new Map(), connections: new Set(), queue: [], txQueue: [], waiting: null });
      const dbs = dbsMap.get(name);
      enqueue(dbs, () => {
        const done = (err, result) => {
          req.__ready = "done";
          if (err) { req.__result = undefined; req.__error = err; fire(req, new Event("error", { bubbles: true, cancelable: true })); }
          else { req.__result = result; req.__error = null; fire(req, new Event("success")); }
          dequeue(dbs);
        };
        if (!dbsMap.has(name)) dbsMap.set(name, dbs);
        const v = version === undefined ? (dbs.version || 1) : version;
        if (v < dbs.version) return done(idbError("VersionError", "open: the database's version is higher"));
        const conn = connectionOf(dbs);
        if (v === dbs.version) return done(null, conn);
        const oldV = dbs.version;
        waitForOthers(dbs, conn, req, oldV, v, () => {
          // the upgrade: a version change transaction over every store
          dbs.version = v; conn.__version = v;
          const t = newTx(conn, [...dbs.stores.keys()].sort(), "versionchange", "default");
          conn.__upgrade = t;
          t.__onDone = aborted => {
            req.__tx = null;
            if (aborted) {
              dbs.version = oldV; conn.__version = oldV;
              if (oldV === 0) dbsMap.delete(name);
              conn.__closePending = true; connectionsMayClose(dbs);
              done(idbError("AbortError", "open: the upgrade was aborted"));
            } else if (conn.__closePending) done(idbError("AbortError", "open: the connection was closed"));
            else done(null, conn);
          };
          req.__ready = "done"; req.__result = conn; req.__tx = t;
          t.__started = true; snapshotFor(t);
          if (fireActive(t, req, new IDBVersionChangeEvent("upgradeneeded", { oldVersion: oldV, newVersion: v })))
            abortTx(t, idbError("AbortError", "an upgradeneeded listener threw"));
          else runTx(t);
        });
      });
      return req;
    }
    deleteDatabase(name) {
      if (arguments.length < 1) throw new TypeError("deleteDatabase: a name is needed");
      name = String(name);
      if (String(g.location && g.location.origin) === "null") throw idbError("SecurityError", "deleteDatabase: an opaque origin has no databases");
      const req = newRequest(IDBOpenDBRequest, null, null);
      const dbsMap = databasesOf();
      const dbs = dbsMap.get(name) || { name, version: 0, stores: new Map(), connections: new Set(), queue: [], txQueue: [], waiting: null };
      enqueue(dbs, () => {
        const oldV = dbsMap.has(name) ? dbs.version : 0;
        waitForOthers(dbs, null, req, oldV, null, () => {
          if (dbsMap.get(name) === dbs) dbsMap.delete(name);
          for (const s of dbs.stores.values()) s.deleted = true;
          dbs.stores = new Map(); dbs.version = 0;
          req.__ready = "done"; req.__result = undefined;
          fire(req, new IDBVersionChangeEvent("success", { oldVersion: oldV, newVersion: null }));
          dequeue(dbs);
        });
      });
      return req;
    }
    databases() {
      return Promise.resolve([...databasesOf().values()].filter(d => d.version > 0).map(d => ({ name: d.name, version: d.version })));
    }
    cmp(a, b) {
      if (arguments.length < 2) throw new TypeError("cmp: two keys are needed");
      return cmpKey(mustKey(a, "cmp"), mustKey(b, "cmp"));
    }
  }
  const indexedDB = make_(IDBFactory);
  Object.defineProperty(g, "indexedDB", { configurable: true, enumerable: true, get() { return indexedDB; } });
  for (const [C, events] of [[IDBRequest, ["success", "error"]], [IDBOpenDBRequest, ["blocked", "upgradeneeded"]],
                             [IDBTransaction, ["abort", "complete", "error"]], [IDBDatabase, ["abort", "close", "error", "versionchange"]]])
    for (const h of events) Object.defineProperty(C.prototype, "on" + h, { configurable: true, enumerable: true,
      get() { return (this.__on && this.__on[h]) || null; },
      set(v) { (this.__on || (this.__on = {}))[h] = typeof v === "function" ? v : null; } });
  Object.assign(g, { IDBFactory, IDBDatabase, IDBObjectStore, IDBIndex, IDBKeyRange, IDBCursor, IDBCursorWithValue,
                     IDBRequest, IDBOpenDBRequest, IDBTransaction, IDBVersionChangeEvent, IDBRecord, DOMStringList });
  for (const C of [IDBFactory, IDBDatabase, IDBObjectStore, IDBIndex, IDBKeyRange, IDBCursor, IDBCursorWithValue,
                   IDBRequest, IDBOpenDBRequest, IDBTransaction, IDBVersionChangeEvent, IDBRecord, DOMStringList])
    Object.defineProperty(C.prototype, Symbol.toStringTag, { value: C.name, configurable: true });
  realWindowOpen = g.open;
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
    // (native: lone surrogates to U+FFFD; the loop below made a new string
    // a character at a time for every URL parsed)
    if (typeof s.toWellFormed === "function") return s.toWellFormed();
    if (!/[\uD800-\uDFFF]/.test(s)) return s;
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
  // (a URL and base parsed before: its record again, a copy, as the
  // setters change a URL's own; pages parse the same ones over and over,
  // the parse in JavaScript: 0.5 to 1 s of a page's scripts a minute)
  const parseCache = new Map();
  const cloneRecord = r => ({ ...r, path: Array.isArray(r.path) ? r.path.slice() : r.path,
                              host: Array.isArray(r.host) ? r.host.slice() : r.host });
  function parseOrNull(url, base) {
    const su = usv(url), sb = base === undefined ? undefined : usv(base);
    const k = (sb === undefined ? "-" : sb.length + ":" + sb) + "|" + su;
    const hit = parseCache.get(k);
    if (hit !== undefined) return hit === null ? null : cloneRecord(hit);
    let b = null, r = null;
    if (sb !== undefined) b = basicParse(sb, null);
    if (sb === undefined || b) r = basicParse(su, b);
    if (parseCache.size >= 4000) parseCache.clear();
    parseCache.set(k, r ? cloneRecord(r) : null);
    return r;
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
