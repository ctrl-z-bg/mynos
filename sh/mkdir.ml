(* mkdir, built into sh: the arguments of GNU's (coreutils', the mkdir
   bash runs on Linux), and what it does with them.

     mkdir [OPTION]... DIRECTORY...
       -m, --mode=MODE     the new folders' mode, as chmod reads it: octal
                           (755) or symbolic (u+x,go-w, =rx, +755...), from
                           a=rwx, the umask applied only to a symbolic change
                           that names no one (+w)
       -p, --parents       no error for a folder already there; the folders
                           on the way made too (a=rwx less the umask, and
                           u+wx), -m not theirs
       -v, --verbose       each folder made, said
       -Z, --context[=CTX] SELinux's: MyNOS has none (with CTX, a warning)
           --help, --version

   Options anywhere among the folders (until --), short ones together
   (-pv, -m755), long ones shortened (--par). A folder in a setgid one is
   setgid too, unless MODE says otherwise (g-s, 00755, =755), as on Linux.
   The messages are GNU's, the names quoted as it quotes them:
   tests/sh/mkdir.sh compares the two. *)

(* a name as GNU's messages quote it (shell-escape-always): 'a b', "a'b",
   'n'$'\n''l' *)
let quote s =
  let printable c = c >= ' ' && c <= '~' in
  if String.for_all printable s then
    if not (String.contains s '\'') then "'" ^ s ^ "'"
    else if not (String.exists (fun c -> String.contains "\"$`\\" c) s) then "\"" ^ s ^ "\""
    else "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"
  else begin
    let b = Buffer.create (String.length s * 2) in
    let dollar = ref false in
    Buffer.add_char b '\'';
    String.iter (fun c ->
        if printable c then begin
          if !dollar then (Buffer.add_string b "''"; dollar := false);
          if c = '\'' then Buffer.add_string b "'\\''" else Buffer.add_char b c
        end else begin
          if not !dollar then (Buffer.add_string b "'$'"; dollar := true);
          match c with
          | '\n' -> Buffer.add_string b "\\n"
          | '\t' -> Buffer.add_string b "\\t"
          | '\r' -> Buffer.add_string b "\\r"
          | '\007' -> Buffer.add_string b "\\a"
          | '\b' -> Buffer.add_string b "\\b"
          | '\012' -> Buffer.add_string b "\\f"
          | '\011' -> Buffer.add_string b "\\v"
          | c -> Buffer.add_string b (Printf.sprintf "\\%03o" (Char.code c))
        end) s;
    Buffer.add_char b '\'';
    Buffer.contents b
  end

(* a word as GNU's quote() writes it, in the C locale: 'a\'b' *)
let quote_c s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '\'';
  String.iter (function
      | '\'' -> Buffer.add_string b "\\'"
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\t' -> Buffer.add_string b "\\t"
      | c when c >= ' ' && c <= '~' -> Buffer.add_char b c
      | c -> Buffer.add_string b (Printf.sprintf "\\%03o" (Char.code c))) s;
  Buffer.add_char b '\'';
  Buffer.contents b

(* ---- MODE (GNU's mode_compile and mode_adjust, for a folder) ---- *)

type change = {
  op : char;            (* + - = *)
  who : int;            (* the bits of who it names (u g o a); 0: no one *)
  value : int;          (* the bits it says *)
  copy : int;           (* u= g= o=: the class copied (its shift, 6 3 0); -1 *)
  mentioned : int;      (* the bits it speaks of: setuid and setgid others keep *)
}

let class_bits = function 'u' -> 0o4700 | 'g' -> 0o2070 | 'o' -> 0o1007 | _ -> 0o7777

let compile s : change list option =
  let n = String.length s in
  let octal c = c >= '0' && c <= '7' in
  (* digits from i: their value (07777 at most) and where they end *)
  let number i =
    let rec go j v = if j < n && octal s.[j] then
        (let v = v * 8 + Char.code s.[j] - 48 in if v > 0o7777 then None else go (j + 1) v)
      else Some (v, j) in
    go i 0 in
  if n > 0 && octal s.[0] then
    (* 755: as =755, but a folder's setuid and setgid kept unless it says
       them, or has 5 digits (00755) *)
    match number 0 with
    | Some (v, j) when j = n ->
      Some [ { op = '='; who = 0o7777; value = v; copy = -1;
               mentioned = if n < 5 then v land 0o6000 lor 0o1777 else 0o7777 } ]
    | _ -> None
  else
    (* clauses [ugoa]*([-+=]([rwxXst]*|[ugo]))+, by commas; or [-+=]OCTAL *)
    let rec clause i acc =
      let rec who i w = if i < n && String.contains "ugoa" s.[i] then who (i + 1) (w lor class_bits s.[i]) else i, w in
      let i, w = who i 0 in
      if i < n && String.contains "+-=" s.[i] then action i w acc else None
    and action i w acc =
      let op = s.[i] and i = i + 1 in
      if w = 0 && i < n && octal s.[i] then
        (match number i with
         | Some (v, j) when j = n || s.[j] = ',' ->
           next j w ({ op; who = 0o7777; value = v; copy = -1;
                       mentioned = if op = '=' then 0o7777 else v } :: acc) ~octal:true
         | _ -> None)
      else if i < n && String.contains "ugo" s.[i] then
        next (i + 1) w ({ op; who = w; value = 0; copy = (match s.[i] with 'u' -> 6 | 'g' -> 3 | _ -> 0);
                          mentioned = 0 } :: acc) ~octal:false
      else
        let rec perms i v = if i < n then match s.[i] with
            | 'r' -> perms (i + 1) (v lor 0o444)
            | 'w' -> perms (i + 1) (v lor 0o222)
            | 'x' | 'X' -> perms (i + 1) (v lor 0o111)    (* X: a folder's, x *)
            | 's' -> perms (i + 1) (v lor 0o6000)
            | 't' -> perms (i + 1) (v lor 0o1000)
            | _ -> i, v
          else i, v in
        let i, v = perms i 0 in
        next i w ({ op; who = w; value = v; copy = -1;
                    mentioned = if w <> 0 then w land v else v } :: acc) ~octal:false
    and next i w acc ~octal =
      if i = n then Some (List.rev acc)
      else if s.[i] = ',' then clause (i + 1) acc
      else if not octal && String.contains "+-=" s.[i] then action i w acc
      else None in
    clause 0 []

(* the mode MODE gives a new folder (from a=rwx), and the bits it sets
   (the others: as the folder is made, its setgid its parent's) *)
let adjust ~umask changes =
  List.fold_left (fun (m, bits) c ->
      let omit = 0o6000 land lnot c.mentioned in
      let value = if c.copy < 0 then c.value
        else let b = (m lsr c.copy) land 7 in b lor (b lsl 3) lor (b lsl 6) in
      let value = value land (if c.who <> 0 then c.who else lnot umask land 0o7777) land lnot omit in
      match c.op with
      | '=' -> let keep = (if c.who <> 0 then lnot c.who else 0) lor omit in
        (m land keep) lor value, bits lor (0o7777 land lnot keep)
      | '+' -> m lor value, bits lor value
      | _ -> m land lnot value, bits lor value)
    (0o777, 0) changes

(* ---- the command ---- *)

type opts = { mutable parents : bool; mutable verbose : bool; mutable mode : string option }

let help = "Usage: mkdir [OPTION]... DIRECTORY...\n\
            Create the DIRECTORY(ies), if they do not already exist.\n\
            \n\
            Mandatory arguments to long options are mandatory for short options too.\n\
           \  -m, --mode=MODE   set file mode (as in chmod), not a=rwx - umask\n\
           \  -p, --parents     no error if existing, make parent directories as needed,\n\
           \                    with their file modes unaffected by any -m option\n\
           \  -v, --verbose     print a message for each created directory\n\
           \  -Z                set SELinux security context of each created directory\n\
           \                    to the default type (MyNOS has no SELinux: nothing)\n\
           \      --context[=CTX]  like -Z, or if CTX is specified then set the SELinux\n\
           \                    or SMACK security context to CTX (a warning: MyNOS has neither)\n\
           \      --help        display this help and exit\n\
           \      --version     output version information and exit\n"

let longs = [ "mode", `Arg; "parents", `None; "verbose", `None; "context", `Optional;
              "help", `None; "version", `None ]

exception Usage of string
exception Done

(* run ARGS: what it says, on out (-v, --help) and err (a line each, as
   GNU's: "mkdir: ..."); the status *)
let run ~out ~err ~version args =
  let o = { parents = false; verbose = false; mode = None } in
  let status = ref 0 in
  let failed fmt = Printf.ksprintf (fun s -> err ("mkdir: " ^ s); status := 1) fmt in
  let set_long name arg rest =
    match name, arg with
    | "mode", Some m -> o.mode <- Some m; rest
    | "mode", None ->
      (match rest with m :: rest -> o.mode <- Some m; rest
                     | [] -> raise (Usage "option '--mode' requires an argument"))
    | "context", Some _ ->
      err "mkdir: warning: ignoring --context; it requires an SELinux/SMACK-enabled kernel"; rest
    | "context", None -> rest
    | ("parents" | "verbose" | "help" | "version"), Some _ ->
      raise (Usage (Printf.sprintf "option '--%s' doesn't allow an argument" name))
    | "parents", None -> o.parents <- true; rest
    | "verbose", None -> o.verbose <- true; rest
    | "help", None -> out help; raise Done
    | _ -> out (Printf.sprintf "mkdir (MyNOS sh) %s\n" version); raise Done in
  let rec parse dirs = function
    | [] -> List.rev dirs
    | "--" :: rest -> List.rev_append dirs rest
    | a :: rest when String.length a > 2 && a.[0] = '-' && a.[1] = '-' ->
      let body = String.sub a 2 (String.length a - 2) in
      let name, arg = match String.index_opt body '=' with
        | Some i -> String.sub body 0 i, Some (String.sub body (i + 1) (String.length body - i - 1))
        | None -> body, None in
      let full = match List.filter (fun (l, _) -> l = name) longs with
        | [ m ] -> [ m ]
        | _ -> List.filter (fun (l, _) -> String.starts_with ~prefix:name l) longs in
      (match full with
       | [ (l, _) ] -> parse dirs (set_long l arg rest)
       | [] -> raise (Usage (Printf.sprintf "unrecognized option '%s'" a))
       | l -> raise (Usage (Printf.sprintf "option '--%s' is ambiguous; possibilities:%s" name
                              (String.concat "" (List.map (fun (l, _) -> " '--" ^ l ^ "'") l)))))
    | a :: rest when String.length a > 1 && a.[0] = '-' ->
      let n = String.length a in
      let rec short i rest =
        if i = n then rest
        else match a.[i] with
          | 'p' -> o.parents <- true; short (i + 1) rest
          | 'v' -> o.verbose <- true; short (i + 1) rest
          | 'Z' -> short (i + 1) rest
          | 'm' when i + 1 < n -> o.mode <- Some (String.sub a (i + 1) (n - i - 1)); rest
          | 'm' -> (match rest with
              | m :: rest -> o.mode <- Some m; rest
              | [] -> raise (Usage "option requires an argument -- 'm'"))
          | c -> raise (Usage (Printf.sprintf "invalid option -- '%c'" c)) in
      parse dirs (short 1 rest)
    | a :: rest -> parse (a :: dirs) rest in
  match parse [] args with
  | exception Done -> 0
  | exception Usage e ->
    err ("mkdir: " ^ e); err "Try 'mkdir --help' for more information."; 1
  | [] -> err "mkdir: missing operand"; err "Try 'mkdir --help' for more information."; 1
  | dirs ->
    match (match o.mode with None -> Some [] | Some m -> compile m) with
    | None -> err ("mkdir: invalid mode " ^ quote_c (Option.get o.mode)); 1
    | Some changes ->
      let umask = Unix.umask 0 in
      ignore (Unix.umask umask);
      let mode, bits = adjust ~umask changes in
      let with_umask m f =
        let old = Unix.umask m in
        Fun.protect ~finally:(fun () -> ignore (Unix.umask old)) f in
      let reason e = Unix.error_message e in
      let is_dir p = try (Unix.stat p).Unix.st_kind = Unix.S_DIR with Unix.Unix_error _ -> false in
      let made d = if o.verbose then out ("mkdir: created directory " ^ quote d ^ "\n") in
      (* the folder itself: its mode MODE's (the umask left out), but for the
         bits MODE does not set *)
      (* as GNU's (gnulib's make_dir_parents and dirchownmod): with special
         bits to set, made without g+w and o+w first, then the bits MODE
         sets corrected (mkdir -m +t leaves go-w); setuid and setgid not
         given to mkdir, which Linux ignores *)
      let special = bits land 0o6000 <> 0 || mode land 0o1000 <> 0 in
      let make d =
        if o.mode = None then Unix.mkdir d 0o777
        else with_umask (umask land lnot mode) (fun () ->
            Unix.mkdir d ((if special then mode land lnot 0o022 else mode) land 0o1777)) in
      let fix d =
        if o.mode <> None && special then
          try
            let now = (Unix.stat d).Unix.st_perm in
            if (now lxor mode) land bits <> 0 then Unix.chmod d (mode lor (now land lnot bits))
          with Unix.Unix_error (e, _, _) ->
            failed "cannot change permissions of %s: %s" (quote d) (reason e) in
      (* -p: the folders on the way (a/b of a/b/c, a/b/c/ too): those not
         there made, u+wx whatever the umask *)
      let ancestors d =
        let n = String.length d in
        let rec go i acc =
          if i >= n then List.rev acc
          else if d.[i] = '/' && i > 0 && d.[i - 1] <> '/' then
            let rec past j = if j < n && d.[j] = '/' then past (j + 1) else j in
            if past i = n then List.rev acc else go (i + 1) (String.sub d 0 i :: acc)
          else go (i + 1) acc in
        go 0 [] in
      List.iter (fun d ->
          try
            if o.parents then
              List.iter (fun p ->
                  match with_umask (umask land lnot 0o300) (fun () -> Unix.mkdir p 0o777) with
                  | () -> made p
                  | exception Unix.Unix_error (Unix.EEXIST, _, _) when is_dir p -> ()
                  | exception Unix.Unix_error (Unix.EEXIST, _, _) ->
                    failed "cannot create directory %s: %s" (quote p) (reason Unix.ENOTDIR); raise Exit
                  | exception Unix.Unix_error (e, _, _) ->
                    failed "cannot create directory %s: %s" (quote p) (reason e); raise Exit)
                (ancestors d);
            match make d with
            | () -> made d; fix d
            | exception Unix.Unix_error (Unix.EEXIST, _, _) when o.parents && is_dir d -> ()
            | exception Unix.Unix_error (e, _, _) ->
              failed "cannot create directory %s: %s" (quote d) (reason e)
          with Exit -> ())
        dirs;
      !status
