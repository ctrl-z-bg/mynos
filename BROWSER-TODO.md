# BROWSER-TODO

What is left to do for Ariadne (`ariadne`), the new browser, milestone by milestone. The plan,
its choices and rules are in [`doc/decisions/browser.md`](doc/decisions/browser.md);
this file only keeps track.

Tick a line when it is done and committed; add lines as work finds
them. Timings go in "Measurements", decisions in "Decisions".

## Decisions

Taken (the owner, 2026-11-27):

- [x] OCaml, as bytecode on `ocamlrun`; no C/C++ engine, no `ocamlopt`
- [x] C only in services for specific jobs: QuickJS in `jsd`; generic `Gfx` primitives
- [x] A new program; `packages/browser` stays as it is
- [x] Its name: Ariadne, `ariadne`
- [x] The fonts: Liberation 2.1.5 (Sans, Serif, Mono; SIL OFL 1.1), on the RAM disk (2026-11-27)
- [x] Pages compared with a reference browser's rendering (headless Chrome) at each step, side by side, rather than judged from memory (2026-11-27, after two overstatements)
- [x] MyNOS first, in this repository, on the `browser` branch (from `next`); the host is a test bench

Open:

- [ ] Ariadne as a package (`doc/decisions/packages.md`): the owner's choice (2026-11-27), to do later; on the RAM disk until then
- [ ] The target sites: which real pages must read well for it to count as usable
- [ ] Review and accept `doc/decisions/browser.md`

## M0: the skeleton

- [x] `ariadne/`: Makefile, built by `tools/build-all.sh`, on the system RAM disk (tried on x86-64)
- [ ] The same, tried on i386 and AArch64
- [x] The window (`Gui`), an address bar, a page area that scrolls (wheel, Page Up/Down, Home, End)
- [x] `ariadne --dump URL`: the page as text on the standard output, then its links
- [x] `ariadne --time URL`: the time of each stage
- [x] Test pages with no network needed: built into the program (`about:tests`, `about:test/NAME`) rather than on the flat RAM disk
- [x] The host test runner: `tools/test-ariadne.sh` (`make -C ariadne test`; `make -C ariadne expected` writes the expected texts, to be read before committing)
- [x] The same checks in MyNOS: `tests/ariadne`, a boot in lane b of `run-tests.sh` (tried alone; passes in 3 s)
- [ ] The whole of lane b with the new boot, in the `mynos-test` container
- [x] The quick loop: `tools/ariadne-dev.sh` builds only Ariadne and puts it in `/disk/bin`, which `PATH` finds first
- [ ] The quick loop, part two: the host serves test pages at `10.0.2.2`
- [x] Manual: ARIADNE in the command reference (chapter 13)

Found in M0, for later:

- The M0 parser walked the stack of open elements at every tag: a page nested 5,000 deep took minutes in MyNOS. It now counts the open elements by name. M1's parser needs the same, since the specification's "in scope" checks also walk the stack.
- `en.m.wikipedia.org` redirects to the desktop site, whose menus come before the article. Without CSS (M3) they show.

## M1: the HTML parser and the DOM

- [x] The DOM's types: document (with its quirks mode), fragment, doctype, element (namespace, namespaced attributes), text, comment, processing instruction; template contents; parents and children without deep recursion (`dom.ml`)
- [x] The decoding: UTF-8 (invalid bytes as U+FFFD), windows-1252 and its labels (ISO-8859-1, ASCII...), UTF-16; the BOM, the HTTP header, the `<meta>` prescan, else UTF-8 if valid, windows-1252 if not (`encoding.ml`)
- [ ] Other encodings (ISO-8859-15, Shift_JIS, GBK...): read as windows-1252 for now
- [x] The tokenizer: every state of the HTML Standard, with its processing instructions (`tokenizer.ml`)
- [x] Named character references: the full table (2,231), generated from the Standard's `entities.json` at build time
- [x] The tree builder: every insertion mode, the adoption agency, foster parenting, templates, SVG and MathML, fragments; scripting off (`treebuilder.ml`)
- [x] html5lib-tests' tokenizer tests (MIT) and WPT's tree construction tests (BSD) in `third_party/`, run on the host by `make -C ariadne test`, which fails under 99.9%
- [x] The pass rate recorded below: 8,775 of 8,779
- [ ] `<selectedcontent>` filled from the selected `<option>`: DOM behaviour, not the parser's; the 4 tests that fail (M6, with the DOM's API)
- [x] `--dump` reads the test pages from the DOM; `--time` adds the decoding

Found in M1:

- The Standard changed in 2025–26 since the parser was first written from memory: processing instructions (`<?target data>`) are nodes, no longer bogus comments; the customizable `<select>` removed the "in select" modes (`select` is now a scope boundary, and `option`, `optgroup`, `hr`, `input` have new rules in "in body"); "parsing template contents" replaced "a template on the stack" for forms; an implied `<body>` leaves frameset-ok "ok". The tests caught each one; the rules were read from the Standard's text (13.2), not guessed.
- Speed (bytecode): the parser is about twice M0's tag soup. The time is spread over the tokenizer's ~130,000 steps per large page and the tree builder's per-token work, with no hotspot (`ocamlprof`). Valid UTF-8 is now checked, not copied; runs of text and attribute values are copied at once. `tests/bench.ml` times the stages on saved pages.

## M2: fonts

- [x] TrueType: `cmap` (formats 4, 12), `glyf` (simple and composite glyphs), `loca`, `hmtx`, `head`, `hhea`, `maxp`; kerning from `kern` (`ttf.ml`, checked against fontTools)
- [ ] Kerning from `GPOS`; ligatures (`GSUB`); hinting
- [x] The rasterizer: outlines to coverage by signed-area accumulation (as font-rs), antialiased, a grey mask for `Gfx.draw_mask`
- [x] The glyph cache: per font, size and glyph; measured widths and glyph runs cached too (`fonts.ml`)
- [x] Measuring text: advances, kerning, ascent, descent, line gap; lines on a baseline with CSS's half-leading
- [x] Choosing a font: `font-family` mapped to Sans, Serif or Mono (Arial, Helvetica, Georgia, Times, Courier, generic names...), weight, style
- [ ] A fallback for characters Liberation lacks (CJK, many symbols): today the font's empty box
- [x] The fonts on the RAM disk (and the test boot's), with their licence (`third_party/liberation-fonts`)
- [ ] A library usable by every GUI program, not only `ariadne` (`ttf.ml` is self-contained; `fonts.ml` would move to `mynos-lib`)
- [x] Text in a window: sizes, bold, italic, serif and sans (Wikipedia's article, in MyNOS)
- [ ] Selecting and copying text in Ariadne's window (lost: the window no longer draws with `Gui.text`)
- [x] `tests/render.ml`: a page rendered to an image on the host, as the window paints it, to compare with a reference browser's screenshot

Found in M2, by comparing with Chrome at the same width:

- Images keep the ratio of their `width` and `height` attributes when CSS says `height: auto`; a percentage `max-width` does not apply while natural widths are measured.
- Wikipedia's headings are `display: flow-root`: a formatting context of their own, beside floats.
- A cell spanning columns gives them its extra width in proportion to their own.
- `vertical-align: super` raises the text of the element's inline descendants too (the footnotes' `<a>` in `<sup>`).
- `::before` and `::after` with text content (`[ edit ]`), `caption-side: bottom` (figures).

## M3: CSS and the first layout

- [x] CSS syntax (Syntax Level 3): tokenizer and parser; `<style>`, `<link rel=stylesheet>` (fetched, with its `media`), `@import` (three levels), the `style` attribute (`css.ml`)
- [x] Selectors (Level 4): type, class, id, attributes (all operators, `i`), the four combinators, `:not`, `:is`, `:where`, `:has`, `:nth-child(An+B of S)` and the structural ones, `:root`, `:empty`, `:link`, `:checked`, `:disabled`; dynamic ones valid but never matching; specificity (`selector.ml`)
- [x] The cascade: the browser's own style sheet (the rendering section, with quirks mode's table rule), presentational hints (`bgcolor`, `align`, `width`, `<font>`...), the author's, the style attribute, `!important`, specificity, order; inheritance; `inherit`, `initial`, `unset` (`style.ml`)
- [x] Computed values: `px`, `em`, `rem`, `%`, `vw`/`vh` and the others; `calc()`, `min()`, `max()`, `clamp()`; custom properties and `var()` with fallbacks; colours (148 names, system colours, `#hex`, `rgb()`, `hsl()`, `light-dark()`); `@media` (types, ranges, the usual features), `@supports`, `@layer`; the shorthands (`margin`, `padding`, `border*`, `font`, `background`'s colour, `list-style`)
- [x] The box tree: `display` block, inline, none, contents, list-item; anonymous blocks; blocks inside inlines (`layout.ml`)
- [ ] `inline-block` as a box of its own (today: its content flows inline)
- [x] Block layout: widths (`auto`, lengths, `%`, `min-`/`max-width`, `box-sizing`), `auto` margins centring, padding, borders, heights; sibling margins collapsing
- [ ] Margins collapsing between a parent and its first or last child (`<body>`'s and an `<h1>`'s add up today)
- [x] Inline layout: lines broken at spaces, words too long cut, `white-space` (all five), `text-align`, `text-indent`, `line-height`, `text-transform`; inline backgrounds, margins and padding; underlines, line-through
- [ ] `vertical-align` (`sub`, `super`, `middle`); justified text (shown left-aligned)
- [x] The display list; painting: the canvas, backgrounds, borders, text (bold), underlines, list markers (bullets, numbers, letters, Roman); form controls and images as frames (M4: images)
- [x] Scrolling, hit testing, links (in-page `#anchors` too), history (back, forward), `<base href>`
- [ ] URLs (the WHATWG parser): still M0's resolver
- [x] https through `Http`
- [x] A Wikipedia article's text is legible, in order; its timings recorded below. (Written first as "reads well": an overstatement. The page took Wikipedia's shape only with M5's floats, flexbox, grid, tables and positioning; its fonts come with M2, its pictures with M4.)
- [x] `ariadne --layout URL [WIDTH]`: the display list; the test pages' display lists checked (`tests/expected-layout/`), on the host and in MyNOS

Found in M3:

- The cascade took 5.7 s on Wikipedia (8,253 elements, 2,132 rules) in MyNOS. Two fixes, from `ocamlprof`: an element's classes are split once and kept (`Dom.classes`), and an ancestor filter (as browsers have) skips the rules whose descendant selectors need an ancestor tag, class or id that no ancestor has. Now 402 ms.
- Most of a page's time is now the network: about 1.8 s per request to Wikipedia (the page, then each style sheet, one after the other). Keeping connections open and fetching the sheets in parallel would help; `netd` and `Http` are where.
- Positioned elements are left out until M5, flex and grid are blocks: Wikipedia's header and tabs stack vertically; Hacker News's table rows break where a cell holds a block (`<center>`).

## M4: images

Decoding is in C, at the owner's choice (2026-11-27): `imaged` (services/image) uses stb_image (JPEG baseline and progressive, PNG, GIF, BMP) and NanoSVG (SVG), in third_party/. A picture from the web is untrusted data, decoded in a process of its own. A first version of the decoders in OCaml (inflate, PNG, GIF, JPEG) was written and dropped untested.

- [x] `imaged`: protocol `image/1` (`size`, `decode` at a width and height, an SVG drawn at it), module `Images`; started by `init.rc`
- [x] JPEG (baseline, progressive), PNG, GIF (the first frame), BMP: stb_image
- [x] SVG: NanoSVG (Wikipedia's wordmark and tagline)
- [x] `Gfx.draw_image`: a picture blended by its alpha, clipped (C)
- [x] Pictures fetched in the background (three workers) once the page shows; their size from `imaged`; laid out again (at most every second) only when a picture without `width` and `height` was waiting for its size
- [x] Sized by `width`/`height` attributes and CSS (ratio kept, `max-width`) before arriving; by their own size after; pixels asked of `imaged` at the size drawn, the last two sizes kept
- [x] Pictures as blocks (flex and grid items, `display: block`): replaced boxes
- [x] The host's renderer (tests/render.ml) draws pictures, with `services/image/picture` (imaged's code as a host command)
- [x] `srcset` and `<picture>` (`Layout.img_source`): a `<source>` imaged decodes (not WebP, AVIF) and without a media query, else `src`, else `srcset`'s candidate (density nearest above 1x, or the narrowest from the page's width up); `data:` URLs (base64 or not) in the Loader
- [x] `background-image`, `-repeat`, `-position`, `-size` (and the shorthand): the first layer, in the padding box of block-level boxes; `url()` resolved against its style sheet's URL
- [x] `mask-image` (and `-webkit-`, `mask-size`, `-position`, `-repeat`, the shorthand) over a background colour: the picture's alpha in that colour (`Gfx.draw_image ~tint`): Wikipedia's icons
- [x] A custom property that refers to itself (`--x: var(--x, 1rem)`, everywhere in Wikipedia's skin) has no value and the fallback holds (it made every declaration using it invalid: the icons' size among them)
- [ ] Backgrounds of inline boxes; several layers; gradients; `background-clip`, `-origin`, `-attachment`
- [ ] Wikipedia's header: the icons' places (the menu 9 px left of Chrome's, search lower), the appearance and bookmark icons, the contents icon by the title
- [ ] gzip in `Http` (`Accept-Encoding`)
- [x] Pictures on screen fetched before the others (then the rest in the page's order); pixels for the screen before any fetch
- [x] A cache of pictures across pages (by URL, 24 MB of their data, the oldest dropped): Back draws a page's pictures without fetching them
- [x] `Http` keeps connections open and reuses them (per server: at most 2, one TLS handshake at a time; at most 8 idle): a picture on an open connection takes 0.1–0.3 s instead of about 1.1 s
- [x] The first page laid out once, at the window's width (it was laid out twice: 1.1 s)
- [x] `ARIADNE_DEBUG`: the page's stages, the pictures' fetches and decodings, slow frames, in the kernel log (ms since the start)
- [ ] Shared pages for the pixels instead of a copy in the reply (if large pictures make it slow)
- [x] A check of `imaged` in MyNOS: `ariadne --check-images` (tools/run-tests.sh): its description, a PNG with transparency, a JPEG (and scaled), an SVG drawn at twice its size, an error
- [ ] `<source>` media queries (today such sources are skipped)
- [ ] Measurements: time from page shown to pictures drawn

## Web platform coverage

What a page's scripts find in Ariadne, against what the specifications define and the browsers ship: every interface and member in the web's WebIDL (W3C's webref), kept to those exposed on the window, with MDN's browser-compat-data saying which Chrome, Firefox and Safari all ship (the interoperable web, Ariadne's target). Measured from inside a page in MyNOS.

- The report (a Claude artifact, private to its owner): https://claude.ai/artifact/PmJ4BdMriiiymZz53Yq764 — its figures, bars by specification, and what each interface lacks.
- 2026-11-28, commit 64095f2: 706 of 4,784 (14.8%) of all three engines' members on the window; the document-and-scripting core (HTML, DOM, CSSOM, CSSOM View, Fetch, URL, events, ...) 698 of 2,528 (27.6%); 99 of 630 interfaces. HTML 34%, DOM 34%, CSSOM View 34%, Fetch 43%; graphics, media and devices (WebGL, Web Audio, WebRTC, SVG's DOM) about 0.
- Measuring again (`ariadne/coverage/`): in a directory, `npm install --ignore-scripts @webref/idl webidl2 @mdn/browser-compat-data browser-specs`; `node extract.js DIR checklist.json` (the interfaces, merged, their exposure and support); `node titles.js DIR titles.json`; `coverage.py probe checklist.json probe.js items.json`; copy probe.js to the disk as `/disk/ariadne-probe.js`, run `ariadne about:test/js` with `ARIADNE_DEBUG=1` and keep the serial log; `coverage.py bits LOG bits.txt`; `coverage.py report items.json bits.txt titles.json OUT` (specs.csv, interfaces.csv); upload those to the report and point its two datasets at them (`page.html` is the report's page).
- 2026-11-28 evening, after two batches chosen by Chrome's use counters (chromestatus.com/data/featurepopularity, the `V8Interface_Member_Kind` counters): 1,338 of 4,784 (28.0%); the core 1,317 of 2,528 (52.1%): DOM 75%, HTML 49%, Geometry 97%, CSSOM View 92%, Fetch 89%, Pointer Events 93%, XHR 91%, UI Events 86%, Selection 96%. The probe now also tries an instance of any constructible interface (members kept on the object)
- 2026-11-29, after the DOM, URL, CSSOM, custom elements, shadow DOM, ranges, encodings, Fetch/XHR, streams, forms and the parser (implemented from their texts): 1,683 of 4,784 (35.2%); the core 1,563 of 2,528 (61.8%): DOM 87%, HTML 52%, CSSOM 93%, CSSOM View 92%, Streams 89%, XHR 100%, Fetch 73%; Indexed DB, Web Animations, the timing entries still about 0
- [x] Batch 1: events as the DOM Standard dispatches them (a capture phase down, the target, bubbling; listener options capture, once, passive, signal; eventPhase, composedPath, isTrusted for the user's events only, returnValue, cancelBubble, initEvent; window.event), the events' family (UI, Mouse, Pointer, Wheel, Keyboard, Focus, Input, Composition, HashChange, PopState, Submit, Progress, Error, Storage, Toggle...), clicks as trusted PointerEvents with their coordinates; Node (constants, getRootNode, compareDocumentPosition, isEqualNode, normalize, baseURI), CharacterData, Comment, DocumentType, DocumentFragment, ParentNode on documents and fragments, NodeList and HTMLCollection as interfaces; Document (URL, compatMode, characterSet, contentType, doctype, domain, lastModified, implementation, importNode, adoptNode, createTreeWalker, createNodeIterator, createRange, getSelection, fonts, elementFromPoint), TreeWalker, NodeIterator, Range, StaticRange, Selection; event handler properties (`on...`); Screen, ScreenOrientation, VisualViewport, the window's bars, length, name, frameElement; matchMedia (the cascade's own media test), localStorage per origin (Ariadne keeps it while it runs), sessionStorage, navigator.userActivation, form.submit, requestSubmit, reset
- [x] Batch 2: Geometry Interfaces (DOMMatrix, DOMMatrixReadOnly, DOMPoint, DOMRect, DOMQuad: transform lists parsed, inverse, 3D rotations), Request, BroadcastChannel (every context of the origin, through Ariadne), constraint validation (ValidityState, checkValidity, setCustomValidity, labels), valueAsNumber and valueAsDate, the tables' API (rows, insertRow, insertCell, rowIndex, cellIndex). Test page api (18 checks)
- [ ] Next by use and size: CSSOM (document.styleSheets, CSSStyleSheet, insertRule, replaceSync: 5%), the timing entries (navigation, resource), Web Animations, IndexedDB, Streams, Shadow DOM and custom elements, the canvas's 2D context (drawing in Ariadne); `document.all` left out on purpose (its typeof is "undefined" in browsers: a truthy one would send scripts down old IE paths)
- [x] web-platform-tests (WPT) run in Ariadne, in MyNOS (`ariadne/wpt/`): a sparse checkout of github.com/web-platform-tests/wpt (`git clone --depth 1 --filter=blob:none --sparse`, then `git sparse-checkout set resources common dom url ...`), served from the host by `serve.py` (the .any.js and .window.js tests' generated pages, .sub. files, .headers; our testharnessreport.js POSTs each test's results back), `list.py WPT DIR...` (the testharness tests of directories), `run.sh WPT LIST OUT` (MyNOS booted under QEMU, its Ariadne on the server's runner page, which loads each test in a frame: OUT/results.jsonl, OUT/summary.txt, per directory). The way of work (the owner's, 2026-11-29): implement a specification from its text, then run its tests, then fix
- [x] The DOM Standard's core from its text (2026-11-29): name validation, the mutation algorithms (pre-insert validity, insert, replace, remove, replace all, adopt), cloning (templates' contents too), equality, compareDocumentPosition (attributes too), namespace lookups (Nodes, in OCaml); documents of their own (new Document, DOMImplementation's createDocument, createHTMLDocument, createDocumentType; XMLDocument), each node's node document, elements with any namespace and prefix (createElementNS; nodeName, tagName in upper case only for HTML elements in HTML documents), attributes with namespaces, Attr and NamedNodeMap, CDATA sections, processing instructions, CharacterData in UTF-16 offsets, DOMExceptions as the Standard throws them; templates' contents (their own inert document); DOMParser for HTML (XML: no XML parser yet). Same-origin frames share their parent's runtime (the HTML Standard's similar-origin window agent: realms in one QuickJS runtime), so each reaches the other's window and document; cross-origin windows are proxies with the cross-origin members. First WPT run: Node-contains 1482/1482, Event-constructors 14/14
- [x] From their texts (2026-11-29): the URL Standard (its basic URL parser, hosts: domains, IPv4, IPv6, opaque; URL, URLSearchParams; IDNA approximated: NFKC, case folding, Punycode, UTS 46's disallowed classes; WPT's urltestdata 915/915 and setters 284/284 under Node, url/ 3821/4201 in Ariadne); DOMTokenList (classList, relList: Element-classlist 1420/1420); MutationObserver (DOM §4.3: registrations and records in Nodes, transient registrations, the microtask; MutationObserver-attributes 42/42); live NodeLists and HTMLCollections (childNodes, children, getElementsBy*, the document's and tables' and selects' collections; not arrays: indexes and names through a proxy, cached against the tree's clock); an XML parser (Xml: XML 1.0 and Namespaces, the internal subset's entities, XHTML's named references; DOMParser's XML types, XHTML pages, XML documents in frames); FormData (the XHR Standard's entry list, multipart/form-data) and the Fetch Standard's "extract a body" (content types)
- [x] CSS's grammars (2026-11-29): webref's @webref/css (842 properties, 531 types, 172 functions: `gen-css-data.js` → `css_data.ml`), the value definition syntax parsed and matched (Cssgrammar: base types, math functions, var(), commas omitted as the Standard says; overrides where a draft's grammar is not what browsers ship: SVG 2's <paint>, rect()'s spaces; the Compat Standard's -webkit- aliases). The cascade drops invalid declarations (author sheets: Wikipedia 4 of 1,089 dropped, Bootstrap 138 of 5,534, Tailwind 50 of 58,258: all vendor prefixes); @supports and CSS.supports ask it. `tests/cssvalid.ml` lists a sheet's rejects
- [x] CSSOM (2026-11-29): CSSStyleDeclaration (element.style from the style attribute, setProperty's validation, cssText, every property's attributes, read-only computed styles), StyleSheetList, CSSStyleSheet (constructable, replace, replaceSync, insertRule, deleteRule; origin-clean), the CSSRule family (style, media, supports, container, layer, scope, page, font-face, keyframes, import, namespace...), MediaList, adoptedStyleSheets; a sheet a script changes goes to the cascade as text (Style.overrides). css/cssom: 1349/2048 at the first run
- [x] Iframes as the HTML Standard loads them: each connected one when it is in the document (not when drawn), the window's load once its iframes have loaded (then pageshow), an iframe's load after its page's; a same-origin page with no scripts gets a realm when its parent asks (contentDocument); DOMException in every realm (QuickJS-ng adds it only to a runtime's first context)
- [x] Custom elements (the HTML Standard's §4.13, 2026-11-29): the registry (define, get, getName, whenDefined, upgrade), the HTML element constructors (new, and upgrades through the construction stack), createElement's synchronous construction, customized built-ins (is values, kept in Nodes, cloned), reactions run before the DOM call returns (connected and disconnected from an internal mutation observer, attributeChangedCallback from the attribute operations, adopted), :defined in the selector engine; ElementInternals (form values in FormData, validity, states, ARIA), ARIA's reflection (role, aria-*). WPT custom-elements: 2788/4579 at the first run (scoped registries, a newer feature, not yet)
- [x] Shadow DOM (the DOM Standard, CSS Scoping): attachShadow (its hosts, its options), ShadowRoot, slots (find a slot, find slottables, flattened, manual assignment, slotchange), the event path through shadow trees (retargeting, composedPath, closed trees hidden), composed getRootNode, declarative shadow DOM in the parser (template shadowrootmode); the rendering: style and layout on the flat tree (Nodes.flat_walk), a shadow tree's own sheets, :host and ::slotted(); test page shadow
- [x] Live ranges (DOM §5): their boundaries in Nodes, moved by insert, remove, replace data and split as the Standard says; its algorithms (set start/end, boundary points' positions, extract, clone, delete, insertNode, surroundContents, toString, comparePoint...); CharacterData by UTF-16 offsets over WTF-8 text. WPT dom/ranges: 23901/26279 at 35 tests
- [x] The Encoding Standard: every encoding (its encodings.json and indexes.json in third_party/whatwg-encoding, gen-encodings.ml at build), the legacy single-byte and multi-byte decoders (GBK, gb18030, Big5, EUC-JP, ISO-2022-JP, Shift_JIS, EUC-KR), streaming, fatal; pages in those encodings decoded too; TextDecoder on them
- [x] The Fetch and XHR Standards: Headers (guards, forbidden headers, sorted, getSetCookie), Request, Response (bytes, Response.error/redirect/json, the body mixin), "extract a body" as bytes, requests in threads of their own (fetch, async XHR: the page goes on), XMLHttpRequest's states, events, upload events, timeout, abort, every responseType (responseXML too), overrideMimeType
- [x] The Performance Timeline and User Timing (PerformanceMark, PerformanceMeasure, PerformanceObserver); the window's named properties (ids, names); targets: forms and links to frames by name (a frame's form, POST frames), the HTML Standard's rules for choosing a navigable
- [x] Streams (2026-11-29): readable, writable and transform streams, readers, writers, controllers, pipeTo/pipeThrough, tee, async iteration, ReadableStream.from, queuing strategies, TextDecoderStream/TextEncoderStream, Response/Request.body, Blob.stream(); WPT streams/ 905/1282 (byte streams' BYOB requests: not yet)
- [x] Form controls' state (the HTML Standard's): value modes, dirty values and checkedness, sanitization, options' selectedness, the reset algorithm, cloning steps; :checked by checkedness. Focus (§6.6): focusable areas, the focus update steps and their events, activeElement (retargeted), tabIndex, :focus, :focus-within, :focus-visible; a click focuses (before its click), a script's focus() moves the window's keys. Keys typed while the scripts hold the tree wait (none lost). Node reads cached against the tree's clock
- [x] The parser and its scripts, by the HTML Standard (2026-11-29): the parse returns to its scripts at each script's end tag (an inline one runs there; one with a src blocks it; async ones after it, then defer ones in order); a preload scanner fetches ahead; document.write at the insertion point (written characters one at a time too: the tokenizer waits there), its scripts run as the parser reaches them, a blocked parser resumed when its script is fetched; document.open (listeners erased, a script-created parser) and close ("the end"); the parser's insertions queue mutation records, a microtask checkpoint before each script; currentScript, the ignore-destructive-writes counter, readiness. Module scripts: import maps, specifiers resolved, modules fetched (a JavaScript MIME type), import.meta, dynamic import (jsd's module loader), nomodule. WPT dynamic-markup-insertion 161/274
- [x] Forms (2026-11-29): the text controls' selection API (setSelectionRange, setRangeText, select events), the type change steps, constraint validation by the spec (every state, barring, dates and times' numbers, steps), valueAsNumber/valueAsDate, stepUp/stepDown; WPT html/semantics/forms 3041/4302
- [x] Forms' owners and submission (2026-11-29): the form owner (the form attribute, the parser's form element pointer), form.elements (HTMLFormControlsCollection, RadioNodeList), the form's indexed and named properties (past names), label.control and .form; the submission algorithm (validation, SubmitEvent, the entry list and formdata, urlencoded/multipart/text-plain, dialog, GET's query), implicit submission; activation behavior (a click's check boxes, radios, submit and reset buttons, labels, links, summary); FormData(form, submitter). CORS (the Fetch Standard's): preflights and their cache, credentials modes, exposed headers; header names kept as given; blob: ranges; redirects' limits. WPT: wptserve beside serve.py (Python handlers, pipes, .sub with WPT's hosts: netd's /disk/hosts names web-platform.test and its subdomains)
- [x] Flexbox by its specification's §9 (2026-11-29): flex base sizes, the automatic minimum size (min-width/min-height: auto kept apart from 0), lines, the flexible lengths resolved with min/max freezing, align-content, wrap-reverse, auto margins, both axes alike; flexbox's computed values. @font-face (CSS Fonts): sources (TrueType, OpenType, WOFF; inflated), fetched when text asks, the matching by style and weight, pages laid out again as they arrive; fonts the user installs in /disk/fonts (WPT's runner installs Ahem there, as WPT's setup asks). <body>'s Window-reflecting event handlers (onload...). CSSOM View's scrollIntoView; focus scrolls only when needed. WPT css-flexbox (layout tests): 991 of 4138 (from 220)
- [x] Usable while scripts work (2026-11-29): an incremental cascade (the scripts' changes restyle what they touch: invalidation sets by class, id and attribute, rechecked parents and :has() ancestors, the rule indexes kept), a page laid out in the background while the window scrolls the last layout, the last layout kept when nothing a layout reads changed; the wheel's notches add up (a slow frame lost them). Wikipedia: a script's change restyled in 20-80 ms (from 330-790)
- [ ] Layout's cost: a page's layout from scratch at each change (Wikipedia 450 ms, Repubblica 1.8 s: 7,600 dry blocks measuring); incremental layout, measures kept across layouts
- [ ] Reftests against gold standards, run only very occasionally and overnight (the owner's, 2026-11-29): each reference rendered by a mainstream engine (headless Chrome on the host, Ariadne's fonts: Liberation for the generic families, WPT's Ahem; the page box's size), kept until the references change (`ariadne/wpt/gold.py`); `reftest.sh` shows the tests only and `compare.py` compares each with its reference's gold rendering, never Ariadne with itself (that proves nothing: a page and its reference can be wrong alike), within the test's fuzzy allowance and some tolerance for two engines' antialiasing. Not run yet
- [x] compd, a compression service (the owner's, 2026-11-29; doc/decisions/compd.md): in C, zlib 1.3.1 and Brotli 1.1.0's decoder vendored unchanged (third_party/zlib, third_party/brotli/c); `comp/1`: decode gzip, deflate (zlib or bare), zlib, raw, br up to a limit (a bomb stopped there), encode gzip, zlib, raw; `Comp` in mynos-lib. Ariadne's Loader decodes through it, with its own OCaml decoders where compd is not. The IPC's cost: MyNOS maps a large message's pages; the OCaml binding's copy is a memcpy (about 50 us for 500 KB), so no zero-copy binding is needed for it. Checked from MyNOS (`ariadne --check-images`: round trips, both deflates, br, a bomb, bad data)
- [x] fontd, a font service (the owner's, 2026-11-29; doc/decisions/fontd.md): in C, stb_truetype v1.28 (TrueType and CFF outlines), WOFF (zlib), WOFF2 (Brotli, the glyf/loca and hmtx transforms ported from woff2.ml); `font/1`: load (a face by its bytes' hash, its sizes, cmap runs, advances, kerning pairs: text measured by the program), glyphs (drawn at a size, in batches), unload; an sfnt's structure checked before stb_truetype reads it (it is not hardened); respawned by init if a font stops it; `Fontd` in mynos-lib. Ariadne's web fonts go to fontd (a remote Ttf.t: advances and kerning from its tables, glyphs drawn by fontd; a font fontd refuses is not read by Ariadne either), its own reader where fontd is not. Repubblica's WOFF2 faces in 27-42 ms (124-159 in OCaml). Checked from MyNOS (Liberation Sans against Ariadne's reader, a glyph drawn, WOFF, not a font). Not yet: the built-in and installed fonts (still Ariadne's reader), GPOS kerning, glyphs asked one at a time (batches when a run is drawn)
- [x] IndexedDB 3.0 (2026-11-29, in the prelude, each origin's databases in memory while Ariadne runs): keys and their order, key paths (evaluated, generated keys injected), object stores and indexes (unique, multiEntry), key ranges, cursors (every direction, continue, continuePrimaryKey, advance, update, delete), getAll/getAllKeys/getAllRecords with IDBGetAllOptions, transactions (active while their events dispatch and through the microtask checkpoint after: jsd's `__microtaskCheckpoint`; scheduled by scope and mode, auto-commit, commit(), aborts undone, schema too), connections and version changes (versionchange, blocked, upgradeneeded). FileReader and atob/btoa (they were missing). WPT IndexedDB: 949/1412 at the first run
- [x] Memory (2026-11-29): the fetch runs' "full memory" panics were WPT's 8 GB huge-response, read whole. Http reads at most `max_body` (a script's answer 32 MB, a page 64 MB); past it the body is a network error after what came (Fetch's body stream errors, text() rejects; XHR's error). Each runtime's node table goes with its sessions (it was global: every page ever kept), and a closed page's nodes leave the DOM's tables
- [ ] Bodies streamed: a response's body to the script as it comes (a first chunk at once, not 32 MB then), the rest read as the script reads; netd's throughput (about 2 MB/s from the host: 16 KB per Recv, lwIP's window) — netd: lanes c, e, h
- [x] CSS Grid by its specification (2026-11-29, replacing an approximation): the explicit grid (track lists with line names, repeat(), auto-fill/auto-fit with empty repetitions collapsed, minmax, fit-content, areas and their implicit -start/-end lines; grid-template and grid shorthands), placement (lines by number, name and span, implicit lines for names not there; the auto-placement algorithm, sparse and dense, rows and columns; implicit tracks from grid-auto-rows/columns, before the explicit grid too), the track sizing algorithm (§12: intrinsic sizes, items spanning several tracks, items crossing flexible tracks, maximizing, the size of an fr, auto tracks stretched), alignment (justify/align-self and -items, auto margins, justify/align-content), percentages against the grid area, a grid's min/max-content widths; positioned children in their grid areas; getComputedStyle's resolved track sizes. The CSS grammar now matches [ ] blocks (line names were dropped). WPT css-grid on the same 660 tests: 1320 → 2868 subtests. Positioned boxes' heights (CSS Position: percentages of the containing block, top and bottom stretching) were not done at all
- [x] WOFF2 fonts (2026-11-29): Brotli (RFC 7932, `brotli.ml`, from the RFC: prefix codes, block types and counts, context modes and maps, commands, distances, the static dictionary and its transforms; the data tables taken from the reference library, third_party/brotli) and WOFF 2.0 (`woff2.ml`: the directory, the glyf/loca transform rebuilt, hmtx's). Checked against Python's brotli (25 streams, every quality) and fontTools (every glyph of six Liberation fonts and Repubblica's four, metrics, cmaps the same). @font-face's src: the last declaration wins (the older first was taken: Repubblica's .eot); format("woff2") sources used. Repubblica's Eugenio fonts drawn (decoded in 124-159 ms in MyNOS). Found on the way: subresources (fonts) were taken for downloads; only navigations and download attributes are
- [x] The timing entries (2026-11-29): Resource Timing (fetch, XHR, elements' loads; its buffer, setResourceTimingBufferSize, clearResourceTimings), Navigation Timing Level 2 (the document's entry, its times as "the end" passes them; the network's 0: fetched before the time origin) and the legacy performance.timing and performance.navigation, Paint Timing (first-paint, first-contentful-paint), PerformanceObserver's navigation, resource, paint. Intl's DateTimeFormat, NumberFormat, Collator callable without new (ECMA-402; Repubblica's time zone code). WPT, first run: 842/1516 (user-timing 554/594, navigation-timing 199/288, performance-timeline 42/56, resource-timing 38/403: the resources Ariadne fetches itself, sheets, scripts, pictures, have no entries yet: from the Loader's progress counts, with their times)
- [x] Ariadne, a package (the owner's, 2026-11-29): packages/ariadne (its bytecode and its sources, in the order its Makefile links them, the generated data files with them; 5.4 MB), out of the RAM disk; `pkg install ariadne` puts it in /disk/bin. Lane g installs it (from the host's copy of the packages) before its checks of imaged, compd, fontd and jsd: installed as its bytecode; the seventh lanes' disk is the 64 MB FAT32 test image (the 16 MB one had no room). tools/ariadne-dev.sh and the WPT runners put this build's at /disk/bin/ariadne.byte. Not yet: published (ctrl-z-bg/mynos-packages, tools/pkg-publish.sh); the services it uses as packages of their own (native binaries per architecture, services started when first looked up, a "recommends")
- [ ] Next: frames' initial about:blank while their page loads, document.open's URL (the entry document's), byte streams' BYOB requests, scoped custom element registries, processing instructions' attributes and moveBefore (newer DOM), the CSSOM's shorthands' serialization, grid by its specification, CORS for fonts, the canvas

## The owner's UX remarks

Remarks on using Ariadne, as the owner gives them (their words, dated), while spec work goes on: small ones fixed at once, the others taken in the next usability round.

- [ ] 2026-11-29: Repubblica, Wikipedia and Google worse than the day before; scrolling jittery, and it scrolls back up when scrolling down (the build may have had tracing on). Since: the incremental cascade, background relayout, the wheel's notches added up. Checked again 2026-11-29 on Repubblica: scrolling down in steps and in a fast burst, no jump back, one frame over 50 ms; but its scripts set a data- attribute about 20 times a second while it scrolls, each a 20 ms cascade that kept all 3,521 styles: such a change (no rule reads it) now keeps the styles without walking the tree (0-3 ms)
- [x] 2026-11-29: "upon clicking a link, Ariadne jumps to the top of the current page while the new one waits to be drawn. It should stay put until there's something to show for the new page, and THEN display it from the top". The scroll a navigation asks for (a link's top, back's and forward's kept offsets, a reload's) now waits for the page it is for (`arrival_scroll`)
- [x] 2026-11-29: "are downloads supported?" They are now: the HTML Standard's downloads (a/area's download attribute: same origin, blob: and data: URLs; Content-Disposition: attachment; a type Ariadne does not show, PDF, zip...) saved in /disk/Downloads (named from download, Content-Disposition's filename*/filename, the URL; "name (1).ext" if taken), streamed to the disk as they come (Http's `stream`: no body limit), the page shown staying; the status line's right shows the download's progress (a green bar) and where it went. A picture alone is shown as a page (centred on dark, as browsers do). Found on the way: a single-line flex container's line clamped by its min/max height (min-height: 100vh centres), and pages styled and laid out for the view's height (vh was 600 whatever the window)
- [x] 2026-11-29: "a progress bar for the page being loaded, and a spinner to indicate it's not finished loading. Spinner in the 'reload' button, progress bar at the bottom. The progress bar should be 'fetched over cumulative to fetch' so it can go backwards if the page being loaded springs up a new request". Each page counts its requests (Loader.progress: asked, answered): the document, the sheets and scripts fetched ahead, pictures, its frames' pages, its scripts' fetch/XHR (realms' and workers' too). The bar over the status line is answered / asked; the button shows a spinner and Stop until the page settles (its window's load fired, nothing pending); Stop then drops its pictures not yet fetched

## Network speed (netd)

- [x] Compressed answers (2026-11-29): every request asks for gzip, deflate and br (Accept-Encoding, as browsers do); pages, sheets, scripts' fetches, fonts and downloads decoded (Brotli and inflate, both Ariadne's). Repubblica's page: 81 KB instead of 483, loaded in 564 ms (from 6.7 s); Wikipedia's article 487 ms, Google's 439. Inflate's fixed tables were a lazy value: forced by two threads at once it raised (sheets fetched in parallel came out garbled)
- [ ] DNS: a lookup that fails ("host not found" after 6 s) or takes 6-7 s now and then (www.repubblica.it, 2026-11-29), where the same name answered at once before; netd's resolver, its retries and timeouts (lanes c, e, h)

Measured 2026-11-27 under KVM (`netbench`, a throwaway program, and `ARIADNE_DEBUG`): an HTTPS GET of a 22 KB picture from upload.wikimedia.org takes about 1.1 s in MyNOS against 0.2 s on the host, and the TLS handshake is 860–1010 ms of it (about 50 ms on the host); request to first byte 80–150 ms, DNS 1 ms once cached. Three handshakes at once take as long as three in a row (3.1 s against 3.3 s).

- [x] Why a TLS handshake costs about 0.9 s: not netd. Each handshake step and frame timed in netd (2026-11-27): the handshake's computation is about 35 ms in all, netd sends each packet within a few ms; the time is between a packet out and the answer in, with QEMU's NE2000 (SYN to SYN-ACK 270 ms, ClientHello to the server's answer 502 ms). With a virtio card (`VIRTIO=1`) the same handshake takes 94–125 ms, and Wikipedia's Ariadne page shows in 1.4 s (7.9 s with the NE2000), all its 30 pictures in 5.0 s (about 16 s).
- [ ] The NE2000's delay: QEMU's NE2000 holding received packets (it refuses them while it thinks its ring is busy, and QEMU retries later?), or how netd's driver (ne2k.c) empties the ring. Meanwhile: virtio by default for x86-64 (`tools/run-demo.sh`), the NE2000 for i386 and PCs without virtio
- [ ] Handshakes in parallel: netd runs lwIP (NO_SYS) and every connection's TLS in its one main loop, so their cryptography takes turns on one processor. TLS (mbedTLS) in threads of its own, the loop passing them the bytes, would let them use the other processors.
- [x] Fetched in parallel, used in the standards' order: a page's sheets and scripts' srcs all asked for once it is parsed (as browsers' preload scanners), each used in document order (sheets in their order, `@import`s fetched together; scripts in order, `defer` ones after the others); a script a script puts in fetched from then, run when its answer is in (async ones at once, in any order; `async = false` ones in the order put in; an inline one as it is put in), the timers never waiting on the network. Http: 6 connections per server (browsers' HTTP/1.1), opened together (netd carries them at once: it answers a connect when its handshake ends). Wikipedia's Ariadne: 13 sheets in 0.5 s (2.9 s); Repubblica: its scripts 2.4-2.9 s (about 4.4 s), shown at 4 s (about 6)

## M5: the rest of the layout, and forms

Done before M2, at the owner's choice (2026-11-27): what gives pages their shape.

- [x] Floats (left, right) in their block formatting context: lines and new formatting contexts shortened beside them, the context's height holding them; `clear`
- [x] `position`: relative (offsets), absolute (in the nearest positioned ancestor, insets, static position), fixed (as absolute in the page; it does not stay on screen yet), sticky (as static)
- [ ] `z-index` and stacking contexts (today: positioned boxes are painted after the flow)
- [x] `transform`'s translations (`translate`, `translateX`, `translateY`, `translate3d`, and the `translate` property): the box moved as drawn, a percentage of its own size (Repubblica's off-canvas menu was shown over half the page); scale and rotate are not drawn
- [x] `overflow: hidden` and `clip` clip to the padding box; other values make a new formatting context; `clip: rect()` and `clip-path: inset(50%)` (screen-reader text) hide
- [x] `opacity: 0` hides; an element with `mask-image` paints no background (icons, until masks)
- [x] Tables: automatic layout (columns from their cells' minimum and maximum widths), `colspan`, `rowspan`, `thead` before and `tfoot` after, captions, `border-spacing`, `border-collapse` (as no spacing), cells' `vertical-align`, row backgrounds, the `width` of tables and cells
- [x] Flexbox: rows and columns (and reversed), wrapping, `flex-grow`, `flex-shrink`, `flex-basis`, `min-width: auto`, `order`, `gap`, `justify-content`, `align-items`, `align-self`, auto margins
- [x] Grid: `grid-template-columns` (px, `fr`, `minmax`, `auto`, `min-content`, `max-content`, `fit-content`, `repeat` with `auto-fill`), `grid-template-areas` and `grid-area`, `grid-column` and `grid-row` (lines, spans), auto-placement, `gap`, rows sized to their items
- [ ] Grid: `grid-template-rows` in px or `fr`, named lines, `grid-auto-flow: column`, `justify-items`
- [x] `inline-block`, `inline-flex`, `inline-grid` as boxes in the line, shrink-to-fit
- [x] Margins collapsing through a parent's top and bottom (and out of the root)
- [x] Boxes measured "dry" (nothing drawn), cached by element and width; min- and max-content widths cached by element
- [x] Forms without JavaScript (`forms.ml`, its state in the DOM): text fields (typing, a caret, Left, Right, Home, End, Delete, a password's dots, a placeholder), textareas, check boxes, radio buttons (their groups), `select` (a list of its options), submit buttons (`button`, `input`), hidden fields, `form=`; Enter sends; GET and POST (urlencoded; `formaction`, `formmethod`; a redirect after POST is followed with GET); Chrome's look for the controls (the UA sheet: 13.33 px sans-serif, fields and buttons' colours); a control's text on the line's baseline. Wikipedia's search works
- [ ] Forms: `reset`, `multipart/form-data` (files), `input type=number` and dates' own editing, a textarea's caret by a click, Tab between controls, selecting text in a field, the select list by the keyboard, validation (`required`, `pattern`)
- [x] The `font` shorthand sets the family too, and resets style, weight and line height
- [x] New generic `Gfx` primitives if painting needs them: `Gfx.draw_image` (M4; scaling is `imaged`'s)
- [ ] The test pages match their reference renderings (a browser's screenshots: not yet; the display lists are checked)
- [x] A test page for floats, flexbox, grid, positioning, clipping, inline-blocks and spans (`pages/m5.html`)

Found in M5:

- Wikipedia's skin builds its page with grid and flexbox: until both existed, everything stacked. Its icons are backgrounds shown through masks, its menu toggles checkboxes made invisible with `opacity: 0`, its buttons have transparent borders: each showed as black until handled.
- Laying out by measuring first costs: Wikipedia's layout went from 47 ms to 141 ms in MyNOS. Caching the measurements by element and width keeps nested flex containers from multiplying it.

## M6: JavaScript

- [x] QuickJS-ng v0.18.0 copied into the repository (third_party/quickjs-ng, the library only), built with musl (x86-64 so far)
- [ ] Built and checked on i386 and AArch64
- [x] `jsd` (services/js): protocol `js/1` (create a context, eval, destroy), module `Js`; a runtime per context (64 MB, a stack limit, a run stopped after 5 s); the contexts of a program that ended freed; `ariadne --check-js` in tools/run-tests.sh
- [x] DOM nodes as handles: jsd's `__dom(op, ...args)` calls Ariadne's service `dom/1` (one request: an operation, strings) during a run; `Dom_api` (in the core) does the operations, nodes answered as handle, type, name; an IPC round trip costs 130-210 µs under KVM, so the API does bulk work in one call (querySelectorAll, innerHTML)
- [x] `console` (log, info, debug, warn, error): its text returned with each run
- [x] Timers (`setTimeout`, `setInterval`, `requestAnimationFrame`): none before the page is shown (as browsers: the page's own scripts only, then showing it); then in a thread of their own (`Scripts.start`), every 100 ms, those due
- [x] The core DOM (`js_prelude.ml`, JavaScript over `__dom`): `document`, `window`, `Node`, `Element`, `Text`; queries, attributes, `id`, `className`, `classList`, `dataset`, `style` (the attribute), `textContent`, `innerHTML`, `outerHTML`, `insertAdjacentHTML`, creating, inserting, moving and removing nodes, form values; `location`, `navigator`, `localStorage` (in memory), `URL`; `<noscript>` not shown when scripts ran; `ARIADNE_NOJS` turns scripts off
- [x] Events: `addEventListener`, `dispatchEvent` (bubbling), the document's readiness (`readyState`; `readystatechange` at interactive and complete, `DOMContentLoaded`, `load`)
- [x] Events from the user: the context kept while the page is shown (closed when another replaces it), the shown page's tree held by one lock (`Scripts.dom_lock`): the timers' thread takes it for a batch, each frame tries it, and while scripts have it paints the page as last laid out, scrolls, and says "scripts running..." (no clicks or typing that frame); `click` at what is under the pointer (a control, a link, else the innermost block: `Layout.hits`), `onclick=` attributes, `preventDefault` stops following a link, toggling, sending; `input`, `change`, `submit`; style and layout again when a script changed the page, at most once a second (pages whose ads keep changing them). Repubblica's Menu button opens its menu
- [ ] `fetch` and `XMLHttpRequest`
- [x] Scripts in order, once the page is parsed (inline, `src`); Wikipedia's 4 run without an error (126 ms) and the page takes its `client-js` look
- [x] Cookies (`cookies.ml`, RFC 6265's essentials: Expires, Max-Age, Domain and host-only, Path, Secure, HttpOnly; no public suffix list, a Domain must have a dot and contain the host): Ariadne's jar in the Loader, sent with each request, set by each answer (redirects too), those that outlive the session in /disk/ariadne-cookies.txt (ARIADNE_COOKIES); `document.cookie` (not HttpOnly). Google's consent page now goes through
- [x] `fetch` (`Response`, `Headers`), `XMLHttpRequest`, `URLSearchParams`, `FormData` (basic), `DOMParser` (a detached element): requests made by Ariadne (`Loader.fetch`: any method, headers, body; redirects; cookies), synchronous inside, their callbacks later; another origin's: no cookies, readable only if it allows it (Access-Control-Allow-Origin), only GET, HEAD, POST (no preflight); `data:` URLs anyone's. jsd runs pending jobs (promises, async functions) after each run, and the time waited for the browser does not count against a run's 5 s
- [x] Layout geometry for scripts: a layout of the page as it is now (forced, cached by the DOM's version; the window's once the page is shown), every element's box (`Layout.element_box`: block boxes, and inline fragments by element); `getBoundingClientRect`, `getClientRects`, `offset*` (`offsetParent` by CSS's rule), `client*`, `scroll*`, `scrollIntoView`, `window.scrollTo`/`scrollBy`, `innerWidth`/`scrollY`..., `getComputedStyle` (the cascade's computed values); `IntersectionObserver` from the boxes and the viewport, at observing and as the page scrolls; scroll events. Clicks go to the innermost element under the pointer (`Layout.element_at`)
- [ ] `ResizeObserver`, `MutationObserver` (they report nothing yet); IntersectionObserver's thresholds other than 0; elements' own scrolling
- [x] Scripts added by scripts (`appendChild`, `insertBefore`... of a `<script>`, or of what holds one): run soon after, their `src` fetched (no CORS for scripts, cookies sent), then their `load` or `error`; `document.currentScript`; never twice; not those `innerHTML` made
- [x] Inline `<svg>` drawn (`svg.ml`: serialized into a document of its own, `<use>` replaced by what it names, a lone symbol's viewBox the picture's, `currentColor` and the outer fill the element's colour; a data: URL, which goes the pictures' way to imaged); sized by CSS, its attributes, the viewBox's ratio, else 300 x 150. Repubblica's icons
- [x] SVG's painting from the cascade: `fill`, `stroke`, `stroke-width` (inherited; black, none, 1 at first), presentation attributes as hints below author rules; the root's computed values, each element's where it sets them; `<use>`'s content inherits from the `<use>` (currentColor too)
- [ ] SVG's `<text>` (NanoSVG draws none)
- [x] Gradients: `linear-gradient` (direction, stops with positions, hard stops), `conic-` and `radial-` as one colour; as backgrounds, and as `border-image` (with `fill`: the box and its outset, Repubblica's full-width band; without: the border's strips, instead of the border); drawn in bands of one colour (`Layout.bands`)
- [ ] Gradients: diagonals (drawn along the nearer axis), radial and conic ones, several layers
- [ ] Repubblica: a white box over the top strip's video picture
- [ ] Web fonts (`@font-face`: WOFF needs zlib, WOFF2 Brotli): Repubblica's Eugenio
- [x] Google's home page as Chrome draws it (with Ariadne's User-Agent): `<center>` and `align=` centre block children (the HTML Standard's alignment, `text-align: -webkit-center`); auto margins centre tables too (CSS 2.1 10.3.3); an inline svg with only a viewBox fills its containing block (CSS 2.1 10.3.2; 0 in a shrink-to-fit box); test pages align, svgsize, checked against Chrome
- [x] Style sheets as the document holds them now: `<style>`s parsed once per text, `<link rel=stylesheet>` a script adds fetched in the background and applied when they arrive
- [x] The element interfaces (`HTMLLinkElement`, `HTMLScriptElement`, `HTMLImageElement`... about 60): each element's object of its tag's interface, reflecting its content attributes (strings, URLs, booleans, numbers, enumerations, CORS settings: `link.rel`, `script.async`, `img.loading`, `input.type`, `form.method`...), `relList`, a link's URL parts, `form`/`elements`/`options`/`selectedIndex`; SVG elements `SVGElement`; `Image`, `Option`, `Audio`; `document.baseURI`
- [x] `Location`: `location.href = ...`, `assign`, `replace`, `reload`, its parts, `window.location = ...`: Ariadne goes there after the run; a fragment alone scrolls (`hashchange`)
- [x] `AbortController`/`AbortSignal` (the DOM Standard: `abort`, `timeout`, `any`, the event, fetch refusing an aborted signal); `DOMException`; `TextEncoder`/`TextDecoder` (UTF-8, UTF-16, windows-1252; the same as Node's on valid and invalid input); `Response.arrayBuffer`
- [x] Cookies with control characters refused (RFC 6265bis 5.6): a script's error text with newlines had broken the cookie file
- [ ] Google's results: its page checks the browser with a script, then goes on (Location, now): it now ends at Google's "unusual traffic" page (a reCAPTCHA, in an iframe); not to get around. Iframes are not drawn at all yet
- [x] Iframes: each a page of its own (`src`, `srcdoc`, about:blank; loaded in a thread, its scripts in a context of their own, its pictures), laid out at the frame's size and drawn clipped in its box (`Layout.Frame`; `paint_items` draws any page at an origin, frames within frames); loaded again when `src`/`srcdoc` change; those scripts make, too (found as they are drawn); the iframe's `load` event; a 2px inset border (UA), its own background under a document that sets none (a frame's canvas is transparent: no `html { background }` in the UA sheet any more). The wheel over a frame scrolls it; a click there is its scripts' event and follows its link (in the frame; the window for `_top`, `_parent`, `_blank`); its scripts' navigation moves the frame. Test page frames
- [x] `postMessage` between frames (each a context): `contentWindow`, `parent`, `top` as window proxies; Ariadne carries the data (JSON, the structured clone's plain values) as a `message` event with `origin` (http(s): scheme://host[:port]; srcdoc and about:blank their parent's; else "null") and `source`, the target origin checked; to itself; `MessageChannel`/`MessagePort` within a context
- [x] The window's `addEventListener`, `removeEventListener`, `dispatchEvent` called bare (at a script's top level): the window their this (they threw before, on any page that did it)
- [ ] Frames: form controls in a frame (typing, selects), the pointer shapes over a frame's links; `contentDocument` of a same-origin frame (each frame is a context of its own: it would need one context per origin), `window.frames`/`length`; message ports carried between frames; `sandbox`, `allow`, `loading=lazy`; a frame whose iframe left the document keeps running until its page is closed; `_parent` from a frame within a frame goes to the top
- [x] `crypto.getRandomValues`, `randomUUID` (jsd's `__random`: the kernel's getrandom); `Intl` for English (DateTimeFormat, NumberFormat, PluralRules, Collator, RelativeTimeFormat, ListFormat: the same as ICU on the cases tried; the time zone UTC); Web Workers (dedicated: a context of their own, their global a worker's, importScripts, timers, from a URL, a data: URL or a blob); `Blob`, `File`, blob: URLs (fetch, workers); MessagePorts carried between contexts (frames, workers: the transfer list; their messages through Ariadne); target origins compared as origins (`:443` left out). Test page workers; ports on frames
- [x] Navigator as the HTML Standard has it; the HTTP User-Agent is `navigator.userAgent`'s. Repubblica's consent banner (iubenda) shows, and its Accept works
- [x] Unhandled promise rejections: jsd tracks them (QuickJS's host rejection tracker), then the window's `unhandledrejection` event, then "Uncaught (in promise)" on the console unless cancelled (they were silent: errors hidden). `structuredClone`, `requestIdleCallback`, `reportError`, `history` (pushState, replaceState, back, forward, go, popstate), `window.origin`, `isSecureContext`, `document.hidden`/`visibilityState`/`hasFocus`, performance's marks and measures
- [ ] Google's reCAPTCHA: its frame speaks to the page; a click hides the box, then it comes back: in the anchor frame a promise gets no `{stringify, parse}` object ("cannot read property 'parse' of undefined", recaptcha__en.js 751:447, then "reCAPTCHA Timeout"). Not one of the globals added; perhaps a same-origin frame's realm (its own JSON) — to look at with Chrome's debugger
- [ ] Repubblica after consent: its ad scripts want `customElements` (Web Components), the ads' same-origin frames (`contentDocument`, `document.write`), `<video>`; a SyntaxError of QuickJS on openx's esp.js; layout again on each change costs 1.5 s (the window sluggish)
- [ ] WebP pictures (stb_image has none): Repubblica's small thumbnails (gelestatic.it) are WebP
- [ ] `form.submit()`, `requestSubmit()` from scripts; `select.selectedIndex` for several selected options
- [ ] Repubblica: one "TypeError: not a function" left, without a stack
- [ ] Google's home page: "Accedi" not rounded (`border-radius`), the logo 40 px higher than Chrome's, "Google offerto in: English" missing
- [ ] The host's renderer: protocol-relative picture URLs (`//host/...`) not downloaded
- [ ] `defer` and `async` as such, `type=module`, `document.write` while parsing
- [ ] Layout again after the DOM changes (only what changed): a layout of Repubblica costs 1-1.5 s, and the window waits for it
- [x] A page shown before its scripts: once parsed and styled and the head's parser-blocking scripts have run (in browsers nothing is painted before those), then the rest run, each holding the tree (the window paints meanwhile), then laid out again; async ones after the showing (theirs is any time). Repubblica shown at 2.7-3.8 s (5.8 s before; its head's scripts take 0.1 s), its pictures fetched from then; the rest later than before (the scripts share the processor with the pictures; two layouts)
- [x] Tabs: a strip above the bar (each its title, its x; +), Ctrl-T (a new one, its address to type), Ctrl-W; each its own page, history and scroll; loads land in their tab (a background one too); `target=_blank` links and `window.open` open one (`window.open` only within 5 s of the user's click, which it uses up: the popups' blocker, the HTML Standard's transient activation; null when refused)
- [x] The address bar: `Gui.text_field` (MyNOS's, every program's) with a selection: dragging, a double click (a word), a triple click (all), Shift with the arrows, Home, End; typing, Backspace, Delete, Ctrl-X/C/V on it; `select_on_focus` (the address bar: the first click selects all of it)
- [ ] Tabs: switching by keys (Ctrl-Tab, Ctrl-PageUp/Down: their keys to tell apart in displayd), a middle click opening a link in one, dragging them; background tabs' timers not slowed
- [x] Repubblica's lazy sections (`lazy-html`, an IntersectionObserver with a 500 px bottom margin, then XHR): loaded when the reader scrolls near them, at 28 400 px (Chrome: 29 000)
- [x] A debugging hook: with ARIADNE_DEBUG, /disk/ariadne-probe.js runs before the page's scripts (pages may replace `console.log`: a probe keeps its own)

## Later

- [ ] CSS grid
- [ ] More Web APIs (`localStorage`, `canvas`...)
- [ ] A fetch and cache service shared by every program
- [ ] Tabs

## Measurements

Timings in MyNOS under KVM, x86-64 (`ariadne --time`); the network's
time apart. Until M3 the Layout column is the text's reading (`Text`); from M3 it is layout, and Paint is the window's drawing.

| Date | Milestone | Page | Size | Parse | Cascade | Layout | Paint | Network |
|---|---|---|---|---|---|---|---|---|
| 2026-11-27 | M0 | en.wikipedia.org/wiki/Ariadne | 375 KB, 8,256 nodes | 110 ms | — | 80 ms | — | 5.4 s |
| 2026-11-27 | M1 | en.wikipedia.org/wiki/Ariadne | 375 KB, 8,253 nodes | 281 ms, then about 235 ms (host) after the fast paths; decoding 50 ms, then 9 ms | — | 100 ms | — | 5.3 s |
| 2026-11-27 | M1 | www.repubblica.it | 478 KB, 10,241 nodes | 355 ms | — | 67 ms | — | 7.5 s |
| 2026-11-27 | M3 | en.wikipedia.org/wiki/Ariadne | 375 KB, 8,253 nodes, 2,132 rules | 251 ms | 5,672 ms, then 402 ms | 47 ms | — | 3.8 s, and 3.6 s for its style sheets |
| 2026-11-27 | M3 | news.ycombinator.com | 32 KB, 1,213 nodes, 125 rules | 29 ms | 63 ms | 9 ms | — | 3.5 s, and 2.0 s for its style sheet |
| 2026-11-27 | M5 | en.wikipedia.org/wiki/Ariadne | 375 KB, 8,253 nodes, 2,132 rules | 191 ms | 410 ms | 141 ms | — | 3.6 s, and 3.6 s for its style sheets |
| 2026-11-27 | M2 | en.wikipedia.org/wiki/Ariadne | 375 KB, 8,253 nodes, 2,288 rules (with `::before`/`::after`) | 215 ms | 574 ms | 399 ms (text measured in its fonts) | glyphs rasterized once, drawn as masks | 3.8 s, and 3.6 s for its style sheets |

html5lib-tests pass rate:

| Date | Tokenizer | Tree construction |
|---|---|---|
| 2026-11-27 | 6,820 of 6,820 | 1,955 of 1,959 (4: `<selectedcontent>`); 14 skipped (scripting on) |
