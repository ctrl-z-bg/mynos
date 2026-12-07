(* Recordings of several machines at once: see tracing.mli. The service
   is traced (trace/traced.ml). *)

(* ---- the service: trace/1 ---- *)

type _ request =
  | Start : float -> string request
  | Stop : unit -> (int * float * int) request
  | Chunk : int -> string request

let chunk_size = 262144

let seconds_f = Wire.(field "seconds" float)
let stopped_reply = Wire.(triple (field "bytes" int) (field "khz" float) (field "lost" int))
let offset_f = Wire.(field "offset" int)

module Protocol = struct
  let id = "trace/1"
  let summary =
    "This machine's event recorder (traced), for a recording of several machines \
     at once (trace -m): start, stop, the events recorded."
  let requests = Ipc.[
      request 0 "start"
        "A recording of this whole machine started, lasting at most these seconds: \
         this machine's name." seconds_f Wire.string;
      request 1 "stop"
        "The recording stopped: its size in bytes, the clock's rate (kHz), the events lost."
        Wire.unit stopped_reply;
      request ~safe:true 2 "chunk"
        "The last recording's raw events from an offset (96 bytes each), at most 256 KB."
        offset_f Wire.string ]

  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Start s -> Wire.write w Wire.int 0; Wire.write w seconds_f s
    | Stop () -> Wire.write w Wire.int 1
    | Chunk o -> Wire.write w Wire.int 2; Wire.write w offset_f o

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Start (Wire.read r seconds_f))
    | 1 -> Request (Stop ())
    | 2 -> Request (Chunk (Wire.read r offset_f))
    | n -> raise (Wire.Error (Printf.sprintf "trace: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Start _ -> Wire.string
    | Stop () -> stopped_reply
    | Chunk _ -> Wire.string
end

module I = Ipc.Make (Protocol)

type client = I.client

let connect machine =
  I.connect (if machine = "" || machine = "here" then "trace" else machine ^ "/trace")

let call = I.call

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

let serve ~spawn name h = I.serve_sessions ~spawn name h

let own_name () =
  match In_channel.with_open_bin "/disk/ipc/name" In_channel.input_all with
  | n when String.trim n <> "" -> String.trim n
  | _ | exception Sys_error _ -> "here"

(* ---- recordings joined ---- *)

type part = {
  machine : string;
  names : string list;
  raw : string;
  info : Tracer.info;
  recording : Tracer.recording;
  offset : float;
  within : float;
  by_messages : bool;
}

type t = {
  parts : part list;
  arrows : (int * Tracer.event * int * Tracer.event) list;
}

(* a part as recorded: where its start put it *)
type taken = {
  t_machine : string;
  t_names : string list;
  t_raw : string;
  t_info : Tracer.info;
  t_offset : float;
  t_within : float;
}

(* a mark is a label's first 56 bytes *)
let mark_text s = if String.length s > 56 then String.sub s 0 56 else s

(* "bridge >pc q12.3": (sent, "pc", "q12.3") *)
let bridge (e : Tracer.event) =
  if e.kind <> Tracer.Mark || not (Tracer.is_bridge_mark e.data) then None
  else
    let d = e.data in
    let rest = String.sub d 8 (String.length d - 8) in
    match String.index_opt rest ' ' with
    | Some i -> Some (d.[7] = '>', String.sub rest 0 i,
                      String.sub rest (i + 1) (String.length rest - i - 1))
    | None -> None

(* the messages seen on both sides: a mark sent on one part, naming the
   other machine, and the mark received there with the same channel and
   number, naming the first ("?": the exporting side did not know yet) *)
let pair_messages (parts : (string list * Tracer.recording) array) =
  let received = Hashtbl.create 256 in
  Array.iteri (fun q (_, (r : Tracer.recording)) ->
      Array.iter (fun e ->
          match bridge e with
          | Some (false, from, key) ->
            Hashtbl.replace received key
              ((q, from, e) :: Option.value (Hashtbl.find_opt received key) ~default:[])
          | _ -> ()) r.events) parts;
  let arrows = ref [] in
  Array.iteri (fun p (names_p, (r : Tracer.recording)) ->
      Array.iter (fun e ->
          match bridge e with
          | Some (true, target, key) ->
            let cands = Option.value (Hashtbl.find_opt received key) ~default:[] in
            let fits (q, from, _) =
              q <> p && List.mem target (fst parts.(q))
              && (from = "?" || List.mem from names_p) in
            (match List.find_opt fits (List.rev cands) with
             | Some ((q, _, e') as c) ->
               Hashtbl.replace received key (List.filter (fun x -> x != c) cands);
               arrows := (p, e, q, e') :: !arrows
             | None -> ())
          | _ -> ()) r.events) parts;
  List.rev !arrows

let shifted (r : Tracer.recording) by =
  { r with Tracer.events = Array.map (fun (e : Tracer.event) -> { e with time = e.time +. by })
               r.events }

(* the parts on the first one's clock. A machine's recording began while
   the first one waited for its start: between the two marks, a bound.
   Every message between two placed machines is another: one from p to q
   says q's clock is at least (sent on p) - (received on q) ahead; one
   from q to p, at most. Each machine, in turn from the first, gets the
   bounds it has, and is put in their middle *)
let assemble ?(placed_by = []) (taken : taken list) =
  let taken = Array.of_list taken in
  let n = Array.length taken in
  let recs = Array.map (fun t -> Tracer.of_raw ~raw:t.t_raw t.t_info) taken in
  let arrows = pair_messages (Array.mapi (fun k t -> (t.t_names, recs.(k))) taken) in
  let theta = Array.map (fun t -> t.t_offset) taken in
  let within = Array.map (fun t -> t.t_within) taken in
  let placed = Array.make n false in
  let by_messages = Array.init n (fun k -> List.mem k placed_by) in
  if n > 0 then placed.(0) <- true;
  let place q =
    let lo = ref (theta.(q) -. within.(q)) and hi = ref (theta.(q) +. within.(q)) in
    let tighter = ref false in
    List.iter (fun (a, (s : Tracer.event), b, (r : Tracer.event)) ->
        if b = q && a <> q && placed.(a) then begin
          let x = s.time +. theta.(a) -. r.time in
          if x > !lo then (lo := x; tighter := true)
        end else if a = q && b <> q && placed.(b) then begin
          let x = r.time +. theta.(b) -. s.time in
          if x < !hi then (hi := x; tighter := true)
        end) arrows;
    (if Float.is_finite !lo && Float.is_finite !hi then begin
        theta.(q) <- (!lo +. !hi) /. 2.;
        within.(q) <- Float.abs (!hi -. !lo) /. 2.
      end else if Float.is_finite !lo then theta.(q) <- Float.max theta.(q) !lo
     else if Float.is_finite !hi then theta.(q) <- Float.min theta.(q) !hi);
    if !tighter then by_messages.(q) <- true;
    placed.(q) <- true in
  (* first those that exchanged messages with a placed one, then the rest *)
  let talks q = List.exists (fun (a, _, b, _) ->
      (a = q && placed.(b)) || (b = q && placed.(a))) arrows in
  let rec go () =
    match List.find_opt (fun q -> not placed.(q) && talks q) (List.init n Fun.id) with
    | Some q -> place q; go ()
    | None ->
      match List.find_opt (fun q -> not placed.(q)) (List.init n Fun.id) with
      | Some q -> place q; go ()
      | None -> () in
  go ();
  (* no time before the first event of all *)
  let least = Array.fold_left Float.min 0. theta in
  let theta = Array.map (fun x -> x -. least) theta in
  let parts = List.init n (fun k ->
      let t = taken.(k) in
      { machine = t.t_machine; names = t.t_names; raw = t.t_raw; info = t.t_info;
        recording = shifted recs.(k) theta.(k); offset = theta.(k); within = within.(k);
        by_messages = by_messages.(k) }) in
  let moved k (e : Tracer.event) = { e with time = e.time +. theta.(k) } in
  { parts; arrows = List.map (fun (a, s, b, r) -> (a, moved a s, b, moved b r)) arrows }

let message = function
  | Ipc.Remote_error (_, m) | Failure m -> m
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | e -> Printexc.to_string e

let record ?(limit = 600.) ~machines ~at_start finished =
  let buf = Buffer.create 65536 in
  Tracer.start ();
  let drain () = Buffer.add_string buf (Tracer.read ()) in
  let stop_here () =
    Tracer.stop (); drain ();
    let i = Tracer.info () in
    Tracer.free (); i in
  let started = ref [] in
  let give_up m why =
    List.iter (fun (_, c, _) -> try ignore (call c (Stop ())) with _ -> ()) !started;
    ignore (stop_here ());
    failwith (Printf.sprintf "%s: %s" m why) in
  List.iter (fun m ->
      match connect m with
      | exception e ->
        give_up m (Printf.sprintf "no recorder to call (%s/trace: ipc import %s trace here, \
                                   and traced.byte there; %s)" m m (message e))
      | c ->
        Tracer.mark (mark_text ("trace: start " ^ m));
        match call c (Start limit) with
        | own ->
          Tracer.mark (mark_text ("trace: started " ^ m));
          drain ();
          started := (m, c, own) :: !started
        | exception e -> give_up m (message e)) machines;
  let started = List.rev !started in
  (match at_start () with
   | () -> ()
   | exception e ->
     List.iter (fun (_, c, _) -> try ignore (call c (Stop ())) with _ -> ()) started;
     ignore (stop_here ()); raise e);
  let rec loop () =
    drain ();
    if not (finished ()) then (Mynos.sleep 0.05; loop ()) in
  loop ();
  let stopped = List.map (fun (m, c, own) ->
      Tracer.mark (mark_text ("trace: stop " ^ m));
      (m, c, own, try Ok (call c (Stop ())) with e -> Error (message e))) started in
  let info = stop_here () in
  let raw = Buffer.contents buf in
  let here = Tracer.of_raw ~raw info in
  (* where a machine's start was, on this one's clock *)
  let mark_time text =
    let text = mark_text text in
    Array.fold_left (fun acc (e : Tracer.event) ->
        if e.kind = Tracer.Mark && e.data = text then Some e.time else acc) None here.events in
  let me = own_name () in
  let first = { t_machine = me; t_names = [ me ]; t_raw = raw; t_info = info;
                t_offset = 0.; t_within = 0. } in
  let others = List.filter_map (fun (m, c, own, result) ->
      match result with
      | Error why -> prerr_endline (Printf.sprintf "trace: %s: not recorded: %s" m why); None
      | Ok (size, khz, lost) ->
        let b = Buffer.create size in
        let rec fetch () =
          if Buffer.length b < size then
            match call c (Chunk (Buffer.length b)) with
            | "" -> ()
            | s -> Buffer.add_string b s; fetch () in
        (match fetch () with
         | () -> ()
         | exception e -> prerr_endline (Printf.sprintf "trace: %s: %s" m (message e)));
        let t1 = mark_time ("trace: start " ^ m) and t2 = mark_time ("trace: started " ^ m) in
        let offset, within = match t1, t2 with
          | Some a, Some b -> ((a +. b) /. 2., (b -. a) /. 2.)
          | _ -> (0., infinity) in
        Some { t_machine = m; t_names = List.sort_uniq compare [ m; own ];
               t_raw = Buffer.contents b;
               t_info = { Tracer.recording = false; pending = 0; dropped_now = lost; khz };
               t_offset = offset; t_within = within })
      stopped in
  assemble (first :: others)

(* ---- files ---- *)

let magic = "MYNOSTRM"

let save file t =
  let b = Buffer.create 65536 in
  Buffer.add_string b magic;
  Buffer.add_int32_le b (Int32.of_int (List.length t.parts));
  let str s = Buffer.add_int32_le b (Int32.of_int (String.length s)); Buffer.add_string b s in
  let flt x = Buffer.add_int64_le b (Int64.bits_of_float x) in
  (* where each part was put, and give or take how much: loading puts
     it within that again (the messages bound it no less) *)
  let first = match t.parts with p :: _ -> p.offset | [] -> 0. in
  List.iteri (fun k p ->
      str p.machine;
      str (String.concat " " p.names);
      flt (if k = 0 then 0. else p.offset -. first);
      flt p.within;
      Buffer.add_int32_le b (if p.by_messages then 1l else 0l);
      flt p.info.Tracer.khz;
      Buffer.add_int32_le b (Int32.of_int p.info.Tracer.dropped_now);
      str p.raw) t.parts;
  Out_channel.with_open_bin file (fun oc -> Buffer.output_buffer oc b)

let is_joined file =
  match In_channel.with_open_bin file (fun ic -> really_input_string ic 8) with
  | s -> s = magic
  | exception _ -> false

let load file =
  let s = In_channel.with_open_bin file In_channel.input_all in
  if String.length s >= 8 && String.sub s 0 8 = magic then begin
    let pos = ref 8 in
    let need n = if !pos + n > String.length s then failwith (file ^ ": a recording cut short") in
    let i32 () = need 4; let v = Int32.to_int (String.get_int32_le s !pos) in pos := !pos + 4; v in
    let flt () =
      need 8; let v = Int64.float_of_bits (String.get_int64_le s !pos) in pos := !pos + 8; v in
    let str () =
      let n = i32 () in
      if n < 0 then failwith (file ^ ": not a MyNOS recording");
      need n; let v = String.sub s !pos n in pos := !pos + n; v in
    let n = i32 () in
    let taken = List.init (max 0 n) (fun _ ->
        let t_machine = str () in
        let t_names = String.split_on_char ' ' (str ()) |> List.filter (( <> ) "") in
        let t_offset = flt () in
        let t_within = flt () in
        let by_messages = i32 () <> 0 in
        let khz = flt () in
        let dropped = i32 () in
        let t_raw = str () in
        ({ t_machine; t_names; t_raw; t_offset; t_within;
           t_info = { Tracer.recording = false; pending = 0; dropped_now = dropped; khz } },
         by_messages)) in
    let placed_by = List.concat (List.mapi (fun k (_, m) -> if m then [ k ] else []) taken) in
    assemble ~placed_by (List.map fst taken)
  end else begin
    (* one machine's, of Tracer.save *)
    let r = Tracer.load file in
    { parts = [ { machine = "here"; names = [ "here" ]; raw = ""; info =
                    { Tracer.recording = false; pending = 0; dropped_now = r.dropped; khz = 0. };
                  recording = r; offset = 0.; within = 0.; by_messages = false } ];
      arrows = [] }
  end

(* ---- playing ---- *)

let heading oc k p =
  if k = 0 then
    Printf.fprintf oc "== %s: %d events (the clock the others are put on)\n" p.machine
      (Array.length p.recording.Tracer.events)
  else
    Printf.fprintf oc "== %s: %d events, from %.3f ms%s (%s)\n" p.machine
      (Array.length p.recording.Tracer.events) p.offset
      (if p.within = infinity then ""
       else Printf.sprintf ", give or take %.3f ms" p.within)
      (if p.by_messages then "placed by its start and the messages between the machines"
       else "placed by its start")

let summary oc t =
  Printf.fprintf oc "== %d machines, %d messages between them\n" (List.length t.parts)
    (List.length t.arrows)

let print_events oc t =
  List.iteri (fun k p -> heading oc k p; Tracer.print_events oc p.recording) t.parts;
  summary oc t

let print_calls oc t =
  List.iteri (fun k p -> heading oc k p; Tracer.print_calls oc p.recording) t.parts;
  summary oc t

let base k = (k + 1) * 100000

let to_json t =
  Tracer.json_document (fun add ->
      List.iteri (fun k p -> Tracer.json_events ~machine:p.machine ~pid_base:(base k) p.recording add)
        t.parts;
      (* an arrow for each message between machines, from the bridge's box
         where it left to the one where it arrived (half a microsecond in:
         inside them) *)
      List.iteri (fun i (a, (s : Tracer.event), b, (r : Tracer.event)) ->
          let flow ph extra k (e : Tracer.event) =
            add (Printf.sprintf "{\"ph\": \"%s\"%s, \"cat\": \"bridge\", \"name\": \"message\", \
                                 \"id\": %d, \"pid\": %d, \"tid\": %d, \"ts\": %.4f}"
                   ph extra i (base k + e.pid) e.tid (e.time *. 1000. +. 0.5)) in
          flow "s" "" a s;
          flow "f" ", \"bp\": \"e\"" b r) t.arrows)
