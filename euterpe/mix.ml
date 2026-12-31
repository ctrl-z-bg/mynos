(* Euterpe's mix (doc/decisions/daw.md): a block of the timeline into
   stereo floats, as it plays and as it renders (the same code: a render
   is what was heard). No input or output here: the sources are read
   through [read]. *)

open Edit

(* [read source start n]: [n] frames of a source from [start],
   interleaved floats, and its channels (frames past its end: zeros) *)
type reader = int -> int -> int -> float array * int

(* the source a clip plays from: its own, or the one made of it stretched
   or transposed (Euterpe sets it; -1: not made yet, silence) *)
let clip_source : (clip -> int) ref = ref (fun c -> c.source)

(* balance, as for stereo material: the centre unity, the side panned
   away from lowered to nothing at the end, the other kept (no boost) *)
let pan_gains pan = (Float.min 1. (1. -. pan), Float.min 1. (1. +. pan))

(* a clip's gain at its frame [k] (from its start): its own gain through
   its fades, linear *)
let clip_gain c k =
  let g = c.gain in
  let g = if c.fade_in > 0 && k < c.fade_in then g *. float k /. float c.fade_in else g in
  let from_end = c.len - k in
  if c.fade_out > 0 && from_end <= c.fade_out then g *. float (from_end - 1) /. float c.fade_out else g

(* ---- crossfades where clips overlap on a track (mynos-dchy.13), equal
   power: the earlier fading out as the later fades in, over the overlap;
   a clip within another: 10 ms each way at its ends, the outer one silent
   between ---- *)

(* each crossfade as (from, to, clip fading out, clip fading in) *)
let crossfades rate (clips : clip list) =
  let short = max 1 (rate / 100) in
  let sorted = List.sort (fun a b -> compare (a.at, a.cid) (b.at, b.cid)) clips in
  let rec pairs acc = function
    | [] -> acc
    | a :: rest ->
      let acc = List.fold_left (fun acc b ->
          if b.at >= clip_end a then acc
          else if clip_end a <= clip_end b then (b.at, clip_end a, a.cid, b.cid) :: acc
          else begin
            let l = min short (b.len / 2) in
            (clip_end b - l, clip_end b, b.cid, a.cid) :: (b.at, b.at + l, a.cid, b.cid) :: acc
          end) acc rest in
      pairs acc rest in
  pairs [] sorted

(* ---- clickless edges: an edge with no fade of its own and no overlap
   would start or stop the sound at once (a click): two clips butted
   together crossfade over 10 ms centred on the joint (equal power), each
   read 5 ms past its edge (silence past its file's ends); a free edge
   fades over 3 ms. A split that left the file continuous (the same
   source, the frames in a row) is left alone. ---- *)

let clickless = ref true
type edges = { pre : int; post : int; fin : int; fout : int }
let no_edges = { pre = 0; post = 0; fin = 0; fout = 0 }

(* each clip's: frames read before its start and after its end (a join's
   crossfade), its own short fades *)
let edges rate (clips : clip list) =
  let tbl = Hashtbl.create 8 in
  if !clickless then begin
    let half = max 1 (rate / 200) and free = max 1 (rate * 3 / 1000) in
    let get c = Option.value (Hashtbl.find_opt tbl c.cid) ~default:no_edges in
    let inside c x = List.exists (fun d -> d.cid <> c.cid && d.at < x && x < clip_end d) clips in
    List.iter (fun c ->
        (* its start *)
        if c.fade_in = 0 && not (inside c c.at) then begin
          match List.find_opt (fun d -> d.cid <> c.cid && clip_end d = c.at && d.at < c.at) clips with
          | Some d when d.source = c.source && d.src_start + d.len = c.src_start && d.stretch = c.stretch && d.pitch = c.pitch && d.chan = c.chan -> ()
          | Some d when d.fade_out = 0 ->
            let h = min half (min c.src_start (min (c.len / 2) (d.len / 2))) in
            if h >= 8 then begin
              Hashtbl.replace tbl c.cid { (get c) with pre = h };
              Hashtbl.replace tbl d.cid { (get d) with post = h }
            end else begin                         (* (no frames before it: both fade, a dip) *)
              let h = min free (min (c.len / 2) (d.len / 2)) in
              Hashtbl.replace tbl c.cid { (get c) with fin = h };
              Hashtbl.replace tbl d.cid { (get d) with fout = h }
            end
          | Some _ -> ()
          | None -> Hashtbl.replace tbl c.cid { (get c) with fin = min free (c.len / 2) }
        end;
        (* its end, if no clip begins there (a join is the next one's start) *)
        if c.fade_out = 0 && not (inside c (clip_end c))
           && not (List.exists (fun d -> d.cid <> c.cid && d.at = clip_end c) clips) then
          Hashtbl.replace tbl c.cid { (get c) with fout = min free (c.len / 2) })
      clips
  end;
  fun cid -> Option.value (Hashtbl.find_opt tbl cid) ~default:no_edges

(* the edges' gain for clip [c] at its frame [k] (from its start; below 0
   or past its length within a join's crossfade) *)
let edge_gain e (c : clip) k =
  let g = if e.pre > 0 && k < e.pre then sin (0.5 *. Float.pi *. float (k + e.pre) /. float (2 * e.pre)) else 1. in
  let g = if e.post > 0 && k >= c.len - e.post then g *. cos (0.5 *. Float.pi *. float (k - (c.len - e.post)) /. float (2 * e.post)) else g in
  let g = if e.fin > 0 && k < e.fin then g *. sin (0.5 *. Float.pi *. float k /. float e.fin) else g in
  if e.fout > 0 && c.len - 1 - k < e.fout then g *. sin (0.5 *. Float.pi *. float (c.len - 1 - k) /. float e.fout) else g

(* clip [cid]'s transitions, in order: (from, to, fading in) *)
let transitions xs cid =
  List.sort compare (List.filter_map (fun (x0, x1, o, i) ->
      if o = cid then Some (x0, x1, false) else if i = cid then Some (x0, x1, true) else None) xs)

(* its crossfade gain at timeline frame [t]: before its first transition,
   heard unless that one brings it in; then as the last one begun says *)
let xfade_gain trs t =
  match trs with
  | [] -> 1.
  | (_, _, first_in) :: _ ->
    match List.fold_left (fun acc ((x0, _, _) as tr) -> if x0 <= t then Some tr else acc) None trs with
    | None -> if first_in then 0. else 1.
    | Some (x0, x1, inn) ->
      if t >= x1 then (if inn then 1. else 0.)
      else
        let x = 0.5 *. Float.pi *. float (t - x0) /. float (max 1 (x1 - x0)) in
        if inn then sin x else cos x

let audible p =
  let solo = List.exists (fun t -> t.solo) p.tracks in
  List.filter (fun t -> not t.mute && (not solo || t.solo)) p.tracks

(* the tracks' levels, for the mixer's meters: each track's loudest
   sample (L, R) since its reader last took it *)
let levels : (int, float * float) Hashtbl.t = Hashtbl.create 16
let levels_lock = Mutex.create ()

(* the effects' gain reductions (dB) since the window last took them, as played *)
let reductions : (int, float) Hashtbl.t = Hashtbl.create 8

(* the dynamics' input levels (linear: what their detectors hear), the most
   since the window last took them *)
let inputs : (int, float) Hashtbl.t = Hashtbl.create 8
let take_inputs () =
  Mutex.protect levels_lock (fun () ->
      let l = Hashtbl.fold (fun k v acc -> (k, v) :: acc) inputs [] in
      Hashtbl.reset inputs; l)

(* more an effect shows (Fx.extra): held ones the most since the window took
   them, the others the last *)
let extras : (int, Fx.extra) Hashtbl.t = Hashtbl.create 8
(* as played: each insert's output stereo (true) or mono, each track's
   clips (its number, negated less one: -1 - tid) — for the chains' marks *)
let stereo_out : (int, bool) Hashtbl.t = Hashtbl.create 16
let stereo_seen () = Mutex.protect levels_lock (fun () -> Hashtbl.copy stereo_out)
let take_extras () =
  Mutex.protect levels_lock (fun () -> let l = Hashtbl.fold (fun k v acc -> (k, v) :: acc) extras [] in Hashtbl.reset extras; l)

let take_reductions () =
  Mutex.protect levels_lock (fun () ->
      let l = Hashtbl.fold (fun k v acc -> (k, v) :: acc) reductions [] in
      Hashtbl.reset reductions; l)

let take_levels () =
  Mutex.protect levels_lock (fun () ->
      let l = Hashtbl.fold (fun k v acc -> (k, v) :: acc) levels [] in
      Hashtbl.reset levels; l)

(* the effects' states, by their number: the mixing's own (playing and a
   render each theirs), made as they are first met *)
type state = { rate : int; fx : (int, Fx.state) Hashtbl.t; live : bool;   (* live: played (an analyser may listen) *)
               delays : (int * int, delay) Hashtbl.t;     (* the paths made to wait (latency compensation) *)
               mutable lead : int;                        (* how far ahead the sources are read: the most latency *)
               synths : (int, slot) Hashtbl.t;            (* the MIDI tracks' instruments, by track *)
               bufs : (int, bufs) Hashtbl.t;              (* each track's and bus's buffers, kept between blocks *)
               lock : Mutex.t }                           (* its tables: tracks rendered in several domains (mynos-dchy.32) *)
(* a MIDI track's synthesizer: its font and preset, where it was left *)
and slot = { syn : Sf2.synth; sfont : string; mutable sbank : int; mutable sprog : int; mutable last : int }
and delay = { mutable d : int; mutable buf : float array; mutable pos : int }
(* a track's (or bus's) block: after its inserts, then made to wait; after
   its fader and pan; what it sends, a buffer a bus *)
and bufs = { mutable tb : float array; mutable ob : float array; sends : (int, float array) Hashtbl.t;
             (* a mono track's (mynos-dchy.73): its block as one channel; from
                which insert on it is stereo (for good in this mixing: max_int
                none; 0 its clips); the inserts run on one channel since
                their right half was last the left's *)
             mutable mb : float array; mutable stereo_from : int; mono_ran : (int, unit) Hashtbl.t;
             mutable quiet : int }    (* frames since its clips last gave something (mynos-dchy.74) *)

let state ?(live = false) rate = { rate; fx = Hashtbl.create 16; live; delays = Hashtbl.create 8; lead = 0; synths = Hashtbl.create 4;
                                   bufs = Hashtbl.create 16; lock = Mutex.create () }

(* (under [st.lock]) a track's buffers, [n] frames at least *)
let bufs_of st tid n =
  let b = match Hashtbl.find_opt st.bufs tid with
    | Some b -> b
    | None -> let b = { tb = [||]; ob = [||]; sends = Hashtbl.create 2; mb = [||]; stereo_from = max_int; mono_ran = Hashtbl.create 4; quiet = 0 } in
      Hashtbl.replace st.bufs tid b; b in
  if Array.length b.tb < 2 * n then (b.tb <- Array.make (2 * n) 0.; b.ob <- Array.make (2 * n) 0.; b.mb <- Array.make n 0.; Hashtbl.reset b.sends);
  b
let send_buf b bus n =
  match Hashtbl.find_opt b.sends bus with
  | Some a when Array.length a >= 2 * n -> a
  | _ -> let a = Array.make (2 * n) 0. in Hashtbl.replace b.sends bus a; a

(* ---- each track's spectrum as heard (after its fader), for the EQ's
   masking view (mynos-dchy.29): sixth-octave bands from 25 Hz, from a
   4096-frame FFT about twelve times a second, falling 3 dB a look ---- *)
let spec_n = 4096
let spec_bands = 58
let band_hz k = 25. *. (2. ** (float k /. 6.))
type tspec = { ring : float array; mutable pos : int; bands : float array }
let spectra : (int, tspec) Hashtbl.t = Hashtbl.create 8
let spectra_lock = Mutex.create ()
let spec_window = Array.init spec_n (fun i -> 0.5 *. (1. -. cos (2. *. Float.pi *. float i /. float spec_n)))
let take_spectrum tid = Mutex.protect spectra_lock (fun () -> Option.map (fun s -> Array.copy s.bands) (Hashtbl.find_opt spectra tid))
(* a track's, taken once a block (each track fed by one worker) *)
let spec_slot tid =
  Mutex.protect spectra_lock (fun () ->
      match Hashtbl.find_opt spectra tid with
      | Some s -> s
      | None -> let s = { ring = Array.make spec_n 0.; pos = 0; bands = Array.make spec_bands (-200.) } in
        Hashtbl.replace spectra tid s; s)
let spec_feed rate s (l : float) (r : float) =
  s.ring.(s.pos) <- 0.5 *. (l +. r);
  s.pos <- s.pos + 1;
  if s.pos = spec_n then begin
    s.pos <- 0;
    let re = Array.mapi (fun i x -> x *. spec_window.(i)) s.ring and im = Array.make spec_n 0. in
    Spectrum.fft re im;
    let acc = Array.make spec_bands 0. in
    for b = 1 to spec_n / 2 do
      let f = float b *. float rate /. float spec_n in
      let k = int_of_float (Float.floor (6. *. Float.log2 (f /. 25.) +. 0.5)) in
      if k >= 0 && k < spec_bands then acc.(k) <- acc.(k) +. (re.(b) *. re.(b) +. im.(b) *. im.(b))
    done;
    (* (dBFS: a full-scale sine 0 in its band) *)
    let norm = 4. /. (float spec_n *. float spec_n *. 0.25) in
    Mutex.protect spectra_lock (fun () ->
        Array.iteri (fun k a -> let d = if a <= 0. then -200. else 10. *. log10 (a *. norm) in
                      s.bands.(k) <- Float.max d (s.bands.(k) -. 3.)) acc)
  end

(* the SoundFonts loaded (Euterpe loads them, in a thread: never here) *)
let fonts : (string, Sf2.font) Hashtbl.t = Hashtbl.create 2
let fonts_lock = Mutex.create ()
let font path = Mutex.protect fonts_lock (fun () -> Hashtbl.find_opt fonts path)
let add_font path f = Mutex.protect fonts_lock (fun () -> Hashtbl.replace fonts path f)

(* a MIDI track's notes over [t, t+n) into [tb], through its synthesizer,
   each event at its frame; a jump (not the frame after the last block):
   all notes off, those sounding at [t] started again. [true]: it played *)
let render_midi st (p : Edit.project) (tr : track) (tb : float array) t n =
  match tr.instr with
  | None -> false
  | Some ins ->
    match font ins.font with
    | None -> false
    | Some f ->
      let slot = Mutex.protect st.lock (fun () -> match Hashtbl.find_opt st.synths tr.tid with
        | Some s when s.sfont = ins.font -> s
        | _ ->
          let s = { syn = Sf2.synth f ~rate:st.rate; sfont = ins.font; sbank = -1; sprog = -1; last = min_int } in
          Hashtbl.replace st.synths tr.tid s; s) in
      let ch = if ins.bank = 128 then 9 else 0 in
      if ins.bank <> slot.sbank || ins.program <> slot.sprog then begin
        if ch = 0 then Sf2.control slot.syn 0 0 ins.bank;
        Sf2.program slot.syn ch ins.program;
        slot.sbank <- ins.bank; slot.sprog <- ins.program
      end;
      let here = List.filter (fun c -> c.m_at < t + n && c.m_at + c.m_len > t - 1) tr.mclips in
      if t <> slot.last then begin
        Sf2.all_off slot.syn;
        List.iter (fun c -> List.iter (fun (s, e, key, vel) ->
            if s < t && e > t then Sf2.note_on slot.syn ch key vel) (Edit.sounding p c ~from:t ~upto:(t + 1))) here
      end;
      let ev = ref [] in
      List.iter (fun c ->
          List.iter (fun (s, e, key, vel) ->
              if s >= t && s < t + n then ev := (s, 1, key, vel) :: !ev;
              if e >= t && e < t + n then ev := (e, 0, key, 0) :: !ev) (Edit.sounding p c ~from:(t - 1) ~upto:(t + n))) here;
      let ev = List.sort compare !ev in                 (* (by frame; at one frame, offs first) *)
      let pos = ref t in
      List.iter (fun (at, on, key, vel) ->
          if at > !pos then (Sf2.render slot.syn tb (!pos - t) (at - !pos); pos := at);
          if on = 1 then Sf2.note_on slot.syn ch key vel else Sf2.note_off slot.syn ch key) ev;
      if t + n > !pos then Sf2.render slot.syn tb (!pos - t) (t + n - !pos);
      slot.last <- t + n;
      true

(* [a] (n frames, L R) made [d] frames late, in place; [key] its path's own
   line (a change of [d] starts it again, silent) *)
let delay st key d a n =
  if d > 0 then begin
    let dl = Mutex.protect st.lock (fun () -> match Hashtbl.find_opt st.delays key with
      | Some dl -> dl
      | None -> let dl = { d = 0; buf = [||]; pos = 0 } in Hashtbl.replace st.delays key dl; dl) in
    if dl.d <> d then (dl.d <- d; dl.buf <- Array.make (2 * d) 0.; dl.pos <- 0);
    let b = dl.buf in
    for f = 0 to n - 1 do
      let l = a.(2 * f) and r = a.(2 * f + 1) and p = 2 * dl.pos in
      a.(2 * f) <- b.(p); a.(2 * f + 1) <- b.(p + 1);
      b.(p) <- l; b.(p + 1) <- r;
      dl.pos <- (if dl.pos + 1 = d then 0 else dl.pos + 1)
    done
  end

(* the plugins' processes of a mixing ended (a render done, playing stopped) *)
let close st = Mutex.protect st.lock (fun () -> Hashtbl.iter (fun _ s -> Fx.close s) st.fx; Hashtbl.reset st.fx)

(* the analyser's tap: one insert's input and output (mono), as played,
   the last [tap_n] frames; the window reads them *)
let tap_eid = Atomic.make (-1)
let tap_n = 8192
let tap_pre = Array.make tap_n 0.
let tap_post = Array.make tap_n 0.
let tap_w = ref 0                          (* frames written, ever *)
let tap_lock = Mutex.create ()

let tap_into ?(ch = 2) buf w a n =
  if ch = 1 then for f = 0 to n - 1 do buf.((w + f) land (tap_n - 1)) <- a.(f) done
  else for f = 0 to n - 1 do buf.((w + f) land (tap_n - 1)) <- 0.5 *. (a.(2 * f) +. a.(2 * f + 1)) done

(* the last [k] frames of the tap's input and output, oldest first; and
   how many frames it has had *)
let tap_read k pre post =
  Mutex.protect tap_lock (fun () ->
      let w = !tap_w in
      for i = 0 to k - 1 do
        let j = (w - k + i) land (tap_n - 1) in
        pre.(i) <- tap_pre.(j); post.(i) <- tap_post.(j)
      done;
      w)

(* the inserts to start again (a plugin given a preset's state: it takes
   one only as it starts), by the playing mixing *)
let restart : (int, unit) Hashtbl.t = Hashtbl.create 4
let restart_lock = Mutex.create ()
let restart_insert eid = Mutex.protect restart_lock (fun () -> Hashtbl.replace restart eid ())

let fx_state st e =
  Mutex.protect st.lock @@ fun () ->
  if st.live && Mutex.protect restart_lock (fun () -> let r = Hashtbl.mem restart e.eid in Hashtbl.remove restart e.eid; r) then
    (match Hashtbl.find_opt st.fx e.eid with Some s -> Fx.close s; Hashtbl.remove st.fx e.eid | None -> ());
  match Hashtbl.find_opt st.fx e.eid with
  | Some s -> s
  | None -> let s = Fx.make ~eid:e.eid st.rate e.kind in Hashtbl.replace st.fx e.eid s; s

(* a chain's latency: its inserts' (those on) *)
let chain_latency st (l : insert list) =
  List.fold_left (fun acc e -> if e.bypass then acc else acc + Fx.latency st.rate e.kind e.values (fx_state st e)) 0 l

(* one insert on [a]: stereo (2n floats), or one channel ([ch] 1: n);
   what the panels show taken *)
let run_insert ?(ch = 2) st e s (a : float array) n =
  let tapped = st.live && e.eid = Atomic.get tap_eid in
  if tapped then Mutex.protect tap_lock (fun () -> tap_into ~ch tap_pre !tap_w a n);
  let curved = st.live && Fx.has_curve e.kind in
  let pin = if curved then (let m = ref 0. in for i = 0 to ch * n - 1 do m := Float.max !m (Float.abs a.(i)) done; !m) else 0. in
  if ch = 1 then Fx.process_mono st.rate e.kind e.values s a n else Fx.process st.rate e.kind e.values s a n;
  (if st.live then match Fx.extra s with
      | Some (Fx.Held x) -> Mutex.protect levels_lock (fun () ->
          let prev = match Hashtbl.find_opt extras e.eid with Some (Fx.Held p) -> p | _ -> x in
          Hashtbl.replace extras e.eid (Fx.Held (Array.mapi (fun i v -> Float.max v (if i < Array.length prev then prev.(i) else v)) x)))
      | Some now -> Mutex.protect levels_lock (fun () -> Hashtbl.replace extras e.eid now)
      | None -> ());
  if curved then begin
    let lv = match Fx.detector s with Some d -> d | None -> pin in
    Mutex.protect levels_lock (fun () ->
        Hashtbl.replace inputs e.eid (Float.max lv (Option.value (Hashtbl.find_opt inputs e.eid) ~default:0.)))
  end;
  if tapped then Mutex.protect tap_lock (fun () -> tap_into ~ch tap_post !tap_w a n; tap_w := !tap_w + n);
  if st.live then
    match Fx.reduction s with
    | Some r -> Mutex.protect levels_lock (fun () ->
        Hashtbl.replace reductions e.eid (Float.max r (Option.value (Hashtbl.find_opt reductions e.eid) ~default:0.)))
    | None -> ()

let chain st (l : insert list) (a : float array) n =
  List.iter (fun e -> if not e.bypass then run_insert st e (fx_state st e) a n) l

(* left and right the same (within rounding: a packed FFT's two halves) *)
let same_lr (a : float array) n =
  let rec go f = f >= n || (let l = a.(2 * f) and r = a.(2 * f + 1) in
                            Float.abs (l -. r) <= 1e-9 +. 1e-7 *. Float.abs l && go (f + 1)) in
  go 0
let to_mono (a : float array) (m : float array) n = for f = 0 to n - 1 do m.(f) <- a.(2 * f) done
let to_stereo (m : float array) (a : float array) n = for f = 0 to n - 1 do let x = m.(f) in a.(2 * f) <- x; a.(2 * f + 1) <- x done

(* a track's chain (mynos-dchy.73): its clips mono ([mono_src]), it runs
   on one channel as far as it stays mono: each insert treating both
   channels alike on the left alone, Width passed, the others given it
   doubled and the track mono after them while their left and right come
   out the same. Where it turns stereo it stays so, in this mixing (a
   tail kept); an insert run on one channel has its right half made its
   left's first. [tb] stereo after, as ever *)
let mono_chains = ref true          (* (false: every chain in stereo, as before: tests, benches) *)
let skip_silent = ref true          (* (false: a silent track's chain run all the same) *)
let skipped = Atomic.make 0         (* blocks of a track skipped, ever (tests, benches) *)

(* a chain's tail: its inserts' one after the other (max_int: a plugin) *)
let chain_tail st (l : insert list) =
  List.fold_left (fun acc e ->
      if e.bypass || acc = max_int then acc
      else let t = Fx.tail st.rate e.kind e.values (fx_state st e) in if t = max_int then max_int else acc + t) 0 l
let chain_track st b tid (l : insert list) (tb : float array) n ~mono_src =
  if not (mono_src && !mono_chains) then b.stereo_from <- 0;
  let mono = ref (b.stereo_from > 0) in
  let mb = b.mb in
  if !mono then to_mono tb mb n;
  let seen = ref [ (-1 - tid, not !mono) ] in
  List.iteri (fun i e ->
      if not e.bypass then begin
        let s = fx_state st e in
        if !mono && i < b.stereo_from then begin
          (match Fx.mono_way e.kind e.values with
           | Fx.Same -> ()
           | Fx.Mono -> run_insert ~ch:1 st e s mb n; Hashtbl.replace b.mono_ran e.eid ()
           | Fx.Stereo ->
             to_stereo mb tb n;
             run_insert st e s tb n;
             if same_lr tb n then to_mono tb mb n
             else (mono := false; b.stereo_from <- i + 1))
        end else begin
          if !mono then (to_stereo mb tb n; mono := false);
          if Hashtbl.mem b.mono_ran e.eid then (Fx.mirror s; Hashtbl.remove b.mono_ran e.eid);
          run_insert st e s tb n
        end;
        seen := (e.eid, not !mono) :: !seen
      end) l;
  if !mono then to_stereo mb tb n;
  if st.live then Mutex.protect levels_lock (fun () -> List.iter (fun (k, v) -> Hashtbl.replace stereo_out k v) !seen)

(* [n] frames of the timeline from [t] into [out] (2n floats, L R),
   overwritten; [master]: the master's gain. Each track summed apart,
   through its effects, then its fader and pan; its level measured (when
   [measure]); then the master's effects and gain. [st]: the effects'
   states (a fresh one: they start silent) *)
let render_plain ~master ~measure st (p : Edit.project) (read : reader) t n (out : float array) =
  Array.fill out 0 (2 * n) 0.;
  let aud = audible p in
  (* latency compensation (mynos-dchy.11): each path's latency; a bus
     waits for its slowest sender, the master for its slowest path; the
     sources read that far ahead, so that what comes out is the timeline
     at [t] *)
  let lat_of tr = if tr.fx_off then 0 else chain_latency st tr.fx in
  let lat = Hashtbl.create 8 in
  List.iter (fun tr -> if not tr.bus then Hashtbl.replace lat tr.tid (lat_of tr)) aud;
  let bus_wait = Hashtbl.create 4 in
  List.iter (fun tr -> if tr.bus then
      Hashtbl.replace bus_wait tr.tid
        (List.fold_left (fun m s -> match Hashtbl.find_opt lat s.tid with
             | Some l when List.exists (fun x -> x.to_bus = tr.tid) s.sends -> max m l
             | _ -> m) 0 aud)) aud;
  List.iter (fun tr -> if tr.bus then Hashtbl.replace lat tr.tid (Hashtbl.find bus_wait tr.tid + lat_of tr)) aud;
  let lead = Hashtbl.fold (fun _ l m -> max l m) lat 0 in
  st.lead <- lead;
  let t = t + lead in
  (* the buses' inputs, gathered from the tracks' sends *)
  let bus_in = Hashtbl.create 4 in
  List.iter (fun tr -> if tr.bus then Hashtbl.replace bus_in tr.tid (Array.make (2 * n) 0.)) p.tracks;
  (* each path's buffers and the buffers of its sends that reach a bus,
     found before the work (in it, each worker touches its own alone) *)
  let mine = Hashtbl.create 16 in
  Mutex.protect st.lock (fun () ->
      List.iter (fun tr ->
          let b = bufs_of st tr.tid n in
          let sends = List.filter_map (fun (s : send) ->
              if Hashtbl.mem bus_in s.to_bus && s.to_bus <> tr.tid then Some (s, send_buf b s.to_bus n) else None) tr.sends in
          Hashtbl.replace mine tr.tid (b, sends)) aud);
  let spec = if st.live then List.map (fun tr -> (tr.tid, spec_slot tr.tid)) aud else [] in
  (* a path's block finished, into its own buffers: its sends (before its
     fader or after, each made to wait for the bus's slowest sender), then
     what goes to the master (waiting for its slowest path), measured *)
  let finish tr =
    let b, sends = Hashtbl.find mine tr.tid in
    let tb = b.tb and ob = b.ob in
    let gl, gr = pan_gains tr.pan in
    let gl = gl *. tr.volume and gr = gr *. tr.volume in
    let my_lat = Option.value (Hashtbl.find_opt lat tr.tid) ~default:0 in
    List.iter (fun ((s : send), sb) ->
        let kl, kr = if s.pre then (s.level, s.level) else (s.level *. gl, s.level *. gr) in
        for f = 0 to n - 1 do sb.(2 * f) <- tb.(2 * f) *. kl; sb.(2 * f + 1) <- tb.(2 * f + 1) *. kr done;
        delay st (tr.tid, s.to_bus) (Option.value (Hashtbl.find_opt bus_wait s.to_bus) ~default:0 - my_lat) sb n)
      sends;
    delay st (tr.tid, -1) (lead - my_lat) tb n;
    let sp = if st.live && not tr.bus then List.assoc_opt tr.tid spec else None in
    let pl = ref 0. and pr = ref 0. in
    for f = 0 to n - 1 do
      let l = tb.(2 * f) *. gl and r = tb.(2 * f + 1) *. gr in
      if measure then begin
        if Float.abs l > !pl then pl := Float.abs l;
        if Float.abs r > !pr then pr := Float.abs r
      end;
      ob.(2 * f) <- l;
      ob.(2 * f + 1) <- r;
      match sp with Some s -> spec_feed st.rate s l r | None -> ()
    done;
    if measure then
      Mutex.protect levels_lock (fun () ->
          let l0, r0 = Option.value (Hashtbl.find_opt levels tr.tid) ~default:(0., 0.) in
          Hashtbl.replace levels tr.tid (Float.max l0 !pl, Float.max r0 !pr)) in
  (* the sums, in one order whatever ran where: the same samples *)
  let add_sends tr only =
    let _, sends = Hashtbl.find mine tr.tid in
    List.iter (fun ((s : send), sb) -> if only s.to_bus then
                  let bi = Hashtbl.find bus_in s.to_bus in
                  for f = 0 to 2 * n - 1 do bi.(f) <- bi.(f) +. sb.(f) done) sends in
  let add_out tr =
    let b, _ = Hashtbl.find mine tr.tid in
    let ob = b.ob in
    for f = 0 to 2 * n - 1 do out.(f) <- out.(f) +. ob.(f) done in
  (* the tracks, side by side: their clips, their inserts, their fader and pan, their sends *)
  let tracks = List.filter (fun tr -> not tr.bus) aud in
  let track tr () =
    let b, _ = Hashtbl.find mine tr.tid in
    let tb = b.tb in
    Array.fill tb 0 (2 * n) 0.;
    let any = List.exists (fun c -> c.at < t + n && clip_end c > t) tr.clips in
    let mono_src = ref true in
    let xs = if List.length tr.clips > 1 then crossfades st.rate tr.clips else [] in
    let ed = edges st.rate tr.clips in
    List.iter (fun c ->
        let e = ed c.cid in
        let a = max t (c.at - e.pre) and b = min (t + n) (clip_end c + e.post) in
        if a < b then begin
          let s, ch = read (!clip_source c) (c.src_start + (a - c.at)) (b - a) in
          (* (a stereo clip played as such: the track stereo) *)
          if ch > 1 && c.chan = 0 then mono_src := false;
          let trs = transitions xs c.cid in
          (* (no fade, edge or crossfade over these frames: one gain, the
             loop without a call a frame (each one's float boxed: a gig's
             14 tracks of 2 h collected a minor heap every few ms),
             mynos-dchy.77) *)
          let k0 = a - c.at and k1 = b - 1 - c.at in
          let plain = e == no_edges && trs = [] && k0 >= 0 && k1 < c.len
                      && (c.fade_in = 0 || k0 >= c.fade_in) && (c.fade_out = 0 || c.len - k1 > c.fade_out) in
          if plain then begin
            let g = c.gain and o0 = 2 * (a - t) in
            if ch = 1 || c.chan <> 0 then begin
              let off = if c.chan = 2 && ch > 1 then 1 else 0 in
              for f = 0 to b - a - 1 do
                let v = s.(f * ch + off) *. g and o = o0 + 2 * f in
                tb.(o) <- tb.(o) +. v; tb.(o + 1) <- tb.(o + 1) +. v
              done
            end else
              for f = 0 to b - a - 1 do
                let o = o0 + 2 * f in
                tb.(o) <- tb.(o) +. s.(f * ch) *. g; tb.(o + 1) <- tb.(o + 1) +. s.(f * ch + 1) *. g
              done
          end else
          for f = 0 to b - a - 1 do
            let k = a - c.at + f in
            let g = (if k < 0 || k >= c.len then c.gain else clip_gain c k) in
            let g = if e == no_edges then g else g *. edge_gain e c k in
            let g = if trs = [] then g else g *. xfade_gain trs (a + f) in
            let l = if c.chan = 2 && ch > 1 then s.(f * ch + 1) else s.(f * ch) in
            let r = if ch > 1 && c.chan = 0 then s.(f * ch + 1) else l in
            let o = 2 * (a - t + f) in
            tb.(o) <- tb.(o) +. l *. g;
            tb.(o + 1) <- tb.(o + 1) +. r *. g
          done
        end)
      tr.clips;
    (* (its effects, also where it has no clip now: a reverb's tail) *)
    let midi = render_midi st p tr tb t n in
    if tr.invert then for i = 0 to 2 * n - 1 do tb.(i) <- -. tb.(i) done;
    (* (nothing to play, its effects' tails over: they are not run, silence
       in, silence out; a chorus's wave kept turning; mynos-dchy.74) *)
    let quiet = not (any || midi) in
    b.quiet <- (if quiet then b.quiet + n else 0);
    let skip = quiet && !skip_silent && (tr.fx = [] || b.quiet - n > chain_tail st tr.fx) in
    if skip then begin
      if tr.fx <> [] then Atomic.incr skipped;
      List.iter (fun e -> if not e.bypass then Fx.skip st.rate e.kind e.values (fx_state st e) n) tr.fx
    end
    else if (tr.fx <> [] || any || midi) && not tr.fx_off then chain_track st b tr.tid tr.fx tb n ~mono_src:(!mono_src && not midi);
    finish tr in
  Pool.run (Array.of_list (List.map track tracks));
  List.iter (fun tr -> add_sends tr (fun _ -> true); add_out tr) tracks;
  (* then the buses: what was sent them, through their inserts, fader, pan;
     side by side, in waves: a bus after the earlier ones that send to it *)
  let buses = List.filter (fun tr -> tr.bus) aud in
  let order = List.mapi (fun i tr -> (tr.tid, i)) buses in
  let before x y = List.assoc x order < List.assoc y order in
  let wave = Hashtbl.create 4 in
  List.iter (fun tr ->
      let w = List.fold_left (fun w e ->
          if before e.tid tr.tid && List.exists (fun s -> s.to_bus = tr.tid) e.sends
          then max w (Hashtbl.find wave e.tid + 1) else w) 0 buses in
      Hashtbl.replace wave tr.tid w) buses;
  let waves = Hashtbl.fold (fun _ w m -> max w m) wave (-1) in
  for w = 0 to waves do
    let these = List.filter (fun tr -> Hashtbl.find wave tr.tid = w) buses in
    (* (their inputs from the earlier buses, in the buses' order) *)
    List.iter (fun e -> add_sends e (fun b -> List.exists (fun tr -> tr.tid = b) these && before e.tid b)) buses;
    Pool.run (Array.of_list (List.map (fun tr () ->
        let b, _ = Hashtbl.find mine tr.tid in
        Array.blit (Hashtbl.find bus_in tr.tid) 0 b.tb 0 (2 * n);
        if not tr.fx_off then chain st tr.fx b.tb n;
        finish tr) these))
  done;
  List.iter add_out buses;
  if not p.master_fx_off then chain st p.master_fx out n;
  if master <> 1. then for i = 0 to 2 * n - 1 do out.(i) <- out.(i) *. master done

(* automation read every [auto_step] frames, on the timeline's multiples
   of it: played or rendered in any blocks, the same samples *)
let auto_step = 64

let render ?(master = 1.) ?(measure = false) ?st (p : Edit.project) (read : reader) t n (out : float array) =
  let st = match st with Some s -> s | None -> state p.Edit.rate in
  if not (Edit.automated p) then render_plain ~master ~measure st p read t n out
  else begin
    let tmp = Array.make (2 * auto_step) 0. in
    let k = ref 0 in
    while !k < n do
      let t' = t + !k in
      let m = min (n - !k) (auto_step - t' mod auto_step) in
      (* (the automation where the sources are read: [lead] ahead) *)
      let ta = t' + st.lead in
      render_plain ~master ~measure st (Edit.at_time p (ta - ta mod auto_step)) read t' m tmp;
      Array.blit tmp 0 out (2 * !k) (2 * m);
      k := !k + m
    done
  end

(* the timeline's [a, b) rendered in blocks, each given to [emit buf n] *)
let render_range ?master ?(block = 4096) (p : Edit.project) read a b emit =
  let buf = Array.make (2 * block) 0. in
  let st = state p.Edit.rate in
  let rec go t =
    if t < b then begin
      let n = min block (b - t) in
      render ?master ~st p read t n buf;
      emit buf n;
      go (t + n)
    end in
  Fun.protect ~finally:(fun () -> close st) (fun () -> go a)
