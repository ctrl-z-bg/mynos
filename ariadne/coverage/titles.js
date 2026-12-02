// the specifications' titles (browser-specs), by shortname: titles.json
const path = require("path");
const specs = require(path.resolve(process.argv[2], "node_modules", "browser-specs"));
const t = {};
for (const s of specs) t[s.shortname] = s.shortTitle || s.title;
for (const s of specs) if (s.series && s.series.shortname && !t[s.series.shortname]) t[s.series.shortname] = s.shortTitle || s.title;
require("fs").writeFileSync(process.argv[3], JSON.stringify(t));
