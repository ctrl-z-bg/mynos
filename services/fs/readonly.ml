(* What a file service that only reads is made of, but for the file system
   itself: ntfsfs and ext4fs are compiled with it (Drives too). It serves one
   drive, its argument, as the service PREFIX-DRIVE of fs/1 (module Fs), mounted
   read only at /mnt/DRIVE while the drive is there (Drives.watch starts it).
   It has no request that writes to the drive. *)

(* what the disk says cannot be: that request fails, the others go on *)
exception Broken of string
exception Too_large
let broken fmt = Printf.ksprintf (fun s -> raise (Broken s)) fmt

let program = Filename.remove_extension (Filename.basename Sys.argv.(0))
let device = if Array.length Sys.argv > 1 then Sys.argv.(1) else (prerr_endline ("usage: " ^ program ^ " DEVICE"); exit 2)
let say fmt = Printf.ksprintf (fun s -> Mynos.log (program ^ ": " ^ s ^ "\n")) fmt
let give_up fmt = Printf.ksprintf (fun s -> say "%s: %s: not mounted" device s; exit 0) fmt

let dev = match Block.connect ~service:device () with
  | d -> d | exception _ -> give_up "no such drive"

let is_power n = n > 0 && n land (n - 1) = 0

(* ---- little-endian fields (an OCaml int has 31 bits on an i386) ---- *)

let u8 b i = Char.code (Bytes.get b i)
let u16 = Bytes.get_uint16_le
let fits v = if Int64.compare v 0L < 0 || Int64.compare v (Int64.of_int max_int) > 0 then raise Too_large else Int64.to_int v
let u64 b i = fits (Bytes.get_int64_le b i)
let u32 b i = fits (Int64.logand (Int64.of_int32 (Bytes.get_int32_le b i)) 0xFFFFFFFFL)

(* ---- the file system, as it says itself ---- *)

type kind = File | Dir | Link of string | Other

module type VOLUME = sig
  val prefix : string                       (* "ntfs-" *)
  val kilobytes : int                       (* its size *)
  type file
  val root : unit -> file
  val number : file -> int
  val kind : file -> kind
  val step : file -> string -> file         (* a name in a folder; Fs.not_found *)
  val entries : file -> (string * int) list (* a folder's: the lengths, -1 a folder *)
  val info : file -> Fs.info
  type data                                 (* what a file has in it *)
  val data : file -> string -> data         (* opened, by that name; an error of Fs's if it cannot be had *)
  val size : data -> int
  val read : data -> int -> int -> Bytes.t  (* n bytes from there, all of them in it *)
end

module Serve (V : VOLUME) = struct

let service_name = V.prefix ^ device

let parts path = List.filter (fun s -> s <> "") (String.split_on_char '/' (Mount.clean path))

(* a path's file, as ext2fs: a link on the way, or at the end if it is to be
   followed, is an error that says how much of the path is behind and what the
   link says; a folder that is again on its own way down is not entered (into:
   who asks is about to) *)
let lookup ?(into = false) ?(follow = true) path =
  let rec go above d behind = function
    | [] -> d
    | name :: rest ->
      if V.kind d <> Dir then Fs.fail Fs.not_dir;
      let f = V.step d name in
      let above = V.number d :: above in
      if V.kind f = Dir && (into || rest <> []) && List.mem (V.number f) above then Fs.fail Fs.io;
      let behind = behind + String.length name + (if behind > 0 then 1 else 0) in
      match V.kind f with
      | Link text when follow || rest <> [] -> Fs.fail_link behind text
      | _ -> go above f behind rest in
  go [] (V.root ()) 0 (parts path)

let list path =
  let d = lookup ~into:true path in
  if V.kind d <> Dir then Fs.fail Fs.not_dir;
  List.sort compare (V.entries d)

(* ---- open files ---- *)

type desc = {
  client : int;
  file : V.file;
  data : V.data;
  pos : int ref;                (* one for those a fork shares *)
  lender : int;                 (* the pager's: who lent it *)
  mutable holds : bool;         (* the pager's: the file mapped *)
  locks : Fslock.t ref;         (* one for all who have the file open *)
  look : bool;                  (* Fs.o_look *)
}

let descs : (int, desc) Hashtbl.t = Hashtbl.create 16
let next_fd = ref (Fs.pipe_fd - 200)        (* (as fatfs's, and why) *)
let rec new_fd () =
  let n = !next_fd in
  next_fd := if n + 1 >= Fs.pipe_fd then 3 else n + 1;
  if Hashtbl.mem descs n then new_fd () else n
let new_desc d = let fd = new_fd () in Hashtbl.replace descs fd d; fd

let alive pid = match Mynos.process_info pid with
  | Some { Mynos.alive; _ } -> alive
  | None -> false
  | exception Mynos.Error _ -> false

(* (those of programs that ended without closing them) *)
let last_look = ref 0.
let forget_dead () =
  if Hashtbl.length descs > 32 && Mynos.uptime () -. !last_look > 10. then begin
    last_look := Mynos.uptime ();
    let dead = Hashtbl.fold (fun fd d l -> if alive d.client then l else fd :: l) descs [] in
    List.iter (Hashtbl.remove descs) dead
  end

let open_ me name flags =
  let has f = flags land f <> 0 in
  match lookup name with
  | exception Failure m when has Fs.o_creat && Fs.error_of m = Fs.not_found -> Fs.fail Fs.read_only
  | f ->
    if has Fs.o_creat && has Fs.o_excl then Fs.fail Fs.exists;
    (match V.kind f with File -> () | Dir -> Fs.fail Fs.is_dir | Link _ | Other -> Fs.fail Fs.invalid);
    if has Fs.o_write || has Fs.o_trunc then Fs.fail Fs.read_only;
    let data = V.data f name in
    forget_dead ();
    let locks = match Hashtbl.fold (fun _ d l -> if V.number d.file = V.number f then Some d.locks else l) descs None with
      | Some l -> l | None -> ref [] in
    new_desc { client = me; file = f; data; pos = ref 0; lender = 0; holds = false; locks; look = has Fs.o_look }

let owned me fd = match Hashtbl.find_opt descs fd with
  | None -> Fs.fail Fs.not_open
  | Some d when d.client <> me -> Fs.fail Fs.denied
  | Some d -> d

let lock_alive = function
  | Fslock.Process p -> alive p
  | Fslock.Opened pos -> Hashtbl.fold (fun _ d yes -> yes || (d.pos == pos && alive d.client)) descs false

let close me fd d =
  Hashtbl.remove descs fd;
  if !(d.locks) <> [] then begin
    if not d.look then d.locks := Fslock.drop !(d.locks) (Fslock.Process me);
    if not (lock_alive (Fslock.Opened d.pos)) then d.locks := Fslock.drop !(d.locks) (Fslock.Opened d.pos)
  end

(* ---- the service ---- *)

(* the drive ejected (Drives.let_go), as fatfs's *)
let ended : [ `No | `Waits | `Ejected ] ref = ref `No
let eject caller =
  if not (Drives.may_eject caller ~service:service_name) then Fs.fail Fs.denied;
  Drives.not_busy (Hashtbl.fold (fun _ d l ->
      if d.client = Fsguard.pager () then (if d.holds then d.lender :: l else l)
      else if alive d.client then d.client :: l else l) descs []);
  ended := if Drives.let_go ~eject:(not (Drives.from_disks caller)) ~say:(say "%s") ~at:("/mnt/" ^ device) device then `Ejected else `Waits

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (q : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    if !ended <> `No then failwith "not_found: the drive was ejected";
    let caller = match q with
      | Fs.Access (_, _, pid) when pid <> 0 ->
        if (Identity.of_pid me).Identity.user <> 0 then Fs.fail Fs.denied;
        { caller with pid }
      | _ -> caller in
    Fsguard.guard caller ~service:service_name q;
    try
      match q with
      | Fs.Open (name, flags) -> open_ me name flags
      | Fs.Close fd -> close me fd (owned me fd)
      | Fs.Read (fd, max) ->
        let d = owned me fd in
        let n = Stdlib.max 0 (min (min max Fs.io_max) (V.size d.data - !(d.pos))) in
        let s = if n = 0 then "" else Bytes.unsafe_to_string (V.read d.data !(d.pos) n) in
        d.pos := !(d.pos) + n;
        s
      | Fs.Seek (fd, offset, whence) ->
        let d = owned me fd in
        let from = match whence with 0 -> 0 | 1 -> !(d.pos) | 2 -> V.size d.data | _ -> Fs.fail Fs.invalid in
        if from + offset < 0 then Fs.fail Fs.invalid;
        d.pos := from + offset;
        !(d.pos)
      | Fs.List name -> list name
      | Fs.Stat (name, follow) -> V.info (lookup name ~follow)
      | Fs.Fstat fd -> V.info (owned me fd).file
      | Fs.Readlink name -> (match V.kind (lookup name ~follow:false) with Link l -> l | _ -> Fs.fail Fs.invalid)
      | Fs.Access (name, what, _) ->
        ignore (lookup name);
        if what land Fs.a_write <> 0 then Fs.fail Fs.read_only
      | Fs.Space -> (V.kilobytes, 0)
      | Fs.Ready fd -> ignore (owned me fd); Fs.can_read
      | Fs.Wait _ -> Fs.fail Fs.invalid                   (* (tmpfs's pipes') *)
      | Fs.Share (fd, own) ->
        let d = owned me fd in
        new_desc { d with holds = false; pos = if own then ref !(d.pos) else d.pos }
      | Fs.Take (fd, pid) ->
        (match Hashtbl.find_opt descs fd with
         | None -> Fs.fail Fs.not_open
         | Some d -> Hashtbl.replace descs fd { d with client = Fsguard.heir ~fd ~caller:me ~owner:d.client pid })
      | Fs.Identity fd -> (V.number (owned me fd).file, 1)       (* (nothing changes) *)
      | Fs.Lend fd ->
        let d = owned me fd in
        (match Fsguard.pager () with
         | -1 -> Fs.fail Fs.invalid
         | client -> new_desc { d with client; lender = me; look = true; holds = false; pos = ref 0 })
      | Fs.Lent (fd, hold) ->
        let d = owned me fd in
        if me <> Fsguard.pager () then Fs.fail Fs.denied;
        if hold then d.holds <- true;
        (d.lender, false)
      | Fs.Lock (fd, how, bytes) ->
        let d = owned me fd in
        let locks, reply = Fslock.ask !(d.locks) ~alive:lock_alive ~pid:me ~opened:d.pos how bytes in
        Option.iter (fun l -> d.locks := l) locks;
        reply
      | Fs.Finish -> if me <> 1 then eject caller
      | Fs.Write (fd, _) -> ignore (owned me fd); Fs.fail Fs.denied
      | Fs.Truncate (fd, _) -> ignore (owned me fd); Fs.fail Fs.denied
      | Fs.Remove _ | Fs.Rmdir _ | Fs.Mkdir _ | Fs.Rename _ | Fs.Set _ | Fs.Link _ | Fs.Symlink _ -> Fs.fail Fs.read_only
    with
    | Broken why -> say "%s: %s" device why; Fs.fail Fs.io
    | Too_large -> say "%s: a number too large for this machine" device; Fs.fail Fs.invalid
    | (Invalid_argument _ | Not_found | Stack_overflow | Out_of_memory) as e ->
      say "%s: %s" device (Printexc.to_string e); Fs.fail Fs.io }

let mount_and_watch () =
  let at = "/mnt/" ^ device in
  let rec ours n =
    match List.find_opt (fun (name, _, _) -> name = service_name) (Mynos.registered ()) with
    | Some (_, _, pid) -> pid = Mynos.getpid ()
    | None -> n > 0 && (Mynos.sleep 0.05; ours (n - 1)) in
  if not (ours 200) then begin
    say "%s: served by another already: this one ends" device;
    exit 0
  end;
  Drives.mount ~say:(say "%s") at service_name ~ro:true;
  let d = Block.connect ~service:device () in
  let rec gone n =
    n = 0 || match Block.read d 0 1 with _ -> false | exception _ -> Mynos.sleep 0.5; gone (n - 1) in
  while not (!ended = `Ejected || gone 3) do Mynos.sleep 2. done;
  if !ended = `No then begin
    (try Mount.call (Mount.Umount at) with _ -> ());
    say "%s gone: %s unmounted" device at
  end;
  Mynos.sleep 0.2;                             (* (the answer to who ejected it gone out) *)
  exit 0

(* (the file system found good) *)
let run () =
  ignore (Domain.spawn mount_and_watch);
  Fs.serve service_name handle
end
