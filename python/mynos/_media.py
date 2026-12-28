"""mynos.media (mynos-r0g0.4): sound and pictures, from Python, through
the services that make them: soundd (sound/1: a tone, samples played,
the microphone recorded), mediad (media/1: a file of sound or video,
played), imaged (image/1: a picture decoded to pixels, pixels encoded).

    mynos.media.tone(440, 300)
    mynos.media.play("/home/user/song.mp3")
    p = mynos.media.picture("/home/user/cat.jpg", 400, 0)
    with mynos.window("A cat", p.width, p.height) as w:
        w.show(p)
"""

import struct
import time

from ._errors import Error

CHUNK = 256 * 1024


class Picture:
    """A picture's pixels: width, height, and 4 bytes each (blue, green,
    red, alpha); natural_width and natural_height, the file's own size.
    A window shows it as it is (w.show(p))."""
    __slots__ = ("width", "height", "pixels", "natural_width", "natural_height")

    def __init__(self, width, height, pixels, natural=None):
        self.width, self.height, self.pixels = width, height, pixels
        self.natural_width, self.natural_height = natural or (width, height)

    @property
    def size(self):
        return (self.width, self.height)

    def pixel(self, x, y):
        """0xRRGGBB at (x, y)."""
        i = (y * self.width + x) * 4
        b, g, r = self.pixels[i], self.pixels[i + 1], self.pixels[i + 2]
        return (r << 16) | (g << 8) | b

    def __repr__(self):
        return "<Picture %dx%d>" % (self.width, self.height)


def _data(source):
    if isinstance(source, (bytes, bytearray, memoryview)):
        return bytes(source)
    with open(source, "rb") as f:
        return f.read()


class Playing:
    """A file being played by mediad (Media.play(..., wait=False))."""

    def __init__(self, m, session):
        self._m, self.session = m, session

    @property
    def status(self):
        """(state, time in ms, error): mediad's."""
        return self._m.status(self.session)

    def wait(self):
        """Until it ends; its last status."""
        return self._m.wait(self.session)

    def pause(self):
        self._m.pause(self.session)

    def resume(self):
        self._m.play(self.session)

    def seek(self, ms):
        return self._m.seek(self.session, int(ms))

    def volume(self, level):
        return self._m.volume(self.session, int(level))

    def close(self):
        if self.session is not None:
            try:
                self._m.close(self.session)
            except Error:
                pass
            self.session = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
        return False


class Media:
    """A machine's sound and pictures (mynos.media here)."""
    Picture = Picture           # (mynos.media.Picture(width, height, pixels))

    def __init__(self, system):
        self._system = system

    # {1 Pictures (image/1)}

    def picture(self, source, width=0, height=0):
        """A picture (a file's path, or its bytes: JPEG, PNG, GIF, BMP, SVG)
        decoded at width x height (0, 0: its own size; one of them 0: kept
        in proportion by imaged)."""
        r = self._system.service("image").decode(_data(source), int(width), int(height))
        nw, nh, w, h, px = r if len(r) == 5 else (*r[0], *r[1])     # (flat, or as pairs)
        return Picture(w, h, px.encode("utf-8", "surrogateescape") if isinstance(px, str) else px, (nw, nh))

    def picture_size(self, source):
        """A picture's own (width, height), without decoding it."""
        return tuple(self._system.service("image").size(_data(source)))

    def encode(self, picture, format="png", quality=90):
        """A picture (or a window: its pixels) as a file's bytes: "png" or "jpeg"."""
        px = bytes(picture.pixels)
        return self._system.service("image").encode(px, picture.width, picture.height, format, int(quality)) \
            .encode("utf-8", "surrogateescape")

    # {1 Sound (sound/1)}

    def tone(self, hz, ms):
        """A tone of hz, ms long."""
        self._system.service("sound").tone(int(hz), int(ms))

    def play_samples(self, samples, rate=22050, channels=1, wait=True):
        """Samples played: 16-bit signed (a list of ints, or little-endian
        bytes), mono (channels 1) or stereo pairs, at rate Hz."""
        if not isinstance(samples, (bytes, bytearray, memoryview)):
            samples = struct.pack("<%dh" % len(samples), *samples)
        b = bytes(samples)
        if channels == 1:           # (soundd's streams are stereo pairs)
            n = len(b) // 2
            mono = struct.unpack("<%dh" % n, b[:n * 2])
            b = struct.pack("<%dh" % (2 * n), *[s for v in mono for s in (v, v)])
        s = self._system.service("sound")
        st = s.open_at(int(rate))
        try:
            for i in range(0, len(b), CHUNK):
                s.write(st, b[i:i + CHUNK])
            if wait:
                frames = len(b) // 4
                while True:
                    played, queued = s.position(st)
                    if played >= frames or queued <= 0:
                        break
                    time.sleep(0.05)
        finally:
            s.close(st)

    def record(self, seconds, rate=22050):
        """The microphone, seconds long: stereo pairs of 16-bit samples,
        little endian, at rate Hz (and how many frames were lost)."""
        s = self._system.service("sound")
        st = s.record(int(rate))
        want, got, lost = int(seconds * rate), [], 0
        try:
            n = 0
            while n < want:
                r = s.read(st, min(rate, want - n))
                b = r.samples.encode("utf-8", "surrogateescape")
                got.append(b)
                lost += r.lost
                n += len(b) // 4
                if not b:
                    break
        finally:
            s.close(st)
        return b"".join(got), lost

    # {1 Files of sound and video (media/1)}

    def play(self, source, hint=None, wait=True):
        """A file of sound or video played by mediad (a path, or its bytes;
        hint: what it is, "mp3", "audio/ogg", a name: its extension by
        default). wait: until it ends; else a Playing to control it."""
        if hint is None:
            hint = source if isinstance(source, str) else ""
        m = self._system.service("media")
        data = _data(source)
        session = m.open(hint)
        p = Playing(m, session)
        try:
            for i in range(0, len(data), CHUNK):
                m.feed(session, data[i:i + CHUNK])
            m.end(session)
            m.play(session)
            if not wait:
                return p
            st = m.wait(session)
            if st.error:
                raise Error("media: %s" % st.error)
            return st
        finally:
            if wait:
                p.close()
