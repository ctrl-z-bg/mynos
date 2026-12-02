(* Media elements' resources (the HTML Standard, 4.8.11): each one a
   session of the media service (mediad, protocol media/1), which decodes
   and plays it, and a thread of its own that fetches its bytes
   (Loader.stream: a Range request, from where mediad says after a seek)
   and feeds them. The element's states and events are the prelude's (its
   HTMLMediaElement): it calls these operations (Dom_api's mediaOpen and the rest) and
   polls each resource's events and status, as WebSockets' are. *)

type res = {
  m : Mutex.t;
  cv : Condition.t;
  session : Media.session;
  events : string list Queue.t;          (* for the prelude, in order *)
  mutable fed : int;                     (* the offset of the next byte fed *)
  mutable restart : int option;          (* a seek's jump: fetch from there *)
  mutable dropped : bool;                (* the element's resource gone: end *)
  mutable meta : bool;                   (* its info told *)
  mutable hold : bool;                   (* preload=metadata's: no more bytes until it plays *)
  owner : int;
}

exception Restart
exception Hold

let ress : (int, res) Hashtbl.t = Hashtbl.create 8
let ress_lock = Mutex.create ()
let next_id = ref 0
let next_owner = ref 0
let new_owner () = Mutex.protect ress_lock (fun () -> incr next_owner; !next_owner)

let push r e = Mutex.protect r.m (fun () -> Queue.push e r.events)
let message = function
  | Ipc.Remote_error (_, m) | Failure m -> m
  | e -> Printexc.to_string e

(* the info, once mediad has read the headers: told once *)
let tell_info r =
  if not r.meta then
    match Media.info r.session with
    | Some i ->
      r.meta <- true;
      let ms = match i.duration with Some d -> string_of_int (int_of_float (d *. 1000.)) | None -> "-1" in
      push r [ "meta"; ms; i.container; i.codec; string_of_int i.rate; string_of_int i.channels ]
    | None -> ()
    | exception _ -> ()

(* the fetch: from [from], the pieces fed as they come (a 200 to a range
   skips to [from]); at its end, all the bytes in, it waits for a seek's
   jump or the end. A network error: told, and the same wait (a seek
   tries again from its place) *)
let piece_size = 32768

let run r ~url ~credentials ~referrer ~dest =
  (* (fed in pieces of 32 KB at least: one call of mediad's each) *)
  let pending = Buffer.create piece_size in
  let started = ref 0 in
  let flush () =
    if Buffer.length pending > 0 then begin
      let piece = Buffer.contents pending in
      Buffer.clear pending;
      Mutex.protect r.m (fun () ->
          if r.dropped then raise Exit;
          if r.restart <> None then raise Restart;
          (* (held once a few pieces are in: a seek's place has its bytes) *)
          if r.hold && r.fed - !started >= 8 * piece_size then raise Hold;
          Media.feed r.session piece;
          r.fed <- r.fed + String.length piece;
          Queue.push [ "bytes"; string_of_int r.fed ] r.events);
      tell_info r
    end in
  let rec fetch from =
    let skip = ref 0 in
    Buffer.clear pending;
    started := from;
    push r [ "from"; string_of_int from ];
    let outcome =
      try
        Loader.stream ~credentials ?referrer ~dest ~from url
          ~head:(fun _status _headers from_ok total ->
              skip := if from_ok then 0 else from;
              if from = 0 then Option.iter (fun n -> push r [ "total"; string_of_int n ]) total)
          ~write:(fun piece ->
              let n = String.length piece in
              let k = min !skip n in
              skip := !skip - k;
              if k < n then Buffer.add_substring pending piece k (n - k);
              if Buffer.length pending >= piece_size then flush ()
              else if Mutex.protect r.m (fun () -> r.dropped || r.restart <> None || r.hold) then flush ());
        flush ();
        Mutex.protect r.m (fun () ->
            if r.dropped then raise Exit;
            if r.restart <> None then raise Restart;
            Media.end_of_data r.session);
        tell_info r;
        push r [ "loaded" ];
        `Done
      with
      | Restart -> `Done
      | Hold -> `Held
      | Exit -> `Dropped
      | Loader.Stream_error m -> push r [ "neterror"; m ]; `Done
      | e -> push r [ "neterror"; message e ]; `Done in
    match outcome with
    | `Dropped -> ()
    | `Done | `Held ->
      (* a seek's jump, or the end; held: until it plays (from where it
         was) or seeks *)
      match Mutex.protect r.m (fun () ->
          while r.restart = None && not r.dropped && (outcome = `Done || r.hold) do Condition.wait r.cv r.m done;
          if r.dropped then None
          else match r.restart with
            | Some at -> r.restart <- None; r.fed <- at; Some at
            | None -> Some r.fed) with
      | Some at -> fetch at
      | None -> () in
  (try fetch 0 with _ -> ());
  (try Media.close r.session with _ -> ())

let find id = Mutex.protect ress_lock (fun () -> Hashtbl.find_opt ress (int_of_string id))

let drop r =
  Mutex.protect r.m (fun () -> r.dropped <- true; Condition.broadcast r.cv);
  (* its sound ends at once; the thread closes the session *)
  (try Media.pause r.session with _ -> ())

(* the page gone: its resources end *)
let drop_owner owner =
  let l = Mutex.protect ress_lock (fun () ->
      let l = Hashtbl.fold (fun id r acc -> if r.owner = owner then (id, r) :: acc else acc) ress [] in
      List.iter (fun (id, _) -> Hashtbl.remove ress id) l; l) in
  List.iter (fun (_, r) -> drop r) l

let state_code = function
  | Media.Idle -> "0", "" | Media.Playing -> "1", "" | Media.Paused -> "2", "" | Media.Ended -> "3", ""
  | Media.Failed m -> "4", m | Media.Seeking -> "5", ""

(* the prelude's operations: [owner] the page's *)
let call ~owner ~page op args =
  match op, args with
  (* canPlayType's answer: mediad's (none: "") *)
  | "mediaCanPlay", [ ty ] -> [ (try Media.can_play ty with _ -> "") ]
  (* a resource: its id, or "" and why there is none (no media service) *)
  | "mediaOpen", [ url; hint; credentials; video ] ->
    (match Media.open_session ~hint () with
     | exception e -> [ ""; "no media service: " ^ message e ]
     | session ->
       let r = { m = Mutex.create (); cv = Condition.create (); session; events = Queue.create (); fed = 0;
                 restart = None; dropped = false; meta = false; hold = false; owner } in
       let id = Mutex.protect ress_lock (fun () -> incr next_id; Hashtbl.replace ress !next_id r; !next_id) in
       let dest = if video = "1" then Loader.Video else Loader.Audio in
       Loader.spawn "media" (fun () -> run r ~url ~credentials:(credentials = "1") ~referrer:(Some page) ~dest);
       [ string_of_int id ])
  | "mediaHold", [ id; on ] ->
    Option.iter (fun r -> Mutex.protect r.m (fun () -> r.hold <- on = "1"; Condition.broadcast r.cv)) (find id); []
  (* a user who lets pages play sound before they are used *)
  | "mediaAutoplay", [] -> [ (if Sys.getenv_opt "ARIADNE_AUTOPLAY" <> None then "1" else "0") ]
  | "mediaPlay", [ id ] -> Option.iter (fun r -> try Media.play r.session with _ -> ()) (find id); []
  | "mediaPause", [ id ] -> Option.iter (fun r -> try Media.pause r.session with _ -> ()) (find id); []
  | "mediaVolume", [ id; level ] ->
    Option.iter (fun r -> try ignore (Media.volume r.session (int_of_string level)) with _ -> ()) (find id); []
  (* a seek (ms): mediad's place; its bytes fetched from where it says *)
  | "mediaSeek", [ id; ms ] ->
    (match find id with
     | Some r ->
       Mutex.protect r.m (fun () ->
           match Media.seek r.session (float_of_string ms /. 1000.) with
           | off when off <> r.fed -> r.restart <- Some off; Condition.broadcast r.cv
           | _ -> ()
           | exception _ -> ());
       []
     | None -> [])
  (* its events since, then its status: state (mediad's), time (ms), error *)
  | "mediaPoll", [ id ] ->
    (match find id with
     | Some r ->
       let evs = Mutex.protect r.m (fun () -> let l = List.of_seq (Queue.to_seq r.events) in Queue.clear r.events; l) in
       let st = match Media.status r.session with
         | st, t -> let c, e = state_code st in [ "status"; c; string_of_int (int_of_float (t *. 1000.)); e ]
         | exception e -> [ "status"; "4"; "0"; message e ] in
       List.concat evs @ st
     | None -> [])
  | "mediaDrop", [ id ] ->
    (match Mutex.protect ress_lock (fun () ->
         let r = Hashtbl.find_opt ress (int_of_string id) in Hashtbl.remove ress (int_of_string id); r) with
     | Some r -> drop r; []
     | None -> [])
  | _ -> failwith ("media: " ^ op)

(* a page's (or a worker's, a frame's) operations, and their end *)
let wire (t : Dom_api.t) ~page =
  let owner = new_owner () in
  t.media <- call ~owner ~page;
  t.media_end <- (fun () -> drop_owner owner)
