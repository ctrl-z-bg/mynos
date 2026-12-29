#!/usr/bin/env python3
"""imager.py: the MyNOS Imager's engine (mynos-36y6.1), run by
tools/mynos-imager.sh: a card or a stick of MyNOS, ready, from a profile.

  tools/mynos-imager.sh [-n] [--with-secrets] [--yes] [--release TAG] PROFILE OUT

  PROFILE  what the card holds (doc/guides/imager.md): the machine, its
           name, network, keys, packages, services. No secret is in it:
           a secret is named by the host file that holds it, read when
           the card is written
  OUT      /dev/sdX   a card or a stick (removable, USB or SD), written
                      whole (pkexec dd), then read back and compared
           FILE.img   an image, for dd later; without the profile's
                      secrets unless --with-secrets (never share it then)
           FOLDER     a Raspberry Pi's card made so before, its partition
                      mounted: brought up to date, its data kept; a PC's
                      stick mounted: its settings and packages, its
                      system as it is
  --release TAG  the card from a release's base image (TAG, or latest),
           downloaded and checked, in place of this tree's build: for a
           machine without a MyNOS build (tools/make-release.sh makes them)
  -n       the checks and the plan only: nothing built, nothing written
  --yes    no question before a device is written (it is named all the same)

The machines are data (tools/imager/machines). The card is made by the
machine's script (tools/make-sd-raspi.sh, tools/make-usb-pc.sh) from this
tree's build, then the profile's files go onto it. The packages come from
the published index (or the profile's packages-from), checked against
their BLAKE2b sums, and are put on the card as a repository of its own
(/usr/local/pkg/firstboot): at the first boot MyNOS's pkg installs them,
as pkg install does from the web, without the network."""
import hashlib, json, os, re, shutil, stat, subprocess, sys, tempfile, urllib.request
from typing import NoReturn

ROOT = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
PUBLISHED = "https://raw.githubusercontent.com/ctrl-z-bg/mynos-packages/main/"
# (MYNOS_IMAGER_RELEASES: another place answering as GitHub's API does: the tests')
RELEASES = os.environ.get("MYNOS_IMAGER_RELEASES", "https://api.github.com/repos/ctrl-z-bg/mynos/releases/")
CACHE = os.path.join(ROOT, "build", "imager-cache")

def die(s) -> NoReturn: sys.stderr.write("mynos-imager: %s\n" % s); sys.exit(1)
def say(s): print("mynos-imager: " + s, flush=True)

# {1 The machines}

def machines():
    table = {}
    for line in open(os.path.join(ROOT, "tools", "imager", "machines")):
        if not line.strip() or line.lstrip().startswith("#"): continue
        w = line.split()
        if len(w) < 8: die("tools/imager/machines: a line of fewer than 8 fields: " + line.strip())
        table[w[0]] = dict(name=w[0], kind=w[1], arches=w[2].split(","), ram=int(w[3]),
                           ethernet=w[4], wifi=w[5], size=int(w[6]), description=" ".join(w[7:]))
    return table

# {1 The profile}

# a MyNOS path on the disk's FAT partition (mynos-ewyy.2: etc, home, var, local)
def on_disk(path):
    for top, there in (("/etc/", "etc/"), ("/home/", "home/"), ("/var/", "var/"), ("/usr/local/", "local/")):
        if path.startswith(top) and ".." not in path.split("/"): return there + path[len(top):]
    die("%s: not a place on MyNOS's disk (/etc, /home, /var, /usr/local)" % path)

class Profile:
    def __init__(self, path):
        self.path, self.dir = path, os.path.dirname(os.path.abspath(path))
        self.machine = self.name = self.keymap = None
        self.wifi_ssid = self.wifi_pass = self.wifi_env = None
        self.llm = self.telegram = self.ssh_host_key = None
        self.ssh_keys, self.ntp, self.hosts, self.packages, self.services = [], [], [], [], []
        self.files, self.secrets = [], []
        self.packages_from = PUBLISHED
        self.size = self.verbose = None
        self.filesystem, self.ocaml_native = "fat", False
        try: lines = open(path).read().splitlines()
        except OSError as e: die("%s: %s" % (path, e.strerror))
        for n, line in enumerate(lines, 1):
            line = line.strip()
            if not line or line.startswith("#"): continue
            key, _, rest = line.partition(" ")
            rest = rest.strip()
            words = rest.split()
            def bad(why): die("%s:%d: %s: %s" % (path, n, key, why))
            def one():
                if len(words) != 1: bad("one word wanted")
                return words[0]
            def yes_no():
                w = one()
                if w not in ("yes", "no"): bad("yes or no")
                return w == "yes"
            if key == "machine": self.machine = one()
            elif key == "name":
                self.name = one()
                if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]{0,62}", self.name): bad("letters, digits and -")
            elif key == "keymap":
                self.keymap = one()
                if self.keymap not in ("us", "it"): bad("us or it")
            elif key == "wifi-ssid":
                if not rest: bad("the network's name")
                self.wifi_ssid = rest
            elif key == "wifi-passphrase": self.wifi_pass = self.file(one(), bad)
            elif key == "wifi-env": self.wifi_env = self.file(one(), bad)
            elif key == "llm": self.llm = self.file(one(), bad)
            elif key == "telegram": self.telegram = self.file(one(), bad)
            elif key == "ssh-key": self.ssh_keys.append(self.file(one(), bad))
            elif key == "ssh-host-key":
                self.ssh_host_key = self.file(one(), bad)
                if not os.path.isfile(self.ssh_host_key + ".pub"): bad("no %s.pub beside it" % self.ssh_host_key)
            elif key == "ntp": self.ntp.append(one())
            elif key == "host":
                if len(words) < 2 or not re.fullmatch(r"\d+\.\d+\.\d+\.\d+", words[0]): bad("ADDRESS NAME...")
                self.hosts.append(" ".join(words))
            elif key == "package":
                if not words: bad("a package's name")
                self.packages += [w for w in words if w not in self.packages]
            elif key == "packages-from":
                w = one()
                self.packages_from = w if re.match(r"https?://", w) else self.file(w, bad, folder=True)
            elif key == "service":
                if len(words) != 2 or words[0] not in ("on", "off"): bad("on NAME, or off NAME")
                self.services.append(" ".join(words))
            elif key in ("file", "secret"):
                if len(words) != 2: bad("FILE PATH (a host file, where it goes in MyNOS)")
                src, dest = self.file(words[0], bad), words[1]
                inside_secrets = dest.startswith("/etc/secrets/")
                if key == "file" and inside_secrets: bad("in /etc/secrets: a secret, not a file")
                if key == "secret" and not inside_secrets: bad("a secret goes in /etc/secrets")
                on_disk(dest)
                (self.secrets if key == "secret" else self.files).append((src, dest))
            elif key == "size":
                if not re.fullmatch(r"\d+", one()) or int(words[0]) < 256: bad("megabytes, 256 at least")
                self.size = int(words[0])
            elif key == "filesystem":
                self.filesystem = one()
                if self.filesystem not in ("fat", "ext2"): bad("fat or ext2")
            elif key == "verbose": self.verbose = yes_no()
            elif key == "ocaml-native": self.ocaml_native = yes_no()
            elif key == "keep": bad("MyNOS's imager only (imager --from self: a file of that MyNOS kept on the copy)")
            else: die("%s:%d: %s: not a word of a profile (doc/guides/imager.md)" % (path, n, key))
        if not self.machine: die("%s: no machine" % path)
        if self.wifi_env and (self.wifi_ssid or self.wifi_pass):
            die("%s: wifi-env, or wifi-ssid and wifi-passphrase: not both" % path)
        if self.wifi_pass and not self.wifi_ssid: die("%s: wifi-passphrase without wifi-ssid" % path)

    # a host file the profile names: ~ and paths from the profile's folder
    def file(self, name, bad, folder=False):
        p = os.path.join(self.dir, os.path.expanduser(name))
        if not (os.path.isdir(p) if folder else os.path.isfile(p)):
            bad("no %s %s" % ("folder" if folder else "file", p))
        return os.path.abspath(p)

    def wifi(self): return bool(self.wifi_env or self.wifi_ssid)

# {1 Packages}

def fetch(url):
    if not re.match(r"https?://", url):
        with open(url, "rb") as f: return f.read()
    req = urllib.request.Request(url, headers={"User-Agent": "mynos-imager"})
    with urllib.request.urlopen(req, timeout=120) as r: return r.read()

# the system's native generation: pkg/pkgdb.ml's (tools/pkg-generation.sh's way)
def generation():
    m = re.search(r'^let generation = "([0-9][0-9.]*)"$', open(os.path.join(ROOT, "pkg", "pkgdb.ml")).read(), re.M)
    return m[1] if m else die("no generation in pkg/pkgdb.ml")

def repository_file(base, name):
    return base.rstrip("/") + "/" + name if re.match(r"https?://", base) else os.path.join(base, name)

def read_index(base):
    gen = generation()
    for name in ("index-%s.json" % gen, "index.json"):
        try: return json.loads(fetch(repository_file(base, name))), gen
        except (OSError, ValueError): continue
    die("no index at %s (index-%s.json, index.json)" % (base, gen))

# The archives the card needs, for each asked package and those it needs:
# every entry pkg on the card may choose (a bytecode one, a native one for
# each of the machine's processors), as (entry rewritten for the card's
# repository, archive URL, size, hash, file on the card)
def resolve(index, names, machine, notes):
    by_name = {}
    for e in index["packages"]: by_name.setdefault(e["name"], []).append(e)
    chosen, archives, seen = [], [], set()
    def go(n, need):
        if n in seen: return
        seen.add(n)
        es = by_name.get(n)
        if not es: die("%s: no such package in the index%s" % (n, need))
        usable, deps = [], []
        for e in es:
            if e.get("kind") == "native":
                arcs = {a: x for a, x in e.get("archives", {}).items() if a in machine["arches"]}
                if not arcs: continue
                missing = [a for a in machine["arches"] if a not in arcs]
                bytecode_too = any(x.get("kind", "bytecode") == "bytecode" for x in es)
                if missing and not bytecode_too:
                    notes.append("%s: native, none for %s: there it is not installed" % (n, ", ".join(missing)))
                card = dict(e, archives={})
                for a, x in arcs.items():
                    f = "native/" + os.path.basename(x["url"])
                    card["archives"][a] = dict(x, url=f)
                    archives.append((x["url"], x["size"], x["blake2b-256"], f))
                usable.append(card)
            else:
                ws = e.get("word_size")
                if ws and ws > 32 and not e.get("variants") and "i386" in machine["arches"]:
                    notes.append("%s: bytecode for 64 bits: not on an i386" % n)
                if ws and ws > 32 and not e.get("variants") and machine["arches"] == ["i386"]: continue
                a = e["archive"]
                f = "packages/" + os.path.basename(a)
                url = a if re.match(r"https?://", a) else repository_file(index["_base"], a)
                archives.append((url, e["size"], e["blake2b-256"], f))
                usable.append(dict(e, archive=f))
            deps += [d for d in e.get("depends", []) if d not in deps]
        if not usable: die("%s: none of its archives is for %s (%s)" % (n, machine["name"], ", ".join(machine["arches"])))
        chosen.extend(usable)
        for d in deps: go(d, " (%s needs it)" % n)
    for n in names: go(n, "")
    return chosen, archives

def blake(data): return hashlib.blake2b(data, digest_size=32).hexdigest()

def download(archives, into):
    os.makedirs(CACHE, exist_ok=True)
    total = 0
    for url, size, h, f in archives:
        cached = os.path.join(CACHE, h + "-" + os.path.basename(f))
        if not (os.path.isfile(cached) and os.path.getsize(cached) == size):
            say("downloading %s (%d KB)" % (os.path.basename(f), (size + 1023) // 1024))
            data = fetch(url)
            if len(data) != size: die("%s: %d bytes, the index says %d" % (url, len(data), size))
            if blake(data) != h: die("%s: its BLAKE2b sum is not the index's" % url)
            with open(cached + ".part", "wb") as o: o.write(data)
            os.rename(cached + ".part", cached)
        else:
            with open(cached, "rb") as i:
                if blake(i.read()) != h: os.remove(cached); die("%s: the cached copy is damaged: removed, run again" % f)
        dest = os.path.join(into, f)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copyfile(cached, dest)
        total += size
    return total

# {1 The card's files}

def stage_settings(p, m, stage, with_secrets, left_out):
    def put(path, text, secret=False):
        if secret and not with_secrets: left_out.append(path); return
        d = os.path.join(stage, on_disk(path))
        os.makedirs(os.path.dirname(d), exist_ok=True)
        with open(d, "w" if isinstance(text, str) else "wb") as f: f.write(text)
    def copy(src, path, secret=False):
        with open(src, "rb") as f: put(path, f.read(), secret)
    if p.name: put("/etc/ipc/name", p.name + "\n")
    if p.keymap: put("/etc/keymap", p.keymap + "\n")
    if p.ntp: put("/etc/ntp", "".join(s + "\n" for s in p.ntp))
    if p.hosts: put("/etc/hosts", "".join(h + "\n" for h in p.hosts))
    if p.services: put("/etc/services", "".join(s + "\n" for s in p.services))
    for src, dest in p.files: copy(src, dest)
    if p.ssh_keys:
        put("/etc/secrets/ssh/authorized_keys", b"".join(open(k, "rb").read().rstrip(b"\n") + b"\n" for k in p.ssh_keys))
    if p.ssh_host_key:
        copy(p.ssh_host_key, "/etc/secrets/ssh/ssh_host_ed25519_key", secret=True)
        copy(p.ssh_host_key + ".pub", "/etc/secrets/ssh/ssh_host_ed25519_key.pub")
    if p.wifi_env: copy(p.wifi_env, "/etc/secrets/wifi.env", secret=True)
    elif p.wifi_ssid:
        if p.wifi_pass:
            with open(p.wifi_pass) as f: lines = f.read().splitlines()
            pw = lines[0] if lines else ""
        elif with_secrets:
            import getpass
            pw = getpass.getpass("mynos-imager: the Wi-Fi's passphrase (not shown; empty: an open network): ")
        else: pw = None
        if pw is not None: put("/etc/secrets/wifi.env", "SSID=%s\nPASSPHRASE=%s\n" % (p.wifi_ssid, pw), secret=True)
        else: left_out.append("/etc/secrets/wifi.env")
    if p.llm: copy(p.llm, "/etc/secrets/llm.env", secret=True)
    if p.telegram: copy(p.telegram, "/etc/secrets/telegram.env", secret=True)
    for src, dest in p.secrets: copy(src, dest, secret=True)

# {1 Making it}

def run(cmd, env=None, **kw):
    r = subprocess.run(cmd, cwd=ROOT, env=dict(os.environ, **(env or {})), **kw)
    if r.returncode: die("%s: failed (%d)" % (" ".join(cmd[:2]), r.returncode))
    return r

def mt(*args, **kw): return run([os.path.join(ROOT, "tools", "mtools.sh")] + list(args), stdin=subprocess.DEVNULL, **kw)

def free_bytes(img):
    out = mt("mdir", "-i", img + "@@1M", "::/", capture_output=True, text=True).stdout
    m = re.search(r"([\d ]+) bytes free", out)
    return int(m[1].replace(" ", "")) if m else None

def base_image(p, m, img):
    size = p.size or m["size"]
    rel = os.path.relpath(img, ROOT)
    if m["kind"] == "raspi":
        tree = os.path.join(ROOT, "build", "aarch64", "tree")
        if not os.path.isfile(os.path.join(tree, "build", "aarch64", "kernel8.img")):
            die("no build for the Raspberry Pis here: tools/build-aarch64.sh first, or --release latest")
        # (EXT2: the profile's files go on FAT first, ext2 made of it at the end)
        # (PKGS: the imager on the card, as on every card: mynos-36y6.2)
        env = {"SIZE_MB": str(size), "TOOLCHAIN": "1" if p.ocaml_native else "0", "EXT2": "", "PKGS": "?imager"}
        if p.verbose: env["VERBOSE"] = "1"
        run(["tools/make-sd-raspi.sh", rel], env=env)
    elif m["kind"] == "pc":
        if not os.path.isfile(os.path.join(ROOT, "build", "x86_64", "tree", "build", "x86_64", "kernel.elf")):
            die("no build for a PC here: tools/build-x86_64.sh first (and tools/build-all.sh for the i386's), or --release latest")
        run(["tools/make-usb-pc.sh", rel, str(size)], env={"EXT2": "", "ROUND": "0", "PKGS": "?imager"})
        if p.verbose:          # GRUB's second entry: the kernel's messages on the screen
            cfg = img + ".grub.cfg"
            mt("mcopy", "-n", "-i", img + "@@1M", "::/boot/grub/grub.cfg", cfg)
            text = open(cfg).read().replace("set default=0", "set default=1", 1)
            open(cfg, "w").write(text)
            mt("mcopy", "-o", "-i", img + "@@1M", cfg, "::/boot/grub/grub.cfg")
            os.remove(cfg)
    else: die("%s: a kind of machine this imager does not know: %s" % (m["name"], m["kind"]))
    return size

# a PC's stick made before, its partition mounted: the profile's files and
# packages onto it; its system (kernel, services, GRUB) as it is: a newer
# MyNOS needs the stick written whole
def pc_folder(p, out, stage, need):
    st = os.statvfs(out)
    free = st.f_bavail * st.f_frsize
    if need > free:
        die("the packages want about %d MB at the first boot, the stick has %d MB free" % (need >> 20, free >> 20))
    cfg = os.path.join(out, "boot", "grub", "grub.cfg")
    text = open(cfg).read()
    want = "set default=1" if p.verbose else "set default=0"
    new = re.sub(r"set default=[01]", want, text, count=1)
    if new != text:
        with open(cfg, "w") as f: f.write(new)
    shutil.copytree(stage, out, dirs_exist_ok=True, copy_function=shutil.copyfile)
    subprocess.run(["sync"])
    version = ""
    try: version = open(os.path.join(out, "VERSION")).read().strip()
    except OSError: pass
    say("%s: brought up to date (its system as it was%s); unmount it before taking the stick out" %
        (out, ": MyNOS " + version if version else ""))

# a release's base image (tools/make-release.sh: NAME-raspi.img.xz,
# NAME-pc.img.xz and their .sha256), found among the release's files,
# checked, kept in the cache (already there: checked again, not fetched)
def tree_version(m):
    a = "aarch64" if m["kind"] == "raspi" else "x86_64"
    try: return open(os.path.join(ROOT, "build", a, "tree", "VERSION")).read().strip()
    except OSError: return "not built"

def release_image(p, m, img, tag):
    import lzma
    kind = {"raspi": "raspi", "pc": "pc"}.get(m["kind"]) or die("%s: no release image for this kind of machine" % m["name"])
    try: rel = json.loads(fetch(RELEASES + ("latest" if tag == "latest" else "tags/" + tag)))
    except Exception as e: die("release %s: not found (%s)" % (tag, e))
    assets = {a["name"]: a["browser_download_url"] for a in rel.get("assets", [])}
    name = next((n for n in assets if n.endswith("-%s.img.xz" % kind)), None)
    if not name or name + ".sha256" not in assets:
        die("release %s: no %s image in it (made by tools/make-release.sh since 2026-12-28)" % (rel.get("tag_name", tag), kind))
    want = fetch(assets[name + ".sha256"]).decode().split()[0]
    os.makedirs(os.path.join(CACHE, "releases"), exist_ok=True)
    kept = os.path.join(CACHE, "releases", name)
    def sha(path):
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for b in iter(lambda: f.read(1 << 20), b""): h.update(b)
        return h.hexdigest()
    if not (os.path.isfile(kept) and sha(kept) == want):
        say("downloading %s (release %s)" % (name, rel.get("tag_name", tag)))
        req = urllib.request.Request(assets[name], headers={"User-Agent": "mynos-imager"})
        with urllib.request.urlopen(req, timeout=120) as r, open(kept + ".part", "wb") as f:
            shutil.copyfileobj(r, f, 1 << 20)
        if sha(kept + ".part") != want:
            os.remove(kept + ".part")
            die("%s: its SHA-256 is not the release's: not used" % name)
        os.replace(kept + ".part", kept)
    with lzma.open(kept) as src, open(img, "wb") as dst: shutil.copyfileobj(src, dst, 1 << 20)
    size = os.path.getsize(img) >> 20
    if p.size and p.size != size: say("note: size %d: the release's image is %d MB, as it is" % (p.size, size))
    if m["kind"] == "raspi" and not p.ocaml_native:
        mt("mdeltree", "-i", img + "@@1M", "::/local/ocaml")
    if m["kind"] == "pc" and p.verbose:
        cfg = img + ".grub.cfg"
        mt("mcopy", "-n", "-i", img + "@@1M", "::/boot/grub/grub.cfg", cfg)
        text = open(cfg).read().replace("set default=0", "set default=1", 1)
        open(cfg, "w").write(text)
        mt("mcopy", "-o", "-i", img + "@@1M", cfg, "::/boot/grub/grub.cfg")
        os.remove(cfg)
    return size

def copy_stage(stage, img):
    tops = sorted(os.listdir(stage))
    if tops: mt("mcopy", "-s", "-o", "-i", img + "@@1M", *[os.path.join(stage, t) for t in tops], "::/")

def removable(dev):
    if not stat.S_ISBLK(os.stat(dev).st_mode): die("%s: not a block device" % dev)
    out = subprocess.run(["lsblk", "-J", "-b", "-o", "NAME,TRAN,RM,TYPE,SIZE,MODEL,MOUNTPOINTS", dev],
                         capture_output=True, text=True, check=True).stdout
    d = json.loads(out)["blockdevices"][0]
    if d["type"] != "disk": die("%s: a partition: name the whole device" % dev)
    sd = os.path.basename(dev).startswith("mmcblk")
    if d.get("tran") != "usb" and not sd and not d.get("rm"):
        die("%s: not removable (USB or an SD card): the imager writes cards and sticks only" % dev)
    mounts = [mp for c in [d] + d.get("children", []) for mp in (c.get("mountpoints") or []) if mp]
    for mp in mounts:
        if mp in ("/", "/boot", "/boot/efi", "/home", "/usr", "/var") or mp.startswith("[SWAP"):
            die("%s: holds this machine's %s" % (dev, mp))
    return d, mounts

def write_device(img, dev, yes):
    d, mounts = removable(dev)
    size = os.path.getsize(img)
    if d["size"] < size: die("%s: %d MB, the image %d MB" % (dev, d["size"] >> 20, size >> 20))
    say("%s: %s, %d MB%s: written whole, all it holds lost" %
        (dev, (d.get("model") or "").strip() or "a device", d["size"] >> 20,
         (", mounted at " + ", ".join(mounts)) if mounts else ""))
    if not yes:
        a = input("mynos-imager: type its name (%s) to write it: " % os.path.basename(dev))
        if a.strip() != os.path.basename(dev): die("not written")
    for c in [dev] + ["/dev/" + c["name"] for c in d.get("children", [])]:
        subprocess.run(["udisksctl", "unmount", "-b", c], capture_output=True)
    # written, then read back past the caches (O_DIRECT) and compared: a
    # cheap stick once misplaced 64 KB blocks
    r = subprocess.run(["pkexec", "sh", "-c",
        'dd if="$1" of="$2" bs=4M conv=fsync status=none && '
        'n=$(( ($(stat -c %s "$1") + 4194303) / 4194304 )) && '
        'dd if="$2" bs=4M count=$n iflag=direct status=none | head -c $(stat -c %s "$1") | cmp - "$1"',
        "sh", img, dev])
    if r.returncode: die("%s: not written, or it does not read back as the image" % dev)
    subprocess.run(["udisksctl", "power-off", "-b", dev], capture_output=True)
    say("%s: written and read back the same; it can be taken out" % dev)

def main(argv):
    plan_only = with_secrets = yes = False
    release = None
    args = []
    it = iter(argv)
    for a in it:
        if a == "-n": plan_only = True
        elif a == "--with-secrets": with_secrets = True
        elif a == "--yes": yes = True
        elif a == "--release": release = next(it, None) or die("--release: which? (a tag, or latest)")
        elif a.startswith("-") and a != "-": die("%s: not an option (-n, --with-secrets, --yes, --release TAG)" % a)
        else: args.append(a)
    if len(args) != 2: die("usage: tools/mynos-imager.sh [-n] [--with-secrets] [--yes] [--release TAG] PROFILE OUT")
    p = Profile(args[0])
    out = args[1]
    table = machines()
    m = table.get(p.machine) or die("%s: no such machine (tools/imager/machines: %s)" % (p.machine, " ".join(table)))
    to = "device" if out.startswith("/dev/") else "folder" if os.path.isdir(out) else "image"
    if to == "image" and not out.endswith(".img"): die("%s: not a device, a folder, nor FILE.img" % out)
    if to == "folder" and release and m["kind"] == "raspi": die("a folder and --release: a Pi's card is brought up to date from this tree's build only")
    if release and m["kind"] == "raspi" and p.verbose: die("verbose: a release's Pi card is made without it (this tree's build: no --release)")
    if to == "folder" and p.filesystem == "ext2": die("a folder: its card made so already (tools/make-sd-raspi.sh brings it up to date)")
    if to == "folder" and m["kind"] == "pc" and not (os.path.isfile(os.path.join(out, "boot", "grub", "grub.cfg"))
                                                    and os.path.isdir(os.path.join(out, "etc"))):
        die("%s: not a MyNOS stick's partition (no boot/grub/grub.cfg, no etc)" % out)
    if to != "image": with_secrets = True              # a card's own: its secrets on it
    notes = []
    # the checks: the network, the Wi-Fi
    if m["ethernet"] == "no" and not p.wifi(): die("%s has no Ethernet: the profile needs its wifi-ssid or wifi-env" % m["description"])
    if m["ethernet"] == "?" and not p.wifi(): notes.append("no Wi-Fi in the profile: the network only by a cable, where MyNOS drives it")
    if m["wifi"] == "no" and p.wifi(): notes.append("%s: MyNOS does not drive its Wi-Fi: wifi.env is there for another chip" % m["description"])
    if p.filesystem == "ext2": run(["tools/ext2-disk.py", "check"])
    index = archives = chosen = gen = None
    if p.packages:
        index, gen = read_index(p.packages_from)
        index["_base"] = p.packages_from
        chosen, archives = resolve(index, p.packages, m, notes)
    say("%s (%s), %s %d MB, %s" % (m["name"], m["description"], {"device": "the device", "folder": "the card at" if m["kind"] == "raspi" else "the stick at", "image": "the image"}[to],
                                   p.size or m["size"], out) if to == "image" else
        "%s (%s), %s %s" % (m["name"], m["description"], "the card at" if m["kind"] == "raspi" else "the stick at", out) if to == "folder" else
        "%s (%s) onto %s" % (m["name"], m["description"], out))
    say("its system: %s" % ("release " + release + "'s image" if release else "this tree's build (%s)" % tree_version(m)))
    say("its name %s; keymap %s; Wi-Fi %s; ssh keys %d; services %s; filesystem %s%s" % (
        p.name or "(none: mynos)", p.keymap or "(the default)", "on" if p.wifi() else "none", len(p.ssh_keys),
        ", ".join(p.services) or "as they come", p.filesystem, ", verbose" if p.verbose else ""))
    if p.packages:
        names = sorted({e["name"] for e in chosen})
        size = sum(a[1] for a in archives)
        say("packages: %s (with what they need: %s), %d KB to put on the card" % (" ".join(p.packages), " ".join(names), (size + 1023) // 1024))
    for n in notes: say("note: " + n)
    if plan_only: return
    os.makedirs(os.path.join(ROOT, "tmp"), exist_ok=True)
    old = os.umask(0o077)
    work = tempfile.mkdtemp(prefix="imager-", dir=os.path.join(ROOT, "tmp"))
    try:
        stage = os.path.join(work, "disk")
        os.makedirs(stage)
        left_out = []
        stage_settings(p, m, stage, with_secrets, left_out)
        need = 0
        if p.packages:
            repo = os.path.join(stage, "local", "pkg", "firstboot")
            got = download(archives, repo)
            sub = {k: v for k, v in index.items() if k in ("format", "generation", "categories")}
            sub["format"] = 2
            sub["packages"] = chosen
            with open(os.path.join(repo, "index-%s.json" % gen), "w") as f: json.dump(sub, f, indent=1)
            with open(os.path.join(repo, "install"), "w") as f: f.write("".join(n + "\n" for n in p.packages))
            # the archives, and what they become, both there at the first boot
            need = sum(a[1] * (4 if a[3].endswith(".gz") else 2) for a in archives)
        if to == "folder" and m["kind"] == "pc":
            pc_folder(p, out, stage, need)
            return
        if to == "folder":
            env = {"TOOLCHAIN": "1" if p.ocaml_native else "0"}
            if p.verbose: env["VERBOSE"] = "1"
            run(["tools/make-sd-raspi.sh", out], env=env)
            disk = out if os.path.isdir(os.path.join(out, "etc")) else None
            if not disk: die("%s: MyNOS's folders are not there" % out)
            shutil.copytree(stage, disk, dirs_exist_ok=True, copy_function=shutil.copyfile)
            subprocess.run(["sync"])
            say("%s: brought up to date; unmount it before taking the card out" % out)
            return
        img = os.path.join(work, "card.img")
        if release: release_image(p, m, img, release)
        else: base_image(p, m, img)
        free = free_bytes(img)
        if free is not None and need > free:
            die("the packages want about %d MB at the first boot, the card has %d MB free: size bigger" % (need >> 20, free >> 20))
        copy_stage(stage, img)
        shutil.rmtree(stage)                       # (the secrets: on the image only)
        if p.filesystem == "ext2":
            run(["tools/ext2-disk.py", "card", img, img + ".ext2"])
            os.replace(img + ".ext2", img)
        if left_out: say("left out of the image (secrets: --with-secrets puts them in): " + ", ".join(sorted(set(left_out))))
        if to == "image":
            if with_secrets: say("WARNING: %s holds the profile's secrets: never share it, nor a card written from it" % out)
            os.umask(old)
            shutil.move(img, out)
            os.chmod(out, 0o600 if with_secrets else 0o644)
            say("%s: made (%s); dd if=%s of=/dev/sdX bs=4M conv=fsync, or tools/mynos-imager.sh PROFILE /dev/sdX" %
                (out, subprocess.run(["du", "-h", "--apparent-size", out], capture_output=True, text=True).stdout.split()[0], out))
        else:
            write_device(img, out, yes)
    finally:
        shutil.rmtree(work, ignore_errors=True)
        os.umask(old)

if __name__ == "__main__":
    try: main(sys.argv[1:])
    except KeyboardInterrupt: die("stopped")
