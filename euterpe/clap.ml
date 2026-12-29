(* Euterpe's CLAP plugins (doc/decisions/daw.md, Plugins): each in a
   process of its own, claphost (ports/clap), spoken to on one channel
   kept open; its messages are claphost.c's. A plugin that fails (its
   process crashed, a reply late) is passed through from then on, and
   said in [failures]. *)

exception Failed of string

(* the hosts: claphost for a .clap, lv2host for an LV2 bundle (a folder
   NAME.lv2; doc/decisions/daw.md, LV2 plugins), vst3host for a VST3 bundle
   (a folder NAME.vst3, mynos-lggz); in Euterpe's own native package
   (beside it), or in /home/user/.euterpe/bin for tests. All speak the
   same messages *)
let is_lv2 file = Filename.check_suffix file ".lv2"
let is_vst3 file = Filename.check_suffix file ".vst3"
let host_name file = if is_lv2 file then "lv2host" else if is_vst3 file then "vst3host" else "claphost"
let format_of file = if is_lv2 file then "LV2" else if is_vst3 file then "VST3" else "CLAP"
let host_for file =
  let name = host_name file in
  (* (its own native package's; on a 32-bit MyNOS, where Euterpe is
     compiled on install, the euterpe-hosts package's: mynos-dchy.34) *)
  List.find_opt Sys.file_exists [ "/usr/local/pkg/euterpe/bin/" ^ name; "/usr/local/pkg/euterpe-hosts/bin/" ^ name;
                                  (Source.home ^ "/.euterpe/bin/") ^ name ]

(* where plugins are: the user's, the packages' (clap/, lv2/ and vst3/) *)
let plugin_dirs () =
  let pkg = "/usr/local/pkg" in
  let pkgs = try Array.to_list (Sys.readdir pkg) |> List.sort compare
                 |> List.concat_map (fun d -> List.map (Filename.concat (Filename.concat pkg d)) [ "clap"; "lv2"; "vst3" ])
    with Sys_error _ -> [] in
  (* (the user's: Euterpe's own folder, ~/.euterpe; then the packages';
     then pkgsrc's, in its shared prefix, as on other Unix systems:
     /usr/local/lib/clap, lv2, vst3, mynos-dchy.40) *)
  (Source.home ^ "/.euterpe/clap") :: (Source.home ^ "/.euterpe/lv2") :: (Source.home ^ "/.euterpe/vst3") :: pkgs
  @ [ "/usr/local/lib/clap"; "/usr/local/lib/lv2"; "/usr/local/lib/vst3" ]

let failures = ref []
let failures_lock = Mutex.create ()
let failed what = Mutex.protect failures_lock (fun () -> failures := what :: !failures)
let take_failures () = Mutex.protect failures_lock (fun () -> let l = List.rev !failures in failures := []; l)

(* ---- the messages ---- *)
let u32 b v = Buffer.add_int32_le b (Int32.of_int v)
let f64 b v = Buffer.add_int64_le b (Int64.bits_of_float v)
let str b s = Buffer.add_uint16_le b (min 65535 (String.length s)); Buffer.add_string b s

let get_u32 s o = Wide.u32 (Int32.to_int (String.get_int32_le s o))
let get_f64 s o = Int64.float_of_bits (String.get_int64_le s o)
let get_f32 s o = Int32.float_of_bits (String.get_int32_le s o)
let get_str s o = let n = String.get_uint16_le s o in (String.sub s (o + 2) n, o + 2 + n)

type conn = { pid : int; ch : int; mutable gone : bool }

let counter = Atomic.make 0

(* ---- an X server for plugins' windows: the one of DISPLAY, else Xmynos :1
   (the xserver package), started if not there ---- *)
let xmynos = "/usr/local/pkg/xserver/bin/Xmynos"
let display () =
  match Sys.getenv_opt "DISPLAY" with
  | Some d when d <> "" -> Ok d
  | _ ->
    if Sys.file_exists "/tmp/.X11-unix/X1" then Ok ":1"
    else if not (Sys.file_exists xmynos) then Error "no X server for its window: pkg install xserver (and xlibs)"
    else begin
      (try ignore (Mynos.spawn xmynos [| "Xmynos"; ":1" |]) with _ -> ());
      let t0 = Unix.gettimeofday () in
      while not (Sys.file_exists "/tmp/.X11-unix/X1") && Unix.gettimeofday () -. t0 < 10. do Thread.delay 0.1 done;
      if Sys.file_exists "/tmp/.X11-unix/X1" then Ok ":1" else Error "Xmynos did not start"
    end

(* claphost started on FILE, and our channel to it (with [display]: its
   DISPLAY, for a window) *)
let start ?display file =
  match host_for file with
  | None -> raise (Failed (host_name file ^ (if Sys.word_size = 32 then " is not here: pkg install euterpe-hosts"
                                              else " is not here (Euterpe's native package carries it)")))
  | Some h ->
    let name = Printf.sprintf "euterpe-clap-%d-%d" (Random.bits ()) (Atomic.fetch_and_add counter 1 + 1) in
    let env = match display with
      | Some d -> Some (Array.append (Array.of_list (List.filter (fun v -> not (String.starts_with ~prefix:"DISPLAY=" v))
                                                       (Array.to_list (Unix.environment ())))) [| "DISPLAY=" ^ d |])
      | None -> None in
    let pid = try Mynos.spawn ?env h [| Filename.basename h; file; name |] with e -> raise (Failed (Printexc.to_string e)) in
    let t0 = Unix.gettimeofday () in
    let rec wait () =
      match (try Mynos.lookup name with _ -> -1) with
      | p when p >= 0 -> p
      | _ ->
        (match Mynos.process_info pid with
         | Some { Mynos.alive = true; _ } -> ()
         | _ -> raise (Failed (Filename.basename file ^ ": " ^ Filename.basename h ^ " could not load it")));
        if Unix.gettimeofday () -. t0 > 10. then raise (Failed (Filename.basename file ^ ": claphost did not answer"));
        Thread.delay 0.01;
        wait () in
    let port = wait () in
    { pid; ch = Mynos.connect port; gone = false }

(* a request, its reply (past the byte that says it went well) *)
let call ?(timeout = 5.) c msg =
  if c.gone then raise (Failed "the plugin's process is gone");
  let r = try Mynos.send c.ch msg; Mynos.recv ~timeout c.ch
    with e ->
      c.gone <- true;
      let alive = match Mynos.process_info c.pid with Some { Mynos.alive = true; _ } -> true | _ -> false in
      raise (Failed (if alive then "it did not answer in time (" ^ Printexc.to_string e ^ ")" else "its process ended (it crashed)")) in
  if String.length r = 0 then raise (Failed "an empty reply")
  else if r.[0] <> '\000' then raise (Failed (if String.length r >= 3 then fst (get_str r 1) else "refused"))
  else r

let quit c =
  if not c.gone then begin
    (try ignore (call ~timeout:1. c "Q") with _ -> ());
    c.gone <- true;
    (try Mynos.free_channel c.ch with _ -> ())
  end

type descriptor = { id : string; name : string; vendor : string; version : string; description : string; features : string list }

let list c =
  let r = call c "D" in
  let n = get_u32 r 1 in
  let o = ref 5 in
  List.init n (fun _ ->
      let id, o1 = get_str r !o in let name, o2 = get_str r o1 in let vendor, o3 = get_str r o2 in
      let version, o4 = get_str r o3 in let description, o5 = get_str r o4 in let feats, o6 = get_str r o5 in
      o := o6;
      { id; name; vendor; version; description; features = String.split_on_char ',' feats })

let create c id = let b = Buffer.create 64 in Buffer.add_char b 'C'; str b id; ignore (call c (Buffer.contents b))

type param = { pid : int; flags : int; lo : float; hi : float; def : float; value : float; pname : string; pmodule : string }
type info = { params : param array; ins : int; outs : int; latency : int }

let stepped p = p.flags land 1 <> 0             (* CLAP_PARAM_IS_STEPPED *)
let hidden p = p.flags land (1 lsl 4) <> 0      (* CLAP_PARAM_IS_HIDDEN *)

let info c =
  let r = call c "I" in
  let n = get_u32 r 1 in
  let o = ref 5 in
  let params = Array.init n (fun _ ->
      let pid = get_u32 r !o and flags = get_u32 r (!o + 4) in
      let lo = get_f64 r (!o + 8) and hi = get_f64 r (!o + 16) and def = get_f64 r (!o + 24) and value = get_f64 r (!o + 32) in
      let pname, o1 = get_str r (!o + 40) in
      let pmodule, o2 = get_str r o1 in
      o := o2;
      { pid; flags; lo; hi; def; value; pname; pmodule }) in
  { params; ins = get_u32 r !o; outs = get_u32 r (!o + 4); latency = get_u32 r (!o + 8) }

let block = 2048

let activate c rate =
  let b = Buffer.create 16 in Buffer.add_char b 'A'; u32 b rate; u32 b block; ignore (call c (Buffer.contents b))

(* [n] frames (at most [block]) of [a] from frame [at], through it, in
   place; [changes]: (index, value) *)
let process c a at n changes =
  let k = List.length changes in
  let msg = Bytes.create (9 + 16 * k + 8 * n) in
  Bytes.set msg 0 'P';
  Bytes.set_int32_le msg 1 (Int32.of_int n);
  Bytes.set_int32_le msg 5 (Int32.of_int k);
  List.iteri (fun j (i, v) ->
      let o = 9 + 16 * j in
      Bytes.set_int32_le msg o (Int32.of_int i);
      Bytes.set_int32_le msg (o + 4) 0l;
      Bytes.set_int64_le msg (o + 8) (Int64.bits_of_float v))
    changes;
  let o = 9 + 16 * k in
  for i = 0 to 2 * n - 1 do Bytes.set_int32_le msg (o + 4 * i) (Int32.bits_of_float a.(2 * at + i)) done;
  let r = call ~timeout:2. c (Bytes.unsafe_to_string msg) in
  if String.length r < 1 + 8 * n then raise (Failed "a short reply");
  for i = 0 to 2 * n - 1 do a.(2 * at + i) <- get_f32 r (1 + 4 * i) done

(* ---- plugins' own states (mynos-dchy.10): the host's bytes (S's reply),
   by insert, given back (L) to each instance opened, taken from a window's
   when it closes and when the project is saved ---- *)
let states : (int, string) Hashtbl.t = Hashtbl.create 8
let states_lock = Mutex.create ()
let state_of eid = Mutex.protect states_lock (fun () -> Hashtbl.find_opt states eid)
let set_state eid s = Mutex.protect states_lock (fun () -> Hashtbl.replace states eid s)
let reset_states l = Mutex.protect states_lock (fun () -> Hashtbl.reset states; List.iter (fun (e, s) -> Hashtbl.replace states e s) l)
let save_state c = match call ~timeout:5. c "S" with
  | r -> Some (String.sub r 1 (String.length r - 1))
  | exception Failed why -> failed ("its state not saved: " ^ why); None
  | exception e -> failed ("its state not saved: " ^ Printexc.to_string e); None
let load_state c eid = match state_of eid with
  | Some s -> (try ignore (call ~timeout:5. c ("L" ^ s)) with _ -> ())
  | None -> ()

(* ---- in the mix: a handle for Fx (Fx.plugin_open) ---- *)
(* (at the first #: an LV2 plugin's URI may have its own) *)
let split key = match String.index_opt key '#' with
  | Some j -> (String.sub key 0 j, String.sub key (j + 1) (String.length key - j - 1))
  | None -> (key, "")

let open_handle rate eid key =
  let file, id = split key in
  let label = Fx.name (Fx.Plugin key) in
  match
    let c = start file in
    (try create c id; load_state c eid; let inf = info c in activate c rate; (c, inf) with e -> quit c; raise e)
  with
  | exception Failed why -> failed (label ^ ": " ^ why); None
  | exception e -> failed (label ^ ": " ^ Printexc.to_string e); None
  | c, inf ->
    (* (its latency asked again, active: CLAP's is known only then) *)
    let latency = try (info c).latency with _ -> inf.latency in
    let sent = Array.map (fun p -> p.value) inf.params in
    let step = Array.map stepped inf.params in
    let dead = ref false in
    Some { Fx.run = (fun a n v ->
        if not !dead then
          try
            let k = ref 0 in
            while !k < n do
              let m = min block (n - !k) in
              let changes = ref [] in
              Array.iteri (fun i x ->
                  if i < Array.length sent then begin
                    let x = if step.(i) then Float.round x else x in
                    if x <> sent.(i) then (changes := (i, x) :: !changes; sent.(i) <- x)
                  end) v;
              process c a !k m (List.rev !changes);
              k := !k + m
            done
          with e ->
            dead := true;
            failed (label ^ ": " ^ (match e with Failed w -> w | e -> Printexc.to_string e) ^ "; its sound passes as it is"));
        close = (fun () -> quit c); latency }

(* ---- the plugins found: their names and parameters into Fx.plugins ---- *)
(* a plugin found, as the effect picker shows it *)
type entry = { key : string; name : string; vendor : string; format : string; ins : int; outs : int; category : string }

(* its category, from its CLAP features or its LV2 class's label *)
let category_of feats =
  let has l = List.exists (fun f -> List.mem (String.lowercase_ascii f) l) feats in
  let any_sub l = List.exists (fun f -> let f = String.lowercase_ascii f in List.exists (fun w ->
      let n = String.length w and m = String.length f in
      let rec go i = i + n <= m && (String.sub f i n = w || go (i + 1)) in go 0) l) feats in
  if has [ "equalizer"; "eq"; "eqplugin"; "paraeqplugin"; "multieqplugin" ] || any_sub [ "equali"; "parametric"; "filter" ] then "EQ"
  else if has [ "compressor"; "limiter"; "gate"; "expander"; "transient-shaper"; "dynamics" ] || any_sub [ "compress"; "limit"; "gate"; "dynamic"; "expander" ] then "Dynamics"
  else if has [ "reverb" ] || any_sub [ "reverb" ] then "Reverb"
  else if has [ "delay" ] || any_sub [ "delay"; "echo" ] then "Delay"
  else if has [ "chorus"; "flanger"; "phaser"; "tremolo"; "vibrato"; "rotary-speaker"; "ring-modulator"; "pitch-shifter"; "frequency-shifter" ]
       || any_sub [ "chorus"; "flang"; "phas"; "tremol"; "modulat"; "vibrato"; "wah"; "vibe"; "detune" ] then "Modulation"
  else if has [ "distortion"; "amp" ] || any_sub [ "distort"; "waveshap"; "amplifier"; "overdrive"; "fuzz"; "simulator";
                                                     "screamer"; "boost"; "drive"; "muff"; "tube"; "valve"; "preamp"; "amp"; "cabinet"; "clipper"; "ds1"; "dist" ] then "Distortion/Amp"
  else if has [ "utility"; "mixing"; "analyzer"; "surround"; "mono"; "stereo"; "glitch" ] || any_sub [ "utility"; "mixer"; "analy"; "spatial" ] then "Utility"
  else "Other"

let found : entry list ref = ref []
let found_lock = Mutex.create ()

(* the scan (mynos-dchy.53): what each plugin file holds, kept in
   ~/.euterpe/plugins (the file's modification time beside it): a start
   reads it at once and asks hosts only about files new or changed; those
   several at a time; its progress for the picker *)
let progress = Atomic.make 0 and progress_of = Atomic.make 0   (* files looked at, of *)
let scanning () = Atomic.get progress < Atomic.get progress_of
let cache_path = Source.home ^ "/.euterpe/plugins"
let cache_tag = "euterpe-plugins 1 " ^ Sys.ocaml_version ^ " " ^ string_of_int Sys.word_size
type cached = { mtime : float; got : (entry * Fx.plugin_info) list }

let add_found (e, info) =
  Mutex.protect found_lock (fun () ->
      Mutex.protect Fx.plugins_lock (fun () -> Hashtbl.replace Fx.plugins e.key info);
      found := List.sort (fun a b -> compare (String.lowercase_ascii a.name) (String.lowercase_ascii b.name))
          (e :: List.filter (fun x -> x.key <> e.key) !found))

let read_cache () : (string, cached) Hashtbl.t =
  try In_channel.with_open_bin cache_path (fun ic ->
      if In_channel.input_line ic = Some cache_tag then (Marshal.from_channel ic : (string, cached) Hashtbl.t)
      else Hashtbl.create 1)
  with _ -> Hashtbl.create 1

let write_cache (c : (string, cached) Hashtbl.t) =
  (try Unix.mkdir (Source.home ^ "/.euterpe") 0o755 with Unix.Unix_error _ -> ());
  try Out_channel.with_open_bin (cache_path ^ ".new") (fun oc ->
      output_string oc (cache_tag ^ "\n"); Marshal.to_channel oc c []);
    Sys.rename (cache_path ^ ".new") cache_path
  with _ -> ()

(* a file's effects, asked of its host: each created once to learn its
   parameters *)
let ask file =
  let c = start file in
  let ds = Fun.protect ~finally:(fun () -> quit c) (fun () -> list c) in
  List.filter_map (fun d ->
      (* effects only (no instruments yet) *)
      if List.mem "instrument" d.features then None
      else match
          let c = start file in
          Fun.protect ~finally:(fun () -> quit c) (fun () -> create c d.id; info c)
        with
        | exception Failed why -> failed (d.name ^ ": " ^ why); None
        | exception e -> failed (d.name ^ ": " ^ Printexc.to_string e); None
        | inf when inf.outs = 0 -> None
        | inf ->
          let key = file ^ "#" ^ d.id in
          let ps = Array.to_list inf.params |> List.map (fun p ->
              (* (its module before its name, unless it only repeats it: DPF puts the symbol there) *)
              let lc = String.lowercase_ascii in
              let same = lc p.pmodule = lc p.pname || String.starts_with ~prefix:(lc p.pmodule) (lc p.pname) in
              { Fx.pname = (if p.pmodule = "" || same then p.pname else p.pmodule ^ " " ^ p.pname);
                lo = p.lo; hi = p.hi; def = p.value; unit_ = ""; log = false; stepped = stepped p }) in
          Some ({ key; name = d.name; vendor = d.vendor; format = format_of file; ins = inf.ins; outs = inf.outs;
                  category = category_of (d.name :: d.features) }, { Fx.p_name = d.name; p_params = ps })) ds

let scan () =
  let files = List.concat_map (fun d ->
      try Array.to_list (Sys.readdir d) |> List.sort compare
          |> List.filter (fun f -> Filename.check_suffix f ".clap" || is_lv2 f || is_vst3 f) |> List.map (Filename.concat d)
      with Sys_error _ -> []) (plugin_dirs ()) in
  let mtime f = try (Unix.stat f).Unix.st_mtime with Unix.Unix_error _ -> 0. in
  let old = read_cache () and fresh = Hashtbl.create 16 and lock = Mutex.create () in
  (* what is known at once; the rest asked *)
  let todo = List.filter (fun f ->
      match Hashtbl.find_opt old f with
      | Some c when c.mtime = mtime f -> List.iter add_found c.got; Hashtbl.replace fresh f c; false
      | _ -> true) files in
  Atomic.set progress 0; Atomic.set progress_of (List.length todo);
  let queue = ref todo in
  let next () = Mutex.protect lock (fun () -> match !queue with f :: r -> queue := r; Some f | [] -> None) in
  let worker () =
    let rec go () = match next () with
      | None -> ()
      | Some file ->
        (match ask file with
         | exception Failed why -> failed why
         | exception e -> failed (Filename.basename file ^ ": " ^ Printexc.to_string e)
         | got -> List.iter add_found got; Mutex.protect lock (fun () -> Hashtbl.replace fresh file { mtime = mtime file; got }));
        Atomic.incr progress;
        go () in
    go () in
  let t0 = Unix.gettimeofday () in
  let ts = List.init (min 4 (max 1 (List.length todo))) (fun _ -> Thread.create worker ()) in
  List.iter Thread.join ts;
  if todo <> [] || Hashtbl.length old <> Hashtbl.length fresh then write_cache fresh;
  (* (what it did, for who wonders why a plugin is missing: ~/.euterpe/scan.log) *)
  (try Out_channel.with_open_bin (Source.home ^ "/.euterpe/scan.log") (fun oc ->
       Printf.fprintf oc "%d plugin files: %d known, %d asked in %.1f s; %d plugins\n" (List.length files)
         (List.length files - List.length todo) (List.length todo) (Unix.gettimeofday () -. t0)
         (Mutex.protect found_lock (fun () -> List.length !found));
       List.iter (fun f -> Printf.fprintf oc "failed: %s\n" f) (Mutex.protect failures_lock (fun () -> List.rev !failures)))
   with Sys_error _ -> ())

let plugins () = Mutex.protect found_lock (fun () -> !found)

(* ---- a plugin's window: an instance of its own, without sound; its
   settings and Euterpe's kept the same both ways ---- *)
type window = { wc : conn; mutable sent : float array }
let windows : (int, window) Hashtbl.t = Hashtbl.create 4

let window_open eid key (values : float array) =
  if Hashtbl.mem windows eid then Ok ()
  else
    match display () with
    | Error e -> Error e
    | Ok d ->
      let file, id = split key in
      match
        let c = start ~display:d file in
        (try create c id; load_state c eid; ignore (call ~timeout:20. c "G"); c with e -> quit c; raise e)
      with
      | c -> Hashtbl.replace windows eid { wc = c; sent = Array.make (Array.length values) nan }; Ok ()
      | exception Failed why -> Error why
      | exception e -> Error (Printexc.to_string e)

let window_close eid =
  match Hashtbl.find_opt windows eid with
  | Some w ->
    (match save_state w.wc with Some s -> set_state eid s | None -> ());
    (try ignore (call ~timeout:2. w.wc "H") with _ -> ()); quit w.wc; Hashtbl.remove windows eid
  | None -> ()

let window_is_open eid = Hashtbl.mem windows eid

(* once a frame: [values eid] Euterpe's settings now (None: the effect gone);
   the windows' own changes back, [(eid, index, value)], and those closed *)
let windows_sync values =
  let changes = ref [] and closed = ref [] in
  Hashtbl.iter (fun eid w ->
      match values eid with
      | None -> closed := eid :: !closed
      | Some (v : float array) ->
        let b = Buffer.create 64 in
        Buffer.add_char b 'E';
        let diffs = ref [] in
        Array.iteri (fun i x -> if i < Array.length w.sent && x <> w.sent.(i) then (diffs := (i, x) :: !diffs; w.sent.(i) <- x)) v;
        u32 b (List.length !diffs);
        List.iter (fun (i, x) -> u32 b i; f64 b x) (List.rev !diffs);
        match call ~timeout:2. w.wc (Buffer.contents b) with
        | r ->
          let n = get_u32 r 2 in
          for k = 0 to n - 1 do
            let i = get_u32 r (6 + 12 * k) and x = get_f64 r (10 + 12 * k) in
            if i < Array.length w.sent then w.sent.(i) <- x;
            changes := (eid, i, x) :: !changes
          done;
          if r.[1] <> '\000' then closed := eid :: !closed
        | exception _ -> closed := eid :: !closed)
    windows;
  List.iter (fun eid ->
      (match Hashtbl.find_opt windows eid with
       | Some w -> (match save_state w.wc with Some s -> set_state eid s | None -> ()); quit w.wc
       | None -> ());
      Hashtbl.remove windows eid) !closed;
  (List.rev !changes, !closed)

(* a plugin's state now: its open window's, else the one kept *)
let current_state eid =
  match Hashtbl.find_opt windows eid with
  | Some w -> (match save_state w.wc with Some s -> set_state eid s; Some s | None -> state_of eid)
  | None -> state_of eid
