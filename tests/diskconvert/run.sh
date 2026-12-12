#!/bin/sh
# tools/disk-convert.sh (mynos-ewyy.10) on a made-up old disk, in the dev
# container (mtools):
#   tests/diskconvert/run.sh
# - /disk's files go to etc, etc/secrets, home/user, var, local (the
#   table of doc/decisions/filesystem.md, step 2), a long name with a
#   space too;
# - a package's command, its service and /etc/autostart name the new
#   paths (/usr/local/pkg, /usr/local/bin, /home/user);
# - a file whose new place is taken stays, said;
# - run again: nothing to do;
# - a Raspberry Pi's boot files stay at the root (kernel8.img, config.txt,
#   overlays/...);
# - a mounted card (a folder) is converted the same way.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
w=tmp/diskconvert
rm -rf "$w"; mkdir -p "$w"
fails=0
check() { if eval "$2"; then echo "ok    diskconvert: $1"; else echo "FAIL  diskconvert: $1"; fails=$((fails + 1)); fi; }
tools/in-container.sh dev sh -c "
  set -e
  mkfs.fat -C -F 16 -n MYNOS $w/old.img 16384 >/dev/null
  mmd -i $w/old.img ::/bin ::/pkg ::/pkg/studio ::/pkg/services ::/ssh ::/Music ::/web ::/overlays
  echo '#!/disk/pkg/studio/studio.byte' > $w/s; mcopy -i $w/old.img $w/s ::/bin/studio
  echo 'start /disk/pkg/studio/studio.byte --serve' > $w/r; mcopy -i $w/old.img $w/r ::/pkg/services/studio.rc
  echo '/disk/bin/clock' > $w/a; mcopy -i $w/old.img $w/a ::/autostart
  echo x > $w/x
  for f in llm.env .history hosts .keymap 'My Notes.txt' ssh/id_ed25519 'Music/song one.mp3' \
           kernel8.img config.txt bootcode.bin start4.elf bcm2711-rpi-4-b.dtb overlays/disable-bt.dtbo; do
      mcopy -i $w/old.img $w/x \"::/\$f\"
  done
  cp $w/old.img $w/mix.img
  mmd -i $w/mix.img ::/local ::/local/bin; mcopy -i $w/mix.img $w/x ::/local/bin/studio
  tools/disk-convert.sh $w/old.img > $w/run1.out
  tools/disk-convert.sh $w/old.img > $w/run2.out
  tools/disk-convert.sh $w/mix.img > $w/mix.out
  for d in / /etc /etc/secrets /etc/secrets/ssh /home/user /home/user/Music /local/bin /local/pkg /local/pkg/services /var; do
      mdir -b -i $w/old.img \"::\$d\"
  done > $w/list
  mtype -i $w/old.img ::/local/bin/studio ::/local/pkg/services/studio.rc ::/etc/autostart > $w/texts
  mdir -b -i $w/mix.img ::/bin > $w/mixbin
" || { echo "FAIL  diskconvert: the converter failed"; exit 1; }
has() { grep -qxF "$1" "$w/list"; }
check "the user's files in /home/user (a long name too)" 'has "::/home/user/My Notes.txt" && has "::/home/user/.history" && has "::/home/user/Music/song one.mp3"'
check "configuration in /etc, the keymap renamed" 'has "::/etc/hosts" && has "::/etc/autostart" && has "::/etc/keymap"'
check "secrets in /etc/secrets (ssh/ whole)" 'has "::/etc/secrets/llm.env" && has "::/etc/secrets/ssh/id_ed25519"'
check "packages in /usr/local, httpd's files in /var/www" 'has "::/local/bin/studio" && has "::/local/pkg/services/studio.rc" && has "::/local/pkg/studio/" && has "::/var/www/"'
check "nothing of /disk's left at the root" '! grep -qE "^::/(bin|pkg|ssh|Music|web|llm\.env|hosts|\.history|\.keymap|autostart|My Notes\.txt)/?$" "$w/list"'
check "the paths: /usr/local/pkg, /usr/local/bin" '[ "$(cat "$w/texts")" = "$(printf "#!/usr/local/pkg/studio/studio.byte\nstart /usr/local/pkg/studio/studio.byte --serve\n/usr/local/bin/clock")" ]'
check "run again: nothing to do" 'grep -q "nothing to do" "$w/run2.out"'
check "a Pi's boot files at the root" 'has "::/kernel8.img" && has "::/config.txt" && has "::/bootcode.bin" && has "::/start4.elf" && has "::/bcm2711-rpi-4-b.dtb" && has "::/overlays/"'
# a mounted card: a folder, converted by mv (no mtools)
d=$w/card
mkdir -p "$d/bin" "$d/ssh" "$d/overlays"
printf '#!/disk/pkg/x/x.byte\n' > "$d/bin/x"; echo k > "$d/ssh/id_ed25519"; echo n > "$d/notes.txt"
echo c > "$d/config.txt"; echo k > "$d/kernel8.img"; echo h > "$d/.history"
tools/disk-convert.sh "$d" > "$w/card.out" 2>&1
check "a mounted card: converted, its boot files kept" '[ -f "$d/home/user/notes.txt" ] && [ -f "$d/home/user/.history" ] && [ -f "$d/etc/secrets/ssh/id_ed25519" ] && [ "$(cat "$d/local/bin/x")" = "#!/usr/local/pkg/x/x.byte" ] && [ -f "$d/config.txt" ] && [ -f "$d/kernel8.img" ] && [ -d "$d/overlays" ] && [ -d "$d/var/log" ]'
check "a taken place: the old file stays, said" 'grep -q "bin/studio stays: local/bin/studio is there already" "$w/mix.out" && grep -qxF "::/bin/studio" "$w/mixbin"'
if [ "$fails" = 0 ]; then echo "diskconvert: all checks passed"; else echo "diskconvert: $fails checks FAILED"; exit 1; fi
