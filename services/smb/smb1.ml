(* An SMB1 client (mynos-iydl.4; [MS-CIFS], [MS-SMB]), the dialect NT LM
   0.12: a fallback for a server that offers nothing newer (an old NAS: the
   owner's D-Link DNS-320), never chosen over SMB2 (smbconnect.ml). The
   login with NTLMv2, in SPNEGO (extended security) or, from a server
   without it, as the two responses of the old session setup. Unicode,
   NT statuses. Not signed: a server that requires SMB1 signing is
   refused (said). *)

open Smb_client

let u8 n = String.make 1 (Char.chr (n land 255))
let u16 n = let b = Bytes.create 2 in Bytes.set_uint16_le b 0 (n land 0xFFFF); Bytes.to_string b
let u32 n = let b = Bytes.create 4 in Bytes.set_int32_le b 0 (Int32.of_int n); Bytes.to_string b
let u64 n = let b = Bytes.create 8 in Bytes.set_int64_le b 0 (Int64.of_int n); Bytes.to_string b
let g16 s o = String.get_uint16_le s o
let g32 s o = Int32.to_int (String.get_int32_le s o)
let g64 s o = Int64.to_int (String.get_int64_le s o)

(* an offset's high 32 bits (none on i386, whose int has 31) *)
let hi32 n = if Sys.int_size > 32 then n asr 32 else 0

let utf16 = Smb_crypto.utf16le
let z16 s = utf16 s ^ "\000\000"                (* NUL-terminated *)

(* commands *)
let create_directory = 0x00 and delete_directory = 0x01 and close_c = 0x04 and delete_c = 0x06
and rename_c = 0x07 and read_andx = 0x2E and write_andx = 0x2F and trans2_c = 0x32
and tree_disconnect = 0x71 and negotiate_c = 0x72 and session_setup = 0x73 and logoff = 0x74
and tree_connect = 0x75 and nt_create = 0xA2

let more_processing = 0xC0000016l
let no_more_files = 0x80000006l

let flags2 = 0x8000 lor 0x4000 lor 0x0800 lor 0x0040 lor 0x0001   (* Unicode, NT status, extended security, long names *)

type conn = {
  t : transport;
  mutable uid : int;
  mutable mid : int;
  mutable max_buf : int;
  server : string;
  mutable flags2 : int;
}

let frame t msg =
  let n = String.length msg in
  t.send ("\x00" ^ String.init 3 (fun i -> Char.chr ((n lsr (8 * (2 - i))) land 255)) ^ msg)

let unframe t =
  let h = t.recv 4 in
  let n = ((Char.code h.[1] land 1) lsl 16) lor (Char.code h.[2] lsl 8) lor Char.code h.[3] in
  t.recv n

(* a request (its words, its bytes), its answer: (status, the whole
   message, its words, its bytes); [bytes] may start with padding the
   caller computed from 32 + 1 + 2 * words + 2 *)
let call ?(tid = 0) c cmd words bytes =
  let mid = c.mid in
  c.mid <- (c.mid + 1) land 0xFFFF;
  if c.mid = 0xFFFF then c.mid <- 1;
  let hdr = "\xffSMB" ^ u8 cmd ^ u32 0 ^ u8 0x18 ^ u16 c.flags2 ^ u16 0 ^ String.make 8 '\000'
            ^ u16 0 ^ u16 tid ^ u16 0xFEFF ^ u16 c.uid ^ u16 mid in
  let wc = String.length words / 2 in
  frame c.t (hdr ^ u8 wc ^ words ^ u16 (String.length bytes) ^ bytes);
  let rec answer () =
    let r = unframe c.t in
    if String.length r < 35 || String.sub r 0 4 <> "\xffSMB" then raise (Error (0xC0000001l, "not an SMB1 answer"));
    if g16 r 30 <> mid then answer ()
    else begin
      let status = String.get_int32_le r 5 in
      let wc = Char.code r.[32] in
      let w = String.sub r 33 (min (2 * wc) (String.length r - 33)) in
      let bo = 33 + 2 * wc in
      let b = if bo + 2 <= String.length r then
          let bc = g16 r bo in String.sub r (bo + 2) (min bc (String.length r - bo - 2)) else "" in
      (status, r, w, b)
    end in
  answer ()

let check what (status, r, w, b) =
  if status <> 0l then raise (Error (status, what)) else (r, w, b)

(* the padding that puts the bytes' next field at an even offset from
   the header, given the words' length and what precedes in the bytes *)
let pad_after ~words ~before = if (32 + 1 + words + 2 + before) land 1 = 1 then "\000" else ""

(* ---- negotiate, login ---- *)

let caps = 0x4 lor 0x8 lor 0x10 lor 0x40 lor 0x4000 lor 0x8000 lor 0x1000 (* Unicode, large files, NT SMBs, NT status, large readx/writex, nt find *)
let caps_ext = Int32.logor (Int32.of_int caps) Int32.min_int          (* | extended security *)

type neg = { ext : bool; challenge : string; blob : string; domain : string; signing_required : bool }

let negotiate c =
  let _, w, b = check "negotiate" (call c negotiate_c "" "\x02NT LM 0.12\000") in
  if String.length w < 34 || g16 w 0 <> 0 then raise (Error (0xC00000BBl, "the server does not speak NT LM 0.12"));
  let mode = Char.code w.[2] in
  c.max_buf <- g32 w 7;
  let server_caps = String.get_int32_le w 19 in
  let ext = Int32.logand server_caps Int32.min_int <> 0l in
  let clen = Char.code w.[33] in
  if ext then
    { ext; challenge = ""; blob = (if String.length b > 16 then String.sub b 16 (String.length b - 16) else "");
      domain = ""; signing_required = mode land 8 <> 0 }
  else
    { ext; challenge = String.sub b 0 (min clen (String.length b));
      blob = ""; domain = (if String.length b > clen then Smb_crypto.of_utf16le (String.sub b clen (String.length b - clen)) else "");
      signing_required = mode land 8 <> 0 }

let native = z16 "MyNOS" ^ z16 "MyNOS"

(* extended security: SPNEGO around NTLMSSP, as SMB2 *)
let setup_ext c blob =
  let words = u8 0xFF ^ u8 0 ^ u16 0 ^ u16 (min 0xFFFF c.max_buf) ^ u16 2 ^ u16 0 ^ u32 0
              ^ u16 (String.length blob) ^ u32 0 ^ Ntlm.i32 caps_ext in
  let pad = pad_after ~words:24 ~before:(String.length blob) in
  let status, r, w, b = call c session_setup words (blob ^ pad ^ native) in
  if status <> 0l && status <> more_processing then raise (Error (status, "logging in"));
  c.uid <- g16 r 28;
  let blen = if String.length w >= 8 then g16 w 6 else 0 in
  (status, (if String.length w >= 6 then g16 w 4 else 0), String.sub b 0 (min blen (String.length b)))

let login_ext c (cr : Ntlm.creds) =
  let status, _, tok = setup_ext c (Spnego.init (Ntlm.negotiate ())) in
  if status <> more_processing then raise (Error (status, "logging in"));
  let auth, _key = Ntlm.authenticate cr (Spnego.token tok) in
  let status, action, _ = setup_ext c (Spnego.resp auth) in
  if status <> 0l then raise (Error (status, "logging in"));
  action land 1 <> 0

(* without extended security: NTLMv2's two responses, against the
   negotiate's challenge ([MS-CIFS] 3.2.4.2.4) *)
let login_old c (n : neg) (cr : Ntlm.creds) =
  let anon = cr.user = "" in
  let lm, nt =
    if anon then ("", "")
    else
      let av id v = Ntlm.u16 id ^ Ntlm.u16 (String.length v) ^ v in
      let info = av 2 (utf16 n.domain) ^ av 0 "" in
      let ch = { Ntlm.server_flags = 0l; server_challenge = n.challenge; target_info = info; target_name = n.domain } in
      let cc = Ntlm.random_bytes 8 in
      let nt, lm, _ = Ntlm.ntlmv2 cr ch ~client_challenge:cc ~time:(Ntlm.now_filetime ()) in
      (lm, nt) in
  let words = u8 0xFF ^ u8 0 ^ u16 0 ^ u16 (min 0xFFFF c.max_buf) ^ u16 2 ^ u16 0 ^ u32 0
              ^ u16 (String.length lm) ^ u16 (String.length nt) ^ u32 0 ^ u32 caps in
  let before = String.length lm + String.length nt in
  let pad = pad_after ~words:26 ~before in
  let domain = if cr.domain = "" then n.domain else cr.domain in
  let status, r, w, _ = call c session_setup words (lm ^ nt ^ pad ^ z16 cr.user ^ z16 domain ^ native) in
  if status <> 0l then raise (Error (status, "logging in"));
  c.uid <- g16 r 28;
  String.length w >= 6 && g16 w 4 land 1 <> 0

(* ---- a tree ---- *)

let tree_connect_tid c share =
  let path = z16 (Printf.sprintf "\\\\%s\\%s" c.server share) in
  (* the password: one NUL byte (user-level security); then the path, even *)
  let words = u8 0xFF ^ u8 0 ^ u16 0 ^ u16 0 ^ u16 1 in
  let r, _, _ = check ("the share " ^ share) (call c tree_connect words ("\000" ^ path ^ "?????\000")) in
  g16 r 24

let nt_create c tid path ~access ~disposition ~options ~attrs =
  let name = z16 (backslashes path) in
  let words = u8 0xFF ^ u8 0 ^ u16 0 ^ u8 0 ^ u16 (String.length name) ^ u32 0 ^ u32 0
              ^ u32 access ^ u64 0 ^ u32 attrs ^ u32 7 ^ u32 disposition ^ u32 options ^ u32 2 ^ u8 0 in
  let _, w, _ = check (if path = "" then "the share's root" else path)
      (call ~tid c nt_create words ("\000" ^ name)) in
  let fid = g16 w 5 and attr = g32 w 43 and eof = g64 w 55 in
  let dir = Char.code w.[67] <> 0 || attr land 0x10 <> 0 in
  (fid, eof, dir)

let close_fid c tid fid = ignore (check "closing" (call ~tid c close_c (u16 fid ^ u32 (-1)) ""))

let chunk c = max 1024 (min 16384 (c.max_buf - 128))

let read_fid c tid fid off n =
  let n = min n (chunk c) in
  let words = u8 0xFF ^ u8 0 ^ u16 0 ^ u16 fid ^ u32 off ^ u16 n ^ u16 n ^ u32 0 ^ u16 0
              ^ u32 (hi32 off) in
  match call ~tid c read_andx words "" with
  | 0xC0000011l, _, _, _ -> ""
  | 0l, r, w, _ ->
    let dlen = g16 w 10 lor (g16 w 14 lsl 16) and doff = g16 w 12 in
    if doff + dlen > String.length r then raise (Error (0xC0000001l, "reading: a short answer"));
    String.sub r doff dlen
  | s, _, _, _ -> raise (Error (s, "reading"))

let write_fid c tid fid off data =
  let data = if String.length data > chunk c then String.sub data 0 (chunk c) else data in
  let n = String.length data in
  let words = u8 0xFF ^ u8 0 ^ u16 0 ^ u16 fid ^ u32 off ^ u32 0 ^ u16 0 ^ u16 0
              ^ u16 (n lsr 16) ^ u16 (n land 0xFFFF) ^ u16 64 ^ u32 (hi32 off) in
  (* the data at 64: 32 + 1 + 28 + 2 = 63, one byte of padding *)
  let _, w, _ = check "writing" (call ~tid c write_andx words ("\000" ^ data)) in
  g16 w 4 lor (g16 w 8 lsl 16)

(* TRANS2: a subcommand's parameters and data, the answer's (joined, if
   it came in parts) *)
let trans2 c tid sub params data =
  let words_len = 30 in
  let start = 32 + 1 + words_len + 2 in
  let pad1 = (4 - start mod 4) mod 4 in
  let poff = start + pad1 in
  let pad2 = (4 - (poff + String.length params) mod 4) mod 4 in
  let doff = poff + String.length params + pad2 in
  let words = u16 (String.length params) ^ u16 (String.length data) ^ u16 1024 ^ u16 (min 65000 (c.max_buf - 512))
              ^ u8 0 ^ u8 0 ^ u16 0 ^ u32 0 ^ u16 0
              ^ u16 (String.length params) ^ u16 poff ^ u16 (String.length data) ^ u16 (if data = "" then 0 else doff)
              ^ u8 1 ^ u8 0 ^ u16 sub in
  let bytes = String.make pad1 '\000' ^ params ^ String.make pad2 '\000' ^ data in
  let status, r, w, _ = call ~tid c trans2_c words bytes in
  if status <> 0l && status <> no_more_files then raise (Error (status, "a query"));
  let tp = g16 w 0 and td = g16 w 2 in
  let p = Buffer.create tp and d = Buffer.create td in
  let add r w =
    let pc = g16 w 6 and po = g16 w 8 and dc = g16 w 12 and dof = g16 w 14 in
    Buffer.add_string p (String.sub r po pc);
    Buffer.add_string d (String.sub r dof dc) in
  add r w;
  while Buffer.length p < tp || Buffer.length d < td do
    let r = unframe c.t in
    let wc = Char.code r.[32] in
    add r (String.sub r 33 (2 * wc))
  done;
  (status, Buffer.contents p, Buffer.contents d)

(* FILE_DIRECTORY_INFO (0x101) entries, as SMB2's *)
let entries buf =
  let out = ref [] and last = ref "" in
  let rec walk o =
    if o + 64 <= String.length buf then begin
      let next = g32 buf o in
      let size = g64 buf (o + 40) and attrs = g32 buf (o + 56) and nlen = g32 buf (o + 60) in
      let name = Smb_crypto.of_utf16le (String.sub buf (o + 64) (min nlen (String.length buf - o - 64))) in
      let name = if String.length name > 0 && name.[String.length name - 1] = '\000' then String.sub name 0 (String.length name - 1) else name in
      last := name;
      if name <> "." && name <> ".." then out := { name; size; dir = attrs land 0x10 <> 0 } :: !out;
      if next > 0 then walk (o + next)
    end in
  walk 0;
  (List.rev !out, !last)

let list_dir c tid path =
  let pat = z16 (backslashes (if path = "" then "*" else path ^ "/*")) in
  let params = u16 0x16 ^ u16 512 ^ u16 0x06 ^ u16 0x0101 ^ u32 0 ^ pat in
  let status, rp, rd = trans2 c tid 1 params "" in
  if status = no_more_files then []
  else begin
    let sid = g16 rp 0 and eos = g16 rp 4 in
    let first, last = entries rd in
    let acc = ref (List.rev first) and eos = ref (eos <> 0) and last = ref last in
    while not !eos do
      let params = u16 sid ^ u16 512 ^ u16 0x0101 ^ u32 0 ^ u16 0x0E ^ z16 !last in
      let status, rp, rd = trans2 c tid 2 params "" in
      if status = no_more_files then eos := true
      else begin
        let more, l = entries rd in
        acc := List.rev_append more !acc;
        last := l;
        eos := g16 rp 2 <> 0 || more = []
      end
    done;
    List.rev !acc
  end

let tree c share =
  let tid = tree_connect_tid c share in
  let disposition = function
    | Open -> 1 | Create -> 2 | Open_or_create -> 3 | Truncate -> 4 | Create_or_truncate -> 5 in
  let open_ path acc disp =
    let access = match acc with
      | Read -> 0x1 lor 0x80 lor 0x20000 lor 0x100000
      | Write -> 0x2 lor 0x4 lor 0x80 lor 0x100 lor 0x100000
      | Read_write -> 0x1 lor 0x2 lor 0x4 lor 0x80 lor 0x100 lor 0x100000 in
    let fid, size, dir = nt_create c tid path ~access ~disposition:(disposition disp) ~options:0x40 ~attrs:0x80 in
    if dir then (close_fid c tid fid; raise (Error (0xC00000BAl, path)));
    { fid = u16 fid; size_known = size } in
  let fid f = g16 f.fid 0 in
  let stat path =
    match nt_create c tid path ~access:0x80 ~disposition:1 ~options:0 ~attrs:0 with
    | f, size, dir ->
      close_fid c tid f;
      let name = match String.rindex_opt path '/' with Some i -> String.sub path (i + 1) (String.length path - i - 1) | None -> path in
      Some { name; size; dir }
    | exception Error ((0xC0000034l | 0xC000003Al | 0xC000000Fl), _) -> None in
  let named cmd what path =
    ignore (check what (call ~tid c cmd (if cmd = delete_c then u16 0x06 else "") ("\x04" ^ z16 (backslashes path)))) in
  { stat;
    list = list_dir c tid;
    open_;
    read = (fun f off n -> read_fid c tid (fid f) off n);
    write = (fun f off d -> write_fid c tid (fid f) off d);
    size = (fun f ->
        let _, _, d = trans2 c tid 7 (u16 (fid f) ^ u16 0x102) "" in
        g64 d 8);
    truncate = (fun f n -> ignore (trans2 c tid 8 (u16 (fid f) ^ u16 0x104 ^ u16 0) (u64 n)));
    close = (fun f -> close_fid c tid (fid f));
    mkdir = named create_directory "making a folder";
    rmdir = named delete_directory "removing a folder";
    remove = named delete_c "removing";
    rename = (fun a b ->
        let old = z16 (backslashes a) in
        (* (bytes: 0x04, the old name, even already: 37 + 1; 0x04, a pad, the new) *)
        ignore (check "renaming" (call ~tid c rename_c (u16 0x16) ("\x04" ^ old ^ "\x04\000" ^ z16 (backslashes b)))));
    space = (fun () ->
        match trans2 c tid 3 (u16 0x103) "" with
        | _, _, d when String.length d >= 24 ->
          let f o = Int64.to_float (String.get_int64_le d o) in
          let unit = Int32.to_float (String.get_int32_le d 16) *. Int32.to_float (String.get_int32_le d 20) /. 1024. in
          let kb x = int_of_float (Float.min (x *. unit) (float max_int)) in
          (kb (f 0), kb (f 8))
        | _ -> (0, 0)
        | exception Error _ -> (0, 0));
    disconnect = (fun () -> try ignore (call ~tid c tree_disconnect "" "") with _ -> ()) }

let shares c () =
  let tid = tree_connect_tid c "IPC$" in
  let f, _, _ = nt_create c tid "\\srvsvc" ~access:(0x1 lor 0x2 lor 0x80 lor 0x100000) ~disposition:1 ~options:0 ~attrs:0 in
  Fun.protect ~finally:(fun () ->
      (try close_fid c tid f with _ -> ());
      (try ignore (call ~tid c tree_disconnect "" "") with _ -> ()))
    (fun () ->
       let p = { Srvsvc.write = (fun d -> ignore (write_fid c tid f 0 d));
                 read = (fun () -> read_fid c tid f 0 4280) } in
       Srvsvc.shares p ~server:c.server)

let login t ~server (cr : Ntlm.creds) =
  let c = { t; uid = 0; mid = 1; max_buf = 16644; server; flags2 } in
  let n = negotiate c in
  if n.signing_required then
    raise (Error (0xC00000BBl, "the server requires SMB1 signing, which MyNOS does not do"));
  let guest =
    if n.ext then login_ext c cr
    else (c.flags2 <- c.flags2 land lnot 0x0800; login_old c n cr) in
  { dialect = "SMB1 (NT LM 0.12)";
    guest;
    connect = tree c;
    shares = shares c;
    logoff = (fun () -> (try ignore (call c logoff (u8 0xFF ^ u8 0 ^ u16 0) "") with _ -> ()); t.close ()) }
