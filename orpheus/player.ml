(* Orpheus's playback: a media session of mediad's (module Media) for the
   file playing, its bytes fed by a thread of its own, in pieces, from
   where mediad says (the start, or a seek's place); a video's pictures
   into a ring shared with mediad, at the size the window shows them
   (doc/decisions/media.md, choice 12). *)

let piece = 65536
let ring_slots = 3

type t = {
  m : Mutex.t;                         (* the feeding's, and a seek's *)
  mutable session : Media.session option;
  mutable path : string;
  mutable gen : int;                   (* the feed running: a newer one stops it *)
  mutable fed_all : bool;              (* its bytes all in (end of data told) *)
  mutable error : string;              (* the feed's, or mediad's *)
  mutable info : Media.info option;
  mutable video : (string * int * int) option;  (* codec, width, height (none: "") *)
  mutable ring : (int * int * Gfx.t) option;    (* the pictures' ring: its size *)
  mutable ring_failed : (int * int) option;
  mutable volume : int;
  mutable want_play : bool;            (* playing, or to play once it can *)
}

let create () =
  { m = Mutex.create (); session = None; path = ""; gen = 0; fed_all = false; error = "";
    info = None; video = None; ring = None; ring_failed = None; volume = 80; want_play = false }

let message = function
  | Ipc.Remote_error (_, m) | Failure m | Sys_error m -> m
  | Mynos.Error _ -> "no media service (mediad)"
  | e -> Printexc.to_string e

(* the file's bytes from [from], fed while this feed is the current one;
   at its end, the end of data told. Each piece fed under the lock, so
   that a seek's reset never meets a piece of an older feed *)
let feeder p s gen path from =
  match open_in_bin path with
  | exception e -> Mutex.protect p.m (fun () -> if p.gen = gen then p.error <- message e)
  | ic ->
    Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
        seek_in ic from;
        let buf = Bytes.create piece in
        let first = ref true in
        let rec loop () =
          let n = input ic buf 0 piece in
          let go = Mutex.protect p.m (fun () ->
              if p.gen <> gen then false
              else if n = 0 then begin
                (try Media.end_of_data s with e -> p.error <- message e);
                p.fed_all <- true; false
              end else
                match Media.feed s (Bytes.sub_string buf 0 n) with
                | () ->
                  (* (it plays once its first bytes are in) *)
                  if !first && p.want_play then (try Media.play s with _ -> ());
                  first := false;
                  true
                | exception e -> p.error <- message e; false) in
          if go then loop () in
        loop ())

let start_feed p s from =
  p.gen <- p.gen + 1;
  p.fed_all <- false;
  let gen = p.gen and path = p.path in
  ignore (Thread.create (fun () -> feeder p s gen path from) ())

let close p =
  Mutex.protect p.m (fun () ->
      p.gen <- p.gen + 1;
      Option.iter (fun s -> try Media.close s with _ -> ()) p.session;
      p.session <- None; p.info <- None; p.video <- None; p.ring <- None; p.ring_failed <- None;
      p.error <- ""; p.want_play <- false)

(* a file, played from its start *)
let open_file p path =
  close p;
  Mutex.protect p.m (fun () ->
      p.path <- path;
      match Media.open_session ~hint:(Media.type_of_name path) () with
      | exception e -> p.error <- message e
      | s ->
        p.session <- Some s;
        (try ignore (Media.volume s p.volume) with _ -> ());
        p.want_play <- true;
        start_feed p s 0)

let session p = Mutex.protect p.m (fun () -> p.session)

let play p =
  Mutex.protect p.m (fun () ->
      p.want_play <- true;
      Option.iter (fun s -> try Media.play s with e -> p.error <- message e) p.session)

let pause p =
  Mutex.protect p.m (fun () ->
      p.want_play <- false;
      Option.iter (fun s -> try Media.pause s with e -> p.error <- message e) p.session)

(* to [t] seconds: mediad says where its bytes are to be fed from; a place
   other than where the feed is, a new feed from there *)
let seek p t =
  Mutex.protect p.m (fun () ->
      match p.session with
      | None -> ()
      | Some s ->
        match Media.seek s t with
        | off -> start_feed p s off
        | exception e -> p.error <- message e)

(* stop: paused, at the start *)
let stop p = pause p; seek p 0.

let set_volume p v =
  p.volume <- v;
  Option.iter (fun s -> try ignore (Media.volume s v) with _ -> ()) (session p)

(* its state now: (state, position, duration) *)
let status p =
  match session p with
  | None -> None
  | Some s ->
    (if p.info = None then try p.info <- Media.info s with _ -> ());
    (if p.video = None && p.info <> None then try p.video <- Some (Media.vinfo s) with _ -> ());
    (* (a duration learned late: an Ogg's, once its end is in) *)
    (match p.info with
     | Some ({ duration = None; _ }) when p.fed_all -> (try p.info <- Media.info s with _ -> ())
     | _ -> ());
    match Media.status s with
    | st, t -> Some (st, t, Option.bind p.info (fun i -> i.Media.duration))
    | exception e -> Some (Media.Failed (message e), 0., None)

(* the video's ring at the size the window shows it (made again when that
   changes); its picture shown: the ring and the row of its slot, or None
   before the first *)
let picture p ~w ~h =
  match p.video, session p with
  | Some (c, _, _), Some s when c <> "" && w > 0 && h > 0 && w <= 4096 && h <= 4096 ->
    let ring = match p.ring with
      | Some (rw, rh, g) when rw = w && rh = h -> Some g
      | old when p.ring_failed = Some (w, h) -> Option.map (fun (_, _, g) -> g) old
      | old ->
        let g = Gfx.create w (Media.vring_rows w + ring_slots * h) in
        (match Media.vring s g ~width:w ~height:h ~slots:ring_slots with
         | () -> p.ring <- Some (w, h, g); Some g
         | exception _ -> p.ring_failed <- Some (w, h); Option.map (fun (_, _, g) -> g) old) in
    Option.bind ring (fun g ->
        let word i = Gfx.get g (i mod g.Gfx.width) (i / g.Gfx.width) in
        let seq = word 0 and slot = word 1 in
        let rw = g.Gfx.width in
        let rh = (g.Gfx.height - Media.vring_rows rw) / ring_slots in
        if seq > 0 && slot >= 0 && slot < ring_slots then Some (g, Media.vring_rows rw + slot * rh, rw, rh, seq)
        else None)
  | _ -> None
