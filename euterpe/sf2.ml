(* Euterpe's SoundFont player (mynos-dchy.24; written so that the system's
   synthesizer, mynos-e35k.10, can use it too): an SF2 file's presets
   played from MIDI events into stereo floats.

   - The file (RIFF "sfbk"): its 16-bit samples (smpl), presets (phdr,
     pbag, pgen), instruments (inst, ibag, igen), sample headers (shdr).
     A preset zone's generators add to its instrument zone's (the ranges
     and the instrument, sample excepted); global zones give the others
     their defaults.
   - A voice a zone the note falls in (key and velocity ranges): its
     sample read by cubic interpolation, looped as its sample modes say
     (continuously, or until released), pitched by its root key, scale
     tuning, coarse and fine tuning and the pitch wheel; the volume
     envelope (delay, attack, hold, decay, sustain, release: attack linear
     in amplitude, the others linear in dB); a modulation envelope and the
     vibrato LFO on pitch and the low-pass filter (initialFilterFc, Q);
     pan equal-power; exclusive classes (an open hi-hat cut by a closed
     one).
   - The defaults of SoundFont 2.01's modulators, fixed: velocity on the
     attenuation (concave, 96 dB), on the filter cut-off; channel volume
     (7) and expression (11) on the attenuation; pan (10); the pitch wheel
     (2 semitones, RPN 0 not yet); the mod wheel (1) on the vibrato. A
     file's own modulators are not read yet.
   - 16 channels; channel 10 (9 here) drums (bank 128); bank select (0,
     32), program change. 64 voices: a new one beyond takes the quietest
     released, else the oldest. *)

exception Bad of string

type sample = { s_start : int; s_end : int; s_loop_start : int; s_loop_end : int; s_rate : int; s_key : int; s_corr : int }

(* a zone: its generators (by number), its ranges *)
type zone = { gens : (int, int) Hashtbl.t; key_lo : int; key_hi : int; vel_lo : int; vel_hi : int }
type instrument = { i_name : string; i_zones : zone list; i_global : zone option }
type preset = { p_name : string; p_program : int; p_bank : int; p_zones : zone list; p_global : zone option }

type font = {
  data : (int, Bigarray.int16_signed_elt, Bigarray.c_layout) Bigarray.Array1.t;
  samples : sample array;
  instruments : instrument array;
  presets : preset array;
  font_name : string;
}

(* ---- reading ---- *)
let u16 s o = Char.code s.[o] lor (Char.code s.[o + 1] lsl 8)
let s16 s o = let v = u16 s o in if v >= 32768 then v - 65536 else v
let u32 s o = u16 s o lor (u16 s (o + 2) lsl 16)
let name20 s o = let n = String.sub s o 20 in match String.index_opt n '\000' with Some i -> String.sub n 0 i | None -> n

(* the chunks of a list's body: (id, offset, size) *)
let chunks s o len =
  let rec go o acc = if o + 8 > len then List.rev acc
    else let id = String.sub s o 4 and size = u32 s (o + 4) in
      go (o + 8 + size + (size land 1)) ((id, o + 8, size) :: acc) in
  go o []

(* a SoundFont from [read off len] (its bytes there, fewer at its end) and
   its size: the lists' headers walked, the presets' list (small) read
   whole, the samples read a piece at a time into their array (a 32-bit
   OCaml's largest string is 16 MB; FluidR3's samples are 141 MB) *)
let load_with ~(read : int -> int -> string) ~size =
  let h = read 0 12 in
  if String.length h < 12 || String.sub h 0 4 <> "RIFF" || String.sub h 8 4 <> "sfbk" then raise (Bad "not a SoundFont (sfbk)");
  let rec walk o lim acc =
    if o + 8 > lim then List.rev acc
    else
      let c = read o 8 in
      if String.length c < 8 then List.rev acc
      else let id = String.sub c 0 4 and size = u32 c 4 in
        walk (o + 8 + size + (size land 1)) lim ((id, o + 8, size) :: acc) in
  let top = walk 12 (min size (8 + u32 h 4)) [] in
  let list kind = List.find_map (fun (id, o, size) ->
      if id = "LIST" && read o 4 = kind then Some (o + 4, size - 4) else None) top in
  let body kind = Option.map (fun (o, n) -> let b = read o n in if String.length b < n then raise (Bad "a SoundFont cut short") else b) (list kind) in
  let name = match body "INFO" with
    | Some info -> (match List.find_opt (fun (id, _, _) -> id = "INAM") (chunks info 0 (String.length info)) with
        | Some (_, o, size) -> (let n = String.sub info o size in match String.index_opt n '\000' with Some i -> String.sub n 0 i | None -> n)
        | None -> "")
    | None -> "" in
  let so, ssize = match list "sdta" with
    | None -> raise (Bad "no samples (sdta)")
    | Some (o, n) -> (match List.find_opt (fun (i, _, _) -> i = "smpl") (walk o (o + n) []) with
        | Some (_, so, ssize) -> (so, ssize)
        | None -> raise (Bad "no smpl")) in
  let s = match body "pdta" with Some b -> b | None -> raise (Bad "no presets (pdta)") in
  let pdta = chunks s 0 (String.length s) in
  let chunk l id = match List.find_opt (fun (i, _, _) -> i = id) l with Some (_, o, size) -> (o, size) | None -> raise (Bad ("no " ^ id)) in
  let n = ssize / 2 in
  let data = Bigarray.Array1.create Bigarray.int16_signed Bigarray.c_layout n in
  let piece = 1 lsl 19 in
  let rec samples i =
    if i < n then begin
      let k = min piece (n - i) in
      let b = read (so + 2 * i) (2 * k) in
      if String.length b < 2 * k then raise (Bad "a SoundFont cut short");
      for j = 0 to k - 1 do Bigarray.Array1.unsafe_set data (i + j) (s16 b (2 * j)) done;
      samples (i + k)
    end in
  samples 0;
  let recs id size = let o, n = chunk pdta id in Array.init (n / size) (fun k -> o + k * size) in
  let gens id = Array.map (fun o -> (u16 s o, s16 s (o + 2), Char.code s.[o + 2], Char.code s.[o + 3])) (recs id 4) in
  let bags id = Array.map (fun o -> u16 s o) (recs id 4) in        (* each bag's first generator *)
  let shdr = recs "shdr" 46 in
  let samples = Array.map (fun o ->
      { s_start = u32 s (o + 20); s_end = u32 s (o + 24); s_loop_start = u32 s (o + 28); s_loop_end = u32 s (o + 32);
        s_rate = u32 s (o + 36); s_key = Char.code s.[o + 40]; s_corr = (let c = Char.code s.[o + 41] in if c >= 128 then c - 256 else c) }) shdr in
  (* the zones of bags [b0, b1): generators, ranges; a global one first if it lacks its terminal generator *)
  let zones gen bag b0 b1 terminal =
    let zs = List.init (max 0 (b1 - b0)) (fun k ->
        let b = b0 + k in
        let g0 = bag.(b) and g1 = if b + 1 < Array.length bag then bag.(b + 1) else Array.length gen in
        let h = Hashtbl.create 8 in
        let klo = ref 0 and khi = ref 127 and vlo = ref 0 and vhi = ref 127 in
        for g = g0 to min (Array.length gen) g1 - 1 do
          let op, amount, lo, hi = gen.(g) in
          if op = 43 then (klo := lo; khi := hi)
          else if op = 44 then (vlo := lo; vhi := hi)
          else Hashtbl.replace h op amount
        done;
        { gens = h; key_lo = !klo; key_hi = !khi; vel_lo = !vlo; vel_hi = !vhi }) in
    match zs with
    | z :: rest when not (Hashtbl.mem z.gens terminal) -> (Some z, rest)
    | l -> (None, List.filter (fun z -> Hashtbl.mem z.gens terminal) l) in
  let igen = gens "igen" and ibag = bags "ibag" in
  let inst = recs "inst" 22 in
  let instruments = Array.init (max 0 (Array.length inst - 1)) (fun k ->
      let o = inst.(k) in
      let g, z = zones igen ibag (u16 s (o + 20)) (u16 s (inst.(k + 1) + 20)) 53 in
      { i_name = name20 s o; i_zones = z; i_global = g }) in
  let pgen = gens "pgen" and pbag = bags "pbag" in
  let phdr = recs "phdr" 38 in
  let presets = Array.init (max 0 (Array.length phdr - 1)) (fun k ->
      let o = phdr.(k) in
      let g, z = zones pgen pbag (u16 s (o + 24)) (u16 s (phdr.(k + 1) + 24)) 41 in
      { p_name = name20 s o; p_program = u16 s (o + 20); p_bank = u16 s (o + 22); p_zones = z; p_global = g }) in
  { data; samples; instruments; presets; font_name = name }

let load path =
  match In_channel.open_bin path with
  | exception Sys_error e -> Error e
  | ic ->
    Fun.protect ~finally:(fun () -> In_channel.close ic) (fun () ->
        let size = Int64.to_int (Int64.min (In_channel.length ic) (Int64.of_int max_int)) in
        let read o n =
          In_channel.seek ic (Int64.of_int o);
          let b = Bytes.create (max 0 (min n (size - o))) in
          let rec go got = if got >= Bytes.length b then got else match In_channel.input ic b got (Bytes.length b - got) with 0 -> got | k -> go (got + k) in
          Bytes.sub_string b 0 (go 0) in
        try Ok (load_with ~read ~size) with Bad e -> Error e | Invalid_argument _ -> Error "a SoundFont cut short")


let load_string s =
  let len = String.length s in
  load_with ~read:(fun o n -> if o >= len then "" else String.sub s o (min n (len - o))) ~size:len

let preset_list f = Array.to_list (Array.map (fun p -> (p.p_bank, p.p_program, p.p_name)) f.presets)

(* ---- generators: an instrument zone's, a preset zone's added ---- *)
let default op = match op with
  | 8 -> 13500 | 21 | 23 | 25 | 26 | 27 | 28 | 30 | 33 | 34 | 35 | 36 | 38 -> -12000
  | 56 -> 100 | 46 | 47 | 58 -> -1 | _ -> 0

let value iz ig pz pg op =
  let inst = match Hashtbl.find_opt iz.gens op with
    | Some v -> v
    | None -> (match ig with Some g -> (match Hashtbl.find_opt g.gens op with Some v -> v | None -> default op) | None -> default op) in
  (* (a preset adds to it: the sample's own addresses and modes not) *)
  if op = 0 || op = 1 || op = 2 || op = 3 || op = 4 || op = 12 || op = 45 || op = 50 || op = 54 || op = 57 || op = 58 || op = 46 || op = 47 then inst
  else
    let add = match Hashtbl.find_opt pz.gens op with
      | Some v -> v
      | None -> (match pg with Some g -> (match Hashtbl.find_opt g.gens op with Some v -> v | None -> 0) | None -> 0) in
    inst + add

let timecents tc = if tc <= -12000 then 0. else 2. ** (float tc /. 1200.)

(* ---- voices ---- *)
type stage = Delay | Attack | Hold | Decay | Sustain | Release | Off

type voice = {
  mutable active : bool;
  mutable chan : int; mutable key : int; mutable vel : int;
  mutable released : bool;               (* the key let go (or the sustain pedal kept it) *)
  mutable sustained : bool;              (* let go while the pedal was down *)
  mutable sm : sample;
  mutable pos : float;
  mutable loop_mode : int;
  mutable start : int; mutable stop : int; mutable lstart : int; mutable lend : int;
  mutable pitch_cents : float;           (* its pitch, all but the wheel, the envelope and the LFO *)
  mutable rate_ratio : float;            (* the sample's rate to ours *)
  mutable atten_db : float;              (* its attenuation (generator and velocity), dB *)
  mutable pan : float;                   (* -0.5 .. 0.5 *)
  mutable excl : int;
  (* the volume envelope: its times (s), sustain level (dB down) *)
  mutable env_stage : stage; mutable env_t : float; mutable env_db : float; mutable env_amp : float;
  mutable v_delay : float; mutable v_attack : float; mutable v_hold : float; mutable v_decay : float;
  mutable v_sustain_db : float; mutable v_release : float;
  (* the modulation envelope (0 .. 1) and where it goes *)
  mutable m_stage : stage; mutable m_t : float; mutable m_val : float;
  mutable m_delay : float; mutable m_attack : float; mutable m_hold : float; mutable m_decay : float;
  mutable m_sustain : float; mutable m_release : float;
  mutable m_to_pitch : float; mutable m_to_fc : float;
  (* the vibrato LFO *)
  mutable lfo_delay : float; mutable lfo_freq : float; mutable lfo_phase : float; mutable lfo_to_pitch : float;
  (* the filter: its cut-off (cents) and Q (dB); a biquad's memory *)
  mutable fc : float; mutable q_db : float;
  mutable b0 : float; mutable b1 : float; mutable b2 : float; mutable a1 : float; mutable a2 : float;
  mutable x1 : float; mutable x2 : float; mutable y1 : float; mutable y2 : float;
  mutable fc_last : float;
  mutable age : int;
}

let dummy_sample = { s_start = 0; s_end = 0; s_loop_start = 0; s_loop_end = 0; s_rate = 44100; s_key = 60; s_corr = 0 }
let new_voice () =
  { active = false; chan = 0; key = 0; vel = 0; released = false; sustained = false; sm = dummy_sample; pos = 0.; loop_mode = 0;
    start = 0; stop = 0; lstart = 0; lend = 0; pitch_cents = 0.; rate_ratio = 1.; atten_db = 0.; pan = 0.; excl = 0;
    env_stage = Off; env_t = 0.; env_db = 0.; env_amp = 0.; v_delay = 0.; v_attack = 0.; v_hold = 0.; v_decay = 0.;
    v_sustain_db = 0.; v_release = 0.; m_stage = Off; m_t = 0.; m_val = 0.; m_delay = 0.; m_attack = 0.; m_hold = 0.;
    m_decay = 0.; m_sustain = 0.; m_release = 0.; m_to_pitch = 0.; m_to_fc = 0.; lfo_delay = 0.; lfo_freq = 5.;
    lfo_phase = 0.; lfo_to_pitch = 0.; fc = 13500.; q_db = 0.; b0 = 1.; b1 = 0.; b2 = 0.; a1 = 0.; a2 = 0.;
    x1 = 0.; x2 = 0.; y1 = 0.; y2 = 0.; fc_last = -1.; age = 0 }

type channel = {
  mutable bank : int; mutable program : int;
  mutable preset : preset option;
  mutable volume : int; mutable expression : int; mutable ch_pan : int;   (* controllers 7, 11, 10 *)
  mutable modwheel : int; mutable sustain : bool;
  mutable bend : float;                                                  (* semitones *)
}

type synth = {
  font : font;
  rate : int;
  voices : voice array;
  chans : channel array;
  mutable clock : int;
}

let find_preset font bank program =
  let pick b = Array.find_opt (fun p -> p.p_bank = b && p.p_program = program) font.presets in
  match pick bank with
  | Some p -> Some p
  | None -> (match pick (if bank = 128 then 128 else 0) with
      | Some p -> Some p
      | None -> if bank = 128 then Array.find_opt (fun p -> p.p_bank = 128) font.presets else pick 0)

let synth ?(polyphony = 64) font ~rate =
  let chans = Array.init 16 (fun c ->
      let bank = if c = 9 then 128 else 0 in
      { bank; program = 0; preset = find_preset font bank 0; volume = 100; expression = 127; ch_pan = 64;
        modwheel = 0; sustain = false; bend = 0. }) in
  { font; rate; voices = Array.init polyphony (fun _ -> new_voice ()); chans; clock = 0 }

let program s ch p =
  let c = s.chans.(ch land 15) in
  c.program <- p land 127; c.preset <- find_preset s.font c.bank c.program

(* a free voice: an idle one, else the quietest released, else the oldest *)
let free_voice s =
  match Array.find_opt (fun v -> not v.active) s.voices with
  | Some v -> v
  | None ->
    let best = ref s.voices.(0) in
    Array.iter (fun v ->
        let b = !best in
        if (v.released && not b.released) || (v.released = b.released && (if v.released then v.env_amp < b.env_amp else v.age < b.age)) then best := v)
      s.voices;
    !best

let note_off s ch key =
  Array.iter (fun v ->
      if v.active && v.chan = ch && v.key = key && not v.released then
        if s.chans.(ch).sustain then v.sustained <- true
        else (v.released <- true; v.env_stage <- Release; v.env_t <- 0.; v.m_stage <- Release; v.m_t <- 0.))
    s.voices

let note_on s ch key vel =
  let ch = ch land 15 in
  if vel = 0 then note_off s ch key
  else match s.chans.(ch).preset with
    | None -> ()
    | Some p ->
      let inside z = key >= z.key_lo && key <= z.key_hi && vel >= z.vel_lo && vel <= z.vel_hi in
      List.iter (fun pz ->
          if inside pz then
            match Hashtbl.find_opt pz.gens 41 with
            | Some i when i >= 0 && i < Array.length s.font.instruments ->
              let ins = s.font.instruments.(i) in
              List.iter (fun iz ->
                  if inside iz then
                    match Hashtbl.find_opt iz.gens 53 with
                    | Some si when si >= 0 && si < Array.length s.font.samples ->
                      let g op = value iz ins.i_global pz p.p_global op in
                      let sm = s.font.samples.(si) in
                      (* an exclusive class: the others of it stopped at once *)
                      let excl = g 57 in
                      if excl > 0 then Array.iter (fun v -> if v.active && v.chan = ch && v.excl = excl then
                                                      (v.released <- true; v.env_stage <- Release; v.env_t <- 0.; v.v_release <- 0.005)) s.voices;
                      let v = free_voice s in
                      s.clock <- s.clock + 1;
                      v.active <- true; v.chan <- ch; v.key <- key; v.vel <- vel; v.released <- false; v.sustained <- false;
                      v.sm <- sm; v.age <- s.clock;
                      v.start <- sm.s_start + g 0 + 32768 * g 4;
                      v.stop <- sm.s_end + g 1 + 32768 * g 12;
                      v.lstart <- sm.s_loop_start + g 2 + 32768 * g 45;
                      v.lend <- sm.s_loop_end + g 3 + 32768 * g 50;
                      v.pos <- float v.start;
                      v.loop_mode <- g 54 land 3;
                      v.excl <- excl;
                      let root = let o = g 58 in if o >= 0 then o else sm.s_key in
                      let k = let o = g 46 in if o >= 0 then o else key in
                      v.pitch_cents <- float (g 56) *. float (k - root) +. float (100 * g 51 + g 52) +. float sm.s_corr;
                      v.rate_ratio <- float sm.s_rate /. float s.rate;
                      let vel' = let o = g 47 in if o >= 0 then o else vel in
                      (* velocity, concave: 96 dB at its lowest *)
                      let vel_db = if vel' >= 127 then 0. else
                          let x = float (127 - vel') /. 127. in 40. *. log10 (1. /. Float.max 1e-5 (1. -. x)) |> Float.min 96. in
                      v.atten_db <- float (g 48) /. 10. *. 0.4 +. vel_db;      (* (centibels, as most players: 0.4 of them) *)
                      v.pan <- Float.max (-0.5) (Float.min 0.5 (float (g 17) /. 1000.));
                      v.v_delay <- timecents (g 33); v.v_attack <- timecents (g 34); v.v_hold <- timecents (g 35);
                      v.v_decay <- timecents (g 36); v.v_release <- Float.max 0.005 (timecents (g 38));
                      v.v_sustain_db <- Float.max 0. (Float.min 144. (float (g 37) /. 10.));
                      v.env_stage <- Delay; v.env_t <- 0.; v.env_amp <- 0.; v.env_db <- 0.;
                      v.m_delay <- timecents (g 25); v.m_attack <- timecents (g 26); v.m_hold <- timecents (g 27);
                      v.m_decay <- timecents (g 28); v.m_release <- timecents (g 30);
                      v.m_sustain <- 1. -. Float.max 0. (Float.min 1. (float (g 29) /. 1000.));
                      v.m_stage <- Delay; v.m_t <- 0.; v.m_val <- 0.;
                      v.m_to_pitch <- float (g 7); v.m_to_fc <- float (g 11);
                      v.lfo_delay <- timecents (g 23); v.lfo_freq <- 8.176 *. (2. ** (float (g 24) /. 1200.)); v.lfo_phase <- 0.;
                      v.lfo_to_pitch <- float (g 6);
                      (* velocity on the cut-off: up to 2400 cents down when soft *)
                      v.fc <- float (g 8) -. 2400. *. float (127 - vel) /. 127. *. (if g 8 < 13500 then 1. else 0.);
                      v.q_db <- float (g 9) /. 10.;
                      v.x1 <- 0.; v.x2 <- 0.; v.y1 <- 0.; v.y2 <- 0.; v.fc_last <- -1.
                    | _ -> ()) ins.i_zones
            | _ -> ()) p.p_zones

let control s ch cc value =
  let c = s.chans.(ch land 15) in
  match cc with
  | 0 -> c.bank <- (if ch land 15 = 9 then 128 else value)
  | 1 -> c.modwheel <- value
  | 7 -> c.volume <- value
  | 10 -> c.ch_pan <- value
  | 11 -> c.expression <- value
  | 64 ->
    let on = value >= 64 in
    c.sustain <- on;
    if not on then Array.iter (fun v -> if v.active && v.chan = ch land 15 && v.sustained then
                                  (v.sustained <- false; v.released <- true; v.env_stage <- Release; v.env_t <- 0.; v.m_stage <- Release; v.m_t <- 0.)) s.voices
  | 120 | 123 -> Array.iter (fun v -> if v.active && v.chan = ch land 15 then
                                (if cc = 120 then v.active <- false else (v.released <- true; v.env_stage <- Release; v.env_t <- 0.))) s.voices
  | 121 -> c.volume <- 100; c.expression <- 127; c.ch_pan <- 64; c.modwheel <- 0; c.sustain <- false; c.bend <- 0.
  | _ -> ()

(* the wheel: -8192 .. 8191, 2 semitones each way *)
let pitch_bend s ch v = s.chans.(ch land 15).bend <- 2. *. float v /. 8192.

let all_off s = Array.iter (fun v -> v.active <- false) s.voices

(* ---- rendering ---- *)
let db_amp db = 10. ** (-. db /. 20.)

(* one voice's envelopes a frame on (dt seconds); its amplitude *)
let step_env v dt =
  (match v.env_stage with
   | Delay -> v.env_t <- v.env_t +. dt; v.env_amp <- 0.; if v.env_t >= v.v_delay then (v.env_stage <- Attack; v.env_t <- 0.)
   | Attack ->
     v.env_t <- v.env_t +. dt;
     v.env_amp <- (if v.v_attack <= 0. then 1. else Float.min 1. (v.env_t /. v.v_attack));
     v.env_db <- 0.;
     if v.env_t >= v.v_attack then (v.env_stage <- Hold; v.env_t <- 0.)
   | Hold -> v.env_t <- v.env_t +. dt; v.env_amp <- 1.; if v.env_t >= v.v_hold then (v.env_stage <- Decay; v.env_t <- 0.)
   | Decay ->
     (* down 96 dB in the decay's time, stopping at the sustain *)
     v.env_db <- v.env_db +. (if v.v_decay <= 0. then 1e9 else 96. *. dt /. v.v_decay);
     if v.env_db >= v.v_sustain_db then (v.env_db <- v.v_sustain_db; v.env_stage <- Sustain);
     v.env_amp <- db_amp v.env_db
   | Sustain -> v.env_amp <- db_amp v.env_db
   | Release ->
     (* from where it is (its level as released: silent, it stops), down 96 dB in the release's time *)
     if v.env_t = 0. then begin
       if v.env_amp <= 1e-5 then (v.env_stage <- Off; v.active <- false)
       else v.env_db <- -20. *. log10 v.env_amp
     end;
     v.env_t <- v.env_t +. dt;
     v.env_db <- v.env_db +. 96. *. dt /. v.v_release;
     v.env_amp <- db_amp v.env_db;
     if v.env_db >= 96. then (v.env_stage <- Off; v.active <- false)
   | Off -> v.active <- false);
  (match v.m_stage with
   | Delay -> v.m_t <- v.m_t +. dt; if v.m_t >= v.m_delay then (v.m_stage <- Attack; v.m_t <- 0.)
   | Attack -> v.m_t <- v.m_t +. dt; v.m_val <- (if v.m_attack <= 0. then 1. else Float.min 1. (v.m_t /. v.m_attack));
     if v.m_val >= 1. then (v.m_stage <- Hold; v.m_t <- 0.)
   | Hold -> v.m_t <- v.m_t +. dt; if v.m_t >= v.m_hold then (v.m_stage <- Decay; v.m_t <- 0.)
   | Decay -> v.m_val <- v.m_val -. (if v.m_decay <= 0. then 1. else dt /. v.m_decay);
     if v.m_val <= v.m_sustain then (v.m_val <- v.m_sustain; v.m_stage <- Sustain)
   | Sustain -> ()
   | Release -> v.m_val <- v.m_val -. (if v.m_release <= 0. then 1. else dt /. v.m_release); if v.m_val <= 0. then (v.m_val <- 0.; v.m_stage <- Off)
   | Off -> ())

(* the low-pass at [fc] cents, [q] dB of resonance *)
let design_filter v rate fc =
  let hz = Float.min (0.45 *. float rate) (8.176 *. (2. ** (fc /. 1200.))) in
  let w = 2. *. Float.pi *. hz /. float rate in
  let q = Float.max 0.5 (10. ** (v.q_db /. 20.)) *. 0.7071 in
  let cw = cos w and alpha = sin w /. (2. *. q) in
  let a0 = 1. +. alpha in
  v.b0 <- (1. -. cw) /. 2. /. a0; v.b1 <- (1. -. cw) /. a0; v.b2 <- (1. -. cw) /. 2. /. a0;
  v.a1 <- -2. *. cw /. a0; v.a2 <- (1. -. alpha) /. a0;
  v.fc_last <- fc

(* [n] frames added into [out] (stereo, interleaved, from frame [at]) *)
let render s (out : float array) at n =
  let dt = 1. /. float s.rate in
  let sub = 32 in                                     (* (envelopes and pitch every 32 frames) *)
  Array.iter (fun v ->
      if v.active then begin
        let c = s.chans.(v.chan) in
        let ch_db = (let x = float (c.volume * c.expression) /. (127. *. 127.) in if x <= 0. then 144. else -40. *. log10 x) in
        let f = ref 0 in
        while !f < n && v.active do
          let k = min sub (n - !f) in
          step_env v (dt *. float k);
          let lfo = if v.lfo_delay > 0. then (v.lfo_delay <- v.lfo_delay -. dt *. float k; 0.)
            else begin
              v.lfo_phase <- v.lfo_phase +. v.lfo_freq *. dt *. float k;
              let ph = v.lfo_phase -. Float.floor v.lfo_phase in
              if ph < 0.25 then 4. *. ph else if ph < 0.75 then 2. -. 4. *. ph else 4. *. ph -. 4.
            end in
          let vib = v.lfo_to_pitch +. 50. *. float c.modwheel /. 127. in
          let cents = v.pitch_cents +. 100. *. c.bend +. v.m_to_pitch *. v.m_val +. vib *. lfo in
          let inc = v.rate_ratio *. (2. ** (cents /. 1200.)) in
          let amp = v.env_amp *. db_amp (v.atten_db +. ch_db) in
          let pan = Float.max (-0.5) (Float.min 0.5 (v.pan +. float (c.ch_pan - 64) /. 128.)) in
          let gl = amp *. cos ((pan +. 0.5) *. Float.pi /. 2.) and gr = amp *. sin ((pan +. 0.5) *. Float.pi /. 2.) in
          let fc = v.fc +. v.m_to_fc *. v.m_val in
          let filt = fc < 13490. in
          if filt && Float.abs (fc -. v.fc_last) > 1. then design_filter v s.rate fc;
          let looping = (v.loop_mode = 1 || (v.loop_mode = 3 && not v.released)) && v.lend > v.lstart + 1 in
          let d = s.font.data in
          let len = Bigarray.Array1.dim d in
          let get i = if i < 0 || i >= len then 0. else float (Bigarray.Array1.unsafe_get d i) /. 32768. in
          for j = 0 to k - 1 do
            if v.active then begin
              let p = v.pos in
              let i = int_of_float p in
              let t = p -. float i in
              (* cubic (Catmull-Rom) between i and i+1 *)
              let wrap q = if looping && q >= v.lend then q - (v.lend - v.lstart) else q in
              let x0 = get (if i > v.start then i - 1 else i) and x1 = get i and x2 = get (wrap (i + 1)) and x3 = get (wrap (i + 2)) in
              let y = x1 +. 0.5 *. t *. (x2 -. x0 +. t *. (2. *. x0 -. 5. *. x1 +. 4. *. x2 -. x3 +. t *. (3. *. (x1 -. x2) +. x3 -. x0))) in
              let y = if filt then begin
                  let o = v.b0 *. y +. v.b1 *. v.x1 +. v.b2 *. v.x2 -. v.a1 *. v.y1 -. v.a2 *. v.y2 in
                  v.x2 <- v.x1; v.x1 <- y; v.y2 <- v.y1; v.y1 <- o; o end else y in
              let o = 2 * (at + !f + j) in
              out.(o) <- out.(o) +. y *. gl;
              out.(o + 1) <- out.(o + 1) +. y *. gr;
              let np = p +. inc in
              v.pos <- (if looping && np >= float v.lend then np -. float (v.lend - v.lstart) else np);
              if not looping && v.pos >= float v.stop then v.active <- false
            end
          done;
          f := !f + k
        done
      end) s.voices
