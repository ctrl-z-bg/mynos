(* Zeta's syntax (doc/SPEC.md, Part A): the lines, the tokens, the tree.

   A source is a list of logical lines: a physical line goes on into the
   next while a bracket is open or it ends with a backslash. A line's
   indentation opens and closes blocks, as in Python: a header ends with
   ':' and its block is either the rest of the line or the lines below it,
   indented deeper. A declaration whose block is not code (ASCII art: a
   sprite, tiles, rooms) takes its lines as they are written. *)

exception Error of string * int * string     (* file, line, message *)

(* const … bank N: the tables in MegaROM banks (name -> bank, line) *)
let const_banks : (string, int * int) Hashtbl.t = Hashtbl.create 8
(* const T: rom … = … data N: a table in the 128K's data bank N, the bank
   left to the pictures and the songs (its bytes counted there, as a
   picture's data N), read by the program's own code paging it in *)
let const_data : (string, int * int) Hashtbl.t = Hashtbl.create 8

let file = ref ""

(* A game of several files (SPEC A1): a line's number carries its file,
   the k-th file parsed (from 0, the game line's) numbering its lines from
   k * line_span; so a declaration, a statement, an expression keeps its
   file wherever it goes, and the errors name it. *)
let line_span = 1_000_000
let files : string list ref = ref []
let base = ref 0
let file_of line = match List.nth_opt !files (line / line_span) with Some f -> f | None -> !file
let line_of line = line mod line_span
(* where a line is, for a message about another place *)
let where line = Printf.sprintf "%s:%d" (Filename.basename (file_of line)) (line_of line)

let err line fmt = Printf.ksprintf (fun m -> raise (Error (file_of line, line_of line, m))) fmt

(* ---------------------------------------------------------------- lines *)

type line = {
  no : int;                    (* the first physical line's number *)
  indent : int;
  text : string;               (* without the comment, joined *)
  raw : string;                (* the first physical line as written *)
}

(* the text before a '#' that is not in a string or a character *)
let strip_comment s =
  let n = String.length s in
  let rec go i q =
    if i >= n then s
    else match s.[i], q with
      | '#', None -> String.sub s 0 i
      | ('"' as c), None -> go (i + 1) (Some c)
      | '\'', None when i + 2 < n && s.[i + 2] = '\'' -> go (i + 3) None
      | '\\', Some _ -> go (i + 2) q
      | c, Some d when c = d -> go (i + 1) None
      | _ -> go (i + 1) q in
  go 0 None

(* the brackets a line leaves open (outside strings and a character
   literal: a map's legend '[': … is no bracket) *)
let depth_change s =
  let d = ref 0 and q = ref false and n = String.length s in
  let rec go i =
    if i < n then begin
      let c = s.[i] in
      if !q then (if c = '"' && (i = 0 || s.[i - 1] <> '\\') then q := false; go (i + 1))
      else if c = '\'' && i + 2 < n && s.[i + 2] = '\'' then go (i + 3)
      else begin
        (match c with
         | '"' -> q := true
         | '(' | '[' | '{' -> incr d
         | ')' | ']' | '}' -> decr d
         | _ -> ());
        go (i + 1)
      end
    end in
  go 0;
  !d

let indent_of s =
  let n = String.length s in
  let rec go i w =
    if i >= n then w
    else match s.[i] with
      | ' ' -> go (i + 1) (w + 1)
      | '\t' -> go (i + 1) ((w / 8 + 1) * 8)
      | _ -> w in
  go 0 0

let lines_of text =
  let phys = Array.of_list (String.split_on_char '\n' text) in
  let n = Array.length phys in
  let out = ref [] in
  let i = ref 0 in
  while !i < n do
    let raw = phys.(!i) in
    let raw = if String.length raw > 0 && raw.[String.length raw - 1] = '\r' then String.sub raw 0 (String.length raw - 1) else raw in
    let no = !base + !i + 1 in
    let body = String.trim (strip_comment raw) in
    incr i;
    if body = "" then out := { no; indent = -1; text = ""; raw } :: !out    (* blank: kept for raw blocks *)
    else begin
      let buf = Buffer.create 80 in
      let add s = if Buffer.length buf > 0 then Buffer.add_char buf ' '; Buffer.add_string buf s in
      let cur = ref body in
      let depth = ref (depth_change body) in
      let cont () = !depth > 0 || (String.length !cur > 0 && !cur.[String.length !cur - 1] = '\\') in
      let piece s = if String.length s > 0 && s.[String.length s - 1] = '\\' then String.sub s 0 (String.length s - 1) else s in
      add (piece body);
      while cont () && !i < n do
        let s = String.trim (strip_comment phys.(!i)) in
        incr i;
        cur := s;
        depth := !depth + depth_change s;
        add (piece s)
      done;
      out := { no; indent = indent_of raw; text = Buffer.contents buf; raw } :: !out
    end
  done;
  Array.of_list (List.rev !out)

(* ---------------------------------------------------------------- tokens *)

type tok =
  | TInt of int
  | TFix of float
  | TStr of string
  | TName of string
  | TOp of string

let show = function
  | TInt n -> string_of_int n | TFix f -> string_of_float f | TStr s -> Printf.sprintf "%S" s
  | TName s -> s | TOp s -> s

let ops3 = [ "..="; "<<="; ">>=" ]
let ops2 = [ ".."; "//"; "<<"; ">>"; "<="; ">="; "=="; "!="; "+="; "-="; "*="; "&="; "|="; "^="; "->" ]
let ops1 = "()[]{},:.+-*/%&|^~<>=;"

let tokenize no s =
  let n = String.length s in
  let is_digit c = c >= '0' && c <= '9' in
  let is_name c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_' || is_digit c in
  let rec go i acc =
    if i >= n then List.rev acc
    else
      let c = s.[i] in
      let run j p = let k = ref j in while !k < n && p s.[!k] do incr k done; !k in
      if c = ' ' || c = '\t' then go (i + 1) acc
      else if is_digit c then begin
        let j = run i (fun c -> is_name c) in
        let w = String.sub s i (j - i) in
        let lw = String.lowercase_ascii w in
        let digits base t =
          String.fold_left (fun v c ->
              if c = '_' then v
              else
                let d = match c with
                  | '0' .. '9' -> Char.code c - 48 | 'a' .. 'f' -> Char.code c - 87
                  | 'A' .. 'F' -> Char.code c - 55 | _ -> 99 in
                if d >= base then err no "%s is not a number" w else v * base + d) 0 t in
        let len = String.length w in
        if len > 2 && String.sub lw 0 2 = "0x" then go j (TInt (digits 16 (String.sub w 2 (len - 2))) :: acc)
        else if len > 2 && String.sub lw 0 2 = "0b" then go j (TInt (digits 2 (String.sub w 2 (len - 2))) :: acc)
        else if j + 1 < n && s.[j] = '.' && is_digit s.[j + 1] then begin
          let k = run (j + 1) (fun c -> is_digit c || c = '_') in
          let txt = String.concat "" (String.split_on_char '_' (String.sub s i (k - i))) in
          go k (TFix (float_of_string txt) :: acc)
        end else go j (TInt (digits 10 w) :: acc)
      end
      else if is_name c then
        let j = run i is_name in go j (TName (String.sub s i (j - i)) :: acc)
      else if c = '"' then begin
        let b = Buffer.create 16 in
        let rec str j =
          if j >= n then err no "a string without its closing quote"
          else match s.[j] with
            | '"' -> j + 1
            | '\\' when j + 1 < n ->
              Buffer.add_char b (match s.[j + 1] with
                  | 'n' -> '\n' | 't' -> '\t' | '0' -> '\000' | c -> c);
              str (j + 2)
            | ch -> Buffer.add_char b ch; str (j + 1) in
        let j = str (i + 1) in
        go j (TStr (Buffer.contents b) :: acc)
      end
      else if c = '\'' && i + 2 < n && s.[i + 2] = '\'' then go (i + 3) (TInt (Char.code s.[i + 1]) :: acc)
      else if i + 3 <= n && List.mem (String.sub s i 3) ops3 then go (i + 3) (TOp (String.sub s i 3) :: acc)
      else if i + 2 <= n && List.mem (String.sub s i 2) ops2 then go (i + 2) (TOp (String.sub s i 2) :: acc)
      else if String.contains ops1 c then go (i + 1) (TOp (String.make 1 c) :: acc)
      else err no "%C is not understood here" c in
  go 0 []

(* ---------------------------------------------------------------- the tree *)

type ty =
  | TyName of string                       (* u8 i8 u16 i16 bool fix ufix str, a type *)
  | TyArr of ty * int option               (* T[N]; T[] for rom tables *)
  | TyRom of ty                            (* rom T[...] *)

type expr = { e : edesc; at : int }
and edesc =
  | Int of int
  | Fix of float
  | Str of string
  | Bool of bool
  | Name of string
  | Field of expr * string
  | Index of expr * expr
  | Call of expr * arg list
  | Unop of string * expr                  (* - ~ not *)
  | Binop of string * expr * expr          (* + - * // / % & | ^ << >> and or *)
  | Compare of expr * (string * expr) list (* a < b <= c *)
  | Cond of expr * expr * expr             (* if c then a else b *)
  | List of expr list
  | Comp of expr * string * expr           (* [e for x in range] *)
  | Range of expr * expr * bool            (* a..b, a..=b *)
  | Spawn of string * arg list             (* spawn Rock(x = 1) *)
  | Dict of (expr * expr) list             (* {'R': dark_red, ...}: build time *)
  | Probe of string * string               (* hits Rock, hit Rock, held fire, pressed fire *)
and arg = Pos of expr | Named of string * expr

type stmt = { s : sdesc; line : int }
and sdesc =
  | Assign of expr * expr
  | Aug of string * expr * expr            (* "+" for += *)
  | Local of string * ty option * expr
  | If of (expr * stmt list) list * stmt list
  | While of expr * stmt list
  | Loop of stmt list
  | Repeat of expr * stmt list
  | For of string * expr * stmt list       (* the iterable: a Range, a pool... *)
  | Break
  | Continue
  | Pass
  | Return of expr option
  | Expr of expr
  | Asm of (string * expr) list * string option * string   (* inputs, out, text *)
  | Kill                                   (* in an actor's method: this slot *)
  | Go of string                           (* go Scene *)
  | Run of string                          (* run Scene: the main loop *)
  | NewGame                                (* new game: the per-game values back *)
  | NextFrame                              (* in a script: suspend for a frame *)
  | Until of expr                          (* in a script: suspend until c *)
  | MoveTo of expr * expr * (string * expr option) list   (* move to (x, y) speed s [max n] *)
  | Step of string                         (* step NAME: a frame of this slot's script *)
  | Restart of expr option * string        (* restart NAME, X[i].restart NAME *)
  | Cmd of string * expr list * (string * expr option) list
  (* a command: text 10, 2, s / number x, y, v digits 5 / screen tiles /
     color white on black / wait frame / log "x={}", x *)

type param = { pname : string; pty : ty; pdefault : expr option }

type decl = { d : ddesc; dline : int }
and ddesc =
  | Game of string * string list * (string * expr option) list
  | Const of string list * ty option * expr list
  | Var of string * ty * expr option * string option     (* per game / per room *)
  | Fn of string * param list * ty option * stmt list
  | Proc of proc
  | Main of stmt list
  | On of string * string list * stmt list                (* on vblank [first] *)
  | Sprite of string * (string * expr option) list * sprite_src
  | Actor of actor
  | Scene of scene
  | Tiles of string * string * string * (string * expr option) list   (* name, kind (txt), file, options *)
  | Font of font                                         (* font T [from "name"] [chars "…"] (SPEC B1) *)
  | Asset of string * string * string * string * (string * expr option) list
      (* image I = png "f" cells (w, h) palette P; palette P = pal "f.pal": keyword, name, kind, file, options *)
  | World of world
  | Block of string * tok list * (tok list * int) list   (* rules:, hud top: — the library reads them *)
  | Song of string * (char * string) list * (string * expr option) list   (* mml a: "…", once, volume n *)
  | Wave of string * expr * (string * expr option) list  (* wave W = [32 samples] | saw … [decay n] *)
  | Sfx of string * (string * expr option) list          (* tone volume […] period […] noise *)
  | Cheat of string * (string * expr option) list        (* cheat "Many lives": lives = 255, …: None asked (ask) *)
  | When of string list * decl list * decl list          (* when zx48: … else: … *)
  | Use of string                                        (* use "../common": its folder's files *)
  | Map of world                                         (* map M = txt "f.txt" tiles T: legend *)
  | Object of string * string * string * (string * expr option) list
      (* object NAME = CLASS KIND(MAP, option value, …): view = Scroller cells(cave, rows 23) *)
and world = {
  wname : string;
  wfile : string;
  wkind : string;                       (* txt, tiled; iso (SPEC C14) *)
  wopts : (string * expr option) list;  (* tiles T, top N *)
  legend : (int * tok list * int) list; (* the character, the rest of its line, its line *)
  named : (string * tok list * int) list;   (* a tile by its name (tiled): its flags, its action *)
}
and scene = {
  scname : string;
  screen_ : bool;                       (* a screen: text, waits, keys *)
  keep : bool;                          (* a screen drawn over what was there *)
  sopts : (string * expr option) list;  (* music M, world W *)
  svars : (string * ty * expr option) list;
  smethods : proc list;                 (* enter:, update: *)
  sfont : font option;                  (* its own font (font T … in its body) *)
  shows : stmt list;                    (* a screen's statements, at its start *)
  handlers : (string * expr option * stmt list) list;   (* on fire / after N *)
  timers : (string * expr * expr option * stmt list * int) list;
      (* a scene's every N [while C]: / after N:, their line *)
}
and sprite_src = Art of string list | File of string * string   (* the kind (txt), the path *)
and font = { ftiles : string; fopts : (string * expr option) list; fline : int }   (* font T from "x" chars "…" *)
and actor = {
  aname : string;
  amax : int option;                    (* None: a singleton *)
  aopts : (string * expr option) list;  (* hitbox (x, y, w, h), sprite S *)
  fields : (string * ty * expr option) list;
  aconsts : (string * expr) list;
  methods : proc list;
  alines : (string * tok list * int) list;   (* anims …, jump sound S, moves …, harms A: the library's *)
  ascripts : (string * stmt list * int) list;  (* script NAME: its body, its line *)
}
and proc = {
  name : string;
  params : param list;
  ret : ty option;
  inline : bool;
  budget : int option;
  bank : int option;                    (* proc … bank N: its code in MegaROM bank N *)
  body : stmt list;
}

(* ---------------------------------------------------------------- parsing *)

(* a token stream over one logical line *)
type stream = { mutable toks : tok list; no : int }

let peek st = match st.toks with t :: _ -> Some t | [] -> None
let peek2 st = match st.toks with _ :: t :: _ -> Some t | _ -> None
let advance st = match st.toks with _ :: r -> st.toks <- r | [] -> ()
let next st = match st.toks with t :: r -> st.toks <- r; t | [] -> err st.no "the line ends too soon"
let is_op st o = peek st = Some (TOp o)
let is_name st w = peek st = Some (TName w)
let expect st o = match next st with TOp x when x = o -> () | t -> err st.no "%s expected, not %s" o (show t)
let expect_name st w = match next st with TName x when x = w -> () | t -> err st.no "%s expected, not %s" w (show t)
let name st = match next st with TName x -> x | t -> err st.no "a name expected, not %s" (show t)
let at_end st = st.toks = []
let finish st = if not (at_end st) then err st.no "%s is not expected here" (show (next st))

let keywords = [ "if"; "else"; "elif"; "and"; "or"; "not"; "for"; "in"; "while"; "true"; "false"; "spawn" ]

let mk st e = { e; at = st.no }

let rec expr st =
  let a = or_expr st in
  if is_name st "if" then begin
    advance st;
    let c = or_expr st in
    expect_name st "else";
    let b = expr st in
    mk st (Cond (c, a, b))
  end else a

and or_expr st =
  let a = ref (and_expr st) in
  while is_name st "or" do advance st; let b = and_expr st in a := mk st (Binop ("or", !a, b)) done;
  !a

and and_expr st =
  let a = ref (not_expr st) in
  while is_name st "and" do advance st; let b = not_expr st in a := mk st (Binop ("and", !a, b)) done;
  !a

and not_expr st =
  if is_name st "not" then (advance st; mk st (Unop ("not", not_expr st))) else comparison st

and comparison st =
  let a = bor st in
  let rec more acc =
    match peek st with
    | Some (TOp ("<" | "<=" | ">" | ">=" | "==" | "!=" as o)) -> advance st; let b = bor st in more ((o, b) :: acc)
    | _ -> List.rev acc in
  match more [] with [] -> a | l -> mk st (Compare (a, l))

and left_assoc ops sub st =
  let a = ref (sub st) in
  let rec go () =
    match peek st with
    | Some (TOp o) when List.mem o ops -> advance st; let b = sub st in a := mk st (Binop (o, !a, b)); go ()
    | _ -> () in
  go (); !a

and bor st = left_assoc [ "|" ] bxor st
and bxor st = left_assoc [ "^" ] band st
and band st = left_assoc [ "&" ] shift st
and shift st = left_assoc [ "<<"; ">>" ] arith st
and arith st = left_assoc [ "+"; "-" ] term st
and term st = left_assoc [ "*"; "//"; "/"; "%" ] unary st

and unary st =
  match peek st with
  | Some (TOp "-") -> advance st; mk st (Unop ("-", unary st))
  | Some (TOp "+") -> advance st; unary st
  | Some (TOp "~") -> advance st; mk st (Unop ("~", unary st))
  | _ -> postfix st

and postfix st =
  let a = ref (atom st) in
  let rec go () =
    match peek st with
    | Some (TOp "(") -> advance st; let args = call_args st in a := mk st (Call (!a, args)); go ()
    | Some (TOp "[") -> advance st; let i = expr st in expect st "]"; a := mk st (Index (!a, i)); go ()
    | Some (TOp ".") -> advance st; let f = name st in a := mk st (Field (!a, f)); go ()
    | _ -> () in
  go (); !a

and call_args st =
  if is_op st ")" then (advance st; [])
  else begin
    let rec go acc =
      let a = match peek st, peek2 st with
        | Some (TName n), Some (TOp "=") -> advance st; advance st; Named (n, expr st)
        | _ -> Pos (expr st) in
      match next st with
      | TOp "," -> if is_op st ")" then (advance st; List.rev (a :: acc)) else go (a :: acc)
      | TOp ")" -> List.rev (a :: acc)
      | t -> err st.no ", or ) expected, not %s" (show t) in
    go []
  end

and range st =
  let a = expr st in
  match peek st with
  | Some (TOp ".." ) -> advance st; let b = expr st in mk st (Range (a, b, false))
  | Some (TOp "..=") -> advance st; let b = expr st in mk st (Range (a, b, true))
  | _ -> a

and atom st =
  match next st with
  | TInt n -> mk st (Int n)
  | TFix f -> mk st (Fix f)
  | TStr s -> mk st (Str s)
  | TName "spawn" ->
    let n = name st in
    let args = if is_op st "(" then (advance st; call_args st) else [] in
    mk st (Spawn (n, args))
  | TName ("hits" | "hit" | "held" | "pressed" | "released" as p) when (match peek st with Some (TName _) -> true | _ -> false) ->
    mk st (Probe (p, name st))
  | TName "true" -> mk st (Bool true)
  | TName "false" -> mk st (Bool false)
  | TName "csv" when (match peek st with Some (TStr _) -> true | _ -> false) ->
    (* csv "f.csv": a table's rows, at build time *)
    let f = match next st with TStr f -> f | _ -> assert false in
    mk st (Call (mk st (Name "csv"), [ Pos (mk st (Str f)) ]))
  | TName n when not (List.mem n keywords) -> mk st (Name n)
  | TOp "(" ->
    let e = expr st in
    if is_op st "," then begin
      (* a tuple: a list at build time *)
      let rec go acc =
        match next st with
        | TOp "," -> if is_op st ")" then (advance st; List.rev acc) else go (expr st :: acc)
        | TOp ")" -> List.rev acc
        | t -> err st.no ", or ) expected, not %s" (show t) in
      mk st (List (go [ e ]))
    end else (expect st ")"; e)
  | TOp "{" ->
    let rec go acc =
      if is_op st "}" then (advance st; List.rev acc)
      else begin
        let k = expr st in
        expect st ":";
        let v = expr st in
        if is_op st "," then advance st;
        go ((k, v) :: acc)
      end in
    mk st (Dict (go []))
  | TOp "[" ->
    if is_op st "]" then (advance st; mk st (List []))
    else begin
      let first = expr st in
      if is_name st "for" then begin
        advance st;
        let v = name st in
        expect_name st "in";
        let it = range st in
        (* [e for a in A for b in B]: the inner lists flattened *)
        let rec more () =
          if is_name st "for" then begin
            advance st;
            let v2 = name st in
            expect_name st "in";
            let it2 = range st in
            (v2, it2) :: more ()
          end else [] in
        let inner = more () in
        expect st "]";
        let rec build body = function
          | [] -> body
          | (v2, it2) :: rest -> mk st (Comp (build body rest, v2, it2)) in
        if inner = [] then mk st (Comp (first, v, it))
        else
          mk st (Call (mk st (Name "__flat"), [ Pos (mk st (Comp (build first inner, v, it))) ]))
      end else begin
        let rec go acc =
          match next st with
          | TOp "," -> if is_op st "]" then (advance st; List.rev acc) else go (expr st :: acc)
          | TOp "]" -> List.rev acc
          | t -> err st.no ", or ] expected, not %s" (show t) in
        mk st (List (go [ first ]))
      end
    end
  | t -> err st.no "%s cannot start a value" (show t)

let rec ty st =
  let base = match next st with
    | TName "rom" -> `Rom
    | TName n -> `T (TyName n)
    | t -> err st.no "a type expected, not %s" (show t) in
  match base with
  | `Rom -> TyRom (ty st)
  | `T t ->
    if is_op st "[" then begin
      advance st;
      if is_op st "]" then (advance st; TyArr (t, None))
      else match next st with
        | TInt n -> expect st "]"; TyArr (t, Some n)
        | tk -> err st.no "an array's length expected, not %s" (show tk)
    end else t

(* the tokens split at the ';' outside brackets *)
let split_semis toks =
  let rec go depth cur acc = function
    | [] -> List.rev (if cur = [] then acc else List.rev cur :: acc)
    | (TOp ("(" | "[" | "{") as t) :: r -> go (depth + 1) (t :: cur) acc r
    | (TOp (")" | "]" | "}") as t) :: r -> go (depth - 1) (t :: cur) acc r
    | TOp ";" :: r when depth = 0 -> go depth [] (if cur = [] then acc else List.rev cur :: acc) r
    | t :: r -> go depth (t :: cur) acc r in
  go 0 [] [] toks

(* the tokens of a header up to its top-level ':', and what follows it *)
let split_colon toks =
  let rec go depth acc = function
    | [] -> None
    | (TOp ("(" | "[" | "{") as t) :: r -> go (depth + 1) (t :: acc) r
    | (TOp (")" | "]" | "}") as t) :: r -> go (depth - 1) (t :: acc) r
    | TOp ":" :: r when depth = 0 -> Some (List.rev acc, r)
    | t :: r -> go depth (t :: acc) r in
  go 0 [] toks

(* the commands, statements that start with a word and take
   comma-separated values and "word value" options *)
let commands = [ "screen"; "text"; "number"; "border"; "color"; "cls"; "log"; "wait"; "tile"; "fill"; "draw"; "blink"; "sound"; "music"; "ink"; "say";
                  "freeze"; "thaw"; "palette"; "fade" ]
(* options that take no value *)
let flag_options = [ "zeros"; "center" ]

let command_args st =
  let args = ref [] and opts = ref [] in
  (* after a value, a word with no comma before it is an option
     ("number x, y, v digits 5", "color white on black"); after a comma
     comes a value *)
  let rec go after_value =
    match peek st with
    | None -> ()
    | Some (TName w) when after_value && not (List.mem w keywords) ->
      advance st;
      if List.mem w flag_options || at_end st || is_op st "," then opts := (w, None) :: !opts
      else opts := (w, Some (expr st)) :: !opts;
      if is_op st "," then (advance st; go false) else go true
    | Some (TOp ",") -> advance st; go false
    | _ ->
      let e = expr st in
      args := e :: !args;
      (match peek st with
       | _ when e.e = Name "center" -> go false        (* text center y, s *)
       | Some (TOp ",") -> advance st; go false
       | Some (TName _) -> go true
       | None -> ()
       | Some t -> err st.no "%s is not expected here" (show t)) in
  go false;
  List.rev !args, List.rev !opts

(* ---- blocks of lines *)

type src = { lines : line array; mutable i : int }

let cur src = if src.i < Array.length src.lines then Some src.lines.(src.i) else None

let rec skip_blank src =
  match cur src with Some l when l.indent < 0 -> src.i <- src.i + 1; skip_blank src | _ -> ()

(* the lines of the block under a header at [indent], as they are *)
let raw_block src indent =
  let out = ref [] in
  let rec go () =
    match cur src with
    | Some l when l.indent < 0 -> out := l :: !out; src.i <- src.i + 1; go ()
    | Some l when l.indent > indent -> out := l :: !out; src.i <- src.i + 1; go ()
    | _ -> () in
  go ();
  (* blank lines at the end belong to what follows *)
  let rec trim = function l :: r when l.indent < 0 -> trim r | l -> l in
  let ls = List.rev (trim !out) in
  let base = List.fold_left (fun m l -> if l.indent < 0 then m else min m l.indent) max_int ls in
  List.map (fun l -> if l.indent < 0 || String.length l.raw < base then ""
             else String.sub l.raw base (String.length l.raw - base)) ls

let rec stmt_block src indent (inline : tok list) no : stmt list =
  if inline <> [] then List.concat_map (fun t -> simple_stmt { toks = t; no } src indent) (split_semis inline)
  else begin
    skip_blank src;
    match cur src with
    | Some l when l.indent > indent ->
      let bi = l.indent in
      let out = ref [] in
      let rec go () =
        skip_blank src;
        match cur src with
        | Some l when l.indent = bi -> out := List.rev_append (stmt_line src) !out; go ()
        | Some l when l.indent > bi -> err l.no "this line is indented more than the block"
        | _ -> () in
      go ();
      List.rev !out
    | _ -> err no "a block expected after ':'"
  end

(* the statements of the current line (and its block) *)
and stmt_line src =
  let l = match cur src with Some l -> l | None -> assert false in
  src.i <- src.i + 1;
  let toks = tokenize l.no l.text in
  match toks with
  | TName ("if" | "while" | "repeat" | "for" | "loop" | "asm") :: _ -> [ compound src l toks ]
  | TName "elif" :: _ | TName "else" :: _ -> err l.no "%s without its if" (show (List.hd toks))
  | _ -> List.concat_map (fun t -> simple_stmt { toks = t; no = l.no } src l.indent) (split_semis toks)

and header src (l : line) toks =
  match split_colon toks with
  | Some (h, rest) -> h, rest
  | None -> err l.no "':' expected at the end of the header"

and compound src l toks =
  let no = l.no in
  let block rest = stmt_block src l.indent rest no in
  let mk s = { s; line = no } in
  match toks with
  | TName "if" :: _ ->
    let h, rest = header src l toks in
    let st = { toks = List.tl h; no } in
    let c = expr st in finish st;
    let first = (c, block rest) in
    let rec arms acc =
      skip_blank src;
      match cur src with
      | Some l2 when l2.indent = l.indent ->
        let t2 = tokenize l2.no l2.text in
        (match t2 with
         | TName "elif" :: _ ->
           src.i <- src.i + 1;
           let h, rest = header src l2 t2 in
           let st = { toks = List.tl h; no = l2.no } in
           let c = expr st in finish st;
           arms ((c, stmt_block src l2.indent rest l2.no) :: acc)
         | TName "else" :: _ ->
           src.i <- src.i + 1;
           let h, rest = header src l2 t2 in
           if List.length h <> 1 then err l2.no "else takes no condition (elif does)";
           List.rev acc, stmt_block src l2.indent rest l2.no
         | _ -> List.rev acc, [])
      | _ -> List.rev acc, [] in
    let a, e = arms [ first ] in
    mk (If (a, e))
  | TName "while" :: _ ->
    let h, rest = header src l toks in
    let st = { toks = List.tl h; no } in
    let c = expr st in finish st;
    mk (While (c, block rest))
  | TName "loop" :: _ ->
    let h, rest = header src l toks in
    if List.length h <> 1 then err no "loop takes nothing before its ':'";
    mk (Loop (block rest))
  | TName "repeat" :: _ ->
    let h, rest = header src l toks in
    let st = { toks = List.tl h; no } in
    let n = expr st in finish st;
    mk (Repeat (n, block rest))
  | TName "for" :: _ ->
    let h, rest = header src l toks in
    let st = { toks = List.tl h; no } in
    let v = name st in
    expect_name st "in";
    let it = range st in
    let it =
      if is_name st "step" then begin
        advance st;
        let s = expr st in
        { e = Call ({ e = Name "__step"; at = no }, [ Pos it; Pos s ]); at = no }
      end else it in
    finish st;
    mk (For (v, it, block rest))
  | TName "asm" :: _ ->
    let h, rest = header src l toks in
    if rest <> [] then err no "an asm block's text goes on the lines below";
    let st = { toks = List.tl h; no } in
    let inputs = if is_op st "(" then (advance st; call_args st) else [] in
    let inputs = List.map (function Named (r, e) -> (r, e) | Pos _ -> err no "asm(a = …, hl = …): registers by name") inputs in
    let out = if is_name st "out" then (advance st; Some (name st)) else None in
    if out <> None then err no "asm … out REG: not yet (an asm block is a statement)";
    finish st;
    let text = String.concat "\n" (raw_block src l.indent) in
    mk (Asm (inputs, out, text))
  | _ -> assert false

and simple_stmt st src _indent =
  let no = st.no in
  let mk s = [ { s; line = no } ] in
  match st.toks with
  | [ TName "break" ] -> mk Break
  | [ TName "continue" ] -> mk Continue
  | [ TName "pass" ] -> mk Pass
  | [ TName "kill" ] -> mk Kill
  | [ TName "go"; TName n ] -> mk (Go n)
  | [ TName "run"; TName n ] -> mk (Run n)
  | [ TName "new"; TName "game" ] -> mk NewGame
  (* the rules and the flow (LIBRARY L20): lose life, over, done *)
  | [ TName "lose"; TName "life" ] -> mk (Cmd ("lose life", [], []))
  | TName "say" :: TStr txt :: TName "for" :: rest ->
    (* say "TEXT" for N (LIBRARY L18; for is a keyword, not an option) *)
    let st = { toks = rest; no } in
    let e = expr st in finish st;
    mk (Cmd ("say", [ { e = Str txt; at = no } ], [ "for", Some e ]))
  | TName "music" :: TName "volume" :: rest ->
    (* music volume n [channel c] (0-15): the AY's songs that loud from
       now on, all three channels or one *)
    let st = { toks = rest; no } in
    let e = expr st in
    let ch = if is_name st "channel" then (advance st; [ "channel", Some (expr st) ]) else [] in
    finish st;
    mk (Cmd ("music volume", [ e ], ch))
  | [ TName "music"; TName "resume"; TName n ] ->
    (* music resume S: S from where it was left playing (another song
       begun, or the music stopped, while it played), else from its start *)
    mk (Cmd ("music resume", [ { e = Name n; at = no } ], []))
  | TName "music" :: TName "tempo" :: rest ->
    (* music tempo d (SPEC B3): d added to the song's tempo *)
    let st = { toks = rest; no } in
    let e = expr st in finish st;
    mk (Cmd ("music tempo", [ e ], []))
  | [ TName ("over" | "done" as k) ] -> mk (Cmd (k, [], []))
  | [ TName ("over" | "done" as k); TName "fade"; _ ] -> err no "%s fade N: not yet (%s is)" k k
  | [ TName "next"; TName "frame" ] -> mk NextFrame
  | TName "until" :: rest -> let st = { toks = rest; no } in let c = expr st in finish st; mk (Until c)
  | TName "fire" :: TName a :: TName "from" :: rest ->
    (* fire A from (x, y) at B speed v [dirs D] [sound S [priority p]] *)
    let st = { toks = rest; no } in
    let from = expr st in
    expect_name st "at";
    let b = name st in
    let rec opts acc =
      match peek st with
      | None -> List.rev acc
      | Some (TName w) -> advance st; let e = expr st in opts ((w, Some e) :: acc)
      | Some t -> err no "%s is not expected here" (show t) in
    mk (Cmd ("fire", [ { e = Name a; at = no }; from; { e = Name b; at = no } ], opts []))
  | TName "clear" :: (TName _ :: _ as rest) when List.exists (function TName n -> n <> "" && Char.uppercase_ascii n.[0] = n.[0] | _ -> false) [ List.hd rest ] ->
    (* clear A, B: the pools emptied *)
    let names = List.filter_map (function TName n -> Some { e = Name n; at = no } | TOp "," -> None | t -> err no "clear A, B: not %s" (show t)) rest in
    mk (Cmd ("clear", names, []))
  | TName "place" :: rest ->
    (* place A count n random in R [away (x, y, r)] [(field e, …)], place
       each A random in R … *)
    let st = { toks = rest; no } in
    let each = is_name st "each" in
    if each then advance st;
    let a = name st in
    let n = if each then { e = Name "each"; at = no } else (expect_name st "count"; expr st) in
    expect_name st "random";
    expect_name st "in";
    let region = range st in
    (* away (x, y, r): read item by item (a tuple then "(" would be a call) *)
    let away = if is_name st "away" then begin
        advance st; expect st "(";
        let x = expr st in expect st ","; let y = expr st in expect st ","; let r = expr st in expect st ")";
        { e = List [ x; y; r ]; at = no }
      end else { e = List []; at = no } in
    let fields = if is_op st "(" then begin
        advance st;
        let rec go acc =
          if is_op st ")" then (advance st; List.rev acc)
          else begin
            if acc <> [] then expect st ",";
            let f = name st in
            let e = expr st in
            go ((f, Some e) :: acc)
          end in
        go []
      end else [] in
    finish st;
    mk (Cmd ("place", [ { e = Name a; at = no }; n; region; away ], fields))
  | TName "move" :: TName "to" :: rest ->
    let st = { toks = rest; no } in
    let x, y = match (expr st).e with
      | List [ x; y ] -> x, y
      | _ -> err no "move to (x, y) speed s [max n]" in
    let rec opts acc =
      match peek st with
      | None -> List.rev acc
      | Some (TName w) -> advance st; let e = expr st in opts ((w, Some e) :: acc)
      | Some t -> err no "%s is not expected here" (show t) in
    mk (MoveTo (x, y, opts []))
  | [ TName "step"; TName n ] -> mk (Step n)
  | [ TName "restart"; TName n ] -> mk (Restart (None, n))
  | toks when (match List.rev toks with TName _ :: TName "restart" :: TOp "." :: _ :: _ -> true | _ -> false) ->
    (* X[i].restart NAME *)
    let r = List.rev toks in
    let n = match r with TName n :: _ -> n | _ -> assert false in
    let obj = List.rev (List.tl (List.tl (List.tl r))) in
    let st = { toks = obj; no } in
    let e = expr st in finish st;
    mk (Restart (Some e, n))
  | [ TName "update"; TName "all"; TName n ] -> mk (Cmd ("update_all", [ { e = Name n; at = no } ], []))
  | [ TName "flush"; TName "sprites" ] -> mk (Cmd ("flush_sprites", [], []))
  | [ TName "backdrop" ] -> mk (Cmd ("backdrop", [], []))   (* the large sprites' background: the screen now *)
  | [ TName "backdrop"; TName "tiles" ] -> mk (Cmd ("backdrop", [], [ "tiles", None ]))   (* … the screen's tiles and text *)
  | TName "draw" :: rest ->
    (* draw [SHEET] [frame F] [flip] [color C] *)
    let st = { toks = rest; no } in
    let sheet = match peek st with
      | Some (TName w) when not (List.mem w [ "frame"; "flip"; "color"; "first"; "at"; "ox"; "oy" ]) -> advance st; [ { e = Name w; at = no } ]
      | _ -> [] in
    let rec opts acc =
      match peek st with
      | None -> List.rev acc
      | Some (TName "flip") ->
        (* draw flip: the actor's flip; draw flip EXPR *)
        advance st;
        (match peek st with
         | None | Some (TName ("frame" | "color" | "first" | "at" | "ox" | "oy")) -> opts (("flip", None) :: acc)
         | _ -> let e = expr st in opts (("flip", Some e) :: acc))
      | Some (TName ("first" as w)) -> advance st; opts ((w, None) :: acc)
      | Some (TName w) -> advance st; let e = expr st in opts ((w, Some e) :: acc)
      | Some t -> err no "%s is not expected in draw" (show t) in
    mk (Cmd ("draw", sheet, opts []))
  | TName "return" :: _ ->
    advance st;
    if at_end st then mk (Return None) else (let e = expr st in finish st; mk (Return (Some e)))
  | TName ("if" | "while" | "for" | "repeat" | "loop") :: _ ->
    (* a compound statement after a ';' or an inline ':' *)
    let l = { no; indent = -2; text = ""; raw = "" } in
    [ compound src l st.toks ]
  | TName "let" :: _ ->
    advance st;
    let v = name st in
    let t = if is_op st ":" then (advance st; Some (ty st)) else None in
    expect st "=";
    let e = expr st in finish st;
    mk (Local (v, t, e))
  | TName v :: TOp ":" :: _ ->
    advance st; advance st;
    let t = ty st in
    expect st "=";
    let e = expr st in finish st;
    mk (Local (v, Some t, e))
  | TName c :: _ when List.mem c commands
                      && (match peek2 st with Some (TOp ("=" | "+=" | "-=" | "(" | "[" | ".")) -> false | _ -> true) ->
    advance st;
    let args, opts = command_args st in
    mk (Cmd (c, args, opts))
  | _ ->
    let target = expr st in
    (match peek st with
     | Some (TOp "=") -> advance st; let e = expr st in finish st; mk (Assign (target, e))
     | Some (TOp ("+=" | "-=" | "*=" | "&=" | "|=" | "^=" | "<<=" | ">>=" as o)) ->
       advance st;
       let e = expr st in finish st;
       mk (Aug (String.sub o 0 (String.length o - 1), target, e))
     | None -> mk (Expr target)
     | Some t -> err no "%s is not expected here" (show t))

(* ---- declarations *)

let params st =
  if not (is_op st "(") then []
  else begin
    advance st;
    if is_op st ")" then (advance st; [])
    else
      let rec go acc =
        let pname = name st in
        expect st ":";
        let pty = ty st in
        let pdefault = if is_op st "=" then (advance st; Some (expr st)) else None in
        let p = { pname; pty; pdefault } in
        match next st with
        | TOp "," -> go (p :: acc)
        | TOp ")" -> List.rev (p :: acc)
        | t -> err st.no ", or ) expected, not %s" (show t) in
      go []
  end

let src_ref = ref { lines = [||]; i = 0 }

(* the lines of an actor that the library reads (LIBRARY §L11, §L22) *)
let actor_lines = [ "anims"; "jump"; "hurt"; "moves"; "harms"; "stomps"; "rides"; "fire"; "move"; "aim"; "lock"; "bounds";
                     "hp"; "score"; "die"; "strikes"; "life"; "on"; "draw"; "emits"; "rough"; "gas"; "crash" ]

(* a formation's lines (LIBRARY L23): its members' fields, its march, what
   it emits *)
let formation_lines = [ "each"; "march"; "emits" ]

(* the actor's options that take no value *)
let actor_flags = [ "platformer"; "topdown"; "body"; "twinstick"; "ship"; "racer"; "turns" ]   (* turns: an iso walker's (SPEC C14) *)

(* the lines of a block below line l, tokenized *)
let block_lines src (l : line) =
  skip_blank src;
  match cur src with
  | Some l2 when l2.indent > l.indent ->
    let bi = l2.indent in
    let rec go acc =
      skip_blank src;
      match cur src with
      | Some m when m.indent = bi -> src.i <- src.i + 1; go ((tokenize m.no m.text, m.no) :: acc)
      | Some m when m.indent > bi -> err m.no "this line is indented more than the block's"
      | _ -> List.rev acc in
    go []
  | _ -> []

(* an actor's lines: fields (x: u8 = 0), constants, methods (update:,
   proc name(…):) *)
let actor_body ?(formation = false) src (l : line) aname amax aopts =
  skip_blank src;
  let fields = ref [] and consts = ref [] and methods = ref [] and alines = ref [] and scripts = ref [] in
  (match cur src with
   | Some l2 when l2.indent > l.indent ->
     let bi = l2.indent in
     let rec go () =
       skip_blank src;
       match cur src with
       | Some m when m.indent = bi ->
         src.i <- src.i + 1;
         let toks = tokenize m.no m.text in
         let st = { toks; no = m.no } in
         let method_ name params ret rest =
           let body = stmt_block src m.indent rest m.no in
           methods := { name; params; ret; inline = false; budget = None; bank = None; body } :: !methods in
         (match toks with
          | TName "const" :: _ ->
            advance st;
            let n = name st in expect st "="; let e = expr st in finish st;
            consts := (n, e) :: !consts
          | TName "script" :: TName n :: TOp ":" :: rest ->
            let body = stmt_block src m.indent rest m.no in
            scripts := (n, body, m.no) :: !scripts
          | TName "proc" :: _ ->
            let h, rest = header src m toks in
            let st = { toks = List.tl h; no = m.no } in
            let n = name st in
            let ps = params st in
            let ret = if is_op st "->" then (advance st; Some (ty st)) else None in
            finish st;
            method_ n ps ret rest
          | [ TName n; TOp ":" ] -> method_ n [] None []
          | TName n :: TOp ":" :: (TName t :: _ as rest)
            when List.mem t [ "u8"; "i8"; "u16"; "i16"; "bool"; "fix"; "ufix"; "str" ] ->
            let st = { toks = rest; no = m.no } in
            let t = ty st in
            let init = if is_op st "=" then (advance st; Some (expr st)) else None in
            finish st;
            fields := (n, t, init) :: !fields
          | TName "on" :: TName ev :: TOp ":" :: rest when formation -> method_ ("on_" ^ ev) [] None rest
          | TName n :: TOp ":" :: rest -> method_ n [] None rest
          | TName k :: rest when (if formation then List.mem k formation_lines else List.mem k actor_lines) ->
            alines := (k, rest, m.no) :: !alines
          | _ -> err m.no "an actor holds fields (x: u8), constants (const) and methods (update:)");
         go ()
       | Some m when m.indent > bi -> err m.no "this line is indented more than the actor's"
       | _ -> () in
     go ()
   | _ -> ());
  { aname; amax; aopts; fields = List.rev !fields; aconsts = List.rev !consts; methods = List.rev !methods;
    alines = List.rev !alines; ascripts = List.rev !scripts }

(* a scene's lines: var, enter:, update:; a screen's: statements, and
   on fire: / after N: *)
(* font T [from "name"] [chars "…"]: the rest of the line after "font" *)
let font_of st =
  let t = name st in
  let rec options acc =
    match peek st with
    | None -> List.rev acc
    | Some (TName (("from" | "chars") as w)) -> advance st; let e = expr st in options ((w, Some e) :: acc)
    | Some k -> err st.no "font %s: from \"a tile\" and chars \"…\", not %s" t (show k) in
  { ftiles = t; fopts = options []; fline = st.no }

let scene_body src (l : line) scname screen_ keep sopts =
  skip_blank src;
  let vars = ref [] and methods = ref [] and shows = ref [] and handlers = ref [] and timers = ref [] and font = ref None in
  (match cur src with
   | Some l2 when l2.indent > l.indent ->
     let bi = l2.indent in
     let rec go () =
       skip_blank src;
       match cur src with
       | Some m when m.indent = bi ->
         let toks = tokenize m.no m.text in
         (match toks with
          | TName "font" :: TName _ :: _ ->
            src.i <- src.i + 1;
            if !font <> None then err m.no "a second font in scene %s" scname;
            font := Some (font_of { toks = List.tl toks; no = m.no })
          | TName "var" :: _ ->
            src.i <- src.i + 1;
            let st = { toks = List.tl toks; no = m.no } in
            let n = name st in expect st ":"; let t = ty st in
            let init = if is_op st "=" then (advance st; Some (expr st)) else None in
            finish st;
            vars := (n, t, init) :: !vars
          | TName (("enter" | "update" | "vblank") as n) :: TOp ":" :: rest when not screen_ || n = "enter" ->
            src.i <- src.i + 1;
            let body = stmt_block src m.indent rest m.no in
            methods := { name = n; params = []; ret = None; inline = false; budget = None; bank = None; body } :: !methods
          | TName "on" :: _ | TName "after" :: _ | TName "every" :: _ when screen_ ->
            src.i <- src.i + 1;
            let h, rest = header src m toks in
            let st = { toks = h; no = m.no } in
            let kind = name st in
            let arg = if kind = "every" then begin
                (* every N [while C] (LIBRARY L19): [N; C] with the condition *)
                let n = expr st in
                if is_name st "while" then (advance st; Some { e = List [ n; expr st ]; at = m.no }) else Some n
              end else if kind = "after" then begin
                (* (N's arithmetic only: its "or" is the line's) *)
                let n = arith st in
                (* after N or BUTTON after M (LIBRARY L19) *)
                if is_name st "or" then begin
                  advance st;
                  let k = name st in
                  if not (is_name st "after") then err m.no "after N or BUTTON after M: STMT";
                  advance st;
                  let mm = expr st in
                  Some { e = List [ n; { e = Name k; at = m.no }; mm ]; at = m.no }
                end else Some n
              end else (let k = name st in Some { e = Name k; at = m.no }) in
            finish st;
            handlers := (kind, arg, stmt_block src m.indent rest m.no) :: !handlers
          | TName "on" :: TName "over" :: TOp ":" :: rest when not screen_ ->
            (* on over: when the lives reach 0 (LIBRARY L20) *)
            src.i <- src.i + 1;
            let body = stmt_block src m.indent rest m.no in
            methods := { name = "over"; params = []; ret = None; inline = false; budget = None; bank = None; body } :: !methods
          | TName (("every" | "after") as kind) :: _ when not screen_ ->
            src.i <- src.i + 1;
            let h, rest = header src m toks in
            let st = { toks = List.tl h; no = m.no } in
            let n = expr st in
            let c = if kind = "every" && is_name st "while" then (advance st; Some (expr st)) else None in
            finish st;
            timers := (kind, n, c, stmt_block src m.indent rest m.no, m.no) :: !timers
          | _ when screen_ -> shows := List.rev_append (stmt_line src) !shows
          | _ -> err m.no "a scene holds var, font, enter:, update:, on over:, every N: and after N:");
         go ()
       | Some m when m.indent > bi -> err m.no "this line is indented more than the scene's"
       | _ -> () in
     go ()
   | _ -> ());
  { scname; screen_; keep; sopts; svars = List.rev !vars; smethods = List.rev !methods; sfont = !font;
    shows = List.rev !shows; handlers = List.rev !handlers; timers = List.rev !timers }

let rec decl ?(at = 0) src =
  skip_blank src;
  match cur src with
  | None -> None
  | Some l ->
    if l.indent > at then err l.no "a declaration is not indented";
    src.i <- src.i + 1;
    let toks = tokenize l.no l.text in
    let no = l.no in
    let st = { toks; no } in
    let mk d = Some { d; dline = no } in
    let body () =
      let h, rest = header src l toks in
      h, stmt_block src l.indent rest no in
    match toks with
    | [ TName "use"; TStr d ] -> mk (Use d)
    | TName "game" :: _ ->
      advance st;
      let title = match next st with TStr s -> s | t -> err no "the game's name, in quotes, not %s" (show t) in
      expect_name st "for";
      let rec targets acc =
        let t = name st in
        if is_op st "," then (advance st; targets (t :: acc)) else List.rev (t :: acc) in
      let ts = targets [] in
      let rec options acc =
        match peek st with
        | None -> List.rev acc
        | Some (TName w) ->
          advance st;
          (match peek st with
           | Some (TInt _) | Some (TOp "(") | Some (TStr _) -> options ((w, Some (expr st)) :: acc)
           | _ -> options ((w, None) :: acc))
        | Some t -> err no "%s is not expected here" (show t) in
      mk (Game (title, ts, options []))
    | TName "const" :: _ ->
      advance st;
      let rec names acc =
        let n = name st in
        if is_op st "," then (advance st; names (n :: acc)) else List.rev (n :: acc) in
      let ns = names [] in
      let t = if is_op st ":" then (advance st; Some (ty st)) else None in
      expect st "=";
      let rec values acc =
        let e = expr st in
        if is_op st "," then (advance st; values (e :: acc)) else List.rev (e :: acc) in
      let vs = values [] in
      (* const T: rom … = … bank N: the table in MegaROM bank N (read by
         the procs of that bank) *)
      if is_name st "bank" then begin
        advance st;
        match next st, ns with
        | TInt v, [ n ] -> Hashtbl.replace const_banks n (v, no)
        | TName "auto", [ n ] -> Hashtbl.replace const_banks n (-1, no)
        | t, _ -> err no "const NAME: rom … = … bank N (or bank auto), not %s" (show t)
      end;
      if is_name st "data" then begin
        advance st;
        match next st, ns with
        | TInt v, [ n ] -> Hashtbl.replace const_data n (v, no)
        | t, _ -> err no "const NAME: rom … = … data N, not %s" (show t)
      end;
      finish st;
      if List.length ns <> List.length vs then err no "%d names, %d values" (List.length ns) (List.length vs);
      mk (Const (ns, t, vs))
    | TName "cheat" :: _ ->
      (* cheat "what it does": VAR = VALUE, …: the emulator's poke screen
         (zt build writes them, GAME.pok beside the image); VAR = ask:
         the player gives the value *)
      advance st;
      let title = match next st with TStr s -> s | t -> err no "cheat \"what it does\": VAR = VALUE, …, not %s" (show t) in
      expect st ":";
      let rec sets acc =
        let n = name st in
        expect st "=";
        let v = if is_name st "ask" then (advance st; None) else Some (expr st) in
        let acc = (n, v) :: acc in
        if is_op st "," then (advance st; sets acc) else List.rev acc in
      let s = sets [] in
      finish st;
      mk (Cheat (title, s))
    | TName "var" :: _ ->
      advance st;
      let n = name st in
      expect st ":";
      let t = ty st in
      let init = if is_op st "=" then (advance st; Some (expr st)) else None in
      let per = if is_name st "per" then (advance st; Some (name st)) else None in
      finish st;
      mk (Var (n, t, init, per))
    | TName "fn" :: _ ->
      let h, b = body () in
      let st = { toks = List.tl h; no } in
      let n = name st in
      let ps = params st in
      let ret = if is_op st "->" then (advance st; Some (ty st)) else None in
      finish st;
      mk (Fn (n, ps, ret, b))
    | TName ("proc" | "inline") :: _ ->
      let h, b = body () in
      let st = { toks = h; no } in
      let inline = is_name st "inline" in
      if inline then advance st;
      expect_name st "proc";
      let n = name st in
      let ps = params st in
      let ret = if is_op st "->" then (advance st; Some (ty st)) else None in
      let budget = if is_name st "budget" then (advance st; match next st with TInt v -> Some v | t -> err no "budget N, not %s" (show t)) else None in
      (* (SPEC A6: inline and budget are not built: nothing reads them) *)
      if inline then err no "inline proc: not yet (a proc is a call)";
      if budget <> None then err no "proc … budget N: not yet (nothing checks it)";
      let bank = if is_name st "bank" then (advance st; match next st with
        | TInt v -> Some v | TName "auto" -> Some (-1)          (* bank auto: the compiler's choice *)
        | t -> err no "bank N or bank auto, not %s" (show t)) else None in
      finish st;
      mk (Proc { name = n; params = ps; ret; inline; budget; bank; body = b })
    | TName "sprite" :: _ ->
      advance st;
      let n = name st in
      let src, rest =
        if is_op st "=" then begin
          advance st;
          let kind = name st in
          let path = match next st with TStr p -> p | t -> err no "a file name in quotes, not %s" (show t) in
          File (kind, path), st.toks
        end else (Art [], st.toks) in
      let st = { toks = rest; no } in
      let rec options acc =
        match peek st with
        | None | Some (TOp ":") -> List.rev acc
        | Some (TName ("mirror" | "shared" | "overlap" | "nomask" | "runs" as w)) -> advance st; options ((w, None) :: acc)
        (* turn [N]: N quarter turns clockwise (1 without N) *)
        | Some (TName "turn") ->
          advance st;
          (match peek st with
           | Some (TInt _) -> let e = expr st in options (("turn", Some e) :: acc)
           | _ -> options (("turn", None) :: acc))
        | Some (TName w) -> advance st; let e = expr st in options ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected here" (show t) in
      let opts = options [] in
      let src = match src with
        | Art _ ->
          if not (is_op st ":") then err no "sprite NAME …: then its picture below, or sprite NAME = txt \"file\"";
          advance st; finish st;
          Art (raw_block src_ref.contents l.indent)
        | f -> finish st; f in
      mk (Sprite (n, opts, src))
    | TName "actor" :: _ ->
      let h, rest = header src l toks in
      if rest <> [] then err no "an actor's fields and methods go on the lines below";
      let st = { toks = List.tl h; no } in
      let n = name st in
      let rec options amax acc =
        match peek st with
        | None -> amax, List.rev acc
        | Some (TName "max") -> advance st; (match next st with TInt k -> options (Some k) acc | t -> err no "max N, not %s" (show t))
        | Some (TName w) when List.mem w actor_flags
                              && not (w = "body" && (match st.toks with _ :: TOp "(" :: _ -> true | _ -> false)) ->
          advance st; options amax ((w, None) :: acc)
        | Some (TName "scrolls") ->
          (* scrolls with VIEW: moved with the scenery when the view steps *)
          advance st;
          (match next st with TName "with" -> () | t -> err no "scrolls with VIEW, not %s" (show t));
          let e = expr st in options amax (("scrolls", Some e) :: acc)
        | Some (TName w) -> advance st; let e = expr st in options amax ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected here" (show t) in
      let amax, aopts = options None [] in
      mk (Actor (actor_body src l n amax aopts))
    | TName "formation" :: _ ->
      (* formation F of A grid (c, r) step (dx, dy): an actor's record
         marked __formation, its lines and its on EVENT: methods; the
         library makes it into variables and procedures *)
      let h, rest = header src l toks in
      if rest <> [] then err no "a formation's lines go below it";
      let st = { toks = List.tl h; no } in
      let n = name st in
      let rec options acc =
        match peek st with
        | None -> List.rev acc
        | Some (TName w) -> advance st; let e = expr st in options ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected here" (show t) in
      let opts = options [] in
      mk (Actor (actor_body ~formation:true src l n None (("__formation", None) :: opts)))
    | TName (("scene" | "screen") as kind) :: _ ->
      let h, rest = header src l toks in
      if rest <> [] then err no "a %s's lines go below it" kind;
      let st = { toks = List.tl h; no } in
      let n = name st in
      let rec options keep acc =
        match peek st with
        | None -> keep, List.rev acc
        | Some (TName "keep") -> advance st; options true acc
        | Some (TName "cells") -> advance st; options keep (("cells", None) :: acc)
        | Some (TName w) -> advance st; let e = expr st in options keep ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected here" (show t) in
      let keep, sopts = options false [] in
      mk (Scene (scene_body src l n (kind = "screen") keep sopts))
    | TName (("image" | "palette") as kw) :: TName _ :: TOp "=" :: _ ->
      advance st;
      let n = name st in
      expect st "=";
      let kind = name st in
      let path = match next st with TStr p -> p | t -> err no "a file name in quotes, not %s" (show t) in
      let rec options acc =
        match peek st with
        | None -> List.rev acc
        | Some (TName (("opaque" | "raw") as w)) -> advance st; options ((w, None) :: acc)
        | Some (TName w) -> advance st; let e = expr st in options ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected here" (show t) in
      mk (Asset (kw, n, kind, path, options []))
    | TName "font" :: TName _ :: _ ->
      advance st;
      mk (Font (font_of st))
    | TName "tiles" :: _ ->
      advance st;
      let n = name st in
      expect st "=";
      let kind = name st in
      let path = match next st with TStr p -> p | t -> err no "a file name in quotes, not %s" (show t) in
      let rec options acc =
        match peek st with
        | None -> List.rev acc
        | Some (TName ("dedupe" | "reduce" as w)) -> advance st; options ((w, None) :: acc)
        | Some (TName w) -> advance st; let e = expr st in options ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected here" (show t) in
      mk (Tiles (n, kind, path, options []))
    | TName "object" :: _ ->
      (* object NAME = CLASS KIND(MAP, rows 23, top 1) *)
      let st = { toks = List.tl toks; no } in
      let n = name st in
      expect st "=";
      let cls = name st in
      (* CLASS(options): an object without a kind and a map (Aim) *)
      let kind, target, first = if is_op st "(" then (advance st; "", "", true) else begin
          let kind = name st in
          expect st "(";
          kind, name st, false end in
      let rec options acc =
        if is_op st ")" then (advance st; List.rev acc)
        else begin
          if acc <> [] || not first then expect st ",";
          let w = name st in
          if is_op st "," || is_op st ")" then options ((w, None) :: acc)
          else let e = expr st in options ((w, Some e) :: acc)
        end in
      let opts = options [] in
      if not (at_end st) then err no "%s after the object's )" (match peek st with Some t -> show t | None -> "");
      mk (Object (n, (if kind = "" then cls else cls ^ " " ^ kind), target, opts))
    | TName ("world" | "map" as kw) :: _ ->
      (* a csv map's legend (its tiles' flags) may be left out, and its ':' *)
      let h, rest = match split_colon toks with
        | Some (h, rest) -> h, rest
        | None when kw = "map" -> toks, []
        | None -> header src l toks in
      if rest <> [] then err no "a %s's legend goes on the lines below" kw;
      let st = { toks = List.tl h; no } in
      let n = name st in
      expect st "=";
      let kind =
        if kw = "map" then (match next st with TName k -> k | t -> err no "map %s = txt \"FILE\", not %s" n (show t))
        else begin
          match next st with
          | TName "iso" -> "iso"                 (* world W = iso "rooms.txt" … (SPEC C14) *)
          | TName "rooms" -> (match peek st with Some (TName k) -> advance st; k | _ -> "txt")
          | t -> err no "world %s = rooms \"FILE\" or iso \"FILE\", not %s" n (show t)
        end in
      let path = match next st with TStr p -> p | t -> err no "a file name in quotes, not %s" (show t) in
      let rec options acc =
        match peek st with
        | None -> List.rev acc
        | Some (TName ("once" | "flip" | "dark" as k)) -> advance st; options ((k, None) :: acc)   (* (flags: iso's pictures stored once; a two-part figure's mirrors flipped as composed) *)
        | Some (TName w) -> advance st; let e = expr st in options ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected here" (show t) in
      let wopts = options [] in
      (* the legend: 'c': what it is *)
      skip_blank src;
      let legend = ref [] and named = ref [] in
      (match cur src with
       | Some l2 when l2.indent > l.indent ->
         let bi = l2.indent in
         let rec go () =
           skip_blank src;
           match cur src with
           | Some m when m.indent = bi ->
             src.i <- src.i + 1;
             (match tokenize m.no m.text with
              | TInt c :: TOp ":" :: rest -> legend := (c, rest, m.no) :: !legend
              | TName "on" :: TName "room" :: TOp ":" :: rest -> named := ("on room", rest, m.no) :: !named
              | TName n :: TOp ":" :: rest -> named := (n, rest, m.no) :: !named
              | _ -> err m.no "a legend line: 'c': tile [flags] [action], or (tiled) NAME: [flags] [action]");
             go ()
           | _ -> () in
         go ()
       | _ -> if kind = "txt" then err no "a %s needs its legend" kw);
      let w = { wname = n; wfile = path; wkind = kind; wopts; legend = List.rev !legend; named = List.rev !named } in
      mk (if kw = "map" then Map w else World w)
    | TName "song" :: TName n :: TOp "=" :: TName "pt3" :: TStr f :: rest ->
      (* song NAME = pt3 "f.pt3" [once]: a Vortex Tracker II module *)
      let rec opts = function
        | [] -> []
        | TName "bank" :: TName "auto" :: r -> ("bank", Some { e = Name "auto"; at = no }) :: opts r
        | TName w :: r -> (w, None) :: opts r
        | t :: _ -> err no "%s is not expected here" (show t) in
      mk (Song (n, [ ('p', f) ], opts rest))
    | TName "wave" :: TName n :: TOp "=" :: rest ->
      (* wave NAME = [32 samples, -128..127] | saw | square | … [decay n]:
         an SCC waveform (runtime/scc.asm), `@k` in an SCC song's MML *)
      let st = { toks = rest; no } in
      let shape = expr st in
      let rec opts acc =
        match peek st with
        | None -> List.rev acc
        | Some (TName w) -> advance st; let e = expr st in opts ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected in a wave" (show t) in
      mk (Wave (n, shape, opts []))
    | TName "song" :: TName n :: TOp "=" :: TName ("mml" | "scc" as kind) :: rest ->
      (* song NAME = mml a: "…" b: "…" c: "…" [once] [volume n]; scc: the
         SCC's five channels, a to e *)
      let st = { toks = rest; no } in
      let scc = kind = "scc" in
      let rec parts acc opts =
        match peek st with
        | None -> List.rev acc, (if scc then [ ("scc", None) ] else []) @ List.rev opts
        | Some (TName (("a" | "b" | "c" | "d" | "e") as c)) when scc || c < "d" ->
          advance st; expect st ":";
          (match next st with
           | TStr t -> parts ((c.[0], t) :: acc) opts
           | t -> err no "%s: the channel's MML in quotes, not %s" c (show t))
        | Some (TName "once") -> advance st; parts acc (("once", None) :: opts)
        | Some (TName "packed") -> advance st; parts acc (("packed", None) :: opts)   (* (the 128K's: ZX0) *)
        | Some (TName w) -> advance st; let e = expr st in parts acc ((w, Some e) :: opts)
        | Some t -> err no "%s is not expected in a song" (show t) in
      (* or: song NAME = mml "f.mml" [once] [volume n] [packed] (msxdsl's Song.from_file) *)
      let file = match peek st with Some (TStr f) -> advance st; [ ('f', f) ] | _ -> [] in
      let p, opts = parts file [] in
      if file <> [] && List.length p > 1 then err no "song %s = mml \"%s\": the channels are in the file" n (snd (List.hd file));
      mk (Song (n, p, opts))
    | TName "sfx" :: TName n :: TOp "=" :: TName "beep" :: rest ->
      (* the beeper's: beep [hz, …] [noise] [frames n] [ms m] *)
      let st = { toks = rest; no } in
      let rec opts acc =
        match peek st with
        | None -> List.rev acc
        | Some (TName "noise") -> advance st; opts (("noise", None) :: acc)
        | Some (TName w) -> advance st; let e = expr st in opts ((w, Some e) :: acc)
        | Some (TOp "[") -> let e = expr st in opts (("hz", Some e) :: acc)
        | Some t -> err no "%s is not expected in a beep" (show t) in
      mk (Sfx (n, ("beep", None) :: opts []))
    | TName "sfx" :: TName n :: TOp "=" :: TName "afb" :: TStr path :: rest ->
      (* an ayFX bank: n.NAME of each effect, by its name in the bank or
         by names "a b c" *)
      (* (bank auto at the end: the audio bank) *)
      let bank, rest = match List.rev rest with
        | TName "auto" :: TName "bank" :: r -> [ "bank", Some { e = Name "auto"; at = no } ], List.rev r
        | _ -> [], rest in
      let names = bank @ match rest with
        | [] -> []
        | [ TName "names"; TStr s ] -> [ "names", Some { e = Str s; at = no } ]
        | _ -> err no "sfx %s = afb \"f.afb\" [names \"a b c\"] [bank auto]" n in
      mk (Sfx (n, ("afb", Some { e = Str path; at = no }) :: names))
    | TName "sfx" :: TName n :: TOp "=" :: TName src :: TName "from" :: rest ->
      (* sfx NAME = S from K: S's own steps from its K-th to its end, in
         S's bytes (none of its own) *)
      let st = { toks = rest; no } in
      let k = expr st in
      (match peek st with None -> () | Some t -> err no "%s is not expected: sfx %s = %s from K" (show t) n src);
      mk (Sfx (n, [ "from", Some { e = Name src; at = no }; "step", Some k ]))
    | TName "sfx" :: TName n :: TOp "=" :: TName kind :: _ when kind <> "tone" ->
      (* another machine's kind: kept for the check to refuse if chosen *)
      mk (Sfx (n, [ "kind " ^ kind, None ]))
    | TName "sfx" :: TName n :: TOp "=" :: TName "tone" :: rest ->
      let st = { toks = rest; no } in
      let rec opts acc =
        match peek st with
        | None -> List.rev acc
        (* noise [ … ]: a noise period a step, with the tone's (mixed) *)
        | Some (TName "noise") -> advance st;
          (match peek st with
           | Some (TOp "[") -> let e = expr st in opts (("noise", Some e) :: acc)
           | _ -> opts (("noise", None) :: acc))
        | Some (TName w) -> advance st; let e = expr st in opts ((w, Some e) :: acc)
        | Some t -> err no "%s is not expected in an sfx" (show t) in
      mk (Sfx (n, opts []))
    | TName "when" :: _ ->
      (* when T, T: declarations (indented, or one on the line) [else: …] *)
      let h, rest = header src l toks in
      let st = { toks = List.tl h; no } in
      let rec targets acc =
        let t = name st in
        if is_op st "," then (advance st; targets (t :: acc)) else List.rev (t :: acc) in
      let ts = targets [] in
      finish st;
      let block (ln : line) rest =
        match rest with
        | TName ("proc" | "inline" | "actor" | "scene" | "const") :: _ ->
          (* when T: proc …: on one line, its body indented under it (a
             proc for each machine, its text as it was: Knossos's, the
             128K's and the MSX's, mynos-4zav.77): the line read again as
             that declaration *)
          let k = String.index ln.text ':' in
          let text = String.trim (String.sub ln.text (k + 1) (String.length ln.text - k - 1)) in
          src.i <- src.i - 1;
          src.lines.(src.i) <- { ln with text };
          (match decl ~at:ln.indent src with Some d -> [ d ] | None -> [])
        | _ :: _ -> [ { d = Block ("inline", rest, []); dline = no } ]
        | [] -> begin
          skip_blank src;
          match cur src with
          | Some l2 when l2.indent > l.indent ->
            let bi = l2.indent in
            let rec go acc =
              skip_blank src;
              match cur src with
              | Some m when m.indent = bi -> (match decl ~at:bi src with Some d -> go (d :: acc) | None -> List.rev acc)
              | _ -> List.rev acc in
            go []
          | _ -> err no "when …: its declarations below it, indented"
        end in
      let yes = block l rest in
      skip_blank src;
      let no_ = match cur src with
        | Some m when m.indent = l.indent ->
          (match tokenize m.no m.text with
           | TName "else" :: _ as et ->
             src.i <- src.i + 1;
             let eh, erest = header src m et in
             (* else when X: (a chain) is not built: it was read as else *)
             if List.length eh > 1 then err m.no "else …: when chains are not built (else: only)";
             block m erest
           | _ -> [])
        | _ -> [] in
      mk (When (ts, yes, no_))
    | TName "music" :: rest -> mk (Block ("music", rest, []))
    | TName "sprites" :: rest -> mk (Block ("sprites", rest, []))
    | TName "arena" :: rest -> mk (Block ("arena", rest, []))
    | TName "type" :: rest -> mk (Block ("type", rest, []))
    | TName "rate" :: rest -> mk (Block ("rate", rest, []))
    | TName "tick" :: rest -> mk (Block ("tick", rest, []))
    | TName "flow" :: rest -> mk (Block ("flow", rest, []))
    | TName "skip" :: TName "key" :: _ -> err no "skip key K: not yet (the keyboard's keys are not read yet)"
    | TName "effect" :: rest -> mk (Block ("effect", rest, []))
    | TName (("rules" | "hud" | "controls" | "waves") as k) :: _ ->
      let h, rest = header src l toks in
      if rest <> [] then err no "%s's lines go below it" k;
      mk (Block (k, List.tl h, block_lines src l))
    | TName "main" :: _ ->
      let h, b = body () in
      if List.length h <> 1 then err no "main: takes nothing before its ':'";
      mk (Main b)
    | TName "on" :: _ ->
      let h, b = body () in
      let st = { toks = List.tl h; no } in
      let ev = name st in
      let rec words acc = if at_end st then List.rev acc else words (name st :: acc) in
      (* (on vblank first: SPEC A9's, not built: every word after the
         event an error, not ignored) *)
      (match words [] with
       | [] -> ()
       | w :: _ -> err no "on %s %s: not yet" ev w);
      mk (On (ev, [], b))
    | t :: _ -> err no "%s does not start a declaration" (show t)
    | [] -> err no "an empty declaration"

let parse ~file:f text =
  file := f;
  let rec index k = function
    | g :: _ when g = f -> k
    | _ :: r -> index (k + 1) r
    | [] -> files := !files @ [ f ]; k in
  base := index 0 !files * line_span;
  let src = { lines = lines_of text; i = 0 } in
  src_ref := src;
  let rec go acc = match decl src with Some d -> go (d :: acc) | None -> List.rev acc in
  go []
