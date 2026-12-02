(* Brotli (RFC 7932): a decoder, written from the RFC. Meta-blocks
   (uncompressed, metadata, compressed), prefix codes (simple and complex),
   block types and counts, context modes and maps, the insert-and-copy
   commands, distances (the last four, direct, postfix), the static
   dictionary and its transforms (Brotli_data, from the reference
   implementation's tables). WOFF2's fonts, Content-Encoding: br. *)

exception Error of string
let fail fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

(* ---- bits, least significant first ---- *)
type reader = { s : string; mutable pos : int; mutable bit : int }

let bit r =
  if r.pos >= String.length r.s then fail "brotli: the data ends early";
  let b = (Char.code r.s.[r.pos] lsr r.bit) land 1 in
  r.bit <- r.bit + 1;
  if r.bit = 8 then (r.bit <- 0; r.pos <- r.pos + 1);
  b

let bits r n =
  let v = ref 0 in
  for i = 0 to n - 1 do v := !v lor (bit r lsl i) done;
  !v

let align r = if r.bit <> 0 then (r.bit <- 0; r.pos <- r.pos + 1)

(* ---- prefix codes (canonical, as DEFLATE's: a code's bits from its most
   significant) ---- *)
type code = {
  counts : int array;      (* codes of each length, 0-15 *)
  symbols : int array;     (* by length, then by value *)
  single : int option;     (* one symbol: no bits *)
}

let code_of_lengths lengths =
  let n = Array.length lengths in
  let used = ref [] in
  Array.iteri (fun i l -> if l > 0 then used := i :: !used) lengths;
  match !used with
  | [ s ] -> { counts = [||]; symbols = [||]; single = Some s }
  | [] -> fail "brotli: a prefix code without symbols"
  | _ ->
    let counts = Array.make 16 0 in
    Array.iter (fun l -> counts.(l) <- counts.(l) + 1) lengths;
    counts.(0) <- 0;
    let offs = Array.make 16 0 in
    for l = 1 to 15 do offs.(l) <- offs.(l - 1) + counts.(l - 1) done;
    let symbols = Array.make (Array.fold_left ( + ) 0 counts) 0 in
    for i = 0 to n - 1 do
      let l = lengths.(i) in
      if l > 0 then (symbols.(offs.(l)) <- i; offs.(l) <- offs.(l) + 1)
    done;
    { counts; symbols; single = None }

let decode r c =
  match c.single with
  | Some s -> s
  | None ->
    let code = ref 0 and first = ref 0 and index = ref 0 and result = ref (-1) and len = ref 1 in
    while !result < 0 do
      if !len > 15 then fail "brotli: a bad prefix code";
      code := !code lor bit r;
      let count = c.counts.(!len) in
      if !code - count < !first then result := c.symbols.(!index + (!code - !first))
      else begin
        index := !index + count;
        first := (!first + count) lsl 1;
        code := !code lsl 1;
        incr len
      end
    done;
    !result

(* the code-length code's lengths are read with this fixed code (§3.5) *)
let cl_len = [| 2; 2; 2; 3; 2; 2; 2; 4; 2; 2; 2; 3; 2; 2; 2; 4 |]
let cl_val = [| 0; 4; 3; 2; 0; 4; 3; 1; 0; 4; 3; 2; 0; 4; 3; 5 |]
let cl_order = [| 1; 2; 3; 4; 0; 5; 17; 6; 16; 7; 8; 9; 10; 11; 12; 13; 14; 15 |]

let peek4 r =
  (* up to 4 bits ahead, without consuming *)
  let save_pos = r.pos and save_bit = r.bit in
  let v = ref 0 in
  (try for i = 0 to 3 do v := !v lor (bit r lsl i) done with Error _ -> ());
  r.pos <- save_pos; r.bit <- save_bit;
  !v

(* a prefix code over [alphabet] symbols (§3.4, §3.5) *)
let read_code r alphabet =
  let hskip = bits r 2 in
  if hskip = 1 then begin
    (* simple *)
    let nsym = bits r 2 + 1 in
    let width = let rec w k = if (1 lsl k) >= alphabet then k else w (k + 1) in max 1 (w 0) in
    let width = if alphabet <= 1 then 0 else width in
    let syms = Array.init nsym (fun _ -> bits r width) in
    Array.iter (fun s -> if s >= alphabet then fail "brotli: a symbol past the alphabet") syms;
    let lengths = Array.make alphabet 0 in
    let set s l = if lengths.(s) <> 0 then fail "brotli: a symbol twice" else lengths.(s) <- l in
    (match nsym with
     | 1 -> set syms.(0) 1
     | 2 -> set syms.(0) 1; set syms.(1) 1
     | 3 -> set syms.(0) 1; set syms.(1) 2; set syms.(2) 2
     | _ ->
       if bit r = 0 then Array.iter (fun s -> set s 2) syms
       else (set syms.(0) 1; set syms.(1) 2; set syms.(2) 3; set syms.(3) 3));
    code_of_lengths lengths
  end else begin
    (* complex: the code lengths' code, then the code lengths *)
    let cl = Array.make 18 0 in
    let space = ref 32 and nonzero = ref 0 in
    let i = ref hskip in
    while !i < 18 && !space > 0 do
      let p = peek4 r in
      ignore (bits r cl_len.(p));
      let v = cl_val.(p) in
      cl.(cl_order.(!i)) <- v;
      if v <> 0 then (space := !space - (32 lsr v); incr nonzero);
      incr i
    done;
    if !nonzero <> 1 && !space <> 0 then fail "brotli: a bad code length code";
    let clc = code_of_lengths cl in
    let lengths = Array.make alphabet 0 in
    let symbol = ref 0 and prev = ref 8 and repeat = ref 0 and repeat_len = ref 0 and space = ref 32768 in
    while !symbol < alphabet && !space > 0 do
      let p = decode r clc in
      if p < 16 then begin
        repeat := 0;
        lengths.(!symbol) <- p;
        if p <> 0 then (prev := p; space := !space - (32768 lsr p));
        incr symbol
      end else begin
        let extra = if p = 16 then 2 else 3 in
        let new_len = if p = 16 then !prev else 0 in
        if !repeat_len <> new_len then (repeat := 0; repeat_len := new_len);
        let old = !repeat in
        if !repeat > 0 then repeat := (!repeat - 2) lsl extra;
        repeat := !repeat + bits r extra + 3;
        let delta = !repeat - old in
        if !symbol + delta > alphabet then fail "brotli: code lengths past the alphabet";
        for k = 0 to delta - 1 do lengths.(!symbol + k) <- !repeat_len done;
        symbol := !symbol + delta;
        if !repeat_len <> 0 then space := !space - (delta lsl (15 - !repeat_len))
      end
    done;
    if !space <> 0 then fail "brotli: code lengths that do not fill the code";
    code_of_lengths lengths
  end

(* ---- numbers ---- *)
let var_uint8 r =
  if bit r = 0 then 0
  else let n = bits r 3 in if n = 0 then 1 else (1 lsl n) + bits r n

let block_len_base = [| 1; 5; 9; 13; 17; 25; 33; 41; 49; 65; 81; 97; 113; 145; 177; 209; 241; 305; 369; 497;
                        753; 1265; 2289; 4337; 8433; 16625 |]
let block_len_extra = [| 2; 2; 2; 2; 3; 3; 3; 3; 4; 4; 4; 4; 5; 5; 5; 5; 6; 6; 7; 8; 9; 10; 11; 12; 13; 24 |]
let insert_base = [| 0; 1; 2; 3; 4; 5; 6; 8; 10; 14; 18; 26; 34; 50; 66; 98; 130; 194; 322; 578; 1090; 2114; 6210; 22594 |]
let insert_extra = [| 0; 0; 0; 0; 0; 0; 1; 1; 2; 2; 3; 3; 4; 4; 5; 5; 6; 7; 8; 9; 10; 12; 14; 24 |]
let copy_base = [| 2; 3; 4; 5; 6; 7; 8; 9; 10; 12; 14; 18; 22; 30; 38; 54; 70; 102; 134; 198; 326; 582; 1094; 2118 |]
let copy_extra = [| 0; 0; 0; 0; 0; 0; 0; 0; 1; 1; 2; 2; 3; 3; 4; 4; 5; 5; 6; 7; 8; 9; 10; 24 |]
(* an insert-and-copy symbol's group (of 64): insert and copy code bases;
   the first two use the last distance *)
let ic_insert = [| 0; 0; 0; 0; 8; 8; 0; 16; 8; 16; 16 |]
let ic_copy = [| 0; 8; 0; 8; 0; 8; 16; 0; 16; 8; 16 |]

(* the dictionary's words: bits of an index by length, their offsets *)
let ndbits = [| 0; 0; 0; 0; 10; 10; 11; 11; 10; 10; 10; 10; 10; 9; 9; 8; 7; 7; 8; 7; 7; 6; 6; 5; 5 |]
let doffset =
  let a = Array.make 25 0 in
  for l = 4 to 23 do a.(l + 1) <- a.(l) + l * (1 lsl ndbits.(l)) done;
  a

(* a word transformed (§8, Appendix B): prefix, the word (some first or
   last bytes omitted, upper-cased), suffix *)
let transform word t =
  let prefix, kind, suffix = Brotli_data.transforms.(t) in
  let n = String.length word in
  let w =
    if kind >= 1 && kind <= 9 then String.sub word 0 (max 0 (n - kind))
    else if kind >= 12 && kind <= 20 then (let k = kind - 11 in if k >= n then "" else String.sub word k (n - k))
    else word in
  let w = Bytes.of_string w in
  let upper i =
    let c = Char.code (Bytes.get w i) in
    if c < 0xc0 then begin
      if c >= 97 && c <= 122 then Bytes.set w i (Char.chr (c lxor 32));
      1
    end else if c < 0xe0 then begin
      if i + 1 < Bytes.length w then Bytes.set w (i + 1) (Char.chr (Char.code (Bytes.get w (i + 1)) lxor 32));
      2
    end else begin
      if i + 2 < Bytes.length w then Bytes.set w (i + 2) (Char.chr (Char.code (Bytes.get w (i + 2)) lxor 5));
      3
    end in
  if kind = 10 && Bytes.length w > 0 then ignore (upper 0)
  else if kind = 11 then begin
    let i = ref 0 in
    while !i < Bytes.length w do i := !i + upper !i done
  end;
  prefix ^ Bytes.to_string w ^ suffix

(* ---- the stream ---- *)
let decompress ?(limit = 256 * 1024 * 1024) (s : string) =
  let r = { s; pos = 0; bit = 0 } in
  let out = Buffer.create (4 * String.length s + 64) in
  (* the window size (§9.1) *)
  let wbits =
    if bit r = 0 then 16
    else begin
      let n = bits r 3 in
      if n <> 0 then 17 + n
      else begin
        let m = bits r 3 in
        if m = 1 then fail "brotli: a large window (not RFC 7932's)"
        else if m <> 0 then 8 + m else 17
      end
    end in
  let max_backward = (1 lsl wbits) - 16 in
  (* the last four distances, the last one first *)
  let dist = [| 16; 15; 11; 4 |] and dist_i = ref 3 in
  let last_dist k = dist.((!dist_i - k + 4) land 3) in
  let push_dist d = dist_i := (!dist_i + 1) land 3; dist.(!dist_i) <- d in
  let byte k = let n = Buffer.length out in if n - k >= 0 then Char.code (Buffer.nth out (n - k)) else 0 in
  let finished = ref false in
  while not !finished do
    let is_last = bit r = 1 in
    if is_last && bit r = 1 then finished := true
    else begin
      let mnibbles = match bits r 2 with 3 -> 0 | k -> k + 4 in
      if mnibbles = 0 then begin
        (* metadata: skipped *)
        if bit r <> 0 then fail "brotli: a reserved bit set";
        let nbytes = bits r 2 in
        let len = if nbytes = 0 then 0 else (let v = bits r (8 * nbytes) in v + 1) in
        align r;
        r.pos <- r.pos + len;
        if is_last then finished := true
      end else begin
        let mlen = bits r (4 * mnibbles) + 1 in
        if Buffer.length out + mlen > limit then fail "brotli: past the size allowed";
        let uncompressed = if is_last then false else bit r = 1 in
        if uncompressed then begin
          align r;
          if r.pos + mlen > String.length s then fail "brotli: the data ends early";
          Buffer.add_string out (String.sub s r.pos mlen);
          r.pos <- r.pos + mlen
        end else begin
          (* the three categories' block types and counts: literals,
             insert-and-copy, distances *)
          let nbl = Array.make 3 1 and type_codes = Array.make 3 None and count_codes = Array.make 3 None
          and blen = Array.make 3 (1 lsl 28) and btype = Array.make 3 0 and blast = Array.make 3 [| 1; 0 |] in
          let block_count c = let sym = decode r c in block_len_base.(sym) + bits r block_len_extra.(sym) in
          for k = 0 to 2 do
            nbl.(k) <- var_uint8 r + 1;
            if nbl.(k) >= 2 then begin
              type_codes.(k) <- Some (read_code r (nbl.(k) + 2));
              let cc = read_code r 26 in
              count_codes.(k) <- Some cc;
              blen.(k) <- block_count cc
            end;
            blast.(k) <- [| 1; 0 |]
          done;
          let switch k =
            match type_codes.(k), count_codes.(k) with
            | Some tc, Some cc ->
              let sym = decode r tc in
              let second, last = blast.(k).(0), blast.(k).(1) in
              let t = match sym with 0 -> second | 1 -> last + 1 | n -> n - 2 in
              let t = if t >= nbl.(k) then t - nbl.(k) else t in
              blast.(k) <- [| last; t |];
              btype.(k) <- t;
              blen.(k) <- block_count cc
            | _ -> () in
          let npostfix = bits r 2 in
          let ndirect = bits r 4 lsl npostfix in
          let modes = Array.init nbl.(0) (fun _ -> bits r 2) in
          (* a context map (§7.3): run lengths of zeros, an inverse
             move-to-front *)
          let context_map size ntrees =
            let map = Array.make size 0 in
            if ntrees >= 2 then begin
              let rlemax = if bit r = 1 then bits r 4 + 1 else 0 in
              let c = read_code r (ntrees + rlemax) in
              let i = ref 0 in
              while !i < size do
                let sym = decode r c in
                if sym = 0 then (map.(!i) <- 0; incr i)
                else if sym <= rlemax then begin
                  let reps = (1 lsl sym) + bits r sym in
                  if !i + reps > size then fail "brotli: a context map's run too long";
                  for _ = 1 to reps do map.(!i) <- 0; incr i done
                end else (map.(!i) <- sym - rlemax; incr i)
              done;
              if bit r = 1 then begin
                let mtf = Array.init 256 Fun.id in
                Array.iteri (fun j v ->
                    let x = mtf.(v) in
                    map.(j) <- x;
                    Array.blit mtf 0 mtf 1 v;
                    mtf.(0) <- x) map
              end
            end;
            map in
          let ntreesl = var_uint8 r + 1 in
          let cmap_l = context_map (64 * nbl.(0)) ntreesl in
          let ntreesd = var_uint8 r + 1 in
          let cmap_d = context_map (4 * nbl.(2)) ntreesd in
          let lit_codes = Array.init ntreesl (fun _ -> read_code r 256) in
          let ic_codes = Array.init nbl.(1) (fun _ -> read_code r 704) in
          let dist_alphabet = 16 + ndirect + (48 lsl npostfix) in
          let dist_codes = Array.init ntreesd (fun _ -> read_code r dist_alphabet) in
          let remaining = ref mlen in
          let postfix_mask = (1 lsl npostfix) - 1 in
          while !remaining > 0 do
            if blen.(1) = 0 then switch 1;
            blen.(1) <- blen.(1) - 1;
            let sym = decode r ic_codes.(btype.(1)) in
            let g = sym lsr 6 in
            if g > 10 then fail "brotli: a bad command";
            let icode = ic_insert.(g) + ((sym lsr 3) land 7) and ccode = ic_copy.(g) + (sym land 7) in
            let insert = insert_base.(icode) + bits r insert_extra.(icode) in
            let copy = copy_base.(ccode) + bits r copy_extra.(ccode) in
            (* the literals *)
            for _ = 1 to insert do
              if !remaining <= 0 then fail "brotli: literals past the meta-block";
              if blen.(0) = 0 then switch 0;
              blen.(0) <- blen.(0) - 1;
              let p1 = byte 1 and p2 = byte 2 in
              let mode = modes.(btype.(0)) in
              let ctx = Char.code Brotli_data.context.[mode * 512 + p1] lor Char.code Brotli_data.context.[mode * 512 + 256 + p2] in
              let tree = cmap_l.(64 * btype.(0) + ctx) in
              Buffer.add_char out (Char.chr (decode r lit_codes.(tree)));
              decr remaining
            done;
            if !remaining > 0 then begin
              (* the distance *)
              let dcode =
                if g < 2 then 0
                else begin
                  if blen.(2) = 0 then switch 2;
                  blen.(2) <- blen.(2) - 1;
                  let dctx = if copy > 4 then 3 else copy - 2 in
                  decode r dist_codes.(cmap_d.(4 * btype.(2) + dctx))
                end in
              let distance =
                if dcode < 16 then begin
                  let base = match dcode with
                    | 0 | 4 | 5 | 6 | 7 | 8 | 9 -> last_dist 0
                    | 1 | 10 | 11 | 12 | 13 | 14 | 15 -> last_dist 1
                    | 2 -> last_dist 2
                    | _ -> last_dist 3 in
                  let delta = match dcode with
                    | 4 | 10 -> -1 | 5 | 11 -> 1 | 6 | 12 -> -2 | 7 | 13 -> 2 | 8 | 14 -> -3 | 9 | 15 -> 3 | _ -> 0 in
                  base + delta
                end else if dcode < 16 + ndirect then dcode - 15
                else begin
                  let d = dcode - ndirect - 16 in
                  let nbits = 1 + (d lsr (npostfix + 1)) in
                  let extra = bits r nbits in
                  let hcode = d lsr npostfix and lcode = d land postfix_mask in
                  let offset = ((2 + (hcode land 1)) lsl nbits) - 4 in
                  ((offset + extra) lsl npostfix) + lcode + ndirect + 1
                end in
              if distance <= 0 then fail "brotli: a bad distance";
              let max_distance = min max_backward (Buffer.length out) in
              if distance > max_distance then begin
                (* the static dictionary's word, transformed *)
                if copy < 4 || copy > 24 then fail "brotli: a dictionary word's length";
                let word_id = distance - max_distance - 1 in
                let nb = ndbits.(copy) in
                let index = word_id land ((1 lsl nb) - 1) and t = word_id lsr nb in
                if t >= Array.length Brotli_data.transforms then fail "brotli: a transform past the list";
                let word = String.sub Brotli_data.dictionary (doffset.(copy) + index * copy) copy in
                let w = transform word t in
                if String.length w > !remaining then fail "brotli: a word past the meta-block";
                Buffer.add_string out w;
                remaining := !remaining - String.length w
              end else begin
                if dcode <> 0 then push_dist distance;
                if copy > !remaining then fail "brotli: a copy past the meta-block";
                let start = Buffer.length out - distance in
                for k = 0 to copy - 1 do Buffer.add_char out (Buffer.nth out (start + k)) done;
                remaining := !remaining - copy
              end
            end
          done
        end;
        if is_last then finished := true
      end
    end
  done;
  Buffer.contents out
