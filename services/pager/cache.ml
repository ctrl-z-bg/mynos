(* pagerd's cache: files' pages in frames of its own, which the processes that
   map those files map too (doc/decisions/pager.md, "Pages shared between
   processes"). A page here is a number: our memory's, as the kernel's calls
   want it. *)

external alloc : int -> int = "caml_mynos_cache_alloc"
external region : int -> int -> int -> int -> int -> int = "caml_mynos_cache_region"
external fresh : int -> unit = "caml_mynos_cache_fresh"
external share : int -> int -> int -> int array -> bool -> int = "caml_mynos_cache_share"
external copy : int -> string = "caml_mynos_cache_copy"
external seen : int -> int -> int -> int = "caml_mynos_cache_seen"
external revoke : int -> int -> int -> int -> int = "caml_mynos_cache_revoke"
external refs : int -> int = "caml_mynos_cache_refs"
external identity : Unix.file_descr -> (string * int * int) option = "caml_mynos_cache_identity"
external blit : string -> int -> int -> int -> int -> unit = "caml_mynos_cache_blit"
external adopt : string -> int -> bool -> Unix.file_descr = "caml_mynos_cache_adopt"
external lent : Unix.file_descr -> bool -> int * bool = "caml_mynos_cache_lent"
external bytes_at : int -> int -> Pager.mapping = "caml_mynos_pager_bytes"

(* a page of the cache: where it is, who maps it (process, page there, its
   token there), whether it was written since it was last in its file *)
type page = {
  src : int;
  mutable maps : (int * int * int) list;
  mutable dirty : bool;
}

(* ---- the frames: pieces of 64 pages, their free pages ---- *)

let piece = 64
let free : int list ref = ref []

(* (its bytes are whatever was there: the caller fills it) *)
let take () =
  match !free with
  | p :: rest -> free := rest; p
  | [] ->
    let first = alloc piece in
    free := List.init (piece - 1) (fun i -> first + 1 + i);
    first

(* a frame nobody maps any more is used again; one that somebody still does
   (a copy a fork made that we do not know of) is left to them *)
let give_back src =
  if refs src > 1 then fresh src;
  free := src :: !free

(* ---- the objects: what is mapped ---- *)

type source =
  | File of { path : string; mutable size : int; mutable fd : Unix.file_descr option; mutable writable : bool }
  | Memory                                  (* no file: a family's shared memory *)

(* service's pid, file, version: neither number is used twice while that
   process runs. None: the service does not say, and nothing is kept once
   the last mapping goes *)
type key = (int * int * int) option

type obj = {
  mutable key : key;
  source : source;
  pages : (int, page) Hashtbl.t;            (* by their place in the file *)
  mutable users : int;                      (* regions that map it *)
  mutable held : bool;                      (* by somebody who shares it: its
                                               service sends to us who reads and
                                               writes it ("One file, written and
                                               mapped", pager.md) *)
}

let objects : (int * int * int, obj) Hashtbl.t = Hashtbl.create 16

(* the clock's order: the pages of files, all objects' *)
let ring : (obj * int) Queue.t = Queue.create ()
let count = ref 0                            (* frames in use *)

let key_of fd =
  match identity fd with
  | None -> None
  | Some (service, file, version) ->
    List.find_map (fun (n, _, pid) -> if n = service then Some (pid, file, version) else None)
      (Mynos.registered ())

(* o's file, written by us just now: another version of the same file of the
   same service (nobody else is asked) *)
let version_of o fd = match o.key with
  | Some (pid, _, _) -> (match identity fd with Some (_, file, version) -> Some (pid, file, version) | None -> None)
  | None -> None

let forget_key o = match o.key with
  | Some k when (match Hashtbl.find_opt objects k with Some x -> x == o | None -> false) ->
    Hashtbl.remove objects k
  | _ -> ()

let rename o key =
  forget_key o;
  o.key <- key;
  Option.iter (fun k -> Hashtbl.replace objects k o) key

(* ---- reading and writing the file ---- *)

let read_page (view : Pager.mapping) fd pos size =
  let n = max 0 (min 4096 (size - pos)) in
  let rec go o =
    if o < n then
      match Unix.read_bigarray fd view o (n - o) with 0 -> o | k -> go (o + k)
    else o in
  let got = go 0 in
  if got < 4096 then Bigarray.Array1.fill (Bigarray.Array1.sub view got (4096 - got)) 0

(* the file's size as it is now: a program may write past the end of a file
   that is mapped, and then use what it wrote there (SQLite's -shm file).
   Longer: what the last page had after the old end is read, or its zeros
   would go over it in the file. Shorter: zeros after the new one *)
let look_size o =
  match o.source with
  | File ({ fd = Some fd; _ } as f) ->
    let old = f.size and now = (Unix.fstat fd).Unix.st_size in
    if now > old && old land 4095 <> 0 then
      Option.iter (fun p ->
          let at = old land 4095 in
          let n = min (4096 - at) (now - old) in
          let view = bytes_at p.src 1 in
          ignore (Unix.lseek fd old Unix.SEEK_SET);
          let rec go k = if k < n then match Unix.read_bigarray fd view (at + k) (n - k) with 0 -> () | m -> go (k + m) in
          go 0) (Hashtbl.find_opt o.pages (old / 4096));
    if now < old then
      Hashtbl.iter (fun place p ->
          let at = max 0 (now - place * 4096) in
          if at < 4096 then Bigarray.Array1.fill (Bigarray.Array1.sub (bytes_at p.src 1) at (4096 - at)) 0) o.pages;
    f.size <- now
  | _ -> ()

(* the place's page, read if it is not here, with those just after it: a
   request to a file service brings 16 KB as soon as 4 *)
let ahead = 4

let add o place =
  let p = { src = take (); maps = []; dirty = false } in
  incr count;
  Hashtbl.replace o.pages place p;
  Queue.add (o, place) ring;
  p

let load o place =
  (match o.source with
   | File { size; fd = Some _; _ } when place > (size - 1) / 4096 -> look_size o
   | _ -> ());
  match o.source with
  | Memory ->
    let p = add o place in
    fresh p.src
  | File { fd = None; _ } -> raise Not_found
  | File { fd = Some fd; size; _ } ->
    let last = (size - 1) / 4096 in
    if place > last then raise Not_found;
    let rec span n = if n < ahead && place + n <= last && not (Hashtbl.mem o.pages (place + n)) then span (n + 1) else n in
    let n = span 1 in
    ignore (Unix.lseek fd (place * 4096) Unix.SEEK_SET);
    for i = 0 to n - 1 do
      let p = add o (place + i) in
      try read_page (bytes_at p.src 1) fd ((place + i) * 4096) size
      with e -> Hashtbl.remove o.pages (place + i); decr count; give_back p.src; raise e
    done

(* a page written since, put in its file *)
let written = ref 0
let write_back o place p =
  match o.source with
  | File { fd = Some fd; size; writable = true; _ } ->
    let n = min 4096 (size - place * 4096) in
    let view = bytes_at p.src 1 in
    ignore (Unix.lseek fd (place * 4096) Unix.SEEK_SET);
    let rec go k = if k < n then go (k + Unix.write_bigarray fd view k (n - k)) in
    go 0;
    p.dirty <- false;
    incr written;
    (* the file is another version by our own hand: the one we have *)
    rename o (version_of o fd)
  | _ -> ()

(* what the processors know of a page's uses: whether it was used since the
   last look, and written. Who does not map it any more (unmapped, ended, or
   with a copy of its own) goes; of a file mapped shared it may have written
   the page, and nobody can tell now: taken as written *)
let look o p =
  let used = ref false in
  let shared = match o.source with File f -> f.writable | Memory -> false in
  p.maps <- List.filter (fun (pid, page, _) ->
      let b = seen pid page p.src in
      if b land 4 <> 0 || (b = 0 && shared) then p.dirty <- true;
      if b land 2 <> 0 then used := true;
      b <> 0) p.maps;
  !used

(* ---- the budget: a page given up ---- *)

(* the clock: true if one went *)
let evict_one () =
  let rec go tries =
    tries > 0 &&
    match Queue.take_opt ring with
    | None -> false
    | Some (o, place) ->
      match Hashtbl.find_opt o.pages place with
      | None -> go tries                    (* gone already *)
      | Some p ->
        let keep () = Queue.add (o, place) ring; go (tries - 1) in
        if o.source = Memory || look o p then keep ()
        else if refs p.src > 1 + List.length p.maps then keep ()     (* somebody we do not know *)
        else begin
          List.iter (fun (pid, page, token) ->
              if revoke pid page p.src token land 4 <> 0 then p.dirty <- true) p.maps;
          if p.dirty then (try write_back o place p with _ -> ());
          Hashtbl.remove o.pages place;
          decr count;
          give_back p.src;
          if o.users = 0 && Hashtbl.length o.pages = 0 then forget_key o;
          true
        end in
  go (2 * Queue.length ring)

(* ---- objects opened and left ---- *)

(* somebody wrote the file and did not come to us (a program built before
   that): its pages here that nobody has written, read again *)
let refresh o =
  match o.source with
  | File { fd = Some fd; _ } ->
    look_size o;
    let size = match o.source with File f -> f.size | Memory -> 0 in
    Hashtbl.iter (fun place p ->
        ignore (look o p);
        if not p.dirty then begin
          ignore (Unix.lseek fd (place * 4096) Unix.SEEK_SET);
          read_page (bytes_at p.src 1) fd (place * 4096) size
        end) o.pages
  | _ -> ()

let live key =
  match key with
  | Some (pid, file, _) ->
    Hashtbl.fold (fun (q, f, _) o found -> match o.source with
        | File _ when o.held && q = pid && f = file && o.users > 0 -> Some o
        | _ -> found) objects None
  | None -> None

(* its service told that the file is shared in memory, or not a service that
   understands *)
let hold o = match o.source with
  | File { fd = Some fd; _ } when o.key <> None ->
    (match lent fd true with
     | _ -> o.held <- true
     | exception _ -> ())
  | _ -> ()

(* fd: the file open, ours to close. shared: mapped by who sees the others'
   changes *)
let of_fd path fd ~writable ~shared =
  let key = try key_of fd with _ -> None in
  (* memory shared through a file (shm_open): one that is mapped so already is
     the same whatever its version, or two who share it would not *)
  let live = if shared then live key else None in
  match (if live <> None then live else Option.bind key (Hashtbl.find_opt objects)) with
  | Some ({ source = File f; _ } as o) ->
    (match f.fd with
     | Some old when writable && not f.writable ->
       (* (held by the new one before the old goes) *)
       f.fd <- Some fd; f.writable <- true;
       if o.held then hold o;
       Unix.close old
     | Some _ -> Unix.close fd
     | None -> f.fd <- Some fd; f.writable <- writable);
    o.users <- o.users + 1;
    if live <> None then (if o.key <> key then (refresh o; rename o key) else look_size o)
    else if shared && not o.held then hold o;
    o
  | _ ->
    let size = (Unix.fstat fd).Unix.st_size in
    let o = { key; source = File { path; size; fd = Some fd; writable }; pages = Hashtbl.create 64; users = 1; held = false } in
    Option.iter (fun k -> Hashtbl.replace objects k o) key;
    if shared then hold o;
    o

let of_file path ~writable ~shared =
  of_fd path (Unix.openfile path (if writable then [ Unix.O_RDWR ] else [ Unix.O_RDONLY ]) 0) ~writable ~shared

(* ---- a file that is mapped, read and written by who has it open: fd, a
   descriptor of theirs ---- *)

let size_now o = match o.source with File f -> f.size | Memory -> 0

let read_at o fd pos most =
  if pos + most > size_now o then look_size o;
  let last = min (pos + most) (size_now o) in
  let b = Buffer.create (max 0 (last - pos)) in
  let rec go at =
    if at < last then begin
      let place = at / 4096 and off = at land 4095 in
      match Hashtbl.find_opt o.pages place with
      | Some p ->
        let n = min (4096 - off) (last - at) in
        Buffer.add_substring b (copy p.src) off n;
        go (at + n)
      | None ->
        (* (what is not here, as far as it goes: the file's) *)
        let rec span e = if e < last && not (Hashtbl.mem o.pages (e / 4096)) then span ((e / 4096 + 1) * 4096) else min e last in
        let n = span at - at in
        let bytes = Bytes.make n '\000' in
        ignore (Unix.lseek fd at Unix.SEEK_SET);
        let rec fill k = if k < n then match Unix.read fd bytes k (n - k) with 0 -> () | m -> fill (k + m) in
        fill 0;
        Buffer.add_bytes b bytes;
        go (at + n)
    end in
  go pos;
  Buffer.contents b

(* the file first, then the pages: a page given up in between is read from
   there. (Under pagerd's lock: nobody's page goes to the file meanwhile) *)
let write_at o fd pos data =
  let pos = if pos < 0 then (Unix.fstat fd).Unix.st_size else pos in
  let n = String.length data in
  ignore (Unix.lseek fd pos Unix.SEEK_SET);
  let rec go k = if k < n then go (k + Unix.write_substring fd data k (n - k)) in
  go 0;
  if pos + n > size_now o then look_size o;
  let rec pages at =
    if at < pos + n then begin
      let place = at / 4096 and off = at land 4095 in
      let m = min (4096 - off) (pos + n - at) in
      (match Hashtbl.find_opt o.pages place with
       | Some p -> blit data (at - pos) p.src off m
       | None -> ());
      pages (at + m)
    end in
  pages pos;
  rename o (version_of o fd);
  pos + n

let cut o fd size =
  Unix.ftruncate fd size;
  look_size o;
  rename o (version_of o fd)

let memory () = { key = None; source = Memory; pages = Hashtbl.create 16; users = 1; held = false }

let size o = match o.source with File f -> f.size | Memory -> max_int

let sync o =
  Hashtbl.iter (fun place p ->
      ignore (look o p);
      if p.dirty then write_back o place p) (Hashtbl.copy o.pages)

(* memfd_create's file: gone with its last descriptor, ours may be that *)
let unnamed o = match o.source with
  | File f -> String.starts_with ~prefix:"/tmp/.memfd-" f.path
  | Memory -> false

(* a region of it less. The last: the file closed (fatfs neither removes nor
   replaces one that is open), its pages kept for the next who maps it, if
   its service tells one version from another *)
let leave o =
  o.users <- o.users - 1;
  if o.users = 0 then begin
    o.held <- false;                       (* (its descriptor closed, below) *)
    if unnamed o then (forget_key o; o.key <- None);
    (match o.source with
     | File f -> Option.iter (fun fd -> try Unix.close fd with _ -> ()) f.fd; f.fd <- None; f.writable <- false
     | Memory -> ());
    if o.key = None then begin
      Hashtbl.iter (fun _ p -> decr count; give_back p.src) o.pages;
      Hashtbl.reset o.pages
    end
  end
