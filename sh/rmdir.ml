(* rmdir, built into sh: the arguments of GNU's (coreutils', the rmdir
   bash runs on Linux), and what it does with them.

     rmdir [OPTION]... DIRECTORY...
           --ignore-fail-on-non-empty  a folder not empty is no error (nor
                           one that cannot be removed, denied, but has
                           something in it)
       -p, --parents       the folders of its path too, from the last
                           (rmdir -p a/b: rmdir a/b a), until one fails
       -v, --verbose       each folder, said before it is removed
           --help, --version

   Options anywhere among the folders (until --), short ones together
   (-pv), long ones shortened (--ignore). The messages are GNU's, the
   names quoted as it quotes them: tests/sh/coreutils.sh compares the two. *)

open Gnu

let help = "Usage: rmdir [OPTION]... DIRECTORY...\n\
            Remove the DIRECTORY(ies), if they are empty.\n\
            \n\
           \      --ignore-fail-on-non-empty\n\
           \                  ignore each failure to remove a non-empty directory\n\
           \  -p, --parents   remove DIRECTORY and its ancestors;\n\
           \                  e.g., 'rmdir -p a/b' is similar to 'rmdir a/b a'\n\
           \  -v, --verbose   output a diagnostic for every directory processed\n\
           \      --help      display this help and exit\n\
           \      --version   output version information and exit\n"

let shorts = [ 'p', ("parents", No); 'v', ("verbose", No) ]
let longs = [ "ignore-fail-on-non-empty", No; "parents", No; "verbose", No;
              "help", No; "version", No ]

(* a path without its last slashes ("/" stays) *)
let strip d =
  let rec last i = if i > 0 && d.[i] = '/' then last (i - 1) else i in
  if d = "" then d else String.sub d 0 (last (String.length d - 1) + 1)

(* run ARGS: what it says, on out (-v, --help) and err (a line each, as
   GNU's: "rmdir: ..."); the status *)
let run ~out ~err ~version args =
  command "rmdir" ~err @@ fun () ->
  let parents = ref false and verbose = ref false and ignore_full = ref false in
  let set l _ = match l with
    | "parents" -> parents := true
    | "verbose" -> verbose := true
    | "ignore-fail-on-non-empty" -> ignore_full := true
    | "help" -> out help; raise Done
    | _ -> out (Printf.sprintf "rmdir (MyNOS sh) %s\n" version); raise Done in
  match getopt ~shorts ~longs ~set args with
  | [] -> raise (Usage "missing operand")
  | dirs ->
    let status = ref 0 in
    let failed fmt = Printf.ksprintf (fun s -> err ("rmdir: " ^ s); status := 1) fmt in
    let say d = if !verbose then out ("rmdir: removing directory, " ^ quote d ^ "\n") in
    let remove d = match Unix.rmdir d with
      | () -> None
      | exception Unix.Unix_error (e, _, _) -> Some e in
    (* --ignore-fail-on-non-empty: not empty, or not to be touched but
       with something in it (GNU's: EACCES, EPERM, EROFS, EBUSY) *)
    let ignorable e d =
      !ignore_full
      && (match e with
          | Unix.ENOTEMPTY | Unix.EEXIST -> true
          | Unix.EACCES | Unix.EPERM | Unix.EROFS | Unix.EBUSY ->
            (try Sys.readdir d <> [||] with Sys_error _ -> false)
          | _ -> false) in
    (* l/, l a link to a folder: rmdir does not follow it *)
    let link_not_followed d =
      String.length d > 1 && d.[String.length d - 1] = '/'
      && (match Unix.stat d with
          | st -> st.Unix.st_kind = Unix.S_DIR
          | exception Unix.Unix_error (Unix.ENOTDIR, _, _) -> false
          | exception Unix.Unix_error _ -> true)
      && (try (Unix.lstat (strip d)).Unix.st_kind = Unix.S_LNK with Unix.Unix_error _ -> false) in
    (* -p: the folders before the last slash, one after the other *)
    let rec up d =
      match String.rindex_opt d '/' with
      | None -> ()
      | Some i ->
        let rec back i = if i > 0 && d.[i] = '/' then back (i - 1) else i in
        let p = String.sub d 0 (back i + 1) in
        say p;
        match remove p with
        | None -> if p <> d then up p
        | Some e when ignorable e p -> ()
        | Some e ->
          failed "failed to remove %s%s: %s" (if e = Unix.ENOTDIR then "" else "directory ")
            (quote p) (Unix.error_message e) in
    List.iter (fun d ->
        say d;
        match remove d with
        | None -> if !parents then up (strip d)
        | Some e when ignorable e d -> ()
        | Some Unix.ENOTDIR when link_not_followed d ->
          failed "failed to remove %s: Symbolic link not followed" (quote d)
        | Some e -> failed "failed to remove %s: %s" (quote d) (Unix.error_message e))
      dirs;
    !status
