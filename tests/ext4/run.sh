#!/bin/sh
# run.sh KIND: ext4fs (mynos-e35k.14) reads KIND.img.xz, a disk that Linux filled
# (make.py), as tests/ntfs/run.sh does, with its other words: broken SEED [KIND],
# stick, image DISK LIST
FS=ext4 exec tests/ntfs/run.sh "$@"
