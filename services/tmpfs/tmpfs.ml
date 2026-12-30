(* tmpfs: a writable filesystem in memory, the first MyNOS service written
   in OCaml. Programs see it as /tmp (the file functions of libmynos route
   /tmp/NAME here as NAME, or DIR/NAME). The files are lost when the
   machine stops.

   Protocol: fs/1 (module Fs, mynos-lib/include/mynos_fs.h), typed IPC:
   the caller of a request is the owner of the descriptors it opens.

   A name may also be a pipe (Fs: o_mkpipe), between programs that run at
   the same time (sh's a | b): its reads and writes are answered when they
   can be. *)

(* all its callers' together, below Fs.pipe_fd (100000): a program may
   have 1021 (libmynos's FD_MAX), and a fork shares each of them with the
   child (wineserver keeps one for each file its clients map: Wine's prefix
   is here, mynos-m3mx.18) *)
let max_open = 8192

(* what is known of a file, a folder, a link, a pipe, whatever its names
   (doc/decisions/ext2.md: kept and told, they stop nobody) *)
type about = {
  ino : int;
  mutable perm : int; mutable uid : int; mutable gid : int;
  mutable atime : float; mutable mtime : float; mutable ctime : float;
  mutable names : int;                        (* (not a folder's: see info) *)
}
let last_ino = ref 1
let maker = ref 0                             (* whose is what is made now: who asks *)
let now () = Float.trunc (Mynos.time ())
let new_about perm =
  incr last_ino;
  let t = now () in
  { ino = !last_ino; perm; uid = !maker; gid = !maker; atime = t; mtime = t; ctime = t; names = 1 }
let changed a = let t = now () in a.mtime <- t; a.ctime <- t

(* a file: its contents are data[0 .. size) *)
type file = { about : about; mutable data : Bytes.t; mutable size : int; mutable locks : Fslock.t; held : Fsguard.held;
              mutable id : int; mutable version : int;    (* identity's; 0: not asked yet *)
              unnamed : bool }    (* memfd_create's, tmpfile's: it goes with its last descriptor *)

let numbers = ref 0
let new_number () = incr numbers; !numbers
let touched f = changed f.about; if f.id <> 0 then f.version <- new_number ()

(* a pipe: what it holds, in order, and who waits. Open for reading, or for
   writing, as long as a process that lives has a descriptor of that kind *)
type pipe = {
  pabout : about;
  maker : int;
  anonymous : string;                         (* pipe()'s: its name, which goes
                                                 with its last descriptor; or "" *)
  kept : bool;                                (* mkfifo's (Fs.o_keep): there, and
                                                 listed, until it is removed *)
  mutable held : string list;                 (* the first to be read first *)
  mutable more : string list;                 (* then these, the last first *)
  mutable size : int;
  mutable reads : waiting_read list;          (* the first come first *)
  mutable writes : (int * int * string) list; (* channel, descriptor, data *)
  mutable fds : int list;                     (* its descriptors *)
  mutable left : float;                       (* when its maker was found gone, 0.: not *)
}
and waiting_read = { ch : int; fd : int; max : int; all : bool }

type node = File of file | Pipe of pipe
          | Nowhere                 (* .null: sh's /dev/null *)
          | Dir of about            (* its entries: the names that start with its own *)
          | Link of about * string  (* a symbolic link: what it says *)

(* an open file: its owner, its access and position *)
type desc = {
  client : int;
  node : node;
  writable : bool;
  both : bool;                     (* a pipe's: to read too (o_both) *)
  knows : bool;                    (* of pipes *)
  append : bool;
  look : bool;                     (* Fs.o_look *)
  mapped : bool;                   (* Fs.o_mapped *)
  lender : int;                    (* the pager's: who lent it *)
  mutable holds : bool;            (* the pager's: the file mapped *)
  pos : int ref;                   (* one for those a fork shares *)
  mutable last : string;           (* a pipe's: what its last read got *)
}

(* by their whole path from /tmp: "a.txt", "docs", "docs/b.txt" *)
let files : (string, node) Hashtbl.t = Hashtbl.create 16
let descs : (int, desc) Hashtbl.t = Hashtbl.create 16
let next_fd = ref 3
let pipes = ref false                        (* there may be some: look *)
let unnamed = ref false                      (* and of these files *)

(* libmynos's names for files that nobody else is to open by name (pagerd
   does, to map them, and has a descriptor as long as they are mapped) *)
let is_unnamed n =
  String.starts_with ~prefix:".memfd-" n || String.starts_with ~prefix:".tmpfile-" n

(* the directory of a path, "" the first one *)
let parent n = match String.rindex_opt n '/' with Some i -> String.sub n 0 i | None -> ""

(* what a folder holds, by its whole path ("" /tmp itself): its entries'
   whole paths, and how many of them are folders (its links). A listing,
   a folder's stat, rmdir and a folder's rename cost its own entries, not
   every file of /tmp (mynos-wkfo: with 10000 files elsewhere a listing
   took 3.4 ms). Every name is put and dropped through put and drop *)
type entries = { names : (string, unit) Hashtbl.t; mutable dirs : int }
let folders : (string, entries) Hashtbl.t = Hashtbl.create 16

(* the names of pipes and of files without a name: what sweep looks at *)
let special : (string, unit) Hashtbl.t = Hashtbl.create 16

(* the room the files take, counted again after a change (Space) *)
let used_kb = ref None

let is_special = function Pipe _ -> true | File f -> f.unnamed | Nowhere | Dir _ | Link _ -> false

let drop n =
  match Hashtbl.find_opt files n with
  | None -> ()
  | Some old ->
    Hashtbl.remove files n;
    if is_special old then Hashtbl.remove special n;
    used_kb := None;
    let up = parent n in
    (match Hashtbl.find_opt folders up with
     | Some e ->
       Hashtbl.remove e.names n;
       (match old with Dir _ -> e.dirs <- e.dirs - 1 | _ -> ());
       (* (a folder renamed: its old entries go one by one) *)
       if Hashtbl.length e.names = 0 && up <> ""
          && (match Hashtbl.find_opt files up with Some (Dir _) -> false | _ -> true)
       then Hashtbl.remove folders up
     | None -> ());
    (match old with
     | Dir _ -> (match Hashtbl.find_opt folders n with
         | Some e when Hashtbl.length e.names = 0 -> Hashtbl.remove folders n
         | _ -> ())
     | _ -> ())

let put n node =
  drop n;
  Hashtbl.add files n node;                  (* (not there: dropped) *)
  used_kb := None;
  let up = parent n in
  let e = match Hashtbl.find_opt folders up with
    | Some e -> e
    | None -> let e = { names = Hashtbl.create 8; dirs = 0 } in Hashtbl.add folders up e; e in
  Hashtbl.add e.names n ();
  (match node with Dir _ -> e.dirs <- e.dirs + 1 | _ -> ());
  if is_special node then Hashtbl.replace special n ()

let () = put ".null" Nowhere

(* a folder's entries, and all that is below it *)
let entries_in dir = match Hashtbl.find_opt folders dir with
  | Some e -> Hashtbl.fold (fun n () l -> (n, Hashtbl.find files n) :: l) e.names []
  | None -> []
let empty dir = match Hashtbl.find_opt folders dir with Some e -> Hashtbl.length e.names = 0 | None -> true
let rec below dir =
  List.fold_left (fun l ((n, f) as e) -> match f with Dir _ -> e :: below n @ l | _ -> e :: l) [] (entries_in dir)

let top = new_about 0o1777                   (* /tmp itself *)
let dir_about n = if n = "" then Some top else match Hashtbl.find_opt files n with Some (Dir a) -> Some a | _ -> None
let is_dir n = dir_about n <> None

(* an entry of n's folder made or gone *)
let entry_changed n = Option.iter changed (dir_about (parent n))

(* the way to a name: a symbolic link on it (or at its end, if it is to be
   followed) is the caller's to follow (Fs.link); a file on it is an error *)
let walk ?(follow = true) name =
  let rec go i =
    let stop = match String.index_from_opt name i '/' with Some j -> j | None -> String.length name in
    let last = stop = String.length name in
    (match Hashtbl.find_opt files (if last then name else String.sub name 0 stop) with
     | Some (Link (_, text)) when follow || not last -> Fs.fail_link stop text
     | Some (File _ | Pipe _ | Nowhere | Link _) when not last -> Fs.fail Fs.not_dir
     | _ -> ());
    if not last then go (stop + 1) in
  if name <> "" then go 0

(* a path that may be made: its parts are names, its directory is there *)
let check_new n =
  if n = "" || String.length n >= 1024
     || List.exists (fun p -> p = "" || String.length p > 255 || p = "." || p = "..") (String.split_on_char '/' n)
  then Fs.fail Fs.invalid;
  if not (is_dir (parent n)) then
    Fs.fail (if Hashtbl.mem files (parent n) then Fs.not_dir else Fs.not_found)

let inside dir n = String.starts_with ~prefix:(dir ^ "/") n

(* the open file fd of the caller *)
let owned me fd =
  match Hashtbl.find_opt descs fd with
  | None -> Fs.fail Fs.not_open
  | Some d when d.client <> me -> Fs.fail Fs.denied
  | Some d -> d

(* each process asked once a request (the main loop forgets them before
   the next): poll's waits look at the pipes of all of wineserver's
   clients after each request, and asked the kernel for each of their
   descriptors (mynos-m3mx.26) *)
let alive_seen : (int, bool) Hashtbl.t = Hashtbl.create 16
let alive pid = match Hashtbl.find_opt alive_seen pid with
  | Some a -> a
  | None ->
    let a = match Mynos.process_info pid with Some { Mynos.alive; _ } -> alive | None -> false in
    Hashtbl.replace alive_seen pid a;
    a

(* a pipe knows its descriptors: whether somebody reads it, or writes it, is
   asked at each of its reads and writes, and every descriptor there is was
   looked at, some times over (mynos-fv2x) *)
let of_pipe node fd = match node with Pipe p -> p.fds <- fd :: p.fds | _ -> ()
let not_of_pipe node fd = match node with Pipe p -> p.fds <- List.filter ((<>) fd) p.fds | _ -> ()

(* the descriptors of processes that ended without closing them (killed),
   and the pipes they made *)
let sweep () =
  let dead = Hashtbl.fold (fun fd d l -> if alive d.client then l else fd :: l) descs [] in
  List.iter (fun fd ->
      Option.iter (fun d -> not_of_pipe d.node fd) (Hashtbl.find_opt descs fd);
      Hashtbl.remove descs fd) dead;
  let used p = Hashtbl.fold (fun _ d u -> u || d.node == p) descs false in
  let gone = Hashtbl.fold (fun n () l -> match Hashtbl.find files n with
      | Pipe p as f when not p.kept && p.anonymous <> "" && not (used f) -> n :: l
      (* (a local socket's client's, /tmp/.unix-PID-N-c and -s, waits some
         seconds for who is to open it: a client that connects, writes and ends
         before accept. A server's name goes at once: nobody there) *)
      | Pipe p as f when not p.kept && p.anonymous = "" && not (alive p.maker) && not (used f) ->
        let now = Mynos.uptime () in
        if p.left = 0. then p.left <- now;
        if now -. p.left > 5. || not (String.starts_with ~prefix:".unix-" n) then n :: l else l
      | File { unnamed = true; _ } as f when is_unnamed n && not (used f) -> n :: l
      | _ -> l) special [] in
  List.iter drop gone;
  let pipe _ n yes = yes || (match n with Pipe _ -> true | _ -> false) in
  pipes := Hashtbl.fold (fun n () -> pipe n (Hashtbl.find files n)) special false
           || Hashtbl.fold (fun k d -> pipe k d.node) descs false;
  unnamed := Hashtbl.fold (fun _ d yes ->
      yes || match d.node with File f -> f.unnamed | _ -> false) descs false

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
  walk name;
  let writable = flags land Fs.o_write <> 0 in
  if is_dir name then Fs.fail Fs.is_dir;
  let node =
    match Hashtbl.find_opt files name with
    | Some (Pipe _) when flags land Fs.o_mkpipe <> 0 -> Fs.fail Fs.exists
    | Some _ when flags land Fs.o_creat <> 0 && flags land Fs.o_excl <> 0 ->
      Fs.fail Fs.exists
    | Some (File f as n) ->
      if writable && flags land Fs.o_trunc <> 0 && flags land Fs.o_mapped <> 0 && Fsguard.held f.held
      then Fs.fail Fs.mapped;
      if writable && flags land Fs.o_trunc <> 0 then (f.size <- 0; touched f);
      Some n
    | Some p -> Some p
    | None when flags land Fs.o_creat <> 0 ->
      check_new name;
      let f =
        if flags land Fs.o_mkpipe <> 0 then begin
          sweep ();
          pipes := true;
          Pipe { pabout = new_about 0o600; maker = me; anonymous = (if String.starts_with ~prefix:".pipe-" name then name else "");
                 kept = flags land Fs.o_keep <> 0;
                 held = []; more = []; size = 0; reads = []; writes = []; fds = []; left = 0. }
        end else begin
          if is_unnamed name then unnamed := true;
          File { about = { (new_about (Fs.new_mode flags)) with names = if is_unnamed name then 0 else 1 }; data = Bytes.create 256; size = 0; locks = []; held = Fsguard.not_held (); id = 0; version = 0;
                 unnamed = is_unnamed name }
        end in
      put name f;
      entry_changed name;
      Some f
    | None -> None in
  match node, new_fd () with
  | None, _ -> Fs.fail Fs.not_found
  | Some _, None -> Fs.fail Fs.too_many
  | Some node, Some fd ->
    let knows = flags land Fs.o_pipe <> 0 in
    let fd = match node with Pipe _ when knows -> Fs.pipe_fd + fd | _ -> fd in
    Hashtbl.replace descs fd
      { client = me; node; writable; both = writable && flags land Fs.o_both <> 0; knows; append = flags land Fs.o_append <> 0;
        look = flags land Fs.o_look <> 0; mapped = flags land Fs.o_mapped <> 0; lender = 0; holds = false; pos = ref 0; last = "" };
    of_pipe node fd;
    fd

(* ---- pipes ---- *)

(* open for reading, or for writing, by a process that lives *)
let opened node writable = match node with
  | Pipe p ->
    List.exists (fun fd -> match Hashtbl.find_opt descs fd with
        | Some d -> d.node == node && (d.both || d.writable = writable) && alive d.client
        | None -> false) p.fds
  | _ -> false

(* somebody waits at a pipe (the ticker's, below, which finds when nobody
   does any more) *)
let waited = ref false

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
  else if p.reads <> [] || p.writes <> [] then waited := true

(* a read its program gave up (a signal cut it short: libmynos, the
   kernel's MYNOS_IPC_INTR, mynos-m3mx.13): its channel freed at that end.
   Its answer would fail and the bytes come back (sent, give_back); dropped
   when another read comes, so that a thread interrupted many times at a
   pipe nobody writes does not leave a read here each time *)
let given_up ch =
  match Mynos.channel_peer ch with
  | _ -> false
  | exception Mynos.Error _ -> (try Mynos.free_channel ch with Mynos.Error _ -> ()); true

let pipe_read node p d ch fd max =
  let max = Stdlib.max 1 (min max Fs.io_max) in
  p.reads <- List.filter (fun r -> not (given_up r.ch)) p.reads;
  if not (given_up ch) then p.reads <- p.reads @ [ { ch; fd; max; all = not d.knows } ];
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

(* ---- what a fork leaves the child ----
   A descriptor is its process's. Before a fork the parent makes another of
   each (Share), which the child then takes: neither waits for the other,
   and a pipe is never without its writer in between. *)

let share me fd own =
  let d = owned me fd in
  match new_fd () with
  | None -> Fs.fail Fs.too_many
  | Some n ->
    let n = if fd >= Fs.pipe_fd then Fs.pipe_fd + n else n in
    Hashtbl.replace descs n { d with last = ""; holds = false; pos = if own then ref !(d.pos) else d.pos };
    of_pipe d.node n;
    n

let take me fd pid =
  match Hashtbl.find_opt descs fd with
  | None -> Fs.fail Fs.not_open
  | Some d ->
    Hashtbl.replace descs fd { d with client = Fsguard.heir ~fd ~caller:me ~owner:d.client pid }

(* what a read or a write would be answered at once *)
let ready d = match d.node with
  | Pipe p when d.both ->
    (if p.size > 0 then Fs.can_read else 0) + (if p.size < Fs.pipe_max then Fs.can_write else 0)
  | Pipe p when d.writable ->
    if not (opened d.node false) then Fs.can_write + Fs.hung_up
    else if p.size < Fs.pipe_max then Fs.can_write else 0
  | Pipe p ->
    let over = p.writes = [] && not (opened d.node true) in
    (if p.size > 0 then Fs.can_read else 0) + (if over then Fs.hung_up else 0)
  | File _ | Nowhere | Dir _ | Link _ -> Fs.can_read + Fs.can_write

(* poll's waits (Fs.Wait with block, mynos-m3mx.26): one request for all
   of a poll's pipes, answered once one of them is ready for some of what it
   is waited for. Before, libmynos asked Ready of each pipe in turn, then
   again after a nap: wineserver, which waits on a pipe of each of its
   clients' threads, asked about 50 of them for each request it served,
   and a request of Wine's took 0.9 ms. The channel is kept as a pipe's
   read keeps it; the caller gives up (a timeout) by freeing it. *)
type poll_wait = { wch : int; wclient : int; wfds : (int * int) list }
let waits : poll_wait list ref = ref []

(* (a descriptor that is not the caller's: answered at once, as Ready's
   error was, so that libmynos sees what it is) *)
let readiness client (fd, _) =
  match Hashtbl.find_opt descs fd with
  | Some d when d.client = client -> ready d
  | _ -> Fs.can_read + Fs.can_write + Fs.hung_up

let wait_values client fds = List.map (readiness client) fds
let wanted fds vs = List.exists2 (fun (_, want) v -> v land want <> 0) fds vs

(* after anything that may have changed a pipe (pipes_changed): the waits
   that can be answered are *)
let pipes_changed = ref false
let answer_waits () =
  if !waits <> [] && !pipes_changed then begin
    waits := List.filter (fun w ->
        if given_up w.wch then false
        else begin
          let vs = wait_values w.wclient w.wfds in
          if wanted w.wfds vs then (ignore (sent w.wch (Fs.reply (Fs.Wait ([], true)) vs)); false)
          else true
        end) !waits;
    if !waits <> [] then waited := true      (* (the ticker looks: a writer killed) *)
  end;
  pipes_changed := false

(* ---- files ---- *)

let do_read d (f : file) max =
  let n = Stdlib.max 0 (min (min max Fs.io_max) (f.size - !(d.pos))) in
  (* past the end (a seek there): nothing, as on a disk, not an exception *)
  let s = if n = 0 then "" else Bytes.sub_string f.data !(d.pos) n in
  d.pos := !(d.pos) + n;
  s

let do_write d (f : file) data =
  if not d.writable then Fs.fail Fs.read_only;
  if d.append then d.pos := f.size;
  let n = String.length data in
  let needed = !(d.pos) + n in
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
  if !(d.pos) > f.size then Bytes.fill f.data f.size (!(d.pos) - f.size) '\000';
  Bytes.blit_string data 0 f.data !(d.pos) n;
  d.pos := needed;
  if needed > f.size then f.size <- needed;
  touched f;
  n

(* written and closed: what doubling left beyond an eighth more is given
   back (Wine's prefix: 190 MB of DLLs, each up to twice its size). An
   eighth stays, for a file opened again to be added to (a log a line at a
   time is not copied at each) *)
let trim (f : file) =
  let room = f.size + f.size / 8 in
  if Bytes.length f.data > room + 4096 then f.data <- Bytes.sub f.data 0 (Stdlib.max room 256)

let do_seek d (f : file) offset whence =
  let base = match whence with
    | 0 -> 0 | 1 -> !(d.pos) | 2 -> f.size | _ -> Fs.fail Fs.invalid in
  if base + offset < 0 then Fs.fail Fs.invalid;
  d.pos := base + offset;
  !(d.pos)

let do_truncate d (f : file) size =
  if not d.writable then Fs.fail Fs.read_only;
  if size < 0 then Fs.fail Fs.invalid;
  if size > f.size then begin
    if size > Bytes.length f.data then begin
      let bigger = Bytes.make size '\000' in
      Bytes.blit f.data 0 bigger 0 f.size;
      f.data <- bigger
    end else Bytes.fill f.data f.size (size - f.size) '\000'
  end else if size < Bytes.length f.data / 4 then f.data <- Bytes.sub f.data 0 (Stdlib.max size 256);
  f.size <- size;
  touched f

(* whether a lock's owner is still there: its process, or a descriptor of
   its open file *)
let lock_alive = function
  | Fslock.Process p -> alive p
  | Fslock.Opened pos -> Hashtbl.fold (fun _ d yes -> yes || (d.pos == pos && alive d.client)) descs false

(* a descriptor closed: the process's locks on the file go (POSIX), and the
   open file's with its last descriptor *)
let unlock me d =
  (match d.node with File f when d.holds -> Fsguard.let_go f.held d.client | _ -> ());
  match d.node with
  | File f when f.locks <> [] ->
    if not d.look then f.locks <- Fslock.drop f.locks (Fslock.Process me);
    if not (lock_alive (Fslock.Opened d.pos)) then f.locks <- Fslock.drop f.locks (Fslock.Opened d.pos)
  | _ -> ()

(* a file that processes share in their memory: the pager has its pages, and
   reads and writes it for who knows (doc/decisions/pager.md) *)
let elsewhere d (f : file) = if d.mapped && Fsguard.held f.held then Fs.fail Fs.mapped

let lend me fd =
  let d = owned me fd in
  match d.node, Fsguard.pager () with
  | (Pipe _ | Nowhere | Dir _ | Link _), _ | _, -1 -> Fs.fail Fs.invalid
  | File _, client ->
    match new_fd () with
    | None -> Fs.fail Fs.too_many
    | Some n ->
      Hashtbl.replace descs n { d with client; lender = me; mapped = false; append = false; look = true;
                                       holds = false; pos = ref 0; last = "" };
      n

let lent me fd hold =
  let d = owned me fd in
  if me <> Fsguard.pager () then Fs.fail Fs.denied;
  (match d.node with
   | File f -> if hold && not d.holds then (d.holds <- true; Fsguard.hold f.held me)
   | Pipe _ | Nowhere | Dir _ | Link _ -> Fs.fail Fs.invalid);
  (d.lender, d.writable)

let about_of = function
  | File f -> f.about | Pipe p -> p.pabout | Dir a | Link (a, _) -> a
  | Nowhere -> Fs.fail Fs.denied

let one_less n = match n with
  | File _ | Link _ -> let a = about_of n in a.names <- a.names - 1; a.ctime <- now ()
  | _ -> ()

let info name n =
  let say a kind size links =
    { Fs.mode = kind lor a.perm; uid = a.uid; gid = a.gid; size = float size; links; ino = a.ino;
      atime = a.atime; mtime = a.mtime; ctime = a.ctime } in
  match n with
  | File f -> say f.about 0o100000 f.size f.about.names
  | Pipe p -> say p.pabout 0o010000 0 1
  | Link (a, text) -> say a 0o120000 (String.length text) a.names
  | Dir a ->
    let inner = match Hashtbl.find_opt folders name with Some e -> e.dirs | None -> 0 in
    say a 0o040000 0 (2 + inner)
  | Nowhere -> { (say top 0o020000 0 1) with Fs.mode = 0o020666; ino = 0 }

(* what a user has in /tmp is that user's (doc/decisions/users.md): to
   another it is as if it were locked, and not listed; what is on the way to
   it too. What the system has there is read by all, and changed by it;
   anybody makes files in its folders *)
let uid_of = function Nowhere -> 0 | n -> (about_of n).uid
let foreign user n = let o = uid_of n in o <> 0 && o <> user

let theirs user name ~write =
  let rec go i =
    let stop = match String.index_from_opt name i '/' with Some j -> j | None -> String.length name in
    (match Hashtbl.find_opt files (String.sub name 0 stop) with
     | Some n when foreign user n -> Fs.fail Fs.denied
     | Some Nowhere | None -> ()
     | Some n -> if write && stop = String.length name && uid_of n <> user then Fs.fail Fs.denied);
    if stop < String.length name then go (stop + 1) in
  if name <> "" && name <> "/" then go 0
  else if write then Fs.fail Fs.denied

let of_users (type a) user ~groups (r : a Fs.request) =
  match r with
  | Fs.Open (n, flags) -> theirs user n ~write:(flags land Fs.(o_write lor o_trunc lor o_append) <> 0)
  | Fs.List n | Fs.Stat (n, _) | Fs.Readlink n -> theirs user n ~write:false
  | Fs.Access (n, what, _) -> if n <> "" && n <> "/" then theirs user n ~write:(what land Fs.a_write <> 0)
  | Fs.Remove n | Fs.Rmdir n -> theirs user n ~write:true
  | Fs.Mkdir n | Fs.Symlink (_, n) -> theirs user n ~write:false
  | Fs.Rename (a, b) | Fs.Link (a, b) -> theirs user a ~write:true; theirs user b ~write:true
  | Fs.Set ((fd, n, _), c) ->
    if fd < 0 then theirs user n ~write:true;
    (* (not given away; to a group of one's own, yes: EPERM, as ext2fs) *)
    if (c.Fs.to_uid >= 0 && c.Fs.to_uid <> user) || (c.Fs.to_gid >= 0 && c.Fs.to_gid <> user && not (List.mem c.Fs.to_gid (groups ())))
    then Fs.fail Fs.not_owner
  | _ -> ()

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (r : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    (* a confined caller (an agent's task): what its namespace shows only
       (mynos-ewyy.4) *)
    Fsguard.guard caller ~service:"tmpfs" r;
    let user = match r with
      | Fs.Read _ | Fs.Write _ | Fs.Seek _ | Fs.Close _ -> 0        (* (its descriptors, asked for already) *)
      | Fs.Access (_, _, pid) when pid <> 0 ->
        if (Identity.of_pid me).user <> 0 then Fs.fail Fs.denied;
        max 0 (Identity.of_pid pid).user
      | _ -> max 0 (Identity.of_pid me).user in
    maker := user;
    if user <> 0 then of_users user ~groups:(fun () -> (Identity.of_pid me).groups) r;
    match r with
    | Fs.Open (name, flags) -> do_open me name flags
    | Fs.Close fd ->
      let d = owned me fd in
      Hashtbl.remove descs fd;
      not_of_pipe d.node fd;
      unlock me d;
      (match d.node with
       | Pipe p ->
         if p.anonymous <> "" && p.fds = []
         then drop p.anonymous;
         serve_pipe d.node p
       | File { unnamed = true; _ } -> sweep ()
       | File f when d.writable -> trim f
       | _ -> ())
    | Fs.Read (fd, max) ->
      let d = owned me fd in
      (match d.node with
       | File f -> elsewhere d f; do_read d f max | Nowhere -> "" | Pipe _ | Dir _ | Link _ -> Fs.fail Fs.invalid)
    | Fs.Write (fd, data) ->
      let d = owned me fd in
      (match d.node with
       | File f -> elsewhere d f; do_write d f data | Nowhere -> String.length data
       | Pipe _ | Dir _ | Link _ -> Fs.fail Fs.read_only)
    | Fs.Seek (fd, offset, whence) ->
      let d = owned me fd in
      (match d.node with
       | File f -> do_seek d f offset whence
       | Nowhere | Dir _ | Link _ -> 0
       | Pipe p -> let n = pipe_seek p d offset whence in serve_pipe d.node p; n)
    | Fs.List dir ->
      let dir = if dir = "/" then "" else dir in        (* (libmynos's fsync) *)
      walk dir;
      if not (is_dir dir) then Fs.fail (if Hashtbl.mem files dir then Fs.not_dir else Fs.not_found);
      List.sort compare (List.fold_left (fun acc (n, f) ->
          if user <> 0 && foreign user f then acc
          else match f with
            | File f -> (Filename.basename n, f.size) :: acc
            | Link (_, text) -> (Filename.basename n, String.length text) :: acc
            | Dir _ -> (Filename.basename n, -1) :: acc
            | Pipe { kept = true; _ } -> (Filename.basename n, 0) :: acc
            | Pipe _ | Nowhere -> acc) [] (entries_in dir))
    | Fs.Remove name ->
      walk name ~follow:false;
      (* files still open stay readable through their descriptors *)
      (match Hashtbl.find_opt files name with
       | None -> Fs.fail (if name = "" then Fs.is_dir else Fs.not_found)
       | Some Nowhere -> Fs.fail Fs.denied
       | Some (Dir _) -> Fs.fail Fs.is_dir
       | Some n -> drop name; one_less n; entry_changed name)
    | Fs.Rename (name, target) ->
      walk name ~follow:false;
      walk target ~follow:false;
      (match Hashtbl.find_opt files name with
       | None -> Fs.fail (if name = "" then Fs.invalid else Fs.not_found)
       | Some Nowhere -> Fs.fail Fs.denied
       | Some _ when target = name -> ()
       | Some f ->
         check_new target;
         let old = Hashtbl.find_opt files target in
         (match f, old with
          | _, Some Nowhere -> Fs.fail Fs.denied
          | Dir _, _ when inside name target -> Fs.fail Fs.invalid      (* into itself *)
          | Dir _, Some (Dir _) -> if not (empty target) then Fs.fail Fs.not_empty
          | Dir _, Some _ -> Fs.fail Fs.not_dir
          | _, Some (Dir _) -> Fs.fail Fs.is_dir
          | _, (Some _ | None) -> ());
         match f, old with
         | File a, Some (File b) when a == b -> ()       (* two names of one file: both stay *)
         | Link (a, _), Some (Link (b, _)) when a == b -> ()
         | _ ->
         let moved = match f with Dir _ -> below name | _ -> [] in
         drop name;
         Option.iter one_less old;
         put target f;                            (* replaces an existing one *)
         entry_changed name;
         entry_changed target;
         let from = String.length name in
         List.iter (fun (n, _) -> drop n) moved;
         List.iter (fun (n, f) ->
             put (target ^ String.sub n from (String.length n - from)) f) moved)
    | Fs.Mkdir name ->
      walk name ~follow:false;
      if is_dir name || Hashtbl.mem files name then Fs.fail Fs.exists;
      check_new name;
      put name (Dir (new_about 0o755));
      entry_changed name
    | Fs.Rmdir name ->
      if name = "" then Fs.fail Fs.denied;
      walk name ~follow:false;
      (match Hashtbl.find_opt files name with
       | None -> Fs.fail Fs.not_found
       | Some (Dir _) -> if not (empty name) then Fs.fail Fs.not_empty else (drop name; entry_changed name)
       | Some _ -> Fs.fail Fs.not_dir)
    | Fs.Stat (name, follow) ->
      walk name ~follow;
      if name = "" then info name (Dir top)
      else (match Hashtbl.find_opt files name with Some n -> info name n | None -> Fs.fail Fs.not_found)
    | Fs.Fstat fd -> info "" (owned me fd).node
    | Fs.Set ((fd, name, follow), c) ->
      let a = about_of (
          if fd >= 0 then begin
            let d = owned me fd in
            Fsguard.may_set caller ~service:"tmpfs" ~writable:d.writable;
            d.node
          end
          else begin
            walk name ~follow;
            if name = "" then Dir top
            else match Hashtbl.find_opt files name with Some n -> n | None -> Fs.fail Fs.not_found
          end) in
      if c.Fs.to_mode >= 0 then a.perm <- c.Fs.to_mode land 0o7777;
      if c.Fs.to_uid >= 0 then a.uid <- c.Fs.to_uid;
      if c.Fs.to_gid >= 0 then a.gid <- c.Fs.to_gid;
      let date old t = if t = -2. then now () else if t >= 0. then t else old in
      a.atime <- date a.atime c.Fs.to_atime;
      a.mtime <- date a.mtime c.Fs.to_mtime;
      a.ctime <- now ()
    | Fs.Link (name, target) ->
      walk name ~follow:false;
      walk target ~follow:false;
      (match Hashtbl.find_opt files name with
       | None -> Fs.fail Fs.not_found
       | Some (Dir _ | Pipe _ | Nowhere) -> Fs.fail Fs.not_owner        (* (EPERM) *)
       | Some (File _ | Link _ as n) ->
         if is_dir target || Hashtbl.mem files target then Fs.fail Fs.exists;
         check_new target;
         let a = about_of n in
         a.names <- a.names + 1;
         a.ctime <- now ();
         put target n;
         entry_changed target)
    | Fs.Symlink (text, name) ->
      walk name ~follow:false;
      if text = "" || String.length text >= 1024 || String.contains text '\000' then Fs.fail Fs.invalid;
      if is_dir name || Hashtbl.mem files name then Fs.fail Fs.exists;
      check_new name;
      put name (Link (new_about 0o777, text));
      entry_changed name
    | Fs.Readlink name ->
      walk name ~follow:false;
      (match Hashtbl.find_opt files name with
       | Some (Link (_, text)) -> text
       | None when name <> "" -> Fs.fail Fs.not_found
       | _ -> Fs.fail Fs.invalid)
    | Fs.Space ->
      (* in memory: what its files take, and the machine's free memory *)
      let used = match !used_kb with
        | Some kb -> kb
        | None ->
          let kb = Hashtbl.fold (fun _ f acc ->
              acc + ((match f with File f -> f.size / Stdlib.max 1 f.about.names | Pipe p -> p.size | Nowhere | Dir _ | Link _ -> 0) + 1023) / 1024)
              files 0 in
          used_kb := Some kb;
          kb in
      let free = try (Mynos.stats ()).Mynos.free_pages * 4 with _ -> 0 in
      (used + free, free)
    | Fs.Truncate (fd, size) ->
      let d = owned me fd in
      (match d.node with
       | File f -> elsewhere d f; do_truncate d f size | Nowhere | Pipe _ | Dir _ | Link _ -> Fs.fail Fs.invalid)
    | Fs.Ready fd -> ready (owned me fd)
    | Fs.Wait (fds, _) -> wait_values me fds         (* (block: request, below) *)
    | Fs.Share (fd, own) -> share me fd own
    | Fs.Take (fd, pid) -> take me fd pid
    | Fs.Finish -> Fs.fail Fs.invalid
    | Fs.Access (name, _, _) -> if name <> "" && name <> "/" && not (Hashtbl.mem files name) then Fs.fail Fs.not_found
    | Fs.Lend fd -> lend me fd
    | Fs.Lent (fd, hold) -> lent me fd hold
    | Fs.Identity fd ->
      let d = owned me fd in
      (match d.node with
       | File f ->
         elsewhere d f;
         if f.id = 0 then (f.id <- new_number (); f.version <- new_number ());
         (f.id, f.version)
       | Nowhere | Pipe _ | Dir _ | Link _ -> Fs.fail Fs.invalid)
    | Fs.Lock (fd, how, bytes) ->
      let d = owned me fd in
      (match d.node with
       | File f ->
         let locks, reply = Fslock.ask f.locks ~alive:lock_alive ~pid:me ~opened:d.pos how bytes in
         Option.iter (fun l -> f.locks <- l) locks;
         reply
       | Nowhere | Pipe _ | Dir _ | Link _ -> Fs.fail Fs.invalid)
  }

(* a program killed says nothing to us: while some wait at a pipe, a
   request to ourselves ten times a second, at which the pipes are looked
   at again (a program that ends by itself closes its pipes: libmynos). While there
   are files without a name, one a second: a killed program's go *)
let look = ref false and due = ref false

let ticker () =
  let client = ref None and ticks = ref 0 in
  while true do
    Mynos.sleep 0.1;
    incr ticks;
    if !unnamed && !ticks mod 10 = 0 then due := true;
    if !waited || !due then
      try
        look := true;
        let c = match !client with
          | Some c -> c
          | None -> let c = Fs.connect "tmpfs" in client := Some c; c in
        ignore (Fs.call c (Fs.Access ("", 0, 0)))
      with _ -> client := None
  done

let look_again () =
  if !due then (due := false; sweep (); pipes_changed := true);
  if !look then begin
    look := false;
    pipes_changed := true;                   (* (a writer killed: answer_waits) *)
    used_kb := None;                         (* (and what its pipes held) *)
    waited := false;                         (* (serve_pipe says it again) *)
    let l = Hashtbl.fold (fun _ d l -> match d.node with
        | Pipe p when (p.reads <> [] || p.writes <> []) && not (List.memq d.node l) -> d.node :: l
        | _ -> l) descs [] in
    List.iter (function Pipe p as n -> serve_pipe n p | _ -> ()) l
  end

(* a pipe's reads and writes keep their channel until they are answered;
   the rest is answered at once *)
let request ch msg =
  let caller = Ipc.caller_of_channel ch in
  let pipe fd writable f =
    match Hashtbl.find_opt descs fd with
    | Some ({ node = Pipe p; _ } as d) when d.client = caller.Ipc.pid && (d.both || d.writable = writable) ->
      f d.node p d; true
    | _ -> false in
  match Fs.decode msg with
  | Error reply -> ignore (sent ch reply)
  | Ok (Fs.Protocol.Request r) ->
    (match r with                           (* (what changes no pipe: answer_waits) *)
     | Fs.Stat _ | Fs.Fstat _ | Fs.List _ | Fs.Ready _ | Fs.Wait _ | Fs.Readlink _
     | Fs.Access _ | Fs.Space | Fs.Identity _ -> ()
     | _ -> pipes_changed := true; used_kb := None);
    let later = !pipes && match r with
      | Fs.Read (fd, max) -> pipe fd false (fun n p d -> pipe_read n p d ch fd max)
      | Fs.Write (fd, data) -> pipe fd true (fun n p d -> pipe_write n p d ch fd data)
      | Fs.Wait (fds, true) when not (wanted fds (wait_values caller.Ipc.pid fds)) ->
        waits := { wch = ch; wclient = caller.Ipc.pid; wfds = fds } :: !waits;
        waited := true;
        true
      | _ -> false in
    if not later then ignore (sent ch (Fs.answer_request caller handle r))

let () =
  Mynos.log "tmpfs: service fs/1, as tmpfs";
  let port = Mynos.register "tmpfs" in
  ignore (Thread.create ticker ());
  while true do
    match Mynos.listen port with
    | ch ->
      (* a client that connects and sends nothing must not stop us *)
      (match Mynos.recv ~timeout:1.0 ch with
       | msg ->
         Hashtbl.reset alive_seen;
         request ch msg; look_again (); answer_waits ()
       | exception Mynos.Error _ -> (try Mynos.free_channel ch with Mynos.Error _ -> ()))
    | exception Mynos.Error _ -> ()
  done
