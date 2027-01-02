(* Files' work on the files themselves (mynos-0bvw.3): copying, moving and
   deleting files and whole folders, a step at a time, so that the window
   goes on answering, shows how far it is and can stop it. No window here:
   tests/files_ops runs it on the host too.

   What it promises:
   - a file that was there is replaced only if [replace], and then only once
     the new one is whole (it is written beside it, then renamed);
   - moving, what was not copied whole is not removed;
   - stopped, or failed, no half file stays. *)

let join dir name = if dir = "/" then "/" ^ name else dir ^ "/" ^ name

(* a symbolic link is a thing of its own, never what it leads to: a folder
   deleted or copied with one inside leaves the other place as it is
   (doc/decisions/ext2.md) *)
let link path = match (Unix.lstat path).Unix.st_kind with
  | Unix.S_LNK -> Some (Unix.readlink path)
  | _ -> None
  | exception Unix.Unix_error _ -> None

let is_dir path = (try Sys.is_directory path with Sys_error _ -> false) && link path = None

(* there, a link that leads nowhere too *)
let exists path = Sys.file_exists path || link path <> None

(* FAT knows no capitals: /home/user/A is /home/user/a, on every path
   fatfs serves (the mount table: /home, /etc, /var, /usr/local,
   /mnt/disk0; mynos-ewyy.2) *)
let fat_paths = lazy (
  match Mount.call Mount.List with
  | l -> List.filter_map (fun (e : Mount.entry) -> if e.service = "fatfs" || String.starts_with ~prefix:"fatfs-" e.service
                                                   || String.starts_with ~prefix:"exfat-" e.service then Some e.path else None) l
  | exception _ -> [])

let same_case path =
  if List.exists (fun p -> path = p || String.starts_with ~prefix:(p ^ "/") path) (Lazy.force fat_paths)
  then String.lowercase_ascii path else path

(* [path] is [dir], or in it *)
let within dir path =
  let d = same_case dir and p = same_case path in
  d = "/" || p = d || String.starts_with ~prefix:(d ^ "/") p

(* a name that is free in [dir]: "notes.txt", "notes 2.txt", "notes 3.txt" *)
let free_name dir name =
  if not (exists (join dir name)) then name
  else
    let ext = Filename.extension name in
    let stem = Filename.remove_extension name in
    (* (".profile" is a stem, not an extension) *)
    let stem, ext = if stem = "" then (name, "") else (stem, ext) in
    let rec go n =
      let candidate = Printf.sprintf "%s %d%s" stem n ext in
      if exists (join dir candidate) then go (n + 1) else candidate in
    go 2

(* ---- a job ---- *)

type action =
  | Copy of string * string                 (* a file, or a folder and what is in it *)
  | Move of string * string                 (* renamed; from one service to another, copied *)
  | Chunk of copying
  | Remove_dir of string                    (* empty by now *)
  | Delete of string                        (* a file, or a folder and what is in it *)

and copying = {
  src : string; dst : string;
  temp : string;                            (* where it is written *)
  ic : in_channel; oc : out_channel;
  remove : bool;                            (* the source, once it is whole: a move *)
}

type job = {
  verb : string;                            (* "copied", "moved", "deleted" *)
  replace : bool;
  mutable todo : action list;
  mutable current : string;                 (* the file it is at *)
  mutable files : int;                      (* done *)
  mutable bytes : int64;
  mutable state : [ `Running | `Done | `Failed of string | `Stopped ];
}

let make verb replace todo =
  { verb; replace; todo; current = ""; files = 0; bytes = 0L; state = `Running }

exception Refused of string
let refuse fmt = Printf.ksprintf (fun s -> raise (Refused s)) fmt

(* the files whose names are already in [dir]: to ask about *)
let clashes paths dir =
  List.filter (fun p -> Filename.dirname p <> dir && exists (join dir (Filename.basename p))) paths

(* [paths] into the folder [dir], with their names. [clash]: what becomes of
   a name that is there already. Copied where they are, they get another
   name *)
let paste ~cut ~(clash : [ `Keep_both | `Replace ]) paths dir =
  let targets = Hashtbl.create 8 in
  let todo = List.filter_map (fun src ->
      let name = Filename.basename src in
      let here = Filename.dirname src = dir in
      if not (exists src) then refuse "%s is no longer there" src;
      if is_dir src && within src dir then refuse "the folder %s cannot go into itself" name;
      if cut && here then None
      else begin
        let name = if here || clash = `Keep_both then free_name dir name else name in
        let dst = join dir name in
        (* a/x and b/x together *)
        let key = same_case dst in
        if Hashtbl.mem targets key then refuse "two of them are called %s" name;
        Hashtbl.add targets key ();
        (* (a folder that holds the target replaced by it: lost) *)
        if clash = `Replace && exists dst && within dst src then
          refuse "%s is inside what it would replace" name;
        if exists dst && is_dir dst <> is_dir src then
          refuse "%s: a folder and a file of the same name" name;
        Some (if cut then Move (src, dst) else Copy (src, dst))
      end) paths in
  make (if cut then "moved" else "copied") (clash = `Replace) todo

let delete paths = make "deleted" false (List.map (fun p -> Delete p) paths)

(* ---- a step of it ---- *)

let chunk = 65536
let buffer = Bytes.create chunk

let children dir = Array.to_list (Sys.readdir dir) |> List.sort compare

let abandon c =
  close_in_noerr c.ic;
  close_out_noerr c.oc;
  try Sys.remove c.temp with Sys_error _ -> ()

(* a name beside [dst] that nobody has *)
let temp_for dst =
  let dir = Filename.dirname dst in
  let rec go n =
    let t = join dir (Printf.sprintf "~copy%d.tmp" n) in
    if exists t then go (n + 1) else t in
  go 1

(* a link copied: another that says the same *)
let copy_link job text src dst remove =
  if exists dst then
    if job.replace then Sys.remove dst else refuse "%s is already there" dst;
  (match Unix.symlink text dst with
   | () -> ()
   | exception Unix.Unix_error (Unix.EPERM, _, _) -> refuse "%s is a link, and that disk has none" (Filename.basename src)
   | exception Unix.Unix_error (e, _, _) -> refuse "%s: %s" dst (Unix.error_message e));
  job.files <- job.files + 1;
  if remove then Sys.remove src

let start_copy job src dst remove =
  if exists dst && not job.replace then refuse "%s is already there" dst;
  let ic = open_in_bin src in
  let temp = temp_for dst in
  match open_out_bin temp with
  | oc -> Chunk { src; dst; temp; ic; oc; remove }
  | exception e -> close_in_noerr ic; raise e

let finish job c =
  let expected = In_channel.length c.ic in
  close_in c.ic;
  (* (a full disk may show only here) *)
  (match close_out c.oc with
   | () -> ()
   | exception e -> (try Sys.remove c.temp with Sys_error _ -> ()); raise e);
  if In_channel.with_open_bin c.temp In_channel.length <> expected then
    refuse "%s was not written whole" c.dst;
  (* the one it replaces steps aside, and comes back if this one cannot
     take its place (a rename onto a file: refused, or not, by the service) *)
  let aside = if exists c.dst then Some (temp_for c.dst) else None in
  Option.iter (Sys.rename c.dst) aside;
  (match Sys.rename c.temp c.dst with
   | () -> ()
   | exception e -> Option.iter (fun old -> Sys.rename old c.dst) aside; raise e);
  Option.iter Sys.remove aside;
  job.files <- job.files + 1;
  if c.remove then Sys.remove c.src

let tree job src dst ~remove =
  if not (exists dst) then Sys.mkdir dst 0o755;
  let inside = List.map (fun n ->
      if remove then Move (join src n, join dst n) else Copy (join src n, join dst n)) (children src) in
  job.todo <- inside @ (if remove then [ Remove_dir src ] else []) @ job.todo

let act job = function
  | Copy (src, dst) | Move (src, dst) as a ->
    let remove = match a with Move _ -> true | _ -> false in
    job.current <- src;
    let renamed =
      remove && not (exists dst)
      && (match Sys.rename src dst with () -> true | exception Sys_error _ -> false) in
    if renamed then job.files <- job.files + 1
    else if is_dir src then tree job src dst ~remove
    else begin match link src with
      | Some text -> copy_link job text src dst remove
      | None -> job.todo <- start_copy job src dst remove :: job.todo
    end
  | Chunk c ->
    (match input c.ic buffer 0 chunk with
     | 0 -> finish job c
     | n ->
       output c.oc buffer 0 n;
       job.bytes <- Int64.add job.bytes (Int64.of_int n);
       job.todo <- Chunk c :: job.todo
     | exception e -> abandon c; raise e)
  | Remove_dir d -> Sys.rmdir d
  | Delete p ->
    job.current <- p;
    if is_dir p then
      match children p with
      | [] -> Sys.rmdir p; job.files <- job.files + 1
      | inside -> job.todo <- List.map (fun n -> Delete (join p n)) inside @ (Delete p :: job.todo)
    else begin Sys.remove p; job.files <- job.files + 1 end

let step job =
  match job.state, job.todo with
  | `Running, [] -> job.state <- `Done
  | `Running, a :: rest ->
    job.todo <- rest;
    (try act job a with
     | Sys_error m | Refused m | Failure m ->
       (match a with Chunk c -> abandon c | _ -> ());
       job.todo <- [];
       job.state <- `Failed m)
  | _ -> ()

let stop job =
  if job.state = `Running then begin
    List.iter (function Chunk c -> abandon c | _ -> ()) job.todo;
    job.todo <- [];
    job.state <- `Stopped
  end

(* for at most so many seconds: the window's frame goes on then *)
let run ~now seconds job =
  let until = now () +. seconds in
  while job.state = `Running && (step job; now () < until) do () done

(* how many files and folders are in these, themselves too, at most [limit] *)
let count ?(limit = 1000) paths =
  let rec go n = function
    | [] -> n
    | _ when n >= limit -> limit
    | p :: rest ->
      let inside = if is_dir p then (try List.map (join p) (children p) with Sys_error _ -> []) else [] in
      go (n + 1) (inside @ rest) in
  go 0 paths
