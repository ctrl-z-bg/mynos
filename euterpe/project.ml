(* Euterpe's project files (doc/decisions/daw.md, milestone 3): a project
   and its sources' paths as text, a line an item, read back the same
   (floats written to read back exactly: a project reopened renders the
   same samples). No input or output here: Euterpe reads and writes the
   strings.

     euterpe 1
     rate 48000
     next 57
     master 1
     source 1 "/home/user/gig.wav"
     track 3 "gig" 1 0 0 0 0            tid name volume pan mute solo bus
     clip 3 5 1 0 8784000 0 1 0 0        track cid source src_start len at gain fade_in fade_out
     insert 3 9 "EQ" 0 1 80 0 0.9 ...    track (or -1: the master) eid kind bypass values
     send 3 7 0.5 0                      track bus level pre
     auto 3 volume 0 -6 48000 0          track target (volume, pan, param:EID:I) frame value ...
     bypass 3                            a chain bypassed (A/B): its track (-1: the master's)
     region 10 0 480000 "Song 1"
     marker 11 96000 "Marker 1" *)

open Edit

exception Bad of string

let f = Printf.sprintf "%.17g"

(* ---- base64: plugins' states, bytes, in a project's lines ---- *)
let b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
let to_base64 s =
  let n = String.length s in
  let b = Buffer.create ((n + 2) / 3 * 4) in
  let byte i = if i < n then Char.code s.[i] else 0 in
  let i = ref 0 in
  while !i < n do
    let v = (byte !i lsl 16) lor (byte (!i + 1) lsl 8) lor byte (!i + 2) in
    Buffer.add_char b b64.[(v lsr 18) land 63]; Buffer.add_char b b64.[(v lsr 12) land 63];
    Buffer.add_char b (if !i + 1 < n then b64.[(v lsr 6) land 63] else '=');
    Buffer.add_char b (if !i + 2 < n then b64.[v land 63] else '=');
    i := !i + 3
  done;
  Buffer.contents b
let of_base64 s =
  let value c = match String.index_opt b64 c with Some v -> v | None -> -1 in
  let b = Buffer.create (String.length s * 3 / 4) and acc = ref 0 and bits = ref 0 in
  String.iter (fun c ->
      let v = value c in
      if v >= 0 then begin
        acc := (!acc lsl 6) lor v; bits := !bits + 6;
        if !bits >= 8 then (bits := !bits - 8; Buffer.add_char b (Char.chr ((!acc lsr !bits) land 255)))
      end) s;
  Buffer.contents b

(* [states]: a plugin insert's own state (its host's bytes), by its number *)
let to_string ?(master = 1.) ?(states = fun _ -> None) (p : project) (sources : (int * string) list) =
  let b = Buffer.create 4096 in
  let line fmt = Printf.ksprintf (fun s -> Buffer.add_string b s; Buffer.add_char b '\n') fmt in
  line "euterpe 1";
  line "rate %d" p.rate;
  line "next %d" p.next;
  line "master %s" (f master);
  line "tempo %s %d %d" (f p.tempo) (fst p.meter) (snd p.meter);
  List.iter (fun c -> line "tchange %d %s %d %d" c.tbar (f c.bpm) (fst c.tmeter) (snd c.tmeter)) p.tmap;
  List.iter (fun (id, path) -> line "source %d %S" id path) sources;
  let inserts owner l =
    List.iter (fun e ->
        line "insert %d %d %S %d %s" owner e.eid (Fx.key e.kind) (if e.bypass then 1 else 0)
          (String.concat " " (Array.to_list (Array.map f e.values)))) l in
  List.iter (fun t ->
      line "track %d %S %s %s %d %d %d" t.tid t.name (f t.volume) (f t.pan) (Bool.to_int t.mute) (Bool.to_int t.solo) (Bool.to_int t.bus);
      (match t.instr with Some i -> line "instr %d %S %d %d" t.tid i.font i.bank i.program | None -> ());
      if t.invert then line "invert %d" t.tid;
      if t.input <> 1 then line "input %d %d" t.tid t.input;
      List.iter (fun c ->
          line "mclip %d %d %d %d %d %d" t.tid c.mcid c.m_at c.m_len c.loop c.swing;
          List.iter (fun n -> line "note %d %d %d %d %d %d" t.tid c.mcid n.key n.vel n.tick n.dur) c.notes) t.mclips;
      List.iter (fun c ->
          line "clip %d %d %d %d %d %d %s %d %d %s %s %d" t.tid c.cid c.source c.src_start c.len c.at (f c.gain) c.fade_in c.fade_out
            (f c.stretch) (f c.pitch) c.chan) t.clips;
      inserts t.tid t.fx;
      List.iter (fun s -> line "send %d %d %s %d" t.tid s.to_bus (f s.level) (Bool.to_int s.pre)) t.sends;
      List.iter (fun a ->
          let target = match a.target with Volume -> "volume" | Pan -> "pan" | Param (e, i) -> Printf.sprintf "param:%d:%d" e i in
          line "auto %d %s %s" t.tid target (String.concat " " (List.map (fun (fr, v) -> Printf.sprintf "%d %s" fr (f v)) a.points)))
        t.auto)
    p.tracks;
  inserts (-1) p.master_fx;
  let all_fx = p.master_fx @ List.concat_map (fun t -> t.fx) p.tracks in
  List.iter (fun e -> match e.kind, states e.eid with
      | (Fx.Plugin _ | Fx.Denoise), Some st -> line "state %d %s" e.eid (to_base64 st)
      | _ -> ()) all_fx;
  List.iter (fun t -> if t.fx_off then line "bypass %d" t.tid) p.tracks;
  if p.master_fx_off then line "bypass -1";
  List.iter (fun r -> line "region %d %d %d %S" r.rid r.rstart r.rend r.rname) p.regions;
  List.iter (fun m -> line "marker %d %d %S" m.mid m.mat m.mname) p.markers;
  Buffer.contents b

let kind_of name =
  if String.length name > 5 && String.sub name 0 5 = "clap:" then Fx.Plugin (String.sub name 5 (String.length name - 5))
  else if String.length name >= 5 && String.sub name 0 5 = "conv:" then Fx.Convolution (String.sub name 5 (String.length name - 5))
  else if String.length name >= 4 && String.sub name 0 4 = "cab:" then Fx.Cabinet (String.sub name 4 (String.length name - 4))
  else
  match List.find_opt (fun k -> Fx.name k = name) Fx.kinds with
  | Some k -> k
  | None -> raise (Bad ("an effect unknown: " ^ name))

(* the project, its master's gain, its sources' paths; [Bad] if not one *)
(* the plugins' states a project keeps: (their insert's number, bytes) *)
let states_of_string s =
  String.split_on_char '\n' s |> List.filter_map (fun l ->
      match String.split_on_char ' ' (String.trim l) with
      | [ "state"; eid; data ] -> (match int_of_string_opt eid with Some e -> Some (e, of_base64 data) | None -> None)
      | _ -> None)

let of_string s =
  let lines = String.split_on_char '\n' s |> List.filter (fun l -> String.trim l <> "") in
  (match lines with
   | first :: _ when String.trim first = "euterpe 1" -> ()
   | _ -> raise (Bad "not a Euterpe project (version 1)"));
  let p = ref (empty 48000) and master = ref 1. and sources = ref [] in
  let tracks = ref [] in                 (* (in order) *)
  let upd tid g = tracks := List.map (fun t -> if t.tid = tid then g t else t) !tracks in
  let master_fx = ref [] in
  List.iteri (fun i l ->
      if i > 0 then
        let fail () = raise (Bad (Printf.sprintf "line %d: %s" (i + 1) l)) in
        try
          match List.hd (String.split_on_char ' ' l) with
          | "rate" -> Scanf.sscanf l "rate %d" (fun r -> p := { !p with rate = r })
          | "tempo" -> Scanf.sscanf l "tempo %f %d %d" (fun t a b -> p := { !p with tempo = t; meter = (a, b) })
          | "tchange" -> Scanf.sscanf l "tchange %d %f %d %d" (fun bar t a b -> p := set_tchange !p bar t (a, b))
          | "next" -> Scanf.sscanf l "next %d" (fun n -> p := { !p with next = n })
          | "master" -> Scanf.sscanf l "master %f" (fun g -> master := g)
          | "source" -> Scanf.sscanf l "source %d %S" (fun id path -> sources := !sources @ [ (id, path) ])
          | "track" ->
            Scanf.sscanf l "track %d %S %f %f %d %d %d" (fun tid name volume pan mute solo bus ->
                tracks := !tracks @ [ { tid; name; clips = []; volume; pan; mute = mute = 1; solo = solo = 1; fx = [];
                                        bus = bus = 1; sends = []; auto = []; fx_off = false; instr = None; mclips = []; invert = false; input = 1 } ])
          | "invert" -> Scanf.sscanf l "invert %d" (fun tid -> upd tid (fun t -> { t with invert = true }))
          | "input" -> Scanf.sscanf l "input %d %d" (fun tid i -> upd tid (fun t -> { t with input = (if i = 2 || i = 3 then i else 1) }))
          | "instr" ->
            Scanf.sscanf l "instr %d %S %d %d" (fun tid font bank program -> upd tid (fun t -> { t with instr = Some { font; bank; program } }))
          | "mclip" ->
            Scanf.sscanf l "mclip %d %d %d %d%[^\n]" (fun tid mcid at len rest ->
                let loop, swing = match String.split_on_char ' ' (String.trim rest) |> List.filter (( <> ) "") |> List.map int_of_string_opt with
                  | [ Some l; Some s ] -> (l, s) | _ -> (0, 0) in
                upd tid (fun t -> { t with mclips = t.mclips @ [ { mcid; m_at = at; m_len = len; notes = []; loop; swing } ] }))
          | "note" ->
            Scanf.sscanf l "note %d %d %d %d %d %d" (fun tid mcid key vel tick dur ->
                upd tid (fun t -> { t with mclips = List.map (fun c -> if c.mcid = mcid then { c with notes = c.notes @ [ { key; vel; tick; dur } ] } else c) t.mclips }))
          | "clip" ->
            Scanf.sscanf l "clip %d %d %d %d %d %d %f %d %d%[^\n]" (fun tid cid source src_start len at gain fade_in fade_out rest ->
                (* (stretch and pitch, the channel: none in projects before them) *)
                let stretch, pitch, chan = match String.split_on_char ' ' (String.trim rest) |> List.filter (( <> ) "") with
                  | [ s; p ] -> (try (float_of_string s, float_of_string p, 0) with _ -> (1., 0., 0))
                  | [ s; p; c ] -> (try (float_of_string s, float_of_string p, int_of_string c) with _ -> (1., 0., 0))
                  | _ -> (1., 0., 0) in
                upd tid (fun t -> { t with clips = t.clips @ [ { cid; source; src_start; len; at; gain; fade_in; fade_out; stretch; pitch; chan } ] }))
          | "insert" ->
            Scanf.sscanf l "insert %d %d %S %d %[^\n]" (fun owner eid name bypass rest ->
                let kind = kind_of name in
                let values = String.split_on_char ' ' (String.trim rest) |> List.filter (( <> ) "") |> List.map float_of_string |> Array.of_list in
                let d = Fx.defaults kind in
                (* (a plugin not found now keeps its settings as they were) *)
                let values = if Array.length values = Array.length d || (match kind with Fx.Plugin _ -> d = [||] | _ -> false) then values else d in
                let e = { eid; kind; values; bypass = bypass = 1 } in
                if owner = -1 then master_fx := !master_fx @ [ e ] else upd owner (fun t -> { t with fx = t.fx @ [ e ] }))
          | "send" ->
            Scanf.sscanf l "send %d %d %f %d" (fun tid to_bus level pre ->
                upd tid (fun t -> { t with sends = t.sends @ [ { to_bus; level; pre = pre = 1 } ] }))
          | "auto" ->
            Scanf.sscanf l "auto %d %s %[^\n]" (fun tid target rest ->
                let target = match String.split_on_char ':' target with
                  | [ "volume" ] -> Volume
                  | [ "pan" ] -> Pan
                  | [ "param"; e; i ] -> Param (int_of_string e, int_of_string i)
                  | _ -> fail () in
                let rec pairs = function
                  | fr :: v :: rest -> (int_of_string fr, float_of_string v) :: pairs rest
                  | [] -> []
                  | _ -> fail () in
                let points = pairs (String.split_on_char ' ' (String.trim rest) |> List.filter (( <> ) "")) in
                upd tid (fun t -> { t with auto = t.auto @ [ { target; points } ] }))
          | "state" -> ()
          | "bypass" ->
            Scanf.sscanf l "bypass %d" (fun tid ->
                if tid = -1 then p := { !p with master_fx_off = true } else upd tid (fun t -> { t with fx_off = true }))
          | "region" -> Scanf.sscanf l "region %d %d %d %S" (fun rid rstart rend rname ->
              p := { !p with regions = !p.regions @ [ { rid; rname; rstart; rend } ] })
          | "marker" -> Scanf.sscanf l "marker %d %d %S" (fun mid mat mname ->
              p := { !p with markers = !p.markers @ [ { mid; mname; mat } ] })
          | _ -> fail ()
        with Scanf.Scan_failure _ | End_of_file | Failure _ -> fail ())
    lines;
  ({ !p with tracks = List.map (fun t -> { t with clips = sort_clips t.clips }) !tracks; master_fx = !master_fx }, !master, !sources)

(* ---- a chain saved by itself (~/.euterpe/chains, ~/.euterpe/presets): its
   effects in order, each its settings, bypass and a plugin's state ---- *)
type saved_fx = { skind : Fx.kind; svalues : float array; sbypass : bool; sstate : string option }

let chain_to_string (l : saved_fx list) =
  let b = Buffer.create 1024 in
  Buffer.add_string b "euterpe-chain 1\n";
  List.iteri (fun i e ->
      Buffer.add_string b (Printf.sprintf "fx %S %d %s\n" (Fx.key e.skind) (if e.sbypass then 1 else 0)
                             (String.concat " " (Array.to_list (Array.map (Printf.sprintf "%.17g") e.svalues))));
      match e.sstate with Some st -> Buffer.add_string b (Printf.sprintf "state %d %s\n" i (to_base64 st)) | None -> ())
    l;
  Buffer.contents b

let chain_of_string text =
  let lines = String.split_on_char '\n' text in
  (match lines with l :: _ when String.trim l = "euterpe-chain 1" -> () | _ -> raise (Bad "not a chain of Euterpe's"));
  let fxs = ref [] and states = ref [] in
  List.iter (fun l ->
      match String.split_on_char ' ' (String.trim l) with
      | "fx" :: _ ->
        Scanf.sscanf l "fx %S %d %[^\n]" (fun name bypass rest ->
            let kind = kind_of name in
            let values = String.split_on_char ' ' (String.trim rest) |> List.filter (( <> ) "") |> List.map float_of_string |> Array.of_list in
            let d = Fx.defaults kind in
            let values = if Array.length values = Array.length d || (match kind with Fx.Plugin _ -> d = [||] | _ -> false) then values else d in
            fxs := { skind = kind; svalues = values; sbypass = bypass = 1; sstate = None } :: !fxs)
      | [ "state"; i; data ] -> (match int_of_string_opt i with Some i -> states := (i, of_base64 data) :: !states | None -> ())
      | _ -> ()) (List.tl lines);
  List.mapi (fun i e -> { e with sstate = List.assoc_opt i !states }) (List.rev !fxs)
