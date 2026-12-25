(* Euterpe's convolution (doc/decisions/daw.md, effects of our own): a
   signal through an impulse response, two of them (left, right) at once,
   with no latency, so the reverb it makes is where the sound is.

   The response is cut in three: its first [head] taps convolved directly
   (sample by sample); then up to [mid_end] by FFTs of blocks of [b1]
   frames, then the rest by blocks of [b2]: each part begins at least a
   block after the start, so a block's input is whole before its output
   is due (no latency). Each FFT level is uniformly partitioned
   (overlap-save, its spectra in a delay line). The two responses travel
   as one complex one, hL + j hR: one real input, one complex FFT, the
   left output in the real part, the right in the imaginary. *)

let head = 128
let b1 = 128
let mid_end = 2048
let b2 = 2048

type level = {
  b : int;                        (* its block *)
  n : int;                        (* its FFT: 2b *)
  off : int;                      (* where in the response it begins *)
  parts : int;
  hre : float array array;        (* each partition's spectrum (hL + j hR) *)
  him : float array array;
  fre : float array array;        (* the input's spectra, the last [parts] blocks *)
  fim : float array array;
  mutable fpos : int;
  inbuf : float array;            (* the last two blocks of input *)
  mutable fill : int;
  acc_l : float array;            (* what it adds to the output, ahead *)
  acc_r : float array;
  mask : int;
  xr : float array; xi : float array;
  yr : float array; yi : float array;
}

type t = {
  head_l : float array;
  head_r : float array;
  hist : float array;             (* the input, for the head *)
  hmask : int;
  mutable hp : int;
  levels : level array;
  mutable t : int;                (* frames in *)
  mutable out_l : float;          (* the last frame out *)
  mutable out_r : float;
}

let pow2_above k = let r = ref 1 in while !r < k do r := 2 * !r done; !r

let make_level ir_l ir_r off len b =
  let n = 2 * b in
  let parts = (len + b - 1) / b in
  let hre = Array.make_matrix parts n 0. and him = Array.make_matrix parts n 0. in
  for p = 0 to parts - 1 do
    for k = 0 to b - 1 do
      let i = off + p * b + k in
      if i < off + len then begin
        hre.(p).(k) <- ir_l.(i);
        him.(p).(k) <- ir_r.(i)
      end
    done;
    Spectrum.fft hre.(p) him.(p)
  done;
  let r = pow2_above (off + 2 * b + 1) in
  { b; n; off; parts; hre; him;
    fre = Array.make_matrix parts n 0.; fim = Array.make_matrix parts n 0.; fpos = 0;
    inbuf = Array.make n 0.; fill = 0;
    acc_l = Array.make r 0.; acc_r = Array.make r 0.; mask = r - 1;
    xr = Array.make n 0.; xi = Array.make n 0.; yr = Array.make n 0.; yi = Array.make n 0. }

(* the convolver of the responses [ir_l], [ir_r] (the same length) *)
let create ir_l ir_r =
  let l = Array.length ir_l in
  let h = min l head in
  let hs = pow2_above (max 1 h) in
  let levels =
    (if l > head then [ make_level ir_l ir_r head (min l mid_end - head) b1 ] else [])
    @ (if l > mid_end then [ make_level ir_l ir_r mid_end (l - mid_end) b2 ] else []) in
  { head_l = Array.sub ir_l 0 h; head_r = Array.sub ir_r 0 h;
    hist = Array.make hs 0.; hmask = hs - 1; hp = 0;
    levels = Array.of_list levels; t = 0; out_l = 0.; out_r = 0. }

(* a block of a level whole: its spectrum, the sum through the
   partitions, back in time, added ahead *)
let block lv t =
  let n = lv.n and b = lv.b in
  Array.blit lv.inbuf 0 lv.xr 0 n;
  Array.fill lv.xi 0 n 0.;
  Spectrum.fft lv.xr lv.xi;
  Array.blit lv.xr 0 lv.fre.(lv.fpos) 0 n;
  Array.blit lv.xi 0 lv.fim.(lv.fpos) 0 n;
  Array.fill lv.yr 0 n 0.;
  Array.fill lv.yi 0 n 0.;
  for p = 0 to lv.parts - 1 do
    let slot = (lv.fpos - p + lv.parts) mod lv.parts in
    let xr = lv.fre.(slot) and xi = lv.fim.(slot) and hr = lv.hre.(p) and hi = lv.him.(p) in
    let yr = lv.yr and yi = lv.yi in
    for k = 0 to n - 1 do
      let a = Array.unsafe_get xr k and c = Array.unsafe_get xi k in
      let d = Array.unsafe_get hr k and e = Array.unsafe_get hi k in
      Array.unsafe_set yr k (Array.unsafe_get yr k +. a *. d -. c *. e);
      Array.unsafe_set yi k (Array.unsafe_get yi k +. a *. e +. c *. d)
    done
  done;
  (* the inverse: the conjugate's FFT, conjugated, over n *)
  for k = 0 to n - 1 do lv.yi.(k) <- -. lv.yi.(k) done;
  Spectrum.fft lv.yr lv.yi;
  let s = 1. /. float n in
  let start = t - b + 1 in              (* the block's first frame *)
  for i = 0 to b - 1 do
    let j = (start + i + lv.off) land lv.mask in
    lv.acc_l.(j) <- lv.acc_l.(j) +. lv.yr.(b + i) *. s;
    lv.acc_r.(j) <- lv.acc_r.(j) -. lv.yi.(b + i) *. s
  done;
  Array.blit lv.inbuf b lv.inbuf 0 b;
  lv.fill <- 0;
  lv.fpos <- (lv.fpos + 1) mod lv.parts

(* a frame in ([x]), out in [c.out_l], [c.out_r] *)
let run c x =
  c.hist.(c.hp) <- x;
  let yl = ref 0. and yr = ref 0. in
  let hl = c.head_l and hr = c.head_r and hist = c.hist and m = c.hmask and hp = c.hp in
  for k = 0 to Array.length hl - 1 do
    let v = Array.unsafe_get hist ((hp - k) land m) in
    yl := !yl +. v *. Array.unsafe_get hl k;
    yr := !yr +. v *. Array.unsafe_get hr k
  done;
  c.hp <- (hp + 1) land m;
  let t = c.t in
  Array.iter (fun lv ->
      let j = t land lv.mask in
      yl := !yl +. lv.acc_l.(j);
      yr := !yr +. lv.acc_r.(j);
      lv.acc_l.(j) <- 0.;
      lv.acc_r.(j) <- 0.;
      lv.inbuf.(lv.b + lv.fill) <- x;
      lv.fill <- lv.fill + 1;
      if lv.fill = lv.b then block lv t)
    c.levels;
  c.t <- t + 1;
  c.out_l <- !yl;
  c.out_r <- !yr

(* [n] frames of [x] in, out in [ol], [orr] (as [run] frame by frame,
   with no closure nor boxed float a frame: the head's sum, then each
   level over the block) *)
let process c (x : float array) (ol : float array) (orr : float array) n =
  let hl = c.head_l and hr = c.head_r and hist = c.hist and m = c.hmask in
  let h = Array.length hl in
  for f = 0 to n - 1 do
    let hp = c.hp in
    Array.unsafe_set hist hp (Array.unsafe_get x f);
    let yl = ref 0. and yr = ref 0. in
    for k = 0 to h - 1 do
      let v = Array.unsafe_get hist ((hp - k) land m) in
      yl := !yl +. v *. Array.unsafe_get hl k;
      yr := !yr +. v *. Array.unsafe_get hr k
    done;
    Array.unsafe_set ol f !yl;
    Array.unsafe_set orr f !yr;
    c.hp <- (hp + 1) land m
  done;
  for li = 0 to Array.length c.levels - 1 do
    let lv = c.levels.(li) in
    let al = lv.acc_l and ar = lv.acc_r and mask = lv.mask and inb = lv.inbuf and b = lv.b in
    for f = 0 to n - 1 do
      let t = c.t + f in
      let j = t land mask in
      Array.unsafe_set ol f (Array.unsafe_get ol f +. Array.unsafe_get al j);
      Array.unsafe_set orr f (Array.unsafe_get orr f +. Array.unsafe_get ar j);
      Array.unsafe_set al j 0.;
      Array.unsafe_set ar j 0.;
      Array.unsafe_set inb (b + lv.fill) (Array.unsafe_get x f);
      lv.fill <- lv.fill + 1;
      if lv.fill = b then block lv t
    done
  done;
  c.t <- c.t + n

(* ---- responses made: spaces ---- *)

let spaces = [| "Hall"; "Room"; "Plate"; "Chamber"; "Cathedral" |]

(* (its decay in seconds at 1 kHz, early reflections' spread in s, their
   number, brightness: how much slower the highs fall, 1 the same) *)
let shape = function
  | 1 -> (0.7, 0.025, 10, 0.55)
  | 2 -> (1.8, 0.004, 4, 0.85)
  | 3 -> (1.2, 0.035, 12, 0.6)
  | 4 -> (5.5, 0.09, 16, 0.5)
  | _ -> (2.4, 0.06, 14, 0.6)

(* a response for [space] at [rate]: its decay times [size], its highs
   falling faster as [damping] (0 to 1) grows; left and right apart,
   their energy 1 together *)
let generate rate space size damping =
  let r = float rate in
  let rt, spread, refl, bright = shape space in
  let rt = rt *. size in
  let len = min (int_of_float (r *. (rt *. 1.2 +. spread)) + 1) (rate * 12) in
  let rnd = Random.State.make [| 1789; space |] in
  let gauss () = let u = Random.State.float rnd 1. +. 1e-12 and v = Random.State.float rnd 1. in
    sqrt (-2. *. log u) *. cos (2. *. Float.pi *. v) in
  (* three bands of noise, each falling at its own rate: lows slower, highs faster *)
  let ch () =
    let out = Array.make len 0. in
    let lp1 = ref 0. and lp2 = ref 0. in
    let a1 = exp (-2. *. Float.pi *. 400. /. r) and a2 = exp (-2. *. Float.pi *. 4000. /. r) in
    let hi_rt = rt *. (bright *. (1. -. 0.7 *. damping) +. 0.15) and lo_rt = rt *. 1.15 in
    let k_lo = 6.908 /. (lo_rt *. r) and k_mid = 6.908 /. (rt *. r) and k_hi = 6.908 /. (hi_rt *. r) in
    let onset = int_of_float (spread *. r *. 0.5) in
    for i = 0 to len - 1 do
      let x = gauss () in
      lp1 := a1 *. !lp1 +. (1. -. a1) *. x;
      lp2 := a2 *. !lp2 +. (1. -. a2) *. x;
      let lo = !lp1 and mid = !lp2 -. !lp1 and hi = x -. !lp2 in
      let t = float i in
      let build = if i < onset then 0. else 1. -. exp (-. float (i - onset) /. (0.012 *. r)) in
      out.(i) <- build *. (lo *. exp (-. k_lo *. t) +. mid *. exp (-. k_mid *. t) +. hi *. exp (-. k_hi *. t))
    done;
    out in
  let l = ch () and rr = ch () in
  (* early reflections: taps, sparser and quieter as they come *)
  for k = 0 to refl - 1 do
    let t = spread *. (0.08 +. 0.92 *. (float k /. float refl) ** 1.3) *. (0.85 +. 0.3 *. Random.State.float rnd 1.) in
    let i = int_of_float (t *. r) in
    let a = 0.9 *. (1. -. float k /. float (refl + 4)) *. (if Random.State.bool rnd then 1. else -1.) in
    let pan = Random.State.float rnd 1. in
    if i < len then begin
      l.(i) <- l.(i) +. a *. sqrt (1. -. pan) *. 6.;
      rr.(i) <- rr.(i) +. a *. sqrt pan *. 6.
    end
  done;
  (l, rr)

(* energy 1 for the two together (so a reverb is about as loud as its input) *)
let normalize l r =
  let e = ref 0. in
  Array.iter (fun x -> e := !e +. x *. x) l;
  Array.iter (fun x -> e := !e +. x *. x) r;
  let k = if !e > 0. then 1. /. sqrt (!e /. 2.) else 1. in
  (Array.map (fun x -> x *. k) l, Array.map (fun x -> x *. k) r)
