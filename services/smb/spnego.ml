(* SPNEGO (RFC 4178) around NTLMSSP, as SMB's session setup carries a
   login (mynos-iydl.2): the first token a NegTokenInit offering NTLMSSP
   alone, the next a NegTokenResp; the server's answers NegTokenResp, whose
   responseToken is NTLMSSP's. DER, the few shapes needed. *)

let ntlmssp_oid = "\x2b\x06\x01\x04\x01\x82\x37\x02\x02\x0a"      (* 1.3.6.1.4.1.311.2.2.10 *)
let spnego_oid = "\x2b\x06\x01\x05\x05\x02"                        (* 1.3.6.1.5.5.2 *)

let len n =
  if n < 0x80 then String.make 1 (Char.chr n)
  else if n < 0x100 then "\x81" ^ String.make 1 (Char.chr n)
  else if n < 0x10000 then "\x82" ^ String.init 2 (fun i -> Char.chr ((n lsr (8 * (1 - i))) land 255))
  else "\x83" ^ String.init 3 (fun i -> Char.chr ((n lsr (8 * (2 - i))) land 255))

let tlv tag body = String.make 1 (Char.chr tag) ^ len (String.length body) ^ body

(* the first: [APPLICATION 0] { spnego, [0] NegTokenInit { [0] mechTypes, [2] mechToken } } *)
let init token =
  tlv 0x60 (tlv 0x06 spnego_oid
            ^ tlv 0xa0 (tlv 0x30 (tlv 0xa0 (tlv 0x30 (tlv 0x06 ntlmssp_oid))
                                  ^ tlv 0xa2 (tlv 0x04 token))))

(* the next: [1] NegTokenResp { [2] responseToken } *)
let resp token = tlv 0xa1 (tlv 0x30 (tlv 0xa2 (tlv 0x04 token)))

exception Bad of string

(* a TLV at [o]: its tag, where its body starts, its length *)
let read s o =
  if o + 2 > String.length s then raise (Bad "cut");
  let tag = Char.code s.[o] and l = Char.code s.[o + 1] in
  let body, n =
    if l < 0x80 then (o + 2, l)
    else begin
      let k = l land 0x7f in
      if k = 0 || k > 3 || o + 2 + k > String.length s then raise (Bad "a length");
      let n = ref 0 in
      for i = 0 to k - 1 do n := (!n lsl 8) lor Char.code s.[o + 2 + i] done;
      (o + 2 + k, !n)
    end in
  if body + n > String.length s then raise (Bad "cut");
  (tag, body, n)

(* the NTLMSSP token in a server's answer: a NegTokenResp's
   responseToken ([2]), or NTLMSSP itself (a server answering raw);
   "" when there is none (the last answer, accept-completed) *)
let token s =
  if String.length s >= 8 && String.sub s 0 8 = Ntlm.signature then s
  else if s = "" then ""
  else begin
    let tag, b, n = read s 0 in
    if tag <> 0xa1 then raise (Bad "not a NegTokenResp");
    let tag, b, n = if tag = 0xa1 then read s b else (tag, b, n) in
    if tag <> 0x30 then raise (Bad "not a sequence");
    let stop = b + n in
    let rec fields o =
      if o >= stop then ""
      else
        let t, fb, fn = read s o in
        if t = 0xa2 then (let t, ob, on = read s fb in if t <> 0x04 then raise (Bad "not an octet string"); String.sub s ob on)
        else fields (fb + fn) in
    fields b
  end

(* a NegTokenResp's negState ([0] ENUMERATED): 0 accept-completed, 1
   accept-incomplete, 2 reject; None if not given *)
let state s =
  if s = "" || (String.length s >= 8 && String.sub s 0 8 = Ntlm.signature) then None
  else
    match read s 0 with
    | 0xa1, b, _ ->
      let _, b, n = read s b in
      let rec go o =
        if o >= b + n then None
        else
          let t, fb, fn = read s o in
          if t = 0xa0 then (let _, eb, _ = read s fb in Some (Char.code s.[eb])) else go (fb + fn) in
      go b
    | _ -> None
    | exception Bad _ -> None
