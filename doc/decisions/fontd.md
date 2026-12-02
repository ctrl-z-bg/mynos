# Decision: fontd, a font service

- **Issues:** none
- **Date:** 2026-11-29
- **Status:** proposed, and built at the owner's word (2026-11-29: "why not
  do fontd and compd"). To be reviewed.

## Why

Web fonts are untrusted data: a page names a URL and Ariadne parses
whatever comes back. Today it does so in its own process
(`ariadne/ttf.ml`, `woff2.ml`, `brotli.ml`): a font that makes the
parser loop, raise somewhere unexpected or allocate without end takes
the browser with it. Pictures went to a service for the same reason
(imaged). Ariadne's reader also knows only TrueType outlines (glyf):
OpenType fonts with CFF outlines, common among web fonts, are not drawn.

## The choices

- **fontd**, a service in C (`browser.md`: C only in services for
  specific jobs), registered as `font`, protocol `font/1`.
- **stb_truetype** (`third_party/stb/stb_truetype.h`, v1.28, the commit
  of the stb_image imaged uses) reads the tables and draws the glyphs:
  TrueType and CFF outlines, antialiased.
- **WOFF and WOFF2** turned back into an sfnt in fontd: WOFF's tables
  inflated with zlib, WOFF2's stream decoded with Brotli's reference
  decoder and its glyf/loca and hmtx transforms rebuilt (a port of
  `ariadne/woff2.ml`, which stays for MyNOS without fontd).
- **Requests:**
  - `load data`: the face's id (fontd keeps the font) and what a
    program needs to measure text locally, with no IPC per measurement
    (layout measures thousands of times a page): units per em, ascent,
    descent, line gap, the number of glyphs, the character map (as
    ranges of code points to glyphs), every glyph's advance, the kerning
    pairs (the kern table's).
  - `glyphs face size ids`: those glyphs drawn at a size: for each, its
    box (left, top from the baseline, width, height) and its coverage (a
    byte a pixel). Asked for in batches (a run's glyphs at once), kept
    by the program.
  - `unload face`, `describe`.
- **Faces by content:** a font loaded twice (two pages, two programs) is
  one face (its id from a hash of its bytes), kept while asked for, the
  least used dropped past a budget.
- **The client:** `Fontd` in mynos-lib (typed IPC; `Fonts` is Ariadne's own module). Ariadne makes a face
  from `load`'s tables (a `Ttf.t` whose advances, kerning and cmap come
  from fontd, and whose glyphs fontd draws); web fonts go to fontd when
  it is there, to Ariadne's own reader when not.
- **Started at boot**, last.

## Not now

- The built-in Liberation families and the user's installed fonts stay
  with Ariadne's own reader (trusted files, already measured locally);
  they can follow once fontd has run for a while.
- Hinting, GPOS kerning, variable fonts' axes (the default instance is
  drawn), colour glyphs.
- A font collection (TTC, WOFF2's collections): refused.
