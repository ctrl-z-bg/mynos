#!/bin/sh
# The manual of Knossos (A5, 13 pages): manual.html printed by headless
# Chrome into knossos-manual.pdf. Its fonts the system's: URW's P052 (a
# Palatino) and GFS Baskerville (fonts-urw-base35, fonts-gfs-baskerville);
# its pictures the game's screens from the emulator (img/, 4x, the border
# cut), the cover the loading screen as the turbo tape (.tzx) draws it
# near its end; the duel's page a vase painting, the owner's choice
# (img/asterion.jpg, its panel cropped from the picture the owner gave).
#   sh tests/zeta/games/knossos/manual/make.sh
set -eu
cd "$(dirname "$0")"
google-chrome --headless=new --disable-gpu --no-pdf-header-footer --allow-file-access-from-files \
  --print-to-pdf=knossos-manual.pdf "file://$PWD/manual.html" 2>/dev/null
pdfinfo knossos-manual.pdf 2>/dev/null | grep Pages || true
