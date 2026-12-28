#!/bin/sh
# pkg-room.sh ARCHIVE: what a package's archive (a tar, gzipped or not) takes on
# the disk, for its entry in the index (mynos-k760): "installed": KB, "links": KB.
# Installed: its files, each in whole sectors of 512 bytes (a disk's own blocks may
# be larger: at least this). Links: what its links would be as copies of the files
# they lead to, on FAT, which has none; those that lead out of the archive, or to
# a folder, nothing.
set -eu
t=$(mktemp); trap 'rm -f "$t"' EXIT
tar --numeric-owner --quoting-style=literal --warning=no-unknown-keyword -tvf "$1" > "$t"
# (MODE UID/GID SIZE DATE TIME NAME, then " -> TEXT" or " link to NAME")
awk '
function norm(p,   n, a, i, k, s) {
    n = split(p, a, "/"); k = 0
    for (i = 1; i <= n; i++)
        if (a[i] == ".." && k > 0 && s[k] != "..") k--
        else if (a[i] != "" && a[i] != ".") s[++k] = a[i]
    p = ""; for (i = 1; i <= k; i++) p = p (i > 1 ? "/" : "") s[i]
    return p }
{ kind = substr($0, 1, 1); size = $3
  name = $0; for (i = 1; i <= 5; i++) sub(/^[^ ]+ +/, "", name)
  if (kind == "-") { sectors[norm(name)] = int((size + 511) / 512) }
  else if (kind == "h") { i = index(name, " link to "); if (i) link[norm(substr(name, 1, i - 1))] = norm(substr(name, i + 9)) }
  else if (kind == "l") { i = index(name, " -> "); if (i) {
      to = substr(name, i + 4); name = substr(name, 1, i - 1); dir = name; if (!sub(/\/[^\/]*$/, "", dir)) dir = ""
      link[norm(name)] = (substr(to, 1, 1) == "/") ? to : norm(dir "/" to) } } }
END { for (n in sectors) files += sectors[n]
  for (n in link) { for (k = 0; k < 40 && !(n in sectors) && (n in link); k++) n = link[n]
    if (n in sectors) copies += sectors[n] }
  printf "\"installed\": %d, \"links\": %d\n", int((files + 1) / 2), int((copies + 1) / 2) }' "$t"
