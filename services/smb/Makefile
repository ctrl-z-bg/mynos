# smbfs: SMB shares (a NAS, a Windows or Samba machine) at /net/NAME
# (mynos-iydl; doc/decisions/filesystem.md). SMB2, SMB1 as a fallback; the
# protocol modules without I/O (tests/smb runs them on the host). Built in
# the dev container (tools/build-all.sh), on the system RAM disk. Threads:
# linked with -noautolink (the runtime has unix's and threads' primitives).

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

PROTOCOL = smb_crypto.ml ntlm.ml spnego.ml smb_client.ml srvsvc.ml smb2.ml smb1.ml smbconnect.ml

all: smbfs.byte smb.cma

# the client as a library, with netd's transport: Files lists shares with it
smb.cma: $(PROTOCOL) smb_net.ml $(MYNOS)
	$(OCAMLC) -a -o $@ $(PROTOCOL) smb_net.ml

smbfs.byte: smb.cma smbfs.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma smb.cma -o $@ smbfs.ml

clean:
	rm -f *.cm[ioa] *.byte
