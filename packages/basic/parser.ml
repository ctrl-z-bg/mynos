(* MyNOS BASIC: lines of text as statements (ast.ml). Operators, from the
   tightest: ^ (from the right, tighter than a minus before it), a
   minus, * / \ MOD, + -, the comparisons, NOT, AND, OR. *)

open Ast

exception Error of string

let error s = raise (Error s)

(* the builtin functions: their names, and whether they may come without
   brackets *)
let builtins = [
  "ABS"; "SGN"; "INT"; "FIX"; "ROUND"; "SQR"; "SIN"; "COS"; "TAN"; "ATN"; "LOG"; "EXP"; "PI";
  "RND"; "APPROX"; "EXACT"; "CLOSE"; "BITAND"; "BITOR"; "BITXOR";
  "LEN"; "MID$"; "LEFT$"; "RIGHT$"; "INSTR"; "UPPER$"; "LOWER$"; "STR$"; "VAL"; "FRAC$";
  "CHR$"; "ASC"; "STRING$"; "HAS"; "KEYS"; "JSON"; "JSON$";
  "POINT"; "INKEY$"; "TIMER";
  "ASK$"; "HTTP$"; "CALL"; "ERR$"; "ERL";
  "RECEIVE"; "PARENT"; "TASK"; "LINK"; "XSIZE"; "YSIZE"; "HIT"; "STICK"; "STRIG";
]
let no_brackets = [ "PI"; "RND"; "INKEY$"; "TIMER"; "ERR$"; "ERL"; "RECEIVE"; "PARENT"; "TASK"; "LINK";
                    "XSIZE"; "YSIZE" ]

let is_builtin s = List.mem s builtins

(* only at Ready. *)
let ready_commands = [ "RUN"; "CONT"; "LIST"; "NEW"; "CLEAR"; "EDIT"; "RENUM"; "SAVE"; "LOAD"; "DIR"; "SYSTEM";
                       "REPLAY"; "LISTING"; "EXPLAIN"; "BREAK"; "SHARE"; "HELP" ]

(* the machine's statements: their arguments, expressions between commas *)
let commands = [ "CLS"; "LOCATE"; "COLOR"; "BORDER"; "PSET"; "PRESET"; "LINE"; "RECT"; "CIRCLE";
                 "PAINT"; "SOUND"; "PLAY"; "BEEP"; "WAIT"; "SCREEN"; "PALETTE"; "SPRITE";
                 (* the interpreter's own *)
                 "RAISE"; "LIMIT"; "CALL"; "SERVICES"; "DESCRIBE"; "SEND" ]

let lower = String.lowercase_ascii

type state = {
  toks : Lexer.token array;
  mutable pos : int;
  subs : string -> bool;                 (* the SUBs' names, in small letters *)
}

let peek st = if st.pos < Array.length st.toks then Some st.toks.(st.pos) else None
let peek2 st = if st.pos + 1 < Array.length st.toks then Some st.toks.(st.pos + 1) else None
let advance st = st.pos <- st.pos + 1
let at_end st = st.pos >= Array.length st.toks

let describe = function
  | None -> "the end of the line"
  | Some (Lexer.Number s) -> s
  | Some (Lexer.Text s) -> Value.quote s
  | Some (Lexer.Name s) -> s
  | Some (Lexer.Keyword s) -> s
  | Some (Lexer.Sym s) -> s
  | Some (Lexer.Data _) -> "DATA"
  | Some (Lexer.Comment _) -> "a comment"

let unexpected st = error ("Syntax error: unexpected " ^ describe (peek st))

let is_sym st s = match peek st with Some (Lexer.Sym x) when x = s -> true | _ -> false
let is_kw st k = match peek st with Some (Lexer.Keyword x) when x = k -> true | _ -> false

let expect_sym st s = if is_sym st s then advance st else error (Printf.sprintf "Syntax error: %s expected, not %s" s (describe (peek st)))
let expect_kw st k = if is_kw st k then advance st else error (Printf.sprintf "Syntax error: %s expected, not %s" k (describe (peek st)))

let accept_sym st s = if is_sym st s then (advance st; true) else false
let accept_kw st k = if is_kw st k then (advance st; true) else false

(* the end of a statement: ':', ELSE, a comment, the end of the line *)
let statement_end st =
  match peek st with
  | None | Some (Lexer.Sym ":") | Some (Lexer.Keyword "ELSE") | Some (Lexer.Comment _) -> true
  | _ -> false

let name st =
  match peek st with
  | Some (Lexer.Name n) -> advance st; lower n
  | _ -> error ("Syntax error: a name expected, not " ^ describe (peek st))

(* a procedure's name as written: its messages use it *)
let raw_name st =
  match peek st with
  | Some (Lexer.Name n) -> advance st; n
  | _ -> error ("Syntax error: a name expected, not " ^ describe (peek st))

let number_lit s =
  match Number.of_string s with
  | Some n -> Value.Num n
  | None -> error ("Syntax error: " ^ s ^ " is not a number")
  | exception Number.Error m -> error m

(* {1 Expressions} *)

let rec expr st = or_expr st

and or_expr st =
  let l = and_expr st in
  if accept_kw st "OR" then binop_chain st "OR" l and_expr else l

and binop_chain st op l next =
  let r = next st in
  let e = Binop (op, l, r) in
  if accept_kw st op then binop_chain st op e next else e

and and_expr st =
  let l = not_expr st in
  if accept_kw st "AND" then binop_chain st "AND" l not_expr else l

and not_expr st =
  if accept_kw st "NOT" then Not (not_expr st) else compare_expr st

and compare_expr st =
  let l = add_expr st in
  match peek st with
  | Some (Lexer.Sym ("=" | "<>" | "<" | ">" | "<=" | ">=" as op)) ->
    advance st;
    Binop (op, l, add_expr st)
  | _ -> l

and add_expr st =
  let rec go l =
    match peek st with
    | Some (Lexer.Sym ("+" | "-" as op)) -> advance st; go (Binop (op, l, mul_expr st))
    | _ -> l in
  go (mul_expr st)

and mul_expr st =
  let rec go l =
    match peek st with
    | Some (Lexer.Sym ("*" | "/" | "\\" as op)) -> advance st; go (Binop (op, l, unary st))
    | Some (Lexer.Keyword "MOD") -> advance st; go (Binop ("MOD", l, unary st))
    | _ -> l in
  go (unary st)

and unary st =
  if accept_sym st "-" then Neg (unary st)
  else if accept_sym st "+" then unary st
  else power st

and power st =
  let b = postfix st in
  if accept_sym st "^" then Binop ("^", b, unary st) else b

and postfix st =
  let rec go e =
    if is_sym st "[" then begin
      advance st;
      let i = expr st in
      expect_sym st "]";
      go (Index (e, i))
    end else if is_sym st "." then begin
      advance st;
      match peek st with
      | Some (Lexer.Name k) -> advance st; go (Field (e, k))
      | Some (Lexer.Keyword k) -> advance st; go (Field (e, lower k))
      | _ -> error "Syntax error: a key expected after ."
    end else e in
  go (primary st)

and args st =
  (* after "(" *)
  if accept_sym st ")" then []
  else begin
    let rec go acc =
      let e = expr st in
      if accept_sym st "," then go (e :: acc)
      else (expect_sym st ")"; List.rev (e :: acc)) in
    go []
  end

and primary st =
  match peek st with
  | Some (Lexer.Number s) -> advance st; Lit (number_lit s)
  | Some (Lexer.Text s) -> advance st; Lit (Value.Str s)
  | Some (Lexer.Keyword "TRUE") -> advance st; Lit (Value.Bool true)
  | Some (Lexer.Keyword "FALSE") -> advance st; Lit (Value.Bool false)
  | Some (Lexer.Keyword "NULL") -> advance st; Lit Value.Null
  | Some (Lexer.Keyword "CALL") ->
    advance st;
    expect_sym st "(";
    Builtin ("CALL", args st)
  | Some (Lexer.Keyword "SPAWN") -> advance st; spawn st
  | Some (Lexer.Keyword "PLAY") when (match peek2 st with Some (Lexer.Sym "(") -> true | _ -> false) ->
    advance st; advance st;
    Builtin ("PLAY", args st)
  | Some (Lexer.Sym "(") ->
    advance st;
    let e = expr st in
    expect_sym st ")";
    e
  | Some (Lexer.Sym "[") ->
    advance st;
    if accept_sym st "]" then List_lit []
    else begin
      let rec go acc =
        let e = expr st in
        if accept_sym st "," then go (e :: acc) else (expect_sym st "]"; List.rev (e :: acc)) in
      List_lit (go [])
    end
  | Some (Lexer.Sym "{") ->
    advance st;
    if accept_sym st "}" then Dict_lit []
    else begin
      let rec go acc =
        let k = expr st in
        expect_sym st ":";
        let v = expr st in
        if accept_sym st "," then go ((k, v) :: acc) else (expect_sym st "}"; List.rev ((k, v) :: acc)) in
      Dict_lit (go [])
    end
  | Some (Lexer.Name n) ->
    advance st;
    let u = String.uppercase_ascii n in
    if is_sym st "(" then begin
      advance st;
      let a = args st in
      if is_builtin u then Builtin (u, a) else Paren (lower n, a)
    end
    else if List.mem u no_brackets then Builtin (u, [])
    else Var (lower n)
  | _ -> unexpected st

(* SPAWN NAME(arguments), after SPAWN: the procedure's name first *)
and spawn st =
  match peek st with
  | Some (Lexer.Name n) ->
    advance st;
    let a = if accept_sym st "(" then args st else [] in
    Builtin ("SPAWN", Lit (Value.Str (lower n)) :: a)
  | _ -> error ("Syntax error: SPAWN needs a SUB or FUNCTION, not " ^ describe (peek st))

(* {1 Statements} *)

(* a place to assign: a name, its elements, its keys *)
let target st =
  let e = postfix st in
  match e with
  | Var _ | Index _ | Paren _ | Field _ -> e
  | _ -> error "Syntax error: a variable expected"

let jump st =
  match peek st with
  | Some (Lexer.Number s) ->
    advance st;
    (match int_of_string_opt s with
     | Some n -> Line_number n
     | None -> error ("Syntax error: " ^ s ^ " is not a line number"))
  | Some (Lexer.Name n) -> advance st; Label (lower n)
  | _ -> error ("Syntax error: a line number or a label expected, not " ^ describe (peek st))

let comma_exprs st =
  if statement_end st then []
  else begin
    let rec go acc =
      let e = expr st in
      if accept_sym st "," then go (e :: acc) else List.rev (e :: acc) in
    go []
  end

let params st =
  if accept_sym st "(" then begin
    if accept_sym st ")" then []
    else begin
      let rec go acc =
        let n = name st in
        if accept_sym st "," then go (n :: acc) else (expect_sym st ")"; List.rev (n :: acc)) in
      go []
    end
  end else []

let data_items raw =
  (* items between commas, outside quotes *)
  let items = ref [] and b = Buffer.create 16 and q = ref false and quoted = ref false in
  let flush () =
    let s = Buffer.contents b in
    items := (if !quoted then Quoted s else Bare (String.trim s)) :: !items;
    Buffer.clear b;
    quoted := false in
  let n = String.length raw in
  let i = ref 0 in
  while !i < n do
    let c = raw.[!i] in
    if !q then begin
      if c = '"' then begin
        if !i + 1 < n && raw.[!i + 1] = '"' then (Buffer.add_char b '"'; incr i) else q := false
      end else Buffer.add_char b c
    end else if c = '"' then begin
      if String.trim (Buffer.contents b) = "" then Buffer.clear b;
      q := true; quoted := true
    end else if c = ',' then flush ()
    else if not !quoted then Buffer.add_char b c;
    incr i
  done;
  flush ();
  List.rev !items

let rec statement st =
  match peek st with
  | Some (Lexer.Keyword k) ->
    advance st;
    keyword_statement st k
  | Some (Lexer.Sym "?") -> advance st; Print (print_items st)
  | Some (Lexer.Name n) when st.subs (lower n) && (match peek2 st with Some (Lexer.Sym "=") | Some (Lexer.Sym "[") | Some (Lexer.Sym ".") -> false | _ -> true) ->
    advance st;
    Call_sub (lower n, comma_exprs st)
  | Some (Lexer.Name _) ->
    let t = target st in
    expect_sym st "=";
    Assign (t, expr st)
  | _ -> unexpected st

and print_items st =
  let rec go acc =
    if statement_end st then List.rev acc
    else if accept_sym st ";" then go (Semicolon :: acc)
    else if accept_sym st "," then go (Comma :: acc)
    else go (Item (expr st) :: acc) in
  go []

and statements_until_else st =
  (* the statements of a one-line IF's branch *)
  let rec go acc =
    let s =
      match peek st with
      | Some (Lexer.Number _) -> Goto (jump st)
      | _ -> statement st in
    let acc = s :: acc in
    if accept_sym st ":" then (if statement_end st then List.rev acc else go acc)
    else List.rev acc in
  go []

and keyword_statement st k =
  match k with
  | "PRINT" -> Print (print_items st)
  | "LET" -> let t = target st in expect_sym st "="; Assign (t, expr st)
  | "INPUT" ->
    let prompt =
      match peek st with
      | Some (Lexer.Text s) ->
        advance st;
        if not (accept_sym st ";") then expect_sym st ",";
        Some s
      | _ -> None in
    let rec go acc =
      let t = target st in
      if accept_sym st "," then go (t :: acc) else List.rev (t :: acc) in
    Input (prompt, go [])
  | "IF" ->
    let c = expr st in
    if accept_kw st "GOTO" then
      let j = jump st in
      let els = if accept_kw st "ELSE" then Some (statements_until_else st) else None in
      If_line (c, [ Goto j ], els)
    else begin
      expect_kw st "THEN";
      match peek st with
      | None | Some (Lexer.Comment _) -> If_block c
      | _ ->
        let th = statements_until_else st in
        let els = if accept_kw st "ELSE" then Some (statements_until_else st) else None in
        If_line (c, th, els)
    end
  | "ELSEIF" -> let c = expr st in expect_kw st "THEN"; Elseif c
  | "ELSE" -> Else
  | "ENDIF" -> End_if
  | "TRY" -> Try
  | "CATCH" -> Catch
  | "TRACE" ->
    if accept_kw st "ON" then Command ("TRACE", [ Lit (Value.Bool true) ])
    else (match peek st with
        | Some (Lexer.Name n) when String.uppercase_ascii n = "OFF" ->
          advance st; Command ("TRACE", [ Lit (Value.Bool false) ])
        | _ -> error "Syntax error: TRACE ON or TRACE OFF")
  | "END" ->
    (match peek st with
     | Some (Lexer.Keyword "IF") -> advance st; End_if
     | Some (Lexer.Keyword "SUB") -> advance st; End_sub
     | Some (Lexer.Keyword "FUNCTION") -> advance st; End_function
     | Some (Lexer.Keyword "WHILE") -> advance st; End_while
     | Some (Lexer.Keyword "TRY") -> advance st; End_try
     | _ -> End)
  | "WEND" -> End_while
  | "FOR" ->
    if accept_kw st "EACH" then begin
      let v = name st in
      expect_kw st "IN";
      For_each (v, expr st)
    end else begin
      let v = name st in
      expect_sym st "=";
      let a = expr st in
      expect_kw st "TO";
      let b = expr st in
      let s = if accept_kw st "STEP" then Some (expr st) else None in
      For (v, a, b, s)
    end
  | "NEXT" ->
    (match peek st with
     | Some (Lexer.Name n) -> advance st; Next (Some (lower n))
     | _ -> Next None)
  | "WHILE" -> While (expr st)
  | "EXIT" ->
    (match peek st with
     | Some (Lexer.Keyword ("FOR" | "WHILE" | "SUB" | "FUNCTION" as w)) -> advance st; Exit w
     | _ -> error "Syntax error: EXIT FOR, EXIT WHILE, EXIT SUB or EXIT FUNCTION")
  | "GOTO" -> Goto (jump st)
  | "GOSUB" -> Gosub (jump st)
  | "ON" ->
    let e = expr st in
    let gosub = if accept_kw st "GOSUB" then true else (expect_kw st "GOTO"; false) in
    let rec go acc = let j = jump st in if accept_sym st "," then go (j :: acc) else List.rev (j :: acc) in
    On (e, gosub, go [])
  | "RETURN" -> if statement_end st then Return None else Return (Some (expr st))
  | "SUB" -> let n = raw_name st in Sub (n, params st)
  | "FUNCTION" -> let n = raw_name st in Function (n, params st)
  | "GLOBAL" ->
    let rec go acc = let n = name st in if accept_sym st "," then go (n :: acc) else List.rev (n :: acc) in
    Global (go [])
  | "DIM" ->
    let rec go acc =
      let n = name st in
      expect_sym st "(";
      let a = args st in
      if a = [] then error "Syntax error: DIM needs a size";
      if accept_sym st "," then go ((n, a) :: acc) else List.rev ((n, a) :: acc) in
    Dim (go [])
  | "APPEND" -> let t = target st in expect_sym st ","; Append (t, expr st)
  | "REMOVE" -> let t = target st in expect_sym st ","; Remove (t, expr st)
  | "DATA" ->
    (match peek st with
     | Some (Lexer.Data raw) -> advance st; Data (data_items raw)
     | _ -> Data [])
  | "READ" ->
    let rec go acc = let t = target st in if accept_sym st "," then go (t :: acc) else List.rev (t :: acc) in
    Read (go [])
  | "RESTORE" -> if statement_end st then Restore None else Restore (Some (jump st))
  | "STOP" -> Stop
  | "DIGITS" -> Digits (expr st)
  | "RANDOMIZE" -> if statement_end st then Randomize None else Randomize (Some (expr st))
  | "GOTO_" -> unexpected st
  | "SPAWN" -> Command ("SPAWN", [ spawn st ])
  | "PUT" ->
    if not (accept_kw st "SPRITE") then error "Syntax error: PUT SPRITE";
    let n = expr st in
    expect_sym st ",";
    (match peek st with
     | Some (Lexer.Name w) when String.uppercase_ascii w = "OFF" -> advance st; Command ("SPRITE OFF", [ n ])
     | _ -> Command ("PUT SPRITE", n :: comma_exprs st))
  | "FRAME" ->
    (match peek st with
     | Some (Lexer.Name w) when String.uppercase_ascii w = "OFF" -> advance st; Command ("FRAME OFF", [])
     | _ -> Command ("FRAME", []))
  | k when List.mem k commands -> Command (k, comma_exprs st)
  | k when List.mem k ready_commands -> Ready_command (k, "")
  | k -> error ("Syntax error: " ^ k ^ " cannot start a statement")

(* {1 Lines} *)

(* [line ~subs text_line s]: one line of a program, or typed at Ready. *)
let line ~subs text_line s =
  let toks = try Lexer.tokens s with Lexer.Error (m, _) -> error ("Syntax error: " ^ m) in
  let toks_a = Array.of_list (List.map (fun t -> t.Lexer.tok) toks) in
  let st = { toks = toks_a; pos = 0; subs } in
  (* its number *)
  let number =
    match peek st with
    | Some (Lexer.Number n) when String.for_all Lexer.is_digit n ->
      advance st;
      (match int_of_string_opt n with
       | Some k -> Some k
       | None -> error "Syntax error: line number too large")
    | _ -> None in
  (* its label *)
  let label =
    match peek st, peek2 st with
    | Some (Lexer.Name n), Some (Lexer.Sym ":") when not (subs (lower n)) && not (String.ends_with ~suffix:"$" n) ->
      advance st; advance st; Some (lower n)
    | _ -> None in
  (* a command of Ready.: the rest of the line is its argument *)
  match peek st with
  | Some (Lexer.Keyword k) when List.mem k ready_commands ->
    let ls = List.filteri (fun i _ -> i >= st.pos) toks in
    let rest = match ls with
      | _ :: t :: _ -> String.sub s t.Lexer.start (String.length s - t.Lexer.start)
      | _ -> "" in
    { text_line; number; label; stmts = [ Ready_command (k, String.trim rest) ];
      spans = [ (0, String.length s) ] }
  | _ ->
    let where = Array.of_list toks in
    let rec go acc spans =
      if at_end st then (List.rev acc, List.rev spans)
      else match peek st with
        | Some (Lexer.Comment _) -> advance st; go acc spans
        | Some (Lexer.Sym ":") -> advance st; go acc spans
        | _ ->
          let first = st.pos in
          let s = statement st in
          let span = (where.(first).Lexer.start, where.(max first (st.pos - 1)).Lexer.stop) in
          (match peek st with
           | None | Some (Lexer.Sym ":") | Some (Lexer.Comment _) -> ()
           | _ -> unexpected st);
          go (s :: acc) (span :: spans) in
    let stmts, spans = go [] [] in
    { text_line; number; label; stmts; spans }

(* the SUBs a program defines, from its text: a label cannot have one's
   name *)
let sub_names (lines : string list) =
  let t = Hashtbl.create 16 in
  List.iter (fun s ->
      match Lexer.tokens s with
      | exception Lexer.Error _ -> ()
      | toks ->
        let rec go = function
          | { Lexer.tok = Lexer.Keyword "SUB"; _ } :: { Lexer.tok = Lexer.Name n; _ } :: _ ->
            Hashtbl.replace t (lower n) ()
          | { Lexer.tok = Lexer.Keyword "END"; _ } :: { Lexer.tok = Lexer.Keyword "SUB"; _ } :: rest -> go rest
          | { Lexer.tok = Lexer.Keyword "EXIT"; _ } :: _ :: rest -> go rest
          | _ :: rest -> go rest
          | [] -> () in
        go toks) lines;
  t
