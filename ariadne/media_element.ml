(* Media elements' resources (the HTML Standard, 4.8.11): each one a
   session of the media service (mediad, protocol media/1), which decodes
   and plays it, opened once the response's head is in (its Content-Type
   the supplied MIME type mediad's sniffing falls back to, as the MIME
   Sniffing Standard's rules for audio and video have it), and a thread of
   its own that fetches its bytes
   (Loader.stream: a Range request, from where mediad says after a seek)
   and feeds them. The element's states and events are the prelude's (its
   HTMLMediaElement): it calls these operations (Dom_api's mediaOpen and the rest) and
   polls each resource's events and status, as WebSockets' are.

   A video's pictures (V1): mediad shows them, each at its time, in a
   ring this side shares with it (Media.vring: a Gfx buffer at the size
   of the element's box); the window blits the one shown (video_ring). *)

(* Gfx's primitives as before the scale (mynos-69ff): Ariadne asks for none,
   and its pages draw much *)
module Gfx = struct include Gfx include Gfx.Raw end

type res = {
  m : Mutex.t;
  cv : Condition.t;
  mutable session : Media.session option; (* from the response's head on *)
  hint : string;                         (* a source's type: no Content-Type *)
  mutable want_play : bool;              (* asked before the session: done then *)
  mutable want_volume : int option;
  mutable want_route : int;              (* a MediaElementAudioSourceNode's (0: none) *)
  events : string list Queue.t;          (* for the prelude, in order *)
  mutable fed : int;                     (* the offset of the next byte fed *)
  mutable restart : int option;          (* a seek's jump: fetch from there *)
  mutable dropped : bool;                (* the element's resource gone: end *)
  mutable meta : bool;                   (* its info told *)
  mutable lengthed : bool;               (* its duration told (an Ogg's: once its end is in) *)
  mutable hold : bool;                   (* preload=metadata's: no more bytes until it plays *)
  owner : int;
  mutable video : (int * int) option;    (* its video's own size, once known *)
  mutable ring : (int * int * Gfx.t) option;  (* the ring mediad shows its pictures in: its size *)
  mutable ring_failed : (int * int) option;   (* a size mediad refused (not asked again) *)
  mutable playing : bool;                (* asked to play (the window ticks faster) *)
  (* the fetch follows mediad (choice 13: room, feed_at): mediad holds a
     window of a long media, says where it wants bytes (a Range from
     there), and the fetch is held while it is full (the HTML Standard's
     suspend). A resource that takes Range requests, or a file's; a live
     stream's and the others' are fed whole, as before *)
  mutable follow : bool;
  mutable length : int;                  (* its length (-1: not known) *)
}

exception Restart
exception Hold
exception No_session of string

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
  match r.session with
  | None -> ()
  | Some session ->
  if not r.meta then
    match Media.info session with
    | Some i ->
      r.meta <- true;
      r.lengthed <- i.duration <> None;
      (* (a video's size first: the element's videoWidth at its
         loadedmetadata) *)
      (match Media.vinfo session with
       | c, w, h when c <> "" && w > 0 && h > 0 ->
         r.video <- Some (w, h);
         push r [ "video"; string_of_int w; string_of_int h ]
       | _ | exception _ -> ());
      let ms = match i.duration with Some d -> string_of_int (int_of_float (d *. 1000.)) | None -> "-1" in
      push r [ "meta"; ms; i.container; i.codec; string_of_int i.rate; string_of_int i.channels ]
    | None -> ()
    | exception _ -> ()
  else if not r.lengthed then
    match Media.info session with
    | Some { duration = Some d; _ } ->
      r.lengthed <- true;
      push r [ "duration"; string_of_int (int_of_float (d *. 1000.)) ]
    | _ | exception _ -> ()

(* the fetch: from [from], the pieces fed as they come (a 200 to a range
   skips to [from]); at its end, all the bytes in, it waits for a seek's
   jump or the end. A network error: told, and the same wait (a seek
   tries again from its place) *)
let piece_size = 32768

(* the session, its type the response's (a file's: its name's), else the
   source's; what was asked of it before, done *)
let open_session r ~url headers =
  let supplied = match List.assoc_opt "content-type" headers with
    | Some t -> String.trim t
    | None -> if Url.scheme_of url = Some "file" then Media.type_of_name url else "" in
  let hint = if supplied <> "" then supplied else r.hint in
  match Media.open_session ~hint () with
  | exception e -> raise (No_session ("no media service: " ^ message e))
  | session ->
    Mutex.protect r.m (fun () ->
        r.session <- Some session;
        (try Option.iter (fun v -> ignore (Media.volume session v)) r.want_volume;
           if r.want_route > 0 then Media.route session r.want_route;
           if r.want_play then Media.play session with _ -> ()))

let accepts_ranges headers =
  match List.assoc_opt "accept-ranges" headers with
  | Some v -> String.lowercase_ascii (String.trim v) = "bytes"
  | None -> false

(* a piece fed where mediad wants it: taken (on); full (held: room
   asked again a moment later, the connection kept: suspend); wanted
   elsewhere (a reader's jump: the fetch from there) *)
let follow_feed r piece =
  let n = String.length piece in
  let rec go () =
    let s, at = Mutex.protect r.m (fun () ->
        if r.dropped then raise Exit;
        if r.restart <> None then raise Restart;
        (Option.get r.session, r.fed)) in
    match Media.feed_at s at piece with
    | off, _ when off = at + n ->
      Mutex.protect r.m (fun () ->
          r.fed <- off;
          Queue.push [ "bytes"; string_of_int r.fed ] r.events)
    | off, _ when off <> at ->
      Mutex.protect r.m (fun () -> if r.restart = None then r.restart <- Some off);
      raise Restart
    | _ ->
      let rec wait () =
        Thread.delay 0.1;
        let s = Mutex.protect r.m (fun () ->
            if r.dropped then raise Exit;
            if r.restart <> None then raise Restart;
            Option.get r.session) in
        match Media.room s ~length:r.length with
        | off, _ when off <> at -> Mutex.protect r.m (fun () -> if r.restart = None then r.restart <- Some off); raise Restart
        | _, room when room >= n -> ()
        | _ -> wait () in
      wait ();
      go () in
  go ()

let run r ~url ~credentials ~referrer ~dest =
  (* (fed in pieces of 32 KB at least: one call of mediad's each) *)
  let pending = Buffer.create piece_size in
  let started = ref 0 in
  (* (a slow stream's bytes, a radio's 8 to 40 KB a second, sent on at
     least every quarter of a second: the element's progress, not stalled) *)
  let flushed = ref (Unix.gettimeofday ()) in
  let flush ?(tell = true) () =
    if Buffer.length pending > 0 then begin
      flushed := Unix.gettimeofday ();
      let piece = Buffer.contents pending in
      Buffer.clear pending;
      Mutex.protect r.m (fun () ->
          if r.dropped then raise Exit;
          if r.restart <> None then raise Restart;
          (* (held once a few pieces are in: a seek's place has its bytes) *)
          if r.hold && r.fed - !started >= 8 * piece_size then raise Hold;
          if not r.follow then Media.feed (Option.get r.session) piece);
      if r.follow then follow_feed r piece
      else Mutex.protect r.m (fun () ->
          r.fed <- r.fed + String.length piece;
          Queue.push [ "bytes"; string_of_int r.fed ] r.events);
      if tell then tell_info r
    end in
  let retries = ref 0 in
  let rec fetch from =
    let skip = ref 0 in
    Buffer.clear pending;
    started := from;
    push r [ "from"; string_of_int from ];
    let outcome =
      try
        Loader.stream ~credentials ?referrer ~dest ~from url
          ~head:(fun _status headers from_ok total ->
              if Option.is_none r.session then open_session r ~url headers;
              (* a live stream (internet radio): from its start, no
                 length, no Range; mediad holds only a window of it *)
              if from = 0 && total = None && Url.scheme_of url <> Some "file"
                 && not (accepts_ranges headers) then
                Option.iter (fun s -> try Media.live s with _ -> ()) r.session;
              skip := if from_ok then 0 else from;
              if from = 0 then Option.iter (fun n -> push r [ "total"; string_of_int n ]) total;
              (* (following mediad: a file's, or a resource with Range) *)
              if from = 0 && not r.follow && (Url.scheme_of url = Some "file" || accepts_ranges headers)
                 && (total <> None || Url.scheme_of url = Some "file") then begin
                r.follow <- true;
                r.length <- Option.value total ~default:(-1);
                Option.iter (fun s -> try ignore (Media.room s ~length:r.length) with _ -> ()) r.session
              end)
          ~write:(fun piece ->
              let n = String.length piece in
              let k = min !skip n in
              skip := !skip - k;
              if k < n then Buffer.add_substring pending piece k (n - k);
              if Buffer.length pending >= piece_size || Unix.gettimeofday () -. !flushed > 0.25 then flush ()
              else if Mutex.protect r.m (fun () -> r.dropped || r.restart <> None || r.hold) then flush ());
        (* (the last piece's info once the end is in: an Ogg's duration) *)
        flush ~tell:false ();
        Mutex.protect r.m (fun () ->
            if r.dropped then raise Exit;
            if r.restart <> None then raise Restart;
            Option.iter Media.end_of_data r.session);
        tell_info r;
        push r [ "loaded" ];
        `Done
      with
      | Restart -> `Done
      | Hold -> `Held
      | Exit -> `Dropped
      | No_session m -> push r [ "neterror"; m ]; `Done
      (* (a connection held long while mediad was full may be closed by
         the server: the fetch again from where it was, a few times) *)
      | Loader.Stream_error _ when r.follow && !retries < 3 && not (Mutex.protect r.m (fun () -> r.dropped)) ->
        incr retries;
        Mutex.protect r.m (fun () -> if r.restart = None then r.restart <- Some r.fed);
        `Retry
      | Loader.Stream_error m -> push r [ "neterror"; m ]; `Done
      | e -> push r [ "neterror"; message e ]; `Done in
    match outcome with
    | `Dropped -> ()
    | `Retry -> Thread.delay 0.5; fetch (Mutex.protect r.m (fun () -> let at = Option.value r.restart ~default:r.fed in r.restart <- None; r.fed <- at; at))
    | `Done when r.follow ->
      (* (all fed, or a jump: mediad asked a moment later where it wants
         bytes, as a seek's search or a reader may) *)
      let rec idle () =
        match Mutex.protect r.m (fun () ->
            if r.dropped then `Stop
            else match r.restart with
              | Some at -> r.restart <- None; r.fed <- at; `At at
              | None -> `Ask r.session) with
        | `Stop -> ()
        | `At at -> fetch at
        | `Ask s ->
          let want = match s with
            | Some s -> (try (match Media.room s ~length:r.length with
                | off, room when room > 0 && off <> r.fed && (r.length < 0 || off < r.length) -> Some off
                | _ -> None) with _ -> None)
            | None -> None in
          match want with
          | Some off -> Mutex.protect r.m (fun () -> r.fed <- off); fetch off
          | None -> Thread.delay 0.2; idle () in
      idle ()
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
  Option.iter (fun s -> try Media.close s with _ -> ()) r.session

(* a MediaSource's resource (Media Source Extensions, V2): no bytes
   fetched, its session attached to the page's MediaSource (mediad's,
   mse/1: the page's script appends to it); open until dropped *)
let run_attached r attach =
  (match Media.open_session ~hint:"" () with
   | exception e -> push r [ "neterror"; "no media service: " ^ message e ]
   | session ->
     match attach session with
     | exception e -> push r [ "neterror"; message e ]; (try Media.close session with _ -> ())
     | () ->
       Mutex.protect r.m (fun () ->
           r.session <- Some session;
           (try Option.iter (fun v -> ignore (Media.volume session v)) r.want_volume;
              if r.want_route > 0 then Media.route session r.want_route;
              if r.want_play then Media.play session with _ -> ())));
  Mutex.protect r.m (fun () -> while not r.dropped do Condition.wait r.cv r.m done);
  Option.iter (fun s -> try Media.close s with _ -> ()) r.session

let find id = Mutex.protect ress_lock (fun () -> Hashtbl.find_opt ress (int_of_string id))

let drop r =
  Mutex.protect r.m (fun () -> r.dropped <- true; Condition.broadcast r.cv);
  (* its sound ends at once; the thread closes the session *)
  Option.iter (fun s -> try Media.pause s with _ -> ()) (Mutex.protect r.m (fun () -> r.session))

(* the page gone: its resources end *)
let drop_owner owner =
  let l = Mutex.protect ress_lock (fun () ->
      let l = Hashtbl.fold (fun id r acc -> if r.owner = owner then (id, r) :: acc else acc) ress [] in
      List.iter (fun (id, _) -> Hashtbl.remove ress id) l; l) in
  List.iter (fun (_, r) -> drop r) l

let state_code = function
  | Media.Idle -> "0", "" | Media.Playing -> "1", "" | Media.Paused -> "2", "" | Media.Ended -> "3", ""
  | Media.Failed m -> "4", m | Media.Seeking -> "5", ""

(* an operation on the session, or (none yet) what it does to it then *)
let with_session r later now =
  Mutex.protect r.m (fun () ->
      match r.session with
      | Some s -> (try now s with _ -> ())
      | None -> later ())

(* the videos decoded in hardware here (mediad's hw_video: the drivers'
   caps), asked again after a minute (a driver started since); an older
   mediad, or none: software only *)
let hw_video = ref (neg_infinity, [])
let hw_video_now () =
  let t = Unix.gettimeofday () in
  if t -. fst !hw_video > 60. then
    hw_video := t, (try List.concat_map (fun (c, w, h, p, r) -> [ c; string_of_int w; string_of_int h; string_of_int p; string_of_int r ])
                            (Media.hw_video ()) with _ -> []);
  snd !hw_video

(* the prelude's operations: [owner] the page's *)
let call ~owner ~page op args =
  match op, args with
  (* canPlayType's answer: mediad's (none: "") *)
  | "mediaCanPlay", [ ty ] -> [ (try Media.can_play ty with _ -> "") ]
  (* mediaCapabilities' smooth and powerEfficient: codec, width, height,
     profiles, rate, for each video decoded in hardware *)
  | "mediaHwVideo", [] -> hw_video_now ()
  (* a resource: its id (its session once its head is in; no media
     service: a network error, then) *)
  | "mediaOpen", [ url; hint; credentials; video ] ->
    let r = { m = Mutex.create (); cv = Condition.create (); session = None; hint; want_play = false;
              want_volume = None; want_route = 0; events = Queue.create (); fed = 0;
              restart = None; dropped = false; meta = false; lengthed = false; hold = false; owner;
              video = None; ring = None; ring_failed = None; playing = false; follow = false; length = -1 } in
    let id = Mutex.protect ress_lock (fun () -> incr next_id; Hashtbl.replace ress !next_id r; !next_id) in
    let dest = if video = "1" then Loader.Video else Loader.Audio in
    Loader.spawn "media" (fun () -> run r ~url ~credentials:(credentials = "1") ~referrer:(Some page) ~dest);
    [ string_of_int id ]
  (* a MediaSource's: its session attached to mediad's MediaSource [source] *)
  | "mediaOpenMse", [ source; _video ] ->
    let r = { m = Mutex.create (); cv = Condition.create (); session = None; hint = ""; want_play = false;
              want_volume = None; want_route = 0; events = Queue.create (); fed = 0;
              restart = None; dropped = false; meta = false; lengthed = true; hold = false; owner;
              video = None; ring = None; ring_failed = None; playing = false; follow = false; length = -1 } in
    let id = Mutex.protect ress_lock (fun () -> incr next_id; Hashtbl.replace ress !next_id r; !next_id) in
    Loader.spawn "media" (fun () -> run_attached r (fun s -> Media.mse_attach s (int_of_string source)));
    [ string_of_int id ]
  (* a call's received video (a MediaStream's remote video track): its
     session attached to rtcd's stream [token], live *)
  | "mediaOpenRtc", [ token ] ->
    let r = { m = Mutex.create (); cv = Condition.create (); session = None; hint = ""; want_play = false;
              want_volume = None; want_route = 0; events = Queue.create (); fed = 0;
              restart = None; dropped = false; meta = false; lengthed = true; hold = false; owner;
              video = None; ring = None; ring_failed = None; playing = false; follow = false; length = -1 } in
    let id = Mutex.protect ress_lock (fun () -> incr next_id; Hashtbl.replace ress !next_id r; !next_id) in
    Loader.spawn "media" (fun () -> run_attached r (fun s -> Media.rtc_attach s (int_of_string token)));
    [ string_of_int id ]
  (* the camera's pictures (getUserMedia's video track, the page
     allowed): its session attached to the camera, live *)
  | "mediaOpenCam", [] ->
    let r = { m = Mutex.create (); cv = Condition.create (); session = None; hint = ""; want_play = false;
              want_volume = None; want_route = 0; events = Queue.create (); fed = 0;
              restart = None; dropped = false; meta = false; lengthed = true; hold = false; owner;
              video = None; ring = None; ring_failed = None; playing = false; follow = false; length = -1 } in
    let id = Mutex.protect ress_lock (fun () -> incr next_id; Hashtbl.replace ress !next_id r; !next_id) in
    Loader.spawn "media" (fun () -> run_attached r Media.camera_attach);
    [ string_of_int id ]
  (* a video's pictures shown and dropped (its ring's header, mediad's) *)
  | "mediaQuality", [ id ] ->
    (match find id with
     | Some { ring = Some (_, _, g); _ } ->
       let w = g.Gfx.width in
       [ string_of_int (Gfx.get g (4 mod w) (4 / w)); string_of_int (Gfx.get g (5 mod w) (5 / w)) ]
     | _ -> [ "0"; "0" ])
  | "mediaHold", [ id; on ] ->
    Option.iter (fun r -> Mutex.protect r.m (fun () -> r.hold <- on = "1"; Condition.broadcast r.cv)) (find id); []
  (* a user who lets pages play sound before they are used *)
  | "mediaAutoplay", [] -> [ (if Sys.getenv_opt "ARIADNE_AUTOPLAY" <> None then "1" else "0") ]
  | "mediaPlay", [ id ] ->
    Option.iter (fun r -> r.playing <- true; with_session r (fun () -> r.want_play <- true) Media.play) (find id); []
  | "mediaPause", [ id ] ->
    Option.iter (fun r -> r.playing <- false; with_session r (fun () -> r.want_play <- false) Media.pause) (find id); []
  | "mediaVolume", [ id; level ] ->
    let v = int_of_string level in
    Option.iter (fun r -> with_session r (fun () -> r.want_volume <- Some v) (fun s -> ignore (Media.volume s v))) (find id); []
  (* the element's sound into a page's Web Audio graph (its
     MediaElementAudioSourceNode, mediad's node: the session's owner routes
     it), now and for the session to come *)
  | "mediaRoute", [ id; node ] ->
    let n = int_of_string node in
    Option.iter (fun r -> with_session r (fun () -> r.want_route <- n) (fun s -> r.want_route <- n; Media.route s n)) (find id); []
  (* a seek (ms): mediad's place; its bytes fetched from where it says *)
  | "mediaSeek", [ id; ms ] ->
    (match find id with
     | Some r ->
       Mutex.protect r.m (fun () ->
           match Option.get r.session with
           | exception _ -> ()
           | session ->
           match Media.seek session (float_of_string ms /. 1000.) with
           | off when off <> r.fed -> r.restart <- Some off; Condition.broadcast r.cv
           | _ -> ()
           | exception _ -> ());
       []
     | None -> [])
  (* its events since, then its status: state (mediad's), time (ms), error *)
  | "mediaPoll", [ id ] ->
    (match find id with
     | Some r ->
       (* (the info, once mediad has it: the last piece's may come after
          the fetch has ended; an Ogg's duration after its end is in) *)
       if not (r.meta && r.lengthed) then tell_info r;
       (* (the pictures' own size changed: a call's video, another
          layer's; the ring's header says it) *)
       (match r.ring, r.video with
        | Some (_, _, g), Some (vw, vh) ->
          let w = g.Gfx.width in
          let pw = Gfx.get g (6 mod w) (6 / w) land 0xFFFFFF and ph = Gfx.get g (7 mod w) (7 / w) land 0xFFFFFF in
          if pw > 0 && ph > 0 && pw <= 8192 && ph <= 8192 && (pw <> vw || ph <> vh) then begin
            r.video <- Some (pw, ph);
            push r [ "video"; string_of_int pw; string_of_int ph ]
          end
        | _ -> ());
       let evs = Mutex.protect r.m (fun () -> let l = List.of_seq (Queue.to_seq r.events) in Queue.clear r.events; l) in
       let st = match Option.map Media.status (Mutex.protect r.m (fun () -> r.session)) with
         | None -> [ "status"; "0"; "0"; "" ]
         | Some (st, t) ->
           (match st with Media.Ended | Media.Failed _ -> r.playing <- false | _ -> ());
           let c, e = state_code st in [ "status"; c; string_of_int (int_of_float (t *. 1000.)); e ]
         | exception e -> [ "status"; "4"; "0"; message e ] in
       List.concat evs @ st
     | None -> [])
  | "mediaDrop", [ id ] ->
    (match Mutex.protect ress_lock (fun () ->
         let r = Hashtbl.find_opt ress (int_of_string id) in Hashtbl.remove ress (int_of_string id); r) with
     | Some r -> drop r; []
     | None -> [])
  | _ -> failwith ("media: " ^ op)

(* ---- video (V1) ---- *)

let ring_slots = 3

(* a video's ring at w x h (the size its box is drawn at), mediad told
   to show its pictures there: made (or made again, the box resized) as
   the window asks; None until its video is known *)
(* (the window's trace, ARIADNE_DEBUG's) *)
let log = ref (fun (_ : string) -> ())

let video_ring id ~w ~h =
  match find id with
  | None -> !log (Printf.sprintf "video_ring %s: no resource" id); None
  | Some r ->
    match r.ring with
    | Some (rw, rh, g) when rw = w && rh = h -> Some g
    | old ->
      if r.video = None || w < 1 || h < 1 || w > 4096 || h > 4096 || r.ring_failed = Some (w, h) then
        Option.map (fun (_, _, g) -> g) old
      else
        match Mutex.protect r.m (fun () -> r.session) with
        | None -> None
        | Some s ->
          let g = Gfx.create w (Media.vring_rows w + ring_slots * h) in
          (match Media.vring s g ~width:w ~height:h ~slots:ring_slots with
           | () -> !log (Printf.sprintf "video_ring %s: %dx%d" id w h); r.ring <- Some (w, h, g); Some g
           | exception e ->
             !log (Printf.sprintf "video_ring %s: %dx%d refused: %s" id w h (message e));
             r.ring_failed <- Some (w, h); Option.map (fun (_, _, g) -> g) old)

(* a ring's picture shown: its sequence number (0: none yet), its slot *)
let ring_word g w i = Gfx.get g (i mod w) (i / w)
let shown g =
  let w = g.Gfx.width in
  (ring_word g w 0, ring_word g w 1)

(* the pictures shown, all videos': the window draws again when it
   changes; and whether one plays (the window ticks faster) *)
let video_seq () =
  Mutex.protect ress_lock (fun () ->
      Hashtbl.fold (fun _ r acc -> match r.ring with Some (_, _, g) -> acc + fst (shown g) | None -> acc) ress 0)
let videos_playing () =
  Mutex.protect ress_lock (fun () -> Hashtbl.fold (fun _ r acc -> acc || (r.playing && r.ring <> None)) ress false)

(* a page's (or a worker's, a frame's) operations, and their end *)
let wire (t : Dom_api.t) ~page =
  let owner = new_owner () in
  t.media <- call ~owner ~page;
  t.media_end <- (fun () -> drop_owner owner);
  t.media_playing <- (fun () -> Mutex.protect ress_lock (fun () -> Hashtbl.fold (fun _ r acc -> acc || (r.owner = owner && r.playing)) ress false))
