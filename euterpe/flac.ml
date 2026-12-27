(* Euterpe's FLAC decoder (doc/decisions/daw.md): the format as RFC 9639
   says, streamed (a gig's file never whole in memory): STREAMINFO, then
   frames of subframes (constant, verbatim, fixed predictors 0 to 4, LPC
   up to order 32), Rice-coded residuals (4 or 5-bit parameters, escapes),
   wasted bits, the stereo decorrelations (left/side, right/side,
   mid/side). Its samples are integers of the stream's bits; Source turns
   them into a WAV in its cache. No input or output of its own: bytes
   come from [input]. *)

exception Bad of string

let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

(* ---- bits, most significant first, from a refilled buffer ---- *)
type reader = {
  input : Bytes.t -> int -> int -> int;   (* as In_channel.input: 0 at the end *)
  buf : Bytes.t;
  mutable pos : int;
  mutable len : int;
  mutable cache : int;                    (* bits not yet taken, at the bottom *)
  mutable nbits : int;
  mutable eof : bool;
}

let reader input = { input; buf = Bytes.create 65536; pos = 0; len = 0; cache = 0; nbits = 0; eof = false }

let byte r =
  if r.pos >= r.len then begin
    r.len <- r.input r.buf 0 (Bytes.length r.buf);
    r.pos <- 0;
    if r.len <= 0 then (r.eof <- true; raise End_of_file)
  end;
  let b = Bytes.unsafe_get r.buf r.pos in
  r.pos <- r.pos + 1;
  Char.code b

(* [n] bits (n up to 32), unsigned *)
let rec bits r n =
  (* (the cache holds n + 7 bits: past 24, in two reads, within a 31-bit
     int on a 32-bit OCaml: a 24-bit stream's side channel has 25) *)
  if n > 24 then (let hi = bits r (n - 16) in (hi lsl 16) lor bits r 16) else begin
  while r.nbits < n do
    r.cache <- (r.cache lsl 8) lor byte r;
    r.nbits <- r.nbits + 8
  done;
  r.nbits <- r.nbits - n;
  let v = (r.cache lsr r.nbits) land ((1 lsl n) - 1) in
  r.cache <- r.cache land ((1 lsl r.nbits) - 1);
  v
  end

let sbits r n =
  if n = 0 then 0 else
  let v = bits r n in
  if v land (1 lsl (n - 1)) <> 0 then v - (1 lsl n) else v

let align r = r.nbits <- r.nbits - r.nbits mod 8; r.cache <- r.cache land ((1 lsl r.nbits) - 1)

(* zeros before a one *)
let unary r =
  let n = ref 0 in
  while bits r 1 = 0 do incr n done;
  !n

let rice r k =
  let q = unary r in
  let v = (q lsl k) lor (if k > 0 then bits r k else 0) in
  if v land 1 = 1 then -((v + 1) lsr 1) else v lsr 1

(* ---- the stream's header ---- *)
type info = {
  rate : int;
  channels : int;
  bps : int;                  (* bits a sample *)
  total : int;                (* frames (samples a channel), 0 unknown *)
  max_block : int;
}

let read_header r =
  if bits r 16 <> 0x664C || bits r 16 <> 0x6143 then bad "not a FLAC file";          (* fLaC *)
  let info = ref None in
  let last = ref false in
  while not !last do
    last := bits r 1 = 1;
    let kind = bits r 7 and len = bits r 24 in
    if kind = 0 then begin
      let _min_block = bits r 16 in
      let max_block = bits r 16 in
      let _ = bits r 24 and _ = bits r 24 in
      let rate = bits r 20 in
      let channels = bits r 3 + 1 in
      let bps = bits r 5 + 1 in
      (* (36 bits: past an int on a 32-bit OCaml: 0 then, unknown) *)
      let hi = bits r 4 in let mid = bits r 16 in let lo = bits r 16 in
      let total = Int64.(add (shift_left (of_int hi) 32) (add (shift_left (of_int mid) 16) (of_int lo))) in
      let total = if Int64.compare total (Int64.of_int max_int) > 0 then 0 else Int64.to_int total in
      for _ = 1 to 16 do ignore (bits r 8) done;          (* the MD5 *)
      info := Some { rate; channels; bps; total; max_block }
    end else for _ = 1 to len do ignore (bits r 8) done
  done;
  match !info with Some i -> i | None -> bad "a FLAC file without STREAMINFO"

(* ---- subframes ---- *)
let residual r (out : int array) order n =
  let meth = bits r 2 in
  if meth > 1 then bad "a reserved residual coding";
  let pbits = if meth = 0 then 4 else 5 and escape = if meth = 0 then 15 else 31 in
  let porder = bits r 4 in
  let parts = 1 lsl porder in
  let i = ref order in
  for p = 0 to parts - 1 do
    let count = if p = 0 then (n lsr porder) - order else n lsr porder in
    let k = bits r pbits in
    if k = escape then begin
      let w = bits r 5 in
      for _ = 1 to count do out.(!i) <- sbits r w; incr i done
    end else
      for _ = 1 to count do out.(!i) <- rice r k; incr i done
  done

let fixed_coefs = [| [||]; [| 1 |]; [| 2; -1 |]; [| 3; -3; 1 |]; [| 4; -6; 4; -1 |] |]

(* (the sum's width by the word size: wide.ml) *)
let predict = Wide.predict

let subframe r (s : int array) bps n =
  if bits r 1 <> 0 then bad "a subframe's padding bit set";
  let kind = bits r 6 in
  let wasted = if bits r 1 = 1 then unary r + 1 else 0 in
  let bps = bps - wasted in
  (if kind = 0 then begin
      let v = sbits r bps in
      Array.fill s 0 n v
    end else if kind = 1 then
     for i = 0 to n - 1 do s.(i) <- sbits r bps done
   else if kind >= 8 && kind <= 12 then begin
     let order = kind - 8 in
     for i = 0 to order - 1 do s.(i) <- sbits r bps done;
     residual r s order n;
     predict s order fixed_coefs.(order) 0 n
   end else if kind >= 32 then begin
     let order = kind - 31 in
     for i = 0 to order - 1 do s.(i) <- sbits r bps done;
     let prec = bits r 4 + 1 in
     if prec = 16 then bad "an LPC precision reserved";
     let shift = sbits r 5 in
     if shift < 0 then bad "a negative LPC shift";
     let coefs = Array.init order (fun _ -> sbits r prec) in
     residual r s order n;
     predict s order coefs shift n
   end else bad "a reserved subframe type %d" kind);
  if wasted > 0 then for i = 0 to n - 1 do s.(i) <- s.(i) lsl wasted done

(* ---- frames ---- *)

(* the UTF-8-like coded number after the header's fixed part *)
let coded_number r =
  let b = bits r 8 in
  let rec more n v = if n = 0 then v else more (n - 1) ((v lsl 6) lor (bits r 8 land 0x3F)) in
  if b land 0x80 = 0 then b
  else if b land 0xE0 = 0xC0 then more 1 (b land 0x1F)
  else if b land 0xF0 = 0xE0 then more 2 (b land 0x0F)
  else if b land 0xF8 = 0xF0 then more 3 (b land 0x07)
  else if b land 0xFC = 0xF8 then more 4 (b land 0x03)
  else if b land 0xFE = 0xFC then more 5 (b land 0x01)
  else if b = 0xFE then more 6 0
  else bad "a frame number badly coded"

(* the next frame into [chans] (one array a channel, at least
   max_block long): its frames, or 0 at the stream's end *)
let frame r info (chans : int array array) =
  match bits r 14 with
  | exception End_of_file -> 0
  | sync ->
    if sync <> 0x3FFE then bad "a frame's sync lost";
    let _ = bits r 1 and _blocking = bits r 1 in
    let bs_code = bits r 4 and rate_code = bits r 4 in
    let assign = bits r 4 and size_code = bits r 3 in
    let _ = bits r 1 in
    let _ = coded_number r in
    let n = match bs_code with
      | 1 -> 192
      | 2 | 3 | 4 | 5 -> 576 lsl (bs_code - 2)
      | 6 -> bits r 8 + 1
      | 7 -> bits r 16 + 1
      | c when c >= 8 -> 256 lsl (c - 8)
      | _ -> bad "a reserved block size" in
    (match rate_code with 12 -> ignore (bits r 8) | 13 | 14 -> ignore (bits r 16) | _ -> ());
    let bps = match size_code with
      | 0 -> info.bps | 1 -> 8 | 2 -> 12 | 4 -> 16 | 5 -> 20 | 6 -> 24 | 7 -> 32
      | _ -> bad "a reserved sample size" in
    let _crc8 = bits r 8 in
    let nch = if assign < 8 then assign + 1 else 2 in
    if nch <> info.channels then bad "a frame of %d channels in a stream of %d" nch info.channels;
    if n > Array.length chans.(0) then bad "a block of %d frames, more than the stream says" n;
    for c = 0 to nch - 1 do
      let side = (assign = 8 && c = 1) || (assign = 9 && c = 0) || (assign = 10 && c = 1) in
      subframe r chans.(c) (if side then bps + 1 else bps) n
    done;
    (match assign with
     | 8 -> let a = chans.(0) and b = chans.(1) in for i = 0 to n - 1 do b.(i) <- a.(i) - b.(i) done
     | 9 -> let a = chans.(0) and b = chans.(1) in for i = 0 to n - 1 do a.(i) <- a.(i) + b.(i) done
     | 10 ->
       let a = chans.(0) and b = chans.(1) in
       for i = 0 to n - 1 do
         let side = b.(i) in
         let mid = (a.(i) lsl 1) lor (side land 1) in
         a.(i) <- (mid + side) asr 1;
         b.(i) <- (mid - side) asr 1
       done
     | _ -> ());
    align r;
    let _crc16 = bits r 16 in
    n

(* the whole stream: its info, then each frame's samples given to [k
   chans n] (the same arrays each time) *)
let decode ?(on_info = fun _ -> ()) input k =
  let r = reader input in
  let info = read_header r in
  on_info info;
  let block = max 4608 (max 16 info.max_block) in
  let chans = Array.init info.channels (fun _ -> Array.make (max block 65536) 0) in
  let rec go () = let n = frame r info chans in if n > 0 then (k chans n; go ()) in
  go ();
  info
