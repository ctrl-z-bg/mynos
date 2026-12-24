(* Euterpe's mix (doc/decisions/daw.md): a block of the timeline into
   stereo floats, as it plays and as it renders (the same code: a render
   is what was heard). No input or output here: the sources are read
   through [read]. *)

open Edit

(* [read source start n]: [n] frames of a source from [start],
   interleaved floats, and its channels (frames past its end: zeros) *)
type reader = int -> int -> int -> float array * int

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

let audible p =
  let solo = List.exists (fun t -> t.solo) p.tracks in
  List.filter (fun t -> not t.mute && (not solo || t.solo)) p.tracks

(* the tracks' levels, for the mixer's meters: each track's loudest
   sample (L, R) since its reader last took it *)
let levels : (int, float * float) Hashtbl.t = Hashtbl.create 16
let levels_lock = Mutex.create ()

let take_levels () =
  Mutex.protect levels_lock (fun () ->
      let l = Hashtbl.fold (fun k v acc -> (k, v) :: acc) levels [] in
      Hashtbl.reset levels; l)

(* the effects' states, by their number: the mixing's own (playing and a
   render each theirs), made as they are first met *)
type state = { rate : int; fx : (int, Fx.state) Hashtbl.t }

let state rate = { rate; fx = Hashtbl.create 16 }

let chain st (l : insert list) (a : float array) n =
  List.iter (fun e ->
      if not e.bypass then begin
        let s = match Hashtbl.find_opt st.fx e.eid with
          | Some s -> s
          | None -> let s = Fx.make st.rate e.kind in Hashtbl.replace st.fx e.eid s; s in
        Fx.process st.rate e.kind e.values s a n
      end) l

(* [n] frames of the timeline from [t] into [out] (2n floats, L R),
   overwritten; [master]: the master's gain. Each track summed apart,
   through its effects, then its fader and pan; its level measured (when
   [measure]); then the master's effects and gain. [st]: the effects'
   states (a fresh one: they start silent) *)
let render ?(master = 1.) ?(measure = false) ?st (p : Edit.project) (read : reader) t n (out : float array) =
  let st = match st with Some s -> s | None -> state p.Edit.rate in
  Array.fill out 0 (2 * n) 0.;
  let tb = Array.make (2 * n) 0. in              (* (each call its own: playing and a render at once) *)
  let aud = audible p in
  (* the buses' inputs, gathered from the tracks' sends *)
  let bus_in = Hashtbl.create 4 in
  List.iter (fun tr -> if tr.bus then Hashtbl.replace bus_in tr.tid (Array.make (2 * n) 0.)) p.tracks;
  let out_track tr =
    let gl, gr = pan_gains tr.pan in
    let gl = gl *. tr.volume and gr = gr *. tr.volume in
    let pl = ref 0. and pr = ref 0. in
    for f = 0 to n - 1 do
      let l = tb.(2 * f) *. gl and r = tb.(2 * f + 1) *. gr in
      if measure then begin
        if Float.abs l > !pl then pl := Float.abs l;
        if Float.abs r > !pr then pr := Float.abs r
      end;
      out.(2 * f) <- out.(2 * f) +. l;
      out.(2 * f + 1) <- out.(2 * f + 1) +. r
    done;
    (* its sends: before its fader (its inserts' output) or after *)
    List.iter (fun s ->
        match Hashtbl.find_opt bus_in s.to_bus with
        | Some bi when s.to_bus <> tr.tid ->
          let kl, kr = if s.pre then (s.level, s.level) else (s.level *. gl, s.level *. gr) in
          for f = 0 to n - 1 do
            bi.(2 * f) <- bi.(2 * f) +. tb.(2 * f) *. kl;
            bi.(2 * f + 1) <- bi.(2 * f + 1) +. tb.(2 * f + 1) *. kr
          done
        | _ -> ())
      tr.sends;
    if measure then
      Mutex.protect levels_lock (fun () ->
          let l0, r0 = Option.value (Hashtbl.find_opt levels tr.tid) ~default:(0., 0.) in
          Hashtbl.replace levels tr.tid (Float.max l0 !pl, Float.max r0 !pr)) in
  (* the tracks: their clips, their inserts, their fader and pan, their sends *)
  List.iter (fun tr ->
      if not tr.bus then begin
        Array.fill tb 0 (2 * n) 0.;
        let any = List.exists (fun c -> c.at < t + n && clip_end c > t) tr.clips in
        List.iter (fun c ->
            let a = max t c.at and b = min (t + n) (clip_end c) in
            if a < b then begin
              let s, ch = read c.source (c.src_start + (a - c.at)) (b - a) in
              for f = 0 to b - a - 1 do
                let g = clip_gain c (a - c.at + f) in
                let l = s.(f * ch) in
                let r = if ch > 1 then s.(f * ch + 1) else l in
                let o = 2 * (a - t + f) in
                tb.(o) <- tb.(o) +. l *. g;
                tb.(o + 1) <- tb.(o + 1) +. r *. g
              done
            end)
          tr.clips;
        (* (its effects, also where it has no clip now: a reverb's tail) *)
        if tr.fx <> [] || any then chain st tr.fx tb n;
        out_track tr
      end)
    aud;
  (* then the buses: what was sent them, through their inserts, fader, pan *)
  List.iter (fun tr ->
      if tr.bus then begin
        (match Hashtbl.find_opt bus_in tr.tid with
         | Some bi -> Array.blit bi 0 tb 0 (2 * n)
         | None -> Array.fill tb 0 (2 * n) 0.);
        chain st tr.fx tb n;
        out_track tr
      end)
    aud;
  chain st p.master_fx out n;
  if master <> 1. then for i = 0 to 2 * n - 1 do out.(i) <- out.(i) *. master done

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
  go a
