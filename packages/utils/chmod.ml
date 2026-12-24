(* chmod MODE FILE...: the permissions, in octal (755) or by letters (+x,
   u+w, go-rw, a=r, with commas between). MyNOS keeps and shows them; they
   stop nobody. *)

open Util

let changed text old ~dir =
  if text <> "" && String.for_all (fun c -> c >= '0' && c <= '7') text && String.length text <= 4 then int_of_string ("0o" ^ text)
  else
    List.fold_left (fun mode clause ->
        let n = String.length clause in
        let rec who i mask = if i >= n then usage "MODE FILE..." else match clause.[i] with
            | 'u' -> who (i + 1) (mask lor 0o700) | 'g' -> who (i + 1) (mask lor 0o070)
            | 'o' -> who (i + 1) (mask lor 0o007) | 'a' -> who (i + 1) 0o777
            | '+' | '-' | '=' -> i, if mask = 0 then 0o777 else mask
            | _ -> usage "MODE FILE..." in
        let i, mask = who 0 0 in
        let bits = ref 0 in
        String.iteri (fun j c -> if j > i then bits := !bits lor (match c with
            | 'r' -> 0o444 | 'w' -> 0o222 | 'x' -> 0o111
            | 'X' -> if dir || old land 0o111 <> 0 then 0o111 else 0
            | _ -> usage "MODE FILE...")) clause;
        let b = !bits land mask in
        match clause.[i] with
        | '+' -> mode lor b | '-' -> mode land lnot b | _ -> mode land lnot mask lor b)
      old (String.split_on_char ',' text)

let main () =
  Util.name := "chmod";
  match !Util.args with
  | mode :: (_ :: _ as files) ->            (* (-x is a mode, not an option) *)
    List.iter (fun f ->
        try
          let s = Unix.stat f in
          Unix.chmod f (changed mode s.Unix.st_perm ~dir:(s.Unix.st_kind = Unix.S_DIR))
        with Unix.Unix_error (e, _, _) -> warn "%s: %s" f (Unix.error_message e)) files;
    finish ()
  | _ -> usage "MODE FILE..."
