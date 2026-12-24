(* Files written so that a failure is known: see save.mli. *)

(* (Out_channel.with_open_* closes with close_out_noerr: what was still in
   the channel's buffer, all of a small file, is lost without a word) *)
let writing oc f =
  match let x = f oc in close_out oc; x with
  | x -> x
  | exception e -> close_out_noerr oc; raise e

let with_open_bin path f = writing (open_out_bin path) f
let with_open_text path f = writing (open_out path) f
let with_open_gen flags perm path f = writing (open_out_gen flags perm path) f

(* what is at a path, a link not followed. None: the service does not say *)
type there = Nothing | It of string * string * Fs.info      (* service, name there *)

let look path =
  let path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  match Mount.call (Mount.Resolve path) with
  | exception _ -> None
  | service, name, _ ->
    match Fs.call (Fs.connect service) (Fs.Stat (name, false)) with
    | st -> Some (It (service, name, st))
    | exception Ipc.Remote_error (_, m) when Fs.error_of m = Fs.not_found -> Some Nothing
    | exception _ -> None

let remove path = try Sys.remove path with Sys_error _ -> ()

let file path f =
  match look path with
  | Some Nothing -> (try with_open_bin path f with e -> remove path; raise e)
  | Some (It (_, _, was)) when was.Fs.mode land 0o170000 = 0o100000 && was.Fs.links <= 1 ->
    let beside = path ^ ".new~" in
    (match open_out_bin beside with
     | exception Sys_error _ -> with_open_bin path f        (* (no other file may be made there) *)
     | oc ->
       (match writing oc f with
        | () -> ()
        | exception e -> remove beside; raise e);
       (* (whose it is and what may be done with it, as they were, where the
          disk keeps them) *)
       (match look beside with
        | Some (It (service, name, st)) when (st.Fs.mode, st.Fs.uid, st.Fs.gid) <> (was.Fs.mode, was.Fs.uid, was.Fs.gid) ->
          (try Fs.call (Fs.connect service)
                 (Fs.Set ((-1, name, false), { Fs.no_change with Fs.to_mode = was.Fs.mode land 0o7777; to_uid = was.Fs.uid; to_gid = was.Fs.gid }))
           with _ -> ())
        | _ -> ());
       (match Sys.rename beside path with
        | () -> ()
        | exception e -> remove beside; raise e))
  | _ -> with_open_bin path f                 (* (a link, one of more names, a device: in its place) *)

let text path s = file path (fun oc -> output_string oc s)
