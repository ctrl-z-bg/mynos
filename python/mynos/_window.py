"""mynos.window (mynos-r0g0.4): a window of the graphical session, its
pixels drawn by Python, its events.

    with mynos.window("Temperature", 400, 260) as w:
        w.show(pixels)              # bytes of 400 x 260 x 4, or a picture
        for e in w.events():
            if e.kind == "close":
                break

Here the pixels are shared with the display (display/1's attach: the
same channel then carries them as a shared message, memory of this
process that displayd reads), so showing a change is one message saying
where it is. From another machine (mynos.connect) they cannot be shared:
displayd keeps them (attach_copy) and show sends the 16 x 16 tiles that
changed since the last time (put), as the OCaml library does.

A pixel is 4 bytes, 0xRRGGBB little endian: blue, green, red, then one
not used (PIL's "BGRX"). w.pixels is them, a writable memoryview of
width x height x 4 bytes; w.show() shows them, all or a rectangle.
"""

import mmap

from ._errors import Error, Expired

PAGE = 4096
TILE = 16


class Event(tuple):
    """A window's event: kind ("key", "key_up", "mouse", "wheel", "close",
    "focus", "resize", "moved", "tick", "scan", "animation_ended") and its
    value; key: the text (UTF-8; VT100 sequences for the other keys);
    x, y, buttons for mouse (1 left, 2 right, 4 middle); width, height for
    resize."""
    __slots__ = ()
    kind = property(lambda s: s[0])
    value = property(lambda s: s[1])

    @property
    def key(self):
        return self[1] if self[0] in ("key", "key_up") else None

    def __getattr__(self, name):
        v = self[1]
        if hasattr(v, "_fields") and name in v._fields:
            return getattr(v, name)
        raise AttributeError(name)

    def __repr__(self):
        return "Event(%r, %r)" % (self[0], self[1])


def _rgb_bytes(pixels, w, h):
    """Pixels as BGRX bytes of w x h: bytes-like of that size, or a picture
    (PIL's Image, of that size), or a function (x, y) -> 0xRRGGBB."""
    n = w * h * 4
    if hasattr(pixels, "natural_width"):        # (mynos.media's Picture: blue, green, red, alpha)
        if (pixels.width, pixels.height) != (w, h):
            raise ValueError("a picture of %dx%d for a window of %dx%d" % (pixels.width, pixels.height, w, h))
        return pixels.pixels
    if hasattr(pixels, "tobytes") and hasattr(pixels, "size") and hasattr(pixels, "mode"):
        if tuple(pixels.size) != (w, h):
            raise ValueError("a picture of %dx%d for a window of %dx%d" % (pixels.size + (w, h)))
        return pixels.convert("RGB").tobytes("raw", "BGRX")
    if callable(pixels):
        b = bytearray(n)
        i = 0
        for y in range(h):
            for x in range(w):
                c = pixels(x, y)
                b[i], b[i + 1], b[i + 2] = c & 255, (c >> 8) & 255, (c >> 16) & 255
                i += 4
        return b
    mv = memoryview(pixels).cast("B")
    if len(mv) != n:
        raise ValueError("%d bytes of pixels for a window of %dx%d (%d)" % (len(mv), w, h, n))
    return mv


class Window:
    """A window of a machine's display (mynos.window(...))."""

    def __init__(self, system, title, width, height, resizable=False, display="display"):
        self._system, self.width, self.height = system, int(width), int(height)
        self._d = system.service(display)
        self._name = display
        self.id = self._d.create(title, self.width, self.height)
        self._shared = getattr(system.transport, "shares_memory", False)
        self._shadow = None
        try:
            self._attach()
        except BaseException:
            try:                            # (no window left without its pixels)
                self._d.destroy(self.id)
            except Error:
                pass
            self.id = None
            raise
        if resizable:
            self._d.resizable(self.id, 1, 1)

    def _attach(self, request="attach", args=None):
        n = self.width * self.height * 4
        if self._shared:
            # (attach: the request, then the pixels, shared, on the same channel)
            self._mem = mmap.mmap(-1, max(PAGE, (n + PAGE - 1) // PAGE * PAGE))
            self._mem[:] = b"\xff" * len(self._mem)
            import ctypes
            address = ctypes.addressof(ctypes.c_char.from_buffer(self._mem))
            q = self._d._requests[request]
            ch = self._system.transport.connect(self._name)
            try:
                ch.send(self._d._message(q, args or [self.id]))
                ch.send_shared(address, n)
                self._d._reply(q, ch.recv(10.0))
            finally:
                ch.close()
            self.pixels = memoryview(self._mem)[:n]
        else:
            if request == "attach":
                self._d.attach_copy(self.id)
            else:
                self._d.resize_copy(self.id, self.width, self.height)
            self._buf = bytearray(b"\xff" * n)
            self._shadow = bytearray(b"\xff" * n)
            self.pixels = memoryview(self._buf)

    def show(self, pixels=None, rect=None):
        """Show the window's pixels: first copied from pixels if given (BGRX
        bytes of the whole window, a PIL Image, or a function (x, y) ->
        0xRRGGBB); rect (x, y, width, height): only what changed there."""
        if pixels is not None:
            self.pixels[:] = _rgb_bytes(pixels, self.width, self.height)
        x, y, w, h = rect or (0, 0, self.width, self.height)
        if self._shared:
            self._d.damage(self.id, x, y, w, h)
            return
        # (another machine's: the tiles that changed, put)
        tiles, W = [], self.width
        for ty in range(y - y % TILE, y + h, TILE):
            for tx in range(x - x % TILE, x + w, TILE):
                tw, th = min(TILE, W - tx), min(TILE, self.height - ty)
                if tw <= 0 or th <= 0:
                    continue
                rows = [bytes(self._buf[((ty + j) * W + tx) * 4:((ty + j) * W + tx + tw) * 4]) for j in range(th)]
                old = [bytes(self._shadow[((ty + j) * W + tx) * 4:((ty + j) * W + tx + tw) * 4]) for j in range(th)]
                if rows != old:
                    for j in range(th):
                        o = ((ty + j) * W + tx) * 4
                        self._shadow[o:o + tw * 4] = rows[j]
                    tiles.append(((tx, ty), (tw, th), b"".join(rows)))
        if tiles:
            self._d.put(self.id, tiles)

    def fill(self, colour, rect=None):
        """Paint a rectangle (the whole window) one colour, 0xRRGGBB (not shown yet)."""
        x, y, w, h = rect or (0, 0, self.width, self.height)
        px = bytes((colour & 255, (colour >> 8) & 255, (colour >> 16) & 255, 0)) * w
        for j in range(y, y + h):
            o = (j * self.width + x) * 4
            self.pixels[o:o + w * 4] = px

    def next_event(self, timeout=None):
        """The next event, or None if none came in timeout seconds."""
        ms = 0 if timeout is None else max(1, int(timeout * 1000))
        while True:
            v = self._d.next_event(self.id, ms if timeout is not None else 60000)
            ev = Event((v, None) if isinstance(v, str) else v)
            if ev.kind == "tick" and timeout is None:
                continue
            if ev.kind == "tick" and timeout is not None:
                return None
            if ev.kind == "resize":
                self.width, self.height = ev.value.width, ev.value.height
                self._attach("resize" if self._shared else "resize_copy", [self.id, self.width, self.height])
            return ev

    def events(self, timeout=None):
        """The events one after the other (a resize gives the window its new
        pixels before it is yielded); with timeout, ends when none comes in
        that time."""
        while True:
            e = self.next_event(timeout)
            if e is None:
                return
            yield e

    @property
    def title(self):
        return getattr(self, "_title", None)

    @title.setter
    def title(self, t):
        self._title = t
        self._d.set_title(self.id, t)

    def move(self, x, y):
        self._d.move(self.id, x, y)

    def fullscreen(self, on=True):
        """The whole screen (on), or its place back: a resize event follows."""
        self._d.fullscreen(self.id, bool(on))

    def close(self):
        if self.id is not None:
            try:
                self._d.destroy(self.id)
            except Error:
                pass
            self.id = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
        return False


def clipboard(system, text=None):
    """The clipboard's text (clipboard/1), or, given text, copy it."""
    c = system.service("clipboard")
    if text is None:
        return c.get()
    c.set(text)
    return text
