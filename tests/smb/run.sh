#!/bin/sh
# The SMB client on the host (mynos-iydl): its crypto and NTLMv2 against
# the specs' vectors, always; with SMBTEST="HOST PORT USER PASSWORD SHARE
# GUESTSHARE", the scenario (folders, 200 KB written and read back,
# truncate, rename, removals, space) over SMB2 and SMB1, logged in and
# anonymous, against that server: a Samba with SMB1 allowed, as the one of
# tests/smb/server/ (server min protocol = NT1). Runs in the dev
# container (OCaml), on the host's network.
#   tests/smb/run.sh
#   SMBTEST="127.0.0.1 14450 tester mynos-test-pw private public" tests/smb/run.sh
root=$(cd "$(dirname "$0")/../.." && pwd)
podman run --rm --network host -e SMBTEST="${SMBTEST:-}" -v "$root:/mynos:Z" -w /mynos mynos-dev sh -c '
set -e
w=$(mktemp -d)
cp services/smb/smb_crypto.ml services/smb/ntlm.ml services/smb/spnego.ml services/smb/smb_client.ml \
   services/smb/srvsvc.ml services/smb/smb2.ml services/smb/smb1.ml services/smb/smbconnect.ml \
   tests/smb/vectors.ml tests/smb/smbtest.ml "$w"
cd "$w"
P="smb_crypto.ml ntlm.ml spnego.ml smb_client.ml srvsvc.ml smb2.ml smb1.ml smbconnect.ml"
ocamlc -I +unix unix.cma -o vectors $P vectors.ml
ocamlc -I +unix unix.cma -o smbtest $P smbtest.ml
bad=0
./vectors || bad=1
if [ -n "$SMBTEST" ]; then
  set -- $SMBTEST
  for v in 2 1; do
    echo "== SMB$v, $3"; SMB=$v ./smbtest "$1" "$2" "$3" "$4" scenario "$5" || bad=1
    echo "== SMB$v, anonymous"; SMB=$v ./smbtest "$1" "$2" "" "" scenario "$6" || bad=1
  done
  echo "== the shares"; ./smbtest "$1" "$2" "$3" "$4" shares || bad=1
fi
[ $bad = 0 ] && echo "smb: all checks passed"
exit $bad
' 2>&1 | grep -v "^WARNING: image platform"
