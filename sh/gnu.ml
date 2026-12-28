(* What sh's built-ins with GNU coreutils' arguments share (mkdir.ml,
   rmdir.ml): GNU's way of reading options (getopt_long's) and of quoting
   names in its messages *)

(* a name as GNU's messages quote it (quoteaf, shell-escape-always):
   'a b', "a'b", 'n'$'\n''l' *)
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

(* ---- options ---- *)

type takes = No | Arg | Optional   (* an option's argument *)

exception Usage of string   (* what is wrong with the arguments *)
exception Done              (* --help, --version: said, nothing else to do *)

(* the operands of ARGS, the options given to SET (the long name, the
   argument) as they come: options anywhere until --, short ones together
   (-pv, -m755, -m 755), long ones shortened (--par, --mode=755, --mode
   755), as getopt_long reads them. SHORTS: each letter's long name. *)
let getopt ~(shorts : (char * (string * takes)) list) ~(longs : (string * takes) list)
    ~(set : string -> string option -> unit) args =
  let usage fmt = Printf.ksprintf (fun s -> raise (Usage s)) fmt in
  let rec parse ops = function
    | [] -> List.rev ops
    | "--" :: rest -> List.rev_append ops rest
    | a :: rest when String.length a > 2 && a.[0] = '-' && a.[1] = '-' ->
      let body = String.sub a 2 (String.length a - 2) in
      let name, arg = match String.index_opt body '=' with
        | Some i -> String.sub body 0 i, Some (String.sub body (i + 1) (String.length body - i - 1))
        | None -> body, None in
      let found = match List.filter (fun (l, _) -> l = name) longs with
        | [ m ] -> [ m ]
        | _ -> List.filter (fun (l, _) -> String.starts_with ~prefix:name l) longs in
      (match found with
       | [ (l, takes) ] ->
         let rest = match takes, arg with
           | No, Some _ -> usage "option '--%s' doesn't allow an argument" l
           | Arg, None ->
             (match rest with v :: rest -> set l (Some v); rest
                            | [] -> usage "option '--%s' requires an argument" l)
           | _ -> set l arg; rest in
         parse ops rest
       | [] -> usage "unrecognized option '%s'" a
       | l -> usage "option '--%s' is ambiguous; possibilities:%s" name
                (String.concat "" (List.map (fun (l, _) -> " '--" ^ l ^ "'") l)))
    | a :: rest when String.length a > 1 && a.[0] = '-' ->
      let n = String.length a in
      let rec short i rest =
        if i = n then rest
        else match List.assoc_opt a.[i] shorts with
          | None -> usage "invalid option -- '%c'" a.[i]
          | Some (l, Arg) when i + 1 < n -> set l (Some (String.sub a (i + 1) (n - i - 1))); rest
          | Some (l, Arg) ->
            (match rest with v :: rest -> set l (Some v); rest
                           | [] -> usage "option requires an argument -- '%c'" a.[i])
          | Some (l, _) -> set l None; short (i + 1) rest in
      parse ops (short 1 rest)
    | a :: rest -> parse (a :: ops) rest in
  parse [] args

(* NAME's run: a wrong argument said as GNU says it (the message, then how
   to get help), status 1; --help and --version, 0 *)
let command name ~err f =
  try f () with
  | Usage e ->
    err (name ^ ": " ^ e);
    err (Printf.sprintf "Try '%s --help' for more information." name); 1
  | Done -> 0
