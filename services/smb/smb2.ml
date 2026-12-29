(* An SMB2 client (mynos-iydl.2; [MS-SMB2]): dialects 2.0.2 and 2.1,
   which every server since Windows Vista and Samba 3.5 speaks, the
   Synology and Windows 11 included. A login with NTLMv2 in SPNEGO;
   messages signed (HMAC-SHA256, the session key) when the server asks
   for it, as Windows 11's do. One request at a time, credits asked for
   generously, reads and writes of 64 KB at most (one credit each). Over a
   [Smb_client.transport]: direct TCP, port 445 (4 bytes of length, then
   the message). *)

open Smb_client

let u8 n = String.make 1 (Char.chr (n land 255))
let u16 n = let b = Bytes.create 2 in Bytes.set_uint16_le b 0 n; Bytes.to_string b
let u32 n = let b = Bytes.create 4 in Bytes.set_int32_le b 0 (Int32.of_int n); Bytes.to_string b
let u64 n = let b = Bytes.create 8 in Bytes.set_int64_le b 0 (Int64.of_int n); Bytes.to_string b
let g16 s o = String.get_uint16_le s o
let g32 s o = Int32.to_int (String.get_int32_le s o)
let g64 s o = Int64.to_int (String.get_int64_le s o)

(* commands *)
let negotiate_c = 0 and session_setup_c = 1 and logoff_c = 2 and tree_connect_c = 3
and tree_disconnect_c = 4 and create_c = 5 and close_c = 6 and read_c = 8 and write_c = 9
and query_directory_c = 14 and query_info_c = 16 and set_info_c = 17

(* statuses *)
let ok = 0l
let pending = 0x00000103l
let more_processing = 0xC0000016l
let end_of_file = 0xC0000011l
let no_more_files = 0x80000006l
let buffer_overflow = 0x80000005l

let flag_response = 1 and flag_async = 2 and flag_signed = 8

type conn = {
  t : transport;
  mutable mid : int;                   (* the next message id *)
  mutable session : string;            (* 8 bytes *)
  mutable key : string;                (* signing: "" none *)
  mutable sign : bool;
  mutable dialect : int;
  mutable max_read : int;
  mutable max_write : int;
  server : string;
}

let frame t msg =
  let n = String.length msg in
  t.send ("\x00" ^ String.init 3 (fun i -> Char.chr ((n lsr (8 * (2 - i))) land 255)) ^ msg)

let unframe t =
  let h = t.recv 4 in
  let n = (Char.code h.[1] lsl 16) lor (Char.code h.[2] lsl 8) lor Char.code h.[3] in
  t.recv n

let signature key msg =
  let m = Bytes.of_string msg in
  Bytes.fill m 48 16 '\000';
  String.sub (Smb_crypto.hmac_sha256 key (Bytes.to_string m)) 0 16

(* one request, its answer: (status, header, body); an interim answer
   (pending) waited past *)
let call ?(tree = 0l) c cmd body =
  let mid = c.mid in
  c.mid <- c.mid + 1;
  let sign = c.sign && c.key <> "" && cmd <> negotiate_c && cmd <> session_setup_c in
  let hdr =
    "\xfeSMB" ^ u16 64 ^ u16 1 ^ u32 0 ^ u16 cmd ^ u16 64
    ^ u32 (if sign then flag_signed else 0) ^ u32 0 ^ u64 mid ^ u32 0xFEFF
    ^ Ntlm.i32 tree ^ c.session ^ String.make 16 '\000' in
  let msg = hdr ^ body in
  let msg = if sign then String.sub msg 0 48 ^ signature c.key msg ^ String.sub msg 64 (String.length msg - 64) else msg in
  frame c.t msg;
  let rec answer () =
    let r = unframe c.t in
    if String.length r < 64 || String.sub r 0 4 <> "\xfeSMB" then raise (Error (0xC0000001l, "not an SMB2 answer"));
    let status = String.get_int32_le r 8 and flags = g32 r 16 in
    let rmid = g64 r 24 in
    if flags land flag_async <> 0 && status = pending then answer ()
    else if rmid <> mid then answer ()                       (* (an answer to something else: an oplock break) *)
    else begin
      if c.sign && c.key <> "" && flags land flag_signed <> 0 && signature c.key r <> String.sub r 48 16 then
        raise (Error (0xC000A000l, "a badly signed answer"));
      (status, r, String.sub r 64 (String.length r - 64))
    end in
  answer ()

let check what (status, h, b) =
  if status <> ok then raise (Error (status, what)) else (h, b)

(* ---- negotiate, session ---- *)

let negotiate c =
  let guid = Ntlm.random_bytes 16 in
  let dialects = [ 0x0202; 0x0210 ] in
  let body = u16 36 ^ u16 (List.length dialects) ^ u16 1 ^ u16 0 ^ u32 0 ^ guid ^ u64 0
             ^ String.concat "" (List.map u16 dialects) in
  let _, b = check "negotiate" (call c negotiate_c body) in
  let mode = g16 b 2 in
  c.dialect <- g16 b 4;
  c.max_read <- min 65536 (g32 b 32);
  c.max_write <- min 65536 (g32 b 36);
  c.sign <- mode land 2 <> 0;                                (* signing required *)
  let off = g16 b 56 and len = g16 b 58 in
  if off >= 64 && off - 64 + len <= String.length b then String.sub b (off - 64) len else ""

let session_setup c token =
  let body = u16 25 ^ u8 0 ^ u8 1 ^ u32 0 ^ u32 0 ^ u16 88 ^ u16 (String.length token) ^ u64 0 ^ token in
  let status, h, b = call c session_setup_c body in
  if status <> ok && status <> more_processing then raise (Error (status, "logging in"));
  c.session <- String.sub h 40 8;
  let flags = g16 b 2 and off = g16 b 4 and len = g16 b 6 in
  let tok = if off >= 64 && off - 64 + len <= String.length b then String.sub b (off - 64) len else "" in
  (status, flags, tok)

(* ---- a tree ---- *)

let utf16 = Smb_crypto.utf16le

let tree_connect c share =
  let path = utf16 (Printf.sprintf "\\\\%s\\%s" c.server share) in
  let h, b = check ("the share " ^ share) (call c tree_connect_c (u16 9 ^ u16 0 ^ u16 72 ^ u16 (String.length path) ^ path)) in
  ignore b;
  String.get_int32_le h 36

(* access masks, attributes, dispositions, options *)
let read_data = 0x1 and write_data = 0x2 and append_data = 0x4 and read_ea = 0x8
and read_attributes = 0x80 and write_attributes = 0x100 and delete = 0x10000
and read_control = 0x20000 and synchronize = 0x100000
let attr_directory = 0x10
let directory_file = 0x1 and non_directory_file = 0x40

(* CREATE: the handle and what it says of the file (its size, a folder?) *)
let create c tree path ~access ~disposition ~options ~attrs =
  let name = utf16 (backslashes path) in
  let body =
    u16 57 ^ u8 0 ^ u8 0 ^ u32 2 ^ u64 0 ^ u64 0
    ^ u32 access ^ u32 attrs ^ u32 7 ^ u32 disposition ^ u32 options
    ^ u16 120 ^ u16 (String.length name) ^ u32 0 ^ u32 0
    ^ (if name = "" then "\000" else name) in
  let _, b = check (if path = "" then "the share's root" else path) (call ~tree c create_c body) in
  let fid = String.sub b 64 16 in
  let size = g64 b 48 and dir = g32 b 56 land attr_directory <> 0 in
  (fid, size, dir)

let close_fid c tree fid = ignore (check "closing" (call ~tree c close_c (u16 24 ^ u16 0 ^ u32 0 ^ fid)))

let read_fid c tree fid off len =
  let len = min len c.max_read in
  let body = u16 49 ^ u8 0x50 ^ u8 0 ^ u32 len ^ u64 off ^ fid ^ u32 0 ^ u32 0 ^ u32 0 ^ u16 0 ^ u16 0 ^ "\000" in
  match call ~tree c read_c body with
  | s, _, _ when s = end_of_file -> ""
  | s, _, b when s = ok || s = buffer_overflow ->
    let doff = Char.code b.[2] and dlen = g32 b 4 in
    String.sub b (doff - 64) dlen
  | s, _, _ -> raise (Error (s, "reading"))

let write_fid c tree fid off data =
  let data = if String.length data > c.max_write then String.sub data 0 c.max_write else data in
  let body = u16 49 ^ u16 112 ^ u32 (String.length data) ^ u64 off ^ fid ^ u32 0 ^ u32 0 ^ u16 0 ^ u16 0 ^ u32 0 ^ data in
  let _, b = check "writing" (call ~tree c write_c body) in
  g32 b 4

let set_info c tree fid cls data =
  ignore (check "changing a file"
            (call ~tree c set_info_c (u16 33 ^ u8 1 ^ u8 cls ^ u32 (String.length data) ^ u16 96 ^ u16 0 ^ u32 0 ^ fid ^ data)))

(* FILE_FS_FULL_SIZE_INFORMATION (class 7 of FS info, type 2): the space *)
let fs_space c tree fid =
  let body = u16 41 ^ u8 2 ^ u8 7 ^ u32 4096 ^ u16 0 ^ u16 0 ^ u32 0 ^ u32 0 ^ u32 0 ^ fid in
  match call ~tree c query_info_c body with
  | s, _, b when s = ok ->
    let off = g16 b 2 - 64 in
    let total = Int64.to_float (String.get_int64_le b off)
    and free = Int64.to_float (String.get_int64_le b (off + 16))
    and spu = Int32.to_float (String.get_int32_le b (off + 24))
    and bps = Int32.to_float (String.get_int32_le b (off + 28)) in
    let kb x = int_of_float (Float.min (x *. spu *. bps /. 1024.) (float max_int)) in
    (kb total, kb free)
  | _ -> (0, 0)

(* QUERY_DIRECTORY, FileDirectoryInformation (1), until no more *)
let list_dir c tree path =
  let fid, _, dir = create c tree path ~access:(read_data lor read_attributes lor synchronize)
      ~disposition:1 ~options:directory_file ~attrs:0 in
  if not dir then (close_fid c tree fid; raise (Error (0xC0000103l, path)));
  let pat = utf16 "*" in
  let entries = ref [] in
  let rec more first =
    let body = u16 33 ^ u8 1 ^ u8 (if first then 1 else 0) ^ u32 0 ^ fid ^ u16 96 ^ u16 (String.length pat)
               ^ u32 65536 ^ pat in
    match call ~tree c query_directory_c body with
    | s, _, _ when s = no_more_files -> ()
    | s, _, b when s = ok ->
      let off = g16 b 2 - 64 and len = g32 b 4 in
      let buf = String.sub b off len in
      let rec walk o =
        let next = g32 buf o in
        let size = g64 buf (o + 40) and attrs = g32 buf (o + 56) and nlen = g32 buf (o + 60) in
        let name = Smb_crypto.of_utf16le (String.sub buf (o + 64) nlen) in
        if name <> "." && name <> ".." then
          entries := { name; size; dir = attrs land attr_directory <> 0 } :: !entries;
        if next > 0 && o + next < String.length buf then walk (o + next) in
      if len > 0 then walk 0;
      more false
    | s, _, _ -> close_fid c tree fid; raise (Error (s, path)) in
  (try more true with e -> (try close_fid c tree fid with _ -> ()); raise e);
  close_fid c tree fid;
  List.rev !entries

let tree c share =
  let tree = tree_connect c share in
  let disposition = function
    | Open -> 1 | Create -> 2 | Open_or_create -> 3 | Truncate -> 4 | Create_or_truncate -> 5 in
  let open_ path acc disp =
    let access = match acc with
      | Read -> read_data lor read_attributes lor read_ea lor read_control lor synchronize
      | Write -> write_data lor append_data lor read_attributes lor write_attributes lor synchronize
      | Read_write -> read_data lor write_data lor append_data lor read_attributes lor write_attributes lor synchronize in
    let fid, size, dir = create c tree path ~access ~disposition:(disposition disp) ~options:0 ~attrs:0x80 in
    if dir then (close_fid c tree fid; raise (Error (0xC00000BAl, path)));
    { fid; size_known = size } in
  let stat path =
    match create c tree path ~access:read_attributes ~disposition:1 ~options:0 ~attrs:0 with
    | fid, size, dir ->
      close_fid c tree fid;
      let name = match String.rindex_opt path '/' with Some i -> String.sub path (i + 1) (String.length path - i - 1) | None -> path in
      Some { name; size; dir }
    | exception Error ((0xC0000034l | 0xC000003Al | 0xC000000Fl), _) -> None in
  (* removed: FileDispositionInformation (13), which refuses a folder not
     empty (delete-on-close at the open would leave it quietly) *)
  let gone path ~dir =
    let fid, _, _ = create c tree path ~access:(delete lor read_attributes lor synchronize) ~disposition:1
        ~options:(if dir then directory_file else non_directory_file) ~attrs:0 in
    Fun.protect ~finally:(fun () -> close_fid c tree fid) (fun () -> set_info c tree fid 13 "\001") in
  let size f =
    (* FileStandardInformation (5): its EndOfFile *)
    let body = u16 41 ^ u8 1 ^ u8 5 ^ u32 4096 ^ u16 0 ^ u16 0 ^ u32 0 ^ u32 0 ^ u32 0 ^ f.fid in
    let _, b = check "a file's size" (call ~tree c query_info_c body) in
    g64 b (g16 b 2 - 64 + 8) in
  { stat;
    list = list_dir c tree;
    open_;
    read = (fun f off n -> read_fid c tree f.fid off n);
    write = (fun f off d -> write_fid c tree f.fid off d);
    size;
    truncate = (fun f n -> set_info c tree f.fid 20 (u64 n));
    close = (fun f -> close_fid c tree f.fid);
    mkdir = (fun path ->
        let fid, _, _ = create c tree path ~access:(read_attributes lor synchronize) ~disposition:2
            ~options:directory_file ~attrs:attr_directory in
        close_fid c tree fid);
    rmdir = (fun path -> gone path ~dir:true);
    remove = (fun path -> gone path ~dir:false);
    rename = (fun a b ->
        let fid, _, _ = create c tree a ~access:(delete lor read_attributes lor synchronize) ~disposition:1
            ~options:0 ~attrs:0 in
        let name = utf16 (backslashes b) in
        Fun.protect ~finally:(fun () -> close_fid c tree fid) (fun () ->
            set_info c tree fid 10 (u8 0 ^ String.make 7 '\000' ^ u64 0 ^ u32 (String.length name) ^ name)));
    space = (fun () ->
        match create c tree "" ~access:(read_attributes lor synchronize) ~disposition:1 ~options:0 ~attrs:0 with
        | fid, _, _ -> let s = fs_space c tree fid in close_fid c tree fid; s
        | exception Error _ -> (0, 0));
    disconnect = (fun () -> try ignore (call ~tree c tree_disconnect_c (u16 4 ^ u16 0)) with _ -> ()) }

(* the named pipe \srvsvc of IPC$, for Srvsvc *)
let shares c () =
  let tree = tree_connect c "IPC$" in
  let fid, _, _ = create c tree "srvsvc" ~access:(read_data lor write_data lor read_attributes lor synchronize)
      ~disposition:1 ~options:0 ~attrs:0 in
  Fun.protect ~finally:(fun () ->
      (try close_fid c tree fid with _ -> ());
      (try ignore (call ~tree c tree_disconnect_c (u16 4 ^ u16 0)) with _ -> ()))
    (fun () ->
       let p = { Srvsvc.write = (fun d -> ignore (write_fid c tree fid 0 d));
                 read = (fun () -> read_fid c tree fid 0 4280) } in
       Srvsvc.shares p ~server:c.server)

(* a session: negotiated, logged in (anonymous with an empty user) *)
let login t ~server (cr : Ntlm.creds) =
  let c = { t; mid = 0; session = String.make 8 '\000'; key = ""; sign = false; dialect = 0;
            max_read = 65536; max_write = 65536; server } in
  ignore (negotiate c);
  let neg = Ntlm.negotiate () in
  let status, _, tok = session_setup c (Spnego.init neg) in
  if status <> more_processing then raise (Error (status, "logging in"));
  let chal = Spnego.token tok in
  let auth, key = Ntlm.authenticate cr chal in
  let status, flags, _ = session_setup c (Spnego.resp auth) in
  if status <> ok then raise (Error (status, "logging in"));
  let guest = flags land 3 <> 0 in                        (* IS_GUEST, IS_NULL: nothing signed *)
  if not guest then c.key <- key;
  if guest then c.sign <- false;
  { dialect = (match c.dialect with 0x0202 -> "SMB 2.0.2" | 0x0210 -> "SMB 2.1" | d -> Printf.sprintf "SMB2 0x%04x" d);
    guest;
    connect = tree c;
    shares = shares c;
    logoff = (fun () -> (try ignore (call c logoff_c (u16 4 ^ u16 0)) with _ -> ()); t.close ()) }
