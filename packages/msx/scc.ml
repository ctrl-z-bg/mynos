(* Konami's SCC (scc.mli).

   The chip runs at the CPU's clock (3579545 Hz): a channel steps to the
   next of its 32 samples every f + 1 clocks. A sample of 22050 Hz lasts
   about 162 clocks: each channel's output over that time is integrated
   exactly (the box filter the PSG uses too, with no ticks to count: a
   channel's next step is known), then weighted by its volume. *)

type t = {
  wave : int array;                 (* 5 x 32, signed; channel 5's set with 4's *)
  freq : int array;
  vol : int array;
  mutable enable : int;
  mutable deform : int;
  image : Bytes.t;                  (* the 2 KB at 0x9800, as read *)
  mutable on : bool;
  mutable writes : (int * int * int) list;   (* (tstate, offset, value), latest first *)
  pos : int array;                  (* the generator: each channel's sample *)
  cnt : float array;                (* clocks to its next step *)
}

let create () =
  { wave = Array.make 160 0; freq = Array.make 5 0; vol = Array.make 5 0; enable = 0;
    deform = 0; image = Bytes.make 0x800 '\xFF'; on = false; writes = [];
    pos = Array.make 5 0; cnt = Array.make 5 1. }

let image t = t.image

let set_image t i v =
  for m = 0 to 7 do Bytes.set t.image (m * 0x100 + i) (Char.chr (v land 0xFF)) done

let reset t =
  Array.fill t.wave 0 160 0; Array.fill t.freq 0 5 0; Array.fill t.vol 0 5 0;
  t.enable <- 0; t.deform <- 0; t.writes <- [];
  Bytes.fill t.image 0 0x800 '\xFF';
  for i = 0 to 0x7F do set_image t i 0 done;
  Array.fill t.pos 0 5 0; Array.fill t.cnt 0 5 1.

(* a write, into the generator *)
let apply t off v =
  let o = off land 0xFF in
  if o < 0x80 then begin
    let s = if v >= 128 then v - 256 else v in
    t.wave.(o) <- s;
    if o >= 0x60 then t.wave.(o + 0x20) <- s          (* channel 5 plays channel 4's *)
  end else if o < 0xA0 then begin
    match o land 0x0F with
    | r when r < 10 ->
      let c = r lsr 1 in
      t.freq.(c) <- (if r land 1 = 0 then (t.freq.(c) land 0xF00) lor v
                     else (t.freq.(c) land 0xFF) lor ((v land 0x0F) lsl 8))
    | r when r < 15 -> t.vol.(r - 10) <- v land 0x0F
    | _ -> t.enable <- v land 0x1F
  end else if o >= 0xE0 then t.deform <- v

let write t ~tstate off v =
  let o = off land 0xFF in
  if o < 0x80 then set_image t o v;                  (* read back at once *)
  if t.on then t.writes <- (tstate, off, v) :: t.writes else apply t off v

let read t off = Char.code (Bytes.get t.image (off land 0x7FF))

let set_on t on =
  List.iter (fun (_, o, v) -> apply t o v) (List.rev t.writes);
  t.writes <- [];
  t.on <- on

let registers t =
  set_on t t.on;                       (* the writes kept: applied *)
  Array.concat [ Array.copy t.freq; Array.copy t.vol; [| t.enable |]; Array.sub t.wave 0 128 ]

let active t =
  let rec any c = c < 5 && ((t.enable land (1 lsl c) <> 0 && t.vol.(c) > 0 && t.freq.(c) > 8) || any (c + 1)) in
  any 0 || t.writes <> []

(* the PSG's scale: a channel's square at full volume 0.795 times as
   loud as the PSG's (RMS), as openMSX makes them (tests/msx) *)
let scale = 30.4 /. 16.

let render t ~frame_tstates n =
  let out = Array.make n 0 in
  if t.on && n > 0 then begin
    let writes = ref (List.rev t.writes) in
    t.writes <- [];
    let dt = float frame_tstates /. float n in
    for k = 0 to n - 1 do
      let mid = (float k +. 0.5) *. dt in
      let rec due () =
        match !writes with
        | (ts, o, v) :: rest when float ts <= mid -> apply t o v; writes := rest; due ()
        | _ -> () in
      due ();
      let mix = ref 0. in
      for c = 0 to 4 do
        let f = t.freq.(c) in
        if f > 8 then begin
          let per = float (f + 1) in
          let audible = t.enable land (1 lsl c) <> 0 && t.vol.(c) > 0 in
          let base = c * 32 in
          let rem = ref dt and acc = ref 0. in
          while !rem > 0. do
            let take = Float.min t.cnt.(c) !rem in
            if audible then acc := !acc +. float t.wave.(base + t.pos.(c)) *. take;
            t.cnt.(c) <- t.cnt.(c) -. take;
            rem := !rem -. take;
            if t.cnt.(c) <= 0. then begin
              t.pos.(c) <- (t.pos.(c) + 1) land 31;
              t.cnt.(c) <- t.cnt.(c) +. per
            end
          done;
          if audible then mix := !mix +. !acc /. dt *. float t.vol.(c)
        end
      done;
      out.(k) <- int_of_float (!mix *. scale)
    done;
    List.iter (fun (_, o, v) -> apply t o v) !writes
  end;
  out

(* the waveforms (160), the frequencies (2 bytes each), the volumes,
   which are on, the deformation register *)
let state_size = 160 + 10 + 5 + 1 + 1

let save t =
  set_on t t.on;                       (* the writes kept: applied *)
  let b = Buffer.create state_size in
  Array.iter (fun v -> Buffer.add_char b (Char.chr (v land 0xFF))) t.wave;
  Array.iter (fun f -> Buffer.add_char b (Char.chr (f land 0xFF)); Buffer.add_char b (Char.chr (f lsr 8))) t.freq;
  Array.iter (fun v -> Buffer.add_char b (Char.chr v)) t.vol;
  Buffer.add_char b (Char.chr t.enable);
  Buffer.add_char b (Char.chr (t.deform land 0xFF));
  Buffer.contents b

let restore t s =
  reset t;
  let g i = Char.code s.[i] in
  for i = 0 to 159 do
    let v = g i in
    t.wave.(i) <- (if v >= 128 then v - 256 else v);
    if i < 128 then set_image t i v
  done;
  for c = 0 to 4 do t.freq.(c) <- g (160 + 2 * c) lor (g (161 + 2 * c) lsl 8) done;
  for c = 0 to 4 do t.vol.(c) <- g (170 + c) done;
  t.enable <- g 175; t.deform <- g 176
