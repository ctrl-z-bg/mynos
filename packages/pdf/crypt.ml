(* Encrypted PDFs (ISO 32000-2, 7.6): the standard security handler,
   revisions 2 to 6. RC4 (40 to 128 bits), AES-128 and AES-256 (CBC),
   with the empty user password or one given: the keys, then each
   string's and stream's decryption. MD5 is the runtime's (Digest);
   RC4, AES, SHA-256 and SHA-384/512 (revision 6's hash) are here, in
   Int32 and Int64 where 32 and 64 bits are needed (31-bit integers on
   i386). *)

(* ---- RC4 ---- *)

let rc4 key data =
  let s = Array.init 256 Fun.id in
  let kl = String.length key in
  if kl = 0 then data
  else begin
    let j = ref 0 in
    for i = 0 to 255 do
      j := (!j + s.(i) + Char.code key.[i mod kl]) land 255;
      let t = s.(i) in s.(i) <- s.(!j); s.(!j) <- t
    done;
    let i = ref 0 and j = ref 0 in
    String.map (fun c ->
        i := (!i + 1) land 255; j := (!j + s.(!i)) land 255;
        let t = s.(!i) in s.(!i) <- s.(!j); s.(!j) <- t;
        Char.unsafe_chr (Char.code c lxor s.((s.(!i) + s.(!j)) land 255))) data
  end

(* ---- AES (FIPS 197) ---- *)

let sbox = Array.make 256 0
let inv_sbox = Array.make 256 0

let () =
  (* the S-box from the field's inverses and the affine map *)
  let p = ref 1 and q = ref 1 in
  let rotl x n = ((x lsl n) lor (x lsr (8 - n))) land 255 in
  let first = ref true in
  while !first || !p <> 1 do
    first := false;
    p := (!p lxor ((!p lsl 1) land 255) lxor (if !p land 0x80 <> 0 then 0x1B else 0)) land 255;
    q := !q lxor (!q lsl 1); q := !q lxor (!q lsl 2); q := !q lxor (!q lsl 4); q := !q land 255;
    if !q land 0x80 <> 0 then q := !q lxor 0x09;
    let x = !q lxor rotl !q 1 lxor rotl !q 2 lxor rotl !q 3 lxor rotl !q 4 in
    sbox.(!p) <- (x lxor 0x63) land 255
  done;
  sbox.(0) <- 0x63;
  Array.iteri (fun i v -> inv_sbox.(v) <- i) sbox

let xtime x = ((x lsl 1) lxor (if x land 0x80 <> 0 then 0x1B else 0)) land 255
let rec gmul a b = if b = 0 then 0 else (if b land 1 <> 0 then a else 0) lxor gmul (xtime a) (b lsr 1)

(* the round keys: 4 (Nr + 1) words of 4 bytes *)
let expand key =
  let nk = String.length key / 4 in
  let nr = nk + 6 in
  let w = Array.make (4 * (nr + 1) * 4) 0 in
  for i = 0 to 4 * nk - 1 do w.(i) <- Char.code key.[i] done;
  let rcon = ref 1 in
  for i = nk to 4 * (nr + 1) - 1 do
    let t = Array.init 4 (fun k -> w.(4 * (i - 1) + k)) in
    let t =
      if i mod nk = 0 then begin
        let r = [| sbox.(t.(1)) lxor !rcon; sbox.(t.(2)); sbox.(t.(3)); sbox.(t.(0)) |] in
        rcon := xtime !rcon; r
      end else if nk > 6 && i mod nk = 4 then Array.map (fun x -> sbox.(x)) t
      else t in
    for k = 0 to 3 do w.(4 * i + k) <- w.(4 * (i - nk) + k) lxor t.(k) done
  done;
  (w, nr)

let encrypt_block (w, nr) (b : int array) =
  let s = Array.copy b in
  let add r = for i = 0 to 15 do s.(i) <- s.(i) lxor w.(16 * r + i) done in
  add 0;
  for r = 1 to nr do
    for i = 0 to 15 do s.(i) <- sbox.(s.(i)) done;
    (* shift rows: row k moves left by k (the state's columns are 4-byte runs) *)
    let t = Array.copy s in
    for c = 0 to 3 do for k = 0 to 3 do s.(4 * c + k) <- t.(4 * ((c + k) mod 4) + k) done done;
    if r < nr then
      for c = 0 to 3 do
        let a0 = s.(4 * c) and a1 = s.(4 * c + 1) and a2 = s.(4 * c + 2) and a3 = s.(4 * c + 3) in
        s.(4 * c) <- xtime a0 lxor (xtime a1 lxor a1) lxor a2 lxor a3;
        s.(4 * c + 1) <- a0 lxor xtime a1 lxor (xtime a2 lxor a2) lxor a3;
        s.(4 * c + 2) <- a0 lxor a1 lxor xtime a2 lxor (xtime a3 lxor a3);
        s.(4 * c + 3) <- (xtime a0 lxor a0) lxor a1 lxor a2 lxor xtime a3
      done;
    add r
  done;
  s

let decrypt_block (w, nr) (b : int array) =
  let s = Array.copy b in
  let add r = for i = 0 to 15 do s.(i) <- s.(i) lxor w.(16 * r + i) done in
  add nr;
  for r = nr - 1 downto 0 do
    let t = Array.copy s in
    for c = 0 to 3 do for k = 0 to 3 do s.(4 * ((c + k) mod 4) + k) <- t.(4 * c + k) done done;
    for i = 0 to 15 do s.(i) <- inv_sbox.(s.(i)) done;
    add r;
    if r > 0 then
      for c = 0 to 3 do
        let a0 = s.(4 * c) and a1 = s.(4 * c + 1) and a2 = s.(4 * c + 2) and a3 = s.(4 * c + 3) in
        s.(4 * c) <- gmul a0 14 lxor gmul a1 11 lxor gmul a2 13 lxor gmul a3 9;
        s.(4 * c + 1) <- gmul a0 9 lxor gmul a1 14 lxor gmul a2 11 lxor gmul a3 13;
        s.(4 * c + 2) <- gmul a0 13 lxor gmul a1 9 lxor gmul a2 14 lxor gmul a3 11;
        s.(4 * c + 3) <- gmul a0 11 lxor gmul a1 13 lxor gmul a2 9 lxor gmul a3 14
      done
  done;
  s

let block s o = Array.init 16 (fun i -> if o + i < String.length s then Char.code s.[o + i] else 0)

(* CBC: the first 16 bytes the IV (or [iv]); PKCS#5 padding removed *)
let aes_cbc_decrypt ?iv ?(unpad = true) key data =
  let k = expand key in
  let iv, start = match iv with Some v -> (block v 0, 0) | None -> (block data 0, 16) in
  let n = (String.length data - start) / 16 in
  let out = Bytes.create (16 * max 0 n) in
  let prev = ref iv in
  for i = 0 to n - 1 do
    let c = block data (start + 16 * i) in
    let p = decrypt_block k c in
    for j = 0 to 15 do Bytes.set out (16 * i + j) (Char.chr (p.(j) lxor !prev.(j))) done;
    prev := c
  done;
  let len = Bytes.length out in
  let len =
    if unpad && len > 0 then (let pad = Char.code (Bytes.get out (len - 1)) in if pad >= 1 && pad <= 16 then len - pad else len)
    else len in
  Bytes.sub_string out 0 (max 0 len)

let aes_cbc_encrypt ~iv key data =
  let k = expand key in
  let n = String.length data / 16 in
  let out = Bytes.create (16 * n) in
  let prev = ref (block iv 0) in
  for i = 0 to n - 1 do
    let p = block data (16 * i) in
    let c = encrypt_block k (Array.init 16 (fun j -> p.(j) lxor !prev.(j))) in
    Array.iteri (fun j v -> Bytes.set out (16 * i + j) (Char.chr v)) c;
    prev := c
  done;
  Bytes.to_string out

(* ---- SHA-256 (Int32) ---- *)

let k256 = Array.map Int32.of_string [|
    "0x428a2f98"; "0x71374491"; "0xb5c0fbcf"; "0xe9b5dba5"; "0x3956c25b"; "0x59f111f1"; "0x923f82a4"; "0xab1c5ed5";
    "0xd807aa98"; "0x12835b01"; "0x243185be"; "0x550c7dc3"; "0x72be5d74"; "0x80deb1fe"; "0x9bdc06a7"; "0xc19bf174";
    "0xe49b69c1"; "0xefbe4786"; "0x0fc19dc6"; "0x240ca1cc"; "0x2de92c6f"; "0x4a7484aa"; "0x5cb0a9dc"; "0x76f988da";
    "0x983e5152"; "0xa831c66d"; "0xb00327c8"; "0xbf597fc7"; "0xc6e00bf3"; "0xd5a79147"; "0x06ca6351"; "0x14292967";
    "0x27b70a85"; "0x2e1b2138"; "0x4d2c6dfc"; "0x53380d13"; "0x650a7354"; "0x766a0abb"; "0x81c2c92e"; "0x92722c85";
    "0xa2bfe8a1"; "0xa81a664b"; "0xc24b8b70"; "0xc76c51a3"; "0xd192e819"; "0xd6990624"; "0xf40e3585"; "0x106aa070";
    "0x19a4c116"; "0x1e376c08"; "0x2748774c"; "0x34b0bcb5"; "0x391c0cb3"; "0x4ed8aa4a"; "0x5b9cca4f"; "0x682e6ff3";
    "0x748f82ee"; "0x78a5636f"; "0x84c87814"; "0x8cc70208"; "0x90befffa"; "0xa4506ceb"; "0xbef9a3f7"; "0xc67178f2" |]

let pad_message data block_len len_bytes =
  let n = String.length data in
  let total = ((n + 1 + len_bytes + block_len - 1) / block_len) * block_len in
  let b = Bytes.make total '\000' in
  Bytes.blit_string data 0 b 0 n;
  Bytes.set b n '\x80';
  (* the length in bits, big-endian, in the last bytes (lengths under 2^28 bytes) *)
  let bits = n * 8 in
  for i = 0 to 3 do Bytes.set b (total - 1 - i) (Char.chr ((bits lsr (8 * i)) land 255)) done;
  b

let sha256 data =
  let open Int32 in
  let h = Array.map of_string [| "0x6a09e667"; "0xbb67ae85"; "0x3c6ef372"; "0xa54ff53a"; "0x510e527f"; "0x9b05688c"; "0x1f83d9ab"; "0x5be0cd19" |] in
  let b = pad_message data 64 8 in
  let rotr x n = logor (shift_right_logical x n) (shift_left x (32 - n)) in
  let w = Array.make 64 0l in
  for blk = 0 to Bytes.length b / 64 - 1 do
    for i = 0 to 15 do
      let o = 64 * blk + 4 * i in
      w.(i) <- logor (shift_left (of_int (Char.code (Bytes.get b o))) 24)
          (of_int ((Char.code (Bytes.get b (o + 1)) lsl 16) lor (Char.code (Bytes.get b (o + 2)) lsl 8) lor Char.code (Bytes.get b (o + 3))))
    done;
    for i = 16 to 63 do
      let s0 = logxor (logxor (rotr w.(i - 15) 7) (rotr w.(i - 15) 18)) (shift_right_logical w.(i - 15) 3) in
      let s1 = logxor (logxor (rotr w.(i - 2) 17) (rotr w.(i - 2) 19)) (shift_right_logical w.(i - 2) 10) in
      w.(i) <- add (add w.(i - 16) s0) (add w.(i - 7) s1)
    done;
    let a = ref h.(0) and bb = ref h.(1) and c = ref h.(2) and d = ref h.(3)
    and e = ref h.(4) and f = ref h.(5) and g = ref h.(6) and hh = ref h.(7) in
    for i = 0 to 63 do
      let s1 = logxor (logxor (rotr !e 6) (rotr !e 11)) (rotr !e 25) in
      let ch = logxor (logand !e !f) (logand (lognot !e) !g) in
      let t1 = add (add (add !hh s1) (add ch k256.(i))) w.(i) in
      let s0 = logxor (logxor (rotr !a 2) (rotr !a 13)) (rotr !a 22) in
      let maj = logxor (logxor (logand !a !bb) (logand !a !c)) (logand !bb !c) in
      let t2 = add s0 maj in
      hh := !g; g := !f; f := !e; e := add !d t1; d := !c; c := !bb; bb := !a; a := add t1 t2
    done;
    h.(0) <- add h.(0) !a; h.(1) <- add h.(1) !bb; h.(2) <- add h.(2) !c; h.(3) <- add h.(3) !d;
    h.(4) <- add h.(4) !e; h.(5) <- add h.(5) !f; h.(6) <- add h.(6) !g; h.(7) <- add h.(7) !hh
  done;
  String.init 32 (fun i -> Char.chr (to_int (logand (shift_right_logical h.(i / 4) (24 - 8 * (i mod 4))) 255l)))

(* ---- SHA-512 and SHA-384 (Int64) ---- *)

let k512 = lazy (Array.map Int64.of_string [|
    "0x428a2f98d728ae22"; "0x7137449123ef65cd"; "0xb5c0fbcfec4d3b2f"; "0xe9b5dba58189dbbc"; "0x3956c25bf348b538";
    "0x59f111f1b605d019"; "0x923f82a4af194f9b"; "0xab1c5ed5da6d8118"; "0xd807aa98a3030242"; "0x12835b0145706fbe";
    "0x243185be4ee4b28c"; "0x550c7dc3d5ffb4e2"; "0x72be5d74f27b896f"; "0x80deb1fe3b1696b1"; "0x9bdc06a725c71235";
    "0xc19bf174cf692694"; "0xe49b69c19ef14ad2"; "0xefbe4786384f25e3"; "0x0fc19dc68b8cd5b5"; "0x240ca1cc77ac9c65";
    "0x2de92c6f592b0275"; "0x4a7484aa6ea6e483"; "0x5cb0a9dcbd41fbd4"; "0x76f988da831153b5"; "0x983e5152ee66dfab";
    "0xa831c66d2db43210"; "0xb00327c898fb213f"; "0xbf597fc7beef0ee4"; "0xc6e00bf33da88fc2"; "0xd5a79147930aa725";
    "0x06ca6351e003826f"; "0x142929670a0e6e70"; "0x27b70a8546d22ffc"; "0x2e1b21385c26c926"; "0x4d2c6dfc5ac42aed";
    "0x53380d139d95b3df"; "0x650a73548baf63de"; "0x766a0abb3c77b2a8"; "0x81c2c92e47edaee6"; "0x92722c851482353b";
    "0xa2bfe8a14cf10364"; "0xa81a664bbc423001"; "0xc24b8b70d0f89791"; "0xc76c51a30654be30"; "0xd192e819d6ef5218";
    "0xd69906245565a910"; "0xf40e35855771202a"; "0x106aa07032bbd1b8"; "0x19a4c116b8d2d0c8"; "0x1e376c085141ab53";
    "0x2748774cdf8eeb99"; "0x34b0bcb5e19b48a8"; "0x391c0cb3c5c95a63"; "0x4ed8aa4ae3418acb"; "0x5b9cca4f7763e373";
    "0x682e6ff3d6b2b8a3"; "0x748f82ee5defb2fc"; "0x78a5636f43172f60"; "0x84c87814a1f0ab72"; "0x8cc702081a6439ec";
    "0x90befffa23631e28"; "0xa4506cebde82bde9"; "0xbef9a3f7b2c67915"; "0xc67178f2e372532b"; "0xca273eceea26619c";
    "0xd186b8c721c0c207"; "0xeada7dd6cde0eb1e"; "0xf57d4f7fee6ed178"; "0x06f067aa72176fba"; "0x0a637dc5a2c898a6";
    "0x113f9804bef90dae"; "0x1b710b35131c471b"; "0x28db77f523047d84"; "0x32caab7b40c72493"; "0x3c9ebe0a15c9bebc";
    "0x431d67c49c100d4c"; "0x4cc5d4becb3e42b6"; "0x597f299cfc657e2a"; "0x5fcb6fab3ad6faec"; "0x6c44198c4a475817" |])

let sha512_gen init out_len data =
  let open Int64 in
  let k = Lazy.force k512 in
  let h = Array.map of_string init in
  let b = pad_message data 128 16 in
  let rotr x n = logor (shift_right_logical x n) (shift_left x (64 - n)) in
  let w = Array.make 80 0L in
  for blk = 0 to Bytes.length b / 128 - 1 do
    for i = 0 to 15 do
      let v = ref 0L in
      for j = 0 to 7 do v := logor (shift_left !v 8) (of_int (Char.code (Bytes.get b (128 * blk + 8 * i + j)))) done;
      w.(i) <- !v
    done;
    for i = 16 to 79 do
      let s0 = logxor (logxor (rotr w.(i - 15) 1) (rotr w.(i - 15) 8)) (shift_right_logical w.(i - 15) 7) in
      let s1 = logxor (logxor (rotr w.(i - 2) 19) (rotr w.(i - 2) 61)) (shift_right_logical w.(i - 2) 6) in
      w.(i) <- add (add w.(i - 16) s0) (add w.(i - 7) s1)
    done;
    let a = ref h.(0) and bb = ref h.(1) and c = ref h.(2) and d = ref h.(3)
    and e = ref h.(4) and f = ref h.(5) and g = ref h.(6) and hh = ref h.(7) in
    for i = 0 to 79 do
      let s1 = logxor (logxor (rotr !e 14) (rotr !e 18)) (rotr !e 41) in
      let ch = logxor (logand !e !f) (logand (lognot !e) !g) in
      let t1 = add (add (add !hh s1) (add ch k.(i))) w.(i) in
      let s0 = logxor (logxor (rotr !a 28) (rotr !a 34)) (rotr !a 39) in
      let maj = logxor (logxor (logand !a !bb) (logand !a !c)) (logand !bb !c) in
      let t2 = add s0 maj in
      hh := !g; g := !f; f := !e; e := add !d t1; d := !c; c := !bb; bb := !a; a := add t1 t2
    done;
    h.(0) <- add h.(0) !a; h.(1) <- add h.(1) !bb; h.(2) <- add h.(2) !c; h.(3) <- add h.(3) !d;
    h.(4) <- add h.(4) !e; h.(5) <- add h.(5) !f; h.(6) <- add h.(6) !g; h.(7) <- add h.(7) !hh
  done;
  String.init out_len (fun i -> Char.chr (to_int (logand (shift_right_logical h.(i / 8) (56 - 8 * (i mod 8))) 255L)))

let sha512 = sha512_gen [| "0x6a09e667f3bcc908"; "0xbb67ae8584caa73b"; "0x3c6ef372fe94f82b"; "0xa54ff53a5f1d36f1";
                           "0x510e527fade682d1"; "0x9b05688c2b3e6c1f"; "0x1f83d9abfb41bd6b"; "0x5be0cd19137e2179" |] 64
let sha384 = sha512_gen [| "0xcbbb9d5dc1059ed8"; "0x629a292a367cd507"; "0x9159015a3070dd17"; "0x152fecd8f70e5939";
                           "0x67332667ffc00b31"; "0x8eb44a8768581511"; "0xdb0c2e0d64f98fa7"; "0x47b5481dbefa4fa4" |] 48

(* ---- the standard security handler ---- *)

let padding = "\x28\xBF\x4E\x5E\x4E\x75\x8A\x41\x64\x00\x4E\x56\xFF\xFA\x01\x08\x2E\x2E\x00\xB6\xD0\x68\x3E\x80\x2F\x0C\xA9\xFE\x64\x53\x69\x7A"

let le32 n = String.init 4 (fun i -> Char.chr ((n asr (8 * i)) land 255))

(* revision 6's hash (algorithm 2.B) *)
let hash_r6 password salt udata =
  let k = ref (sha256 (password ^ salt ^ udata)) in
  let i = ref 0 and last = ref 0 in
  while !i < 64 || !last > !i - 32 do
    let k1 = String.concat "" (List.init 64 (fun _ -> password ^ !k ^ udata)) in
    let e = aes_cbc_encrypt ~iv:(String.sub !k 16 16) (String.sub !k 0 16) k1 in
    let m = ref 0 in
    for j = 0 to 15 do m := !m + Char.code e.[j] done;
    k := (match !m mod 3 with 0 -> sha256 e | 1 -> sha384 e | _ -> sha512 e);
    last := Char.code e.[String.length e - 1];
    incr i
  done;
  String.sub !k 0 32

type method_ = Rc4 | Aes128 | Aes256 | Identity

let install ?(password = "") (f : Pdffile.t) =
  let enc = Pdffile.dict f (Pdfobj.find f.Pdffile.trailer "Encrypt") in
  if enc <> [] && Pdffile.get_name f enc "Filter" = Some "Standard" then begin
    let gs k = match Pdffile.get f enc k with Pdfobj.Str s -> s | _ -> "" in
    let v = Pdffile.get_int f enc "V" 0 and r = Pdffile.get_int f enc "R" 2 in
    let o = gs "O" and u = gs "U" in
    let p = Pdffile.get_int f enc "P" 0 in
    let id = match Pdffile.get f f.Pdffile.trailer "ID" with
      | Pdfobj.Array a when Array.length a > 0 -> (match Pdffile.resolve f a.(0) with Pdfobj.Str s -> s | _ -> "")
      | _ -> "" in
    let encrypt_metadata = match Pdffile.get f enc "EncryptMetadata" with Pdfobj.Bool b -> b | _ -> true in
    (* the methods of strings and streams (crypt filters, V4 and V5) *)
    let cf_method name =
      if name = "Identity" then Identity
      else
        let cf = Pdffile.get_dict f (Pdffile.get_dict f enc "CF") name in
        match Pdffile.get_name f cf "CFM" with
        | Some "AESV2" -> Aes128
        | Some "AESV3" -> Aes256
        | Some "None" -> Identity
        | _ -> Rc4 in
    let stm, str =
      if v >= 4 then
        (cf_method (Option.value (Pdffile.get_name f enc "StmF") ~default:"Identity"),
         cf_method (Option.value (Pdffile.get_name f enc "StrF") ~default:"Identity"))
      else (Rc4, Rc4) in
    let key =
      if r >= 5 then begin
        (* AES-256: the file key from UE, with the user password *)
        let pw = if String.length password > 127 then String.sub password 0 127 else password in
        let hash salt extra = if r = 5 then sha256 (pw ^ salt ^ extra) else hash_r6 pw salt extra in
        if String.length u >= 48 then begin
          let key_salt = String.sub u 40 8 in
          let ue = gs "UE" in
          aes_cbc_decrypt ~iv:(String.make 16 '\000') ~unpad:false (hash key_salt "") ue
        end else ""
      end else begin
        let n = if r = 2 then 5 else Pdffile.get_int f enc "Length" 40 / 8 in
        let n = max 5 (min 16 n) in
        let pw = String.sub (password ^ padding) 0 32 in
        let h = Digest.string (pw ^ o ^ le32 p ^ id ^ (if r >= 4 && not encrypt_metadata then "\xff\xff\xff\xff" else "")) in
        let h = ref (String.sub h 0 n) in
        if r >= 3 then for _ = 1 to 50 do h := String.sub (Digest.string !h) 0 n done;
        !h
      end in
    let object_key m (num, gen) =
      match m with
      | Aes256 -> key
      | _ ->
        let s = key ^ String.init 3 (fun i -> Char.chr ((num lsr (8 * i)) land 255))
                ^ String.init 2 (fun i -> Char.chr ((gen lsr (8 * i)) land 255))
                ^ (if m = Aes128 then "sAlT" else "") in
        String.sub (Digest.string s) 0 (min 16 (String.length key + 5)) in
    let decrypt m obj s =
      match m with
      | Identity -> s
      | Rc4 -> rc4 (object_key m obj) s
      | Aes128 | Aes256 -> if String.length s < 16 then "" else aes_cbc_decrypt (object_key m obj) s in
    f.Pdffile.decrypt_string <- (fun obj s -> decrypt str obj s);
    f.Pdffile.decrypt_stream <- (fun obj d s ->
        match Pdfobj.find d "Type" with
        | Pdfobj.Name "XRef" -> s
        | Pdfobj.Name "Metadata" when not encrypt_metadata -> s
        | _ -> decrypt stm obj s);
    (* what was read before the key was known is read again *)
    Hashtbl.reset f.Pdffile.cache; Hashtbl.reset f.Pdffile.objstms
  end
