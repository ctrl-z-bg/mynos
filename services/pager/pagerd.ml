(* pagerd: the external pager (mynos-vzp; appendix B.14), registered as
   "pager" (protocol pager/1, module Pager). It provides the pages of
   regions of other processes' memory: files mapped (read-only, shared or
   private), memory of its own (alloc) and memory a fork leaves to both
   (shared_memory), each page when it is first touched. init starts it as a
   driver: becoming the pager needs the io privilege.

   Files' pages, and shared memory's, are kept here once (Cache), and
   mapped by all who map the file: a program that touches one gets those
   after it too, if they are here. In a private mapping the kernel copies a
   page at the first write to it, and the copy is the process's alone.
   alloc's pages, and a private mapping's whose first use is a write, are
   given away (Pager.supply): one process's each.

   At most a budget of pages in memory, all together. Past it one is taken
   back, chosen by the clock: a page used since the last look gets a second
   chance. One given away goes to the swap if it was written (/var/swap,
   slots of 4 KB); one of a file is read again from there, a shared
   mapping's written first. Shared memory stays. With no swap to be had (no
   /var that can be written: a system of the RAM disk alone) a written one
   stays with its process; one taken back already whose write fails is
   kept here, in memory.

   Two threads: the service (map, alloc, sync, unmap, stats, budget) and
   the pages. A page is named by its token: each region has a range of
   them, and a fork's child has its parent's (Forked_child, Forked). A region lasts until
   each who has it unmaps it or ends. *)

type mode = Pager.mode

type kind =
  | Own                                     (* alloc's *)
  | Kept of { o : Cache.obj; first : int; mode : mode }   (* first: its first page's place in it *)

type region = {
  mutable owners : int list;
  page : int;               (* its first page in each *)
  token : int;              (* its first token *)
  pages : int;
  kind : kind;
}

let lock = Mutex.create ()
let regions : region list ref = ref []

(* the pages given away, in the clock's order: (pid, page, token) *)
let ring : (int * int * int) Queue.t = Queue.create ()
(* an eighth of the memory that is free at the start, from 8 to 256 MB: with
   8 MB for any machine, gcc's cc1, which touches more, was read from the disk
   again at each start (0.7 s for a file of one line, 0.05 since;
   mynos-7wqy.49) *)
let budget = ref (max 2048 (min 65536 ((Mynos.stats ()).free_pages / 8)))
let given = ref 0 and refused = ref 0
let swapped_out = ref 0 and swapped_in = ref 0

(* ---- tokens: 2^20 of them, in ranges (start, count), first fit ---- *)

let free = ref [ (1, (1 lsl 20) - 1) ]

let take n =
  let rec go acc = function
    | [] -> None
    | (s, c) :: rest when c >= n ->
      free := List.rev_append acc (if c = n then rest else (s + n, c - n) :: rest);
      Some s
    | r :: rest -> go (r :: acc) rest in
  go [] !free

let give_back s n =
  let rec merge = function
    | (a, c) :: (b, d) :: rest when a + c = b -> merge ((a, c + d) :: rest)
    | r :: rest -> r :: merge rest
    | [] -> [] in
  free := merge (List.sort compare ((s, n) :: !free))

(* ---- the swap: /var/swap, a slot of 4 KB for each page kept there ---- *)

let swap_path = "/var/swap"
let swap_fd = ref None
let in_swap : (int, int) Hashtbl.t = Hashtbl.create 64     (* token -> slot *)
let free_slots = ref [] and next_slot = ref 0

(* written pages taken back that the swap did not take (token -> the page):
   given back from here, as from the swap *)
let kept : (int, string) Hashtbl.t = Hashtbl.create 16

(* the swap's file, if it can be had; tried again 5 s after it could not (a
   disk mounted since). Before, an open that failed ended the thread of the
   pages, and every process waiting for one with it (mynos-m3mx.19) *)
let swap_failed = ref neg_infinity
let swap () =
  match !swap_fd with
  | Some fd -> Some fd
  | None when Unix.gettimeofday () -. !swap_failed < 5. -> None
  | None ->
    match Unix.openfile swap_path [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_TRUNC ] 0o600 with
    | fd -> swap_fd := Some fd; Some fd
    | exception Unix.Unix_error (e, _, _) ->
      if !swap_failed = neg_infinity then
        prerr_endline ("pagerd: no swap (" ^ swap_path ^ ": " ^ Unix.error_message e ^
                       "): written pages stay in memory");
      swap_failed := Unix.gettimeofday ();
      None

let write_at fd pos data =
  ignore (Unix.lseek fd pos Unix.SEEK_SET);
  let n = String.length data in
  let rec go o = if o < n then go (o + Unix.write_substring fd data o (n - o)) in
  go 0

let read_at fd pos n =
  ignore (Unix.lseek fd pos Unix.SEEK_SET);
  let b = Bytes.create n in
  let rec go o = if o < n then match Unix.read fd b o (n - o) with 0 -> o | k -> go (o + k) else o in
  Bytes.sub_string b 0 (go 0)

let to_swap token data =
  match swap () with
  | None -> Hashtbl.replace kept token data
  | Some fd ->
    let had = Hashtbl.find_opt in_swap token in
    let slot = match had with
      | Some s -> s
      | None -> (match !free_slots with
          | s :: rest -> free_slots := rest; s
          | [] -> let s = !next_slot in incr next_slot; s) in
    match write_at fd (slot * 4096) data with
    | () ->
      Hashtbl.remove kept token;
      Hashtbl.replace in_swap token slot;
      incr swapped_out
    | exception Unix.Unix_error _ ->        (* (the disk full, or gone) *)
      if had = None then free_slots := slot :: !free_slots;
      Hashtbl.replace kept token data

(* whether the token's page is the swap's (or kept here): not the file's *)
let swapped token = Hashtbl.mem kept token || Hashtbl.mem in_swap token

let from_swap token =
  match Hashtbl.find_opt kept token, Hashtbl.find_opt in_swap token, !swap_fd with
  | Some d, _, _ -> incr swapped_in; Some d
  | None, Some slot, Some fd -> incr swapped_in; Some (read_at fd (slot * 4096) 4096)
  | _ -> None

let forget_swap token =
  Hashtbl.remove kept token;
  match Hashtbl.find_opt in_swap token with
  | Some slot -> Hashtbl.remove in_swap token; free_slots := slot :: !free_slots
  | None -> ()

(* ---- regions ---- *)

let region_of token =
  List.find_opt (fun r -> token >= r.token && token < r.token + r.pages) !regions

let writable r = match r.kind with Own -> true | Kept k -> k.mode <> Pager.Read_only

(* the clock of the pages given away: the next one taken back; false if
   there was none to take *)
let rec evict_own tries =
  tries > 0 &&
  match Queue.take_opt ring with
  | None -> false
  | Some (pid, page, token) ->
    let q = try Pager.query ~pid ~page with Mynos.Error _ -> 0 in
    if q = 0 then true                         (* gone (unmapped, ended, shared by fork) *)
    else if q land 2 <> 0 then begin           (* used: a second chance *)
      Queue.add (pid, page, token) ring;
      evict_own (tries - 1)
    end else
      match region_of token with
      | None -> true
      | Some _ when q land 4 <> 0 && swap () = None ->
        (* written, and no swap: it stays (as one used) *)
        Queue.add (pid, page, token) ring;
        evict_own (tries - 1)
      | Some r ->
        (match Pager.evict ~pid ~page ~token ~writable:(writable r) with
         (* to the swap only if changed since it was last there (a page
            never written reads as zeros, or as the file has it) *)
         | data -> if q land 4 <> 0 then to_swap token data
         | exception Mynos.Error _ -> ());
        true

let resident () = Queue.length ring + !Cache.count

let make_room () =
  let rec go () =
    if resident () >= !budget then begin
      let own = 2 * Queue.length ring + 1 in
      let went = if !Cache.count > Queue.length ring then Cache.evict_one () || evict_own own
        else evict_own own || Cache.evict_one () in
      if went then go ()                       (* (none can go: past the budget, then) *)
    end in
  go ()

(* pid's part in a kept region's pages: no more *)
let forget_maps r pid =
  match r.kind with
  | Own -> ()
  | Kept { o; first; mode } ->
    for i = 0 to r.pages - 1 do
      match Hashtbl.find_opt o.Cache.pages (first + i) with
      | Some p when List.exists (fun (q, _, t) -> q = pid && t = r.token + i) p.Cache.maps ->
        p.maps <- List.filter (fun (q, _, t) -> not (q = pid && t = r.token + i)) p.maps;
        (* (its processors' marks went with it: taken as written) *)
        if mode = Pager.Shared then p.dirty <- true
      | _ -> ()
    done

(* a region one of its owners less; with the last, its pages out of the
   clock, its swap slots free (this one's out of the clock at once: another
   region may be at the same pages of it next) *)
let leave_region r pid =
  forget_maps r pid;
  r.owners <- List.filter (( <> ) pid) r.owners;
  (match r.kind with
   | Kept { o; mode = Pager.Shared; _ } -> (try Cache.sync o with _ -> ())
   | _ -> ());
  let last = r.owners = [] in
  let keep = Queue.create () in
  Queue.iter (fun ((p, _, t) as e) ->
      if t < r.token || t >= r.token + r.pages || not (last || p = pid) then Queue.add e keep) ring;
  Queue.clear ring;
  Queue.transfer keep ring;
  if last then begin
    regions := List.filter (fun x -> x != r) !regions;
    (match r.kind with Kept { o; _ } -> Cache.leave o | Own -> ());
    for t = r.token to r.token + r.pages - 1 do forget_swap t done;
    give_back r.token r.pages
  end

(* the times a process has become another program (execve); < 0: no more *)
external times : int -> int = "caml_mynos_execs"

(* the regions' owners, each with that number when its first was made *)
let programs : (int, int) Hashtbl.t = Hashtbl.create 16
let owner pid = if not (Hashtbl.mem programs pid) then Hashtbl.replace programs pid (times pid)

(* ---- files lent (fs/1's lend): what a program has open, given to us to
   map, and to read and write while processes share it in their memory ---- *)

type loan = { fd : Unix.file_descr; borrower_of : int; may_write : bool; may_read : bool; mutable obj : Cache.obj option }

let loans : (Pager.lent, loan) Hashtbl.t = Hashtbl.create 16

(* ours by the service's word, and lent by this caller: a number another
   program was given is not this one's *)
let adopt (caller : Ipc.caller) (service, n) =
  let fd = Cache.adopt service n true in
  match Cache.lent fd false with
  | who, may_write when who = caller.pid ->
    (* (open to write only, on an ext2 system disk: what is in the file is not for it) *)
    let may_read = match Fs.call (Fs.connect service) (Fs.Ready n) with
      | r -> r land Fs.can_read <> 0
      | exception (Ipc.Remote_error _ | Mynos.Error _) -> true in
    fd, may_write, may_read
  | _ -> Unix.close fd; Fs.fail Fs.denied
  | exception e -> (try Unix.close fd with _ -> ()); raise e

let forget_loan l =
  match Hashtbl.find_opt loans l with
  | Some loan -> Hashtbl.remove loans l; (try Unix.close loan.fd with _ -> ())
  | None -> ()

let loan (caller : Ipc.caller) l =
  match Hashtbl.find_opt loans l with
  | Some loan when loan.borrower_of = caller.pid -> loan
  | Some _ -> Fs.fail Fs.denied
  | None ->
    let fd, may_write, may_read = adopt caller l in
    let loan = { fd; borrower_of = caller.pid; may_write; may_read; obj = None } in
    Hashtbl.replace loans l loan;
    owner caller.pid;
    loan

(* the mapped file a loan is of; not_found: nobody shares it any more *)
let mapped loan =
  match loan.obj with
  | Some o when o.Cache.held && o.users > 0 -> o
  | _ ->
    loan.obj <- Cache.live (Cache.key_of loan.fd);
    match loan.obj with Some o -> o | None -> Fs.fail Fs.not_found

let on_loan caller l f = Mutex.protect lock (fun () -> let loan = loan caller l in f loan (mapped loan))

(* the regions of processes that have ended, or whose program has: another
   has the pid now (doc/decisions/exec.md), and none of them. Before any new
   region: a program's old ones are gone before it has one of its own *)
let forget_dead () =
  let gone = Hashtbl.fold (fun pid n l -> if n >= 0 && times pid = n then l else pid :: l) programs [] in
  List.iter (fun pid ->
      List.iter (fun r -> if List.mem pid r.owners then leave_region r pid) !regions;
      List.iter forget_loan (Hashtbl.fold (fun l x acc -> if x.borrower_of = pid then l :: acc else acc) loans []);
      Hashtbl.remove programs pid) gone

(* a killed program's files, mapped shared: what it wrote goes to them, and
   they are closed, within a second, not when somebody next maps something
   (a memfd's memory goes only then) *)
let look_for_dead () =
  let shared r = match r.kind with
    | Kept { o = { Cache.source = Cache.File _; _ }; mode = Pager.Shared; _ } -> true
    | _ -> false in
  while true do
    Mynos.sleep 1.;
    if List.exists shared !regions then
      Mutex.protect lock (fun () -> try forget_dead () with _ -> ())
  done

let new_region ?(exec = false) ?(at = 0) (caller : Ipc.caller) pages kind =
  forget_dead ();
  owner caller.pid;
  match take pages with
  | None -> failwith "too many pages mapped"
  | Some token ->
    let r = { owners = [ caller.pid ]; page = 0; token; pages; kind } in
    let how = (if writable r then 1 else 0) lor (if exec then 2 else 0) in
    match Cache.region caller.pid pages token how at with
    | page -> regions := { r with page } :: !regions; page
    | exception e -> give_back token pages; raise e

(* ---- the service ---- *)

(* the file is opened here, by us: what its service checks is our right to
   it, not the caller's. A confined program (an agent's task) had any file of
   the system's so, to read and to write (mynos-ih0t). What it asks for is
   held to what its namespace shows, as if it had opened it itself; mountd
   not answering, refused *)
(* (the path to open) *)
let permit (caller : Ipc.caller) path mode =
  (* a user's program (doc/decisions/users.md). The path is looked up in our
     namespace, the system's: from another a file is lent (map_lent), as
     libmynos does: its service has checked who opened it. From the system's,
     the first user's: the services' checks, made here. The RAM disk lends
     nothing, and its files are everybody's to read, and never change: from
     any namespace, but by the name where they are, no link followed after
     this (libc.mynos.2.so's: no shared program started but the first
     user's, mynos-8gdj) *)
  let id = Identity.of_pid caller.pid in
  let path = if id.user = 0 || id.confined then path else begin
    let real = try Unix.realpath path with Unix.Unix_error _ -> path in
    let service, name, _ = Mount.call (Mount.Resolve real) in
    let write = mode = Pager.Shared in
    if Fsguard.ns_of caller.pid <> 0 then begin
      if service = "memrofs" && not write then real else Fs.fail Fs.denied
    end else begin (match service with
    | "fatfs" | "ext2" ->
      (* (the disk's service says: the homes, or the files' modes) *)
      (try Fs.call (Fs.connect service) (Fs.Access (name, Fs.a_read lor (if write then Fs.a_write else 0), caller.pid))
       with Ipc.Remote_error (_, m) -> Fs.fail (Fs.error_of m))
    | "tmpfs" ->
      let u = try (Unix.stat real).Unix.st_uid with Unix.Unix_error _ -> 0 in
      if u <> id.user && (u <> 0 || write) then Fs.fail Fs.denied
    | "memrofs" -> ()
    | _ -> Fs.fail Fs.denied);
      path
    end
  end in
  if Fsguard.confined caller.pid ~service:"" then begin
    let service, name, _ = Mount.call (Mount.Resolve path) in
    Fsguard.guard caller ~service (Fs.Open (name, if mode = Pager.Shared then Fs.o_write else 0))
  end;
  path

(* opened by name: by us no link is followed (libmynos: ELOOP). Where one
   leads is asked for as the path was, and opened as it is then: a link in a
   confined program's folder does not take it out of there *)
let of_file caller path mode =
  let opened path = Cache.of_file path ~writable:(mode = Pager.Shared) ~shared:(mode <> Pager.Private) in
  try
    try opened path
    with Unix.Unix_error (Unix.ELOOP, _, _) ->
      let real = Unix.realpath path in
      opened (permit caller real mode)
  with Unix.Unix_error (e, _, _) -> failwith (Unix.error_message e)

let map caller path offset length mode =
  let path = permit caller path mode in
  if offset < 0 || offset land 4095 <> 0 then failwith "the offset is not a multiple of 4096";
  Mutex.protect lock (fun () ->
      let o = of_file caller path mode in
      let size = Cache.size o in
      let length = if length <= 0 then size - offset else min length (size - offset) in
      if length <= 0 then (Cache.leave o; failwith "nothing to map there");
      match new_region caller ((length + 4095) / 4096) (Kept { o; first = offset / 4096; mode }) with
      | page -> (page, length)
      | exception e -> Cache.leave o; raise e)

let map_at caller (path, offset, length) (mode, exec, at) =
  let path = permit caller path mode in
  if offset < 0 || offset land 4095 <> 0 then failwith "the offset is not a multiple of 4096";
  if length <= 0 || at < 0 then failwith "nothing to map there";
  Mutex.protect lock (fun () ->
      let o = of_file caller path mode in
      match new_region ~exec ~at caller ((length + 4095) / 4096)
              (Kept { o; first = offset / 4096; mode }) with
      | page -> page
      | exception e -> Cache.leave o; raise e)

let map_lent caller (l, path) (offset, length) (mode, exec, at) =
  if offset < 0 || offset land 4095 <> 0 then failwith "the offset is not a multiple of 4096";
  if length <= 0 || at < 0 then failwith "nothing to map there";
  Mutex.protect lock (fun () ->
      let fd, may_write, may_read = adopt caller l in
      if not may_read || (mode = Pager.Shared && not may_write) then (Unix.close fd; Fs.fail Fs.denied);
      let o = Cache.of_fd path fd ~writable:(mode = Pager.Shared) ~shared:(mode <> Pager.Private) in
      match new_region ~exec ~at caller ((length + 4095) / 4096)
              (Kept { o; first = offset / 4096; mode }) with
      | page -> page
      | exception e -> Cache.leave o; raise e)

let shared_memory caller pages =
  if pages <= 0 then failwith "no pages";
  Mutex.protect lock (fun () ->
      new_region caller pages (Kept { o = Cache.memory (); first = 0; mode = Pager.Shared }))

(* a fork's child: its parent's regions, and what the parent maps of them
   (under the lock) *)
let attach parent child =
  List.iter (fun r ->
      if List.mem parent r.owners && not (List.mem child r.owners) then begin
        r.owners <- child :: r.owners;
        match r.kind with
        | Own -> ()
        | Kept { o; first; _ } ->
          for i = 0 to r.pages - 1 do
            match Hashtbl.find_opt o.Cache.pages (first + i) with
            | Some p ->
              List.iter (fun (q, page, t) ->
                  if q = parent && t = r.token + i then p.Cache.maps <- (child, page, t) :: p.maps) p.maps
            | None -> ()
          done
      end) !regions

(* told by the child (programs of before forked_child). Its parent may have
   ended already, and its regions gone with it while the child still has
   their pages: its parent is 0 then, and the child gets nothing. Hence: *)
let forked (caller : Ipc.caller) =
  match List.find_opt (fun p -> p.Mynos.p_pid = caller.pid) (Mynos.processes ()) with
  | None -> ()
  | Some { Mynos.parent; _ } ->
    Mutex.protect lock (fun () ->
        forget_dead ();
        owner caller.pid;
        attach parent caller.pid)

(* told by the parent, in its fork, before it can end (mynos-m3mx.3:
   wineserver's child, gone to the background, lost its program's pages to
   the shared memory it mapped next, whose tokens they were again). A child
   of the caller's that has not become another program yet: it began with
   its parent's count of them (the kernel copies it), so it is that one
   whose regions are the parent's, and forget_dead lets them go when it
   changes *)
let forked_child (caller : Ipc.caller) child =
  match List.find_opt (fun p -> p.Mynos.p_pid = child) (Mynos.processes ()) with
  | Some { Mynos.parent; _ } when parent = caller.pid && child <> caller.pid ->
    Mutex.protect lock (fun () ->
        forget_dead ();
        let n = times caller.pid in
        if n >= 0 && times child = n then begin
          owner caller.pid;
          Hashtbl.replace programs child n;
          attach caller.pid child
        end)
  | _ -> ()

let find_region (caller : Ipc.caller) page =
  match List.find_opt (fun r -> r.page = page && List.mem caller.pid r.owners) !regions with
  | Some r -> r
  | None -> failwith "no such mapping"

let sync_region r = match r.kind with
  | Kept { o; mode = Pager.Shared; _ } -> Cache.sync o
  | _ -> ()

let unmap (caller : Ipc.caller) page =
  Mutex.protect lock (fun () -> leave_region (find_region caller page) caller.pid)

(* ---- the pages ---- *)

(* given away: this process's alone *)
let give (f : Pager.fault) data =
  match Pager.supply f data with
  | () -> incr given; Queue.add (f.pid, f.page, f.token) ring
  | exception Mynos.Error _ -> ()              (* that process has ended meanwhile *)

let most = 16                                  (* pages mapped at one fault *)

(* kept here: mapped, with those after it that are here too, up to one in
   the swap: a page of its own once, written, taken back (its token's entry
   the pager's again), not the file's any more. Mapped with the others it
   was the file's again, what the program wrote lost: Wine's relocations of
   a DLL's tables, explorer's call to where rpcrt4 would have been
   (mynos-m3mx.19) *)
let lend (f : Pager.fault) r (o : Cache.obj) place mode =
  if not (Hashtbl.mem o.pages place) then Cache.load o place;
  let last = f.token - r.token + most in
  let rec run i acc =
    if i >= most || f.token - r.token + i >= min r.pages last then List.rev acc
    else if i > 0 && swapped (f.token + i) then List.rev acc
    else match Hashtbl.find_opt o.pages (place + i) with
      | Some p -> run (i + 1) (p :: acc)
      | None -> List.rev acc in
  let ps = run 0 [] in
  match Cache.share f.pid f.page f.token (Array.of_list (List.map (fun p -> p.Cache.src) ps)) (mode = Pager.Shared) with
  | n ->
    given := !given + n;
    List.iteri (fun i (p : Cache.page) ->
        let m = (f.pid, f.page + i, f.token + i) in
        if not (List.mem m p.maps) then p.maps <- m :: p.maps) ps
  | exception Mynos.Error _ -> ()

let refuse f = (try Pager.refuse f with Mynos.Error _ -> ()); incr refused

let serve_pages sem =
  while true do
    let f = Pager.wait sem in
    Mutex.protect lock (fun () ->
        match region_of f.Pager.token with
        | None -> refuse f
        | Some r ->
          make_room ();
          let back = if swapped f.token then from_swap f.token else None in
          match r.kind, back with
          | _, Some d -> give f d
          | Own, None -> give f ""
          | Kept { o; first; mode }, None ->
            let place = first + f.token - r.token in
            (try
               if mode = Pager.Private && f.write then begin
                 (* its first use a write: a page of its own at once *)
                 if not (Hashtbl.mem o.Cache.pages place) then Cache.load o place;
                 give f (Cache.copy (Hashtbl.find o.Cache.pages place).Cache.src)
               end else lend f r o place mode
             with _ -> refuse f))
  done

let () =
  let sem = Pager.register () in
  ignore (Thread.create serve_pages sem);
  ignore (Thread.create look_for_dead ());
  Pager.serve "pager"
    { Pager.handle = fun (type a) caller (r : a Pager.request) : a ->
          match r with
          | Pager.Map (path, offset, length, mode) -> map caller path offset length mode
          | Pager.Alloc pages ->
            if pages <= 0 then failwith "no pages";
            Mutex.protect lock (fun () -> new_region caller pages Own)
          | Pager.Shared_memory pages -> shared_memory caller pages
          | Pager.Forked -> forked caller
          | Pager.Forked_child child -> forked_child caller child
          | Pager.Map_at (f, how) -> map_at caller f how
          | Pager.Map_lent (f, part, how) -> map_lent caller f part how
          | Pager.Read_at (l, pos, most) ->
            if pos < 0 || most < 0 then Fs.fail Fs.invalid;
            on_loan caller l (fun loan o ->
                if not loan.may_read then Fs.fail Fs.denied;
                Cache.read_at o loan.fd pos (min most Fs.io_max))
          | Pager.Write_at (l, pos, data) ->
            on_loan caller l (fun loan o ->
                if not loan.may_write then Fs.fail Fs.denied;
                Cache.write_at o loan.fd pos data)
          | Pager.Cut (l, size) ->
            on_loan caller l (fun loan o ->
                if not loan.may_write then Fs.fail Fs.denied;
                Cache.cut o loan.fd size)
          | Pager.Give_back l ->
            Mutex.protect lock (fun () -> match Hashtbl.find_opt loans l with
                | Some loan when loan.borrower_of = caller.pid -> forget_loan l
                | _ -> ())
          | Pager.Sync page -> Mutex.protect lock (fun () -> sync_region (find_region caller page))
          | Pager.Unmap page -> unmap caller page
          | Pager.Budget n -> Mutex.protect lock (fun () -> budget := max 4 n; make_room ())
          | Pager.Stats ->
            Mutex.protect lock (fun () ->
                forget_dead ();
                { Pager.regions = List.length !regions; given = !given; refused = !refused;
                  resident = resident (); budget = !budget;
                  swapped_out = !swapped_out; swapped_in = !swapped_in; written = !Cache.written }) }
