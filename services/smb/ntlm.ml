(* NTLMv2 over NTLMSSP (mynos-iydl.1; [MS-NLMP]): the three messages a
   login is, as SMB's session setup carries them (alone, or wrapped in
   SPNEGO: spnego.ml). NTLMv2 only (LM and NTLMv1 are refused by the
   servers that matter, and are weak); anonymous with an empty user. No
   MIC: the target information is sent back as the server gave it. *)

open Smb_crypto

type creds = { user : string; domain : string; password : string }

let anonymous = { user = ""; domain = ""; password = "" }

let signature = "NTLMSSP\000"

(* the flags (Int32: bits 30 and 31 do not fit i386's int) *)
let negotiate_unicode = 0x1l
let request_target = 0x4l
let negotiate_sign = 0x10l
let negotiate_ntlm = 0x200l
let negotiate_anonymous = 0x800l
let always_sign = 0x8000l
let extended_session_security = 0x80000l
let negotiate_target_info = 0x800000l
let negotiate_version = 0x2000000l
let negotiate_128 = 0x20000000l
let key_exch = 0x40000000l
let negotiate_56 = Int32.min_int                  (* 0x80000000 *)

let ( |: ) = Int32.logor
let ( &: ) = Int32.logand

let flags =
  List.fold_left ( |: ) 0l
    [ negotiate_unicode; request_target; negotiate_sign; negotiate_ntlm; always_sign;
      extended_session_security; negotiate_target_info; negotiate_version;
      negotiate_128; key_exch; negotiate_56 ]

(* the version a Windows 10 sends: 10.0, build 19041, NTLM revision 15 *)
let version = "\x0a\x00\x61\x4a\x00\x00\x00\x0f"

let u16 n = let b = Bytes.create 2 in Bytes.set_uint16_le b 0 n; Bytes.to_string b
let u32 n = let b = Bytes.create 4 in Bytes.set_int32_le b 0 (Int32.of_int n); Bytes.to_string b
let i32 n = let b = Bytes.create 4 in Bytes.set_int32_le b 0 n; Bytes.to_string b
let u64 n = let b = Bytes.create 8 in Bytes.set_int64_le b 0 n; Bytes.to_string b

let negotiate () =
  signature ^ u32 1 ^ i32 flags ^ u16 0 ^ u16 0 ^ u32 0 ^ u16 0 ^ u16 0 ^ u32 0 ^ version

type challenge = {
  server_flags : int32;
  server_challenge : string;
  target_info : string;               (* AV pairs, as the server sent them *)
  target_name : string;
}

exception Bad of string

let field s o =
  let len = String.get_uint16_le s o and off = Int32.to_int (String.get_int32_le s (o + 4)) in
  if off < 0 || off + len > String.length s then raise (Bad "a field outside the message");
  String.sub s off len

let parse_challenge s =
  if String.length s < 48 || String.sub s 0 8 <> signature || String.get_int32_le s 8 <> 2l then
    raise (Bad "not an NTLM challenge");
  { server_flags = String.get_int32_le s 20;
    server_challenge = String.sub s 24 8;
    target_info = field s 40;
    target_name = of_utf16le (field s 12) }

(* an AV pair's value (MsvAvNbComputerName 1, MsvAvNbDomainName 2,
   MsvAvDnsComputerName 3, MsvAvTimestamp 7) *)
let av_pair info id =
  let rec go o =
    if o + 4 > String.length info then None
    else
      let k = String.get_uint16_le info o and n = String.get_uint16_le info (o + 2) in
      if k = 0 then None
      else if k = id && o + 4 + n <= String.length info then Some (String.sub info (o + 4) n)
      else go (o + 4 + n) in
  go 0

let nt_owf_v2 c =
  hmac_md5 (md4 (utf16le c.password)) (utf16le (String.uppercase_ascii c.user ^ c.domain))

(* the response and the session base key, given the client's challenge
   and the time (100 ns since 1601) *)
let ntlmv2 c ch ~client_challenge ~time =
  let key = nt_owf_v2 c in
  let temp = "\x01\x01\x00\x00\x00\x00\x00\x00" ^ u64 time ^ client_challenge ^ u32 0 ^ ch.target_info ^ u32 0 in
  let proof = hmac_md5 key (ch.server_challenge ^ temp) in
  let lm = hmac_md5 key (ch.server_challenge ^ client_challenge) ^ client_challenge in
  (proof ^ temp, lm, hmac_md5 key proof)

let now_filetime () =
  Int64.add 116444736000000000L (Int64.of_float (Unix.gettimeofday () *. 1e7))

(* (seeded from the system's entropy: a client challenge or a session key
   must not repeat from one run to the next) *)
let rng = lazy (Random.State.make_self_init ())
let random_bytes n = let r = Lazy.force rng in String.init n (fun _ -> Char.chr (Random.State.int r 256))

(* the AUTHENTICATE message and the session key (16 bytes; "" for an
   anonymous login, which signs nothing) *)
let authenticate ?(workstation = "MYNOS") ?time ?client_challenge ?exported c chal_msg =
  let ch = parse_challenge chal_msg in
  let anon = c.user = "" in
  let time = match time, av_pair ch.target_info 7 with
    | Some t, _ -> t
    | None, Some ts when String.length ts = 8 -> String.get_int64_le ts 0
    | None, _ -> now_filetime () in
  let client_challenge = match client_challenge with Some cc -> cc | None -> random_bytes 8 in
  let nt, lm, base = if anon then ("", "\000", "") else ntlmv2 c ch ~client_challenge ~time in
  (* with a timestamp from the server, no LMv2 ([MS-NLMP] 3.1.5.1.2) *)
  let lm = if not anon && av_pair ch.target_info 7 <> None then String.make 24 '\000' else lm in
  let fl = (flags &: ch.server_flags) |: negotiate_unicode |: (if anon then negotiate_anonymous else 0l) in
  let fl = if anon then fl &: Int32.lognot key_exch else fl in
  let session_key, enc_key =
    if anon then ("", "")
    else if fl &: key_exch <> 0l then
      let k = match exported with Some k -> k | None -> random_bytes 16 in
      (k, rc4 base k)
    else (base, "") in
  let domain = utf16le c.domain and user = utf16le c.user and ws = utf16le workstation in
  let payload = [ lm; nt; domain; user; ws; enc_key ] in
  let off = ref 72 in                            (* the header: 64, the version: 8 *)
  let fields = Buffer.create 64 in
  List.iter (fun p ->
      Buffer.add_string fields (u16 (String.length p) ^ u16 (String.length p) ^ u32 !off);
      off := !off + String.length p) payload;
  let msg = signature ^ u32 3 ^ Buffer.contents fields ^ i32 fl ^ version ^ String.concat "" payload in
  (msg, session_key)
