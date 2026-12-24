#!/usr/bin/env python3
"""Type text on a MyNOS machine through the QEMU monitor (sendkey).

Usage: tools/type-keys.py MONITOR_SOCKET TEXT...
       Each TEXT is typed in turn; "\\n" in it is Enter, "^D" is Ctrl-D,
       "{name}" is the QEMU key name (e.g. {up}, {down}).
The keyboard is a US layout (services/keyboard/keymap.h).
"""
import re
import socket
import sys
import time

SHIFTED = {
    '!': '1', '@': '2', '#': '3', '$': '4', '%': '5', '^': '6', '&': '7',
    '*': '8', '(': '9', ')': '0', '_': 'minus', '+': 'equal',
    '{': 'bracket_left', '}': 'bracket_right', '|': 'backslash',
    ':': 'semicolon', '"': 'apostrophe', '<': 'comma', '>': 'dot',
    '?': 'slash', '~': 'grave_accent',
}
PLAIN = {
    ' ': 'spc', '\n': 'ret', '-': 'minus', '=': 'equal',
    '[': 'bracket_left', ']': 'bracket_right', '\\': 'backslash',
    ';': 'semicolon', "'": 'apostrophe', ',': 'comma', '.': 'dot',
    '/': 'slash', '`': 'grave_accent',
}


# {up}, {down}, {ctrl-p}...: a QEMU key name; "{ x = 1 }" is just text
KEYNAME = re.compile(r'\{([a-z0-9_-]+)\}')


def keys(text):
    i = 0
    while i < len(text):
        c = text[i]
        if text.startswith('^D', i):
            yield 'ctrl-d'
            i += 2
            continue
        m = KEYNAME.match(text, i)
        if m:
            yield m.group(1)
            i = m.end()
            continue
        if c.isascii() and c.isalpha():
            yield ('shift-' + c.lower()) if c.isupper() else c
        elif c.isdigit():
            yield c
        elif c in PLAIN:
            yield PLAIN[c]
        elif c in SHIFTED:
            yield 'shift-' + SHIFTED[c]
        else:
            raise SystemExit('cannot type %r' % c)
        i += 1


STATUS = re.compile(rb'portb?\[0x0*64\] = 0x([0-9a-f]+)')


def wait_read(s):
    """Wait until the machine has read the keys typed so far. QEMU's PS/2
    keyboard holds 16 bytes (three keys with Shift) and drops what comes
    after: on a busy host the guest may not run for longer than that, and
    a letter, or Shift's release, was lost (mynos-kd0d). The controller's
    status (port 0x64) has bit 0 set while a byte waits; reading it
    changes nothing. 0xFF, or no answer: no such controller (AArch64).
    At most 10 s: perhaps nobody reads the keyboard. False: do not ask
    again."""
    end = time.monotonic() + 10
    while time.monotonic() < end:
        s.sendall(b'i /xb 0x64\n')
        got = b''
        s.settimeout(5)
        try:
            while True:
                data = s.recv(4096)
                if not data:
                    return False
                got += data
                m = STATUS.search(got)
                if m and got.endswith(b'(qemu) '):
                    break
                if b'unknown command' in got:
                    return False
        except socket.timeout:
            return False
        status = int(m.group(1), 16)
        if status == 0xFF:
            return False
        if not status & 1:
            return True
        time.sleep(0.01)
    print('type-keys.py: the keyboard is not read: typing all the same',
          file=sys.stderr)
    return False


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(sys.argv[1])
    ask = True
    for text in sys.argv[2:]:
        for k in keys(text.replace('\\n', '\n')):
            ask = ask and wait_read(s)
            s.sendall(('sendkey %s\n' % k).encode())
            time.sleep(0.05)
    time.sleep(0.3)
    s.close()


if __name__ == '__main__':
    main()
