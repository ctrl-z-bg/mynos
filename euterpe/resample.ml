(* Euterpe's resampling (mynos-dchy.12): a source at another rate than the
   project's turned into the project's, once, into the cache. A windowed
   sinc (Blackman), its cut-off below the lower Nyquist (downsampling: the
   filter widened so nothing folds back), read from a table of 512 phases
   a sample, linearly between them. *)

let phases = 512

type t = {
  step : float;            (* input frames an output frame *)
  half : int;              (* the filter's half width, in input frames *)
  table : float array;     (* h at x = i / phases - half, i in [0, 2 half phases] *)
  poly : (int * int * float array array) option;
    (* rates in a small ratio (44.1 to 48 kHz: 160/147): the output's phases
       [l] for [m] input frames, a filter each, computed exactly once:
       each output frame then a plain sum *)
}

let rec gcd a b = if b = 0 then a else gcd b (a mod b)

let make ~from_rate ~to_rate =
  let step = float from_rate /. float to_rate in
  let down = Float.min 1. (float to_rate /. float from_rate) in
  let fc = 0.5 *. down *. 0.92 in                (* cycles an input sample *)
  let half = int_of_float (Float.ceil (24. /. down)) in
  let n = 2 * half * phases + 1 in
  let table = Array.init n (fun i ->
      let x = float i /. float phases -. float half in
      let sinc = if Float.abs x < 1e-12 then 1. else sin (2. *. Float.pi *. fc *. x) /. (2. *. Float.pi *. fc *. x) in
      let u = (x /. float half +. 1.) /. 2. in   (* 0 .. 1 across the window *)
      let w = 0.42 -. 0.5 *. cos (2. *. Float.pi *. u) +. 0.08 *. cos (4. *. Float.pi *. u) in
      2. *. fc *. sinc *. w) in
  let h x =
    if Float.abs x >= float half then 0.
    else
      let sinc = if Float.abs x < 1e-12 then 1. else sin (2. *. Float.pi *. fc *. x) /. (2. *. Float.pi *. fc *. x) in
      let u = (x /. float half +. 1.) /. 2. in
      2. *. fc *. sinc *. (0.42 -. 0.5 *. cos (2. *. Float.pi *. u) +. 0.08 *. cos (4. *. Float.pi *. u)) in
  let g = gcd from_rate to_rate in
  let l = to_rate / g and m = from_rate / g in
  let poly =
    if l > 2048 then None
    else Some (l, m, Array.init l (fun ph ->
        (* output at input position i0 + ph/l: taps on i0 - half + 1 + j *)
        let frac = float ph /. float l in
        Array.init (2 * half) (fun j -> h (frac +. float (half - 1 - j))))) in
  { step; half; table; poly }

let tap r x =
  let p = (x +. float r.half) *. float phases in
  let i = int_of_float p in
  if i < 0 || i >= Array.length r.table - 1 then 0.
  else let f = p -. float i in r.table.(i) +. f *. (r.table.(i + 1) -. r.table.(i))

(* the input frames [first, first + k) an output range needs *)
let needs r out_start n =
  let a = int_of_float (Float.floor (float out_start *. r.step)) - r.half in
  let b = int_of_float (Float.floor (float (out_start + n - 1) *. r.step)) + r.half + 1 in
  (a, b - a)

(* output frames [out_start, out_start + n) of [ch] channels from input
   [inp] (interleaved), whose first frame is input frame [in_start] *)
let run r ~ch ~inp ~in_start out_start n =
  let out = Array.make (n * ch) 0. in
  let frames_in = Array.length inp / ch in
  match r.poly with
  | Some (l, m, kernels) ->
    let taps = 2 * r.half in
    for o = 0 to n - 1 do
      let num = (out_start + o) * m in
      let i0 = num / l and ph = num mod l in
      let kern = kernels.(ph) in
      let base = i0 - r.half + 1 - in_start in
      let j0 = max 0 (- base) and j1 = min taps (frames_in - base) in
      if ch = 2 then begin
        let sl = ref 0. and sr = ref 0. in
        for j = j0 to j1 - 1 do
          let hj = Array.unsafe_get kern j and q = 2 * (base + j) in
          sl := !sl +. hj *. Array.unsafe_get inp q;
          sr := !sr +. hj *. Array.unsafe_get inp (q + 1)
        done;
        out.(2 * o) <- !sl; out.(2 * o + 1) <- !sr
      end else
        for c = 0 to ch - 1 do
          let s = ref 0. in
          for j = j0 to j1 - 1 do s := !s +. kern.(j) *. inp.((base + j) * ch + c) done;
          out.(o * ch + c) <- !s
        done
    done;
    out
  | None ->
  for o = 0 to n - 1 do
    let pos = float (out_start + o) *. r.step in
    let i0 = int_of_float (Float.floor pos) in
    for k = i0 - r.half + 1 to i0 + r.half do
      let j = k - in_start in
      if j >= 0 && j < frames_in then begin
        let h = tap r (pos -. float k) in
        if h <> 0. then
          for c = 0 to ch - 1 do out.(o * ch + c) <- out.(o * ch + c) +. h *. inp.(j * ch + c) done
      end
    done
  done;
  out

(* the frames the whole comes to *)
let frames_out ~from_rate ~to_rate frames = int_of_float (Float.round (float frames *. float to_rate /. float from_rate))
