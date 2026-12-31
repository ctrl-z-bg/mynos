(* Euterpe's waveforms (doc/decisions/daw.md): a source's minimum and
   maximum per block of frames, at three sizes (256, 4096, 65536 frames),
   so a waveform is drawn at any zoom without reading the samples; and the
   silence finder, which proposes where a gig's songs are. No input or
   output here: Source feeds it the samples, saves and loads it. *)

let block = 256                       (* the finest: 256 frames *)
let factor = 16                       (* each level 16 times coarser *)
let levels = 3

(* a level: for each block, each channel's min and max, as float32 *)
type level = (float, Bigarray.float32_elt, Bigarray.c_layout) Bigarray.Array1.t

type t = {
  channels : int;
  frames : int;
  data : level array;                 (* [levels] of them, the finest first *)
  built : int Atomic.t;               (* the frames whose blocks are in, from 0: [frames] when whole;
                                         less while it is made, drawn as it comes (mynos-dchy.78) *)
}

let blocks_of frames size = (frames + size - 1) / size
let size_of k = block * int_of_float (float factor ** float k)

(* ---- building, fed in order: every level filled as each block of
   the finest ends, [built] moved on: read meanwhile (another domain may
   draw it), the blocks not yet in, nothing ---- *)

type builder = {
  bchannels : int;
  bframes : int;
  p : t;
  mutable nblock : int;               (* the block being filled *)
  mutable in_block : int;             (* its frames so far *)
  mins : float array; maxs : float array;
}

let empty_level channels frames k =
  let n = max 1 (blocks_of frames (block * int_of_float (float factor ** float k))) in
  let l = Bigarray.Array1.create Bigarray.float32 Bigarray.c_layout (n * channels * 2) in
  Bigarray.Array1.fill l 0.; l

let builder ~channels ~frames =
  let p = { channels; frames; data = Array.init levels (empty_level channels frames); built = Atomic.make 0 } in
  { bchannels = channels; bframes = frames; p;
    nblock = 0; in_block = 0; mins = Array.make channels infinity; maxs = Array.make channels neg_infinity }

(* the waveform being made: drawn as it comes *)
let made b = b.p
(* a builder filling a waveform made empty (made by [builder] before) *)
let builder_of (p : t) =
  { bchannels = p.channels; bframes = p.frames; p; nblock = 0; in_block = 0;
    mins = Array.make p.channels infinity; maxs = Array.make p.channels neg_infinity }

let flush b =
  let fine = b.p.data.(0) in
  if b.in_block > 0 && b.nblock * b.bchannels * 2 < Bigarray.Array1.dim fine then begin
    let j = b.nblock in
    for c = 0 to b.bchannels - 1 do
      let lo = b.mins.(c) and hi = b.maxs.(c) in
      fine.{(j * b.bchannels + c) * 2} <- lo;
      fine.{(j * b.bchannels + c) * 2 + 1} <- hi;
      (* (each coarser level: its block's first part set, the others joined) *)
      let span = ref 1 in
      for k = 1 to levels - 1 do
        span := !span * factor;
        let l = b.p.data.(k) and i = j / !span in
        let o = (i * b.bchannels + c) * 2 in
        if o + 1 < Bigarray.Array1.dim l then
          if j mod !span = 0 then (l.{o} <- lo; l.{o + 1} <- hi)
          else (if lo < l.{o} then l.{o} <- lo; if hi > l.{o + 1} then l.{o + 1} <- hi)
      done;
      b.mins.(c) <- infinity; b.maxs.(c) <- neg_infinity
    done;
    b.nblock <- j + 1; b.in_block <- 0;
    Atomic.set b.p.built (min b.bframes (b.nblock * block))
  end

(* [n] frames of [a] (interleaved, [b.bchannels] channels, from [at]) *)
let feed b (a : float array) at n =
  for f = 0 to n - 1 do
    for c = 0 to b.bchannels - 1 do
      let v = a.(at + f * b.bchannels + c) in
      if v < b.mins.(c) then b.mins.(c) <- v;
      if v > b.maxs.(c) then b.maxs.(c) <- v
    done;
    b.in_block <- b.in_block + 1;
    if b.in_block = block then flush b
  done

(* a level from the one finer: [factor] blocks into one *)
let coarser channels (l : level) =
  let n = Bigarray.Array1.dim l / (channels * 2) in
  let m = max 1 (blocks_of n factor) in
  let o = Bigarray.Array1.create Bigarray.float32 Bigarray.c_layout (m * channels * 2) in
  for i = 0 to m - 1 do
    for c = 0 to channels - 1 do
      let lo = ref infinity and hi = ref neg_infinity in
      for j = i * factor to min n ((i + 1) * factor) - 1 do
        let a = l.{(j * channels + c) * 2} and b = l.{(j * channels + c) * 2 + 1} in
        if a < !lo then lo := a;
        if b > !hi then hi := b
      done;
      o.{(i * channels + c) * 2} <- (if !lo = infinity then 0. else !lo);
      o.{(i * channels + c) * 2 + 1} <- (if !hi = neg_infinity then 0. else !hi)
    done
  done;
  o

let of_fine ~channels ~frames fine =
  let data = Array.make levels fine in
  for k = 1 to levels - 1 do data.(k) <- coarser channels data.(k - 1) done;
  { channels; frames; data; built = Atomic.make frames }

let finish b = flush b; Atomic.set b.p.built b.bframes; b.p

(* whole: every block in *)
let whole p = Atomic.get p.built >= p.frames

(* ---- reading ---- *)

(* channel [c]'s min and max over the frames [a, b): from the coarsest
   level whose blocks fit (a pixel's span of frames) *)
let range p c a b =
  let a = max 0 a and b = min (Atomic.get p.built) (min p.frames b) in
  if b <= a then (0., 0.)
  else begin
    let k = ref (levels - 1) in
    while !k > 0 && size_of !k > b - a do decr k done;
    let size = size_of !k and l = p.data.(!k) in
    let n = Bigarray.Array1.dim l / (p.channels * 2) in
    let lo = ref infinity and hi = ref neg_infinity in
    for j = a / size to min (n - 1) ((b - 1) / size) do
      let x = l.{(j * p.channels + c) * 2} and y = l.{(j * p.channels + c) * 2 + 1} in
      if x < !lo then lo := x;
      if y > !hi then hi := y
    done;
    if !lo = infinity then (0., 0.) else (!lo, !hi)
  end

(* channel [c]'s min and max over exactly the blocks of [a, b) (a and b
   multiples of [block]): each level's blocks that lie wholly inside, the
   finer ones at the edges (range takes a level's blocks that overlap, a
   good enough picture for a pixel; a clip's peak must not count what
   lies before its start: a take's click there, mynos-dchy.80) *)
let range_exact p c a b =
  let b = min b (min (Atomic.get p.built) p.frames) in
  let lo = ref infinity and hi = ref neg_infinity in
  let take k j =
    let l = p.data.(k) in
    let i = (j * p.channels + c) * 2 in
    if i + 1 < Bigarray.Array1.dim l then begin
      if l.{i} < !lo then lo := l.{i};
      if l.{i + 1} > !hi then hi := l.{i + 1}
    end in
  let rec go k a b =
    if b > a then begin
      let s = size_of k in
      if k = 0 then for j = a / s to (b - 1) / s do take 0 j done
      else begin
        let ia = (a + s - 1) / s and ib = b / s in
        if ia < ib then begin
          for j = ia to ib - 1 do take k j done;
          go (k - 1) a (ia * s); go (k - 1) (ib * s) b
        end else go (k - 1) a b
      end
    end in
  go (levels - 1) a b;
  if !lo = infinity then (0., 0.) else (!lo, !hi)

(* the loudest sample over [a, b), every channel *)
let peak p a b =
  let m = ref 0. in
  for c = 0 to p.channels - 1 do
    let lo, hi = range p c a b in
    m := Float.max !m (Float.max (Float.abs lo) (Float.abs hi))
  done;
  !m

(* ---- the silence finder ---- *)

(* the stretches of sound between silences: below [threshold] (linear)
   for at least [gap] frames is a silence; the sounds shorter than [min]
   frames are left out (a cough, a count-in), joined to none. In frames,
   on 256-frame blocks *)
let sounds ?(threshold = 10. ** (-45. /. 20.)) ~gap ~min:shortest p =
  let n = blocks_of p.frames block in
  let loud j = peak p (j * block) ((j + 1) * block) >= threshold in
  let out = ref [] and start = ref (-1) and quiet = ref 0 in
  let close_at j =
    let a = !start * block and b = min p.frames ((j - !quiet) * block) in
    if b - a >= shortest then out := (a, b) :: !out;
    start := -1 in
  for j = 0 to n - 1 do
    if loud j then begin
      if !start < 0 then start := j;
      quiet := 0
    end else if !start >= 0 then begin
      incr quiet;
      if !quiet * block >= gap then close_at (j + 1)
    end
  done;
  if !start >= 0 then close_at n;
  List.rev !out

(* ---- saved and loaded: the finest level, after a header ---- *)

let magic = "EUTPEAK1"

let to_string p =
  let l = p.data.(0) in
  let n = Bigarray.Array1.dim l in
  let b = Buffer.create (24 + 4 * n) in
  Buffer.add_string b magic;
  Buffer.add_int64_le b (Int64.of_int p.channels);
  Buffer.add_int64_le b (Int64.of_int p.frames);
  for i = 0 to n - 1 do Buffer.add_int32_le b (Int32.bits_of_float l.{i}) done;
  Buffer.contents b

(* the same through channels, a piece at a time: a long recording's is
   past a 32-bit OCaml's largest string (16 MB: two hours of stereo) *)
let save oc p =
  let l = p.data.(0) in
  let n = Bigarray.Array1.dim l in
  let h = Bytes.create 24 in
  Bytes.blit_string magic 0 h 0 8;
  Bytes.set_int64_le h 8 (Int64.of_int p.channels);
  Bytes.set_int64_le h 16 (Int64.of_int p.frames);
  output_bytes oc h;
  let piece = 65536 in
  let b = Bytes.create (4 * piece) in
  let i = ref 0 in
  while !i < n do
    let k = min piece (n - !i) in
    for j = 0 to k - 1 do Bytes.set_int32_le b (4 * j) (Int32.bits_of_float l.{!i + j}) done;
    output oc b 0 (4 * k);
    i := !i + k
  done

let load ic =
  match In_channel.really_input_string ic 24 with
  | Some h when String.sub h 0 8 = magic ->
    let channels = Int64.to_int (String.get_int64_le h 8) and frames = Int64.to_int (String.get_int64_le h 16) in
    let n = max 1 (blocks_of frames block) * channels * 2 in
    if channels < 1 || Int64.compare (In_channel.length ic) (Int64.of_int (24 + 4 * n)) <> 0 then None
    else begin
      let l = Bigarray.Array1.create Bigarray.float32 Bigarray.c_layout n in
      let piece = 65536 in
      let rec go i =
        if i >= n then true
        else
          let k = min piece (n - i) in
          match In_channel.really_input_string ic (4 * k) with
          | Some s -> for j = 0 to k - 1 do l.{i + j} <- Int32.float_of_bits (String.get_int32_le s (4 * j)) done; go (i + k)
          | None -> false in
      if go 0 then Some (of_fine ~channels ~frames l) else None
    end
  | _ -> None

let of_string s =
  if String.length s < 24 || String.sub s 0 8 <> magic then None
  else
    let channels = Int64.to_int (String.get_int64_le s 8) and frames = Int64.to_int (String.get_int64_le s 16) in
    let n = (String.length s - 24) / 4 in
    if channels < 1 || n <> max 1 (blocks_of frames block) * channels * 2 then None
    else begin
      let l = Bigarray.Array1.create Bigarray.float32 Bigarray.c_layout n in
      for i = 0 to n - 1 do l.{i} <- Int32.float_of_bits (String.get_int32_le s (24 + 4 * i)) done;
      Some (of_fine ~channels ~frames l)
    end
