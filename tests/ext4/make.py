#!/usr/bin/env python3
"""make.py KIND IMAGE LINUX: a disk with an ext4 volume, filled by Linux itself
in a virtual machine (by hand: the disks made are kept, KIND.img.xz), and on the
standard output what ext4fs has to find there: what Linux said that it has.
LINUX: a folder with vmlinuz, busybox (static) and the modules virtio_blk...,
ext4, jbd2, mbcache, crc16, libcrc32c as .ko. KIND:
  plain   the whole disk, as mke2fs makes them today, unmounted
  small   an MBR's partition, blocks of 1 KB, small files in their inodes
  odd     blocks of 2 KB, small groups, their table in pieces (meta_bg)
  old     an ext3 of 1 KB, pulled out: no extents
  cut     a GPT's partition beside an EFI one, pulled out
  data    blocks of 1 KB, files' data in the journal too, pulled out"""
import hashlib, os, struct, subprocess, sys, tempfile, uuid, zlib

kind, image, linux = sys.argv[1:4]
MB = 1048576
size, at, options, mount = {
    "plain": (40, 0, ["-t", "ext4", "-b", "4096"], ""), "small": (40, 1, ["-t", "ext4", "-b", "1024", "-I", "256", "-O", "inline_data"], ""),
    "odd": (40, 0, ["-t", "ext4", "-b", "2048", "-g", "1024", "-O", "meta_bg,^resize_inode,^flex_bg,^sparse_super"], ""),
    "old": (40, 0, ["-t", "ext3", "-b", "1024"], ""), "cut": (40, 2, ["-t", "ext4", "-b", "4096"], ""),
    "data": (40, 0, ["-t", "ext4", "-b", "1024"], ",data=journal")}[kind]
block = int(options[options.index("-b") + 1])
pulled = kind in ("old", "cut", "data")

script = r"""#!/bin/busybox sh
/bin/busybox --install -s /bin; export PATH=/bin
mount -t proc p /proc; mount -t devtmpfs d /dev
for m in virtio virtio_ring virtio_pci_modern_dev virtio_pci_legacy_dev virtio_pci virtio_blk crc16 crc32c_generic crc32c-intel libcrc32c mbcache jbd2 ext4; do [ -f /$m.ko ] && insmod /$m.ko; done
sleep 0.3
mount -t FS -o noatimeMOUNT /dev/vda /mnt || echo NOT MOUNTED; cd /mnt; rmdir lost+found
mkdir -p a/b/c/d "Été 日本"; echo hello > a/b/c/d/deep.txt; echo ciao > "Été 日本/🐧 penguin.txt"; : > empty
for n in 1 59 60 61 100 150 511 1023 1024 1025 4095 4096 4097 65536 200001; do yes len$n | head -c $n > "long $n"; done
mkdir many few; i=0; while [ $i -lt 1200 ]; do echo $i > "many/a file with a longish name, number $i.txt"; i=$((i+1)); done
i=0; while [ $i -lt 1200 ]; do rm "many/a file with a longish name, number $i.txt"; i=$((i+3)); done
for i in 1 2 3; do echo $i > few/$i; done
i=0; while [ $i -lt 40 ]; do yes $i | head -c 9000 >> "turn 1"; yes x$i | head -c 7000 >> "turn 2"; i=$((i+1)); done
i=0; while [ $i -lt 500 ]; do echo "piece $i" | dd of=pieces bs=BLOCK seek=$((i*2)) conv=notrunc 2>/dev/null; i=$((i+1)); done
echo "far away" | dd of=far bs=1024 seek=71000 conv=notrunc 2>/dev/null; truncate -s 75000000 far
fallocate -l 300000 reserved; yes begins | head -c 5000 | dd of=reserved conv=notrunc 2>/dev/null
truncate -s 500000 longer; echo start | dd of=longer conv=notrunc 2>/dev/null
echo capital > Case; echo small > case; ln "long 100" a/hard
ln -s a/b/c/d/deep.txt link; ln -s "nowhere/è" a/broken; ln -s a/../a/../a/../a/../a/../a/../a/../a/../a/../a/../a/../a/../a/b/c/d/deep.txt "long link"; ln -s a/b dirlink
mkfifo pipe; mknod null c 1 3; chmod 640 few/1; chown 1000:70000 few/2
touch -d '2001-09-09 01:46:40' empty; touch -d '2100-01-01 00:00:00' "Été 日本"
if [ PULLED = 1 ]; then
  # pulled out: each sync a transaction that is in the journal alone
  mkdir old; i=0; while [ $i -lt 600 ]; do : > "old/a name that goes, and its folder $i"; i=$((i+1)); done; sync
  echo more >> "turn 1"; mv few/3 a/moved; mkdir new; echo new > new/er; sync
  rm -r old; rm pieces; sync
  # (its blocks are others' now: what the journal said of them is taken back)
  i=0; while yes "after $i" | head -c 1000000 > "new/fill $i" && [ $i -lt 40 ]; do i=$((i+1)); done; rm "new/fill $i"; rm "new/fill 1"; sync
  # (blocks that begin as the journal's own do)
  i=0; while [ $i -lt 20 ]; do printf '\300\073\071\230\000\000\000\002'; head -c $((BLOCK - 8)) /dev/zero; i=$((i+1)); done > magic; sync
  yes again | head -c 3000 > "turn 2"; sync
fi
sum() { md5sum | cut -d' ' -f1; }
find . -mindepth 1 | while read -r f; do p=${f#./}
  if [ -L "$f" ]; then echo "model: L $p $(readlink "$f")"; elif [ -d "$f" ]; then echo "model: D $p"
  elif [ -f "$f" ]; then s=$(stat -c %s "$f")
    if [ $s -gt 12000000 ]; then echo "model: B $p $s $( (tail -c 1000 "$f"; dd if="$f" bs=1 skip=$((s/2)) count=1000 2>/dev/null) | sum)"
    else echo "model: F $p $s $(sum < "$f")"; fi
  else echo "model: N $p"; fi; done
cd /; [ PULLED = 1 ] || umount /mnt
dmesg | grep -i 'ext4.*error\|jbd2.*error'; echo LINUX DONE; poweroff -f
""".replace("FS", "ext3" if kind == "old" else "ext4").replace("MOUNT", mount, 1).replace("PULLED", "1" if pulled else "0").replace("BLOCK", str(block))
script = script.replace("NOT " + mount + "ED", "NOT MOUNTED")

def cpio(files):
    out = b""
    for i, (name, mode, data) in enumerate(files + [("TRAILER!!!", 0, b"")]):
        n = name.encode() + b"\0"
        h = b"070701" + b"".join(b"%08X" % v for v in (i + 1, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(n), 0)) + n
        out += h + b"\0" * (-len(h) % 4) + data + b"\0" * (-len(data) % 4)
    return out

part = image + ".part"
with open(part, "wb") as f: f.truncate(size * MB)
subprocess.run(["mke2fs", "-q", "-F", "-L", "Viaggi", *options, part], check=True)
have = [(f, 0o100644, open(os.path.join(linux, f), "rb").read()) for f in os.listdir(linux) if f.endswith(".ko")]
with tempfile.NamedTemporaryFile() as ird:
    ird.write(cpio([(d, 0o040755, b"") for d in ("bin", "dev", "proc", "mnt")] + [("bin/busybox", 0o100755, open(linux + "/busybox", "rb").read()), ("init", 0o100755, script.encode())] + have)); ird.flush()
    said = subprocess.run(["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-m", "400", "-display", "none", "-serial", "stdio", "-no-reboot", "-kernel", linux + "/vmlinuz",
                           "-initrd", ird.name, "-append", "console=ttyS0 quiet", "-drive", "file=%s,format=raw,if=virtio" % part], stdin=subprocess.DEVNULL, capture_output=True, timeout=100).stdout.replace(b"\r", b"")
if b"LINUX DONE" not in said or b"NOT MOUNTED" in said: sys.exit(said.decode(errors="replace")[-2000:])
print("\n".join(l for l in said.decode(errors="replace").split("\n") if not l.startswith("model"))[-1500:], file=sys.stderr)
model = {}
for l in said.split(b"\n"):
    if l.startswith(b"model: "):
        l = l[7:]; k = l[:1]
        if k == b"L": model[l] = l
        else: model[l[2:] if k in b"DN" else l[2:].rsplit(b" ", 2)[0]] = l
# (the files of a folder of more than 100 names are one line, as ops.ml says them)
for d in [p for p, l in model.items() if l[:1] == b"D"]:
    inside = [p for p in model if os.path.dirname(p) == d]
    if len(inside) > 100:
        lot = sorted(model.pop(p) for p in inside if model[p][:1] == b"F")
        model[d + b"/"] = b"M %s %d %s" % (d, len(lot), hashlib.md5(b"\n".join(lot)).hexdigest().encode())
sys.stdout.buffer.write(b"".join(b"model: " + l + b"\n" for l in sorted(model.values())))

volume = open(part, "rb").read(); os.unlink(part)
esp = 4096 if at == 2 else 0                        # (sectors of the EFI partition before it)
first, total = 2048 + esp, 2048 + esp + len(volume) // 512 + 2048
with open(image, "wb") as f:
    if at:
        f.truncate(total * 512)
        f.seek(446); f.write(struct.pack("<B3sB3sII", 0, b"\0\2\0", 0xEE if at == 2 else 0x83, b"\xff\xff\xff", *((1, total - 1) if at == 2 else (first, len(volume) // 512)))); f.seek(510); f.write(b"\x55\xaa")
        if at == 2:
            entry = lambda t, n, a, b: uuid.UUID(t).bytes_le + uuid.UUID(int=n).bytes_le + struct.pack("<QQQ", a, b, 0) + b"\0" * 72
            table = (entry("c12a7328-f81f-11d2-ba4b-00a0c93ec93b", 4, 2048, 2047 + esp) + entry("0fc63daf-8483-4772-8e79-3d69d8477de4", 5, first, first + len(volume) // 512 - 1)).ljust(128 * 128, b"\0")
            head = lambda c: struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, c, 0, 1, total - 1, 34, total - 34, uuid.UUID(int=6).bytes_le, 2, 128, 128, zlib.crc32(table))
            f.seek(512); f.write(head(zlib.crc32(head(0)))); f.seek(1024); f.write(table)
            fat = image + ".fat"
            with open(fat, "wb") as g: g.truncate(esp * 512)
            subprocess.run(["mkfs.fat", "-n", "EFI", fat], check=True, stdout=subprocess.DEVNULL)
            f.seek(2048 * 512); f.write(open(fat, "rb").read()); os.unlink(fat)
        f.seek(first * 512)
    f.write(volume)
