(* Euterpe's effects, checked on the host (make test): each against what
   it must do *)
let failures = ref 0
let check name ok = if not ok then begin incr failures; Printf.printf "FAIL %s\n%!" name end
let rate = 48000
let sine ?(amp = 1.) hz n = Array.init (2 * n) (fun i -> amp *. sin (2. *. Float.pi *. hz *. float (i / 2) /. float rate))
let peak a from = let m = ref 0. in Array.iteri (fun i v -> if i >= 2 * from then m := Float.max !m (Float.abs v)) a; !m
let db = Fx.to_db
let run k v a = let s = Fx.make rate k in Fx.process rate k v s a (Array.length a / 2); a

(* the de-esser: a loud 12 kHz tone lowered by its range, a 500 Hz one of the
   same level untouched (split), the band heard alone without the low one *)
let () =
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params Fx.DeEsser)) in
  let n = 24000 in
  let hi = peak (run Fx.DeEsser v (sine ~amp:0.5 12000. n)) 12000 and lo = peak (run Fx.DeEsser v (sine ~amp:0.5 500. n)) 12000 in
  check (Printf.sprintf "de-esser: 12 kHz at -6 dB lowered by its range (%.1f dB)" (db hi -. db 0.5)) (Float.abs (db hi -. db 0.5 +. v.(2)) < 1.5);
  check (Printf.sprintf "de-esser: 500 Hz at -6 dB untouched (%.2f dB)" (db lo -. db 0.5)) (Float.abs (db lo -. db 0.5) < 0.2);
  let quiet = peak (run Fx.DeEsser v (sine ~amp:0.005 7000. n)) 12000 in
  check (Printf.sprintf "de-esser: a quiet 7 kHz untouched (%.2f dB)" (db quiet -. db 0.005)) (Float.abs (db quiet -. db 0.005) < 0.2);
  let lv = Array.copy v in lv.(5) <- 1.;
  let band = peak (run Fx.DeEsser lv (sine ~amp:0.5 500. n)) 12000 in
  check (Printf.sprintf "de-esser: listening, the band alone (500 Hz at %.1f dB)" (db band -. db 0.5)) (db band -. db 0.5 < -20.)

(* the multiband: at ratio 1 the bands add up flat (Linkwitz-Riley, the
   all-pass on the low band); a loud mid tone lowered, a low one not *)
let () =
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params Fx.Multiband)) in
  List.iter (fun b -> v.(2 + 5 * b + 1) <- 1.) [ 0; 1; 2 ];
  let n = 24000 in
  let worst = ref 0. in
  (* (RMS: a sample peak near Nyquist depends on where the samples fall, and the all-pass moves them) *)
  let rms a from = let s = ref 0. and k = ref 0 in Array.iteri (fun i x -> if i >= 2 * from then (s := !s +. x *. x; incr k)) a; sqrt (!s /. float !k) in
  List.iter (fun hz -> let o = rms (run Fx.Multiband v (sine ~amp:0.5 hz n)) 12000 in worst := Float.max !worst (Float.abs (db o -. db (0.5 /. sqrt 2.))))
    [ 50.; 150.; 200.; 400.; 1000.; 3000.; 6000.; 15000. ];
  check (Printf.sprintf "multiband: at ratio 1 the bands add up flat (within %.3f dB)" !worst) (!worst < 0.1);
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params Fx.Multiband)) in
  v.(2 + 5 + 0) <- (-30.); v.(2 + 5 + 1) <- 4.;                 (* the mid band: -30 dB, 4:1 *)
  let mid = peak (run Fx.Multiband v (sine ~amp:0.5 1000. n)) 12000 and low = peak (run Fx.Multiband v (sine ~amp:0.05 60. n)) 12000 in
  check (Printf.sprintf "multiband: a loud mid tone lowered (%.1f dB)" (db mid -. db 0.5)) (db mid -. db 0.5 < -10.);
  check (Printf.sprintf "multiband: a quiet low tone untouched (%.2f dB)" (db low -. db 0.05)) (Float.abs (db low -. db 0.05) < 0.2)

(* the imager: at width 1 nothing changes (the bands add up flat); width 0
   everywhere makes it mono (correlation +1); a side alone at width 0, silent *)
let () =
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params Fx.Imager)) in
  let n = 24000 in
  let st = Array.init (2 * n) (fun i -> let t = float (i / 2) /. float rate in
                        if i mod 2 = 0 then 0.4 *. sin (2. *. Float.pi *. 300. *. t) else 0.4 *. sin (2. *. Float.pi *. 2500. *. t)) in
  let rms a from c = let s = ref 0. and k = ref 0 in Array.iteri (fun i x -> if i >= 2 * from && i mod 2 = c then (s := !s +. x *. x; incr k)) a; sqrt (!s /. float !k) in
  let o = run Fx.Imager v (Array.copy st) in
  check (Printf.sprintf "imager: at width 1 as it was (L %.3f, R %.3f dB)" (db (rms o 12000 0) -. db (rms st 12000 0)) (db (rms o 12000 1) -. db (rms st 12000 1)))
    (Float.abs (db (rms o 12000 0) -. db (rms st 12000 0)) < 0.1 && Float.abs (db (rms o 12000 1) -. db (rms st 12000 1)) < 0.1);
  let v0 = Array.copy v in v0.(2) <- 0.; v0.(3) <- 0.; v0.(4) <- 0.;
  let s = Fx.make rate Fx.Imager in
  let side = Array.init (2 * n) (fun i -> let x = 0.4 *. sin (2. *. Float.pi *. 1000. *. float (i / 2) /. float rate) in if i mod 2 = 0 then x else -. x) in
  Fx.process rate Fx.Imager v0 s side n;
  check (Printf.sprintf "imager: width 0, a side alone silent (%.1f dB)" (db (peak side 12000))) (db (peak side 12000) < -60.);
  let s = Fx.make rate Fx.Imager in
  let a = Array.copy st in Fx.process rate Fx.Imager v0 s a n;
  (match Fx.extra s with
   | Some (Fx.Now c) -> check (Printf.sprintf "imager: width 0, mono (correlation %.3f)" c.(3)) (c.(3) > 0.999)
   | _ -> check "imager: its correlation" false)

(* the exciter: a high tone gains harmonics (tube: the 2nd, tape: the 3rd
   and not the 2nd); a low tone, below its frequency, none *)
let () =
  let at a hz from = (* (its amplitude at hz: Goertzel on the left channel) *)
    let k = 2. *. cos (2. *. Float.pi *. hz /. float rate) and s1 = ref 0. and s2 = ref 0. and m = ref 0 in
    Array.iteri (fun i x -> if i >= 2 * from && i mod 2 = 0 then (let s0 = x +. k *. !s1 -. !s2 in s2 := !s1; s1 := s0; incr m)) a;
    let p = !s1 *. !s1 +. !s2 *. !s2 -. k *. !s1 *. !s2 in 2. *. sqrt (Float.max 0. p) /. float !m in
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params Fx.Exciter)) in
  let n = 24000 in
  let tube = run Fx.Exciter v (sine ~amp:0.5 4000. n) in
  let h2 = db (at tube 8000. 12000) -. db (at tube 4000. 12000) in
  check (Printf.sprintf "exciter: tube, a 4 kHz tone's 2nd harmonic at %.1f dB" h2) (h2 > -40. && h2 < -6.);
  let vt = Array.copy v in vt.(2) <- 1.;
  let tape = run Fx.Exciter vt (sine ~amp:0.5 4000. n) in
  let t2 = db (at tape 8000. 12000) -. db (at tape 4000. 12000) and t3 = db (at tape 12000. 12000) -. db (at tape 4000. 12000) in
  check (Printf.sprintf "exciter: tape, the 3rd at %.1f dB, the 2nd at %.1f" t3 t2) (t3 > -40. && t2 < -60.);
  let low = run Fx.Exciter v (sine ~amp:0.5 200. n) in
  let l2 = db (at low 400. 12000) -. db (at low 200. 12000) in
  check (Printf.sprintf "exciter: a 200 Hz tone, its 2nd at %.1f dB (none)" l2) (l2 < -60.)

(* a cabinet made: a speaker's fall above 5 kHz, its low cut *)
let () =
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params (Fx.Cabinet ""))) in
  let n = 24000 in
  let lvl hz = let o = run (Fx.Cabinet "") v (sine ~amp:0.3 hz n) in let m = ref 0. in
    Array.iteri (fun i x -> if i >= 2 * 12000 then m := Float.max !m (Float.abs x)) o; db !m in
  let a2k = lvl 2000. and a9k = lvl 9000. and a40 = lvl 40. in
  check (Printf.sprintf "cabinet: 9 kHz %.1f dB under 2 kHz" (a2k -. a9k)) (a2k -. a9k > 20.);
  check (Printf.sprintf "cabinet: 40 Hz %.1f dB under 2 kHz" (a2k -. a40)) (a2k -. a40 > 10.)

(* the maximizer: louder, its true peak (4 times over) under its ceiling;
   without true peak, the samples under it but the peaks between them over *)
let () =
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params Fx.Maximizer)) in
  v.(0) <- (-12.);
  let n = 24000 in
  (* (a tone at a quarter of the rate, a quarter cycle on: its samples always 3 dB under its crests) *)
  let x = Array.init (2 * n) (fun i -> 0.5 *. sin (2. *. Float.pi *. 12000. *. float (i / 2) /. float rate +. Float.pi /. 4.)) in
  let true_peak a from =
    let m = ref 0. in
    for f = from + 12 to Array.length a / 2 - 1 do
      for ph = 0 to 3 do
        let c = Fx.tp_interp.(ph) and y = ref 0. in
        for k = 0 to 11 do y := !y +. c.(k) *. a.(2 * (f - k)) done;
        m := Float.max !m (Float.abs !y)
      done
    done; !m in
  let o = run Fx.Maximizer v (Array.copy x) in
  let rms a from = let s = ref 0. and k = ref 0 in Array.iteri (fun i y -> if i >= 2 * from then (s := !s +. y *. y; incr k)) a; sqrt (!s /. float !k) in
  check (Printf.sprintf "maximizer: louder (%+.1f dB RMS)" (db (rms o 12000) -. db (rms x 12000))) (db (rms o 12000) -. db (rms x 12000) > 3.);
  check (Printf.sprintf "maximizer: true peak %.2f dBTP under its ceiling -1" (db (true_peak o 12000))) (db (true_peak o 12000) < -0.8);
  let v0 = Array.copy v in v0.(3) <- 0.;
  let o0 = run Fx.Maximizer v0 (Array.copy x) in
  check (Printf.sprintf "maximizer: true peak off, samples at %.2f dB, between them %.2f" (db (peak o0 12000)) (db (true_peak o0 12000)))
    (db (peak o0 12000) < -0.95 && db (true_peak o0 12000) > db (true_peak o 12000) +. 0.3)

(* the time stretch: a tone keeps its pitch and level, the length follows
   the ratio; channels out of phase stay so *)
let () =
  let n = 48000 in
  let x = Array.init (2 * n) (fun i -> let v = 0.5 *. sin (2. *. Float.pi *. 440. *. float (i / 2) /. float rate) in if i mod 2 = 0 then v else -. v) in
  let read start k = Array.init (2 * k) (fun i -> let f = start + i / 2 in if f < 0 || f >= n then 0. else x.(2 * f + i mod 2)) in
  List.iter (fun ratio ->
      let out = Buffer.create 16 and got = ref [] in
      ignore out;
      let len = Stretch.run ~ch:2 ~frames:n ~ratio ~read ~write:(fun a _ -> got := a :: !got) () in
      let y = Array.concat (List.rev !got) in
      let frames = Array.length y / 2 in
      let at hz = (* Goertzel, the left channel, the middle half *)
        let k = 2. *. cos (2. *. Float.pi *. hz /. float rate) and s1 = ref 0. and s2 = ref 0. and m = ref 0 in
        for f = frames / 4 to 3 * frames / 4 do let s0 = y.(2 * f) +. k *. !s1 -. !s2 in s2 := !s1; s1 := s0; incr m done;
        2. *. sqrt (Float.max 0. (!s1 *. !s1 +. !s2 *. !s2 -. k *. !s1 *. !s2)) /. float !m in
      let a440 = at 440. and off = Float.max (at (440. /. ratio)) (at 400.) in
      let corr = let s = ref 0. and l2 = ref 0. and r2 = ref 0. in
        for f = frames / 4 to 3 * frames / 4 do s := !s +. y.(2 * f) *. y.(2 * f + 1); l2 := !l2 +. y.(2 * f) ** 2.; r2 := !r2 +. y.(2 * f + 1) ** 2. done;
        !s /. sqrt (!l2 *. !r2) in
      check (Printf.sprintf "stretch x%.2f: %d frames for %d" ratio frames (int_of_float (float n *. ratio))) (len = frames && abs (frames - int_of_float (Float.round (float n *. ratio))) <= 1);
      check (Printf.sprintf "stretch x%.2f: 440 Hz kept at %.1f dB, %.1f dB elsewhere" ratio (db a440 -. db 0.5) (db off -. db a440))
        (Float.abs (db a440 -. db 0.5) < 1. && db off -. db a440 < -30.);
      check (Printf.sprintf "stretch x%.2f: channels out of phase stay so (%.3f)" ratio corr) (corr < -0.99))
    [ 1.5; 0.7 ]

(* denoise: a profile learned from noise alone; then a tone in that noise:
   the noise lowered by about the reduction, the tone kept *)
let () =
  Random.init 3;
  let n = 48000 * 3 in
  let noise () = Array.init (2 * n) (fun _ -> 0.01 *. (Random.float 2. -. 1.)) in
  let prof = match Fx.learn_profile (noise ()) n with Some p -> p | None -> failwith "no profile" in
  Fx.set_profile 4242 prof;
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params Fx.Denoise)) in      (* (12 dB) *)
  let goertzel a hz from =
    let k = 2. *. cos (2. *. Float.pi *. hz /. float rate) and s1 = ref 0. and s2 = ref 0. and m = ref 0 in
    Array.iteri (fun i x -> if i >= 2 * from && i mod 2 = 0 then (let s0 = x +. k *. !s1 -. !s2 in s2 := !s1; s1 := s0; incr m)) a;
    2. *. sqrt (Float.max 0. (!s1 *. !s1 +. !s2 *. !s2 -. k *. !s1 *. !s2)) /. float !m in
  let run_dn a = let st = Fx.make ~eid:4242 rate Fx.Denoise in
    let block = 256 in let f = ref 0 in
    while !f + block <= n do let b = Array.sub a (2 * !f) (2 * block) in Fx.process rate Fx.Denoise v st b block; Array.blit b 0 a (2 * !f) (2 * block); f := !f + block done; a in
  let nz = noise () in
  let x = Array.mapi (fun i z -> z +. 0.2 *. sin (2. *. Float.pi *. 1000. *. float (i / 2) /. float rate)) nz in
  let rms a from = let s = ref 0. and k = ref 0 in Array.iteri (fun i y -> if i >= 2 * from then (s := !s +. y *. y; incr k)) a; sqrt (!s /. float !k) in
  let y = run_dn (Array.copy x) in
  let tone_in = goertzel x 1000. 24000 and tone_out = goertzel y 1000. 24000 in
  (* the noise: the same noise alone through it (the tone 30 dB above it
     would swamp a measure of what is left beside it) *)
  let nz2 = noise () in
  let nin = rms nz2 24000 and nout = rms (run_dn (Array.copy nz2)) 24000 in
  check (Printf.sprintf "denoise: the tone kept (%.2f dB)" (db tone_out -. db tone_in)) (Float.abs (db tone_out -. db tone_in) < 1.);
  check (Printf.sprintf "denoise: the noise lowered by %.1f dB (reduction 12)" (db nin -. db nout)) (db nin -. db nout > 8.);
  (* without a profile: as it was, 2048 frames late *)
  let st = Fx.make ~eid:4343 rate Fx.Denoise in
  let a = Array.sub x 0 (2 * 8192) in let b = Array.copy a in
  Fx.process rate Fx.Denoise v st b 8192;
  let worst = ref 0. in for f = 4096 to 8191 do worst := Float.max !worst (Float.abs (b.(2 * f) -. a.(2 * (f - 2048)))) done;
  check (Printf.sprintf "denoise: nothing learned, the sound as it was 2048 frames late (within %.1e)" !worst) (!worst < 1e-9)

(* dehum: 50 Hz and its 3rd lowered far, a 1 kHz tone kept *)
let () =
  let v = Array.of_list (List.map (fun q -> q.Fx.def) (Fx.params Fx.Dehum)) in
  let n = 48000 * 2 in
  let x = Array.init (2 * n) (fun i -> let t = float (i / 2) /. float rate in
                        0.1 *. sin (2. *. Float.pi *. 50. *. t) +. 0.05 *. sin (2. *. Float.pi *. 150. *. t) +. 0.2 *. sin (2. *. Float.pi *. 1000. *. t)) in
  let y = run Fx.Dehum v (Array.copy x) in
  let g a hz = let k = 2. *. cos (2. *. Float.pi *. hz /. float rate) and s1 = ref 0. and s2 = ref 0. and m = ref 0 in
    Array.iteri (fun i z -> if i >= 2 * 48000 && i mod 2 = 0 then (let s0 = z +. k *. !s1 -. !s2 in s2 := !s1; s1 := s0; incr m)) a;
    2. *. sqrt (Float.max 0. (!s1 *. !s1 +. !s2 *. !s2 -. k *. !s1 *. !s2)) /. float !m in
  let d hz = db (g y hz) -. db (g x hz) in
  check (Printf.sprintf "dehum: 50 Hz %.1f dB, 150 Hz %.1f dB, 1 kHz %.2f dB" (d 50.) (d 150.) (d 1000.))
    (d 50. < -30. && d 150. < -30. && Float.abs (d 1000.) < 0.5)

(* the SoundFont player: a font made here (a looped 441 Hz sine, root key
   69, a 0.1 s release): read back; key 81 sounds at 882 Hz, held past the
   sample's end by its loop, silent soon after it is let go *)
let sf2_test_font () =
  let le16 v = String.init 2 (fun i -> Char.chr ((v lsr (8 * i)) land 255)) in
  let le32 v = String.init 4 (fun i -> Char.chr ((v lsr (8 * i)) land 255)) in
  let name20 n = n ^ String.make (20 - String.length n) '\000' in
  let chunk id body = id ^ le32 (String.length body) ^ body ^ (if String.length body land 1 = 1 then "\000" else "") in
  let list kind items = chunk "LIST" (kind ^ String.concat "" items) in
  let frames = 4410 in
  let smpl = String.concat "" (List.init (frames + 46) (fun i ->
      if i >= frames then le16 0 else le16 (int_of_float (16000. *. sin (2. *. Float.pi *. float i /. 100.)) land 0xFFFF))) in
  let phdr = name20 "Sine" ^ le16 0 ^ le16 0 ^ le16 0 ^ le32 0 ^ le32 0 ^ le32 0
             ^ name20 "EOP" ^ le16 0 ^ le16 0 ^ le16 1 ^ le32 0 ^ le32 0 ^ le32 0 in
  let pbag = le16 0 ^ le16 0 ^ le16 1 ^ le16 0 in
  let pmod = String.make 10 '\000' in
  let pgen = le16 41 ^ le16 0 ^ le16 0 ^ le16 0 in
  let inst = name20 "SineInst" ^ le16 0 ^ name20 "EOI" ^ le16 1 in
  let ibag = le16 0 ^ le16 0 ^ le16 3 ^ le16 0 in
  let igen = le16 54 ^ le16 1 ^ le16 38 ^ le16 ((-3986) land 0xFFFF) ^ le16 53 ^ le16 0 ^ le16 0 ^ le16 0 in
  let shdr = name20 "Sine" ^ le32 0 ^ le32 frames ^ le32 100 ^ le32 4100 ^ le32 44100 ^ "\069\000" ^ le16 0 ^ le16 1
             ^ name20 "EOS" ^ String.make 26 '\000' in
  let body = "sfbk" ^ list "INFO" [ chunk "ifil" (le16 2 ^ le16 1); chunk "INAM" "Test\000\000" ]
             ^ list "sdta" [ chunk "smpl" smpl ]
             ^ list "pdta" [ chunk "phdr" phdr; chunk "pbag" pbag; chunk "pmod" pmod; chunk "pgen" pgen; chunk "inst" inst;
                             chunk "ibag" ibag; chunk "imod" pmod; chunk "igen" igen; chunk "shdr" shdr ] in
  "RIFF" ^ le32 (String.length body) ^ body

let () =
  let font = Sf2.load_string (sf2_test_font ()) in
  check (Printf.sprintf "sf2: the presets read (%s)" (String.concat ", " (List.map (fun (b, p, n) -> Printf.sprintf "%d:%d %s" b p n) (Sf2.preset_list font))))
    (Sf2.preset_list font = [ (0, 0, "Sine") ]);
  let s = Sf2.synth font ~rate:48000 in
  Sf2.note_on s 0 81 127;
  let n = 48000 in
  let out = Array.make (2 * n) 0. in
  Sf2.render s out 0 n;
  let zc = ref 0 in
  for f = 2400 to n - 1 do if (out.(2 * (f - 1)) < 0.) <> (out.(2 * f) < 0.) then incr zc done;
  let hz = float !zc /. 2. /. (float (n - 2400) /. 48000.) in
  let pk a from upto = let m = ref 0. in for f = from to upto - 1 do m := Float.max !m (Float.abs a.(2 * f)) done; !m in
  check (Printf.sprintf "sf2: key 81 at %.1f Hz (882), held by its loop (%.3f at 1 s)" hz (pk out 40000 48000))
    (Float.abs (hz -. 882.) < 9. && pk out 40000 48000 > 0.05);
  Sf2.note_off s 0 81;
  let tail = Array.make (2 * 14400) 0. in
  Sf2.render s tail 0 14400;
  check (Printf.sprintf "sf2: let go, silent after its release (%.5f)" (pk tail 9600 14400)) (pk tail 9600 14400 < 1e-3);
  check "sf2: not a SoundFont, refused" (match Sf2.load_string "RIFF\000\000\000\000WAVE" with exception Sf2.Bad _ -> true | _ -> false)

(* MIDI: a file written and read back; a MIDI track through the mixer
   (the font made above): its note heard while it lasts, not after; a
   render begun inside the note hears it at once *)
let () =
  let notes = [ { Smf.ch = 0; key = 60; vel = 100; start = 0; len = 480 }; { ch = 0; key = 64; vel = 90; start = 480; len = 960 };
                { ch = 0; key = 64; vel = 80; start = 1440; len = 240 } ] in
  let m = { Smf.tempo = 97.; parts = [ { Smf.name = "Lead"; channel = 0; program = 5; notes } ]; tempos = []; meters = [] } in
  let back = Smf.read_string (Smf.to_string m) in
  check (Printf.sprintf "smf: written and read back (%d notes, tempo %.1f)" (List.length (List.concat_map (fun p -> p.Smf.notes) back.Smf.parts)) back.Smf.tempo)
    (Float.abs (back.Smf.tempo -. 97.) < 0.01
     && (match back.Smf.parts with [ p ] -> p.Smf.notes = notes && p.Smf.program = 5 && p.Smf.name = "Lead" | _ -> false));
  (* tempo and meter changes through a file and back into a map (mynos-dchy.63):
     120 4/4, from bar 3 90 BPM 3/4, bar 5 alone 2/4 *)
  (let open Edit in
   let pm = set_tchange (set_tchange (set_tchange (empty 48000) 2 90. (3, 4)) 4 90. (2, 4)) 5 90. (3, 4) in
   let tempos, meters = midi_of_tmap pm in
   let back = Smf.read_string (Smf.to_string { Smf.tempo = pm.tempo; parts = []; tempos; meters }) in
   let t0, m0, map = tmap_of_midi ~tempo:back.Smf.tempo back.Smf.tempos back.Smf.meters in
   check (Printf.sprintf "smf: the tempo map through a file (%d tempos, %d meters; %d changes back)"
            (List.length back.Smf.tempos) (List.length back.Smf.meters) (List.length map))
     (t0 = 120. && m0 = (4, 4) && List.map (fun c -> (c.tbar, c.tmeter)) map = [ (2, (3, 4)); (4, (2, 4)); (5, (3, 4)) ]
      && List.for_all (fun c -> Float.abs (c.bpm -. 90.) < 0.01) map));
  let font = Sf2.load_string (sf2_test_font ()) in
  Mix.add_font "test.sf2" font;
  let open Edit in
  let p = { (empty 48000) with tempo = 120. } in
  let p, t = add_midi_track p { font = "test.sf2"; bank = 0; program = 0 } in
  let p, _ = add_mclip p t ~at:0 ~len:96000 [ { key = 81; vel = 127; tick = 0; dur = 960 } ] in   (* (a quarter: 0.5 s) *)
  let read _ _ k = (Array.make (2 * k) 0., 2) in
  let st = Mix.state 48000 in
  let out = Array.make (2 * 48128) 0. in                  (* (188 blocks of 256) *)
  let k = ref 0 in
  while !k < 48000 do let b = Array.make (2 * 256) 0. in Mix.render ~st p read !k 256 b; Array.blit b 0 out (2 * !k) (2 * 256); k := !k + 256 done;
  let pk a from upto = let m = ref 0. in for f = from to upto - 1 do m := Float.max !m (Float.abs a.(2 * f)) done; !m in
  check (Printf.sprintf "midi: its note heard (%.3f), silent after it and its release (%.5f)" (pk out 1000 20000) (pk out 36000 48000))
    (pk out 1000 20000 > 0.05 && pk out 36000 48000 < 1e-3);
  let st2 = Mix.state 48000 in
  let b = Array.make (2 * 2048) 0. in
  Mix.render ~st:st2 p read 12000 2048 b;
  check (Printf.sprintf "midi: begun inside the note, heard at once (%.3f)" (pk b 0 2048)) (pk b 0 2048 > 0.05)

(* a looped clip through the mixer: its note heard on every beat, silent between *)
let () =
  let open Edit in
  let p = { (empty 48000) with tempo = 120. } in
  let p, t = add_midi_track p { font = "test.sf2"; bank = 0; program = 0 } in
  let p, c = add_mclip p t ~at:0 ~len:96000 [ { key = 81; vel = 127; tick = 0; dur = 240 } ] in   (* (a sixteenth: 6000 frames) *)
  let p = update_mclip p c (fun c -> { c with loop = 960 }) in
  let read _ _ k = (Array.make (2 * k) 0., 2) in
  let st = Mix.state 48000 in
  let out = Array.make (2 * 96000) 0. in
  let k = ref 0 in
  while !k < 96000 do let b = Array.make (2 * 256) 0. in Mix.render ~st p read !k 256 b; Array.blit b 0 out (2 * !k) (2 * 256); k := !k + 256 done;
  let pk from upto = let m = ref 0. in for f = from to upto - 1 do m := Float.max !m (Float.abs out.(2 * f)) done; !m in
  let on = List.map (fun b -> pk (b * 24000 + 500) (b * 24000 + 5000)) [ 0; 1; 2; 3 ] and off = List.map (fun b -> pk (b * 24000 + 14000) (b * 24000 + 23500)) [ 0; 1; 2 ] in
  check (Printf.sprintf "midi loop: heard on each beat (%s), silent between (%s)" (String.concat " " (List.map (Printf.sprintf "%.2f") on)) (String.concat " " (List.map (Printf.sprintf "%.4f") off)))
    (List.for_all (fun x -> x > 0.05) on && List.for_all (fun x -> x < 1e-3) off)

(* alignment: a copy of noise 37 frames late, inverted, with noise of its
   own: found 37 frames late (moved by -37), inverted, clearly *)
let () =
  Random.init 5;
  let n = 48000 in
  let x = Array.init n (fun _ -> Random.float 2. -. 1.) in
  let y = Array.init n (fun t -> (if t >= 37 then -. x.(t - 37) else 0.) +. 0.3 *. (Random.float 2. -. 1.)) in
  let lag, flip, conf = Align.delay_between x y 9600 in
  check (Printf.sprintf "align: lag %d (-37), inverted %b, confidence %.1f" lag flip conf) (lag = -37 && flip && conf > 6.);
  (* music's thin top: noise low-passed steeply (its cut ends then louder
     up there than it; they would draw the peak to 0 untapered) *)
  let lp = Array.make n 0. in
  let s1 = ref 0. and s2 = ref 0. and s3 = ref 0. in
  Array.iteri (fun i v -> s1 := 0.99 *. !s1 +. 0.01 *. v; s2 := 0.99 *. !s2 +. 0.01 *. !s1; s3 := 0.99 *. !s3 +. 0.01 *. !s2; lp.(i) <- !s3 +. 0.2) x;
  let yl = Array.init n (fun t -> if t >= 1200 then -0.25 *. lp.(t - 1200) else 0.) in
  let lag3, flip3, conf3 = Align.delay_between lp yl 9600 in
  check (Printf.sprintf "align: low-passed with an offset, lag %d (-1200), inverted %b, confidence %.1f" lag3 flip3 conf3) (lag3 = -1200 && flip3 && conf3 > 6.);
  let lag2, flip2, _ = Align.delay_between x (Array.map (fun v -> 0.5 *. v) x) 9600 in
  check (Printf.sprintf "align: the same, at half level: lag %d, inverted %b" lag2 flip2) (lag2 = 0 && not flip2)

(* the mix in parallel (mynos-dchy.32): tracks and buses on several domains
   give the very samples of one: six tracks with effects, sends before and
   after their faders, an FX return, a bus sending to a later bus, rendered
   in playing's blocks and with automation's *)
let () =
  let open Edit in
  let p = ref (empty 48000) in
  let tids = List.init 6 (fun i ->
      let q, t = add_track !p in
      let q, _ = add_clip q t ~source:(i + 1) ~src_start:(i * 1000) ~len:120000 ~at:(i * 3000) in
      p := set_pan (set_volume q t (0.5 +. 0.1 *. float i)) t (0.3 *. float (i - 3) /. 3.); t) in
  let kinds = [| Fx.Eq; Fx.Compressor; Fx.Delay; Fx.Chorus; Fx.Exciter; Fx.Multiband |] in
  List.iteri (fun i t -> let q, _ = add_effect !p (Some t) kinds.(i) in p := q;
               if i mod 2 = 0 then (let q, _ = add_effect !p (Some t) Fx.Limiter in p := q)) tids;
  let q, ret = add_bus ~name:"Reverb" !p in
  let q, _ = add_effect q (Some ret) Fx.Reverb in
  let q, dly = add_bus ~name:"Delay" q in
  let q, _ = add_effect q (Some dly) Fx.Delay in
  let q, sum = add_bus ~name:"Sum" q in
  let q, _ = add_effect q (Some sum) Fx.Compressor in
  p := q;
  List.iteri (fun i t -> p := set_send ~pre:(i mod 2 = 1) !p t ret (0.2 +. 0.1 *. float i);
               if i < 3 then p := set_send !p t dly 0.3) tids;
  p := set_send !p ret sum 0.5; p := set_send !p dly sum 0.7;
  let p = !p in
  let read src start k = (Array.init (2 * k) (fun i -> let f = start + i / 2 in
      sin (float (f * src) *. 0.0013 +. float (i land 1)) *. 0.6 +. 0.2 *. sin (float f *. 0.00007 *. float src)), 2) in
  let render block total =
    let st = Mix.state 48000 in
    let out = Array.make (2 * total) 0. and b = Array.make (2 * block) 0. in
    let k = ref 0 in
    while !k < total do
      let n = min block (total - !k) in
      Mix.render ~st p read !k n b; Array.blit b 0 out (2 * !k) (2 * n); k := !k + n
    done;
    Mix.close st; out in
  let total = 96000 in
  Atomic.set Pool.on false;
  let serial = render 2048 total and serial_small = render 64 total in
  Atomic.set Pool.on true;
  let par = render 2048 total and par_small = render 64 total in
  let same a b = let ok = ref true in Array.iteri (fun i v -> if Int64.bits_of_float v <> Int64.bits_of_float b.(i) then ok := false) a; !ok in
  let loud = Array.fold_left (fun m v -> Float.max m (Float.abs v)) 0. serial in
  let ok = same serial par && same serial_small par_small && loud > 0.1 in
  if not ok then incr failures;
  Printf.printf "%s parallel mix (%d domains): the very samples of one, blocks of 2048 and of 64 (peak %.2f)\n"
    (if ok then "ok  " else "FAIL") Pool.size loud

(* mono tracks kept mono (mynos-dchy.73): the same samples as every chain
   in stereo, while mono tracks run on one channel as far as they stay
   mono: every effect, before and after one that makes it stereo; a
   stereo clip coming later turns its track stereo, the inserts that ran
   on one channel given their right half (no click) *)
let () =
  let open Edit in
  let p = ref (empty 48000) in
  let track kinds clips =
    let q, t = add_track !p in
    let q = List.fold_left (fun q (src, at, len) -> fst (add_clip q t ~source:src ~src_start:0 ~len ~at)) q clips in
    p := q;
    let eids = List.map (fun k -> let q, e = add_effect !p (Some t) k in p := q; e) kinds in
    (* (an EQ that does something: band 2 a peak, +6 dB at 2 kHz) *)
    List.iter2 (fun k e -> if k = Fx.Eq then
                   p := set_param (set_param (set_param (set_param !p e 4 2.) e 5 2000.) e 6 6.) e 7 1.) kinds eids;
    t in
  let whole = [ (1, 0, 96000) ] in
  let a = track [ Fx.Eq; Fx.Compressor; Fx.Delay; Fx.Gate; Fx.DeEsser; Fx.Multiband ] whole in
  let b = track [ Fx.Dehum; Fx.Maximizer; Fx.Exciter; Fx.Imager; Fx.Width; Fx.Limiter ] [ (2, 0, 96000) ] in
  let c = track [ Fx.Eq; Fx.Reverb; Fx.Compressor; Fx.Eq ] [ (3, 0, 96000) ] in
  let d = track [ Fx.Denoise; Fx.Cabinet ""; Fx.Eq; Fx.Chorus; Fx.Limiter ] [ (4, 0, 96000) ] in
  let e = track [ Fx.Eq; Fx.Delay; Fx.Limiter ] [ (5, 0, 40000); (100, 40000, 56000) ] in
  let f = track [ Fx.Eq; Fx.Delay; Fx.Eq ] [ (6, 0, 96000) ] in
  (match find_track !p f with
   | Some t -> (match t.fx with _ :: dl :: _ -> p := set_param !p dl.eid 4 1. | _ -> ()) | None -> ());
  let p = !p in
  (* (sources under 100 mono, 100 stereo) *)
  let read src start k =
    if src >= 100 then (Array.init (2 * k) (fun i -> let f = start + i / 2 in 0.5 *. sin (float f *. 0.003 +. float (i land 1))), 2)
    else (Array.init k (fun i -> let f = start + i in
        0.6 *. sin (float (f * src) *. 0.0013) +. 0.2 *. sin (float f *. 0.00007 *. float src)), 1) in
  let render mono =
    Mix.mono_chains := mono;
    let st = Mix.state 48000 and total = 96000 and block = 2048 in
    let out = Array.make (2 * total) 0. and buf = Array.make (2 * block) 0. in
    let k = ref 0 in
    while !k < total do
      let n = min block (total - !k) in
      Mix.render ~st p read !k n buf; Array.blit buf 0 out (2 * !k) (2 * n); k := !k + n
    done;
    let from t = (Hashtbl.find st.Mix.bufs t).Mix.stereo_from in
    let r = (out, List.map from [ a; b; c; d; e; f ]) in
    Mix.close st; Mix.mono_chains := true; r in
  let stereo, _ = render false and mono, froms = render true in
  let diff = ref 0. in
  Array.iteri (fun i v -> diff := Float.max !diff (Float.abs (v -. stereo.(i)))) mono;
  let loud = Array.fold_left (fun m v -> Float.max m (Float.abs v)) 0. stereo in
  check (Printf.sprintf "mono tracks: the samples of stereo chains (%.1e off, peak %.2f)" !diff loud) (!diff < 1e-6 && loud > 0.1);
  let show = String.concat " " (List.map (fun x -> if x = max_int then "-" else string_of_int x) froms) in
  check ("mono tracks: stereo from (mono through, from the reverb, the chorus, the stereo clip, ping-pong): " ^ show)
    (froms = [ max_int; max_int; 2; 4; 0; 2 ]);
  if !failures = 0 then Printf.printf "ok   mono tracks: the samples of stereo chains (%.1e), stereo from %s\n" !diff show

(* a track's input kept with the project (mynos-dchy.75): In 2, In 1+2,
   and In 1 as before (no line) *)
let () =
  let open Edit in
  let p, a = add_track (empty 48000) in
  let p, b = add_track p in
  let p, c = add_track p in
  let p = set_input (set_input p a 2) b 3 in
  let q, _, _ = Project.of_string (Project.to_string p []) in
  let inp t = match find_track q t with Some t -> t.input | None -> 0 in
  check (Printf.sprintf "inputs kept: %d %d %d" (inp a) (inp b) (inp c)) (inp a = 2 && inp b = 3 && inp c = 1)

(* a silent track's effects skipped once their tails are over
   (mynos-dchy.74): the same sound as run all the time, a clip, a long
   silence, a clip again, through chains with long tails; blocks skipped *)
let () =
  let open Edit in
  let p = ref (empty 48000) in
  let chains = [ [ Fx.Eq; Fx.Compressor; Fx.Reverb ]; [ Fx.Delay; Fx.Chorus; Fx.Limiter ];
                 [ Fx.Gate; Fx.Convolution ""; Fx.Maximizer ]; [ Fx.Multiband; Fx.Flanger; Fx.DeEsser; Fx.Denoise ] ] in
  List.iteri (fun i kinds ->
      let q, t = add_track !p in
      let q, _ = add_clip q t ~source:(i + 1) ~src_start:0 ~len:24000 ~at:0 in
      let q, _ = add_clip q t ~source:(i + 1) ~src_start:24000 ~len:24000 ~at:(48000 * 14) in
      p := q;
      List.iter (fun k -> let q, e = add_effect !p (Some t) k in
                  p := (if k = Fx.Delay then set_param (set_param q e 1 0.7) e 0 300. else q)) kinds) chains;
  let p = !p in
  let read src start k = (Array.init (2 * k) (fun i -> let f = start + i / 2 in
      0.5 *. sin (float (f * (src + 2)) *. 0.002 +. float (i land 1))), 2) in
  let render skip =
    Mix.skip_silent := skip;
    let st = Mix.state 48000 and total = 48000 * 16 and block = 2048 in
    let out = Array.make (2 * total) 0. and buf = Array.make (2 * block) 0. in
    let k = ref 0 in
    while !k < total do
      let n = min block (total - !k) in
      Mix.render ~st p read !k n buf; Array.blit buf 0 out (2 * !k) (2 * n); k := !k + n
    done;
    Mix.close st; Mix.skip_silent := true; out in
  let full = render false in
  let before = Atomic.get Mix.skipped in
  let skipping = render true in
  let skipped = Atomic.get Mix.skipped - before in
  let diff = ref 0. and loud = ref 0. in
  Array.iteri (fun i v -> diff := Float.max !diff (Float.abs (v -. full.(i))); loud := Float.max !loud (Float.abs full.(i))) skipping;
  let late = ref 0. in
  for i = 2 * 48000 * 14 to 2 * 48000 * 15 - 1 do late := Float.max !late (Float.abs full.(i)) done;
  let what = Printf.sprintf "silent tracks: the sound as run all the time (%.1e off, peak %.2f, the second clip %.2f), %d of %d blocks skipped"
      !diff !loud !late skipped (4 * (48000 * 16 / 2048 + 1)) in
  let ok = !diff < 1e-5 && !loud > 0.1 && !late > 0.1 && skipped > 100 in
  check what ok;
  if ok then Printf.printf "ok   %s\n" what

(* ping-pong (mynos-dchy.73): a mono click's first repeat on the left
   alone, the next on the right alone *)
let () =
  let n = 2000 in
  let a = Array.make (2 * n) 0. in
  a.(0) <- 1.; a.(1) <- 1.;
  let v = Fx.defaults Fx.Delay in
  v.(0) <- 10.; v.(1) <- 0.5; v.(2) <- 20000.; v.(3) <- 1.; v.(4) <- 1.;
  Fx.process 48000 Fx.Delay v (Fx.make 48000 Fx.Delay) a n;
  let peak ch lo hi = let m = ref 0. in for f = lo to hi do m := Float.max !m (Float.abs a.(2 * f + ch)) done; !m in
  let l1 = peak 0 470 600 and r1 = peak 1 470 600 and l2 = peak 0 950 1080 and r2 = peak 1 950 1080 in
  check (Printf.sprintf "ping-pong: first repeat L %.2f R %.3f, second L %.3f R %.2f" l1 r1 l2 r2)
    (l1 > 0.3 && r1 < 0.01 && r2 > 0.1 && l2 < 0.01)

(* vocal riding: phrases at -10 and -22 dBFS against music at -20 brought to
   3 dB over it (within 12); a steady vocal against music that rises
   followed; gaps not ridden; the moves as few points *)
let () =
  let win = 0.05 in
  let pw d = 10. ** (d /. 10.) in
  let n = 400 in                                   (* 20 s *)
  let vocal = Array.init n (fun i -> if i mod 80 >= 70 then 0. else if (i / 80) mod 2 = 0 then pw (-10.) else pw (-22.)) in
  let music = Array.make n (pw (-20.)) in
  let r = Ride.plan ~win ~vocal ~music ~offset:3. ~follow:true ~range:12. ~tau:0.1 () in
  let at i = r.Ride.gains.(i) in
  (check (Printf.sprintf "ride: loud phrase %+.1f dB (-7), quiet %+.1f (+5), %d windows sung (350)" (at 35) (at 115) r.sung)
    (Float.abs (at 35 +. 7.) < 0.3 && Float.abs (at 115 -. 5.) < 0.3 && r.sung >= 330 && r.sung <= 360));
  let r6 = Ride.plan ~win ~vocal ~music ~offset:3. ~follow:true ~range:6. ~tau:0.1 () in
  check (Printf.sprintf "ride: within 6 dB, loud %+.1f, quiet %+.1f" r6.Ride.gains.(35) r6.Ride.gains.(115))
    (Float.abs (r6.Ride.gains.(35) +. 6.) < 0.3 && Float.abs (r6.Ride.gains.(115) -. 5.) < 0.3);
  let even = Ride.plan ~win ~vocal ~music ~follow:false ~range:12. ~tau:0.1 () in
  check (Printf.sprintf "ride: made even, loud %+.1f, quiet %+.1f, %.1f apart (0)" even.Ride.gains.(35) even.Ride.gains.(115)
           ((-10. +. even.Ride.gains.(35)) -. (-22. +. even.Ride.gains.(115))))
    (Float.abs ((-10. +. even.Ride.gains.(35)) -. (-22. +. even.Ride.gains.(115))) < 0.5);
  let steady = Array.make n (pw (-15.)) in
  let rising = Array.init n (fun i -> if i < n / 2 then pw (-30.) else pw (-20.)) in
  let f = Ride.plan ~win ~vocal:steady ~music:rising ~offset:5. ~follow:true ~range:12. ~tau:0.1 () in
  check (Printf.sprintf "ride: music rising 10 dB followed, %+.1f then %+.1f (-10, 0)" f.Ride.gains.(100) f.Ride.gains.(300))
    (Float.abs (f.Ride.gains.(100) +. 10.) < 0.3 && Float.abs f.Ride.gains.(300) < 0.3);
  (* as it sits: the median distance (music quiet 60% of the time: 15 dB over it) *)
  let rising6 = Array.init n (fun i -> if i < 240 then pw (-30.) else pw (-20.)) in
  let auto = Ride.plan ~win ~vocal:steady ~music:rising6 ~follow:true ~range:12. ~tau:0.1 () in
  check (Printf.sprintf "ride: the offset as it sits, %.1f dB (15)" auto.Ride.offset) (Float.abs (auto.Ride.offset -. 15.) < 0.3);
  (* a gap of silence between a quiet and a loud phrase: on a line, not pushed up *)
  let gap = Array.init n (fun i -> if i < 150 then pw (-22.) else if i < 250 then 0. else pw (-10.)) in
  let gr = Ride.plan ~win ~vocal:gap ~music ~offset:3. ~follow:true ~range:12. ~tau:0.1 () in
  check (Printf.sprintf "ride: across a gap %+.1f, between %+.1f and %+.1f" gr.Ride.gains.(200) gr.Ride.gains.(100) gr.Ride.gains.(300))
    (gr.Ride.gains.(200) < gr.Ride.gains.(100) && gr.Ride.gains.(200) > gr.Ride.gains.(300));
  let pts = Ride.points (Array.init 100 (fun i -> float i *. 0.1)) in
  let pts2 = Ride.points r.Ride.gains in
  check (Printf.sprintf "ride: a ramp as %d points (2); the phrases as %d (of 400)" (List.length pts) (List.length pts2))
    (List.length pts = 2 && List.length pts2 < 80 &&
     List.for_all (fun i -> let rec v = function
         | (a, x) :: ((b, y) :: _ as rest) -> if i >= a && i <= b then x +. (y -. x) *. float (i - a) /. float (max 1 (b - a)) else v rest
         | _ -> nan in Float.abs (v pts2 -. r.Ride.gains.(i)) <= 0.31) (List.init 400 Fun.id))

(* the tracks' spectra as heard: a full-scale 1 kHz tone, about 0 dBFS in its
   band, far less a few octaves off *)
let () =
  let open Edit in
  let p, t = add_track (empty 48000) in
  let p, _ = add_clip p t ~source:1 ~src_start:0 ~len:96000 ~at:0 in
  let read _ start k = (Array.init (2 * k) (fun i -> sin (2. *. Float.pi *. 1000. *. float (start + i / 2) /. 48000.)), 2) in
  let st = Mix.state ~live:true 48000 in
  let b = Array.make 512 0. in
  for k = 0 to 80 do Mix.render ~st p read (k * 256) 256 b done;
  match Mix.take_spectrum t with
  | None -> check "spectra: a track's kept" false
  | Some bands ->
    let k1 = int_of_float (Float.round (6. *. Float.log2 (1000. /. 25.))) in
    let k100 = int_of_float (Float.round (6. *. Float.log2 (100. /. 25.))) in
    check (Printf.sprintf "spectra: 1 kHz at %.1f dBFS in its band, %.1f at 100 Hz" bands.(k1) bands.(k100))
      (Float.abs bands.(k1) < 3. && bands.(k100) < -50.)

(* the convolution: against the sum itself, responses of several lengths
   (within the head, at its end, into each FFT level, past them) *)
let () =
  Random.init 11;
  let worst = ref 0. in
  List.iter (fun len ->
      let hl = Array.init len (fun _ -> Random.float 2. -. 1.) and hr = Array.init len (fun _ -> Random.float 2. -. 1.) in
      let n = 9000 in
      let x = Array.init n (fun _ -> Random.float 2. -. 1.) in
      let c = Conv.create hl hr in
      for t = 0 to n - 1 do
        Conv.run c x.(t);
        let el = ref 0. and er = ref 0. in
        for k = 0 to min t (len - 1) do el := !el +. x.(t - k) *. hl.(k); er := !er +. x.(t - k) *. hr.(k) done;
        worst := Float.max !worst (Float.max (Float.abs (c.Conv.out_l -. !el)) (Float.abs (c.Conv.out_r -. !er)))
      done)
    [ 1; 100; 128; 129; 300; 2048; 2049; 5000 ];
  (* by blocks of many sizes, the same *)
  let hl = Array.init 5000 (fun _ -> Random.float 2. -. 1.) and hr = Array.init 5000 (fun _ -> Random.float 2. -. 1.) in
  let x = Array.init 9000 (fun _ -> Random.float 2. -. 1.) in
  let c1 = Conv.create hl hr and c2 = Conv.create hl hr in
  let t = ref 0 and sz = ref 1 in
  while !t < 9000 do
    let n = min !sz (9000 - !t) in
    let ol = Array.make n 0. and orr = Array.make n 0. in
    Conv.process c2 (Array.sub x !t n) ol orr n;
    for f = 0 to n - 1 do
      Conv.run c1 x.(!t + f);
      worst := Float.max !worst (Float.max (Float.abs (c1.Conv.out_l -. ol.(f))) (Float.abs (c1.Conv.out_r -. orr.(f))))
    done;
    t := !t + n; sz := (!sz * 7 + 3) mod 3001 + 1
  done;
  Printf.printf "%s convolution: the sum itself within %.2e (lengths 1 to 5000, 9000 frames; by blocks too)\n" (if !worst < 1e-9 then "ok  " else "FAIL") !worst;
  if !worst >= 1e-9 then exit 1

(* the analyser: a full-scale sine on a bin reads 0 dB there, far below elsewhere *)
let () =
  let n = 4096 in
  let x = Array.init n (fun i -> sin (2. *. Float.pi *. 100. *. float i /. float n)) in
  let d = Spectrum.db x in
  Printf.printf "%s spectrum: a full-scale sine %.2f dB on its bin, %.1f dB 20 bins off\n"
    (if Float.abs d.(100) < 0.05 && d.(120) < -100. then "ok  " else "FAIL") d.(100) d.(120);
  if not (Float.abs d.(100) < 0.05 && d.(120) < -100.) then exit 1

(* the convolution reverb: dry alone at mix 0; at mix 1 about as loud as
   its input; a cathedral's tail longer than a room's; a response from a
   file used, and when it cannot be read, a space made instead *)
let () =
  let k = Fx.Convolution "" in
  let v = Fx.defaults k in
  let x = sine ~amp:0.5 440. 4800 in
  let dry = Array.copy x in
  let v0 = Array.copy v in v0.(7) <- 0.;
  check "convolution: mix 0, the dry sound" (run k v0 x = dry);
  Random.init 5;
  (* (the same on both sides: a stereo input is heard summed to mono) *)
  let noise = let m = Array.init 96000 (fun _ -> Random.float 1. -. 0.5) in Array.init (2 * 96000) (fun i -> m.(i / 2)) in
  let rms a from = let s = ref 0. and c = ref 0 in Array.iteri (fun i y -> if i >= 2 * from then (s := !s +. y *. y; incr c)) a; sqrt (!s /. float !c) in
  let v1 = Array.copy v in v1.(7) <- 1.; v1.(4) <- 20.; v1.(5) <- 20000.;
  let wet = run k v1 (Array.copy noise) in
  let d = db (rms wet 48000 /. rms noise 48000) in
  Printf.printf "%s convolution: noise through the hall at mix 1, %+.1f dB\n" (if d > -3. && d < 3. then "ok  " else "FAIL") d;
  check "convolution: about as loud as its input" (d > -3. && d < 3.);
  let tail space =
    let v2 = Array.copy v1 in v2.(0) <- float space; v2.(3) <- 0.;
    let imp = Array.make (2 * 96000) 0. in imp.(0) <- 1.; imp.(1) <- 1.;
    let out = run k v2 imp in
    let e from upto = let s = ref 0. in for i = 2 * from to 2 * upto - 1 do s := !s +. out.(i) *. out.(i) done; !s in
    e 48000 96000 /. e 0 48000 in
  let room = tail 1 and cath = tail 4 in
  check (Printf.sprintf "convolution: a cathedral's second second (%.3f) more than a room's (%.6f)" cath room) (cath > 0.02 && room < 0.001);
  let asked = ref "" in
  Fx.ir_file := (fun f _ -> asked := f; Some ([| 1.; 0.5 |], [| 1.; 0.5 |]));
  let kf = Fx.Convolution "/home/user/ir.wav" in
  let vf = Array.copy v1 in vf.(3) <- 0.; vf.(6) <- 1.;
  let imp = Array.make 64 0. in imp.(0) <- 1.; imp.(1) <- 1.;
  let out = run kf vf imp in
  check (Printf.sprintf "convolution: a file's response (%s; %.3f %.3f)" !asked out.(0) out.(2))
    (!asked = "/home/user/ir.wav" && Float.abs (out.(2) /. out.(0) -. 0.5) < 0.15);
  let failed = ref "" in
  Fx.ir_file := (fun _ _ -> None);
  Fx.ir_failed := (fun f -> failed := f);
  ignore (run kf vf (Array.make 64 0.));
  check "convolution: a file not read, said, a space made" (!failed = "/home/user/ir.wav")

let () =
  (* EQ: a peak of +6 dB at 1 kHz *)
  let v = Fx.defaults Fx.Eq in
  for b = 0 to Fx.eq_bands - 1 do v.(4 * b) <- 0. done;
  v.(0) <- 2.; v.(1) <- 1000.; v.(2) <- 6.; v.(3) <- 1.;
  let q = Fx.bq () in
  Fx.design q (float rate) 2. 1000. 6. 1.;
  check (Printf.sprintf "eq: +6 dB at 1 kHz (%.2f)" (Fx.response q (float rate) 1000.)) (Float.abs (Fx.response q (float rate) 1000. -. 6.) < 0.05);
  check (Printf.sprintf "eq: flat at 100 Hz (%.2f)" (Fx.response q (float rate) 100.)) (Float.abs (Fx.response q (float rate) 100.) < 0.3);
  let out = run Fx.Eq v (sine ~amp:0.25 1000. 24000) in
  check (Printf.sprintf "eq: a 1 kHz sine 6 dB louder (%.2f)" (db (peak out 12000) -. db 0.25)) (Float.abs (db (peak out 12000) -. db 0.25 -. 6.) < 0.1);
  (* a high pass at 200 Hz: 50 Hz far down *)
  Fx.design q (float rate) 4. 200. 0. 0.707;
  check (Printf.sprintf "eq: a high pass, 50 Hz down (%.1f)" (Fx.response q (float rate) 50.)) (Fx.response q (float rate) 50. < -20.);
  (* compressor: threshold -20, 4:1, no knee: -8 dBFS in, -17 out *)
  let v = Fx.defaults Fx.Compressor in
  v.(0) <- -20.; v.(1) <- 4.; v.(2) <- 0.; v.(3) <- 1.; v.(4) <- 50.; v.(5) <- 0.; v.(6) <- 0.;
  let out = run Fx.Compressor v (sine ~amp:(Fx.db_to (-8.)) 1000. 48000) in
  let got = db (peak out 36000) in
  check (Printf.sprintf "compressor: -8 dB in, -17 out (%.2f)" got) (Float.abs (got +. 17.) < 0.5);
  let quiet = run Fx.Compressor v (sine ~amp:(Fx.db_to (-30.)) 1000. 48000) in
  check "compressor: below the threshold, untouched" (Float.abs (db (peak quiet 36000) +. 30.) < 0.05);
  (* limiter: +6 dB of peaks over a -1 dB ceiling, never passed *)
  let v = Fx.defaults Fx.Limiter in
  v.(0) <- -1.; v.(1) <- 0.;
  let loud = Array.init (2 * 48000) (fun i -> let f = i / 2 in (if f mod 4800 < 10 then 2.0 else 0.3) *. sin (float f *. 0.05)) in
  let out = run Fx.Limiter v loud in
  check (Printf.sprintf "limiter: never over its ceiling (%.4f dB)" (db (peak out 0))) (peak out 0 <= Fx.db_to (-1.) +. 1e-12);
  check "limiter: the quiet parts' level kept" (peak (Array.sub out 48000 4000) 0 > 0.25);
  (* reverb: an impulse, a tail that fades *)
  let v = Fx.defaults Fx.Reverb in
  v.(3) <- 1.;
  let imp = Array.make (2 * rate * 3) 0. in
  imp.(0) <- 1.; imp.(1) <- 1.;
  let out = run Fx.Reverb v imp in
  let energy a b = let e = ref 0. in for i = 2 * a to 2 * b - 1 do e := !e +. out.(i) *. out.(i) done; !e in
  let e1 = energy (rate / 10) (rate / 2) and e2 = energy (2 * rate) (rate * 3) in
  check (Printf.sprintf "reverb: a tail (%.2e), fading (%.2e)" e1 e2) (e1 > 1e-4 && e2 < e1 /. 10.);
  (* delay: an echo at its time *)
  let v = Fx.defaults Fx.Delay in
  v.(0) <- 100.; v.(1) <- 0.; v.(2) <- 20000.; v.(3) <- 0.5;
  let imp = Array.make (2 * rate) 0. in
  imp.(0) <- 1.; imp.(1) <- 1.;
  let out = run Fx.Delay v imp in
  check (Printf.sprintf "delay: the echo 100 ms later (%.3f)" out.(2 * 4800)) (Float.abs (out.(2 * 4800) -. 0.5) < 0.01 && Float.abs out.(2 * 4700) < 1e-9);
  (* width 0: mono *)
  let v = [| 0. |] in
  let st = Array.init 2000 (fun i -> if i mod 2 = 0 then sin (float i) else cos (float i)) in
  let out = run Fx.Width v st in
  check "width 0: the sides equal" (let ok = ref true in for f = 0 to 999 do if Float.abs (out.(2 * f) -. out.(2 * f + 1)) > 1e-12 then ok := false done; !ok);
  (* every effect twice from a fresh state: the same samples (a render is what was heard) *)
  List.iter (fun k ->
      let v = Fx.defaults k in
      let input () = Array.init (2 * 20000) (fun i -> 0.4 *. sin (float i *. 0.013) +. 0.2 *. sin (float i *. 0.0041)) in
      let a = run k v (input ()) and b = run k v (input ()) in
      check ("deterministic: " ^ Fx.name k) (a = b))
    Fx.kinds;
  if !failures = 0 then print_endline "euterpe fx: all checks passed"
  else (Printf.printf "euterpe fx: %d failed\n" !failures; exit 1)
