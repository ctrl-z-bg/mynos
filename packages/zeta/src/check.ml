(* The build-time evaluator and the type checker (doc/SPEC.md §A1-§A6):
   the declarations evaluated (constants, tables), the procedures typed
   into the IR that Gen turns into Z80. The types and their rules are
   msxdsl's (SPEC v0.6 §2): literals take the type the context asks for,
   arithmetic takes the left operand's type and wraps, comparisons use a
   type that holds both sides. *)

open Syntax

let err = Syntax.err

(* ---------------------------------------------------------------- build-time values *)

type value =
  | VInt of int
  | VFloat of float
  | VStr of string
  | VBool of bool
  | VList of value list

let rec show_value = function
  | VInt n -> string_of_int n | VFloat f -> string_of_float f | VStr s -> Printf.sprintf "%S" s
  | VBool b -> string_of_bool b | VList l -> "[" ^ String.concat ", " (List.map show_value l) ^ "]"

(* ---------------------------------------------------------------- types *)

type ty =
  | U8 | I8 | U16 | I16 | Bool | Fix | UFix | Str | Void
  | Arr of ty * int                     (* in RAM *)
  | Rom of ty * int                     (* a ROM table *)

let rec show_ty = function
  | U8 -> "u8" | I8 -> "i8" | U16 -> "u16" | I16 -> "i16" | Bool -> "bool" | Fix -> "fix"
  | UFix -> "ufix" | Str -> "str" | Void -> "nothing"
  | Arr (t, n) -> Printf.sprintf "%s[%d]" (show_ty t) n
  | Rom (t, n) -> Printf.sprintf "rom %s[%d]" (show_ty t) n

let size = function
  | U8 | I8 | Bool -> 1 | U16 | I16 | Fix | UFix | Str -> 2 | Void -> 0
  | Arr (t, n) | Rom (t, n) -> n * (match t with U8 | I8 | Bool -> 1 | _ -> 2)
let elem_size t = match t with U8 | I8 | Bool -> 1 | _ -> 2
let wide t = size t = 2
let signed = function I8 | I16 | Fix -> true | _ -> false
let is_fix = function Fix | UFix -> true | _ -> false
let is_int = function U8 | I8 | U16 | I16 | Bool -> true | _ -> false
let range = function
  | U8 | Bool -> 0, 255 | I8 -> -128, 127 | U16 | Str -> 0, 65535 | I16 -> -32768, 32767
  | Fix -> -32768, 32767 | UFix -> 0, 65535 | _ -> 0, 0

(* ---------------------------------------------------------------- the IR *)

type sym = {
  sname : string;
  label : string;                       (* its address's name in the assembly *)
  sty : ty;
  owner : string;                       (* "" a global; else the procedure's *)
  mutable init : value option;          (* a global's first value *)
  mutable rom : value list;             (* a ROM table's values *)
}

type ex = { k : kind; t : ty }
and kind =
  | K of int                            (* a constant: raw (fix scaled by 256) *)
  | KStr of string                      (* a ROM string's label *)
  | V of sym
  | Ix of sym * ex                      (* an element of an array or a ROM table *)
  | B of string * ex * ex               (* + - * / % & | ^ << >> in t *)
  | U of string * ex                    (* "-" "~" *)
  | Cmp of string * ex * ex             (* bool: the operands share a type *)
  | Log of string * ex * ex             (* "and" "or" *)
  | Not of ex
  | Cast of ex                          (* to t, from e.t *)
  | Callp of proc * ex list
  | Ifx of ex * ex * ex
  | Ticks                               (* the frames since the start *)
  | Rand of ex option

and st =
  | SSet of sym * ex
  | SSetIx of sym * ex * ex             (* array, index, value *)
  | SIf of ex * st list * st list
  | SWhile of ex * st list
  | SLoop of st list
  | SFor of sym * ex * ex * int * bool * st list    (* var, from, bound, step, inclusive, body *)
  | SBreak
  | SContinue
  | SReturn of ex option
  | SExpr of ex
  | SAsm of (string * ex) list * string option * string * proc
  | SCmd of cmd

and cmd =
  | Screen of string                    (* "tiles" "text" *)
  | Text of ex * ex * ex                (* x, y, a string *)
  | Number of ex * ex * ex * int        (* x, y, the value, digits (0: as many as needed) *)
  | Border of ex
  | Color of ex * ex * ex option        (* ink, paper, border *)
  | Cls
  | Logs of (string, ex) Either.t list  (* pieces: a ROM string's label, values *)
  | WaitFrame

and proc = {
  pname : string;
  plabel : string;
  mutable params : sym list;
  mutable ret : ty;
  mutable locals : sym list;
  mutable body : st list;
  inline : bool;
  budget : int option;
  decl : Syntax.proc option;            (* None: main and the handlers *)
  pline : int;
  mutable calls : string list;          (* the procedures it calls *)
}

type game = {
  title : string;
  targets : string list;
  rom_size : int;                       (* 16 or 32 KB *)
  globals : sym list;
  tables : sym list;
  strings : (string * string) list;     (* label, text *)
  procs : proc list;                    (* main first, then the handlers *)
  vblank : proc option;
  uses_ticks : bool;
}

(* ---------------------------------------------------------------- the environment *)

type gdef =
  | GConst of Syntax.expr * value option ref * bool ref   (* the expression, its value, being evaluated *)
  | GVar of sym
  | GRom of sym
  | GProc of proc
  | GFn of Syntax.param list * Syntax.stmt list

let globals : (string, gdef * int) Hashtbl.t = Hashtbl.create 64
let strings : (string * string) list ref = ref []
let uses_ticks = ref false

let string_label s =
  match List.find_opt (fun (_, t) -> t = s) !strings with
  | Some (l, _) -> l
  | None ->
    let l = Printf.sprintf "str_%d" (List.length !strings) in
    strings := (l, s) :: !strings; l

(* ---------------------------------------------------------------- build-time evaluation *)

exception Return_value of value

let builtin_consts = [ "PI", VFloat (4.0 *. atan 1.0) ]

let colours = [
  "transparent", 0; "black", 1; "medium_green", 2; "light_green", 3; "dark_blue", 4;
  "light_blue", 5; "dark_red", 6; "cyan", 7; "medium_red", 8; "light_red", 9;
  "dark_yellow", 10; "light_yellow", 11; "dark_green", 12; "magenta", 13; "gray", 14; "white", 15;
  "blue", 4; "red", 8; "green", 2; "yellow", 11; "grey", 14;
]

let num line = function
  | VInt n -> float_of_int n | VFloat f -> f | VBool b -> if b then 1. else 0.
  | v -> err line "%s is not a number" (show_value v)

let int_of line = function
  | VInt n -> n | VBool b -> if b then 1 else 0
  | VFloat f -> err line "%g is not a whole number" f
  | v -> err line "%s is not a whole number" (show_value v)

let truth = function VBool b -> b | VInt n -> n <> 0 | VFloat f -> f <> 0. | VStr s -> s <> "" | VList l -> l <> []

(* floor division and its remainder, as Python's *)
let fdiv a b = let q = a / b in if (a mod b <> 0) && ((a < 0) <> (b < 0)) then q - 1 else q
let fmod a b = a - b * fdiv a b

let rec const_value name line =
  match Hashtbl.find_opt globals name with
  | Some (GConst (e, v, busy), _) ->
    (match !v with
     | Some x -> x
     | None ->
       if !busy then err line "%s is defined in terms of itself" name;
       busy := true;
       let x = eval [] e in
       busy := false; v := Some x; x)
  | _ ->
    match List.assoc_opt name builtin_consts with
    | Some v -> v
    | None ->
      match List.assoc_opt name colours with
      | Some c -> VInt c
      | None -> err line "%s is not a constant" name

and eval (locals : (string * value ref) list) (e : Syntax.expr) : value =
  let line = e.at in
  let ev = eval locals in
  match e.e with
  | Int n -> VInt n
  | Fix f -> VFloat f
  | Str s -> VStr s
  | Bool b -> VBool b
  | Name n -> (match List.assoc_opt n locals with Some r -> !r | None -> const_value n line)
  | List l -> VList (List.map ev l)
  | Comp (body, v, it) ->
    VList (List.map (fun x -> eval ((v, ref x) :: locals) body) (iterate locals it))
  | Unop ("-", a) -> (match ev a with VInt n -> VInt (-n) | VFloat f -> VFloat (-. f) | v -> err line "- of %s" (show_value v))
  | Unop ("~", a) -> VInt (lnot (int_of line (ev a)))
  | Unop ("not", a) -> VBool (not (truth (ev a)))
  | Unop (o, _) -> err line "%s is not an operator" o
  | Binop ("and", a, b) -> if truth (ev a) then ev b else VBool false
  | Binop ("or", a, b) -> let x = ev a in if truth x then x else ev b
  | Binop (op, a, b) -> binop line op (ev a) (ev b)
  | Compare (a, rest) ->
    let rec go x = function
      | [] -> VBool true
      | (op, b) :: r ->
        let y = ev b in
        let c = match x, y with
          | (VInt _ | VFloat _ | VBool _), (VInt _ | VFloat _ | VBool _) -> compare (num line x) (num line y)
          | VStr p, VStr q -> compare p q
          | _ -> err line "%s and %s cannot be compared" (show_value x) (show_value y) in
        let ok = match op with
          | "<" -> c < 0 | "<=" -> c <= 0 | ">" -> c > 0 | ">=" -> c >= 0 | "==" -> c = 0 | _ -> c <> 0 in
        if ok then go y r else VBool false in
    go (ev a) rest
  | Cond (c, a, b) -> if truth (ev c) then ev a else ev b
  | Index (a, i) ->
    (match ev a, ev i with
     | VList l, VInt k -> (match List.nth_opt l (if k < 0 then List.length l + k else k) with
         | Some v -> v | None -> err line "index %d is out of the list's %d" k (List.length l))
     | VStr s, VInt k -> if k >= 0 && k < String.length s then VInt (Char.code s.[k]) else err line "index %d out of the string" k
     | _ -> err line "this cannot be indexed")
  | Call ({ e = Name f; _ }, args) -> call locals line f (List.map (function Pos x -> ev x | Named (_, x) -> ev x) args)
  | Range _ -> VList (iterate locals e)
  | Field _ | Call _ -> err line "this is not a value known at build time"

and iterate locals e =
  match e.e with
  | Range (a, b, incl) ->
    let a = int_of e.at (eval locals a) and b = int_of e.at (eval locals b) in
    let b = if incl then b + 1 else b in
    if b <= a then [] else List.init (b - a) (fun i -> VInt (a + i))
  | _ ->
    match eval locals e with
    | VList l -> l
    | VStr s -> List.init (String.length s) (fun i -> VInt (Char.code s.[i]))
    | v -> err e.at "%s cannot be iterated" (show_value v)

and binop line op x y =
  match x, y with
  | VInt a, VInt b ->
    (match op with
     | "+" -> VInt (a + b) | "-" -> VInt (a - b) | "*" -> VInt (a * b)
     | "//" -> if b = 0 then err line "division by zero" else VInt (fdiv a b)
     | "%" -> if b = 0 then err line "division by zero" else VInt (fmod a b)
     | "/" -> VFloat (float_of_int a /. float_of_int b)
     | "&" -> VInt (a land b) | "|" -> VInt (a lor b) | "^" -> VInt (a lxor b)
     | "<<" -> VInt (a lsl b) | ">>" -> VInt (a asr b)
     | _ -> err line "%s is not an operator" op)
  | (VInt _ | VFloat _), (VInt _ | VFloat _) ->
    let a = num line x and b = num line y in
    (match op with
     | "+" -> VFloat (a +. b) | "-" -> VFloat (a -. b) | "*" -> VFloat (a *. b)
     | "/" -> VFloat (a /. b) | "//" -> VFloat (Float.of_int (int_of_float (floor (a /. b))))
     | "%" -> VFloat (a -. b *. floor (a /. b))
     | _ -> err line "%s does not apply to fractions" op)
  | VStr a, VStr b when op = "+" -> VStr (a ^ b)
  | VList a, VList b when op = "+" -> VList (a @ b)
  | VList a, VInt n when op = "*" -> VList (List.concat (List.init (max 0 n) (fun _ -> a)))
  | VStr a, VInt n when op = "*" -> VStr (String.concat "" (List.init (max 0 n) (fun _ -> a)))
  | _ -> err line "%s %s %s: not at build time" (show_value x) op (show_value y)

and call locals line f args =
  let one () = match args with [ a ] -> a | _ -> err line "%s takes one value" f in
  match f, args with
  | "len", [ VList l ] -> VInt (List.length l)
  | "len", [ VStr s ] -> VInt (String.length s)
  | "abs", [ VInt n ] -> VInt (abs n)
  | "abs", [ VFloat x ] -> VFloat (Float.abs x)
  | "min", (_ :: _ :: _ as l) -> List.fold_left (fun a b -> if num line b < num line a then b else a) (List.hd l) l
  | "max", (_ :: _ :: _ as l) -> List.fold_left (fun a b -> if num line b > num line a then b else a) (List.hd l) l
  | "sum", [ VList l ] -> List.fold_left (binop line "+") (VInt 0) l
  | "round", [ x ] -> let f = num line x in VInt (int_of_float (if f >= 0. then floor (f +. 0.5) else ceil (f -. 0.5)))
  | "floor", [ x ] -> VInt (int_of_float (floor (num line x)))
  | "ceil", [ x ] -> VInt (int_of_float (ceil (num line x)))
  | "sin", _ -> VFloat (sin (num line (one ())))
  | "cos", _ -> VFloat (cos (num line (one ())))
  | "sqrt", _ -> VFloat (sqrt (num line (one ())))
  | "atan2", [ y; x ] -> VFloat (atan2 (num line y) (num line x))
  | "int", [ x ] -> VInt (int_of_float (num line x))
  | "float", [ x ] -> VFloat (num line x)
  | _ ->
    match Hashtbl.find_opt globals f with
    | Some (GFn (ps, body), _) ->
      if List.length ps <> List.length args then err line "%s takes %d values" f (List.length ps);
      let env = List.map2 (fun (p : Syntax.param) v -> p.pname, ref v) ps args in
      (try run_fn (env @ locals) body; err line "%s ends without return" f
       with Return_value v -> v)
    | _ -> err line "%s is not a function known at build time" f

and run_fn env body =
  let env = ref env in
  let rec exec = function
    | [] -> ()
    | st :: rest ->
      (match st.s with
       | Local (v, _, e) -> env := (v, ref (eval !env e)) :: !env
       | Assign ({ e = Name v; _ }, e) ->
         let x = eval !env e in
         (match List.assoc_opt v !env with Some r -> r := x | None -> env := (v, ref x) :: !env)
       | Aug (op, { e = Name v; _ }, e) ->
         (match List.assoc_opt v !env with
          | Some r -> r := binop st.line op !r (eval !env e)
          | None -> err st.line "%s has no value yet" v)
       | If (arms, els) ->
         let rec pick = function
           | (c, b) :: r -> if truth (eval !env c) then exec b else pick r
           | [] -> exec els in
         pick arms
       | While (c, b) -> while truth (eval !env c) do exec b done
       | For (v, it, b) ->
         List.iter (fun x -> env := (v, ref x) :: !env; exec b) (iterate !env it)
       | Return (Some e) -> raise (Return_value (eval !env e))
       | Return None -> raise (Return_value (VInt 0))
       | Pass -> ()
       | Expr e -> ignore (eval !env e)
       | _ -> err st.line "this statement is not allowed in a build-time fn");
      exec rest in
  exec body

(* ---------------------------------------------------------------- types from the syntax *)

let rec ty_of line = function
  | TyName "u8" -> U8 | TyName "i8" -> I8 | TyName "u16" -> U16 | TyName "i16" -> I16
  | TyName "bool" -> Bool | TyName "fix" -> Fix | TyName "ufix" -> UFix | TyName "str" -> Str
  | TyName n -> err line "%s is not a type" n
  | TyArr (t, Some n) -> Arr (ty_of line t, n)
  | TyArr (_, None) -> err line "a RAM array needs its length"
  | TyRom (TyArr (t, n)) -> Rom (ty_of line t, Option.value n ~default:(-1))
  | TyRom _ -> err line "rom T[] or rom T[N]"

(* a build-time value as raw bits of type [t] *)
let raw_of line t v =
  let fits n = let lo, hi = range t in n >= lo && n <= hi in
  match t, v with
  | (Fix | UFix), (VInt _ | VFloat _) ->
    let f = num line v in
    let r = int_of_float (Float.round (f *. 256.)) in
    if not (fits r) then err line "%g does not fit a %s" f (show_ty t);
    r
  | Bool, VBool b -> if b then 1 else 0
  | (U8 | I8 | U16 | I16 | Bool), (VInt _ | VBool _) ->
    let n = int_of line v in
    if not (fits n) then err line "%d does not fit a %s (%d to %d)" n (show_ty t) (fst (range t)) (snd (range t));
    n
  | _, VFloat f -> err line "%g is a fraction: a %s cannot hold it" f (show_ty t)
  | _ -> err line "%s is not a %s" (show_value v) (show_ty t)

(* the type a literal takes with nothing to say *)
let literal_ty line n =
  if n >= 0 && n <= 255 then U8 else if n >= -128 && n < 0 then I8
  else if n >= 0 && n <= 65535 then U16 else if n >= -32768 && n < 0 then I16
  else err line "%d does not fit 16 bits" n

(* ---------------------------------------------------------------- typing procedures *)

type scope = {
  proc : proc;
  mutable vars : (string * sym) list;
  loop_depth : int;
}

let mk k t = { k; t }

let rec const_of line want v =
  match v with
  | VStr s -> mk (KStr (string_label s)) Str
  | VFloat _ ->
    let t = match want with Some UFix -> UFix | _ -> Fix in
    mk (K (raw_of line t v)) t
  | VInt _ | VBool _ ->
    let t = match want, v with
      | Some (U8 | I8 | U16 | I16 | Fix | UFix | Bool as t), _ -> t
      | _, VBool _ -> Bool
      | _, VInt n -> literal_ty line n
      | _ -> U8 in
    mk (K (raw_of line t v)) t
  | VList _ -> err line "a list is a value of the build: give it a type (const T: rom u8[] = …)"

(* the type both sides of a comparison fit *)
let common line a b =
  match a, b with
  | x, y when x = y -> x
  | (U8 | Bool), (U8 | Bool) -> U8
  | (U8 | I8), (U8 | I8) -> I16
  | (U8 | Bool | U16), (U8 | Bool | U16) -> U16
  | (I8 | I16 | U8), (I8 | I16 | U8) -> I16
  | Fix, UFix | UFix, Fix -> Fix
  | _ -> err line "a %s and a %s cannot be compared: cast one side" (show_ty a) (show_ty b)

let convert line t e =
  if e.t = t then e
  else match e.k with
    | K n when not (is_fix t) && not (is_fix e.t) ->
      let lo, hi = range t in
      if n < lo || n > hi then err line "%d does not fit a %s" n (show_ty t);
      mk (K n) t
    | _ -> mk (Cast e) t

let rec is_const_expr (e : Syntax.expr) (sc : scope) =
  match e.e with
  | Int _ | Fix _ | Str _ | Bool _ -> true
  | Name n ->
    not (List.mem_assoc n sc.vars)
    && (match Hashtbl.find_opt globals n with
        | Some (GConst _, _) -> true
        | None -> List.mem_assoc n builtin_consts || List.mem_assoc n colours
        | _ -> false)
  | Unop (_, a) -> is_const_expr a sc
  | Binop (_, a, b) -> is_const_expr a sc && is_const_expr b sc
  | Compare (a, l) -> is_const_expr a sc && List.for_all (fun (_, b) -> is_const_expr b sc) l
  | Cond (c, a, b) -> is_const_expr c sc && is_const_expr a sc && is_const_expr b sc
  | Call ({ e = Name f; _ }, args) ->
    (match Hashtbl.find_opt globals f with
     | Some (GFn _, _) -> true
     | None -> List.mem f [ "round"; "floor"; "ceil"; "sin"; "cos"; "sqrt"; "atan2"; "len" ]
               && List.for_all (function Pos a | Named (_, a) -> is_const_expr a sc) args
     | _ -> false)
    && List.for_all (function Pos a | Named (_, a) -> is_const_expr a sc) args
  | _ -> false

let lookup sc line n =
  match List.assoc_opt n sc.vars with
  | Some s -> `Sym s
  | None ->
    match Hashtbl.find_opt globals n with
    | Some (GVar s, _) -> `Sym s
    | Some (GRom s, _) -> `Rom s
    | Some (GProc p, _) -> `Proc p
    | Some (GConst _, _) -> `Const
    | Some (GFn _, _) -> `Fn
    | None ->
      if n = "ticks" then `Ticks
      else if List.mem_assoc n builtin_consts || List.mem_assoc n colours then `Const
      else err line "%s is not defined" n

let rec elab sc want (e : Syntax.expr) : ex =
  let line = e.at in
  if is_const_expr e sc then const_of line want (eval [] e)
  else match e.e with
    | Name n ->
      (match lookup sc line n with
       | `Sym s -> (match s.sty with Arr _ -> err line "%s is an array: index it" n | _ -> mk (V s) s.sty)
       | `Rom _ -> err line "%s is a table: index it" n
       | `Proc _ -> err line "%s is a procedure: call it" n
       | `Ticks -> uses_ticks := true; mk Ticks U16
       | `Const | `Fn -> const_of line want (eval [] e))
    | Index (a, i) ->
      let s = match a.e with
        | Name n -> (match lookup sc line n with `Sym s | `Rom s -> s | _ -> err line "%s cannot be indexed" n)
        | _ -> err line "only a named array or table can be indexed" in
      let t = match s.sty with Arr (t, _) | Rom (t, _) -> t | _ -> err line "%s is not an array" s.sname in
      let idx = elab sc None i in
      if not (is_int idx.t) then err line "an index is a whole number, not a %s" (show_ty idx.t);
      mk (Ix (s, idx)) t
    | Unop ("-", a) ->
      let x = elab sc want a in
      if x.t = Bool || x.t = Str then err line "- of a %s" (show_ty x.t);
      mk (U ("-", x)) x.t
    | Unop ("~", a) -> let x = elab sc want a in mk (U ("~", x)) x.t
    | Unop ("not", a) -> mk (Not (cond sc a)) Bool
    | Unop (o, _) -> err line "%s is not an operator" o
    | Binop (("and" | "or") as op, a, b) -> mk (Log (op, cond sc a, cond sc b)) Bool
    | Binop (op, a, b) -> arith sc want line op a b
    | Compare _ -> cmp sc e
    | Cond (c, a, b) ->
      let c = cond sc c in
      let x = elab sc want a in
      let y = elab sc (Some x.t) b in
      let t = if x.t = y.t then x.t else common line x.t y.t in
      mk (Ifx (c, convert line t x, convert line t y)) t
    | Call ({ e = Name f; _ }, args) -> call sc want line f args
    | Call _ -> err line "only a named procedure can be called"
    | Field _ -> err line "fields come with actors (not yet)"
    | List _ | Comp _ -> err line "a list is a build-time value: make it a const table"
    | Range _ -> err line "a range belongs to a for"
    | Int _ | Fix _ | Str _ | Bool _ -> assert false

and cond sc e =
  let x = elab sc (Some Bool) e in
  match x.t with
  | Bool -> x
  | U8 | I8 | U16 | I16 -> mk (Cmp ("!=", x, mk (K 0) x.t)) Bool
  | t -> err e.at "a %s is not a condition" (show_ty t)

and cmp sc (e : Syntax.expr) =
  let line = e.at in
  match e.e with
  | Compare (a, chain) ->
    let rec go left = function
      | [] -> []
      | (op, b) :: rest ->
        let pair = compare_pair sc line op left b in
        pair :: go b rest in
    let parts = go a chain in
    List.fold_left (fun acc p -> match acc with None -> Some p | Some x -> Some (mk (Log ("and", x, p)) Bool)) None parts
    |> Option.get
  | _ -> assert false

and compare_pair sc line op (a : Syntax.expr) (b : Syntax.expr) =
  let ca = is_const_expr a sc and cb = is_const_expr b sc in
  let x, y =
    if ca && not cb then let y = elab sc None b in elab_lit sc y.t a, y
    else if cb && not ca then let x = elab sc None a in x, elab_lit sc x.t b
    else elab sc None a, elab sc None b in
  (* x OP n with the constant n outside x's range: known at build time *)
  let fold op n t =
    let lo, hi = range t in
    if n > hi then Some (match op with "<" | "<=" | "!=" -> true | _ -> false)
    else if n < lo then Some (match op with ">" | ">=" | "!=" -> true | _ -> false)
    else None in
  let mirror = function "<" -> ">" | "<=" -> ">=" | ">" -> "<" | ">=" -> "<=" | o -> o in
  let folded = match x.k, y.k with
    | K _, K _ -> None
    | _, K n when not (is_fix x.t) -> fold op n x.t
    | K n, _ when not (is_fix y.t) -> fold (mirror op) n y.t
    | _ -> None in
  match folded with
  | Some b -> mk (K (if b then 1 else 0)) Bool
  | None ->
    let t = common line x.t y.t in
    mk (Cmp (op, convert line t x, convert line t y)) Bool

(* a constant expression typed as [t] when it fits, else with its own type *)
and elab_lit _sc t (e : Syntax.expr) =
  let v = eval [] e in
  match v with
  | VInt n when not (is_fix t) ->
    let lo, hi = range t in
    if n >= lo && n <= hi then mk (K n) t else mk (K n) (literal_ty e.at n)
  | VInt _ | VFloat _ when is_fix t -> mk (K (raw_of e.at t v)) t
  | _ -> const_of e.at (Some t) v

and arith sc want line op a b =
  let ca = is_const_expr a sc and cb = is_const_expr b sc in
  let x, y =
    if ca && not cb then
      let y = elab sc want b in
      (match want with Some w when is_fix w && not (is_fix y.t) -> elab sc want a, y
                     | _ -> const_typed sc y.t a op, y)
    else if cb && not ca then
      let x = elab sc want a in x, const_typed sc x.t b op
    else let x = elab sc want a in x, elab sc (Some x.t) b in
  if x.t = Str || y.t = Str || (match x.t with Arr _ | Rom _ -> true | _ -> false) then err line "%s on a %s" op (show_ty x.t);
  let x = if x.t = Bool then convert line U8 x else x in
  let y = if y.t = Bool then convert line U8 y else y in
  (* the result's type: the left operand's, widened to a 16-bit right one *)
  let t =
    match x.t, y.t with
    | (Fix | UFix), _ -> x.t
    | _, (Fix | UFix) -> if is_fix x.t then x.t else y.t
    | l, r when size l = 1 && size r = 2 -> r
    | l, _ -> l in
  let shift = op = "<<" || op = ">>" in
  let y =
    if shift then convert line U8 y
    else if is_fix t && not (is_fix y.t) && (op = "*" || op = "//") then convert line (if signed y.t then I16 else U16) y
    else convert line t y in
  let x = convert line t x in
  if (op = "/") then err line "/ is division into a fraction, at build time only: use //";
  mk (B (op, x, y)) t

(* a constant operand next to a value of type [t]: a whole number in t
   (or, beside a fix, scaled; a shift count stays a count) *)
and const_typed _sc t (e : Syntax.expr) op =
  let v = eval [] e in
  if op = "<<" || op = ">>" then mk (K (int_of e.at v)) U8
  else if is_fix t && (op = "*" || op = "//") && (match v with VInt _ -> true | _ -> false) then
    mk (K (int_of e.at v)) (if int_of e.at v < 0 then I16 else U16)
  else
    match v with
    | VInt n when not (is_fix t) ->
      let lo, hi = range t in
      if n >= lo && n <= hi then mk (K n) t
      else if size t = 1 && n >= -128 && n <= 255 then mk (K (n land 0xFF)) t   (* wraps: x + 255 = x - 1 *)
      else err e.at "%d does not fit beside a %s" n (show_ty t)
    | _ -> const_of e.at (Some t) v

and call sc want line f args =
  let pos = List.map (function Pos a -> a | Named (n, _) -> err line "%s: no named arguments here (%s)" f n) in
  match f with
  | ("u8" | "i8" | "u16" | "i16" | "fix" | "ufix" | "int" | "bool") ->
    (match pos args with
     | [ a ] ->
       let x = elab sc None a in
       let t = match f with
         | "int" -> (match x.t with Fix -> I8 | UFix -> U8 | t -> t)
         | n -> ty_of line (TyName n) in
       mk (Cast x) t
     | _ -> err line "%s(x)" f)
  | "rand" ->
    (match pos args with
     | [] -> mk (Rand None) U8
     | [ n ] -> mk (Rand (Some (convert line U8 (elab sc (Some U8) n)))) U8
     | _ -> err line "rand() or rand(n)")
  | "abs" ->
    (match pos args with
     | [ a ] -> let x = elab sc want a in mk (Ifx (mk (Cmp ("<", x, mk (K 0) x.t)) Bool, mk (U ("-", x)) x.t, x)) x.t
     | _ -> err line "abs(x)")
  | ("min" | "max") ->
    (match pos args with
     | [ a; b ] ->
       let x = elab sc want a in
       let y = elab sc (Some x.t) b in
       let t = common line x.t y.t in
       let x = convert line t x and y = convert line t y in
       mk (Ifx (mk (Cmp ((if f = "min" then "<" else ">"), x, y)) Bool, x, y)) t
     | _ -> err line "%s(a, b)" f)
  | "len" ->
    (match pos args with
     | [ { e = Name n; _ } ] ->
       (match lookup sc line n with
        | `Sym { sty = Arr (_, k); _ } | `Rom { sty = Rom (_, k); _ } -> const_of line want (VInt k)
        | _ -> err line "len of an array or a table")
     | _ -> err line "len(array)")
  | _ ->
    match lookup sc line f with
    | `Proc p ->
      let decl = match p.decl with Some d -> d | None -> err line "%s cannot be called" f in
      let given = List.length args in
      if given > List.length decl.params then err line "%s takes %d values" f (List.length decl.params);
      let actual = List.mapi (fun i (ps : Syntax.param) ->
          let s = List.nth p.params i in
          let arg =
            match List.find_map (function Named (n, a) when n = ps.pname -> Some a | _ -> None) args with
            | Some a -> Some a
            | None -> (match List.nth_opt args i with Some (Pos a) -> Some a | _ -> None) in
          match arg, ps.pdefault with
          | Some a, _ -> convert line s.sty (elab sc (Some s.sty) a)
          | None, Some d -> convert line s.sty (elab sc (Some s.sty) d)
          | None, None -> err line "%s needs %s" f ps.pname) decl.params in
      if not (List.mem f sc.proc.calls) then sc.proc.calls <- f :: sc.proc.calls;
      mk (Callp (p, actual)) p.ret
    | _ -> err line "%s is not a procedure" f

(* ---- statements *)

let new_local sc line name t =
  if List.mem_assoc name sc.vars then err line "%s is already defined" name;
  (match Hashtbl.find_opt globals name with
   | Some (_, l) -> err line "%s is the name of a global (line %d): choose another" name l
   | None -> ());
  let s = { sname = name; label = Printf.sprintf "l_%s_%s" sc.proc.pname name; sty = t; owner = sc.proc.pname;
            init = None; rom = [] } in
  sc.vars <- (name, s) :: sc.vars;
  sc.proc.locals <- sc.proc.locals @ [ s ];
  s

let rec stmts sc (l : Syntax.stmt list) = List.concat_map (stmt sc) l

and stmt sc (st : Syntax.stmt) : st list =
  let line = st.line in
  let block b = stmts { sc with loop_depth = sc.loop_depth } b in
  match st.s with
  | Pass -> []
  | Break -> if sc.loop_depth = 0 then err line "break outside a loop"; [ SBreak ]
  | Continue -> if sc.loop_depth = 0 then err line "continue outside a loop"; [ SContinue ]
  | Return None ->
    if sc.proc.ret <> Void then err line "%s returns a %s" sc.proc.pname (show_ty sc.proc.ret);
    [ SReturn None ]
  | Return (Some e) ->
    if sc.proc.ret = Void then err line "%s returns nothing" sc.proc.pname;
    [ SReturn (Some (convert line sc.proc.ret (elab sc (Some sc.proc.ret) e))) ]
  | Expr e ->
    (match e.e with
     | Call _ -> [ SExpr (elab sc None e) ]
     | _ -> err line "this value is computed and dropped: assign it or call something")
  | Local (n, t, e) ->
    let t = Option.map (ty_of line) t in
    let x = elab sc t e in
    let t = match t with Some t -> t | None -> x.t in
    let s = new_local sc line n t in
    [ SSet (s, convert line t x) ]
  | Assign ({ e = Name n; _ }, e) ->
    (match List.assoc_opt n sc.vars, Hashtbl.find_opt globals n with
     | Some s, _ | None, Some (GVar s, _) ->
       (match s.sty with Arr _ -> err line "%s is an array: assign its elements" n | _ -> ());
       [ SSet (s, convert line s.sty (elab sc (Some s.sty) e)) ]
     | None, Some (_, l) -> err line "%s (line %d) cannot be assigned" n l
     | None, None ->
       let x = elab sc None e in
       let s = new_local sc line n x.t in
       [ SSet (s, x) ])
  | Assign ({ e = Index ({ e = Name n; _ }, i); _ }, e) ->
    (match lookup sc line n with
     | `Sym ({ sty = Arr (t, _); _ } as s) ->
       let idx = elab sc None i in
       [ SSetIx (s, idx, convert line t (elab sc (Some t) e)) ]
     | `Rom _ -> err line "%s is in ROM: it cannot be written" n
     | _ -> err line "%s is not an array" n)
  | Assign _ -> err line "only a variable or an array's element can be assigned"
  | Aug (op, target, e) ->
    let value = { Syntax.e = Binop (op, target, e); at = line } in
    stmt sc { st with s = Assign (target, value) }
  | If (arms, els) ->
    List.fold_right (fun (c, b) rest -> [ SIf (cond sc c, block b, rest) ]) arms (block els)
  | While (c, b) -> [ SWhile (cond sc c, stmts { sc with loop_depth = sc.loop_depth + 1 } b) ]
  | Loop b -> [ SLoop (stmts { sc with loop_depth = sc.loop_depth + 1 } b) ]
  | Repeat (n, b) ->
    let count = elab sc (Some U8) n in
    let t = if wide count.t then U16 else U8 in
    let k = Printf.sprintf "__rep%d" line in
    let s = new_local sc line k t in
    (match count.k with
     | K c -> [ SFor (s, mk (K 0) t, mk (K c) (if c > 255 then U16 else t), 1, false,
                      stmts { sc with loop_depth = sc.loop_depth + 1 } b) ]
     | _ -> [ SFor (s, mk (K 0) t, convert line t count, 1, false, stmts { sc with loop_depth = sc.loop_depth + 1 } b) ])
  | For (v, it, b) ->
    let range_of (it : Syntax.expr) step =
      match it.e with
      | Range (a, z, incl) ->
        let lo = elab sc None a and hi = elab sc None z in
        let t = match lo.k, hi.k with
          | K x, K y ->
            let top = if incl then y else y - 1 in
            if x >= 0 && top <= 255 && x <= 255 then U8
            else if x >= -128 && top <= 127 then I8
            else if x >= 0 then U16 else I16
          | _ -> let t = if lo.t = hi.t then lo.t else common line lo.t hi.t in
            if t = Bool then U8 else t in
        let s = match List.assoc_opt v sc.vars with
          | Some s -> s
          | None -> new_local sc line v t in
        let body = stmts { sc with loop_depth = sc.loop_depth + 1 } b in
        (* a constant top past the type (0..256 in a u8) wraps to 0: the
           loop ends when the counter comes back *)
        let conv x = match x.k with K n -> mk (K n) s.sty | _ -> convert line s.sty x in
        [ SFor (s, conv lo, (match hi.k with K n -> mk (K n) s.sty | _ -> convert line s.sty hi), step, incl, body) ]
      | _ -> err line "for i in a..b (pools come with actors)" in
    (match it.e with
     | Call ({ e = Name "__step"; _ }, [ Pos r; Pos s ]) ->
       let k = int_of line (eval [] s) in
       if k = 0 then err line "a step of 0";
       range_of r k
     | _ -> range_of it 1)
  | Asm (inputs, out, text) ->
    let ins = List.map (fun (r, e) ->
        let x = elab sc None e in
        (match r with
         | "a" -> if wide x.t then err line "asm(a = …): an 8-bit value"
         | "hl" -> ()
         | _ -> err line "asm inputs: a or hl");
        (r, x)) inputs in
    [ SAsm (ins, out, text, sc.proc) ]
  | Cmd (c, args, opts) -> [ SCmd (command sc line c args opts) ]

and command sc line c args opts =
  let opt k = List.assoc_opt k opts in
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  match c, args with
  | "screen", [ { e = Name ("tiles" | "text" as m); _ } ] -> Screen m
  | "screen", _ -> err line "screen tiles or screen text"
  | "text", [ x; y; s ] ->
    let s = elab sc (Some Str) s in
    if s.t <> Str then err line "text x, y, a string (not a %s)" (show_ty s.t);
    Text (u8 x, u8 y, s)
  | "text", _ -> err line "text x, y, \"…\""
  | "number", [ x; y; v ] ->
    let v = elab sc None v in
    if not (is_int v.t) then err line "number x, y, a whole number (int(f) of a fix)";
    let d = match opt "digits" with
      | Some (Some e) -> let n = int_of line (eval [] e) in if n < 1 || n > 5 then err line "digits 1 to 5"; n
      | _ -> 0 in
    Number (u8 x, u8 y, v, d)
  | "number", _ -> err line "number x, y, value [digits n]"
  | "border", [ c ] -> Border (u8 c)
  | "color", [ ink ] ->
    let paper = match opt "on" with Some (Some p) -> u8 p | _ -> err line "color INK on PAPER [border C]" in
    let b = match opt "border" with Some (Some b) -> Some (u8 b) | _ -> None in
    Color (u8 ink, paper, b)
  | "cls", [] -> Cls
  | "wait", [ { e = Name "frame"; _ } ] -> WaitFrame
  | "wait", _ -> err line "wait frame (wait N belongs to scripts)"
  | "log", ({ e = Str fmt; _ } :: values) ->
    (* split "a={} b={}" at the "{}" *)
    let rec pieces s acc =
      match String.index_opt s '{' with
      | Some i when i + 1 < String.length s && s.[i + 1] = '}' ->
        pieces (String.sub s (i + 2) (String.length s - i - 2)) (`Hole :: `Text (String.sub s 0 i) :: acc)
      | _ -> List.rev (`Text s :: acc) in
    let ps = pieces fmt [] in
    let holes = List.length (List.filter (( = ) `Hole) ps) in
    if holes <> List.length values then err line "log: %d {} and %d values" holes (List.length values);
    let vals = ref (List.map (fun v ->
        let x = elab sc None v in
        if not (is_int x.t || is_fix x.t) then err line "log prints whole numbers (and a fix's raw 8.8)";
        x) values) in
    Logs (List.filter_map (function
        | `Text "" -> None
        | `Text s -> Some (Either.Left (string_label s))
        | `Hole -> let v = List.hd !vals in vals := List.tl !vals; Some (Either.Right v)) ps)
  | "log", _ -> err line "log \"text {}\", value"
  | c, _ -> err line "%s: not this form (or not yet)" c

(* ---------------------------------------------------------------- the game *)

let new_proc name label decl line =
  { pname = name; plabel = label; params = []; ret = Void; locals = []; body = []; inline = false;
    budget = None; decl; pline = line; calls = [] }

let check (decls : Syntax.decl list) : game =
  Hashtbl.reset globals;
  strings := [];
  uses_ticks := false;
  let title = ref "" and targets = ref [] and rom_size = ref 32 in
  let mains = ref [] and handlers = ref [] in
  let define name d line =
    (match Hashtbl.find_opt globals name with
     | Some (_, l) -> err line "%s is already defined (line %d)" name l
     | None -> ());
    Hashtbl.replace globals name (d, line) in
  (* first: every name, so that order does not matter *)
  List.iter (fun (d : Syntax.decl) ->
      let line = d.dline in
      match d.d with
      | Game (t, ts, opts) ->
        if !title <> "" then err line "a second game line";
        title := t; targets := ts;
        List.iter (fun t -> if t <> "msx1" then err line "%s: only msx1 is built so far (msx2, zx48, zx128 come later)" t) ts;
        List.iter (function
            | "rom16", None -> rom_size := 16 | "rom32", None -> rom_size := 32
            | o, _ -> err line "%s: not a game option (rom16, rom32)" o) opts
      | Const (names, None, values) ->
        List.iter2 (fun n v -> define n (GConst (v, ref None, ref false)) line) names values
      | Const ([ n ], Some t, [ v ]) ->
        (match ty_of line t with
         | Rom (et, len) ->
           let s = { sname = n; label = "t_" ^ n; sty = Rom (et, len); owner = ""; init = None; rom = [] } in
           s.rom <- [ VList [] ];      (* filled below *)
           define n (GRom s) line;
           ignore v
         | _ -> define n (GConst (v, ref None, ref false)) line)
      | Const _ -> err line "a typed const is one name and one value"
      | Var (n, t, _, _) ->
        let t = ty_of line t in
        define n (GVar { sname = n; label = "g_" ^ n; sty = t; owner = ""; init = None; rom = [] }) line
      | Fn (n, ps, _, b) -> define n (GFn (ps, b)) line
      | Proc p ->
        let pr = new_proc p.name ("p_" ^ p.name) (Some p) line in
        define p.name (GProc { pr with inline = p.inline; budget = p.budget }) line
      | Main _ -> mains := d :: !mains
      | On (ev, _, _) -> if ev <> "vblank" then err line "on %s: only on vblank so far" ev; handlers := d :: !handlers)
    decls;
  if !title = "" then err 1 "the game line is missing: game \"Name\" for msx1";
  (match !mains with [] -> err 1 "main: is missing" | [ _ ] -> () | _ :: d :: _ -> err d.dline "a second main");
  (* the tables' values, typed *)
  List.iter (fun (d : Syntax.decl) ->
      match d.d with
      | Const ([ n ], Some _, [ v ]) ->
        (match Hashtbl.find globals n with
         | GRom s, _ ->
           let et, len = match s.sty with Rom (t, l) -> t, l | _ -> assert false in
           let items = match eval [] v with
             | VList l -> l | VStr str -> List.init (String.length str) (fun i -> VInt (Char.code str.[i]))
             | x -> err d.dline "a table's value is a list, not %s" (show_value x) in
           if len >= 0 && List.length items <> len then err d.dline "%s has %d values, its type says %d" n (List.length items) len;
           List.iter (fun x -> ignore (raw_of d.dline et x)) items;
           let s' = { s with sty = Rom (et, List.length items); rom = items } in
           Hashtbl.replace globals n (GRom s', d.dline)
         | _ -> ())
      | Var (n, _, Some init, _) ->
        (match Hashtbl.find globals n with
         | GVar s, _ ->
           let v = eval [] init in
           (match s.sty, v with
            | Arr (et, len), VList l ->
              if List.length l <> len then err d.dline "%s has %d values for %d places" n (List.length l) len;
              List.iter (fun x -> ignore (raw_of d.dline et x)) l
            | Arr _, _ -> err d.dline "an array starts from a list"
            | t, _ -> ignore (raw_of d.dline t v));
           s.init <- Some v
         | _ -> ())
      | _ -> ()) decls;
  (* the procedures' signatures *)
  Hashtbl.iter (fun _ (d, line) ->
      match d with
      | GProc p ->
        let decl = Option.get p.decl in
        p.params <- List.map (fun (ps : Syntax.param) ->
            let t = ty_of line ps.pty in
            (match t with Arr _ | Rom _ -> err line "%s: arrays are not passed (use a global)" ps.pname | _ -> ());
            { sname = ps.pname; label = Printf.sprintf "a_%s_%s" p.pname ps.pname; sty = t; owner = p.pname;
              init = None; rom = [] }) decl.params;
        p.ret <- (match decl.ret with Some t -> ty_of line t | None -> Void)
      | _ -> ()) globals;
  (* the bodies *)
  let typed = ref [] in
  Hashtbl.iter (fun _ (d, _) ->
      match d with
      | GProc p ->
        let decl = Option.get p.decl in
        let sc = { proc = p; vars = List.map (fun s -> s.sname, s) p.params; loop_depth = 0 } in
        p.body <- stmts sc decl.body;
        typed := p :: !typed
      | _ -> ()) globals;
  let main = match !mains with
    | [ { d = Main b; dline } ] ->
      let p = new_proc "main" "p_main" None dline in
      let sc = { proc = p; vars = []; loop_depth = 0 } in
      p.body <- stmts sc b; p
    | _ -> assert false in
  let vblank = match !handlers with
    | [] -> None
    | [ { d = On (_, _, b); dline } ] ->
      let p = new_proc "vblank" "p_vblank" None dline in
      let sc = { proc = p; vars = []; loop_depth = 0 } in
      p.body <- stmts sc b; Some p
    | _ :: d :: _ -> err d.dline "a second on vblank"
    | _ -> assert false in
  let globals_l = Hashtbl.fold (fun _ (d, _) acc -> match d with GVar s -> s :: acc | _ -> acc) globals [] in
  let tables = Hashtbl.fold (fun _ (d, _) acc -> match d with GRom s -> s :: acc | _ -> acc) globals [] in
  let by_name l = List.sort (fun a b -> compare a.sname b.sname) l in
  { title = !title; targets = !targets; rom_size = !rom_size * 1024;
    globals = by_name globals_l; tables = by_name tables; strings = List.rev !strings;
    procs = main :: (match vblank with Some v -> [ v ] | None -> []) @ List.sort (fun a b -> compare a.pname b.pname) !typed;
    vblank; uses_ticks = !uses_ticks || vblank <> None }
