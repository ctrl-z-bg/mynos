(* ln TARGET NAME: another name of a file; ln -s TARGET NAME: a symbolic
   link, that says TARGET. NAME a directory: in it, with TARGET's name. -f:
   a file that is there goes first. *)

open Util

let main () =
  let u = "[-sf] TARGET [NAME]" in
  let set, operands = parse ~flags:"sf" ~usage:u "ln" in
  let target, name = match operands with
    | [ t ] -> t, Filename.basename t
    | [ t; n ] -> t, n
    | _ -> usage u in
  let name = if is_dir name then Filename.concat name (Filename.basename target) else name in
  (try
     if flag set 'f' then (try Unix.unlink name with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
     if flag set 's' then Unix.symlink target name else Unix.link target name
   with
   | Unix.Unix_error (Unix.EPERM, _, _) when not (is_dir target) || flag set 's' -> warn "%s: that disk has no links" name
   | Unix.Unix_error (Unix.EPERM, _, _) -> warn "%s: a directory (-s makes a symbolic link)" target
   | Unix.Unix_error (Unix.EXDEV, _, _) -> warn "%s: on another disk (-s makes a symbolic link)" name
   | Unix.Unix_error (e, "unlink", _) -> warn "%s: %s" name (Unix.error_message e)
   | Unix.Unix_error (Unix.EEXIST, _, _) -> warn "%s: already there" name
   | Unix.Unix_error (e, _, _) -> warn "%s: %s" target (Unix.error_message e));
  finish ()
