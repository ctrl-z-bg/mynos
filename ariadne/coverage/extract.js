// The web platform's interfaces (webref's WebIDL, every spec), merged
// (partials, mixins), with their exposure and MDN's support in Chrome,
// Firefox and Safari. Writes checklist.json.
const path = require("path");
const mods = path.resolve(process.argv[2], "node_modules");
const idl = require(path.join(mods, "@webref/idl"));
const bcd = require(path.join(mods, "@mdn/browser-compat-data"));
const fs = require("fs");

const exposure = (ext, inherited) => {
  const e = (ext || []).find(x => x.name === "Exposed");
  if (!e) return inherited || null;
  if (e.rhs.type === "*") return ["*"];
  return [].concat(e.rhs.value).map(v => typeof v === "string" ? v : v.value);
};
const has = (ext, n) => (ext || []).some(x => x.name === n);
const onWindow = ex => ex && (ex.includes("*") || ex.includes("Window"));
const onWorker = ex => ex && (ex.includes("*") || ex.some(x => /Worker$/.test(x) && x !== "ServiceWorker" && x !== "SharedWorker" || x === "Worker"));

(async () => {
  const all = await idl.parseAll();
  const ifaces = new Map(), mixins = new Map(), includes = [], namespaces = new Map();
  const get = (map, name, def) => { if (!map.has(name)) map.set(name, def()); return map.get(name); };
  for (const [spec, ast] of Object.entries(all)) {
    for (const d of ast) {
      if (d.type === "interface" || d.type === "callback interface") {
        const i = get(ifaces, d.name, () => ({ name: d.name, specs: new Set(), members: new Map(), exposed: null,
                                               inherits: null, noObject: false, global: false, callback: false }));
        i.specs.add(spec);
        if (!d.partial) {
          i.exposed = exposure(d.extAttrs);
          i.inherits = d.inheritance || null;
          i.noObject = has(d.extAttrs, "LegacyNoInterfaceObject");
          i.global = has(d.extAttrs, "Global");
          i.callback = d.type === "callback interface";
          i.spec = spec;
        }
        const pex = d.partial ? exposure(d.extAttrs) : null;
        for (const m of d.members) addMember(i, m, spec, pex);
      } else if (d.type === "interface mixin") {
        const mx = get(mixins, d.name, () => ({ members: [] }));
        for (const m of d.members) mx.members.push([m, spec, exposure(d.extAttrs)]);
      } else if (d.type === "includes") includes.push([d.target, d.includes]);
      else if (d.type === "namespace") {
        const n = get(namespaces, d.name, () => ({ name: d.name, specs: new Set(), members: new Map(), exposed: null }));
        n.specs.add(spec);
        if (!d.partial) { n.exposed = exposure(d.extAttrs); n.spec = spec; }
        for (const m of d.members) addMember(n, m, spec, null);
      }
    }
  }
  function addMember(i, m, spec, pex) {
    let name = m.name, kind = m.type;
    if (m.type === "operation" && !name) return;              // getters, setters without a name
    if (m.type === "constructor") { name = "constructor"; }
    if (!name) return;
    if (m.special === "static") kind = "static";
    const ex = exposure(m.extAttrs, pex);
    if (!i.members.has(name)) i.members.set(name, { name, kind, spec, exposed: ex });
  }
  for (const [target, mixin] of includes) {
    const i = ifaces.get(target), mx = mixins.get(mixin);
    if (!i || !mx) continue;
    for (const [m, spec, ex] of mx.members) addMember(i, m, spec, ex);
  }
  // MDN: shipped (not behind a flag, not removed) in a browser
  const shipped = s => [].concat(s || []).some(e => e && e.version_added && e.version_added !== "preview"
                                            && !e.flags && !e.version_removed && !e.partial_implementation);
  const support = c => c ? ["chrome", "firefox", "safari"].filter(b => shipped(c.support[b])) : null;
  const out = [];
  const add = (kind, iface, member, spec, exp, c, extra) =>
    out.push(Object.assign({ kind, iface, member, spec, window: onWindow(exp), worker: onWorker(exp),
                             browsers: support(c) }, extra || {}));
  for (const i of ifaces.values()) {
    if (i.callback && !i.members.size) continue;
    const c = bcd.api[i.name];
    const exp = i.exposed;
    if (!i.noObject && !i.global) add("interface", i.name, null, i.spec, exp, c && c.__compat);
    for (const m of i.members.values()) {
      if (m.kind === "constructor") continue;
      const mexp = m.exposed || exp;
      const mc = c && c[m.name] && c[m.name].__compat;
      add(m.kind, i.name, m.name, m.spec, mexp, mc, { global: i.global, noObject: i.noObject, inherits: i.inherits });
    }
  }
  for (const n of namespaces.values()) {
    const c = bcd.api[n.name];
    add("namespace", n.name, null, n.spec, n.exposed, c && c.__compat);
    for (const m of n.members.values()) add("nsmember", n.name, m.name, m.spec, m.exposed || n.exposed, c && c[m.name] && c[m.name].__compat);
  }
  // the parents, to check a member on an interface without an object (mixins' targets)
  const parents = {};
  for (const i of ifaces.values()) parents[i.name] = i.inherits;
  fs.writeFileSync(process.argv[3], JSON.stringify({ items: out, parents }));
  const w = out.filter(x => x.window), all3 = w.filter(x => x.browsers && x.browsers.length === 3);
  console.log("items", out.length, "on Window", w.length, "in all three engines", all3.length,
              "interfaces on Window in all three", all3.filter(x => x.kind === "interface").length);
})();
