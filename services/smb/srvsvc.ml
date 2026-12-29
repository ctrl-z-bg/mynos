(* A server's shares (mynos-iydl.3): srvsvc's NetrShareEnum, level 1
   ([MS-SRVS] 3.1.4.8), over DCE/RPC (connection-oriented, [C706] 12) on
   the named pipe \srvsvc of the share IPC$: a bind, then one request,
   NDR-encoded; its answer in one fragment or several. The pipe is the
   caller's (SMB2 or SMB1): what is written to it, what is read. *)

type pipe = { write : string -> unit; read : unit -> string }

exception Bad of string

let u16 n = let b = Bytes.create 2 in Bytes.set_uint16_le b 0 n; Bytes.to_string b
let u32 n = let b = Bytes.create 4 in Bytes.set_int32_le b 0 (Int32.of_int n); Bytes.to_string b

(* a UUID as DCE writes it: its first three fields little-endian *)
let uuid s =
  let h = String.concat "" (String.split_on_char '-' s) in
  let b = Smb_crypto.unhex h in
  let rev a = String.init (String.length a) (fun i -> a.[String.length a - 1 - i]) in
  rev (String.sub b 0 4) ^ rev (String.sub b 4 2) ^ rev (String.sub b 6 2) ^ String.sub b 8 8

let srvsvc = uuid "4b324fc8-1670-01d3-1278-5a47bf6ee188"
let ndr = uuid "8a885d04-1ceb-11c9-9fe8-08002b104860"

(* a PDU: version 5.0, its type, first and last fragment, little-endian *)
let pdu ptype call_id body =
  "\x05\x00" ^ String.make 1 (Char.chr ptype) ^ "\x03" ^ "\x10\x00\x00\x00"
  ^ u16 (16 + String.length body) ^ u16 0 ^ u32 call_id ^ body

let bind =
  pdu 11 1 (u16 4280 ^ u16 4280 ^ u32 0
            ^ "\x01\x00\x00\x00"                       (* one context *)
            ^ u16 0 ^ "\x01\x00"                       (* its id, one transfer syntax *)
            ^ srvsvc ^ u16 3 ^ u16 0
            ^ ndr ^ u32 2)

(* NDR: a conformant varying string of UTF-16, its NUL counted, padded to 4 *)
let ndr_string s =
  let u = Smb_crypto.utf16le s ^ "\000\000" in
  let n = String.length u / 2 in
  let body = u32 n ^ u32 0 ^ u32 n ^ u in
  body ^ String.make ((4 - String.length body mod 4) mod 4) '\000'

let enum_request server =
  let stub =
    u32 0x20000 ^ ndr_string ("\\\\" ^ server)          (* ServerName: a unique pointer *)
    ^ u32 1 ^ u32 1 ^ u32 0x20004                      (* level 1; the union's level, its container *)
    ^ u32 0 ^ u32 0                                    (* EntriesRead, Buffer: null *)
    ^ u32 (-1)                                         (* PreferedMaximumLength: all *)
    ^ u32 0x20008 ^ u32 0 in                           (* ResumeHandle: 0 *)
  pdu 0 2 (u32 (String.length stub) ^ u16 0 ^ u16 15 ^ stub)

(* the stub data of a response, its fragments joined *)
let response p =
  let buf = Buffer.create 1024 in
  let pending = ref "" in
  let rec fragments () =
    while String.length !pending < 16 do
      let d = p.read () in
      if d = "" then raise (Bad "the pipe ended");
      pending := !pending ^ d
    done;
    let s = !pending in
    let flen = String.get_uint16_le s 8 in
    while String.length !pending < flen do
      let d = p.read () in
      if d = "" then raise (Bad "the pipe ended");
      pending := !pending ^ d
    done;
    let s = !pending in
    let frag = String.sub s 0 flen in
    pending := String.sub s flen (String.length s - flen);
    (match Char.code frag.[2] with
     | 2 -> Buffer.add_string buf (String.sub frag 24 (flen - 24))         (* response *)
     | 3 -> raise (Bad (Printf.sprintf "fault 0x%08lx" (String.get_int32_le frag 24)))
     | 12 -> ()                                                           (* bind_ack: no stub *)
     | 13 -> raise (Bad "the bind was refused")
     | t -> raise (Bad (Printf.sprintf "a PDU of type %d" t)));
    if Char.code frag.[3] land 2 = 0 then fragments () in
  fragments ();
  Buffer.contents buf

(* the stub of NetrShareEnum's answer: level 1's entries *)
let parse_enum s =
  let o = ref 0 in
  let get32 () =
    if !o + 4 > String.length s then raise (Bad "cut");
    let v = Int32.to_int (String.get_int32_le s !o) in o := !o + 4; v in
  let get32l () =
    if !o + 4 > String.length s then raise (Bad "cut");
    let v = String.get_int32_le s !o in o := !o + 4; v in
  let str () =
    let _max = get32 () in
    let _off = get32 () in
    let n = get32 () in
    if !o + 2 * n > String.length s then raise (Bad "cut");
    let u = String.sub s !o (2 * n) in
    o := !o + 2 * n;
    o := (!o + 3) land lnot 3;
    let t = Smb_crypto.of_utf16le u in
    if String.length t > 0 && t.[String.length t - 1] = '\000' then String.sub t 0 (String.length t - 1) else t in
  let level = get32 () in
  if level <> 1 then raise (Bad "not level 1");
  ignore (get32 ());                                   (* the union's level *)
  let cptr = get32 () in
  if cptr = 0 then []
  else begin
    let count = get32 () in
    let bptr = get32 () in
    if bptr = 0 || count = 0 then []
    else begin
      ignore (get32 ());                               (* the array's max count *)
      let fixed = List.init count (fun _ ->
          let np = get32 () in
          let ty = get32l () in
          let rp = get32 () in
          (np, ty, rp)) in
      List.map (fun (np, ty, rp) ->
          let name = if np <> 0 then str () else "" in
          let comment = if rp <> 0 then str () else "" in
          let kind = Int32.to_int (Int32.logand ty 0xFFFFl) in
          let special = Int32.logand ty Int32.min_int <> 0l in
          { Smb_client.share = name; kind; comment;
            hidden = special || (name <> "" && name.[String.length name - 1] = '$') }) fixed
    end
  end

let shares p ~server =
  p.write bind;
  ignore (response p);
  p.write (enum_request server);
  parse_enum (response p)
