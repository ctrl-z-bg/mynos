(* svcfs: every typed service a folder (mynos-ewyy.6,
   doc/decisions/filesystem.md, proposal C), mounted at /svc (/etc/fstab):

     /svc                      the services registered here
     /svc/NAME/schema.json     its description (describe), as JSON: its
                               protocol, its requests, their arguments
                               and replies as JSON Schemas
     /svc/NAME/REQUEST         a request that changes nothing and takes no
                               argument, made when the file is first read
                               (not by a stat; size 0 until then; 10 s at
                               most): its reply, as JSON (cat
                               /svc/pistat/status)

   One bridge for all, since every typed service describes itself
   (Ipc.describe, module Tools: the agents' tools are made the same way).
   Read-only; a service that does not describe itself is an empty
   folder; svcfs itself is not there (its folder is /svc). *)

let log m = Mynos.log ("svcfs: " ^ m)

(* the services here: names without "/" (not another machine's) *)
(* the services shown: not svcfs itself (its folder is /svc: describing
   itself, or reading its own space, while it answers would wait on
   itself for ever; find / did) *)
let services () =
  List.filter_map (fun (n, _, _) ->
      if String.contains n '/' || n = "svcfs" then None else Some n)
    (try Registry.call Registry.List with _ -> [])
  |> List.sort_uniq compare

(* a request's answer waited for this long at most: a service that does
   not answer is an error in the file, not svcfs stuck *)
let request_timeout = 10.

let described name = try Some (Ipc.describe ~timeout:1. name) with _ -> None

let readable (r : Ipc.request_doc) = r.safe && r.args = Wire.Unit

let schema_json (d : Ipc.description) =
  Json.Object [
    "protocol", Json.String d.protocol;
    "summary", Json.String d.summary;
    "requests", Json.Array (List.map (fun (r : Ipc.request_doc) ->
        Json.Object [
          "name", Json.String r.name; "doc", Json.String r.doc;
          "safe", Json.Bool r.safe;
          "args", Tools.args_schema r.args; "reply", Tools.schema r.reply ]) d.requests) ]

(* a file's contents: whether it is there is known when it is opened; a
   request runs at its first read (as /proc's files on Unix: a stat, an
   open and a close, does not run it, and its size is 0 until then; find,
   ls -l and du stat every file) *)
let contents path =
  match String.split_on_char '/' (Mount.clean path) with
  | [ "svcfs"; _ ] -> Fs.fail Fs.not_found
  | [ name; "schema.json" ] ->
    (match described name with
     | Some d -> Lazy.from_val (Json.to_string (schema_json d) ^ "\n")
     | None -> Fs.fail Fs.not_found)
  | [ name; req ] ->
    (match described name with
     | Some d ->
       (match List.find_opt (fun (t : Tools.t) -> t.request.name = req && readable t.request)
                (Tools.of_description name d) with
        | Some t ->
          lazy (try Tools.call ~timeout:request_timeout t "{}" ^ "\n"
                with Ipc.Remote_error (_, m) | Failure m ->
                  "{\"error\": " ^ Json.to_string (Json.String m) ^ "}\n")
        | None -> Fs.fail Fs.not_found)
     | None -> Fs.fail Fs.not_found)
  | [ "" ] -> Fs.fail Fs.is_dir
  | [ name ] -> Fs.fail (if List.mem name (services ()) then Fs.is_dir else Fs.not_found)
  | _ -> Fs.fail Fs.not_found

let files : (int, int * string Lazy.t * int ref) Hashtbl.t = Hashtbl.create 8   (* fd: owner, data, pos *)
let next = ref 3
let lock = Mutex.create ()

let file (caller : Ipc.caller) fd =
  match Mutex.protect lock (fun () -> Hashtbl.find_opt files fd) with
  | Some (owner, d, pos) when owner = caller.pid -> (d, pos)
  | _ -> Fs.fail Fs.not_open

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (r : a Fs.request) : a ->
    match r with
    | Fs.Open (path, flags) ->
      if flags land Fs.(o_write lor o_creat lor o_trunc lor o_append) <> 0 then Fs.fail Fs.read_only;
      (* a request here is made by us, the system's: an administrator's, or a
         user would ask with our name (doc/decisions/users.md) *)
      if Filename.basename path <> "schema.json" && not (Identity.in_group (Identity.of_pid caller.pid) Identity.admin_group)
      then Fs.fail Fs.denied;
      let d = contents path in
      Mutex.protect lock (fun () ->
          let fd = !next in
          incr next;
          Hashtbl.replace files fd (caller.pid, d, ref 0);
          fd)
    | Fs.Close fd -> ignore (file caller fd); Mutex.protect lock (fun () -> Hashtbl.remove files fd)
    | Fs.Read (fd, n) ->
      let d, pos = file caller fd in
      let d = Lazy.force d in
      let k = max 0 (min (min n Fs.io_max) (String.length d - !pos)) in
      let s = String.sub d !pos k in
      pos := !pos + k; s
    | Fs.Seek (fd, off, whence) ->
      let d, pos = file caller fd in
      (* the end: 0 for a request not read yet (not run by a stat) *)
      let len () = if Lazy.is_val d then String.length (Lazy.force d) else 0 in
      let p = match whence with 0 -> off | 1 -> !pos + off | 2 -> len () + off
                              | _ -> Fs.fail Fs.invalid in
      if p < 0 then Fs.fail Fs.invalid;
      pos := p; p
    | Fs.List path ->
      (match String.split_on_char '/' (Mount.clean path) with
       | [ "" ] -> List.map (fun n -> (n, -1)) (services ())
       | [ name ] ->
         if not (List.mem name (services ())) then Fs.fail Fs.not_found;   (* svcfs too *)
         (match described name with
          | Some d -> ("schema.json", 0)
                      :: List.filter_map (fun (r : Ipc.request_doc) ->
                          if readable r then Some (r.name, 0) else None) d.requests
          | None -> [])
       | _ -> Fs.fail Fs.not_dir)
    | Fs.Write _ | Fs.Remove _ | Fs.Mkdir _ | Fs.Rmdir _ | Fs.Rename _ | Fs.Truncate _ ->
      Fs.fail Fs.read_only
    | Fs.Ready fd -> ignore (file caller fd); Fs.can_read
    | Fs.Wait _ | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _
    | Fs.Lend _ | Fs.Lent _ | Fs.Stat _ | Fs.Fstat _ | Fs.Set _ | Fs.Link _ | Fs.Symlink _ | Fs.Readlink _
    | Fs.Finish | Fs.Access _ -> Fs.fail Fs.invalid
    | Fs.Space -> (0, 0) }

let () =
  log "service fs/1 as svcfs: /svc, the typed services as folders";
  Fs.serve "svcfs" handle
