# Ariadne

MyNOS's web browser, in OCaml: Minos's daughter, whose thread led Theseus
through the labyrinth and out again, as links and the Back button do.

    pkg install ariadne
    ariadne                          the start page, in a window
    ariadne https://en.wikipedia.org/wiki/MyNOS
    ariadne --dump URL               the page as text, in the terminal

## What it does

- HTML parsed as the HTML Standard says (scripts, `document.write`,
  templates, forms), XHTML and XML; every encoding of the Encoding
  Standard.
- CSS: the cascade, selectors (`:has()` too), flexbox and grid by their
  specifications, positioned boxes, web fonts (TrueType, OpenType, WOFF,
  WOFF2), pictures (JPEG, PNG, GIF, BMP, SVG).
- JavaScript (QuickJS, run by the service jsd): the DOM, events, fetch and
  XMLHttpRequest, streams, custom elements and shadow DOM, IndexedDB,
  storage, the timing entries.
- Tabs, Back and Forward, a progress bar and a spinner while a page
  loads, downloads (saved in `~/Downloads`), bookmarks and the history.
- Private windows (Ctrl-Shift-N, or `ariadne --private`): no cookies
  kept, nothing added to the history.

## What it uses

MyNOS's services, which come with the system: jsd (JavaScript), imaged
(pictures), compd (compressed answers: gzip, br) and fontd (web fonts).
Without compd and fontd it decodes and reads fonts itself; without jsd a
page's scripts do not run.

## Its state

A browser being written, specification by specification, its progress
measured with the web-platform-tests: `BROWSER-TODO.md` in MyNOS's
repository says what is done and what is next.
