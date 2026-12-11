#!/bin/sh
# The folders of a MyNOS disk (mynos-ewyy.2, doc/decisions/filesystem.md):
# fstab binds etc to /etc, home to /home, var to /var, local to
# /usr/local. Made in the FAT image IMG (mtools: in the dev container,
# or on a host that has them).
#   tools/disk-folders.sh IMG
set -eu
img=$1
for d in etc etc/secrets home home/user var var/log var/trace var/cache \
         local local/bin local/pkg; do
    mmd -i "$img" "::/$d" 2>/dev/null || true
done
