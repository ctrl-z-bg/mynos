(* What an SMB client gives smbfs, whatever the dialect (mynos-iydl):
   SMB2 (smb2.ml) or, as a fallback for a server offering nothing else,
   SMB1 (smb1.ml). Paths inside a share use "/" ("" its root); a file is
   the server's handle, opaque. No I/O of its own: the bytes go through a
   [transport], a TCP connection given by the caller (Net in MyNOS, Unix
   in the host's tests). *)

type transport = {
  send : string -> unit;
  recv : int -> string;              (* exactly n bytes, or Closed *)
  close : unit -> unit;
}

exception Closed

(* an answer that is an error: the server's status (NTSTATUS) and what was
   asked *)
exception Error of int32 * string

let status_name = function
  | 0xC000000Fl | 0xC0000034l -> "no such file"
  | 0xC000003Al -> "no such folder on the way"
  | 0xC0000022l -> "access denied"
  | 0xC0000035l -> "it exists already"
  | 0xC00000BAl -> "a folder"
  | 0xC0000103l -> "not a folder"
  | 0xC0000101l -> "the folder is not empty"
  | 0xC000006Dl -> "the user or the password is wrong"
  | 0xC000006El -> "the account is restricted"
  | 0xC0000072l -> "the account is disabled"
  | 0xC00000CCl -> "no such share"
  | 0xC0000043l -> "the file is in use"
  | 0xC000007Fl -> "the disk is full"
  | 0xC00000A2l -> "the share is read-only"
  | 0xC0000203l -> "the user has no session"
  | 0xC000009Al -> "the server is out of resources"
  | 0xC00000BBl -> "the server does not support it"
  | 0xC0000033l -> "a bad name"
  | 0xC0000010l | 0xC0000002l -> "the server does not support it"
  | s -> Printf.sprintf "status 0x%08lx" s

let () =
  Printexc.register_printer (function
      | Error (s, what) -> Some (Printf.sprintf "%s: %s" what (status_name s))
      | _ -> None)

type entry = { name : string; size : int; dir : bool }

(* how a file is opened *)
type access = Read | Write | Read_write
type disposition =
  | Open                    (* it must exist *)
  | Create                  (* it must not *)
  | Open_or_create
  | Truncate                (* it must exist; emptied *)
  | Create_or_truncate

type file = { fid : string; mutable size_known : int }

type tree = {
  stat : string -> entry option;
  list : string -> entry list;
  open_ : string -> access -> disposition -> file;
  read : file -> int -> int -> string;          (* file, offset, at most: "" at the end *)
  write : file -> int -> string -> int;         (* file, offset, data: written *)
  size : file -> int;
  truncate : file -> int -> unit;
  close : file -> unit;
  mkdir : string -> unit;
  rmdir : string -> unit;
  remove : string -> unit;
  rename : string -> string -> unit;
  space : unit -> int * int;                    (* total, free: KB (fs/1's; 0 0 not known) *)
  disconnect : unit -> unit;
}

(* kind: 0 a disk, 1 a printer, 3 IPC; hidden: its name ends in $ or the
   server marks it special (STYPE_SPECIAL) *)
type share = { share : string; kind : int; hidden : bool; comment : string }

type session = {
  dialect : string;                             (* "SMB 2.1", "SMB1 (NT LM 0.12)" *)
  guest : bool;                                 (* the server took us as its guest *)
  connect : string -> tree;                     (* a share by name *)
  shares : unit -> share list;
  logoff : unit -> unit;
}

(* a path inside a share as SMB writes it: backslashes *)
let backslashes p = String.map (fun c -> if c = '/' then '\\' else c) p
