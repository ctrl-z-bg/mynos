#!/usr/bin/env python3
"""A WireGuard peer in user space, for the test suite (mynos-o6qh): MyNOS's
netd (services/net/wg.c) talks to it over UDP, from QEMU's user network
(the host is 10.0.2.2 there). Pure Python (X25519, ChaCha20-Poly1305 and
XChaCha20-Poly1305 written out after RFC 7748, RFC 8439 and
draft-irtf-cfrg-xchacha; BLAKE2s is hashlib's), so the test image needs
nothing more; written apart from wg.c, after the WireGuard paper. It is
no WireGuard of Linux: tools/run-tests.sh's sec_wg is the regression
test, Linux's wg (wireguard-go, or a Linux machine) the real one.

    wg-peer.py genkey                 a private key and its public key
    wg-peer.py run PORT PRIVATE PEER_PUBLIC [--cookie]

run: the peer 10.77.0.1, MyNOS 10.77.0.2. It answers handshakes (with
--cookie, the first initiation gets a cookie reply, as from a responder
under load: the next must carry its mac2), pings to 10.77.0.1 and DNS
questions to 10.77.0.1:53 (any name: 10.77.0.1). After MyNOS's first ping
it pings MyNOS itself, then starts a handshake of its own (the
initiator now) and pings MyNOS with the new keys. Its lines, "wg-peer:
...", on standard output.
"""

import base64
import hashlib
import os
import socket
import struct
import sys
import time

# ---------------------------------------------------------------- X25519

P = 2 ** 255 - 19


def x25519(k, u):
    k = bytearray(k)
    k[0] &= 248
    k[31] &= 127
    k[31] |= 64
    k = int.from_bytes(k, 'little')
    u = int.from_bytes(u, 'little') & ((1 << 255) - 1)
    x1, x2, z2, x3, z3, swap = u, 1, 0, u, 1, 0
    for t in reversed(range(255)):
        kt = (k >> t) & 1
        swap ^= kt
        if swap:
            x2, x3, z2, z3 = x3, x2, z3, z2
        swap = kt
        a = x2 + z2
        aa = a * a
        b = x2 - z2
        bb = b * b
        e = aa - bb
        c = x3 + z3
        d = x3 - z3
        da = d * a
        cb = c * b
        x3 = (da + cb) ** 2 % P
        z3 = x1 * (da - cb) ** 2 % P
        x2 = aa * bb % P
        z2 = e * (aa + 121665 * e) % P
    if swap:
        x2, z2 = x3, z3
    return (x2 * pow(z2, P - 2, P) % P).to_bytes(32, 'little')


def public(k):
    return x25519(k, (9).to_bytes(32, 'little'))


def genkey():
    k = bytearray(os.urandom(32))
    k[0] &= 248
    k[31] = (k[31] & 127) | 64
    return bytes(k)

# ---------------------------------------------------------------- ChaCha20-Poly1305

M32 = 0xffffffff


def rotl(x, n):
    return ((x << n) | (x >> (32 - n))) & M32


def rounds(s):
    def qr(a, b, c, d):
        s[a] = (s[a] + s[b]) & M32; s[d] = rotl(s[d] ^ s[a], 16)
        s[c] = (s[c] + s[d]) & M32; s[b] = rotl(s[b] ^ s[c], 12)
        s[a] = (s[a] + s[b]) & M32; s[d] = rotl(s[d] ^ s[a], 8)
        s[c] = (s[c] + s[d]) & M32; s[b] = rotl(s[b] ^ s[c], 7)
    for _ in range(10):
        qr(0, 4, 8, 12); qr(1, 5, 9, 13); qr(2, 6, 10, 14); qr(3, 7, 11, 15)
        qr(0, 5, 10, 15); qr(1, 6, 11, 12); qr(2, 7, 8, 13); qr(3, 4, 9, 14)


CONST = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]


def chacha_block(key, counter, nonce):
    init = CONST + list(struct.unpack('<8I', key)) + [counter] + list(struct.unpack('<3I', nonce))
    s = list(init)
    rounds(s)
    return struct.pack('<16I', *[(a + b) & M32 for a, b in zip(s, init)])


def chacha20(key, counter, nonce, data):
    out = bytearray()
    for i in range(0, len(data), 64):
        block = chacha_block(key, counter + i // 64, nonce)
        out += bytes(a ^ b for a, b in zip(data[i:i + 64], block))
    return bytes(out)


def hchacha20(key, nonce16):
    s = CONST + list(struct.unpack('<8I', key)) + list(struct.unpack('<4I', nonce16))
    rounds(s)
    return struct.pack('<8I', *(s[0:4] + s[12:16]))


def poly1305(key, msg):
    r = int.from_bytes(key[:16], 'little') & 0x0ffffffc0ffffffc0ffffffc0fffffff
    s = int.from_bytes(key[16:], 'little')
    p = (1 << 130) - 5
    acc = 0
    for i in range(0, len(msg), 16):
        acc = (acc + int.from_bytes(msg[i:i + 16] + b'\x01', 'little')) * r % p
    return ((acc + s) & ((1 << 128) - 1)).to_bytes(16, 'little')


def pad16(b):
    return b'\x00' * (-len(b) % 16)


def aead_tag(key, nonce, aad, ct):
    otk = chacha_block(key, 0, nonce)[:32]
    return poly1305(otk, aad + pad16(aad) + ct + pad16(ct) + struct.pack('<QQ', len(aad), len(ct)))


def seal(key, nonce, plain, aad):
    ct = chacha20(key, 1, nonce, plain)
    return ct + aead_tag(key, nonce, aad, ct)


def open_(key, nonce, sealed, aad):
    if len(sealed) < 16:
        return None
    ct, tag = sealed[:-16], sealed[-16:]
    if aead_tag(key, nonce, aad, ct) != tag:
        return None
    return chacha20(key, 1, nonce, ct)


def counter_nonce(n):
    return b'\x00' * 4 + struct.pack('<Q', n)


def xseal(key, nonce24, plain, aad):
    return seal(hchacha20(key, nonce24[:16]), b'\x00' * 4 + nonce24[16:], plain, aad)

# ---------------------------------------------------------------- Noise IKpsk2


def h(*parts):
    return hashlib.blake2s(b''.join(parts)).digest()


def mac(key, data):
    return hashlib.blake2s(data, digest_size=16, key=key).digest()


def hmac(key, data):
    k = key.ljust(64, b'\x00')
    inner = hashlib.blake2s(bytes(x ^ 0x36 for x in k) + data).digest()
    return hashlib.blake2s(bytes(x ^ 0x5c for x in k) + inner).digest()


def kdf(n, chain, data):
    t0 = hmac(chain, data)
    out, prev = [], b''
    for i in range(1, n + 1):
        prev = hmac(t0, prev + bytes([i]))
        out.append(prev)
    return out


CONSTRUCTION = b'Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s'
IDENTIFIER = b'WireGuard v1 zx2c4 Jason@zx2c4.com'
C0 = h(CONSTRUCTION)
H0 = h(C0, IDENTIFIER)


def tai64n():
    t = time.time_ns()
    return struct.pack('>QI', 0x400000000000000a + t // 10 ** 9, t % 10 ** 9)

# ---------------------------------------------------------------- IP


def checksum(b):
    if len(b) % 2:
        b += b'\x00'
    s = sum(struct.unpack('!%dH' % (len(b) // 2), b))
    while s >> 16:
        s = (s & 0xffff) + (s >> 16)
    return ~s & 0xffff


def ip_packet(src, dst, proto, payload, ident=0):
    head = struct.pack('!BBHHHBBH4s4s', 0x45, 0, 20 + len(payload), ident, 0, 64, proto, 0,
                       socket.inet_aton(src), socket.inet_aton(dst))
    head = head[:10] + struct.pack('!H', checksum(head)) + head[12:]
    return head + payload


def icmp(kind, ident, seq, data):
    m = struct.pack('!BBHHH', kind, 0, 0, ident, seq) + data
    return m[:2] + struct.pack('!H', checksum(m)) + m[4:]


def udp(src, dst, sport, dport, data):
    m = struct.pack('!HHHH', sport, dport, 8 + len(data), 0) + data
    pseudo = socket.inet_aton(src) + socket.inet_aton(dst) + struct.pack('!BBH', 0, 17, len(m))
    c = checksum(pseudo + m) or 0xffff
    return m[:6] + struct.pack('!H', c) + m[8:]


def dns_answer(q, address):
    # the question as it came, one A record: the name by its pointer
    ident, flags = struct.unpack('!HH', q[:4])
    end = 12
    while q[end]:
        end += 1 + q[end]
    question = q[12:end + 5]
    head = struct.pack('!HHHHHH', ident, 0x8180 | (flags & 0x0100), 1, 1, 0, 0)
    answer = struct.pack('!HHHIH', 0xc00c, 1, 1, 60, 4) + socket.inet_aton(address)
    return head + question + answer

# ---------------------------------------------------------------- the peer


def log(m):
    print('wg-peer: ' + m, flush=True)


class Keys:
    def __init__(self, chain, initiator, local, remote):
        a, b = kdf(2, chain, b'')
        self.send, self.recv = (a, b) if initiator else (b, a)
        self.local, self.remote, self.counter = local, remote, 0
        self.seen = set()


class Peer:
    ME, THEM = '10.77.0.1', '10.77.0.2'

    def __init__(self, port, priv, their_pub, cookie):
        self.priv, self.pub, self.their = priv, public(priv), their_pub
        self.ss = x25519(priv, their_pub)
        self.mac1_mine = h(b'mac1----', self.pub)
        self.mac1_theirs = h(b'mac1----', their_pub)
        self.cookie_key_mine = h(b'cookie--', self.pub)
        self.want_cookie = cookie
        self.cookie_secret = os.urandom(32)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(('0.0.0.0', port))
        self.sock.settimeout(0.2)
        self.endpoint = None
        self.keys = []             # the newest first
        self.pending = None        # our initiation: (local, chain, hash, eph)
        self.last_ts = b''
        self.pinged = 0            # MyNOS's pings answered
        self.phase = 0
        self.phase_at = None
        self.handshakes = 0

    def send(self, data):
        if self.endpoint:
            self.sock.sendto(data, self.endpoint)

    # the responder (MyNOS initiated)
    def initiation(self, m, addr):
        if mac(self.mac1_mine, m[:116]) != m[116:132]:
            log('initiation: bad mac1')
            return
        cookie = mac(self.cookie_secret, addr[0].encode() + struct.pack('!H', addr[1]))
        if self.want_cookie:
            if m[132:148] == b'\x00' * 16:
                nonce = os.urandom(24)
                reply = (struct.pack('<II', 3, struct.unpack('<I', m[4:8])[0]) + nonce +
                         xseal(self.cookie_key_mine, nonce, cookie, m[116:132]))
                self.sock.sendto(reply, addr)
                log('cookie reply sent')
                return
            if mac(cookie, m[:132]) != m[132:148]:
                log('initiation: bad mac2')
                return
            log('initiation with the cookie (mac2 ok)')
            self.want_cookie = False
        sender = m[4:8]
        c, hh = C0, h(H0, self.pub)
        e = m[8:40]
        c = kdf(1, c, e)[0]
        hh = h(hh, e)
        c, k = kdf(2, c, x25519(self.priv, e))
        s = open_(k, counter_nonce(0), m[40:88], hh)
        if s != self.their:
            log('initiation: not our peer')
            return
        hh = h(hh, m[40:88])
        c, k = kdf(2, c, self.ss)
        ts = open_(k, counter_nonce(0), m[88:116], hh)
        if ts is None or ts <= self.last_ts:
            log('initiation: bad or old timestamp')
            return
        self.last_ts = ts
        hh = h(hh, m[88:116])
        # the response
        eph = genkey()
        epub = public(eph)
        local = os.urandom(4)
        c = kdf(1, c, epub)[0]
        hh = h(hh, epub)
        c = kdf(1, c, x25519(eph, e))[0]
        c = kdf(1, c, x25519(eph, self.their))[0]
        c, t, k = kdf(3, c, b'\x00' * 32)
        hh = h(hh, t)
        empty = seal(k, counter_nonce(0), b'', hh)
        r = struct.pack('<I', 2) + local + sender + epub + empty
        r += mac(self.mac1_theirs, r)
        r += b'\x00' * 16
        self.endpoint = addr
        self.sock.sendto(r, addr)
        self.keys.insert(0, Keys(c, False, local, sender))
        self.handshakes += 1
        log('handshake %d: MyNOS initiated, responded' % self.handshakes)

    # the initiator (ours)
    def initiate(self):
        eph = genkey()
        epub = public(eph)
        local = os.urandom(4)
        c, hh = C0, h(H0, self.their)
        c = kdf(1, c, epub)[0]
        hh = h(hh, epub)
        c, k = kdf(2, c, x25519(eph, self.their))
        st = seal(k, counter_nonce(0), self.pub, hh)
        hh = h(hh, st)
        c, k = kdf(2, c, self.ss)
        ts = seal(k, counter_nonce(0), tai64n(), hh)
        hh = h(hh, ts)
        m = struct.pack('<I', 1) + local + epub + st + ts
        m += mac(self.mac1_theirs, m)
        m += b'\x00' * 16
        self.pending = (local, c, hh, eph)
        self.send(m)
        log('initiation sent')

    def response(self, m):
        if self.pending is None or m[8:12] != self.pending[0]:
            return
        if mac(self.mac1_mine, m[:60]) != m[60:76]:
            log('response: bad mac1')
            return
        local, c, hh, eph = self.pending
        e = m[12:44]
        c = kdf(1, c, e)[0]
        hh = h(hh, e)
        c = kdf(1, c, x25519(eph, e))[0]
        c = kdf(1, c, x25519(self.priv, e))[0]
        c, t, k = kdf(3, c, b'\x00' * 32)
        hh = h(hh, t)
        if open_(k, counter_nonce(0), m[44:60], hh) is None:
            log('response: bad empty')
            return
        self.pending = None
        self.keys.insert(0, Keys(c, True, local, m[4:8]))
        self.handshakes += 1
        log('handshake %d: we initiated, MyNOS responded' % self.handshakes)
        self.ping(2)

    def data(self, m, addr):
        for k in self.keys:
            if k.local == m[4:8]:
                break
        else:
            return
        n = struct.unpack('<Q', m[8:16])[0]
        plain = open_(k.recv, counter_nonce(n), m[16:], b'')
        if plain is None or n in k.seen:
            log('data: refused')
            return
        k.seen.add(n)
        self.endpoint = addr
        if k is not self.keys[0]:
            pass
        if not plain:
            return                 # a keepalive
        self.ip(plain[:struct.unpack('!H', plain[2:4])[0]])

    def transmit(self, packet):
        k = self.keys[0]
        padded = packet + b'\x00' * (-len(packet) % 16)
        m = struct.pack('<I', 4) + k.remote + struct.pack('<Q', k.counter)
        m += seal(k.send, counter_nonce(k.counter), padded, b'')
        k.counter += 1
        self.send(m)

    def ping(self, seq):
        self.transmit(ip_packet(self.ME, self.THEM, 1, icmp(8, 0x77, seq, b'wg-peer ping')))
        log('ping %d sent to %s' % (seq, self.THEM))

    def ip(self, p):
        proto = p[9]
        src, dst = socket.inet_ntoa(p[12:16]), socket.inet_ntoa(p[16:20])
        body = p[(p[0] & 15) * 4:]
        if dst != self.ME:
            return
        if proto == 1 and body[0] == 8:
            ident, seq = struct.unpack('!HH', body[4:8])
            self.transmit(ip_packet(self.ME, src, 1, icmp(0, ident, seq, body[8:])))
            self.pinged += 1
            log('echo request from %s answered' % src)
            if self.phase == 0:
                self.phase, self.phase_at = 1, time.time() + 4
        elif proto == 1 and body[0] == 0:
            log('echo reply %d from %s' % (struct.unpack('!H', body[6:8])[0], src))
            if self.phase == 2:
                self.phase, self.phase_at = 3, time.time() + 1
        elif proto == 17:
            sport, dport = struct.unpack('!HH', body[:4])
            if dport == 53:
                self.transmit(ip_packet(self.ME, src, 17,
                                        udp(self.ME, src, 53, sport, dns_answer(body[8:], self.ME))))
                log('DNS question from %s answered' % src)

    def run(self):
        log('listening, public key %s' % base64.b64encode(self.pub).decode())
        while True:
            try:
                m, addr = self.sock.recvfrom(4096)
            except socket.timeout:
                m = None
            if m:
                kind = m[0]
                if kind == 1 and len(m) == 148:
                    self.initiation(m, addr)
                elif kind == 2 and len(m) == 92:
                    self.response(m)
                elif kind == 4 and len(m) >= 32:
                    self.data(m, addr)
            if self.phase_at and time.time() >= self.phase_at:
                self.phase_at = None
                if self.phase == 1:          # our ping, with MyNOS's keys
                    self.phase = 2
                    self.ping(1)
                elif self.phase == 3:        # our handshake, then a ping
                    self.phase = 4
                    self.initiate()


def main():
    if sys.argv[1:2] == ['genkey']:
        k = genkey()
        print(base64.b64encode(k).decode(), base64.b64encode(public(k)).decode())
    elif sys.argv[1:2] == ['run'] and len(sys.argv) >= 5:
        Peer(int(sys.argv[2]), base64.b64decode(sys.argv[3]), base64.b64decode(sys.argv[4]),
             '--cookie' in sys.argv[5:]).run()
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main()
