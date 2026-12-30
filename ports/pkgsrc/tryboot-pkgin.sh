#!/bin/sh
# On this machine, MyNOX under KVM (mynos-bn2u.3, doc/decisions/pkgsrc.md,
# "pkgin"): an ext2 disk with a repository of pkgsrc's packages in
# /usr/local/repo (every .tgz of PKGDIR: pkgin, pkg_install, Lua, less and
# what they need; tools/pkg-build-pkgsrc.sh: pkg's index and pkg_summary.gz)
# and this tree's pkg.byte; in /usr/local/repo2 a later less (one nb on, the
# same files: its packing list's @name changed). pkg installs pkgin; pkgin,
# from the same repository, installs Lua, which pkg then lists; pkg installs
# less, which pkgin then lists; pkgin removes less; pkg installs it again,
# pkgin upgrades it from repo2, pkg lists the new version (pkg_add's now)
# and removes it; pkg removes Lua; /usr/local is listed before and after.
# And pkgsrc's install scripts, which pkg runs here (a POSIX sh): pkgok's
# leave a mark at each of their four stages; pkgfail's PRE-INSTALL fails,
# and nothing of it stays, its DEINSTALL not run; pkgdein's DEINSTALL fails:
# not removed, but with -f; pkgpost's POST-DEINSTALL fails: removed, pkg
# ends with 1 (as pkg_delete).
#
# Usage: ports/pkgsrc/tryboot-pkgin.sh PKGDIR [OUT]
# TREE, KVM, SLOW: below. tools/run-tests.sh's sec_pkgin runs it on the
# release's archives (tests/pkgin/fetch.py).
# Build first: tools/build-x86_64.sh, tools/build-mynox.sh. Needs /dev/kvm,
# socat, mtools, python3.
set -u
here=$(cd "$(dirname "$0")/../.." && pwd)
# (TREE: the x86-64's tree, when this runs in it: the suite's sec_pkgin;
# KVM: empty emulates; SLOW: the waits so many times longer)
T=${TREE:-$here/build/x86_64/tree}
kvm=${KVM-1}; [ -w /dev/kvm ] || kvm=
slow=${SLOW:-1}
P=$(cd "$1" && pwd); O=${2:-$here/tmp/tryboot-pkgin}
rm -rf "$O"; mkdir -p "$O/from/local/repo"; O=$(cd "$O" && pwd)
"$here/tools/pkg-build-pkgsrc.sh" "$O/from/local/repo" "$P"/*.tgz | tail -2
cp "$O/from/local/repo/index-2.1.json" "$O/from/local/repo/index.json"
cp "$T/pkg/pkg.byte" "$O/from/local/repo/"
# (a later less: the archive again, its @name's version one nb on, +CONTENTS
# first; the version in $O/less-later.txt, for the checks)
python3 - "$P"/less-*.tgz "$O/less-later.tgz" "$O/less-later.txt" <<'PY'
import sys, tarfile, io, re
src, dst, said = sys.argv[1:4]
with tarfile.open(src) as i, tarfile.open(dst, "w:gz", format=tarfile.PAX_FORMAT) as o:
    for m in i.getmembers():
        f = i.extractfile(m) if m.isfile() else None
        if m.name == "+CONTENTS":
            text = f.read().decode()
            v = re.search(r"^@name less-(\S+)$", text, re.M).group(1)
            n = re.match(r"(.*)nb(\d+)$", v)
            later = "%snb%d" % (n.group(1), int(n.group(2)) + 1) if n else v + "nb1"
            data = text.replace("@name less-%s\n" % v, "@name less-%s\n" % later).encode()
            m.size = len(data); f = io.BytesIO(data)
            open(said, "w").write(later + "\n")
        o.addfile(m, f)
PY
# (pkgok and pkgfail: their scripts, a file each; +CONTENTS first)
python3 - "$O" <<'PY'
import sys, tarfile, io, time
o = sys.argv[1]
def pkg(name, install, deinstall):
    files = {
        "+CONTENTS": f"@name {name}-1.0\n@cwd /usr/local\nshare/{name}.txt\n",
        "+COMMENT": f"A test of pkgsrc's install scripts: {name}\n",
        "+DESC": f"A test of pkgsrc's install scripts: {name}.\n",
        "+BUILD_INFO": f"MACHINE_ARCH=x86_64\nOPSYS=MyNOS\nOS_VERSION=2.0\nPKGPATH=mynos/{name}\nLICENSE=gnu-gpl-v2\n",
        "+INSTALL": install, "+DEINSTALL": deinstall,
        f"share/{name}.txt": f"{name}'s file\n" }
    with tarfile.open(f"{o}/{name}-1.0.tgz", "w:gz", format=tarfile.PAX_FORMAT) as t:
        for n, text in files.items():
            b = text.encode(); i = tarfile.TarInfo(n); i.size = len(b); i.mtime = time.time()
            i.mode = 0o755 if n in ("+INSTALL", "+DEINSTALL") else 0o644
            t.addfile(i, io.BytesIO(b))
mark = '#!/bin/sh\necho "$1 $2" >> /tmp/scripts.txt\n'
pkg("pkgok", mark, mark)
pkg("pkgfail", '#!/bin/sh\necho "$1 $2" >> /tmp/scripts.txt\n[ "$2" = PRE-INSTALL ] && exit 1\nexit 0\n', mark)
pkg("pkgdein", mark, '#!/bin/sh\necho "$1 $2" >> /tmp/scripts.txt\n[ "$2" = DEINSTALL ] && exit 1\nexit 0\n')
pkg("pkgpost", mark, '#!/bin/sh\necho "$1 $2" >> /tmp/scripts.txt\n[ "$2" = POST-DEINSTALL ] && exit 1\nexit 0\n')
PY
"$here/tools/pkg-build-pkgsrc.sh" "$O/from/local/repo" "$O/pkgok-1.0.tgz" "$O/pkgfail-1.0.tgz" "$O/pkgdein-1.0.tgz" "$O/pkgpost-1.0.tgz" | tail -1
cp "$O/from/local/repo/index-2.1.json" "$O/from/local/repo/index.json"
mkdir -p "$O/from/local/repo2"
"$here/tools/pkg-build-pkgsrc.sh" "$O/from/local/repo2" "$O/less-later.tgz" "$P"/ncurses-*.tgz | tail -1
mcopy -s -n -i "$T/tests/fat/fat16.img" ::/* "$O/from/" 2>/dev/null || true
"$here/tools/ext2-disk.py" make "$O/disk.img" 512 "$O/from" | tail -1
log=$O/serial.txt; mon=$O/mon; : > "$log"
cd "$T"
ARCH=x86_64 KVM=$kvm MEM=1024 VIRTIO=1 DISK=$O/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
  services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
  -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" > "$O/qemu.err" 2>&1 &
q=$!
i=0; while [ $i -lt $((240 * slow)) ] && kill -0 $q 2>/dev/null && ! grep -aq "init: started /bin/sh" "$log"; do sleep 1; i=$((i+1)); done
# (no machine: said at once, not after every wait below)
kill -0 $q 2>/dev/null || { echo "tryboot-pkgin.sh: QEMU ended: $(tail -n 1 "$O/qemu.err")" >&2; exit 1; }
sleep $((15 * slow))
say() { tools/type-keys.py "$mon" "$1\\n"; i=0; while [ $i -lt $(( ${3:-120} * slow )) ] && ! grep -aq "$2" "$log"; do sleep 1; i=$((i+1)); done; }
say 'export PATH=/usr/local/sbin:/usr/local/bin:$PATH MYNOS_PKG_URL=/usr/local/repo; alias pkg="ocamlrun /usr/local/repo/pkg.byte"; find /usr/local -path /usr/local/repo -prune -o -path /usr/local/repo2 -prune -o -print | sort > /tmp/before.txt; echo try-ready-$((1 + 1))' 'try-ready-2' 60
# 1. pkg installs pkgin (and pkg_install); its record seen by pkg_info
say 'pkg install pkgin > /tmp/pkg.txt 2>&1; echo try-pkg-$?; tail -2 /tmp/pkg.txt; pkg_info | sort | xargs echo' 'try-pkg-[0-9]' 600
# 2. pkgin on the same repository
say 'mkdir -p /usr/local/etc/pkgin /var/db/pkgin; echo file:///usr/local/repo/pkgsrc > /usr/local/etc/pkgin/repositories.conf; pkg_admin rebuild; echo try-rebuild-$?; pkgin -y update 2>&1 | tail -3; echo try-update-$?' 'try-update-[0-9]' 300
# 3. pkgin installs Lua; pkg lists it, by pkg_add
say 'pkgin -y install lua54 2>&1 | tail -4; echo try-pkgin-$?; lua5.4 -e "print(\"try-lua-\" .. 6 * 7)"; pkg list -i' 'try-lua-42\|lua5.4: not found' 300
sleep 3
# 4. pkg installs less; pkgin lists it
say 'pkg install less 2>&1 | tail -1; echo try-pkgless-$?; echo try-pkgin-sees-less-$(pkgin list 2>&1 | grep -c "^less-")' 'try-pkgin-sees-less-[0-9]' 300
# 5. each removes the other's
say 'pkgin -y remove less 2>&1 | tail -2; echo try-pkginrm-$?; echo try-pkg-sees-less-$(pkg list -i | grep -c "^less ")' 'try-pkg-sees-less-[0-9]' 300
# 5b. pkgin upgrades a package of pkg's: pkg then lists the new version, and
# removes it with its files
say 'pkg install less 2>&1 | tail -1; echo file:///usr/local/repo2/pkgsrc > /usr/local/etc/pkgin/repositories.conf; pkgin -y update > /dev/null 2>&1; pkgin -y upgrade 2>&1 | tail -2; echo try-pkginup-$?; pkg list -i | grep "^less "; echo try-upgraded-$((1 + 1))' 'try-upgraded-2' 300
say 'pkg remove less 2>&1 | tail -1; echo try-pkgrm-less-$?; ls /usr/local/bin/less /usr/local/pkgdb | grep -c less; echo try-gone-$((1 + 1))' 'try-gone-2' 120
say 'pkg remove lua54 2>&1 | tail -1; echo try-pkgrm-$?; echo try-pkgin-sees-lua-$(pkgin list 2>&1 | grep -c "^lua54-")' 'try-pkgin-sees-lua-[0-9]' 300
# 5c. pkgsrc's scripts: pkgok's four stages; pkgfail's PRE-INSTALL fails,
# nothing of it left, its DEINSTALL not run
say 'pkg install pkgok 2>&1 | tail -1; pkg remove pkgok 2>&1 | tail -1; pkg install pkgfail 2>&1 | tail -1; echo try-fail-$?; ls /usr/local/share/pkgfail.txt /usr/local/pkg /usr/local/pkgdb 2>&1 | grep -c "^pkgfail"; cat /tmp/scripts.txt; echo try-scripts-$((1 + 1))' 'try-scripts-2' 300
# 5d. a removal script that fails: DEINSTALL stops it (nothing gone; -f goes
# on); POST-DEINSTALL comes after the files: the removal ends, pkg says 1
say 'pkg install pkgdein > /dev/null 2>&1; pkg remove pkgdein; echo try-dein-$?; cat /usr/local/share/pkgdein.txt; pkg remove -f pkgdein; echo try-deinf-$?; echo try-dein-left-$(ls /usr/local/share /usr/local/pkgdb | grep -c pkgdein)' 'try-dein-left-[0-9]' 300
say 'pkg install pkgpost > /dev/null 2>&1; pkg remove pkgpost; echo try-post-$?; echo try-post-left-$(ls /usr/local/share /usr/local/pkg /usr/local/pkgdb | grep -c pkgpost)' 'try-post-left-[0-9]' 300
# 6. what is left in /usr/local: pkgin's and pkg_install's, and their records
say 'find /usr/local -path /usr/local/repo -prune -o -path /usr/local/repo2 -prune -o -print | sort > /tmp/after.txt; diff /tmp/before.txt /tmp/after.txt | grep -v "pkgin\|pkg_install\|libarchive\|sqlite3\|bzip2\|xz\|zlib\|pkgdb\|/usr/local/sbin\|/usr/local/etc\|/usr/local/pkg$" | grep "^[<>]" | head -20; echo try-diff-$((1 + 1))' 'try-diff-2' 120
printf 'quit\n' | socat - UNIX-CONNECT:"$mon" >/dev/null 2>&1
wait $q 2>/dev/null
tr -d '\r' < "$log" | grep -a "try-\|^pkg: \|^lua54\|^less\|pkgin\|rror\|^[0-9]$\|^[<>] \|^pkg[a-z]*-1.0 \|'s file$" | grep -v "echo try-\|^export\|alias pkg" | cut -c1-200
