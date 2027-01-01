(* gputop [-b] [-n N] [-d SECS]: is the GPU working, and for which
   programs. Above, its engines (3D, the video decoders, copies): whether
   each works, and how busy it was in the last interval; below, the
   programs that have one open, the busiest first: what for, their share
   of the engine, drawings or pictures a second, those lost, their memory;
   and the programs refused lately, with the reason: they drew, or
   decoded, with the processor.

   As top: again every SECS seconds (1) until q; with -b, or when its
   output goes to a file, N tables (1) one after the other.

   It knows no hardware: each service that owns an engine is asked the
   same (services/gpud/usage.h: gpu/1's and decode/1's "usage"). A program
   that never asks for the GPU is not here: one without OpenGL, or with a
   library that does not know this GPU. *)

open Util

type engine = { name : string; state : int; note : string; busy : int }
type user = { pid : int; whom : int; engine : int; what : string;
              ubusy : int; jobs : int; lost : int; memory : int }
type refusal = { ago : int; rpid : int; rwhom : int; rname : string; why : string }
type usage = { now : int; device : string; engines : engine list;
               users : user list; refused : refusal list }

type _ request = Usage : usage request

let usage_codec =
  let open Wire in
  let engine = conv (fun e -> ((e.name, e.state), (e.note, e.busy)))
      (fun ((name, state), (note, busy)) -> { name; state; note; busy })
      (pair (pair string int) (pair string int)) in
  let user = conv
      (fun u -> ((u.pid, u.whom, u.engine), (u.what, u.ubusy, u.jobs), (u.lost, u.memory)))
      (fun ((pid, whom, engine), (what, ubusy, jobs), (lost, memory)) ->
         { pid; whom; engine; what; ubusy; jobs; lost; memory })
      (triple (triple int int int) (triple string int int) (pair int int)) in
  let refusal = conv (fun r -> ((r.ago, r.rpid, r.rwhom), (r.rname, r.why)))
      (fun ((ago, rpid, rwhom), (rname, why)) -> { ago; rpid; rwhom; rname; why })
      (pair (triple int int int) (pair string string)) in
  conv (fun u -> ((u.now, u.device), (u.engines, u.users, u.refused)))
    (fun ((now, device), (engines, users, refused)) -> { now; device; engines; users; refused })
    (pair (pair int string) (triple (list engine) (list user) (list refusal)))

(* one request of each of two protocols *)
module Ask (X : sig val id : string val number : int end) = struct
  module Protocol = struct
    let id = X.id
    let summary = ""
    let requests = []
    type 'a request_ = 'a request
    type 'a request = 'a request_
    type packed = Request : 'a request -> packed
    let write_request (type a) w (Usage : a request) = Wire.write w Wire.int X.number
    let read_request _ = Request Usage
    let reply : type a. a request -> a Wire.t = function Usage -> usage_codec
  end
  module I = Ipc.Make (Protocol)
  let ask service = I.call (I.connect service) Usage
end
module Gpu = Ask (struct let id = "gpu/1" let number = 8 end)
module Decode = Ask (struct let id = "decode/1" let number = 9 end)

(* the services there are, each with its answer, or why it gave none *)
let services = [ "gpu", Gpu.ask; "decode/1", Decode.ask; "decode-hevc/1", Decode.ask ]

let sample () =
  let there = List.map (fun (n, _, _) -> n) (Mynos.registered ()) in
  List.filter_map (fun (s, ask) ->
      if not (List.mem s there) then None
      else Some (s, match ask s with
        | u -> Ok u
        | exception Ipc.Remote_error _ -> Error "this system's service does not say it (older than gputop)"
        | exception _ -> Error "no answer")) services

(* {1 Between two samples} *)

type share = Share of float | Unknown

let percent d dt = Share (Float.min 100. (100. *. float (max 0 d) /. float (max 1 dt)))

let share before busy dt = if busy < 0 || before < 0 then Unknown else percent (busy - before) dt

let shown = function Share p -> Printf.sprintf "%.0f%%" p | Unknown -> "-"

let before prev s = match List.assoc_opt s prev with Some (Ok u) -> Some u | _ -> None

(* a user's earlier self: its first sight counts from now (no share yet) *)
let earlier p (u : user) =
  match p with
  | None -> None
  | Some p -> List.find_opt (fun v -> v.pid = u.pid && v.engine = u.engine && v.what = u.what
                                      && v.jobs <= u.jobs && v.ubusy <= u.ubusy) p.users

(* the engine's state, in a word or two *)
let state e share used =
  match e.state with
  | 1 -> "off"
  | 2 -> "NOT WORKING"
  | 3 -> "not used yet"
  | _ -> match share with
    | Share p when p >= 0.5 -> "working"
    | _ -> if used then "in use" else "ready"

let ago s =
  if s < 60 then Printf.sprintf "%d s ago" s
  else if s < 3600 then Printf.sprintf "%d min ago" (s / 60)
  else Printf.sprintf "%d h ago" (s / 3600)

let table ?(max_rows = max_int) names prev now =
  let b = Buffer.create 2048 in
  let name pid = Option.value (List.assoc_opt pid names) ~default:(Printf.sprintf "process %d" pid) in
  let program pid whom = if whom > 0 && whom <> pid then name whom ^ " (by " ^ name pid ^ ")" else name pid in
  if now = [] then Buffer.add_string b "No GPU that MyNOS drives here: programs draw and decode with the processor.\n"
  else begin
    Printf.bprintf b "%-12s %-13s %5s  %s\n" "ENGINE" "STATE" "BUSY" "WHERE";
    List.iter (fun (s, answer) ->
        match answer with
        | Error e -> Printf.bprintf b "%-12s %s\n" s e
        | Ok u ->
          let p = before prev s in
          List.iteri (fun i e ->
              let busy = match p with
                | Some q when List.length q.engines > i -> share (List.nth q.engines i).busy e.busy (u.now - q.now)
                | _ -> Unknown in
              Printf.bprintf b "%-12s %-13s %5s  %s%s\n" e.name
                (state e busy (List.exists (fun v -> v.engine = i) u.users))
                (if e.state = 1 || e.state = 2 then "" else shown busy) u.device
                (if e.note = "" then "" else ": " ^ e.note)) u.engines) now;
    let rows = List.concat_map (fun (s, answer) ->
        match answer with
        | Error _ -> []
        | Ok u ->
          let p = before prev s in
          List.map (fun v ->
              let busy, rate = match p, earlier p v with
                | Some q, Some o ->
                  let dt = u.now - q.now in
                  (share o.ubusy v.ubusy dt, float (v.jobs - o.jobs) *. 1e6 /. float (max 1 dt))
                | _ -> (Unknown, 0.) in
              (busy, rate, v)) u.users) now in
    let weight = function Share p -> p | Unknown -> 0. in
    let rows = List.sort (fun (a, r, u) (b, s, v) -> compare (weight b, s, u.pid) (weight a, r, v.pid)) rows in
    Buffer.add_char b '\n';
    if rows = [] then Buffer.add_string b "No program is using it now.\n"
    else begin
      Printf.bprintf b "%5s %5s %7s %5s %7s  %-16s %s\n" "PID" "%GPU" "JOBS/s" "LOST" "MEM MB" "FOR" "PROGRAM";
      List.iteri (fun i (busy, rate, v) ->
          if i < max_rows then
            Printf.bprintf b "%5d %5s %7.0f %5d %7.1f  %-16s %s\n" v.pid (shown busy) rate v.lost
              (float v.memory /. 1048576.) v.what (program v.pid v.whom)) rows
    end;
    let refused = List.concat_map (fun (_, a) -> match a with Ok u -> u.refused | Error _ -> []) now in
    if refused <> [] then begin
      Buffer.add_string b "\nRefused lately (done by the processor instead, or not at all):\n";
      List.iteri (fun i r ->
          if i < 4 then
            Printf.bprintf b "  %s, %s: %s\n" (if r.rname = "" then Printf.sprintf "process %d" r.rpid else r.rname)
              (ago r.ago) r.why) (List.sort (fun a b -> compare a.ago b.ago) refused)
    end
  end;
  Buffer.contents b

let names () =
  List.map (fun (p : Mynos.process) -> (p.p_pid, Thread_info.shown_name p)) (Mynos.processes ())

let main () =
  let use = "[-b] [-n N] [-d SECS]" in
  let set, operands = parse ~flags:"b" ~valued:"nd" ~usage:use "gputop" in
  if operands <> [] then usage use;
  let delay = match value set 'd' with
    | None -> 1.
    | Some v -> match float_of_string_opt v with
      | Some d when d >= 0.1 -> d
      | _ -> die "-d: seconds, at least 0.1: %s" v in
  if flag set 'b' || Sys.getenv_opt "MYNOS_STDOUT" <> None then begin
    let prev = ref (sample ()) in
    for i = 1 to int_value set 'n' 1 do
      Mynos.sleep delay;
      let now = sample () in
      if i > 1 then print_newline ();
      print_string (table (names ()) !prev now);
      flush stdout;
      prev := now
    done
  end else begin
    let rounds = int_value set 'n' max_int in
    let cols, lines = Console.size () in
    let restore () =
      (try Mynos.console_mode ~canon:true ~echo:true () with _ -> ());
      print_string "\027[?25h"; flush stdout in
    Fun.protect ~finally:restore (fun () ->
        print_string "\027[?25l"; flush stdout;
        let prev = ref (sample ()) in
        let rec loop i =
          if i <= rounds then
            match Top.key delay with
            | Some k when String.contains k 'q' || String.contains k '\003' -> ()
            | _ ->
              let now = sample () in
              let names = names () in
              let text = table names !prev now in
              (* (too long: fewer programs) *)
              let over = Top.screen_rows cols text + 1 - lines in
              let text = if over <= 0 then text
                else table ~max_rows:(max 1 (lines - 1 - Top.screen_rows cols (table ~max_rows:0 names !prev now))) names !prev now in
              prev := now;
              print_string ("\027[H\027[2J" ^ text ^ "q quits");
              flush stdout;
              loop (i + 1) in
        loop 1);
    print_newline ()
  end
