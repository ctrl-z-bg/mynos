#!/bin/sh
# An old MyNOS disk to the hierarchy of mynos-ewyy.2
# (doc/decisions/filesystem.md, "Step 2: where each file goes"): what was
# in /disk goes to the disk's folders etc, home/user, var and local, which
# /etc, /home, /var and /usr/local are; the installed packages' commands,
# services and the configuration that named /disk/... name the new paths.
# A Raspberry Pi's card keeps its boot files where they are (its one FAT
# partition is the firmware's and MyNOS's disk: tools/make-sd-raspi.sh).
# A disk converted already, or made new, is left as it is (run it again:
# nothing to do). Guide: doc/guides/new-hierarchy.md.
#
#   tools/disk-convert.sh IMG        a disk image (system/disk.img), or the
#                                    FAT partition of a card in a reader,
#                                    unmounted (/dev/sdX1): mtools, in the
#                                    dev container (tools/in-container.sh
#                                    dev tools/disk-convert.sh IMG) or on
#                                    a host that has them
#   tools/disk-convert.sh DIR        a card's partition mounted (the
#                                    desktop: /run/media/$USER/MYNOS)
#
# Copy the image first if what it holds matters: a file whose new place is
# taken stays where it is, said, and nothing is removed.
# Then, on the MyNOS that uses the disk: pkg upgrade (its packages built
# again for the new places: mynos-ewyy.10).
set -eu
img=${1:?usage: tools/disk-convert.sh IMG|DIR}
here=$(dirname "$0")

# the disk's operations: a mounted folder's, or mtools' on an image
if [ -d "$img" ]; then
    exists() { [ -e "$img/$1" ]; }
    isdir() { [ -d "$img/$1" ]; }
    entries() {   # a folder's entries, their paths from the root, one a line
        for f in "$img/$1"/* "$img/$1"/.[!.]* "$img/$1"/..?*; do
            [ -e "$f" ] && printf '%s\n' "${f#"$img"/}" | sed 's|^/||'
        done
        true
    }
    mkd() { mkdir "$img/$1"; }
    mv_entry() { mv "$img/$1" "$img/$2"; }
    rmd() { rmdir "$img/$1"; }
    get() { cp "$img/$1" "$2"; }
    put() { cat "$1" > "$img/$2"; }
else
    exists() { mdir -b -i "$img" "::/$1" >/dev/null 2>&1; }
    isdir() { [ "$(mdir -b -i "$img" "::/$1" 2>/dev/null | head -n 1)" != "::/$1" ]; }
    entries() { mdir -b -i "$img" "::/$1" | sed 's|^::/||; s|/$||'; }
    mkd() { mmd -i "$img" "::/$1"; }
    mv_entry() {
        if [ "$(basename "$1")" != "$(basename "$2")" ] && ! isdir "$1"; then
            # a file renamed (.keymap: keymap): copied, so that its new name
            # keeps its case (mmove makes a short name, KEYMAP)
            mcopy -n -i "$img" "::/$1" "$t/m" && mcopy -i "$img" "$t/m" "::/$2" &&
                mdel -i "$img" "::/$1"
        else
            mmove -i "$img" "::/$1" "::/$2"
        fi
    }
    rmd() { mrd -i "$img" "::/$1"; }
    get() { mcopy -n -i "$img" "::/$1" "$2"; }
    put() { mcopy -o -i "$img" "$1" "::/$2"; }
fi

# where an entry of the old root goes (its new path), or "" to leave it
place() {
    case $(printf '%s' "$1" | tr 'A-Z' 'a-z') in
        etc|home|var|local) echo "" ;;                       # the new folders
        # a Raspberry Pi's boot files (its firmware's, MyNOS's kernel and
        # modules), and what a PC leaves on a card
        bootcode.bin|start*.elf|fixup*.dat|config.txt|cmdline.txt|kernel*.img|*.dtb|overlays|\
        mynos.mod|readme.txt|licence*|license*|issue.txt|armstub*|\
        "system volume information"|.trash-*|.fseventsd|.spotlight-v100|'$recycle.bin')
            echo "" ;;
        bin|pkg|ocaml) echo "local/$1" ;;
        wifi) echo "local/firmware/wifi" ;;
        hosts|address|ntp|wg0.conf|ipc|i2chid.conf|agent.env|autostart|board.env|exports|pkg.conf)
            echo "etc/$1" ;;
        .keymap) echo "etc/keymap" ;;
        llm.env|llm.usage|wifi.env|telegram.env|wg.key|approvals.key|ssh|rules)
            echo "etc/secrets/$1" ;;
        hwinfo|swap) echo "var/$1" ;;
        web) echo "var/www" ;;
        bench) echo "var/bench" ;;
        .cache) echo "var/cache" ;;
        *) echo "home/user/$1" ;;                             # the user's
    esac
}

mkdirs() {   # a folder and those above it
    local rest p part
    rest=$1 p=
    while [ -n "$rest" ]; do
        part=${rest%%/*}
        [ "$part" = "$rest" ] && rest= || rest=${rest#*/}
        p=${p:+$p/}$part
        exists "$p" || mkd "$p"
    done
}

# SRC to DST: moved if DST is not there; if DST is a folder too (one the
# new layout made: local/bin, var/cache...), SRC's entries go into it
move() {
    local src dst e
    src=$1 dst=$2
    if ! exists "$dst"; then
        mkdirs "$(dirname "$dst")"
        mv_entry "$src" "$dst"
        echo "  $src -> $dst"
    elif isdir "$src" && isdir "$dst"; then
        entries "$src" | while IFS= read -r e; do
            [ "$e" = "$src" ] || move "$e" "$dst/${e#"$src"/}"
        done
        rmd "$src" 2>/dev/null || true      # (if empty now)
    else
        echo "  $src stays: $dst is there already"
    fi
}

# an old disk: something of /disk's at its root (its packages, its
# settings), or no home/user yet
old=
for e in bin pkg ocaml .history hosts ssh llm.env; do exists "$e" && old=yes; done
exists home/user || old=yes
if [ -z "$old" ]; then
    echo "disk-convert.sh: $img has the new hierarchy already: nothing to do"
    exit 0
fi

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
echo "disk-convert.sh: $img: the old /disk's files to etc, home/user, var, local"
entries "" | while IFS= read -r e; do
    [ -n "$e" ] || continue
    to=$(place "$e")
    if [ -n "$to" ]; then move "$e" "$to"; fi     # (not &&: set -e, the loop's last)
done

# the paths the old files named: /disk/pkg, /disk/bin, /disk/ocaml are
# /usr/local's, the rest of /disk the user's home; in the packages'
# commands and services and in /etc's small text files (not the secrets)
fix() {   # FILE on the disk, rewritten if it is text that names /disk
    f=$1
    get "$f" "$t/f" 2>/dev/null || return 0
    [ "$(wc -c < "$t/f")" -le 65536 ] || return 0
    if [ "$(tr -d '\000' < "$t/f" | wc -c)" -ne "$(wc -c < "$t/f")" ]; then return 0; fi   # binary
    grep -q '/disk' "$t/f" || return 0
    sed -e 's|/disk/pkg|/usr/local/pkg|g' -e 's|/disk/bin|/usr/local/bin|g' \
        -e 's|/disk/ocaml|/usr/local/ocaml|g' -e 's|/disk/|/home/user/|g' \
        -e 's|/disk\([^A-Za-z0-9_.-]\)|/home/user\1|g' -e 's|/disk$|/home/user|' "$t/f" > "$t/g"
    put "$t/g" "$f"
    echo "  $f: its /disk paths made the new ones"
}
for d in local/bin local/pkg/services etc; do
    exists "$d" || continue
    entries "$d" | while IFS= read -r e; do
        if ! isdir "$e"; then fix "$e"; fi
    done
done

# the folders the hierarchy has, those not made by the moves
if [ -d "$img" ]; then
    for d in etc etc/secrets home home/user var var/log var/trace var/cache \
             local local/bin local/pkg; do
        exists "$d" || mkd "$d"
    done
else
    "$here/disk-folders.sh" "$img"
fi
echo "disk-convert.sh: done (then, on the MyNOS: pkg upgrade)"
