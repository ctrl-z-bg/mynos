(* Euterpe's time stretch (mynos-dchy.21): a sound made longer or shorter
   without its pitch changing, by a phase vocoder, offline, a block at a
   time (a source read where it is needed, the result written as it comes:
   two hours of stereo fit in no memory).

   - Frames of 4096 (Hann), synthesis hop 1024 (overlap 4); the analysis
     hop 1024 / ratio, its frames at whole positions (the phase advance
     reckoned from the hop each really had).
   - Identity phase locking (Laroche and Dolson): the phases of the
     spectrum's peaks carried forward at their true frequencies, every
     other bin keeping its offset from its nearest peak: a tone stays one
     tone, not a chorus of bins. Done as rotations (each bin turned as its
     peak was: a complex product), so the trigonometry is a peak's only,
     a few hundred a frame, not every bin's.
   - Mid and side through one complex FFT each way (two real signals as
     one complex one, separated by symmetry).
   - Stereo as mid and side, two vocoders (the mid alone would lose
     what is out of phase: it is not in the mid at all); a transient in
     either resets both, so they stay together where it matters.
   - Transients: a frame whose spectral flux leaps (more than 1.6 times
     the recent average) starts from its own phases again, so attacks are
     not smeared over the frames before them.

   Pitch is not here: Euterpe stretches by the pitch's ratio too and plays
   the result at a rate as much higher (its resampling), which keeps the
   length and moves the pitch. *)

let n = 4096
let hs = n / 4

let window = Array.init n (fun i -> 0.5 *. (1. -. cos (2. *. Float.pi *. float i /. float n)))
(* (Hann twice at overlap 4 adds up to 1.5) *)
let norm = 1. /. 1.5

let wrap x = x -. 2. *. Float.pi *. Float.round (x /. (2. *. Float.pi))

(* [read start k]: [k] frames from [start], interleaved, [ch] channels
   (zeros outside); [write a k]: [k] frames out; [frames]: the input's
   length. The output is [frames * ratio] frames long. *)
(* a voice's last frame: its analysis spectrum and what was made of it *)
type voice = { xr : float array; xi : float array;      (* this frame's spectrum, bins 0 .. n/2 *)
               pxr : float array; pxi : float array;    (* the last frame's *)
               yr : float array; yi : float array;      (* this frame made *)
               pyr : float array; pyi : float array;    (* the last frame made *)
               pmag : float array; mutable flux_avg : float;
               peaks : int array }                      (* (its own: voices made in several domains at once) *)
let half = n / 2 + 1
let voice () = let a () = Array.make half 0. in
  { xr = a (); xi = a (); pxr = a (); pxi = a (); yr = a (); yi = a (); pyr = a (); pyi = a (); pmag = a (); flux_avg = 0.;
    peaks = Array.make half 0 }

(* its spectral flux, its magnitudes kept for the next *)
let flux v =
  let f = ref 0. in
  for b = 0 to half - 1 do
    let m = sqrt (v.xr.(b) *. v.xr.(b) +. v.xi.(b) *. v.xi.(b)) in
    let d = m -. v.pmag.(b) in
    if d > 0. then f := !f +. d;
    v.pmag.(b) <- m
  done;
  !f

(* this frame made: the peaks carried at their true frequencies (the phase
   advance from the last frame's spectrum, the phase from the last made),
   each other bin turned as its nearest peak *)
let synthesise v ~reset ~hop =
  let peaks = v.peaks in
  if reset then (Array.blit v.xr 0 v.yr 0 half; Array.blit v.xi 0 v.yi 0 half)
  else begin
    let np = ref 0 in
    let m2 b = v.xr.(b) *. v.xr.(b) +. v.xi.(b) *. v.xi.(b) in
    for b = 2 to half - 3 do
      let m = m2 b in
      if m > m2 (b - 1) && m >= m2 (b + 1) && m > m2 (b - 2) && m >= m2 (b + 2) && m > 1e-20 then (peaks.(!np) <- b; incr np)
    done;
    let np = !np in
    if np = 0 then (Array.blit v.xr 0 v.yr 0 half; Array.blit v.xi 0 v.yi 0 half)
    else begin
      (* each peak's rotation: from its analysis phase to the phase made *)
      let rot_r = Array.make np 0. and rot_i = Array.make np 0. in
      for j = 0 to np - 1 do
        let b = peaks.(j) in
        let omega = 2. *. Float.pi *. float b /. float n in
        (* the advance since the last frame: arg (X conj Xprev) *)
        let cr = v.xr.(b) *. v.pxr.(b) +. v.xi.(b) *. v.pxi.(b) and ci = v.xi.(b) *. v.pxr.(b) -. v.xr.(b) *. v.pxi.(b) in
        let dphi = wrap (atan2 ci cr -. omega *. hop) in
        let freq = omega +. (if hop > 0. then dphi /. hop else 0.) in
        let psi = atan2 v.pyi.(b) v.pyr.(b) +. freq *. float hs in
        let phi = atan2 v.xi.(b) v.xr.(b) in
        rot_r.(j) <- cos (psi -. phi); rot_i.(j) <- sin (psi -. phi)
      done;
      let j = ref 0 in
      for b = 0 to half - 1 do
        while !j + 1 < np && abs (peaks.(!j + 1) - b) <= abs (peaks.(!j) - b) do incr j done;
        let rr = rot_r.(!j) and ri = rot_i.(!j) in
        let xr = v.xr.(b) and xi = v.xi.(b) in
        v.yr.(b) <- xr *. rr -. xi *. ri; v.yi.(b) <- xr *. ri +. xi *. rr
      done
    end
  end;
  Array.blit v.xr 0 v.pxr 0 half; Array.blit v.xi 0 v.pxi 0 half;
  Array.blit v.yr 0 v.pyr 0 half; Array.blit v.yi 0 v.pyi 0 half

(* [read start k]: [k] frames from [start], interleaved, [ch] channels
   (zeros outside); [write a k]: [k] frames out; [frames]: the input's
   length. The output is [frames * ratio] frames long. *)
let run ~ch ~frames ~ratio ~(read : int -> int -> float array) ~(write : float array -> int -> unit) ?(progress = fun (_ : float) -> ()) () =
  let ratio = Float.max 0.05 (Float.min 20. ratio) in
  let ha = float hs /. ratio in
  let out_frames = int_of_float (Float.round (float frames *. ratio)) in
  let stereo = ch >= 2 in
  let vm = voice () and vsd = voice () in
  let re = Array.make n 0. and im = Array.make n 0. in
  let acc_m = Array.make (n + hs) 0. and acc_s = Array.make (n + hs) 0. in
  let written = ref 0 and k = ref 0 and prev_a = ref 0 and first = ref true in
  while !written < out_frames do
    let a = int_of_float (Float.round (float !k *. ha)) in
    let x = read (a - n / 2) n in                         (* (frames centred on a) *)
    (* mid in the real part, side in the imaginary: one FFT *)
    for i = 0 to n - 1 do
      let w = window.(i) in
      if stereo then begin
        let l = x.(ch * i) and r = x.(ch * i + 1) in
        re.(i) <- 0.5 *. (l +. r) *. w; im.(i) <- 0.5 *. (l -. r) *. w
      end else (re.(i) <- x.(ch * i) *. w; im.(i) <- 0.)
    done;
    Spectrum.fft re im;
    (* separated: M(b) = (Z(b) + conj Z(n-b)) / 2, S(b) = (Z(b) - conj Z(n-b)) / 2i *)
    for b = 0 to half - 1 do
      let nb = (n - b) land (n - 1) in
      let zr = re.(b) and zi = im.(b) and wr = re.(nb) and wi = im.(nb) in
      vm.xr.(b) <- 0.5 *. (zr +. wr); vm.xi.(b) <- 0.5 *. (zi -. wi);
      vsd.xr.(b) <- 0.5 *. (zi +. wi); vsd.xi.(b) <- -0.5 *. (zr -. wr)
    done;
    let fm = flux vm and fs = if stereo then flux vsd else 0. in
    let jump v f = v.flux_avg > 0. && f > 1.6 *. v.flux_avg in
    let transient = (not !first) && (jump vm fm || (stereo && jump vsd fs)) in
    vm.flux_avg <- 0.9 *. vm.flux_avg +. 0.1 *. fm;
    vsd.flux_avg <- 0.9 *. vsd.flux_avg +. 0.1 *. fs;
    let hop = float (a - !prev_a) in
    synthesise vm ~reset:(!first || transient) ~hop;
    if stereo then synthesise vsd ~reset:(!first || transient) ~hop;
    (* back as one: W = M' + i S' (both Hermitian), its inverse: mid real, side imaginary *)
    for b = 0 to half - 1 do
      let mr = vm.yr.(b) and mi = vm.yi.(b) in
      let sr = if stereo then vsd.yr.(b) else 0. and si = if stereo then vsd.yi.(b) else 0. in
      re.(b) <- mr -. si; im.(b) <- mi +. sr;
      if b > 0 && b < n / 2 then begin
        (* bin n-b: conj M' + i conj S' *)
        re.(n - b) <- mr +. si; im.(n - b) <- -. mi +. sr
      end
    done;
    for i = 0 to n - 1 do im.(i) <- -. im.(i) done;
    Spectrum.fft re im;
    let s = 1. /. float n *. norm in
    for i = 0 to n - 1 do
      let w = window.(i) *. s in
      acc_m.(i) <- acc_m.(i) +. re.(i) *. w;
      acc_s.(i) <- acc_s.(i) -. im.(i) *. w                (* (the conjugate's imaginary part, negated back) *)
    done;
    first := false;
    prev_a := a;
    let start_out = !k * hs - n / 2 in
    let lo = max 0 (- start_out) in
    let take = min (hs - lo) (out_frames - !written) in
    if take > 0 then begin
      let o = Array.make (take * ch) 0. in
      for f = 0 to take - 1 do
        let m = acc_m.(lo + f) and sd = acc_s.(lo + f) in
        if stereo then (o.(ch * f) <- m +. sd; o.(ch * f + 1) <- m -. sd)
        else for c = 0 to ch - 1 do o.(ch * f + c) <- m done
      done;
      write o take;
      written := !written + take
    end;
    Array.blit acc_m hs acc_m 0 n; Array.fill acc_m n hs 0.;
    Array.blit acc_s hs acc_s 0 n; Array.fill acc_s n hs 0.;
    incr k;
    if !k land 63 = 0 then progress (float !written /. float (max 1 out_frames))
  done;
  progress 1.;
  out_frames
