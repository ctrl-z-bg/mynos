(* tmpfs: a writable filesystem in memory, the first MyNOS service written
   in OCaml. Programs see it as /tmp (the file functions of libmynos route
   /tmp/NAME here as NAME, or DIR/NAME). The files are lost when the
   machine stops.

   Protocol: fs/1 (module Fs, mynos-lib/include/mynos_fs.h), typed IPC:
   the caller of a request is the owner of the descriptors it opens.

   A name may also be a pipe (Fs: o_mkpipe), between programs that run at
   the same time (sh's a | b): its reads and writes are answered when they
   can be. *)

let max_open = 1000

(* a file: its contents are data[0 .. size) *)
type file = { mutable data : Bytes.t; mutable size : int }

(* a pipe: what it holds, in order, and who waits. Open for reading, or for
   writing, as long as a process that lives has a descriptor of that kind *)
type pipe = {
  maker : int;
  mutable held : string list;                 (* the first to be read first *)
  mutable more : string list;                 (* then these, the last first *)
  mutable size : int;
  mutable reads : waiting_read list;          (* the first come first *)
  mutable writes : (int * int * string) list; (* channel, descriptor, data *)
}
and waiting_read = { ch : int; fd : int; max : int; all : bool }

type node = File of file | Pipe of pipe
          | Nowhere                 (* .null: sh's /dev/null *)
          | Dir                     (* its entries: the names that start with its own *)

(* an open file: its owner, its access and position *)
type desc = {
  client : int;
  node : node;
  writable : bool;
  knows : bool;                    (* of pipes *)
  append : bool;
  mutable pos : int;
  mutable last : string;           (* a pipe's: what its last read got *)
}

(* by their whole path from /tmp: "a.txt", "docs", "docs/b.txt" *)
let files : (string, node) Hashtbl.t = Hashtbl.create 16
let descs : (int, desc) Hashtbl.t = Hashtbl.create 16
let next_fd = ref 3
let () = Hashtbl.replace files ".null" Nowhere
let pipes = ref false                        (* there may be some: look *)

(* the directory of a path, "" the first one *)
let parent n = match String.rindex_opt n '/' with Some i -> String.sub n 0 i | None -> ""

let is_dir n = n = "" || Hashtbl.find_opt files n = Some Dir

(* a path that may be made: its parts are names, its directory is there *)
let check_new n =
  if n = "" || String.length n >= 256
     || List.exists (fun p -> p = "" || p = "." || p = "..") (String.split_on_char '/' n)
  then Fs.fail Fs.invalid;
  if not (is_dir (parent n)) then
    Fs.fail (if Hashtbl.mem files (parent n) then Fs.not_dir else Fs.not_found)

let inside dir n = String.starts_with ~prefix:(dir ^ "/") n
let below dir = Hashtbl.fold (fun n f l -> if inside dir n then (n, f) :: l else l) files []

(* the open file fd of the caller *)
let owned me fd =
  match Hashtbl.find_opt descs fd with
  | None -> Fs.fail Fs.not_open
  | Some d when d.client <> me -> Fs.fail Fs.denied
  | Some d -> d

let alive pid = match Mynos.process_info pid with
  | Some { Mynos.alive; _ } -> alive | None -> false

(* the descriptors of processes that ended without closing them (killed),
   and the pipes they made *)
let sweep () =
  let dead = Hashtbl.fold (fun fd d l -> if alive d.client then l else fd :: l) descs [] in
  List.iter (Hashtbl.remove descs) dead;
  let used p = Hashtbl.fold (fun _ d u -> u || d.node == p) descs false in
  let gone = Hashtbl.fold (fun n f l -> match f with
      | Pipe p when not (alive p.maker) && not (used f) -> n :: l
      | _ -> l) files [] in
  List.iter (Hashtbl.remove files) gone;
  let pipe _ n yes = yes || (match n with Pipe _ -> true | _ -> false) in
  pipes := Hashtbl.fold pipe files false || Hashtbl.fold (fun k d -> pipe k d.node) descs false

let new_fd () =
  let rec find n tries =
    if tries > max_open then None
    else if Hashtbl.mem descs n || Hashtbl.mem descs (Fs.pipe_fd + n)
    then find (if n >= max_open then 3 else n + 1) (tries + 1)
    else Some n in
  if Hashtbl.length descs >= max_open - 3 then sweep ();
  match find !next_fd 0 with
  | Some n -> next_fd := (if n >= max_open then 3 else n + 1); Some n
  | None -> None

let do_open me name flags =
  let writable = flags land Fs.o_write <> 0 in
  if is_dir name then Fs.fail Fs.is_dir;
  let node =
    match Hashtbl.find_opt files name with
    | Some (Pipe _) when flags land Fs.o_mkpipe <> 0 -> Fs.fail Fs.exists
    | Some _ when flags land Fs.o_creat <> 0 && flags land Fs.o_excl <> 0 ->
      Fs.fail Fs.exists
    | Some (File f as n) ->
      if writable && flags land Fs.o_trunc <> 0 then f.size <- 0;
      Some n
    | Some p -> Some p
    | None when flags land Fs.o_creat <> 0 ->
      check_new name;
      let f =
        if flags land Fs.o_mkpipe <> 0 then begin
          sweep ();
          pipes := true;
          Pipe { maker = me; held = []; more = []; size = 0; reads = []; writes = [] }
        end else File { data = Bytes.create 256; size = 0 } in
      Hashtbl.replace files name f;
      Some f
    | None -> None in
  match node, new_fd () with
  | None, _ -> Fs.fail Fs.not_found
  | Some _, None -> Fs.fail Fs.too_many
  | Some node, Some fd ->
    let knows = flags land Fs.o_pipe <> 0 in
    let fd = match node with Pipe _ when knows -> Fs.pipe_fd + fd | _ -> fd in
    Hashtbl.replace descs fd
      { client = me; node; writable; knows; append = flags land Fs.o_append <> 0; pos = 0; last = "" };
    fd

(* ---- pipes ---- *)

(* open for reading, or for writing, by a process that lives *)
let opened p writable =
  Hashtbl.fold (fun _ d yes ->
      yes || (d.node == p && d.writable = writable && alive d.client)) descs false

(* an answer sent; false if its program has ended *)
let sent ch s =
  let ok = (try Mynos.send ch s; true with Mynos.Error _ -> false) in
  (try Mynos.free_channel ch with Mynos.Error _ -> ());
  ok

let give_back p s = if s <> "" then (p.held <- s :: p.held; p.size <- p.size + String.length s)

(* up to max bytes taken out *)
let take p max =
  let b = Buffer.create (min max p.size) in
  let rec go () =
    let left = max - Buffer.length b in
    if left > 0 then match p.held with
      | s :: rest when String.length s <= left -> Buffer.add_string b s; p.held <- rest; go ()
      | s :: rest ->
        Buffer.add_string b (String.sub s 0 left);
        p.held <- String.sub s left (String.length s - left) :: rest
      | [] -> if p.more <> [] then (p.held <- List.rev p.more; p.more <- []; go ()) in
  go ();
  p.size <- p.size - Buffer.length b;
  Buffer.contents b

(* who can go on goes on: after anything that changes the pipe *)
let rec serve_pipe node p =
  let again = ref false in
  (* the writes first: they may be what a read waits for *)
  (match p.writes with
   | (ch, _, _) :: rest when not (opened node false) ->
     p.writes <- rest; again := true;
     ignore (sent ch (Fs.error_reply (Fs.error_name Fs.broken_pipe)))
   | (ch, _, data) :: rest when p.size < Fs.pipe_max ->
     p.writes <- rest; again := true;
     p.more <- data :: p.more; p.size <- p.size + String.length data;
     ignore (sent ch (Fs.reply (Fs.Write (0, "")) (String.length data)))
   | _ -> ());
  (match p.reads with
   | r :: rest when (if r.all then p.size >= r.max else p.size > 0)
                 || (p.writes = [] && not (opened node true)) ->
     p.reads <- rest; again := true;
     let s = take p r.max in
     if sent r.ch (Fs.reply (Fs.Read (0, 0)) s) then
       (match Hashtbl.find_opt descs r.fd with Some d -> d.last <- s | None -> ())
     else give_back p s                     (* its program has ended: for the next *)
   | _ -> ());
  if !again then serve_pipe node p

let pipe_read node p d ch fd max =
  let max = Stdlib.max 1 (min max Fs.io_max) in
  p.reads <- p.reads @ [ { ch; fd; max; all = not d.knows } ];
  serve_pipe node p

let pipe_write node p d ch fd data =
  if d.client = p.maker && opened node false then begin
    (* its maker's: never kept waiting (sh writes before it starts the
       program that reads) *)
    p.more <- data :: p.more; p.size <- p.size + String.length data;
    ignore (sent ch (Fs.reply (Fs.Write (0, "")) (String.length data)))
  end else p.writes <- p.writes @ [ (ch, fd, data) ];
  serve_pipe node p

(* what was read last, or its end, not used: the next read gets it *)
let pipe_seek p d offset whence =
  let n = -offset and l = String.length d.last in
  if whence <> 1 || n < 0 || n > l then Fs.fail Fs.invalid;
  give_back p (String.sub d.last (l - n) n);
  d.last <- "";
  0

(* ---- files ---- *)

let do_read d (f : file) max =
  let n = Stdlib.max 0 (min (min max Fs.io_max) (f.size - d.pos)) in
  (* past the end (a seek there): nothing, as on a disk, not an exception *)
  let s = if n = 0 then "" else Bytes.sub_string f.data d.pos n in
  d.pos <- d.pos + n;
  s

let do_write d (f : file) data =
  if not d.writable then Fs.fail Fs.read_only;
  if d.append then d.pos <- f.size;
  let n = String.length data in
  let needed = d.pos + n in
  (* a file is one string: on an i386 at most Sys.max_string_length
     (16 MB), where doubling an 8 MB file raised Invalid_argument (fetch
     died at 8 MB on the Aspire One, round 7): grown up to that, then
     no space *)
  if needed > Sys.max_string_length then Fs.fail Fs.no_space;
  if needed > Bytes.length f.data then begin
    let bigger = Bytes.make (Stdlib.min Sys.max_string_length
                               (Stdlib.max needed (2 * Bytes.length f.data))) '\000' in
    Bytes.blit f.data 0 bigger 0 f.size;
    f.data <- bigger
  end;
  if d.pos > f.size then Bytes.fill f.data f.size (d.pos - f.size) '\000';
  Bytes.blit_string data 0 f.data d.pos n;
  d.pos <- needed;
  if needed > f.size then f.size <- needed;
  n

let do_seek d (f : file) offset whence =
  let base = match whence with
    | 0 -> 0 | 1 -> d.pos | 2 -> f.size | _ -> Fs.fail Fs.invalid in
  if base + offset < 0 then Fs.fail Fs.invalid;
  d.pos <- base + offset;
  d.pos

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (r : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    (* a confined caller (an agent's task): what its namespace shows only
       (mynos-ewyy.4) *)
    Fsguard.guard caller ~service:"tmpfs" r;
    match r with
    | Fs.Open (name, flags) -> do_open me name flags
    | Fs.Close fd ->
      let d = owned me fd in
      Hashtbl.remove descs fd;
      (match d.node with Pipe p -> serve_pipe d.node p | _ -> ())
    | Fs.Read (fd, max) ->
      let d = owned me fd in
      (match d.node with
       | File f -> do_read d f max | Nowhere -> "" | Pipe _ | Dir -> Fs.fail Fs.invalid)
    | Fs.Write (fd, data) ->
      let d = owned me fd in
      (match d.node with
       | File f -> do_write d f data | Nowhere -> String.length data
       | Pipe _ | Dir -> Fs.fail Fs.read_only)
    | Fs.Seek (fd, offset, whence) ->
      let d = owned me fd in
      (match d.node with
       | File f -> do_seek d f offset whence
       | Nowhere | Dir -> 0
       | Pipe p -> let n = pipe_seek p d offset whence in serve_pipe d.node p; n)
    | Fs.List dir ->
      if not (is_dir dir) then Fs.fail (if Hashtbl.mem files dir then Fs.not_dir else Fs.not_found);
      List.sort compare (Hashtbl.fold (fun n f acc ->
          if parent n <> dir then acc
          else match f with
            | File f -> (Filename.basename n, f.size) :: acc
            | Dir -> (Filename.basename n, -1) :: acc
            | Pipe _ | Nowhere -> acc) files [])
    | Fs.Remove name ->
      (* files still open stay readable through their descriptors *)
      (match Hashtbl.find_opt files name with
       | None -> Fs.fail (if name = "" then Fs.is_dir else Fs.not_found)
       | Some Nowhere -> Fs.fail Fs.denied
       | Some Dir -> Fs.fail Fs.is_dir
       | Some _ -> Hashtbl.remove files name)
    | Fs.Rename (name, target) ->
      (match Hashtbl.find_opt files name with
       | None -> Fs.fail (if name = "" then Fs.invalid else Fs.not_found)
       | Some Nowhere -> Fs.fail Fs.denied
       | Some _ when target = name -> ()
       | Some f ->
         check_new target;
         (match f, Hashtbl.find_opt files target with
          | _, Some Nowhere -> Fs.fail Fs.denied
          | Dir, _ when inside name target -> Fs.fail Fs.invalid      (* into itself *)
          | Dir, Some Dir -> if below target <> [] then Fs.fail Fs.not_empty
          | Dir, Some _ -> Fs.fail Fs.not_dir
          | _, Some Dir -> Fs.fail Fs.is_dir
          | _, (Some _ | None) -> ());
         let moved = if f = Dir then below name else [] in
         Hashtbl.remove files name;
         Hashtbl.replace files target f;          (* replaces an existing one *)
         let from = String.length name in
         List.iter (fun (n, _) -> Hashtbl.remove files n) moved;
         List.iter (fun (n, f) ->
             Hashtbl.replace files (target ^ String.sub n from (String.length n - from)) f) moved)
    | Fs.Mkdir name ->
      if is_dir name || Hashtbl.mem files name then Fs.fail Fs.exists;
      check_new name;
      Hashtbl.replace files name Dir
    | Fs.Rmdir name ->
      if name = "" then Fs.fail Fs.denied;
      (match Hashtbl.find_opt files name with
       | None -> Fs.fail Fs.not_found
       | Some Dir -> if below name <> [] then Fs.fail Fs.not_empty else Hashtbl.remove files name
       | Some _ -> Fs.fail Fs.not_dir)
    | Fs.Space ->
      (* in memory: what its files take, and the machine's free memory *)
      let used = Hashtbl.fold (fun _ f acc ->
          acc + ((match f with File f -> f.size | Pipe p -> p.size | Nowhere | Dir -> 0) + 1023) / 1024)
          files 0 in
      let free = try (Mynos.stats ()).Mynos.free_pages * 4 with _ -> 0 in
      (used + free, free)
  }

(* a pipe's reads and writes keep their channel until they are answered;
   the rest is answered at once *)
let request ch msg =
  let caller = Ipc.caller_of_channel ch in
  let pipe fd writable f =
    match Hashtbl.find_opt descs fd with
    | Some ({ node = Pipe p; _ } as d) when d.client = caller.Ipc.pid && d.writable = writable ->
      f d.node p d; true
    | _ -> false in
  let later = !pipes && match Fs.decode msg with
    | Ok (Fs.Protocol.Request (Fs.Read (fd, max))) ->
      pipe fd false (fun n p d -> pipe_read n p d ch fd max)
    | Ok (Fs.Protocol.Request (Fs.Write (fd, data))) ->
      pipe fd true (fun n p d -> pipe_write n p d ch fd data)
    | _ -> false in
  if not later then ignore (sent ch (Fs.answer caller handle msg))

let () =
  Mynos.log "tmpfs: service fs/1, as tmpfs";
  let port = Mynos.register "tmpfs" in
  while true do
    match Mynos.listen port with
    | ch ->
      (* a client that connects and sends nothing must not stop us *)
      (match Mynos.recv ~timeout:1.0 ch with
       | msg -> request ch msg
       | exception Mynos.Error _ -> (try Mynos.free_channel ch with Mynos.Error _ -> ()))
    | exception Mynos.Error _ -> ()
  done
