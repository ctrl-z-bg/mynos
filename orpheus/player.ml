(* Orpheus's playback: a media session of mediad's (module Media) for the
   file playing, its bytes fed by a thread of its own as mediad wants them
   (from where it says: the start, a seek's place; only a window of a long
   media held, choice 13); a video's pictures
   into a ring shared with mediad, at the size the window shows them
   (doc/decisions/media.md, choice 12). *)

let ring_slots = 3

type t = {
  m : Mutex.t;                         (* the feeding's, and a seek's *)
  mutable session : Media.session option;
  mutable path : string;
  mutable gen : int;                   (* the file's feeder: a newer one stops it *)
  mutable error : string;              (* the feed's, or mediad's *)
  mutable info : Media.info option;
  mutable tags : Media.tags option;    (* its title, artist, album, once its headers are read *)
  mutable video : (string * int * int) option;  (* codec, width, height (none: "") *)
  mutable ring : (int * int * Gfx.t) option;    (* the pictures' ring: its size *)
  mutable ring_failed : (int * int) option;
  mutable volume : int;
  mutable want_play : bool;            (* playing, or to play once it can *)
}

let create () =
  { m = Mutex.create (); session = None; path = ""; gen = 0; error = "";
    info = None; tags = None; video = None; ring = None; ring_failed = None; volume = 80; want_play = false }

let message = function
  | Ipc.Remote_error (_, m) | Failure m | Sys_error m -> m
  | Mynos.Error _ -> "no media service (mediad)"
  | e -> Printexc.to_string e

(* the file fed as mediad wants it (Media.follow: from the offsets it
   says, as much as it takes, a seek's or a reader's jump followed), by a
   thread of its own until another file or the end of Orpheus *)
let feeder p s gen path =
  match open_in_bin path with
  | exception e -> Mutex.protect p.m (fun () -> if p.gen = gen then p.error <- message e)
  | ic ->
    Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
        let length = Int64.to_int (In_channel.length ic) in
        try Media.follow s ic ~length ~stop:(fun () -> Mutex.protect p.m (fun () -> p.gen <> gen))
        with e -> Mutex.protect p.m (fun () -> if p.gen = gen then p.error <- message e))

let close p =
  Mutex.protect p.m (fun () ->
      p.gen <- p.gen + 1;
      Option.iter (fun s -> try Media.close s with _ -> ()) p.session;
      p.session <- None; p.info <- None; p.tags <- None; p.video <- None; p.ring <- None; p.ring_failed <- None;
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
        (* (the spectrum asked once now: mediad keeps the sound from its start) *)
        (try ignore (Media.spectrum s) with _ -> ());
        p.want_play <- true;
        (* (asked before its bytes: it plays once they say how) *)
        (try Media.play s with e -> p.error <- message e);
        let gen = p.gen in
        ignore (Thread.create (fun () -> feeder p s gen path) ()))

let session p = Mutex.protect p.m (fun () -> p.session)

let play p =
  Mutex.protect p.m (fun () ->
      p.want_play <- true;
      Option.iter (fun s -> try Media.play s with e -> p.error <- message e) p.session)

let pause p =
  Mutex.protect p.m (fun () ->
      p.want_play <- false;
      Option.iter (fun s -> try Media.pause s with e -> p.error <- message e) p.session)

(* to [t] seconds: mediad wants the bytes from there, the feeder follows *)
let seek p t =
  match session p with
  | None -> ()
  | Some s -> (try ignore (Media.seek s t) with e -> p.error <- message e)

(* stop: paused, at the start *)
let stop p = pause p; seek p 0.

(* the spectrum heard now (32 bands, 0 to 255; none: zeros) *)
let spectrum p =
  match session p with
  | Some s -> (try Media.spectrum s with _ -> "")
  | None -> ""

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
    (if p.tags = None && p.info <> None then try p.tags <- Some (Media.tags s) with _ -> ());
    (* (a duration learned late: an Ogg's, once its end is read) *)
    (match p.info with
     | Some ({ duration = None; _ }) -> (try p.info <- Media.info s with _ -> ())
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
