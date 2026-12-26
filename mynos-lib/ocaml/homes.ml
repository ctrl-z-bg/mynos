(* Each user's home: see homes.mli. *)

type t = {
  service : string;
  read : unit -> string option;
  mutable homes : (string * int) list;        (* "ale", 1001 *)
  mutable at : float;                         (* read when; -1.: to be read *)
}

let make ~service ~read = { service; read; homes = []; at = -1. }

(* read again after a change of the file (its writer may still be writing:
   and every five seconds) *)
let homes t =
  let now = Mynos.uptime () in
  if t.at < 0. || now -. t.at > 5. then begin
    t.at <- now;
    let users = match t.read () with
      | Some text -> (match Users.parse text with [], _ -> Users.default | us, _ -> us)
      | None | exception _ -> Users.default in
    t.homes <- List.filter_map (fun (u : Users.entry) ->
        match String.split_on_char '/' u.e_home with
        | [ ""; "home"; h ] -> Some (h, u.e_number) | _ -> None) users
  end;
  t.homes

(* FAT does not tell capitals (Fsguard's; mynos-5nvd) *)
let plain t name =
  let name = Mount.clean name in
  if t.service = "fatfs" then String.lowercase_ascii name else name

let owner_of_home t h = List.assoc_opt h (List.map (fun (n, i) -> (plain t n, i)) (homes t))

let owner t name = match String.split_on_char '/' (plain t name) with
  | "home" :: h :: _ -> Option.value ~default:0 (owner_of_home t h)
  | _ -> 0

let check t (id : Identity.t) name ~write =
  let deny () = Fs.fail Fs.denied in
  (* (an administrator's agent is not in the group, or is held by its fence:
     Fsguard) *)
  let admin = Identity.in_group id Identity.admin_group in
  match String.split_on_char '/' (plain t name) with
  | [ "home" ] -> if write then deny ()
  | "home" :: h :: rest ->
    (match owner_of_home t h with
     | Some n when n = id.user -> if write && rest = [] then deny ()
     | Some _ -> deny ()
     | None when h = "shared" ->
       if not (Identity.in_group id Identity.shared_group) || (write && rest = []) then deny ()
     | None -> if not admin then deny ())
  | _ -> if write && not admin then deny ()

let guard (type a) t (id : Identity.t) (r : a Fs.request) =
  let names = match r with
    | Fs.Open (n, flags) -> [ n, flags land Fs.(o_write lor o_creat lor o_trunc lor o_append) <> 0 ]
    | Fs.List n | Fs.Stat (n, _) | Fs.Readlink n -> [ n, false ]
    (* (to write in a folder is to make something there: one's home is written in, and
       not taken away) *)
    | Fs.Access (n, what, _) -> (n, false) :: (if what land Fs.a_write <> 0 then [ n ^ "/new", true ] else [])
    | Fs.Remove n | Fs.Mkdir n | Fs.Rmdir n | Fs.Set ((-1, n, _), _) | Fs.Symlink (_, n) -> [ n, true ]
    | Fs.Rename (a, b) | Fs.Link (a, b) -> [ a, true; b, true ]
    | _ -> [] in
  if names <> [] then begin
    if id.user <> 0 then List.iter (fun (n, write) -> check t id n ~write) names;
    if List.exists (fun (n, write) -> write && String.starts_with ~prefix:"etc/users" (plain t n)) names
    then t.at <- -1.
  end;
  (* (a file is not given away: whose it is, the system says) *)
  match r with
  | Fs.Set (_, c) when c.Fs.to_uid >= 0 || c.Fs.to_gid >= 0 ->
    if id.user <> 0 && ((c.Fs.to_uid >= 0 && c.Fs.to_uid <> id.user)
                        || (c.Fs.to_gid >= 0 && c.Fs.to_gid <> id.user && not (List.mem c.Fs.to_gid id.groups)))
    then Fs.fail Fs.denied
  | _ -> ()
