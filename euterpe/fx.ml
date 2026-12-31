(* Euterpe's effects (doc/decisions/daw.md, milestone 2): applied as it
   plays, block by block, the same in a render. An effect's settings are
   the project's (Edit: undone with it); its state (filters' memories,
   delay lines) is the mixing's own (Mix.state): playing and rendering
   at once each have theirs. Stereo, in place on L R interleaved floats.
   No input or output here.

   - eq: up to 6 bands, RBJ's cookbook biquads (low and high shelves,
     peaks, low and high passes);
   - compressor: feed-forward, peak or RMS, a soft knee, attack and
     release in dB, stereo linked, makeup;
   - limiter: look-ahead (the peak seen before it comes), a ceiling never
     passed (sample peaks), release;
   - reverb: Freeverb's (Jezar's, public domain): 8 combs and 4 all-passes
     a side;
   - delay: a stereo delay line, feedback through a low-pass, mix;
   - chorus, flanger: a delay modulated by an LFO;
   - gate: below a threshold, closed (attack, hold, release);
   - de-esser: the highs above a frequency (a high-pass, its level against
     a threshold, 4:1, at most its range) lowered alone (split: a high
     shelf there, its gain the reduction) or the whole (wide); a
     switch to hear the band alone, to find the sibilance;
   - width: mid and side, the side scaled;
   - multiband: three bands split by Linkwitz-Riley crossovers (4th
     order; the low band through the upper crossover's all-pass, so that
     the bands add up flat), a compressor a band (peak, stereo linked, a
     6 dB knee), a band soloed;
   - imager: the same three bands, each's side scaled (0 mono, 1 as it
     was, 2 twice as wide); the correlation of each band and of the whole
     (-1 out of phase, +1 mono), over 300 ms;
   - exciter: the band above a frequency driven through a waveshaper at
     twice the rate (tube: asymmetric, even harmonics; tape: symmetric,
     odd ones), only what it added kept, high-passed again (no rumble, no
     DC), and mixed in;
   - cabinet: a guitar speaker's response by convolution (a file, or one
     of three made from a speaker's curve: its low cut and resonance, the
     cone's presence, the steep fall above 5 kHz), the input mono, fully
     wet, low and high cut, an output gain;
   - maximizer: louder by its threshold into a limiter whose detector sees
     the peaks between samples (4 times over: a Hann-windowed sinc, 4
     phases of 12 taps), 3 ms ahead, the gain coming down over that time;
     its release by its character, longer while it keeps reducing; a
     target loudness the panel matches;
   - denoise: a noise profile learned from a selection (each bin's mean
     magnitude, frames of 2048, hop 512); each bin lowered toward a floor
     (the reduction) as its level nears the profile times the
     sensitivity, the gains smoothed over neighbouring bins and in time
     (no "musical noise"), both channels by one gain; or what it takes
     out, to listen to; 2048 frames late (told);
   - dehum: notches at the mains' frequency and its harmonics. *)

(* ---- settings ---- *)

type kind = Eq | Compressor | Limiter | Reverb | Delay | Chorus | Flanger | Gate | DeEsser | Width
          | Multiband                        (* a compressor a band, three bands *)
          | Imager                           (* the stereo width a band, three bands *)
          | Exciter                          (* harmonics added to the highs *)
          | Maximizer                        (* louder into a true-peak limiter *)
          | Denoise                          (* a learned noise taken out, spectrally *)
          | Dehum                            (* notches at the mains' frequency and harmonics *)
          | Plugin of string                 (* a CLAP plugin: FILE#ID (Euterpe's Clap runs it) *)
          | Convolution of string            (* a reverb by convolution: its response's file, "" a space made *)
          | Cabinet of string                (* a guitar cabinet by convolution: its response's file, "" one made *)

let kinds = [ Eq; Compressor; Multiband; Limiter; Maximizer; Reverb; Convolution ""; Delay; Chorus; Flanger; Gate; DeEsser; Exciter; Cabinet ""; Denoise; Dehum; Width; Imager ]

(* a parameter: its name, its range, its default, its unit; stepped:
   whole numbers only (a switch, a choice) *)
type param = { pname : string; lo : float; hi : float; def : float; unit_ : string; log : bool; stepped : bool }

(* the plugins found (Euterpe's Clap fills it): their names, parameters *)
type plugin_info = { p_name : string; p_params : param list }
let plugins : (string, plugin_info) Hashtbl.t = Hashtbl.create 8
let plugins_lock = Mutex.create ()                 (* (filled by the scan, read by renders in other domains) *)
let plugin_info k = Mutex.protect plugins_lock (fun () -> Hashtbl.find_opt plugins k)

let name = function
  | Eq -> "EQ" | Compressor -> "Compressor" | Limiter -> "Limiter" | Reverb -> "Reverb"
  | Delay -> "Delay" | Chorus -> "Chorus" | Flanger -> "Flanger" | Gate -> "Gate" | DeEsser -> "De-esser" | Width -> "Width"
  | Multiband -> "Multiband" | Imager -> "Imager" | Exciter -> "Exciter" | Maximizer -> "Maximizer"
  | Denoise -> "Denoise" | Dehum -> "Dehum"
  | Convolution "" -> "Convolution"
  | Convolution f -> "Conv " ^ Filename.remove_extension (Filename.basename f)
  | Cabinet "" -> "Cabinet"
  | Cabinet f -> "Cab " ^ Filename.remove_extension (Filename.basename f)
  | Plugin k ->
    (match plugin_info k with
     | Some i -> i.p_name
     | None -> match String.rindex_opt k '#' with Some j -> String.sub k (j + 1) (String.length k - j - 1) | None -> k)

(* how a project names it *)
let key = function Plugin k -> "clap:" ^ k | Convolution f -> "conv:" ^ f | Cabinet f -> "cab:" ^ f | k -> name k

(* the cabinets made (no file): a speaker's curve each, from filters *)
let cabinets = [| "4x12 closed"; "2x12"; "1x12 open" |]

let p ?(log = false) pname lo hi def unit_ = { pname; lo; hi; def; unit_; log; stepped = false }

(* the EQ's bands: each its type (0 off, 1 low shelf, 2 peak, 3 high
   shelf, 4 high pass, 5 low pass), frequency, gain, Q *)
let eq_bands = 6
let eq_band_types = [| "off"; "low shelf"; "peak"; "high shelf"; "high pass"; "low pass" |]

let params = function
  | Eq ->
    List.concat (List.init eq_bands (fun b ->
        let f = [| 80.; 250.; 800.; 2500.; 6000.; 12000. |].(b) in
        let t = [| 1.; 2.; 2.; 2.; 2.; 3. |].(b) in
        [ p (Printf.sprintf "band %d type" (b + 1)) 0. 5. t "";
          p ~log:true (Printf.sprintf "band %d freq" (b + 1)) 20. 20000. f "Hz";
          p (Printf.sprintf "band %d gain" (b + 1)) (-18.) 18. 0. "dB";
          p ~log:true (Printf.sprintf "band %d Q" (b + 1)) 0.2 12. 0.9 "" ]))
  | Compressor ->
    [ p "threshold" (-60.) 0. (-18.) "dB"; p "ratio" 1. 20. 3. ":1"; p "knee" 0. 24. 6. "dB";
      p ~log:true "attack" 0.1 200. 10. "ms"; p ~log:true "release" 10. 2000. 150. "ms";
      p "makeup" 0. 24. 0. "dB"; p "rms" 0. 1. 0. "" ]
  | Limiter -> [ p "ceiling" (-12.) 0. (-1.) "dB"; p "gain" 0. 24. 0. "dB"; p ~log:true "release" 5. 1000. 80. "ms";
                 p "lookahead" 0.5 10. 5. "ms" ]
  | Reverb -> [ p "room" 0. 1. 0.6 ""; p "damping" 0. 1. 0.5 ""; p "width" 0. 1. 1. ""; p "mix" 0. 1. 0.2 "" ]
  | Delay -> [ p ~log:true "time" 1. 2000. 375. "ms"; p "feedback" 0. 0.95 0.35 ""; p ~log:true "tone" 500. 20000. 6000. "Hz";
               p "mix" 0. 1. 0.25 ""; p "ping-pong" 0. 1. 0. "" ]
  | Chorus -> [ p ~log:true "rate" 0.05 5. 0.8 "Hz"; p "depth" 0. 10. 3. "ms"; p "delay" 5. 30. 12. "ms"; p "mix" 0. 1. 0.5 "" ]
  | Flanger -> [ p ~log:true "rate" 0.05 5. 0.25 "Hz"; p "depth" 0. 5. 2. "ms"; p "feedback" (-0.95) 0.95 0.5 ""; p "mix" 0. 1. 0.5 "" ]
  | Gate -> [ p "threshold" (-90.) 0. (-50.) "dB"; p ~log:true "attack" 0.1 50. 1. "ms"; p ~log:true "hold" 1. 500. 50. "ms";
              p ~log:true "release" 5. 2000. 100. "ms" ]
  | DeEsser -> [ p ~log:true "frequency" 2000. 16000. 6000. "Hz"; p "threshold" (-60.) 0. (-30.) "dB";
                p "range" 0. 24. 10. "dB"; p ~log:true "release" 10. 500. 60. "ms";
                { (p "mode" 0. 1. 0. "") with stepped = true }; { (p "listen" 0. 1. 0. "") with stepped = true } ]
  | Width -> [ p "width" 0. 2. 1. "" ]
  | Multiband ->
    [ p ~log:true "low / mid" 40. 1000. 200. "Hz"; p ~log:true "mid / high" 1000. 12000. 3000. "Hz" ]
    @ List.concat_map (fun b ->
        [ p (b ^ " threshold") (-60.) 0. (-20.) "dB"; p (b ^ " ratio") 1. 20. 2. ":1";
          p ~log:true (b ^ " attack") 0.1 200. (if b = "low" then 30. else 10.) "ms";
          p ~log:true (b ^ " release") 10. 2000. (if b = "low" then 250. else 150.) "ms"; p (b ^ " makeup") 0. 24. 0. "dB" ])
      [ "low"; "mid"; "high" ]
    @ [ { (p "solo" 0. 3. 0. "") with stepped = true } ]
  | Denoise ->
    [ p "reduction" 0. 40. 12. "dB"; p "sensitivity" (-12.) 24. 6. "dB"; p "smoothing" 0. 1. 0.5 "";
      { (p "listen" 0. 1. 0. "") with stepped = true } ]
  | Dehum ->
    [ p "frequency" 40. 70. 50. "Hz"; { (p "harmonics" 1. 12. 6. "") with stepped = true }; p ~log:true "sharpness" 5. 100. 30. "" ]
  | Maximizer ->
    [ p "threshold" (-24.) 0. (-6.) "dB"; p "ceiling" (-3.) 0. (-1.) "dBTP"; p "character" 0. 1. 0.5 "";
      { (p "true peak" 0. 1. 1. "") with stepped = true }; p "target" (-24.) (-6.) (-14.) "LUFS" ]
  | Cabinet _ ->
    [ { (p "cabinet" 0. (float (Array.length cabinets - 1)) 0. "") with stepped = true };
      p ~log:true "low cut" 20. 500. 70. "Hz"; p ~log:true "high cut" 1000. 20000. 20000. "Hz";
      p "mix" 0. 1. 1. ""; p "output" (-24.) 12. 0. "dB" ]
  | Exciter ->
    [ p ~log:true "frequency" 500. 12000. 3000. "Hz"; p "drive" 0. 24. 9. "dB";
      { (p "mode" 0. 1. 0. "") with stepped = true }; p "amount" 0. 1. 0.3 ""; p "output" (-12.) 12. 0. "dB" ]
  | Imager ->
    [ p ~log:true "low / mid" 40. 1000. 150. "Hz"; p ~log:true "mid / high" 1000. 12000. 4000. "Hz";
      p "low width" 0. 2. 1. ""; p "mid width" 0. 2. 1. ""; p "high width" 0. 2. 1. "" ]
  | Convolution _ ->
    [ { (p "space" 0. (float (Array.length Conv.spaces - 1)) 0. "") with stepped = true };
      p "size" 0.5 2. 1. "x"; p "damping" 0. 1. 0.4 ""; p "pre-delay" 0. 200. 10. "ms";
      p ~log:true "low cut" 20. 1000. 80. "Hz"; p ~log:true "high cut" 1000. 20000. 12000. "Hz";
      p "width" 0. 2. 1. ""; p "mix" 0. 1. 0.25 "" ]
  | Plugin k -> (match plugin_info k with Some i -> i.p_params | None -> [])

let defaults k = Array.of_list (List.map (fun q -> q.def) (params k))

(* ---- floats kept unboxed in the inner loops (mynos-dchy.33): Float.max
   and Float.min as the Stdlib has them (NaN, -0. and +0. alike), but
   inlined, their result not boxed by a call ---- *)
let[@inline] fmax (x : float) (y : float) =
  if y > x || (not (Float.sign_bit y) && Float.sign_bit x) then (if x <> x then x else y) else (if y <> y then y else x)
let[@inline] fmin (x : float) (y : float) =
  if y > x || (not (Float.sign_bit y) && Float.sign_bit x) then (if y <> y then y else x) else (if x <> x then x else y)

(* ---- RBJ's biquads ---- *)
type bq = { mutable b0 : float; mutable b1 : float; mutable b2 : float; mutable a1 : float; mutable a2 : float;
            mutable x1 : float; mutable x2 : float; mutable y1 : float; mutable y2 : float }

let bq () = { b0 = 1.; b1 = 0.; b2 = 0.; a1 = 0.; a2 = 0.; x1 = 0.; x2 = 0.; y1 = 0.; y2 = 0. }

(* the band's coefficients: [t] its type (Eq's), [f] Hz, [g] dB, [q] *)
let design q rate t f g qq =
  let w = 2. *. Float.pi *. Float.min f (0.49 *. rate) /. rate in
  let cw = cos w and sw = sin w in
  let a = 10. ** (g /. 40.) in
  let alpha = sw /. (2. *. qq) in
  let set b0 b1 b2 a0 a1 a2 = q.b0 <- b0 /. a0; q.b1 <- b1 /. a0; q.b2 <- b2 /. a0; q.a1 <- a1 /. a0; q.a2 <- a2 /. a0 in
  match int_of_float t with
  | 1 ->
    let sa = 2. *. sqrt a *. alpha in
    set (a *. ((a +. 1.) -. (a -. 1.) *. cw +. sa)) (2. *. a *. ((a -. 1.) -. (a +. 1.) *. cw)) (a *. ((a +. 1.) -. (a -. 1.) *. cw -. sa))
      ((a +. 1.) +. (a -. 1.) *. cw +. sa) (-2. *. ((a -. 1.) +. (a +. 1.) *. cw)) ((a +. 1.) +. (a -. 1.) *. cw -. sa)
  | 2 -> set (1. +. alpha *. a) (-2. *. cw) (1. -. alpha *. a) (1. +. alpha /. a) (-2. *. cw) (1. -. alpha /. a)
  | 3 ->
    let sa = 2. *. sqrt a *. alpha in
    set (a *. ((a +. 1.) +. (a -. 1.) *. cw +. sa)) (-2. *. a *. ((a -. 1.) +. (a +. 1.) *. cw)) (a *. ((a +. 1.) +. (a -. 1.) *. cw -. sa))
      ((a +. 1.) -. (a -. 1.) *. cw +. sa) (2. *. ((a -. 1.) -. (a +. 1.) *. cw)) ((a +. 1.) -. (a -. 1.) *. cw -. sa)
  | 4 -> set ((1. +. cw) /. 2.) (-. (1. +. cw)) ((1. +. cw) /. 2.) (1. +. alpha) (-2. *. cw) (1. -. alpha)
  | 5 -> set ((1. -. cw) /. 2.) (1. -. cw) ((1. -. cw) /. 2.) (1. +. alpha) (-2. *. cw) (1. -. alpha)
  | _ -> set 1. 0. 0. 1. 0. 0.

let[@inline] run q x =
  let y = q.b0 *. x +. q.b1 *. q.x1 +. q.b2 *. q.x2 -. q.a1 *. q.y1 -. q.a2 *. q.y2 in
  q.x2 <- q.x1; q.x1 <- x; q.y2 <- q.y1; q.y1 <- y; y

(* ---- Linkwitz-Riley crossovers (4th order: two Butterworth sections) ---- *)
type lr4 = { lp1 : bq; lp2 : bq; hp1 : bq; hp2 : bq }
let lr4 () = { lp1 = bq (); lp2 = bq (); hp1 = bq (); hp2 = bq () }
let lr4_design x rate f =
  design x.lp1 rate 5. f 0. 0.7071; design x.lp2 rate 5. f 0. 0.7071;
  design x.hp1 rate 4. f 0. 0.7071; design x.hp2 rate 4. f 0. 0.7071
let[@inline] lp4 x v = run x.lp2 (run x.lp1 v)
let[@inline] hp4 x v = run x.hp2 (run x.hp1 v)

(* three bands of a channel: below [f1], between, above [f2]; the low one
   through the upper crossover's all-pass (its low and high added) *)
type bands3 = { x1 : lr4; x2 : lr4; ap : lr4; mutable bf1 : float; mutable bf2 : float }
let bands3 () = { x1 = lr4 (); x2 = lr4 (); ap = lr4 (); bf1 = 0.; bf2 = 0. }
let split3 b rate f1 f2 v =
  if f1 <> b.bf1 || f2 <> b.bf2 then begin
    b.bf1 <- f1; b.bf2 <- f2; lr4_design b.x1 rate f1; lr4_design b.x2 rate f2; lr4_design b.ap rate f2
  end;
  let lo0 = lp4 b.x1 v and rest = hp4 b.x1 v in
  let lo = lp4 b.ap lo0 +. hp4 b.ap lo0 in
  (lo, lp4 b.x2 rest, hp4 b.x2 rest)

(* the same into [o] (3 floats): no tuple, no boxed floats a frame *)
let split3_into b rate f1 f2 v (o : float array) =
  if f1 <> b.bf1 || f2 <> b.bf2 then begin
    b.bf1 <- f1; b.bf2 <- f2; lr4_design b.x1 rate f1; lr4_design b.x2 rate f2; lr4_design b.ap rate f2
  end;
  let lo0 = lp4 b.x1 v and rest = hp4 b.x1 v in
  o.(0) <- lp4 b.ap lo0 +. hp4 b.ap lo0;
  o.(1) <- lp4 b.x2 rest;
  o.(2) <- hp4 b.x2 rest

(* the magnitude of a biquad at [f] (dB): for the tests and the EQ's curve *)
let response q rate f =
  let w = 2. *. Float.pi *. f /. rate in
  let re z0 z1 z2 = z0 +. z1 *. cos w +. z2 *. cos (2. *. w) and im z1 z2 = -. (z1 *. sin w +. z2 *. sin (2. *. w)) in
  let nr = re q.b0 q.b1 q.b2 and ni = im q.b1 q.b2 and dr = re 1. q.a1 q.a2 and di = im q.a1 q.a2 in
  10. *. log10 ((nr *. nr +. ni *. ni) /. (dr *. dr +. di *. di))

(* ---- delay lines ---- *)
type line = { buf : float array; mutable w : int }
let line n = { buf = Array.make (max 2 n) 0.; w = 0 }
let push l x = l.buf.(l.w) <- x; l.w <- (l.w + 1) mod Array.length l.buf
(* the sample [d] behind the last pushed (d >= 1), fractional: linear *)
let[@inline] tap l d =
  let n = Array.length l.buf in
  let d = fmax 1. (fmin (float (n - 1)) d) in
  let i = int_of_float d and fr = d -. Float.of_int (int_of_float d) in
  l.buf.(((l.w - i) mod n + n) mod n) *. (1. -. fr) +. l.buf.(((l.w - (i + 1)) mod n + n) mod n) *. fr

(* ---- Freeverb ---- *)
type comb = { cl : line; store : float ref }
let[@inline] comb_step c x damp room =
  let out = c.cl.buf.(c.cl.w) in
  c.store := out *. (1. -. damp) +. !(c.store) *. damp;
  push c.cl (x +. !(c.store) *. room);
  out
let[@inline] allpass_step l x =
  let b = l.buf.(l.w) in
  push l (x +. b *. 0.5);
  b -. x
let comb_tuning = [| 1116; 1188; 1277; 1356; 1422; 1491; 1557; 1617 |]
let ap_tuning = [| 556; 441; 341; 225 |]
let spread = 23

(* ---- an effect's state ---- *)
type state =
  | S_eq of bq array * bq array                    (* L, R: a biquad a band *)
  | S_comp of { env : float ref; gain_db : float ref }
  | S_lim of { la : line * line; g : float ref;
               (* the look-ahead's loudest, kept as a queue of falling peaks:
                  their values and frames, its head and length; the frame now *)
               qv : float array; qi : int array; mutable qh : int; mutable qn : int; mutable t : int }
  | S_rev of { combs : comb array * comb array; aps : line array * line array }
  | S_delay of { dl : line * line; lp_l : float ref; lp_r : float ref }
  | S_mod of { ml : line * line; phase : float ref; fb_l : float ref; fb_r : float ref }
  | S_gate of { genv : float ref; g : float ref; mutable held : int }
  | S_dess of { dl : bq; dr : bq; sl : bq; sr : bq; dfreq : float ref; denv : float ref; dgr : float ref;
                sg : float ref }                (* the shelves' gain as designed (dB, below 0) *)
  | S_plugin of handle option            (* None: it could not be started (the sound passes) *)
  | S_conv of { mutable ckey : string * int * float * float;   (* the response it has: file, space, size, damping *)
                mutable eng : Conv.t option;
                mutable irlen : int;                          (* its frames *)
                pbuf : float array; mutable pw : int;         (* the pre-delay *)
                mutable xs : float array; mutable wl : float array; mutable wr : float array;
                hp_l : float ref; hp_r : float ref; hx_l : float ref; hx_r : float ref;
                lp_l : float ref; lp_r : float ref }
  | S_mb of { ml : bands3; mr : bands3; menv : float array; mgr : float array }
  | S_den of { deid : int; dinl : float array; dinr : float array; doutl : float array; doutr : float array;
               mutable dpos : int; dgain : float array; dre : float array; dim : float array }
  | S_hum of { hl : bq array; hr : bq array; mutable hkey : float * float * float }
  | S_maxi of { xla : line * line; xqv : float array; xqi : int array; mutable xqh : int; mutable xqn : int;
                 mutable xt : int; xg : float ref; xhl : float array; xhr : float array; mutable xhw : int;
                 sus : float ref }                     (* the reduction kept up (dB), slowly *)
  | S_exc of { el : bq; er : bq; hl2 : bq; hr2 : bq; efreq : float ref;
                pl : float ref; pr : float ref;          (* the band's last, for the half-way frames *)
                dl : float ref; dr : float ref }         (* the decimating filter's memory *)
  | S_img of { il : bands3; ir : bands3; lr : float array; ll : float array; rr2 : float array }   (* a band each, and the whole *)
  | S_none

(* a plugin running (Euterpe's Clap): [run a n values], [close] *)
and handle = { run : float array -> int -> float array -> unit; close : unit -> unit;
               latency : int }                   (* frames its output lags its input *)

(* how a plugin is started for a mixing at a rate, its insert's number
   given (its saved state: Euterpe sets it) *)
let plugin_open : (int -> int -> string -> handle option) ref = ref (fun _ _ _ -> None)

let close = function S_plugin (Some h) -> h.close () | _ -> ()

(* ---- denoise: its frames, its profiles (an insert's learned noise, by its
   number: Euterpe keeps them with the project) ---- *)
let dn_n = 2048
let dn_hop = 512
let dn_window = Array.init dn_n (fun i -> 0.5 *. (1. -. cos (2. *. Float.pi *. float i /. float dn_n)))
let profiles : (int, float array) Hashtbl.t = Hashtbl.create 4
let profiles_lock = Mutex.create ()
let profile eid = Mutex.protect profiles_lock (fun () -> Hashtbl.find_opt profiles eid)
let set_profile eid p = Mutex.protect profiles_lock (fun () -> Hashtbl.replace profiles eid p)

(* a profile from [frames] of stereo [a] (interleaved): each bin's mean
   magnitude over the frames, both channels' together *)
let learn_profile (a : float array) frames =
  let half = dn_n / 2 + 1 in
  let acc = Array.make half 0. and k = ref 0 in
  let re = Array.make dn_n 0. and im = Array.make dn_n 0. in
  let pos = ref 0 in
  while !pos + dn_n <= frames do
    for i = 0 to dn_n - 1 do
      re.(i) <- a.(2 * (!pos + i)) *. dn_window.(i); im.(i) <- a.(2 * (!pos + i) + 1) *. dn_window.(i)
    done;
    Spectrum.fft re im;
    for b = 0 to half - 1 do
      let nb = (dn_n - b) land (dn_n - 1) in
      let lr = 0.5 *. (re.(b) +. re.(nb)) and li = 0.5 *. (im.(b) -. im.(nb)) in
      let rr = 0.5 *. (im.(b) +. im.(nb)) and ri = -0.5 *. (re.(b) -. re.(nb)) in
      acc.(b) <- acc.(b) +. 0.5 *. (sqrt (lr *. lr +. li *. li) +. sqrt (rr *. rr +. ri *. ri))
    done;
    incr k; pos := !pos + dn_hop
  done;
  if !k = 0 then None else Some (Array.map (fun x -> x /. float !k) acc)

(* a profile as bytes (a state saved with the project), and back *)
let profile_to_string p =
  let b = Bytes.create (4 + 4 * Array.length p) in
  Bytes.blit_string "NR1 " 0 b 0 4;
  Array.iteri (fun i x -> Bytes.set_int32_le b (4 + 4 * i) (Int32.bits_of_float x)) p;
  Bytes.to_string b
let profile_of_string s =
  if String.length s >= 4 && String.sub s 0 4 = "NR1 " && (String.length s - 4) mod 4 = 0 then
    Some (Array.init ((String.length s - 4) / 4) (fun i -> Int32.float_of_bits (String.get_int32_le s (4 + 4 * i))))
  else None

(* the true peak's interpolator: 4 phases of 12 taps, a Hann-windowed sinc
   (as the meter's), each phase summing to 1; about 6 frames late *)
let tp_taps = 12
let tp_interp =
  let n = tp_taps * 4 in
  let c = Array.init 4 (fun ph -> Array.init tp_taps (fun k ->
      let i = k * 4 + ph in
      let x = float i -. float (n - 1) /. 2. in
      let sinc = if Float.abs x < 1e-9 then 1. else sin (Float.pi *. x /. 4.) /. (Float.pi *. x /. 4.) in
      sinc *. 0.5 *. (1. -. cos (2. *. Float.pi *. (float i +. 0.5) /. float n)))) in
  Array.iter (fun c -> let s = Array.fold_left ( +. ) 0. c in Array.iteri (fun k v -> c.(k) <- v /. s) c) c;
  c
let tp_late = 6

(* the frames an effect's output lags its input (the mixer makes the other
   paths wait as long: mynos-dchy.11): a plugin's, as it says; the
   limiter's look-ahead *)
let latency rate k (v : float array) s =
  match k, s with
  | Plugin _, S_plugin (Some h) -> max 0 h.latency
  | Limiter, S_lim lm when Array.length v > 3 ->
    min (max 1 (int_of_float (v.(3) *. 0.001 *. float rate))) (Array.length lm.qv - 2)
  | Maximizer, S_maxi _ -> max 1 (int_of_float (0.003 *. float rate)) + tp_late
  | Denoise, S_den _ -> dn_n
  | _ -> 0

(* a response read from a file, at a rate: left and right (Euterpe sets it) *)
let ir_file : (string -> int -> (float array * float array) option) ref = ref (fun _ _ -> None)
let ir_failed : (string -> unit) ref = ref (fun _ -> ())


let make ?(eid = -1) rate k =
  let r = float rate in
  match k with
  | Plugin key -> S_plugin (!plugin_open rate eid key)
  | Eq -> S_eq (Array.init eq_bands (fun _ -> bq ()), Array.init eq_bands (fun _ -> bq ()))
  | Compressor -> S_comp { env = ref 0.; gain_db = ref 0. }
  | Limiter -> let n = int_of_float (0.011 *. r) + 2 in
    S_lim { la = (line n, line n); g = ref 1.; qv = Array.make n 0.; qi = Array.make n 0; qh = 0; qn = 0; t = 0 }
  | Reverb ->
    let sc = r /. 44100. in
    let comb_of t = { cl = line (int_of_float (float t *. sc)); store = ref 0. } in
    S_rev { combs = (Array.map comb_of comb_tuning, Array.map (fun t -> comb_of (t + spread)) comb_tuning);
            aps = (Array.map (fun t -> line (int_of_float (float t *. sc))) ap_tuning,
                   Array.map (fun t -> line (int_of_float (float (t + spread) *. sc))) ap_tuning) }
  | Delay -> let n = int_of_float (2.1 *. r) in S_delay { dl = (line n, line n); lp_l = ref 0.; lp_r = ref 0. }
  | Chorus | Flanger -> let n = int_of_float (0.05 *. r) in S_mod { ml = (line n, line n); phase = ref 0.; fb_l = ref 0.; fb_r = ref 0. }
  | Gate -> S_gate { genv = ref 0.; g = ref 0.; held = 0 }
  | DeEsser -> S_dess { dl = bq (); dr = bq (); sl = bq (); sr = bq (); dfreq = ref 0.; denv = ref 0.; dgr = ref 0.; sg = ref 1. }
  | Cabinet _ | Convolution _ -> S_conv { ckey = ("", -1, 0., 0.); eng = None; irlen = 0; pbuf = Array.make (int_of_float (0.21 *. r) + 2) 0.; pw = 0;
                              xs = [||]; wl = [||]; wr = [||];
                              hp_l = ref 0.; hp_r = ref 0.; hx_l = ref 0.; hx_r = ref 0.; lp_l = ref 0.; lp_r = ref 0. }
  | Width -> S_none
  | Multiband -> S_mb { ml = bands3 (); mr = bands3 (); menv = Array.make 3 0.; mgr = Array.make 3 0. }
  | Denoise -> S_den { deid = eid; dinl = Array.make dn_n 0.; dinr = Array.make dn_n 0.; doutl = Array.make dn_n 0.;
                      doutr = Array.make dn_n 0.; dpos = 0; dgain = Array.make (dn_n / 2 + 1) 1.;
                      dre = Array.make dn_n 0.; dim = Array.make dn_n 0. }
  | Dehum -> S_hum { hl = Array.init 12 (fun _ -> bq ()); hr = Array.init 12 (fun _ -> bq ()); hkey = (0., 0., 0.) }
  | Maximizer -> let n = int_of_float (0.011 *. r) + 24 in
    S_maxi { xla = (line n, line n); xqv = Array.make n 0.; xqi = Array.make n 0; xqh = 0; xqn = 0; xt = 0; xg = ref 1.;
             xhl = Array.make tp_taps 0.; xhr = Array.make tp_taps 0.; xhw = 0; sus = ref 0. }
  | Exciter -> S_exc { el = bq (); er = bq (); hl2 = bq (); hr2 = bq (); efreq = ref 0.; pl = ref 0.; pr = ref 0.; dl = ref 0.; dr = ref 0. }
  | Imager -> S_img { il = bands3 (); ir = bands3 (); lr = Array.make 4 0.; ll = Array.make 4 0.; rr2 = Array.make 4 0. }

let[@inline] db_to x = 10. ** (x /. 20.)


(* a cabinet made: a unit impulse through its speaker's curve (biquads), 4096
   frames *)
let cabinet_ir rate idx =
  let r = float rate in
  let stage t f g q = let b = bq () in design b r t f g q; b in
  let chain = match idx with
    | 0 -> [ stage 4. 75. 0. 0.9; stage 2. 110. 4. 1.5; stage 2. 500. (-3.) 1.; stage 2. 2200. 5. 1.2;
             stage 5. 4500. 0. 0.8; stage 5. 4500. 0. 0.8 ]
    | 1 -> [ stage 4. 90. 0. 0.8; stage 2. 130. 3. 1.4; stage 2. 2800. 4. 1.5; stage 5. 5500. 0. 0.7; stage 5. 5500. 0. 0.7 ]
    | _ -> [ stage 4. 110. 0. 0.7; stage 2. 1600. 3. 1.; stage 2. 3500. 3. 2.; stage 5. 6500. 0. 0.7; stage 5. 6500. 0. 0.7 ] in
  Array.init 4096 (fun i -> List.fold_left (fun x b -> run b x) (if i = 0 then 1. else 0.) chain)
let[@inline] to_db x = if x <= 1e-12 then -240. else 20. *. log10 x
let coef rate ms = if ms <= 0. then 0. else exp (-1. /. (ms *. 0.001 *. float rate))

(* [n] frames of [a] (L R) through the effect [k] (its settings [v],
   its state [s]) *)
(* the dehum's notches, designed again when its settings moved *)
let dehum_notches hl hr r (f0, k, q) =
  for i = 0 to 11 do
    let f = f0 *. float (i + 1) in
    List.iter (fun b ->
        if i < int_of_float k && f < 0.45 *. r then begin
          let w = 2. *. Float.pi *. f /. r in
          let cw = cos w and alpha = sin w /. (2. *. q) in
          let a0 = 1. +. alpha in
          b.b0 <- 1. /. a0; b.b1 <- -2. *. cw /. a0; b.b2 <- 1. /. a0; b.a1 <- -2. *. cw /. a0; b.a2 <- (1. -. alpha) /. a0
        end else (b.b0 <- 1.; b.b1 <- 0.; b.b2 <- 0.; b.a1 <- 0.; b.a2 <- 0.)) [ hl.(i); hr.(i) ]
  done

(* (the inner loops' helpers, inlined: their floats not boxed, mynos-dchy.33) *)
(* a multiband band's gain this frame, its envelope and reduction kept *)
let[@inline] mb_band (menv : float array) (mgr : float array) (att : float array) (rel : float array) (v : float array) b x knee =
  let base = 2 + 5 * b in
  let thr = v.(base) and ratio = v.(base + 1) and makeup = v.(base + 4) in
  let k = if x > menv.(b) then att.(b) else rel.(b) in
  menv.(b) <- k *. menv.(b) +. (1. -. k) *. x;
  let over = to_db menv.(b) -. thr in
  let target =
    if 2. *. over < -. knee then 0.
    else if 2. *. Float.abs over <= knee then (1. -. 1. /. ratio) *. (over +. knee /. 2.) ** 2. /. (2. *. knee)
    else (1. -. 1. /. ratio) *. over in
  mgr.(b) <- target;
  db_to (makeup -. target)
let[@inline] img_acc (lr : float array) (ll : float array) (rr2 : float array) k j l rr =
  lr.(j) <- k *. lr.(j) +. (1. -. k) *. l *. rr;
  ll.(j) <- k *. ll.(j) +. (1. -. k) *. l *. l;
  rr2.(j) <- k *. rr2.(j) +. (1. -. k) *. rr *. rr
let[@inline] img_acc_mono (lr : float array) (ll : float array) (rr2 : float array) k j l =
  let l2 = l *. l in
  lr.(j) <- k *. lr.(j) +. (1. -. k) *. l2;
  ll.(j) <- k *. ll.(j) +. (1. -. k) *. l2;
  rr2.(j) <- k *. rr2.(j) +. (1. -. k) *. l2
let[@inline] exc_shape tube bias u = if tube then tanh (u +. bias) -. tanh bias else tanh u
(* (twice the rate: the half-way frame by interpolation, both shaped,
   their average a frame) *)
let[@inline] exc_added tube bias g band prev =
  (0.5 *. (exc_shape tube bias (0.5 *. (band +. prev) *. g) +. exc_shape tube bias (band *. g))) /. g -. 0.5 *. (band +. 0.5 *. (band +. prev))

let process rate k (v : float array) s (a : float array) n =
  let r = float rate in
  match k, s with
  | Eq, S_eq (ql, qr) ->
    for b = 0 to eq_bands - 1 do
      let t = v.(4 * b) in
      if t >= 0.5 then begin
        design ql.(b) r t v.(4 * b + 1) v.(4 * b + 2) v.(4 * b + 3);
        design qr.(b) r t v.(4 * b + 1) v.(4 * b + 2) v.(4 * b + 3);
        let l = ql.(b) and rr = qr.(b) in
        for f = 0 to n - 1 do
          a.(2 * f) <- run l a.(2 * f);
          a.(2 * f + 1) <- run rr a.(2 * f + 1)
        done
      end
    done
  | Compressor, S_comp c ->
    let thr = v.(0) and ratio = v.(1) and knee = v.(2) and makeup = v.(5) and rms = v.(6) >= 0.5 in
    let att = coef rate v.(3) and rel = coef rate v.(4) and det = coef rate 5. in
    for f = 0 to n - 1 do
      let l = a.(2 * f) and rr = a.(2 * f + 1) in
      let x = Float.max (Float.abs l) (Float.abs rr) in
      let lvl =
        if rms then (c.env := det *. !(c.env) +. (1. -. det) *. (x *. x); to_db (sqrt !(c.env)))
        else to_db x in
      (* the static curve: below the knee nothing, above it the ratio *)
      let over = lvl -. thr in
      let target =
        if 2. *. over < -. knee then 0.
        else if knee > 0. && 2. *. Float.abs over <= knee then (1. /. ratio -. 1.) *. (over +. knee /. 2.) ** 2. /. (2. *. knee)
        else (1. /. ratio -. 1.) *. over in
      let k = if target < !(c.gain_db) then att else rel in
      c.gain_db := k *. !(c.gain_db) +. (1. -. k) *. target;
      let g = db_to (!(c.gain_db) +. makeup) in
      a.(2 * f) <- l *. g; a.(2 * f + 1) <- rr *. g
    done
  | Limiter, S_lim lm ->
    let ceiling = db_to v.(0) and pre = db_to v.(1) and rel = coef rate v.(2) in
    let la = max 1 (int_of_float (v.(3) *. 0.001 *. r)) in
    let ll, lr = lm.la in
    let np = Array.length lm.qv in
    let la = min la (np - 2) in
    for f = 0 to n - 1 do
      let l = a.(2 * f) *. pre and rr = a.(2 * f + 1) *. pre in
      push ll l; push lr rr;
      (* the loudest of the last la+1 frames (the look-ahead's window): a
         queue of peaks each louder than those after it; the new one
         drops the quieter at the back, the old leave at the front *)
      let x = Float.max (Float.abs l) (Float.abs rr) in
      while lm.qn > 0 && lm.qv.((lm.qh + lm.qn - 1) mod np) <= x do lm.qn <- lm.qn - 1 done;
      let back = (lm.qh + lm.qn) mod np in
      lm.qv.(back) <- x; lm.qi.(back) <- lm.t; lm.qn <- lm.qn + 1;
      while lm.qi.(lm.qh) < lm.t - la do lm.qh <- (lm.qh + 1) mod np; lm.qn <- lm.qn - 1 done;
      lm.t <- lm.t + 1;
      let m = lm.qv.(lm.qh) in
      (* the gain it needs, at once; then back up slowly *)
      let need = if m > ceiling then ceiling /. m else 1. in
      lm.g := (if need < !(lm.g) then need else rel *. !(lm.g) +. (1. -. rel) *. need);
      let g = Float.min !(lm.g) need in
      let dl = tap ll (float la) and dr = tap lr (float la) in
      let ol = dl *. g and orr = dr *. g in
      a.(2 * f) <- Float.max (-. ceiling) (Float.min ceiling ol);
      a.(2 * f + 1) <- Float.max (-. ceiling) (Float.min ceiling orr)
    done
  | Reverb, S_rev rv ->
    let room = 0.7 +. 0.28 *. v.(0) and damp = 0.4 *. v.(1) and width = v.(2) and mix = v.(3) in
    let wet1 = mix *. (width /. 2. +. 0.5) and wet2 = mix *. ((1. -. width) /. 2.) and dry = 1. -. mix in
    let cl, cr = rv.combs and al, ar = rv.aps in
    (* (loops, not closures over the sums: their floats unboxed) *)
    for f = 0 to n - 1 do
      let l = a.(2 * f) and rr = a.(2 * f + 1) in
      let input = (l +. rr) *. 0.015 in
      let ol = ref 0. and orr = ref 0. in
      for i = 0 to Array.length cl - 1 do ol := !ol +. comb_step cl.(i) input damp room done;
      for i = 0 to Array.length cr - 1 do orr := !orr +. comb_step cr.(i) input damp room done;
      for i = 0 to Array.length al - 1 do ol := allpass_step al.(i) !ol done;
      for i = 0 to Array.length ar - 1 do orr := allpass_step ar.(i) !orr done;
      a.(2 * f) <- l *. dry +. !ol *. wet1 +. !orr *. wet2;
      a.(2 * f + 1) <- rr *. dry +. !orr *. wet1 +. !ol *. wet2
    done
  | Delay, S_delay d ->
    let t = v.(0) *. 0.001 *. r and fb = v.(1) and mix = v.(3) and pp = v.(4) >= 0.5 in
    let lpk = exp (-2. *. Float.pi *. v.(2) /. r) in
    let ll, lr = d.dl in
    for f = 0 to n - 1 do
      let l = a.(2 * f) and rr = a.(2 * f + 1) in
      let el = tap ll t and er = tap lr t in
      d.lp_l := (1. -. lpk) *. el +. lpk *. !(d.lp_l);
      d.lp_r := (1. -. lpk) *. er +. lpk *. !(d.lp_r);
      (* (ping-pong: the input, both sides summed, into the left alone; each
         repeat crosses to the other side: left, right, left... a mono
         input made stereo, mynos-dchy.73. Before, each side took its own
         input: on a mono signal no ping-pong at all) *)
      if pp then (push ll (0.5 *. (l +. rr) +. !(d.lp_r) *. fb); push lr (!(d.lp_l) *. fb))
      else (push ll (l +. !(d.lp_l) *. fb); push lr (rr +. !(d.lp_r) *. fb));
      a.(2 * f) <- l *. (1. -. mix) +. el *. mix;
      a.(2 * f + 1) <- rr *. (1. -. mix) +. er *. mix
    done
  | (Chorus | Flanger), S_mod m ->
    let rate_hz = v.(0) and depth = v.(1) *. 0.001 *. r in
    let base, fb, mix = if k = Chorus then (v.(2) *. 0.001 *. r, 0., v.(3)) else (depth +. 0.0005 *. r, v.(2), v.(3)) in
    let ll, lr = m.ml in
    let step = 2. *. Float.pi *. rate_hz /. r in
    for f = 0 to n - 1 do
      let l = a.(2 * f) and rr = a.(2 * f + 1) in
      let dl = base +. depth *. sin !(m.phase) and dr = base +. depth *. sin (!(m.phase) +. Float.pi /. 2.) in
      let el = tap ll dl and er = tap lr dr in
      push ll (l +. el *. fb); push lr (rr +. er *. fb);
      m.phase := Float.rem (!(m.phase) +. step) (2. *. Float.pi);
      a.(2 * f) <- l *. (1. -. mix) +. el *. mix;
      a.(2 * f + 1) <- rr *. (1. -. mix) +. er *. mix
    done
  | Gate, S_gate gt ->
    let thr = db_to v.(0) and att = coef rate v.(1) and rel = coef rate v.(3) in
    let hold = int_of_float (v.(2) *. 0.001 *. r) in
    for f = 0 to n - 1 do
      let l = a.(2 * f) and rr = a.(2 * f + 1) in
      let x = Float.max (Float.abs l) (Float.abs rr) in
      gt.genv := Float.max x (!(gt.genv) *. 0.9995);
      let open_ = !(gt.genv) >= thr in
      if open_ then gt.held <- hold else if gt.held > 0 then gt.held <- gt.held - 1;
      let target = if open_ || gt.held > 0 then 1. else 0. in
      let k = if target > !(gt.g) then att else rel in
      gt.g := k *. !(gt.g) +. (1. -. k) *. target;
      a.(2 * f) <- l *. !(gt.g); a.(2 * f + 1) <- rr *. !(gt.g)
    done
  | Multiband, S_mb m ->
    let f1 = v.(0) and f2 = Float.max (v.(1)) (v.(0) *. 1.5) in
    let solo = int_of_float (Float.round v.(17)) in
    let att = Array.init 3 (fun b -> coef rate v.(2 + 5 * b + 2)) and rel = Array.init 3 (fun b -> coef rate v.(2 + 5 * b + 3)) in
    let knee = 6. in
    let lb = Array.make 3 0. and rb = Array.make 3 0. in
    for f = 0 to n - 1 do
      split3_into m.ml r f1 f2 a.(2 * f) lb; split3_into m.mr r f1 f2 a.(2 * f + 1) rb;
      let ol = ref 0. and orr = ref 0. in
      for b = 0 to 2 do
        let bl = lb.(b) and br = rb.(b) in
        let g = mb_band m.menv m.mgr att rel v b (Float.max (Float.abs bl) (Float.abs br)) knee in
        if solo = 0 || solo = b + 1 then (ol := !ol +. bl *. g; orr := !orr +. br *. g)
      done;
      a.(2 * f) <- !ol; a.(2 * f + 1) <- !orr
    done
  | Denoise, S_den d ->
    let half = dn_n / 2 + 1 in
    let floor = db_to (-. v.(0)) and thr = db_to v.(1) and listen = v.(3) >= 0.5 in
    let rel = 0.9 *. v.(2) in
    let prof = profile d.deid in
    for f = 0 to n - 1 do
      (* in: the newest frame at the end of a ring of dn_n; out: what the
         overlap-add finished dn_n frames ago *)
      let p = d.dpos in
      let ol = d.doutl.(p) and orr = d.doutr.(p) in
      d.doutl.(p) <- 0.; d.doutr.(p) <- 0.;
      d.dinl.(p) <- a.(2 * f); d.dinr.(p) <- a.(2 * f + 1);
      a.(2 * f) <- ol; a.(2 * f + 1) <- orr;
      d.dpos <- (p + 1) mod dn_n;
      if d.dpos mod dn_hop = 0 then begin
        (* a frame: the last dn_n frames, oldest first *)
        for i = 0 to dn_n - 1 do
          let j = (d.dpos + i) mod dn_n in
          d.dre.(i) <- d.dinl.(j) *. dn_window.(i); d.dim.(i) <- d.dinr.(j) *. dn_window.(i)
        done;
        Spectrum.fft d.dre d.dim;
        (match prof with
         | Some pr when Array.length pr = half ->
           (* each bin's gain: toward the floor as it nears the noise *)
           let g = Array.make half 1. in
           for b = 0 to half - 1 do
             let nb = (dn_n - b) land (dn_n - 1) in
             let lr = 0.5 *. (d.dre.(b) +. d.dre.(nb)) and li = 0.5 *. (d.dim.(b) -. d.dim.(nb)) in
             let rr = 0.5 *. (d.dim.(b) +. d.dim.(nb)) and ri = -0.5 *. (d.dre.(b) -. d.dre.(nb)) in
             let m = 0.5 *. (sqrt (lr *. lr +. li *. li) +. sqrt (rr *. rr +. ri *. ri)) in
             let noise = pr.(b) *. thr in
             g.(b) <- (if m <= 1e-12 then floor else Float.max floor (1. -. noise /. m))
           done;
           (* smoothed over neighbouring bins, then in time (down at once, up slowly) *)
           for b = 0 to half - 1 do
             let lo = max 0 (b - 2) and hi = min (half - 1) (b + 2) in
             let s = ref 0. in
             for c = lo to hi do s := !s +. g.(c) done;
             let gb = !s /. float (hi - lo + 1) in
             d.dgain.(b) <- (if gb < d.dgain.(b) then gb else rel *. d.dgain.(b) +. (1. -. rel) *. gb)
           done;
           (* the gains on the packed spectrum: a real gain a bin, the same for both halves *)
           for b = 0 to half - 1 do
             let gb = if listen then 1. -. d.dgain.(b) else d.dgain.(b) in
             d.dre.(b) <- d.dre.(b) *. gb; d.dim.(b) <- d.dim.(b) *. gb;
             if b > 0 && b < dn_n / 2 then (d.dre.(dn_n - b) <- d.dre.(dn_n - b) *. gb; d.dim.(dn_n - b) <- d.dim.(dn_n - b) *. gb)
           done
         | _ -> if listen then (Array.fill d.dre 0 dn_n 0.; Array.fill d.dim 0 dn_n 0.));
        (* back: the inverse (conjugate, forward, conjugate), windowed, added in *)
        for i = 0 to dn_n - 1 do d.dim.(i) <- -. d.dim.(i) done;
        Spectrum.fft d.dre d.dim;
        let s = 1. /. float dn_n /. 1.5 in
        for i = 0 to dn_n - 1 do
          let j = (d.dpos + i) mod dn_n in
          let w = dn_window.(i) *. s in
          d.doutl.(j) <- d.doutl.(j) +. d.dre.(i) *. w;
          d.doutr.(j) <- d.doutr.(j) -. d.dim.(i) *. w
        done
      end
    done
  | Dehum, S_hum h ->
    (let key = (v.(0), Float.round v.(1), v.(2)) in
     if key <> h.hkey then (h.hkey <- key; dehum_notches h.hl h.hr r key));
    let k = min 12 (int_of_float (Float.round v.(1))) in
    for f = 0 to n - 1 do
      let l = ref a.(2 * f) and rr = ref a.(2 * f + 1) in
      for i = 0 to k - 1 do l := run h.hl.(i) !l; rr := run h.hr.(i) !rr done;
      a.(2 * f) <- !l; a.(2 * f + 1) <- !rr
    done
  | Maximizer, S_maxi m ->
    let gain = db_to (-. v.(0)) and ceiling = db_to v.(1) and tp = v.(3) >= 0.5 in
    let la = max 1 (int_of_float (0.003 *. r)) in
    let np = Array.length m.xqv in
    let d = la + tp_late in
    let ll, lr = m.xla in
    let att = 1. -. exp (-5. /. float la) in
    let sus_k = coef rate 1000. in
    for f = 0 to n - 1 do
      let l = a.(2 * f) *. gain and rr = a.(2 * f + 1) *. gain in
      push ll l; push lr rr;
      m.xhl.(m.xhw) <- l; m.xhr.(m.xhw) <- rr; m.xhw <- (m.xhw + 1) mod tp_taps;
      (* what the detector sees, tp_late frames back: the 4 points between
         samples (true peak), or the sample *)
      let x =
        if tp then begin
          let best = ref 0. in
          for ph = 0 to 3 do
            let c = tp_interp.(ph) and yl = ref 0. and yr = ref 0. in
            for k = 0 to tp_taps - 1 do
              let j = (m.xhw + tp_taps - 1 - k) mod tp_taps in
              yl := !yl +. c.(k) *. m.xhl.(j); yr := !yr +. c.(k) *. m.xhr.(j)
            done;
            best := Float.max !best (Float.max (Float.abs !yl) (Float.abs !yr))
          done;
          !best
        end else
          let j = (m.xhw + tp_taps - 1 - tp_late) mod tp_taps in
          Float.max (Float.abs m.xhl.(j)) (Float.abs m.xhr.(j)) in
      (* the loudest of the window ahead (a queue of falling peaks, as the limiter's) *)
      while m.xqn > 0 && m.xqv.((m.xqh + m.xqn - 1) mod np) <= x do m.xqn <- m.xqn - 1 done;
      let back = (m.xqh + m.xqn) mod np in
      m.xqv.(back) <- x; m.xqi.(back) <- m.xt; m.xqn <- m.xqn + 1;
      while m.xqi.(m.xqh) < m.xt - la do m.xqh <- (m.xqh + 1) mod np; m.xqn <- m.xqn - 1 done;
      m.xt <- m.xt + 1;
      let pk = m.xqv.(m.xqh) in
      let need = if pk > ceiling then ceiling /. pk else 1. in
      (* down over the look-ahead, back up by the character, slower while it keeps reducing *)
      let rel_ms = (20. +. 480. *. v.(2)) *. (1. +. 3. *. Float.min 1. (!(m.sus) /. 6.)) in
      m.xg := (if need < !(m.xg) then !(m.xg) +. (need -. !(m.xg)) *. att else (let k = coef rate rel_ms in k *. !(m.xg) +. (1. -. k) *. need));
      m.sus := sus_k *. !(m.sus) +. (1. -. sus_k) *. (-20. *. log10 (Float.max 1e-6 !(m.xg)));
      let ol = tap ll (float d) *. !(m.xg) and orr = tap lr (float d) *. !(m.xg) in
      a.(2 * f) <- Float.max (-. ceiling) (Float.min ceiling ol);
      a.(2 * f + 1) <- Float.max (-. ceiling) (Float.min ceiling orr)
    done
  | Exciter, S_exc x ->
    if v.(0) <> !(x.efreq) then begin
      x.efreq := v.(0);
      List.iter (fun q -> design q r 4. v.(0) 0. 0.7071) [ x.el; x.er; x.hl2; x.hr2 ]
    end;
    let g = db_to v.(1) and tube = v.(2) < 0.5 and amount = v.(3) and out = db_to v.(4) in
    let bias = 0.3 in
    for f = 0 to n - 1 do
      let l = a.(2 * f) and rr = a.(2 * f + 1) in
      let bl = run x.el l and br = run x.er rr in
      let hl = run x.hl2 (exc_added tube bias g bl !(x.pl)) and hr = run x.hr2 (exc_added tube bias g br !(x.pr)) in
      x.pl := bl; x.pr := br;
      a.(2 * f) <- (l +. 2. *. amount *. hl) *. out;
      a.(2 * f + 1) <- (rr +. 2. *. amount *. hr) *. out
    done
  | Imager, S_img m ->
    let f1 = v.(0) and f2 = Float.max v.(1) (v.(0) *. 1.5) in
    let k = coef rate 300. in
    let lb = Array.make 3 0. and rb = Array.make 3 0. in
    for f = 0 to n - 1 do
      split3_into m.il r f1 f2 a.(2 * f) lb; split3_into m.ir r f1 f2 a.(2 * f + 1) rb;
      let ol = ref 0. and orr = ref 0. in
      for j = 0 to 2 do
        let bl = lb.(j) and br = rb.(j) in
        let mid = 0.5 *. (bl +. br) and side = 0.5 *. (bl -. br) *. v.(2 + j) in
        let l = mid +. side and rr = mid -. side in
        img_acc m.lr m.ll m.rr2 k j l rr;
        ol := !ol +. l; orr := !orr +. rr
      done;
      img_acc m.lr m.ll m.rr2 k 3 !ol !orr;
      a.(2 * f) <- !ol; a.(2 * f + 1) <- !orr
    done
  | DeEsser, S_dess d ->
    if v.(0) <> !(d.dfreq) then begin
      d.dfreq := v.(0); d.sg := 1.; design d.dl r 4. v.(0) 0. 0.7071; design d.dr r 4. v.(0) 0. 0.7071
    end;
    let thr = v.(1) and range = v.(2) and wide = v.(4) >= 0.5 and listen = v.(5) >= 0.5 in
    let att = coef rate 0.5 and rel = coef rate v.(3) in
    for f = 0 to n - 1 do
      let l = a.(2 * f) and rr = a.(2 * f + 1) in
      let hl = run d.dl l and hr = run d.dr rr in
      let x = Float.max (Float.abs hl) (Float.abs hr) in
      d.denv := (if x > !(d.denv) then att else rel) *. !(d.denv) +. (1. -. (if x > !(d.denv) then att else rel)) *. x;
      let target = Float.min range (Float.max 0. (0.75 *. (to_db !(d.denv) -. thr))) in
      let k = if target > !(d.dgr) then att else rel in
      d.dgr := k *. !(d.dgr) +. (1. -. k) *. target;
      let g = db_to (-. !(d.dgr)) in
      if listen then (a.(2 * f) <- hl; a.(2 * f + 1) <- hr)
      else if wide then (a.(2 * f) <- l *. g; a.(2 * f + 1) <- rr *. g)
      else begin
        (* (split: a high shelf at the frequency, its gain the reduction,
           designed again every 16 frames when it moved) *)
        if f land 15 = 0 && Float.abs (-. !(d.dgr) -. !(d.sg)) > 0.05 then begin
          d.sg := -. !(d.dgr); design d.sl r 3. !(d.dfreq) !(d.sg) 0.7071; design d.sr r 3. !(d.dfreq) !(d.sg) 0.7071
        end;
        a.(2 * f) <- (if !(d.sg) > -0.05 then l else run d.sl l);
        a.(2 * f + 1) <- (if !(d.sg) > -0.05 then rr else run d.sr rr)
      end
    done
  | Convolution file, S_conv c ->
    (* its response: made again only when the space, its size or damping, or the file change *)
    let space = int_of_float (Float.round v.(0)) in
    let key = (file, space, (if file = "" then v.(1) else 0.), (if file = "" then v.(2) else 0.)) in
    if key <> c.ckey then begin
      c.ckey <- key;
      let made () = let l, rr = Conv.generate rate space v.(1) v.(2) in Conv.normalize l rr in
      let l, rr =
        if file = "" then made ()
        else match !ir_file file rate with
          | Some (l, rr) when Array.length l > 0 -> Conv.normalize l rr
          | _ -> !ir_failed file; made () in
      c.irlen <- Array.length l;
      c.eng <- Some (Conv.create l rr)
    end;
    (match c.eng with
     | None -> ()
     | Some eng ->
       if Array.length c.xs < n then (c.xs <- Array.make n 0.; c.wl <- Array.make n 0.; c.wr <- Array.make n 0.);
       (* the input, mono, through the pre-delay (whole frames) *)
       let np = Array.length c.pbuf in
       let pd = max 0 (min (np - 1) (int_of_float (Float.round (v.(3) *. 0.001 *. r)))) in
       for f = 0 to n - 1 do
         let x = 0.5 *. (a.(2 * f) +. a.(2 * f + 1)) in
         c.pbuf.(c.pw) <- x;
         c.xs.(f) <- c.pbuf.((c.pw - pd + np) mod np);
         c.pw <- (c.pw + 1) mod np
       done;
       Conv.process eng c.xs c.wl c.wr n;
       let k_hp = exp (-2. *. Float.pi *. v.(4) /. r) and k_lp = exp (-2. *. Float.pi *. v.(5) /. r) in
       let wd = v.(6) and mix = v.(7) in
       for f = 0 to n - 1 do
         let l = a.(2 * f) and rr = a.(2 * f + 1) in
         let wl = c.wl.(f) and wr = c.wr.(f) in
         (* the low cut (a one-pole high pass), the high cut (a one-pole low pass) *)
         let hl = k_hp *. (!(c.hp_l) +. wl -. !(c.hx_l)) and hr = k_hp *. (!(c.hp_r) +. wr -. !(c.hx_r)) in
         c.hx_l := wl; c.hx_r := wr; c.hp_l := hl; c.hp_r := hr;
         c.lp_l := k_lp *. !(c.lp_l) +. (1. -. k_lp) *. hl;
         c.lp_r := k_lp *. !(c.lp_r) +. (1. -. k_lp) *. hr;
         let m = 0.5 *. (!(c.lp_l) +. !(c.lp_r)) and s = 0.5 *. (!(c.lp_l) -. !(c.lp_r)) *. wd in
         a.(2 * f) <- l *. (1. -. mix) +. (m +. s) *. mix;
         a.(2 * f + 1) <- rr *. (1. -. mix) +. (m -. s) *. mix
       done)
  | Cabinet file, S_conv c ->
    let idx = max 0 (min (Array.length cabinets - 1) (int_of_float (Float.round v.(0)))) in
    let key = (file, (if file = "" then idx else -1), 0., 0.) in
    if key <> c.ckey then begin
      c.ckey <- key;
      let made () = let h = cabinet_ir rate idx in (h, Array.copy h) in
      let l, rr =
        if file = "" then made ()
        else match !ir_file file rate with
          | Some (l, rr) when Array.length l > 0 -> (l, rr)
          | _ -> !ir_failed file; made () in
      (* (unity for a flat spectrum: its energy one) *)
      let l, rr = Conv.normalize l rr in
      c.irlen <- Array.length l;
      c.eng <- Some (Conv.create l rr)
    end;
    (match c.eng with
     | None -> ()
     | Some eng ->
       if Array.length c.xs < n then (c.xs <- Array.make n 0.; c.wl <- Array.make n 0.; c.wr <- Array.make n 0.);
       for f = 0 to n - 1 do c.xs.(f) <- 0.5 *. (a.(2 * f) +. a.(2 * f + 1)) done;
       Conv.process eng c.xs c.wl c.wr n;
       let k_hp = exp (-2. *. Float.pi *. v.(1) /. r) and k_lp = exp (-2. *. Float.pi *. Float.min v.(2) (0.45 *. r) /. r) in
       let mix = v.(3) and out = db_to v.(4) in
       let lp_on = v.(2) < 19999. in
       for f = 0 to n - 1 do
         let l = a.(2 * f) and rr = a.(2 * f + 1) in
         let wl = c.wl.(f) and wr = c.wr.(f) in
         let hl = k_hp *. (!(c.hp_l) +. wl -. !(c.hx_l)) and hr = k_hp *. (!(c.hp_r) +. wr -. !(c.hx_r)) in
         c.hx_l := wl; c.hx_r := wr; c.hp_l := hl; c.hp_r := hr;
         let ol, orr =
           if lp_on then begin
             c.lp_l := k_lp *. !(c.lp_l) +. (1. -. k_lp) *. hl;
             c.lp_r := k_lp *. !(c.lp_r) +. (1. -. k_lp) *. hr;
             (!(c.lp_l), !(c.lp_r))
           end else (hl, hr) in
         a.(2 * f) <- (l *. (1. -. mix) +. ol *. mix) *. out;
         a.(2 * f + 1) <- (rr *. (1. -. mix) +. orr *. mix) *. out
       done)
  | Width, _ ->
    let wd = v.(0) in
    for f = 0 to n - 1 do
      let l = a.(2 * f) and rr = a.(2 * f + 1) in
      let mid = (l +. rr) *. 0.5 and side = (l -. rr) *. 0.5 *. wd in
      a.(2 * f) <- mid +. side; a.(2 * f + 1) <- mid -. side
    done
  | Plugin _, S_plugin (Some h) -> h.run a n v
  | _ -> ()

(* ---- a mono track's effects in mono (the owner's, 2026-12-30,
   mynos-dchy.73): a channel computed, not two the same. An effect
   treating both channels alike runs its left half alone on [a] (n
   floats, one a frame); Width leaves a mono signal as it is; the others
   (a reverb, a chorus, a convolution, a plugin...) are given it as
   stereo, the track staying mono after them while their output's left
   and right are the same. [mirror]: the right half made the left's, when
   the track turns stereo (nothing left in it from before) ---- *)
type mono_way = Mono | Same | Stereo

let mono_way k (v : float array) = match k with
  | Eq | Compressor | Limiter | Gate | DeEsser | Multiband | Dehum | Maximizer | Exciter | Imager -> Mono
  | Delay when v.(4) < 0.5 -> Mono            (* (ping-pong: its repeats left and right, stereo) *)
  | Width -> Same
  | _ -> Stereo

(* what an effect makes of a mono input, before it is heard: [Some true]
   stereo, [Some false] mono, [None] it depends (a stereo plugin) *)
let widens k (v : float array) ~plugin_io = match k with
  | Reverb | Chorus | Flanger | Convolution _ -> Some true
  | Delay -> Some (v.(4) >= 0.5)
  | Cabinet f -> Some (f <> "")
  | Plugin key -> (match plugin_io key with Some (_, 1) -> Some false | Some (1, _) -> Some true | _ -> None)
  | _ -> Some false

let copy_bq (d : bq) (s : bq) =
  d.b0 <- s.b0; d.b1 <- s.b1; d.b2 <- s.b2; d.a1 <- s.a1; d.a2 <- s.a2;
  d.x1 <- s.x1; d.x2 <- s.x2; d.y1 <- s.y1; d.y2 <- s.y2
let copy_lr4 d s = copy_bq d.lp1 s.lp1; copy_bq d.lp2 s.lp2; copy_bq d.hp1 s.hp1; copy_bq d.hp2 s.hp2
let copy_bands3 (d : bands3) (s : bands3) = copy_lr4 d.x1 s.x1; copy_lr4 d.x2 s.x2; copy_lr4 d.ap s.ap; d.bf1 <- s.bf1; d.bf2 <- s.bf2
let copy_line d s = if Array.length d.buf = Array.length s.buf then (Array.blit s.buf 0 d.buf 0 (Array.length s.buf); d.w <- s.w)

let mirror = function
  | S_eq (ql, qr) -> Array.iteri (fun i q -> copy_bq qr.(i) q) ql
  | S_lim lm -> copy_line (snd lm.la) (fst lm.la)
  | S_delay d -> copy_line (snd d.dl) (fst d.dl); d.lp_r := !(d.lp_l)
  | S_dess d -> copy_bq d.dr d.dl; copy_bq d.sr d.sl
  | S_mb m -> copy_bands3 m.mr m.ml
  | S_hum h -> Array.iteri (fun i q -> copy_bq h.hr.(i) q) h.hl
  | S_maxi m -> copy_line (snd m.xla) (fst m.xla); Array.blit m.xhl 0 m.xhr 0 (Array.length m.xhl)
  | S_exc x -> copy_bq x.er x.el; copy_bq x.hr2 x.hl2; x.pr := !(x.pl); x.dr := !(x.dl)
  | S_img m -> copy_bands3 m.ir m.il
  | _ -> ()

let process_mono rate k (v : float array) s (a : float array) n =
  let r = float rate in
  match k, s with
  | Eq, S_eq (ql, qr) ->
    for b = 0 to eq_bands - 1 do
      let t = v.(4 * b) in
      if t >= 0.5 then begin
        design ql.(b) r t v.(4 * b + 1) v.(4 * b + 2) v.(4 * b + 3);
        (* (the right's coefficients kept as the left's: mirrored or not) *)
        let q = qr.(b) and l = ql.(b) in
        q.b0 <- l.b0; q.b1 <- l.b1; q.b2 <- l.b2; q.a1 <- l.a1; q.a2 <- l.a2;
        for f = 0 to n - 1 do a.(f) <- run l a.(f) done
      end
    done
  | Compressor, S_comp c ->
    let thr = v.(0) and ratio = v.(1) and knee = v.(2) and makeup = v.(5) and rms = v.(6) >= 0.5 in
    let att = coef rate v.(3) and rel = coef rate v.(4) and det = coef rate 5. in
    for f = 0 to n - 1 do
      let l = a.(f) in
      let x = Float.abs l in
      let lvl =
        if rms then (c.env := det *. !(c.env) +. (1. -. det) *. (x *. x); to_db (sqrt !(c.env)))
        else to_db x in
      let over = lvl -. thr in
      let target =
        if 2. *. over < -. knee then 0.
        else if knee > 0. && 2. *. Float.abs over <= knee then (1. /. ratio -. 1.) *. (over +. knee /. 2.) ** 2. /. (2. *. knee)
        else (1. /. ratio -. 1.) *. over in
      let k = if target < !(c.gain_db) then att else rel in
      c.gain_db := k *. !(c.gain_db) +. (1. -. k) *. target;
      a.(f) <- l *. db_to (!(c.gain_db) +. makeup)
    done
  | Limiter, S_lim lm ->
    let ceiling = db_to v.(0) and pre = db_to v.(1) and rel = coef rate v.(2) in
    let la = max 1 (int_of_float (v.(3) *. 0.001 *. r)) in
    let ll, _ = lm.la in
    let np = Array.length lm.qv in
    let la = min la (np - 2) in
    for f = 0 to n - 1 do
      let l = a.(f) *. pre in
      push ll l;
      let x = Float.abs l in
      while lm.qn > 0 && lm.qv.((lm.qh + lm.qn - 1) mod np) <= x do lm.qn <- lm.qn - 1 done;
      let back = (lm.qh + lm.qn) mod np in
      lm.qv.(back) <- x; lm.qi.(back) <- lm.t; lm.qn <- lm.qn + 1;
      while lm.qi.(lm.qh) < lm.t - la do lm.qh <- (lm.qh + 1) mod np; lm.qn <- lm.qn - 1 done;
      lm.t <- lm.t + 1;
      let m = lm.qv.(lm.qh) in
      let need = if m > ceiling then ceiling /. m else 1. in
      lm.g := (if need < !(lm.g) then need else rel *. !(lm.g) +. (1. -. rel) *. need);
      let g = Float.min !(lm.g) need in
      a.(f) <- Float.max (-. ceiling) (Float.min ceiling (tap ll (float la) *. g))
    done
  | Delay, S_delay d ->
    let t = v.(0) *. 0.001 *. r and fb = v.(1) and mix = v.(3) in
    let lpk = exp (-2. *. Float.pi *. v.(2) /. r) in
    let ll, _ = d.dl in
    for f = 0 to n - 1 do
      let l = a.(f) in
      let el = tap ll t in
      d.lp_l := (1. -. lpk) *. el +. lpk *. !(d.lp_l);
      push ll (l +. !(d.lp_l) *. fb);
      a.(f) <- l *. (1. -. mix) +. el *. mix
    done
  | Gate, S_gate gt ->
    let thr = db_to v.(0) and att = coef rate v.(1) and rel = coef rate v.(3) in
    let hold = int_of_float (v.(2) *. 0.001 *. r) in
    for f = 0 to n - 1 do
      let l = a.(f) in
      gt.genv := Float.max (Float.abs l) (!(gt.genv) *. 0.9995);
      let open_ = !(gt.genv) >= thr in
      if open_ then gt.held <- hold else if gt.held > 0 then gt.held <- gt.held - 1;
      let target = if open_ || gt.held > 0 then 1. else 0. in
      let k = if target > !(gt.g) then att else rel in
      gt.g := k *. !(gt.g) +. (1. -. k) *. target;
      a.(f) <- l *. !(gt.g)
    done
  | Multiband, S_mb m ->
    let f1 = v.(0) and f2 = Float.max (v.(1)) (v.(0) *. 1.5) in
    let solo = int_of_float (Float.round v.(17)) in
    let att = Array.init 3 (fun b -> coef rate v.(2 + 5 * b + 2)) and rel = Array.init 3 (fun b -> coef rate v.(2 + 5 * b + 3)) in
    let knee = 6. in
    let lb = Array.make 3 0. in
    for f = 0 to n - 1 do
      split3_into m.ml r f1 f2 a.(f) lb;
      let ol = ref 0. in
      for b = 0 to 2 do
        let bl = lb.(b) in
        let g = mb_band m.menv m.mgr att rel v b (Float.abs bl) knee in
        if solo = 0 || solo = b + 1 then ol := !ol +. bl *. g
      done;
      a.(f) <- !ol
    done
  | Dehum, S_hum h ->
    (let key = (v.(0), Float.round v.(1), v.(2)) in
     if key <> h.hkey then (h.hkey <- key; dehum_notches h.hl h.hr r key));
    let k = min 12 (int_of_float (Float.round v.(1))) in
    for f = 0 to n - 1 do
      let l = ref a.(f) in
      for i = 0 to k - 1 do l := run h.hl.(i) !l done;
      a.(f) <- !l
    done
  | Maximizer, S_maxi m ->
    let gain = db_to (-. v.(0)) and ceiling = db_to v.(1) and tp = v.(3) >= 0.5 in
    let la = max 1 (int_of_float (0.003 *. r)) in
    let np = Array.length m.xqv in
    let d = la + tp_late in
    let ll, _ = m.xla in
    let att = 1. -. exp (-5. /. float la) in
    let sus_k = coef rate 1000. in
    for f = 0 to n - 1 do
      let l = a.(f) *. gain in
      push ll l;
      m.xhl.(m.xhw) <- l; m.xhw <- (m.xhw + 1) mod tp_taps;
      let x =
        if tp then begin
          let best = ref 0. in
          for ph = 0 to 3 do
            let c = tp_interp.(ph) and yl = ref 0. in
            for k = 0 to tp_taps - 1 do
              yl := !yl +. c.(k) *. m.xhl.((m.xhw + tp_taps - 1 - k) mod tp_taps)
            done;
            best := Float.max !best (Float.abs !yl)
          done;
          !best
        end else Float.abs m.xhl.((m.xhw + tp_taps - 1 - tp_late) mod tp_taps) in
      while m.xqn > 0 && m.xqv.((m.xqh + m.xqn - 1) mod np) <= x do m.xqn <- m.xqn - 1 done;
      let back = (m.xqh + m.xqn) mod np in
      m.xqv.(back) <- x; m.xqi.(back) <- m.xt; m.xqn <- m.xqn + 1;
      while m.xqi.(m.xqh) < m.xt - la do m.xqh <- (m.xqh + 1) mod np; m.xqn <- m.xqn - 1 done;
      m.xt <- m.xt + 1;
      let pk = m.xqv.(m.xqh) in
      let need = if pk > ceiling then ceiling /. pk else 1. in
      let rel_ms = (20. +. 480. *. v.(2)) *. (1. +. 3. *. Float.min 1. (!(m.sus) /. 6.)) in
      m.xg := (if need < !(m.xg) then !(m.xg) +. (need -. !(m.xg)) *. att else (let k = coef rate rel_ms in k *. !(m.xg) +. (1. -. k) *. need));
      m.sus := sus_k *. !(m.sus) +. (1. -. sus_k) *. (-20. *. log10 (Float.max 1e-6 !(m.xg)));
      a.(f) <- Float.max (-. ceiling) (Float.min ceiling (tap ll (float d) *. !(m.xg)))
    done
  | Exciter, S_exc x ->
    if v.(0) <> !(x.efreq) then begin
      x.efreq := v.(0);
      List.iter (fun q -> design q r 4. v.(0) 0. 0.7071) [ x.el; x.er; x.hl2; x.hr2 ]
    end;
    let g = db_to v.(1) and tube = v.(2) < 0.5 and amount = v.(3) and out = db_to v.(4) in
    let bias = 0.3 in
    for f = 0 to n - 1 do
      let l = a.(f) in
      let bl = run x.el l in
      let hl = run x.hl2 (exc_added tube bias g bl !(x.pl)) in
      x.pl := bl;
      a.(f) <- (l +. 2. *. amount *. hl) *. out
    done
  | Imager, S_img m ->
    (* (a mono signal: no side to scale; its bands summed, the meters fed) *)
    let f1 = v.(0) and f2 = Float.max v.(1) (v.(0) *. 1.5) in
    let k = coef rate 300. in
    let lb = Array.make 3 0. in
    for f = 0 to n - 1 do
      split3_into m.il r f1 f2 a.(f) lb;
      let l0 = lb.(0) and l1 = lb.(1) and l2 = lb.(2) in
      img_acc_mono m.lr m.ll m.rr2 k 0 l0; img_acc_mono m.lr m.ll m.rr2 k 1 l1; img_acc_mono m.lr m.ll m.rr2 k 2 l2;
      let o = l0 +. l1 +. l2 in
      img_acc_mono m.lr m.ll m.rr2 k 3 o;
      a.(f) <- o
    done
  | DeEsser, S_dess d ->
    if v.(0) <> !(d.dfreq) then begin
      d.dfreq := v.(0); d.sg := 1.; design d.dl r 4. v.(0) 0. 0.7071; design d.dr r 4. v.(0) 0. 0.7071
    end;
    let thr = v.(1) and range = v.(2) and wide = v.(4) >= 0.5 and listen = v.(5) >= 0.5 in
    let att = coef rate 0.5 and rel = coef rate v.(3) in
    for f = 0 to n - 1 do
      let l = a.(f) in
      let hl = run d.dl l in
      let x = Float.abs hl in
      d.denv := (if x > !(d.denv) then att else rel) *. !(d.denv) +. (1. -. (if x > !(d.denv) then att else rel)) *. x;
      let target = Float.min range (Float.max 0. (0.75 *. (to_db !(d.denv) -. thr))) in
      let k = if target > !(d.dgr) then att else rel in
      d.dgr := k *. !(d.dgr) +. (1. -. k) *. target;
      let g = db_to (-. !(d.dgr)) in
      if listen then a.(f) <- hl
      else if wide then a.(f) <- l *. g
      else begin
        if f land 15 = 0 && Float.abs (-. !(d.dgr) -. !(d.sg)) > 0.05 then begin
          d.sg := -. !(d.dgr); design d.sl r 3. !(d.dfreq) !(d.sg) 0.7071; design d.sr r 3. !(d.dfreq) !(d.sg) 0.7071
        end;
        a.(f) <- (if !(d.sg) > -0.05 then l else run d.sl l)
      end
    done
  | _ -> ()

(* ---- a silent track's effects skipped (mynos-dchy.74): how long each
   still sounds after its input has gone silent, in frames (to a millionth,
   -120 dB, its envelopes settled); [max_int]: never known (a plugin) ----
   [skip]: what an effect skipped [n] frames keeps moving (a chorus's
   wave), so that it goes on as if it had run *)
let tail rate k (v : float array) s =
  let r = float rate in
  let ms x = int_of_float (x *. 0.001 *. r) in
  let decays per_round gain =
    if gain <= 1e-6 then per_round else int_of_float (Float.ceil (log 1e-6 /. log (Float.min 0.9999 gain))) * per_round + per_round in
  match k, s with
  | Plugin _, _ -> max_int
  | Eq, _ -> ms 2500.
  | Compressor, _ -> ms (5. *. v.(4) +. 50.)
  | Limiter, _ -> ms (v.(3) +. 5. *. v.(2) +. 20.)
  | Gate, _ -> 30000 + ms (v.(2) +. 5. *. v.(3))
  | DeEsser, _ -> ms (5. *. v.(3) +. 50.)
  | Multiband, _ -> ms (5. *. List.fold_left Float.max 0. [ v.(5); v.(10); v.(15) ] +. 200.)
  | Maximizer, _ -> ms (5. *. 4. *. (20. +. 480. *. v.(2)) +. 5000.)
  | (Exciter | Imager | Dehum | Width), _ -> ms 1000.
  | Denoise, _ -> 3 * dn_n
  | Reverb, _ -> decays (int_of_float (1700. *. r /. 44100.)) (0.7 +. 0.28 *. v.(0)) + ms 100.
  | Delay, _ -> decays (ms v.(0) + 1) v.(1) + ms 50.
  | Chorus, _ -> ms 60.
  | Flanger, _ -> decays (ms 50.) (Float.abs v.(2))
  | (Convolution _ | Cabinet _), S_conv c -> (if c.eng = None then 0 else c.irlen) + ms 250. + ms 50.
  | _ -> ms 1000.

let skip rate k (v : float array) s n = match k, s with
  | (Chorus | Flanger), S_mod m ->
    m.phase := Float.rem (!(m.phase) +. 2. *. Float.pi *. v.(0) /. float rate *. float n) (2. *. Float.pi)
  | _ -> ()

(* the dynamics' static curves, as their panels draw them: the output's
   level (dB) for an input's [x] (dB), its settings [v]; neg_infinity:
   closed (a gate) *)
let has_curve = function Compressor | Limiter | Gate | DeEsser | Maximizer -> true | _ -> false
let curve k (v : float array) x =
  match k with
  | Compressor ->
    let thr = v.(0) and ratio = v.(1) and knee = v.(2) and makeup = v.(5) in
    let over = x -. thr in
    let red =
      if 2. *. over < -. knee then 0.
      else if knee > 0. && 2. *. Float.abs over <= knee then (1. /. ratio -. 1.) *. (over +. knee /. 2.) ** 2. /. (2. *. knee)
      else (1. /. ratio -. 1.) *. over in
    x +. red +. makeup
  | Limiter -> Float.min (x +. v.(1)) v.(0)
  | Maximizer -> Float.min (x -. v.(0)) v.(1)
  | Gate -> if x >= v.(0) then x else neg_infinity
  | DeEsser -> x -. Float.min v.(2) (Float.max 0. (0.75 *. (x -. v.(1))))
  | _ -> x

(* what its detector hears now, linear, when it is not the input's peak
   (a de-esser's: the band) *)
let detector = function S_dess d -> Some !(d.denv) | _ -> None

(* more to show than one reduction: held (the most since the window looked,
   falling back: a multiband's reductions, dB) or as it is now (an
   imager's correlations, a band each and the whole) *)
type extra = Held of float array | Now of float array
let correlation lr ll rr = let d = sqrt (ll *. rr) in if d < 1e-9 then 1. else Float.max (-1.) (Float.min 1. (lr /. d))
let extra = function
  | S_mb m -> Some (Held (Array.copy m.mgr))
  | S_img m -> Some (Now (Array.init 4 (fun j -> correlation m.lr.(j) m.ll.(j) m.rr2.(j))))
  | _ -> None

(* how much it takes away now, in dB (a compressor, a limiter, a gate) *)
let reduction = function
  | S_comp c -> Some (Float.max 0. (-. !(c.gain_db)))
  | S_lim lm -> Some (if !(lm.g) >= 1. then 0. else -20. *. log10 (Float.max 1e-6 !(lm.g)))
  | S_gate gt -> Some (Float.min 60. (if !(gt.g) >= 1. then 0. else -20. *. log10 (Float.max 1e-6 !(gt.g))))
  | S_dess d -> Some !(d.dgr)
  | S_maxi m -> Some (if !(m.xg) >= 1. then 0. else -20. *. log10 (Float.max 1e-6 !(m.xg)))
  | S_mb m -> Some (Array.fold_left Float.max 0. m.mgr)
  | _ -> None
