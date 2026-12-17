# pdf

MyNOS's PDF reader, in OCaml: its own parser, fonts and drawing, no
library underneath.

    pkg install pdf
    pdf                          a file picker
    pdf report.pdf               a document, from its first page
    pdf report.pdf 12            from page 12

Files opens `.pdf` files with it, and Ariadne shows PDF documents in its
own pages with it (below).

## Using it

- The pages are one under the other, as wide as the window at first.
- The wheel, the arrows, **Page Up** and **Page Down** (or Space) scroll;
  dragging moves the pages; the bar at the right is the document.
- **<** and **>** (P and N): the previous and the next page; **Home** and
  **End**: the first and the last; **G** asks for a page's number.
- **-** and **+** zoom; **Width** (W) fits the width, **Page** (F) a
  whole page.
- A link clicked goes where it says (a web address is shown in the bar).
- **Open** (O) opens another file, Q quits.

## What it shows

- Text in the fonts the document embeds (Type 1, TrueType, CFF and
  OpenType, Type 3, composite fonts with CMaps), or, for the standard
  fonts it does not embed, in Liberation's (metric-compatible with
  Helvetica, Times and Courier) and DejaVu Sans.
- Drawings: paths filled and stroked (joins, caps, dashes), clips, both
  fill rules, antialiased.
- Pictures: JPEG (through MyNOS's picture service), and the PDF's own
  (any depth, palettes, CMYK, masks, soft masks).
- Colours: grey, RGB, CMYK, Lab, ICC-based (by their components),
  Separation and DeviceN; gradients (axial, radial, function-based);
  tiling patterns; transparency (opacity, groups, soft masks).
- Forms and the annotations' appearances (filled forms, stamps).
- Encrypted documents with no password to open them (RC4, AES-128,
  AES-256).
- Damaged files: the cross-reference rebuilt by scanning, streams cut
  short read as far as they go.

## In Ariadne

With pdf installed (0.2 on), Ariadne shows a PDF document it is sent, or
a `.pdf` file, in a page of its own, as browsers do: the pages one under
the other, each drawn when it comes near the view, their links working,
a Download link. Its scripts see `navigator.pdfViewerEnabled` true and
the PDF viewer's plugins (the HTML Standard's). Without pdf, a PDF is a
download, as before.

Ariadne asks the reader, without a window:

    pdf --info FILE                     title, the pages' sizes, the links
    pdf --render FILE PAGE SCALE OUT    a page drawn, as a BMP file

## Not yet

Text selection and search, a password asked for, the outline (bookmarks)
as a list, printing; JPEG 2000, JBIG2 and CCITT pictures (a grey box);
mesh gradients; blend modes; optional content (layers: all shown); vertical
text is rough; CJK fonts not embedded.

## How it works

The modules (doc/decisions/pdf.md): `Pdfobj` (the syntax), `Filters`,
`Pdffile` (cross-reference, object streams, repair), `Crypt`, `Doc`
(pages, outline, links), `Truetype`, `Cff`, `Type1`, `Cmap`, `Font`, `Fn`
(functions), `Colour`, `Path` (flattening, stroking), `Raster` (coverage
by signed area, as font-rs), `Render` (the content streams' operators).
They do no input or output, so that Ariadne can show PDFs with them, and
`make test` checks them on the host. `pdf.ml` is the window: a thread
draws the pages, the visible ones first.
