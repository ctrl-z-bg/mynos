# Decision: a PDF reader, in OCaml

- **Issues:** mynos-htyi (the reader), mynos-ep3p (why now), mynos-thi5
  (the office suite, after it)
- **Date:** 2026-12-16
- **Status:** built at the owner's word (2026-12-16: "we need a pdf reader
  and an office suite... let's start on the pdf reader (standalone). In
  OCaml."). Version 0.1 not published.

## Why

MyNOS cannot show a PDF. Ariadne has no viewer, so by the HTML Standard
`navigator.plugins` is empty and `pdfViewerEnabled` false, and some sites'
scripts take that for a bot (suno.ai's consent banner, mynos-ep3p). A
reader of its own comes first; Ariadne showing PDFs inline with the same
modules comes after, and then the standard's five-entry plugins list is
true.

## The choices

- **A package, `pdf`** (`packages/pdf`, as `view` and `paint`), not a
  system program: it is large, and it changes faster than the system.
  Native code for x86-64 and AArch64 (tools/pkg-build-ocaml-native.sh),
  bytecode elsewhere.
- **All in OCaml, no library.** MuPDF and poppler are C and large; the
  owner asked for OCaml. The parts:
  - the syntax and the file (`Pdfobj`, `Pdffile`): cross-reference tables
    and streams, object streams, incremental updates, and a repair that
    scans for `n g obj` when the cross-reference is wrong (common);
  - the filters (`Filters`): Flate (tolerant: what was inflated before
    damage is kept), LZW, ASCIIHex, ASCII85, RunLength, the predictors;
  - encryption (`Crypt`): the standard handler, revisions 2 to 6: RC4,
    AES-128, AES-256; MD5 is the runtime's, AES and SHA-2 are here (Int32
    and Int64 where 32 and 64 bits are needed: 31-bit integers on i386);
  - fonts (`Truetype`, `Cff`, `Type1`, `Cmap`, `Font`): outlines read and
    drawn by the reader itself, not by fontd: a PDF's glyphs are drawn
    through any matrix (slanted, turned, stretched), used as clips and
    stroked, which fontd's bitmaps at a size cannot do. Fonts not
    embedded: Liberation (metric-compatible with the standard 14's
    Helvetica, Times, Courier) and DejaVu Sans, from /share/fonts;
  - drawing (`Path`, `Raster`, `Render`): paths flattened at the device's
    resolution and filled by signed-area accumulation (font-rs's way, as
    Ariadne's Ttf): exact coverage, both fill rules; strokes as polygons
    turning one way, so that the nonzero rule unions them. Clips and soft
    masks are coverage maps. Transparency groups are drawn on white and on
    black, which give each pixel's colour and opacity (no alpha channel
    kept on the page: cheaper for the common case);
  - JPEG through imaged (Images): the reader decodes no JPEG itself.
- **No input or output in the core.** The fonts' files and JPEG decoding
  are functions the program gives (`Font.system`, `Render.jpeg`). So the
  core is checked on the host (`make -C packages/pdf test`), and Ariadne
  can take it as it is.
- **The window** (`pdf.ml`): the pages one under the other (continuous,
  as most readers today), fitted to the width; a thread draws them, the
  visible ones first, then their neighbours, and a drawing nobody wants
  any more (zoomed, scrolled away) stops. A few pages are kept drawn.
- **Checked against poppler**: a corpus made on the host by pdfLaTeX
  (Type 1), LibreOffice (TrueType), Cairo (CFF), Inkscape (soft masks),
  Ghostscript, Chrome (Type 3, CID TrueType: the Knossos manual), qpdf
  (object streams, RC4, AES-128, AES-256), and a hand-written file with
  the standard fonts not embedded; each page drawn at 72 dpi and compared
  with pdftoppm's. The corpus stays out of the repository (made by tools
  the repository does not carry).

## Not now

Text selection, search and copy (the text is there: `Font.text`,
ToUnicode); asking for a password; the outline as a panel (`Doc.outline`
reads it); printing; JPEG 2000, JBIG2, CCITT; mesh shadings; blend modes;
optional content; predefined CJK CMaps. Each when a real document needs
it.
