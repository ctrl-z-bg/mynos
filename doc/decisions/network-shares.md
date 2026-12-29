# Decision: network shares (SMB) in Files

- **Issues:** mynos-iydl (epic) and its children
- **Date:** 2026-12-29
- **Status:** accepted (the owner, 2026-12-29: "The file browser. I'd
  like it to be able to access network shares too. Like for example, see
  which NAS's are on my network, and make sure those can be seen"; SMB1
  only as a fallback; all of it in the system, not a package)

## What is wanted

Files lists the machines of the local network that share files and opens
their shared folders as folders of MyNOS, for every program. On the
owner's network, as found on 2026-12-29: a Synology (SMB 2.0.2 to 3.1.1,
SMB1 off, accounts only) and a D-Link DNS-320 (SMB1 only, a guest
allowed); both announce `_smb._tcp` over mDNS and answer NetBIOS. A home
NAS, Windows, macOS and Samba all share files with SMB: that is the
protocol, not NFS or WebDAV.

## The choices

- **The file system as for sshfs** (`filesystem.md`, step 3): a share is
  a file service of its own, `smbfs-NAME`, mounted at `/net/NAME` while
  `smbfs` runs; fs/1's requests become SMB's (open, read and write at a
  position kept, a folder's names and sizes, remove, mkdir, rmdir,
  rename, truncate, the space). The connection gone, the mount goes.
- **SMB2, 2.0.2 and 2.1** (`services/smb/smb2.ml`): every server since
  Windows Vista and Samba 3.5. Signed with HMAC-SHA256 when the server
  requires it (Windows 11 24H2 does); answers' signatures checked.
- **SMB1 as a fallback only** (the owner's choice; `smb1.ml`), the
  dialect NT LM 0.12, for a server that offers nothing newer: SMB2 is
  always tried first, and SMB1 is used only when the server closes the
  connection at SMB2's negotiate (a refused login is never a reason).
  Files says so beside the share. Not signed: a server that requires SMB1
  signing is refused, said.
- **NTLMv2 in SPNEGO** (`ntlm.ml`, `spnego.ml`), anonymous with no user;
  no LM, no NTLMv1, no Kerberos (a home network has no domain). The
  session key exchanged (RC4, as NTLMSSP does), no MIC.
- **The shares** listed by srvsvc's NetrShareEnum over DCE/RPC on IPC$'s
  pipe (`srvsvc.ml`), for SMB2 and SMB1 alike.
- **Finding the machines** (`Netbrowse`, mynos-lib): mDNS / DNS-SD's
  `_smb._tcp` as a legacy unicast question (RFC 6762 6.7: sent from a
  port of our own, the answers come back to it; no multicast group
  joined, nothing new in netd), and NetBIOS's broadcast name query for
  `*` then each machine's node status (its file server's name, `<20>`),
  at once in two domains. A machine that announces nothing is reached by
  its address, typed in Files (`ADDRESS[:PORT]`).
- **No I/O in the protocol modules**: a transport is given (netd's TCP in
  MyNOS, `smb_net.ml`; a Unix socket on the host), so `tests/smb` runs
  them on the host: the specs' vectors (MD4, SHA-256, HMAC, MS-NLMP's
  NTLMv2), and a scenario against Samba 4.22 over SMB2 (signing required
  and not) and SMB1, logged in and anonymous (`tests/smb/server`).
- **Crypto in OCaml** (`smb_crypto.ml`): MD4, SHA-256, HMAC, RC4, with
  Int32 (i386's int has 31 bits); MD5 is the standard library's.
- **Logins kept** in `/etc/secrets/smb/MACHINE` (the user, the password),
  only when the user says so (Files' "Keep it"); secretsd gives the folder
  to `files` and `smbfs` alone. Files passes the password to the `smbfs`
  it starts in its environment (`MYNOS_SMB_PASSWORD`), not in its
  arguments.

## Not now

- SMB 3.x (AES-CMAC signing, encryption) for shares that require
  encryption: mynos-iydl.8. The Synology and Windows accept 2.1.
- Larger reads: fs/1 moves 16 KB a request, each an SMB read (no read
  ahead, no oplocks, no caching).
- WS-Discovery (Windows 10's way of announcing itself): a Windows PC with
  shared folders is reached by its address meanwhile.
- File sizes on i386 stop at 1 GB (OCaml's int), as every fs/1 service's.
