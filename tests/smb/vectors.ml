(* The SMB client's crypto and NTLMv2 against the specs' vectors (RFC
   1320, FIPS 180-4, RFC 4231, RFC 2104, [MS-NLMP] 4.2.4): on the host,
   tests/smb/run.sh *)

open Smb_crypto

let bad = ref 0
let check name got want =
  if got = want then Printf.printf "ok    %s\n" name
  else (incr bad; Printf.printf "not ok %s: %s, not %s\n" name got want)

let () =
  check "md4 \"\"" (hex (md4 "")) "31d6cfe0d16ae931b73c59d7e0c089c0";
  check "md4 abc" (hex (md4 "abc")) "a448017aaf21d8525fc10ae87aa6729d";
  check "md4 a-z" (hex (md4 "abcdefghijklmnopqrstuvwxyz")) "d79e1c308aa5bbcdeea8ed63df412da9";
  check "md4 80 digits" (hex (md4 (String.concat "" (List.init 8 (fun _ -> "1234567890")))))
    "e33b4ddc9c38f2199c3e7b164fcc0536";
  check "sha256 abc" (hex (sha256 "abc")) "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
  check "sha256 448 bits" (hex (sha256 "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1";
  check "sha256 a million a" (hex (sha256 (String.make 1_000_000 'a')))
    "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0";
  check "hmac-sha256 (RFC 4231, 2)" (hex (hmac_sha256 "Jefe" "what do ya want for nothing?"))
    "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843";
  check "hmac-sha256 (RFC 4231, 6: a long key)"
    (hex (hmac_sha256 (String.make 131 '\xaa') "Test Using Larger Than Block-Size Key - Hash Key First"))
    "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54";
  check "hmac-md5 (RFC 2104)" (hex (hmac_md5 "Jefe" "what do ya want for nothing?"))
    "750c783e6ab0b503eaa86e310a5db738";
  check "rc4" (hex (rc4 "Key" "Plaintext")) "bbf316e8d940af0ad3";
  check "utf-16le" (hex (utf16le "aé€😀")) "6100e900ac203dd800de";
  check "utf-16le back" (of_utf16le (utf16le "aé€😀")) "aé€😀";
  (* [MS-NLMP] 4.2.4: NTLMv2 *)
  let c = { Ntlm.user = "User"; domain = "Domain"; password = "Password" } in
  check "NTOWFv2" (hex (Ntlm.nt_owf_v2 c)) "0c868a403bfd7a93a3001ef22ef02e3f";
  let av id v = Ntlm.u16 id ^ Ntlm.u16 (String.length v) ^ v in
  let info = av 2 (utf16le "Domain") ^ av 1 (utf16le "Server") ^ av 0 "" in
  let ch = { Ntlm.server_flags = 0xe28a8233l; server_challenge = unhex "0123456789abcdef";
             target_info = info; target_name = "Server" } in
  let nt, lm, base = Ntlm.ntlmv2 c ch ~client_challenge:(String.make 8 '\xaa') ~time:0L in
  check "NTProofStr" (hex (String.sub nt 0 16)) "68cd0ab851e51c96aabc927bebef6a1c";
  check "LMv2" (hex lm) "86c35097ac9cec102554764a57cccc19aaaaaaaaaaaaaaaa";
  check "session base key" (hex base) "8de40ccadbc14a82f15cb0ad0de95ca3";
  check "encrypted session key" (hex (rc4 base (String.make 16 '\x55'))) "c5dad2544fc9799094ce1ce90bc9d03e";
  if !bad > 0 then (Printf.printf "%d failed\n" !bad; exit 1)
