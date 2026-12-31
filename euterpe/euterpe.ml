(* Euterpe, a digital audio workstation (doc/decisions/daw.md): its
   window. The core (Wav, Edit, Mix, Meter, Peaks) has no input or output;
   this draws the project and takes the user's hands on it.

     euterpe                 an empty project (File, Open audio)
     euterpe FILE ...        those files (WAV, FLAC; MP3, Ogg, Opus, AAC
                             through mediad), a track each
     euterpe PROJECT.eut     a project saved before
     euterpe --demo          a made-up gig's waveform (no sound): the look

   Keys: Space plays and stops; Ctrl+Z undo, Ctrl+Y redo; Ctrl+X, Ctrl+C,
   Ctrl+V cut, copy, paste (at the playhead); Delete; S splits at the
   playhead; F finds the songs; Home to the start, End to the end,
   Ctrl+Left and Ctrl+Right a bar back and on (in an effects window too).
   Zoom: time, Ctrl+wheel (at the pointer), + and - (at the playhead), Z
   the selection, 0 all; amplitude, Shift+wheel, Up and Down; the tracks'
   height, [ and ]. The wheel scrolls, as the scroll bar. Esc: no
   selection.
   Clips: dragged by their header (in time, to another track), trimmed by
   their edges, faded by the handles at their header's ends; a header
   clicked chooses the clip (Shift or Ctrl: several; Ctrl and a drag over
   the lanes: those within): N normalizes them (-1 dBFS), . and , their
   gain, Left and Right nudge them 10 ms, Delete removes them; dragged, the
   chosen move together. A clip's volume line (yellow, in its body):
   dragged up or down, +12 dB at the top, silence at the bottom. Clips
   butted together crossfade over 10 ms, a bare edge fades over 3 ms
   (Options: clickless edges). Snap (G): moves, trims, selections and the
   playhead snap to clips' edges, markers, regions and the playhead (Ctrl
   held while dragging: not). Ripple: cut, delete and paste move what
   follows (off: a gap, an overwrite); All tracks: on every track, with
   markers, regions and automation. The grid (Grid, Shift+G): bars and
   beats from the project's tempo and meter, its beats snapping targets.
   Markers dragged by their flags, regions by their edges or whole. The
   Options menu: what snaps to what, the grid, ripple (kept in
   ~/.euterpe/options). R
   renders the selection (or all).
   Regions: a click chooses one, a double click renames it, the right
   button its menu (rename, play, export it, delete). M adds a marker;
   PgUp and PgDn go to the mark before and after.
   Effects: + FX in a strip (or a chain ready made), a click shows its
   settings, dragged up or down it moves. The EQ: a dot a band, dragged;
   the wheel its Q; the right button off; a double click a new band.
   Automation: a track's A shows a lane over it (the button under it
   chooses which): a click adds a point, a drag moves it, the right
   button removes it. A strip's name: its page (its chain, its sends).
   A/B: an insert's dot (in its tab, in the strip) bypasses it, B the
   one shown; the chain's A/B button, or Shift+B, bypasses it whole. Ctrl+S saves; L
   measures the loudness. *)

(* (no user scale: Gui.run ~scale:false below; Gfx's primitives without
   the scale's test, exactly as before it: Euterpe draws much, mynos-69ff) *)
module Gfx = struct include Gfx include Gfx.Raw end

open Edit

(* ---- colours: a dark studio's ---- *)
let c_bg = 0x16191D
let c_panel = 0x22272E
let c_panel_hi = 0x2C323A
let c_track_sel = 0x2B4560          (* a chosen track's header *)
let c_line = 0x0E1013
let c_text = 0xD8DEE6
let c_dim = 0x8A95A3
let c_lane = 0x1C2026
let c_lane_alt = 0x1F242A
let c_clip = 0x2B4F75
let c_clip_sel = 0x3F6E9E
let c_clip_head = 0x3A6EA5
let c_wave = 0x9CC9F5
let c_wave_sel = 0xE4F1FF
let c_play = 0xF29B38
let c_region = [| 0x5B8C5A; 0x8C6B5B; 0x5B6F8C; 0x8C5B85; 0x7F8C5B |]
let c_mute = 0xC9A227
let c_solo = 0x3FA34D
let c_auto = 0xE0A030                  (* automation: its lanes' lines *)
let c_gain_line = 0xF5E04A             (* a clip's volume line *)
let c_meter_ok = 0x3FC14F
let c_meter_hot = 0xE8C53A
let c_meter_clip = 0xE5432F

(* ---- sources: what the clips read ---- *)
type source = {
  sname : string;
  schannels : int;
  srate : int;
  sframes : int;
  peaks : Peaks.t;
  read : int -> int -> float array * int;
  mread : int -> int -> float array * int;   (* the mix's: into its domain's buffer, used at once (mynos-dchy.77) *)
  spath : string;                    (* the file (a project names it) *)
}

(* ---- a drag on the ruler or the regions' lane (mynos-dchy.14) ---- *)
type rdrag =
  | RMarker of int * int                  (* a marker: its number, where it was *)
  | RStart of int * int * int             (* a region's start: its number, its edges *)
  | REnd of int * int * int
  | RMove of int * int * int              (* the whole region *)

(* ---- a mouse drag on the tracks: what it does, decided where it began ---- *)
type drag =
  | Select                           (* a range across tracks *)
  | Box                              (* Ctrl and a drag: the clips within, chosen *)
  | Nothing                          (* a clip let go from the chosen (Shift or Ctrl and a click) *)
  | Move of int                      (* a clip, by its header: in time, and to another track *)
  | Trim_left of int | Trim_right of int     (* its edges *)
  | Fade_in of int | Fade_out of int         (* the handles at its header's ends *)
  | Stretch_right of int                     (* its right edge with Shift: stretched, not trimmed *)
  | MMove of int | MRight of int             (* a MIDI clip: by its header, by its right edge *)
  | Gain of int * int                        (* its volume line (the clip, its track's row) *)
  | Point of int * target * int * bool       (* an automation point: its track, lane, frame; new *)

(* ---- the effect picker: what it lists, how it filters ---- *)
type pick_kind = P_builtin of Fx.kind | P_chain of int | P_plugin of string
               | P_user of string               (* a chain of yours: its file *)
               | P_send of int option           (* a send to this FX return; None: to a new one *)

(* a chain or a preset being saved: its name typed *)
type save_job = { sj_where : int option;      (* the chain: a track's, or the master's *)
                  sj_eid : int option;        (* a preset: this insert alone *)
                  mutable sj_name : string }
type pick = { pk : pick_kind; pname : string; pcat : string; pvendor : string; pformat : string; pch : string }
type picker = {
  pwhere : int option;               (* the chain: a track's, or the master's (None) *)
  preturn : bool;                    (* a new FX return's first effect, not an insert (mynos-dchy.71) *)
  psend_from : int option;           (* (a new return) the track that will send to it *)
  mutable q : string;                (* the search *)
  mutable f_format : string;         (* "" all, else "Built-in", "Chain", "CLAP", "LV2", "VST3" *)
  mutable f_cat : string;
  mutable f_ch : string;             (* "" any, "stereo", "mono" *)
  mutable f_vendor : string;
  mutable psel : int;                (* the row chosen, among those shown *)
  mutable ptop : int;                (* the first row shown *)
}

(* ---- the impulse responses' picker ---- *)
type ir_entry = {
  ipath : string;                    (* "": a space made *)
  imade : int;                       (* that space's number, else -1 *)
  iname : string; ikind : string; isource : string;
  ilen : float;                      (* seconds; 0: not known *)
}
type ir_picker = { ieid : int; mutable iq : string; mutable isel : int; mutable itop : int; mutable ilist : ir_entry list }

(* ---- the export box's settings (kept from one opening to the next) ---- *)
type export = {
  mutable fmt : int;                 (* render_formats': 0 WAV, 1 MP3, 2 FLAC, 3 Opus *)
  mutable fdepth : int;              (* a FLAC's: render_fdepths' *)
  mutable opusq : int;               (* an Opus's: render_opusq's *)
  mutable vorbq : int;               (* an Ogg Vorbis's: render_vorbq's (mynos-dchy.66) *)
  mutable depth : int;               (* a WAV's: render_depths' *)
  mutable mp3q : int;                (* an MP3's: render_mp3q's *)
  mutable rate_i : int;              (* render_rates': 0 the project's *)
  mutable what : int;                (* 0 the selection (or the song), 1 regions *)
  mutable fname : string;            (* the selection's file, its name without the extension *)
  mutable dir : string;
  mutable numbered : bool;           (* "01 Song 1" *)
  mutable loud : int;                (* 0 none, else a loudness: -14, -16, -23 LUFS *)
  mutable chosen : int list;         (* the regions to export, by number *)
  mutable shown : bool;
}

(* the render box's choices (the owner's, 2026-12-29, mynos-dchy.64) *)
let render_formats = [| ("WAV", "wav"); ("MP3", "mp3"); ("FLAC", "flac"); ("Opus", "opus"); ("Ogg Vorbis", "ogg") |]
(* (Vorbis's own quality scale; mediad's quality 0, the best, is its q10) *)
let render_vorbq = [| ("q3, ~112 kbps", 7); ("q5, ~160 kbps", 5); ("q6, ~192 kbps", 4); ("q8, ~256 kbps", 2); ("q10, ~500 kbps", 0) |]
let render_fdepths = [| ("24 bits", Wav.Float32); ("16 bits, dithered", Wav.Pcm16) |]
let render_opusq = [| ("64 kbps", 64); ("96 kbps", 96); ("128 kbps", 128); ("160 kbps", 160); ("192 kbps", 192); ("256 kbps", 256) |]
let render_depths = [| ("24 bits", Wav.Pcm24); ("16 bits, dithered", Wav.Pcm16); ("32-bit float", Wav.Float32) |]
let render_mp3q = [| ("best (VBR ~245 kbps)", Media.Variable 0); ("high (VBR ~190)", Media.Variable 2);
                     ("good (VBR ~165)", Media.Variable 4); ("320 kbps", Media.Constant 320); ("256 kbps", Media.Constant 256);
                     ("192 kbps", Media.Constant 192); ("128 kbps", Media.Constant 128) |]
let render_rates = [| 0; 44100; 48000; 88200; 96000 |]
let export_targets = [| (None, "as mixed"); (Some (-14.), "-14 LUFS (streaming)"); (Some (-16.), "-16 LUFS");
                        (Some (-23.), "-23 LUFS (EBU R 128)") |]

(* ---- the window's state ---- *)
(* a recording going on (mynos-nxp9.3): soundd's duplex stream, or where
   there is none (a USB microphone and another card: no one clock), the
   microphone's recording against the ordinary playing; the take *)
type take = {
  ttid : int;                      (* its track *)
  tin : int;                       (* the input's channel (0, 1), or -1: both (stereo) *)
  tpath : string;                  (* a float WAV *)
  toc : out_channel;
  mutable tpeaks : float array;    (* its loudest sample every [peak_frames] (from its frame 0): drawn as it records *)
  mutable tnpeaks : int;
}
and recording = {
  d : Duplex.t option;
  mic : Sound.stream option;
  rrate : int;                     (* the take's rate *)
  takes : take list;               (* an armed track's each, from its own input (mynos-dchy.75) *)
  peak_frames : int;
  mutable lost : int;              (* the microphone's frames lost (silence in their place) *)
  rec_at : int;                    (* the timeline's frame where it began *)
  t0 : int;                        (* where what it plays began: a bar earlier with a count-in *)
  place : int;                     (* where the take goes: rec_at, or the punch's start *)
  punch : (int * int) option;      (* punched in and out: only [a, b) kept, stopped at b *)
  beat : float;                    (* the metronome's beat and bar, frames *)
  beats : int;
  tids : int list;                 (* the armed tracks it records into *)
  mutable i0 : int option;         (* the input period it began with (after the pre-roll) *)
  mutable trip0 : int;             (* the round trip then, frames: the take's first ones are before rec_at *)
  mutable frames : int;            (* frames written *)
  mutable pos : int;               (* the timeline's frame heard now *)
  mutable stopping : bool;
  mutable failed : string;
  mutable thread : (unit -> unit) option;   (* its join (a domain of its own where there are cores to spare) *)
}

(* the vocal rider's dialog: the track, the distance over the music and the
   range typed, its speed, the music followed, the whole track or the selection *)
type riding = { r_tid : int; r_offset : string; r_range : string; r_speed : int; r_follow : bool; r_whole : bool }

type st = {
  mutable hist : history;
  sources : (int, source) Hashtbl.t;
  mutable zoom : float;              (* frames a pixel *)
  mutable first : int;               (* the frame at the timeline's left edge *)
  mutable sel : (int * int) option;  (* the selection: [a, b) *)
  mutable sel_tracks : int list;
  mutable selecting : int option;    (* a drag's start frame *)
  mutable playhead : int;
  mutable playing : float option;    (* when it started, and from where: [playhead] *)
  mutable play_from : int;
  mutable status : string;
  meter : Meter.t;
  meter_lock : Mutex.t;
  player : Play.t;
  mutable clipboard : clipboard option;
  lock : Mutex.t;                    (* the sources' table and the queues below *)
  mutable imported : (string * (Source.t, string) result) list;
  mutable importing : (string * float ref) list;
  mutable job : (string * float ref * bool ref) option;   (* a render's: what, done, finished *)
  strip_levels : (int, float * float) Hashtbl.t;           (* each track's meter, falling back *)
  mutable splash : (Gfx.image * float) option;             (* shown until then, or a click or a key *)
  mutable drag : (drag * int * int) option;                (* the drag going on, where it began *)
  mutable presses : int;                                   (* the button's presses seen *)
  mutable sel_clips : int list;                            (* the clips chosen (a header clicked; Shift/Ctrl: several) *)
  mutable snap : bool;                                     (* moves, trims, selections snap to edges and marks *)
  mutable snap_line : int option;                          (* where the drag going on snapped *)
  mutable ripple : bool;                                   (* cut, delete, paste move what follows *)
  mutable ripple_all : bool;                               (* ... on every track *)
  mutable grid : bool;                                     (* bars and beats: the ruler, lines *)
  mutable snap_grid : bool;                                (* what snapping snaps to (Options) *)
  mutable snap_clips : bool;
  mutable snap_marks : bool;
  mutable snap_playhead : bool;
  mutable armed : int list;                                (* tracks armed to record *)
  mutable monitor : bool;                                  (* armed tracks heard through their chains *)
  mutable click : bool;                                    (* the metronome while recording *)
  mutable count_in : bool;                                 (* a bar of it before *)
  mutable punch : bool;                                    (* recording keeps only the selection *)
  mutable recording : recording option;
  mutable takes_done : (string * (Source.t, string) result * int list * int * int * int option) list;
  mutable tempo_text : string;                             (* its fields *)
  mutable meter_text : string;
  mutable ruler_drag : (rdrag * int) option;               (* a marker or region dragged, where it began *)
  mutable ruler_presses : int;
  mutable renaming : (int * string) option;                (* a region being renamed: its text *)
  mutable region_menu : int option;                        (* the region whose menu is open *)
  mutable sel_fx : int option;                             (* the effect whose settings are shown *)
  mutable fx_menu_for : int option option;                 (* "+ FX" opened: for a track, or the master *)
  mutable sends_for : int option;                          (* the track whose sends are shown *)
  mutable path : string option;                            (* the project's file *)
  mutable saved : project;                                 (* as it was last saved (or opened) *)
  mutable save_as : string option;                         (* the "save as" box: its name *)
  mutable autosaved : project;
  mutable autosave_at : float;
  mutable reopening : (int * (Source.t, string) result) list;   (* a project's sources, opened by their numbers *)
  mutable reopen_left : int;
  mutable auto_shown : (int * target) list;                (* a track's automation shown: which lane *)
  mutable auto_menu : (int * target list) option;          (* the lanes' menu: for a track *)
  mutable eq_drag : (int * bool) option;                   (* an EQ band's dot dragged; its undo step taken *)
  mutable eq_band : int;                                   (* the band chosen *)
  mutable eq_presses : int;
  mutable rta_on : bool;                                   (* the analyser behind the EQ's curve *)
  mutable mask_on : bool;                                  (* the other tracks' spectra behind it, clashes lit *)
  mutable rta_pre : float array;                           (* its levels a pixel, falling *)
  mutable rta_post : float array;
  mutable rta_seen : int;
  mutable rta_at : float;                                  (* when it last looked *)
  mutable rta_map : (int * int * float * float) array;     (* a pixel: its bins (first, last), its tilt, where between *)
  gr : (int, float) Hashtbl.t;                             (* the effects' gain reduction shown (dB), falling back *)
  gin : (int, float) Hashtbl.t;                            (* the dynamics' input levels shown (linear), falling back *)
  gx : (int, float array) Hashtbl.t;                       (* more they show (a multiband's band reductions), falling back *)
  ex : export;
  mutable fx_plugins : string list;  (* (unused since the picker) *)
  mutable picker : picker option;    (* the effect picker, open: for a chain *)
  mutable saving : save_job option;  (* a chain or preset being named *)
  mutable stretching : (int list * string * string) option;   (* clips being stretched: their length %, semitones typed *)
  mutable riding : riding option;                          (* the vocal rider's dialog *)
  mutable instr_pick : (int * string * int) option;   (* a MIDI track's instrument being chosen: its track, the search, the row *)
  mutable font_for : int option;     (* the SoundFont picker's answer for: a track, or -1 a new MIDI track *)
  mutable roll : int option;         (* the MIDI clip open in the piano roll *)
  mutable steps : int option;        (* the drum clip open in the step sequencer *)
  mutable preset_menu : (int * string list) option;   (* an insert's presets menu: its insert, the files *)
  mutable fx_page : int;             (* an effect's knobs: the page shown *)
  mutable ir_for : int option;       (* the convolution a response file is being chosen for *)
  mutable ir_pick : ir_picker option; (* the responses' picker, open: for a convolution *)
  mutable win_quiet : float;         (* when a plugin's window last changed a setting *)
  mutable press_proj : project;      (* the project when the mouse's button went down *)
  mutable press_seen : int;
  mutable was_down : bool;
}

(* the splash: Euterpe with her double flute, red-figure (the owner's
   image: packages/euterpe/README.md), from the package's folder *)
let load_splash () =
  let places = [ "/usr/local/pkg/euterpe/splash.jpg";
                 Filename.concat (Filename.dirname Sys.executable_name) "splash.jpg";
                 (Source.home ^ "/splash.jpg") ] in
  List.find_map (fun f ->
      match In_channel.with_open_bin f In_channel.input_all with
      | data -> (try Some (Images.decode data).Images.image with _ -> None)
      | exception Sys_error _ -> None) places

(* Euterpe's version: the one pkg installed (its record's first line,
   /usr/local/pkg/euterpe/installed, or beside the program's folder);
   none: run from a tree (mynos-dchy.82) *)
let version = lazy (
  let places = [ "/usr/local/pkg/euterpe/installed";
                 Filename.concat (Filename.dirname (Filename.dirname Sys.executable_name)) "installed" ] in
  List.find_map (fun f ->
      match In_channel.with_open_bin f In_channel.input_line with
      | Some v when String.trim v <> "" -> Some (String.trim v)
      | _ -> None
      | exception Sys_error _ -> None) places)

let project st = st.hist.now

(* the sources as the mix reads them (the player's thread too: under
   [st.lock]) *)
let reader st : Mix.reader = fun src start n ->
  match Mutex.protect st.lock (fun () -> Hashtbl.find_opt st.sources src) with
  | Some s -> s.mread start n
  | None -> (Array.make (2 * n) 0., 2)

let stop_play st =
  if Play.playing st.player then begin
    let pos = Play.position st.player in
    Play.stop st.player;
    st.playhead <- pos
  end

let toggle_play st =
  if Play.playing st.player then stop_play st
  else begin
    Mutex.protect st.meter_lock (fun () -> Meter.reset st.meter);
    Play.start st.player ~project:(fun () -> st.hist.now) ~read:(reader st) ~meter:st.meter
      ~meter_lock:st.meter_lock ~master:(fun () -> (project st).master_gain) ~from:st.playhead;
    if st.player.Play.failed <> "" then st.status <- st.player.Play.failed
  end

(* ---- recording (mynos-nxp9.3): soundd's duplex stream; the timeline
   played through it, the armed tracks' input written to a take and heard
   through their chains; the take placed by the round trip ---- *)
let rec_period = 256
let rec_preroll = 20                       (* periods while the lead settles: silence *)

(* one channel ([c]: 0, 1) of [n] stereo frames: a mono take *)
let write_chan oc (m : Duplex.floats) at c n =
  let b = Bytes.create (4 * n) in
  for k = 0 to n - 1 do Bytes.set_int32_le b (4 * k) (Int32.bits_of_float (Bigarray.Array1.unsafe_get m (at + 2 * k + c))) done;
  output_bytes oc b

(* a take's next peak (its loudest sample), kept for its track's drawing *)
let add_peak (tk : take) v =
  if tk.tnpeaks = Array.length tk.tpeaks then tk.tpeaks <- Array.append tk.tpeaks (Array.make (Array.length tk.tpeaks) 0.);
  tk.tpeaks.(tk.tnpeaks) <- v;
  tk.tnpeaks <- tk.tnpeaks + 1
let take_channels tk = if tk.tin < 0 then 2 else 1

let write_floats oc (m : Duplex.floats) at n =
  let b = Bytes.create (4 * n) in
  for k = 0 to n - 1 do Bytes.set_int32_le b (4 * k) (Int32.bits_of_float (Bigarray.Array1.unsafe_get m (at + k))) done;
  output_bytes oc b

(* the metronome into a period from timeline frame [t]: a click of 20 ms
   on each beat, higher on a bar's first; heard, never recorded *)
(* (its beats the tempo map's from 0, a change moving them; before 0, a
   count-in, the start's) *)
let click_into p (rc : recording) t per out =
  let rate = float rc.rrate in
  let len = 0.02 *. rate in
  let tick b first =
    let hz = if first then 1600. else 1000. in
    for f = max 0 (b - t) to min (per - 1) (b - t + int_of_float len) do
      let ph = float (t + f - b) in
      let v = 0.35 *. sin (2. *. Float.pi *. hz *. ph /. rate) *. exp (-. ph /. (0.004 *. rate)) in
      out.(2 * f) <- out.(2 * f) +. v;
      out.(2 * f + 1) <- out.(2 * f + 1) +. v
    done in
  if t < 0 then begin
    let k0 = int_of_float (Float.floor (float (t - int_of_float len) /. rc.beat)) in
    let k = ref k0 in
    while float !k *. rc.beat < float (min 0 (t + per)) do
      tick (int_of_float (float !k *. rc.beat)) ((!k mod rc.beats + rc.beats) mod rc.beats = 0); incr k
    done
  end;
  if t + per > 0 then
    List.iter (fun (b, first, _) -> tick b first) (beats_between p (max 0 (t - int_of_float len)) (t + per))

let record_loop st (rc : recording) d =
  let per = d.Duplex.period in
  let out = Array.make (2 * per) 0. and mon = Array.make (2 * per) 0. in
  let mixst = Mix.state ~live:true (project st).rate and monst = Mix.state (project st).rate in
  let seen = ref 0 in
  let rec go () =
    if not rc.stopping then
      match Duplex.wait d with
      | None -> rc.failed <- (match Duplex.why_ended d with "" -> "the sound stream ended" | why -> why)
      | Some k ->
        while !seen < k do
          let i = !seen in
          (match rc.i0 with None when i >= rec_preroll -> rc.i0 <- Some i; rc.trip0 <- Duplex.round_trip d | _ -> ());
          let o = Duplex.output_at d i in
          (match rc.i0 with
           | None -> for f = 0 to 2 * per - 1 do Bigarray.Array1.unsafe_set d.Duplex.mem (o + f) 0. done
           | Some i0 ->
             let ia = Duplex.input_at d i in
             (* (each armed track's take, from its input) *)
             List.iter (fun tk ->
                 if tk.tin < 0 then write_floats tk.toc d.Duplex.mem ia (2 * per)
                 else write_chan tk.toc d.Duplex.mem ia tk.tin per;
                 let m = ref 0. in
                 for f = 0 to per - 1 do
                   let at = ia + 2 * f in
                   let v = if tk.tin < 0 then Float.max (Float.abs (Bigarray.Array1.unsafe_get d.Duplex.mem at)) (Float.abs (Bigarray.Array1.unsafe_get d.Duplex.mem (at + 1)))
                     else Float.abs (Bigarray.Array1.unsafe_get d.Duplex.mem (at + tk.tin)) in
                   if v > !m then m := v
                 done;
                 add_peak tk !m) rc.takes;
             rc.frames <- rc.frames + per;
             let p = project st in
             (* (output slot i + lead plays the timeline from rstart + (i - i0) periods) *)
             let t = rc.t0 + (i - i0) * per in
             if t >= 0 then Mix.render ~master:p.master_gain ~st:mixst p (reader st) t per out
             else begin                              (* (a count-in before the start: silence, then the start) *)
               Array.fill out 0 (2 * per) 0.;
               if t + per > 0 then begin
                 let n = t + per in
                 let part = Array.make (2 * n) 0. in
                 Mix.render ~master:p.master_gain ~st:mixst p (reader st) 0 n part;
                 Array.blit part 0 out (2 * (per - n)) (2 * n)
               end
             end;
             if st.click || t < rc.rec_at then click_into p rc t per out;
             if st.monitor then
               List.iter (fun tk -> match find_track p tk.ttid with
                   | Some tr when not tr.mute ->
                     (* (its input: one channel on both sides, or the pair) *)
                     for f = 0 to per - 1 do
                       let l = Bigarray.Array1.unsafe_get d.Duplex.mem (ia + 2 * f) and r = Bigarray.Array1.unsafe_get d.Duplex.mem (ia + 2 * f + 1) in
                       let l, r = if tk.tin = 0 then (l, l) else if tk.tin = 1 then (r, r) else (l, r) in
                       mon.(2 * f) <- l; mon.(2 * f + 1) <- r
                     done;
                     if not tr.fx_off then Mix.chain monst tr.fx mon per;
                     let gl, gr = Mix.pan_gains tr.pan in
                     for f = 0 to per - 1 do
                       out.(2 * f) <- out.(2 * f) +. mon.(2 * f) *. gl *. tr.volume;
                       out.(2 * f + 1) <- out.(2 * f + 1) +. mon.(2 * f + 1) *. gr *. tr.volume
                     done
                   | _ -> ()) rc.takes;
             for f = 0 to 2 * per - 1 do Bigarray.Array1.unsafe_set d.Duplex.mem (o + f) out.(f) done;
             rc.pos <- rc.t0 + (i - i0 - Duplex.lead d) * per);
          Duplex.answer d i;
          incr seen
        done;
        go () in
  (try go () with e -> rc.failed <- Printexc.to_string e);
  Mix.close mixst; Mix.close monst

(* the microphone's recording, the timeline played as ever (Play): the take
   begins with the first input read once the playing is heard, placed where
   the playing is then (the input's queues and the card's not counted: a
   few tens of ms, no one clock to measure them by) *)
let mic_loop st (rc : recording) s ~start_play =
  let per = rc.rrate / 100 in
  (* (the microphone's first 20 ms written as silence: a USB microphone's
     first packets, as it starts, may hold a click (the owner's K38: -1.6
     dBFS in its first 3 ms, the voice at -38 dB), and normalizing to the
     peak then left the take quiet, mynos-dchy.80) *)
  let mute = ref (rc.rrate / 50) in
  (* (each take its input: a channel of the stereo frames read, or both) *)
  let write_pcm data n =
    let muted = min n !mute in
    mute := !mute - muted;
    List.iter (fun tk ->
        let tch = take_channels tk in
        let b = Bytes.create (4 * tch * n) in
        let m = ref 0 in
        for k = 0 to n - 1 do
          for c = 0 to tch - 1 do
            let src = if tk.tin < 0 then c else tk.tin in
            let v = if k < muted then 0 else Bytes.get_int16_le (Bytes.unsafe_of_string data) (2 * (2 * k + src)) in
            if abs v > !m then m := abs v;
            Bytes.set_int32_le b (4 * (k * tch + c)) (Int32.bits_of_float (float v /. 32768.))
          done
        done;
        add_peak tk (float !m /. 32768.);
        output_bytes tk.toc b) rc.takes in
  let silence frames = List.iter (fun tk ->
      output_bytes tk.toc (Bytes.make (4 * take_channels tk * frames) '\000');
      for _ = 1 to frames / per do add_peak tk 0. done) rc.takes in
  (* (the microphone first: its first sound read, the playing begins; from
     then every frame kept, the take placed when the playing is first heard:
     its frames from before the start too, the clip from the start) *)
  let started = ref false in
  (try
     while not rc.stopping do
       let data, lost = Sound.read s per in
       let n = String.length data / 4 in
       if not !started then begin
         if n > 0 then (start_play (); started := true)
       end else begin
         let lost = min lost (10 * rc.rrate) in
         rc.lost <- rc.lost + lost;
         if lost > 0 then silence lost;
         write_pcm data n;
         rc.frames <- rc.frames + lost + n;
         let heard = Play.position st.player in
         match rc.i0 with
         | None ->
           (* (the playing heard: take frame 0 against heard - the frames so far;
              or over, an empty project's second) *)
           if heard > rc.t0 then (rc.i0 <- Some 0; rc.trip0 <- rc.t0 - (heard - rc.frames))
         | Some _ ->
           (* (the take's frames on the timeline: on past the project's end, where the playing stops) *)
           rc.pos <- rc.t0 - rc.trip0 + rc.frames
       end
     done
   with e -> rc.failed <- Printexc.to_string e)

let takes_dir st = match st.path with Some p -> Filename.dirname p | None -> Source.cache_dir ^ "/takes"

let record_start st =
  let p = project st in
  let armed = List.filter (fun tid -> find_track p tid <> None) st.armed in
  if st.recording <> None then ()
  else if armed = [] then st.status <- "Arm a track first: its R (or + Track under the tracks)"
  else begin
    if Play.playing st.player then stop_play st;
    (* the duplex stream; else the microphone against the playing *)
    let src = match Duplex.open_ ~period:rec_period with
      | Ok d when d.Duplex.rate <> p.rate ->
        Duplex.close d;
        Error (Printf.sprintf "the card plays at %d Hz, the project is at %d Hz" d.Duplex.rate p.rate)
      | Ok d -> Ok (Some d, None)
      | Error e ->
        match Sound.input () with
        | rate, _, _ when rate > 0 ->
          (match Sound.record p.rate with
           | s -> Ok (None, Some s)
           | exception Ipc.Remote_error (_, why) -> Error why
           | exception ex -> Error (Printexc.to_string ex))
        | _ -> Error (e ^ "; no microphone either") in
    match src with
    | Error e -> st.status <- "Not recording: " ^ e
    | Ok (d, mic) ->
      let close () = Option.iter Duplex.close d; Option.iter (fun s -> try Sound.stop s with _ -> ()) mic in
      let rate = match d with Some d -> d.Duplex.rate | None -> p.rate in
      (* (the input in use: one channel, every take mono from it) *)
      let one = match Sound.input () with _, 1, _ -> true | _ | exception _ -> false in
      let dir = takes_dir st in
      (try Unix.mkdir Source.cache_dir 0o755 with _ -> ());
      (try Unix.mkdir dir 0o755 with _ -> ());
      let now = int_of_float (Unix.gettimeofday ()) in
      (* an armed track's take: its own file, from its input (mynos-dchy.75) *)
      let open_take tid =
        let tr = find_track p tid in
        let tin = match tr with Some t when not one -> (match t.input with 2 -> 1 | 3 -> -1 | _ -> 0) | _ -> 0 in
        let nm = match tr with
          | Some t -> String.map (fun c -> if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '-' then c else '_') t.name
          | None -> string_of_int tid in
        let tpath = Printf.sprintf "%s/take-%d-%s.wav" dir now nm in
        let toc = Out_channel.open_bin tpath in
        output_string toc (Wav.header ~depth:Wav.Float32 ~channels:(if tin < 0 then 2 else 1) ~rate ~frames:0 ());
        { ttid = tid; tin; tpath; toc; tpeaks = Array.make 1024 0.; tnpeaks = 0 } in
      match List.map open_take armed with
      | exception Sys_error e -> close (); st.status <- "Not recording: " ^ e
      | takes ->
        let bar = int_of_float (bar_frames ~at:st.playhead p) in
        let punch = match st.sel with Some (a, b) when st.punch && b > a -> Some (a, b) | _ -> None in
        (* (punched: from the playhead if it is before the punch, else a bar before it) *)
        let rec_at = match punch with Some (a, _) when st.playhead >= a -> max 0 (a - bar) | _ -> st.playhead in
        (* (a count-in: the duplex stream's, it plays the clicks) *)
        let t0 = if st.count_in && d <> None then rec_at - bar else rec_at in
        let place = match punch with Some (a, _) -> a | None -> rec_at in
        let rc = { d; mic; rrate = rate; takes;
                   peak_frames = (match d with Some d -> d.Duplex.period | None -> rate / 100); lost = 0; rec_at; t0; place; punch; beat = beat_frames p; beats = max 1 (fst p.meter);
                   tids = armed;
                   i0 = None; trip0 = 0; frames = 0; pos = st.playhead; stopping = false; failed = ""; thread = None } in
        st.recording <- Some rc;
        let what = Printf.sprintf "Recording into %d track%s%s" (List.length armed)
            (if List.length armed = 1 then "" else "s") (if punch <> None then ", punched in and out" else "") in
        (match d, mic with
         | Some d, _ ->
           rc.thread <- Some (Play.apart (fun () -> record_loop st rc d));
           st.status <- Printf.sprintf "%s (round trip %.1f ms)" what (float (Duplex.round_trip d) *. 1000. /. float rate)
         | None, Some s ->
           let start_play () =
             Play.start ~endless:true st.player ~project:(fun () -> st.hist.now) ~read:(reader st) ~meter:st.meter
               ~meter_lock:st.meter_lock ~master:(fun () -> (project st).master_gain) ~from:t0 in
           rc.thread <- Some (Play.apart (fun () -> mic_loop st rc s ~start_play));
           st.status <- what ^ " from the microphone (no card records and plays on one clock: no metronome, the input not heard)"
         | None, None -> ())
  end

(* ---- the round trip measured: a cable from the output to the input ----
   Six clicks played half a second apart (round trips below that), each found in what came
   in (its first sample above a quarter of full scale); the median, less
   the round trip soundd said, kept for the rate (~/.euterpe/latency) and
   added where takes go: soundd counts only the queues it knows. *)
let latency_path = Source.home ^ "/.euterpe/latency"
let latency_fix rate =
  match In_channel.with_open_bin latency_path In_channel.input_all with
  | exception Sys_error _ -> 0
  | text ->
    List.fold_left (fun acc l -> match Scanf.sscanf_opt l "%d %d" (fun r c -> (r, c)) with
        | Some (r, c) when r = rate -> c | _ -> acc) 0 (String.split_on_char '\n' text)
let latency_keep rate fix =
  let others = match In_channel.with_open_bin latency_path In_channel.input_all with
    | exception Sys_error _ -> []
    | text -> List.filter (fun l -> l <> "" && Scanf.sscanf_opt l "%d %d" (fun r _ -> r) <> Some rate) (String.split_on_char '\n' text) in
  (try Unix.mkdir (Source.home ^ "/.euterpe") 0o755 with Unix.Unix_error _ -> ());
  try Out_channel.with_open_bin latency_path (fun oc ->
      List.iter (fun l -> output_string oc (l ^ "\n")) others; Printf.fprintf oc "%d %d\n" rate fix)
  with Sys_error _ -> ()

let measuring = ref false
let measure_latency st =
  if !measuring || st.recording <> None then ()
  else match Duplex.open_ ~period:rec_period with
    | Error e -> st.status <- "Not measured: " ^ e
    | Ok d ->
      measuring := true;
      if Play.playing st.player then stop_play st;
      st.status <- "Measuring the round trip: the output's clicks found in the input (a cable between them)...";
      ignore (Thread.create (fun () ->
          let per = d.Duplex.period and rate = d.Duplex.rate in
          let gap = rate / 2 and clicks = 6 in
          let total = (clicks + 2) * gap in
          let input = Array.make total 0. in
          let settle = 2 * rec_preroll in
          let seen = ref 0 and trip0 = ref 0 and fin = ref false and failed = ref "" in
          (try
             while not !fin do
               match Duplex.wait d with
               | None -> failed := "the sound stream ended"; fin := true
               | Some k ->
                 while !seen < k && not !fin do
                   let i = !seen in
                   if i = settle then trip0 := Duplex.round_trip d;
                   let o = Duplex.output_at d i in
                   for f = 0 to per - 1 do
                     let c = (i - settle) * per + f in       (* (the frame it plays, from the first after settling) *)
                     let v = if c >= 0 && c mod gap < rate / 1000 && c / gap < clicks then 0.8 else 0. in
                     Bigarray.Array1.unsafe_set d.Duplex.mem (o + 2 * f) v;
                     Bigarray.Array1.unsafe_set d.Duplex.mem (o + 2 * f + 1) v
                   done;
                   if i >= settle then begin
                     let ia = Duplex.input_at d i in
                     for f = 0 to per - 1 do
                       let j = (i - settle) * per + f in
                       if j < total then input.(j) <- Bigarray.Array1.unsafe_get d.Duplex.mem (ia + 2 * f)
                     done;
                     if (i - settle + 1) * per >= total then fin := true
                   end;
                   Duplex.answer d i;
                   incr seen
                 done
             done
           with e -> failed := Printexc.to_string e);
          Duplex.close d;
          let found = List.filter_map (fun k ->
              let c = k * gap in
              let rec find j = if j >= total || j >= c + gap then None
                else if Float.abs input.(j) > 0.25 then Some (j - c) else find (j + 1) in
              find c) (List.init clicks Fun.id) in
          let found = List.sort compare found in
          measuring := false;
          if !failed <> "" then st.status <- "Not measured: " ^ !failed
          else if List.length found < 4 then
            st.status <- Printf.sprintf "Not measured: %d of %d clicks came back (a cable from the output to the input? the input's level?)" (List.length found) clicks
          else begin
            let rt = List.nth found (List.length found / 2) in
            let spread = List.nth found (List.length found - 1) - List.hd found in
            latency_keep rate (rt - !trip0);
            st.status <- Printf.sprintf "Round trip %.1f ms measured (soundd said %.1f, spread %d frames): takes placed by it from now"
                (float rt *. 1000. /. float rate) (float !trip0 *. 1000. /. float rate) spread
          end) ())

(* the end: the take's header made right, the take opened (its waveform)
   in a thread, then placed on the armed tracks *)
let record_stop st =
  match st.recording with
  | None -> ()
  | Some rc ->
    rc.stopping <- true;
    (match rc.thread with Some join -> join () | None -> ());
    Option.iter Duplex.close rc.d;
    Option.iter (fun s -> try Sound.stop s with _ -> ()) rc.mic;
    if rc.mic <> None then stop_play st;
    let rate = rc.rrate in
    List.iter (fun tk ->
        Out_channel.seek tk.toc 0L;
        output_string tk.toc (Wav.header ~depth:Wav.Float32 ~channels:(take_channels tk) ~rate ~frames:rc.frames ());
        Out_channel.close tk.toc) rc.takes;
    st.recording <- None;
    st.playhead <- rc.rec_at;
    (* (take frame j was played against timeline frame t0 + j - the round
       trip: the clip at [place] starts that far in) *)
    let skip = rc.trip0 + (if rc.d <> None then latency_fix rate else 0) + (rc.place - rc.t0) in
    let len = match rc.punch with Some (a, b) -> Some (b - a) | None -> None in
    if rc.failed <> "" then st.status <- "Recording stopped: " ^ rc.failed
    else st.status <- Printf.sprintf "Recorded %.1f s (%d xruns): placing it" (float (max 0 (rc.frames - skip)) /. float rate)
        (match rc.d with Some d -> Duplex.xruns d | None -> if rc.lost > 0 then 1 else 0);
    let prate = (project st).rate in
    ignore (Thread.create (fun () ->
        List.iter (fun tk ->
            let r = Source.open_file ~rate:prate tk.tpath in
            Mutex.protect st.lock (fun () -> st.takes_done <- st.takes_done @ [ (tk.tpath, r, [ tk.ttid ], rc.place, skip, len) ])) rc.takes) ())

(* ---- a track's input (mynos-dchy.75): its R held or right-clicked, a
   menu of the card's inputs ---- *)
let input_name = function 2 -> "In 2" | 3 -> "In 1+2 (stereo)" | _ -> "In 1"
let r_hold : (int * float) option ref = ref None     (* R pressed: its track, since when *)
let r_long = ref false                               (* (that press opened the menu: its release no toggle) *)
let input_menu_for : (int * int) option ref = ref None   (* the menu's track and the card's input channels *)
let open_input_menu (ui : Gui.ui) st tid =
  let ch = match Sound.input () with _, c, _ -> c | exception _ -> 0 in
  let cur = match find_track (project st) tid with Some t -> t.input | None -> 1 in
  let mark i = if cur = i then "* " else "   " in
  input_menu_for := Some (tid, ch);
  Gui.open_menu ui 17
    (if ch <= 0 then [ "No input: no microphone, no card that records" ]
     else if ch = 1 then [ "* In 1 (the microphone has one channel)" ]
     else [ mark 1 ^ "In 1 (mono)"; mark 2 ^ "In 2 (mono)"; mark 3 ^ "In 1+2 (stereo)" ])

(* ---- layout ---- *)
let header_w = 170
let transport_h = 44
let ruler_h = 22
let regions_h = 22
let track_h_r = ref 84                (* the tracks' height: [ and ] *)
(* a track's own height, dragged at its header's lower edge (mynos-dchy.48),
   by its number; the others [track_h_r]. The rows' order this frame's *)
let heights : (int, int) Hashtbl.t = Hashtbl.create 8
let row_tids : int array ref = ref [||]
let row_h i = if i < 0 || i >= Array.length !row_tids then !track_h_r
  else Option.value (Hashtbl.find_opt heights (!row_tids).(i)) ~default:!track_h_r
let min_track_h = 48 and max_track_h = 600
let amp = ref 1.                      (* the waveforms' vertical zoom: Shift+wheel, Up, Down *)
let scroll_h = 12                     (* the scroll bar under the tracks *)
let status_h = 20
(* the mixer's height: the user's (its top edge dragged), its strips
   drawn to it; under [mixer_full_min] it is compact (a strip's name, M S,
   an encoder, a light: [mixer_compact_h] high); hidden (View, X). While an
   effect's or the sends' panel is open, [mixer_panel_h] at least (they
   need it). Small screens begin compact (mynos-bowg). *)
let mixer_full_min = 240
let mixer_compact_h = 96
let mixer_panel_h = 300
let mixer_size = ref 300                   (* the user's height (kept in the options) *)
let follow = ref true                      (* the view following the playhead while playing, a page at a time (Options) *)
let mixer_shown = ref true
let mixer_size_set = ref false             (* (read from the options: not the small screen's default) *)
let mixer_h_r = ref 300                    (* (this frame's: set as it begins) *)
let mixer_drag = ref None                  (* its edge being dragged: the press's y, the height then *)
let save_options_r : (st -> unit) ref = ref (fun _ -> ())     (* (save_options, defined later) *)
let mix_first = ref 0                      (* the first strip shown (the mixer scrolled sideways) *)
let vfirst = ref 0                         (* the first track shown (the tracks scrolled) *)
let strip_w = 92
let master_w = 230

let timeline_y () = Gui.menu_bar_height
let tracks_y () = timeline_y () + ruler_h + regions_h
let transport_y (ui : Gui.ui) = Gui.height ui - status_h - !mixer_h_r - transport_h
let mixer_y (ui : Gui.ui) = transport_y ui + transport_h

(* ---- times ---- *)
let time_text rate f =
  let s = float f /. float rate in
  let h = int_of_float (s /. 3600.) and m = int_of_float (Float.rem (s /. 60.) 60.) in
  let sec = Float.rem s 60. in
  if h > 0 then Printf.sprintf "%d:%02d:%06.3f" h m sec else Printf.sprintf "%d:%06.3f" m sec

let short_time rate f =
  let s = f / rate in
  if s >= 3600 then Printf.sprintf "%d:%02d:%02d" (s / 3600) (s / 60 mod 60) (s mod 60)
  else Printf.sprintf "%d:%02d" (s / 60) (s mod 60)

(* a ruler's step: the first of these (seconds) at least 90 pixels apart *)
let ruler_step rate zoom =
  let steps = [ 0.1; 0.25; 0.5; 1.; 2.; 5.; 10.; 15.; 30.; 60.; 120.; 300.; 600.; 900.; 1800.; 3600. ] in
  let px s = s *. float rate /. zoom in
  match List.find_opt (fun s -> px s >= 90.) steps with Some s -> s | None -> 3600.

(* ---- drawing helpers ---- *)
(* (a label: Liberation Sans when Gui has it, mynos-uqow step 2) *)
let text ?(bold = false) ?(c = c_text) (g : Gfx.t) x y s = ignore (Gfx.label ~bold g x y s c)

(* a click on a rectangle: released over it, and pressed in it too (a
   knob dragged and let go over a button does not press the button) *)
let clicked_in (ui : Gui.ui) x y w h =
  let px, py = ui.press in
  ui.clicked && Gui.hovered ui x y w h && px >= x && px < x + w && py >= y && py < y + h

(* a long list, as any list goes (the owner's, 2026-12-29): the wheel and
   the scroll bar move the view, whatever is chosen; the keys (Up, Down,
   Page Up, Page Down, Home, End) move the choice, the view following it
   only to keep it in sight. [top], [sel]: its first row shown, its chosen
   one (-1: none). The new ones, and the rows' width (the bar's room taken) *)
let long_list ?(keys = true) (ui : Gui.ui) ~x ~y ~w ~rowh ~rows ~n ~top ~sel =
  let h = rows * rowh in
  let last_top = max 0 (n - rows) in
  let sel0 = sel in
  let sel = if not keys || n = 0 then sel else List.fold_left (fun s k -> match k with
      | "\027[A" -> max 0 (s - 1) | "\027[B" -> min (n - 1) (s + 1)
      | "\027[5~" -> max 0 (s - rows) | "\027[6~" -> min (n - 1) (s + rows)
      | "\027[H" | "\027[1~" -> 0 | "\027[F" | "\027[4~" -> n - 1
      | _ -> s) sel ui.keys in
  let sel = if n = 0 then -1 else min sel (n - 1) in
  let top = if sel <> sel0 && sel >= 0 then (if sel < top then sel else if sel >= top + rows then sel - rows + 1 else top) else top in
  let top = if Gui.hovered ui x y w h && ui.wheel <> 0 then (let t = top + ui.wheel * 3 in ui.wheel <- 0; t) else top in
  let top = max 0 (min last_top top) in
  if n <= rows then (top, sel, w)
  else begin
    (* the bar: its thumb dragged, or a press on it going there *)
    let g = ui.Gui.g and bx = x + w - 10 in
    let th = max 24 (h * rows / n) in
    let px, py = ui.press in
    let held = ui.buttons land 1 <> 0 && px >= bx && px < bx + 10 && py >= y && py < y + h in
    let top = if held then max 0 (min last_top ((ui.my - y - th / 2) * last_top / max 1 (h - th))) else top in
    let ty = y + (h - th) * top / max 1 last_top in
    Gfx.fill g bx y 10 h c_panel;
    Gfx.fill g (bx + 2) ty 6 th (if held || Gui.hovered ui bx y 10 h then c_text else c_dim);
    if held then ui.clicked <- false;
    (top, sel, w - 12)
  end

(* a flat button of ours: [true] when clicked *)
let button ?(on = false) ?(on_colour = c_clip_head) (ui : Gui.ui) x y w h label =
  let hov = Gui.hovered ui x y w h in
  Gfx.fill ui.g x y w h (if on then on_colour else if hov then c_panel_hi else c_panel);
  Gfx.rect ui.g x y w h c_line;
  let tw = Gfx.label_width ~bold:on label in
  text ~bold:on ui.g (x + (w - tw) / 2) (y + (h - Gfx.char_h) / 2) label;
  clicked_in ui x y w h

(* a horizontal slider: its value in [lo, hi], changed while dragged *)
let slider (ui : Gui.ui) x y w ~lo ~hi ~centre v =
  let h = 10 in
  Gfx.fill ui.g x (y + 3) w 4 c_line;
  let px v = x + int_of_float ((v -. lo) /. (hi -. lo) *. float (w - 1)) in
  if centre then Gfx.fill ui.g (px ((lo +. hi) /. 2.)) (y + 1) 1 8 c_dim;
  Gfx.fill ui.g (px v - 3) y 7 h c_text;
  let px0, py0 = ui.press in
  if ui.buttons land 1 <> 0 && px0 >= x - 4 && px0 < x + w + 4 && py0 >= y - 2 && py0 < y + h + 2 then
    lo +. (hi -. lo) *. Float.max 0. (Float.min 1. (float (ui.mx - x) /. float (w - 1)))
  else v

let db_of g = if g <= 0. then neg_infinity else 20. *. log10 g
let gain_of_db d = 10. ** (d /. 20.)

(* a clip's volume line in its body (from [bt], [bh] high): +12 dB at the
   top, 0 dB a fifth down, -48 dB near the bottom, silence at it *)
let gain_line_y bt bh g =
  let pos = if g <= 0. then 0. else Float.max 0. (Float.min 1. ((db_of g +. 48.) /. 60.)) in
  bt + int_of_float (Float.round ((1. -. pos) *. float (bh - 1)))
let gain_of_line_y bt bh y =
  let pos = 1. -. float (y - bt) /. float (max 1 (bh - 1)) in
  if pos <= 0.005 then 0. else gain_of_db (Float.round ((Float.min 1. pos *. 60. -. 48.) *. 10.) /. 10.)

let frame_at st x = st.first + int_of_float (float (x - header_w) *. st.zoom)
let x_of st f = header_w + int_of_float (float (f - st.first) /. st.zoom)

(* time zoomed by [k] (below 1: in), the frame [anchor] staying at its
   pixel *)
let zoom_by st k anchor =
  let ax = x_of st anchor in
  st.zoom <- Float.max 0.5 (Float.min 1e6 (st.zoom *. k));
  st.first <- max 0 (anchor - int_of_float (float (ax - header_w) *. st.zoom))

let zoom_to st w a b =
  if b > a then begin
    st.zoom <- Float.max 0.5 (float (b - a) /. float (max 100 (w - header_w - 20)));
    st.first <- max 0 (a - int_of_float (10. *. st.zoom))
  end

let amp_by k = amp := Float.max 0.25 (Float.min 64. (!amp *. k))
let height_by d =
  track_h_r := max min_track_h (min 320 (!track_h_r + d));
  Hashtbl.filter_map_inplace (fun _ h -> Some (max min_track_h (min max_track_h (h + d)))) heights

(* ---- the transport, at the bottom ---- *)
let draw_transport ui st =
  let g = ui.Gui.g and w = Gui.width ui and y = transport_y ui in
  let p = project st in
  Gfx.fill g 0 y w transport_h c_panel;
  Gfx.fill g 0 y w 1 c_line;
  (* its top edge: dragged, the mixer's height (up: taller); under its
     least it becomes compact; a grip in the middle *)
  for k = 0 to 2 do Gfx.fill g (w / 2 - 12) (y + 2 + 2 * k) 24 1 c_dim done;
  let _, py = ui.press in
  (match !mixer_drag with
   | None when ui.buttons land 1 <> 0 && !mixer_shown && py >= y && py <= y + 6 -> mixer_drag := Some (py, !mixer_h_r)
   | Some (y0, h0) when ui.buttons land 1 <> 0 ->
     let want = h0 + (y0 - ui.my) in
     mixer_size := (if want >= mixer_full_min then want
                    else if want >= (mixer_full_min + mixer_compact_h) / 2 then mixer_full_min else mixer_compact_h);
     mixer_size_set := true;
     st.status <- (if !mixer_size < mixer_full_min then "The mixer: compact (drag its edge up for the full one)"
                   else Printf.sprintf "The mixer: %d pixels high" !mixer_size)
   | Some _ -> mixer_drag := None; !save_options_r st
   | None -> ());
  Gfx.fill g 0 (y + transport_h - 1) w 1 c_line;
  let by = y + 7 and bh = 30 in
  if button ui 10 by 40 bh "|<" then (if Play.playing st.player then (stop_play st; st.playhead <- 0; toggle_play st) else st.playhead <- 0);
  (* (recording: Stop ends it, mynos-dchy.79) *)
  let playing = Play.playing st.player || st.recording <> None in
  if button ~on:playing ~on_colour:c_solo ui 54 by 64 bh (if playing then "Stop" else "Play") then
    (if st.recording <> None then record_stop st else toggle_play st);
  Gfx.fill g 128 by 150 bh c_bg;
  Gfx.rect g 128 by 150 bh c_line;
  text ~bold:true ~c:c_play g 140 (by + 7) (time_text p.rate st.playhead);
  (* recording (Shift+R): red while it goes on *)
  let recording = st.recording <> None in
  if button ~on:recording ~on_colour:c_meter_clip ui 286 by 48 bh "Rec" then
    (if recording then record_stop st else record_start st);
  (match st.sel with
   | Some (a, b) -> text ~c:c_dim g 344 (by + 7) (Printf.sprintf "selection %s  (%s)" (time_text p.rate a) (time_text p.rate (b - a)))
   | None -> ());
  let zx = w - 130 in
  text ~c:c_dim g (zx - 46) (by + 7) "Zoom";
  if button ui zx by 30 bh "-" then zoom_by st 2. st.playhead;
  if button ui (zx + 34) by 30 bh "+" then zoom_by st 0.5 st.playhead;
  if button ui (zx + 68) by 52 bh "Fit" then zoom_to st w 0 (max 1 (length p));
  let ax = zx - 196 in
  (* snapping, ripple, ripple across all tracks *)
  let ex = ax - 236 in
  (* the grid: on or off, its tempo and meter (Enter sets them) *)
  let gx = ex - 222 in
  if button ~on:st.grid ui gx by 48 bh "Grid" then st.grid <- not st.grid;
  if st.grid then begin
    if ui.field <> 61 then st.tempo_text <- Printf.sprintf "%g" p.tempo;
    if ui.field <> 62 then st.meter_text <- Printf.sprintf "%d/%d" (fst p.meter) (snd p.meter);
    st.tempo_text <- Gui.text_field ui 61 (gx + 52) (by + 4) 58 st.tempo_text;
    text ~c:c_dim g (gx + 114) (by + 7) "BPM";
    st.meter_text <- Gui.text_field ui 62 (gx + 146) (by + 4) 46 st.meter_text;
    if List.mem "\r" ui.keys || List.mem "\n" ui.keys then begin
      (match ui.field with
       | 61 -> (match float_of_string_opt (String.trim st.tempo_text) with
           | Some t when t >= 20. && t <= 400. -> st.hist <- apply st.hist { (project st) with tempo = t }
           | _ -> st.status <- "A tempo from 20 to 400 BPM")
       | 62 -> (match String.split_on_char '/' (String.trim st.meter_text) with
           | [ a; b ] -> (match int_of_string_opt a, int_of_string_opt b with
               | Some a, Some b when a >= 1 && a <= 32 && List.mem b [ 1; 2; 4; 8; 16 ] -> st.hist <- apply st.hist { (project st) with meter = (a, b) }
               | _ -> st.status <- "A meter as 4/4, 3/4, 6/8...")
           | _ -> st.status <- "A meter as 4/4, 3/4, 6/8...")
       | _ -> ());
      if ui.field = 61 || ui.field = 62 then ui.field <- 0
    end
  end;
  if button ~on:st.snap ui ex by 52 bh "Snap" then st.snap <- not st.snap;
  if button ~on:st.ripple ui (ex + 56) by 64 bh "Ripple" then st.ripple <- not st.ripple;
  if button ~on:(st.ripple && st.ripple_all) ui (ex + 124) by 96 bh "All tracks" then
    (st.ripple_all <- not st.ripple_all; if st.ripple_all then st.ripple <- true);
  text ~c:c_dim g ax (by + 7) "Amp";
  if button ui (ax + 34) by 30 bh "-" then amp_by 0.5;
  if button ui (ax + 68) by 30 bh "+" then amp_by 2.;
  let at = if !amp >= 1. then Printf.sprintf "x%g" !amp else Printf.sprintf "/%g" (1. /. !amp) in
  text ~bold:true g (ax + 104) (by + 7) at

(* a level meter, vertical: [v] linear, -60 to 0 dB, coloured as meters
   are: green, yellow from -12 dB, red from -3 dB; the zones always shown,
   dim where unlit; the highest level of the last 1.5 s held as a line
   (each meter's own, by where it is drawn) *)
let meter_holds : (int * int, float * float) Hashtbl.t = Hashtbl.create 32
let dim c = let f k = ((c lsr k) land 0xFF) * 30 / 100 in (f 16 lsl 16) lor (f 8 lsl 8) lor f 0
let vmeter (g : Gfx.t) x y h v =
  let frac_of d = if d = neg_infinity then 0. else Float.max 0. (Float.min 1. ((d +. 60.) /. 60.)) in
  let colour di = if di >= -3. then c_meter_clip else if di >= -12. then c_meter_hot else c_meter_ok in
  let d = db_of v in
  let n = int_of_float (frac_of d *. float h) in
  for i = 0 to h - 1 do
    let di = -60. +. 60. *. float i /. float h in
    Gfx.fill g x (y + h - 1 - i) 5 1 (if i < n then colour di else dim (colour di))
  done;
  let now = Unix.gettimeofday () in
  let held, at = Option.value (Hashtbl.find_opt meter_holds (x, y)) ~default:(neg_infinity, 0.) in
  let held, at = if d >= held || now -. at > 1.5 then (d, now) else (held, at) in
  Hashtbl.replace meter_holds (x, y) (held, at);
  if held > -60. then begin
    let i = min (h - 1) (int_of_float (frac_of held *. float h)) in
    Gfx.fill g x (y + h - 1 - i) 5 2 (colour (-60. +. 60. *. float i /. float h))
  end

(* a fader: dB from -60 to +12 along [h] pixels (0 dB marked). Its knob
   alone takes the pointer (a press on its track no jump: the owner's,
   mynos-dchy.81): dragged, it moves as far as the pointer, a tenth as far
   with Shift held; a double click on it, 0 dB. The new value *)
let fader_drag : (int * int * int) option ref = ref None      (* the fader dragged (x, y), the pointer's y last *)
let fader (ui : Gui.ui) x y h d =
  let g = ui.Gui.g in
  let pos d = y + h - 1 - int_of_float ((Float.max (-60.) d +. 60.) /. 72. *. float (h - 1)) in
  Gfx.fill g (x + 11) y 4 h c_line;
  List.iter (fun m -> Gfx.fill g (x + 4) (pos m) 18 1 (if m = 0. then c_text else c_dim)) [ 12.; 6.; 0.; -6.; -12.; -24.; -48. ];
  let ky = pos d in
  Gfx.fill g x (ky - 6) 26 12 c_panel_hi;
  Gfx.rect g x (ky - 6) 26 12 c_text;
  Gfx.fill g (x + 3) ky 20 1 c_text;
  let px, py = ui.Gui.press in
  let on_knob = px >= x - 2 && px < x + 28 && py >= ky - 8 && py <= ky + 8 in
  let shift, _ = Gui.modifiers ui in
  match !fader_drag with
  | Some (fx, fy, last) when fx = x && fy = y ->
    if ui.Gui.buttons land 1 = 0 then (fader_drag := None; d)
    else begin
      fader_drag := Some (x, y, ui.Gui.my);
      let per_px = 72. /. float (max 1 (h - 1)) *. (if shift then 0.1 else 1.) in
      Float.max (-60.) (Float.min 12. (Float.max (-60.) d +. float (last - ui.Gui.my) *. per_px))
    end
  | _ ->
    if on_knob && ui.Gui.clicks = 2 && ui.Gui.clicked then 0.
    else begin
      if on_knob && ui.Gui.buttons land 1 <> 0 && !fader_drag = None then fader_drag := Some (x, y, ui.Gui.my);
      d
    end

let edit st f = st.hist <- apply st.hist (f (project st))

(* ---- effects in the mixer: a strip's inserts, "+ FX", the chosen one's
   settings in a panel ---- *)
(* chains ready made: effects with their settings (by number) *)
let presets = [
  ("Mastering", [ (Fx.Eq, [ (0, 4.); (1, 30.); (3, 0.7); (4, 0.); (8, 0.); (12, 0.); (16, 0.); (20, 0.) ]);
                  (Fx.Compressor, [ (0, -14.); (1, 2.); (2, 6.); (3, 30.); (4, 200.); (6, 1.) ]);
                  (Fx.Limiter, [ (0, -1.); (2, 80.); (3, 5.) ]) ]);
  ("Vocal", [ (Fx.Eq, [ (0, 4.); (1, 90.); (3, 0.7); (4, 2.); (5, 300.); (6, -2.); (7, 1.2);
                        (8, 2.); (9, 3000.); (10, 2.); (11, 1.); (12, 0.); (16, 0.); (20, 3.); (21, 10000.); (22, 2.) ]);
              (Fx.Compressor, [ (0, -20.); (1, 3.); (2, 6.); (3, 5.); (4, 100.); (5, 3.) ]) ]);
  ("Live recording", [ (Fx.Eq, [ (0, 4.); (1, 40.); (3, 0.7); (4, 2.); (5, 250.); (6, -1.5); (7, 1.);
                                 (8, 0.); (12, 0.); (16, 0.); (20, 0.) ]);
                       (Fx.Compressor, [ (0, -18.); (1, 1.5); (2, 10.); (3, 50.); (4, 400.); (6, 1.) ]);
                       (Fx.Limiter, [ (0, -1.) ]) ]) ]

(* the + FX menu, for a chain (a track's, or the master's) *)
let band_colours = [| 0xE8665E; 0xE8A23A; 0xD9CF45; 0x5CC27A; 0x58A9E8; 0xB57BE8 |]

let disc g cx cy rad c =
  for dy = - rad to rad do
    let hw = int_of_float (sqrt (float (rad * rad - dy * dy))) in
    Gfx.fill g (cx - hw) (cy + dy) (2 * hw + 1) 1 c
  done

(* the FX bank's returns ready made: a bus each, its effect wet only *)

(* a chain's window opened (or raised), an effect chosen there: set where
   those windows are (mynos-dchy.50) *)
let open_chain_r : (int option -> int option -> unit) ref = ref (fun _ _ -> ())
(* the settings panel's place in a chain's window: its top and height *)
let panel_box : (int * int) option ref = ref None

let open_fx_menu ?(return = false) ?send_from (ui : Gui.ui) st where =
  st.picker <- Some { pwhere = where; preturn = return; psend_from = send_from;
                      q = ""; f_format = ""; f_cat = ""; f_ch = ""; f_vendor = ""; psel = 0; ptop = 0 };
  ui.field <- 80;
  ui.clicked <- false

(* a chain's inserts in a strip: as many as [rows] (past them, a row that
   says how many more and shows the next), then + FX *)
(* a strip's FX button (the owner's, 2026-12-29): green while an effect of
   its chain is heard (not bypassed, the chain not off), grey else; it opens
   the chain's window *)
(* the chain window opened on its sends (a track's: to the returns; a
   return's: who sends it), set where those windows are *)
let open_sends_r : (int -> unit) ref = ref (fun _ -> ())

let fx_button ui st x y w h where (l : insert list) off =
  let live = not off && List.exists (fun e -> not e.bypass) l in
  if button ~on:live ~on_colour:c_solo ui x y w h "FX" then !open_chain_r where None

(* ---- mono or stereo along a track's chain (mynos-dchy.73), as the mix
   runs it: its clips stereo (a stereo clip played whole, a MIDI track's
   instrument) or mono; each insert's output: an effect that makes a mono
   signal stereo (a reverb, a chorus, a convolution, a ping-pong delay, a
   stereo cabinet, a plugin with one input and two outputs), one that sums stereo to mono
   (a plugin with one input; the cabinet, all wet). A stereo plugin: as it
   was heard last, else stereo ---- *)
let plugin_io key = match List.find_opt (fun (e : Clap.entry) -> e.key = key) (Clap.plugins ()) with
  | Some e -> Some (e.ins, e.outs) | None -> None

let clips_stereo st (t : track) =
  t.instr <> None
  || List.exists (fun c -> c.chan = 0 && (match Mutex.protect st.lock (fun () -> Hashtbl.find_opt st.sources c.source) with
      | Some s -> s.schannels > 1 | None -> false)) t.clips

(* the clips' and each insert's: (stereo, it sums a stereo input to mono) *)
let chain_channels st (t : track) =
  let heard = Mix.stereo_seen () in
  let src = clips_stereo st t in
  let stereo = ref src in
  let tags = List.map (fun (e : insert) ->
      let sums = ref false in
      if not e.bypass then begin
        if !stereo then
          (match e.kind with
           | Fx.Plugin k -> (match plugin_io k with Some (1, o) -> sums := true; stereo := o > 1 | _ -> ())
           | Fx.Cabinet "" when e.values.(3) >= 0.999 -> sums := true; stereo := false
           | _ -> ())
        else
          stereo := (match Fx.widens e.kind e.values ~plugin_io with
              | Some w -> w
              | None -> Option.value (Hashtbl.find_opt heard e.eid) ~default:true)
      end;
      (e.eid, (!stereo, !sums))) t.fx in
  (src, tags)

let draw_inserts ?(in_window = false) ?(first = 0) ui st x y w rows where (l : insert list) =
  let g = ui.Gui.g in
  (* (rows: a strip's 16 pixels; a chain window's 26, to take and drag) *)
  let rh = if in_window then 26 else 16 in
  let mid = (rh - 16) / 2 in
  let n = List.length l in
  (* (a window's list scrolls from [first]: all of it reached; a strip's
     shows the first ones and how many more) *)
  let shown = if in_window then min rows (n - first) else if n <= rows then n else rows - 1 in
  (* (a track's chain window: each row's output, mono or stereo) *)
  let chans = match where with
    | Some tid when in_window -> (match find_track (project st) tid with
        | Some t when not t.bus -> Some (snd (chain_channels st t)) | _ -> None)
    | _ -> None in
  List.iteri (fun i e ->
      if i >= first && i < first + shown then begin
        let yy = y + rh * (i - first) in
        let on = st.sel_fx = Some e.eid in
        let off = e.bypass || (match where with Some tid -> (match find_track (project st) tid with Some t -> t.fx_off | None -> false)
                                                | None -> (project st).master_fx_off) in
        Gfx.fill g x yy w (rh - 1) (if on then c_clip_head else c_bg);
        disc g (x + 6) (yy + rh / 2 - 1) (if in_window then 4 else 3) (if off then 0x4A525C else c_solo);
        Gfx.with_clip x yy (w - 4) (rh - 1) (fun () -> text ~c:(if off then c_dim else c_text) g (x + 14) (yy - 1 + mid) (Fx.name e.kind));
        (* (its dot clicked: bypassed or back) *)
        let dot = ui.clicked && Gui.hovered ui x yy 12 (rh - 1) && (let px, py = ui.press in px >= x && px < x + 12 && py >= yy && py < yy + rh - 1) in
        if dot then edit st (fun p -> toggle_bypass p e.eid);
        let tag_w = match chans with
          | Some cl ->
            (match List.assoc_opt e.eid cl with
             | Some (stereo, sums) ->
               let label, c, says =
                 if sums then ("to mono", 0xE8A040, Fx.name e.kind ^ ": it sums the stereo it gets to mono (one input)")
                 else if stereo then ("stereo", 0x7FC4E8, Fx.name e.kind ^ ": stereo after it (what follows runs on two channels)")
                 else ("mono", c_dim, Fx.name e.kind ^ ": mono after it (it runs on one channel)") in
               let lw = Gfx.label_width label in
               text ~c g (x + w - 4 - lw) (yy - 1 + mid) label;
               if Gui.hovered ui (x + w - 6 - lw) yy (lw + 4) (rh - 1) then st.status <- says;
               lw + 8
             | None -> 0)
          | None -> 0 in
        (* what it takes away, a bar at the row's right (12 dB the most) *)
        (match Hashtbl.find_opt st.gr e.eid with
         | Some d when d > 0.1 && not e.bypass ->
           let bw = max 1 (int_of_float (Float.min 1. (d /. 12.) *. 30.)) in
           Gfx.fill g (x + w - 2 - tag_w - bw) (yy + 4 + mid) bw 7 c_auto
         | _ -> ());
        (* a press on it: a click chooses it; dragged up or down, it moves in the chain *)
        let px, py = ui.press in
        let here = px >= x && px < x + w && py >= yy && py < yy + rh - 1 in
        let moved = abs (ui.my - py) > 5 in
        let k = first + max 0 (min (shown - 1) ((ui.my - y) / rh)) in
        (* (dragged: where it goes, a line; the row itself faded) *)
        if here && moved && ui.buttons land 1 <> 0 then begin
          Gfx.rect g x yy w (rh - 1) c_dim;
          Gfx.fill g x (if k > i then y + rh * (k - first) + rh - 2 else y + rh * (k - first) - 1) w 3 c_play;
          if in_window then st.status <- "Moving the effect: let go where it goes"
        end;
        if here && ui.clicked && not dot then begin
          if moved then (if k <> i then edit st (fun p -> move_effect p e.eid k))
          else if in_window then st.sel_fx <- (if on then None else Some e.eid)
          else !open_chain_r where (Some e.eid)
        end
      end)
    l;
  if not in_window && n > shown then begin
    let yy = y + rh * shown in
    let label = Printf.sprintf "+ %d more" (n - shown) in
    Gfx.fill g x yy w (rh - 1) c_bg;
    text ~c:c_dim g (x + 4) (yy - 1 + mid) label;
    (* (a click: the first not shown, and the panel's chain shows them all) *)
    if ui.clicked && Gui.hovered ui x yy w (rh - 1) then
      (match List.nth_opt l shown with
       | Some e -> if in_window then st.sel_fx <- Some e.eid else !open_chain_r where (Some e.eid)
       | None -> ())
  end;
  (* (a strip's: its chain's window; in that window, Add effect is above) *)
  let yy = y + rh * (if n > shown then shown + 1 else shown) in
  if not in_window && button ui x yy w 16 "FX" then !open_chain_r where None

(* a setting's slider: log or linear over its range *)
let param_slider ui x y w (q : Fx.param) v =
  let to_u v = if q.Fx.log then log (v /. q.Fx.lo) /. log (q.Fx.hi /. q.Fx.lo) else (v -. q.Fx.lo) /. (q.Fx.hi -. q.Fx.lo) in
  let of_u u = if q.Fx.log then q.Fx.lo *. ((q.Fx.hi /. q.Fx.lo) ** u) else q.Fx.lo +. u *. (q.Fx.hi -. q.Fx.lo) in
  let u = slider ui x y w ~lo:0. ~hi:1. ~centre:false (to_u v) in
  if u <> to_u v then of_u u else v

let value_text (q : Fx.param) v =
  if q.Fx.unit_ = "Hz" && v >= 1000. then Printf.sprintf "%.1f kHz" (v /. 1000.)
  else if q.Fx.unit_ = "" && q.Fx.hi <= 2. then Printf.sprintf "%.2f" v
  else Printf.sprintf "%.1f %s" v q.Fx.unit_

(* a knob (an encoder): a setting on a 270-degree arc, from its centre
   when it goes both ways (a gain); dragged up or down (200 pixels its
   range, Shift ten times finer), the wheel, a double click its default *)
let knob_drag : (int * int * int * float) option ref = ref None    (* x, y, the press, where it began *)

let knob (ui : Gui.ui) cx cy rad ?(colour = c_play) ?(from_low = false) (q : Fx.param) v =
  let g = ui.Gui.g in
  let to_u v = Float.max 0. (Float.min 1. (if q.Fx.log then log (v /. q.Fx.lo) /. log (q.Fx.hi /. q.Fx.lo) else (v -. q.Fx.lo) /. (q.Fx.hi -. q.Fx.lo))) in
  let of_u u = let u = Float.max 0. (Float.min 1. u) in if q.Fx.log then q.Fx.lo *. ((q.Fx.hi /. q.Fx.lo) ** u) else q.Fx.lo +. u *. (q.Fx.hi -. q.Fx.lo) in
  let u = to_u v in
  let ang u = Float.pi *. (1.25 -. 1.5 *. u) in                  (* 225 degrees (lowest) to -45 (highest) *)
  let pt a rr = (cx + int_of_float (Float.round (rr *. cos a)), cy - int_of_float (Float.round (rr *. sin a))) in
  disc g cx cy rad 0x14171B;
  let arc u0 u1 c =
    let steps = max 2 (int_of_float (Float.abs (u1 -. u0) *. 40.)) in
    for k = 0 to steps - 1 do
      let a0 = ang (u0 +. (u1 -. u0) *. float k /. float steps) and a1 = ang (u0 +. (u1 -. u0) *. float (k + 1) /. float steps) in
      List.iter (fun rr ->
          let x0, y0 = pt a0 rr and x1, y1 = pt a1 rr in Gfx.line g x0 y0 x1 y1 c)
        [ float rad -. 1.; float rad -. 2.; float rad -. 3. ]
    done in
  arc 0. 1. 0x3A424C;
  let bipolar = (not from_low) && (not q.Fx.log) && q.Fx.lo < 0. && q.Fx.hi > 0. in
  let u0 = if bipolar then to_u 0. else 0. in
  if Float.abs (u -. u0) > 0.002 then arc (Float.min u0 u) (Float.max u0 u) colour;
  let px, py = pt (ang u) (float rad -. 5.) in
  Gfx.line g cx cy px py c_text;
  Gfx.line g (cx + 1) cy (px + 1) py c_text;
  let hov = Gui.hovered ui (cx - rad) (cy - rad) (2 * rad) (2 * rad) in
  let (bx, by) = ui.press in
  let pressed_here = abs (bx - cx) <= rad && abs (by - cy) <= rad in
  if hov && ui.clicked && ui.clicks >= 2 then q.Fx.def
  else if ui.buttons land 1 <> 0 && pressed_here then begin
    let start = match !knob_drag with
      | Some (kx, ky, pr, u0) when kx = cx && ky = cy && pr = ui.presses -> u0
      | _ -> knob_drag := Some (cx, cy, ui.presses, u); u in
    let shift, _ = Gui.modifiers ui in
    let k = if shift then 2000. else 200. in
    let u' = start +. float (by - ui.my) /. k in
    if Float.abs (u' -. u) > 1e-9 then of_u u' else v
  end
  else if hov && ui.wheel <> 0 then begin
    let u' = u -. float ui.wheel *. 0.02 in
    ui.wheel <- 0;
    of_u u'
  end
  else v

(* a setting's value, short (under a knob) *)
let knob_text (q : Fx.param) v =
  if q.Fx.unit_ = "Hz" then (if v >= 1000. then Printf.sprintf "%.1fk" (v /. 1000.) else Printf.sprintf "%.0f Hz" v)
  else if q.Fx.unit_ = "dB" then Printf.sprintf "%+.1f dB" v
  else if q.Fx.unit_ = "ms" then (if v >= 100. then Printf.sprintf "%.0f ms" v else Printf.sprintf "%.1f ms" v)
  else if q.Fx.unit_ = "" && q.Fx.hi <= 2. then Printf.sprintf "%.2f" v
  else Printf.sprintf "%.1f%s" v q.Fx.unit_

let centred g cx y ?(c = c_text) s = text ~c g (cx - Gfx.label_width s / 2) y s

(* a channel's page's title: its name, its insert chain (a tab each: a
   click shows it), + to add one, and Sends (a track's: its send knobs).
   [current]: the insert shown, or None for the sends *)
let draw_chain_bar ?(right = 72) ui st x0 x1 y where current =
  let g = ui.Gui.g and p = project st in
  let owner, chain, has_sends = match where with
    | None -> ("Master", p.master_fx, false)
    | Some tid -> (match find_track p tid with Some t -> (t.name, t.fx, not t.bus) | None -> ("", [], false)) in
  text ~bold:true g (x0 + 10) (y + 6) (owner ^ ":");
  let start_x = x0 + 18 + Gfx.label_width (owner ^ ":") in
  (* room: up to the page's own buttons, less + and Sends *)
  let limit = x1 - right - 40 - 100 - (if has_sends then 80 else 0) in
  let label ie = let nm = Fx.name ie.kind in if String.length nm > 12 then String.sub nm 0 11 ^ "." else nm in
  let items = Array.of_list chain in
  let width i = Gfx.label_width (label items.(i)) + 12 + 16 + 14 in
  let off = chain_off p where in
  let n = Array.length items in
  (* the tabs shown: from [first], so that the one shown on the page is among them *)
  let cur_i = match current with Some e -> (let r = ref 0 in Array.iteri (fun i ie -> if ie.eid = e then r := i) items; !r) | None -> 0 in
  let fits a b = let w = ref 0 in for i = a to b do w := !w + width i done; start_x + 16 + !w <= limit in
  let first = ref 0 in
  while !first < cur_i && not (fits !first cur_i) do incr first done;
  let cx = ref start_x in
  if !first > 0 then (text ~c:c_dim g !cx (y + 6) "<"; cx := !cx + 16);
  let last = ref (!first - 1) in
  for i = !first to n - 1 do
    if !last = i - 1 && !cx + width i <= limit then begin
      let ie = items.(i) in
      let nm = label ie in
      let bw = Gfx.label_width nm + 12 + 14 in
      if i > !first then text ~c:c_dim g (!cx - 12) (y + 6) ">";
      (* its dot: on (green) or bypassed (grey), a click on it switches; the
         rest of the tab shows it *)
      let on_dot = Gui.hovered ui !cx (y + 4) 16 20 in
      let hov = Gui.hovered ui !cx (y + 4) bw 20 in
      let chosen = current = Some ie.eid in
      Gfx.fill g !cx (y + 4) bw 20 (if chosen then c_clip_head else if hov then c_panel_hi else c_panel);
      Gfx.rect g !cx (y + 4) bw 20 c_line;
      disc g (!cx + 9) (y + 14) 4 (if ie.bypass || off then 0x4A525C else c_solo);
      text ~bold:chosen ~c:(if ie.bypass || off then c_dim else c_text) g (!cx + 18) (y + 6) nm;
      if on_dot && clicked_in ui !cx (y + 4) 16 20 then edit st (fun p -> toggle_bypass p ie.eid)
      else if hov && clicked_in ui !cx (y + 4) bw 20 && not chosen then (st.sel_fx <- Some ie.eid; st.fx_page <- 0; st.sends_for <- None);
      cx := !cx + bw + 16;
      last := i
    end
  done;
  if !last < n - 1 then (text ~c:c_dim g (!cx - 6) (y + 6) (Printf.sprintf "+%d" (n - 1 - !last)); cx := !cx + 24);
  if button ui !cx (y + 4) 24 20 "+" then open_fx_menu ui st where;
  (* A/B: the whole chain bypassed (Shift+B), each insert keeping its own *)
  if chain <> [] && button ~on:off ~on_colour:c_mute ui (!cx + 34) (y + 4) 88 20 (if off then "B: all off" else "A/B") then
    edit st (fun p -> toggle_chain p where);
  if has_sends then
    if button ~on:(current = None) ui (!cx + 134) (y + 4) 64 20 "Sends" && current <> None then
      (st.sends_for <- where; st.sel_fx <- None)

(* a channel's page with no insert shown: its chain, its send knobs (a
   knob a FX return, off at the bottom; before or after its fader) *)
let draw_sends_panel ui st x0 x1 =
  match st.sends_for with
  | None -> ()
  | Some tid ->
    let p = project st in
    match find_track p tid with
    | None -> st.sends_for <- None
    | Some tr ->
      let y, h = match !panel_box with Some b -> b | None -> (mixer_y ui + 6, !mixer_h_r - 12) in
      let g = ui.Gui.g in
      let x0 = if x1 - x0 < 620 then max 6 (x1 - 720) else x0 in
      let w = x1 - x0 in
      Gfx.fill g x0 y w h c_panel_hi;
      Gfx.rect g x0 y w h c_line;
      (* (in a chain's window: its own title, the list beside it) *)
      if !panel_box = None then draw_chain_bar ui st x0 x1 y (Some tid) None
      else text ~bold:true g (x0 + 10) (y + 8) (tr.name ^ ": sends");
      if button ui (x1 - 64) (y + 4) 56 20 "Close" then st.sends_for <- None;
      let returns = List.filter (fun t -> t.bus) p.tracks in
      if tr.bus then text ~c:c_dim g (x0 + 10) (y + 44) "A return: what channels send it comes here."
      else if returns = [] then text ~c:c_dim g (x0 + 10) (y + 44) "No FX returns yet: Mix, Add FX return, or a chain's Add effect, Send to a new FX return"
      else begin
        text ~c:c_dim g (x0 + 10) (y + 36) "Sends to the FX returns. Post-fader: the track's fader moves what it sends; Pre-fader: it does not";
        let cw = 110 in
        List.iteri (fun k b ->
            let cx = x0 + 10 + k * cw + cw / 2 in
            if cx + cw / 2 < x1 then begin
              let cur = List.find_opt (fun sd -> sd.to_bus = b.tid) tr.sends in
              let lvl = match cur with Some sd -> sd.level | None -> 0. and pre = match cur with Some sd -> sd.pre | None -> false in
              let colour = band_colours.(k mod Array.length band_colours) in
              let top = y + 60 in
              let nm = if Gfx.label_width b.name > cw - 6 then String.sub b.name 0 ((cw - 6) / Gfx.char_w) else b.name in
              centred g cx top ~c:colour nm;
              let d = Float.max (-60.) (db_of lvl) in
              let q = { Fx.pname = "send"; lo = -60.; hi = 6.; def = 0.; unit_ = "dB"; log = false; stepped = false } in
              let d' = knob ui cx (top + 50) 26 ~from_low:true ~colour q d in
              if d' <> d then
                st.hist <- { st.hist with now = set_send ~pre st.hist.now tid b.tid (if d' <= -59.5 then 0. else gain_of_db d') };
              centred g cx (top + 80) (if lvl <= 0. then "off" else Printf.sprintf "%+.1f dB" (db_of lvl));
              (* (before or after the track's fader, whatever its level) *)
              if button ~on:pre ui (cx - 42) (top + 104) 84 20 (if pre then "Pre-fader" else "Post-fader") then
                edit st (fun p -> set_send ~pre:(not pre) p tid b.tid lvl)
            end)
          returns
      end

let lower = String.lowercase_ascii
let contains hay needle =
  let n = String.length needle and m = String.length hay in
  n = 0 || (let rec go i = i + n <= m && (String.sub hay i n = needle || go (i + 1)) in go 0)

(* ---- impulse responses: the made spaces, those that come with Euterpe
   (its package's irs/, CREDITS.txt naming each: file|name|kind|author|
   licence), the user's (~/.euterpe/irs) ---- *)
let ir_bundled_dirs = [ "/usr/local/pkg/euterpe/irs" ]
let ir_user_dir = Source.home ^ "/.euterpe/irs"

(* an IR file's length in seconds, from its header (WAV or FLAC) *)
let ir_length path =
  try
    In_channel.with_open_bin path (fun ic ->
        let len = In_channel.length ic in
        let head = really_input_string ic (Int64.to_int (Int64.min 65536L len)) in
        let b i = Char.code head.[i] in
        if String.length head > 26 && String.sub head 0 4 = "fLaC" then begin
          let rate = (b 18 lsl 12) lor (b 19 lsl 4) lor (b 20 lsr 4) in
          (* (36 bits: a float, past a 31-bit int) *)
          let total = float (b 21 land 0xF) *. 4294967296. +. float ((b 22 lsl 8) lor b 23) *. 65536. +. float ((b 24 lsl 8) lor b 25) in
          if rate > 0 then total /. float rate else 0.
        end else
          let size = len in
          let read o n = if o >= String.length head then "" else String.sub head o (min n (String.length head - o)) in
          match Wav.parse ~read ~size with
          | Ok i when i.Wav.rate > 0 -> float i.Wav.frames /. float i.Wav.rate
          | _ -> 0.)
  with _ -> 0.

let is_ir_file f = let l = String.lowercase_ascii f in Filename.check_suffix l ".wav" || Filename.check_suffix l ".flac"

let ir_library ?(cab = false) () =
  let made = if cab then Array.to_list (Array.mapi (fun i n ->
      { ipath = ""; imade = i; iname = n; ikind = "Made"; isource = "Euterpe (made from a speaker's curve)"; ilen = 0. }) Fx.cabinets)
    else Array.to_list (Array.mapi (fun i n ->
      { ipath = ""; imade = i; iname = n; ikind = "Made"; isource = "Euterpe (made, any size)"; ilen = 0. }) Conv.spaces) in
  let ir_bundled_dirs = if cab then [] else ir_bundled_dirs in
  let bundled = List.concat_map (fun d ->
      let credits = try In_channel.with_open_text (Filename.concat d "CREDITS.txt") In_channel.input_all
                        |> String.split_on_char '\n'
                        |> List.filter_map (fun l -> match String.split_on_char '|' l with
                            | f :: name :: kind :: author :: lic :: _ when String.length f > 0 && f.[0] <> '#' ->
                              Some (String.trim f, (String.trim name, String.trim kind, String.trim lic ^ " - " ^ String.trim author))
                            | _ -> None)
        with Sys_error _ -> [] in
      try Array.to_list (Sys.readdir d) |> List.sort compare |> List.filter is_ir_file |> List.map (fun f ->
          let path = Filename.concat d f in
          let name, kind, src = match List.assoc_opt f credits with
            | Some c -> c | None -> (Filename.remove_extension f, "", "Euterpe") in
          { ipath = path; imade = -1; iname = name; ikind = kind; isource = src; ilen = ir_length path })
      with Sys_error _ -> []) ir_bundled_dirs in
  let yours = try Array.to_list (Sys.readdir ir_user_dir) |> List.sort compare |> List.filter is_ir_file |> List.map (fun f ->
      let path = Filename.concat ir_user_dir f in
      { ipath = path; imade = -1; iname = Filename.remove_extension f; ikind = "Yours"; isource = path; ilen = ir_length path })
    with Sys_error _ -> [] in
  made @ bundled @ yours

let is_cabinet st eid = match find_effect (project st) eid with Some (_, { kind = Fx.Cabinet _; _ }) -> true | _ -> false
let open_ir_picker (ui : Gui.ui) st eid =
  st.ir_pick <- Some { ieid = eid; iq = ""; isel = 0; itop = 0; ilist = ir_library ~cab:(is_cabinet st eid) () };
  ui.field <- 81;
  ui.clicked <- false

(* what a convolution's response is now, said *)
let ir_now st eid =
  match find_effect (project st) eid with
  | Some (_, { kind = Fx.Convolution ""; values; _ }) ->
    Conv.spaces.(max 0 (min (Array.length Conv.spaces - 1) (int_of_float (Float.round values.(0))))) ^ " (made)"
  | Some (_, { kind = Fx.Cabinet ""; values; _ }) ->
    Fx.cabinets.(max 0 (min (Array.length Fx.cabinets - 1) (int_of_float (Float.round values.(0))))) ^ " (made)"
  | Some (_, { kind = (Fx.Convolution f | Fx.Cabinet f); _ }) ->
    (match List.find_opt (fun e -> e.ipath = f) (ir_library ()) with
     | Some e -> e.iname | None -> Filename.remove_extension (Filename.basename f))
  | _ -> ""

let draw_ir_picker ui st =
  match st.ir_pick with
  | None -> ()
  | Some pk ->
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let bw = min (w - 40) 860 and bh = min (h - 40) 560 in
    let x = (w - bw) / 2 and y = (h - bh) / 2 in
    Gfx.fill g (x + 4) (y + 4) bw bh 0x0A0C0E;
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    let cab = is_cabinet st pk.ieid in
    text ~bold:true g (x + 14) (y + 10) (if cab then "A cabinet (its impulse response)" else "A space for the convolution reverb");
    ui.field <- 81;
    text ~c:c_dim g (x + 14) (y + 39) "Search";
    let q = Gui.text_field ui 81 (x + 100) (y + 36) (bw - 114) pk.iq in
    if q <> pk.iq then (pk.iq <- q; pk.isel <- 0; pk.itop <- 0);
    let ql = lower (String.trim pk.iq) in
    let shown = Array.of_list (List.filter (fun e -> contains (lower (e.iname ^ " " ^ e.ikind ^ " " ^ e.isource)) ql) pk.ilist) in
    let n = Array.length shown + 1 in                         (* (the last row: another file) *)
    let ly = y + 68 and rowh = 22 in
    let rows = max 1 ((bh - 68 - 70) / rowh) in
    let cols = [| 12; 330; 450; 770 |] in
    Array.iteri (fun i hd -> text ~c:c_dim g (x + cols.(i)) ly hd) [| "Name"; "Kind"; "From (licence)"; "Length" |];
    let ly = ly + 20 in
    Gfx.fill g (x + 8) ly (bw - 16) (rows * rowh) c_bg;
    let top, sel, lw = long_list ui ~x:(x + 8) ~y:ly ~w:(bw - 16) ~rowh ~rows ~n ~top:pk.itop ~sel:pk.isel in
    pk.itop <- top; pk.isel <- sel;
    let chosen = ref None in
    for r = 0 to rows - 1 do
      let i = pk.itop + r in
      if i < n then begin
        let ry = ly + r * rowh in
        if i = pk.isel then Gfx.fill g (x + 8) ry lw rowh c_clip_head;
        let cell k s c = Gfx.with_clip (x + cols.(k)) ry ((if k + 1 < Array.length cols then cols.(k + 1) else bw - 10) - cols.(k) - 8) rowh
            (fun () -> text ~c g (x + cols.(k)) (ry + 2) s) in
        if i < Array.length shown then begin
          let e = shown.(i) in
          cell 0 e.iname c_text; cell 1 e.ikind (if e.ikind = "Made" then c_auto else c_dim); cell 2 e.isource c_dim;
          cell 3 (if e.ilen > 0. then Printf.sprintf "%.1f s" e.ilen else "") c_dim
        end else cell 0 "Another file..." c_dim;
        if clicked_in ui (x + 8) ry lw rowh then begin
          if ui.clicks >= 2 && pk.isel = i then chosen := Some i;
          pk.isel <- i
        end
      end
    done;
    let by = y + bh - 36 in
    text ~c:c_dim g (x + 14) (by - 22) ("Your own: WAV or FLAC files in " ^ ir_user_dir ^ " (or another file, anywhere)");
    if (button ui (x + bw - 196) by 86 26 "Use" || List.mem "\r" ui.keys || List.mem "\n" ui.keys) then chosen := Some pk.isel;
    if button ui (x + bw - 100) by 86 26 "Cancel" || List.mem "\027" ui.keys then (st.ir_pick <- None; ui.field <- 0)
    else match !chosen with
      | Some i when i < Array.length shown ->
        let e = shown.(i) in
        st.ir_pick <- None; ui.field <- 0;
        edit st (fun p ->
            let k f = if cab then Fx.Cabinet f else Fx.Convolution f in
            if e.ipath = "" then set_param (set_kind p pk.ieid (k "")) pk.ieid 0 (float e.imade)
            else set_kind p pk.ieid (k e.ipath));
        st.status <- (if cab then "The cabinet: " else "The reverb's space: ") ^ e.iname
      | Some _ ->
        st.ir_pick <- None; ui.field <- 0;
        st.ir_for <- Some pk.ieid;
        Gui.open_file_picker ~title:"An impulse response (WAV, FLAC)" ~dir:Source.home ~filter:is_ir_file 7
      | None -> ()

(* a denoiser's profile learned from the selection: what reaches it there
   (the track's clips through the inserts before it; the master's: the mix
   through those before it), 10 s at most *)
let learn_noise st eid =
  let p = project st in
  match st.sel, find_effect p eid with
  | Some (a, b), Some (where, _) when b - a >= Fx.dn_n ->
    let b = min b (a + 10 * p.rate) in
    let rec before = function [] -> [] | (e : insert) :: rest -> if e.eid = eid then [] else e :: before rest in
    let p' = match where with
      | None -> { p with master_fx = before p.master_fx; master_fx_off = false }
      | Some tid ->
        { p with master_fx = [];
                 tracks = List.filter_map (fun t ->
                     if t.tid = tid then Some { t with fx = before t.fx; sends = []; volume = 1.; pan = 0.; mute = false; solo = false; auto = [] }
                     else None) p.tracks } in
    let out = Array.make (2 * (b - a)) 0. in
    Mix.render ~master:1. ~st:(Mix.state p.rate) p' (reader st) a (b - a) out;
    (match Fx.learn_profile out (b - a) with
     | Some pr -> Fx.set_profile eid pr;
       st.status <- Printf.sprintf "Noise learned from %.2f s" (float (b - a) /. float p.rate)
     | None -> st.status <- "Too short to learn from")
  | Some _, Some _ -> st.status <- "Select at least 0.05 s of the noise alone"
  | None, _ -> st.status <- "Select a stretch of the noise alone (a pause) first"
  | _, None -> ()

let curve_side = 326                      (* a dynamics panel's curve and meter, at its left *)
let dyn_w = 660                           (* its width *)
(* ---- chains and presets of yours: files of Project.chain_to_string ---- *)
let chains_dir = Source.home ^ "/.euterpe/chains"
let presets_dir = Source.home ^ "/.euterpe/presets"
let file_name s = String.map (fun c -> if c = '/' || c = '\\' || Char.code c < 32 then '-' else c) (String.trim s)
let preset_dir k = Filename.concat presets_dir (file_name (Fx.key k))
let mkdirs d = List.iter (fun d -> try Unix.mkdir d 0o755 with Unix.Unix_error _ -> ())
    [ (Source.home ^ "/.euterpe"); Filename.dirname d; d ]
let files_in d = try Array.to_list (Sys.readdir d) |> List.filter (fun f -> Filename.check_suffix f ".chain") |> List.sort compare
                     |> List.map (fun f -> (Filename.chop_suffix f ".chain", Filename.concat d f)) with Sys_error _ -> []
let read_chain path = match In_channel.with_open_bin path In_channel.input_all with
  | text -> (try Some (Project.chain_of_string text) with _ -> None)
  | exception Sys_error _ -> None
let saved_of_insert (e : insert) =
  { Project.skind = e.kind; svalues = Array.copy e.values; sbypass = e.bypass;
    sstate = (match e.kind with
        | Fx.Plugin _ -> Clap.current_state e.eid
        | Fx.Denoise -> Option.map Fx.profile_to_string (Fx.profile e.eid)
        | _ -> None) }
(* a saved state given to an insert: a denoiser's profile, a plugin's state *)
let give_state eid s = match Fx.profile_of_string s with
  | Some p -> Fx.set_profile eid p
  | None -> Clap.set_state eid s
let write_chain path l =
  try Out_channel.with_open_bin path (fun oc -> output_string oc (Project.chain_to_string l)); true with Sys_error _ -> false

(* a dynamics knob's colour, as the part of the curve it moves *)
let pc_thr = 0xF5D04A and pc_ratio = 0x4FC3F7 and pc_knee = 0xBA8CF0 and pc_gain = 0x6CD48A and pc_range = 0xF07878
let pc_flat = 0xB8C0C8
let band_colour = [| 0xF07878; 0x6CD48A; 0x4FC3F7 |]   (* a multiband's low, mid, high *)
let param_colour k i = match k, i with
  | (Fx.Compressor | Fx.Gate | Fx.Limiter), 0 | Fx.DeEsser, 1 -> Some pc_thr
  | Fx.Compressor, 1 -> Some pc_ratio
  | Fx.Compressor, 2 -> Some pc_knee
  | Fx.Compressor, 5 | Fx.Limiter, 1 | Fx.Maximizer, 0 -> Some pc_gain
  | Fx.Maximizer, 1 -> Some pc_thr
  | Fx.DeEsser, 2 -> Some pc_range
  | Fx.Multiband, i when i >= 2 && i <= 16 -> Some band_colour.((i - 2) / 5)
  | Fx.Imager, i when i >= 2 && i <= 4 -> Some band_colour.(i - 2)
  | _ -> None
let curve_drag : int option ref = ref None
(* a multiband's band shown (its knobs), by its insert *)
let mb_band : (int, int) Hashtbl.t = Hashtbl.create 4
(* a frequency strip of three bands (20 Hz to 20 kHz): their regions in
   their colours, [draw] the rest of each; the crossovers dragged
   ([set_f] 0 or 1), a band pressed ([press_band]) or dragged up and down
   ([drag_band]) *)
let band_strip (ui : Gui.ui) ~bx ~by ~bw ~bh ~f1 ~f2 ~set_f ~draw ~press_band ~drag_band ~hint =
  let g = ui.Gui.g in
  let lf = log 20. and hf = log 20000. in
  let fx f = bx + int_of_float (Float.round ((log f -. lf) /. (hf -. lf) *. float (bw - 1))) in
  let ffx x = exp (lf +. float (x - bx) /. float (bw - 1) *. (hf -. lf)) in
  let xs = [| bx; fx f1; fx f2; bx + bw |] in
  Gfx.fill g bx by bw bh c_bg;
  for b = 0 to 2 do
    let a = xs.(b) and z = xs.(b + 1) in
    if z > a then begin
      let c = band_colour.(b) in
      let dim = ((c lsr 16) land 255 / 5) lsl 16 lor (((c lsr 8) land 255 / 5) lsl 8) lor (c land 255 / 5) in
      Gfx.fill g a by (z - a) bh dim;
      draw b a z by
    end
  done;
  List.iter (fun f -> let x = fx f in Gfx.fill g x (by + bh) 1 4 c_dim;
              centred g x (by + bh + 4) ~c:c_dim (if f >= 1000. then Printf.sprintf "%.0fk" (f /. 1000.) else Printf.sprintf "%.0f" f))
    [ 100.; 1000.; 10000. ];
  Gfx.fill g (xs.(1) - 1) by 3 bh c_text; Gfx.fill g (xs.(2) - 1) by 3 bh c_text;
  Gfx.rect g bx by bw bh c_line;
  centred g (bx + bw / 2) (by + bh + 20) ~c:c_dim hint;
  let (qx, qy) = ui.press in
  let inside x yy = x >= bx && x < bx + bw && yy >= by && yy < by + bh in
  if ui.buttons land 1 <> 0 && inside qx qy then begin
    let band_of x = if x < xs.(1) then 0 else if x < xs.(2) then 1 else 2 in
    let mode = match !curve_drag with
      | Some m -> m
      | None ->
        let m = if abs (qx - xs.(1)) <= 5 then 10 else if abs (qx - xs.(2)) <= 5 then 11
          else (press_band (band_of qx); 12 + band_of qx) in
        curve_drag := Some m; m in
    let f = ffx (max bx (min (bx + bw - 1) ui.mx)) in
    let f = if f >= 1000. then Float.round (f /. 50.) *. 50. else Float.round (f /. 5.) *. 5. in
    (match mode, drag_band with
     | 10, _ -> set_f 0 f
     | 11, _ -> set_f 1 f
     | m, Some d when m >= 12 -> d (m - 12) ui.my
     | _ -> ())
  end
  else if ui.buttons land 1 = 0 then curve_drag := None

(* the params a panel shows: a multiband's chosen band's, its solo and crossovers *)
let shown_params eid k n =
  match k with
  | Fx.Multiband ->
    let b = Option.value (Hashtbl.find_opt mb_band eid) ~default:1 in
    Array.of_list (List.init 5 (fun j -> 2 + 5 * b + j) @ [ 17; 0; 1 ])
  | Fx.Imager -> [| 2; 3; 4; 0; 1 |]
  | _ -> Array.init n Fun.id   (* what a drag on a curve moves: 0 the threshold, 1 the ratio, 2 the ceiling *)
let draw_fx_panel ui st x0 x1 =
  (* the analyser listens to the EQ shown *)
  Atomic.set Mix.tap_eid (match st.sel_fx with
      | Some eid when st.rta_on -> (match find_effect (project st) eid with Some (_, e) when e.kind = Fx.Eq -> eid | _ -> -1)
      | _ -> -1);
  match st.sel_fx with
  | None -> draw_sends_panel ui st x0 x1
  | Some eid ->
    match find_effect (project st) eid with
    | None -> st.sel_fx <- None
    | Some (where, e) ->
      let y, h = match !panel_box with Some b -> b | None -> (mixer_y ui + 6, !mixer_h_r - 12) in
      let g = ui.Gui.g in
      let x0 = if x1 - x0 < 520 then max 6 (x1 - 620) else x0 in
      (* (the dynamics: as wide as their curve, meter and knobs) *)
      (* (built-in effects but the EQ: as wide as their knobs, or their
         curve, meter and knobs; the header's buttons at least) *)
      let x1 = match e.kind with
        | Fx.Eq | Fx.Plugin _ -> x1
        | k when Fx.has_curve k || k = Fx.Multiband || k = Fx.Imager -> min x1 (x0 + dyn_w)
        | (Fx.Convolution _ | Fx.Cabinet _ | Fx.Denoise) as k -> min x1 (x0 + max 860 (20 + 96 * List.length (Fx.params k)))   (* (its file's or Learn button) *)
        | k -> min x1 (x0 + max dyn_w (20 + 96 * List.length (Fx.params k))) in
      let w = x1 - x0 in
      Gfx.fill g x0 y w h c_panel_hi;
      Gfx.rect g x0 y w h c_line;
      let p = project st in
      (* (the chain's room: up to this page's buttons on the right) *)
      let right = match e.kind with
        | Fx.Eq -> 384
        | Fx.Convolution "" | Fx.Cabinet "" | Fx.Denoise -> 424
        | Fx.Convolution _ | Fx.Cabinet _ -> 566
        | Fx.Multiband | Fx.Imager -> 240    (* (a band's knobs: no pages) *)
        | Fx.Plugin _ -> if List.length (Fx.params e.kind) > 8 then 470 else 330
        | _ -> if List.length (Fx.params e.kind) > 8 then 384 else 240 in
      (* (in a chain's window the list is beside it: the effect's name only, mynos-dchy.55) *)
      if !panel_box = None then draw_chain_bar ~right ui st x0 x1 y where (Some eid)
      else text ~bold:true g (x0 + 10) (y + 8) (Fx.name e.kind);
      (* a plugin's own window (through X: claphost and lv2host, mynos-coe7) *)
      (match e.kind with
       | Fx.Plugin key ->
         let on = Clap.window_is_open eid in
         if button ~on ui (x1 - 326) (y + 4) 84 20 (if on then "Window x" else "Window") then begin
           if on then (Clap.window_close eid; st.status <- Fx.name e.kind ^ ": its window closed")
           else begin
             st.status <- Fx.name e.kind ^ ": opening its window...";
             match Clap.window_open eid key e.values with
             | Ok () -> st.status <- Fx.name e.kind ^ ": its window open"
             | Error why -> st.status <- Fx.name e.kind ^ ": " ^ why
           end
         end
       | _ -> ());
      if button ~on:e.bypass ~on_colour:c_mute ui (x1 - 236) (y + 4) 80 20 "Bypass" then edit st (fun p -> toggle_bypass p eid);
      if button ui (x1 - 150) (y + 4) 80 20 "Remove" then (edit st (fun p -> remove_effect p eid); st.sel_fx <- None);
      if button ui (x1 - 64) (y + 4) 56 20 "Close" then st.sel_fx <- None;
      let params = Array.of_list (Fx.params e.kind) in
      (* automated settings: their values at the playhead; one moved, a point there *)
      let lanes = match where with Some tid -> (match find_track p tid with Some t -> t.auto | None -> []) | None -> [] in
      let auto_of i = List.find_opt (fun a -> a.target = Param (eid, i)) lanes in
      let e = { e with values = Array.mapi (fun i v -> match auto_of i with Some a -> value_at a.points st.playhead | None -> v) e.values } in
      if List.exists (fun a -> match a.target with Param (x, _) -> x = eid | _ -> false) lanes then
        text ~c:c_auto g (x1 - 420) (y + 6) "automated: at the playhead";
      let set i v =
        st.hist <- { st.hist with now = (match auto_of i, where with
            | Some _, Some tid -> set_point st.hist.now tid (Param (eid, i)) st.playhead v
            | _ -> set_param st.hist.now eid i v) } in
      if e.kind = Fx.Eq then begin
        let rate = float p.rate in
        if button ~on:st.rta_on ui (x1 - 300) (y + 4) 56 20 "RTA" then st.rta_on <- not st.rta_on;
        if where <> None && button ~on:st.mask_on ui (x1 - 384) (y + 4) 78 20 "Masking" then st.mask_on <- not st.mask_on;
        (* the graph: 20 Hz to 20 kHz across, -18 to +18 dB up; the bands' rows at its right *)
        let rw = 6 * 70 + 6 in
        let gx = x0 + 10 and gy = y + 30 and gw = max 280 (w - 30 - rw) and gh = h - 36 in
        let fmin = 20. and fmax = 20000. in
        let x_of_f f = gx + int_of_float (Float.log (f /. fmin) /. Float.log (fmax /. fmin) *. float (gw - 1)) in
        let f_of_x x = fmin *. ((fmax /. fmin) ** Float.max 0. (Float.min 1. (float (x - gx) /. float (gw - 1)))) in
        let half = gh / 2 - 8 in
        let y_of_db d = gy + gh / 2 - int_of_float (Float.max (-18.) (Float.min 18. d) /. 18. *. float half) in
        let db_of_y yy = Float.max (-18.) (Float.min 18. (float (gy + gh / 2 - yy) /. float half *. 18.)) in
        Gfx.fill g gx gy gw gh 0x14171B;
        (* masking: the other tracks' spectra behind (the loudest of them a
           band), this one's a line, the bands where it and another are both
           loud and within 6 dB lit at the foot; the track it meets most *)
        (match where with
         | Some tid when st.mask_on ->
           let lvl_y d f = let tilt = 4.5 *. Float.log2 (f /. 1000.) in
             gy + gh - 1 - int_of_float (Float.max 0. (Float.min 1. ((d +. tilt +. 90.) /. 90.)) *. float (gh - 1)) in
           let mine = Mix.take_spectrum tid in
           let others = List.filter_map (fun (t : track) ->
               if t.tid = tid || t.bus || t.mute then None
               else Option.map (fun b -> (t.name, b)) (Mix.take_spectrum t.tid)) p.tracks in
           let nb = Mix.spec_bands in
           let bx k = x_of_f (Float.max fmin (Mix.band_hz k /. (2. ** (1. /. 12.)))) and bx1 k = x_of_f (Float.min fmax (Mix.band_hz k *. (2. ** (1. /. 12.)))) in
           let loudest = Array.init nb (fun k -> List.fold_left (fun m (_, b) -> Float.max m b.(k)) (-200.) others) in
           for k = 0 to nb - 1 do
             let f = Mix.band_hz k in
             if f >= fmin && f <= fmax && loudest.(k) > -100. then begin
               let yy = lvl_y loudest.(k) f in
               Gfx.fill g (bx k) yy (max 1 (bx1 k - bx k)) (gy + gh - yy) 0x26313B
             end
           done;
           (match mine with
            | Some b ->
              let prev = ref None in
              for k = 0 to nb - 1 do
                let f = Mix.band_hz k in
                if f >= fmin && f <= fmax then begin
                  let x = (bx k + bx1 k) / 2 and yy = lvl_y b.(k) f in
                  (match !prev with Some (px, py) -> Gfx.line g px py x yy c_play; Gfx.line g px (py + 1) x (yy + 1) c_play | None -> ());
                  prev := Some (x, yy)
                end
              done;
              (* the clashes: both above -60 dBFS, within 6 dB *)
              let score = Hashtbl.create 4 in
              for k = 0 to nb - 1 do
                let f = Mix.band_hz k in
                if f >= fmin && f <= fmax && b.(k) > -60. then
                  List.iter (fun (name, o) ->
                      if o.(k) > -60. && Float.abs (o.(k) -. b.(k)) < 6. then begin
                        Gfx.fill g (bx k) (gy + gh - 7) (max 1 (bx1 k - bx k)) 6 c_mute;
                        let lo, hi, sc = Option.value (Hashtbl.find_opt score name) ~default:(f, f, 0.) in
                        Hashtbl.replace score name (Float.min lo f, Float.max hi f, sc +. 6. -. Float.abs (o.(k) -. b.(k)))
                      end) others
              done;
              let top = Hashtbl.fold (fun name (lo, hi, sc) best -> match best with
                  | Some (_, _, _, s) when s >= sc -> best | _ -> Some (name, lo, hi, sc)) score None in
              let hz f = if f >= 1000. then Printf.sprintf "%.1f kHz" (f /. 1000.) else Printf.sprintf "%.0f Hz" f in
              text ~c:(if top = None then c_dim else c_mute) g (gx + 8) (gy + 22)
                (match top with
                 | Some (name, lo, hi, _) -> Printf.sprintf "Meets %s most, %s to %s (red at the foot: both loud, within 6 dB)" name (hz lo) (hz hi)
                 | None -> if others = [] then "Masking: play, to see the other tracks" else "Masking: no clash now")
            | None -> text ~c:c_dim g (gx + 8) (gy + 22) "Masking: play, to see the tracks")
         | _ -> ());
        (* the analyser: the EQ's output filled, its input a line; -90 to 0 dBFS
           the height, tilted 4.5 dB an octave about 1 kHz (music about flat) *)
        if st.rta_on then begin
          if Array.length st.rta_post <> gw then (st.rta_post <- Array.make gw (-200.); st.rta_pre <- Array.make gw (-200.));
          let nfft = 4096 in
          if Array.length st.rta_map <> gw then
            (* a pixel's bins: the strongest of those under it, or between two the line; tilted *)
            st.rta_map <- Array.init gw (fun i ->
                let f0 = f_of_x (gx + i) and f1 = f_of_x (gx + i + 1) in
                let b0 = f0 *. float nfft /. rate and b1 = f1 *. float nfft /. rate in
                let tilt = 4.5 *. Float.log2 (Float.sqrt (f0 *. f1) /. 1000.) in
                if b1 -. b0 < 1. then (int_of_float b0, -1, tilt, b0 -. Float.of_int (int_of_float b0))
                else (int_of_float b0, min (nfft / 2) (int_of_float b1), tilt, 0.));
          (* (twelve times a second at most: between, as it was) *)
          let now = Unix.gettimeofday () in
          if now -. st.rta_at >= 0.08 then begin
            let dt = Float.min 0.5 (now -. st.rta_at) in
            st.rta_at <- now;
            let pre = Array.make nfft 0. and post = Array.make nfft 0. in
            let wr = Mix.tap_read nfft pre post in
            let fresh = wr <> st.rta_seen in
            st.rta_seen <- wr;
            let d = Array.make (nfft / 2 + 1) (-200.) in
            let fold shown x =
              if fresh then Spectrum.db_into x d;
              let fall = 20. *. dt in                      (* falling 20 dB a second *)
              for i = 0 to gw - 1 do
                let old = shown.(i) -. fall in
                shown.(i) <-
                  (if not fresh then old
                   else begin
                     let k0, k1, tilt, t = st.rta_map.(i) in
                     let v =
                       if k1 < 0 then (if k0 + 1 <= nfft / 2 then d.(k0) *. (1. -. t) +. d.(k0 + 1) *. t else -200.)
                       else begin
                         let m = ref (-200.) in
                         for k = k0 to k1 do if d.(k) > !m then m := d.(k) done;
                         !m
                       end in
                     Float.max (v +. tilt) old
                   end)
              done in
            fold st.rta_pre pre;
            fold st.rta_post post
          end;
          let y_rta v = gy + gh - 1 - int_of_float (Float.max 0. (Float.min 1. ((v +. 90.) /. 90.)) *. float (gh - 1)) in
          let prev = ref (-1) in
          for i = 0 to gw - 1 do
            let yy = y_rta st.rta_post.(i) in
            if yy < gy + gh - 1 then begin
              Gfx.fill g (gx + i) yy 1 (gy + gh - yy) 0x1E3644;
              Gfx.fill g (gx + i) yy 1 1 0x3E7590
            end;
            let yp = y_rta st.rta_pre.(i) in
            if !prev >= 0 && yp < gy + gh - 1 then Gfx.line g (gx + i - 1) !prev (gx + i) yp 0x56606A;
            prev := yp
          done
        end;
        (* the grid *)
        List.iter (fun db ->
            let yy = y_of_db db in
            Gfx.fill g gx yy gw 1 (if db = 0. then 0x4A525C else 0x2A3038);
            if db <> 0. then text ~c:c_dim g (gx + 3) (yy - 15) (Printf.sprintf "%+.0f" db))
          [ -12.; -6.; 0.; 6.; 12. ];
        List.iter (fun (f, l) ->
            let xx = x_of_f f in
            Gfx.fill g xx gy 1 gh 0x2A3038;
            text ~c:c_dim g (xx + 3) (gy + gh - 17) l)
          [ (50., "50"); (100., "100"); (200., "200"); (500., "500"); (1000., "1k"); (2000., "2k"); (5000., "5k"); (10000., "10k") ];
        Gfx.rect g gx gy gw gh c_line;
        let qs = Array.init Fx.eq_bands (fun b ->
            let q = Fx.bq () in
            if e.values.(4 * b) >= 0.5 then Fx.design q rate e.values.(4 * b) e.values.(4 * b + 1) e.values.(4 * b + 2) e.values.(4 * b + 3);
            q) in
        (* the chosen band's own curve, faint; then all together *)
        let sb = st.eq_band in
        if e.values.(4 * sb) >= 0.5 then begin
          let prev = ref None in
          for i = 0 to gw - 1 do
            let yy = y_of_db (Fx.response qs.(sb) rate (f_of_x (gx + i))) in
            (match !prev with Some py -> Gfx.line g (gx + i - 1) py (gx + i) yy (band_colours.(sb) land 0x7F7F7F) | None -> ());
            prev := Some yy
          done
        end;
        let prev = ref None in
        for i = 0 to gw - 1 do
          let f = f_of_x (gx + i) in
          let db = Array.fold_left (fun acc q -> acc +. Fx.response q rate f) 0. qs in
          let yy = y_of_db db in
          (match !prev with
           | Some py -> Gfx.line g (gx + i - 1) py (gx + i) yy c_text; Gfx.line g (gx + i - 1) (py + 1) (gx + i) (yy + 1) c_text
           | None -> ());
          prev := Some yy
        done;
        (* the bands' dots: at their frequency and gain (the passes at 0 dB) *)
        let dot b =
          let t = e.values.(4 * b) in
          if t < 0.5 then None
          else Some (x_of_f e.values.(4 * b + 1), if t >= 3.5 then y_of_db 0. else y_of_db e.values.(4 * b + 2)) in
        let near_dot mx my =
          let best = ref None in
          for b = 0 to Fx.eq_bands - 1 do
            match dot b with
            | Some (dx, dy) ->
              let d2 = (dx - mx) * (dx - mx) + (dy - my) * (dy - my) in
              (match !best with Some (_, d) when d <= d2 -> () | _ -> if d2 <= 100 then best := Some (b, d2))
            | None -> ()
          done;
          Option.map fst !best in
        let in_graph x yy = x >= gx && x < gx + gw && yy >= gy && yy < gy + gh in
        let px, py = ui.press in
        if ui.presses <> st.eq_presses then begin
          st.eq_presses <- ui.presses;
          if in_graph px py then
            match near_dot px py with
            | Some b -> st.eq_drag <- Some (b, false); st.eq_band <- b
            | None when ui.clicks >= 2 ->
              (* a double click: a band where it was (the first one off), a peak *)
              (match List.find_opt (fun b -> e.values.(4 * b) < 0.5) (List.init Fx.eq_bands Fun.id) with
               | Some b ->
                 edit st (fun p -> set_param (set_param (set_param (set_param p eid (4 * b) 2.) eid (4 * b + 1) (f_of_x px)) eid (4 * b + 2) (db_of_y py)) eid (4 * b + 3) 1.);
                 st.eq_band <- b
               | None -> st.status <- "All six bands are in use")
            | None -> ()
        end;
        (match st.eq_drag with
         | Some (b, pushed) when ui.buttons land 1 <> 0 ->
           if pushed || abs (ui.mx - px) > 1 || abs (ui.my - py) > 1 then begin
             (* (one undo step the whole drag) *)
             if not pushed then (st.hist <- apply st.hist { (project st) with next = (project st).next }; st.eq_drag <- Some (b, true));
             set (4 * b + 1) (f_of_x ui.mx);
             let t = e.values.(4 * b) in
             if t >= 0.5 && t < 3.5 then set (4 * b + 2) (db_of_y ui.my)
           end
         | Some _ -> st.eq_drag <- None
         | None -> ());
        (* the wheel over the graph: the Q of the band under it (or the chosen one) *)
        if ui.wheel <> 0 && in_graph ui.mx ui.my then begin
          let b = match near_dot ui.mx ui.my with Some b -> b | None -> st.eq_band in
          if e.values.(4 * b) >= 0.5 then begin
            let q = params.(4 * b + 3) in
            let v = Float.max q.Fx.lo (Float.min q.Fx.hi (e.values.(4 * b + 3) *. (1.15 ** float (- ui.wheel)))) in
            edit st (fun p -> set_param p eid (4 * b + 3) v);
            st.eq_band <- b
          end;
          ui.wheel <- 0
        end;
        let hovered = match st.eq_drag with Some (b, _) -> Some b | None -> if in_graph ui.mx ui.my then near_dot ui.mx ui.my else None in
        for b = 0 to Fx.eq_bands - 1 do
          match dot b with
          | Some (dx, dy) ->
            if b = st.eq_band || hovered = Some b then disc g dx dy 9 c_text;
            disc g dx dy 7 band_colours.(b);
            text ~bold:true ~c:0x101010 g (dx - Gfx.char_w / 2) (dy - Gfx.char_h / 2) (string_of_int (b + 1));
            (* the right button on a dot: the band off *)
            if Gui.right_clicked ui (dx - 8) (dy - 8) 17 17 then edit st (fun p -> set_param p eid (4 * b) 0.)
          | None -> ()
        done;
        (* what the pointer is on, said in the graph's corner *)
        let info = match hovered with
          | Some b ->
            let t = int_of_float e.values.(4 * b) in
            Printf.sprintf "%d  %s  %s%s  Q %.2f" (b + 1) Fx.eq_band_types.(t) (value_text params.(4 * b + 1) e.values.(4 * b + 1))
              (if t >= 4 then "" else "  " ^ value_text params.(4 * b + 2) e.values.(4 * b + 2)) e.values.(4 * b + 3)
          | None -> "drag a dot; wheel: Q; double click: a band; right button: off" in
        text ~c:(match hovered with Some b -> band_colours.(b) | None -> c_dim) g (gx + gw - 8 - Gfx.label_width info) (gy + 4) info;
        (* the rows: a band each, its number (chosen), type (a click: the next), frequency, gain, Q *)
        (* a band a column: its number (a click chooses it), its type (a
           click: the next), then knobs: frequency, gain, Q *)
        let bx = gx + gw + 8 in
        let short = [| "off"; "lo shelf"; "peak"; "hi shelf"; "hi pass"; "lo pass" |] in
        for b = 0 to Fx.eq_bands - 1 do
          let cx0 = bx + b * 70 in
          let cx = cx0 + 34 in
          let t = int_of_float e.values.(4 * b) in
          if b = st.eq_band then Gfx.fill g cx0 (y + 26) 68 (h - 28) 0x2E343C;
          Gfx.fill g (cx0 + 2) (y + 30) 64 14 (if t > 0 then band_colours.(b) else c_line);
          centred g cx (y + 29) ~c:0x101010 (string_of_int (b + 1));
          if ui.clicked && Gui.hovered ui (cx0 + 2) (y + 30) 64 14 then st.eq_band <- b;
          if button ~on:(t > 0) ui (cx0 + 2) (y + 48) 64 18 short.(t) then (set (4 * b) (float ((t + 1) mod 6)); st.eq_band <- b);
          List.iteri (fun k off ->
              let i = 4 * b + off in
              let ky = y + 92 + k * 64 in
              let v = e.values.(i) in
              let active = t > 0 && not (off = 2 && t >= 4) in
              let v' = knob ui cx ky 18 ~colour:(if active then band_colours.(b) else c_dim) params.(i) v in
              if v' <> v then (set i v'; st.eq_band <- b);
              let label = if off = 3 then "Q " ^ knob_text params.(i) v else knob_text params.(i) v in
              centred g cx (ky + 20) ~c:(if active then c_text else c_dim) label)
            [ 1; 2; 3 ]
        done
      end else begin
        (* a convolution: its response a space made, or a file's *)
        (match e.kind with
         | Fx.Convolution f ->
           ignore f;
           if button ui (x1 - 420) (y + 4) 150 20 "Space..." then open_ir_picker ui st eid;
           text ~c:c_auto g (x0 + 10) (y + h - 26) ("Space: " ^ ir_now st eid)
         | Fx.Denoise ->
           if button ui (x1 - 420) (y + 4) 150 20 "Learn the noise" then learn_noise st eid;
           text ~c:c_auto g (x0 + 10) (y + h - 26)
             (match Fx.profile eid with
              | Some _ -> "Noise learned: select the noise alone and learn again to change it"
              | None -> "No noise learned yet: select a stretch of the noise alone (a pause), then Learn the noise")
         | Fx.Cabinet _ ->
           if button ui (x1 - 420) (y + 4) 150 20 "Cabinet..." then open_ir_picker ui st eid;
           text ~c:c_auto g (x0 + 10) (y + h - 26) ("Cabinet: " ^ ir_now st eid)
         | _ -> ());
        (* a knob a setting: its name over it, its value under it; in a row,
           or for a plugin with many, rows and pages *)
        let n = Array.length params in
        if n = 0 then
          text ~c:c_dim g (x0 + 10) (y + 40)
            (match e.kind with Fx.Plugin _ -> "This plugin is not found now, or has no settings: its sound passes as it is."
                             | _ -> "No settings")
        else begin
          let shown = shown_params eid e.kind n in
          let n = Array.length shown in
          let curved = Fx.has_curve e.kind || e.kind = Fx.Multiband || e.kind = Fx.Imager in
          let room = if curved then w - 10 - curve_side else w - 20 in   (* (the curve and its meter at the left) *)
          let kx = if curved then x0 + curve_side else x0 + 10 in
          let cw = if curved then max 60 (room / 4) else if n <= 8 then min 96 (room / n) else 96 in
          let cols = max 1 (room / cw) in
          let rows = if n <= cols then 1 else 2 in
          let per = cols * rows in
          let pages = (n + per - 1) / per in
          if st.fx_page >= pages then st.fx_page <- 0;
          if pages > 1 then begin
            if button ui (x1 - 380) (y + 4) 24 20 "<" then st.fx_page <- (st.fx_page + pages - 1) mod pages;
            text ~c:c_dim g (x1 - 350) (y + 6) (Printf.sprintf "%d / %d" (st.fx_page + 1) pages);
            if button ui (x1 - 300) (y + 4) 24 20 ">" then st.fx_page <- (st.fx_page + 1) mod pages
          end;
          for k = 0 to per - 1 do
            let i = st.fx_page * per + k in
            if i < n then begin
              let i = shown.(i) in
              let q = params.(i) in
              let col = k mod cols and row = k / cols in
              let cx = kx + col * cw + cw / 2 and top = y + 34 + row * 122 in
              let name = q.Fx.pname in
              let name = if e.kind = Fx.Multiband && i >= 2 && i <= 16 then
                  (match String.index_opt name ' ' with Some j -> String.sub name (j + 1) (String.length name - j - 1) | None -> name)
                else name in
              let name = if Gfx.label_width name > cw - 4 then String.sub name 0 (max 1 ((cw - 4) / Gfx.char_w)) else name in
              centred g cx top ~c:c_dim name;
              let v = if i < Array.length e.values then e.values.(i) else q.Fx.def in
              let ky = top + 50 in
              let v' = knob ui cx ky 24 ?colour:(param_colour e.kind i) q v in
              let v' = if q.Fx.stepped then Float.round v' else v' in
              if v' <> v then set i v';
              let label = match e.kind with
                | Fx.Multiband when i = 17 -> [| "off"; "low"; "mid"; "high" |].(max 0 (min 3 (int_of_float (Float.round v))))
                | Fx.Exciter when i = 2 -> if v >= 0.5 then "tape" else "tube"
                | Fx.Maximizer when i = 3 -> if v >= 0.5 then "on" else "off"
                | Fx.Denoise when i = 3 -> if v >= 0.5 then "what it removes" else "off"
                | Fx.Cabinet f when i = 0 ->
                  if f = "" then Fx.cabinets.(max 0 (min (Array.length Fx.cabinets - 1) (int_of_float (Float.round v)))) else "(the file)"
                | Fx.DeEsser when i = 4 -> if v >= 0.5 then "wide" else "split"
                | Fx.DeEsser when i = 5 -> if v >= 0.5 then "the band" else "off"
                | Fx.Convolution f when i = 0 ->
                  if f = "" then Conv.spaces.(max 0 (min (Array.length Conv.spaces - 1) (int_of_float (Float.round v)))) else "(the file)"
                | _ -> if q.Fx.stepped then Printf.sprintf "%.0f" v else knob_text q v in
              centred g cx (ky + 28) label
            end
          done
        end;
        (* its presets: saved and loaded *)
        (match e.kind with
         | Fx.Plugin _ when Array.length params = 0 -> ()
         | _ ->
           if button ui (x1 - 100) (y + h - 30) 90 22 "Presets" then begin
             let files = files_in (preset_dir e.kind) in
             st.preset_menu <- Some (eid, List.map snd files);
             Gui.open_menu ui 9 ("Save preset..." :: "-" :: (if files = [] then [ "(none saved yet)" ] else List.map fst files));
             ui.clicked <- false
           end);
        (* a multiband: its bands on a frequency axis, the crossovers dragged,
           a band clicked for its knobs, each band's reduction falling from
           the top of its region *)
        if e.kind = Fx.Multiband then begin
          let vals = Array.init (Array.length params) (fun i -> if i < Array.length e.values then e.values.(i) else params.(i).Fx.def) in
          let red = match Hashtbl.find_opt st.gx eid with Some a when Array.length a >= 3 -> a | _ -> [| 0.; 0.; 0. |] in
          let chosen = Option.value (Hashtbl.find_opt mb_band eid) ~default:1 in
          let bh = min 200 (h - 64) in
          band_strip ui ~bx:(x0 + 20) ~by:(y + 34) ~bw:(curve_side - 40) ~bh ~f1:vals.(0) ~f2:vals.(1)
            ~set_f:(fun i f -> let clampp v = Float.max params.(i).Fx.lo (Float.min params.(i).Fx.hi v) in
                     let v = clampp (if i = 0 then Float.min f (vals.(1) /. 1.5) else Float.max f (vals.(0) *. 1.5)) in
                     if v <> vals.(i) then set i v)
            ~draw:(fun b a z by ->
                let c = band_colour.(b) in
                let d = red.(b) in
                let gh = int_of_float (Float.min 1. (d /. 24.) *. float bh) in
                Gfx.fill g (a + 4) by (max 0 (z - a - 8)) gh c;
                if b = chosen then (Gfx.rect g a by (z - a) bh c; Gfx.rect g (a + 1) (by + 1) (z - a - 2) (bh - 2) c);
                centred g ((a + z) / 2) (by + bh - 18) ~c:c (if d < 0.05 then "0.0" else Printf.sprintf "-%.1f" d))
            ~press_band:(fun b -> Hashtbl.replace mb_band eid b) ~drag_band:None
            ~hint:"drag a crossover; click a band"
        end;
        (* an imager: each band's spread a bar as wide, dragged up and down;
           the correlation of each band and of the whole *)
        if e.kind = Fx.Imager then begin
          let vals = Array.init (Array.length params) (fun i -> if i < Array.length e.values then e.values.(i) else params.(i).Fx.def) in
          let corr = match Hashtbl.find_opt st.gx eid with Some a when Array.length a >= 4 -> a | _ -> [| 1.; 1.; 1.; 1. |] in
          let bh = min 200 (h - 64) in
          let by = y + 34 in
          band_strip ui ~bx:(x0 + 20) ~by ~bw:(curve_side - 40) ~bh ~f1:vals.(0) ~f2:vals.(1)
            ~set_f:(fun i f -> let clampp v = Float.max params.(i).Fx.lo (Float.min params.(i).Fx.hi v) in
                     let v = clampp (if i = 0 then Float.min f (vals.(1) /. 1.5) else Float.max f (vals.(0) *. 1.5)) in
                     if v <> vals.(i) then set i v)
            ~draw:(fun b a z by ->
                let c = band_colour.(b) in
                let wd = vals.(2 + b) in
                let yy = by + bh - 1 - int_of_float (wd /. 2. *. float (bh - 1)) in
                let half = int_of_float (wd /. 2. *. float (z - a - 8) /. 2.) in
                let mid = (a + z) / 2 in
                Gfx.fill g (mid - max 1 half) (yy - 3) (2 * max 1 half) 7 c;
                centred g mid (by + 6) ~c (Printf.sprintf "%.0f%%" (wd *. 100.));
                centred g mid (by + bh - 18) ~c:c_dim (Printf.sprintf "%+.2f" corr.(b)))
            ~press_band:(fun _ -> ())
            ~drag_band:(Some (fun b my ->
                let v = Float.max 0. (Float.min 2. (float (by + bh - 1 - my) /. float (bh - 1) *. 2.)) in
                let v = Float.round (v *. 20.) /. 20. in
                if v <> vals.(2 + b) then set (2 + b) v))
            ~hint:"drag a crossover; a band up or down";
          (* the correlation: -1 (out of phase) to +1 (mono), the whole's *)
          (* (beside the last knob, in the second row) *)
          let cw = max 60 ((w - 10 - curve_side) / 4) in
          let mx = x0 + curve_side + cw + 16 and my = y + 34 + 122 + 46 and mw = 3 * cw - 30 in
          text ~c:c_dim g mx (my - 18) "Correlation";
          Gfx.fill g mx my mw 12 c_bg;
          let at v = mx + int_of_float ((Float.max (-1.) (Float.min 1. v) +. 1.) /. 2. *. float (mw - 1)) in
          let cm = mx + mw / 2 in
          let c = if corr.(3) < 0. then pc_range else if corr.(3) < 0.3 then pc_thr else pc_gain in
          let x = at corr.(3) in
          Gfx.fill g (min cm x) my (abs (x - cm) + 1) 12 c;
          Gfx.fill g cm (my - 2) 1 16 c_dim;
          Gfx.rect g mx my mw 12 c_line;
          text ~c:c_dim g mx (my + 14) "-1"; text ~c:c_dim g (mx + mw - 16) (my + 14) "+1";
          centred g cm (my + 14) (Printf.sprintf "%+.2f" corr.(3))
        end;
        (* the dynamics: their curve, input against output, the level now a
           dot on it; their gain reduction a reverse meter, falling from 0 *)
        if Fx.has_curve e.kind then begin
          let d = Option.value (Hashtbl.find_opt st.gr eid) ~default:0. in
          let lin = Option.value (Hashtbl.find_opt st.gin eid) ~default:0. in
          let vals = Array.init (Array.length params) (fun i -> if i < Array.length e.values then e.values.(i) else params.(i).Fx.def) in
          let bs = min 200 (h - 64) in
          let bx = x0 + 40 and by = y + 34 in
          let lo = -60. in
          let px db = bx + int_of_float (Float.round ((db -. lo) /. (0. -. lo) *. float (bs - 1))) in
          let py db = by + bs - 1 - int_of_float (Float.round ((Float.max lo (Float.min 0. db) -. lo) /. (0. -. lo) *. float (bs - 1))) in
          Gfx.fill g bx by bs bs c_bg;
          List.iter (fun db ->
              Gfx.fill g (px db) by 1 bs 0x2E353D; Gfx.fill g bx (py db) bs 1 0x2E353D;
              text ~c:c_dim g (bx - 24) (py db - 7) (Printf.sprintf "%.0f" db)) [ -48.; -36.; -24.; -12. ];
          text ~c:c_dim g (bx - 24) (by - 7) "0";
          Gfx.line g bx (by + bs - 1) (bx + bs - 1) by 0x47505A;             (* (1:1) *)
          (* each part in the colour of the knob that moves it *)
          let part x o = match e.kind with
            | Fx.Compressor ->
              let t = vals.(0) and k = vals.(2) in
              if 2. *. (x -. t) < -. k then pc_flat else if k > 0. && 2. *. Float.abs (x -. t) <= k then pc_knee else pc_ratio
            | Fx.Limiter -> if x +. vals.(1) < vals.(0) then pc_gain else pc_thr
            | Fx.Maximizer -> if x -. vals.(0) < vals.(1) then pc_gain else pc_thr
            | Fx.Gate -> if o = neg_infinity then pc_thr else pc_flat
            | Fx.DeEsser -> if x -. o >= vals.(2) -. 0.01 && vals.(2) > 0. then pc_range else pc_flat
            | _ -> pc_flat in
          let prev = ref None in
          for i = 0 to bs - 1 do
            let x = lo +. float i /. float (bs - 1) *. (0. -. lo) in
            let o = Fx.curve e.kind vals x in
            let yy = if o = neg_infinity then by + bs - 1 else py o in
            let c = part x o in
            (match !prev with Some (xp, yp) -> Gfx.line g xp yp (bx + i) yy c; Gfx.line g xp (yp + 1) (bx + i) (yy + 1) c | None -> ());
            prev := Some (bx + i, yy)
          done;
          (* the makeup (the limiter's gain): an arrow lifting the curve, near its right *)
          let lift = match e.kind with Fx.Compressor -> vals.(5) | Fx.Limiter -> vals.(1) | Fx.Maximizer -> -. vals.(0) | _ -> 0. in
          if lift > 0.05 then begin
            let ax = bx + bs - 14 in
            let xa = lo +. float (ax - bx) /. float (bs - 1) *. (0. -. lo) in
            let o = Fx.curve e.kind vals xa in
            let y1 = py o and y0 = py (o -. lift) in
            Gfx.fill g ax y1 2 (max 1 (y0 - y1)) pc_gain;
            Gfx.line g (ax - 3) (y1 + 3) ax y1 pc_gain; Gfx.line g (ax + 4) (y1 + 3) (ax + 1) y1 pc_gain
          end;
          if lin > 1e-5 then begin
            let x = Fx.to_db lin in
            if x >= lo then begin
              let gain = match e.kind with Fx.Compressor -> vals.(5) | Fx.Limiter -> vals.(1) | Fx.Maximizer -> -. vals.(0) | _ -> 0. in
              let o = if e.kind = Fx.Gate && d > 40. then lo else x -. d +. gain in
              Gfx.fill g (px x - 3) (py o - 3) 7 7 c_text
            end
          end;
          (* its handles: the threshold's point, the limiter's ceiling *)
          let thr_i = match e.kind with Fx.Compressor | Fx.Gate -> Some 0 | Fx.DeEsser -> Some 1 | _ -> None in
          (match thr_i with
           | Some i ->
             let t = vals.(i) in
             let o = Fx.curve e.kind vals t in
             Gfx.fill g (px t - 4) ((if o = neg_infinity then py t else py o) - 4) 9 9 pc_thr
           | None when e.kind = Fx.Maximizer ->
             Gfx.fill g bx (py vals.(1) - 1) bs 2 pc_thr;
             let kx = vals.(0) +. vals.(1) in                   (* (where it starts to limit) *)
             Gfx.fill g (px kx - 4) (py vals.(1) - 4) 9 9 pc_gain
           | None -> Gfx.fill g bx (py vals.(0) - 1) bs 2 pc_thr);
          Gfx.rect g bx by bs bs c_line;
          centred g (bx + bs / 2) (by + bs + 4) ~c:c_dim
            (match e.kind with
             | Fx.Compressor -> "drag: threshold, ratio; wheel: knee"
             | Fx.Limiter -> "drag: the ceiling"
             | Fx.Maximizer -> "drag: threshold (the point), ceiling"
             | _ -> "drag: the threshold");
          (* dragged: what it began on moves with the pointer *)
          let x_db mx = Float.max lo (Float.min 0. (lo +. float (mx - bx) /. float (bs - 1) *. (0. -. lo))) in
          let y_db my = lo +. float (by + bs - 1 - my) /. float (bs - 1) *. (0. -. lo) in
          let clampp i v = Float.max params.(i).Fx.lo (Float.min params.(i).Fx.hi v) in
          let (qx, qy) = ui.press in
          let inside x yy = x >= bx && x < bx + bs && yy >= by && yy < by + bs in
          if ui.buttons land 1 <> 0 && inside qx qy then begin
            let mode = match !curve_drag with
              | Some m -> m
              | None ->
                let m = match e.kind with
                  | Fx.Limiter -> 2
                  | Fx.Maximizer -> if abs (qx - px (vals.(0) +. vals.(1))) <= 8 then 3 else 4
                  | Fx.Compressor when abs (qx - px vals.(0)) > 8 && x_db qx > vals.(0) -> 1
                  | _ -> 0 in
                curve_drag := Some m; m in
            let mx = ui.mx and my = ui.my in
            (match mode, thr_i with
             | 0, Some i -> let v = clampp i (Float.round (x_db mx *. 2.) /. 2.) in if v <> vals.(i) then set i v
             | 1, _ ->
               let xin = x_db mx and yout = y_db my -. vals.(5) and t = vals.(0) in
               if xin -. t > 1. then begin
                 let ratio = if yout -. t <= 0.05 then 20. else (xin -. t) /. (yout -. t) in
                 let v = clampp 1 (Float.round (ratio *. 10.) /. 10.) in
                 if v <> vals.(1) then set 1 v
               end
             | 2, _ -> let v = clampp 0 (Float.round (y_db my *. 2.) /. 2.) in if v <> vals.(0) then set 0 v
             | 3, _ -> let v = clampp 0 (Float.round ((x_db mx -. vals.(1)) *. 2.) /. 2.) in if v <> vals.(0) then set 0 v
             | 4, _ -> let v = clampp 1 (Float.round (y_db my *. 10.) /. 10.) in if v <> vals.(1) then set 1 v
             | _ -> ())
          end
          else if ui.buttons land 1 = 0 then curve_drag := None;
          if e.kind = Fx.Compressor && ui.wheel <> 0 && Gui.hovered ui bx by bs bs then begin
            set 2 (clampp 2 (vals.(2) -. float ui.wheel)); ui.wheel <- 0
          end;
          (* the reverse meter: 0 at the top, 24 dB down *)
          let mx = bx + bs + 30 and mh = bs in
          Gfx.fill g mx by 14 mh c_bg;
          let bh = int_of_float (Float.min 1. (d /. 24.) *. float mh) in
          Gfx.fill g mx by 14 bh c_auto;
          List.iter (fun db -> let yy = by + int_of_float (db /. 24. *. float mh) in
                      Gfx.fill g (mx + 14) yy 4 1 c_dim; text ~c:c_dim g (mx + 20) (yy - 7) (Printf.sprintf "%.0f" db))
            [ 3.; 6.; 12.; 18.; 24. ];
          Gfx.rect g mx by 14 mh c_line;
          centred g (mx + 10) (by + mh + 4) (if d < 0.05 then "GR 0.0" else Printf.sprintf "GR -%.1f" d);
          (* a maximizer: its threshold moved by what the master's integrated
             loudness lacks of its target (pressed again, closer) *)
          if e.kind = Fx.Maximizer then begin
            let now = Meter.integrated st.meter in
            let label = if now = neg_infinity then Printf.sprintf "Match %.1f LUFS (play first)" vals.(4)
              else Printf.sprintf "Match %.1f LUFS (now %.1f)" vals.(4) now in
            if button ui (x0 + curve_side) (y + h - 34) (w - curve_side - 124) 24 label && now <> neg_infinity then begin
              let v = Float.max params.(0).Fx.lo (Float.min params.(0).Fx.hi (vals.(0) -. (vals.(4) -. now))) in
              set 0 (Float.round (v *. 10.) /. 10.);
              st.status <- Printf.sprintf "The maximizer's threshold %.1f dB: %+.1f dB for %.1f LUFS (play again to check)" v (vals.(4) -. now) vals.(4)
            end
          end
        end
      end

(* the effects whose readings are as they are now (no falling back) *)
let gx_now : (int, unit) Hashtbl.t = Hashtbl.create 4

(* ---- the mixer: a strip a track, the master's at the right ---- *)
let vol_param = Fx.p "volume" (-60.) 12. 0. "dB"     (* (a compact strip's encoder: double click, 0 dB) *)
let clip_lights : (int, float) Hashtbl.t = Hashtbl.create 8     (* a strip's clip light held till then (the master: -1) *)

let draw_mixer ui st =
  let g = ui.Gui.g and w = Gui.width ui and y = mixer_y ui in
  let p = project st in
  if !mixer_h_r > 0 then begin
  Gfx.fill g 0 y w !mixer_h_r c_bg;
  (* the tracks' meters: their levels since the last frame, falling back *)
  List.iter (fun (tid, (l, r)) ->
      let l0, r0 = Option.value (Hashtbl.find_opt st.strip_levels tid) ~default:(0., 0.) in
      Hashtbl.replace st.strip_levels tid (Float.max l l0, Float.max r r0))
    (Mix.take_levels ());
  (* the gain reductions: the most since the last frame, falling back *)
  Hashtbl.filter_map_inplace (fun _ d -> if d < 0.05 then None else Some (d *. 0.8)) st.gr;
  List.iter (fun (eid, d) -> Hashtbl.replace st.gr eid (Float.max d (Option.value (Hashtbl.find_opt st.gr eid) ~default:0.)))
    (Mix.take_reductions ());
  Hashtbl.filter_map_inplace (fun _ v -> if v < 1e-5 then None else Some (v *. 0.85)) st.gin;
  List.iter (fun (eid, v) -> Hashtbl.replace st.gin eid (Float.max v (Option.value (Hashtbl.find_opt st.gin eid) ~default:0.)))
    (Mix.take_inputs ());
  Hashtbl.filter_map_inplace (fun eid a ->
      if Hashtbl.mem gx_now eid then Some a
      else if Array.for_all (fun v -> v < 0.05) a then None else Some (Array.map (fun v -> v *. 0.8) a)) st.gx;
  List.iter (function
      | (eid, Fx.Now a) -> Hashtbl.replace gx_now eid (); Hashtbl.replace st.gx eid a
      | (eid, Fx.Held a) ->
        let prev = Option.value (Hashtbl.find_opt st.gx eid) ~default:a in
        Hashtbl.replace st.gx eid (Array.mapi (fun i v -> Float.max v (if i < Array.length prev then prev.(i) else 0.)) a))
    (Mix.take_extras ());
  let hist = ref st.hist in
  let compact = !mixer_h_r < mixer_full_min in
  (* (an effect's panel on a narrow window: the master's room too) *)
  let panel = st.sel_fx <> None || st.sends_for <> None in
  let master_shown = not panel || w >= 1200 in
  let room = (if master_shown then w - master_w - 10 else w - 8) - 6 in
  let per = strip_w + 4 in
  let n = List.length p.tracks in
  let fits = max 1 (room / per) in
  mix_first := max 0 (min !mix_first (n - fits));
  List.iteri (fun i tr ->
      let x = 6 + (i - !mix_first) * per in
      if i >= !mix_first && x + strip_w < 6 + room && compact then begin
        (* compact: its name, M S (Ø), its volume on an encoder, a light
           (green: sound; red: it clipped, held a second and a half) *)
        Gfx.fill g x (y + 6) strip_w (!mixer_h_r - 12) (if tr.bus then 0x2A2433 else c_panel);
        Gfx.rect g x (y + 6) strip_w (!mixer_h_r - 12) (if st.sends_for = Some tr.tid then c_play else c_line);
        Gfx.with_clip x (y + 6) (strip_w - 4) 20 (fun () -> text ~bold:true ~c:(if tr.bus then 0xC9A8F0 else c_text) g (x + 6) (y + 9) tr.name);
        if not tr.bus && ui.clicked && Gui.hovered ui x (y + 6) strip_w 18 then
          (st.sends_for <- (if st.sends_for = Some tr.tid then None else Some tr.tid); st.sel_fx <- None);
        let set p' = hist := apply !hist p' in
        if button ~on:tr.mute ~on_colour:c_mute ui (x + 6) (y + 27) 26 18 "M" then set (toggle_mute (!hist).now tr.tid);
        if button ~on:tr.solo ~on_colour:c_solo ui (x + 34) (y + 27) 26 18 "S" then set (toggle_solo (!hist).now tr.tid);
        if not tr.bus && button ~on:tr.invert ~on_colour:c_play ui (x + 62) (y + 27) 24 18 "\xc3\x98" then
          set (toggle_invert (!hist).now tr.tid);
        let auto_vol = lane_of tr Volume in
        let d = match auto_vol with Some a -> Float.max (-60.) (value_at a.points st.playhead) | None -> Float.max (-60.) (db_of tr.volume) in
        let d' = knob ui (x + 22) (y + 68) 15 vol_param d in
        if d' <> d then
          hist := { !hist with now = (if auto_vol <> None then set_point (!hist).now tr.tid Volume st.playhead d'
                                      else set_volume (!hist).now tr.tid (if d' <= -60. then 0. else gain_of_db d')) };
        let l, r = Option.value (Hashtbl.find_opt st.strip_levels tr.tid) ~default:(0., 0.) in
        let now = Unix.gettimeofday () in
        if Float.max l r >= 0.999 then Hashtbl.replace clip_lights tr.tid (now +. 1.5);
        let clipped = match Hashtbl.find_opt clip_lights tr.tid with Some t -> t > now | None -> false in
        let lit = if clipped then c_meter_clip else if Float.max l r > 0.001 then c_meter_ok else 0x1E2A22 in
        Gfx.fill g (x + 42) (y + 52) 8 8 lit;
        Gfx.rect g (x + 42) (y + 52) 8 8 c_line;
        Hashtbl.replace st.strip_levels tr.tid (l *. 0.85, r *. 0.85);
        let dt = if d <= -60. then "-inf" else Printf.sprintf "%+.1f" d in
        text ~c:c_dim g (x + 41) (y + 64) dt;
        (* its effects: FX, green while one is heard; its chain's window *)
        fx_button ui st (x + strip_w - 40) (y + 49) 34 16 (Some tr.tid) tr.fx tr.fx_off;
        if auto_vol <> None then text ~bold:true ~c:c_auto g (x + strip_w - 14) (y + 9) "A"
      end
      else if i >= !mix_first && x + strip_w < 6 + room then begin
        Gfx.fill g x (y + 6) strip_w (!mixer_h_r - 12) (if tr.bus then 0x2A2433 else c_panel);
        Gfx.rect g x (y + 6) strip_w (!mixer_h_r - 12) (if st.sends_for = Some tr.tid then c_play else c_line);
        Gfx.with_clip x (y + 6) strip_w 20 (fun () -> text ~bold:true ~c:(if tr.bus then 0xC9A8F0 else c_text) g (x + 6) (y + 10) tr.name);
        (* its name clicked: its sends shown (a bus has none) *)
        if not tr.bus && ui.clicked && Gui.hovered ui x (y + 6) strip_w 20 then
          (st.sends_for <- (if st.sends_for = Some tr.tid then None else Some tr.tid); st.sel_fx <- None);
        let set p' = hist := apply !hist p' in
        if button ~on:tr.mute ~on_colour:c_mute ui (x + 6) (y + 30) 26 20 "M" then set (toggle_mute (!hist).now tr.tid);
        if button ~on:tr.solo ~on_colour:c_solo ui (x + 34) (y + 30) 26 20 "S" then set (toggle_solo (!hist).now tr.tid);
        if not tr.bus && button ~on:tr.invert ~on_colour:c_play ui (x + 62) (y + 30) 24 20 "\xc3\x98" then
          set (toggle_invert (!hist).now tr.tid);
        let auto_pan = lane_of tr Pan and auto_vol = lane_of tr Volume in
        let pan_now = match auto_pan with Some a -> value_at a.points st.playhead | None -> tr.pan in
        let pn = slider ui (x + 8) (y + 58) (strip_w - 16) ~lo:(-1.) ~hi:1. ~centre:true pan_now in
        if pn <> pan_now then begin
          let pn = if Float.abs pn < 0.04 then 0. else pn in
          hist := { !hist with now = (if auto_pan <> None then set_point (!hist).now tr.tid Pan st.playhead pn else set_pan (!hist).now tr.tid pn) }
        end;
        let tr = { tr with pan = pan_now } in
        let pan_text = if Float.abs tr.pan < 0.01 then "C" else if tr.pan < 0. then Printf.sprintf "L%d" (int_of_float (-. tr.pan *. 100.)) else Printf.sprintf "R%d" (int_of_float (tr.pan *. 100.)) in
        text ~c:c_dim g (x + (strip_w - Gfx.label_width pan_text) / 2) (y + 70) pan_text;
        fx_button ui st (x + 4) (y + 82) (strip_w - 8) 18 (Some tr.tid) tr.fx tr.fx_off;
        (* its sends (a return: what comes in): green while some are up *)
        (let live = if tr.bus then List.exists (fun t -> List.exists (fun sd -> sd.to_bus = tr.tid && sd.level > 0.) t.sends) p.tracks
           else List.exists (fun sd -> sd.level > 0.) tr.sends in
         if button ~on:live ~on_colour:c_solo ui (x + 4) (y + 104) (strip_w - 8) 18 (if tr.bus then "In" else "Sends")
         then !open_sends_r tr.tid);
        let fy = y + 150 in
        let fh = !mixer_h_r - 34 - (fy - y) in
        let d = match auto_vol with Some a -> Float.max (-60.) (value_at a.points st.playhead) | None -> Float.max (-60.) (db_of tr.volume) in
        let d' = fader ui (x + 14) fy fh d in
        if d' <> d then
          hist := { !hist with now = (if auto_vol <> None then set_point (!hist).now tr.tid Volume st.playhead d'
                                      else set_volume (!hist).now tr.tid (if d' <= -60. then 0. else gain_of_db d')) };
        if auto_vol <> None || auto_pan <> None then text ~bold:true ~c:c_auto g (x + strip_w - 16) (y + 10) "A";
        let l, r = Option.value (Hashtbl.find_opt st.strip_levels tr.tid) ~default:(0., 0.) in
        vmeter g (x + 52) fy fh l;
        vmeter g (x + 60) fy fh r;
        Hashtbl.replace st.strip_levels tr.tid (l *. 0.85, r *. 0.85);
        let dt = if d <= -60. then "-inf" else Printf.sprintf "%+.1f" d in
        text ~c:c_text g (x + (strip_w - Gfx.label_width dt) / 2) (y + !mixer_h_r - 30) dt
      end)
    p.tracks;
  st.hist <- !hist;
  (* the strips scrolled sideways: a bar under them where they do not all
     fit; the wheel over them *)
  if n > fits then begin
    let by = y + !mixer_h_r - 6 and bw = room in
    Gfx.fill g 6 by bw 5 c_panel;
    let tw = max 16 (bw * fits / n) in
    let tx = 6 + (bw - tw) * !mix_first / max 1 (n - fits) in
    Gfx.fill g tx by tw 5 c_panel_hi;
    if ui.clicked && Gui.hovered ui 6 (by - 2) bw 9 then
      mix_first := max 0 (min (n - fits) ((ui.mx - 6) * n / bw - fits / 2))
  end;
  if ui.wheel <> 0 && ui.my >= y && ui.mx < 6 + room then begin
    mix_first := max 0 (min (n - fits) (!mix_first + ui.wheel));
    ui.wheel <- 0
  end;
  (* the master *)
  let x = w - master_w - 6 in
  if master_shown && compact then begin
    Gfx.fill g x (y + 6) master_w (!mixer_h_r - 12) c_panel;
    Gfx.rect g x (y + 6) master_w (!mixer_h_r - 12) c_line;
    text ~bold:true g (x + 8) (y + 9) "Master";
    let d = Float.max (-60.) (db_of p.master_gain) in
    let d' = knob ui (x + 24) (y + 60) 15 vol_param d in
    if d' <> d then st.hist <- { st.hist with now = { st.hist.now with master_gain = (if d' <= -60. then 0. else gain_of_db d') } };
    let pl, pr, s_, i_, tp = Mutex.protect st.meter_lock (fun () ->
        let r = (st.meter.Meter.peak_l, st.meter.Meter.peak_r, Meter.short_term st.meter, Meter.integrated st.meter,
                 Meter.true_peak_db st.meter) in
        st.meter.Meter.peak_l <- st.meter.Meter.peak_l *. 0.85; st.meter.Meter.peak_r <- st.meter.Meter.peak_r *. 0.85;
        r) in
    let now = Unix.gettimeofday () in
    if Float.max pl pr >= 0.999 then Hashtbl.replace clip_lights (-1) (now +. 1.5);
    let clipped = match Hashtbl.find_opt clip_lights (-1) with Some t -> t > now | None -> false in
    Gfx.fill g (x + 46) (y + 30) 8 8 (if clipped then c_meter_clip else if Float.max pl pr > 0.001 then c_meter_ok else 0x1E2A22);
    Gfx.rect g (x + 46) (y + 30) 8 8 c_line;
    text ~c:c_dim g (x + 46) (y + 46) (if d <= -60. then "-inf" else Printf.sprintf "%+.1f" d);
    let fmt v = if v = neg_infinity then "--" else Printf.sprintf "%.1f" v in
    text ~c:c_dim g (x + 100) (y + 28) "Short"; text ~bold:true g (x + 170) (y + 28) (fmt s_);
    text ~c:c_dim g (x + 100) (y + 48) "Integr."; text ~bold:true g (x + 170) (y + 48) (fmt i_);
    text ~c:c_dim g (x + 100) (y + 68) "True pk"; text ~bold:true ~c:(if tp > -1. then c_meter_clip else c_text) g (x + 170) (y + 68) (fmt tp)
  end else if master_shown then begin
  Gfx.fill g x (y + 6) master_w (!mixer_h_r - 12) c_panel;
  Gfx.rect g x (y + 6) master_w (!mixer_h_r - 12) c_line;
  text ~bold:true g (x + 8) (y + 10) "Master";
  let fy = y + 34 and fh = !mixer_h_r - 72 in
  let d = db_of p.master_gain in
  let d' = fader ui (x + 12) fy fh (Float.max (-60.) d) in
  if d' <> Float.max (-60.) d then st.hist <- { st.hist with now = { st.hist.now with master_gain = (if d' <= -60. then 0. else gain_of_db d') } };
  let pl, pr, m, s_, i_, pk, tp = Mutex.protect st.meter_lock (fun () ->
      let r = (st.meter.Meter.peak_l, st.meter.Meter.peak_r, Meter.momentary st.meter, Meter.short_term st.meter,
               Meter.integrated st.meter, Meter.peak_db st.meter, Meter.true_peak_db st.meter) in
      st.meter.Meter.peak_l <- st.meter.Meter.peak_l *. 0.85; st.meter.Meter.peak_r <- st.meter.Meter.peak_r *. 0.85;
      r) in
  vmeter g (x + 52) fy fh pl;
  vmeter g (x + 60) fy fh pr;
  let dt = if d = neg_infinity then "-inf" else Printf.sprintf "%+.1f" d in
  text g (x + 10) (y + !mixer_h_r - 30) dt;
  (* (the numbers right-aligned: a proportional face's spaces are not its digits) *)
  let fmt v = if v = neg_infinity then "--" else Printf.sprintf "%.1f" v in
  let lx_r = x + 84 + 134 in
  let num ?(c = c_text) y v = let s = fmt v in text ~bold:true ~c g (lx_r - Gfx.label_width ~bold:true s) y s in
  let lx = x + 84 and ly = y + 40 in
  text ~c:c_dim g lx ly "Loudness (LUFS)";
  let row k label v = text ~c:c_dim g lx (ly + 24 + 22 * k) label; num (ly + 24 + 22 * k) v in
  row 0 "Momentary" m; row 1 "Short" s_; row 2 "Integrated" i_;
  text ~c:c_dim g lx (ly + 96) "Peak (dB)";
  num (ly + 96) pk;
  text ~c:c_dim g lx (ly + 118) "True peak";
  num ~c:(if tp > -1. then c_meter_clip else c_text) (ly + 118) tp;
  text ~c:c_dim g lx (ly + 146) "Effects";
  fx_button ui st lx (ly + 166) 136 18 None p.master_fx p.master_fx_off;
  end;
  draw_fx_panel ui st (6 + min fits (n - !mix_first) * per + 4) (if master_shown then x - 8 else w - 8)
  end

(* ---- the ruler and the regions ---- *)

(* ---- snapping: to clips' edges (but those moved), markers, regions'
   edges, the playhead, the start; within 8 pixels; Ctrl held: none ---- *)
let snap_targets st p ~exclude =
  let l = ref [ 0 ] in
  if st.snap_playhead then l := st.playhead :: !l;
  if st.snap_clips then
    List.iter (fun t -> List.iter (fun c -> if not (List.mem c.cid exclude) then l := c.at :: clip_end c :: !l) t.clips) p.tracks;
  if st.snap_marks then begin
    List.iter (fun m -> l := m.mat :: !l) p.markers;
    List.iter (fun r -> l := r.rstart :: r.rend :: !l) p.regions
  end;
  (* the grid's beats, those in sight, when it is shown (mynos-dchy.14) *)
  if st.grid && st.snap_grid then begin
    (* (through the tempo map: its changes move the beats) *)
    List.iter (fun (f, _, _) -> l := f :: !l)
      (beats_between p (max 0 (st.first - int_of_float (100. *. st.zoom))) (st.first + int_of_float (4000. *. st.zoom)))
  end;
  !l

let snapping st (ui : Gui.ui) = st.snap && not (snd (Gui.modifiers ui))

(* the correction bringing one of [edges] onto a target, if one is near *)
let snap_by st targets edges =
  let reach = int_of_float (8. *. st.zoom) in
  List.fold_left (fun best e ->
      List.fold_left (fun best t ->
          let d = t - e in
          match best with
          | Some (bd, _) when abs bd <= abs d -> best
          | _ -> if abs d <= reach then Some (d, t) else best) best targets) None edges

let snap_frame st ui p f =
  st.snap_line <- None;
  if not (snapping st ui) then f
  else match snap_by st (snap_targets st p ~exclude:[]) [ f ] with
    | Some (d, t) -> st.snap_line <- Some t; f + d
    | None -> f

(* a marker or a region's edges dragged: the project as it would leave it *)
let ruler_dragged st ui p =
  match st.ruler_drag with
  | None -> p
  | Some (d, px) ->
    let df = int_of_float (float (ui.Gui.mx - px) *. st.zoom) in
    let sn f = snap_frame st ui p f in
    match d with
    | RMarker (mid, at) -> move_marker p mid (sn (at + df))
    | RStart (rid, a, b) -> set_region p rid (sn (a + df)) b
    | REnd (rid, a, b) -> set_region p rid a (sn (b + df))
    | RMove (rid, a, b) ->
      let a' = sn (a + df) in
      let d = a' - a in
      let d = if a' = a + df then (let b' = sn (b + df) in b' - b) else d in
      set_region p rid (a + d) (b + d)

(* the time bar in bars and beats (its label clicked, or View), else in
   time unless the grid is shown (mynos-dchy.61); a drag on it chooses
   that range on every track (.59) *)
let ruler_bars = ref false
let ruler_sel : int option ref = ref None
(* the tempo map edited (mynos-dchy.62): a bar's menu on the time bar, a
   box for the tempo and the meter from there (or for that bar alone) *)
let tempo_menu_bar : int option ref = ref None
type tdialog = { tdbar : int; mutable tdbpm : string; mutable tdmeter : string; tdone : bool }
let tempo_dialog : tdialog option ref = ref None
let open_tempo_dialog (ui : Gui.ui) st b one =
  let s = seg_at_bar (project st) b in
  tempo_dialog := Some { tdbar = b; tdbpm = Printf.sprintf "%g" s.s_bpm;
                         tdmeter = Printf.sprintf "%d/%d" (fst s.s_meter) (snd s.s_meter); tdone = one };
  Gui.field_select_all ui 63 (Printf.sprintf "%g" s.s_bpm)
let draw_ruler ui st =
  let g = ui.Gui.g and w = Gui.width ui and y = timeline_y () in
  let p0 = project st in
  let ry = y + ruler_h in
  (* a press on a marker's flag or a region: a drag (let go without moving:
     a click, as before) *)
  if ui.presses <> st.ruler_presses then begin
    st.ruler_presses <- ui.presses;
    let px, py = ui.press in
    st.ruler_drag <- None;
    if px >= header_w then begin
      if py >= y && py < y + ruler_h then
        (match List.find_opt (fun m -> let x = x_of st m.mat in px >= x - 2 && px <= x + 8) p0.markers with
         | Some m -> st.ruler_drag <- Some (RMarker (m.mid, m.mat), px)
         | None -> ruler_sel := Some px)
      else if py >= ry && py < ry + regions_h then
        match List.find_opt (fun r -> px >= x_of st r.rstart - 4 && px <= x_of st r.rend + 4) p0.regions with
        | Some r ->
          let x0 = x_of st r.rstart and x1 = x_of st r.rend in
          st.ruler_drag <- Some ((if abs (px - x0) <= 4 then RStart (r.rid, r.rstart, r.rend)
                                  else if abs (px - x1) <= 4 then REnd (r.rid, r.rstart, r.rend)
                                  else RMove (r.rid, r.rstart, r.rend)), px)
        | None -> ()
    end
  end;
  (* (a drag on the bar: the range on every track, snapped as a selection) *)
  (match !ruler_sel with
   | Some px when abs (ui.mx - px) > 2 ->
     let a = snap_frame st ui p0 (max 0 (frame_at st px)) and b = snap_frame st ui p0 (max 0 (frame_at st (max header_w ui.mx))) in
     st.sel <- Some (min a b, max a b);
     st.sel_tracks <- List.map (fun t -> t.tid) p0.tracks;
     st.playhead <- min a b;
     if ui.buttons land 1 = 0 then (ruler_sel := None; ui.clicked <- false)
   | Some _ when ui.buttons land 1 = 0 -> ruler_sel := None
   | _ -> ());
  let moved = match st.ruler_drag with Some (_, px) -> abs (ui.mx - px) > 2 | None -> false in
  let p = if moved then ruler_dragged st ui p0 else p0 in
  (match st.ruler_drag with
   | Some _ when ui.clicked ->
     if moved then (st.hist <- apply st.hist p; ui.clicked <- false);
     st.ruler_drag <- None; st.snap_line <- None
   | Some _ when ui.buttons land 1 = 0 -> st.ruler_drag <- None
   | _ -> ());
  Gfx.fill g 0 y w ruler_h c_panel;
  Gfx.fill g 0 (y + ruler_h - 1) w 1 c_line;
  let bars = st.grid || !ruler_bars in
  text ~c:c_dim g 10 (y + 3) (if bars then "Bars  (time)" else "Time  (bars)");
  if clicked_in ui 0 y header_w ruler_h then (ruler_bars := not bars; if not !ruler_bars then st.grid <- false);
  if bars then begin
    (* bars and beats through the tempo map: a bar's number at its start
       (where the tempo or the meter changes: the new ones beside it),
       ticks at its beats *)
    let last = frame_at st w in
    let changes = List.map (fun c -> c.tbar) p.tmap in
    List.iter (fun (f, bar, n) ->
        let x = x_of st f in
        let beat_px = beat_frames ~at:f p /. st.zoom in
        if x >= header_w then begin
          if bar then begin
            Gfx.fill g x (y + 6) 1 (ruler_h - 6) c_text;
            let label = string_of_int n in
            let label = if List.mem (n - 1) changes then
                (let s = seg_at_bar p (n - 1) in Printf.sprintf "%s  %g %d/%d" label s.s_bpm (fst s.s_meter) (snd s.s_meter)) else label in
            if bar_frames ~at:f p /. st.zoom >= float (Gfx.label_width (string_of_int n) + 8) && x + 3 + Gfx.label_width label <= w then
              text ~c:(if List.mem (n - 1) changes then c_auto else c_text) g (x + 3) (y + 3) label
          end else if beat_px >= 6. then Gfx.fill g x (y + 15) 1 (ruler_h - 15) c_dim
        end) (beats_between p (max 0 st.first) (last + 1))
  end else begin
  let step = ruler_step p.rate st.zoom in
  let step_f = max 1 (int_of_float (step *. float p.rate)) in
  let f = ref (st.first / step_f * step_f) in
  while x_of st !f < w do
    let x = x_of st !f in
    if x >= header_w then begin
      Gfx.fill g x (y + 12) 1 (ruler_h - 12) c_dim;
      let label = if step < 1. then Printf.sprintf "%s.%d" (short_time p.rate !f) (!f mod p.rate * 10 / p.rate) else short_time p.rate !f in
      if x + 3 + Gfx.label_width label <= w then text ~c:c_dim g (x + 3) (y + 3) label
    end;
    f := !f + step_f
  done
  end;
  (* (in bars: the right button on a bar, its tempo menu) *)
  if bars && Gui.right_clicked ui header_w y (w - header_w) ruler_h then begin
    let b = fst (bar_beat p (max 0 (frame_at st ui.mx))) - 1 in
    let here = List.exists (fun c -> c.tbar = b) p.tmap in
    tempo_menu_bar := Some b;
    Gui.open_menu ui 16 [ Printf.sprintf "Tempo and meter from bar %d..." (b + 1);
                          Printf.sprintf "Bar %d alone in another meter..." (b + 1);
                          (if here then Printf.sprintf "Remove the change at bar %d" (b + 1)
                           else Printf.sprintf "(no change at bar %d)" (b + 1)) ];
    ui.clicked <- false
  end;
  (* a click on the ruler: the playhead there *)
  if ui.clicked && Gui.hovered ui header_w y (w - header_w) ruler_h then begin
    let f = max 0 (frame_at st ui.mx) in
    if Play.playing st.player then (stop_play st; st.playhead <- f; toggle_play st) else st.playhead <- f
  end;
  (* the regions' lane *)
  Gfx.fill g 0 ry w regions_h c_lane_alt;
  Gfx.fill g 0 (ry + regions_h - 1) w 1 c_line;
  text ~c:c_dim g 10 (ry + 3) "Regions";
  List.iteri (fun i r ->
      let x0 = max header_w (x_of st r.rstart) and x1 = min w (x_of st r.rend) in
      if x1 > x0 then begin
        let c = c_region.(i mod Array.length c_region) in
        let chosen = st.sel = Some (r.rstart, r.rend) in
        Gfx.fill g x0 (ry + 2) (x1 - x0) (regions_h - 4) c;
        if chosen then Gfx.rect g x0 (ry + 1) (x1 - x0) (regions_h - 2) c_text;
        (match st.renaming with
         | Some (rid, t) when rid = r.rid ->
           let t' = Gui.text_field ui 50 (x0 + 2) (ry + 2) (max 120 (x1 - x0 - 4)) t in
           st.renaming <- Some (rid, t');
           if List.mem "\r" ui.keys || List.mem "\n" ui.keys then begin
             if String.trim t' <> "" then edit st (fun p -> rename_region p rid (String.trim t'));
             st.renaming <- None
           end else if List.mem "\027" ui.keys then st.renaming <- None
         | _ ->
           Gfx.with_clip x0 ry (x1 - x0) regions_h (fun () -> text ~bold:true g (x0 + 5) (ry + 3) r.rname);
           (* a click chooses it (its range on every track), a double
              click renames it, the right button opens its menu *)
           if Gui.right_clicked ui x0 ry (x1 - x0) regions_h then begin
             st.region_menu <- Some r.rid;
             Gui.open_menu ui 3 [ "Rename"; "Play"; "Export this region..."; "-"; "Delete" ]; ui.clicked <- false
           end else if ui.clicked && Gui.hovered ui x0 ry (x1 - x0) regions_h && st.renaming = None then begin
             if ui.clicks >= 2 then (st.renaming <- Some (r.rid, r.rname); ui.field <- 50)   (* (the keys its field's) *)
             else begin
               st.sel <- Some (r.rstart, r.rend);
               st.sel_tracks <- List.map (fun t -> t.tid) p.tracks;
               st.playhead <- r.rstart
             end
           end)
      end)
    p.regions;
  (* the markers: flags on the ruler, a line down the tracks *)
  List.iter (fun m ->
      let x = x_of st m.mat in
      if x >= header_w && x < w then begin
        Gfx.fill g x y 1 ruler_h c_play;
        Gfx.fill g x y 7 7 c_play;
        let tw = Gfx.label_width m.mname + 6 in
        Gfx.with_clip x y (min (tw + 9) (w - x)) ruler_h (fun () ->
            Gfx.fill g (x + 7) (y + 1) tw (ruler_h - 3) c_bg;
            text ~c:c_play g (x + 10) (y + 3) m.mname)
      end)
    p.markers

(* ---- the tracks ---- *)
(* a clip's waveform: each column's line, per channel, from the waveform's
   levels through the clip's gain and fades; kept while the clip, its
   source's waveform and the view are the same (playing, only the playhead
   moves: the lines not worked out again each frame, mynos-dchy.39) *)
type wave_lines = { w_clip : clip; w_peaks : Peaks.t; w_x0 : int; w_x1 : int; w_top : int; w_h : int;
                    w_first : int; w_zoom : float; w_amp : float; w_ys : int array;   (* y0, y1 a column a channel *)
                    w_built : int }                     (* (the waveform's frames in then: it is being made) *)
let wave_lines : (int, wave_lines) Hashtbl.t = Hashtbl.create 32

let draw_waveform g st (src : source) (c : clip) x0 x1 top h selected_cols =
  (* (a split track's clip: the one channel it plays) *)
  let chans = if c.chan <> 0 then 1 else min 2 src.schannels in
  let pch ch = if c.chan = 2 && src.schannels > 1 then 1 else ch in
  let lane_h = h / chans in
  let built = Atomic.get src.peaks.Peaks.built in
  let lines = match Hashtbl.find_opt wave_lines c.cid with
    | Some w when w.w_clip == c && w.w_peaks == src.peaks && w.w_x0 = x0 && w.w_x1 = x1 && w.w_top = top && w.w_h = h
                  && w.w_first = st.first && w.w_zoom = st.zoom && w.w_amp = !amp && w.w_built = built -> w.w_ys
    | _ ->
      let ys = Array.make (2 * chans * max 0 (x1 - x0)) 0 in
      for x = x0 to x1 - 1 do
        let fa = frame_at st x and fb = frame_at st (x + 1) in
        let a = c.src_start + (fa - c.at) and b = c.src_start + (fb - c.at) in
        (* (the clip's gain through its fades, as the mix applies it) *)
        let k = Mix.clip_gain c (max 0 (min (c.len - 1) (fa - c.at))) *. !amp in
        for ch = 0 to chans - 1 do
          let lo, hi = Peaks.range src.peaks (pch ch) a (max b (a + 1)) in
          let lo = lo *. k and hi = hi *. k in
          let mid = top + ch * lane_h + lane_h / 2 and half = float (lane_h / 2 - 1) in
          let clampf v = Float.max (-1.) (Float.min 1. v) in
          let i = 2 * ((x - x0) * chans + ch) in
          ys.(i) <- mid - int_of_float (clampf hi *. half);
          ys.(i + 1) <- mid - int_of_float (clampf lo *. half)
        done
      done;
      if Hashtbl.length wave_lines > 512 then Hashtbl.reset wave_lines;
      Hashtbl.replace wave_lines c.cid { w_clip = c; w_peaks = src.peaks; w_x0 = x0; w_x1 = x1; w_top = top; w_h = h;
                                         w_first = st.first; w_zoom = st.zoom; w_amp = !amp; w_ys = ys; w_built = built };
      ys in
  (* (its waveform still being made: from the column where it is not yet,
     nothing drawn but the words, as REAPER's, mynos-dchy.78) *)
  let x_pending =
    if built >= src.peaks.Peaks.frames then x1
    else
      let rec find x = if x >= x1 then x1
        else if c.src_start + (frame_at st x - c.at) >= built then x else find (x + 1) in
      find x0 in
  if x_pending < x1 && x1 - x_pending > 130 then
    Gfx.with_clip x_pending top (x1 - x_pending) h (fun () ->
        text ~c:c_dim g (x_pending + 8) (top + h / 2 - 8) "Computing waveform...");
  let x1 = x_pending in
  for x = x0 to x1 - 1 do
    let sel = selected_cols x in
    if sel then Gfx.fill g x top 1 h c_clip_sel;
    for ch = 0 to chans - 1 do
      let i = 2 * ((x - x0) * chans + ch) in
      let y0 = lines.(i) and y1 = lines.(i + 1) in
      Gfx.fill g x y0 1 (max 1 (y1 - y0 + 1)) (if sel then c_wave_sel else c_wave)
    done;
    if chans = 2 then Gfx.fill g x (top + lane_h) 1 1 c_clip_head
  done

(* ---- automation: a lane's range, name, value as text ---- *)
let insert_of tr eid = List.find_opt (fun e -> e.eid = eid) tr.fx

let target_param tr = function
  | Param (eid, i) -> (match insert_of tr eid with
      | Some e -> (match List.nth_opt (Fx.params e.kind) i with Some q -> Some (e, q) | None -> None)
      | None -> None)
  | Volume | Pan -> None

(* lo, hi, log *)
let target_range tr t =
  match t with
  | Volume -> (-60., 6., false)
  | Pan -> (-1., 1., false)
  | Param _ -> (match target_param tr t with Some (_, q) -> (q.Fx.lo, q.Fx.hi, q.Fx.log) | None -> (0., 1., false))

let target_name tr t =
  match t with
  | Volume -> "Volume"
  | Pan -> "Pan"
  | Param _ -> (match target_param tr t with Some (e, q) -> Fx.name e.kind ^ " " ^ q.Fx.pname | None -> "?")

let target_text tr t v =
  match t with
  | Volume -> if v <= -60. then "-inf dB" else Printf.sprintf "%+.1f dB" v
  | Pan -> if Float.abs v < 0.01 then "C" else if v < 0. then Printf.sprintf "L%d" (int_of_float (-. v *. 100.)) else Printf.sprintf "R%d" (int_of_float (v *. 100.))
  | Param _ -> (match target_param tr t with Some (_, q) -> value_text q v | None -> "")

(* its value with no lane: the setting's own *)
let static_value tr t =
  match t with
  | Volume -> Float.max (-60.) (db_of tr.volume)
  | Pan -> tr.pan
  | Param (eid, i) -> (match insert_of tr eid with Some e when i < Array.length e.values -> e.values.(i) | _ -> 0.)

let norm (lo, hi, log) v =
  let v = Float.max lo (Float.min hi v) in
  if log && lo > 0. then (Float.log v -. Float.log lo) /. (Float.log hi -. Float.log lo) else (v -. lo) /. (hi -. lo)

let denorm (lo, hi, log) k =
  let k = Float.max 0. (Float.min 1. k) in
  if log && lo > 0. then Float.exp (Float.log lo +. k *. (Float.log hi -. Float.log lo)) else lo +. k *. (hi -. lo)

(* every lane a track may have: volume, pan, its effects' settings *)
let targets_of tr =
  (* (not the EQ bands' types: steps, not lines) *)
  Volume :: Pan :: List.concat_map (fun e ->
      List.concat (List.mapi (fun i q -> if Filename.check_suffix q.Fx.pname "type" then [] else [ Param (e.eid, i) ]) (Fx.params e.kind))) tr.fx

let shown_lane st tid = List.assoc_opt tid st.auto_shown

(* a lane's area on its track: the y of a value, the value of a y *)
(* a track's row: the tracks scrolled, each its own height *)
let row_y i =
  let y = ref (tracks_y ()) in
  if i >= !vfirst then for k = !vfirst to i - 1 do y := !y + row_h k done
  else for k = i to !vfirst - 1 do y := !y - row_h k done;
  !y
let lane_box i = let y = row_y i in (y + 3, row_h i - 7)
let sync_rows p = row_tids := Array.of_list (List.map (fun t -> t.tid) p.tracks)
(* the row at [y] (from the first shown; past the last: the count) *)
let row_index y =
  let n = Array.length !row_tids in
  let rec go i top = if i >= n then n else if y < top + row_h i then i else go (i + 1) (top + row_h i) in
  if y < tracks_y () then !vfirst - 1 else go !vfirst (tracks_y ())
(* the first row from which the last ones fill [room] *)
let last_first n room =
  let rec go k room = if k < 0 then 0 else let h = row_h k in if h > room then k + 1 else go (k - 1) (room - h) in
  max 0 (min (n - 1) (go (n - 1) room))
let y_of_value i range v = let top, h = lane_box i in top + h - 1 - int_of_float (norm range v *. float (h - 1))
let value_of_y i range y = let top, h = lane_box i in denorm range (float (top + h - 1 - y) /. float (h - 1))

(* the track under a y, by its index, or None *)
let track_at p y =
  sync_rows p;
  let i = row_index y in
  if y < tracks_y () || i < 0 || i >= List.length p.tracks then None else Some (i, List.nth p.tracks i)

let source_len st c = match Hashtbl.find_opt st.sources c.source with Some s -> s.sframes | None -> c.src_start + c.len

(* ---- MIDI tracks: their instruments (SoundFonts, loaded in threads) ---- *)
let soundfont_file = Source.home ^ "/.euterpe/soundfont"
(* SoundFonts of yours: in ~/soundfonts, as the emulators' ROMs *)
let soundfonts_dir = Source.home ^ "/soundfonts"
let soundfonts () =
  try Array.to_list (Sys.readdir soundfonts_dir) |> List.filter (fun f -> Filename.check_suffix (String.lowercase_ascii f) ".sf2")
      |> List.sort compare |> List.map (Filename.concat soundfonts_dir)
  with Sys_error _ -> []
(* the one last chosen, else the first in the folder *)
let default_font () = match In_channel.with_open_bin soundfont_file In_channel.input_all with
  | s when (let s = String.trim s in s <> "" && Sys.file_exists s) -> Some (String.trim s)
  | _ | exception Sys_error _ -> (match soundfonts () with f :: _ -> Some f | [] -> None)
let soundfont_help = [
  "Euterpe plays MIDI and drum tracks with a SoundFont (.sf2) of yours. The one it suggests:";
  "FluidR3_GM (by Frank Wen, MIT licence, 141 MB): every General MIDI instrument and drum kit.";
  "On a PC with Debian or Ubuntu: sudo apt install fluid-soundfont-gm, then take";
  "/usr/share/sounds/sf2/FluidR3_GM.sf2 (other distributions: their fluid-soundfont package).";
  "Copy it to " ^ Source.home ^ "/soundfonts/ (a USB stick, or scp), then choose it here.";
  "Smaller ones work too (GeneralUser GS, TimGM6mb); a SoundFont's own modulators are not read yet." ]
let keep_default_font path =
  (try Unix.mkdir (Source.home ^ "/.euterpe") 0o755 with Unix.Unix_error _ -> ());
  try Out_channel.with_open_bin soundfont_file (fun oc -> output_string oc (path ^ "\n")) with Sys_error _ -> ()
let font_pending : (string, unit) Hashtbl.t = Hashtbl.create 2
let font_failed : (string, string) Hashtbl.t = Hashtbl.create 2
let fonts_lock = Mutex.create ()
let instrument_name (ins : instrument) =
  if ins.font = "" then "No SoundFont: choose one"
  else match Mix.font ins.font with
    | Some f ->
      (match Array.find_opt (fun p -> p.Sf2.p_bank = ins.bank && p.Sf2.p_program = ins.program) f.Sf2.presets with
       | Some p -> p.Sf2.p_name
       | None -> Printf.sprintf "%d:%d" ins.bank ins.program)
    | None ->
      (match Mutex.protect fonts_lock (fun () -> Hashtbl.find_opt font_failed ins.font) with
       | Some _ -> "(its SoundFont not read)"
       | None -> Filename.basename ins.font ^ " (loading)")
(* the piano roll's view: its lowest key, first tick, ticks a pixel, grid,
   a new note's length; the drag going on; the note chosen (its index) *)
type roll_drag = NMove of int * int * int * note | NSize of int * note     (* the note's index; the press's tick and key; as it was *)
type roll_view = { mutable low_key : int; mutable rx0 : int; mutable tpp : float; mutable grid : int; mutable note_len : int;
                   mutable rdrag : roll_drag option; mutable rsel : int option; mutable fitted_for : int }
let rv = { low_key = 48; rx0 = 0; tpp = 4.; grid = 240; note_len = 480; rdrag = None; rsel = None; fitted_for = -1 }
let open_roll st mcid = st.roll <- Some mcid; st.steps <- None; rv.rdrag <- None; rv.rsel <- None
(* the step sequencer's view: its steps a bar, all the drums or the usual *)
type steps_view = { mutable per_bar : int; mutable all_drums : bool }
let sv = { per_bar = 16; all_drums = false }
let open_steps st mcid = st.steps <- Some mcid; st.roll <- None
(* a double click on a MIDI clip: a drum track's in the steps, others' in the roll *)
let open_clip st (tr : track) mcid = match tr.instr with Some { bank = 128; _ } -> open_steps st mcid | _ -> open_roll st mcid

(* what a press at (px, py) begins: a clip's header moves it (its ends:
   the fades' handles), its edges trim it, else a selection *)
let drag_at st (ui : Gui.ui) p px py =
  match track_at p py with
  | None -> Select
  | Some (i, tr) when shown_lane st tr.tid <> None ->
    let target = Option.get (shown_lane st tr.tid) in
    let range = target_range tr target in
    let pts = match lane_of tr target with Some a -> a.points | None -> [] in
    (match List.find_opt (fun (f, v) -> abs (x_of st f - px) <= 5 && abs (y_of_value i range v - py) <= 5) pts with
     | Some (f, _) -> Point (tr.tid, target, f, false)
     | None -> Point (tr.tid, target, max 0 (frame_at st px), true))
  | Some (i, tr) when tr.instr <> None ->
    (* a MIDI track: a clip's header moves it, its right edge sizes it *)
    let top = row_y i + 3 in
    (match List.find_opt (fun c -> px >= x_of st c.m_at && px < x_of st (c.m_at + c.m_len) + 4) (List.rev tr.mclips) with
     | Some c when abs (px - x_of st (c.m_at + c.m_len)) <= 5 -> MRight c.mcid
     | Some c when py < top + 14 -> MMove c.mcid
     | _ -> Select)
  | Some (i, tr) ->
    let y = row_y i in
    let top = y + 3 in
    let hit = List.find_opt (fun c -> px >= x_of st c.at - 4 && px < x_of st (clip_end c) + 4) (List.rev tr.clips) in
    match hit with
    | None -> Select
    | Some c ->
      let x0 = x_of st c.at and x1 = x_of st (clip_end c) in
      if py < top + 14 then begin
        let several = let sh, ct = Gui.modifiers ui in sh || ct in
        if px < x0 + 10 + int_of_float (float c.fade_in /. st.zoom) && x1 - x0 > 40 && not several then (st.sel_clips <- [ c.cid ]; Fade_in c.cid)
        else if px >= x1 - 10 - int_of_float (float c.fade_out /. st.zoom) && x1 - x0 > 40 && not several then (st.sel_clips <- [ c.cid ]; Fade_out c.cid)
        else if several then begin
          if List.mem c.cid st.sel_clips then (st.sel_clips <- List.filter (( <> ) c.cid) st.sel_clips; Nothing)
          else (st.sel_clips <- st.sel_clips @ [ c.cid ]; Move c.cid)
        end
        else begin
          if not (List.mem c.cid st.sel_clips) then st.sel_clips <- [ c.cid ];
          Move c.cid
        end
      end
      else if abs (px - x0) <= 5 then (st.sel_clips <- [ c.cid ]; Trim_left c.cid)
      else if abs (px - x1) <= 5 then (st.sel_clips <- [ c.cid ];
                                         if fst (Gui.modifiers ui) then Stretch_right c.cid else Trim_right c.cid)
      else if abs (py - gain_line_y (top + 14) (row_h i - 7 - 14) c.gain) <= 3 then (st.sel_clips <- [ c.cid ]; Gain (c.cid, i))
      else Select

(* the project as the drag going on would leave it *)
let dragged st (ui : Gui.ui) p =
  st.snap_line <- None;
  match st.drag with
  | None | Some ((Select | Box | Nothing), _, _) -> p
  | Some (d, px, py) ->
    let df = int_of_float (float (ui.mx - px) *. st.zoom) in
    let snapped exclude edges df =
      if not (snapping st ui) then df
      else match snap_by st (snap_targets st p ~exclude) (List.map (fun e -> e + df) edges) with
        | Some (d, t) -> st.snap_line <- Some t; df + d
        | None -> df in
    match d with
    | Select | Box | Nothing -> p
    | Move cid ->
      let cids = if List.mem cid st.sel_clips then st.sel_clips else [ cid ] in
      let edges = List.concat_map (fun id -> match find_clip p id with Some (_, c) -> [ c.at; clip_end c ] | None -> []) cids in
      let df = snapped cids edges df in
      let dtrack = match track_at p ui.my, track_at p py with Some (i, _), Some (j, _) -> i - j | _ -> 0 in
      if List.length cids = 1 then
        let to_tid = match track_at p ui.my with Some (_, t) -> Some t.tid | None -> None in
        move p cid ?to_tid df
      else move_many p cids ~dtrack df
    | Trim_left cid -> (match find_clip p cid with
        | Some (_, c) -> let df = snapped [ cid ] [ c.at ] df in trim p cid ~source_len:(source_len st c) ~start_by:df ~end_by:0
        | None -> p)
    | Trim_right cid -> (match find_clip p cid with
        | Some (_, c) -> let df = snapped [ cid ] [ clip_end c ] df in trim p cid ~source_len:(source_len st c) ~start_by:0 ~end_by:df
        | None -> p)
    | Fade_in cid -> (match find_clip p cid with Some (_, c) -> set_fades p cid ~fade_in:(c.fade_in + df) ~fade_out:c.fade_out | None -> p)
    | Fade_out cid -> (match find_clip p cid with Some (_, c) -> set_fades p cid ~fade_in:c.fade_in ~fade_out:(c.fade_out - df) | None -> p)
    | MMove mcid -> (match find_mclip p mcid with
        | Some (_, c) -> let df = snapped [] [ c.m_at ] df in update_mclip p mcid (fun c -> { c with m_at = max 0 (c.m_at + df) })
        | None -> p)
    | MRight mcid -> (match find_mclip p mcid with
        | Some (_, c) -> let df = snapped [] [ c.m_at + c.m_len ] df in
          update_mclip p mcid (fun c -> { c with m_len = max (frames_of_ticks p (ppq / 4)) (c.m_len + df) })
        | None -> p)
    | Stretch_right cid -> (match find_clip p cid with
        | Some (_, c) ->
          let df = snapped [ cid ] [ clip_end c ] df in
          let len = max 64 (c.len + df) in
          set_stretch p cid ~stretch:(c.stretch *. float len /. float c.len) ~pitch:c.pitch
        | None -> p)
    | Gain (cid, i) ->
      let bt = row_y i + 3 + 14 and bh = row_h i - 7 - 14 in
      set_gain p cid (gain_of_line_y bt bh (max bt (min (bt + bh - 1) ui.my)))
    | Point (tid, target, f0, fresh) ->
      (match List.find_index (fun t -> t.tid = tid) p.tracks with
       | Some i ->
         let tr = List.nth p.tracks i in
         let v = value_of_y i (target_range tr target) ui.my in
         let p = if fresh then set_point p tid target f0 v else p in
         move_point p tid target f0 (max 0 (f0 + df)) v
       | None -> p)

(* a track header taken by the mouse: its lower edge (its height), or
   itself (a click chooses it, a drag moves it: mynos-dchy.48, .51, .52) *)
type header_drag = Resize of int * int * int | Grab of int * int * int   (* tid, the press's y (x), its height *)
let header_drag : header_drag option ref = ref None
let track_renaming : (int * string) option ref = ref None
let track_menu : int option ref = ref None             (* the track whose menu is open *)
let clip_menu_at : (int * int) option ref = ref None   (* the clip menu's track and frame *)

(* a track to record into (Mix, Add track; the button under the tracks):
   armed at once *)
let add_audio_track st =
  let p, t = add_track ~name:(Printf.sprintf "Track %d" (List.length (project st).tracks + 1)) (project st) in
  st.hist <- apply st.hist p; st.armed <- [ t ]; st.status <- "A track, armed to record (Rec, or Shift+R)"

(* a stereo track split: itself the left channel, a copy under it the
   right, each in the middle (its clips' chan: no file written) *)
let split_stereo st tid =
  let p = project st in
  match find_track p tid with
  | None -> ()
  | Some t ->
    let stereo c = match Mutex.protect st.lock (fun () -> Hashtbl.find_opt st.sources c.source) with
      | Some src -> src.schannels > 1 | None -> false in
    if t.bus || t.instr <> None || not (List.exists stereo t.clips) then st.status <- "Nothing stereo on that track to split"
    else begin
      let p, copy = duplicate_track p tid in
      let only ch t = { t with clips = List.map (fun c -> { c with chan = ch }) t.clips } in
      let p = map_track p tid (fun t -> { (only 1 t) with name = t.name ^ " L" }) in
      let p = match copy with Some c -> map_track p c (fun t' -> { (only 2 t') with name = t.name ^ " R" }) | None -> p in
      st.hist <- apply st.hist p;
      st.sel_tracks <- tid :: Option.to_list copy;
      st.status <- "Split: the left and the right channel, a mono track each"
    end

(* the two chosen tracks joined into one stereo track: the first's sound
   (its clips as they play, before its effects and fader) on the left,
   the second's on the right, rendered to a file in a thread; the new track
   in the first's place, its settings, the two gone *)
let join_stereo st =
  let p = project st in
  match List.filter (fun t -> List.mem t.tid st.sel_tracks && not t.bus && t.instr = None) p.tracks with
  | [ a; b ] ->
    (* (a split pair: its left channel's track on the left again, whichever
       is above; its name as before the split) *)
    let all_chan n t = t.clips <> [] && List.for_all (fun c -> c.chan = n) t.clips in
    let a, b = if all_chan 2 a && all_chan 1 b then (b, a) else (a, b) in
    let base n = if String.ends_with ~suffix:" L" n || String.ends_with ~suffix:" R" n then String.sub n 0 (String.length n - 2) else n in
    let name = if base a.name = base b.name && base a.name <> a.name then base a.name else a.name ^ " + " ^ b.name in
    let ends = List.concat_map (fun t -> List.map clip_end t.clips) [ a; b ] in
    let starts = List.concat_map (fun t -> List.map (fun c -> c.at) t.clips) [ a; b ] in
    if starts = [] then st.status <- "Nothing on those tracks to join"
    else begin
      let t0 = List.fold_left min max_int starts and t1 = List.fold_left max 0 ends in
      let p1, nt = duplicate_track p a.tid in
      match nt with
      | None -> ()
      | Some nt ->
        let p1 = map_track p1 nt (fun t -> { t with clips = []; name }) in
        let p1 = remove_track (remove_track p1 a.tid) b.tid in
        st.hist <- apply st.hist p1;
        st.sel_tracks <- [ nt ];
        st.status <- "Joining into one stereo track...";
        let dir = takes_dir st in
        (try Unix.mkdir Source.cache_dir 0o755 with _ -> ());
        (try Unix.mkdir dir 0o755 with _ -> ());
        let path = Printf.sprintf "%s/joined-%d.wav" dir (int_of_float (Unix.gettimeofday ())) in
        let rate = p.rate and read = reader st in
        let alone t = { p with tracks = [ { t with fx = []; sends = []; auto = []; volume = 1.; pan = 0.; mute = false; solo = false;
                                                 invert = false; fx_off = false } ];
                               master_fx = []; master_fx_off = false; master_gain = 1. } in
        let pa = alone a and pb = alone b in
        ignore (Thread.create (fun () ->
            let r = try
                let oc = Out_channel.open_bin path in
                Fun.protect ~finally:(fun () -> Out_channel.close oc) (fun () ->
                    output_string oc (Wav.header ~depth:Wav.Float32 ~channels:2 ~rate ~frames:(t1 - t0) ());
                    let sa = Mix.state rate and sb = Mix.state rate in
                    let blk = 4096 in
                    let oa = Array.make (2 * blk) 0. and ob = Array.make (2 * blk) 0. in
                    let buf = Bytes.create (8 * blk) in
                    let t = ref t0 in
                    while !t < t1 do
                      let n = min blk (t1 - !t) in
                      Mix.render ~master:1. ~st:sa pa read !t n oa;
                      Mix.render ~master:1. ~st:sb pb read !t n ob;
                      for f = 0 to n - 1 do
                        Bytes.set_int32_le buf (8 * f) (Int32.bits_of_float ((oa.(2 * f) +. oa.(2 * f + 1)) /. 2.));
                        Bytes.set_int32_le buf (8 * f + 4) (Int32.bits_of_float ((ob.(2 * f) +. ob.(2 * f + 1)) /. 2.))
                      done;
                      Out_channel.output oc buf 0 (8 * n);
                      t := !t + n
                    done;
                    Mix.close sa; Mix.close sb);
                Source.open_file ~rate path
              with e -> Error (Printexc.to_string e) in
            Mutex.protect st.lock (fun () -> st.takes_done <- st.takes_done @ [ (path, r, [ nt ], t0, 0, None) ])) ())
    end
  | _ -> st.status <- "Choose two audio tracks first (click one's name, Ctrl+click the other's)"

let draw_tracks ui st =
  let g = ui.Gui.g and w = Gui.width ui in
  let y0 = tracks_y () in
  let bottom = transport_y ui - scroll_h in
  (* a press on the tracks: what it begins *)
  let p = project st in
  let px, py = ui.press in
  if ui.presses <> st.presses then begin
    st.presses <- ui.presses;
    if px >= header_w && py >= y0 && py < bottom && not (Gui.menu_bar_open 1) then begin
      let d = drag_at st ui p px py in
      (* (on no clip: Ctrl and a drag chooses clips; else the chosen are let go) *)
      let d = if d = Select && snd (Gui.modifiers ui) then Box else d in
      if d = Select then st.sel_clips <- [];
      st.drag <- Some (d, px, py)
    end else st.drag <- None;
    (* a track's header: its lower edge sizes it; its name, or the room
       under its buttons, takes it *)
    if px < header_w && py >= y0 && py < bottom && not (Gui.menu_bar_open 1) then begin
      sync_rows p;
      let i = row_index py in
      if i >= !vfirst && i < List.length p.tracks then begin
        let tr = List.nth p.tracks i and top = row_y i and h = row_h i in
        let renaming = match !track_renaming with Some (t, _) -> t = tr.tid | None -> false in
        if py >= top + h - 5 then header_drag := Some (Resize (tr.tid, py, h))
        else if not renaming && (py < top + 30 || py >= top + 82) then header_drag := Some (Grab (tr.tid, px, py))
      end
    end
  end;
  let vp = dragged st ui p in
  (* what the drag does, said while it goes on *)
  (match st.drag with
   | Some (d, px, _) when d <> Select && d <> Box && d <> Nothing && ui.buttons land 1 <> 0 ->
     let secs = float (int_of_float (float (ui.mx - px) *. st.zoom)) /. float p.rate in
     let clip_of cid = Option.map snd (find_clip vp cid) in
     st.status <- (match d with
         | Move _ -> Printf.sprintf "Moving %+.3f s%s" secs (if List.length st.sel_clips > 1 then Printf.sprintf " (%d clips)" (List.length st.sel_clips) else "")
         | Trim_left _ | Trim_right _ -> Printf.sprintf "Trimming %+.3f s" secs
         | Stretch_right cid -> (match clip_of cid with Some c -> Printf.sprintf "Stretched to %.1f%% of its length (Shift held)" (100. *. c.stretch) | None -> "")
         | MMove _ -> Printf.sprintf "Moving the MIDI clip %+.3f s" secs
         | MRight mcid -> (match find_mclip vp mcid with Some (_, c) -> Printf.sprintf "The MIDI clip %.2f s long" (float c.m_len /. float p.rate) | None -> "")
         | Fade_in cid -> (match clip_of cid with Some c -> Printf.sprintf "Fade in %.2f s" (float c.fade_in /. float p.rate) | None -> "")
         | Fade_out cid -> (match clip_of cid with Some c -> Printf.sprintf "Fade out %.2f s" (float c.fade_out /. float p.rate) | None -> "")
         | Gain (cid, _) -> (match clip_of cid with
             | Some c -> if c.gain <= 0. then "Clip gain: silent" else Printf.sprintf "Clip gain %+.1f dB" (db_of c.gain) | None -> "")
         | Point (tid, target, f0, _) ->
           (match find_track vp tid with
            | Some tr ->
              let f = max 0 (f0 + int_of_float (float (ui.mx - px) *. st.zoom)) in
              let v = match lane_of tr target with Some a -> value_at a.points f | None -> 0. in
              Printf.sprintf "%s %s at %s" (target_name tr target) (target_text tr target v) (time_text p.rate f)
            | None -> "")
         | Select | Box | Nothing -> "")
   | _ -> ());
  let hist = ref st.hist in
  (* (the first shown kept within reach: tracks removed, rows taller) *)
  sync_rows p;
  vfirst := max 0 (min !vfirst (last_first (List.length p.tracks) (bottom - y0)));
  List.iteri (fun i tr ->
      let y = row_y i and th = row_h i in
      if i >= !vfirst && y + th <= bottom then begin
        Gfx.fill g header_w y (w - header_w) th (if i mod 2 = 0 then c_lane else c_lane_alt);
        (* its header *)
        Gfx.fill g 0 y header_w th (if List.mem tr.tid st.sel_tracks then c_track_sel else c_panel);
        Gfx.fill g (header_w - 1) y 1 th c_line;
        Gfx.fill g 0 (y + th - 1) w 1 c_line;
        (* (its lower edge, under the pointer: a grip to size it) *)
        if ui.mx < header_w && ui.my >= y + th - 5 && ui.my < y + th + 1 && !header_drag = None then
          Gfx.fill g (header_w / 2 - 20) (y + th - 4) 40 2 c_dim;
        (match !track_renaming with
         | Some (tid, t) when tid = tr.tid ->
           let t' = Gui.text_field ui 52 6 (y + 4) (header_w - 14) t in
           track_renaming := Some (tid, t');
           if List.mem "\r" ui.keys || List.mem "\n" ui.keys then begin
             if String.trim t' <> "" then hist := apply !hist (rename_track (!hist).now tid (String.trim t'));
             track_renaming := None; ui.field <- 0
           end else if List.mem "\027" ui.keys then (track_renaming := None; ui.field <- 0)
         | _ -> Gfx.with_clip 0 y (header_w - 8) th (fun () -> text ~bold:true g 10 (y + 8) tr.name));
        (* the right button on it: its menu (the chosen tracks') *)
        (* (not on its R: the inputs' menu there) *)
        let on_r = tr.instr = None && Gui.hovered ui (header_w - 62) (y + 32) 26 22 in
        if Gui.right_clicked ui 0 y header_w th && not on_r then begin
          if not (List.mem tr.tid st.sel_tracks) then st.sel_tracks <- [ tr.tid ];
          track_menu := Some tr.tid;
          let n = List.length st.sel_tracks in
          Gui.open_menu ui 15 [ "Rename"; "Duplicate"; "Split into two mono tracks (left, right)";
                                "Join the two chosen into one stereo track"; "-";
                                (if n > 1 then Printf.sprintf "Remove the %d chosen tracks" n else "Remove") ];
          ui.clicked <- false
        end;
        let set p' = hist := apply !hist p' in
        if button ~on:tr.mute ~on_colour:c_mute ui 10 (y + 32) 26 22 "M" then set (toggle_mute (!hist).now tr.tid);
        if button ~on:tr.solo ~on_colour:c_solo ui 40 (y + 32) 26 22 "S" then set (toggle_solo (!hist).now tr.tid);
        let d = db_of tr.volume in
        text ~c:c_dim g 72 (y + 36) (if d = neg_infinity then "-inf" else Printf.sprintf "%+.1f" d);
        (* armed to record (R); a MIDI track: its instrument. R held (or
           right-clicked): what it records, the card's inputs (mynos-dchy.75) *)
        let armed = List.mem tr.tid st.armed in
        if tr.instr = None then begin
          let rx = header_w - 62 and ry = y + 32 in
          let px, py = ui.press in
          let pressed = ui.buttons land 1 <> 0 && px >= rx && px < rx + 26 && py >= ry && py < ry + 22 in
          (match !r_hold with
           | Some (t, t0) when t = tr.tid ->
             if not pressed then r_hold := None
             else if not !r_long && Unix.gettimeofday () -. t0 > 0.45 then (r_long := true; open_input_menu ui st tr.tid)
           | _ -> if pressed then (r_hold := Some (tr.tid, Unix.gettimeofday ()); r_long := false));
          let clicked = button ~on:armed ~on_colour:c_meter_clip ui rx ry 26 22 "R" in
          if clicked && not !r_long then
            st.armed <- (if armed then List.filter (( <> ) tr.tid) st.armed else tr.tid :: st.armed);
          if clicked then r_long := false;
          if Gui.right_clicked ui rx ry 26 22 then open_input_menu ui st tr.tid;
          if Gui.hovered ui rx ry 26 22 && not (Gui.modal_open ()) then
            st.status <- Printf.sprintf "R: %s to record from %s (held, or right-clicked: which input)"
                (if armed then "armed" else "arm it") (input_name tr.input)
        end;
        let shown = shown_lane st tr.tid in
        (match tr.instr with
         | Some ins when shown = None && th >= 80 ->
           let label = instrument_name ins in
           let label = if Gfx.label_width label > header_w - 26 then String.sub label 0 (min (String.length label) ((header_w - 26) / Gfx.char_w)) else label in
           if button ui 10 (y + 58) (header_w - 20) 20 label then (st.instr_pick <- Some (tr.tid, "", 0); ui.field <- 95)
         | _ -> ());
        if button ~on:(shown <> None) ~on_colour:c_auto ui (header_w - 34) (y + 32) 26 22 "A" then
          st.auto_shown <- (if shown <> None then List.remove_assoc tr.tid st.auto_shown else (tr.tid, Volume) :: st.auto_shown);
        (match shown with
         | Some target when th >= 80 ->
           let label = target_name tr target in
           let label = if String.length label > 18 then String.sub label 0 18 else label in
           if button ui 10 (y + 58) (header_w - 20) 20 label then begin
             let ts = targets_of tr in
             st.auto_menu <- Some (tr.tid, ts);
             Gui.open_menu ui 6 (List.map (fun t ->
                 let n = target_name tr t in
                 if lane_of tr t <> None then n ^ "  *" else n) ts);
             (* (a menu moved to stay in the window may open under the
                pointer: the click that opened it chooses nothing) *)
             ui.clicked <- false
           end
         | _ -> ());
        (* its clips *)
        Gfx.with_clip header_w y (w - header_w) (th - 1) (fun () ->
            List.iter (fun c ->
                let x0 = max header_w (x_of st c.at) and x1 = min w (x_of st (clip_end c)) in
                if x1 > x0 then begin
                  let top = y + 3 and h = th - 7 in
                  let chosen = List.mem c.cid st.sel_clips in
                  Gfx.fill g x0 top (x1 - x0) h c_clip;
                  Gfx.fill g x0 top (x1 - x0) 14 (if chosen then c_play else c_clip_head);
                  let shown_src = let id = !Mix.clip_source c in if id = -1 then c.source else id in
                  (match Hashtbl.find_opt st.sources shown_src with
                   | Some src ->
                     let name = match Hashtbl.find_opt st.sources c.source with Some o -> o.sname | None -> src.sname in
                     let label = if Float.abs (c.gain -. 1.) > 0.001 then Printf.sprintf "%s  %+.1f dB" name (db_of c.gain) else name in
                     let label = label ^ (if c.stretch <> 1. then Printf.sprintf "  %.1f%%" (100. *. c.stretch) else "")
                                 ^ (if c.pitch <> 0. then Printf.sprintf "  %+.2f st" c.pitch else "") in
                     Gfx.with_clip x0 top (max 0 (x1 - x0 - 10)) 14 (fun () -> text g (x0 + 12) (top - 1) label);
                     let selected x = match st.sel with
                       | Some (a, b) -> List.mem tr.tid st.sel_tracks && frame_at st x >= a && frame_at st x < b
                       | None -> false in
                     draw_waveform g st src c x0 x1 (top + 14) (h - 14) selected
                   | None -> ());
                  (* the fades: their ramps over the waveform, their handles at the header's ends *)
                  let fx0 = x_of st c.at and fx1 = x_of st (clip_end c) in
                  let fi = int_of_float (float c.fade_in /. st.zoom) and fo = int_of_float (float c.fade_out /. st.zoom) in
                  if fi > 0 then Gfx.line g fx0 (top + h - 1) (fx0 + fi) (top + 14) c_play;
                  if fo > 0 then Gfx.line g (fx1 - fo) (top + 14) fx1 (top + h - 1) c_play;
                  if fx1 - fx0 > 40 then begin
                    Gfx.fill g (fx0 + fi) (top + 2) 8 10 c_text;
                    Gfx.fill g (fx1 - fo - 8) (top + 2) 8 10 c_text
                  end;
                  (* its volume line, dragged up and down *)
                  if h > 30 then begin
                    let gy = gain_line_y (top + 14) (h - 14) c.gain in
                    Gfx.fill g x0 gy (x1 - x0) 1 c_gain_line;
                    let mx = (x0 + x1) / 2 in
                    if x1 - x0 > 20 then Gfx.fill g (mx - 3) (gy - 3) 7 7 c_gain_line
                  end;
                  Gfx.rect g x0 top (x1 - x0) h c_line
                end)
              tr.clips;
            (* its MIDI clips: a header, the notes in small *)
            List.iter (fun c ->
                let x0 = max header_w (x_of st c.m_at) and x1 = min w (x_of st (c.m_at + c.m_len)) in
                if x1 > x0 then begin
                  let top = y + 3 and h = th - 7 in
                  Gfx.fill g x0 top (x1 - x0) h 0x24382C;
                  Gfx.fill g x0 top (x1 - x0) 14 0x3E6B4E;
                  Gfx.with_clip x0 top (max 0 (x1 - x0 - 4)) 14 (fun () ->
                      text g (x0 + 6) (top - 1) (Printf.sprintf "MIDI  %d notes" (List.length c.notes)));
                  (match c.notes with
                   | [] -> ()
                   | l ->
                     let lo = List.fold_left (fun m n -> min m n.key) 127 l and hi = List.fold_left (fun m n -> max m n.key) 0 l in
                     let span = max 12 (hi - lo + 1) in
                     let bh = h - 18 in
                     (* (as they sound: a pattern's repeats, the swing) *)
                     List.iter (fun (s0, e0, key, _) ->
                         let nx0 = x_of st s0 and nx1 = x_of st e0 in
                         let ny = top + 16 + bh - 2 - (key - lo) * (bh - 3) / span in
                         let nx0 = max x0 nx0 and nx1 = min x1 (max (nx0 + 1) nx1) in
                         if nx1 > nx0 then Gfx.fill g nx0 ny (nx1 - nx0) 2 0x9FE0B0)
                       (sounding p c ~from:(frame_at st x0) ~upto:(frame_at st x1 + 1));
                     if c.loop > 0 then begin
                       let lf = frames_of_ticks p c.loop in
                       let k = ref 1 in
                       while c.m_at + !k * lf < c.m_at + c.m_len && x_of st (c.m_at + !k * lf) < x1 do
                         let lx = x_of st (c.m_at + !k * lf) in
                         if lx > x0 then Gfx.fill g lx (top + 14) 1 (h - 14) 0x3E6B4E;
                         incr k
                       done
                     end);
                  Gfx.rect g x0 top (x1 - x0) h c_line
                end)
              tr.mclips;
            (* a double click on a MIDI track: a clip of a bar where empty; on a clip, its notes *)
            if tr.instr <> None && ui.clicked && ui.clicks >= 2 && Gui.hovered ui header_w y (w - header_w) th then begin
              let f = frame_at st ui.mx in
              match List.find_opt (fun c -> f >= c.m_at && f < c.m_at + c.m_len) tr.mclips with
              | Some c -> open_clip st tr c.mcid
              | None ->
                let bar = int_of_float (bar_frames p) in
                let at = (max 0 f) / max 1 bar * bar in
                hist := apply !hist (fst (add_mclip (!hist).now tr.tid ~at ~len:bar []));
                st.status <- "A MIDI clip of a bar: double-click it for its notes"
            end;
            (* a take being recorded on it: a box from where it goes to the
               playhead, its waveform as it comes (the owner's, 2026-12-29) *)
            (match st.recording with
             | Some rc when List.exists (fun tk -> tk.ttid = tr.tid) rc.takes ->
               let tk = List.find (fun tk -> tk.ttid = tr.tid) rc.takes in
               let x0 = max header_w (x_of st rc.place) and x1 = min w (x_of st (max rc.place rc.pos)) in
               if x1 > x0 then begin
                 let top = y + 3 and h = th - 7 in
                 Gfx.fill g x0 top (x1 - x0) h 0x4A1E22;
                 Gfx.rect g x0 top (x1 - x0) h c_meter_clip;
                 Gfx.with_clip x0 top (x1 - x0) 14 (fun () -> text ~bold:true ~c:c_text g (x0 + 4) (top - 1) "Recording");
                 if rc.i0 <> None && tk.tnpeaks > 0 then begin
                   let origin = rc.t0 - rc.trip0 and pf = max 1 rc.peak_frames in
                   let mid = top + 14 + (h - 14) / 2 and half = float ((h - 14) / 2 - 1) in
                   for x = x0 to x1 - 1 do
                     let fa = frame_at st x - origin and fb = frame_at st (x + 1) - origin in
                     let ka = max 0 (fa / pf) and kb = min (tk.tnpeaks - 1) (max (fa / pf) (fb / pf)) in
                     let m = ref 0. in
                     for k = ka to kb do if tk.tpeaks.(k) > !m then m := tk.tpeaks.(k) done;
                     let hh = int_of_float (Float.min 1. !m *. half) in
                     if hh > 0 then Gfx.fill g x (mid - hh) 1 (2 * hh) 0xE8A0A0
                   done
                 end
               end
             | _ -> ());
            (* the grid's lines, over the clips (the owner's): bars solid,
               beats dotted when they are far enough apart *)
            if st.grid then begin
              (* (the tempo map's beats: a change moves them) *)
              let last = frame_at st w in
              List.iter (fun (f, bar, _) ->
                  let x = x_of st f in
                  let beats = beat_frames ~at:f p /. st.zoom >= 12. in
                  if x >= header_w && (bar || beats) then begin
                    if bar then Gfx.fill g x y 1 (th - 1) 0x8A96A3
                    else begin
                      let yy = ref (y + 1) in
                      while !yy < y + th - 1 do Gfx.fill g x !yy 1 1 0x5E6975; yy := !yy + 3 done
                    end
                  end) (beats_between p (max 0 st.first) (last + 1))
            end;
            (* the crossfades where clips overlap: an X over each *)
            if List.length tr.clips > 1 then
              List.iter (fun (f0, f1, _, _) ->
                  let xa = x_of st f0 and xb = x_of st f1 and top = y + 17 and bot = y + th - 5 in
                  if xb > header_w && xa < w then begin
                    Gfx.fill g xa top (max 1 (xb - xa)) (bot - top) 0x3A2F14;
                    Gfx.line g xa top xb bot 0xF2B33D;
                    Gfx.line g xa bot xb top 0xF2B33D
                  end)
                (Mix.crossfades p.rate tr.clips);
            (* its automation shown: the lane's line over the clips, its points *)
            match shown_lane st tr.tid with
            | None -> ()
            | Some target ->
              let range = target_range tr target in
              let top, h = lane_box i in
              let yv v = y_of_value i range v in
              (match lane_of tr target with
               | None ->
                 let yy = yv (static_value tr target) in
                 let x = ref header_w in
                 while !x < w do Gfx.fill g !x yy 6 1 c_auto; x := !x + 10 done
               | Some a ->
                 let pts = a.points in
                 let (f0, v0) = List.hd pts and (fl, vl) = List.nth pts (List.length pts - 1) in
                 let xa = x_of st f0 and xl = x_of st fl in
                 if xa > header_w then Gfx.fill g header_w (yv v0) (min w xa - header_w) 2 c_auto;
                 if xl < w then Gfx.fill g (max header_w xl) (yv vl) (w - max header_w xl) 2 c_auto;
                 let rec segs = function
                   | (fa, va) :: ((fb, vb) :: _ as rest) ->
                     let x0 = x_of st fa and x1 = x_of st fb in
                     if x1 >= header_w && x0 < w then begin
                       Gfx.line g x0 (yv va) x1 (yv vb) c_auto;
                       Gfx.line g x0 (yv va + 1) x1 (yv vb + 1) c_auto
                     end;
                     segs rest
                   | _ -> () in
                  segs pts;
                 List.iter (fun (f, v) ->
                     let x = x_of st f and yy = yv v in
                     if x >= header_w - 4 && x < w + 4 then begin
                       Gfx.fill g (x - 3) (yy - 3) 7 7 c_text;
                       Gfx.rect g (x - 3) (yy - 3) 7 7 c_auto;
                       (* the right button on a point: away *)
                       if Gui.right_clicked ui (x - 5) (yy - 5) 11 11 then
                         hist := apply !hist (remove_point (!hist).now tr.tid target f)
                     end)
                   pts);
              let label = target_name tr target in
              text ~c:c_auto g (header_w + 6) (top + h - 18) label)
      end)
    vp.tracks;
  st.hist <- !hist;
  (* a header taken: sized, or moved (a line where it goes), or clicked *)
  (match !header_drag with
   | Some (Resize (tid, py0, h0)) ->
     if ui.buttons land 1 <> 0 then Hashtbl.replace heights tid (max min_track_h (min max_track_h (h0 + ui.my - py0)))
     else header_drag := None
   | Some (Grab (tid, _, py0)) ->
     let p = project st in
     sync_rows p;
     let moved = abs (ui.my - py0) > 5 and n = List.length p.tracks in
     let place () = max 0 (min n (row_index ui.my)) in
     if ui.buttons land 1 <> 0 then begin
       if moved then begin
         let ly = row_y (place ()) in
         Gfx.fill g 0 (ly - 1) w 3 c_play;
         st.status <- "Moving the track: let go where it goes"
       end
     end else begin
       header_drag := None;
       match List.find_index (fun t -> t.tid = tid) p.tracks with
       | None -> ()
       | Some cur ->
         if moved then begin
           let t = place () in
           let t = if t > cur then t - 1 else t in
           if t <> cur then (edit st (fun p -> move_track p tid t); st.status <- "Track moved (the mixer too)")
         end else begin
           (* a click: on a chosen track's name (or twice), renaming it;
              else it chosen (Shift or Ctrl: one more, or one less) *)
           let shift, ctrl = Gui.modifiers ui in
           let on_name = py0 < row_y cur + 30 in
           if on_name && (ui.clicks >= 2 || st.sel_tracks = [ tid ]) then begin
             (match find_track p tid with Some t -> track_renaming := Some (tid, t.name); Gui.field_select_all ui 52 t.name | None -> ())
           end else if shift || ctrl then
             st.sel_tracks <- (if List.mem tid st.sel_tracks then List.filter (( <> ) tid) st.sel_tracks else st.sel_tracks @ [ tid ])
           else (st.sel_tracks <- [ tid ]; st.sel <- None)
         end
     end
   | None -> ());
  (* the right button on a clip: its menu, for the chosen clips (this one
     chosen first if it was not: mynos-dchy.47) *)
  (if Gui.right_clicked ui header_w y0 (w - header_w) (bottom - y0) then
     let p = project st in
     match track_at p ui.my with
     | Some (_, tr) when shown_lane st tr.tid = None && tr.instr = None ->
       (match List.find_opt (fun c -> ui.mx >= x_of st c.at && ui.mx < x_of st (clip_end c)) (List.rev tr.clips) with
        | Some c ->
          if not (List.mem c.cid st.sel_clips) then st.sel_clips <- [ c.cid ];
          clip_menu_at := Some (tr.tid, max 0 (frame_at st ui.mx));
          let n = List.length st.sel_clips in
          let s = if n > 1 then Printf.sprintf " (%d clips)" n else "" in
          Gui.open_menu ui 14 [ "Normalize: peak to -1 dB" ^ s; "Normalize to -14 LUFS" ^ s; "Gain +1 dB" ^ s; "Gain -1 dB" ^ s;
                                "Stretch and transpose..."; "-"; "Split here";
                                (match st.sel with Some _ -> "Split at the selection's edges" | None -> "Split at the selection (drag one first)");
                                "Remove the split (join the clips)" ^ s;
                                "-"; "Remove" ^ s ];
          ui.clicked <- false
        | None -> ())
     | _ -> ());
  (* under the last track: one more, to record into *)
  (let y = row_y (List.length (project st).tracks) + 6 in
   if y >= y0 && y + 24 <= bottom && button ui 10 y (header_w - 20) 24 "+ Track" then add_audio_track st);
  let p = project st in
  (* the drag: a selection follows it; the others end in an edit (undone at once) *)
  let n = List.length p.tracks in
  (match st.drag with
   | Some (Box, px, py) when ui.buttons land 1 <> 0 ->
     let x0 = min px ui.mx and x1 = max px ui.mx and yt = min py ui.my and yb = max py ui.my in
     Gfx.rect g x0 yt (max 1 (x1 - x0)) (max 1 (yb - yt)) c_play
   | Some (Box, px, py) when ui.buttons land 1 = 0 ->
     let a = frame_at st (min px ui.mx) and b = frame_at st (max px ui.mx) in
     let t0 = max 0 (min (n - 1) (row_index (min py ui.my))) and t1 = max 0 (min (n - 1) (row_index (max py ui.my))) in
     st.sel_clips <- List.concat (List.filteri (fun i _ -> i >= t0 && i <= t1) p.tracks
                                  |> List.map (fun t -> List.filter_map (fun c -> if c.at < b && clip_end c > a then Some c.cid else None) t.clips));
     st.status <- Printf.sprintf "%d clip%s chosen" (List.length st.sel_clips) (if List.length st.sel_clips = 1 then "" else "s");
     st.drag <- None
   | Some (Select, px, py) when ui.buttons land 1 <> 0 && abs (ui.mx - px) > 1 ->
     let a = snap_frame st ui p (max 0 (frame_at st px)) in
     let b = snap_frame st ui p (max 0 (frame_at st ui.mx)) in
     let t0 = max 0 (min (n - 1) (row_index py)) and t1 = max 0 (min (n - 1) (row_index ui.my)) in
     let lo = min t0 t1 and hi = max t0 t1 in
     st.sel <- Some (min a b, max a b);
     st.sel_tracks <- List.filteri (fun i _ -> i >= lo && i <= hi) p.tracks |> List.map (fun t -> t.tid);
     st.playhead <- min a b
   | Some (Select, px, _) when ui.buttons land 1 = 0 ->
     if abs (ui.mx - px) <= 1 then begin            (* a click: the playhead there, no selection *)
       st.sel <- None; st.playhead <- snap_frame st ui p (max 0 (frame_at st px)); st.snap_line <- None
     end;
     st.drag <- None
   | Some (d, px, py) when ui.buttons land 1 = 0 ->
     let fresh = match d with Point (_, _, _, f) -> f | _ -> false in
     if fresh || abs (ui.mx - px) > 1 || abs (ui.my - py) > 1 then st.hist <- apply st.hist (dragged st ui p);
     st.drag <- None
   | _ -> ());
  (match st.drag with Some ((Nothing), _, _) when ui.buttons land 1 = 0 -> st.drag <- None | _ -> ());
  (match st.sel with Some (a, b) when b - a < 2 -> st.sel <- None | _ -> ());
  (* where the drag snapped: a line *)
  (match st.snap_line with
   | Some f when st.drag <> None ->
     let x = x_of st f in
     if x >= header_w && x < w then Gfx.fill g x (timeline_y ()) 1 (bottom - timeline_y ()) 0xFFD54A
   | _ -> ());
  (* the playhead *)
  let x = x_of st st.playhead in
  if x >= header_w && x < w then Gfx.fill g x (timeline_y ()) 1 (bottom - timeline_y ()) c_play;
  (* the scroll bar: the whole project, the part seen; dragged *)
  let sy = bottom and sw = w - header_w in
  Gfx.fill g 0 sy w scroll_h c_panel;
  Gfx.fill g header_w (sy + 3) sw (scroll_h - 6) c_bg;
  let total = max 1 (max (length p) (frame_at st w)) in
  let seen = frame_at st w - st.first in
  let tx = header_w + int_of_float (float st.first /. float total *. float sw) in
  let tw = max 16 (int_of_float (float seen /. float total *. float sw)) in
  Gfx.fill g tx (sy + 2) tw (scroll_h - 4) c_panel_hi;
  Gfx.rect g tx (sy + 2) tw (scroll_h - 4) c_dim;
  let px0, py0 = ui.press in
  if ui.buttons land 1 <> 0 && py0 >= sy && py0 < sy + scroll_h && px0 >= header_w then
    st.first <- max 0 (int_of_float (float (ui.mx - header_w - tw / 2) /. float sw *. float total));
  (* the tracks scrolled: a bar at the right where they do not all fit;
     the wheel over their names *)
  let n = List.length p.tracks in
  let fits = max 1 (n - last_first n (bottom - y0)) in
  if n > fits then begin
    let bx = w - 8 and bh = bottom - y0 in
    Gfx.fill g bx y0 8 bh c_panel;
    let th = max 16 (bh * fits / n) in
    let ty = y0 + (bh - th) * !vfirst / max 1 (n - fits) in
    Gfx.fill g (bx + 1) ty 6 th c_panel_hi;
    if ui.clicked && Gui.hovered ui bx y0 8 bh then
      vfirst := max 0 (min (n - fits) ((ui.my - y0) * n / bh - fits / 2))
  end;
  if ui.wheel <> 0 && ui.mx < header_w && ui.my >= y0 && ui.my < bottom then begin
    vfirst := max 0 (min (n - fits) (!vfirst + ui.wheel));
    ui.wheel <- 0
  end

let draw_status ui st =
  let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
  let p = project st in
  Gfx.fill g 0 (h - status_h) w status_h c_panel;
  Gfx.fill g 0 (h - status_h) w 1 c_line;
  let sel = match st.sel with
    | Some (a, b) -> Printf.sprintf "Selection %s - %s (%s)" (time_text p.rate a) (time_text p.rate b) (time_text p.rate (b - a))
    | None -> "No selection: drag across a track" in
  text ~c:c_dim g 10 (h - status_h + 2) sel;
  let right = Printf.sprintf "%d Hz  %d tracks  %s" p.rate (List.length p.tracks) (if st.status = "" then "" else "  " ^ st.status) in
  text ~c:c_dim g (w - 10 - Gfx.label_width right) (h - status_h + 2) right

(* ---- the demo: a gig made up (its waveform only: no sound yet) ---- *)
let demo_source ~rate ~secs =
  let frames = rate * secs in
  let nb = (frames + Peaks.block - 1) / Peaks.block in
  let fine = Bigarray.Array1.create Bigarray.float32 Bigarray.c_layout (nb * 2 * 2) in
  (* songs: (start s, length s, loudness) with pauses and applause between *)
  let songs = [ (20, 245, 0.55); (290, 212, 0.7); (528, 301, 0.6); (860, 188, 0.8); (1075, 276, 0.5); (1380, 330, 0.75); (1735, 60, 0.3) ] in
  let rnd = Random.State.make [| 7 |] in
  for j = 0 to nb - 1 do
    let t = float (j * Peaks.block) /. float rate in
    let env = List.fold_left (fun e (s, l, a) ->
        let s = float s and l = float l in
        if t >= s && t < s +. l then
          let x = (t -. s) /. l in
          let shape = Float.min 1. (Float.min (x *. 12.) ((1. -. x) *. 20.)) in
          let beat = 0.75 +. 0.25 *. Float.abs (sin (t *. 7.3)) in
          let verse = 0.8 +. 0.2 *. sin (t /. 9.) in
          Float.max e (a *. shape *. beat *. verse)
        else if t >= s +. l && t < s +. l +. 6. then Float.max e 0.12 *. (1. -. (t -. s -. l) /. 6.)   (* applause *)
        else e) 0.004 songs in
    for c = 0 to 1 do
      let r = 0.55 +. 0.45 *. Random.State.float rnd 1. in
      let r' = 0.55 +. 0.45 *. Random.State.float rnd 1. in
      fine.{(j * 2 + c) * 2} <- -. env *. r;
      fine.{(j * 2 + c) * 2 + 1} <- env *. r'
    done
  done;
  let peaks = Peaks.of_fine ~channels:2 ~frames fine in
  { sname = "gig-2026-11-28.wav"; schannels = 2; srate = rate; sframes = frames; peaks; spath = "";
    read = (fun _ n -> (Array.make (2 * n) 0., 2)); mread = (fun _ n -> (Array.make (2 * n) 0., 2)) }

let demo () =
  let rate = 48000 in
  let sources = Hashtbl.create 4 in
  let gig = demo_source ~rate ~secs:1800 in
  Hashtbl.replace sources 1 gig;
  let p = empty rate in
  let p, t1 = add_track ~name:"Gig (stereo)" p in
  let p, _ = add_track ~name:"Audience" p in
  let p, _ = add_clip p t1 ~source:1 ~src_start:0 ~len:gig.sframes ~at:0 in
  let songs = Peaks.sounds ~gap:(rate * 4) ~min:(rate * 30) gig.peaks in
  let p = List.fold_left (fun (p, i) (a, b) -> (fst (add_region p ~name:(Printf.sprintf "Song %d" i) a b), i + 1)) (p, 1) songs |> fst in
  (p, sources)

(* ---- sources opened ---- *)
let of_source (s : Source.t) =
  (* (two channels the same: a mono source, mynos-dchy.74) *)
  { sname = s.Source.name; schannels = (if s.Source.same then 1 else s.Source.info.Wav.channels); srate = s.Source.info.Wav.rate;
    sframes = s.Source.info.Wav.frames; peaks = s.Source.peaks; read = Source.read_play s; mread = Source.read_mix s;
    spath = s.Source.path }

(* ---- clips stretched and transposed (mynos-dchy.21): the source made
   once from the clip's own, stretched by Stretch (by the pitch's ratio
   too) into a float WAV whose rate is the project's times that ratio, then
   opened as any file, so resampled to the project's rate: the length
   kept, the pitch moved. Cached by name; a clip plays silence until its
   source is made. ---- *)
type made = Making of float ref | Made of int | Unmade of string
let made : (int * float * float, made) Hashtbl.t = Hashtbl.create 4      (* (under st.lock) *)
let next_made = ref (-1000)                                              (* (their numbers: below 0, never saved) *)
let plain c = c.stretch = 1. && c.pitch = 0.
let made_key c = (c.source, c.stretch, c.pitch)
let stretching_shown = ref false

let make_stretched st ((sid, stretch, pitch) as key) =
  match Mutex.protect st.lock (fun () -> Hashtbl.find_opt st.sources sid) with
  | None -> ()                                                           (* (its file not open yet: later) *)
  | Some src ->
    let prog = ref 0. in
    Mutex.protect st.lock (fun () -> Hashtbl.replace made key (Making prog));
    Play.detach (fun () ->
        let prate = (project st).rate in
        let p = 2. ** (pitch /. 12.) in
        let rate' = max 1000 (int_of_float (Float.round (float prate *. p))) in
        let ch = src.schannels and frames = src.sframes in
        let ratio = stretch *. p in
        let base = Filename.remove_extension (Filename.basename (if src.spath <> "" then src.spath else src.sname)) in
        let path = Printf.sprintf "%s/%s.%d.s%.4f.p%.3f.%d.wav" Source.cache_dir base frames stretch pitch rate' in
        let fail why = Mutex.protect st.lock (fun () -> Hashtbl.replace made key (Unmade why)) in
        try
          if not (Sys.file_exists path) then begin
            (try Unix.mkdir Source.cache_dir 0o755 with Unix.Unix_error _ -> ());
            let tmp = path ^ ".part" in
            let out_frames = int_of_float (Float.round (float frames *. ratio)) in
            Out_channel.with_open_bin tmp (fun oc ->
                output_string oc (Wav.header ~depth:Wav.Float32 ~channels:ch ~rate:rate' ~frames:out_frames ());
                let write a k =
                  let b = Bytes.create (4 * k * ch) in
                  for i = 0 to k * ch - 1 do Bytes.set_int32_le b (4 * i) (Int32.bits_of_float a.(i)) done;
                  output_bytes oc b in
                ignore (Stretch.run ~ch ~frames ~ratio ~read:(fun a k -> fst (src.read a k)) ~write
                          ~progress:(fun f -> prog := 0.85 *. f) ()));
            Sys.rename tmp path
          end;
          match Source.open_file ~rate:prate ~progress:(fun f -> prog := 0.85 +. 0.15 *. f) path with
          | Ok s ->
            Mutex.protect st.lock (fun () ->
                let id = !next_made in
                decr next_made;
                Hashtbl.replace st.sources id (of_source s);
                Hashtbl.replace made key (Made id))
          | Error e -> fail e
        with e -> fail (Printexc.to_string e))

(* the clips' sources made, those not yet started; how far the making is *)
let stretch_jobs st =
  let p = project st in
  List.iter (fun t -> List.iter (fun c ->
      if not (plain c) && not (Mutex.protect st.lock (fun () -> Hashtbl.mem made (made_key c))) then make_stretched st (made_key c))
      t.clips) p.tracks;
  Mutex.protect st.lock (fun () ->
      Hashtbl.fold (fun _ m acc -> match m, acc with Making f, None -> Some !f | Making f, Some g -> Some (Float.min !f g) | _ -> acc) made None)

(* the MIDI tracks' SoundFonts loaded, those not yet started: the one loading *)
let font_jobs st =
  let p = project st in
  List.iter (fun t -> match t.instr with
      | Some ins when ins.font <> "" && Mix.font ins.font = None ->
        let busy = Mutex.protect fonts_lock (fun () ->
            let b = Hashtbl.mem font_pending ins.font || Hashtbl.mem font_failed ins.font in
            if not b then Hashtbl.replace font_pending ins.font ();
            b) in
        if not busy then
          ignore (Thread.create (fun path ->
              (match Sf2.load path with
               | Ok f -> Mix.add_font path f
               | Error e -> Mutex.protect fonts_lock (fun () -> Hashtbl.replace font_failed path e));
              Mutex.protect fonts_lock (fun () -> Hashtbl.remove font_pending path)) ins.font)
      | _ -> ()) p.tracks;
  Mutex.protect fonts_lock (fun () -> Hashtbl.fold (fun k () _ -> Some k) font_pending None)
let font_shown = ref false

(* a MIDI track added: the SoundFont last used, else one asked for *)
let add_midi st =
  match default_font () with
  | Some f ->
    let p, t = add_midi_track (project st) { font = f; bank = 0; program = 0 } in
    st.hist <- apply st.hist p;
    st.status <- "A MIDI track: double-click its lane for a clip, its instrument under its name";
    ignore t
  | None ->
    (* (no SoundFont yet: the track, and the picker saying how to get one) *)
    let p, t = add_midi_track (project st) { font = ""; bank = 0; program = 0 } in
    st.hist <- apply st.hist p;
    st.instr_pick <- Some (t, "", 0)

(* a drum track: the SoundFont's drums (bank 128), a clip of four bars
   repeating a pattern of one, opened in the step sequencer *)
let add_drums st =
  match default_font () with
  | Some f ->
    let p = project st in
    let p, t = add_midi_track ~name:"Drums" p { font = f; bank = 128; program = 0 } in
    (* (a bar in the meter where the playhead is: the tempo map's) *)
    let bar = bar_ticks_at p st.playhead in
    let at = int_of_float (frame_of_bar p (fst (bar_beat p st.playhead) - 1)) in
    let p, mc = add_mclip p t ~at ~len:(frames_of_ticks_at p at (4 * bar)) [] in
    let p = update_mclip p mc (fun c -> { c with loop = bar }) in
    st.hist <- apply st.hist p;
    open_steps st mc;
    st.status <- "A drum track: click the steps; its kit under its name"
  | None ->
    let p = project st in
    let p, t = add_midi_track ~name:"Drums" p { font = ""; bank = 128; program = 0 } in
    let bar = bar_ticks_at p st.playhead in
    let at = int_of_float (frame_of_bar p (fst (bar_beat p st.playhead) - 1)) in
    let p, mc = add_mclip p t ~at ~len:(frames_of_ticks_at p at (4 * bar)) [] in
    st.hist <- apply st.hist (update_mclip p mc (fun c -> { c with loop = bar }));
    st.instr_pick <- Some (t, "", 0)

(* a Standard MIDI File: a MIDI track a part (channel 10: drums), its notes
   in a clip from the start; the project's tempo its, if nothing else is
   there yet *)
let import_midi ?(at = 0) st path =
  match Smf.read path with
  | Error e -> st.status <- Filename.basename path ^ ": " ^ e
  | Ok m ->
    let p = project st in
    (* (into an empty project: its tempo map too, mynos-dchy.63) *)
    let p = if p.tracks = [] then
        (let tempo, meter, tmap = tmap_of_midi ~tempo:m.Smf.tempo m.Smf.tempos m.Smf.meters in
         { p with tempo; meter; tmap }) else p in
    let font = Option.value (default_font ()) ~default:"" in
    let p = List.fold_left (fun p (part : Smf.part) ->
        let drums = part.channel = 9 in
        let name = if part.name <> "" then part.name else if drums then "Drums" else Printf.sprintf "MIDI %d" (part.channel + 1) in
        let p, tid = add_midi_track ~name p { font; bank = (if drums then 128 else 0); program = (if drums then 0 else part.program) } in
        let notes = List.map (fun (n : Smf.note) -> { key = n.key; vel = n.vel; tick = n.start; dur = n.len }) part.notes in
        let last = List.fold_left (fun m (n : note) -> max m (n.tick + n.dur)) 0 notes in
        let bar = Edit.ppq * 4 * max 1 (fst p.meter) / max 1 (snd p.meter) in
        let len_ticks = (last + bar - 1) / bar * bar in
        fst (add_mclip p tid ~at ~len:(frames_of_ticks p (max bar len_ticks)) notes)) p m.Smf.parts in
    st.hist <- apply st.hist p;
    st.status <- Printf.sprintf "%s: %d part%s%s" (Filename.basename path) (List.length m.Smf.parts)
        (if List.length m.Smf.parts = 1 then "" else "s")
        (if font = "" then " (choose a SoundFont: under a track's name)" else "")

(* the MIDI tracks into a Standard MIDI File (format 1, beside the project,
   else in /home/user): a part a track, its clips' notes where they are;
   drums on channel 10, the others each their own *)
let export_midi st =
  let p = project st in
  let midi = List.filter (fun t -> t.instr <> None && t.mclips <> []) p.tracks in
  if midi = [] then st.status <- "No MIDI track with notes to export"
  else begin
    let next = ref 0 in
    let parts = List.map (fun t ->
        let ins = Option.get t.instr in
        let ch = if ins.bank = 128 then 9 else (let c = !next in incr next; if c >= 9 then c + 1 else c) land 15 in
        let notes = List.concat_map (fun c ->
            let off = ticks_of_frames p c.m_at and stop = ticks_of_frames_at p c.m_at c.m_len in
            List.filter_map (fun (n : note) ->
                if n.tick >= stop then None
                else Some { Smf.ch; key = n.key; vel = n.vel; start = off + n.tick; len = max 1 (min n.dur (stop - n.tick)) }) c.notes) t.mclips in
        { Smf.name = t.name; channel = ch; program = ins.program; notes = List.sort (fun a b -> compare a.Smf.start b.Smf.start) notes }) midi in
    let base = match st.path with Some f -> Filename.remove_extension f | None -> (Source.home ^ "/euterpe") in
    let path = base ^ ".mid" in
    match Out_channel.with_open_bin path (fun oc -> output_string oc (let tempos, meters = midi_of_tmap p in Smf.to_string { Smf.tempo = p.tempo; parts; tempos; meters })) with
    | () -> st.status <- Printf.sprintf "Exported %s (%d part%s)" path (List.length parts) (if List.length parts = 1 then "" else "s")
    | exception Sys_error e -> st.status <- "Not exported: " ^ e
  end

(* a file opened in a thread of its own (its waveform computed once) *)
(* where each file being opened goes on the timeline (the playhead when
   it was chosen: the owner's, 2026-12-29) *)
let import_at : (string, int) Hashtbl.t = Hashtbl.create 4
(* the files being opened, in the order they were asked for: their tracks
   added in that order, whichever finishes first (a gig's channels 1 to
   14 as 1 to 14, mynos-dchy.77); those finished early, waiting *)
let import_order : string list ref = ref []
(* the sources whose waveform is still being made: once made, two channels
   found the same make the source mono (mynos-dchy.74) *)
let waves_pending : (int * Source.t) list ref = ref []
let waves_done = ref 0                   (* (of those pending since the last time none were) *)
let import_ready : (string * (Source.t, string) result) list ref = ref []

(* the files being opened (their waveforms made: a gig's 14 tracks of 2 h
   read whole, mynos-dchy.77): on domains of their own, a core fewer than
   the machine's (the window's and the playing's kept free; one at least),
   each taking the next file. In threads they shared one core with the
   window, which the native build drew only once the first files were done *)
let import_jobs : (unit -> unit) Queue.t = Queue.create ()
let import_lock = Mutex.create ()
let import_workers = ref 0
let import_job (job : unit -> unit) =
  let most = max 1 (Pool.size - 1) in
  let spawn = Mutex.protect import_lock (fun () ->
      Queue.push job import_jobs;
      if !import_workers < most then (incr import_workers; true) else false) in
  if spawn then begin
    let rec work () =
      match Mutex.protect import_lock (fun () ->
          if Queue.is_empty import_jobs then (decr import_workers; None) else Some (Queue.pop import_jobs)) with
      | None -> ()
      | Some j -> (try j () with _ -> ()); work () in
    if Pool.size > 1 then ignore (Domain.spawn (fun () -> Pool.small_heap (); work ()))
    else ignore (Thread.create work ())
  end

let open_file ?(at = 0) st path =
  if List.exists (Filename.check_suffix (String.lowercase_ascii path)) [ ".mid"; ".midi" ] then import_midi ~at st path else
  let prog = ref 0. in
  Hashtbl.replace import_at path at;
  import_order := !import_order @ [ path ];
  Mutex.protect st.lock (fun () -> st.importing <- (path, prog) :: st.importing);
  import_job (fun () ->
      (* (the first file gives the project its rate; the others resampled to it) *)
      let rate = if (project st).tracks = [] then None else Some (project st).rate in
      let r = try Source.open_file ~background:import_job ?rate ~progress:(fun f -> prog := f) path
        with e -> Error (Filename.basename path ^ ": " ^ Printexc.to_string e) in
      Mutex.protect st.lock (fun () ->
          st.importing <- List.filter (fun (p, _) -> p <> path) st.importing;
          st.imported <- st.imported @ [ (path, r) ]))

(* those opened since the last frame: a track each *)
let take_imports st =
  let arrived = Mutex.protect st.lock (fun () -> let l = st.imported in st.imported <- []; l) in
  (* (in the order asked for: the first's, then the next's once it is
     here; one not in the order (a resampled one's second coming) at once) *)
  let unordered, ordered = List.partition (fun (p, _) -> not (List.mem p !import_order)) arrived in
  import_ready := !import_ready @ ordered;
  let rec heads acc =
    match !import_order with
    | p :: rest ->
      (match List.assoc_opt p !import_ready with
       | Some r ->
         import_order := rest;
         import_ready := (let rec drop = function [] -> [] | (q, _) :: t when q = p -> t | x :: t -> x :: drop t in drop !import_ready);
         heads ((p, r) :: acc)
       | None -> List.rev acc)
    | [] -> List.rev acc in
  let done_ = unordered @ heads [] in
  List.iter (fun (path, r) ->
      match r with
      | Error e -> st.status <- e
      | Ok s when (project st).tracks <> [] && s.Source.info.Wav.rate <> (project st).rate ->
        (* (at another rate than the project's: resampled first, in a thread,
           then here again: mynos-dchy.12) *)
        let rate = (project st).rate and prog = ref 0. in
        let label = path ^ " (resampled)" in
        Mutex.protect st.lock (fun () -> st.importing <- (label, prog) :: st.importing);
        st.status <- Printf.sprintf "%s: %d Hz, resampled to the project's %d Hz" s.Source.name s.Source.info.Wav.rate rate;
        ignore (Thread.create (fun () ->
            let r = Source.resampled ~progress:(fun f -> prog := f) s rate in
            Mutex.protect st.lock (fun () ->
                st.importing <- List.filter (fun (p, _) -> p <> label) st.importing;
                st.imported <- st.imported @ [ (path, r) ])) ())
      | Ok s ->
        let src = of_source s in
        let p = project st in
        let p = if p.tracks = [] then { p with rate = src.srate } else p in
        let id, p = fresh p in
        Mutex.protect st.lock (fun () -> Hashtbl.replace st.sources id src);
        if not (Peaks.whole s.Source.peaks) then waves_pending := (id, s) :: !waves_pending;
        let p, tid = add_track ~name:(Filename.remove_extension src.sname) p in
        let at = Option.value ~default:0 (Hashtbl.find_opt import_at path) in
        Hashtbl.remove import_at path;
        let p, _ = add_clip p tid ~source:id ~src_start:0 ~len:src.sframes ~at in
        st.hist <- apply st.hist p;
        if src.srate <> p.rate then
          st.status <- Printf.sprintf "%s: %d Hz, the project %d Hz: not resampled" src.sname src.srate p.rate
        else st.status <- Printf.sprintf "%s: %s, %d Hz, %d channel%s" src.sname (time_text src.srate src.sframes) src.srate
              src.schannels (if src.schannels = 1 then (if s.Source.same then " (its two the same: played as one)" else "") else "s");
        ignore path)
    done_

(* the takes opened since the last frame: a clip on each armed track, from
   the timeline's frame the recording began at (what came before it, the
   round trip, left out) *)
let take_takes st =
  let l = Mutex.protect st.lock (fun () -> let l = st.takes_done in st.takes_done <- []; l) in
  List.iter (fun (_, r, tids, at, skip, len) ->
      match r with
      | Error e -> st.status <- "The take: " ^ e
      | Ok s ->
        let src = of_source s in
        let p = project st in
        let id, p = fresh p in
        Mutex.protect st.lock (fun () -> Hashtbl.replace st.sources id src);
        (* (a take beginning after its place: later there, not cut) *)
        let at, skip = if skip < 0 then (at - skip, 0) else (at, skip) in
        let skip = min skip (src.sframes - 1) in
        let len = match len with Some l -> min l (src.sframes - skip) | None -> src.sframes - skip in
        let p = List.fold_left (fun p tid -> fst (add_clip p tid ~source:id ~src_start:skip ~len ~at)) p tids in
        st.hist <- apply st.hist p;
        st.status <- (if String.starts_with ~prefix:"joined-" (Filename.basename s.Source.path) then "Joined: one stereo track"
                      else Printf.sprintf "The take placed on %d track%s" (List.length tids) (if List.length tids = 1 then "" else "s")))
    l

(* ---- editing ---- *)
let sel_or_all st =
  let p = project st in
  let tids = if st.sel_tracks <> [] then st.sel_tracks else List.map (fun t -> t.tid) p.tracks in
  (tids, st.sel)

let cut st ~copy_only =
  match sel_or_all st with
  | tids, Some (a, b) ->
    st.clipboard <- Some (copy (project st) tids a b);
    if not copy_only then (edit st (fun p -> delete ~ripple:st.ripple ~all:(st.ripple && st.ripple_all) p tids a b); st.sel <- None; st.playhead <- a)
  | _ -> st.status <- "Select a range first: drag across a track"

let delete_sel st =
  match sel_or_all st with
  | tids, Some (a, b) -> edit st (fun p -> delete ~ripple:st.ripple ~all:(st.ripple && st.ripple_all) p tids a b); st.sel <- None; st.playhead <- a
  | _ -> ()

let paste_at st =
  match st.clipboard with
  | None -> st.status <- "Nothing copied"
  | Some cb ->
    let tids, _ = sel_or_all st in
    edit st (fun p -> paste ~ripple:st.ripple ~all:(st.ripple && st.ripple_all) p tids st.playhead cb)

(* the chosen clip: normalized (its peak to -1 dBFS, a gain: the file
   unchanged), its gain changed, removed *)
let with_clips st f =
  match List.filter_map (fun cid -> Option.map snd (find_clip (project st) cid)) st.sel_clips with
  | [] -> st.sel_clips <- []; st.status <- "Choose a clip first: click its header (Shift or Ctrl: several)"
  | cs -> f cs

(* a clip's loudest sample, exactly over its frames: the waveform's blocks
   wholly inside it, the samples themselves at its two edges (a block
   reaching before its start counted a take's click there, and normalizing
   left a quiet voice quiet: the owner's, mynos-dchy.80) *)
let clip_peak (src : source) a b =
  let blk = Peaks.block in
  let a1 = min b ((a + blk - 1) / blk * blk) and b1 = max a (b / blk * blk) in
  let b1 = max a1 b1 in
  let m = ref 0. in
  let samples x y =
    if y > x then begin
      let s, ch = src.read x (y - x) in
      for i = 0 to (y - x) * ch - 1 do let v = Float.abs s.(i) in if v > !m then m := v done
    end in
  samples a a1;
  samples b1 b;
  for c = 0 to src.peaks.Peaks.channels - 1 do
    let lo, hi = Peaks.range_exact src.peaks c a1 b1 in
    m := Float.max !m (Float.max (Float.abs lo) (Float.abs hi))
  done;
  !m

let normalize_clip st =
  with_clips st (fun cs ->
      let target = 10. ** (-1. /. 20.) in
      edit st (fun p -> List.fold_left (fun p c ->
          match Hashtbl.find_opt st.sources c.source with
          | Some src -> normalize p c.cid ~peak:(clip_peak src c.src_start (c.src_start + c.len)) ~target
          | None -> p) p cs);
      st.status <- Printf.sprintf "Normalized: %d clip%s, peaks to -1 dBFS" (List.length cs) (if List.length cs = 1 then "" else "s"))

let clip_gain st db = with_clips st (fun cs -> edit st (fun p -> List.fold_left (fun p c -> set_gain p c.cid (c.gain *. gain_of_db db)) p cs))

let remove_chosen st = with_clips st (fun cs -> edit st (fun p -> List.fold_left (fun p c -> remove_clip p c.cid) p cs); st.sel_clips <- [])

(* the first chosen clip alone *)
let with_clip st f = with_clips st (fun cs -> f (List.hd cs))

(* the chosen clips nudged by 10 ms *)
let nudge st dir =
  with_clips st (fun cs ->
      let dt = dir * (project st).rate / 100 in
      edit st (fun p -> move_many p (List.map (fun c -> c.cid) cs) dt))

let split_here st =
  let tids, _ = sel_or_all st in
  edit st (fun p -> List.fold_left (fun p tid -> split p tid st.playhead) p tids)

(* the songs: the silence finder on each clip of the first track that has
   clips, mapped to the timeline; the regions "Song n" before replaced *)
let find_songs st =
  let p = project st in
  match List.find_opt (fun t -> t.clips <> []) p.tracks with
  | None -> st.status <- "No audio to look at"
  | Some tr ->
    let spans = List.concat_map (fun c ->
        match Hashtbl.find_opt st.sources c.source with
        | None -> []
        | Some src ->
          Peaks.sounds ~gap:(p.rate * 3) ~min:(p.rate * 30) src.peaks
          |> List.filter_map (fun (a, b) ->
              let a = max a c.src_start and b = min b (c.src_start + c.len) in
              if b > a then Some (c.at + a - c.src_start, c.at + b - c.src_start) else None))
        tr.clips in
    edit st (fun p ->
        let p = List.fold_left (fun p r -> if String.length r.rname > 5 && String.sub r.rname 0 5 = "Song " then remove_region p r.rid else p) p p.regions in
        fst (List.fold_left (fun (p, i) (a, b) -> (fst (add_region p ~name:(Printf.sprintf "Song %d" i) a b), i + 1)) (p, 1) spans));
    st.status <- Printf.sprintf "%d songs found (silences of 3 s, songs of 30 s at least)" (List.length spans)

(* ---- rendering: the mix of [a, b) to a WAV file, 24 bits, in a thread ---- *)
(* [a, b) of the mix into a file (mynos-dchy.64): WAV (24 or 16 bits,
   dithered, or floats) or MP3 (mediad's encoder: its quality), at the
   project's rate or [rate] (the mix resampled as it is rendered: a
   window of it in memory, never the whole); [k] told how far *)
let render_to ?(gain = 1.) ?(fmt = 0) ?(depth = Wav.Pcm24) ?(mp3q = Media.Variable 0) ?(rate = 0) ?(title = "") st ~name a b k =
  let p = project st and read = reader st in
  (* (Opus: 48 kHz, its only one) *)
  let rate = if fmt = 3 then 48000 else if rate = 0 then p.rate else rate in
  let frames = b - a in
  let total = if rate = p.rate then frames else Resample.frames_out ~from_rate:p.rate ~to_rate:rate frames in
  let oc = Out_channel.open_bin name in
  Fun.protect ~finally:(fun () -> Out_channel.close oc) (fun () ->
      (* (mediad's encoders: MP3 at its quality; FLAC 24 bits from floats,
         16 from dithered integers; Opus at a bit rate, mp3q's Constant) *)
      let tags = if title = "" then [] else [ ("title", title) ] in
      let enc = match fmt with
        | 1 -> Some (Media.encoder ~format:"mp3" ~quality:mp3q ~tags ~sample:Media.F32 ~rate ~channels:2 oc)
        | 2 -> Some (Media.encoder ~format:"flac" ~tags ~sample:(if depth = Wav.Pcm16 then Media.S16 else Media.F32) ~rate ~channels:2 oc)
        | 3 -> Some (Media.encoder ~format:"opus" ~quality:mp3q ~tags ~sample:Media.F32 ~rate ~channels:2 oc)
        | 4 -> Some (Media.encoder ~format:"vorbis" ~quality:mp3q ~tags ~sample:Media.F32 ~rate ~channels:2 oc)
        | _ -> None in
      if enc = None then output_string oc (Wav.header ~depth ~channels:2 ~rate ~frames:total ());
      let dither () = Random.float 1. in
      let put (buf : float array) n =
        match enc with
        | Some e -> Media.encode e (if fmt = 2 && depth = Wav.Pcm16 then Wav.encode ~dither Wav.Pcm16 buf 0 (2 * n)
                                   else Wav.encode Wav.Float32 buf 0 (2 * n))
        | None -> output_string oc (Wav.encode ~dither depth buf 0 (2 * n)) in
      let doneb = ref 0 in
      (try
         if rate = p.rate then
           Mix.render_range ~master:(p.master_gain *. gain) p read a b (fun buf n ->
               put buf n; doneb := !doneb + n; k (float !doneb /. float (max 1 total)))
         else begin
           (* (the mix in blocks, kept from where the next output needs it) *)
           let r = Resample.make ~from_rate:p.rate ~to_rate:rate in
           let mst = Mix.state p.rate in
           let blk = 4096 in
           let inb = ref [||] and ib0 = ref 0 and rendered = ref 0 in   (* input frames from a *)
           let more () =
             let n = min blk (frames - !rendered) in
             let out = Array.make (2 * n) 0. in
             Mix.render ~master:(p.master_gain *. gain) ~st:mst p read (a + !rendered) n out;
             inb := Array.append !inb out; rendered := !rendered + n in
           let o = ref 0 in
           while !o < total do
             let n = min blk (total - !o) in
             let s, kk = Resample.needs r !o n in
             while !rendered < min frames (s + kk) do more () done;
             let s0 = max 0 s in
             (* (what is no longer needed let go) *)
             if s0 > !ib0 then begin
               let drop = min (s0 - !ib0) (Array.length !inb / 2) in
               inb := Array.sub !inb (2 * drop) (Array.length !inb - 2 * drop); ib0 := !ib0 + drop
             end;
             let out = Resample.run r ~ch:2 ~inp:!inb ~in_start:!ib0 !o n in
             put out n; o := !o + n; doneb := !o; k (float !o /. float (max 1 total))
           done;
           Mix.close mst
         end;
         Option.iter Media.encoder_end enc
       with e -> Option.iter (fun e -> try Media.encoder_close e with _ -> ()) enc; raise e))

(* the rates MP3 takes *)
let mp3_rates = [ 8000; 11025; 12000; 16000; 22050; 24000; 32000; 44100; 48000 ]

(* the old names: a WAV at the project's rate; an MP3, the best VBR *)
let render_file ?(depth = Wav.Pcm24) ?(gain = 1.) st ~name a b k = render_to ~gain ~depth st ~name a b k
let render_mp3 ?(gain = 1.) st ~name ~title a b k = render_to ~gain ~fmt:1 ~title st ~name a b k

(* edits a job worked out, applied by the main loop (one undo step each) *)
let pending_edits : (string * (project -> project)) list ref = ref []
let pending_lock = Mutex.create ()
let hand_edit what f = Mutex.protect pending_lock (fun () -> pending_edits := !pending_edits @ [ (what, f) ])

let start_job st what work =
  match st.job with
  | Some _ -> st.status <- "Busy: wait for the render"
  | None ->
    let prog = ref 0. and finished = ref false in
    st.job <- Some (what, prog, finished);
    (* (in a domain of its own where there are cores to spare: playing goes on beside it) *)
    Play.detach (fun () ->
        (try work prog with Failure m -> st.status <- what ^ ": " ^ m | e -> st.status <- what ^ ": " ^ Printexc.to_string e);
        finished := true)

(* ---- tracks aligned (mynos-dchy.27): what a track alone sounds like (its
   clips, no inserts, at unity, centred), mono; the delay between two by
   GCC-PHAT (the cross-spectrum's phase alone: a sharp peak in a room's
   reverberation too), its sign the polarity ---- *)
let raw_stereo st (p : project) tid a n =
  let p' = { p with master_fx = [];
                    tracks = List.filter_map (fun t -> if t.tid = tid then
                        Some { t with fx = []; sends = []; volume = 1.; pan = 0.; mute = false; solo = false; auto = []; invert = false }
                      else None) p.tracks } in
  let out = Array.make (2 * n) 0. in
  Mix.render ~master:1. ~st:(Mix.state p.rate) p' (reader st) a n out;
  out
let raw_mono st p tid a n = let out = raw_stereo st p tid a n in Array.init n (fun f -> 0.5 *. (out.(2 * f) +. out.(2 * f + 1)))

(* the chosen tracks (or every audio track) lined up with the first: over the
   selection (20 s at most) or the first 10 s; moved, polarity flipped,
   where the match is clear *)
let align_tracks st =
  let p = project st in
  let audio t = not t.bus && t.instr = None && t.clips <> [] in
  let tids = match List.filter (fun tid -> match find_track p tid with Some t -> audio t | None -> false) st.sel_tracks with
    | l when List.length l >= 2 -> l
    | _ -> List.map (fun t -> t.tid) (List.filter audio p.tracks) in
  match tids with
  | [] | [ _ ] -> st.status <- "Two audio tracks at least to align (choose them: drag across them)"
  | ref_tid :: others ->
    let a, b = match st.sel with Some (a, b) -> (a, min b (a + 20 * p.rate)) | None -> (0, min (length p) (10 * p.rate)) in
    let b = min b (a + Sys.max_floatarray_length / 4) in          (* (a 32-bit OCaml's arrays) *)
    let n = b - a in
    if n < p.rate / 2 then st.status <- "Half a second at least to align by"
    else start_job st "Aligning" (fun prog ->
        let x = raw_mono st p ref_tid a n in
        let max_lag = p.rate / 5 in
        let results = List.mapi (fun i tid ->
            prog := float i /. float (List.length others);
            let y = raw_mono st p tid a n in
            let lag, flip, conf = Align.delay_between x y max_lag in
            (tid, lag, flip, conf)) others in
        let name tid = match find_track p tid with Some t -> t.name | None -> "?" in
        let good = List.filter (fun (_, _, _, conf) -> conf >= 6.) results in
        let report = String.concat "; " (List.map (fun (tid, lag, flip, conf) ->
            Printf.sprintf "%s %+.1f ms%s%s" (name tid) (1000. *. float lag /. float p.rate) (if flip then ", inverted" else "")
              (if conf >= 6. then "" else Printf.sprintf " (unsure: %.1f, left)" conf)) results) in
        hand_edit ("Aligned to " ^ name ref_tid ^ ": " ^ report) (fun p ->
            List.fold_left (fun p (tid, lag, flip, _) ->
                let p = if lag <> 0 then shift_track p tid lag else p in
                if flip then map_track p tid (fun t -> { t with invert = not t.invert }) else p) p good))

(* ---- gain staging (mynos-dchy.28): each audio track's own sound (its
   clips and their gains, before its inserts) to -18 dBFS RMS over the
   parts where it plays: 50 ms windows, those under -50 dBFS left out, then
   those 20 dB under the rest's mean (its pauses) ---- *)
let stage_target = -18.
let gain_stage st =
  let p = project st in
  let tracks = List.filter (fun t -> not t.bus && t.instr = None && t.clips <> []) p.tracks in
  if tracks = [] then st.status <- "No audio track to stage"
  else start_job st "Gain staging" (fun prog ->
      let len = length p in
      let win = p.rate / 20 in
      let chunk = min (10 * p.rate) (Sys.max_floatarray_length / 2) / win * win in
      let measured = List.mapi (fun i t ->
          let powers = ref [] in
          let a = ref 0 in
          while !a < len do
            prog := (float i +. float !a /. float (max 1 len)) /. float (List.length tracks);
            let n = min chunk (len - !a) in
            let out = raw_stereo st p t.tid !a n in
            let k = ref 0 in
            while !k + win <= n do
              let s = ref 0. in
              for f = !k to !k + win - 1 do s := !s +. (out.(2 * f) ** 2. +. out.(2 * f + 1) ** 2.) /. 2. done;
              powers := (!s /. float win) :: !powers;
              k := !k + win
            done;
            a := !a + n
          done;
          let mean l = if l = [] then 0. else List.fold_left ( +. ) 0. l /. float (List.length l) in
          let loud = List.filter (fun pw -> pw > 1e-5) !powers in                  (* (-50 dBFS) *)
          let m = mean loud in
          let loud = List.filter (fun pw -> pw > m /. 100.) loud in                (* (20 dB under) *)
          let m = mean loud in
          (t, if m <= 0. then None else Some (10. *. log10 m))) tracks in
      let moves = List.filter_map (fun (t, db) -> match db with
          | Some db -> let g = Float.max (-24.) (Float.min 24. (stage_target -. db)) in
            if Float.abs g < 0.2 then None else Some (t.tid, t.name, db, g)
          | None -> None) measured in
      let report = if moves = [] then "every track already near -18 dBFS"
        else String.concat "; " (List.map (fun (_, name, db, g) -> Printf.sprintf "%s %.1f dBFS, %+.1f dB" name db g) moves) in
      hand_edit ("Gain staging to -18 dBFS RMS: " ^ report) (fun p ->
          List.fold_left (fun p (tid, _, _, g) ->
              let k = 10. ** (g /. 20.) in
              map_track p tid (fun t -> { t with clips = List.map (fun c -> { c with gain = c.gain *. k }) t.clips })) p moves))

(* ---- vocal riding (mynos-dchy.30): the track after its inserts, before
   its fader, against the rest of the mix as heard, in 50 ms windows; the
   moves written on its volume lane (one undo step) ---- *)
let ride_speeds = [| ("Fast", 0.05); ("Medium", 0.15); ("Slow", 0.4) |]

let ride_vocal st tid ~offset ~follow ~range ~tau ~whole =
  let p = project st in
  match find_track p tid with
  | None -> ()
  | Some tr ->
    let a, b = match st.sel with Some (a, b) when not whole && b > a -> (a, b) | _ -> (0, length p) in
    if b - a < p.rate then st.status <- "A second at least to ride"
    else start_job st ("Riding " ^ tr.name) (fun prog ->
        let quiet t = { t with solo = false } in
        (* the vocal: its inserts (their lanes too), no fader, no sends *)
        let pv = { p with master_fx = [];
                          tracks = List.filter_map (fun t -> if t.tid = tid then
                              Some { t with sends = []; volume = 1.; pan = 0.; mute = false; solo = false;
                                            auto = List.filter (fun l -> match l.target with Param _ -> true | _ -> false) t.auto }
                            else None) p.tracks } in
        (* the music: everything else as heard, before the master's chain *)
        let pm = { p with master_fx = []; tracks = List.map quiet (List.filter (fun t -> t.tid <> tid) p.tracks) } in
        let sv = Mix.state p.rate and sm = Mix.state p.rate in
        let win = p.rate / 20 in
        let nw = (b - a) / win in
        let vocal = Array.make nw 0. and music = Array.make nw 0. in
        let chunk = min 200 (Sys.max_floatarray_length / 2 / win) * win in
        let ov = Array.make (2 * chunk) 0. and om = Array.make (2 * chunk) 0. in
        let read = reader st in
        let w = ref 0 in
        while !w < nw do
          prog := 0.9 *. float !w /. float nw;
          let k = min (chunk / win) (nw - !w) in
          let n = k * win in
          let t = a + !w * win in
          Array.fill ov 0 (2 * n) 0.; Array.fill om 0 (2 * n) 0.;
          Mix.render ~master:1. ~st:sv pv read t n ov;
          Mix.render ~master:1. ~st:sm pm read t n om;
          for j = 0 to k - 1 do
            let sv = ref 0. and sm = ref 0. in
            for f = j * win to (j + 1) * win - 1 do
              sv := !sv +. (ov.(2 * f) ** 2. +. ov.(2 * f + 1) ** 2.) /. 2.;
              sm := !sm +. (om.(2 * f) ** 2. +. om.(2 * f + 1) ** 2.) /. 2.
            done;
            vocal.(!w + j) <- !sv /. float win; music.(!w + j) <- !sm /. float win
          done;
          w := !w + k
        done;
        let r = Ride.plan ~win:0.05 ~vocal ~music ?offset ~follow ~range ~tau () in
        if r.Ride.sung = 0 then st.status <- tr.name ^ ": nothing sung to ride (all under -50 dBFS)"
        else begin
          let pts = Ride.points r.Ride.gains in
          let lo = Array.fold_left Float.min 0. r.Ride.gains and hi = Array.fold_left Float.max 0. r.Ride.gains in
          let what = Printf.sprintf "Rode %s: %d points, from %+.1f to %+.1f dB, %s" tr.name (List.length pts) lo hi
              (if follow then Printf.sprintf "%.1f dB over the music" r.Ride.offset
               else Printf.sprintf "even at %.1f dBFS" r.Ride.level) in
          hand_edit what (fun p ->
              map_track p tid (fun t ->
                  let old = lane_of t Volume in
                  let base f = match old with Some l -> value_at l.points f | None -> Float.max (-60.) (db_of t.volume) in
                  let kept = match old with Some l -> List.filter (fun (f, _) -> f < a || f >= b) l.points | None -> [] in
                  let ridden = List.map (fun (i, g) -> let f = a + i * win + win / 2 in
                                          (f, Float.max (-60.) (Float.min 6. (base f +. g)))) pts in
                  let ends = (if a > 0 || old <> None then [ (a, base a) ] else [])
                             @ (if b < length p || old <> None then [ (b, base b) ] else []) in
                  let pts = List.sort_uniq (fun (f, _) (g, _) -> compare f g) (ends @ ridden @ kept) in
                  { t with auto = List.filter (fun l -> l.target <> Volume) t.auto @ [ { target = Volume; points = pts } ] }));
          if not (List.mem (tid, Volume) st.auto_shown) then
            st.auto_shown <- (tid, Volume) :: List.filter (fun (t, _) -> t <> tid) st.auto_shown;
          prog := 1.
        end)

let open_ride st =
  let p = project st in
  let audio t = not t.bus && t.clips <> [] in
  match List.filter (fun tid -> match find_track p tid with Some t -> audio t | None -> false) st.sel_tracks with
  | tid :: _ -> st.riding <- Some { r_tid = tid; r_offset = ""; r_range = "6"; r_speed = 1; r_follow = true; r_whole = st.sel = None }
  | [] -> st.status <- "Choose the vocal's track first (drag across it)"

let draw_ride_dialog ui st =
  match st.riding with
  | None -> ()
  | Some rd ->
    let p = project st in
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let bw = 520 and bh = 262 in
    let x = (w - bw) / 2 and y = (h - bh) / 2 in
    Gfx.fill g (x + 4) (y + 4) bw bh 0x0A0C0E;
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    let name = match find_track p rd.r_tid with Some t -> t.name | None -> "?" in
    text ~bold:true g (x + 14) (y + 10) ("Ride vocal: " ^ name);
    text ~c:c_dim g (x + 14) (y + 30) "its volume lane written: quiet words up, loud ones down";
    if ui.field <> 96 && ui.field <> 97 then ui.field <- 96;
    let rd = ref rd in
    if button ~on:!rd.r_follow ui (x + 14) (y + 54) 150 24 "Follow the music" then rd := { !rd with r_follow = not !rd.r_follow };
    text ~c:c_dim g (x + 174) (y + 58) (if !rd.r_follow then "kept the same distance over the rest of the mix" else "made even, the music not looked at");
    text g (x + 14) (y + 92) (if !rd.r_follow then "Over the music (dB)" else "Over the music (unused)");
    let off = Gui.text_field ui 96 (x + 200) (y + 88) 90 !rd.r_offset in
    text ~c:c_dim g (x + 300) (y + 92) "empty: where it sits now";
    text g (x + 14) (y + 124) "Range (+/- dB)";
    let rng = Gui.text_field ui 97 (x + 200) (y + 120) 90 !rd.r_range in
    rd := { !rd with r_offset = off; r_range = rng };
    text g (x + 14) (y + 156) "Speed";
    Array.iteri (fun i (n, _) ->
        if button ~on:(!rd.r_speed = i) ui (x + 200 + i * 82) (y + 152) 76 24 n then rd := { !rd with r_speed = i }) ride_speeds;
    (match st.sel with
     | Some (a, b) when b > a ->
       if button ~on:(not !rd.r_whole) ui (x + 14) (y + 188) 150 24 "The selection" then rd := { !rd with r_whole = false };
       if button ~on:!rd.r_whole ui (x + 170) (y + 188) 150 24 "The whole track" then rd := { !rd with r_whole = true };
       if not !rd.r_whole then text ~c:c_dim g (x + 330) (y + 192) (time_text p.rate a ^ " to " ^ time_text p.rate b)
     | _ -> text ~c:c_dim g (x + 14) (y + 192) "over the whole track (or drag across a part first)");
    st.riding <- Some !rd;
    if List.mem "\t" ui.keys then ui.field <- (if ui.field = 96 then 97 else 96);
    let by = y + bh - 34 in
    let go = button ui (x + bw - 196) by 86 26 "Ride" || List.mem "\r" ui.keys || List.mem "\n" ui.keys in
    if button ui (x + bw - 100) by 86 26 "Cancel" || List.mem "\027" ui.keys then (st.riding <- None; ui.field <- 0)
    else if go then begin
      let rd = !rd in
      let offset = if String.trim rd.r_offset = "" then Some None
        else Option.map (fun v -> Some v) (float_of_string_opt (String.trim rd.r_offset)) in
      match offset, float_of_string_opt (String.trim rd.r_range) with
      | Some offset, Some range when range > 0. && range <= 24. && (match offset with Some o -> Float.abs o <= 30. | None -> true) ->
        st.riding <- None; ui.field <- 0;
        ride_vocal st rd.r_tid ~offset ~follow:rd.r_follow ~range ~tau:(snd ride_speeds.(rd.r_speed)) ~whole:rd.r_whole
      | _ -> st.status <- "Over the music: empty or -30 to +30 dB; the range from 0 to 24 dB"
    end

(* ---- loudness: the selection's (or all of it) through everything; a
   clip normalized to a loudness ---- *)
let measure_loudness st =
  let p = project st in
  let a, b = match st.sel with Some (a, b) -> (a, b) | None -> (0, length p) in
  if b <= a then st.status <- "Nothing to measure"
  else
    start_job st "Measuring loudness" (fun prog ->
        let m = Meter.create p.rate in
        let read = reader st in
        let doneb = ref 0 in
        Mix.render_range ~master:p.master_gain p read a b (fun buf n ->
            Meter.feed m buf 0 n; doneb := !doneb + n; prog := float !doneb /. float (b - a));
        st.status <- Printf.sprintf "%s: %.1f LUFS integrated, true peak %.1f dBTP, peak %.1f dB"
            (if st.sel = None then "All" else "The selection") (Meter.integrated m) (Meter.true_peak_db m) (Meter.peak_db m))

(* the chosen clip alone (its source through its fades, no effects) to
   [target] LUFS: its gain *)
let normalize_clip_lufs ?(target = -14.) st =
  with_clip st (fun c ->
      match Hashtbl.find_opt st.sources c.source with
      | None -> ()
      | Some src ->
        start_job st "Measuring the clip" (fun prog ->
            let m = Meter.create (project st).rate in
            let block = 8192 in
            let buf = Array.make (2 * block) 0. in
            let k = ref 0 in
            while !k < c.len do
              let n = min block (c.len - !k) in
              let s, ch = src.read (c.src_start + !k) n in
              for f = 0 to n - 1 do
                let g = Mix.clip_gain { c with gain = 1. } (!k + f) in
                buf.(2 * f) <- s.(f * ch) *. g;
                buf.(2 * f + 1) <- (if ch > 1 then s.(f * ch + 1) else s.(f * ch)) *. g
              done;
              Meter.feed m buf 0 n;
              k := !k + n;
              prog := float !k /. float c.len
            done;
            let l = Meter.integrated m in
            if l = neg_infinity then st.status <- "The clip is silent"
            else begin
              let gain = gain_of_db (target -. l) in
              edit st (fun p -> set_gain p c.cid gain);
              st.status <- Printf.sprintf "The clip: %.1f LUFS, now %.1f LUFS (%+.1f dB); its true peak %.1f dBTP"
                  l target (target -. l) (Meter.true_peak_db m +. (target -. l))
            end))

(* a file name FAT takes: none of FAT's forbidden characters, no spaces *)
let safe_name s = String.map (fun c -> if String.contains "/\\:*?\"<>| " c then '-' else c) s

let mp3_ok ?rate st =
  let r = match rate with Some r when r > 0 -> r | _ -> (project st).rate in
  List.mem r mp3_rates ||
  (st.status <- Printf.sprintf "MP3 takes 8, 11.025, 12, 16, 22.05, 24, 32, 44.1 or 48 kHz: not %d Hz (the box's Rate)" r; false)

let render_selection ?(mp3 = false) st =
  (* (the render box, for the selection or else the whole song: how said
     there, mynos-dchy.64) *)
  let p = project st in
  let a, _ = match st.sel with Some r -> r | None -> (0, length p) in
  st.ex.what <- 0;
  if mp3 then st.ex.fmt <- 1;
  if st.ex.fname = "" || String.starts_with ~prefix:"euterpe-" st.ex.fname then
    st.ex.fname <- (match st.path with Some f -> Filename.remove_extension (Filename.basename f) | None -> "euterpe-" ^ safe_name (time_text p.rate a));
  (match st.path with Some f when st.ex.dir = Source.home -> st.ex.dir <- Filename.dirname f | _ -> ());
  st.ex.shown <- true

(* the regions chosen, as the export box says: each measured first (its
   loudness through everything) when it has a target, its gain then set
   to reach it, but its true peak kept at -1 dBTP at most *)
let export_with st =
  let p = project st and ex = st.ex in
  let rate = render_rates.(ex.rate_i) in
  let out_rate = if rate = 0 then p.rate else rate in
  let ext = snd render_formats.(ex.fmt) in
  let dir = if ex.dir = "" then Source.home else ex.dir in
  (* (what: the selection or the song as one file; or the chosen regions) *)
  let jobs =
    if ex.what = 0 then begin
      let a, b = match st.sel with Some r -> r | None -> (0, length p) in
      let base = if String.trim ex.fname = "" then "euterpe" else safe_name (String.trim ex.fname) in
      if b > a then [ (Printf.sprintf "%s/%s.%s" dir base ext, base, a, b) ] else []
    end else
      List.filter_map (fun r ->
          if not (List.mem r.rid ex.chosen) then None
          else begin
            (* (numbered by its place among all the regions: a song keeps its number) *)
            let num = match List.find_index (fun x -> x.rid = r.rid) p.regions with Some k -> k + 1 | None -> 0 in
            let base = (if ex.numbered then Printf.sprintf "%02d-" num else "") ^ safe_name r.rname in
            Some (Printf.sprintf "%s/%s.%s" dir base ext, r.rname, r.rstart, r.rend)
          end) p.regions in
  if jobs = [] then st.status <- (if ex.what = 0 then "Nothing to render" else "No region chosen")
  else if ex.fmt = 1 && not (mp3_ok ~rate:out_rate st) then ()
  else begin
    let target = fst export_targets.(ex.loud) in
    let passes = if target = None then 1 else 2 in
    let total = passes * List.fold_left (fun n (_, _, a, b) -> n + b - a) 0 jobs in
    start_job st (if List.length jobs = 1 then "Rendering " ^ Filename.basename (let n, _, _, _ = List.hd jobs in n)
                  else Printf.sprintf "Rendering %d regions" (List.length jobs)) (fun prog ->
        let before = ref 0 and capped = ref 0 in
        List.iter (fun (name, title, a, b) ->
            let len = b - a in
            let k f = prog := (float !before +. f *. float len) /. float (max 1 total) in
            let gain = match target with
              | None -> 1.
              | Some t ->
                let m = Meter.create p.rate in
                let doneb = ref 0 in
                Mix.render_range ~master:p.master_gain p (reader st) a b (fun buf n ->
                    Meter.feed m buf 0 n; doneb := !doneb + n; k (float !doneb /. float (max 1 len)));
                before := !before + len;
                let l = Meter.integrated m and tp = Meter.true_peak_db m in
                if l = neg_infinity then 1.
                else begin
                  let d = t -. l in
                  let d = if tp +. d > -1. then (incr capped; -1. -. tp) else d in
                  gain_of_db d
                end in
            let depth = if ex.fmt = 2 then snd render_fdepths.(ex.fdepth) else snd render_depths.(ex.depth) in
            let mp3q = if ex.fmt = 3 then Media.Constant (snd render_opusq.(ex.opusq))
              else if ex.fmt = 4 then Media.Variable (snd render_vorbq.(ex.vorbq)) else snd render_mp3q.(ex.mp3q) in
            (try render_to ~gain ~fmt:ex.fmt ~depth ~mp3q ~rate ~title st ~name a b k
             with Ipc.Remote_error (_, why) ->
               (try Sys.remove name with Sys_error _ -> ());
               failwith (if String.length why >= 15 && String.sub why 0 15 = "encode: formats" then
                           Printf.sprintf "this MyNOS's mediad does not encode %s yet (%s)" (fst render_formats.(ex.fmt)) why
                         else why));
            before := !before + len)
          jobs;
        st.status <- (match jobs with
            | [ (name, _, _, _) ] -> "Rendered " ^ name
            | _ -> Printf.sprintf "%d regions rendered to %s" (List.length jobs) dir)
                     ^ (if !capped > 0 then " (short of the loudness target: true peak kept at -1 dBTP)" else ""))
  end

(* ---- the effect picker ---- *)
let builtin_cat = function
  | Fx.Eq -> "EQ" | Fx.Compressor | Fx.Multiband | Fx.Limiter | Fx.Maximizer | Fx.Gate | Fx.DeEsser -> "Dynamics"
  | Fx.Reverb | Fx.Convolution _ -> "Reverb" | Fx.Delay -> "Delay"
  | Fx.Chorus | Fx.Flanger -> "Modulation" | Fx.Width | Fx.Imager -> "Utility" | Fx.Exciter -> "Saturation" | Fx.Cabinet _ -> "Guitar" | Fx.Denoise | Fx.Dehum -> "Restoration" | Fx.Plugin _ -> "Other"

(* what the picker offers: for a track's chain, its sends to the FX returns
   first (a send is placed like an insert, the owner's 2026-12-29); for a
   new return, the effects alone *)
let all_picks ?(sends_of : (Edit.project * int) option) () =
  (match sends_of with
   | Some (p, tid) when (match find_track p tid with Some t -> not t.bus | None -> false) ->
     List.map (fun (b : track) -> { pk = P_send (Some b.tid); pname = "Send to " ^ b.name; pcat = "Send"; pvendor = "Euterpe";
                                    pformat = "Send"; pch = String.concat ", " (List.map (fun e -> Fx.name e.kind) b.fx) })
       (List.filter (fun (t : track) -> t.bus) p.tracks)
     @ [ { pk = P_send None; pname = "Send to a new FX return..."; pcat = "Send"; pvendor = "Euterpe"; pformat = "Send";
           pch = "its effect chosen next" } ]
   | _ -> [])
  @ List.map (fun k -> { pk = P_builtin k; pname = Fx.name k; pcat = builtin_cat k; pvendor = "Euterpe"; pformat = "Built-in"; pch = "stereo" }) Fx.kinds
  @ List.mapi (fun i (n, chain) ->
      { pk = P_chain i; pname = n ^ " chain"; pcat = "Chain"; pvendor = "Euterpe";
        pformat = "Chain"; pch = String.concat ", " (List.map (fun (k, _) -> Fx.name k) chain) }) presets
  @ List.filter_map (fun (name, path) -> match read_chain path with
      | Some l -> Some { pk = P_user path; pname = name ^ " chain"; pcat = "Chain"; pvendor = "Yours"; pformat = "Chain";
                         pch = String.concat ", " (List.map (fun e -> Fx.name e.Project.skind) l) }
      | None -> None) (files_in chains_dir)
  @ List.map (fun (e : Clap.entry) ->
      { pk = P_plugin e.key; pname = e.name; pcat = e.category; pvendor = e.vendor;
        pformat = e.format;
        pch = (match e.ins, e.outs with
            | 2, 2 -> "stereo" | 1, 1 -> "mono" | 1, 2 -> "mono > stereo" | 0, _ -> "generator"
            | i, o -> Printf.sprintf "%d > %d" i o) })
    (Clap.plugins ())


let picks_shown pk all =
  let q = lower (String.trim pk.q) in
  List.filter (fun p ->
      (pk.f_format = "" || p.pformat = pk.f_format)
      && (pk.f_cat = "" || p.pcat = pk.f_cat)
      && (pk.f_ch = "" || (pk.f_ch = "stereo" && p.pch = "stereo") || (pk.f_ch = "mono" && String.length p.pch >= 4 && String.sub p.pch 0 4 = "mono"))
      && (pk.f_vendor = "" || p.pvendor = pk.f_vendor)
      && contains (lower (p.pname ^ " " ^ p.pvendor ^ " " ^ p.pcat ^ " " ^ p.pformat)) q)
    all

(* what a pick adds to the chain *)
let add_pick st where p =
  match p.pk with
  | P_builtin kind ->
    let pr, eid = add_effect (project st) where kind in
    st.hist <- apply st.hist pr; st.sel_fx <- Some eid; st.sends_for <- None
  | P_plugin key ->
    let pr, eid = add_effect (project st) where (Fx.Plugin key) in
    st.hist <- apply st.hist pr; st.sel_fx <- Some eid; st.fx_page <- 0; st.sends_for <- None
  | P_user path ->
    (match read_chain path with
     | Some l ->
       let pr, last = List.fold_left (fun (pr, _) (e : Project.saved_fx) ->
           let pr, eid = add_effect_with pr where e.skind (List.mapi (fun i v -> (i, v)) (Array.to_list e.svalues)) in
           let pr = if e.sbypass then toggle_bypass pr eid else pr in
           (match e.sstate with Some s -> give_state eid s | None -> ());
           (pr, Some eid)) (project st, None) l in
       st.hist <- apply st.hist pr; st.sel_fx <- last; st.sends_for <- None;
       st.status <- Printf.sprintf "%s: %s" (Filename.chop_suffix (Filename.basename path) ".chain")
           (String.concat ", " (List.map (fun e -> Fx.name e.Project.skind) l))
     | None -> st.status <- "That chain cannot be read: " ^ path)
  | P_send _ -> ()                    (* (the picker does it) *)
  | P_chain i ->
    (match List.nth_opt presets i with
     | Some (name, chain) ->
       let pr, last = List.fold_left (fun (pr, _) (k, set) -> let pr, e = add_effect_with pr where k set in (pr, Some e)) (project st, None) chain in
       st.hist <- apply st.hist pr; st.sel_fx <- last; st.sends_for <- None;
       st.status <- name ^ ": " ^ String.concat ", " (List.map (fun (k, _) -> Fx.name k) chain)
     | None -> ())

(* a new FX return: its name (the effect's, numbered when taken) *)
let return_name p base =
  let taken n = List.exists (fun (t : track) -> t.name = n) p.tracks in
  if not (taken base) then base
  else let rec go k = let n = Printf.sprintf "%s %d" base k in if taken n then go (k + 1) else n in go 2

(* a new FX return with a pick's effects (or none), all wet: its "mix" at
   1, the dry sound being the track's own; sent to from a track when it was
   chosen there (at 0 dB), else its window of who sends it opened *)
let make_return st (pick : pick option) send_from =
  let base = match pick with
    | None -> "Return"
    | Some it -> (match it.pk with P_chain _ | P_user _ -> (let n = it.pname in if String.ends_with ~suffix:" chain" n then String.sub n 0 (String.length n - 6) else n) | _ -> it.pname) in
  let pr, b = add_bus ~name:(return_name (project st) base) (project st) in
  st.hist <- apply st.hist pr;
  (* (its effects added, not shown: the window opened below says who sends) *)
  (match pick with Some it -> add_pick st (Some b) it; st.sel_fx <- None | None -> ());
  let pr = project st in
  let pr = match find_track pr b with
    | Some t -> List.fold_left (fun pr (e : insert) ->
        match e.kind with
        | Fx.Plugin _ -> pr
        | k -> (match List.find_index (fun (q : Fx.param) -> q.Fx.pname = "mix") (Fx.params k) with
            | Some i -> set_param pr e.eid i 1. | None -> pr)) pr t.fx
    | None -> pr in
  let pr = match send_from with Some tid -> set_send pr tid b 1. | None -> pr in
  st.hist <- apply st.hist pr;
  let name = match find_track pr b with Some t -> t.name | None -> "" in
  (match send_from with
   | Some tid ->
     !open_sends_r tid;
     st.status <- Printf.sprintf "FX return %s: %s sends to it at 0 dB (its knob in Sends)" name
         (match find_track pr tid with Some t -> t.name | None -> "the track")
   | None ->
     !open_sends_r b;
     st.status <- Printf.sprintf "FX return %s: turn up the tracks that should go to it (here, or a strip's Sends)" name)

(* chips: a row of choices, one on ("" : All) *)
let chips ui x y label (choices : (string * string) list) cur =
  let g = ui.Gui.g in
  text ~c:c_dim g x (y + 3) label;
  let cx = ref (x + 86) and pick = ref cur in
  List.iter (fun (v, shown) ->
      let w = Gfx.label_width shown + 16 in
      if button ~on:(cur = v) ui !cx y w 20 shown then pick := v;
      cx := !cx + w + 4) (("", "All") :: choices);
  !pick

(* stretch and transpose the chosen clips: their length in % (100: as
   recorded), semitones (with cents: 3.5); Enter applies *)
let open_stretch st =
  match st.sel_clips with
  | [] -> st.status <- "Choose a clip first (click its header)"
  | cid :: _ as cids ->
    (match find_clip (project st) cid with
     | Some (_, c) -> st.stretching <- Some (cids, Printf.sprintf "%g" (100. *. c.stretch), Printf.sprintf "%g" c.pitch)
     | None -> ())

let draw_stretch_dialog ui st =
  match st.stretching with
  | None -> ()
  | Some (cids, len_t, pitch_t) ->
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let bw = 460 and bh = 168 in
    let x = (w - bw) / 2 and y = (h - bh) / 2 in
    Gfx.fill g (x + 4) (y + 4) bw bh 0x0A0C0E;
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    text ~bold:true g (x + 14) (y + 10)
      (Printf.sprintf "Stretch and transpose %s" (if List.length cids = 1 then "the clip" else Printf.sprintf "%d clips" (List.length cids)));
    if ui.field <> 92 && ui.field <> 93 then ui.field <- 92;
    text g (x + 14) (y + 44) "Length (%)";
    let len_t = Gui.text_field ui 92 (x + 170) (y + 40) 120 len_t in
    text g (x + 14) (y + 76) "Pitch (semitones)";
    let pitch_t = Gui.text_field ui 93 (x + 170) (y + 72) 120 pitch_t in
    text ~c:c_dim g (x + 14) (y + 104) "the pitch kept as the length changes, and the other way";
    st.stretching <- Some (cids, len_t, pitch_t);
    if List.mem "\t" ui.keys then ui.field <- (if ui.field = 92 then 93 else 92);
    let by = y + bh - 34 in
    let go = button ui (x + bw - 196) by 86 26 "Apply" || List.mem "\r" ui.keys || List.mem "\n" ui.keys in
    if button ui (x + bw - 100) by 86 26 "Cancel" || List.mem "\027" ui.keys then (st.stretching <- None; ui.field <- 0)
    else if go then
      match float_of_string_opt (String.trim len_t), float_of_string_opt (String.trim pitch_t) with
      | Some l, Some pt when l >= 25. && l <= 400. && pt >= -24. && pt <= 24. ->
        edit st (fun p -> List.fold_left (fun p cid -> set_stretch p cid ~stretch:(l /. 100.) ~pitch:pt) p cids);
        st.stretching <- None; ui.field <- 0;
        st.status <- Printf.sprintf "Stretched to %g%%, %+g semitones: being made" l pt
      | _ -> st.status <- "The length from 25 to 400%, the pitch from -24 to +24 semitones"

(* ---- the piano roll: a MIDI clip's notes ---- *)
let grids = [| (960, "1/4"); (480, "1/8"); (240, "1/16"); (120, "1/32"); (320, "1/8 T"); (160, "1/16 T") |]
let key_names = [| "C"; "C#"; "D"; "D#"; "E"; "F"; "F#"; "G"; "G#"; "A"; "A#"; "B" |]

let draw_roll ui st =
  match st.roll with
  | None -> ()
  | Some mcid ->
    match find_mclip (project st) mcid with
    | None -> st.roll <- None
    | Some (tr, c) ->
      let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
      let p = project st in
      let bx = 20 and by = Gui.menu_bar_height + 20 in
      let bw = w - 40 and bh = h - by - 20 in
      Gfx.fill g (bx + 4) (by + 4) bw bh 0x0A0C0E;
      Gfx.fill g bx by bw bh c_panel_hi;
      Gfx.rect g bx by bw bh c_text;
      let kb = 56 and head = 64 in
      let gx = bx + kb + 6 and gy = by + head and gw = bw - kb - 16 and gh = bh - head - 10 in
      let row = 12 in
      let rows = gh / row in
      let clip_ticks = max ppq (ticks_of_frames p c.m_len) in
      if rv.fitted_for <> mcid then begin
        rv.fitted_for <- mcid;
        rv.rx0 <- 0; rv.tpp <- float clip_ticks /. float (max 1 gw);
        let keys = List.map (fun n -> n.key) c.notes in
        let mid = match keys with [] -> 60 | l -> List.nth (List.sort compare l) (List.length l / 2) in
        rv.low_key <- max 0 (min (128 - rows) (mid - rows / 2))
      end;
      let x_of_tick tk = gx + int_of_float (float (tk - rv.rx0) /. rv.tpp) in
      let tick_of_x x = rv.rx0 + int_of_float (float (x - gx) *. rv.tpp) in
      let y_of_key k = gy + gh - (k - rv.low_key + 1) * row in
      let key_of_y y = rv.low_key + (gy + gh - 1 - y) / row in
      let snap tk = int_of_float (Float.round (float tk /. float rv.grid)) * rv.grid in
      let snap_down tk = (if tk < 0 then tk - rv.grid + 1 else tk) / rv.grid * rv.grid in
      (* the header: what it is, its buttons *)
      text ~bold:true g (bx + 14) (by + 8) (Printf.sprintf "%s: a MIDI clip, %d notes (%s)" tr.name (List.length c.notes)
                                              (match tr.instr with Some i -> instrument_name i | None -> ""));
      text ~c:c_dim g (bx + 14) (by + 28)
        "Click: a note (drag: its length); drag a note: moves; its right edge: length; right button: away; wheel on a note: velocity";
      let gi = match Array.find_index (fun (t, _) -> t = rv.grid) grids with Some i -> i | None -> 2 in
      if button ui (bw - 330) (by + 6) 110 22 ("Grid " ^ snd grids.(gi)) then begin
        rv.grid <- fst grids.((gi + 1) mod Array.length grids); rv.note_len <- max rv.grid (rv.grid * 2)
      end;
      if button ui (bw - 212) (by + 6) 96 22 "Quantize" then begin
        edit st (fun p -> update_mclip p mcid (fun c -> { c with notes = List.map (fun n -> { n with tick = max 0 (snap n.tick) }) c.notes }));
        st.status <- "The notes' starts on the grid (" ^ snd grids.(gi) ^ ")"
      end;
      let close = button ui (bw - 108) (by + 6) 96 22 "Close" || List.mem "\027" ui.keys in
      if List.mem " " ui.keys then toggle_play st;
      (* the ruler: bars and beats *)
      (* (the tempo map's bars and beats where the clip is: its ticks from the
         start of the song, c0 on) *)
      let c0 = int_of_float (Float.round (tick_of_frame p c.m_at)) in
      let ry = gy - 18 in
      Gfx.fill g gx ry gw 18 c_panel;
      Gfx.with_clip gx (ry - 2) gw (gh + 20) (fun () ->
          (* the rows: black keys darker; the C's a line *)
          for k = 0 to rows - 1 do
            let key = rv.low_key + k in
            let y = y_of_key key in
            let black = List.mem (key mod 12) [ 1; 3; 6; 8; 10 ] in
            Gfx.fill g gx y gw row (if black then 0x181C21 else 0x1E2329);
            if key mod 12 = 0 then Gfx.fill g gx (y + row - 1) gw 1 0x3A424C
          done;
          (* the grid's lines: bars, beats, the grid's steps *)
          let first = snap_down rv.rx0 in
          let tk = ref first in
          while x_of_tick !tk < gx + gw do
            let x = x_of_tick !tk in
            let is_bar, is_beat = tick_kind p (c0 + !tk) in
            let colour = if is_bar then 0x8A96A3 else if is_beat then 0x4A535D else 0x2C333A in
            if x >= gx then begin
              Gfx.fill g x gy 1 gh colour;
              if is_bar then text ~c:c_dim g (x + 3) (ry + 1)
                  (string_of_int (fst (bar_beat p (int_of_float (frame_of_tick p (float (c0 + !tk))))) - fst (bar_beat p c.m_at) + 1))
            end;
            tk := !tk + rv.grid
          done;
          (* a pattern's loop: where it repeats *)
          if c.loop > 0 && c.loop < clip_ticks then Gfx.fill g (x_of_tick c.loop) gy 2 gh 0xE0A030;
          (* the clip's end: what lies beyond it is not played *)
          let xe = x_of_tick clip_ticks in
          if xe < gx + gw then Gfx.fill g xe gy (gx + gw - xe) gh 0x101317;
          (* the notes (the one dragged as it would be) *)
          let shown = List.mapi (fun i n -> match rv.rdrag with
              | Some (NMove (j, pt, pk, o)) when j = i ->
                let dt = snap (tick_of_x ui.mx - pt) and dk = key_of_y ui.my - pk in
                { o with tick = max 0 (o.tick + dt); key = max 0 (min 127 (o.key + dk)) }
              | Some (NSize (j, o)) when j = i -> { o with dur = max (rv.grid / 2) (snap (tick_of_x ui.mx) - o.tick) }
              | _ -> n) c.notes in
          List.iteri (fun i n ->
              let x0 = x_of_tick n.tick and x1 = x_of_tick (n.tick + n.dur) in
              let y = y_of_key n.key in
              if y >= gy - row && y < gy + gh then begin
                let v = float n.vel /. 127. in
                let lerp a b = int_of_float (float a +. (float b -. float a) *. v) in
                let col = (lerp 0x30 0x9F lsl 16) lor (lerp 0x50 0xE6 lsl 8) lor lerp 0x40 0xB4 in
                Gfx.fill g x0 (y + 1) (max 2 (x1 - x0)) (row - 2) (if n.tick >= clip_ticks then 0x3A4A40 else col);
                if rv.rsel = Some i then Gfx.rect g x0 (y + 1) (max 2 (x1 - x0)) (row - 2) c_text
              end) shown;
          (* the playhead, inside the clip *)
          let ph = ticks_of_frames p (st.playhead - c.m_at) in
          if ph >= 0 && ph < clip_ticks then Gfx.fill g (x_of_tick ph) gy 1 gh c_play;
          (* what is under the pointer *)
          if Gui.hovered ui gx gy gw gh then begin
            let k = key_of_y ui.my in
            text ~c:c_dim g (gx + 4) (ry + 1) (Printf.sprintf "%s%d" key_names.(k mod 12) (k / 12 - 1))
          end);
      (* the keyboard *)
      for k = 0 to rows - 1 do
        let key = rv.low_key + k in
        let y = y_of_key key in
        let black = List.mem (key mod 12) [ 1; 3; 6; 8; 10 ] in
        Gfx.fill g (bx + 6) y kb (row - 1) (if black then 0x202428 else 0xD8DCE0);
        if key mod 12 = 0 then text ~c:0x30363C g (bx + 10) (y - 2) (Printf.sprintf "C%d" (key / 12 - 1))
      done;
      Gfx.rect g gx gy gw gh c_line;
      (* the mouse: a press, a drag going on, its end *)
      let set notes = edit st (fun p -> update_mclip p mcid (fun c -> { c with notes })) in
      let (qx, qy) = ui.press in
      let hit x y = List.find_index (fun n ->
          let x0 = x_of_tick n.tick and x1 = x_of_tick (n.tick + n.dur) and ny = y_of_key n.key in
          x >= x0 && x < max (x0 + 3) x1 && y >= ny && y < ny + row) c.notes in
      (match rv.rdrag with
       | None when ui.buttons land 1 <> 0 && Gui.hovered ui gx gy gw gh && qx >= gx && qx < gx + gw && qy >= gy && qy < gy + gh ->
         (match hit qx qy with
          | Some i ->
            let n = List.nth c.notes i in
            rv.rsel <- Some i;
            rv.rdrag <- Some (if x_of_tick (n.tick + n.dur) - qx <= 5 then NSize (i, n) else NMove (i, tick_of_x qx, key_of_y qy, n))
          | None ->
            (* a new note, its length dragged *)
            let n = { key = max 0 (min 127 (key_of_y qy)); vel = 100; tick = max 0 (snap_down (tick_of_x qx)); dur = rv.note_len } in
            set (c.notes @ [ n ]);
            let i = List.length c.notes in
            rv.rsel <- Some i; rv.rdrag <- Some (NSize (i, n)))
       | Some d when ui.buttons land 1 = 0 ->
         rv.rdrag <- None;
         (match d with
          | NMove (i, pt, pk, o) ->
            let dt = snap (tick_of_x ui.mx - pt) and dk = key_of_y ui.my - pk in
            if dt <> 0 || dk <> 0 then
              set (List.mapi (fun j n -> if j = i then { o with tick = max 0 (o.tick + dt); key = max 0 (min 127 (o.key + dk)) } else n) c.notes)
          | NSize (i, o) ->
            let dur = max (rv.grid / 2) (snap (tick_of_x ui.mx) - o.tick) in
            if dur <> o.dur then (rv.note_len <- dur; set (List.mapi (fun j n -> if j = i then { o with dur } else n) c.notes)))
       | _ -> ());
      (* the right button on a note: away; Delete: the chosen *)
      if Gui.right_clicked ui gx gy gw gh then
        (match hit ui.mx ui.my with Some i -> set (List.filteri (fun j _ -> j <> i) c.notes); rv.rsel <- None | None -> ());
      (match rv.rsel with
       | Some i when List.mem "\127" ui.keys || List.mem "\027[3~" ui.keys ->
         set (List.filteri (fun j _ -> j <> i) c.notes); rv.rsel <- None
       | _ -> ());
      (* the wheel: a note's velocity; elsewhere the keys (Shift: the time) *)
      if ui.wheel <> 0 && Gui.hovered ui gx gy gw gh then begin
        (match hit ui.mx ui.my with
         | Some i -> set (List.mapi (fun j n -> if j = i then { n with vel = max 1 (min 127 (n.vel - 5 * ui.wheel)) } else n) c.notes);
           st.status <- Printf.sprintf "Velocity %d" (List.nth c.notes i).vel
         | None ->
           if fst (Gui.modifiers ui) then rv.rx0 <- max 0 (rv.rx0 + int_of_float (float (ui.wheel * 40) *. rv.tpp))
           else rv.low_key <- max 0 (min (128 - rows) (rv.low_key - 2 * ui.wheel)));
        ui.wheel <- 0
      end;
      if close then (st.roll <- None; rv.rdrag <- None; st.status <- "")

(* ---- the step sequencer: a drum clip's pattern as a grid ---- *)
let gm_drum = function
  | 35 -> "Acoustic kick" | 36 -> "Kick" | 37 -> "Side stick" | 38 -> "Snare" | 39 -> "Clap" | 40 -> "Electric snare"
  | 41 -> "Low floor tom" | 42 -> "Closed hi-hat" | 43 -> "High floor tom" | 44 -> "Pedal hi-hat" | 45 -> "Low tom"
  | 46 -> "Open hi-hat" | 47 -> "Low-mid tom" | 48 -> "Hi-mid tom" | 49 -> "Crash" | 50 -> "High tom" | 51 -> "Ride"
  | 52 -> "China" | 53 -> "Ride bell" | 54 -> "Tambourine" | 55 -> "Splash" | 56 -> "Cowbell" | 57 -> "Crash 2"
  | 58 -> "Vibraslap" | 59 -> "Ride 2" | 60 -> "Hi bongo" | 61 -> "Low bongo" | 62 -> "Mute hi conga" | 63 -> "Open hi conga"
  | 64 -> "Low conga" | 65 -> "High timbale" | 66 -> "Low timbale" | 67 -> "High agogo" | 68 -> "Low agogo" | 69 -> "Cabasa"
  | 70 -> "Maracas" | 71 -> "Short whistle" | 72 -> "Long whistle" | 73 -> "Short guiro" | 74 -> "Long guiro" | 75 -> "Claves"
  | 76 -> "Hi wood block" | 77 -> "Low wood block" | 78 -> "Mute cuica" | 79 -> "Open cuica" | 80 -> "Mute triangle"
  | 81 -> "Open triangle" | k -> Printf.sprintf "Key %d" k
let usual_drums = [ 49; 51; 46; 42; 44; 50; 47; 45; 41; 39; 38; 37; 36 ]
let per_bars = [| 8; 16; 32; 12; 24 |]

let draw_steps ui st =
  match st.steps with
  | None -> ()
  | Some mcid ->
    match find_mclip (project st) mcid with
    | None -> st.steps <- None
    | Some (tr, c) ->
      let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
      let p = project st in
      let bx = 20 and by = Gui.menu_bar_height + 20 in
      let bw = w - 40 and bh = h - by - 20 in
      Gfx.fill g (bx + 4) (by + 4) bw bh 0x0A0C0E;
      Gfx.fill g bx by bw bh c_panel_hi;
      Gfx.rect g bx by bw bh c_text;
      (* (the bar of the meter where the clip begins: the tempo map's) *)
      let bar = bar_ticks_at p c.m_at in
      let loop = if c.loop > 0 then c.loop else bar in
      let bars = max 1 (loop / bar) in
      let step = bar / sv.per_bar in
      let nsteps = loop / step in
      let set f = edit st (fun p -> update_mclip p mcid f) in
      text ~bold:true g (bx + 14) (by + 8) (Printf.sprintf "%s: a drum pattern of %d bar%s, repeated across the clip (%s)" tr.name bars
                                              (if bars = 1 then "" else "s") (match tr.instr with Some i -> instrument_name i | None -> ""));
      text ~c:c_dim g (bx + 14) (by + 28) "Click: a step on or off; wheel on it: its velocity; right button: off. Space plays.";
      (* the controls *)
      let bx2 = bx + bw - 760 in
      if button ui bx2 (by + 6) 120 22 (Printf.sprintf "Pattern %d bar%s" bars (if bars = 1 then "" else "s")) then
        set (fun c -> { c with loop = (match bars with 1 -> 2 | 2 -> 4 | _ -> 1) * bar });
      if button ui (bx2 + 126) (by + 6) 110 22 (Printf.sprintf "%d steps a bar" sv.per_bar) then begin
        let i = match Array.find_index (( = ) sv.per_bar) per_bars with Some i -> i | None -> 0 in
        sv.per_bar <- per_bars.((i + 1) mod Array.length per_bars)
      end;
      if button ui (bx2 + 242) (by + 6) 26 22 "-" then set (fun c -> { c with swing = max 0 (c.swing - 10) });
      text g (bx2 + 274) (by + 9) (Printf.sprintf "Swing %d%%" c.swing);
      if button ui (bx2 + 352) (by + 6) 26 22 "+" then set (fun c -> { c with swing = min 100 (c.swing + 10) });
      if button ui (bx2 + 384) (by + 6) 104 22 (if sv.all_drums then "Usual drums" else "More drums") then sv.all_drums <- not sv.all_drums;
      if button ui (bx2 + 494) (by + 6) 60 22 "Clear" then set (fun c -> { c with notes = List.filter (fun n -> n.tick >= loop) c.notes });
      if button ui (bx2 + 560) (by + 6) 96 22 "Piano roll" then open_roll st mcid;
      let close = button ui (bx2 + 662) (by + 6) 90 22 "Close" || List.mem "\027" ui.keys in
      if List.mem " " ui.keys then toggle_play st;
      (* the rows: the usual drums (or all of GM's), and any other key it plays *)
      let base = if sv.all_drums then List.init 47 (fun i -> 81 - i) else usual_drums in
      let extra = List.sort_uniq compare (List.filter (fun k -> not (List.mem k base)) (List.map (fun n -> n.key) c.notes)) in
      let rows = Array.of_list (List.rev extra @ base) in
      let names_w = 140 in
      let gx = bx + 14 + names_w and gy = by + 56 in
      let gw = bw - 28 - names_w and gh = bh - 66 in
      let rh = max 12 (min 26 (gh / max 1 (Array.length rows))) in
      let cw = max 4 (gw / max 1 nsteps) in
      (* the step playing now *)
      let now = if Play.playing st.player && st.playhead >= c.m_at && st.playhead < c.m_at + c.m_len then
          Some ((ticks_of_frames p (st.playhead - c.m_at) mod loop) / step) else None in
      Array.iteri (fun r key ->
          let y = gy + r * rh in
          if y + rh <= gy + gh then begin
            text ~c:(if List.exists (fun n -> n.key = key && n.tick < loop) c.notes then c_text else c_dim) g (bx + 14) (y + (rh - Gfx.char_h) / 2) (gm_drum key);
            for k = 0 to nsteps - 1 do
              let x = gx + k * cw in
              let t0 = k * step in
              let here = List.filter (fun n -> n.key = key && n.tick >= t0 && n.tick < t0 + step) c.notes in
              let beat = (t0 / (ppq * 4 / max 1 (snd (meter_at p c.m_at)))) mod 2 = 0 in
              let bg = if now = Some k then 0x3A3020 else if beat then 0x262B31 else 0x1E2227 in
              Gfx.fill g (x + 1) (y + 1) (cw - 2) (rh - 2) bg;
              (match here with
               | n :: _ ->
                 let v = float n.vel /. 127. in
                 let lerp a b = int_of_float (float a +. (float b -. float a) *. v) in
                 Gfx.fill g (x + 2) (y + 2) (cw - 4) (rh - 4) ((lerp 0x60 0xF2 lsl 16) lor (lerp 0x40 0x9B lsl 8) lor lerp 0x20 0x38)
               | [] -> ());
              if t0 mod bar = 0 then Gfx.fill g x gy 1 (min gh (Array.length rows * rh)) 0x8A96A3;
              (* a click: on or off; the right button: off; the wheel: its velocity *)
              if ui.clicked && Gui.hovered ui x y cw rh then begin
                if here = [] then set (fun c -> { c with notes = c.notes @ [ { key; vel = 100; tick = t0; dur = step } ] })
                else set (fun c -> { c with notes = List.filter (fun n -> not (n.key = key && n.tick >= t0 && n.tick < t0 + step)) c.notes })
              end;
              if here <> [] && Gui.right_clicked ui x y cw rh then
                set (fun c -> { c with notes = List.filter (fun n -> not (n.key = key && n.tick >= t0 && n.tick < t0 + step)) c.notes });
              if here <> [] && ui.wheel <> 0 && Gui.hovered ui x y cw rh then begin
                let d = -10 * ui.wheel in
                set (fun c -> { c with notes = List.map (fun n -> if n.key = key && n.tick >= t0 && n.tick < t0 + step then { n with vel = max 1 (min 127 (n.vel + d)) } else n) c.notes });
                st.status <- Printf.sprintf "%s: velocity %d" (gm_drum key) (max 1 (min 127 ((List.hd here).vel + d)));
                ui.wheel <- 0
              end
            done
          end) rows;
      if close then (st.steps <- None; st.status <- "")

(* a MIDI track's instrument: its SoundFont's presets (drums: bank 128),
   searched; another SoundFont *)
let instr_top = ref 0
let draw_instr_pick ui st =
  match st.instr_pick with
  | None -> ()
  | Some (tid, q, sel) ->
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let bw = min (w - 40) 760 and bh = min (h - 40) 580 in
    let x = (w - bw) / 2 and y = (h - bh) / 2 in
    Gfx.fill g (x + 4) (y + 4) bw bh 0x0A0C0E;
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    let p = project st in
    let ins = match find_track p tid with Some { instr = Some i; _ } -> Some i | _ -> None in
    text ~bold:true g (x + 14) (y + 10) "The instrument (a SoundFont's preset)";
    ui.field <- 95;
    text ~c:c_dim g (x + 14) (y + 39) "Search";
    let q = Gui.text_field ui 95 (x + 80) (y + 36) (bw - 94) q in
    let font = match ins with Some i when i.font <> "" -> Mix.font i.font | _ -> None in
    let rows = (bh - 170) / 20 in
    let chosen = ref None in
    let all = match font with
      | Some f -> Array.to_list f.Sf2.presets
                  |> List.sort (fun a b -> compare (a.Sf2.p_bank, a.Sf2.p_program) (b.Sf2.p_bank, b.Sf2.p_program))
                  |> List.filter (fun pr -> contains (lower (pr.Sf2.p_name ^ (if pr.Sf2.p_bank = 128 then " drums" else ""))) (lower (String.trim q)))
      | None -> [] in
    let shown = Array.of_list all in
    let n = Array.length shown in
    (* (a long list: the wheel and the bar scroll it, the keys choose) *)
    let top, sel, lw = long_list ui ~x:(x + 10) ~y:(y + 70) ~w:(bw - 20) ~rowh:20 ~rows ~n ~top:!instr_top ~sel:(max 0 (min (n - 1) sel)) in
    let sel = max 0 sel in
    instr_top := top;
    st.instr_pick <- Some (tid, q, sel);
    (* the SoundFonts in the folder: one clicked, the track's *)
    let files = soundfonts () in
    let cur = match ins with Some i -> i.font | None -> "" in
    let fx = ref (x + 80) in
    text ~c:c_dim g (x + 14) (y + bh - 64) "SoundFont";
    List.iteri (fun k f ->
        if k < 4 then begin
          let label = Filename.remove_extension (Filename.basename f) in
          let bw' = min 160 (Gfx.label_width label + 16) in
          if button ~on:(f = cur) ui !fx (y + bh - 68) bw' 22 label && f <> cur then begin
            keep_default_font f;
            edit st (fun p -> match find_track p tid with
                | Some { instr = Some i; _ } -> set_instrument p tid { i with font = f }
                | _ -> p)
          end;
          fx := !fx + bw' + 6
        end) files;
    if files = [] then text ~c:c_dim g (x + 80) (y + bh - 64) ("none in " ^ soundfonts_dir);
    (match font, ins with
     | None, Some i when i.font <> "" && Sys.file_exists i.font -> text ~c:c_dim g (x + 14) (y + 70) (instrument_name i)
     | None, _ ->
       (* none yet: how to get one *)
       List.iteri (fun k l -> text ~c:(if k = 1 then c_text else c_dim) g (x + 14) (y + 70 + 20 * k) l) soundfont_help
     | Some _, _ -> ());
    for k = 0 to rows - 1 do
      let i = top + k in
      if i < n then begin
        let pr = shown.(i) in
        let ry = y + 70 + k * 20 in
        let cur = match ins with Some c -> c.bank = pr.Sf2.p_bank && c.program = pr.Sf2.p_program | None -> false in
        if i = sel then Gfx.fill g (x + 10) ry lw 20 c_clip_head;
        text ~c:(if cur then c_play else c_text) g (x + 16) (ry + 2)
          (Printf.sprintf "%s%3d  %s" (if pr.Sf2.p_bank = 128 then "Drums " else Printf.sprintf "%3d:" pr.Sf2.p_bank) pr.Sf2.p_program pr.Sf2.p_name);
        if ui.clicked && Gui.hovered ui (x + 10) ry lw 20 then begin
          st.instr_pick <- Some (tid, q, i);
          if ui.clicks >= 2 then chosen := Some pr
        end
      end
    done;
    let by = y + bh - 36 in
    if button ui (x + 14) by 170 26 "Another SoundFont..." then begin
      st.instr_pick <- None; ui.field <- 0; st.font_for <- Some tid;
      Gui.open_file_picker ~title:"A SoundFont (SF2)" ~dir:Source.home ~filter:(fun n -> Filename.check_suffix (String.lowercase_ascii n) ".sf2") 10
    end else begin
      if (button ui (x + bw - 196) by 86 26 "Use" || List.mem "\r" ui.keys || List.mem "\n" ui.keys) && n > 0 then chosen := Some shown.(sel);
      if button ui (x + bw - 100) by 86 26 "Cancel" || List.mem "\027" ui.keys then (st.instr_pick <- None; ui.field <- 0)
      else match !chosen, ins with
        | Some pr, Some i ->
          edit st (fun p -> set_instrument p tid { i with bank = pr.Sf2.p_bank; program = pr.Sf2.p_program });
          st.instr_pick <- None; ui.field <- 0;
          st.status <- "The instrument: " ^ pr.Sf2.p_name
        | _ -> ()
    end

(* the name of a chain or a preset being saved: Enter saves (a file of that
   name replaced), Esc closes *)
let draw_save_dialog ui st =
  match st.saving with
  | None -> ()
  | Some sj ->
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let bw = 520 and bh = 132 in
    let x = (w - bw) / 2 and y = (h - bh) / 2 in
    Gfx.fill g (x + 4) (y + 4) bw bh 0x0A0C0E;
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    let what = match sj.sj_eid with
      | Some eid -> (match find_effect (project st) eid with Some (_, e) -> "A preset of " ^ Fx.name e.kind | None -> "A preset")
      | None -> "The chain" in
    text ~bold:true g (x + 14) (y + 10) (what ^ ", saved as");
    ui.field <- 91;
    sj.sj_name <- Gui.text_field ui 91 (x + 14) (y + 40) (bw - 28) sj.sj_name;
    let dir = match sj.sj_eid with
      | Some eid -> (match find_effect (project st) eid with Some (_, e) -> preset_dir e.kind | None -> presets_dir)
      | None -> chains_dir in
    text ~c:c_dim g (x + 14) (y + 70) ("in " ^ dir);
    let by = y + bh - 34 in
    let go = button ui (x + bw - 196) by 86 26 "Save" || List.mem "\r" ui.keys || List.mem "\n" ui.keys in
    if button ui (x + bw - 100) by 86 26 "Cancel" || List.mem "\027" ui.keys then (st.saving <- None; ui.field <- 0)
    else if go && file_name sj.sj_name <> "" then begin
      let p = project st in
      let l = match sj.sj_eid, sj.sj_where with
        | Some eid, _ -> (match find_effect p eid with Some (_, e) -> [ saved_of_insert e ] | None -> [])
        | None, None -> List.map saved_of_insert p.master_fx
        | None, Some tid -> (match find_track p tid with Some t -> List.map saved_of_insert t.fx | None -> []) in
      let path = Filename.concat dir (file_name sj.sj_name ^ ".chain") in
      let existed = Sys.file_exists path in
      mkdirs dir;
      st.saving <- None; ui.field <- 0;
      st.status <-
        if l = [] then "Nothing to save: the chain is empty"
        else if write_chain path l then Printf.sprintf "%s %s (%d effect%s)" (if existed then "Replaced" else "Saved") path
            (List.length l) (if List.length l = 1 then "" else "s")
        else "Not saved: " ^ path
    end

let draw_picker ui st =
  match st.picker with
  | None -> ()
  | Some pk ->
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let bw = min (w - 40) 860 and bh = min (h - 40) 640 in
    let x = (w - bw) / 2 and y = (h - bh) / 2 in
    Gfx.fill g (x + 4) (y + 4) bw bh 0x0A0C0E;
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    let p = project st in
    let owner = match pk.pwhere with None -> "the master" | Some tid -> (match find_track p tid with Some t -> t.name | None -> "") in
    text ~bold:true g (x + 14) (y + 10)
      (if pk.preturn then "A new FX return: its effect (all wet; the tracks' sends set how much of each goes in)"
       else "Add an effect or a send to " ^ owner);
    (* the plugins still being looked for: more come (mynos-dchy.53) *)
    if Clap.scanning () then begin
      let m = Printf.sprintf "Looking for plugins: %d of %d files..." (Atomic.get Clap.progress) (Atomic.get Clap.progress_of) in
      text ~c:c_meter_clip g (x + bw - 14 - Gfx.label_width m) (y + 10) m
    end;
    let all = if pk.preturn then all_picks () else match pk.pwhere with
      | Some tid -> all_picks ~sends_of:(p, tid) () | None -> all_picks () in
    (* the search: what is typed goes there *)
    ui.field <- 80;
    let q = Gui.text_field ui 80 (x + 100) (y + 36) (bw - 114) pk.q in
    text ~c:c_dim g (x + 14) (y + 39) "Search";
    if q <> pk.q then (pk.q <- q; pk.psel <- 0; pk.ptop <- 0);
    let changed v f = if v <> f then (pk.psel <- 0; pk.ptop <- 0) in
    (* (each format with how many it has: plugins come after the built-in
       effects and the chains, past the first page) *)
    let count f = List.length (List.filter (fun p -> p.pformat = f) all) in
    let fchip f label = (f, match count f with 0 -> label | n -> Printf.sprintf "%s %d" label n) in
    let v = chips ui (x + 14) (y + 66) "Format"
        ((if count "Send" > 0 then [ fchip "Send" "Sends" ] else [])
         @ [ fchip "Built-in" "Built-in"; fchip "Chain" "Chains"; fchip "CLAP" "CLAP"; fchip "LV2" "LV2"; fchip "VST3" "VST3" ]) pk.f_format in
    changed v pk.f_format; pk.f_format <- v;
    let v = chips ui (x + 14) (y + 92) "Kind"
        (List.map (fun c -> (c, c)) [ "EQ"; "Dynamics"; "Reverb"; "Delay"; "Modulation"; "Distortion/Amp"; "Utility"; "Other" ]) pk.f_cat in
    changed v pk.f_cat; pk.f_cat <- v;
    let v = chips ui (x + 14) (y + 118) "Channels" [ ("stereo", "Stereo"); ("mono", "Mono") ] pk.f_ch in
    changed v pk.f_ch; pk.f_ch <- v;
    let vendors = List.sort_uniq compare (List.filter (( <> ) "") (List.map (fun p -> p.pvendor) all)) in
    let vendors = List.filteri (fun i _ -> i < 7) vendors in
    let v = chips ui (x + 14) (y + 144) "From" (List.map (fun v -> (v, if String.length v > 16 then String.sub v 0 15 ^ "." else v)) vendors) pk.f_vendor in
    changed v pk.f_vendor; pk.f_vendor <- v;
    (* the list *)
    let shown = Array.of_list (picks_shown pk all) in
    let n = Array.length shown in
    let ly = y + 178 and rowh = 22 in
    let rows = max 1 ((bh - 178 - 50) / rowh) in
    let cols = [| 12; 330; 480; 640; 720 |] in
    Array.iteri (fun i hd -> text ~c:c_dim g (x + cols.(i)) (ly - 2) hd) [| "Name"; "Kind"; "From"; "Format"; "Channels" |];
    let ly = ly + 18 in
    Gfx.fill g (x + 8) ly (bw - 16) (rows * rowh) c_bg;
    (* the keys: Up, Down, Page Up/Down, Home, End; Enter adds; Esc closes *)
    let top, sel, lw = long_list ui ~x:(x + 8) ~y:ly ~w:(bw - 16) ~rowh ~rows ~n ~top:pk.ptop ~sel:pk.psel in
    pk.ptop <- top; pk.psel <- max 0 sel;
    let add = ref None in
    for r = 0 to rows - 1 do
      let i = pk.ptop + r in
      if i < n then begin
        let it = shown.(i) and ry = ly + r * rowh in
        if i = pk.psel then Gfx.fill g (x + 8) ry lw rowh c_clip_head;
        let cell k s c = Gfx.with_clip (x + cols.(k)) ry ((if k + 1 < Array.length cols then cols.(k + 1) else bw - 10) - cols.(k) - 8) rowh
            (fun () -> text ~c g (x + cols.(k)) (ry + 2) s) in
        cell 0 it.pname c_text; cell 1 it.pcat c_dim; cell 2 it.pvendor c_dim;
        cell 3 it.pformat (match it.pformat with "LV2" -> 0x9FD37A | "CLAP" -> 0xC9A8F0 | "VST3" -> 0x7FC4E8 | "Chain" -> c_auto | "Send" -> c_play | _ -> c_dim);
        cell 4 it.pch c_dim;
        if clicked_in ui (x + 8) ry lw rowh then begin
          if ui.clicks >= 2 && pk.psel = i then add := Some it;
          pk.psel <- i
        end
      end
    done;
    let by = y + bh - 36 in
    text ~c:c_dim g (x + 14) (by + 4)
      (Printf.sprintf "%d of %d   the wheel scrolls; Up/Down chooses, Enter adds; Esc closes" n (List.length all));
    if pk.preturn then begin
      if button ui (x + bw - 372) by 166 26 "Empty return" then (st.picker <- None; ui.field <- 0; make_return st None pk.psend_from)
    end else if button ui (x + bw - 372) by 166 26 "Save this chain..." then begin
      let owner = match pk.pwhere with Some tid -> (match find_track (project st) tid with Some t -> t.name | None -> "Track") | None -> "Master" in
      st.picker <- None; st.saving <- Some { sj_where = pk.pwhere; sj_eid = None; sj_name = owner ^ " chain" }; ui.field <- 91
    end;
    if (button ui (x + bw - 196) by 86 26 "Add" || List.mem "\r" ui.keys || List.mem "\n" ui.keys) && n > 0 then
      add := Some shown.(max 0 (min (n - 1) pk.psel));
    if button ui (x + bw - 100) by 86 26 "Cancel" || List.mem "\027" ui.keys then (st.picker <- None; ui.field <- 0)
    else match !add with
      | Some it ->
        st.picker <- None; ui.field <- 0;
        (match it.pk, pk.pwhere with
         | _ when pk.preturn -> make_return st (Some it) pk.psend_from
         | P_send None, Some tid -> open_fx_menu ~return:true ~send_from:tid ui st None
         | P_send (Some b), Some tid ->
           let pr = project st in
           let had = match find_track pr tid with
             | Some t -> (match List.find_opt (fun sd -> sd.to_bus = b) t.sends with Some sd when sd.level > 0. -> Some sd | _ -> None)
             | None -> None in
           (match had with
            | Some _ -> ()
            | None -> st.hist <- apply st.hist (set_send pr tid b 1.));
           !open_sends_r tid;
           st.status <- (match find_track pr b with
               | Some r -> Printf.sprintf "%s to %s (its knob in Sends)" (if had <> None then "Already sending" else "Sending at 0 dB") r.name
               | None -> "")
         | _ -> add_pick st pk.pwhere it)
      | None -> ()

(* the project as the frame began; when the last step for changes made
   with no button held was taken (and what it kept): turns of the wheel
   less than 0.8 s apart one step (not when another step came between) *)
let frame_proj = ref (empty 48000)
let free_at = ref 0.
let free_top = ref (empty 48000)

(* a gesture one undo step: sliders, faders, knobs change the project as
   they move (no step each move); when the button comes up, a change no
   step was taken for gets one, back to how it was at the press *)
let gesture_begin (ui : Gui.ui) st =
  if ui.presses <> st.press_seen then (st.press_seen <- ui.presses; st.press_proj <- project st);
  frame_proj := project st

let gesture_undo (ui : Gui.ui) st =
  let down = ui.buttons land 1 <> 0 in
  if st.was_down && not down then begin
    let h = st.hist in
    let taken = match h.before, h.after with
      | b :: _, _ when b == st.press_proj -> true       (* a step taken for it (or a redo) *)
      | _, a :: _ when a == st.press_proj -> true       (* an undo *)
      | [], [] -> true                                  (* a history begun again: new, opened *)
      | _ -> false in
    if h.now != st.press_proj && not taken then
      st.hist <- { h with before = st.press_proj :: h.before; after = [] }
  end
  (* a change with no button held (the wheel on a knob, a plugin's own
     window, the keys) no step was taken for: one, back to the frame's
     beginning; joined to the last such if it came less than 0.8 s after
     it and nothing else since *)
  else if not down && not st.was_down then begin
    let h = st.hist in
    let fp = !frame_proj in
    if h.now != fp then begin
      let taken = match h.before with b :: _ -> b == fp | [] -> false in
      let undone = match h.after with a :: _ -> a == fp | [] -> false in
      if not taken && not undone then begin
        let t = Unix.gettimeofday () in
        let joined = t -. !free_at < 0.8 && (match h.before with b :: _ -> b == !free_top | [] -> false) in
        if not joined then (st.hist <- { h with before = fp :: h.before; after = [] }; free_top := fp);
        free_at := t
      end
    end
  end;
  st.was_down <- down

(* the export box: the format, the folder, numbers, a loudness, the regions *)
let ex_was_shown = ref false
let draw_export_box ui st =
  let ex = st.ex in
  (* (the key that opened it, R, typed into no field) *)
  if ex.shown && not !ex_was_shown then ui.Gui.keys <- [];
  ex_was_shown := ex.shown;
  if ex.shown then begin
    let p = project st in
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let rs = p.regions in
    let rows = if ex.what = 1 then min 10 (List.length rs) else 0 in
    let bw = 680 and bh = 300 + (if ex.what = 1 then 22 * rows + 10 else 0) in
    let x = (w - bw) / 2 and y = max 30 ((h - bh) / 2) in
    Gfx.fill g (x + 4) (y + 4) bw bh 0x0A0C0E;
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    text ~bold:true g (x + 14) (y + 10) "Render";
    let row k label = text ~c:c_dim g (x + 14) (y + 44 + 30 * k) label in
    (* a row of choices: the one on lit *)
    let choices k items cur set =
      let cx = ref (x + 130) in
      Array.iteri (fun i lbl ->
          let bw' = Gfx.label_width lbl + 20 in
          if button ~on:(i = cur) ui !cx (y + 40 + 30 * k) bw' 22 lbl then set i;
          cx := !cx + bw' + 6) items in
    row 0 "What";
    let sel_label = match st.sel with
      | Some (a, b) -> Printf.sprintf "the selection (%s)" (short_time p.rate (b - a))
      | None -> Printf.sprintf "the whole song (%s)" (short_time p.rate (length p)) in
    choices 0 [| sel_label; Printf.sprintf "regions (%d)" (List.length rs) |] ex.what (fun i -> ex.what <- i);
    row 1 "Format";
    choices 1 (Array.map fst render_formats) ex.fmt (fun i -> ex.fmt <- i);
    (match ex.fmt with
     | 0 -> row 2 "Depth"; choices 2 (Array.map fst render_depths) ex.depth (fun i -> ex.depth <- i)
     | 2 -> row 2 "Depth"; choices 2 (Array.map fst render_fdepths) ex.fdepth (fun i -> ex.fdepth <- i)
     | 3 -> row 2 "Bit rate"; choices 2 (Array.map fst render_opusq) ex.opusq (fun i -> ex.opusq <- i)
     | 4 -> row 2 "Quality"; choices 2 (Array.map fst render_vorbq) ex.vorbq (fun i -> ex.vorbq <- i)
     | _ -> row 2 "Quality"; choices 2 (Array.map fst render_mp3q) ex.mp3q (fun i -> ex.mp3q <- i));
    row 3 "Rate";
    (* (a rate the project's already: not twice; Opus: 48 kHz alone) *)
    if render_rates.(ex.rate_i) = p.rate then ex.rate_i <- 0;
    if ex.fmt = 3 then text ~c:c_dim g (x + 130) (y + 134) "48 kHz (Opus's own rate: the mix resampled to it)" else begin
    let cx = ref (x + 130) in
    Array.iteri (fun i r ->
        if i = 0 || r <> p.rate then begin
          let lbl = if r = 0 then Printf.sprintf "%g kHz (the project's)" (float p.rate /. 1000.) else Printf.sprintf "%g kHz" (float r /. 1000.) in
          let bw' = Gfx.label_width lbl + 20 in
          if button ~on:(i = ex.rate_i) ui !cx (y + 130) bw' 22 lbl then ex.rate_i <- i;
          cx := !cx + bw' + 6
        end) render_rates
    end;
    row 4 "Loudness";
    if button ui (x + 130) (y + 160) 240 22 (snd export_targets.(ex.loud)) then ex.loud <- (ex.loud + 1) mod Array.length export_targets;
    if ex.loud > 0 then text ~c:c_dim g (x + 380) (y + 164) "true peak -1 dBTP at most";
    row 5 "Folder";
    if ui.field <> 70 && ui.field <> 71 then ui.field <- 70;
    ex.dir <- Gui.text_field ui 70 (x + 130) (y + 190) (bw - 144) ex.dir;
    if ex.what = 0 then begin
      row 6 "Name";
      ex.fname <- Gui.text_field ui 71 (x + 130) (y + 220) (bw - 220) ex.fname;
      text ~c:c_dim g (x + bw - 80) (y + 224) ("." ^ snd render_formats.(ex.fmt))
    end else begin
      row 6 "Names";
      if button ~on:ex.numbered ui (x + 130) (y + 220) 240 22 (if ex.numbered then "numbered: 01-Song-1" else "the regions' names") then ex.numbered <- not ex.numbered;
      (* the regions: a box each *)
      List.iteri (fun i r ->
          if i < rows then begin
            let yy = y + 254 + 22 * i in
            let on = List.mem r.rid ex.chosen in
            Gfx.fill g (x + 14) yy 14 14 (if on then c_clip_head else c_bg);
            Gfx.rect g (x + 14) yy 14 14 c_line;
            if on then text ~bold:true g (x + 17) (yy - 2) "x";
            text g (x + 36) (yy - 1) r.rname;
            text ~c:c_dim g (x + 300) (yy - 1) (Printf.sprintf "%s  (%s)" (short_time p.rate r.rstart) (short_time p.rate (r.rend - r.rstart)));
            if ui.clicked && Gui.hovered ui (x + 10) yy (bw - 20) 18 then
              ex.chosen <- (if on then List.filter (( <> ) r.rid) ex.chosen else r.rid :: ex.chosen)
          end)
        rs;
      if List.length rs > rows then text ~c:c_dim g (x + 36) (y + 254 + 22 * rows) (Printf.sprintf "(%d more, all exported if chosen with All)" (List.length rs - rows))
    end;
    let by = y + bh - 34 in
    if ex.what = 1 then begin
      if button ui (x + 14) by 60 24 "All" then ex.chosen <- List.map (fun r -> r.rid) rs;
      if button ui (x + 80) by 60 24 "None" then ex.chosen <- []
    end;
    if button ui (x + bw - 196) by 86 24 "Render" || List.mem "\r" ui.keys then begin
      ex.shown <- false; ui.field <- 0; export_with st
    end;
    if button ui (x + bw - 100) by 86 24 "Cancel" || List.mem "\027" ui.keys then (ex.shown <- false; ui.field <- 0)
  end

let open_export ?(mp3 = false) st =
  let p = project st in
  if p.regions = [] then st.status <- "No regions: Regions, Find songs (or a region from the selection)"
  else begin
    let ex = st.ex in
    (* the regions chosen: those still there, else all *)
    let still = List.filter (fun rid -> List.exists (fun r -> r.rid = rid) p.regions) ex.chosen in
    ex.chosen <- (if still = [] then List.map (fun r -> r.rid) p.regions else still);
    ex.what <- 1;
    if mp3 then ex.fmt <- 1;
    (match st.path with Some f when ex.dir = Source.home -> ex.dir <- Filename.dirname f | _ -> ());
    ex.shown <- true
  end

(* ---- a convolution's response from a WAV file: at the project's rate
   (Catmull-Rom between its samples when its rate is another), 12 s at
   most; mono: the same both sides ---- *)
let read_ir path rate =
  try
    if Filename.check_suffix (String.lowercase_ascii path) ".flac" then begin
      (* a FLAC's, decoded whole (12 s at most), its samples scaled to -1 .. 1 *)
      let l = ref [] and r = ref [] and info = ref None in
      let inf = In_channel.with_open_bin path (fun ic ->
          Flac.decode ~on_info:(fun i -> info := Some i) (In_channel.input ic) (fun chans n ->
              match !info with
              | Some i ->
                let k = 1. /. float (1 lsl (i.Flac.bps - 1)) in
                let c1 = if Array.length chans > 1 then chans.(1) else chans.(0) in
                l := Array.init n (fun f -> float chans.(0).(f) *. k) :: !l;
                r := Array.init n (fun f -> float c1.(f) *. k) :: !r
              | None -> ())) in
      let cat x = Array.concat (List.rev !x) in
      let cap = inf.Flac.rate * 12 in
      let trim a = if Array.length a > cap then Array.sub a 0 cap else a in
      let resample x =
        let frames = Array.length x in
        if inf.Flac.rate = rate then x
        else begin
          let nn = int_of_float (float frames *. float rate /. float inf.Flac.rate) in
          let at q = if q < 0 || q >= frames then 0. else x.(q) in
          Array.init nn (fun j ->
              let t = float j *. float inf.Flac.rate /. float rate in
              let k = int_of_float t in
              let u = t -. float k in
              let p0 = at (k - 1) and p1 = at k and p2 = at (k + 1) and p3 = at (k + 2) in
              p1 +. 0.5 *. u *. (p2 -. p0 +. u *. (2. *. p0 -. 5. *. p1 +. 4. *. p2 -. p3 +. u *. (3. *. (p1 -. p2) +. p3 -. p0))))
        end in
      Some (resample (trim (cat l)), resample (trim (cat r)))
    end else
    let s = In_channel.with_open_bin path In_channel.input_all in
    let read o n = if o >= String.length s then "" else String.sub s o (min n (String.length s - o)) in
    match Wav.parse ~read ~size:(Int64.of_int (String.length s)) with
    | Error _ -> None
    | Ok i ->
      let frames = min (min i.Wav.frames (i.Wav.rate * 12)) (Sys.max_floatarray_length / max 1 i.Wav.channels) in
      let raw = Array.make (frames * i.Wav.channels) 0. in
      Wav.decode i s i.Wav.data_offset frames raw 0;
      let chan c = Array.init frames (fun f -> raw.(f * i.Wav.channels + min c (i.Wav.channels - 1))) in
      let resample x =
        if i.Wav.rate = rate then x
        else begin
          let n = int_of_float (float frames *. float rate /. float i.Wav.rate) in
          let at q = if q < 0 || q >= frames then 0. else x.(q) in
          Array.init n (fun j ->
              let t = float j *. float i.Wav.rate /. float rate in
              let k = int_of_float t in
              let u = t -. float k in
              let p0 = at (k - 1) and p1 = at k and p2 = at (k + 1) and p3 = at (k + 2) in
              p1 +. 0.5 *. u *. (p2 -. p0 +. u *. (2. *. p0 -. 5. *. p1 +. 4. *. p2 -. p3 +. u *. (3. *. (p1 -. p2) +. p3 -. p0))))
        end in
      Some (resample (chan 0), resample (chan 1))
  with _ -> None

(* ---- projects: saved, opened, saved by themselves ---- *)
let sources_of st =
  let p = project st in
  let used = List.concat_map (fun t -> List.map (fun c -> c.source) t.clips) p.tracks |> List.sort_uniq compare in
  List.filter_map (fun id -> match Hashtbl.find_opt st.sources id with
      | Some s when s.spath <> "" -> Some (id, s.spath) | _ -> None) used

let write_project st path =
  let states eid = match Fx.profile eid with Some p -> Some (Fx.profile_to_string p) | None -> Clap.current_state eid in
  let text = Project.to_string ~master:(project st).master_gain ~states (project st) (sources_of st) in
  let tmp = path ^ ".part" in
  Out_channel.with_open_bin tmp (fun oc -> output_string oc text);
  Sys.rename tmp path

let save_to st path =
  match write_project st path with
  | () -> st.path <- Some path; st.saved <- project st; st.status <- "Saved " ^ path
  | exception Sys_error e -> st.status <- "Not saved: " ^ e

let save st =
  match st.path with
  | Some path -> save_to st path
  | None ->
    let first = match (project st).tracks with t :: _ -> safe_name t.name | [] -> "project" in
    st.save_as <- Some (Source.home ^ Printf.sprintf "/%s.eut" first)

let autosave st =
  if (project st) != st.autosaved && Unix.gettimeofday () > st.autosave_at then begin
    st.autosave_at <- Unix.gettimeofday () +. 120.;
    st.autosaved <- project st;
    (try
       (try Unix.mkdir Source.cache_dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
       write_project st (Source.cache_dir ^ "/autosave.eut")
     with Sys_error _ | Unix.Unix_error _ -> ())
  end

(* a project opened: its sources opened again by their numbers, in threads *)
let open_project st path =
  let data = try In_channel.with_open_bin path In_channel.input_all with Sys_error _ -> "" in
  match Project.of_string (In_channel.with_open_bin path In_channel.input_all) with
  | exception Sys_error e -> st.status <- e
  | exception Project.Bad e -> st.status <- Filename.basename path ^ ": " ^ e
  | p, master, srcs ->
    stop_play st;
    let states = Project.states_of_string data in
    Clap.reset_states (List.filter (fun (_, s) -> Fx.profile_of_string s = None) states);
    List.iter (fun (e, s) -> match Fx.profile_of_string s with Some p -> Fx.set_profile e p | None -> ()) states;
    Mutex.protect st.lock (fun () -> Hashtbl.reset st.sources);
    let p = { p with master_gain = master } in
    frame_proj := p;
    st.hist <- start p; st.saved <- p; st.autosaved <- p; st.path <- Some path;
    st.sel <- None; st.sel_tracks <- []; st.sel_clips <- []; st.sel_fx <- None; st.sends_for <- None; st.playhead <- 0;
    st.reopen_left <- List.length srcs;
    st.status <- Printf.sprintf "Opening %s: %d sources" (Filename.basename path) (List.length srcs);
    List.iter (fun (id, spath) ->
        ignore (Thread.create (fun () ->
            let r = Source.open_file ~rate:p.rate spath in
            Mutex.protect st.lock (fun () -> st.reopening <- (id, r) :: st.reopening)) ())) srcs

let take_reopened st =
  let l = Mutex.protect st.lock (fun () -> let l = st.reopening in st.reopening <- []; l) in
  List.iter (fun (id, r) ->
      st.reopen_left <- st.reopen_left - 1;
      match r with
      | Ok s -> Mutex.protect st.lock (fun () -> Hashtbl.replace st.sources id (of_source s));
        if st.reopen_left = 0 then st.status <- "Opened " ^ Option.value st.path ~default:""
      | Error e -> st.status <- "A source not found: " ^ e)
    l

(* the "save as" box: a name, Save or Cancel *)
let draw_save_as ui st =
  match st.save_as with
  | None -> ()
  | Some name ->
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let bw = 560 and bh = 110 in
    let x = (w - bw) / 2 and y = (h - bh) / 2 in
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    text ~bold:true g (x + 14) (y + 10) "Save the project as";
    ui.field <- 60;
    let name' = Gui.text_field ui 60 (x + 14) (y + 36) (bw - 28) name in
    st.save_as <- Some name';
    let go = button ui (x + bw - 196) (y + 72) 86 26 "Save" || List.mem "\r" ui.keys || List.mem "\n" ui.keys in
    if button ui (x + bw - 100) (y + 72) 86 26 "Cancel" || List.mem "\027" ui.keys then st.save_as <- None
    else if go && String.trim name' <> "" then begin
      let path = String.trim name' in
      let path = if Filename.check_suffix path ".eut" then path else path ^ ".eut" in
      st.save_as <- None;
      save_to st path
    end

(* ---- markers: added at the playhead; the playhead to the mark before or
   after (markers, regions' ends, the start, the end) ---- *)
let add_marker_here st =
  edit st (fun p -> fst (add_marker p ~name:(Printf.sprintf "Marker %d" (List.length p.markers + 1)) st.playhead))

let jump st dir =
  let p = project st in
  let marks = List.sort_uniq compare
      (0 :: length p :: List.map (fun m -> m.mat) p.markers @ List.concat_map (fun r -> [ r.rstart; r.rend ]) p.regions) in
  let target =
    if dir < 0 then List.fold_left (fun acc m -> if m < st.playhead - p.rate / 10 then Some m else acc) None marks
    else List.find_opt (fun m -> m > st.playhead) marks in
  match target with
  | Some f -> if Play.playing st.player then (stop_play st; st.playhead <- f; toggle_play st) else st.playhead <- f
  | None -> ()

(* the transport's keys, in the main window and in an effect chain's
   (adjusting effects while listening: the owner's, mynos-dchy.84): Space
   plays, pauses, ends a recording; Home to the start, End to the end;
   Ctrl+Left, Ctrl+Right a bar back, on (from a bar line's first tenth of
   a second, the one before; playing goes on from there, mynos-dchy.85).
   Whether it was one *)
let transport_key st k =
  let p = project st in
  let go f = if Play.playing st.player then (stop_play st; st.playhead <- f; toggle_play st) else st.playhead <- f in
  match k with
  | " " -> if st.recording <> None then record_stop st else toggle_play st; true
  | "\027[H" -> if st.recording = None then (stop_play st; st.playhead <- 0); true
  | "\027[F" -> if st.recording = None then go (length p); true
  | "\027[1;5D" ->
    if st.recording = None then begin
      let b = fst (bar_beat p (max 0 (st.playhead - p.rate / 10))) - 1 in
      go (max 0 (int_of_float (frame_of_bar p b)))
    end; true
  | "\027[1;5C" ->
    if st.recording = None then go (int_of_float (frame_of_bar p (fst (bar_beat p st.playhead)))); true
  | _ -> false

(* the main window's ui (an effect chain's window opened above it) *)
let main_ui : Gui.ui option ref = ref None

(* ---- the window ---- *)
(* the options (the menu Options): kept in ~/.euterpe/options *)
let options_path = Source.home ^ "/.euterpe/options"
let save_options st =
  let b x = if x then "1" else "0" in
  try
    (try Unix.mkdir (Source.home ^ "/.euterpe") 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    Out_channel.with_open_bin options_path (fun oc ->
        List.iter (fun (k, v) -> Printf.fprintf oc "%s %s\n" k (b v))
          [ ("snap", st.snap); ("snap-grid", st.snap_grid); ("snap-clips", st.snap_clips); ("snap-marks", st.snap_marks);
            ("snap-playhead", st.snap_playhead); ("grid", st.grid); ("ripple", st.ripple); ("ripple-all", st.ripple_all);
            ("monitor", st.monitor); ("metronome", st.click); ("count-in", st.count_in); ("punch", st.punch);
            ("clickless", !Mix.clickless); ("mixer-hidden", not !mixer_shown); ("follow", !follow) ];
        Printf.fprintf oc "mixer-size %d\n" !mixer_size)
  with Sys_error _ | Unix.Unix_error _ -> ()
let () = save_options_r := save_options

(* the mixer shown or hidden (View, X): kept *)
let toggle_mixer st =
  mixer_shown := not !mixer_shown;
  st.status <- (if !mixer_shown then "The mixer shown (drag its edge to size it)" else "The mixer hidden (X shows it)");
  save_options st

let load_options st =
  match In_channel.with_open_bin options_path In_channel.input_all with
  | exception Sys_error _ -> ()
  | text ->
    List.iter (fun l -> match String.split_on_char ' ' (String.trim l) with
        | [ "mixer-size"; v ] -> (match int_of_string_opt v with Some n -> mixer_size := n; mixer_size_set := true | None -> ())
        | [ k; v ] -> let v = v = "1" in
          (match k with
           | "snap" -> st.snap <- v | "snap-grid" -> st.snap_grid <- v | "snap-clips" -> st.snap_clips <- v
           | "snap-marks" -> st.snap_marks <- v | "snap-playhead" -> st.snap_playhead <- v | "grid" -> st.grid <- v
           | "ripple" -> st.ripple <- v | "ripple-all" -> st.ripple_all <- v
           | "monitor" -> st.monitor <- v | "metronome" -> st.click <- v | "count-in" -> st.count_in <- v
           | "punch" -> st.punch <- v | "clickless" -> Mix.clickless := v | "mixer-hidden" -> mixer_shown := not v | "follow" -> follow := v | _ -> ())
        | _ -> ()) (String.split_on_char '\n' text)

(* ---- the sound devices (sound/1's devices and prefer, sound.md's 10):
   the input and the output chosen in Options, kept in ~/.euterpe/devices
   and given soundd at the start. soundd has one mix: the output chosen is
   every program's ---- *)
let devices_path = Source.home ^ "/.euterpe/devices"
let dev_choice = ref ("", "")                 (* input, output: "" the last plugged in *)
let dev_names = ref []                        (* the open menu's names, "" first *)
let devices_apply st =
  let i, o = !dev_choice in
  try Sound.prefer ~input:i ~output:o ()
  with _ -> st.status <- "This MyNOS's sound cannot choose devices (an older soundd)"
let devices_load st =
  match In_channel.with_open_bin devices_path In_channel.input_all with
  | exception Sys_error _ -> ()
  | t -> (match String.split_on_char '\n' t with
      | i :: o :: _ -> dev_choice := (i, o); devices_apply st
      | _ -> ())
let devices_keep () =
  (try Unix.mkdir (Source.home ^ "/.euterpe") 0o755 with Unix.Unix_error _ -> ());
  try Out_channel.with_open_bin devices_path (fun oc -> let i, o = !dev_choice in Printf.fprintf oc "%s\n%s\n" i o)
  with Sys_error _ -> ()
let open_devices ui st input =
  match Sound.devices () with
  | exception _ -> st.status <- "This MyNOS's sound has no list of devices (an older soundd)"
  | devs, pi, po ->
    let does = if input then 2 else 1 and now = if input then 8 else 4 in
    let pref = if input then pi else po in
    let ds = List.filter (fun (_, f) -> f land does <> 0) devs in
    let mark on s = (if on then "\xe2\x97\x8f  " else "\xe2\x97\x8b  ") ^ s in
    dev_names := "" :: List.map fst ds;
    Gui.open_menu ui (if input then 12 else 13)
      (mark (pref = "") "Automatic: the last plugged in"
       :: List.map (fun (n, f) -> mark (pref = n) (if f land now <> 0 then n ^ "  (in use)" else n)) ds);
    ui.clicked <- false
let devices_chosen st input i =
  match List.nth_opt !dev_names i with
  | Some n ->
    let ci, co = !dev_choice in
    dev_choice := (if input then (n, co) else (ci, n));
    devices_keep (); devices_apply st;
    let what = if n = "" then "the last plugged in" else n in
    st.status <- if input then "Recording from " ^ what ^ " (from the next take)"
      else "Playing through " ^ what ^ " (every program's sound: soundd has one mix)"
  | None -> ()

let options_menu st =
  let mark on s = (if on then "\xe2\x97\x8f  " else "\xe2\x97\x8b  ") ^ s in
  [ mark st.snap "Snap  G"; "-";
    mark st.snap_grid "Snap to the grid"; mark st.snap_clips "Snap to clips' edges";
    mark st.snap_marks "Snap to markers and regions"; mark st.snap_playhead "Snap to the playhead"; "-";
    mark st.grid "Show the grid  Shift+G"; "     Tempo and meter..."; "-";
    mark st.ripple "Ripple"; mark (st.ripple && st.ripple_all) "Ripple on all tracks"; "-";
    mark st.monitor "Hear armed tracks while recording"; mark st.click "Metronome while recording";
    mark st.count_in "Count in one bar"; mark st.punch "Punch in and out on the selection"; "-";
    mark !Mix.clickless "Clickless edges: joins crossfaded, free edges faded"; "-";
    mark !follow "Follow the playhead while playing"; "-";
    "     Sound input...  (" ^ (match fst !dev_choice with "" -> "automatic" | n -> n) ^ ")";
    "     Sound output...  (" ^ (match snd !dev_choice with "" -> "automatic" | n -> n) ^ ")" ]

let menus_static = [ ("File", [ "Open audio..."; "Render...  R"; "Export regions..."; "Quit"; "-";
                         "Render as MP3..."; "Export regions as MP3..."; "-";
                         "New project"; "Open project..."; "Save project  Ctrl+S"; "Save project as..."; "-";
                         "Export MIDI" ]);
              ("Edit", [ "Undo  Ctrl+Z"; "Redo  Ctrl+Y"; "Cut  Ctrl+X"; "Copy  Ctrl+C"; "Paste  Ctrl+V"; "Delete"; "Split at playhead  S";
                         "Normalize clip  N"; "Clip gain +1 dB  ."; "Clip gain -1 dB  ,"; "Remove clip"; "-";
                         "Normalize clip to -14 LUFS"; "Measure loudness  L"; "-"; "Stretch and transpose...  T" ]);
              ("Regions", [ "Find songs  F"; "Region from selection"; "Clear regions"; "-"; "Add marker  M"; "Remove markers";
                            "Previous mark  PgUp"; "Next mark  PgDn" ]);
              ("Mix", [ "Add FX return..."; "Add bus"; "Remove the selected track or bus"; "Add track"; "Add MIDI track"; "Add drum track"; "-";
                        "Align tracks (to the first chosen)"; "Gain staging: every track to -18 dBFS"; "Ride vocal (the chosen track)..."; "-";
                        "Measure the latency (a cable from output to input)" ]);
              ("View", [ "Zoom in  +"; "Zoom out  -"; "Zoom to fit  0"; "Zoom to selection  Z"; "Amplitude up  Up"; "Amplitude down  Down"; "Taller tracks  ]"; "Shorter tracks  ["; "-";
                         "Show or hide the mixer  X" ]) ]

let menus st = menus_static @ [ ("Options", options_menu st) ]
let options_sign = ref ""
let last_playhead = ref 0

(* the tempo box: the tempo and the meter from a bar (or for it alone: the
   next bar back to what was in force) *)
let draw_tempo_dialog (ui : Gui.ui) st =
  match !tempo_dialog with
  | None -> ()
  | Some d ->
    let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
    let bw = 460 and bh = 150 in
    let x = (w - bw) / 2 and y = (h - bh) / 2 in
    Gfx.fill g (x + 4) (y + 4) bw bh 0x0A0C0E;
    Gfx.fill g x y bw bh c_panel_hi;
    Gfx.rect g x y bw bh c_text;
    text ~bold:true g (x + 14) (y + 10)
      (if d.tdone then Printf.sprintf "Bar %d alone: its meter" (d.tdbar + 1)
       else Printf.sprintf "From bar %d: tempo and meter" (d.tdbar + 1));
    text ~c:c_dim g (x + 14) (y + 43) "Tempo (BPM)";
    d.tdbpm <- Gui.text_field ui 63 (x + 120) (y + 40) 90 d.tdbpm;
    text ~c:c_dim g (x + 230) (y + 43) "Meter";
    d.tdmeter <- Gui.text_field ui 64 (x + 290) (y + 40) 70 d.tdmeter;
    text ~c:c_dim g (x + 14) (y + 74) "Meter as beats/note: 4/4, 3/4, 7/8, 5/4... Tab: the next field";
    (* (Tab: the other field, its text chosen: typing replaces it) *)
    if List.mem "\t" ui.keys then
      (if ui.field = 63 then Gui.field_select_all ui 64 d.tdmeter else Gui.field_select_all ui 63 d.tdbpm);
    let by = y + bh - 36 in
    let ok = button ui (x + bw - 196) by 86 26 "Set" || List.mem "\r" ui.keys || List.mem "\n" ui.keys in
    if button ui (x + bw - 100) by 86 26 "Cancel" || List.mem "\027" ui.keys then (tempo_dialog := None; ui.field <- 0)
    else if ok then begin
      let bpm = float_of_string_opt (String.trim d.tdbpm) in
      let meter = match String.split_on_char '/' (String.trim d.tdmeter) with
        | [ a; b ] -> (match int_of_string_opt (String.trim a), int_of_string_opt (String.trim b) with
            | Some a, Some b when a >= 1 && a <= 32 && List.mem b [ 1; 2; 4; 8; 16; 32 ] -> Some (a, b)
            | _ -> None)
        | _ -> None in
      match bpm, meter with
      | Some bpm, Some m when bpm >= 20. && bpm <= 400. ->
        let p = project st in
        let b = d.tdbar in
        let p' =
          if d.tdone then begin
            (* (this bar in its meter; the next back to what was in force here) *)
            let before = seg_at_bar p b in
            let p = set_tchange p b bpm m in
            if List.exists (fun c -> c.tbar = b + 1) p.tmap then p else set_tchange p (b + 1) before.s_bpm before.s_meter
          end else set_tchange p b bpm m in
        st.hist <- apply st.hist p';
        tempo_dialog := None; ui.field <- 0;
        st.status <- (if d.tdone then Printf.sprintf "Bar %d alone in %d/%d" (b + 1) (fst m) (snd m)
                      else Printf.sprintf "From bar %d: %g BPM, %d/%d" (b + 1) bpm (fst m) (snd m))
      | _ -> st.status <- "The tempo: 20 to 400 BPM; the meter: beats/note, the note 1, 2, 4, 8, 16 or 32"
    end

(* a return's window, who sends it: a knob for each track (how much of it
   this return gets), before or after its fader. False: closed *)
let draw_sends_in (ui : Gui.ui) st bus x0 x1 =
  let p = project st in
  match find_track p bus with
  | None -> false
  | Some b ->
    let g = ui.Gui.g in
    let y, h = match !panel_box with Some bx -> bx | None -> (mixer_y ui + 6, !mixer_h_r - 12) in
    let w = x1 - x0 in
    Gfx.fill g x0 y w h c_panel_hi;
    Gfx.rect g x0 y w h c_line;
    text ~bold:true g (x0 + 10) (y + 8) (b.name ^ ": who sends here");
    let closed = button ui (x1 - 64) (y + 4) 56 20 "Close" in
    let srcs = List.filter (fun t -> not t.bus) p.tracks in
    if srcs = [] then text ~c:c_dim g (x0 + 10) (y + 44) "No tracks yet"
    else begin
      text ~c:c_dim g (x0 + 10) (y + 36) "How much of each track goes to this return (its fader: how much of the return you hear). Pre-fader: the track's fader leaves it alone";
      let cw = 110 in
      List.iteri (fun k t ->
          let per_row = max 1 ((w - 20) / cw) in
          let cx = x0 + 10 + (k mod per_row) * cw + cw / 2 and top = y + 60 + (k / per_row) * 150 in
          if top + 130 < y + h then begin
            let cur = List.find_opt (fun sd -> sd.to_bus = bus) t.sends in
            let lvl = match cur with Some sd -> sd.level | None -> 0. and pre = match cur with Some sd -> sd.pre | None -> false in
            let nm = if Gfx.label_width t.name > cw - 6 then String.sub t.name 0 (max 1 ((cw - 6) / Gfx.char_w)) else t.name in
            centred g cx top nm;
            let d = Float.max (-60.) (db_of lvl) in
            let q = { Fx.pname = "send"; lo = -60.; hi = 6.; def = 0.; unit_ = "dB"; log = false; stepped = false } in
            let d' = knob ui cx (top + 50) 26 ~from_low:true ~colour:c_solo q d in
            if d' <> d then
              st.hist <- { st.hist with now = set_send ~pre st.hist.now t.tid bus (if d' <= -59.5 then 0. else gain_of_db d') };
            centred g cx (top + 80) (if lvl <= 0. then "off" else Printf.sprintf "%+.1f dB" (db_of lvl));
            if button ~on:pre ui (cx - 42) (top + 104) 84 20 (if pre then "Pre-fader" else "Post-fader") then
              edit st (fun p -> set_send ~pre:(not pre) p t.tid bus lvl)
          end) srcs
    end;
    not closed

(* ---- effect chains in windows of their own (the owner's, 2026-12-29,
   mynos-dchy.50): a channel's FX opens its chain's window, its effects
   listed (a dot bypasses one, a click chooses it, a drag moves it), the
   chosen one's settings beside them, Add effect at the top (the picker,
   a window of its own too). What an effect's panel opens (an impulse
   response's picker, its presets' menu and box) in that window ---- *)
type chain_win = { cw : Gui.sub; mutable wsel : int option; mutable wtop : int;
                   mutable wsends : bool }      (* its sends shown, not an effect *)
let chain_wins : (int option, chain_win) Hashtbl.t = Hashtbl.create 4
let picker_win : Gui.sub option ref = ref None

let chain_owner st where = match where with
  | None -> Some ("Master", (project st).master_fx, (project st).master_fx_off)
  | Some tid -> Option.map (fun t -> (t.name, t.fx, t.fx_off)) (find_track (project st) tid)

let open_chain st where sel =
  match Hashtbl.find_opt chain_wins where with
  | Some w when Gui.window_open w.cw ->
    (match sel with Some _ -> w.wsel <- sel | None -> ());
    Gui.raise_sub w.cw
  | _ ->
    match chain_owner st where with
    | None -> ()
    | Some (name, fx, _) ->
      let sel = match sel, fx with Some _, _ -> sel | None, e :: _ -> Some e.eid | None, [] -> None in
      (* (kept above the main window: the owner's, mynos-dchy.83) *)
      (match Gui.open_window ~title:("Euterpe: " ^ name ^ ", effects") ~resizable:(640, 300) ?above:!main_ui 1040 460 with
       | cw -> Hashtbl.replace chain_wins where { cw; wsel = sel; wtop = 0; wsends = false }
       | exception e -> st.status <- "No window for the effects: " ^ Printexc.to_string e)

(* the effect a popup of the panels is for: in which chain's window it shows *)
let popup_where st =
  let eid = match st.ir_pick, st.ir_for, st.preset_menu, st.saving with
    | Some ip, _, _, _ -> Some ip.ieid
    | None, Some eid, _, _ -> Some eid
    | None, None, Some (eid, _), _ -> Some eid
    | None, None, None, Some { sj_eid = Some eid; _ } -> Some eid
    | _ -> None in
  match eid with
  | Some eid -> (match find_effect (project st) eid with
      | Some (where, _) when Hashtbl.mem chain_wins where -> Some where
      | _ -> None)
  | None -> None

(* the panels' popups, drawn in [ui]'s window *)
let fx_popups (ui : Gui.ui) st =
  (match Gui.file_picker ui 7, st.ir_for with
   | Some (Gui.Picked path), Some eid ->
     let cab = is_cabinet st eid in
     edit st (fun p -> set_kind p eid (if cab then Fx.Cabinet path else Fx.Convolution path)); st.ir_for <- None
   | Some _, _ -> st.ir_for <- None
   | None, _ -> ());
  draw_ir_picker ui st;
  draw_save_dialog ui st;
  (match Gui.menu ui 9, st.preset_menu with
   | Some 0, Some (eid, _) ->
     let name = match find_effect (project st) eid with Some (_, e) -> Fx.name e.kind ^ " preset" | None -> "Preset" in
     st.saving <- Some { sj_where = None; sj_eid = Some eid; sj_name = name }; ui.field <- 91;
     st.preset_menu <- None
   | Some i, Some (eid, paths) ->
     (match List.nth_opt paths (i - 2), find_effect (project st) eid with
      | Some path, Some (_, e) ->
        (match read_chain path with
         | Some (x :: _) when Fx.key x.Project.skind = Fx.key e.kind ->
           edit st (fun p -> map_effect p eid (fun ie -> { ie with values = Array.copy x.svalues }));
           (match x.sstate with Some s -> give_state eid s; Mix.restart_insert eid | None -> ());
           st.status <- "Preset: " ^ Filename.chop_suffix (Filename.basename path) ".chain"
         | _ -> st.status <- "That preset cannot be read: " ^ path)
      | _ -> ());
     st.preset_menu <- None
   | _ -> ())

let draw_chain_window st where w (ui : Gui.ui) =
  let g = ui.Gui.g and ww = Gui.width ui and wh = Gui.height ui in
  (* (the transport's keys here too, no text being typed) *)
  if ui.Gui.field < 0 then List.iter (fun k -> ignore (transport_key st k)) ui.Gui.keys;
  Gfx.fill g 0 0 ww wh c_bg;
  match chain_owner st where with
  | None -> ()
  | Some (name, chain, off) ->
    text ~bold:true g 12 10 (name ^ ": effects, in order");
    (* (a track's: what its clips give, mono or stereo) *)
    (match where with
     | Some tid -> (match find_track (project st) tid with
         | Some t when not t.bus ->
           let src = clips_stereo st t in
           text ~c:(if src then 0x7FC4E8 else c_dim) g (18 + Gfx.label_width ~bold:true (name ^ ": effects, in order")) 10
             (if src then "(its clips stereo)" else "(its clips mono: one channel until an effect makes it stereo)")
         | _ -> ())
     | None -> ());
    if button ui (ww - 150) 6 140 24 "Add effect..." then open_fx_menu ui st where;
    if button ~on:off ~on_colour:c_mute ui (ww - 262) 6 104 24 "Chain off" then edit st (fun p -> toggle_chain p where);
    (* (its list chooses in this window: the panel's choice is its own) *)
    let main_sel = st.sel_fx in
    (* (the sends shown: no effect marked chosen, a click on any shows it) *)
    st.sel_fx <- (match w.wsel with Some e when not w.wsends && List.exists (fun i -> i.eid = e) chain -> Some e | _ -> None);
    Gfx.fill g 8 38 224 (wh - 46) c_panel;
    (* (a long list: the wheel and its bar scroll it; under it, a track's
       sends to the FX returns) *)
    let is_bus = match where with Some tid -> (match find_track (project st) tid with Some t -> t.bus | None -> false) | None -> false in
    let sends_row = where <> None in
    let rows = max 1 ((wh - 56 - (if sends_row then 36 else 0)) / 26) in
    let top, _, lw = long_list ~keys:false ui ~x:12 ~y:42 ~w:216 ~rowh:26 ~rows ~n:(List.length chain) ~top:w.wtop ~sel:(-1) in
    w.wtop <- top;
    let before = st.sel_fx in
    draw_inserts ~in_window:true ~first:top ui st 12 42 lw rows where chain;
    if st.sel_fx <> before && st.sel_fx <> None then w.wsends <- false;
    if sends_row then begin
      let p = project st in
      let n = match where with
        | Some tid when is_bus -> List.length (List.filter (fun t -> List.exists (fun sd -> sd.to_bus = tid && sd.level > 0.) t.sends) p.tracks)
        | Some tid -> (match find_track p tid with Some t -> List.length (List.filter (fun sd -> sd.level > 0.) t.sends) | None -> 0)
        | None -> 0 in
      let label = if is_bus then (if n > 0 then Printf.sprintf "Who sends here (%d)" n else "Who sends here")
        else if n > 0 then Printf.sprintf "Sends (%d on)" n else "Sends" in
      if button ~on:w.wsends ui 12 (wh - 40) 216 28 label then
        (w.wsends <- not w.wsends; if w.wsends then st.sel_fx <- None)
    end;
    (match st.sel_fx, where with
     | _, Some tid when w.wsends && is_bus ->
       panel_box := Some (36, wh - 42);
       Fun.protect ~finally:(fun () -> panel_box := None) (fun () -> if not (draw_sends_in ui st tid 240 (ww - 6)) then w.wsends <- false)
     | _, Some tid when w.wsends ->
       let main_sends = st.sends_for in
       st.sends_for <- Some tid;
       panel_box := Some (36, wh - 42);
       Fun.protect ~finally:(fun () -> panel_box := None) (fun () -> draw_sends_panel ui st 240 (ww - 6));
       if st.sends_for = None then w.wsends <- false;     (* (its Close) *)
       st.sends_for <- main_sends
     | Some _, _ ->
       panel_box := Some (36, wh - 42);
       Fun.protect ~finally:(fun () -> panel_box := None) (fun () -> draw_fx_panel ui st 240 (ww - 6))
     | None, _ ->
       text ~c:c_dim g 252 52 (if chain = [] then "No effects yet: Add effect..., top right"
                               else "Click an effect on the left: its settings show here. Its dot bypasses it; drag it to move it.");
       if sends_row then text ~c:c_dim g 252 74
           (if is_bus then "Who sends here, below the list: how much of each track this return gets."
            else "Sends, below the list: how much of this track each FX return gets (Add effect..., Send to a new FX return makes one)."));
    if popup_where st = Some where then fx_popups ui st;
    w.wsel <- st.sel_fx;
    st.sel_fx <- main_sel

(* each frame: an effect chosen elsewhere (added, a key) shown in its
   chain's window; the windows drawn, closed with their channel or their
   close box; the picker's window while it is open *)
let chain_windows st =
  (match st.sel_fx with
   | Some eid ->
     (match find_effect (project st) eid with Some (where, _) -> open_chain st where (Some eid) | None -> ());
     st.sel_fx <- None
   | None -> ());
  Atomic.set Mix.tap_eid (-1);
  let gone = Hashtbl.fold (fun where w acc ->
      if not (Gui.window_open w.cw) || chain_owner st where = None
         || not (Gui.window_frame w.cw (draw_chain_window st where w)) then where :: acc else acc) chain_wins [] in
  List.iter (fun where ->
      (match Hashtbl.find_opt chain_wins where with Some w -> Gui.close_window w.cw | None -> ());
      Hashtbl.remove chain_wins where) gone;
  match st.picker with
  | Some _ ->
    let s = match !picker_win with
      | Some s when Gui.window_open s -> s
      | _ -> let s = Gui.open_window ~title:"Euterpe: add an effect" ~resizable:(600, 420) ?above:!main_ui 900 660 in picker_win := Some s; s in
    if not (Gui.window_frame s (fun ui -> Gfx.fill ui.Gui.g 0 0 (Gui.width ui) (Gui.height ui) c_bg; draw_picker ui st)) then
      st.picker <- None
  | None -> (match !picker_win with Some s -> Gui.close_window s; picker_win := None | None -> ())

let fit ui st =
  st.zoom <- float (max 1 (length (project st))) /. float (max 100 (Gui.width ui - header_w - 20)); st.first <- 0

(* euterpe --plugins: the plugin scan without a window, what it found and
   what failed, one a line (the folders it looked in first) *)
let list_plugins () =
  List.iter (fun d -> Printf.printf "looking in %s%s\n" d (if Sys.file_exists d then "" else " (none)")) (Clap.plugin_dirs ());
  let t0 = Unix.gettimeofday () in
  Clap.scan ();
  List.iter (fun (e : Clap.entry) -> Printf.printf "found  %s  (%s, %s, %d > %d)  %s\n" e.name e.format e.category e.ins e.outs e.key)
    (Clap.plugins ());
  List.iter (fun f -> Printf.printf "failed %s\n" f) (Clap.take_failures ());
  Printf.printf "%d plugins in %.1f s\n" (List.length (Clap.plugins ())) (Unix.gettimeofday () -. t0);
  exit 0

let () =
  let args = List.tl (Array.to_list Sys.argv) in
  if args = [ "--plugins" ] then list_plugins ();
  let p, sources = if args = [ "--demo" ] then demo () else (empty 48000, Hashtbl.create 8) in
  let st = { hist = start p; sources; zoom = 1.; first = 0; sel = None; sel_tracks = []; selecting = None;
             playhead = 0; playing = None; play_from = 0; status = (if args = [ "--demo" ] then "demo: no sound" else "");
             meter = Meter.create p.rate; meter_lock = Mutex.create (); player = Play.make ();
             clipboard = None; lock = Mutex.create (); imported = []; importing = []; job = None;
             strip_levels = Hashtbl.create 16;
             splash = Option.map (fun i -> (i, Unix.gettimeofday () +. 3.5)) (load_splash ());
             drag = None; presses = 0; sel_clips = []; snap = true; snap_line = None; ripple = true; ripple_all = false; grid = false; snap_grid = true; snap_clips = true; snap_marks = true; snap_playhead = true; armed = []; monitor = true; click = false; count_in = false; punch = false; recording = None; takes_done = []; tempo_text = ""; meter_text = ""; ruler_drag = None; ruler_presses = 0; renaming = None; region_menu = None;
             sel_fx = None; fx_menu_for = None; sends_for = None; path = None; saved = p; save_as = None;
             autosaved = p; autosave_at = Unix.gettimeofday () +. 120.; reopening = []; reopen_left = 0;
             auto_shown = []; auto_menu = None; eq_drag = None; eq_band = 0; eq_presses = 0;
             rta_on = true; mask_on = false; rta_pre = [||]; rta_post = [||]; rta_seen = 0;
             rta_at = 0.; rta_map = [||]; gr = Hashtbl.create 8; gin = Hashtbl.create 8; gx = Hashtbl.create 8;
             fx_plugins = []; picker = None; saving = None; stretching = None; riding = None; instr_pick = None; font_for = None; roll = None; steps = None; preset_menu = None; fx_page = 0; ir_for = None; ir_pick = None; win_quiet = 0.; press_proj = p; press_seen = 0; was_down = false;
             ex = { fmt = 0; fdepth = 0; opusq = 2; vorbq = 2; depth = 0; mp3q = 0; rate_i = 0; what = 0; fname = ""; dir = Source.home; numbered = true; loud = 0;
                    chosen = []; shown = false } } in
  st.zoom <- float (max 48000 (length p)) /. 1050.;
  List.iter (fun a -> if a = "--demo" then () else if Filename.check_suffix a ".eut" then open_project st a else open_file st a) args;
  let fitted = ref (args = [] || args = [ "--demo" ]) in
  (* CLAP plugins: each run in claphost; those installed found in a thread *)
  Random.self_init ();
  Pool.small_heap ();                       (* (mynos-dchy.32: the domains' caches) *)
  Fx.plugin_open := Clap.open_handle;
  Mix.clip_source := (fun c -> if plain c then c.source
                       else Mutex.protect st.lock (fun () -> match Hashtbl.find_opt made (made_key c) with Some (Made id) -> id | _ -> -1));
  load_options st;
  open_chain_r := (fun where sel -> open_chain st where sel);
  open_sends_r := (fun tid ->
      open_chain st (Some tid) None;
      match Hashtbl.find_opt chain_wins (Some tid) with Some w -> w.wsends <- true; w.wsel <- None | None -> ());
  devices_load st;
  Fx.ir_file := read_ir;
  Fx.ir_failed := (fun f -> Clap.failed (Filename.basename f ^ ": not a response Euterpe can read (WAV); a space made instead"));
  ignore (Thread.create (fun () -> try Clap.scan () with e -> Clap.failed (Printexc.to_string e)) ());
  (* its window: 1360 x 840, or the screen's room where that is less (QEMU's
     1024 x 768, a netbook's 1024 x 600: displayd refuses a window wider than
     the screen's and 1280, mynos-bowg): the width less its edges, the
     height less the top bar, the title and the edges; its least size so
     too *)
  let win_w, win_h =
    match Display.screen_size (Display.connect ()) with
    | sw, sh when sw > 0 && sh > 0 -> (max 320 (min 1360 (sw - 2)), max 240 (min 840 (sh - 24 - 22 - 2)))
    | _ -> (1360, 840)
    | exception _ -> (1360, 840) in            (* (no graphical session: Gui.run says so) *)
  (* (a short window begins with the mixer compact, unless the user set it) *)
  if not !mixer_size_set && win_h < 700 then mixer_size := mixer_compact_h;
  (* ~back: only the bands that changed go to displayd, not the whole
     window each tick (displayd took ~19% of a Pi 5 core for it, playing or
     not: mynos-dchy.38); ~settle: with nothing new to show, the ticks
     spaced out to a quarter of a second (an event or a change brings the
     0.05 back at once) *)
  Gui.run ~scale:false ~title:"Euterpe" ~tick:0.05 ~settle:0.25 ~back:true ~resizable:(min 960 win_w, min 640 win_h) ~unsaved:(fun () -> project st != st.saved && (project st).tracks <> [])
    win_w win_h st (fun ui st ->
      gesture_begin ui st;                    (* (before anything the press moves) *)
      (* (the mixer's edge dragged: its press is no widget's, the strips
         grown under it) *)
      if !mixer_drag <> None then ui.press <- (-10000, -10000);
      (* the mixer's height this frame: the user's, a panel's at least, a
         row of tracks left above it; compact under its least *)
      (let room = Gui.height ui - status_h - transport_h - tracks_y () - scroll_h - 60 in
       let panel = st.sel_fx <> None || st.sends_for <> None in
       let want = if !mixer_shown then !mixer_size else 0 in
       let h = max 0 (min (if panel then max want mixer_panel_h else want) room) in
       mixer_h_r := (if not panel && h > 0 && h < mixer_full_min then min h mixer_compact_h else h));
      (* a box of ours open (the picker, export, save as): the mouse is its
         alone; what is drawn under it does not see it *)
      let boxed = st.ir_pick <> None || st.ex.shown || st.save_as <> None || !tempo_dialog <> None
                  || st.saving <> None || st.stretching <> None || st.riding <> None || st.instr_pick <> None || st.roll <> None || st.steps <> None
                  || Gui.modal_open () (* Gui's file pickers and menus: the tracks under them do not see a press *) in
      let mouse = (ui.mx, ui.my, ui.press, ui.clicked, ui.wheel) in
      if boxed then begin
        ui.mx <- -10000; ui.my <- -10000; ui.press <- (-1, -1); ui.clicked <- false; ui.wheel <- 0
      end;
      List.iter (fun f -> st.status <- f) (Clap.take_failures ());
      (let p = project st in let p' = fit_plugins p in if p' != p then (st.hist <- { st.hist with now = p' }; frame_proj := p'));
      (* the plugins' windows: what was turned there, into the project (an
         undo step for the first change after a quiet second) *)
      if Hashtbl.length Clap.windows > 0 then begin
        let values eid = match find_effect (project st) eid with Some (_, e) -> Some e.values | None -> None in
        let changes, closed = Clap.windows_sync values in
        if changes <> [] then begin
          if Unix.gettimeofday () -. st.win_quiet > 1. then st.hist <- apply st.hist { (project st) with next = (project st).next };
          st.win_quiet <- Unix.gettimeofday ();
          st.hist <- { st.hist with now = List.fold_left (fun p (eid, i, v) -> set_param p eid i v) st.hist.now changes }
        end;
        if closed <> [] then st.status <- "A plugin's window closed"
      end;
      Gfx.fill ui.g 0 0 (Gui.width ui) (Gui.height ui) c_bg;
      (match st.splash with
       | Some (_, until) when Unix.gettimeofday () > until || ui.clicked || ui.keys <> [] -> st.splash <- None
       | _ -> ());
      match st.splash with
      | Some (img, _) ->
        (* only the splash, centred, while it is shown (the files open
           behind it) *)
        take_imports st;
        let w = Gui.width ui and h = Gui.height ui in
        let x0 = (w - img.Gfx.image_width) / 2 and y0 = (h - img.Gfx.image_height) / 2 in
        Picture.draw ui.g x0 y0 img;
        (* (its version, under the picture: the owner's, mynos-dchy.82) *)
        (* (in the picture's column of words, under "mixing · mastering ·
           regions": splash.jpg's own place for it) *)
        let v = match Lazy.force version with Some v -> "version " ^ v | None -> "a development build" in
        text ~c:c_dim ui.g (x0 + img.Gfx.image_width * 469 / 840) (y0 + img.Gfx.image_height * 76 / 100) v;
        st
      | None ->
      take_imports st;
      take_takes st;
      List.iter (fun (what, f) -> edit st f; st.status <- what)
        (Mutex.protect pending_lock (fun () -> let l = !pending_edits in pending_edits := []; l));
      (match font_jobs st with
       | Some f -> st.status <- "Loading the SoundFont " ^ Filename.basename f ^ "..."; font_shown := true
       | None -> if !font_shown then (st.status <- "SoundFont ready"; font_shown := false));
      (match stretch_jobs st with
       | Some f -> st.status <- Printf.sprintf "Stretching and transposing: %.0f%%" (100. *. f); stretching_shown := true
       | None -> if !stretching_shown then (st.status <- "Stretched and transposed: ready"; stretching_shown := false));
      (match st.recording with
       | Some rc ->
         st.playhead <- max rc.rec_at rc.pos;
         if rc.failed <> "" then record_stop st
         else (match rc.punch with
             | Some (_, b) when rc.pos >= b -> record_stop st; st.status <- st.status ^ " (punched out)"
             | _ -> ())
       | None -> ());
      if not !fitted && Mutex.protect st.lock (fun () -> st.importing = []) && (project st).tracks <> [] then (fit ui st; fitted := true);
      if Play.playing st.player then st.playhead <- Play.position st.player
      else if st.player.Play.failed <> "" then (st.status <- st.player.Play.failed; st.player.Play.failed <- "");
      (* (played to the end by itself: the playhead at the end exactly) *)
      (match st.player.Play.ended with
       | Some e when not (Play.playing st.player) -> st.playhead <- e; st.player.Play.ended <- None
       | _ -> ());
      (* the view following the playhead while playing or recording: a page
         on when it reaches the right edge, back to it if it is out of view
         (Options; not while a drag goes on) *)
      if !follow && (Play.playing st.player || st.recording <> None) && ui.buttons land 1 = 0 then begin
        let seen = max 1 (int_of_float (float (Gui.width ui - header_w) *. st.zoom)) in
        if st.playhead >= st.first + seen - seen / 50 || st.playhead < st.first then
          st.first <- max 0 (st.playhead - seen / 50)
      end
      (* stopped, the playhead moved out of view (rewound, a marker, the
         end): the view brought to it (mynos-dchy.49) *)
      else if st.playhead <> !last_playhead && ui.buttons land 1 = 0 && st.drag = None then begin
        let seen = max 1 (int_of_float (float (Gui.width ui - header_w) *. st.zoom)) in
        if st.playhead >= st.first + seen || st.playhead < st.first then
          st.first <- max 0 (st.playhead - seen / 10)
      end;
      last_playhead := st.playhead;
      (match st.job with
       | Some (_, _, f) when !f -> st.job <- None
       | _ -> ());
      if ui.wheel <> 0 && ui.my < transport_y ui && not (ui.mx < header_w && ui.my >= tracks_y ()) then begin
        let shift, ctrl = Gui.modifiers ui in
        if ctrl then zoom_by st (if ui.wheel < 0 then 0.8 else 1.25) (frame_at st (max header_w ui.mx))
        else if shift then amp_by (if ui.wheel < 0 then 1.25 else 0.8)
        else st.first <- max 0 (st.first + int_of_float (float (ui.wheel * 60) *. st.zoom))
      end;
      if not (Gui.menu_bar_open 1) && not (Gui.menu_open 3) && not (Gui.menu_open 4) && not (Gui.menu_open 8) && not (Gui.menu_open 9) && not (Gui.menu_open 12) && not (Gui.menu_open 13) && not (Gui.menu_open 14) && not (Gui.menu_open 15) && not (Gui.menu_open 16) && !track_renaming = None && !tempo_dialog = None && st.saving = None && st.stretching = None && st.riding = None && st.instr_pick = None && st.roll = None && st.steps = None && st.renaming = None && st.save_as = None && not st.ex.shown && st.picker = None && st.ir_pick = None
         && ui.field <> 61 && ui.field <> 62 then
        List.iter (function
            | k when transport_key st k -> ()
            | "\026" -> st.hist <- undo st.hist
            | "\025" -> st.hist <- redo st.hist
            | "\024" -> cut st ~copy_only:false
            | "\003" -> cut st ~copy_only:true
            | "\022" -> paste_at st
            | "\027[3~" | "\127" | "\b" -> if st.sel = None && st.sel_clips <> [] then remove_chosen st else delete_sel st
            | "\027[D" -> nudge st (-1)
            | "\027[C" -> nudge st 1
            | "g" -> st.snap <- not st.snap; st.status <- (if st.snap then "Snapping on" else "Snapping off")
            | "G" -> st.grid <- not st.grid; st.status <- (if st.grid then "The grid: bars and beats" else "The grid off")
            | "n" | "N" -> normalize_clip st
            | "r" -> render_selection st
            | "R" -> if st.recording <> None then record_stop st else record_start st
            | "b" -> (match st.sel_fx with
                | Some eid -> edit st (fun p -> toggle_bypass p eid);
                  st.status <- (match find_effect (project st) eid with Some (_, e) -> Fx.name e.kind ^ (if e.bypass then ": bypassed" else ": on") | None -> "")
                | None -> st.status <- "Show an effect first (a click on it in a strip)")
            | "B" ->
              let where = match st.sel_fx with
                | Some eid -> (match find_effect (project st) eid with Some (w, _) -> Some w | None -> None)
                | None -> (match st.sends_for with Some tid -> Some (Some tid) | None -> None) in
              (match where with
               | Some w -> edit st (fun p -> toggle_chain p w); st.status <- (if chain_off (project st) w then "B: the chain bypassed" else "A: the chain on")
               | None -> st.status <- "Show a channel's page first (a click on its name)")
            | "\019" -> save st
            | "l" | "L" -> measure_loudness st
            | "x" | "X" -> toggle_mixer st
            | "m" | "M" -> add_marker_here st
            | "\027[5~" -> jump st (-1)
            | "\027[6~" -> jump st 1
            | "." | ">" -> clip_gain st 1.
            | "," | "<" -> clip_gain st (-1.)
            | "s" | "S" -> split_here st
            | "t" | "T" -> open_stretch st
            | "f" | "F" -> find_songs st
            | "+" | "=" -> zoom_by st 0.5 st.playhead
            | "-" | "_" -> zoom_by st 2. st.playhead
            | "0" -> zoom_to st (Gui.width ui) 0 (max 1 (length (project st)))
            | "z" | "Z" -> (match st.sel with Some (a, b) -> zoom_to st (Gui.width ui) a b | None -> ())
            | "\027[A" -> amp_by 2.
            | "\027[B" -> amp_by 0.5
            | "\027" -> st.sel <- None; st.sel_tracks <- []
            | "]" -> height_by 16
            | "[" -> height_by (-16)
            | _ -> ()) ui.keys;
      draw_ruler ui st;
      draw_tracks ui st;
      draw_transport ui st;
      draw_mixer ui st;
      draw_status ui st;
      (* opening, rendering: their progress over the status line *)
      let busy = Mutex.protect st.lock (fun () -> st.importing) in
      (* (the waveforms being made: done ones taken; two channels found the
         same, the source mono from now) *)
      let made, left = List.partition (fun (_, s) -> Peaks.whole s.Source.peaks) !waves_pending in
      waves_pending := left;
      (* (the last done: said so, not its last count left on the line) *)
      if made <> [] && left = [] then
        st.status <- Printf.sprintf "Waveforms done (%d): kept beside the recordings" (List.length made + !waves_done);
      waves_done := (if left = [] then 0 else !waves_done + List.length made);
      List.iter (fun (id, s) -> if s.Source.same then
                    Mutex.protect st.lock (fun () -> Hashtbl.replace st.sources id (of_source s))) made;
      (match busy, st.job with
       | (path, f) :: _, _ -> st.status <- Printf.sprintf "Opening %s: %d%%" (Filename.basename path) (int_of_float (!f *. 100.))
       | [], Some (what, f, _) -> st.status <- Printf.sprintf "%s: %d%%" what (int_of_float (!f *. 100.))
       | [], None when left <> [] ->
         (* (how far: the frames in of all of them) *)
         let tot = List.fold_left (fun a (_, s) -> a + s.Source.peaks.Peaks.frames) 0 left
         and got = List.fold_left (fun a (_, s) -> a + Atomic.get s.Source.peaks.Peaks.built) 0 left in
         st.status <- Printf.sprintf "Computing waveforms: %d left (%d%%); the tracks play meanwhile" (List.length left)
             (if tot = 0 then 0 else int_of_float (100. *. float got /. float tot))
       | _ -> ());
      take_reopened st;
      autosave st;
      if boxed then begin
        let mx, my, press, clicked, wheel = mouse in
        ui.mx <- mx; ui.my <- my; ui.press <- press; ui.clicked <- clicked; ui.wheel <- wheel
      end;
      (match Gui.file_picker ui 2 with
       | Some (Gui.Picked _) -> List.iter (open_file ~at:st.playhead st) (Gui.picked_files ())
       | _ -> ());
      (match Gui.file_picker ui 10, st.font_for with
       | Some (Gui.Picked path), Some tid ->
         if default_font () = None || tid < 0 then keep_default_font path;
         if tid = -1 then add_midi st
         else if tid = -2 then add_drums st
         else edit st (fun p -> match find_track p tid with
             | Some t -> set_instrument p tid { font = path; bank = 0; program = (match t.instr with Some i -> i.program | None -> 0) }
             | None -> p);
         st.font_for <- None
       | Some _, _ -> st.font_for <- None
       | None, _ -> ());
      (match Gui.file_picker ui 5 with
       | Some (Gui.Picked path) -> open_project st path
       | _ -> ());
      draw_save_as ui st;
      draw_export_box ui st;
      draw_tempo_dialog ui st;
      if popup_where st = None then fx_popups ui st;
      main_ui := Some ui;
      chain_windows st;
      draw_stretch_dialog ui st;
      draw_ride_dialog ui st;
      draw_instr_pick ui st;
      draw_roll ui st;
      draw_steps ui st;
      gesture_undo ui st;
      (match Gui.menu ui 6, st.auto_menu with
       | Some i, Some (tid, ts) ->
         (match List.nth_opt ts i with
          | Some t -> st.auto_shown <- (tid, t) :: List.remove_assoc tid st.auto_shown
          | None -> ());
         st.auto_menu <- None
       | _ -> ());
      (match Gui.menu ui 12 with Some i -> devices_chosen st true i | None -> ());
      (match Gui.menu ui 16, !tempo_menu_bar with
       | Some 0, Some b -> open_tempo_dialog ui st b false
       | Some 1, Some b -> open_tempo_dialog ui st b true
       | Some 2, Some b when List.exists (fun c -> c.tbar = b) (project st).tmap ->
         edit st (fun p -> remove_tchange p b); st.status <- Printf.sprintf "The change at bar %d taken away" (b + 1)
       | _ -> ());
      (match Gui.menu ui 14, !clip_menu_at with
       | Some i, Some (tid, f) ->
         (match i with
          | 0 -> normalize_clip st
          | 1 -> normalize_clip_lufs st
          | 2 -> clip_gain st 1.
          | 3 -> clip_gain st (-1.)
          | 4 -> open_stretch st
          | 6 -> edit st (fun p -> split p tid f)
          | 7 ->
            (* (the selection's range its own clips: cut at both its edges,
               on its tracks, or this one) *)
            (match st.sel with
             | Some (a, b) ->
               let tids = if st.sel_tracks <> [] then st.sel_tracks else [ tid ] in
               edit st (fun p -> List.fold_left (fun p t -> split (split p t a) t b) p tids);
               st.status <- Printf.sprintf "Split at %s and %s" (short_time (project st).rate a) (short_time (project st).rate b)
             | None -> st.status <- "No selection: drag across a track (or the time bar), then split there")
          | 8 ->
            let p, n = join_clips (project st) st.sel_clips in
            if n = 0 then st.status <- "Nothing to join: choose clips side by side, cut from one recording (Shift+click, or Ctrl+drag)"
            else begin
              st.hist <- apply st.hist p;
              st.sel_clips <- List.filter (fun cid -> find_clip p cid <> None) st.sel_clips;
              st.status <- Printf.sprintf "%d split%s removed" n (if n = 1 then "" else "s")
            end
          | 10 -> remove_chosen st
          | _ -> ());
         clip_menu_at := None
       | _ -> ());
      (match Gui.menu ui 15, !track_menu with
       | Some i, Some tid ->
         (match i with
          | 0 -> (match find_track (project st) tid with Some t -> track_renaming := Some (tid, t.name); Gui.field_select_all ui 52 t.name | None -> ())
          | 1 -> let p, t = duplicate_track (project st) tid in
            st.hist <- apply st.hist p;
            (match t with Some t -> st.sel_tracks <- [ t ]; st.status <- "Track duplicated" | None -> ())
          | 2 -> split_stereo st tid
          | 3 -> join_stereo st
          | 5 -> let gone = if List.mem tid st.sel_tracks then st.sel_tracks else [ tid ] in
            edit st (fun p -> List.fold_left remove_track p gone);
            st.sel_tracks <- []; st.armed <- List.filter (fun t -> not (List.mem t gone)) st.armed;
            st.status <- Printf.sprintf "%d track%s removed (Ctrl+Z brings back)" (List.length gone) (if List.length gone = 1 then "" else "s")
          | _ -> ());
         track_menu := None
       | _ -> ());
      (match Gui.menu ui 13 with Some i -> devices_chosen st false i | None -> ());
      (match Gui.menu ui 17, !input_menu_for with
       | Some i, Some (tid, ch) ->
         if ch >= 2 then begin
           edit st (fun p -> set_input p tid (i + 1));
           st.status <- Printf.sprintf "%s records from %s" (match find_track (project st) tid with Some t -> t.name | None -> "The track") (input_name (i + 1))
         end;
         input_menu_for := None
       | _ -> ());
      (* an insert's presets: save one, or one loaded (its settings; a
         plugin's state, the plugin started again to take it) *)
      (match Gui.menu ui 3, st.region_menu with
       | Some i, Some rid ->
         (match List.find_opt (fun r -> r.rid = rid) (project st).regions with
          | None -> ()
          | Some r ->
            (match i with
             | 0 -> st.renaming <- Some (r.rid, r.rname); ui.field <- 50
             | 1 -> stop_play st; st.sel <- Some (r.rstart, r.rend); st.playhead <- r.rstart; toggle_play st
             | 2 ->
               (* (the export box, this region alone chosen: where and how
                  said, not a file written silently, mynos-dchy.60) *)
               open_export st; st.ex.chosen <- [ r.rid ]
             | 4 -> edit st (fun p -> remove_region p r.rid)
             | _ -> ()));
         st.region_menu <- None
       | _ -> ());
      (match Gui.menu_bar ui 1 (menus st) with
       | Some (0, 0) -> Gui.open_file_picker ~multi:true ~title:"Open audio (Ctrl or Shift: several, a track each, at the playhead)" ~dir:Source.home ~filter:(fun n -> let l = String.lowercase_ascii n in Filename.check_suffix l ".wav" || Filename.check_suffix l ".flac" || Filename.check_suffix l ".mid" || Filename.check_suffix l ".midi" || Source.is_compressed n) 2
       | Some (0, 1) -> render_selection st
       | Some (0, 2) -> open_export st
       | Some (0, 3) -> stop_play st; raise Gui.Quit
       | Some (0, 5) -> render_selection ~mp3:true st
       | Some (0, 6) -> open_export ~mp3:true st
       | Some (0, 8) ->
         stop_play st;
         let p = empty 48000 in
         Mutex.protect st.lock (fun () -> Hashtbl.reset st.sources);
         Clap.reset_states [];
         frame_proj := p;
         st.hist <- start p; st.saved <- p; st.autosaved <- p; st.path <- None;
         st.sel <- None; st.sel_clips <- []; st.sel_fx <- None; st.sends_for <- None; st.playhead <- 0
       | Some (0, 9) -> Gui.open_file_picker ~title:"Open a project" ~dir:Source.home ~filter:(fun n -> Filename.check_suffix n ".eut") 5
       | Some (0, 10) -> save st
       | Some (0, 13) -> export_midi st
       | Some (0, 11) ->
         st.save_as <- Some (match st.path with Some p -> p | None ->
             Source.home ^ Printf.sprintf "/%s.eut" (match (project st).tracks with t :: _ -> safe_name t.name | [] -> "project"))
       | Some (1, 0) -> st.hist <- undo st.hist
       | Some (1, 1) -> st.hist <- redo st.hist
       | Some (1, 2) -> cut st ~copy_only:false
       | Some (1, 3) -> cut st ~copy_only:true
       | Some (1, 4) -> paste_at st
       | Some (1, 5) -> delete_sel st
       | Some (1, 6) -> split_here st
       | Some (1, 7) -> normalize_clip st
       | Some (1, 8) -> clip_gain st 1.
       | Some (1, 9) -> clip_gain st (-1.)
       | Some (1, 10) -> remove_chosen st
       | Some (1, 12) -> normalize_clip_lufs st
       | Some (1, 13) -> measure_loudness st
       | Some (1, 15) -> open_stretch st
       | Some (2, 0) -> find_songs st
       | Some (2, 1) ->
         (match st.sel with
          | Some (a, b) -> edit st (fun p -> fst (add_region p ~name:(Printf.sprintf "Region %d" (List.length p.regions + 1)) a b))
          | None -> st.status <- "Select a range first")
       | Some (2, 2) -> edit st (fun p -> { p with regions = [] })
       | Some (2, 4) -> add_marker_here st
       | Some (2, 5) -> edit st (fun p -> { p with markers = [] })
       | Some (2, 6) -> jump st (-1)
       | Some (2, 7) -> jump st 1
       | Some (3, 0) -> open_fx_menu ~return:true ui st None
       | Some (3, 1) -> let p, b = add_bus (project st) in st.hist <- apply st.hist p; st.status <- "A bus: send to it from a strip (click its name)"; ignore b
       | Some (3, 7) -> align_tracks st
       | Some (3, 8) -> gain_stage st
       | Some (3, 9) -> open_ride st
       | Some (3, 11) -> measure_latency st
       | Some (3, 4) -> add_midi st
       | Some (3, 5) -> add_drums st
       | Some (3, 3) -> add_audio_track st
       | Some (3, 2) ->
         (match st.sel_tracks with
          | tid :: _ -> edit st (fun p -> remove_track p tid); st.sel_tracks <- []; st.sel <- None
          | [] -> st.status <- "Select a range on the track first")
       | Some (4, 0) -> zoom_by st 0.5 st.playhead
       | Some (4, 1) -> zoom_by st 2. st.playhead
       | Some (4, 2) -> fit ui st
       | Some (4, 3) -> (match st.sel with Some (a, b) -> zoom_to st (Gui.width ui) a b | None -> st.status <- "Select a range first")
       | Some (4, 4) -> amp_by 2.
       | Some (4, 5) -> amp_by 0.5
       | Some (4, 6) -> height_by 16
       | Some (4, 7) -> height_by (-16)
       | Some (4, 9) -> toggle_mixer st
       | Some (5, i) ->
         (match i with
          | 0 -> st.snap <- not st.snap
          | 2 -> st.snap_grid <- not st.snap_grid; if st.snap_grid && not st.grid then st.status <- "Snapping to the grid when it is shown (Shift+G)"
          | 3 -> st.snap_clips <- not st.snap_clips
          | 4 -> st.snap_marks <- not st.snap_marks
          | 5 -> st.snap_playhead <- not st.snap_playhead
          | 7 -> st.grid <- not st.grid
          | 8 -> st.grid <- true; ui.field <- 61; st.status <- "The tempo (BPM) and the meter, beside Grid; Enter sets them"
          | 10 -> st.ripple <- not st.ripple
          | 11 -> st.ripple_all <- not st.ripple_all; if st.ripple_all then st.ripple <- true
          | 13 -> st.monitor <- not st.monitor
          | 14 -> st.click <- not st.click
          | 15 -> st.count_in <- not st.count_in
          | 16 -> st.punch <- not st.punch
          | 18 -> Mix.clickless := not !Mix.clickless
          | 20 -> follow := not !follow
          | 22 -> open_devices ui st true
          | 23 -> open_devices ui st false
          | _ -> ())
       | Some (_, _) | None -> ());
      (* the options kept when changed (the menu, the buttons, the keys) *)
      let sign = options_menu st |> String.concat "|" in
      if sign <> !options_sign then (if !options_sign <> "" then save_options st; options_sign := sign);
      st)
