(* stat FILE...: what each is: its kind, size, permissions, owner, names,
   inode and dates. A symbolic link: the link itself; -L what it leads to. *)

open Util

let kind = function
  | Unix.S_REG -> "file" | Unix.S_DIR -> "directory" | Unix.S_LNK -> "symbolic link" | Unix.S_FIFO -> "pipe"
  | Unix.S_CHR -> "character device" | Unix.S_BLK -> "block device" | Unix.S_SOCK -> "socket"

let date t =
  if t <= 0. then "-"                     (* (a file system that keeps none) *)
  else
    let t = Unix.localtime t in
    Printf.sprintf "%04d-%02d-%02d %02d:%02d:%02d" (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday
      t.Unix.tm_hour t.Unix.tm_min t.Unix.tm_sec

let main () =
  let set, files = parse ~flags:"L" ~usage:"[-L] FILE..." "stat" in
  if files = [] then usage "[-L] FILE...";
  List.iter (fun f ->
      match (if flag set 'L' then Unix.stat else Unix.lstat) f with
      | s ->
        Printf.printf "%s: %s%s\n  size %d, permissions %04o, owner %d, group %d, names %d, inode %d\n  changed %s, read %s\n" f
          (kind s.Unix.st_kind) (if s.Unix.st_kind = Unix.S_LNK then " to " ^ Unix.readlink f else "")
          s.Unix.st_size s.Unix.st_perm s.Unix.st_uid s.Unix.st_gid s.Unix.st_nlink s.Unix.st_ino
          (date s.Unix.st_mtime) (date s.Unix.st_atime)
      | exception Unix.Unix_error (e, _, _) -> warn "%s: %s" f (Unix.error_message e)) files;
  finish ()
