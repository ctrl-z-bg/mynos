(* The shell's language, read: POSIX sh's, the part scripts use. A text
   becomes a tree (program); Script runs it. Nothing of MyNOS here: the
   tests (tests/sh) run it on the host, next to dash. *)

type word = part list

and part =
  | Lit of string                      (* quoted text *)
  | Pat of string                      (* unquoted text: * ? [...] match *)
  | Param of string * op * bool        (* $NAME, ${NAME...}; between double quotes *)
  | Command of program * bool          (* $(...), `...` *)
  | Arith of word * bool               (* $((...)) *)

and op =
  | Plain
  | Length                             (* ${#NAME} *)
  | Default of bool * word             (* ${NAME:-word}; the bool: with the colon *)
  | Assign of bool * word              (* := *)
  | Error of bool * word               (* :? *)
  | Alternative of bool * word         (* :+ *)
  | Cut of bool * bool * word          (* # ## % %%: from the end, the longest *)

and redirection = { fd : int; kind : kind }

and kind =
  | From of word                       (* < *)
  | To of word                         (* > *)
  | Append of word                     (* >> *)
  | Same of word                       (* >&1, <&0 *)
  | Here of word ref                   (* << *)

and command =
  | Simple of (string * word) list * word list * redirection list
  | If of (program * program) list * program
  | While of bool * program * program          (* true: until *)
  | For of string * word list option * program
  | Case of word * (word list * program) list
  | Group of program
  | Subshell of program
  | Function of string * command * string      (* and its text *)
  | Redirected of command * redirection list

and pipeline = { negated : bool; commands : command list;
                 texts : string list;            (* of each *)
                 text : string }                 (* of them all *)

and connector = Seq | And | Or

(* a pipeline, how it follows the one before; "&" ends the whole chain of
   && and || before it: those of one chain share it *)
and item = { first : pipeline; rest : (connector * pipeline) list;
             background : bool; all : string }

and program = item list

exception Syntax of string
exception Incomplete of string         (* the text ends inside this *)

let is_name_start c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_'
let is_digit c = c >= '0' && c <= '9'
let is_name_char c = is_name_start c || is_digit c
let is_name s = s <> "" && is_name_start s.[0] && String.for_all is_name_char s

type state = {
  s : string;
  mutable i : int;
  mutable here : (string * bool * bool * word ref) list;   (* <<: the bodies to read at the line's end *)
}

let reserved = [ "if"; "then"; "elif"; "else"; "fi"; "while"; "until"; "do"; "done"; "for";
                 "in"; "case"; "esac"; "{"; "}"; "!" ]

let peek st = if st.i < String.length st.s then st.s.[st.i] else '\000'
let at st k = if st.i + k < String.length st.s then st.s.[st.i + k] else '\000'
let ended st = st.i >= String.length st.s
let is st p = let n = String.length p in
  st.i + n <= String.length st.s && String.sub st.s st.i n = p

let meta c = match c with
  | ' ' | '\t' | '\r' | '\n' | ';' | '&' | '|' | '<' | '>' | '(' | ')' -> true
  | _ -> false

(* text gathered into parts *)
type gather = { mutable parts : part list; buf : Buffer.t; mutable quoted : bool }
let gather () = { parts = []; buf = Buffer.create 32; quoted = false }
let flush g =
  if Buffer.length g.buf > 0 then begin
    let t = Buffer.contents g.buf in
    g.parts <- (if g.quoted then Lit t else Pat t) :: g.parts;
    Buffer.clear g.buf
  end
let text g q c =
  if q <> g.quoted then (flush g; g.quoted <- q);
  Buffer.add_char g.buf c
let part g p = flush g; g.parts <- p :: g.parts
let parts g = flush g; List.rev g.parts

let rec blanks st =
  match peek st with
  | (' ' | '\t' | '\r') when not (ended st) -> st.i <- st.i + 1; blanks st
  | '\\' when at st 1 = '\n' -> st.i <- st.i + 2; blanks st
  | '#' -> while not (ended st) && peek st <> '\n' do st.i <- st.i + 1 done
  | _ -> ()

(* $... : a part added to g; q: between double quotes *)
let rec dollar st g q =
  st.i <- st.i + 1;
  match peek st with
  | '(' when at st 1 = '(' && arithmetic st g q -> ()
  | '(' ->
    st.i <- st.i + 1;
    let p = program st [ ")" ] in
    if peek st <> ')' || ended st then raise (Incomplete "$(");
    st.i <- st.i + 1;
    part g (Command (p, q))
  | '{' -> st.i <- st.i + 1; braces st g q
  | ('?' | '#' | '!' | '$' | '@' | '*' | '-') as c when not (ended st) ->
    st.i <- st.i + 1; part g (Param (String.make 1 c, Plain, q))
  | c when is_digit c -> st.i <- st.i + 1; part g (Param (String.make 1 c, Plain, q))
  | c when is_name_start c -> part g (Param (name st, Plain, q))
  | _ -> text g q '$'

and name st =
  let a = st.i in
  while not (ended st) && is_name_char (peek st) do st.i <- st.i + 1 done;
  String.sub st.s a (st.i - a)

(* $((...)), if it ends with "))": else it is $( (...) ) *)
and arithmetic st g q =
  let start = st.i in
  st.i <- st.i + 2;
  let e = gather () in
  let depth = ref 0 and ok = ref None in
  while !ok = None do
    if ended st then raise (Incomplete "$((");
    match peek st with
    | ')' when !depth = 0 ->
      if at st 1 = ')' then (st.i <- st.i + 2; ok := Some true) else ok := Some false
    | '$' -> dollar st e true
    | '`' -> backquotes st e true
    | '"' -> st.i <- st.i + 1
    | c ->
      if c = '(' then incr depth else if c = ')' then decr depth;
      text e true c; st.i <- st.i + 1
  done;
  if !ok = Some true then (part g (Arith (parts e, q)); true)
  else (st.i <- start; false)

and braces st g q =
  let missing () = raise (Incomplete "${") in
  if ended st then missing ();
  if peek st = '#' && at st 1 <> '}' then begin
    st.i <- st.i + 1;
    let n = parameter st in
    if ended st then missing ();
    if peek st <> '}' then raise (Syntax "bad ${#...}");
    st.i <- st.i + 1;
    part g (Param (n, Length, q))
  end else begin
    let n = parameter st in
    if ended st then missing ();
    let colon = peek st = ':' && String.contains "-=?+" (at st 1) && at st 1 <> '\000' in
    if colon then st.i <- st.i + 1;
    let c = peek st in
    let rest () = let w = until_brace st q in st.i <- st.i + 1; w in
    let op = match c with
      | '}' -> st.i <- st.i + 1; Plain
      | '-' -> st.i <- st.i + 1; Default (colon, rest ())
      | '=' -> st.i <- st.i + 1; Assign (colon, rest ())
      | '?' -> st.i <- st.i + 1; Error (colon, rest ())
      | '+' -> st.i <- st.i + 1; Alternative (colon, rest ())
      | '#' | '%' ->
        let longest = at st 1 = c in
        st.i <- st.i + (if longest then 2 else 1);
        let w = until_brace st false in
        st.i <- st.i + 1;
        Cut (c = '%', longest, w)
      | _ -> raise (Syntax ("bad ${" ^ n ^ "...}")) in
    part g (Param (n, op, q))
  end

and parameter st =
  match peek st with
  | ('?' | '#' | '!' | '$' | '@' | '*' | '-') as c -> st.i <- st.i + 1; String.make 1 c
  | c when is_digit c ->
    let a = st.i in
    while is_digit (peek st) do st.i <- st.i + 1 done;
    String.sub st.s a (st.i - a)
  | c when is_name_start c -> name st
  | _ -> if ended st then raise (Incomplete "${") else raise (Syntax "bad ${...}")

(* the word of ${NAME:-word}, up to its }; q: between double quotes *)
and until_brace st q =
  let g = gather () in
  let rec go () =
    if ended st then raise (Incomplete "${");
    match peek st with
    | '}' -> ()
    | '\\' when q && not (String.contains "\"\\$`}" (at st 1)) -> text g true '\\'; st.i <- st.i + 1; go ()
    | '\'' when q -> text g true '\''; st.i <- st.i + 1; go ()
    | '"' when q -> st.i <- st.i + 1; go ()
    | c when q && c <> '$' && c <> '`' && c <> '\\' -> text g true c; st.i <- st.i + 1; go ()
    | _ -> one st g q; go () in
  go ();
  parts g

and backquotes st g q =
  st.i <- st.i + 1;
  let b = Buffer.create 32 in
  let rec go () =
    if ended st then raise (Incomplete "`");
    match peek st with
    | '`' -> st.i <- st.i + 1
    | '\\' when String.contains (if q then "`\\$\"" else "`\\$") (at st 1) ->
      Buffer.add_char b (at st 1); st.i <- st.i + 2; go ()
    | c -> Buffer.add_char b c; st.i <- st.i + 1; go () in
  go ();
  part g (Command (parse_all (Buffer.contents b), q))

and double_quoted st g =
  if peek st = '"' then part g (Lit "");
  let rec go () =
    if ended st then raise (Incomplete "\"");
    match peek st with
    | '"' -> st.i <- st.i + 1
    | '\\' when at st 1 = '\n' -> st.i <- st.i + 2; go ()
    | '\\' when at st 1 <> '\000' && String.contains "\"\\$`" (at st 1) ->
      text g true (at st 1); st.i <- st.i + 2; go ()
    | '$' -> dollar st g true; go ()
    | '`' -> backquotes st g true; go ()
    | c -> text g true c; st.i <- st.i + 1; go () in
  go ()

(* one element of a word outside double quotes *)
and one st g q =
  match peek st with
  | '\'' ->
    (match String.index_from_opt st.s (st.i + 1) '\'' with
     | Some j -> part g (Lit (String.sub st.s (st.i + 1) (j - st.i - 1))); st.i <- j + 1
     | None -> raise (Incomplete "'"))
  | '"' -> st.i <- st.i + 1; double_quoted st g
  | '\\' when at st 1 = '\n' -> st.i <- st.i + 2
  | '\\' ->
    if st.i + 1 >= String.length st.s then (text g true '\\'; st.i <- st.i + 1)
    else (text g true (at st 1); st.i <- st.i + 2)
  | '$' -> dollar st g q
  | '`' -> backquotes st g q
  | c -> text g false c; st.i <- st.i + 1

and word st =
  let g = gather () in
  while not (ended st) && not (meta (peek st)) do one st g false done;
  parts g

(* the bodies of the << of the line that ends here *)
and here_bodies st =
  let todo = List.rev st.here in
  st.here <- [];
  List.iter (fun (delim, quoted, tabs, body) ->
      let b = Buffer.create 128 in
      let rec lines () =
        if ended st then raise (Incomplete ("<<" ^ delim));
        let j = match String.index_from_opt st.s st.i '\n' with
          | Some j -> j | None -> String.length st.s in
        let l = String.sub st.s st.i (j - st.i) in
        st.i <- min (String.length st.s) (j + 1);
        let l = if not tabs then l else begin
            let k = ref 0 in
            while !k < String.length l && l.[!k] = '\t' do incr k done;
            String.sub l !k (String.length l - !k)
          end in
        if l <> delim then (Buffer.add_string b l; Buffer.add_char b '\n'; lines ()) in
      lines ();
      let t = Buffer.contents b in
      body := if quoted then [ Lit t ] else begin
          let sub = { s = t; i = 0; here = [] } and g = gather () in
          while not (ended sub) do
            match peek sub with
            | '\\' when at sub 1 = '\n' -> sub.i <- sub.i + 2
            | '\\' when at sub 1 <> '\000' && String.contains "\\$`" (at sub 1) ->
              text g true (at sub 1); sub.i <- sub.i + 2
            | '$' -> dollar sub g true
            | '`' -> backquotes sub g true
            | c -> text g true c; sub.i <- sub.i + 1
          done;
          parts g
        end) todo

and newline st =
  st.i <- st.i + 1;
  if st.here <> [] then here_bodies st

(* blanks, comments and ends of lines *)
and lines st =
  blanks st;
  if peek st = '\n' && not (ended st) then (newline st; lines st)

and redirection st =
  let start = st.i in
  let fd = ref None in
  if is_digit (peek st) && (at st 1 = '<' || at st 1 = '>') then begin
    fd := Some (Char.code (peek st) - 48); st.i <- st.i + 1
  end;
  let target () =
    blanks st;
    let w = word st in
    if w = [] then
      if ended st then raise (Syntax "a file name expected at the end")
      else raise (Syntax "a file name expected after < or >");
    w in
  let make n d kind = st.i <- st.i + n; Some { fd = Option.value !fd ~default:d; kind = kind () } in
  if is st "<<" then begin
    st.i <- st.i + 2;
    let tabs = peek st = '-' in
    if tabs then st.i <- st.i + 1;
    let w = target () in
    let quoted = List.exists (function Lit _ -> true | _ -> false) w in
    let delim = String.concat "" (List.map (function Lit s | Pat s -> s
                                                   | _ -> raise (Syntax "bad word after <<")) w) in
    let body = ref [] in
    st.here <- (delim, quoted, tabs, body) :: st.here;
    Some { fd = Option.value !fd ~default:0; kind = Here body }
  end
  else if is st ">>" then make 2 1 (fun () -> Append (target ()))
  else if is st ">&" then make 2 1 (fun () -> Same (target ()))
  else if is st "<&" then make 2 0 (fun () -> Same (target ()))
  else if is st ">|" then make 2 1 (fun () -> To (target ()))
  else if peek st = '>' then make 1 1 (fun () -> To (target ()))
  else if peek st = '<' then make 1 0 (fun () -> From (target ()))
  else (st.i <- start; None)

and redirections st =
  blanks st;
  match redirection st with Some r -> r :: redirections st | None -> []

(* the reserved word here, if there is one: not taken *)
and keyword st =
  blanks st;
  let a = st.i in
  let j = ref a in
  while !j < String.length st.s && not (meta st.s.[!j]) do incr j done;
  let w = String.sub st.s a (!j - a) in
  if List.mem w reserved then Some w else None

and expect st w inside =
  lines st;
  if keyword st = Some w then st.i <- st.i + String.length w
  else if ended st then raise (Incomplete inside)
  else raise (Syntax (Printf.sprintf "%s expected (%s)" w inside))

(* a program that must have a command, up to one of [stops] *)
and body st stops inside =
  let p = program st stops in
  if p = [] then
    if ended st then raise (Incomplete inside) else raise (Syntax ("a command expected (" ^ inside ^ ")"));
  p

and command st =
  let compound c = match redirections st with [] -> c | r -> Redirected (c, r) in
  match keyword st with
  | Some "if" ->
    st.i <- st.i + 2;
    let rec branches acc =
      let c = body st [ "then" ] "if" in
      expect st "then" "if";
      let b = body st [ "elif"; "else"; "fi" ] "if" in
      let acc = (c, b) :: acc in
      lines st;
      match keyword st with
      | Some "elif" -> st.i <- st.i + 4; branches acc
      | Some "else" ->
        st.i <- st.i + 4;
        let e = body st [ "fi" ] "if" in
        expect st "fi" "if"; If (List.rev acc, e)
      | _ -> expect st "fi" "if"; If (List.rev acc, []) in
    compound (branches [])
  | Some ("while" | "until" as w) ->
    st.i <- st.i + 5;
    let c = body st [ "do" ] w in
    expect st "do" w;
    let b = body st [ "done" ] w in
    expect st "done" w;
    compound (While (w = "until", c, b))
  | Some "for" ->
    st.i <- st.i + 3;
    blanks st;
    if ended st then raise (Incomplete "for");
    let n = name st in
    if not (is_name n) then raise (Syntax "a name expected after for");
    lines st;
    let words = match keyword st with
      | Some "in" ->
        st.i <- st.i + 2;
        let rec go acc =
          blanks st;
          if ended st then raise (Incomplete "for")
          else if meta (peek st) then List.rev acc else go (word st :: acc) in
        Some (go [])
      | _ -> None in
    blanks st;
    if peek st = ';' then st.i <- st.i + 1;
    expect st "do" "for";
    let b = body st [ "done" ] "for" in
    expect st "done" "for";
    compound (For (n, words, b))
  | Some "case" ->
    st.i <- st.i + 4;
    blanks st;
    let w = word st in
    if w = [] then (if ended st then raise (Incomplete "case") else raise (Syntax "a word expected after case"));
    expect st "in" "case";
    let rec choices acc =
      lines st;
      if ended st then raise (Incomplete "case");
      if keyword st = Some "esac" then (st.i <- st.i + 4; List.rev acc)
      else begin
        if peek st = '(' then st.i <- st.i + 1;
        let rec patterns acc =
          blanks st;
          let p = word st in
          if p = [] then (if ended st then raise (Incomplete "case") else raise (Syntax "a pattern expected (case)"));
          blanks st;
          match peek st with
          | '|' -> st.i <- st.i + 1; patterns (p :: acc)
          | ')' -> st.i <- st.i + 1; List.rev (p :: acc)
          | _ -> if ended st then raise (Incomplete "case") else raise (Syntax ") expected (case)") in
        let ps = patterns [] in
        let b = program st [ ";;"; "esac" ] in
        lines st;
        if is st ";;" then st.i <- st.i + 2
        else if ended st then raise (Incomplete "case");
        choices ((ps, b) :: acc)
      end in
    compound (Case (w, choices []))
  | Some "{" ->
    st.i <- st.i + 1;
    let p = body st [ "}" ] "{" in
    expect st "}" "{";
    compound (Group p)
  | Some ("then" | "elif" | "else" | "fi" | "do" | "done" | "esac" | "}" as w) ->
    raise (Syntax ("unexpected " ^ w))
  | _ ->
    if peek st = '(' then begin
      st.i <- st.i + 1;
      let p = body st [ ")" ] "(" in
      lines st;
      if ended st then raise (Incomplete "(");
      st.i <- st.i + 1;
      compound (Subshell p)
    end else simple st

and simple st =
  let start = st.i in
  let assigns = ref [] and words = ref [] and redirs = ref [] in
  let rec go () =
    blanks st;
    match redirection st with
    | Some r -> redirs := r :: !redirs; go ()
    | None ->
      if not (ended st) && not (meta (peek st)) then begin
        let w = word st in
        (match w with
         | Pat p :: more when !words = [] ->
           (match String.index_opt p '=' with
            | Some i when is_name (String.sub p 0 i) ->
              let v = String.sub p (i + 1) (String.length p - i - 1) in
              assigns := (String.sub p 0 i, if v = "" then more else Pat v :: more) :: !assigns
            | _ -> words := w :: !words)
         | [] -> ()                                (* a \ at the line's end *)
         | _ -> words := w :: !words);
        go ()
      end in
  go ();
  match !words, peek st with
  | [ [ Pat n ] ], '(' when !assigns = [] && !redirs = [] && is_name n && not (ended st) ->
    st.i <- st.i + 1;
    blanks st;
    if ended st then raise (Incomplete (n ^ "()"));
    if peek st <> ')' then raise (Syntax "unexpected (");
    st.i <- st.i + 1;
    lines st;
    if ended st then raise (Incomplete (n ^ "()"));
    let c = command st in
    Function (n, c, String.sub st.s start (st.i - start))
  | _ ->
    if !words = [] && !assigns = [] && !redirs = [] then begin
      if ended st then raise (Incomplete "a command")
      else if peek st = '\n' then raise (Syntax "a command expected")
      else raise (Syntax (Printf.sprintf "unexpected %c" (peek st)))
    end;
    Simple (List.rev !assigns, List.rev !words, List.rev !redirs)

and pipeline st =
  blanks st;
  let negated = keyword st = Some "!" in
  if negated then (st.i <- st.i + 1; blanks st);
  let start = st.i in
  let rec go acc =
    let a = st.i in
    let c = command st in
    let t = String.sub st.s a (st.i - a) in
    blanks st;
    if peek st = '|' && at st 1 <> '|' then (st.i <- st.i + 1; lines st; go ((c, t) :: acc))
    else List.rev ((c, t) :: acc) in
  let commands, texts = List.split (go []) in
  { negated; commands; texts; text = String.sub st.s start (st.i - start) }

(* commands, up to the end of the text or to one of [stops], not taken *)
and program st stops =
  let stop () =
    ended st
    || List.exists (fun w -> match w with
        | ")" -> peek st = ')'
        | ";;" -> is st ";;"
        | _ -> keyword st = Some w) stops in
  let rec items acc =
    lines st;
    if stop () then List.rev acc
    else begin
      let start = st.i in
      let first = pipeline st in
      let rec chain acc =
        blanks st;
        let next c = st.i <- st.i + 2; lines st; let p = pipeline st in chain ((c, p) :: acc) in
        if is st "&&" then next And else if is st "||" then next Or else List.rev acc in
      let rest = chain [] in
      let all = String.sub st.s start (st.i - start) in
      let background = peek st = '&' && not (ended st) in
      let more =
        if background then (st.i <- st.i + 1; true)
        else if peek st = ';' && at st 1 <> ';' then (st.i <- st.i + 1; true)
        else (peek st = '\n' && not (ended st)) in
      let acc = { first; rest; background; all } :: acc in
      if more then items acc
      else if stop () then List.rev acc
      else raise (Syntax (Printf.sprintf "unexpected %c" (peek st)))
    end in
  items []

(* a whole text. Raises Syntax, or Incomplete if it ends inside a
   construct: at the prompt, more lines are asked for *)
and parse_all s =
  let st = { s; i = 0; here = [] } in
  let p = program st [] in
  if not (ended st) then raise (Syntax (Printf.sprintf "unexpected %c" (peek st)));
  (match st.here with (d, _, _, _) :: _ -> raise (Incomplete ("<<" ^ d)) | [] -> ());
  p

let parse = parse_all
