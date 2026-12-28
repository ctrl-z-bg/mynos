#!/usr/bin/env python3
"""gpt.py: a laptop's disk faked, and an installed one checked (tests/imager/install.sh,
mynos-85gq). Only files given to it; nothing but the standard library.

  gpt.py fake DISK MB          DISK made MB long: a GPT as the Acer TravelMate P253-M's
                               (an EFI system partition of 1 GB from 1 MB, a Linux partition
                               after it to the end, a backup GPT at the end); the ESP not
                               formatted (mformat does it: offset 1 MB), the Linux one with
                               an ext4 superblock's magic, junk at its start and end. Prints
                               its disk GUID and partitions' GUIDs, then the Linux one's
                               first and last sector
  gpt.py check DISK OLDGUID... the GPT the imager writes: protective MBR, both headers
                               valid (their CRCs, the backup in the last sector, each naming
                               the other), one EFI system partition from sector 2048 holding
                               a FAT32 volume of that size, none of OLDGUID (hex, as fake
                               printed) anywhere on the disk; prints 'ok ...' lines or
                               'FAIL ...', and the volume's serial
  gpt.py zero DISK FIRST LAST  whether sectors FIRST and LAST (and the MB after FIRST)
                               hold nothing of what fake put there (ext4's magic, junk)
"""
import mmap, os, struct, sys, uuid, zlib

ESP = uuid.UUID("C12A7328-F81F-11D2-BA4B-00A0C93EC93B").bytes_le
LINUX = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4").bytes_le
S = 512


def header(cur, other, first, last, guid, entries_at, ecrc):
    h = bytearray(92)
    struct.pack_into("<8sIII4xQQQQ16sQIII", h, 0, b"EFI PART", 0x10000, 92, 0, cur, other, first, last, guid,
                     entries_at, 128, 128, ecrc)
    struct.pack_into("<I", h, 16, zlib.crc32(bytes(h)) & 0xFFFFFFFF)
    return bytes(h) + bytes(S - 92)


def fake(path, mb):
    n = mb * 2048
    last = n - 1
    with open(path, "wb") as f:
        f.truncate(n * S)
    disk, p1, p2 = uuid.uuid4().bytes_le, uuid.uuid4().bytes_le, uuid.uuid4().bytes_le
    esp_first, esp_last = 2048, 2048 + 2097152 - 1
    lin_first, lin_last = esp_last + 1, last - 34
    ents = bytearray(128 * 128)
    struct.pack_into("<16s16sQQQ", ents, 0, ESP, p1, esp_first, esp_last, 0)
    ents[56:56 + 40] = "EFI System Partition".encode("utf-16-le")
    struct.pack_into("<16s16sQQQ", ents, 128, LINUX, p2, lin_first, lin_last, 0)
    ents[128 + 56:128 + 56 + 10] = "linux".encode("utf-16-le")
    ecrc = zlib.crc32(bytes(ents)) & 0xFFFFFFFF
    mbr = bytearray(S)
    mbr[446:462] = struct.pack("<B3sB3sII", 0, b"\x00\x02\x00", 0xEE, b"\xff\xff\xff", 1, min(n - 1, 0xFFFFFFFF))
    mbr[510:512] = b"\x55\xaa"
    with open(path, "r+b") as f:
        def at(lba, data):
            f.seek(lba * S); f.write(data)
        at(0, bytes(mbr))
        at(1, header(1, last, 34, last - 33, disk, 2, ecrc))
        at(2, bytes(ents))
        at(last - 32, bytes(ents))
        at(last, header(last, 1, 34, last - 33, disk, last - 32, ecrc))
        # the Linux partition: junk, an ext4 superblock's magic (0xEF53 at 1024 + 56), junk at its end
        junk = os.urandom(2048 * S)
        at(lin_first, junk)
        f.seek(lin_first * S + 1024 + 56); f.write(b"\x53\xef")
        at(lin_last - 2047, os.urandom(2047 * S) + b"LINUX-JUNK-AT-THE-END".ljust(S, b"#"))
    for g in (disk, p1, p2):
        print(g.hex())
    print(lin_first, lin_last)


def check(path, olds):
    fails = 0
    def say(what, good):
        nonlocal fails
        print(("ok    " if good else "FAIL  ") + what)
        fails += 0 if good else 1
    size = os.path.getsize(path)
    n = size // S
    last = n - 1
    with open(path, "rb") as f:
        m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        sec = lambda lba, k=1: m[lba * S:(lba + k) * S]
        mbr = sec(0)
        e = mbr[446:462]
        say("a protective MBR: one 0xEE partition from sector 1, no boot code",
            mbr[510:512] == b"\x55\xaa" and e[4] == 0xEE and struct.unpack_from("<I", e, 8)[0] == 1
            and mbr[462:510] == bytes(48) and mbr[:440] == bytes(440))
        def hdr(lba):
            h = sec(lba)
            if h[:8] != b"EFI PART": return None
            raw = bytearray(h[:92]); crc = struct.unpack_from("<I", raw, 16)[0]; struct.pack_into("<I", raw, 16, 0)
            f = struct.unpack_from("<8sIII4xQQQQ16sQIII", h, 0)
            return dict(crc_ok=(zlib.crc32(bytes(raw)) & 0xFFFFFFFF) == crc, cur=f[4], other=f[5], first=f[6],
                        last=f[7], guid=f[8], entries=f[9], count=f[10], esize=f[11], ecrc=f[12])
        p, b = hdr(1), hdr(last)
        say("the primary GPT header valid, naming the backup in the last sector",
            p is not None and p["crc_ok"] and p["cur"] == 1 and p["other"] == last and p["entries"] == 2)
        say("the backup GPT header in the last sector, valid, naming the primary",
            b is not None and b["crc_ok"] and b["cur"] == last and b["other"] == 1 and b["entries"] == last - 32)
        if p is None or b is None:
            return fails
        say("both headers alike (disk GUID, usable sectors 34 to the last but 33)",
            p["guid"] == b["guid"] and p["first"] == b["first"] == 34 and p["last"] == b["last"] == last - 33)
        pe, be = sec(2, 32), sec(last - 32, 32)
        say("their entries the same, their CRC the headers'",
            pe == be and (zlib.crc32(pe) & 0xFFFFFFFF) == p["ecrc"] == b["ecrc"] and p["count"] == 128 and p["esize"] == 128)
        used = [pe[i * 128:(i + 1) * 128] for i in range(128) if pe[i * 128:i * 128 + 16] != bytes(16)]
        ok1 = len(used) == 1 and used[0][:16] == ESP
        first, lastp = struct.unpack_from("<QQ", used[0], 32) if used else (0, 0)
        say("one partition, an EFI system partition, from sector 2048 (%d MB)" % ((lastp - first + 1) // 2048 if used else 0),
            ok1 and first == 2048 and lastp <= last - 33)
        bs = sec(first)
        total = struct.unpack_from("<I", bs, 32)[0]
        fatsz = struct.unpack_from("<I", bs, 36)[0]
        spc, res, nf = bs[13], struct.unpack_from("<H", bs, 14)[0], bs[16]
        clusters = (total - res - nf * fatsz) // spc if spc else 0
        say("its FAT32 volume fills it (%d clusters of %d KB; hidden sectors 2048)" % (clusters, spc // 2),
            bs[510:512] == b"\x55\xaa" and struct.unpack_from("<H", bs, 11)[0] == 512 and struct.unpack_from("<H", bs, 22)[0] == 0
            and total == lastp - first + 1 and struct.unpack_from("<I", bs, 28)[0] == 2048 and clusters >= 65525
            and (clusters + 2) * 4 <= fatsz * S and bs[82:90] == b"FAT32   ")
        bk = struct.unpack_from("<H", bs, 50)[0]
        say("its backup boot sector the same", 0 < bk < res and sec(first + bk) == bs)
        guids = {used[0][16:32].hex(), p["guid"].hex()} if used else set()
        olds_b = [bytes.fromhex(g) for g in olds]
        say("new GUIDs (not the old disk's)", not (guids & set(olds)))
        found = [g.hex() for g in olds_b if m.find(g) >= 0]
        say("none of the old GUIDs anywhere on the disk", not found)
        print("serial %02x%02x-%02x%02x" % (bs[70], bs[69], bs[68], bs[67]))
    return fails


def zero(path, first, last):
    with open(path, "rb") as f:
        f.seek(first * S); a = f.read(2048 * S)
        f.seek(last * S); b = f.read(S)
    good = b"\x53\xef" != a[1080:1082] and b"LINUX-JUNK" not in b and a.count(0) == len(a)
    print(("ok    " if good else "FAIL  ") + "the old Linux partition's first MB (its ext4 magic) and last sector: zeros")
    return 0 if good else 1


if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["fake"]: fake(a[1], int(a[2]))
    elif a[:1] == ["check"]: sys.exit(1 if check(a[1], a[2:]) else 0)
    elif a[:1] == ["zero"]: sys.exit(zero(a[1], int(a[2]), int(a[3])))
    else: sys.exit(__doc__)
