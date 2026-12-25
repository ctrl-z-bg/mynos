#!/bin/sh
# The MyNOS Imager (mynos-36y6): a card or a stick of MyNOS, ready, from a
# profile: the machine, its name, Wi-Fi, keys, packages, services. The
# engine and its usage: tools/imager/imager.py; the profile's words:
# doc/guides/imager.md; the machines: tools/imager/machines.
#
#   tools/mynos-imager.sh [-n] [--with-secrets] [--yes] PROFILE OUT
#   (OUT: /dev/sdX, FILE.img, or a Pi's card mounted)
exec python3 "$(dirname "$0")/imager/imager.py" "$@"
