(* The mount commands (mynos-ewyy.1, doc/decisions/filesystem.md), one
   program by six names, as it is called:

     mount                      the table of our namespace
     mount [-r] SERVICE PATH    a file service's root at PATH (-r: read-only)
     umount PATH                no longer there
     bind [-r] FROM TO          TO is what FROM is (a service's folder)
     ns                         our namespace: its number and its table
     ns new [COMMAND ARGS...]   a namespace of our own, a copy of this one,
                                for COMMAND (sh's; without one, a shell):
                                what it mounts or binds stays in it
     ns -p PROFILE [NAME=VALUE...] [COMMAND ARGS... | -- PROGRAM ARGS...]
                                confined (mynos-ewyy.4): a namespace made
                                from /etc/profiles/PROFILE ($NAMEs given),
                                where the file services let COMMAND reach
                                its table only and a mount or a bind is
                                asked of a person; after --, PROGRAM run
                                itself (a .byte by ocamlrun), not by sh
     df [-h]                    each mount's service: size, used, free
     eject [DRIVE]              a drive (usb0, or /mnt/usb0) written, unmounted
                                and let go: it can be taken out; without one,
                                the drives there are

   They ask mountd (Mount, mount/1). The paths are made absolute against
   the current directory. On the RAM disk as mount.byte, and umount, bind,
   ns, df and eject: scripts of sh's, "#!!ocamlrun /bin/mount.byte --as NAME"
   (mount_main.ml: Mount is the library's module). *)

let name, args =
  match List.tl (Array.to_list Sys.argv) with
  | "--as" :: n :: args -> n, args
  | args ->
    let n = Filename.basename Sys.argv.(0) in
    Option.value ~default:n (Filename.chop_suffix_opt ~suffix:".byte" n), args

(* our namespace: the kernel's (native 47, MYNOS_NS_OF, 0: ours) *)
external namespace_raw : int -> int -> int -> int = "caml_mynos_namespace"

let fail fmt = Printf.ksprintf (fun s -> prerr_endline (name ^ ": " ^ s); exit 1) fmt

let call r =
  try Mount.call r with
  | Ipc.Remote_error (_, m) -> fail "%s" m
  | Mynos.Error (_, code) -> fail "no mountd (%s)" (Mynos.error_name code)

let absolute p = if Filename.is_relative p then Filename.concat (Sys.getcwd ()) p else p

let show_table () =
  List.iter (fun (e : Mount.entry) ->
      Printf.printf "%s%s on %s%s\n" e.service
        (if e.root = "" then "" else ":" ^ e.root) e.path (if e.ro then " (ro)" else ""))
    (call Mount.List)

let human kb =
  let b = float_of_int kb *. 1024. in
  if b >= 1073741824. then Printf.sprintf "%.1fG" (b /. 1073741824.)
  else if b >= 1048576. then Printf.sprintf "%.1fM" (b /. 1048576.)
  else Printf.sprintf "%dK" kb

(* each service mounted, not its folders bound elsewhere (the disk at
   /mnt/disk0, not /etc, /home...) *)
let df h =
  let show kb = if h then human kb else string_of_int kb in
  Printf.printf "%-10s %9s %9s %9s %5s  %s\n" "Service" (if h then "Size" else "1K-blocks")
    "Used" "Free" "Use%" "Mounted on";
  List.iter (fun (e : Mount.entry) ->
      match Fs.call (Fs.connect e.service) Fs.Space with
      | size, free ->
        let used = max 0 (size - free) in
        Printf.printf "%-10s %9s %9s %9s %4d%%  %s\n" e.service (show size) (show used)
          (show free) (if size > 0 then (used * 100 + size - 1) / size else 0) e.path
      | exception _ -> Printf.eprintf "df: %s (%s): no answer\n" e.service e.path)
    (List.filter (fun (e : Mount.entry) -> e.root = "") (call Mount.List))

(* the drives beside the system's: a file service's own folder in /mnt *)
let drives () =
  List.filter (fun (e : Mount.entry) ->
      e.root = "" && e.path <> "/mnt/disk0" && Filename.dirname e.path = "/mnt") (call Mount.List)

let eject = function
  | None ->
    (match drives () with
     | [] -> print_endline "no drives to take out"
     | l -> List.iter (fun (e : Mount.entry) -> Printf.printf "%s on %s\n" (Filename.basename e.path) e.path) l)
  | Some d ->
    let path = if String.contains d '/' then Mount.clean (absolute d) else "mnt/" ^ d in
    match List.find_opt (fun (e : Mount.entry) -> Mount.clean e.path = path) (drives ()) with
    | None -> fail "%s: no such drive (eject alone: those there are)" d
    | Some e ->
      match Fs.call (Fs.connect e.service) Fs.Finish with
      | () -> Printf.printf "%s can be taken out\n" (Filename.basename e.path)
      | exception Ipc.Remote_error (_, m) ->
        fail "%s: %s" d (if String.starts_with ~prefix:"denied" m then "not a drive that can be taken out from here" else m)
      | exception Mynos.Error (_, code) -> fail "%s: %s" d (Mynos.error_name code)

(* a command of sh's in the new namespace (a shell without one), or a
   program itself (after --); its exit status ours *)
let run_in id args =
  let argv = match args with
    | "--" :: prog :: rest ->
      if Filename.check_suffix prog ".byte" then Array.of_list ("ocamlrun" :: prog :: rest)
      else Array.of_list (prog :: rest)
    | [] -> [| "ocamlrun"; "/bin/sh.byte" |]
    | cmd -> [| "ocamlrun"; "/bin/sh.byte"; "-c"; String.concat " " cmd |] in
  if args = [] then Printf.printf "ns: namespace %d (exit: back to the one before)\n%!" id;
  match Mynos.wait (Mynos.spawn argv.(0) argv) with
  | Mynos.Exited n -> exit n
  | Mynos.Signaled s -> exit (128 + s)

let run_in_new args = run_in (call Mount.Unshare) args

(* ns -p PROFILE NAME=VALUE... [COMMAND]: confined *)
let run_confined profile args =
  let rec vars acc = function
    | a :: rest when a <> "--" && String.contains a '=' ->
      let i = String.index a '=' in
      vars ((String.sub a 0 i, String.sub a (i + 1) (String.length a - i - 1)) :: acc) rest
    | rest -> List.rev acc, rest in
  let vs, cmd = vars [] args in
  (* (its console, a terminal's window or the machine's: the profile's
     "service $CONSOLE", mynos-belk) *)
  let console = Option.value (Sys.getenv_opt "MYNOS_CONSOLE") ~default:"console" in
  (* what the machine's owner adds to a profile's services: /etc/fences, a
     line each: PROFILE SERVICE... *)
  let added = match In_channel.with_open_text "/etc/fences" In_channel.input_all with
    | exception Sys_error _ -> []
    | text ->
      List.concat_map (fun l ->
          let l = match String.index_opt l '#' with Some i -> String.sub l 0 i | None -> l in
          match List.filter (( <> ) "") (String.split_on_char ' ' (String.trim l)) with
          | p :: services when p = profile -> services
          | _ -> []) (String.split_on_char '\n' text) in
  let services = if added = [] then [] else [ "SERVICES", String.concat "," added ] in
  let given (n, _) = not (List.mem_assoc n vs) in
  run_in (call (Mount.Confine (profile, vs @ List.filter given (("CONSOLE", console) :: services)))) cmd

let () =
  (* named after the command (umount, ns, df), not mount (mynos-32ji) *)
  (try Thread_info.set_name name with _ -> ());
  match name, args with
  | "mount", [] -> show_table ()
  | "mount", ([ service; path ] | [ "-r"; service; path ] as a) ->
    call (Mount.Mount (absolute path, service, List.hd a = "-r"))
  | "umount", [ path ] -> call (Mount.Umount (absolute path))
  | "bind", ([ from; to_ ] | [ "-r"; from; to_ ] as a) ->
    call (Mount.Bind (absolute from, absolute to_, List.hd a = "-r"))
  | "ns", [] -> Printf.printf "namespace %d\n" (namespace_raw 0 0 0); show_table ()
  | "ns", "new" :: cmd -> run_in_new cmd
  | "ns", "-p" :: profile :: rest -> run_confined profile rest
  | "df", ([] | [ "-h" ] as a) -> df (a <> [])
  | "eject", [] -> eject None
  | "eject", [ d ] -> eject (Some d)
  | "mount", _ -> fail "usage: mount [-r] SERVICE PATH (none: the table)"
  | "umount", _ -> fail "usage: umount PATH"
  | "bind", _ -> fail "usage: bind [-r] FROM TO"
  | "ns", _ -> fail "usage: ns [new [COMMAND ARGS...] | -p PROFILE [NAME=VALUE...] [COMMAND | -- PROGRAM ARGS]]"
  | "df", _ -> fail "usage: df [-h]"
  | "eject", _ -> fail "usage: eject [DRIVE]"
  | _ -> fail "called as mount, umount, bind, ns, df or eject"
