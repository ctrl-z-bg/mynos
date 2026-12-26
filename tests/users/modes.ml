(* modes OP...: what a program of this user gets from the files' modes and owners
   (mynos-t6ra.5, tests/users/modes.py): each OP, words apart by ",", done in its
   order: "modes: OP: ok" (or what it says), or the error's name.
     read,F write,F append,F both,F   opened so (write: to write only)
     make,F,MODE  dir,D,MODE  rmdir,D  rm,F  mv,A,B  ln,A,B  sym,TEXT,F
     chmod,F,MODE  chown,F,UID,GID  touch,F (now)  date,F,SECONDS  ls,D
     stat,F  (mode uid gid)   access,F,rwx   umask,MODE   trunc,F  map,F *)
open Unix
module P = Ipc.Make (Pager.Protocol)
let op s =
  let oct = fun m -> int_of_string ("0o" ^ m) in
  let opened f flags = close (openfile f flags 0) in
  match String.split_on_char ',' s with
  | [ "read"; f ] -> opened f [ O_RDONLY ]; "ok"
  | [ "write"; f ] -> opened f [ O_WRONLY ]; "ok"
  | [ "append"; f ] -> let d = openfile f [ O_WRONLY; O_APPEND ] 0 in ignore (write_substring d "x\n" 0 2); close d; "ok"
  | [ "both"; f ] -> opened f [ O_RDWR ]; "ok"
  | [ "make"; f; m ] -> let d = openfile f [ O_WRONLY; O_CREAT; O_EXCL ] (oct m) in ignore (write_substring d "y\n" 0 2); close d; "ok"
  | [ "dir"; d; m ] -> mkdir d (oct m); "ok"
  | [ "fifo"; f ] -> mkfifo f 0o600; "ok"
  (* (the date of the last change: as it is a second and a half after a write, though the
     disk has it by then; as it is after a chmod refused; later after one that is done) *)
  | [ "dates"; f ] ->
    let c () = (stat f).st_ctime in
    let d = openfile f [ O_WRONLY; O_CREAT ] 0o644 in ignore (write_substring d "z" 0 1); close d;
    let a = c () in sleepf 2.5;
    let b = c () in chmod f 0o600; let e = c () in
    Printf.sprintf "%b %b %b" (a = b) (e > b) ((stat f).st_mtime = a)
  | [ "rmdir"; d ] -> rmdir d; "ok"
  | [ "rm"; f ] -> unlink f; "ok"
  | [ "mv"; a; b ] -> rename a b; "ok"
  | [ "ln"; a; b ] -> link a b; "ok"
  | [ "sym"; t; f ] -> symlink t f; "ok"
  | [ "chmod"; f; m ] -> chmod f (oct m); "ok"
  | [ "chown"; f; u; g ] -> chown f (int_of_string u) (int_of_string g); "ok"
  | [ "touch"; f ] -> utimes f 0. 0.; "ok"
  | [ "date"; f; t ] -> utimes f (float_of_string t) (float_of_string t); "ok"
  | [ "ls"; d ] -> closedir (opendir d); String.concat " " (List.sort compare (List.filter (fun n -> n <> "." && n <> "..") (Array.to_list (Sys.readdir d))))
  | [ "stat"; f ] -> let s = lstat f in Printf.sprintf "%o %d %d" s.st_perm s.st_uid s.st_gid
  | [ "access"; f; w ] ->
    access f (List.filter_map (function 'r' -> Some R_OK | 'w' -> Some W_OK | 'x' -> Some X_OK | _ -> None) (List.of_seq (String.to_seq w))); "ok"
  (* (a file one may only write, mapped by another process that shares it: written, and
     what is in it not given, asked of the pager itself too) *)
  | [ "wmap"; f ] ->
    let d = openfile f [ O_WRONLY; O_APPEND ] 0 in
    let w = match write_substring d "tail" 0 4 with n -> string_of_int n | exception Unix_error (e, _, _) -> error_message e in
    let m = match map_file d Bigarray.char Bigarray.c_layout false [| 4 |] with _ -> "mapped" | exception Unix_error (EACCES, _, _) -> "EACCES" | exception e -> Printexc.to_string e in
    let service, name, _ = Mount.call (Mount.Resolve f) in
    let c = Fs.connect service in
    let fd = Fs.call c (Fs.Open (name, Fs.o_write lor Fs.o_noread)) in
    let l = Fs.call c (Fs.Lend fd) in
    let p = match P.call (P.connect "pager") (Pager.Read_at ((service, l), 0, 4)) with s -> "read " ^ s | exception Ipc.Remote_error (_, e) -> List.hd (String.split_on_char ':' e) in
    w ^ " " ^ m ^ " " ^ p
  | [ "share"; f; s ] ->
    let d = openfile f [ O_RDWR ] 0 in
    let a = Bigarray.array1_of_genarray (map_file d Bigarray.char Bigarray.c_layout true [| -1 |]) in
    sleepf (float_of_string s); Printf.sprintf "%c %d" a.{0} (fstat d).st_size
  | [ "user"; n ] ->
    let p = match int_of_string_opt n with Some i -> getpwuid i | None -> getpwnam n in
    Printf.sprintf "%s %d %d %s" p.pw_name p.pw_uid p.pw_gid p.pw_dir
  | [ "group"; n ] ->
    let g = match int_of_string_opt n with Some i -> getgrgid i | None -> getgrnam n in
    Printf.sprintf "%s %d %s" g.gr_name g.gr_gid (String.concat " " (Array.to_list g.gr_mem))
  (* (as Unix's root does: the groups, the group, the user) *)
  | [ "become"; u; g; l ] ->
    setgroups (Array.of_list (List.map int_of_string (String.split_on_char '+' l))); setgid (int_of_string g); setuid (int_of_string u); "ok"
  | [ "me" ] -> Printf.sprintf "%d %d %s" (getuid ()) (getgid ()) (String.concat " " (List.map string_of_int (Array.to_list (getgroups ()))))
  | [ "umask"; m ] -> Printf.sprintf "%o" (umask (oct m))
  | [ "trunc"; f ] -> truncate f 0; "ok"
  | [ "map"; f ] ->
    let d = openfile f [ O_RDONLY ] 0 in
    let a = Bigarray.array1_of_genarray (map_file d Bigarray.char Bigarray.c_layout false [| -1 |]) in
    close d; if a.{0} = '\000' then "0" else "ok"
  | _ -> "what?"

let () =
  for i = 1 to Array.length Sys.argv - 1 do
    let s = Sys.argv.(i) in
    Printf.printf "modes: %s: %s\n%!" s
      (match op s with
       | r -> r
       | exception Unix_error (e, _, _) ->
         (match e with EACCES -> "EACCES" | EPERM -> "EPERM" | ENOENT -> "ENOENT" | EROFS -> "EROFS" | EEXIST -> "EEXIST" | e -> error_message e)
       | exception Not_found -> "nobody"
       | exception Sys_error m -> "error " ^ m)
  done
