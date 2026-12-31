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
  | VRec of (string * value) list      (* a CSV line at build time: its columns by name *)

let rec show_value = function
  | VInt n -> string_of_int n | VFloat f -> string_of_float f | VStr s -> Printf.sprintf "%S" s
  | VBool b -> string_of_bool b | VList l -> "[" ^ String.concat ", " (List.map show_value l) ^ "]"
  | VRec r -> "(" ^ String.concat ", " (List.map (fun (k, v) -> k ^ " " ^ show_value v) r) ^ ")"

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
  | Rt of string * (string * ex) list    (* a runtime routine, its inputs in registers: A or HL out *)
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
  | SResume of int                      (* a script's resume point k *)
  | SDispatch of ex * int               (* a script's start: pc 255 (done) returns, 1..n to resume point pc, 0 falls through *)

and cmd =
  | Screen of string                    (* "tiles" "text" *)
  | Text of ex * ex * ex                (* x, y, a string *)
  | Put of ex * ex * ex                 (* x, y, a tile (a character): the name table *)
  | Number of ex * ex * ex * int        (* x, y, the value, digits (0: as many as needed) *)
  | Border of ex
  | Color of ex * ex * ex option        (* ink, paper, border *)
  | Cls
  | Logs of (string, ex) Either.t list  (* pieces: a ROM string's label, values *)
  | WaitFrame
  | WaitTick of int                     (* tick every N: until N frames since the last step began *)
  | Draw of ex * ex * ex * ex           (* x, y, pattern, colour: a display-list entry *)
  | DrawFixed of int * ex option * ex * ex * ex * ex   (* sprite base (+ the pool's slot), x, y, pattern, colour: a fixed slot (msxdsl's sprite_base) *)
  | SatHide of ex                       (* sprites.hide(n): its y SPR_HIDE *)
  | FlushSprites

and proc = {
  pname : string;
  plabel : string;
  mutable params : sym list;
  mutable ret : ty;
  mutable locals : sym list;
  mutable body : st list;
  inline : bool;
  budget : int option;
  mutable pbank : int;                  (* MegaROM: the bank of its code (0: the home) *)
  decl : Syntax.proc option;            (* None: main and the handlers *)
  pline : int;
  mutable calls : string list;          (* the procedures it calls *)
}

type game = {
  title : string;
  targets : string list;
  rom_size : int;                       (* 16 or 32 KB *)
  megarom : int;                        (* an ASCII16 MegaROM's KB, or 0 *)
  scc : bool;                           (* megarom N scc: a Konami SCC MegaROM (8 KB banks), the SCC there *)
  sbank : int;                          (* the scroller's bank (its map, flags, routines), or 0 *)
  scroll_b : bool;                      (* a second Scroller hardware: its runtime renamed (rename_b) *)
  sbank_b : int;                        (* its bank, or 0 *)
  extra_rom_b : string;                 (* its data, renamed *)
  stage_roms : (int * string) list;     (* Scroller smooth … stages: each stage's bank, its data (labels _sK) *)
  zt_splits : string list;              (* the line interrupt's splits, when more than one: zt_splits calls them *)
  bank7 : bool;                         (* the 128K: bank 7 kept at 0xC000 (ula.draw_to, Canvas pages 2) *)
  sc8 : bool;                           (* screen bitmap256 (screen 8) in the program *)
  tbtext : bool;                        (* text drawn on a bitmap page (vdp.print) *)
  banked : (int * sym) list;            (* its banks' tables *)
  audio_bank : int;                     (* the songs' and effects' bank (bank auto on them), or 0 *)
  audio_tables : string list;           (* their labels (the 128K: in g.tables, gen puts them in the bank) *)
  globals : sym list;
  tables : sym list;
  prunable : string list;               (* tables left out when nothing names them (a font's tiles') *)
  strings : (string * string) list;     (* label, text *)
  procs : proc list;                    (* main first, then the handlers *)
  vblank : proc option;
  uses_ticks : bool;
  line_irq : (int * string) option;     (* the line interrupt: its line, its routine (Scroller hardware's split) *)
  sprite_bytes : int list;              (* the sprites' patterns, loaded at screen *)
  sprite_groups : (string * int list) list;   (* group G: its sheets' patterns, loaded by sprites.load(G) from pattern 0 *)
  sprite_group_banks : (string * int) list;    (* a MegaROM's: each group's bank (sprites.load maps it), 0 page 1 *)
  uses_input : bool;
  controls : bool;                      (* a controls: block (Controls.table): our zt_input_poll *)
  uses_dl : bool;                       (* the sprite display list *)
  fixed_top : int;                      (* the fixed sprites (actor … slot N): the highest + 1, or 0 *)
  extra_rom : string;                   (* assembly of data: the world's *)
  fig_rom : string;                     (* the large sprites' (ZX: zxfig.asm): their frames' table, ZF_ equates *)
  fig_banks : (int * string) list;      (* their banks (128K): the backdrop, the frames, the shift tables *)
  spr2 : int list list;                 (* the MSX2's sprite colour blocks *)
  equates : (string * int) list;
  clash : bool;                         (* sprites clash (ZX) *)
  masked : bool;                        (* sprites masked (ZX: zxbeam.asm) *)
  uses_s5 : bool;                       (* screen 5 (bitmap16): text, tile, number and cls draw glyphs there *)
  cells : bool;                         (* game … cells: the MSX's screen 2 as the Spectrum's cells (msxcell.asm, mynos-4zav.77) *)
}

(* ---------------------------------------------------------------- the environment *)

type gdef =
  | GConst of Syntax.expr * value option ref * bool ref   (* the expression, its value, being evaluated *)
  | GVar of sym
  | GRom of sym
  | GProc of proc
  | GFn of Syntax.param list * Syntax.stmt list

let globals : (string, gdef * int) Hashtbl.t = Hashtbl.create 64
(* the cheats (cheat "…": VAR = VALUE, …): their names, and each poke its
   variable's label, its bytes, its value (None: asked) *)
let cheats : (string * (string * int * int option) list) list ref = ref []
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

let truth = function VBool b -> b | VInt n -> n <> 0 | VFloat f -> f <> 0. | VStr s -> s <> "" | VList l -> l <> [] | VRec _ -> true

(* a CSV file at build time (beside the source): its lines' cells, a
   whole number, a fraction or a string each; lines starting with # out *)
let build_csv line path =
  let path = if Filename.is_relative path then Filename.concat (Filename.dirname (Syntax.file_of line)) path else path in
  let text = try In_channel.with_open_bin path In_channel.input_all with Sys_error _ -> err line "%s: no such file" path in
  let cell c = let c = String.trim c in
    match int_of_string_opt c with
    | Some n -> VInt n
    | None -> (match float_of_string_opt c with Some f when c <> "" && c <> "nan" && c <> "inf" -> VFloat f | _ -> VStr c) in
  String.split_on_char '\n' text |> List.map String.trim
  |> List.filter (fun l -> l <> "" && l.[0] <> '#')
  |> List.map (fun l -> List.map cell (String.split_on_char ',' l))
  |> List.map (fun cs -> match List.rev cs with VStr "" :: r -> List.rev r | _ -> cs)

(* a name written in a data file (a CSV's cell) as the code of the file
   that reads it would see it: its own (FILE__NAME, SPEC A10) first *)
let own_name line v =
  let own = Filename.remove_extension (Filename.basename (Syntax.file_of line)) ^ "__" ^ v in
  if Hashtbl.mem globals own then Some own else if Hashtbl.mem globals v then Some v else None

(* Python's round: halves to the even neighbour (msxdsl computes with it) *)
let py_round f =
  let r = Float.round f in
  if Float.abs (f -. Float.trunc f) = 0.5 then 2. *. Float.round (f /. 2.) else r

(* floor division and its remainder, as Python's *)
let fdiv a b = let q = a / b in if (a mod b <> 0) && ((a < 0) <> (b < 0)) then q - 1 else q
let fmod a b = a - b * fdiv a b

(* the machine built (zt's --target): its game line must name it *)
let build_target = ref "msx1"
(* zt build --debug: log writes the debug port; without it log is checked, not built (SPEC Part D) *)
let debug = ref false

(* the palettes, for fade() at build time (set once they exist, below) *)
let pal_lookup : (string -> (int * int * int) array option) ref = ref (fun _ -> None)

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
  | _ when name = "hz" ->
    (* the frequency of the game's frames on this machine (SPEC §A4) *)
    VInt (if String.starts_with ~prefix:"zx" !build_target then 50 else 60)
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
  | Call ({ e = Name "fade"; _ }, [ Pos { e = Name a; _ }; Pos { e = Name b; _ }; Pos n ]) ->
    (* fade(A, B, n): n + 1 palettes from A to B, 32 bytes each (SPEC B6) *)
    let get p = match !pal_lookup p with Some x -> x | None -> err line "%s is not a palette" p in
    let pa = get a and pb = get b and n = int_of line (ev n) in
    if n < 1 || n > 254 then err line "fade(A, B, n): n 1 to 254";
    let mix x y k = (x * (n - k) + y * k + n / 2) / n in
    VList (List.concat (List.init (n + 1) (fun k ->
        List.concat (List.init 16 (fun i ->
            let (r, g, bb) = pa.(i) and (r', g', b') = pb.(i) in
            [ VInt ((mix r r' k lsl 4) lor mix bb b' k); VInt (mix g g' k) ])))))
  | Call ({ e = Name "csv"; _ }, [ Pos { e = Str f; _ } ]) ->
    (* csv "f.csv": its lines as records, the first line the names *)
    (match build_csv line f with
     | head :: rows ->
       let names = List.map (function VStr s -> s | v -> show_value v) head in
       VList (List.map (fun r ->
           if List.length r <> List.length names then err line "%s: a line of %d cells, the names %d" f (List.length r) (List.length names);
           VRec (List.combine names r)) rows)
     | [] -> VList [])
  | Call ({ e = Name "csv_rows"; _ }, [ Pos { e = Str f; _ } ]) ->
    (* csv_rows("f.csv"): its lines as lists of cells, no names *)
    VList (List.map (fun r -> VList r) (build_csv line f))
  | Call ({ e = Name f; _ }, args) -> call locals line f (List.map (function Pos x -> ev x | Named (_, x) -> ev x) args)
  | Range _ -> VList (iterate locals e)
  | Field (a, f) when (match a.e with Name n -> List.mem_assoc n locals | Index _ | Call _ -> true | _ -> false) ->
    (* a record's column (a CSV line) *)
    (match ev a with
     | VRec r -> (match List.assoc_opt f r with Some v -> v | None -> err line "no column %s" f)
     | v -> err line "%s has no %s" (show_value v) f)
  | Field _ | Call _ | Spawn _ | Probe _ -> err line "this is not a value known at build time"
  | Dict _ -> err line "a {…} belongs to a palette"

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
  | "__flat", [ VList l ] ->
    let rec flat v = match v with VList l -> List.concat_map flat l | x -> [ x ] in
    VList (List.concat_map (fun x -> match x with VList _ -> flat x | x -> [ x ]) l)
  | "len", [ VList l ] -> VInt (List.length l)
  | "len", [ VStr s ] -> VInt (String.length s)
  | "abs", [ VInt n ] -> VInt (abs n)
  | "abs", [ VFloat x ] -> VFloat (Float.abs x)
  | "min", (_ :: _ :: _ as l) -> List.fold_left (fun a b -> if num line b < num line a then b else a) (List.hd l) l
  | "max", (_ :: _ :: _ as l) -> List.fold_left (fun a b -> if num line b > num line a then b else a) (List.hd l) l
  | "sum", [ VList l ] -> List.fold_left (binop line "+") (VInt 0) l
  | "round", [ x ] -> VInt (int_of_float (py_round (num line x)))
  | "sorted", (VList l :: rest) ->
    (* sorted(l), sorted(l, "column"), sorted(l, "column", true): stable,
       as Python's sorted(key=…, reverse=…) *)
    let key = match rest with VStr k :: _ -> Some k | _ -> None in
    let rev = match rest with [ _; b ] -> truth b | _ -> false in
    let k v = match key, v with
      | Some c, VRec r -> (match List.assoc_opt c r with Some x -> x | None -> err line "no column %s" c)
      | _ -> v in
    let cmp a b = match k a, k b with
      | (VInt _ | VFloat _ as x), (VInt _ | VFloat _ as y) -> compare (num line x) (num line y)
      | VStr x, VStr y -> compare x y
      | x, y -> err line "%s and %s cannot be sorted" (show_value x) (show_value y) in
    VList (List.stable_sort (if rev then (fun a b -> cmp b a) else cmp) l)
  | "error", [ VStr m ] -> err line "%s" m
  | "append", [ VList l; x ] -> VList (l @ [ x ])
  | "floor", [ x ] -> VInt (int_of_float (floor (num line x)))
  | "ceil", [ x ] -> VInt (int_of_float (ceil (num line x)))
  | "sin", _ -> VFloat (sin (num line (one ())))
  | "cos", _ -> VFloat (cos (num line (one ())))
  | "sqrt", _ -> VFloat (sqrt (num line (one ())))
  | "atan2", [ y; x ] -> VFloat (atan2 (num line y) (num line x))
  | "codes", [ VStr t ] -> VList (List.init (String.length t) (fun i -> VInt (Char.code t.[i])))
  (* a Spectrum attribute: ink, paper [, bright [, flash]] (LIBRARY L24c) *)
  | "attr", (ink :: paper :: rest) when List.length rest <= 2 ->
    let n v = int_of line v land 1 in
    let bright = match rest with b :: _ -> n b | [] -> 0 and flash = match rest with [ _; f ] -> n f | _ -> 0 in
    VInt ((int_of line ink land 7) + 8 * (int_of line paper land 7) + 64 * bright + 128 * flash)
  (* a screen 8 colour byte (GRB332, msxdsl's GRB): green, red 0..7, blue 0..3 *)
  | "grb", [ g; r; b ] ->
    let g = int_of line g and r = int_of line r and b = int_of line b in
    if g < 0 || g > 7 || r < 0 || r > 7 || b < 0 || b > 3 then err line "grb(g, r, b): g and r 0..7, b 0..3";
    VInt ((g lsl 5) lor (r lsl 2) lor b)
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
    let r = int_of_float (py_round (f *. 256.)) in     (* msxdsl's int(round(v * 256)) *)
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

(* ---------------------------------------------------------------- sprites and actors *)

type sheet = { sheet_name : string; base : int; frames : int; colour : int;
               mirrored : bool;                 (* frames more, mirrored: draw flip F *)
               layers : int;                    (* planes a frame: sprites drawn one on another *)
               colours : int list;              (* a plane's colour, frame by frame (png) *)
               quarters : int; fig_nx : int }   (* figure (w, h): its 16 x 16 quarters, across *)

let sheets : (string * sheet) list ref = ref []

(* the MSX2's sprite colour blocks (msxdsl's _spr2_id): a plane's line
   colours (| 0x40, CC: OR-mixed with the plane above) as an id: one colour
   and no CC, the colour; else a 16-byte block of the game's (spr2_blocks),
   id 16 up, the same block once *)
let spr2_blocks : int list list ref = ref []
let spr2_id line ~size ~cc lines =
  let blk = List.map (fun v -> v lor (if cc then 0x40 else 0)) lines @ List.init (16 - size) (fun _ -> 0) in
  match lines with
  | c :: rest when not cc && List.for_all (( = ) c) rest -> c
  | _ ->
    match List.find_index (( = ) blk) !spr2_blocks with
    | Some i -> 16 + i
    | None ->
      if List.length !spr2_blocks >= 112 then Syntax.err line "more than 112 sprite colour blocks (MSX2)";
      spr2_blocks := !spr2_blocks @ [ blk ];
      15 + List.length !spr2_blocks
let sprite_bytes : int list ref = ref []
(* sprite … group G (msxdsl's group=): each group's patterns from 0, its
   own bytes; sprites.load(G) puts them in the pattern table *)
let sprite_groups : (string * (int ref * int list ref)) list ref = ref []
let next_pattern = ref 0

(* a picture's rows: frames side by side, separated by spaces; '.' and ' '
   are transparent, anything else a pixel *)
let art_frames line rows =
  let rows = List.filter (fun r -> String.trim r <> "") rows in
  let split r = List.filter (( <> ) "") (String.split_on_char ' ' (String.trim r)) in
  let groups = List.map split rows in
  let n = List.fold_left (fun m g -> max m (List.length g)) 0 groups in
  if n = 0 then err line "a sprite without a picture";
  List.init n (fun f -> List.map (fun g -> match List.nth_opt g f with Some x -> x | None -> "") groups)

(* a 16x16 frame's 32 bytes, in the TMS9918's quadrant order: top left,
   bottom left, top right, bottom right *)
let frame_bytes line size rows =
  if List.length rows > size then err line "a frame is %d rows, a sprite %d" (List.length rows) size;
  List.iter (fun r -> if String.length r > size then err line "a frame row is %d wide, a sprite %d" (String.length r) size) rows;
  let px r c = match List.nth_opt rows r with
    | Some row -> c < String.length row && row.[c] <> '.' && row.[c] <> ' '
    | None -> false in
  let byte r c0 = List.fold_left (fun acc k -> (acc lsl 1) lor (if px r (c0 + k) then 1 else 0)) 0 (List.init 8 Fun.id) in
  if size = 8 then List.init 8 (fun r -> byte r 0)
  else List.concat_map (fun (r0, c0) -> List.init 8 (fun r -> byte (r0 + r) c0)) [ (0, 0); (8, 0); (0, 8); (8, 8) ]

type actor_info = {
  an : string;
  amax : int;
  single : bool;
  afields : (string * sym) list;        (* every field's array: x, y, look and the declared *)
  alive : sym;
  hitbox : int * int * int * int;
  asprite : string option;
  adefaults : (string * Syntax.expr option) list;
  acenv : (string * value ref) list;    (* its constants *)
  mutable amethods : (string * proc) list;
  mutable ascripts : (string * (proc * sym)) list;   (* a script's state machine, its pc field *)
  mutable aspawn : proc option;
  mutable ahits : (string * proc) list;
  aslot : int option;                   (* slot N: its sprites fixed from N (msxdsl's sprite_base) *)
}

let actors : (string * actor_info) list ref = ref []

(* the scenes, in their order: their number is 1 + the index *)
type scene_info = { sc_name : string; sc_index : int; sc_screen : bool; sc_decl : Syntax.scene;
                    mutable sc_enter : proc option; mutable sc_update : proc option;
                    mutable sc_timers : proc option;   (* every N: / after N:, after the actors *)
                    mutable sc_vblank : proc option;   (* vblank: the frame interrupt's, while the scene is shown *)
                    mutable sc_over : proc option;     (* on over: when the lives reach 0 *)
                    sc_vars : (sym * Syntax.expr option) list }   (* its own variables: set as it begins *)
(* the counters of the scenes' every N: (thaw restarts them) *)
let every_syms : sym list ref = ref []
(* draw … first: the bytes of the display list kept out of the rotation *)
let keep_bytes = ref 0
let scenes : scene_info list ref = ref []
(* the screens' pictures kept so far: (file, data bank) -> its label *)
let shared_pics : ((string * int) * string) list ref = ref []
let hidden name t = { sname = name; label = "g_" ^ name; sty = t; owner = ""; init = None; rom = [] }
let zt_scene = hidden "zt_scene" U8
let zt_next = hidden "zt_next" U8
let zt_timer = hidden "zt_timer" U16
let zt_frozen = hidden "zt_frozen" U8      (* freeze (LIBRARY L23): actors still *)
let zt_over_t = hidden "zt_over_t" U16     (* lives … out S after k: the frames left *)
let uses_over_t = ref false
(* flow A -> B -> … [-> A] (LIBRARY L20): its scenes, and whether it closes *)
let flow : (string list * bool * int) option ref = ref None
(* a const the library wrote (rules: __OUT, __OUT_AFTER, __max_c) *)
let lib_const n = match Hashtbl.find_opt globals n with
  | Some (GConst _, _) -> Some (eval [] { Syntax.e = Name n; at = 0 })
  | _ -> None
let uses_freeze = ref false
let uses_s5 = ref false                (* screen bitmap16 somewhere *)
let per_game : (sym * value option) list ref = ref []
(* the songs and the effects (ROM tables) *)
let songs : string list ref = ref []
(* the 128K's songs kept packed (song … packed: ZX0), unpacked into
   zt_song_buf as they begin (music.asm's rt_music_play, SONGZ): every
   song of the program, or none; the buffer's size, the largest's
   (mynos-4zav.28) *)
let packed_songs : string list ref = ref []
let music_resume = ref false                (* music resume S used: the player keeps the song's place (RESUME) *)
let song_buf = ref 0
let scc_songs : string list ref = ref []    (* the songs on the SCC (song … = scc) *)
(* the SCC's waves (wave W = …), in their order (@k the k-th): name, the
   32 samples, the decay (frames a volume step, 0 none) *)
let waves : (string * int list * int) list ref = ref []
let sfxs : string list ref = ref []
let beeps : string list ref = ref []     (* the sfxs on the beeper (ZX) *)
let afxs : string list ref = ref []      (* the sfxs of an ayFX bank *)
let helper_by_name : (string, proc) Hashtbl.t = Hashtbl.create 4
let helpers : proc list ref = ref []
let pools : (string, actor_info) Hashtbl.t = Hashtbl.create 16    (* a slot variable's label: its pool *)
let uses_input = ref false
let uses_dl = ref false
(* the fixed sprites: the highest slot + 1 any draw writes *)
let fixed_top = ref 0

(* the input (SPEC §B4, the default controls): the runtime's bytes *)
let input_sym name = { sname = name; label = name; sty = U8; owner = ""; init = None; rom = [] }
let in_sym base k = input_sym (if k = 0 then base else Printf.sprintf "%s+%d" base k)

(* the records (SPEC §A3): their fields, in order *)
let records : (string, (string * ty) list) Hashtbl.t = Hashtbl.create 4

(* csv "f.csv" (SPEC §A4): the first line names the columns, # starts a
   comment line; each row as the record's fields, in their order: whole
   numbers, true/false, a colour by name, a fraction for fix *)
let load_csv line f fields =
  let path = if Filename.is_relative f then Filename.concat (Filename.dirname !Syntax.file) f else f in
  let text = try In_channel.with_open_bin path In_channel.input_all with Sys_error _ -> err line "%s: no such file" f in
  let lines = List.filter (fun l -> let t = String.trim l in t <> "" && t.[0] <> '#')
      (List.map (fun l -> if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l)
         (String.split_on_char '\n' text)) in
  let cells l = List.map String.trim (String.split_on_char ',' l) in
  match lines with
  | [] -> err line "%s: no lines" f
  | head :: rows ->
    let cols = cells head in
    List.iter (fun (fd, _) -> if not (List.mem fd cols) then err line "%s: no column %s" f fd) fields;
    List.iter (fun c -> if not (List.mem_assoc c fields) then err line "%s: the column %s is not a field (%s)" f c
                          (String.concat ", " (List.map fst fields))) cols;
    List.mapi (fun i row ->
        let vs = cells row in
        if List.length vs <> List.length cols then err line "%s: row %d has %d cells, not %d" f (i + 1) (List.length vs) (List.length cols);
        List.map (fun (fd, t) ->
            let v = List.nth vs (Option.get (List.find_index (( = ) fd) cols)) in
            match int_of_string_opt v, t with
            | Some n, _ -> VInt n
            | None, (Fix | UFix) when float_of_string_opt v <> None -> VFloat (float_of_string v)
            | None, Bool when v = "true" || v = "false" -> VBool (v = "true")
            | None, _ when List.mem_assoc v colours -> VInt (List.assoc v colours)
            | None, _ when v = "" -> VInt 0
            | None, _ when own_name line v <> None -> const_value (Option.get (own_name line v)) line
            | None, _ when own_name line (String.uppercase_ascii v) <> None ->
              const_value (Option.get (own_name line (String.uppercase_ascii v))) line
            | None, _ -> err line "%s: row %d, %s: %s is not a value (a number, a colour, a constant's name)" f (i + 1) fd v) fields) rows

(* ---------------------------------------------------------------- tiles and worlds *)

(* the world's flags (msxdsl's values, LIBRARY §L0) *)
let tile_flags = [ "solid", 1; "ladder", 2; "hazard", 4; "pickup", 8; "platform", 16 ]

type tileset = {
  ts_names : string list; ts_pat : int list; ts_col : int list;
  ts_map : int list;                    (* each cell of the picture: its tile (dedupe), from 0 *)
  ts_w : int; ts_h : int;               (* the picture's cells across and down *)
  ts_base : int;                        (* the first tile's number (at N; 128 the first) *)
  ts_reduce : bool;                     (* reduce: two colours a cell on the Spectrum, the others as the ink *)
  ts_flags : int array option;          (* flags csv: each tile's flags (msxdsl's Legend.from_csv) *)
  ts_block : int;                       (* 1, or 2 (block 16: a name is a 16x16 block, its four
                                           tiles top left, top right, bottom left, bottom right) *)
}
let tilesets : (string * tileset) list ref = ref []
let game_font : Syntax.font option ref = ref None   (* font T … (SPEC B1): the game's *)
(* music volume, sound … volume (SPEC B3): the players' attenuation
   assembled (SNDATT); without them the players as they were *)
let uses_volume = ref false
let uses_mixed = ref false                 (* an sfx … noise [ … ]: the player's SFXMIX *)
let uses_repeat = ref false                (* an sfx … repeat N: the player's SFXREP *)
let font_after_screen : (unit -> st list) ref = ref (fun () -> [])   (* its call after a screen statement *)
let tiles_at : string list ref = ref []     (* the tiles placed by at N (or shifted sheets): may share numbers *)

(* MSX2 palettes (SPEC B6): 16 entries of R, G, B 0..7, and of 0..255 (the
   file's, to match an image's pixels) *)
let palettes : (string * ((int * int * int) array * int array)) list ref = ref []
(* V9938 order: R << 4 | B, then G *)
let pal_bytes (p : (int * int * int) array) =
  List.concat_map (fun (r, g, b) -> [ (r lsl 4) lor b; g ]) (Array.to_list p)

(* image sheets for the bitmap screens (SPEC B1, msxdsl's Images, screen
   5): cells of w x h, left to right on 256-pixel lines, RLE line tokens in
   ROM (rt_img_load's), loaded at (page, y) *)
type image_info = { im_w : int; im_h : int; im_count : int; im_lines : int;
                    im_mode : int;                      (* 5 (4 bits a pixel) or 8 (a GRB332 byte) *)
                    im_chunks : (int * int * int * string * int) list; (* load: the first 128-byte line, how many, the byte offset in its table, the table's label, its bank *)
                    im_page : sym; im_y : sym; mutable im_bank : int;
                    im_names : string list }    (* names "a b …": IMG.name is a cell's number *)
(* bank auto (SPEC B9): its measuring build's banks start at auto_base *)
let auto_base = 32
let auto_top = ref 0                                       (* the measuring build: its banks up to here *)
let auto_assign : (string, int) Hashtbl.t option ref = ref None   (* a group's key: its bank (zt sets it) *)
let auto_groups : (string * int) list ref = ref []            (* the measuring build: a thing's key, its bank *)
(* the measuring build, Gen's: a proc's bank, its name, the banks of the
   const tables it names, the banks of the procs it calls, the interrupt's *)
let auto_refs : (int * string * int list * (int * string) list * bool) list ref = ref []
(* the measuring build's banks with an alignment (a scroller's data on a
   256-byte boundary): their padding changes with what goes before it *)
let auto_aligned : int list ref = ref []
(* megarom N: its size in KB (0: a plain ROM); the tables in its banks *)
let megarom = ref 0
let scc = ref false
(* game … strings 0 (the Spectrum 128's): the strings only banked code
   prints (through tr_0_, bank 0 mapped) kept in bank 0, not the home *)
let strings_bank0 = ref false
let banked : (int * string) list ref = ref []         (* bank, a table's label *)
(* the audio bank: the songs and effects with bank auto (their tables, a
   declaration's line), the others (name, line), the bank chosen *)
let audio : (sym * int) list ref = ref []
let audio_not : (string * int) list ref = ref []
let audio_bank = ref 0
let audio_labels : string list ref = ref []
let to_audio line n opts syms =
  match List.assoc_opt "bank" opts with
  | Some (Some { Syntax.e = Name "auto"; _ }) -> List.iter (fun s -> audio := (s, line) :: !audio) syms
  | Some _ -> err line "%s … bank: bank auto (the audio bank)" n
  | None -> audio_not := (n, line) :: !audio_not
(* a tiles' tables in a bank (read by code of that bank, as a const's) *)
let tile_tables : (string * int) list ref = ref []
(* tiles … data N (the 128K's): a tile set's tables in data bank N, its
   load through a trampoline that maps that bank (zt_tiles_load@N) *)
let tile_data : (string * int) list ref = ref []
let reserved_banks : int list ref = ref []             (* the banks the program names: no images there *)
let group_banks : (string * int) list ref = ref []     (* a sprite group's bank (MegaROM) *)
let bank_fill : (int * int) list ref = ref []
(* a MegaROM's bank with size bytes free (images, sprite groups): not one
   the program names *)
let alloc_bank line what size =
  let nb = !megarom / 16 in
  let rec find b =
    if b >= nb then err line "%s: no bank with %d bytes free (megarom %d)" what size !megarom
    else if List.mem b !reserved_banks then find (b + 1)
    else let used = try List.assoc b !bank_fill with Not_found -> 0 in
      if used + size <= 16384 then (bank_fill := (b, used + size) :: List.remove_assoc b !bank_fill; b) else find (b + 1) in
  find 2

let images : (string * image_info) list ref = ref []
(* game … cells (the MSX's, mynos-4zav.77): its screen 2 a bitmap with the
   Spectrum's cells (msxcell.asm): text, tiles, cls, color drawn there, the
   colours Spectrum's attributes (zx_amap, ZX_AT), turned into the
   TMS9918's as written; a game for the Spectrum first, whose own assembly
   reads them (Knossos) *)
let msx_cells = ref false
let msx_bank0 () = !megarom / 16 - 1

(* large sprites on the Spectrum (sprite S = … figure (w, h), SPEC B2,
   zxfig.asm, mynos-4zav.9): a sheet's frames in fig_frames, from its first;
   an actor that draws them, its slots *)
type fig = { fg_first : int; fg_frames : int; fg_w : int; fg_h : int; fg_mirrored : bool; fg_shifts : int }
let figs : (string * fig) list ref = ref []
let fig_frames : (int * int * int * string list * int * int * int) list ref = ref []   (* bytes a line, lines, copies (0: none), a mask and a picture byte each 8 pixels, the crop's place, its x mirrored (S.turn) *)
let fig_turn = ref false         (* S.turn(): zf_turn *)
let fig_runs = ref false         (* a sheet with runs: its lines in runs (ZF_RUNS) *)
let fig_clip = ref None          (* a sheet with clip N: x biased by 64 (left of the screen), clipped, N columns each side left alone (ZF_CLIP N) *)
let fig_spare : (int * int) option ref = ref None   (* the figures' bank with the most room, its next address: the isometric pictures' first *)
let fig_slots : (string * (int * int)) list ref = ref []  (* an actor's first slot, how many *)
let fig_tiles = ref false        (* backdrop tiles: the background from the screen's cells *)
let fig_copy = ref false         (* backdrop: a copy of the screen, in the first figure bank *)

(* the large sprites' banks (the 128K's 1, 3, 4, 6 the program does not
   name, from the last): the first holds the backdrop (a copy of the
   screen's 6144 bytes at 0xC000), then frames; the others frames from
   0xC000; each the shift tables at 0xED00 (16 pages: a byte shifted right
   s bits, page 0xED + 2s; the bits it pushes into the next, 0xEE + 2s), the
   interrupt's table above. The home: ZF_N, ZF_BBANK, zf_frames *)
(* the bytes the program puts in bank b itself (a screen's picture with
   data N, a table with bank N): the large sprites' frames and the
   isometric pictures given only the room they leave *)
let hand_bytes b =
  List.fold_left (fun a (bk, l) ->
      if bk <> b then a
      else a + Hashtbl.fold (fun _ (d, _) acc -> match d with
          | GRom s when s.label = l -> size s.sty
          | _ -> acc) globals 0) 0 (List.sort_uniq compare !banked)

(* the MSX's (figmsx.asm, mynos-3rsx.55): the frames by columns, each its
   first line with ink and how many to its last, in a MegaROM's banks;
   with S.turn() the mirrored ones too (the ROM is not turned in place) *)
let fig_layout_msx () =
  let nb = !megarom / 16 in
  if nb = 0 then err 0 "large sprites (figure … shifts 1 nomask) on the MSX: their frames go in a MegaROM's banks (game … megarom N)";
  let texts = Hashtbl.create 8 and seen = Hashtbl.create 64 and entries = Buffer.create 1024 in
  let rev v = List.fold_left (fun a k -> if v land (1 lsl k) <> 0 then a lor (1 lsl (7 - k)) else a) 0 (List.init 8 Fun.id) in
  List.iteri (fun k (wb, h, _, copies, x0, y0, xm) ->
      let d = List.hd copies in
      let at y c = Char.code d.[2 * (y * wb + c) + 1] in
      let sides = if !fig_turn then [ false; true ] else [ false ] in
      let bank, label = match Hashtbl.find_opt seen (wb, h, d) with
        | Some r -> r                              (* (a pose shown again: kept once) *)
        | None ->
          let cols = List.concat_map (fun turned ->
              List.init wb (fun c ->
                  let get y = if turned then rev (at y (wb - 1 - c)) else at y c in
                  match List.filter (fun y -> get y <> 0) (List.init h Fun.id) with
                  | [] -> 0, []
                  | y :: _ as l -> let last = List.fold_left max y l in y, List.init (last - y + 1) (fun i -> get (y + i)))) sides in
          let size = List.fold_left (fun a (_, l) -> a + 4 + List.length l) 0 cols in
          let bank = alloc_bank 0 "the large sprites' frames" size in
          let t = match Hashtbl.find_opt texts bank with Some t -> t | None -> let t = Buffer.create 16384 in Hashtbl.replace texts bank t; t in
          let label = Printf.sprintf "zf_fr_%d" k in
          Printf.bprintf t "%s:\n" label;
          List.iteri (fun i (y, l) -> Printf.bprintf t "    db %d,%d\n    dw %s\n" y (List.length l)
                         (if l = [] then "0" else Printf.sprintf "%s_%d" label i)) cols;
          List.iteri (fun i (_, l) -> if l <> [] then
                         Printf.bprintf t "%s_%d:\n    db %s\n" label i (String.concat "," (List.map string_of_int l))) cols;
          Hashtbl.replace seen (wb, h, d) (bank, label); (bank, label) in
      Printf.bprintf entries "    db %d\n    dw %s\n    db %d,%d,%d,%d,0\n" bank label wb x0 xm y0) !fig_frames;
  let slots = max 1 (List.fold_left (fun acc (_, (b, m)) -> max acc (b + m)) 0 !fig_slots) in
  Printf.sprintf "ZF_N equ %d\n%szf_frames:\n%s" slots
    (match !fig_clip with Some m -> Printf.sprintf "ZF_CLIP equ %d\n" m | None -> "") (Buffer.contents entries),
  Hashtbl.fold (fun b t acc -> (b, Buffer.contents t) :: acc) texts []

let fig_layout ~second_screen =
  if !figs = [] then "", []
  else if not (String.starts_with ~prefix:"zx" !build_target) then fig_layout_msx ()
  else begin
    let free = List.filter (fun b -> not (List.mem b !reserved_banks)) ((if second_screen then [] else [ 7 ]) @ [ 6; 4; 3; 1 ]) in
    (* the shift tables only for frames shifted as drawn (no shifts N):
       else the banks are the frames' up to the interrupt's table *)
    let tabled = List.exists (fun (_, _, sh, _, _, _, _) -> sh land 63 = 0) !fig_frames in
    let top = if tabled then 0xED00 else 0xFDFD in
    (* S.turn(): each figure bank begins with the table of the bits
       reversed (page 0xC0; the backdrop's bank, after its copy: 0xD8) *)
    let rev_table t =
      for row = 0 to 15 do
        Buffer.add_string t "    db ";
        Buffer.add_string t (String.concat "," (List.init 16 (fun i ->
            let v = 16 * row + i in
            string_of_int (List.fold_left (fun a k -> if v land (1 lsl k) <> 0 then a lor (1 lsl (7 - k)) else a) 0 (List.init 8 Fun.id)))));
        Buffer.add_char t '\n'
      done in
    (* the frames placed largest first, each into the first bank with
       room (first fit, decreasing): the banks filled close to full *)
    let banks = ref [] and used = Hashtbl.create 8 in
    let open_bank () = match List.filter (fun b -> not (List.mem_assoc b !banks)) free with
      | b :: _ ->
        let t = Buffer.create 16384 in
        let copy = !banks = [] && not !fig_tiles in
        if copy then Buffer.add_string t "zf_backdrop_area:\n    ds 6144, 0\n";
        if !fig_turn then rev_table t;
        banks := !banks @ [ (b, t) ];
        Hashtbl.replace used b ((if copy then 0xC000 + 6144 else 0xC000) + (if !fig_turn then 256 else 0) + hand_bytes b); b
      | [] -> err 0 "the large sprites' frames: no bank of the 128K left (1, 3, 4, 6, 7, less those the program names)" in
    let size_of (_, _, shf, copies, _, _, _) =
      let shifts = shf land 63 in
      List.fold_left (fun a c -> a + String.length c) (if shifts = 0 then 0 else 2 * shifts) copies in
    let frames = Array.of_list !fig_frames in
    (* a frame the same as one before it (its bytes, its width and lines,
       its copies, mask or not: a pose shown again) kept once, its entry
       the other's bytes; with S.turn(), flagged (byte 6's bit 1): those
       bytes mirrored as the first of them is turned, each its own crop *)
    let dup_of = Array.make (Array.length frames) (-1) and first = Hashtbl.create 64 in
    Array.iteri (fun k (wb, h, shf, copies, _, _, _) ->
        match Hashtbl.find_opt first (wb, h, shf, copies) with
        | Some j -> dup_of.(k) <- j
        | None -> Hashtbl.add first (wb, h, shf, copies) k) frames;
    let order = List.sort (fun i j -> compare (size_of frames.(j)) (size_of frames.(i)))
        (List.filter (fun k -> dup_of.(k) < 0) (List.init (Array.length frames) Fun.id)) in
    let bank_of = Array.make (Array.length frames) 0 in
    ignore (open_bank ());
    List.iter (fun k ->
        let (_, _, shf, copies, _, _, _) as fr = frames.(k) in
        let shifts = shf land 63 in
        let size = size_of fr in
        if size > top - 0xC000 then err 0 "a large sprite's frame of %d bytes: a bank holds %d" size (top - 0xC000);
        let b = match List.find_opt (fun (b, _) -> Hashtbl.find used b + size <= top) !banks with
          | Some (b, _) -> b
          | None -> open_bank () in
        Hashtbl.replace used b (Hashtbl.find used b + size);
        bank_of.(k) <- b;
        let t = List.assoc b !banks in
        Printf.bprintf t "zf_fr_%d:\n" k;
        if shifts > 0 then
          Printf.bprintf t "    dw %s\n" (String.concat "," (List.init shifts (fun c -> Printf.sprintf "zf_fr_%d_%d" k c)));
        List.iteri (fun c bytes ->
            if shifts > 0 then Printf.bprintf t "zf_fr_%d_%d:\n" k c;
            String.iteri (fun i ch ->
                if i mod 16 = 0 then Buffer.add_string t (if i = 0 then "    db " else "\n    db ") else Buffer.add_char t ',';
                Buffer.add_string t (string_of_int (Char.code ch))) bytes;
            Buffer.add_char t '\n') copies) order;
    let entries = Buffer.create 1024 in
    Array.iteri (fun k (wb, h, shf, _, x0, y0, xm) ->
        let j = if dup_of.(k) < 0 then k else dup_of.(k) in
        Printf.bprintf entries "    db %d\n    dw zf_fr_%d\n    db %d,%d,%d\n    db %d,%d\n    db %d,%d\n" bank_of.(j) j wb h (shf land 63)
          ((shf lsr 7) lor (if j <> k && !fig_turn then 2 else 0) lor (if shf land 64 <> 0 then 4 else 0)) xm x0 y0) frames;
    let tables = Buffer.create 4096 in
    for s = 0 to 7 do
      List.iter (fun f ->
          for row = 0 to 15 do
            Buffer.add_string tables "    db ";
            Buffer.add_string tables (String.concat "," (List.init 16 (fun i -> string_of_int (f (16 * row + i)))));
            Buffer.add_char tables '\n'
          done) [ (fun v -> v lsr s); (fun v -> if s = 0 then 0 else (v lsl (8 - s)) land 0xFF) ]
    done;
    let slots = max 1 (List.fold_left (fun acc (_, (b, m)) -> max acc (b + m)) 0 !fig_slots) in
    reserved_banks := List.sort_uniq compare (!reserved_banks @ List.map fst !banks);
    let home = Printf.sprintf "ZF_N equ %d\nZF_BBANK equ %d\n%s%szf_frames:\n%s" slots (fst (List.hd !banks))
        ((if !fig_tiles then "ZF_TILES equ 1\n" else "") ^ (match !fig_clip with Some m -> Printf.sprintf "ZF_CLIP equ %d\n" m | None -> ""))
        ((if !fig_turn then Printf.sprintf "ZF_TURN equ 1\nZF_REVP equ 0xC0\nZF_REVB equ 0x%02X\n" (if !fig_tiles then 0xC0 else 0xD8) else "")
         ^ (if !fig_runs then "ZF_RUNS equ 1\n" else ""))
        (Buffer.contents entries) in
    (* the bank with the most room left: the isometric pictures may go on
       there (not with the shift tables, at its top) *)
    fig_spare := (if tabled then None else
                    match List.sort (fun (_, a) (_, b) -> compare a b) (List.map (fun (b, _) -> b, Hashtbl.find used b) !banks) with
                    | (b, u) :: _ -> Some (b, u) | [] -> None);
    home, List.map (fun (b, t) ->
        b, if tabled then Printf.sprintf "%s    ASSERT $ <= 0xED00, \"bank %d: the large sprites' frames reach the shift tables\"\n    ds 0xED00 - $, 0\n%s"
             (Buffer.contents t) b (Buffer.contents tables)
        else Buffer.contents t) !banks
  end
let () = pal_lookup := (fun n -> Option.map fst (List.assoc_opt n !palettes))

(* Canvas (LIBRARY L9, MSX2): one a game, its pages in RAM *)
let canvas : (string * int) option ref = ref None    (* its name, its lines *)
(* ula.bank: the home must stay under 0xC000 *)
let ula_bank_used = ref false
(* the 128K's two screens from the game (ula.draw_to, a Canvas of 2
   pages): bank 7 at 0xC000 from the boot *)
let bank7 = ref false
(* screen bitmap256 (screen 8), text on the bitmap pages: the runtime's
   variants (SC78, SC678, TBX) *)
let sc8 = ref false
let tbtext = ref false
(* a Canvas on the Spectrum: its pages (1: screen 5 only, 2: 5 and 7) *)
let zx_canvas_pages = ref 0
let zc_front = hidden "zc_front" U8
let zc_back = hidden "zc_back" U8
let zc_posted = hidden "zc_posted" U8

(* a line of 128 bytes as rt_img_load's tokens: 0x00..0x7F n + 1 literal
   bytes, 0x80..0xFF a run of (c - 0x80) + 2 *)
(* w.load_tiles used: the game loads the world's tiles itself *)
let world_tiles_by_game = ref false
(* w.hero_step used: the game steps the hero's part of the world itself *)
let hero_step_by_game = ref false

let rle_line (l : int array) =
  let out = ref [] and i = ref 0 and n = Array.length l in
  let lit = ref [] in
  let flush () =
    if !lit <> [] then begin
      let ls = List.rev !lit in
      let rec chunks = function
        | [] -> ()
        | l -> let k = min 128 (List.length l) in
          out := List.rev_append (List.filteri (fun j _ -> j < k) l) ((k - 1) :: !out);
          chunks (List.filteri (fun j _ -> j >= k) l) in
      chunks ls; lit := []
    end in
  while !i < n do
    let v = l.(!i) and k = ref 1 in
    while !i + !k < n && l.(!i + !k) = v && !k < 129 do incr k done;
    if !k >= 2 then (flush (); out := v :: (0x80 + !k - 2) :: !out; i := !i + !k)
    else (lit := v :: !lit; incr i)
  done;
  flush ();
  List.rev !out
let tile_base = 128                     (* the font keeps 32..127 *)

type action =
  | APickup of Syntax.tok list                  (* its effects *)
  | AKey of string * Syntax.tok list            (* the counter, the effects *)
  | ADoor of string option * Syntax.tok list    (* opens with COUNTER, the effects *)
  | AExit of Syntax.tok list * Syntax.tok list  (* if C, the statement *)
  | ASwitch of int option * Syntax.tok list     (* becomes T (a tile, or a block's first), the effects *)

type world_info = {
  w_name : string;
  w_cols : int;                         (* rooms across *)
  w_rows : int;                         (* rooms down *)
  w_h : int;                            (* a room's rows of tiles *)
  w_top : int;                          (* the rows above it *)
  w_tiles : tileset;
  w_rooms : int array list;             (* each room's cells, tile numbers *)
  w_flags : int array;
  w_spawns : (int * (string * int * int * (string * int) list) list) list;   (* room: actor, x, y, fields *)
  w_actions : (int * action * int) list;   (* tile, its action (LIBRARY §L17), the legend's line *)
  w_gflags : (string * int) list;       (* every flag's bit: the library's, then the game's (32, 64, 128) *)
  w_anims : (int * int list * int) list;   (* a tile, its frames (tile numbers), frames a step *)
  w_onroom : (Syntax.tok list * int) option;   (* on room: a statement, after a room's spawns *)
  w_empty : int;
  w_after : int array;                  (* a tile taken becomes w_after.(tile): the empty tile,
                                           a block's quarter of the empty block, a switch's T *)
  w_block : int;                        (* 1, or 2: a world of 16x16 blocks *)
  w_once : int;                         (* the spawns once: their taken bits after the rooms' *)
  w_doors : (int * int) list list;      (* the doors: each its cells (room, cell), the door
                                           tiles connected, across the rooms' edges too *)
  w_hero : string option;               (* the actor '@' places: room changes follow it *)
  w_room : sym; w_taken : sym; w_cur : sym; w_rx : sym; w_ry : sym;
  w_scene : sym;                        (* the scene that started it: its update steps it *)
  w_ex : sym; w_ey : sym;               (* where the hero entered the room (respawn entry) *)
}
let worlds : (string * world_info) list ref = ref []

(* a scroller (LIBRARY L4, L5): Scroller cells over a map, 32 wide *)
type scroller = {
  s_name : string;
  s_cells : int array;                  (* the map's rows, 32 tile numbers each *)
  s_h : int;                            (* its rows *)
  s_rows : int;                         (* the view's *)
  s_top : int;                          (* the screen row of the view's first *)
  s_chunk : int;                        (* bytes of the table behind filled a frame *)
  s_tiles : tileset;
  s_flags : int array;
  s_hw : bool;                          (* Scroller hardware (MSX2, R#23, LIBRARY L7) *)
  s_x : bool;                           (* axis x: the map s_w columns wide, s_h = rows high *)
  s_w : int;
  s_rpf : int;                          (* axis x: rows filled a frame *)
  s_auto : (int * int) option;          (* auto d every n: step(d) each n frames *)
  s_follow : (string * int * int * int) option;   (* follow A margin (m0, m1) max n *)
  s_smooth : (int * int) option;        (* Scroller smooth: steps, the map's tile pairs *)
  s_far : (int * int * int list) option; (* parallax T / d: the far pair's pattern (block 0), log2 d, its 8 rolls *)
  s_stages : scroller list;             (* stages (M2, …): the other stages, laid out as this one, in banks s_bank + 1 … *)
  s_bank : int;                         (* bank N: the map, the flags and the routines there *)
  s_show_rows : int;                    (* show_rows N: show() writes N rows a frame (0: all at once) *)
  s_pfx : string;                       (* "" the first scroller, "b" a second (Scroller hardware): its runtime renamed *)
  s_row : (string * string * string * string) option;   (* a road (Scroller hardware(make_row, …)): the row proc's name, its argument's label, the buffer's label *)
}
(* a second Scroller hardware: its runtime's names (zh_*, ZH_*, its data's
   labels) with a b, a copy of the routines of its own *)
let rename_b t =
  let subs = [ "zh_", "zhb_"; "ZH_", "ZHB_"; "zr_ring", "zrb_ring"; "zs_map", "zsb_map"; "zw_flags", "zwb_flags";
               "zw_tile_pat", "zwb_tile_pat"; "zw_tile_col", "zwb_tile_col"; "zw_tile_len", "zwb_tile_len"; "zs_hudrows", "zsb_hudrows" ] in
  let b = Buffer.create (String.length t) and n = String.length t in
  let i = ref 0 in
  while !i < n do
    match List.find_opt (fun (a, _) -> let l = String.length a in !i + l <= n && String.sub t !i l = a) subs with
    | Some (a, r) -> Buffer.add_string b r; i := !i + String.length a
    | None -> Buffer.add_char b t.[!i]; incr i
  done;
  Buffer.contents b
let spre (s : scroller) n = if s.s_pfx = "" then n else rename_b n
let zs_auto_off = hidden "zs_auto_off" U8   (* view.stop: auto paused *)
let zs_moved = hidden "zs_moved" U8         (* the last automatic step's result *)
let zs_autot = hidden "zs_autot" U8
let zs_carry_i = hidden "zs_carry_i" U8
(* a draw's frame computed once, when its pattern and its colour (or its
   layers) both read it *)
let zt_draw_f = hidden "zt_draw_f" U8
let scrollers : scroller list ref = ref []

(* an isometric world (SPEC C14, mynos-ovtn.1): a room's size in cells,
   its colours, the blocks (224 bytes each: a line's 4 bytes, each its
   mask then its picture) and the rooms (their cells, layer by layer from
   the floor up, each layer by rows) *)
type iso_info = { i_x : int; i_y : int; i_z : int; i_attr : int; i_blocks : string list; i_rooms : string list;
                  i_flat : bool list;          (* a block flat: drawn before the objects *)
                  i_inset : int list;          (* a block's solid square that much inside its cell, each side (inset N) *)
                  i_faces : (int * int * string) list;   (* the painted blocks (after the others): their base, side (0 left, 1 right), face (12 lines of 2 bytes) *)
                  i_shifts : int;              (* its objects' shifted copies: 8, or 4 (each 2 pixels) *)
                  i_pics : (string * (int * int * int * int * int * string)) list;   (* bytes a line, lines, pixels, footprint, base, data *)
                  i_tops : (int * int) list;   (* each picture's top (top NAME LINE): its number and the line it starts at; 255 none *)
                  i_top : int;                 (* top N: the room's top line (-1: in the middle) *)
                  i_once : bool;               (* once: each picture stored once (a mask of its own, 1 opaque), shifted and mirrored as drawn *)
                  i_mirror : int list;         (* once: each picture stored once (-1), the mirror of one (its number), or in shifted copies (-2) *)
                  i_flip : int list;           (* flip: a figure in two parts' mirror, its picture's copies flipped as composed (its number); -1 none *)
                  i_dark : bool }              (* dark: a room drawn in zi_attr's colours, not ZI_ATTR's (the game's dark rooms) *)
                  (* the objects' pictures: name, (bytes a line, lines, pixels, footprint, 8 shifted copies) *)
let iso_worlds : (string * iso_info) list ref = ref []
let iso_built = ref false                     (* W.set, W.clear: a room the game builds (draw(255)) *)

(* where a room is shown: its blocks' columns from ZI_OXB (bytes), its
   lines from ZI_OY, the room centred on the screen *)
let iso_oxb i = 16 - (i.i_x - i.i_y)
(* the room's top line: top N, else in the middle of the screen *)
let iso_oy i = (if i.i_top >= 0 then i.i_top else (192 - (8 * (i.i_x + i.i_y) + 12 * i.i_z)) / 2) + 12 * i.i_z

(* the 128K: the objects' pictures in banks (the 128K's data banks the
   program, the large sprites and the songs leave), each picture whole in
   one; zi_robjs maps its bank as it draws it (mynos-4zav.3). The table
   stays in the home: its eighth byte the picture's bank, 255 the home *)
let iso_banks : (int * Buffer.t) list ref = ref []
(* the painted blocks face_at reaches (their block numbers; None: all): on
   the MSX their faces in RAM, the game paints them (Knossos's signs) *)
let iso_face_ram : int list option ref = ref (Some [])
(* a painted block's face index k the same bytes as an earlier one's: that one *)
let iso_face_canon (i : iso_info) k =
  let (_, _, d) = List.nth i.i_faces k in
  match List.find_index (fun (_, _, d') -> d' = d) i.i_faces with Some j -> j | None -> k
(* face k (its canonical one) in RAM on the MSX *)
let iso_face_in_ram (i : iso_info) k =
  not (String.starts_with ~prefix:"zx" !build_target)
  && (let c = iso_face_canon i k and nb = List.length i.i_blocks in
      match !iso_face_ram with
      | None -> true
      | Some l -> List.exists (fun b -> b > nb && iso_face_canon i (b - nb - 1) = c) l)
let iso_face_globals () =
  List.concat_map (fun (_, i) ->
      List.concat (List.mapi (fun k (_, _, d) ->
          if iso_face_canon i k = k && iso_face_in_ram i k then
            [ { sname = Printf.sprintf "zi_face_%d" k; label = Printf.sprintf "zi_face_%d" k; sty = Arr (U8, String.length d); owner = "";
                init = Some (VList (List.init (String.length d) (fun n -> VInt (Char.code d.[n])))); rom = [] } ]
          else []) i.i_faces)) !iso_worlds
(* zi_comp's buffer (a figure in two parts composed): the largest whole;
   flip: 2 more, a pair of nothing after a figure drawn from its second
   pair. On the Spectrum after the pictures, on the MSX in RAM (iso_cbuf) *)
let iso_cbuf_size i =
  let most = List.fold_left2 (fun m (t, _) (_, (wb, h, _, _, _, _)) -> if t = 255 then m else max m (wb * h * 2)) 0 i.i_tops i.i_pics in
  most + (if List.exists (fun k -> k >= 0) i.i_flip then 2 else 0)
let iso_cbuf () =
  if String.starts_with ~prefix:"zx" !build_target then []
  else List.filter_map (fun (_, i) ->
      if List.exists (fun (t, _) -> t <> 255) i.i_tops then
        Some { sname = "zi_cbuf"; label = "zi_cbuf"; sty = Arr (U8, iso_cbuf_size i); owner = ""; init = None; rom = [] }
      else None) !iso_worlds
let iso_blk_bank : int option ref = ref None     (* the blocks' pictures' bank (the 128K) *)
let iso_rom (_, i) =
  let b = Buffer.create 8192 in
  let bytes_to b s =
    String.iteri (fun k c ->
        Buffer.add_string b (if k mod 16 = 0 then "    db " else ",");
        Buffer.add_string b (string_of_int (Char.code c));
        if k mod 16 = 15 || k = String.length s - 1 then Buffer.add_char b '\n') s in
  let bytes = bytes_to b in
  (* (the MSX: the objects' pictures in a MegaROM's banks, 2 on, each
     whole in one at 0x8000; the blocks' in the home, as before) *)
  let msxb = not (String.starts_with ~prefix:"zx" !build_target) && !megarom > 0 in
  let zxb = !build_target = "zx128" in
  let banked = zxb || msxb in
  (* (the large sprites' bank with room first: the pictures after its frames) *)
  let cur = ref (match !fig_spare with
      | Some (bk, u) when zxb ->
        fig_spare := None;
        if not (List.mem_assoc bk !iso_banks) then iso_banks := !iso_banks @ [ (bk, Buffer.create 16384) ];
        Some (bk, u - 0xC000)
      | _ -> None) in
  (* each bank's bytes so far, the pictures' and the program's *)
  let used_in = Hashtbl.create 8 in
  (match !cur with Some (bk, u) -> Hashtbl.replace used_in bk u | None -> ());
  let place size =
    if not banked then 255
    else if msxb then begin
      let bk = alloc_bank 0 "an isometric picture" size in
      if not (List.mem_assoc bk !iso_banks) then iso_banks := !iso_banks @ [ (bk, Buffer.create 16384) ];
      bk
    end else begin
      let fits = match !cur with Some (bk, used) when used + size <= 0xFDFD - 0xC000 -> Some bk | _ -> None in
      (* (in the audio bank, a bank filled before it first, if it has
         room: the songs, effects and players go in the audio bank after
         the pictures, uncounted here; mynos-4zav.53, Knossos's scream) *)
      let earlier = match fits with
        | Some bk when bk = !audio_bank ->
          List.find_opt (fun (b, _) -> b <> bk && Hashtbl.mem used_in b && Hashtbl.find used_in b + size <= 0xFDFD - 0xC000) !iso_banks
        | _ -> None in
      match earlier, fits with
      | Some (b, _), _ -> Hashtbl.replace used_in b (Hashtbl.find used_in b + size); b
      | None, Some bk -> cur := Some (bk, snd (Option.get !cur) + size); Hashtbl.replace used_in bk (snd (Option.get !cur)); bk
      | None, None ->
        (* the audio bank last: its songs, effects and players go after
           the pictures there, so the others are filled first *)
        let free = List.filter (fun bk -> not (List.mem bk !reserved_banks) && hand_bytes bk + size <= 0xFDFD - 0xC000)
                     ((if !bank7 then [] else [ 7 ]) @ [ 1; 3; 4; 6 ])
                   |> List.sort (fun a b -> compare (a = !audio_bank, a) (b = !audio_bank, b)) in
        (match free with
         | bk :: _ ->
           if size > 0xFDFD - 0xC000 then err 0 "an isometric picture of %d bytes: a bank holds %d" size (0xFDFD - 0xC000);
           reserved_banks := bk :: !reserved_banks;
           iso_banks := !iso_banks @ [ (bk, Buffer.create 16384) ];
           cur := Some (bk, hand_bytes bk + size); Hashtbl.replace used_in bk (hand_bytes bk + size); bk
         | [] -> err 0 "the isometric pictures: no bank of the 128K left (1, 3, 4, 6, 7, less those the program, the large sprites and the songs take)")
    end in
  (* the blocks' pictures: on the 128K in a bank (ZI_BLKB, mapped as they
     are drawn: zi_block, zi_rect), the home's room kept *)
  (* (the MSX: in a MegaROM's bank too, zi_blk mapping it as it draws a
     block: the home's 32 KB kept, mynos-4zav.77) *)
  (if zxb || msxb then begin
     let bk = place (224 * List.length i.i_blocks) in
     iso_blk_bank := Some bk;
     let out = List.assoc bk !iso_banks in
     Buffer.add_string out "zi_blocks:\n";
     List.iter (bytes_to out) i.i_blocks
   end else begin
     Buffer.add_string b "zi_blocks:\n";
     List.iter bytes i.i_blocks
   end);
  (* the MSX's compositor (isomsx.asm): each block's lines with something
     in them (not a mask of ones and nothing over it): the first, how many,
     their bytes *)
  if not (String.starts_with ~prefix:"zx" !build_target) then begin
    Buffer.add_string b "zi_btrim:\n";
    List.iteri (fun k d ->
        let full = List.filter (fun r -> String.sub d (8 * r) 8 <> "\255\000\255\000\255\000\255\000") (List.init 28 Fun.id) in
        let r0, n = match full with [] -> 0, 0 | r :: _ -> r, List.nth full (List.length full - 1) - r + 1 in
        Buffer.add_string b (Printf.sprintf "    db %d,%d\n    dw zi_blocks+%d\n" r0 n ((224 * k) + (8 * r0)))) i.i_blocks
  end;
  (* once: the shift tables (zi_srow's), page-aligned: on the 128K in
     the bank of the pictures stored once (mapped as they are drawn), else
     in the home *)
  let shift_tables out =
    Buffer.add_string out "    ds (256 - ($ & 255)) & 255, 0\nzi_shtab:\n";
    let page f = bytes_to out (String.init 256 (fun v -> Char.chr (f v land 255))) in
    List.iter (fun sh -> page (fun v -> v lsr sh); page (fun v -> v lsl (8 - sh))) [ 2; 4; 6 ];
    page (fun v -> List.fold_left (fun a k -> if v land (1 lsl k) <> 0 then a lor (1 lsl (7 - k)) else a) 0 (List.init 8 Fun.id)) in
  let once_ks = List.filteri (fun k _ -> List.nth i.i_mirror k = -1) i.i_pics in
  if i.i_once && not (banked && once_ks <> []) then shift_tables b;
  (* the painted blocks: each its base, its side, its face's 24 bytes *)
  if i.i_faces <> [] then begin
    Buffer.add_string b "zi_faces:\n";
    List.iteri (fun k (base, side, _) -> Buffer.add_string b (Printf.sprintf "    db %d,%d\n    dw zi_face_%d\n" base side k)) i.i_faces;
    (* (a face the same as one before it: its bytes, shared) *)
    List.iteri (fun k (_, _, d) ->
        match List.find_index (fun (_, _, d') -> d' = d) i.i_faces with
        | Some j when j < k -> Buffer.add_string b (Printf.sprintf "zi_face_%d equ zi_face_%d\n" k j)
        | _ when iso_face_in_ram i k -> ()          (* (the MSX: in RAM, iso_face_globals) *)
        | _ -> Buffer.add_string b (Printf.sprintf "zi_face_%d:\n" k); bytes d) i.i_faces
  end;
  (* each block's flags: bit 0 flat, bits 1 to 3 its inset *)
  Buffer.add_string b (Printf.sprintf "zi_bflags:\n    db 0%s\n"
                         (String.concat "" (List.map2 (fun f k -> Printf.sprintf ",%d" ((if f then 1 else 0) lor (k lsl 1))) i.i_flat i.i_inset)));
  (* (the MSX's zi_draw goes through zi_rect, which names zi_pics) *)
  if i.i_pics = [] && not (String.starts_with ~prefix:"zx" !build_target) then Buffer.add_string b "zi_pics:\n";
  if i.i_pics <> [] then begin
    Buffer.add_string b "zi_pics:\n";
    (* (once: a mirror's entry its picture's, its width's top bit set) *)
    let mir k = List.nth i.i_mirror k in
    let flp k = List.nth i.i_flip k in
    (* (the pictures stored once in one bank, with the shift tables) *)
    let once_bank = if banked && once_ks <> [] then
        Some (place (List.fold_left (fun a (_, (_, _, _, _, _, d)) -> a + String.length d) (7 * 256 + 255) once_ks))
      else None in
    (* (flip: a picture with mirrors flipped from it, its state the byte
       before its data: 0 as drawn, 1 flipped, Knight Lore's way) *)
    let flipped_from k = List.exists (fun j -> j = k) i.i_flip in
    let banks0 = List.mapi (fun k (_, (_, _, _, _, _, d)) ->
        if mir k >= 0 || flp k >= 0 then 0
        else match once_bank with Some bk when mir k = -1 -> bk | _ -> place (String.length d + (if flipped_from k then 1 else 0))) i.i_pics in
    let banks = List.mapi (fun k bk -> if mir k >= 0 then List.nth banks0 (mir k) else if flp k >= 0 then List.nth banks0 (flp k) else bk) banks0 in
    (* (its width's bit 6: stored once; bit 7: flipped) *)
    List.iteri (fun k (_, (wb, h, w, f, base, _)) ->
        let src = if mir k >= 0 then mir k else if flp k >= 0 then flp k else k in
        (* (flipped: bit 7 alone, its picture's copies) *)
        let w' = w lor (if mir k >= -1 then 64 else 0) lor (if mir k >= 0 || flp k >= 0 then 128 else 0) in
        Buffer.add_string b (Printf.sprintf "    dw zi_pic_%d\n    db %d,%d,%d,%d,%d,%d\n" src wb h w' f base (List.nth banks k))) i.i_pics;
    List.iteri (fun k (_, (_, _, _, _, _, d)) ->
        if mir k < 0 && flp k < 0 then begin
          let bk = List.nth banks k in
          let out = if bk = 255 then b else List.assoc bk !iso_banks in
          if flipped_from k then Buffer.add_string out "    db 0\n";
          Buffer.add_string out (Printf.sprintf "zi_pic_%d:\n" k); bytes_to out d
        end) i.i_pics;
    (match once_bank with Some bk -> shift_tables (List.assoc bk !iso_banks) | None -> ());
    (* (flip: the shift tables' bank, mapped as a figure is flipped) *)
    if List.exists (fun k -> k >= 0) i.i_flip then
      Buffer.add_string b (Printf.sprintf "ZI_SHB equ %d\n" (match once_bank with Some bk -> bk | None -> 0));
    if List.exists (fun (t, _) -> t <> 255) i.i_tops then begin
      Buffer.add_string b "zi_tops:\n";
      (* (a flipped one's top: its top's picture, flipped with it) *)
      List.iteri (fun j (t, k) ->
          let t = if t <> 255 && flp j >= 0 && flp t >= 0 then flp t else t in
          Buffer.add_string b (Printf.sprintf "    db %d,%d\n" t k)) i.i_tops;
      (* zi_comp's buffer: the largest whole (the MSX's in RAM: iso_cbuf) *)
      if String.starts_with ~prefix:"zx" !build_target then
        Buffer.add_string b (Printf.sprintf "zi_cbuf:\n    ds %d\n" (iso_cbuf_size i))
    end
  end;
  Buffer.add_string b "zi_rooms_addr:\n";
  List.iteri (fun k _ -> Buffer.add_string b (Printf.sprintf "    dw zi_room_%d\n" k)) i.i_rooms;
  List.iteri (fun k r -> Buffer.add_string b (Printf.sprintf "zi_room_%d:\n" k); bytes r) i.i_rooms;
  Buffer.contents b
(* a Scroller cells (or smooth) on the MSX2: its second name table in the
   second pattern bank, the screen in one bank while it is shown (zs_onebank,
   zs_leave at a change of scene, rt_vcopy3 leaving bank 1 alone) *)
let onebank () = !build_target = "msx2" && List.exists (fun s -> not s.s_hw) !scrollers
let is_scroller n = List.exists (fun s -> s.s_name = n) !scrollers

let buildable = [ "msx1"; "msx2"; "zx48"; "zx128" ]
(* sprites clash, mono or masked (the ZX's: SPEC §B2) *)
let sprite_mode = ref "mono"
(* sprites masked with beeps: the effects' frame after the flush, not in
   the frame interrupt (the flush's clock starts at the interrupt) *)
let beep_after_flush = ref false
let no_music = ref false               (* music none on this machine *)
let beeper_songs : string list ref = ref []   (* the 48K's songs (Mml.beeper_song, zx.asm's zbs_halt) *)
let is_zx48 () = !build_target = "zx48"
let world_procs : (string, proc) Hashtbl.t = Hashtbl.create 8   (* "level.start" -> its procedure *)

let read_rel line path =
  let path = if Filename.is_relative path then Filename.concat (Filename.dirname !Syntax.file) path else path in
  try In_channel.with_open_bin path In_channel.input_all with Sys_error m -> err line "%s" m

(* tiles from text: 8 x 8 frames side by side; on a row two colours at most
   (the TMS9918's: ink and paper), '.' the paper when it is there *)
(* tiles from a PNG (msxdsl's Tiles.from_png): 8 x 8 cells row by row, two
   colours a row of 8; bg C the background wherever a cell has it *)
(* the column "name" of a CSV, in the order of its rows *)
let csv_names line f =
  let text = read_rel line f in
  let lines = List.filter (fun l -> let t = String.trim l in t <> "" && t.[0] <> '#')
      (List.map String.trim (String.split_on_char '\n' text)) in
  match lines with
  | [] -> err line "%s: no lines" f
  | head :: rows ->
    let cols = List.map String.trim (String.split_on_char ',' head) in
    let k = match List.find_index (( = ) "name") cols with
      | Some k -> k | None -> err line "%s: no column name" f in
    List.map (fun r -> match List.nth_opt (List.map String.trim (String.split_on_char ',' r)) k with
        | Some v -> v | None -> err line "%s: a row without a name" f) rows

(* reduce: the Spectrum's cells (two colours each); on the MSX it does
   nothing (a source for every machine may carry it) *)
let reduce_ok _line opts = List.mem_assoc "reduce" opts

(* flags {name: solid | rough, …}: each tile's flags by its name (Lib's
   flag_bits: the game's own flags bits 5-7, in the order they appear) *)
let flags_named line names opts =
  match List.assoc_opt "flags" opts with
  | Some (Some { Syntax.e = Dict kv; _ }) ->
    let _, named = Lib.flag_bits line kv in
    let a = Array.make (List.length names) 0 in
    List.iter (fun (n, v) -> match List.find_index (( = ) n) names with
        | Some i -> a.(i) <- v
        | None -> err line "flags {%s: …}: the sheet has no tile %s" n n) named;
    Some a
  | _ -> None

let load_tiles_png line path opts =
  let opt k = match List.assoc_opt k opts with Some (Some e) -> Some (eval [] e) | _ -> None in
  List.iter (fun (k, _) -> if not (List.mem k [ "names"; "bg"; "count"; "dedupe"; "at"; "reduce"; "palette"; "flags" ]) then err line "tiles = png … %s?" k) opts;
  let bg = Option.map (int_of line) (opt "bg") and count = Option.map (int_of line) (opt "count") in
  let im = try Pic.read_png path (read_rel line path) with Pic.Error m -> err line "%s" m in
  (* palette P: an MSX2 palette's colours (msxdsl's Tiles.from_png(palette=)) *)
  let custom = match List.assoc_opt "palette" opts with
    | Some (Some { Syntax.e = Name p; _ }) ->
      (match List.assoc_opt p !palettes with
       | Some (_, rgb) -> Some (Array.map (fun c -> (c lsr 16) land 255, (c lsr 8) land 255, c land 255) rgb)
       | None -> err line "%s is not a palette" p)
    | Some _ -> err line "tiles … palette P"
    | None -> None in
  Pic.custom := custom;
  let n, pat, col = Fun.protect ~finally:(fun () -> Pic.custom := None) @@ fun () ->
    try Pic.tiles ~name:path ?bg ?count im
    with Pic.Error m -> err line "%s" m in
  (* flags csv "f.csv": the column flags, a tile a row (msxdsl's Legend.from_csv) *)
  let flags_csv = match List.assoc_opt "flags" opts with
    | Some (Some { Syntax.e = Call ({ e = Name "csv"; _ }, [ Pos { e = Str f; _ } ]); _ }) ->
      let rows = String.split_on_char '\n' (read_rel line f) |> List.map String.trim
                 |> List.filter (fun l -> l <> "" && l.[0] <> '#') in
      let head = List.map String.trim (String.split_on_char ',' (List.hd rows)) in
      let col = match List.find_index (( = ) "flags") head with Some i -> i | None -> err line "%s: no column flags" f in
      Some (Array.of_list (List.map (fun l ->
          let vs = String.split_on_char ',' l in
          match int_of_string_opt (String.trim (List.nth vs col)) with Some v -> v | None -> err line "%s: flags %s" f l) (List.tl rows)))
    | Some (Some { Syntax.e = Dict _; _ }) -> None          (* by name: below *)
    | Some _ -> err line "tiles … flags csv \"FILE\", or flags {name: flag | flag, …}"
    | None -> None in
  (* dedupe (msxdsl's): equal cells (pattern and colours) are one tile;
     the map gives each cell's *)
  let cells l = List.init n (fun k -> List.filteri (fun i _ -> i / 8 = k) l) in
  let n, pat, col, map =
    if List.mem_assoc "dedupe" opts then begin
      let seen = Hashtbl.create 64 and tp = ref [] and tc = ref [] and m = ref [] and k = ref 0 in
      List.iter2 (fun p c ->
          match Hashtbl.find_opt seen (p, c) with
          | Some i -> m := i :: !m
          | None -> Hashtbl.add seen (p, c) !k; m := !k :: !m; incr k; tp := p :: !tp; tc := c :: !tc)
        (cells pat) (cells col);
      !k, List.concat (List.rev !tp), List.concat (List.rev !tc), List.rev !m
    end else n, pat, col, List.init n Fun.id in
  let names = match List.assoc_opt "names" opts with
    | Some (Some { Syntax.e = Str s; _ }) -> List.filter (( <> ) "") (String.split_on_char ' ' s)
    | Some (Some { Syntax.e = Call ({ e = Name "csv"; _ }, [ Pos { e = Str f; _ } ]); _ }) ->
      (* a CSV of the tiles' names: its column "name", in the order of its rows *)
      csv_names line f
    | Some _ -> err line "names \"a b c\", or names csv \"FILE\""
    | None -> List.init n (Printf.sprintf "t%d") in
  if List.length names > n then err line "%d names for %d tiles" (List.length names) n;
  let names = names @ List.init (n - List.length names) (fun i -> Printf.sprintf "t%d" (List.length names + i)) in
  let flags_csv = match flags_csv with Some f -> Some f | None -> flags_named line names opts in
  { ts_names = names; ts_pat = pat; ts_col = col; ts_map = map; ts_w = im.w / 8; ts_h = im.h / 8; ts_base = tile_base;
    ts_reduce = reduce_ok line opts; ts_flags = flags_csv; ts_block = 1 }

let load_tiles line kind path opts =
  if kind = "png" then load_tiles_png line path opts else begin
  if kind <> "txt" then err line "tiles = %s: txt or png" kind;
  (* (LIBRARY L26: '.' is colour 1, the map is the identity: not read) *)
  List.iter (fun k -> if List.mem_assoc k opts then err line "tiles = txt … %s: not yet (png tiles take dedupe)" k) [ "paper"; "dedupe"; "mirror" ];
  let rows = String.split_on_char '\n' (read_rel line path) in
  let frames = art_frames line rows in
  (* block 16 (msxdsl's World blocks): a frame is a 16x16 block, its four
     tiles top left, top right, bottom left, bottom right; a name names
     the block, its tiles NAME, NAME/1, NAME/2, NAME/3 *)
  let block = match List.assoc_opt "block" opts with
    | Some (Some e) -> (match int_of line (eval [] e) with 8 -> 1 | 16 -> 2 | b -> err line "tiles … block %d: 8 or 16" b)
    | Some None -> err line "tiles … block 16"
    | None -> 1 in
  let names = match List.assoc_opt "names" opts with
    | Some (Some { Syntax.e = Str n; _ }) -> List.filter (( <> ) "") (String.split_on_char ' ' n)
    | Some _ -> err line "names \"a b c\""
    | None -> List.mapi (fun i _ -> Printf.sprintf "t%d" i) frames in
  if List.length names <> List.length frames then err line "%d names for %d %s" (List.length names) (List.length frames) (if block = 2 then "blocks" else "tiles");
  let frames, names =
    if block = 1 then frames, names
    else
      List.concat_map (fun f ->
          if List.length f > 16 || List.exists (fun r -> String.length r > 16) f then err line "a block is 16 x 16";
          let row r = match List.nth_opt f r with Some x -> x ^ String.make (max 0 (16 - String.length x)) '.' | None -> String.make 16 '.' in
          List.map (fun (r0, c0) -> List.init 8 (fun r -> String.sub (row (r0 + r)) c0 8)) [ (0, 0); (0, 8); (8, 0); (8, 8) ]) frames,
      List.concat_map (fun n -> [ n; n ^ "/1"; n ^ "/2"; n ^ "/3" ]) names in
  let palette = match List.assoc_opt "palette" opts with
    | Some (Some { Syntax.e = Dict kv; _ }) ->
      List.map (fun (k, v) -> (match eval [] k with VInt c -> Char.chr c | _ -> err line "palette {'c': colour}"),
                              int_of line (eval [] v)) kv
    | Some _ -> err line "palette {'c': colour, …}"
    | None -> [] in
  let colour c = match List.assoc_opt c palette with
    | Some v -> v | None -> if c = '.' then 1 else err line "the colour of '%c' is not in the palette" c in
  let pat = ref [] and col = ref [] in
  List.iter (fun rows ->
      if List.length rows > 8 then err line "a tile is 8 x 8";
      for r = 0 to 7 do
        let row = match List.nth_opt rows r with Some x -> x | None -> "" in
        let row = row ^ String.make (max 0 (8 - String.length row)) '.' in
        let chars = List.sort_uniq compare (List.init 8 (fun i -> row.[i])) in
        (* a row of one colour is all paper (the ink black): on the
           Spectrum a sprite ORs its pixels with the ink, and shows on it *)
        let ink, paper = match chars with
          | [ c ] when c = '.' -> c, c
          | [ c ] -> '.', c
          | [ a; b ] -> if a = '.' then b, a else if b = '.' then a, b else a, b
          | _ -> err line "a tile row has %d colours: the TMS9918 has two a row of 8" (List.length chars) in
        let bits = List.fold_left (fun acc i -> (acc lsl 1) lor (if row.[i] = ink && ink <> paper then 1 else 0)) 0 (List.init 8 Fun.id) in
        pat := bits :: !pat;
        col := ((colour ink lsl 4) lor colour paper) :: !col
      done) frames;
  let n = List.length frames in
  { ts_names = names; ts_pat = List.rev !pat; ts_col = List.rev !col; ts_map = List.init n Fun.id; ts_w = n; ts_h = 1;
    ts_base = tile_base; ts_reduce = reduce_ok line opts; ts_flags = flags_named line names opts; ts_block = block }
  end

(* ---------------------------------------------------------------- typing procedures *)

type scope = {
  proc : proc;
  mutable vars : (string * sym) list;
  loop_depth : int;
  actor : actor_info option;
  cenv : (string * value ref) list;     (* the actor's constants *)
}

let mk k t = { k; t }

(* the declared type of a scalar const (const C: ufix = …) *)
let const_types : (string, ty) Hashtbl.t = Hashtbl.create 32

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
  (* a constant into t as the cast would make it in the game (wrapped) *)
  let wrap n = match t with
    | U8 -> n land 0xFF | I8 -> ((n land 0xFF) lxor 0x80) - 0x80
    | U16 | UFix -> n land 0xFFFF | I16 | Fix -> ((n land 0xFFFF) lxor 0x8000) - 0x8000
    | _ -> n in
  let num = function U8 | I8 | U16 | I16 -> true | _ -> false in
  if e.t = t then e
  else match e.k with
    | K n when not (is_fix t) && not (is_fix e.t) ->
      let lo, hi = range t in
      if n < lo || n > hi then err line "%d does not fit a %s" n (show_ty t);
      mk (K n) t
    (* folded at build time (ufix(208) a constant 0xD000, not a cast in
       the game): an integer to 8.8, 8.8 to an integer rounding down, fix
       and ufix the same raw bits *)
    | K n when is_fix t && num e.t -> mk (K (wrap (n * 256))) t
    | K n when num t && is_fix e.t -> mk (K (wrap (n asr 8))) t
    | K n when is_fix t && is_fix e.t -> mk (K (wrap n)) t
    | _ -> mk (Cast e) t

let rec is_const_expr (e : Syntax.expr) (sc : scope) =
  match e.e with
  | Int _ | Fix _ | Str _ | Bool _ -> true
  | Name n when List.mem_assoc n sc.cenv && not (List.mem_assoc n sc.vars) -> true
  | Name n ->
    not (List.mem_assoc n sc.vars)
    && (match sc.actor with Some a -> not (List.mem_assoc n a.afields) | None -> true)
    && (match Hashtbl.find_opt globals n with
        | Some (GConst _, _) -> true
        | None -> List.mem_assoc n builtin_consts || List.mem_assoc n colours || n = "hz"
        | _ -> false)
  | Unop (_, a) -> is_const_expr a sc
  | Binop (_, a, b) -> is_const_expr a sc && is_const_expr b sc
  | Compare (a, l) -> is_const_expr a sc && List.for_all (fun (_, b) -> is_const_expr b sc) l
  | Cond (c, a, b) -> is_const_expr c sc && is_const_expr a sc && is_const_expr b sc
  | Call ({ e = Name f; _ }, args) ->
    (match Hashtbl.find_opt globals f with
     | Some (GFn _, _) -> true
     | None -> List.mem f [ "round"; "floor"; "ceil"; "sin"; "cos"; "sqrt"; "atan2"; "len"; "attr"; "codes" ]
               && List.for_all (function Pos a | Named (_, a) -> is_const_expr a sc) args
     | _ -> false)
    && List.for_all (function Pos a | Named (_, a) -> is_const_expr a sc) args
  | _ -> false

let elem_ty s = match s.sty with Arr (t, _) | Rom (t, _) -> t | t -> t

let self_ex sc line =
  match sc.actor, List.assoc_opt "self" sc.vars with
  | Some a, Some _ when a.single -> mk (K 0) U8      (* a singleton's slot: its fields at fixed addresses *)
  | _, Some s -> mk (V s) U8
  | _, None -> err line "self: only in an actor's method"

let actor_named n = List.assoc_opt n !actors
let singleton_named n =
  List.find_map (fun (_, a) -> if a.single && String.uncapitalize_ascii a.an = n then Some a else None) !actors

let lookup sc line n =
  match List.assoc_opt n sc.vars with
  | Some s -> `Sym s
  | None ->
    match (match sc.actor with Some a -> List.assoc_opt n a.afields | None -> None) with
    | Some s -> `Field s
    | None ->
    match (match sc.actor with Some a -> List.assoc_opt n a.amethods | None -> None) with
    | Some p -> `Method p
    | None ->
    match actor_named n with
    | Some a -> `Actor a
    | None ->
    match Hashtbl.find_opt globals n with
    | Some (GVar s, _) -> `Sym s
    | Some (GRom s, _) -> `Rom s
    | Some (GProc p, _) -> `Proc p
    | Some (GConst _, _) -> `Const
    | Some (GFn _, _) -> `Fn
    | None ->
      if n = "ticks" then `Ticks
      else if List.mem_assoc n builtin_consts || List.mem_assoc n colours || n = "hz" then `Const
      else err line "%s is not defined" n

let lookup_opt sc n = try Some (lookup sc 0 n) with Syntax.Error _ -> None

let fresh_sym owner name t =
  { sname = name; label = Printf.sprintf "l_%s_%s" owner name; sty = t; owner; init = None; rom = [] }

(* the generated procedures (SPEC §A7): spawn A(...), hits B *)
(* an actor's bank: its methods' (0: the home) *)
let actor_bank a = List.fold_left (fun b (_, (p : proc)) -> if b = 0 then p.pbank else b) 0 a.amethods

let new_helper name ret params locals body =
  let p = { pname = name; plabel = "p_" ^ name; params; ret; locals; body; inline = false;
            budget = None; decl = None; pline = 0; calls = []; pbank = 0 } in
  helpers := p :: !helpers; p

(* the pixels a step of a horizontal scroller moves: 8, or 8 / steps on
   a smooth map *)
let hx_px (s : scroller) = match s.s_smooth with Some (st, _) -> 8 / st | None -> 8

(* a field as a pixel: a ufix's whole part, a u8 as it is *)
let pixel s slot =
  let v = mk (Ix (s, slot)) (elem_ty s) in
  if is_fix v.t then mk (Cast v) U8 else if wide v.t then mk (Cast v) U8 else v

let hit_proc a b =
  match List.assoc_opt b.an a.ahits with
  | Some p -> p
  | None ->
    let name = Printf.sprintf "%s__hit_%s" a.an b.an in
    let self = { (fresh_sym name "self" U8) with label = Printf.sprintf "a_%s_self" name } in
    let j = fresh_sym name "j" U8 in
    let u16 e = mk (Cast e) U16 in
    let add e n = mk (B ("+", e, mk (K n) U16)) U16 in
    let lt x y = mk (Cmp ("<", x, y)) Bool in
    let ( &&& ) x y = mk (Log ("and", x, y)) Bool in
    let ox, oy, w, h = a.hitbox and px, py, pw, ph = b.hitbox in
    let fx t = List.assoc "x" t.afields and fy t = List.assoc "y" t.afields in
    (* the boxes overlap on x when ax0 < bx0 + pw and bx0 < ax0 + w: b's x
       in [ax0 - pw + 1 - px, ax0 + w - 1 - px], w + pw - 1 values; the
       start computed once (lx, ly), then one subtraction and one unsigned
       comparison an axis and a slot. Modulo 256 when both positions of
       the axis are bytes (msxdsl's aabb, wrap-safe: a box across the
       screen's edge, y 254 and 12 high, also covers 0..9; LANDFALL's
       ground targets coming in at the top), else modulo 2^16 *)
    (* a singleton's slot is 0: its fields at their addresses; a target of
       one slot (not the striker's kind) tested without the loop *)
    let one = b.amax = 1 && a.an <> b.an in
    let sa = if a.single then mk (K 0) U8 else mk (V self) U8 in
    let sb = if one then mk (K 0) U8 else mk (V j) U8 in
    let ax = pixel (fx a) sa and ay = pixel (fy a) sa in
    let bx = pixel (fx b) sb and by = pixel (fy b) sb in
    let ty pa pb n = if wide pa.t || wide pb.t || n > 255 then U16 else U8 in
    let tx = ty ax bx (w + pw - 1) and tyy = ty ay by (h + ph - 1) in
    let lx = fresh_sym name "lx" tx and ly = fresh_sym name "ly" tyy in
    let conv t e = if t = U16 then u16 e else e in
    let start pos t o po pd =
      let m = if t = U16 then 0xFFFF else 0xFF in
      SSet (pos, mk (B ("-", conv t o, mk (K ((po + pd - 1) land m)) t)) t) in
    let inside s0 t v n = lt (mk (B ("-", conv t v, mk (V s0) t)) t) (mk (K n) t) in
    let overlap = inside lx tx bx (w + pw - 1) &&& inside ly tyy by (h + ph - 1) in
    ignore lt; ignore add;
    let live = mk (Cmp ("!=", mk (Ix (b.alive, sb)) U8, mk (K 0) U8)) Bool in
    let live = if a.an = b.an then live &&& mk (Cmp ("!=", mk (V j) U8, mk (V self) U8)) Bool else live in
    let starts = [ start lx tx ax (pw - ox) px; start ly tyy ay (ph - oy) py ] in
    let body = (if one then
                  (* its one slot: whether it lives first, the boxes after *)
                  [ SIf (live, starts @ [ SIf (overlap, [ SReturn (Some (mk (K 0) I8)) ], []) ], []) ]
                else
                  starts @
                  [ SFor (j, mk (K 0) U8, mk (K b.amax) (if b.amax > 255 then U16 else U8), 1, false,
                          [ SIf (live &&& overlap, [ SReturn (Some (mk (Cast (mk (V j) U8)) I8)) ], []) ]) ])
               @ [ SReturn (Some (mk (K (-1)) I8)) ] in
    let p = new_helper name I8 [ self ] ((if one then [] else [ j ]) @ [ lx; ly ]) body in
    (* in the actor's bank: its methods call it directly *)
    p.pbank <- actor_bank a;
    a.ahits <- (b.an, p) :: a.ahits; p

(* A.count: the live slots, counted when read (one loop over the pool) *)
let count_procs : (string, proc) Hashtbl.t = Hashtbl.create 8
let count_proc a =
  match Hashtbl.find_opt count_procs a.an with
  | Some p -> p
  | None ->
    let name = a.an ^ "__count" in
    let j = fresh_sym name "j" U8 and n = fresh_sym name "n" U8 in
    let live = mk (Cmp ("!=", mk (Ix (a.alive, mk (V j) U8)) U8, mk (K 0) U8)) Bool in
    let body = [ SSet (n, mk (K 0) U8);
                 SFor (j, mk (K 0) U8, mk (K a.amax) (if a.amax > 255 then U16 else U8), 1, false,
                       [ SIf (live, [ SSet (n, mk (B ("+", mk (V n) U8, mk (K 1) U8)) U8) ], []) ]);
                 SReturn (Some (mk (V n) U8)) ] in
    (* a pool of up to 255 slots: zt_count's loop over its alive flags *)
    let body = if a.amax > 255 then body
      else [ SReturn (Some (mk (Rt ("zt_count", [ "hl", mk (KStr a.alive.label) U16; "b", mk (K a.amax) U8 ])) U8)) ] in
    let p = new_helper name U8 [] [ j; n ] body in
    Hashtbl.replace count_procs a.an p; p

(* A.count == 0 (or != 0, > 0): the first live slot ends the loop *)
let any_proc a =
  match Hashtbl.find_opt count_procs (a.an ^ "?") with
  | Some p -> p
  | None ->
    let name = a.an ^ "__any" in
    let j = fresh_sym name "j" U8 in
    let live = mk (Cmp ("!=", mk (Ix (a.alive, mk (V j) U8)) U8, mk (K 0) U8)) Bool in
    let body = [ SFor (j, mk (K 0) U8, mk (K a.amax) (if a.amax > 255 then U16 else U8), 1, false,
                       [ SIf (live, [ SReturn (Some (mk (K 1) Bool)) ], []) ]);
                 SReturn (Some (mk (K 0) Bool)) ] in
    let body = if a.amax > 255 then body
      else [ SReturn (Some (mk (Rt ("zt_any", [ "hl", mk (KStr a.alive.label) U16; "b", mk (K a.amax) U8 ])) Bool)) ] in
    let p = new_helper name Bool [] [ j ] body in
    Hashtbl.replace count_procs (a.an ^ "?") p; p

(* spawn A(f = v, …): a procedure per set of fields given (their values
   its parameters); the others take their constant defaults, or 0 *)
let spawn_variants : (string, proc) Hashtbl.t = Hashtbl.create 8
let spawn_proc a (given : string list) (consts : (string * ex) list) =
  let key = a.an ^ "|" ^ String.concat "," given in
  match Hashtbl.find_opt spawn_variants key with
  | Some p -> p
  | None ->
    let n = Hashtbl.fold (fun k _ c -> if String.starts_with ~prefix:(a.an ^ "|") k then c + 1 else c) spawn_variants 0 in
    let name = a.an ^ "__spawn" ^ (if n = 0 then "" else string_of_int n) in
    let params = List.filter_map (fun (f, s) ->
        if List.mem f given then Some { sname = f; label = Printf.sprintf "a_%s_%s" name f; sty = elem_ty s; owner = name; init = None; rom = [] }
        else None) a.afields in
    let i = fresh_sym name "i" U8 in
    let vi = mk (V i) U8 in
    let sets = List.map (fun (f, arr) ->
        match List.find_opt (fun prm -> prm.sname = f) params with
        | Some prm -> SSetIx (arr, vi, mk (V prm) prm.sty)
        | None -> SSetIx (arr, vi, match List.assoc_opt f consts with Some c -> c | None -> mk (K 0) (elem_ty arr))) a.afields in
    let body = [ SFor (i, mk (K 0) U8, mk (K a.amax) (if a.amax > 255 then U16 else U8), 1, false,
                       [ SIf (mk (Cmp ("==", mk (Ix (a.alive, vi)) U8, mk (K 0) U8)) Bool,
                              (SSetIx (a.alive, vi, mk (K 1) U8) :: sets) @ [ SReturn (Some (mk (Cast vi) I8)) ], []) ]);
                 SReturn (Some (mk (K (-1)) I8)) ] in
    let p = new_helper name I8 params [ i ] body in
    p.pbank <- actor_bank a;
    Hashtbl.replace spawn_variants key p; p

(* the colours of the game as the Spectrum's: ink 0-7, 8 BRIGHT (zx.asm's
   zx_coltab) *)
let zx_colour c = [| 0; 0; 4; 12; 1; 9; 2; 13; 10; 10; 6; 14; 4; 3; 7; 15 |].(c land 15)

(* a Spectrum picture (game … loading "f.png", screen … picture "f.png"):
   up to 256 wide and 192 high, both multiples of 8 (narrower: centred), in the Spectrum's own colours
   (0xD7 or 0xFF a component, BRIGHT the latter), two a cell of 8 x 8 (both
   of one brightness, or one black): its lines (32 bytes each, the top
   first), its attributes (the paper a cell's commoner colour), its rows,
   its columns *)
let zx_picture line what path =
  let im = try Pic.read_png path (read_rel line path) with Pic.Error m -> err line "%s" m in
  if im.w mod 8 <> 0 || im.w < 8 || im.w > 256 || im.h mod 8 <> 0 || im.h < 8 || im.h > 192 then
    err line "%s %s: 8 to 256 pixels wide, 8 to 192 high (multiples of 8), not %d x %d" what path im.w im.h;
  let zx (r, g, b) =       (* (colour 0-7, bright) *)
    let lvl v = if v < 0x6C then 0 else if v < 0xEB then 1 else 2 in
    let r, g, b = lvl r, lvl g, lvl b in
    let c = (if g > 0 then 4 else 0) lor (if r > 0 then 2 else 0) lor (if b > 0 then 1 else 0) in
    c, (r = 2 || g = 2 || b = 2) in
  let px x y = let v = im.rgb.(y * im.w + x) in zx ((v lsr 16) land 255, (v lsr 8) land 255, v land 255) in
  let rows = im.h / 8 and cols = im.w / 8 in
  let lines = Bytes.make (im.h * cols) '\000' and attrs = Bytes.make (rows * cols) '\000' in
  for row = 0 to rows - 1 do
    for col = 0 to cols - 1 do
      let cnt = Hashtbl.create 4 and bright = ref false in
      for y = row * 8 to row * 8 + 7 do
        for x = col * 8 to col * 8 + 7 do
          let c, b = px x y in
          if c <> 0 then bright := !bright || b;
          Hashtbl.replace cnt c (1 + try Hashtbl.find cnt c with Not_found -> 0)
        done done;
      let cs = Hashtbl.fold (fun c k acc -> (k, c) :: acc) cnt [] |> List.sort compare |> List.rev in
      if List.length cs > 2 then err line "%s %s: the cell at column %d, row %d has %d colours" what path col row (List.length cs);
      let paper, ink = match cs with [ (_, p); (_, i) ] -> p, i | [ (_, p) ] -> p, p | _ -> 0, 0 in
      Bytes.set attrs (row * cols + col) (Char.chr ((if !bright then 0x40 else 0) lor (paper lsl 3) lor ink));
      for y = row * 8 to row * 8 + 7 do
        let v = ref 0 in
        for x = col * 8 to col * 8 + 7 do
          v := (!v lsl 1) lor (if paper <> ink && fst (px x y) = ink then 1 else 0)
        done;
        Bytes.set lines (y * cols + col) (Char.chr !v)
      done
    done
  done;
  Bytes.to_string lines, Bytes.to_string attrs, rows, cols

(* the screen as a picture leaves it, from 0x4000 to its attributes' end
   (its lines in their places, centred, the rest 0: the bitmap, and the
   attributes black, the screen's as cleared) *)
let zx_screen_of lines attrs rows cols =
  let x0 = (32 - cols) / 2 in
  let scr = Bytes.make (6144 + rows * 32) '\000' in
  for y = 0 to rows * 8 - 1 do
    let a = ((y land 0xC0) lsl 5) lor ((y land 7) lsl 8) lor ((y land 0x38) lsl 2) in
    Bytes.blit_string lines (y * cols) scr (a + x0) cols
  done;
  for r = 0 to rows - 1 do Bytes.blit_string attrs (r * cols) scr (6144 + r * 32 + x0) cols done;
  Bytes.to_string scr

(* game … loading "f.png": the screen's 6912 bytes, the picture at the top *)
let zx_loading_screen line path =
  let lines, attrs, rows, cols = zx_picture line "loading" path in
  let s = zx_screen_of lines attrs rows cols in
  s ^ String.make (6912 - String.length s) '\000'

(* the MSX's tiles (a pattern and two colours a row of 8) as the
   Spectrum's (a pattern, one ink and one paper a cell): the paper the
   cell's most frequent colour, the ink the other; a third colour in a
   cell is an error (D13) *)
let zx_tiles (ts : tileset) =
  let pat = Array.of_list ts.ts_pat and col = Array.of_list ts.ts_col in
  let n = Array.length pat / 8 in
  let pats = ref [] and attrs = ref [] in
  for k = 0 to n - 1 do
    let px r b = let p = pat.(k * 8 + r) and c = col.(k * 8 + r) in
      if p land (0x80 lsr b) <> 0 then c lsr 4 else c land 15 in
    let hist = Hashtbl.create 4 in
    for r = 0 to 7 do for b = 0 to 7 do
        let c = max 1 (px r b) in
        Hashtbl.replace hist c (1 + try Hashtbl.find hist c with Not_found -> 0) done done;
    let cs = Hashtbl.fold (fun c k acc -> (k, c) :: acc) hist [] |> List.sort compare |> List.rev in
    (match List.nth_opt ts.ts_names k, cs with
     | _, (_ :: _ :: _ :: _) when ts.ts_reduce -> ()
     | name, (_ :: _ :: _ :: _) ->
       err 0 "tile %s has %d colours: the Spectrum has an ink and a paper a cell"
         (Option.value name ~default:(string_of_int k)) (List.length cs)
     | _ -> ());
    let paper = (match cs with (_, c) :: _ -> c | [] -> 1) in
    (* one colour: the pattern empty, the ink white, the ink a sprite takes
       there (sprites mono) *)
    let ink = (match cs with _ :: (_, c) :: _ -> c | _ -> if paper = 15 then 1 else 15) in
    (* reduce: a third colour is drawn as the ink *)
    for r = 0 to 7 do
      let v = ref 0 in
      for b = 0 to 7 do v := (!v lsl 1) lor (if max 1 (px r b) <> paper && ink <> paper then 1 else 0) done;
      pats := !v :: !pats
    done;
    let zi = zx_colour ink and zp = zx_colour paper in
    let bright = if ink <> paper && ink > 1 then zi land 8 else zp land 8 in
    attrs := ((if bright <> 0 then 0x40 else 0) lor ((zp land 7) lsl 3) lor (zi land 7)) :: !attrs
  done;
  List.rev !pats, List.rev !attrs

let rec elab sc want (e : Syntax.expr) : ex =
  let line = e.at in
  (* a typed const where nothing asks for a type: its own (u8(C) with
     const C: ufix = 200.5; it was taken as a fix, which cannot hold it) *)
  let want = match want, e.e with
    | None, Name n when Hashtbl.mem const_types n && not (List.mem_assoc n sc.vars) -> Some (Hashtbl.find const_types n)
    | _ -> want in
  if is_const_expr e sc then const_of line want (eval sc.cenv e)
  else match e.e with
    | Name n ->
      (match lookup sc line n with
       | `Sym s -> (match s.sty with Arr _ -> err line "%s is an array: index it" n | _ -> mk (V s) s.sty)
       | `Rom _ -> err line "%s is a table: index it" n
       | `Proc _ -> err line "%s is a procedure: call it" n
       | `Ticks -> uses_ticks := true; mk Ticks U16
       | `Const | `Fn -> const_of line want (eval sc.cenv e)
       | `Field s -> mk (Ix (s, self_ex sc line)) (elem_ty s)
       | `Actor _ -> err line "%s is an actor: use its fields (%s.x)" n n
       | `Method _ -> err line "%s is a method: call it" n)
    | Index ({ e = Field ({ e = Name o; at }, m); _ }, i)
      when not (List.mem_assoc o sc.vars)
           && (Hashtbl.mem globals (Printf.sprintf "__%s_%s" o m) || Hashtbl.mem globals (o ^ "." ^ m)) ->
      (* an object's table (aim.vx[d]), a tile sheet's (T.map[i]) *)
      let g = if Hashtbl.mem globals (o ^ "." ^ m) then o ^ "." ^ m else Printf.sprintf "__%s_%s" o m in
      elab sc want { e with e = Index ({ Syntax.e = Name g; at }, i) }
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
    | Call ({ e = Name f; _ }, args) ->
      (match lookup_opt sc f with
       | Some (`Method p) -> call_method sc line p (self_ex sc line) args
       | _ -> call sc want line f args)
    | Call ({ e = Field ({ e = Name w; _ }, m); _ }, args) when List.mem_assoc w !iso_worlds && not (List.mem_assoc w sc.vars) ->
      iso_call sc line w m args
    | Call ({ e = Field ({ e = Name w; _ }, m); _ }, args) when List.mem_assoc w !worlds && not (List.mem_assoc w sc.vars) ->
      world_call sc line w m args
    | Field ({ e = Name w; _ }, m) when List.mem_assoc w !worlds && not (List.mem_assoc w sc.vars) ->
      world_call sc line w m []
    | Field ({ e = Name c; _ }, ("front" | "back" | "posted" | "LINES" as m))
      when (match !canvas with Some (n, _) -> n = c | None -> false) && not (List.mem_assoc c sc.vars) ->
      (match m with
       | "front" -> mk (V zc_front) U8 | "back" -> mk (V zc_back) U8 | "posted" -> mk (V zc_posted) U8
       | _ -> mk (K (snd (Option.get !canvas))) U16)
    | Call ({ e = Field ({ e = Name i; _ }, m); _ }, args) when List.mem_assoc i !images && not (List.mem_assoc i sc.vars) ->
      image_call sc line i m args
    | Field ({ e = Name i; _ }, m) when List.mem_assoc i !images && not (List.mem_assoc i sc.vars)
                                       && List.mem m (List.assoc i !images).im_names ->
      (* a cell by its name (names "a b …"): its number *)
      mk (K (Option.get (List.find_index (( = ) m) (List.assoc i !images).im_names))) U8
    | Field ({ e = Name i; _ }, m) when List.mem_assoc i !images && not (List.mem_assoc i sc.vars)
                                       && not (Hashtbl.mem globals (i ^ "." ^ m)) ->
      image_call sc line i m []
    | Field ({ e = Name t; _ }, m) when List.mem_assoc t !tilesets && not (List.mem_assoc t sc.vars) ->
      (* a tile by its name: its number (the world's tiles from 128) *)
      let ts = List.assoc t !tilesets in
      (match List.find_index (( = ) m) ts.ts_names, m with
       | Some i, _ -> mk (K (ts.ts_base + i)) U8
       | None, "base" -> mk (K ts.ts_base) U16
       | None, "count" -> mk (K (List.length ts.ts_pat / 8)) U16
       | None, "width" -> mk (K ts.ts_w) U8
       | None, "height" -> mk (K ts.ts_h) U8
       | None, _ -> err line "%s has no tile %s (and base, count, width, height, map, load())" t m)
    | Call ({ e = Field ({ e = Name v; _ }, m); _ }, args) when is_scroller v && not (List.mem_assoc v sc.vars)
                                                                 && not (Hashtbl.mem globals (Printf.sprintf "__%s_%s" v m)) ->
      scroller_call sc line v m args
    | Field ({ e = Name v; _ }, m) when is_scroller v && not (List.mem_assoc v sc.vars)
                                       && not (Hashtbl.mem globals (Printf.sprintf "__%s_%s" v m)) ->
      scroller_call sc line v m []
    | Call ({ e = Field ({ e = Field ({ e = Name "vdp"; _ }, "cmd"); _ }, "busy"); _ }, [])
      when not (List.mem_assoc "vdp" sc.vars) ->
      mk (Cmp ("!=", mk (Rt ("zt_vcmd_busy", [])) U8, mk (K 0) U8)) Bool
    | Call ({ e = Field ({ e = Name "vdp"; _ }, m); _ }, args) when not (List.mem_assoc "vdp" sc.vars) ->
      vdp_call sc line m args
    | Field ({ e = Name "vdp"; _ }, m) when not (List.mem_assoc "vdp" sc.vars) ->
      vdp_call sc line m []
    | Field ({ e = Index ({ e = Name w; at }, i); _ }, f)
      when not (List.mem_assoc w sc.vars) && Hashtbl.mem globals (w ^ "." ^ f) ->
      (* a field of a table of records: its own table *)
      elab sc want { e with e = Index ({ Syntax.e = Name (w ^ "." ^ f); at }, i) }
    | Call ({ e = Field ({ e = Name o; at }, m); _ }, args)
      when not (List.mem_assoc o sc.vars) && Hashtbl.mem globals (Printf.sprintf "__%s_%s" o m) ->
      (* an object's member (Aim's dir, toward): its global __o_m *)
      elab sc want { e with e = Call ({ Syntax.e = Name (Printf.sprintf "__%s_%s" o m); at }, args) }
    | Field ({ e = Name o; at }, m)
      when not (List.mem_assoc o sc.vars) && Hashtbl.mem globals (Printf.sprintf "__%s_%s" o m) ->
      (* a member procedure without arguments called without brackets
         (view.restart), as the built-in objects' *)
      (match Hashtbl.find globals (Printf.sprintf "__%s_%s" o m) with
       | GProc p, _ when p.params = [] -> elab sc want { e with e = Call ({ Syntax.e = Name (Printf.sprintf "__%s_%s" o m); at }, []) }
       | _ -> elab sc want { e with e = Name (Printf.sprintf "__%s_%s" o m) })
    | Field ({ e = Name "arena"; _ }, f) when not (List.mem_assoc "arena" sc.vars) && Hashtbl.mem globals ("__arena_" ^ f) ->
      elab sc want { e with e = Name ("__arena_" ^ f) }
    | Call ({ e = Field ({ e = Name "ula"; _ }, m); _ }, args) when not (List.mem_assoc "ula" sc.vars) ->
      ula_call sc line m args
    | Field ({ e = Name "ula"; _ }, m) when not (List.mem_assoc "ula" sc.vars) ->
      ula_call sc line m []
    | Call ({ e = Field (obj, m); _ }, args) ->
      let a, slot = slot_of sc line obj in
      if m = "kill" then err line "kill is a statement";
      (match List.assoc_opt m a.amethods with
       | Some p -> call_method sc line p slot args
       | None -> err line "%s has no method %s" a.an m)
    | Call _ -> err line "only a named procedure can be called"
    | Field ({ e = Name s; _ }, ("x" | "y" as axis))
      when not (List.mem_assoc s sc.vars) && (match Controls.find s with Some c -> c.stick | None -> false) ->
      uses_input := true;
      let c = Option.get (Controls.find s) in
      (* +1 right/down, -1 left/up, 0 (left wins over right, up over down) *)
      let bit b = mk (Cmp ("!=", mk (B ("&", mk (V (in_sym "zt_in_cur" c.byte)) U8, mk (K (b lsl c.bit)) U8)) U8, mk (K 0) U8)) Bool in
      let neg, pos = if axis = "x" then 4, 8 else 1, 2 in
      mk (Ifx (bit neg, mk (K (-1)) I8, mk (Ifx (bit pos, mk (K 1) I8, mk (K 0) I8)) I8)) I8
    | Field ({ e = Name n; _ }, ("count" | "MAX" as f))
      when not (List.mem_assoc n sc.vars) && actor_named n <> None ->
      let a = Option.get (actor_named n) in
      if f = "MAX" then mk (K a.amax) (if a.amax > 255 then U16 else U8)
      else begin
        let p = count_proc a in
        if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
        mk (Callp (p, [])) U8
      end
    | Field (obj, f) ->
      let a, slot = slot_of sc line obj in
      (match List.assoc_opt f a.afields with
       | Some s -> mk (Ix (s, slot)) (elem_ty s)
       | None -> if f = "alive" then mk (Ix (a.alive, slot)) Bool else err line "%s has no field %s" a.an f)
    | Spawn (n, args) ->
      (match actor_named n with
       | Some a -> spawn_call sc line a args
       | None -> err line "%s is not an actor" n)
    | Probe (("hits" | "hit") as p, n) ->
      let a = match sc.actor with Some a -> a | None -> err line "%s: only in an actor's method" p in
      let b = match actor_named n with Some b -> b | None -> err line "%s is not an actor" n in
      let h = hit_proc a b in
      if not (List.mem h.pname sc.proc.calls) then sc.proc.calls <- h.pname :: sc.proc.calls;
      let c = mk (Callp (h, [ self_ex sc line ])) I8 in
      if p = "hit" then c else mk (Cmp (">=", c, mk (K 0) I8)) Bool
    | Probe (("held" | "pressed" | "released") as p, button) ->
      uses_input := true;
      let c = match Controls.find button with
        | Some c when not c.stick -> c
        | _ -> err line "%s: the buttons are %s" button
                 (String.concat ", " (List.filter_map (fun (c : Controls.control) -> if c.stick then None else Some c.name) !Controls.table)) in
      let bit = 1 lsl c.bit in
      let cur = mk (V (in_sym "zt_in_cur" c.byte)) U8 and prev = mk (V (in_sym "zt_in_prev" c.byte)) U8 in
      let v = match p with
        | "held" -> cur
        | "pressed" -> mk (B ("&", cur, mk (U ("~", prev)) U8)) U8
        | _ -> mk (B ("&", prev, mk (U ("~", cur)) U8)) U8 in
      mk (Cmp ("!=", mk (B ("&", v, mk (K bit) U8)) U8, mk (K 0) U8)) Bool
    | Probe (p, _) -> err line "%s is not a probe" p
    | List _ | Comp _ -> err line "a list is a build-time value: make it a const table"
    | Range _ -> err line "a range belongs to a for"
    | Dict _ -> err line "a {…} belongs to a palette"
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
        let pair = match op, left.e, b.e with
          | ("==" | "!=" | ">"), Field ({ e = Name n; _ }, "count"), Int 0
            when not (List.mem_assoc n sc.vars) && actor_named n <> None ->
            (* A.count == 0: the first live slot ends the loop *)
            let p = any_proc (Option.get (actor_named n)) in
            if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
            let c = mk (Callp (p, [])) Bool in
            if op = "==" then mk (Not c) Bool else c
          | _ -> compare_pair sc line op left b in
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
and elab_lit sc t (e : Syntax.expr) =
  let v = eval sc.cenv e in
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
  (* in a 16-bit context an 8-bit operand is widened first: the context's
     type (SPEC A6), so vdp.PATTERNS + T.water * 8 does not wrap at 256 *)
  let x = match want with
    | Some ((U16 | I16) as w) when size x.t = 1 && not (is_fix x.t) && not (is_fix y.t)
                                   && List.mem op [ "+"; "-"; "*"; "<<" ] -> convert line w x
    | _ -> x in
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
and const_typed sc t (e : Syntax.expr) op =
  let v = eval sc.cenv e in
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
       (* a constant cast at build time, as the game would (wrapped, 8.8
          to an integer rounding down) *)
       let num = function U8 | I8 | U16 | I16 | Fix | UFix -> true | _ -> false in
       (match x.k with
        | K n when num t && num x.t && x.t <> t ->
          let n = if is_fix x.t && not (is_fix t) then n asr 8 else if is_fix t && not (is_fix x.t) then n * 256 else n in
          let n = match t with
            | U8 -> n land 0xFF | I8 -> ((n land 0xFF) lxor 0x80) - 0x80
            | U16 | UFix -> n land 0xFFFF | _ -> ((n land 0xFFFF) lxor 0x8000) - 0x8000 in
          mk (K n) t
        | _ -> mk (Cast x) t)
     | _ -> err line "%s(x)" f)
  | "cells_blank" ->
    (* cells_blank(c, r) (LIBRARY L22): what a big cells actor leaves is the name at (c, r) now *)
    (match pos args with
     | [ c; r ] -> mk (Rt ("zt_cells_blank", [ "d", convert line U8 (elab sc (Some U8) c); "e", convert line U8 (elab sc (Some U8) r) ])) Void
     | _ -> err line "cells_blank(c, r)")
  | "__cells_rect" ->
    (* a big cells actor's drawing (lib.ml, LIBRARY L22): runtime's zt_cells_rect *)
    (match pos args with
     | [ { e = Name t; _ }; f; x; y; cx; cy ] ->
       let u8 v = convert line U8 (elab sc (Some U8) v) in
       mk (Rt ("zt_cells_rect", [ "hl", mk (KStr (Printf.sprintf "t_%s_cells" t)) U16; "a", u8 f; "d", u8 x; "e", u8 y;
                                  "b", u8 cx; "c", u8 cy ])) Void
     | _ -> err line "__cells_rect(T, f, x, y, cx, cy)")
  | "rand" ->
    (match pos args with
     | [] -> mk (Rand None) U8
     | [ n ] -> mk (Rand (Some (convert line U8 (elab sc (Some U8) n)))) U8
     | _ -> err line "rand() or rand(n)")
  | "seed" ->
    (* seed(n): the random numbers' state (msxdsl's sys.seed); 0 is 1 *)
    (match pos args with
     | [ n ] -> mk (Rt ("zt_seed", [ "hl", convert line U16 (elab sc (Some U16) n) ])) Void
     | _ -> err line "seed(n)")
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

(* an isometric world's methods (SPEC C14): draw(room), for now *)
and iso_call sc line w m args =
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  let pos = List.map (function Pos a -> a | Named (n, _) -> err line "%s.%s: no named arguments (%s)" w m n) args in
  let i = List.assoc w !iso_worlds in
  (* the MSX (mynos-3rsx.54, mynos-4zav.77.1): once and flip the
     Spectrum's (its pictures in RAM): there the pictures shifted and
     mirrored by the compiler, in a MegaROM's banks *)
  if not (String.starts_with ~prefix:"zx" !build_target) && !megarom = 0
  && (i.i_dark || i.i_faces <> [] || List.exists (fun (t, _) -> t <> 255) i.i_tops) then
    err line "%s: dark, painted blocks and figures in two parts on the MSX: a MegaROM's (game … megarom N)" w;
  let objs () = if i.i_pics = [] then err line "%s.%s: the world has no objects (objects \"FILE\")" w m in
  (* a picture: its name in the objects' file, or a number; or an
     expression with pictures' names in it, their numbers (theseus + look:
     the pictures in the file's order, one for each way he faces) *)
  let rec pics (e : Syntax.expr) = match e.e with
    | Syntax.Name n when List.mem_assoc n i.i_pics ->
      { e with e = Syntax.Int (Option.get (List.find_index (fun (p, _) -> p = n) i.i_pics)) }
    | Syntax.Binop (o, a, b) -> { e with e = Syntax.Binop (o, pics a, pics b) }
    | Syntax.Unop (o, a) -> { e with e = Syntax.Unop (o, pics a) }
    | Syntax.Cond (c, a, b) -> { e with e = Syntax.Cond (pics c, pics a, pics b) }
    | Syntax.Index (a, b) -> { e with e = Syntax.Index (pics a, pics b) }
    | _ -> e in
  let pic e = u8 (pics e) in
  match m, pos with
  | "draw", [ r ] -> mk (Rt ((if i.i_pics = [] then "zi_draw" else "zi_draw_o"), [ "a", u8 r ])) Void
  | "place", [ k; p; x; y; z ] -> objs ();
    mk (Rt ("zi_place", [ "a", u8 k; "b", pic p; "c", u8 x; "d", u8 y; "e", u8 z ])) Void
  | "hide", [ k ] -> objs (); mk (Rt ("zi_hide", [ "a", u8 k ])) Void
  (* a room the game builds (draw(255) draws it): set(cx, cy, cz, b), clear(b) *)
  | "set", [ cx; cy; cz; bk ] ->
    if i.i_x * i.i_y * i.i_z > 256 then err line "%s.set: a built room has 256 cells at most (%d)" w (i.i_x * i.i_y * i.i_z);
    iso_built := true;
    mk (Rt ("zi_set", [ "a", u8 cx; "b", u8 cy; "c", u8 cz; "d", u8 bk ])) Void
  | "clear", [ bk ] -> iso_built := true; mk (Rt ("zi_clear", [ "a", u8 bk ])) Void
  | "update", [] -> objs (); mk (Rt ("zi_update", [])) Void
  (* refresh(cx, cy, cz, k): a cell set in the room shown drawn again at
     the next update (marked on object k's record), not the whole room *)
  | "refresh", [ cx; cy; cz; k ] -> objs ();
    mk (Rt ("zi_refresh", [ "a", u8 cx; "b", u8 cy; "c", u8 cz; "d", u8 k ])) Void
  | "free", [ x; y; z; bw; bd; bh ] ->
    mk (Rt ("zi_free", [ "a", u8 x; "b", u8 y; "c", u8 z; "d", u8 bw; "e", u8 bd; "l", u8 bh ])) U8
  | "cell", [ cx; cy; cz ] -> mk (Rt ("zi_cellat", [ "a", u8 cx; "b", u8 cy; "c", u8 cz ])) U8
  (* face_at(b): where painted block b's face is (24 bytes: line k / 2's
     two, the leftmost pixel the top bit), drawn so the next time its
     block is: a face the game paints (a sign drawn from its state) *)
  | "face_at", [ bk ] ->
    (* (the MSX: the faces face_at reaches written by the game, so in RAM:
       its constants, a choice of two; else all, mynos-4zav.77) *)
    if not (String.starts_with ~prefix:"zx" !build_target) then begin
      let rec consts (e : Syntax.expr) = match e.e with
        | Syntax.Cond (_, a, b) -> (match consts a, consts b with Some x, Some y -> Some (x @ y) | _ -> None)
        | _ -> (match eval [] e with VInt n -> Some [ n ] | _ -> None | exception _ -> None) in
      iso_face_ram := (match !iso_face_ram, consts bk with
          | Some l, Some c -> Some (l @ c) | _ -> None)
    end;
    mk (Rt ("zi_faceat", [ "a", u8 bk ])) U16
  (* blocked(k): the solid square the last free found in the way (a block's
     cell, or less if it is inset): x from, x to, y from, y to (k 0 to 3) *)
  | "blocked", [ k ] -> mk (Rt ("zi_hitat", [ "a", u8 k ])) U8
  | "floor", [ x; y; z; bw; bd ] ->
    mk (Rt ("zi_floor", [ "a", u8 x; "b", u8 y; "c", u8 z; "d", u8 bw; "e", u8 bd ])) U8
  | _ -> err line "%s.%s: an iso world has draw(room), place(k, picture, x, y, z), hide(k), update(), free(x, y, z, w, d, h), floor(x, y, z, w, d), cell(cx, cy, cz), blocked(k), face_at(b), set(cx, cy, cz, b), clear(b), refresh(cx, cy, cz, k)" w m

(* the world's methods (LIBRARY §L1): start, flags_at, span_v, span_h, tile_at *)
and world_call sc line w m args =
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  let pos = List.map (function Pos a -> a | Named (n, _) -> err line "%s.%s: no named arguments (%s)" w m n) args in
  match m, pos with
  | "load_tiles", [] -> world_tiles_by_game := true; mk (Rt ("zw_tiles", [])) Void
  | ("entry_x" | "entry_y" | "rx" | "ry" | "cur"), [] ->
    let wi = List.assoc w !worlds in
    let s = match m with "entry_x" -> wi.w_ex | "entry_y" -> wi.w_ey | "rx" -> wi.w_rx | "cur" -> wi.w_cur | _ -> wi.w_ry in
    mk (V s) U8
  | ("animate" | "forget"), [] when m = "forget" ->
    mk (Rt ("zw_forget", [])) Void
  | "animate", [] ->
    let p = Hashtbl.find world_procs (w ^ ".animate") in
    if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
    mk (Callp (p, [])) Void
  | "clear_column", [ x; f ] ->
    let p = Hashtbl.find world_procs (w ^ ".clear_column") in
    if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
    mk (Callp (p, [ u8 x; u8 f ])) Void
  | f, [] when List.mem_assoc f (List.assoc w !worlds).w_gflags ->
    mk (K (List.assoc f (List.assoc w !worlds).w_gflags)) U8
  | "hero_step", [] ->
    (* the hero's part of the step (edges, pickups, doors, hazards) where
       the game puts it: in the hero's behaviour, after its move and
       before its draw (msxdsl's Hero.update); not called again after it *)
    hero_step_by_game := true;
    let p = Hashtbl.find world_procs (w ^ ".edges") in
    if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
    mk (Callp (p, [])) Void
  | "step", [] ->
    let p = Hashtbl.find world_procs (w ^ ".step") in
    if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
    mk (Callp (p, [])) Void
  | "start", [] ->
    let p = Hashtbl.find world_procs (w ^ ".start") in
    if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
    mk (Callp (p, [])) Void
  | "start", [ rx; ry ] ->
    (* level.start(rx, ry): the game begins in that room *)
    let p = Hashtbl.find world_procs (w ^ ".start_at") in
    if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
    mk (Callp (p, [ u8 rx; u8 ry ])) Void
  | "flags_at", [ x; y ] -> mk (Rt ("zw_flags_at", [ "a", u8 x; "l", u8 y ])) U8
  | "tile_at", [ x; y ] -> mk (Rt ("zw_tile_at", [ "a", u8 x; "l", u8 y ])) U8
  | "set_tile_at", [ x; y; t ] -> mk (Rt ("zw_set_tile_at", [ "a", u8 x; "l", u8 y; "e", u8 t ])) Void
  | "span_v", [ x; y0; y1 ] -> mk (Rt ("zw_span_v", [ "a", u8 x; "d", u8 y0; "e", u8 y1 ])) U8
  | "span_h", [ x0; x1; y ] -> mk (Rt ("zw_span_h", [ "a", u8 y; "d", u8 x0; "e", u8 x1 ])) U8
  | _ -> err line "%s.%s: a world has start, flags_at(x, y), tile_at(x, y), set_tile_at(x, y, t), span_v(x, y0, y1), span_h(x0, x1, y)" w m

(* a scroller's members (LIBRARY L4, L5): start, show(top), step(d),
   tile_at(px, py), row_tile(x, y), flags_at, span_v, span_h, progress,
   remaining, at_end, top, atop; ROWS, TOP, LAST *)
and scroller_call sc line v m args =
  let s = List.find (fun s -> s.s_name = v) !scrollers in
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  let pos = List.map (function Pos a -> a | Named (n, _) -> err line "%s.%s: no named arguments (%s)" v m n) args in
  let rt r a t = mk (Rt (r, a)) t in
  match m, pos with
  | "stop", [] -> rt "zs_auto_stop" [] Void
  | "go", [] -> rt "zs_auto_go" [] Void
  | "moved", [] -> mk (V zs_moved) U8
  (* the map's rows (a road's length): the course's rows, LIBRARY L8 *)
  | "length", [] -> mk (K s.s_h) U16
  | m, _ when s.s_hw -> hw_call sc line s v m pos
  | m, _ when s.s_x -> hx_call sc line s v m pos
  | ("start" | "show" | "step"), _ when s.s_row <> None && (let p, _, _, _ = Option.get s.s_row in not (List.mem p sc.proc.calls)) ->
    (* a road on the cells: start, show and step call its row proc *)
    let p, _, _, _ = Option.get s.s_row in
    sc.proc.calls <- p :: sc.proc.calls;
    scroller_call sc line v m args
  | "start", [] -> rt "zs_start" [] Void
  | "show", [ t ] -> rt "zs_show" [ "hl", convert line U16 (elab sc (Some U16) t) ] Void
  | "step", [ d ] -> rt "zs_step" [ "a", convert line I8 (elab sc (Some I8) d) ] U8
  | "tile_at", [ x; y ] -> rt "zs_tile_at" [ "a", u8 x; "l", u8 y ] U8
  | "row_tile", [ x; y ] -> rt "zs_row_tile" [ "d", u8 x; "e", u8 y ] U8
  | "flags_at", [ x; y ] -> rt "zs_flags_at" [ "a", u8 x; "l", u8 y ] U8
  | "span_v", [ x; y0; y1 ] -> rt "zs_span_v" [ "a", u8 x; "d", u8 y0; "e", u8 y1 ] U8
  | "span_h", [ x0; x1; y ] -> rt "zs_span_h" [ "a", u8 y; "d", u8 x0; "e", u8 x1 ] U8
  | "progress", [] -> rt "zs_progress" [] U16
  | "remaining", [] -> rt "zs_remaining" [] U16
  | "top", [] -> rt "zs_remaining" [] U16
  | "atop", [] -> rt "zs_atop_get" [] U16
  | "shown_top", [] -> rt "zs_top_get" [] U16
  | "at_end", [] -> mk (Cmp ("!=", rt "zs_at_end" [] U8, mk (K 0) U8)) Bool
  | "ROWS", [] -> mk (K s.s_rows) U8
  | "TOP", [] -> mk (K s.s_top) U8
  | "LAST", [] -> mk (K (s.s_h - s.s_rows)) U16
  | "map_at", [ c; r ] -> rt "zs_map_at" [ "d", u8 c; "hl", convert line U16 (elab sc (Some U16) r) ] U8
  | ("vaddr" | "refresh" | "front" | "state" | "filled" | "poke" | "put"), _ when String.starts_with ~prefix:"zx" !build_target ->
    err line "%s.%s: the MSX's name tables (this build is for %s)" v m !build_target
  | "vaddr", [ c; y ] -> rt "zs_vaddr" [ "d", u8 c; "e", u8 y ] U16
  | "refresh", [ y; n ] -> rt "zs_refresh" [ "e", u8 y; "b", u8 n ] Void
  | "poke", [ c; y; t ] -> rt "zt_vpoke" [ "hl", rt "zs_vaddr" [ "d", u8 c; "e", u8 y ] U16; "e", u8 t ] Void
  | "put", (tb :: c :: y :: n :: from) ->
    let t = rom_table line tb in
    let src = match from with
      | [] -> mk (KStr t.label) U16
      | [ f ] -> mk (B ("+", mk (KStr t.label) U16, convert line U16 (elab sc (Some U16) f))) U16
      | _ -> err line "%s.put(T, c, y, n [, from])" v in
    rt "zt_vcopy" [ "hl", src; "de", rt "zs_vaddr" [ "d", u8 c; "e", u8 y ] U16; "bc", convert line U16 (elab sc (Some U16) n) ] Void
  | "front", [] -> rt "zs_front_get" [] U8
  | "state", [] -> rt "zs_state_get" [] U8
  | "filled", [] -> rt "zs_done_get" [] U16
  | _ -> err line "%s.%s: a Scroller cells has start, show(top), step(d), tile_at(px, py), row_tile(x, y), \
                   flags_at(px, py), span_v(px, y0, y1), span_h(x0, x1, py), progress(), remaining(), at_end(), \
                   top, atop, ROWS, TOP, LAST, map_at(c, row), and on the MSX vaddr(c, y), refresh(y, n), \
                   poke(c, y, t), put(T, c, y, n [, from]), front, state, filled" v m

(* Scroller hardware (LIBRARY L7, the MSX2): msxdsl's HWScroller's API,
   screen rows for vaddr, poke, put and refresh (the ring, VRAM page 1) *)
and hw_call sc line s v m pos =
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  let u16 e = convert line U16 (elab sc (Some U16) e) in
  (* a second scroller's routines: its renamed copy *)
  let rt r a t = mk (Rt (spre s r, a)) t in
  if s.s_pfx <> "" && (m = "start" || m = "map_at") then err line "%s.%s: the first scroller's (a second one: show, step …)" v m;
  match m, pos with
  | "start", [] -> rt "zh_start" [] Void
  | ("show" | "step" | "refresh"), _ when s.s_row <> None && (let p, _, _, _ = Option.get s.s_row in not (List.mem p sc.proc.calls)) ->
    (* a road's show, step and refresh call its row proc *)
    let p, _, _, _ = Option.get s.s_row in
    sc.proc.calls <- p :: sc.proc.calls;
    hw_call sc line s v m pos
  | "show", [ t ] -> rt "zh_show" [ "hl", u16 t; "a", mk (K s.s_show_rows) U8 ] Void
  | "show", [ t; n ] -> rt "zh_show" [ "hl", u16 t; "a", u8 n ] Void
  | "hide", [] -> rt "zh_hide" [] Void
  | "tiles", [] -> rt "zh_tiles" [] Void
  | "step", [ d ] -> rt "zh_step" [ "a", convert line I8 (elab sc (Some I8) d) ] U8
  | "tile_at", [ x; y ] -> rt "zh_tile_at" [ "a", u8 x; "l", u8 y ] U8
  | "flags_at", [ x; y ] -> rt "zh_flags_at" [ "a", u8 x; "l", u8 y ] U8
  | "progress", [] -> rt "zh_progress" [] U16
  | ("remaining" | "top"), [] -> rt "zh_remaining" [] U16
  | "at_end", [] -> mk (Cmp ("!=", rt "zh_at_end" [] U8, mk (K 0) U8)) Bool
  | "sub", [] -> rt "zh_sub_get" [] U8
  | "screen_y", [ wy ] -> rt "zh_screen_y" [ "hl", u16 wy ] U8
  | "span_v", [ x; y0; y1 ] -> rt "zh_span_v" [ "a", u8 x; "d", u8 y0; "e", u8 y1 ] U8
  | "span_h", [ x0; x1; y ] -> rt "zh_span_h" [ "d", u8 x0; "e", u8 x1; "a", u8 y ] U8
  | "world_y", [] -> rt "zh_world_y_get" [] U16
  | "top", [] -> rt "zh_top_get" [] U16
  | "world_line", [ y ] -> rt "zh_world_line" [ "a", u8 y ] U16
  | "OFF", [] -> mk (K 214) U8
  | "GONE", [] -> mk (K 215) U8
  | "map_at", [ c; r ] -> rt "zs_map_at" [ "d", u8 c; "hl", u16 r ] U8
  | "vaddr", [ c; y ] -> rt "zh_vaddr" [ "d", u8 c; "e", u8 y ] U16
  | "refresh", [ y; n ] -> rt "zh_refresh" [ "e", u8 y; "b", u8 n ] Void
  | "poke", [ c; y; t ] -> rt "zh_poke" [ "d", u8 c; "e", u8 y; "a", u8 t ] Void
  | "text", [ c; y; t ] ->
    let t = elab sc (Some Str) t in
    if t.t <> Str then err line "%s.text(c, y, a string)" v;
    rt "zh_text" [ "hl", t; "d", u8 c; "e", u8 y ] Void
  | "put", (tb :: c :: y :: n :: from) ->
    let t = rom_table line tb in
    let src = match from with
      | [] -> mk (KStr t.label) U16
      | [ f ] -> mk (B ("+", mk (KStr t.label) U16, u16 f)) U16
      | _ -> err line "%s.put(T, c, y, n [, from])" v in
    rt "zh_put" [ "hl", src; "d", u8 c; "e", u8 y; "b", u8 n ] Void
  | "ROWS", [] -> mk (K s.s_rows) U8
  | "TOP", [] -> mk (K s.s_top) U8
  | "LAST", [] -> mk (K (s.s_h - s.s_rows)) U16
  | _ -> err line "%s.%s: a Scroller hardware has start, show(top), hide, step(dy), tile_at(px, py), flags_at(px, py), \
                   progress(), remaining(), top, at_end(), sub, screen_y(wy), world_line(y), OFF, GONE, map_at(c, row), vaddr(c, y), refresh(y, n), \
                   poke(c, y, t), put(T, c, y, n [, from]), text(c, y, s), ROWS, TOP, LAST" v m

(* Scroller cells, axis x (LIBRARY L5): msxdsl's HScroller's API *)
and hx_call sc line s v m pos =
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  let u16 e = convert line U16 (elab sc (Some U16) e) in
  let rt r a t = mk (Rt (r, a)) t in
  match m, pos with
  | "start", [] -> rt "zsx_begin" [] Void
  | "show", [ l ] -> rt "zsx_show" [ "hl", u16 l ] Void
  | "step", [ d ] -> rt "zsx_step" [ "a", convert line I8 (elab sc (Some I8) d) ] U8
  | "left", [] -> rt "zsx_left_get" [] U16
  | "world_x", [] -> rt "zsx_world_x_get" [] U16
  | "ahead_x", [] -> rt "zsx_ahead_x_get" [] U16
  | "shift", [] -> rt "zsx_shift_get" [] I8
  | "phase_x", [] -> if s.s_smooth = None then mk (K 0) U8 else rt "zsx_phase_get" [] U8
  | "sub", [] -> rt "zsx_sub_get" [] U8
  | "stage", [ k ] when s.s_stages <> [] -> rt "zs_stage" [ "a", u8 k ] Void
  | "STAGES", [] -> mk (K (1 + List.length s.s_stages)) U8
  | "STEPS", [] -> mk (K (match (List.hd !scrollers).s_smooth with Some (st, _) -> st | None -> 1)) U8
  | "col_tile", [ x; y ] -> rt "zsx_col_tile" [ "d", u8 x; "e", u8 y ] U8
  | "tile_at", [ x; y ] -> rt "zsx_tile_at" [ "a", u8 x; "l", u8 y ] U8
  | "flags_at", [ x; y ] -> rt "zsx_flags_at" [ "a", u8 x; "l", u8 y ] U8
  | "span_v", [ x; y0; y1 ] -> rt "zsx_span_v" [ "a", u8 x; "d", u8 y0; "e", u8 y1 ] U8
  | "span_h", [ x0; x1; y ] -> rt "zsx_span_h" [ "a", u8 y; "d", u8 x0; "e", u8 x1 ] U8
  | "progress", [] -> rt "zsx_progress" [] U16
  | "remaining", [] -> rt "zsx_remaining" [] U16
  | "at_end", [] -> mk (Cmp ("!=", rt "zsx_at_end" [] U8, mk (K 0) U8)) Bool
  | "front", [] -> rt "zs_front_get" [] U8
  | "state", [] -> rt "zs_state_get" [] U8
  | "ROWS", [] -> mk (K s.s_rows) U8
  | "TOP", [] -> mk (K s.s_top) U8
  | "LAST", [] -> mk (K (s.s_w - 32)) U16
  | "WIDTH", [] -> mk (K s.s_w) U16
  | _ -> err line "%s.%s: a Scroller cells on axis x has start, show(left), step(dx), left, world_x, ahead_x, shift, \
                   phase_x, col_tile(x, y), tile_at(px, py), flags_at(px, py), span_v(px, y0, y1), \
                   span_h(x0, x1, py), progress(), remaining(), at_end(), front, state, ROWS, TOP, LAST, WIDTH" v m

(* a ROM table named in a call (vdp.copy, view.put): its symbol *)
and rom_table line (e : Syntax.expr) = match e.e with
  | Field ({ e = Name a; _ }, b) when Hashtbl.mem globals (a ^ "." ^ b) ->
    (match Hashtbl.find globals (a ^ "." ^ b) with
     | GRom s, _ -> s
     | _ -> err line "%s.%s is not a ROM table" a b)
  | Name n -> (match Hashtbl.find_opt globals n with
      | Some (GRom s, _) -> s
      | _ -> err line "%s is not a ROM table (const %s: rom u8[] = …)" n n)
  | _ -> err line "a ROM table's name"

(* the MSX's VDP (LIBRARY L24a): vdp.reg(n, v), vdp.write(a, v),
   vdp.read(a), vdp.fill(a, v, n), vdp.copy(T, a [, n]), vdp.blit(T, a, w,
   h), vdp.show(), vdp.hide(), vdp.palette_color(i, r, g, b) (MSX2); the
   tables' addresses: NAMES, PATTERNS, COLORS, SPRITE_ATTRS,
   SPRITE_PATTERNS *)
(* a killed actor with fixed sprites (slot N): its sprites hidden, a layer
   each (msxdsl's kill: hide_lines) *)
(* a slot born by a world's `spawn A once` killed: its spawn's bit set
   (taken: not born again), after the rooms' bits *)
and once_mark ?sc (a : actor_info) slot =
  match List.assoc_opt "__once" a.afields, !worlds with
  | Some f, [] ->
    (* a BitmapWorld of rooms (lib's): its once_take *)
    (match List.find_map (fun (w, _) -> match Hashtbl.find_opt globals ("__" ^ w ^ "_once_take") with
         | Some (GProc p, _) -> Some p | _ -> None) !Lib.bitmap_rooms with
     | Some p ->
       (match sc with Some sc when not (List.mem p.pname sc.proc.calls) -> sc.proc.calls <- p.pname :: sc.proc.calls | _ -> ());
       let id = mk (Ix (f, slot)) U8 in
       [ SIf (mk (Cmp ("!=", id, mk (K 255) U8)) Bool,
              [ SExpr (mk (Callp (p, [ id ])) Void); SSetIx (f, slot, mk (K 255) U8) ], []) ]
     | None -> [])
  | Some f, (_, w) :: _ ->
    let id = mk (Ix (f, slot)) U8 in
    let at = mk (B ("+", mk (K (4 * w.w_h * w.w_cols * w.w_rows)) U16, mk (Cast (mk (B (">>", id, mk (K 3) U8)) U8)) U16)) U16 in
    let bit = mk (B ("<<", mk (K 1) U8, mk (B ("&", id, mk (K 7) U8)) U8)) U8 in
    [ SIf (mk (Cmp ("!=", id, mk (K 255) U8)) Bool,
           [ SSetIx (w.w_taken, at, mk (B ("|", mk (Ix (w.w_taken, at)) U8, bit)) U8);
             SSetIx (f, slot, mk (K 255) U8) ], []) ]
  | _ -> []

and hide_fixed a slot =
  match a.aslot with
  | None -> []
  | Some base ->
    (* (a figure's: every quarter of every layer) *)
    let layers = match a.asprite with
      | Some n -> (match List.assoc_opt n !sheets with Some sh -> sh.layers * sh.quarters | None -> 1)
      | None -> 1 in
    List.init layers (fun k ->
        let n = if a.single then mk (K (base + k * a.amax)) U8 else mk (B ("+", slot, mk (K (base + k * a.amax)) U8)) U8 in
        SCmd (SatHide n))

and vdp_call sc line m args =
  if String.starts_with ~prefix:"zx" !build_target then
    err line "vdp.%s: the MSX's (this build is for %s): put it under when msx:" m !build_target;
  let msx2 = !build_target = "msx2" in
  let u8 e = convert line U8 (elab sc (Some U8) e) and u16 e = convert line U16 (elab sc (Some U16) e) in
  let pos = List.map (function Pos a -> a | Named (n, _) -> err line "vdp.%s: no named arguments (%s)" m n) args in
  let rt r a t = mk (Rt (r, a)) t in
  let table (e : Syntax.expr) = match e.e with
    | Field ({ e = Name a; _ }, b) when Hashtbl.mem globals (a ^ "." ^ b) ->
      (match Hashtbl.find globals (a ^ "." ^ b) with
       | GRom s, _ -> s
       | _ -> err line "vdp.%s: %s.%s is not a ROM table" m a b)
    | Name n -> (match Hashtbl.find_opt globals n with
        | Some (GRom s, _) -> s
        | _ -> err line "vdp.%s: %s is not a ROM table (const %s: rom u8[] = …)" m n n)
    | _ -> err line "vdp.%s: a ROM table's name" m in
  let size (s : sym) = match s.sty with Rom (_, n) | Arr (_, n) -> n | _ -> 0 in
  match m, pos with
  | "NAMES", [] -> mk (K 0x1800) U16
  | "PATTERNS", [] -> mk (K 0x0000) U16
  | "COLORS", [] -> mk (K 0x2000) U16
  | "SPRITE_ATTRS", [] -> mk (K (if msx2 then 0x1E00 else 0x1B00)) U16
  | "SPRITE_PATTERNS", [] -> mk (K 0x3800) U16
  | "reg", [ n; v ] -> rt "zt_vreg" [ "c", u8 n; "b", u8 v ] Void
  | "write", [ a; v ] -> rt "zt_vpoke" [ "hl", u16 a; "e", u8 v ] Void
  | "read", [ a ] -> rt "zt_vpeek" [ "hl", u16 a ] U8
  | "fill", [ a; v; n ] -> rt "zt_vfill" [ "hl", u16 a; "e", u8 v; "bc", u16 n ] Void
  | "copy", (t :: a :: rest) ->
    let s = table t in
    let n, from = match rest with
      | [] -> mk (K (size s)) U16, None
      | [ n ] -> u16 n, None
      | [ n; f ] -> u16 n, Some (u16 f)
      | _ -> err line "vdp.copy(T, address [, bytes [, from]])" in
    let src = match from with
      | None -> mk (KStr s.label) U16
      | Some f -> mk (B ("+", mk (KStr s.label) U16, f)) U16 in
    rt "zt_vcopy" [ "hl", src; "de", u16 a; "bc", n ] Void
  | "blit", [ t; a; w; h ] ->
    let s = table t in
    rt "zt_vblit" [ "hl", mk (KStr s.label) U16; "de", u16 a; "c", u8 w; "b", u8 h ] Void
  | "show", [] -> rt "zt_vshow" [ "a", mk (K 1) U8 ] Void
  | "hide", [] -> rt "zt_vshow" [ "a", mk (K 0) U8 ] Void
  | "palette_table", [ t; off ] ->
    (* a palette among a table's (32 bytes each, from the offset) *)
    if not msx2 then err line "vdp.palette_table: the MSX2's (this build is for %s)" !build_target;
    let s = table t in
    rt "zt_palette" [ "hl", mk (B ("+", mk (KStr s.label) U16, u16 off)) U16 ] Void
  | "line_irq", [ { e = Name ("on" | "off" as w); _ } ] ->
    if not msx2 then err line "vdp.line_irq: the MSX2's";
    rt "zt_line_irq" [ "a", mk (K (if w = "on" then 0x10 else 0)) U8 ] Void
  | "display_page", [ n ] ->
    if not msx2 then err line "vdp.display_page: the MSX2's (this build is for %s)" !build_target;
    rt "zt_display_page" [ "a", u8 n ] Void
  | "palette_color", [ i; r; g; b ] ->
    if not msx2 then err line "vdp.palette_color: the MSX2's (this build is for %s)" !build_target;
    let rb = mk (B ("|", mk (B ("<<", u8 r, mk (K 4) U8)) U8, u8 b)) U8 in
    rt "zt_pal_color" [ "c", u8 i; "e", rb; "a", u8 g ] Void
  | _ -> err line "vdp.%s: the vdp has reg(n, v), write(a, v), read(a), fill(a, v, n), copy(T, a [, n]), \
                   blit(T, a, w, h), show(), hide(), palette_color(i, r, g, b), NAMES, PATTERNS, COLORS, \
                   SPRITE_ATTRS, SPRITE_PATTERNS" m

(* the Spectrum's hardware (LIBRARY L24c): ula.border(c), ula.attr(x, y,
   a), ula.attr_at(x, y), ula.addr(x, py), ula.beep(hz, ms) (constants),
   ula.keys(row), ula.kempston(), ula.SCREEN, ula.ATTRS *)
(* the V9938's command block (rv_vcmd, R#32..R#46) written by the code,
   then issued (zt_vcmd32 / zt_vcmd36) *)
and vcmd_block = { sname = "rv_vcmd"; label = "rv_vcmd"; sty = Arr (U8, 15); owner = ""; init = None; rom = [] }
and vcmd_set off (v : ex) = SSetIx (vcmd_block, mk (K off) U8, v)
and vcmd_word line off (v : ex) =
  let v = convert line U16 v in
  [ vcmd_set off (mk (Cast (mk (B ("&", v, mk (K 255) U16)) U16)) U8);
    vcmd_set (off + 1) (mk (Cast (mk (B (">>", v, mk (K 8) U8)) U16)) U8) ]
(* HMMM / LMMM: (sx, sy of page sp) to (dx, dy of page dp), w x h *)
and vcmd_copy line ~sx ~sy ~sp ~dx ~dy ~dp ~w ~h op =
  [ vcmd_set 0 sx; vcmd_set 1 (mk (K 0) U8); vcmd_set 2 sy; vcmd_set 3 sp;
    vcmd_set 4 dx; vcmd_set 5 (mk (K 0) U8); vcmd_set 6 dy; vcmd_set 7 dp ]
  @ vcmd_word line 8 w @ vcmd_word line 10 h
  @ [ vcmd_set 13 (mk (K 0) U8); vcmd_set 14 (mk (K op) U8); SExpr (mk (Rt ("zt_vcmd32", [])) Void) ]

and image_call sc line i m args =
  let im = List.assoc i !images in
  let pos = List.map (function Syntax.Pos a -> a | Named (n, _) -> err line "%s.%s: no named arguments (%s)" i m n) args in
  match m, pos with
  | "W", [] -> mk (K im.im_w) U8
  | "H", [] -> mk (K im.im_h) U8
  | "LINES", [] -> mk (K im.im_lines) U16
  | "count", [] -> mk (K im.im_count) U8
  | "page", [] -> mk (V im.im_page) U8
  | "y", [] -> mk (V im.im_y) U8
  | ("load" | "draw" | "draw_t"), _ -> err line "%s.%s: a statement" i m
  | _ -> err line "%s.%s: an image has load(page, y), draw(i, x, y, page), draw_t(i, x, y, page), W, H, LINES, count, page, y, cx[i], cy[i]" i m

and image_stmt sc line i m args =
  let im = List.assoc i !images in
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  let tbl nm = match Hashtbl.find_opt globals (i ^ "." ^ nm) with Some (GRom s, _) -> s | _ -> assert false in
  match m, args with
  | "load", [ page; y ] ->
    let p = u8 page and yy = u8 y in
    (* the first 128-byte line: page * 256 + y (screen 5), page * 512 + y * 2
       (screen 8: two a line) *)
    let k16 n = mk (K n) U16 and w16 e = mk (Cast e) U16 in
    let first = if im.im_mode = 8
      then mk (B ("+", mk (B ("<<", w16 (mk (V im.im_page) U8), mk (K 9) U8)) U16, mk (B ("<<", w16 (mk (V im.im_y) U8), mk (K 1) U8)) U16)) U16
      else mk (B ("|", mk (B ("<<", w16 (mk (V im.im_page) U8), mk (K 8) U8)) U16, w16 (mk (V im.im_y) U8))) U16 in
    let chunks = if im.im_chunks = [] then [ (0, im.im_lines, 0, (tbl "data").label, im.im_bank) ] else im.im_chunks in
    [ SSet (im.im_page, p); SSet (im.im_y, yy) ]
    @ List.map (fun (k, cnt, off, label, bank) ->
        SExpr (mk (Rt ((if bank > 0 then "zt_img_load_b" else "zt_img_load"),
                       [ "b", mk (K (cnt land 255)) U8; "hl", mk (B ("+", mk (KStr label) U16, k16 off)) U16;
                         "de", mk (B ("+", first, k16 k)) U16 ] @ (if bank > 0 then [ "a", mk (K bank) U8 ] else []))) Void)) chunks
  | ("draw" | "draw_t"), [ k; x; y; page ] ->
    let kk = u8 k in
    let sx = mk (Ix (tbl "cx", kk)) U8 and sy = mk (B ("+", mk (Ix (tbl "cy", kk)) U8, mk (V im.im_y) U8)) U8 in
    vcmd_copy line ~sx ~sy ~sp:(mk (V im.im_page) U8) ~dx:(u8 x) ~dy:(u8 y) ~dp:(u8 page)
      ~w:(mk (K im.im_w) U16) ~h:(mk (K im.im_h) U16) (if m = "draw" then 0xD0 else 0x98)
  | _ -> err line "%s.%s: load(page, y), draw(i, x, y, page), draw_t(i, x, y, page)" i m

and ula_call sc line m args =
  (* (the MSX's cells, game … cells: ula.attr there, msxcell.asm's
     zx_ula_attr, its attribute the Spectrum's) *)
  if not (String.starts_with ~prefix:"zx" !build_target) && not (!msx_cells && m = "attr") then
    err line "ula.%s: the ZX Spectrum's (this build is for %s): put it under when zx:" m !build_target;
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  let pos = List.map (function Pos a -> a | Named (n, _) -> err line "ula.%s: no named arguments (%s)" m n) args in
  let const e = match (elab sc None e).k with K n -> n | _ -> err line "ula.%s: a constant" m in
  match m, pos with
  | "SCREEN", [] -> mk (K 0x4000) U16
  | "ATTRS", [] -> mk (K 0x5800) U16
  | "border", [ c ] -> mk (Rt ("zx_ula_border", [ "a", u8 c ])) Void
  | "attr", [ x; y; a ] -> mk (Rt ("zx_ula_attr", [ "d", u8 x; "e", u8 y; "a", u8 a ])) Void
  | "attr_at", [ x; y ] -> mk (Rt ("zx_ula_attr_at", [ "d", u8 x; "e", u8 y ])) U8
  | "addr", [ x; py ] -> mk (Rt ("zx_ula_addr", [ "a", u8 x; "e", u8 py ])) U16
  | "keys", [ r ] -> mk (Rt ("zx_ula_keys", [ "a", u8 r ])) U8
  | "kempston", [] -> mk (Rt ("zx_ula_kempston", [])) U8
  | ("shadow" | "bank" | "draw_to"), _ when !build_target <> "zx128" -> err line "ula.%s: the 128K's" m
  | ("shadow" | "bank" | "draw_to"), _ when !worlds <> [] || !scrollers <> [] ->
    err line "ula.%s: a world or a scroller on the 128K uses bank 7 and the second screen itself" m
  | "draw_to", [ n ] ->
    (* the runtime's drawing routines moved to screen 5 or 7 (zx_flip);
       bank 7 kept at 0xC000 for it *)
    if !build_target <> "zx128" then err line "ula.draw_to: the 128K's";
    let v = const n in
    if v <> 5 && v <> 7 then err line "ula.draw_to 5 or 7 (the screens of banks 5 and 7)";
    bank7 := true;
    mk (Rt ("zx_ula_draw_to", [ "a", mk (K v) U8 ])) Void
  | "shadow", [ { e = Name ("on" | "off" as w); _ } ] ->
    mk (Rt ("zx_ula_shadow", [ "a", mk (K (if w = "on" then 8 else 0)) U8 ])) Void
  | "bank", [ n ] ->
    (* bank n at 0xC000: what the game keeps there is its own (the home's
       code must end under 0xC000: the assembler checks rom_end) *)
    ula_bank_used := true;
    mk (Rt ("zx_ula_bank", [ "a", u8 n ])) Void
  | "cell", (x :: y :: t :: a :: from) ->
    (* 8 bytes of a ROM table (from a byte offset) and an attribute *)
    let tb = rom_table line t in
    let src = match from with
      | [] -> mk (KStr tb.label) U16
      | [ f ] -> mk (B ("+", mk (KStr tb.label) U16, convert line U16 (elab sc (Some U16) f))) U16
      | _ -> err line "ula.cell(x, y, T, a [, from])" in
    mk (Rt ("zx_ula_cell", [ "hl", src; "b", u8 x; "c", u8 y; "a", u8 a ])) Void
  | "beep", [ hz; ms ] ->
    (* half periods, and each one's delay in 26 T iterations (less the
       half period's own ~70 T), at the machine's clock *)
    let hz = const hz and ms = const ms in
    if hz < 20 || hz > 20000 then err line "ula.beep: %d Hz (20 to 20000)" hz;
    let clock = if !build_target = "zx128" then 3546900 else 3500000 in
    let halves = max 1 (2 * hz * ms / 1000) in
    if halves > 65535 then err line "ula.beep: too long";
    let delay = max 1 ((clock / (2 * hz) - 70) / 26) in
    mk (Rt ("zx_ula_beep", [ "hl", mk (K halves) U16; "d", mk (K (delay lsr 8)) U8; "e", mk (K (delay land 255)) U8 ])) Void
  | _ -> err line "ula.%s: the ula has border(c), attr(x, y, a), attr_at(x, y), addr(x, py), cell(x, y, T, a [, from]), \
                   beep(hz, ms), keys(row), kempston(), SCREEN, ATTRS" m

(* a slot of a pool: A[i], a loop's g, a singleton's name *)
and slot_of sc line (obj : Syntax.expr) =
  match obj.e with
  | Index ({ e = Name n; _ }, i) ->
    (match actor_named n with
     | Some a -> a, convert line U8 (elab sc (Some U8) i)
     | None -> err line "%s is not an actor" n)
  | Name n ->
    (match List.assoc_opt n sc.vars with
     | Some s when Hashtbl.mem pools s.label -> Hashtbl.find pools s.label, mk (V s) U8
     | Some _ -> err line "%s is not a slot of a pool (for g in Pool gives one)" n
     | None ->
       match singleton_named n with
       | Some a -> a, mk (K 0) U8
       | None -> err line "%s is not an actor's slot" n)
  | _ -> err line "A[i].field, g.field or hero.field"

and call_method sc line p slot args =
  let decl = match p.decl with Some d -> d | None -> err line "%s cannot be called" p.pname in
  let rest = List.tl p.params in
  if List.length args > List.length decl.params then err line "%s takes %d values" p.pname (List.length decl.params);
  let actual = List.mapi (fun i (ps : Syntax.param) ->
      let s = List.nth rest i in
      let arg = match List.find_map (function Named (n, a) when n = ps.pname -> Some a | _ -> None) args with
        | Some a -> Some a
        | None -> (match List.nth_opt args i with Some (Pos a) -> Some a | _ -> None) in
      match arg, ps.pdefault with
      | Some a, _ | None, Some a -> convert line s.sty (elab sc (Some s.sty) a)
      | None, None -> err line "%s needs %s" p.pname ps.pname) decl.params in
  if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
  mk (Callp (p, convert line U8 slot :: actual)) p.ret

and spawn_call sc line a args =
  List.iter (function
      | Named (n, _) -> if not (List.mem_assoc n a.afields) then err line "%s has no field %s" a.an n
      | Pos _ -> err line "spawn %s(field = value, …)" a.an) args;
  (* the fields given, and those whose default is not a constant: the
     parameters; the constant defaults: in the procedure *)
  let value f = match List.find_map (function Named (n, x) when n = f -> Some x | _ -> None) args with
    | Some x -> Some x
    | None -> (match List.assoc_opt f a.adefaults with Some (Some d) -> Some d | _ -> None) in
  let given, consts = List.fold_right (fun (f, arr) (g, c) ->
      match value f with
      | Some x when List.exists (function Named (n, _) -> n = f | _ -> false) args || not (is_const_expr x { sc with cenv = a.acenv }) -> f :: g, c
      | Some x -> g, (f, convert line (elem_ty arr) (const_of line (Some (elem_ty arr)) (eval a.acenv x))) :: c
      | None -> g, c) a.afields ([], []) in
  let p = spawn_proc a given consts in
  let actual = List.map (fun prm ->
      let x = Option.get (value prm.sname) in
      convert line prm.sty (elab sc (Some prm.sty) x)) p.params in
  if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
  mk (Callp (p, actual)) I8

(* ---- statements *)

let new_local sc line name t =
  if List.mem_assoc name sc.vars then err line "%s is already defined" name;
  (match Hashtbl.find_opt globals name with
   | Some (_, l) -> err line "%s is the name of a global (line %d): choose another" name l
   | None -> ());
  (* a name a block before used (two loops' k): its variable again, of
     the same type; another type, another label *)
  let label = Printf.sprintf "l_%s_%s" sc.proc.pname name in
  match List.find_opt (fun (l : sym) -> l.label = label) sc.proc.locals with
  | Some old when old.sty = t -> sc.vars <- (name, old) :: sc.vars; old
  | prev ->
    let label = if prev = None then label else
        let rec fresh k = let l = Printf.sprintf "%s_%d" label k in
          if List.exists (fun (x : sym) -> x.label = l) sc.proc.locals then fresh (k + 1) else l in fresh 2 in
    let s = { sname = name; label; sty = t; owner = sc.proc.pname; init = None; rom = [] } in
    sc.vars <- (name, s) :: sc.vars;
    sc.proc.locals <- sc.proc.locals @ [ s ];
    s

(* music S: an MML song (the other player stopped) or a PT3 module *)
let pt3s : (string * (string * string * int)) list ref = ref []
let mml_songs () = List.exists (fun n -> not (List.mem_assoc n !pt3s) && not (List.mem n !scc_songs) && not (List.mem n !beeper_songs)) !songs
let scc_stop () = if !scc_songs <> [] then [ SExpr (mk (Rt ("rt_scc_stop", [])) Void) ] else []
let music_stop () =
  (if !beeper_songs <> [] then [ SExpr (mk (Rt ("zbs_stop", [])) Void) ] else [])
  @ (if mml_songs () then [ SExpr (mk (Rt ("rt_music_stop", [])) Void) ] else [])
  @ (if !pt3s <> [] then [ SExpr (mk (Rt ("rt_pt3_stop", [])) Void) ] else [])
  @ scc_stop ()
let music_play n (s : sym) =
  match List.assoc_opt n !pt3s with
  | _ when List.mem n !beeper_songs -> [ SExpr (mk (Rt ("zbs_play", [ "hl", mk (KStr s.label) U16 ])) Void) ]
  | _ when List.mem n !scc_songs ->
    (if mml_songs () then [ SExpr (mk (Rt ("rt_music_stop", [])) Void) ] else [])
    @ (if !pt3s <> [] then [ SExpr (mk (Rt ("rt_pt3_stop", [])) Void) ] else [])
    @ [ SExpr (mk (Rt ("rt_scc_play", [ "hl", mk (KStr s.label) U16 ])) Void) ]
  | Some (nt, vt, flags) ->
    (if mml_songs () then [ SExpr (mk (Rt ("rt_music_stop", [])) Void) ] else [])
    @ scc_stop ()
    @ [ SExpr (mk (Rt ("rt_pt3_play", [ "hl", mk (KStr s.label) U16; "de", mk (KStr nt) U16; "bc", mk (KStr vt) U16;
                                         "a", mk (K flags) U8 ])) Void) ]
  | None ->
    (if !pt3s <> [] then [ SExpr (mk (Rt ("rt_pt3_stop", [])) Void) ] else [])
    @ scc_stop ()
    @ [ SExpr (mk (Rt ("rt_music_play", [ "hl", mk (KStr s.label) U16 ])) Void) ]

(* a scene's music (SPEC §A8, AMB §L19): music S plays S as the scene
   begins, music keep lets the song go on, no music stops it *)
let scene_music (sd : Syntax.scene) =
  if !songs = [] then begin
    (* (no songs: a music S names nothing; none and keep are fine) *)
    (match List.assoc_opt "music" sd.sopts with
     | Some (Some { Syntax.e = Name ("keep" | "none"); _ }) | None -> ()
     | Some (Some { Syntax.e = Name n; at }) when not !no_music -> err at "music %s: the game has no songs" n
     | Some _ -> ());
    []
  end
  else match List.assoc_opt "music" sd.sopts with
    | Some (Some { Syntax.e = Name "keep"; _ }) -> []
    | Some (Some { Syntax.e = Name n; at }) ->
      (match Hashtbl.find_opt globals n with
       | Some (GRom s, _) when List.mem n !songs -> music_play n s
       | _ -> err at "%s is not a song" n)
    | Some _ -> err 0 "music SONG, or music keep"
    | None -> music_stop ()

(* the main loop of run (SPEC §A8): wait for the frame, the sprites, then
   either the next scene's enter (in a frame of its own) or the scene's
   update and every live actor's *)
(* a screen chosen by the code before run (screen bitmap16): run keeps it *)
let screen_set = ref false
(* game … loading "f.png" (the Spectrum): the screen's 6912 bytes as the
   snapshot and the tape hold them, the picture at the top; "" without;
   with title "t.png": the title's (the screen the game starts on), and
   loading_tape the loading picture's, the tape's while it loads (its
   last block the title then) *)
let loading = ref ""
let loading_tape = ref ""

let run_loop sc line first =
  let enter = Option.get (Hashtbl.find_opt helper_by_name "zt_enter")
  and update = Option.get (Hashtbl.find_opt helper_by_name "zt_update") in
  List.iter (fun p -> if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls) [ enter; update ];
  ignore line;
  let v s = mk (V s) s.sty in
  (* leaving the rules' out scene: the record (LIBRARY L20, D30) *)
  let best = match lib_const "__OUT", Hashtbl.find_opt globals "__best" with
    | Some (VStr o), Some (GProc p, _) ->
      (match List.find_opt (fun x -> x.sc_name = o) !scenes with
       | Some x ->
         if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
         [ SIf (mk (Cmp ("==", v zt_scene, mk (K (x.sc_index + 1)) U8)) Bool, [ SExpr (mk (Callp (p, [])) Void) ], []) ]
       | None -> [])
    | _ -> [] in
  (* the library's start-up (the tiles of the actors drawn with cells) *)
  let boot = match Hashtbl.find_opt globals "__lib_boot" with
    | Some (GProc p, _) ->
      if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
      [ SExpr (mk (Callp (p, [])) Void) ]
    | _ -> [] in
  (* (a world of rooms drawn in screen 5: its screen from the start) *)
  (if !screen_set then [] else SCmd (Screen (if !Lib.bitmap_rooms <> [] then "bitmap16" else if !loading <> "" then "keep" else "tiles")) :: !font_after_screen ())
  @ boot
  @ [ SSet (zt_next, mk (K (first.sc_index + 1)) U8);
    (* sprites masked: the flush waits the step's last frame itself (its
       clock starts at that interrupt, zxbeam.asm): the loop waits one
       frame fewer, the input read there *)
    SLoop ((if !sprite_mode = "masked" && String.starts_with ~prefix:"zx" !build_target && !uses_dl
            then (uses_ticks := true; [ SCmd (WaitTick (!Lib.tick - 1)) ])
            else if !Lib.tick > 1 then (uses_ticks := true; [ SCmd (WaitTick !Lib.tick) ]) else [ SCmd WaitFrame ])
           @ (if !worlds <> [] then [ SExpr (mk (Rt ("zw_present", [])) Void) ] else [])
           @ (if !figs <> [] then [ SExpr (mk (Rt ("zf_flush", [])) Void) ] else [])
           @ (if !uses_dl then [ SCmd FlushSprites ] else [])
           @ [ SIf (mk (Cmp ("!=", v zt_next, mk (K 0) U8)) Bool,
                    (if onebank () then [ SExpr (mk (Rt ("zs_leave", [])) Void) ] else [])
                    @ best @ [ SSet (zt_scene, v zt_next); SSet (zt_next, mk (K 0) U8); SSet (zt_timer, mk (K 0) U16); SSet (zt_frozen, mk (K 0) U8);
                      SExpr (mk (Callp (enter, [])) Void) ],
                    [ SSet (zt_timer, mk (B ("+", v zt_timer, mk (K 1) U16)) U16);
                      SExpr (mk (Callp (update, [])) Void) ]) ]) ]

(* ---- scripts (SPEC §A7, msxdsl's @script): a state machine; its state
   (pc: 0 the start, k a resume point, 255 done; the wait's counter; move
   to's target; the lets and the loops across a suspension) in fields *)
type sctx = { s_name : string; s_pc : sym; s_w : sym; mutable s_k : int }
let cur_script : sctx option ref = ref None
let script_bodies : (string * string, Syntax.stmt list) Hashtbl.t = Hashtbl.create 8
let movers : (string, proc) Hashtbl.t = Hashtbl.create 8

let rec suspends (l : Syntax.stmt list) =
  List.exists (fun (st : Syntax.stmt) ->
      match st.s with
      | Cmd ("wait", [ { e = Name "frame"; _ } ], _) -> false
      | Cmd ("wait", [ _ ], _) | NextFrame | Until _ | MoveTo _ -> true
      | If (arms, els) -> List.exists (fun (_, b) -> suspends b) arms || suspends els
      | While (_, b) | Loop b | Repeat (_, b) | For (_, _, b) -> suspends b
      | _ -> false) l

(* a suspension in the script being typed: its context, a new resume
   point, self *)
let script_point sc line =
  match !cur_script with
  | None -> err line "wait N, next frame, until and move to belong to a script"
  | Some c ->
    c.s_k <- c.s_k + 1;
    if c.s_k > 254 then err line "a script has 254 suspensions at most";
    let self = match List.assoc_opt "self" sc.vars with
      | Some s -> mk (V s) U8 | None -> err line "a script runs in an actor" in
    c, c.s_k, self

(* the fields a script needs, and its body with the lets made assignments
   and the loops that suspend made whiles over fields *)
let script_fields (sname : string) line (body : Syntax.stmt list) =
  let fields = ref [ "__" ^ sname ^ "_pc", Syntax.TyName "u8"; "__" ^ sname ^ "_w", Syntax.TyName "u8" ] in
  let add n t = if not (List.mem_assoc n !fields) then fields := !fields @ [ n, t ] in
  let mk s l = { Syntax.s; line = l } and e x l = { Syntax.e = x; at = l } in
  let rec no_jump (b : Syntax.stmt list) =
    List.iter (fun (st : Syntax.stmt) -> match st.s with
        | Break | Continue -> err st.line "break or continue in a script's for or repeat that suspends: write a while"
        | If (arms, els) -> List.iter (fun (_, b) -> no_jump b) arms; no_jump els
        | _ -> ()) b in
  let rec tr (b : Syntax.stmt list) =
    List.concat_map (fun (st : Syntax.stmt) ->
        let l = st.line in
        match st.s with
        | Local (n, Some t, x) -> add n t; [ mk (Assign (e (Name n) l, x)) l ]
        | Local (n, None, _) -> err l "let %s: in a script a let lives in the actor: give its type (let %s: u8 = …)" n n
        | MoveTo _ ->
          add ("__" ^ sname ^ "_tx") (Syntax.TyName "__x"); add ("__" ^ sname ^ "_ty") (Syntax.TyName "__y");
          add ("__" ^ sname ^ "_m") (Syntax.TyName "u8"); [ st ]
        | For (v, { e = Range (a, z, incl); _ }, body) when suspends body ->
          no_jump body;
          let fin = "__" ^ v ^ "_end" in
          add v (Syntax.TyName "u8"); add fin (Syntax.TyName "u8");
          [ mk (Assign (e (Name v) l, a)) l; mk (Assign (e (Name fin) l, z)) l;
            mk (While (e (Compare (e (Name v) l, [ (if incl then "<=" else "<"), e (Name fin) l ])) l,
                       tr body @ [ mk (Aug ("+", e (Name v) l, e (Int 1) l)) l ])) l ]
        | For (_, _, body) when suspends body -> err l "a script's for that suspends counts over a range (for i in a..b)"
        | Repeat (n, body) when suspends body ->
          no_jump body;
          let c = Printf.sprintf "__rep%d" l in
          add c (Syntax.TyName "u8");
          [ mk (Assign (e (Name c) l, n)) l;
            mk (While (e (Compare (e (Name c) l, [ "!=", e (Int 0) l ])) l,
                       mk (Aug ("-", e (Name c) l, e (Int 1) l)) l :: tr body)) l ]
        | If (arms, els) -> [ mk (If (List.map (fun (c, b) -> c, tr b) arms, tr els)) l ]
        | While (c, b) -> [ mk (While (c, tr b)) l ]
        | Loop b -> [ mk (Loop (tr b)) l ]
        | For (v, it, b) -> [ mk (For (v, it, tr b)) l ]
        | Repeat (n, b) -> [ mk (Repeat (n, tr b)) l ]
        | _ -> [ st ]) b in
  ignore line;
  let body = tr body in
  !fields, body

let rec stmts sc (l : Syntax.stmt list) = List.concat_map (stmt sc) l

(* an actor drawn with cells (LIBRARY L22): its cells erased as it dies
   (its library method cells_erase_) *)
and erase_cells sc line a slot =
  match List.assoc_opt "cells_erase_" a.amethods with
  | Some p -> [ SExpr (call_method sc line p slot []) ]
  | None -> []

(* sound … volume n: the next effect's volume set first (rt_sfx_vol);
   none: nothing (the effect as written) *)
and sound_volume sc line opts =
  match List.assoc_opt "volume" opts with
  | Some (Some e) ->
    uses_volume := true;
    [ SExpr (mk (Rt ("rt_sfx_vol", [ "a", convert line U8 (elab sc (Some U8) e) ])) Void) ]
  | _ -> []

and stmt sc (st : Syntax.stmt) : st list =
  let line = st.line in
  let block b = stmts { sc with loop_depth = sc.loop_depth } b in
  match st.s with
  | Pass -> []
  | Break -> if sc.loop_depth = 0 then err line "break outside a loop"; [ SBreak ]
  | Continue -> if sc.loop_depth = 0 then err line "continue outside a loop"; [ SContinue ]
  | Return None when !cur_script <> None ->
    let c = Option.get !cur_script in
    [ SSetIx (c.s_pc, self_ex sc line, mk (K 255) U8); SReturn None ]
  | Return None ->
    if sc.proc.ret <> Void then err line "%s returns a %s" sc.proc.pname (show_ty sc.proc.ret);
    [ SReturn None ]
  | Cmd ("wait", [ e ], []) when !cur_script <> None && e.e <> Name "frame" ->
    let c, k, self = script_point sc line in
    let w = mk (Ix (c.s_w, self)) U8 in
    [ SSetIx (c.s_w, self, convert line U8 (elab sc (Some U8) e)); SResume k;
      SIf (mk (Cmp ("!=", w, mk (K 0) U8)) Bool,
           [ SSetIx (c.s_w, self, mk (B ("-", w, mk (K 1) U8)) U8); SSetIx (c.s_pc, self, mk (K k) U8); SReturn None ], []) ]
  | NextFrame ->
    let c, k, self = script_point sc line in
    [ SSetIx (c.s_pc, self, mk (K k) U8); SReturn None; SResume k ]
  | Until cnd ->
    let c, k, self = script_point sc line in
    [ SResume k; SIf (mk (Not (cond sc cnd)) Bool, [ SSetIx (c.s_pc, self, mk (K k) U8); SReturn None ], []) ]
  | MoveTo (x, y, opts) ->
    (* the target once; a step a frame of at most speed on each axis; on
       in the frame it is reached or after max(n, 1) steps (msxdsl's
       MoveTo) *)
    let c, k, self = script_point sc line in
    let l = line in
    let e d = { Syntax.e = d; at = l } and mks d = { Syntax.s = d; line = l } in
    let f n = "__" ^ c.s_name ^ "_" ^ n in
    let speed = match List.assoc_opt "speed" opts with Some (Some s) -> s | _ -> err line "move to (x, y) speed s [max n]" in
    let mx = match List.assoc_opt "max" opts with Some (Some n) -> n | _ -> e (Int 255) in
    List.iter (fun (o, _) -> if not (List.mem o [ "speed"; "max" ]) then err line "move to … %s?" o) opts;
    let setup = [ mks (Assign (e (Name (f "tx")), x)); mks (Assign (e (Name (f "ty")), y));
                  mks (Assign (e (Name (f "m")), e (Call (e (Name "max"), [ Pos mx; Pos (e (Int 1)) ])))) ] in
    let axis v t =
      let vv = e (Name v) and tt = e (Name t) in
      mks (If ([ e (Compare (vv, [ "<", tt ])),
                 [ mks (If ([ e (Compare (e (Binop ("-", tt, vv)), [ ">", speed ])), [ mks (Aug ("+", vv, speed)) ] ],
                            [ mks (Assign (vv, tt)) ])) ];
                 e (Compare (vv, [ ">", tt ])),
                 [ mks (If ([ e (Compare (e (Binop ("-", vv, tt)), [ ">", speed ])), [ mks (Aug ("-", vv, speed)) ] ],
                            [ mks (Assign (vv, tt)) ])) ] ], [])) in
    let stepping = [ axis "x" (f "tx"); axis "y" (f "ty"); mks (Aug ("-", e (Name (f "m")), e (Int 1))) ] in
    let arrived = e (Binop ("or", e (Binop ("and", e (Compare (e (Name "x"), [ "==", e (Name (f "tx")) ])),
                                            e (Compare (e (Name "y"), [ "==", e (Name (f "ty")) ])))),
                            e (Compare (e (Name (f "m")), [ "==", e (Int 0) ])))) in
    (* the step: a method of the actor, one per speed, shared by the move
       tos of the script that use it *)
    let a = Option.get sc.actor in
    let key = Printf.sprintf "%s|%s|%s" a.an c.s_name (try show_value (eval sc.cenv speed) with Syntax.Error _ -> string_of_int line) in
    let stepper = match Hashtbl.find_opt movers key with
      | Some p -> p
      | None ->
        let name = Printf.sprintf "%s__%s_move%d" a.an c.s_name (Hashtbl.length movers) in
        let me = { sname = "self"; label = Printf.sprintf "a_%s_self" name; sty = U8; owner = name; init = None; rom = [] } in
        let p = new_helper name Bool [ me ] [] [] in
        let psc = { proc = p; vars = [ "self", me ]; loop_depth = 0; actor = sc.actor; cenv = sc.cenv } in
        let saved = !cur_script in
        cur_script := None;
        p.body <- stmts psc stepping @ [ SReturn (Some (cond psc arrived)) ];
        cur_script := saved;
        Hashtbl.replace movers key p; p in
    if not (List.mem stepper.pname sc.proc.calls) then sc.proc.calls <- stepper.pname :: sc.proc.calls;
    stmts sc setup @ [ SResume k ]
    @ [ SIf (mk (Not (mk (Callp (stepper, [ self ])) Bool)) Bool, [ SSetIx (c.s_pc, self, mk (K k) U8); SReturn None ], []) ]
  | Step n ->
    let a = match sc.actor with Some a -> a | None -> err line "step %s: in an actor's method" n in
    (match List.assoc_opt n a.ascripts with
     | Some (p, _) ->
       if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
       [ SExpr (mk (Callp (p, [ self_ex sc line ])) Void) ]
     | None -> err line "%s has no script %s" a.an n)
  | Restart (obj, n) ->
    let a, slot = match obj with
      | None -> (match sc.actor with Some a -> a, self_ex sc line | None -> err line "restart %s: in an actor's method, or X[i].restart %s" n n)
      | Some o -> slot_of sc line o in
    (match List.assoc_opt n a.ascripts with
     | Some (_, pc) -> [ SSetIx (pc, slot, mk (K 0) U8) ]
     | None -> err line "%s has no script %s" a.an n)
  | Return (Some e) ->
    if sc.proc.ret = Void then err line "%s returns nothing" sc.proc.pname;
    [ SReturn (Some (convert line sc.proc.ret (elab sc (Some sc.proc.ret) e))) ]
  | Go n ->
    (match List.find_opt (fun x -> x.sc_name = n) !scenes with
     | Some x -> [ SSet (zt_next, mk (K (x.sc_index + 1)) U8) ]
     | None -> err line "%s is not a scene" n)
  | Run n ->
    (match List.find_opt (fun x -> x.sc_name = n) !scenes with
     | Some x -> run_loop sc line x
     | None -> err line "%s is not a scene" n)
  | NewGame ->
    (* the per-game values back, the worlds forgotten (LIBRARY L20) *)
    List.map (fun (s, v) -> SSet (s, match v with Some v -> const_of line (Some s.sty) v | None -> mk (K 0) s.sty)) !per_game
    @ (if !worlds <> [] then [ SExpr (mk (Rt ("zw_forget", [])) Void) ] else [])
  | Kill ->
    let a = match sc.actor with Some a -> a | None -> err line "kill: only in an actor's method" in
    once_mark ~sc a (self_ex sc line)
    @ erase_cells sc line a (self_ex sc line)
    @ [ SSetIx (a.alive, self_ex sc line, mk (K 0) U8) ] @ hide_fixed a (self_ex sc line)
    @ [ SReturn (if sc.proc.ret = Void then None else Some (mk (K 0) sc.proc.ret)) ]
  | Expr { e = Call ({ e = Field ({ e = Name t; _ }, "turn"); _ }, args); _ }
    when List.mem_assoc t !figs && not (List.mem_assoc t sc.vars) ->
    (* a large sprite's frames turned the other way, mirrored in place
       (zf_turn): drawn so from now on, at no cost; again: back. With f,
       n: its frames f .. f + n - 1 only (a turn spread over steps) *)
    let fg = List.assoc t !figs in
    if fg.fg_shifts <> 1 then err line "%s.turn(): a sheet with shifts 1, for now" t;
    if fg.fg_mirrored then err line "%s.turn(): a sheet without mirror (draw … flip has its frames turned)" t;
    fig_turn := true;
    let u8 e = convert line U8 (elab sc (Some U8) e) in
    let a, b = match args with
      | [] -> mk (K fg.fg_first) U8, mk (K fg.fg_frames) U8
      | [ Pos f; Pos n ] -> (if fg.fg_first = 0 then u8 f else mk (B ("+", u8 f, mk (K fg.fg_first) U8)) U8), u8 n
      | _ -> err line "%s.turn(), or %s.turn(f, n): its frames f .. f + n - 1" t t in
    [ SExpr (mk (Rt ("zf_turn", [ "a", a; "b", b ])) Void) ]
  | Expr { e = Call ({ e = Field ({ e = Name i; _ }, (("load" | "draw" | "draw_t") as m)); _ }, _); _ }
    when List.mem_assoc i !images && not (List.mem_assoc i sc.vars) && String.starts_with ~prefix:"zx" !build_target ->
    err line "%s.%s: the MSX2's VRAM pages; on the Spectrum a Canvas's blit(%s, i, x, y)" i m i
  | Expr { e = Call ({ e = Field ({ e = Name i; _ }, (("load" | "draw" | "draw_t") as m)); _ }, args); _ }
    when List.mem_assoc i !images && not (List.mem_assoc i sc.vars) ->
    image_stmt sc line i m (List.map (function Syntax.Pos a -> a | Named (n, _) -> err line "%s.%s: no named arguments (%s)" i m n) args)
  | Expr { e = Call ({ e = Field ({ e = Name c; _ }, m); _ }, args); _ }
    when (match !canvas with Some (n, _) -> n = c | None -> false) && not (List.mem_assoc c sc.vars)
         && String.starts_with ~prefix:"zx" !build_target ->
    (* the Spectrum's Canvas (D20): the CPU draws on the back page *)
    let u8 e = convert line U8 (elab sc (Some U8) e) in
    let pos = List.map (function Syntax.Pos a -> a | Named (n, _) -> err line "%s.%s: no named arguments (%s)" c m n) args in
    let k n = mk (K n) U8 in
    let col x = mk (B (">>", u8 x, k 3)) U8 in
    let u16 e = convert line U16 (elab sc (Some U16) e) in
    let cols x w = (* the character columns from x's to the one of x + w - 1 (w up to 256) *)
      mk (Cast (mk (B ("-", mk (B (">>", mk (B ("+", mk (B ("+", u16 x, u16 w)) U16, mk (K 7) U16)) U16, mk (K 3) U8)) U16,
                       mk (B (">>", u16 x, mk (K 3) U8)) U16)) U16)) U8 in
    let two = !zx_canvas_pages = 2 in
    let show = SExpr (mk (Rt ("zc_show", [])) Void) in
    (match m, pos with
     | "show", [] -> [ SSet (zc_posted, k 0); show ]
     | "flip", [] when two ->
       [ SSet (zc_posted, mk (V zc_front) U8); SSet (zc_front, mk (V zc_back) U8); SSet (zc_back, mk (V zc_posted) U8);
         SSet (zc_posted, k 0); show ]
     | ("flip" | "present"), [] when not two -> []
     | "present", [] -> [ SSet (zc_posted, k 1) ]
     | ("blit" | "blit_t"), [ { e = Name i; _ }; kk; x; y ] when List.mem_assoc i !images ->
       let im = List.assoc i !images in
       let tbl nm = match Hashtbl.find_opt globals (i ^ "." ^ nm) with Some (GRom s, _) -> s | _ -> assert false in
       let src = mk (B ("+", mk (KStr (tbl "data").label) U16, mk (Ix (tbl "cells", u8 kk)) U16)) U16 in
       [ SExpr (mk (Rt ("zc_blit", [ "hl", src; "d", col x; "e", u8 y; "b", k (im.im_w / 8); "c", k im.im_h;
                                     "a", k (if m = "blit" then 0 else 1) ])) Void) ]
     | "fill", [ x; y; w; h; cc ] ->
       [ SExpr (mk (Rt ("zc_fill", [ "d", col x; "e", u8 y; "b", cols x w; "c", u8 h; "a", u8 cc ])) Void) ]
     | "clear", [ cc ] ->
       [ SExpr (mk (Rt ("zc_fill", [ "d", k 0; "e", k 0; "b", k 32; "c", k 192; "a", u8 cc ])) Void) ]
     | "restore", [ x; y; w; h; page ] ->
       [ SExpr (mk (Rt ("zc_copy", [ "d", col x; "e", u8 y; "b", cols x w; "c", u8 h; "a", u8 page ])) Void) ]
     | "copy_page", [ page ] ->
       [ SExpr (mk (Rt ("zc_copy", [ "d", k 0; "e", k 0; "b", k 32; "c", k 192; "a", u8 page ])) Void) ]
     | _ -> err line "%s.%s: a Canvas has show(), flip(), present(), blit(IMG, i, x, y), blit_t(…), fill(x, y, w, h, c), clear(c), \
                      restore(x, y, w, h, page), copy_page(page), front, back, posted, LINES (the Spectrum: pages 5 and 7, colours 0..15)" c m)
  | Expr { e = Call ({ e = Field ({ e = Name c; _ }, m); _ }, args); _ }
    when (match !canvas with Some (n, _) -> n = c | None -> false) && not (List.mem_assoc c sc.vars) ->
    let lines = snd (Option.get !canvas) in
    let u8 e = convert line U8 (elab sc (Some U8) e) and u16 e = convert line U16 (elab sc (Some U16) e) in
    let pos = List.map (function Syntax.Pos a -> a | Named (n, _) -> err line "%s.%s: no named arguments (%s)" c m n) args in
    let back = mk (V zc_back) U8 and k0 = mk (K 0) U8 in
    let show = SExpr (mk (Rt ("zt_display_page", [ "a", mk (V zc_front) U8 ])) Void) in
    (match m, pos with
     | "show", [] -> [ SSet (zc_posted, k0); show ]
     | "flip", [] ->
       [ SSet (zc_posted, k0); SExpr (mk (Rt ("zt_vcmd_wait", [])) Void);
         SSet (zc_posted, mk (V zc_front) U8); SSet (zc_front, back); SSet (zc_back, mk (V zc_posted) U8);
         SSet (zc_posted, k0); show ]
     | "present", [] -> [ SSet (zc_posted, mk (K 1) U8) ]
     | ("blit" | "blit_t"), [ { e = Name i; _ }; k; x; y ] when List.mem_assoc i !images ->
       image_stmt sc line i (if m = "blit" then "draw" else "draw_t") [ k; x; y; { Syntax.e = Field ({ Syntax.e = Name c; at = line }, "back"); at = line } ]
     | "fill", [ x; y; w; h; col ] ->
       stmt sc { Syntax.s = Expr { e = Call ({ e = Field ({ e = Field ({ e = Name "vdp"; at = line }, "cmd"); at = line }, "fill"); at = line },
                                               List.map (fun a -> Syntax.Pos a) [ x; y; w; h; col; { e = Field ({ e = Name c; at = line }, "back"); at = line } ]); at = line }; line }
     | "clear", [ col ] ->
       stmt sc { Syntax.s = Expr { e = Call ({ e = Field ({ e = Field ({ e = Name "vdp"; at = line }, "cmd"); at = line }, "fill"); at = line },
                                               List.map (fun a -> Syntax.Pos a) [ { e = Int 0; at = line }; { e = Int 0; at = line }; { e = Int 256; at = line };
                                                                                   { e = Int lines; at = line }; col; { e = Field ({ e = Name c; at = line }, "back"); at = line } ]); at = line }; line }
     | "restore", [ x; y; w; h; page ] ->
       vcmd_copy line ~sx:(u8 x) ~sy:(u8 y) ~sp:(u8 page) ~dx:(u8 x) ~dy:(u8 y) ~dp:back ~w:(u16 w) ~h:(u16 h) 0xD0
     | "copy_page", [ page ] ->
       vcmd_copy line ~sx:k0 ~sy:k0 ~sp:(u8 page) ~dx:k0 ~dy:k0 ~dp:back ~w:(mk (K 256) U16) ~h:(mk (K lines) U16) 0xD0
     | _ -> err line "%s.%s: a Canvas has show(), flip(), present(), blit(IMG, i, x, y), blit_t(…), fill(x, y, w, h, c), clear(c), \
                      restore(x, y, w, h, page), copy_page(page), front, back, posted, LINES" c m)
  | Expr { e = Call ({ e = Field ({ e = Name "sprites"; _ }, "load"); _ }, [ Pos { e = Name g; _ } ]); _ }
    when not (List.mem_assoc "sprites" sc.vars) ->
    (* sprites.load(G): group G's patterns from pattern 0 (msxdsl's
       sprites.load_group), the screen's pattern table *)
    if not (List.mem_assoc g !sprite_groups) then err line "sprites.load(%s): no sprite has group %s" g g;
    (* a MegaROM: the group's patterns in a bank of their own (the loader,
       in page 1, maps it) *)
    let b = if !megarom = 0 then 0 else match List.assoc_opt g !group_banks with
      | Some b -> b
      | None ->
        let size = List.length !(snd (List.assoc g !sprite_groups)) in
        let b = alloc_bank line ("sprites " ^ g) size in
        group_banks := (g, b) :: !group_banks; b in
    [ SExpr (mk (Rt ((if b > 0 then "zt_spr_load_b" else "zt_spr_load"),
                     [ "hl", mk (KStr ("spr_group_" ^ g)) U16;
                       "bc", mk (KStr (Printf.sprintf "spr_group_%s_end - spr_group_%s" g g)) U16 ]
                     @ (if b > 0 then [ "a", mk (K b) U8 ] else []))) Void) ]
  | Expr { e = Call ({ e = Field ({ e = Name "sprites"; _ }, "hide"); _ }, [ Pos n ]); _ }
    when not (List.mem_assoc "sprites" sc.vars) ->
    (* sprites.hide(n): fixed sprite n hidden (its y SPR_HIDE) *)
    [ SCmd (SatHide (convert line U8 (elab sc (Some U8) n))) ]
  | Expr { e = Call ({ e = Field ({ e = Name "vdp"; _ }, "putc"); _ }, args); _ }
    when not (List.mem_assoc "vdp" sc.vars) ->
    (* vdp.putc(x, y, c, ink, paper, page): the BIOS font's glyph c, opaque
       (msxdsl's text.color(ink, paper), text.at_px(x, y, page).char(c)) *)
    if !build_target <> "msx2" then err line "vdp.putc: the MSX2's bitmap screens";
    tbtext := true;
    let pos = List.map (function Syntax.Pos a -> a | Named (n, _) -> err line "vdp.putc: no named arguments (%s)" n) args in
    let u8 e = convert line U8 (elab sc (Some U8) e) and u16 e = convert line U16 (elab sc (Some U16) e) in
    (match pos with
     | [ x; y; c; ink; paper; page ] ->
       [ SExpr (mk (Rt ("rt_tb_color", [ "d", u8 ink; "e", u8 paper ])) Void);
         SExpr (mk (Rt ("rt_tb_atpx", [ "hl", u16 x; "c", u8 y; "a", u8 page ])) Void);
         SExpr (mk (Rt ("rt_t5_putc", [ "a", u8 c ])) Void);
         SExpr (mk (Rt ("zt_ei", [])) Void) ]
     | _ -> err line "vdp.putc(x, y, c, ink, paper, page)")
  | Expr { e = Call ({ e = Field ({ e = Name "vdp"; _ }, "print"); _ }, args); _ }
    when not (List.mem_assoc "vdp" sc.vars) ->
    (* vdp.print(x, y, "TEXT", ink [, page]): the BIOS font's glyphs at a
       pixel of a bitmap page (screens 5 to 8), their foreground only
       (msxdsl's text.color(ink, None), text.at_px(x, y, page).put) *)
    if !build_target <> "msx2" then err line "vdp.print: the MSX2's bitmap screens";
    tbtext := true;
    let pos = List.map (function Syntax.Pos a -> a | Named (n, _) -> err line "vdp.print: no named arguments (%s)" n) args in
    let x, y, t, ink, page = match pos with
      | [ x; y; t; ink ] -> x, y, t, ink, None
      | [ x; y; t; ink; p ] -> x, y, t, ink, Some p
      | _ -> err line "vdp.print(x, y, \"TEXT\", ink [, page])" in
    let u8 e = convert line U8 (elab sc (Some U8) e) and u16 e = convert line U16 (elab sc (Some U16) e) in
    let str = elab sc (Some Str) t in
    let pg = match page with Some p -> u8 p | None -> mk (K 0x80) U8 in
    [ SExpr (mk (Rt ("rt_tb_colort", [ "d", u8 ink ])) Void);
      SExpr (mk (Rt ("rt_tb_atpx", [ "hl", u16 x; "c", u8 y; "a", pg ])) Void);
      SExpr (mk (Rt ("rt_t5_puts", [ "hl", str ])) Void);
      SExpr (mk (Rt ("zt_ei", [])) Void) ]
  | Expr { e = Call ({ e = Field ({ e = Field ({ e = Name "vdp"; _ }, "cmd"); _ }, m); _ }, args); _ }
    when not (List.mem_assoc "vdp" sc.vars) ->
    if !build_target <> "msx2" then err line "vdp.cmd.%s: the MSX2's (this build is for %s)" m !build_target;
    let u8 e = convert line U8 (elab sc (Some U8) e) and u16 e = convert line U16 (elab sc (Some U16) e) in
    let pos = List.map (function Syntax.Pos a -> a | Named (n, _) -> err line "vdp.cmd.%s: no named arguments (%s)" m n) args in
    (match m, pos with
     | "fill", [ x; y; w; h; c; page ] ->
       (* HMMV: a byte of two pixels of colour c (screen 5), c itself in
          screen 8 (the screen at run time: a game may have both) *)
       let c = u8 c in
       let col = if !sc8 then mk (Rt ("zt_hmmv_col", [ "a", c ])) U8
         else mk (B ("|", mk (B ("&", c, mk (K 15) U8)) U8, mk (B ("<<", mk (B ("&", c, mk (K 15) U8)) U8, mk (K 4) U8)) U8)) U8 in
       [ vcmd_set 4 (u8 x); vcmd_set 5 (mk (K 0) U8); vcmd_set 6 (u8 y); vcmd_set 7 (u8 page) ]
       @ vcmd_word line 8 (u16 w) @ vcmd_word line 10 (u16 h)
       @ [ vcmd_set 12 col; vcmd_set 13 (mk (K 0) U8); vcmd_set 14 (mk (K 0xC0) U8); SExpr (mk (Rt ("zt_vcmd36", [])) Void) ]
     | ("copy" | "copy_t"), [ sx; sy; dx; dy; w; h; sp; dp ] ->
       vcmd_copy line ~sx:(u8 sx) ~sy:(u8 sy) ~sp:(u8 sp) ~dx:(u8 dx) ~dy:(u8 dy) ~dp:(u8 dp) ~w:(u16 w) ~h:(u16 h)
         (if m = "copy" then 0xD0 else 0x98)
     | "wait", [] -> [ SExpr (mk (Rt ("zt_vcmd_wait", [])) Void) ]
     | _ -> err line "vdp.cmd.%s: fill(x, y, w, h, c, page), copy(sx, sy, dx, dy, w, h, src_page, dst_page), copy_t(…), wait(), busy()" m)
  | Expr { e = Call ({ e = Field ({ e = Name t; at }, "load"); _ }, []); _ }
    when List.mem_assoc t !tilesets && not (List.mem_assoc t sc.vars) ->
    (* the tiles' patterns and colours into the three thirds (MSX); on the
       Spectrum into the glyph pages and the attributes' page (zw_tiles's,
       for a sheet that is not a world's): an ink and a paper a tile *)
    let ts = List.assoc t !tilesets in
    if String.starts_with ~prefix:"zx" !build_target || !msx_cells then begin
      let pats, attrs = zx_tiles ts in
      let rom nm l =
        let n = t ^ "." ^ nm in
        if not (Hashtbl.mem globals n) then
          Hashtbl.replace globals n (GRom { sname = n; label = Printf.sprintf "t_%s_%s" t nm; sty = Rom (U8, List.length l);
                                             owner = ""; init = None; rom = List.map (fun b -> VInt b) l }, line);
        match Hashtbl.find globals n with GRom s, _ -> s | _ -> assert false in
      let p = rom "zpat" pats and a = rom "zattr" attrs in
      (* (data N: the tables in that bank, loaded through its trampoline) *)
      let load = match List.assoc_opt t !tile_data with
        | Some b ->
          List.iter (fun l -> if not (List.mem (b, l) !banked) then banked := (b, l) :: !banked) [ p.label; a.label ];
          Printf.sprintf "zt_tiles_load@%d" b
        | None -> if !msx_cells then "zc_tiles_load" else "zt_tiles_load" in
      [ SExpr (mk (Rt (load, [ "hl", mk (KStr p.label) U16; "de", mk (KStr a.label) U16;
                                          "c", mk (K ts.ts_base) U8; "b", mk (K (List.length attrs)) U8 ])) Void) ]
    end else
    let e x = { Syntax.e = x; at } in
    (* one pattern bank (a Scroller cells on the MSX2): rt_vcopy3, which
       leaves the second name table's bank alone *)
    if onebank () then
      List.map (fun (tbl, area) ->
          let s = match Hashtbl.find_opt globals (t ^ "." ^ tbl) with
            | Some (GRom s, _) -> s | _ -> err line "%s.%s: no table" t tbl in
          let n = match s.sty with Rom (_, n) -> n | _ -> 0 in
          SExpr (mk (Rt ("zt_vcopy3", [ "hl", mk (KStr s.label) U16; "de", mk (K (area + ts.ts_base * 8)) U16;
                                        "bc", mk (K n) U16 ])) Void))
        [ "pat", 0; "col", 0x2000 ]
    else
    List.concat_map (fun (tbl, area) ->
        List.concat_map (fun k ->
            [ SExpr (vdp_call sc line "copy"
                       [ Pos (e (Field (e (Name t), tbl)));
                         Pos (e (Binop ("+", e (Field (e (Name "vdp"), area)), e (Int (ts.ts_base * 8 + k * 0x800))))) ]) ])
          [ 0; 1; 2 ]) [ "pat", "PATTERNS"; "col", "COLORS" ]
  | Expr { e = Call ({ e = Field (obj, "kill"); _ }, []); _ } ->
    let a, slot = slot_of sc line obj in
    once_mark ~sc a slot @ erase_cells sc line a slot @ [ SSetIx (a.alive, slot, mk (K 0) U8) ] @ hide_fixed a slot
  | Expr e ->
    (match e.e with
     | Call _ | Spawn _ -> [ SExpr (elab sc None e) ]
     | Field ({ e = Name w; _ }, _) when List.mem_assoc w !worlds || is_scroller w -> [ SExpr (elab sc None e) ]
     (* an object's procedure without arguments, without brackets
        (level.start of a BitmapWorld of rooms) *)
     | Field ({ e = Name o; _ }, m) when (match Hashtbl.find_opt globals (Printf.sprintf "__%s_%s" o m) with
         | Some (GProc p, _) -> p.params = [] | _ -> false) -> [ SExpr (elab sc None e) ]
     | _ -> err line "this value is computed and dropped: assign it or call something")
  | Local (n, t, e) ->
    let t = Option.map (ty_of line) t in
    let x = elab sc t e in
    let t = match t with Some t -> t | None -> x.t in
    let s = new_local sc line n t in
    [ SSet (s, convert line t x) ]
  | Assign ({ e = Name n; _ }, e)
    when not (List.mem_assoc n sc.vars)
      && (match sc.actor with Some a -> List.mem_assoc n a.afields | None -> false) ->
    let a = Option.get sc.actor in
    let arr = List.assoc n a.afields in
    let t = elem_ty arr in
    [ SSetIx (arr, self_ex sc line, convert line t (elab sc (Some t) e)) ]
  (* an object's member (a BitmapWorld's, an Aim's): its global __o_m *)
  | Assign ({ e = Field ({ e = Name o; at }, m); _ } as t, e)
    when not (List.mem_assoc o sc.vars) && Hashtbl.mem globals (Printf.sprintf "__%s_%s" o m) ->
    stmt sc { st with s = Assign ({ t with e = Name (Printf.sprintf "__%s_%s" o m) }, e); line = at }
  | Assign ({ e = Index ({ e = Field ({ e = Name o; at }, m); _ } as f, i); _ } as t, e)
    when not (List.mem_assoc o sc.vars) && Hashtbl.mem globals (Printf.sprintf "__%s_%s" o m) ->
    stmt sc { st with s = Assign ({ t with e = Index ({ f with e = Name (Printf.sprintf "__%s_%s" o m) }, i) }, e); line = at }
  | Assign ({ e = Field (obj, f); _ }, e) ->
    let a, slot = slot_of sc line obj in
    let arr = match List.assoc_opt f a.afields with Some s -> s | None -> err line "%s has no field %s" a.an f in
    let t = elem_ty arr in
    [ SSetIx (arr, slot, convert line t (elab sc (Some t) e)) ]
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
    let set = stmt sc { st with s = Assign (target, value) } in
    (* rules' extra life every N (LIBRARY L20): tested after score += *)
    (match op, target.e, Hashtbl.find_opt globals "__extra_life" with
     | "+", Name "score", Some (GProc p, _) when sc.proc.pname <> "__extra_life" ->
       if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
       set @ [ SExpr (mk (Callp (p, [])) Void) ]
     | "+", Name c, _ when not (List.mem_assoc c sc.vars) && (match lib_const ("__max_" ^ c) with Some (VInt m) -> m < 255 || c <> "lives" | _ -> false) ->
       (* a rules' counter (lives too): saturated at its max (LIBRARY L20);
          the sum in 16 bits, so it does not wrap first *)
       let m = match lib_const ("__max_" ^ c) with Some (VInt m) -> m | _ -> 255 in
       let wide x = { Syntax.e = Call ({ e = Name "u16"; at = line }, [ Pos x ]); at = line } in
       let over = { Syntax.e = Compare (wide { Syntax.e = Binop ("+", wide target, wide e); at = line }, [ (">", { Syntax.e = Int m; at = line }) ]); at = line } in
       [ SIf (cond sc over, stmt sc { st with s = Assign (target, { e = Int m; at = line }) }, set) ]
     | _ -> set)
  | If (arms, els) ->
    (* a condition known at build time (a const): only its arm compiled,
       the others not even elaborated (a debug log in them not kept) *)
    let rec arms_of = function
      | [] -> block els
      | (c, b) :: rest ->
        let ce = cond sc c in
        (match ce.k with
         | K n -> if n <> 0 then block b else arms_of rest
         | _ -> [ SIf (ce, block b, arms_of rest) ]) in
    arms_of arms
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
     | Name pool when actor_named pool <> None ->
       let a = Option.get (actor_named pool) in
       let g = new_local sc line v U8 in
       Hashtbl.replace pools g.label a;
       let body = stmts { sc with loop_depth = sc.loop_depth + 1 } b in
       let live = mk (Cmp ("!=", mk (Ix (a.alive, mk (V g) U8)) U8, mk (K 0) U8)) Bool in
       [ SFor (g, mk (K 0) U8, mk (K a.amax) (if a.amax > 255 then U16 else U8), 1, false, [ SIf (live, body, []) ]) ]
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
    (* the procedures its text calls or jumps to (call p_X, jp p_X, their
       conditions): the proc's calls, as a Zeta call's, so that their
       frames are not laid over its own and its callers' (the overlay:
       Knossos's gates lost their count to doors's argument, called from
       way's assembly) *)
    let words = String.split_on_char '\n' text |> List.concat_map (fun l ->
        let l = match String.index_opt l ';' with Some i -> String.sub l 0 i | None -> l in
        String.split_on_char ' ' (String.map (fun c -> if c = ',' || c = '\t' then ' ' else c) l) |> List.filter (( <> ) "")) in
    let rec scan = function
      | ("call" | "jp") :: rest ->
        let rest = match rest with c :: t when List.mem c [ "z"; "nz"; "c"; "nc"; "p"; "m"; "pe"; "po" ] -> t | _ -> rest in
        (match rest with
         | t :: more ->
           (if String.length t > 2 && String.sub t 0 2 = "p_" then
              let n = String.sub t 2 (String.length t - 2) in
              match Hashtbl.find_opt globals n with
              | Some (GProc p, _) when not (List.mem p.pname sc.proc.calls) && p.pname <> sc.proc.pname ->
                sc.proc.calls <- p.pname :: sc.proc.calls
              | _ -> ());
           scan more
         | [] -> ())
      | _ :: rest -> scan rest
      | [] -> () in
    scan words;
    [ SAsm (ins, out, text, sc.proc) ]
  | Cmd ("lose life", [], []) ->
    (match Hashtbl.find_opt globals "__lose_life" with
     | Some (GProc p, _) ->
       if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
       [ SExpr (mk (Callp (p, [])) Void) ]
     | _ -> err line "lose life: the rules need lives N")
  | Cmd ("over", [], []) ->
    (* the scene's on over:, then the rules' out scene, at once or after k
       frames (LIBRARY L20) *)
    if lib_const "__max_lives" = None then err line "over: the rules need lives N [out Scene]";
    let dispatcher = match Hashtbl.find_opt helper_by_name "zt_over" with
      | Some p -> p
      | None ->
        let p = { pname = "zt_over"; plabel = "p_zt_over"; params = []; ret = Void; locals = []; body = []; inline = false;
                  budget = None; decl = None; pline = 0; calls = []; pbank = 0 } in
        Hashtbl.replace helper_by_name "zt_over" p; p in
    if not (List.mem dispatcher.pname sc.proc.calls) then sc.proc.calls <- dispatcher.pname :: sc.proc.calls;
    let out = match lib_const "__OUT" with
      | Some (VStr o) ->
        (match List.find_opt (fun x -> x.sc_name = o) !scenes with
         | Some x ->
           (match lib_const "__OUT_AFTER" with
            | Some (VInt k) when k > 0 -> uses_over_t := true; [ SSet (zt_over_t, mk (K k) U16) ]
            | _ -> [ SSet (zt_next, mk (K (x.sc_index + 1)) U8) ])
         | None -> err line "lives … out %s: not a scene" o)
      | _ -> [] in
    SExpr (mk (Callp (dispatcher, [])) Void) :: out
  | Cmd ("done", [], []) ->
    (* the next scene of the flow; the one closing the ring is a victory:
       the record kept (LIBRARY L20) *)
    let ns, closes, _ = match !flow with Some f -> f | None -> err line "done: the game has no flow" in
    let idx n = match List.find_opt (fun x -> x.sc_name = n) !scenes with
      | Some x -> x.sc_index + 1 | None -> err line "flow: %s is not a scene" n in
    let best = match Hashtbl.find_opt globals "__best" with
      | Some (GProc p, _) ->
        if not (List.mem p.pname sc.proc.calls) then sc.proc.calls <- p.pname :: sc.proc.calls;
        [ SExpr (mk (Callp (p, [])) Void) ]
      | _ -> [] in
    let n = List.length ns in
    List.fold_right (fun (i, a) rest ->
        let next = if i + 1 < n then Some (List.nth ns (i + 1), []) else if closes then Some (List.hd ns, best) else None in
        match next with
        | Some (b, extra) -> [ SIf (mk (Cmp ("==", mk (V zt_scene) U8, mk (K (idx a)) U8)) Bool, extra @ [ SSet (zt_next, mk (K (idx b)) U8) ], rest) ]
        | None -> rest) (List.mapi (fun i a -> i, a) ns) []
  | Cmd ("update_all", [ { e = Name n; _ } ], _) ->
    let a = match actor_named n with Some a -> a | None -> err line "%s is not an actor" n in
    let up = match List.assoc_opt "update" a.amethods with Some p -> p | None -> err line "%s has no update:" n in
    let i = new_local sc line (Printf.sprintf "__ua%d" line) U8 in
    if not (List.mem up.pname sc.proc.calls) then sc.proc.calls <- up.pname :: sc.proc.calls;
    let vi = mk (V i) U8 in
    [ SFor (i, mk (K 0) U8, mk (K a.amax) (if a.amax > 255 then U16 else U8), 1, false,
            [ SIf (mk (Cmp ("!=", mk (Ix (a.alive, vi)) U8, mk (K 0) U8)) Bool, [ SExpr (mk (Callp (up, [ vi ])) Void) ], []) ]) ]
  | Cmd ("flush_sprites", [], []) ->
    (* the large sprites (zxfig.asm), then the others *)
    (if !figs <> [] then [ SExpr (mk (Rt ("zf_flush", [])) Void) ] else [])
    @ (if !figs = [] || !sheets <> [] then (uses_dl := true; [ SCmd FlushSprites ]) else [])
  | Cmd ("backdrop", [], opts) ->
    (* the screen as it is now: what the large sprites move over; tiles:
       the screen's tiles and text, redrawn from its cells (no copy) *)
    if !figs = [] then err line "backdrop: the large sprites' (sprite … figure (w, h), the Spectrum 128K)";
    (match opts with
     | [] -> fig_copy := true
     | [ ("tiles", None) ] -> fig_tiles := true
     | _ -> err line "backdrop, or backdrop tiles");
    if !fig_copy && !fig_tiles then err line "backdrop and backdrop tiles in one game: one or the other";
    [ SExpr (mk (Rt ((if !fig_tiles && not (String.starts_with ~prefix:"zx" !build_target) then (if !msx_cells then "zc_backdrop" else "zf_tiles") else "zf_backdrop"), [])) Void) ]
  | Cmd ("sound", [ { e = Field ({ e = Name b; _ }, m); at } ], opts) when List.mem (b ^ "." ^ m) !sfxs ->
    stmt sc { st with s = Cmd ("sound", [ { e = Name (b ^ "." ^ m); at } ], opts) }
  | Cmd ("sound", [ { e = Name n; _ } ], opts) when List.mem n !afxs ->
    (* an ayFX effect: on the quietest music channel unless channel c *)
    let s = match lookup sc line n with `Rom s -> s | _ -> err line "%s is not an sfx" n in
    let prio = match List.assoc_opt "priority" opts with Some (Some e) -> convert line U8 (elab sc (Some U8) e) | _ -> mk (K 0) U8 in
    let ch = match List.assoc_opt "channel" opts with
      | Some (Some e) -> let c = int_of line (eval sc.cenv e) in if c < 0 || c > 2 then err line "channel 0, 1 or 2"; c
      | _ -> 0xFF in
    List.iter (fun (k, _) -> if not (List.mem k [ "priority"; "channel"; "volume" ]) then err line "sound … %s?" k) opts;
    sound_volume sc line opts @ [ SExpr (mk (Rt ("rt_afx_play", [ "hl", mk (KStr s.label) U16; "b", prio; "c", mk (K ch) U8 ])) Void) ]
  | Cmd ("sound", [ { e = Name n; _ } ], opts) ->
    (* sound S [priority p] [channel c]: msxdsl's sfx.play, channel 2 *)
    if not (List.mem n !sfxs) then err line "%s is not an sfx" n;
    let s = match lookup sc line n with `Rom s -> s | _ -> err line "%s is not an sfx" n in
    let prio = match List.assoc_opt "priority" opts with Some (Some e) -> convert line U8 (elab sc (Some U8) e) | _ -> mk (K 0) U8 in
    let ch = match List.assoc_opt "channel" opts with
      | Some (Some e) -> let c = int_of line (eval sc.cenv e) in if c < 0 || c > 2 then err line "channel 0, 1 or 2"; c
      | _ -> 2 in
    List.iter (fun (k, _) -> if not (List.mem k [ "priority"; "channel"; "volume" ]) then err line "sound … %s?" k) opts;
    (* volume n (0-15, 15 as written): this play that loud (the beeper has
       one loudness: none) *)
    if List.mem n !beeps then [ SExpr (mk (Rt ("rt_beep_play", [ "hl", mk (KStr s.label) U16; "b", prio; "c", mk (K ch) U8 ])) Void) ]
    else sound_volume sc line opts @ [ SExpr (mk (Rt ("rt_sfx_play", [ "hl", mk (KStr s.label) U16; "b", prio; "c", mk (K ch) U8 ])) Void) ]
  | Cmd ("sound", _, _) -> err line "sound S [priority p] [channel c] [volume n]"
  | Cmd ("fill", [ x; y; w; h; t ], []) ->
    (* fill x, y, w, h, tile: rows of the name table *)
    let u8 e = convert line U8 (elab sc (Some U8) e) in
    let j = new_local sc line (Printf.sprintf "__fill%d" line) U8 in
    let xx = u8 x and yy = u8 y and ww = u8 w and tt = u8 t in
    let addr = mk (B ("+", mk (K 0x1800) U16,
                      mk (B ("+", mk (B ("*", mk (Cast (mk (B ("+", yy, mk (V j) U8)) U8)) U16, mk (K 32) U16)) U16,
                             mk (Cast xx) U16)) U16)) U16 in
    [ SFor (j, mk (K 0) U8, u8 h, 1, false, [ SExpr (mk (Rt ("zt_fill", [ "hl", addr; "a", tt; "d", ww ])) Void) ]) ]
  | Cmd ("fill", _, _) -> err line "fill x, y, w, h, tile"
  | Cmd ("ink", [ fg ], opts) ->
    (* ink FG on BG [third N]: the font's colours (characters 32 to 127),
       in one third of screen 2 or in all three *)
    let u8 e = convert line U8 (elab sc (Some U8) e) in
    let bg = match List.assoc_opt "on" opts with Some (Some b) -> u8 b | _ -> err line "ink FG on BG [third N]" in
    let colour = mk (B ("|", mk (B ("<<", u8 fg, mk (K 4) U8)) U8, bg)) U8 in
    let at n = mk (K (0x2000 + 0x800 * n + 32 * 8)) U16 in
    (match List.assoc_opt "third" opts with
     | Some (Some n) ->
       let n = int_of line (eval sc.cenv n) in
       if n < 0 || n > 2 then err line "third 0, 1 or 2";
       [ SExpr (mk (Rt ("zt_ink", [ "hl", at n; "a", colour ])) Void) ]
     | _ -> List.init 3 (fun n -> SExpr (mk (Rt ("zt_ink", [ "hl", at n; "a", colour ])) Void)))
  | Cmd ("music", _, _) when !no_music -> []
  | Cmd ("music", [ { e = Name "stop"; _ } ], []) -> music_stop ()
  | Cmd ("music", [ { e = Name n; _ } ], []) ->
    if not (List.mem n !songs) then err line "%s is not a song" n;
    let s = match lookup sc line n with `Rom s -> s | _ -> err line "%s is not a song" n in
    music_play n s
  | Cmd ("music", _, _) -> err line "music SONG, or music stop"
  | Cmd ("music resume", _, _) when !no_music -> []
  | Cmd ("music resume", [ { e = Name n; _ } ], []) ->
    if not (List.mem n !songs) || List.mem n !beeper_songs || List.mem n !scc_songs || List.mem_assoc n !pt3s then
      err line "music resume %s: an AY song of the game's (mml)" n;
    let s = match lookup sc line n with `Rom s -> s | _ -> err line "%s is not a song" n in
    music_resume := true;
    (* S the resumable song, the request raised, then played as music S:
       the player puts its place back (music.asm, RESUME) *)
    SAsm ([ "hl", mk (KStr s.label) U16 ], None, "    ld (rv_mus_res),hl\n    ld a,1\n    ld (rv_mus_rq),a", sc.proc)
    :: music_play n s
  | Cmd ("say", [ { e = Str txt; _ } ], opts) ->
    (* say "TEXT" [for N] (LIBRARY L18): centred in the hud's say entry,
       spaces after N frames (360; a vocabulary time, rescaled at 50 Hz) *)
    let x, y, w = match lib_const "__SAY_X", lib_const "__SAY_Y", lib_const "__SAY_W" with
      | Some (VInt x), Some (VInt y), Some (VInt w) -> x, y, w
      | _ -> err line "say: the hud has no say entry (hud …: say at c)" in
    if String.length txt > w then err line "say \"%s\": wider than the say entry (%d)" txt w;
    let pad = (w - String.length txt) / 2 in
    let shown = String.make pad ' ' ^ txt ^ String.make (w - pad - String.length txt) ' ' in
    let n = match List.assoc_opt "for" opts with
      | Some (Some e) -> Lib.rt (int_of line (eval sc.cenv e))
      | Some None -> err line "say \"…\" for N"
      | None -> Lib.rt 360 in
    List.iter (fun (k, _) -> if k <> "for" then err line "say \"TEXT\" [for N]: not %s" k) opts;
    let e x = { Syntax.e = x; at = line } in
    stmt sc { st with s = Cmd ("text", [ e (Int x); e (Int y); e (Str shown) ], []) }
    @ stmt sc { st with s = Assign (e (Name "__say_t"), e (Int n)) }
  | Cmd ("say", _, _) -> err line "say \"TEXT\" [for N]"
  | Cmd ("music volume", _, _) when !no_music || is_zx48 () || (not (mml_songs ()) && !pt3s = []) -> []
  | Cmd ("music volume", [ v ], opts) ->
    uses_volume := true;
    (* music volume n [channel c]: the AY's songs (MML, PT3) n loud (0-15,
       15 as written) from now on, on every channel or on channel c (0-2):
       each volume less 15 - n as it is written (rt_snd_att); the channels
       written again at once *)
    let ch = match List.assoc_opt "channel" opts with
      | Some (Some e) -> convert line U8 (elab sc (Some U8) e) | _ -> mk (K 255) U8 in
    [ SExpr (mk (Rt ("rt_mus_volume", [ "a", convert line U8 (elab sc (Some U8) v); "c", ch ])) Void) ]
  | Cmd ("music tempo", _, _) when !no_music || (not (mml_songs ()) && !scc_songs = []) -> []
  | Cmd ("music tempo", [ d ], []) ->
    (* the MML player's tempo plus d (signed): msxdsl's music.tempo *)
    [ SExpr (mk (Rt ("rt_music_tempo", [ "a", convert line I8 (elab sc (Some I8) d) ])) Void) ]
  | Cmd ("draw", [], []) when (match sc.actor with Some a -> a.asprite = None && List.mem_assoc "cells_" a.amethods | None -> false) ->
    (* an actor drawn with cells (LIBRARY L22): its cells written again
       when they change *)
    stmt sc { st with s = Expr { e = Call ({ e = Name "cells_"; at = line }, []); at = line } }
  | Cmd ("draw", sheet, opts) when (match sheet, sc.actor with
      | [ { e = Name n; _ } ], _ -> List.mem_assoc n !figs
      | [], Some { asprite = Some n; _ } -> List.mem_assoc n !figs
      | _ -> false) ->
    (* a large sprite (zxfig.asm): this frame, the actor's slot shows frame
       F at (x, y); flushed with the others *)
    let a = match sc.actor with Some a -> a | None -> err line "draw: in an actor's method (it draws the actor)" in
    let name = match sheet, a.asprite with
      | [ { e = Name n; _ } ], _ -> n
      | _, Some n -> n
      | _ -> err line "draw SHEET" in
    let fg = List.assoc name !figs in
    List.iter (fun (o, _) -> if not (List.mem o [ "frame"; "flip" ]) then err line "draw %s (a figure): frame F, flip; not %s" name o) opts;
    let u8 e = convert line U8 (elab sc (Some U8) e) in
    let frame = match List.assoc_opt "frame" opts with
      | Some (Some f) -> u8 f
      | _ -> if fg.fg_frames > 1 then mk (Ix (List.assoc "look" a.afields, self_ex sc line)) U8 else mk (K 0) U8 in
    let frame = match List.assoc_opt "flip" opts with
      | Some fl when fg.fg_mirrored ->
        let fl = match fl with Some e -> e | None -> { Syntax.e = Name "flip"; at = line } in
        mk (Ifx (cond sc fl, mk (B ("+", frame, mk (K fg.fg_frames) U8)) U8, frame)) U8
      | Some _ -> err line "draw … flip: %s is not mirror" name
      | None -> frame in
    let frame = if fg.fg_first = 0 then frame else mk (B ("+", frame, mk (K fg.fg_first) U8)) U8 in
    let base = match List.assoc_opt a.an !fig_slots with
      | Some (b, _) -> b
      | None ->
        let b = List.fold_left (fun acc (_, (b, m)) -> max acc (b + m)) 0 !fig_slots in
        if b + a.amax > 8 then err line "draw %s: the figures' slots, 8 at most (%s needs %d)" name a.an a.amax;
        fig_slots := (a.an, (b, a.amax)) :: !fig_slots; b in
    let self = self_ex sc line in
    let slot = if a.single then mk (K base) U8 else mk (B ("+", self, mk (K base) U8)) U8 in
    let px = pixel (List.assoc "x" a.afields) self and py = pixel (List.assoc "y" a.afields) self in
    [ SExpr (mk (Rt ("zf_put", [ "a", slot; "b", frame; "c", px; "d", py ])) Void) ]
  | Cmd ("draw", sheet, opts) ->
    let a = match sc.actor with Some a -> a | None -> err line "draw: in an actor's method (it draws the actor)" in
    let name = match sheet, a.asprite with
      | [ { e = Name n; _ } ], _ -> n
      | [], Some n -> n
      | [], None -> err line "draw: %s has no sprite (actor %s … sprite S)" a.an a.an
      | _ -> err line "draw SHEET" in
    let sh = match List.assoc_opt name !sheets with Some s -> s | None -> err line "%s is not a sprite" name in
    let u8 e = convert line U8 (elab sc (Some U8) e) in
    let frame = match List.assoc_opt "frame" opts with
      | Some (Some f) -> Some (u8 f)
      | _ -> if sh.frames > 1 then Some (mk (Ix (List.assoc "look" a.afields, self_ex sc line)) U8) else None in
    (* the logical frame; flipped, the mirrored frames that follow them all *)
    let shown = match List.assoc_opt "flip" opts with
      | Some fl when sh.mirrored ->
        (* draw flip: the actor's field flip; draw flip E *)
        let fl = match fl with Some e -> e | None -> { Syntax.e = Name "flip"; at = line } in
        let f = match frame with Some f -> f | None -> mk (K 0) U8 in
        Some (mk (Ifx (cond sc fl, mk (B ("+", f, mk (K sh.frames) U8)) U8, f)) U8)
      | Some _ when not sh.mirrored -> err line "draw … flip: %s is not mirror" name
      | _ -> frame in
    (* the frame read more than once (a colour table, layers): once, into
       zt_draw_f *)
    let uniform = List.for_all (( = ) sh.colour) sh.colours in
    let simple e = match e.k with K _ | V _ -> true | _ -> false in
    let pre, shown, frame = match shown with
      | Some f when not (simple f) && (sh.layers > 1 || (not uniform && not (List.mem_assoc "color" opts))) ->
        let v = mk (V zt_draw_f) U8 in
        (* without a flip the colour's frame is the one shown *)
        [ SSet (zt_draw_f, f) ], Some v, (if shown == frame then Some v else frame)
      | _ -> [], shown, frame in
    (* a sprite a layer: plane (shown * layers + k), its colour that of
       the frame's plane (a table when the frames differ) *)
    let plane f k =
      if sh.layers = 1 then (match k with 0 -> f | _ -> assert false)
      else mk (B ("+", mk (B ("*", f, mk (K sh.layers) U8)) U8, mk (K k) U8)) U8 in
    let pattern k = match shown with
      | None -> mk (K (sh.base + 4 * k)) U8
      | Some f -> mk (B ("+", mk (B ("*", plane f k, mk (K 4) U8)) U8, mk (K sh.base) U8)) U8 in
    let colour k = match List.assoc_opt "color" opts with
      | Some (Some c) -> u8 c
      | _ when uniform -> mk (K sh.colour) U8
      | _ ->
        let tname = "__" ^ name ^ "_cols" in
        let t = match Hashtbl.find_opt globals tname with
          | Some (GRom t, _) -> t
          | _ ->
            let t = { sname = tname; label = "t_" ^ tname; sty = Rom (U8, List.length sh.colours); owner = "";
                      init = None; rom = List.map (fun c -> VInt c) sh.colours } in
            Hashtbl.replace globals tname (GRom t, line); t in
        let f = match frame with Some f -> f | None -> mk (K 0) U8 in
        mk (Ix (t, plane f k)) U8 in
    List.iter (fun (o, _) -> if not (List.mem o [ "frame"; "color"; "flip"; "first"; "ox"; "oy" ]) then err line "draw … %s: not yet" o) opts;
    if List.mem_assoc "first" opts then begin
      (* its sprites at the list's head, out of the MSX1's rotation: the
         actor drawn first, the first declared *)
      (match List.rev !actors with
       | (n, _) :: _ when n = a.an -> ()
       | _ -> err line "draw … first: only the first actor declared (%s is not)" a.an);
      keep_bytes := max !keep_bytes (4 * sh.layers * sh.quarters)
    end;
    let slot = self_ex sc line in
    let ox = match List.assoc_opt "ox" opts with Some (Some o) -> Some (u8 o) | _ -> None in
    let oy = match List.assoc_opt "oy" opts with Some (Some o) -> Some (u8 o) | _ -> None in
    let px = match ox with Some o -> mk (B ("+", pixel (List.assoc "x" a.afields) slot, o)) U8 | None -> pixel (List.assoc "x" a.afields) slot in
    let py = match oy with Some o -> mk (B ("+", pixel (List.assoc "y" a.afields) slot, o)) U8 | None -> pixel (List.assoc "y" a.afields) slot in
    (match a.aslot with
     | Some base when sh.quarters > 1 ->
       (* a figure (msxdsl's draw_figure): quarter q of layer k on sprite
          base + q + k * Q, at (x + 16 (q mod nx), y + 16 (q / nx)); its
          pattern piece (frame * Q * L + q * L + k), its colour the piece's *)
       if not a.single then err line "draw %s: a figure on a pool: not yet (a single actor)" name;
       let q = sh.quarters and l = sh.layers in
       if base + q * l > 32 then err line "%s: sprites %d..%d past the 32" a.an base (base + q * l - 1);
       fixed_top := max !fixed_top (base + q * l);
       List.concat (List.init l (fun k -> List.init q (fun qi ->
           let piece = qi * l + k in
           let pat = match shown with
             | None -> mk (K (sh.base + 4 * piece)) U8
             | Some f -> mk (B ("+", mk (B ("*", mk (B ("+", mk (B ("*", f, mk (K (q * l)) U8)) U8, mk (K piece) U8)) U8,
                                               mk (K 4) U8)) U8, mk (K sh.base) U8)) U8 in
           let col = match List.assoc_opt "color" opts with
             | Some (Some c) -> u8 c
             | _ -> mk (K (List.nth sh.colours piece)) U8 in
           let off v d = if d = 0 then v else mk (B ("+", v, mk (K d) U8)) U8 in
           SCmd (DrawFixed (base + qi + k * q, None, off px (16 * (qi mod sh.fig_nx)), off py (16 * (qi / sh.fig_nx)), pat, col)))))
     | Some base ->
       if base + sh.layers * a.amax > 32 then err line "%s: sprites %d..%d past the 32" a.an base (base + sh.layers * a.amax - 1);
       fixed_top := max !fixed_top (base + sh.layers * a.amax);
       List.init sh.layers (fun k ->
           SCmd (DrawFixed (base + k * a.amax, (if a.single then None else Some slot), px, py, pattern k, colour k)))
     | None when sh.quarters > 1 ->
       (* a figure without fixed sprites (a pool's enemy): its quarters
          through the multiplexer, as many sprites as pieces; piece
          (frame * Q * L + q * L + k) *)
       uses_dl := true;
       let q = sh.quarters and l = sh.layers in
       let piece_ix qi k = match shown with
         | None -> mk (K (qi * l + k)) U8
         | Some f -> mk (B ("+", mk (B ("*", f, mk (K (q * l)) U8)) U8, mk (K (qi * l + k)) U8)) U8 in
       let col_of e = match List.assoc_opt "color" opts with
         | Some (Some c) -> u8 c
         | _ when uniform -> mk (K sh.colour) U8
         | _ ->
           let tname = "__" ^ name ^ "_cols" in
           let t = match Hashtbl.find_opt globals tname with
             | Some (GRom t, _) -> t
             | _ ->
               let t = { sname = tname; label = "t_" ^ tname; sty = Rom (U8, List.length sh.colours); owner = "";
                         init = None; rom = List.map (fun c -> VInt c) sh.colours } in
               Hashtbl.replace globals tname (GRom t, line); t in
           mk (Ix (t, e)) U8 in
       let off v d = if d = 0 then v else mk (B ("+", v, mk (K d) U8)) U8 in
       pre @ List.concat (List.init q (fun qi -> List.init l (fun k ->
           let e = piece_ix qi k in
           SCmd (Draw (off px (16 * (qi mod sh.fig_nx)), off py (16 * (qi / sh.fig_nx)),
                       mk (B ("+", mk (B ("*", e, mk (K 4) U8)) U8, mk (K sh.base) U8)) U8, col_of e)))))
     | None ->
       uses_dl := true;
       pre @ List.init sh.layers (fun k -> SCmd (Draw (px, py, pattern k, colour k))))
  | Cmd ("place", [ { e = Name an; _ }; n; region; away ], fields) ->
    (* place A count n random in R [away (x, y, r)] [(f e, …)] (LIBRARY
       L23): n spawns, each at a random place of R (the sprite's 16 x 16
       inside), at a distance of r at least from (x, y) by the larger of
       the differences, 8 attempts then the last; place each A: the live
       ones moved *)
    let a = match actor_named an with Some a -> a | None -> err line "place %s: not an actor" an in
    let at = line in
    let e x = { Syntax.e = x; at } and s x = { Syntax.s = x; line = at } in
    let cint n = e (Int n) in
    let x0, y0, x1, y1 = match region.e with
      | Name "arena" ->
        let g k d = match Hashtbl.find_opt globals ("__arena_" ^ k) with
          | Some _ -> int_of line (const_value ("__arena_" ^ k) line) | None -> d in
        g "x0" 0, g "y0" 0, g "x1" 256, g "y1" 192
      | Range ({ e = List [ p; q ]; _ }, { e = List [ r; t ]; _ }, false) ->
        let v x = int_of line (eval sc.cenv x) in v p, v q, v r, v t
      | _ -> err line "place … random in arena, or in (x0, y0)..(x1, y1)" in
    if x1 - 16 < x0 || y1 - 16 < y0 then err line "place: the region is smaller than 16 x 16";
    let px = Printf.sprintf "__px%d" line and py = Printf.sprintf "__py%d" line in
    let roll = [ s (Assign (e (Name px), e (Binop ("+", cint x0, e (Call (e (Name "rand"), [ Pos (cint (x1 - 16 - x0 + 1)) ]))))));
                 s (Assign (e (Name py), e (Binop ("+", cint y0, e (Call (e (Name "rand"), [ Pos (cint (y1 - 16 - y0 + 1)) ])))))) ] in
    let u16 x = e (Call (e (Name "u16"), [ Pos x ])) in
    let search = match away.e with
      | List [] -> roll
      | List [ ax; ay; r ] ->
        let far v c = e (Binop ("or", e (Compare (u16 (e (Name v)), [ ">=", e (Binop ("+", u16 c, r)) ])),
                                 e (Compare (e (Binop ("+", u16 (e (Name v)), r)), [ "<=", u16 c ])))) in
        [ s (Repeat (cint 8, roll @ [ s (If ([ e (Binop ("or", far px ax, far py ay)), [ s Break ] ], [])) ])) ]
      | _ -> err line "place … away (x, y, r)" in
    let locals = [ s (Local (px, Some (Syntax.TyName "u8"), cint 0)); s (Local (py, Some (Syntax.TyName "u8"), cint 0)) ] in
    (match n.e with
     | Name "each" ->
       if fields <> [] then err line "place each A …: the fields are the actors' own";
       let g = Printf.sprintf "__pe%d" line in
       let set f v = s (Assign (e (Field (e (Name g), f)), e (Name v))) in
       stmts sc (locals @ [ s (For (g, e (Name an), search @ [ set "x" px; set "y" py ])) ])
     | _ ->
       ignore a;
       let i = Printf.sprintf "__pi%d" line in
       let args = [ Syntax.Named ("x", e (Name px)); Named ("y", e (Name py)) ]
                  @ List.map (function (f, Some v) -> Syntax.Named (f, v) | (f, None) -> err line "place … (%s value)" f) fields in
       stmts sc (locals @ [ s (For (i, e (Range (cint 0, n, false)), search @ [ s (Expr (e (Spawn (an, args)))) ])) ]))
  | Cmd ("place", _, _) -> err line "place A count n random in R [away (x, y, r)] [(field e, …)]"
  | Cmd ("clear", pools, []) ->
    List.concat_map (fun (p : Syntax.expr) -> match p.e with
        | Name n ->
          let a = match actor_named n with Some a -> a | None -> err line "clear %s: not an actor" n in
          let i = new_local sc line (Printf.sprintf "__clr%d_%s" line n) U8 in
          (* an actor drawn with cells: each live one's cells erased *)
          let erase = match erase_cells sc line a (mk (V i) U8) with
            | [] -> []
            | e -> [ SIf (mk (Cmp ("!=", mk (Ix (a.alive, mk (V i) U8)) U8, mk (K 0) U8)) Bool, e, []) ] in
          [ SFor (i, mk (K 0) U8, mk (K a.amax) (if a.amax > 255 then U16 else U8), 1, false,
                  erase @ [ SSetIx (a.alive, mk (V i) U8, mk (K 0) U8) ] @ hide_fixed a (mk (V i) U8)) ]
        | _ -> err line "clear A, B") pools
  | Cmd ("palette", [ { e = Name "off"; _ } ], []) when String.starts_with ~prefix:"zx" !build_target && not (List.mem_assoc "off" !palettes) ->
    (* palette off (the Spectrum, mynos-4zav.10): ULAplus's palette off,
       the Spectrum's own colours again *)
    [ SExpr (mk (Rt ("zt_palette_off", [])) Void) ]
  | Cmd ("palette", [ { e = Name p; _ } ], []) when String.starts_with ~prefix:"zx" !build_target ->
    (* palette P (the Spectrum, mynos-4zav.10): its 64 entries to ULAplus,
       the palette on (a Spectrum without it: nothing, its colours stay) *)
    if not (List.mem_assoc p !palettes) then err line "%s is not a palette" p;
    [ SExpr (mk (Rt ("zt_palette", [ "hl", mk (KStr ("t_pal_" ^ p)) U16 ])) Void) ]
  | Cmd ("palette", [ { e = Name p; _ } ], []) ->
    (* palette P (SPEC B6): its 16 entries now *)
    if !build_target <> "msx2" then err line "palette %s: the MSX2's and the Spectrum's (ULAplus) (this build is for %s; put it under when msx2:)" p !build_target;
    if not (List.mem_assoc p !palettes) then err line "%s is not a palette" p;
    [ SExpr (mk (Rt ("zt_palette", [ "hl", mk (KStr ("t_pal_" ^ p)) U16 ])) Void) ]
  | Cmd ("fade", [ { e = Name a; _ }; { e = Name b; _ }; n ], []) ->
    (* fade A, B, n (SPEC B6): n + 1 palettes from A to B, one a frame (the
       game waits; the frame interrupt goes on: music) *)
    if !build_target <> "msx2" then err line "fade: the MSX2's palette (this build is for %s; put it under when msx2:)" !build_target;
    let pa = match List.assoc_opt a !palettes with Some (p, _) -> p | None -> err line "%s is not a palette" a in
    let pb = match List.assoc_opt b !palettes with Some (p, _) -> p | None -> err line "%s is not a palette" b in
    let n = int_of line (eval sc.cenv n) in
    if n < 1 || n > 254 then err line "fade A, B, n: n 1 to 254";
    let mix x y k = (x * (n - k) + y * k + n / 2) / n in
    let steps = List.concat (List.init (n + 1) (fun k ->
        pal_bytes (Array.init 16 (fun i -> let (r, g, bb) = pa.(i) and (r', g', b') = pb.(i) in
                                    mix r r' k, mix g g' k, mix bb b' k)))) in
    let tname = Printf.sprintf "__fade_%s_%s_%d" a b n in
    if not (Hashtbl.mem globals tname) then
      Hashtbl.replace globals tname (GRom { sname = tname; label = "t_" ^ tname; sty = Rom (U8, List.length steps); owner = "";
                                            init = None; rom = List.map (fun v -> VInt v) steps }, line);
    uses_ticks := true;
    [ SExpr (mk (Rt ("zt_fade", [ "hl", mk (KStr ("t_" ^ tname)) U16; "b", mk (K (n + 1)) U8 ])) Void) ]
  | Cmd (("freeze" | "thaw") as c, [], []) ->
    (* freeze (LIBRARY L23): from the next frame the actors with a still
       method only draw themselves (effects go on); thaw, or a go, ends it *)
    uses_freeze := true;
    [ SSet (zt_frozen, mk (K (if c = "freeze" then 1 else 0)) U8) ]
    @ (if c = "thaw" then List.map (fun t -> SSet (t, mk (K 0) U16)) !every_syms else [])
  | Cmd (c, args, opts) -> SCmd (command sc line c args opts) :: (if c = "screen" then !font_after_screen () else [])

and command sc line c args opts =
  let opt k = List.assoc_opt k opts in
  let u8 e = convert line U8 (elab sc (Some U8) e) in
  match c, args with
  | "screen", [ { e = Name ("tiles" | "text" as m); _ } ] -> screen_set := true; Screen m
  | "screen", [ { e = Name "tiles"; _ }; { e = Name "nofont"; _ } ] ->
    (* without the BIOS font: a game whose tiles fill the pattern table *)
    screen_set := true; Screen "tiles_nofont"
  | "screen", [ { e = Name "bitmap16"; _ } ] ->
    if !build_target <> "msx2" then err line "screen bitmap16: the MSX2's screen 5 (this build is for %s)" !build_target;
    screen_set := true; uses_s5 := true;
    Screen "bitmap16"
  | "screen", [ { e = Name "bitmap256"; _ } ] ->
    if !build_target <> "msx2" then err line "screen bitmap256: the MSX2's screen 8 (this build is for %s)" !build_target;
    screen_set := true; sc8 := true;
    Screen "bitmap256"
  | "screen", _ -> err line "screen tiles, text, bitmap16 or bitmap256"
  | "text", [ { e = Name "center"; _ }; y; s ] ->
    let v = eval sc.cenv s in
    let n = match v with VStr t -> String.length t | _ -> err line "text center y, \"a constant string\"" in
    command sc line "text" [ { e = Int ((32 - n) / 2); at = line }; y; s ] opts
  | "text", [ x; y; s ] ->
    (* text … color C [on P]: LIBRARY L19's, not built *)
    List.iter (fun (k, _) -> err line "text … %s: not yet" k) opts;
    let s = elab sc (Some Str) s in
    if s.t <> Str then err line "text x, y, a string (not a %s)" (show_ty s.t);
    Text (u8 x, u8 y, s)
  | "text", _ -> err line "text x, y, \"…\""
  | "number", [ x; y; v ] ->
    List.iter (fun (k, _) -> if k <> "digits" then err line "number … %s: not yet (digits n is)" k) opts;
    let v = elab sc None v in
    if not (is_int v.t) then err line "number x, y, a whole number (int(f) of a fix)";
    let d = match opt "digits" with
      | Some (Some e) -> let n = int_of line (eval [] e) in if n < 1 || n > 5 then err line "digits 1 to 5"; n
      | _ -> 0 in
    Number (u8 x, u8 y, v, d)
  | "number", _ -> err line "number x, y, value [digits n]"
  | "tile", [ x; y; t ] -> Put (u8 x, u8 y, u8 t)
  | "tile", _ -> err line "tile x, y, t"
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
    if not !debug then Logs [] else
    (match List.filter_map (function
        | `Text "" -> None
        | `Text s -> Some (Either.Left (string_label s))
        | `Hole -> let v = List.hd !vals in vals := List.tl !vals; Some (Either.Right v)) ps with
     | [] -> Logs [ Either.Left (string_label "") ]     (* log "": its newline *)
     | parts -> Logs parts)
  | "log", _ -> err line "log \"text {}\", value"
  | c, _ -> err line "%s: not this form (or not yet)" c

(* ---------------------------------------------------------------- the game *)

(* a legend's line after the tile: flags, then at most one action
   (LIBRARY §L17); a flag the library does not know is the game's (the
   bits 32, 64, 128 in order) *)
let game_bit line gflags f =
  match List.assoc_opt f !gflags with
  | Some b -> b
  | None ->
    let used = List.length (List.filter (fun (_, b) -> b >= 32) !gflags) in
    if used = 3 then err line "%s: the game has three flags of its own at most (bits 5..7)" f;
    let b = 32 lsl used in gflags := !gflags @ [ f, b ]; b

let tile_line ?tile_no line (flags : int array) gflags n toks =
  let gbit = game_bit line gflags in
  let set b = flags.(n) <- flags.(n) lor b in
  let rec go = function
    | [] -> None
    | Syntax.TName "pickup" :: r -> set 8; Some (APickup r)
    | Syntax.TName "key" :: Syntax.TName c :: r ->
      set 8; set (gbit "key");
      Some (AKey (c, match r with Syntax.TOp "," :: r -> r | r -> r))
    | Syntax.TName "door" :: r ->
      set 1; set (gbit "door");
      let c, r = match r with
        | Syntax.TName "opens" :: Syntax.TName "with" :: Syntax.TName c :: r -> Some c, r
        | r -> None, r in
      Some (ADoor (c, match r with Syntax.TOp "," :: r -> r | r -> r))
    | Syntax.TName "exit" :: r ->
      set (gbit "exit");
      let rec split acc = function
        | Syntax.TOp ":" :: s -> List.rev acc, s
        | t :: s -> split (t :: acc) s
        | [] -> err line "exit [if C]: STATEMENT" in
      let c, st = split [] r in
      let c = match c with Syntax.TName "if" :: c -> c | [] -> [] | _ -> err line "exit [if C]: STATEMENT" in
      Some (AExit (c, st))
    (* switch [becomes T] [, effects]: at the bump (a solid tile) or the
       touch, the tile (a block: its four) becomes T, remembered; then the
       effects (msxdsl's adventure kit's chest: a key inside) *)
    | Syntax.TName "switch" :: r ->
      let tn = match tile_no with Some f -> f | None -> err line "switch: a world's tile's action" in
      let b, r = match r with
        | Syntax.TName "becomes" :: Syntax.TName t :: r -> Some (tn t), r
        | Syntax.TName "opens" :: _ -> err line "switch opens doors: not yet (switch [becomes T] [, effects] is)"
        | r -> None, r in
      Some (ASwitch (b, match r with Syntax.TOp "," :: r -> r | r -> r))
    | Syntax.TName f :: r when List.mem_assoc f tile_flags -> set (List.assoc f tile_flags); go r
    (* LIBRARY L17's other actions (say, on touch/bump) and a spawn
       outside a world's legend: not built (they would become the game's
       flags, silently) *)
    | Syntax.TName (("say" | "on" | "spawn") as w) :: _ ->
      err line "%s (a tile's action): not yet (pickup, key C, door, switch, exit, hazard and the flags are)" w
    | Syntax.TName f :: r -> set (gbit f); go r
    | t :: _ -> err line "%s: a flag, or pickup, key C, door, exit" (Syntax.show t) in
  go toks

(* the rooms: from text (rows of rooms side by side, a space between,
   blank lines between rows of rooms, 32 columns a room), or from a Tiled
   map (msxdsl's World.from_tmx: 32 x (24 - top) cells a room) *)
(* world W = iso "ROOMS" blocks "BLOCKS" cols X rows Y layers Z ink I
   paper P bright B, its legend 'c': BLOCK (SPEC C14) *)
let load_iso line (w : Syntax.world) =
  let known = [ "blocks"; "objects"; "cols"; "rows"; "layers"; "ink"; "paper"; "bright"; "shifts"; "once"; "flip"; "dark"; "top" ] in
  List.iter (fun (k, _) -> if not (List.mem k known) then
                err line "world %s = iso: %s is not one of its options (%s)" w.wname k (String.concat ", " known)) w.wopts;
  let opt k d = match List.assoc_opt k w.wopts with Some (Some e) -> int_of line (eval [] e) | _ -> d in
  let bfile = match List.assoc_opt "blocks" w.wopts with
    | Some (Some { Syntax.e = Str f; _ }) -> f
    | _ -> err line "world %s = iso \"ROOMS\" blocks \"BLOCKS\"" w.wname in
  let nx = opt "cols" 7 and ny = opt "rows" 7 and nz = opt "layers" 5 in
  if nx < 1 || ny < 1 || nx + ny > 16 then err line "world %s = iso: cols + rows at most 16 (the screen's width)" w.wname;
  if nz < 1 || 8 * (nx + ny) + 12 * nz > 192 then err line "world %s = iso: the room is higher than the screen (8 (cols + rows) + 12 layers > 192)" w.wname;
  (* the Spectrum's attribute; the MSX's colour byte, the TMS9918's nearest *)
  let attr = if String.starts_with ~prefix:"zx" !build_target || !msx_cells then opt "ink" 7 + 8 * opt "paper" 0 + 64 * opt "bright" 0
    else begin
      let tms c = List.nth (if opt "bright" 0 = 0 then [ 1; 4; 6; 13; 12; 7; 10; 14 ] else [ 1; 5; 8; 13; 3; 7; 11; 15 ]) (c land 7) in
      16 * tms (opt "ink" 7) + tms (opt "paper" 0)
    end in
  (* the blocks: "block NAME", then up to 28 lines of up to 32
     characters: X (or #) ink, - paper, . or a space: nothing *)
  let blocks = ref [] in
  let cur = ref None in
  let close () = match !cur with
    | Some (n, rows) -> blocks := (n, List.rev rows) :: !blocks; cur := None
    | None -> () in
  List.iter (fun l ->
      let t = String.trim l in
      if String.starts_with ~prefix:"block " t then (close (); cur := Some (String.trim (String.sub t 6 (String.length t - 6)), []))
      else if t = "" || t.[0] = ';' then ()
      else match !cur with
        | Some (n, rows) ->
          if List.length rows >= 28 then err line "%s: block %s: 28 lines at most" bfile n;
          cur := Some (n, l :: rows)
        | None -> err line "%s: a block begins with \"block NAME\"" bfile) (String.split_on_char '\n' (read_rel line bfile));
  close ();
  (* "block NAME flat": a floor's slab, drawn before the objects; "block
     NAME face BASE left|right": BASE (a block above) with a picture
     painted on its left or right face, 12 lines of 16 (X ink, - paper:
     the face's own lines 1 to 12, the slope its: each two across a line
     lower), after the others (the engine paints it over BASE as it is
     drawn: 24 bytes, not a block's 224) *)
  (* "… inset N" (1 to 7): a block solid only in the square N units inside
     its cell on each side (a column's shaft, a jar: the walkers come as
     near as it is drawn) *)
  let insets = Hashtbl.create 8 in
  let all = List.map (fun (n, rows) ->
      let ws = String.split_on_char ' ' n |> List.filter (( <> ) "") in
      let ws = match List.rev ws with
        | k :: "inset" :: (_ :: _ as r) ->
          let k = match int_of_string_opt k with Some k when k >= 1 && k <= 7 -> k
                                               | _ -> err line "%s: block %s inset N: 1 to 7, not %s" bfile (List.nth (List.rev r) 0) k in
          Hashtbl.replace insets (List.nth (List.rev r) 0) k; List.rev r
        | _ -> ws in
      match ws with
      | [ n ] -> ((n, false), rows), None
      | [ n; "flat" ] -> ((n, true), rows), None
      | [ n; "face"; b; ("left" | "right" as sd) ] -> ((n, false), rows), Some (b, if sd = "left" then 0 else 1)
      | [ n; "flat" ] when Hashtbl.mem insets n -> err line "%s: block %s: flat or inset, not both" bfile n
      | _ -> err line "%s: block NAME [flat] [inset N], or block NAME face BASE left|right, not block %s" bfile n) (List.rev !blocks) in
  let rec plain_first seen_face = function
    | [] -> ()
    | (((n, _), _), None) :: _ when seen_face -> err line "%s: block %s after a painted block: the painted ones last" bfile n
    | (_, f) :: r -> plain_first (seen_face || f <> None) r in
  plain_first false all;
  let blocks = List.filter_map (fun (b, f) -> if f = None then Some b else None) all in
  let faces = List.filter_map (fun (((n, _), rows), f) -> match f with
      | None -> None
      | Some (b, side) ->
        let base = match List.find_index (fun ((x, _), _) -> x = b) blocks with
          | Some i -> i + 1 | None -> err line "%s: block %s face %s: no block %s above" bfile n b b in
        if List.length rows <> 12 then err line "%s: block %s face: 12 lines (of 16), not %d" bfile n (List.length rows);
        let d = Bytes.make 24 '\000' in
        List.iteri (fun r l ->
            if String.length (String.trim l) > 16 then err line "%s: block %s face: lines of 16 at most" bfile n;
            String.iteri (fun x c -> if x < 16 && (c = 'X' || c = '#') then
                             let k = 2 * r + x / 8 in
                             Bytes.set d k (Char.chr (Char.code (Bytes.get d k) lor (0x80 lsr (x mod 8))))) l) rows;
        Some ((n, base), side, Bytes.to_string d)) all in
  if blocks = [] || List.length blocks + List.length faces > 255 then err line "%s: 1 to 255 blocks" bfile;
  let picture rows =
    let b = Bytes.make 224 '\000' in
    List.iteri (fun r l ->
        for byte = 0 to 3 do
          let m = ref 0 and p = ref 0 in
          for bit = 0 to 7 do
            let j = 8 * byte + bit in
            let c = if j < String.length l then l.[j] else '.' in
            m := !m lsl 1; p := !p lsl 1;
            (match c with
             | 'X' | '#' -> p := !p lor 1
             | '-' -> ()
             | _ -> m := !m lor 1)
          done;
          Bytes.set b (8 * r + 2 * byte) (Char.chr !m);
          Bytes.set b (8 * r + 2 * byte + 1) (Char.chr !p)
        done) rows;
    for r = List.length rows to 27 do                (* (lines left out: nothing) *)
      for byte = 0 to 3 do Bytes.set b (8 * r + 2 * byte) '\255' done
    done;
    Bytes.to_string b in
  let block_no l n = match List.find_index (fun ((b, _), _) -> b = n) blocks with
    | Some i -> i + 1
    | None -> match List.find_index (fun ((f, _), _, _) -> f = n) faces with
      | Some i -> List.length blocks + i + 1
      | None -> err l "%s is not a block of %s" n bfile in
  let cmap = List.map (fun (c, toks, l) -> match toks with
      | Syntax.TName n :: _ -> Char.chr c, block_no l n
      | _ -> err l "an iso world's legend: 'c': BLOCK") w.legend in
  (* the rooms: "room" starts each; its layers from the floor up, a blank
     line between, each its rows of characters ('.' or a space: empty) *)
  let rooms = ref [] and layers = ref [] and layer = ref [] in
  let end_layer () = if !layer <> [] then (layers := List.rev !layer :: !layers; layer := []) in
  let end_room () = end_layer (); if !layers <> [] then (rooms := List.rev !layers :: !rooms; layers := []) in
  List.iter (fun l ->
      let t = String.trim l in
      if t = "room" || String.starts_with ~prefix:"room " t then (end_room (); layers := [])
      else if t = "" then end_layer ()
      else if t.[0] = ';' then ()
      else layer := l :: !layer) (String.split_on_char '\n' (read_rel line w.wfile));
  end_room ();
  let rooms = List.rev !rooms in
  if rooms = [] then err line "%s: no room" w.wfile;
  let cells k ls =
    if List.length ls > nz then err line "%s: room %d has %d layers (layers %d)" w.wfile k (List.length ls) nz;
    let b = Bytes.make (nx * ny * nz) '\000' in
    List.iteri (fun z rows ->
        if List.length rows > ny then err line "%s: room %d, layer %d: %d rows (rows %d)" w.wfile k z (List.length rows) ny;
        List.iteri (fun y r ->
            String.iteri (fun x c ->
                if x >= nx then (if c <> ' ' && c <> '.' then err line "%s: room %d, layer %d: a row longer than cols %d" w.wfile k z nx)
                else if c <> '.' && c <> ' ' then
                  match List.assoc_opt c cmap with
                  | Some n -> Bytes.set b ((z * ny + y) * nx + x) (Char.chr n)
                  | None -> err line "%s: room %d: '%c' is not in the legend" w.wfile k c) r) rows) ls;
    Bytes.to_string b in
  (* the objects' pictures: "object NAME [foot N] [base N] [width N]", then up to 48 lines of
     up to 24 characters (as a block's); or "object NAME mirror OTHER [foot
     N]", OTHER's picture (drawn above) the other way round, as wide (an
     object facing the other way: Knossos's Theseus). 8 copies, each shifted
     a pixel more (SPEC C14) *)
  (* shifts 4: the objects' pictures in 4 copies (x to 2 pixels), not 8: half the memory *)
  let iso_shifts = match List.assoc_opt "shifts" w.wopts with
    | Some (Some { Syntax.e = Int 4; _ }) -> 4
    | Some (Some { Syntax.e = Int 8; _ }) | None -> 8
    | Some _ -> err line "world %s = iso … shifts 4 (or 8)" w.wname in
  let tops_out = ref [] and mirror_out = ref [] and flip_out = ref [] in
  let once = List.mem_assoc "once" w.wopts in
  if once && iso_shifts <> 4 then err line "world %s = iso … once: with shifts 4 (shifted as drawn by 2 pixels)" w.wname;
  (* flip (with once): a figure in two parts' mirrors (Theseus facing the
     other ways) not kept: their picture's shifted copies composed, then
     the whole flipped (zi_comp, ZIFLIP: the bits reversed through the
     shift tables' last page), as it is placed; Knossos's 16, 8.6 KB *)
  let flip = List.mem_assoc "flip" w.wopts in
  if flip && not once then err line "world %s = iso … flip: with once" w.wname;
  (* the MSX: once and flip save the 128K's RAM, the pictures shifted and
     mirrored as drawn, in place; a cartridge's ROM keeps them shifted and
     mirrored by the compiler, in its banks (the same pixels: the copies 2
     pixels apart, as once's shifts), mynos-4zav.77.1 *)
  let msx = not (String.starts_with ~prefix:"zx" !build_target) in
  let once = once && not msx and flip = flip && not msx in
  let pics = match List.assoc_opt "objects" w.wopts with
    | Some (Some { Syntax.e = Str f; _ }) ->
      let ps = ref [] and cur = ref None and widths = Hashtbl.create 8 and tops = Hashtbl.create 8 in
      let close () = match !cur with Some (n, foot, rows, m) -> ps := (n, foot, List.rev rows, m) :: !ps; cur := None | None -> () in
      List.iter (fun l ->
          let t = String.trim l in
          if String.starts_with ~prefix:"object " t then begin
            close ();
            let bad () = err line "%s: object NAME [mirror OTHER] [foot N] [base N] [width N] [top OTHER LINE]" f in
            let num k = match int_of_string_opt k with Some v -> v | None -> bad () in
            match String.split_on_char ' ' t |> List.filter (( <> ) "") with
            | _ :: n :: opts ->
              let rec go (foot, base, m) = function
                | [] -> (foot, base, m)
                | "foot" :: k :: r -> go (num k, base, m) r
                | "base" :: k :: r -> go (foot, num k, m) r
                | "width" :: k :: r -> Hashtbl.replace widths n (num k); go (foot, base, m) r
                | "top" :: t :: k :: r -> Hashtbl.replace tops n (t, num k); go (foot, base, m) r
                | "mirror" :: o :: r -> go (foot, base, Some o) r
                | _ -> bad () in
              let foot, base, m = go (12, 0, None) opts in
              cur := Some ((n, base), foot, [], m)
            | _ -> bad ()
          end
          else if t = "" || t.[0] = ';' then ()
          else match !cur with
            | Some ((n, _), _, _, Some _) -> err line "%s: object %s is a mirror: no lines of its own" f n
            | Some (n, foot, rows, None) -> cur := Some (n, foot, l :: rows, None)
            | None -> err line "%s: an object's picture begins with \"object NAME\"" f) (String.split_on_char '\n' (read_rel line f));
      close ();
      (* its width: up to its last column with something in it, or width
         N (pictures that make one, as Knossos's Theseus's top half and
         his legs: centred alike) *)
      let width ?n rows =
        let w = List.fold_left (fun m r ->
            let k = ref (String.length r) in
            while !k > 0 && (r.[!k - 1] = '.' || r.[!k - 1] = ' ') do decr k done;
            max m !k) 0 rows in
        match Option.bind n (Hashtbl.find_opt widths) with
        | Some v when v < w -> err line "%s: object %s: width %d, its picture is %d across" f (Option.get n) v w
        | Some v -> v | None -> w in
      let drawn = List.rev !ps in
      let ps = List.map (fun (n, foot, rows, m) -> match m with
          | None -> (n, foot, rows, width ~n:(fst n) rows)
          | Some o -> (match List.find_opt (fun ((n', _), _, _, m') -> n' = o && m' = None) drawn with
              | Some (_, _, src, _) ->
                let w = width ~n:o src in
                let pad r = if String.length r >= w then String.sub r 0 w else r ^ String.make (w - String.length r) '.' in
                (n, foot, List.map (fun r -> String.init w (fun i -> (pad r).[w - 1 - i])) src, w)
              | None -> err line "%s: object %s mirror %s: no picture %s drawn above" f (fst n) o o)) drawn in
      (* once: the pictures of a figure in two parts (a top, or one with
         a top) and their mirrors keep their shifted copies (placed at
         every step: composed and shifted as drawn would be slower); the
         others stored once (-1), a mirror its picture's number. -2: the
         shifted copies *)
      let pre = Hashtbl.create 8 in
      Hashtbl.iter (fun n (t, _) -> Hashtbl.replace pre n (); Hashtbl.replace pre t ()) tops;
      let rec close () =
        let more = List.exists (fun ((n, _), _, _, m) -> match m with
            | Some o when Hashtbl.mem pre n <> Hashtbl.mem pre o -> Hashtbl.replace pre n (); Hashtbl.replace pre o (); true
            | _ -> false) drawn in
        if more then close () in
      close ();
      mirror_out := List.map (fun ((n, _), _, _, m) ->
          if not once || Hashtbl.mem pre n then -2
          else match m with
            | Some o -> (match List.find_index (fun ((n', _), _, _, m') -> n' = o && m' = None) drawn with Some i -> i | None -> -1)
            | None -> -1) drawn;
      flip_out := List.map (fun ((n, _), _, _, m) ->
          match m with
          | Some o when flip && Hashtbl.mem pre n ->
            (match List.find_index (fun ((n', _), _, _, m') -> n' = o && m' = None) drawn with Some i -> i | None -> -1)
          | _ -> -1) drawn;
      List.map2 (fun (((n, base), foot, rows, w), fl) mi ->
          let h = List.length rows in
          if w < 1 || w > 24 || h < 1 || h > 48 then err line "%s: object %s: 1 to 24 pixels across, 1 to 48 lines" f n;
          let wb = (w + 7) / 8 + 1 in
          let b = Buffer.create (8 * wb * h * 2) in
          (* (flipped: its copies its picture's, an even width: a copy each 2 pixels) *)
          if fl >= 0 && w land 1 <> 0 then err line "%s: object %s: flip, an even width (%d)" f n w;
          if fl >= 0 then () else
          (* once: one copy, wb - 1 bytes a line, each its mask (1:
             opaque, so that shifted in, the zeros are nothing) and its
             picture; a mirror none (its picture's, flipped as drawn) *)
          if mi <> -2 then begin
            if mi < 0 then
              List.iter (fun r ->
                  for byte = 0 to wb - 2 do
                    let m = ref 0 and p = ref 0 in
                    for bit = 0 to 7 do
                      let j = 8 * byte + bit in
                      let c = if j < String.length r && j < w then r.[j] else '.' in
                      m := !m lsl 1; p := !p lsl 1;
                      (match c with 'X' | '#' -> m := !m lor 1; p := !p lor 1 | '-' -> m := !m lor 1 | _ -> ())
                    done;
                    Buffer.add_char b (Char.chr !m); Buffer.add_char b (Char.chr !p)
                  done) rows
          end else
          for c = 0 to iso_shifts - 1 do
            let sh = c * 8 / iso_shifts in
            List.iter (fun r ->
                for byte = 0 to wb - 1 do
                  let m = ref 0 and p = ref 0 in
                  for bit = 0 to 7 do
                    let j = 8 * byte + bit - sh in
                    let c = if j >= 0 && j < String.length r && j < w then r.[j] else '.' in
                    m := !m lsl 1; p := !p lsl 1;
                    (match c with 'X' | '#' -> p := !p lor 1 | '-' -> () | _ -> m := !m lor 1)
                  done;
                  Buffer.add_char b (Char.chr !m); Buffer.add_char b (Char.chr !p)
                done) rows
          done;
          (n, (wb, h, w, foot, base, Buffer.contents b))) (List.combine ps !flip_out) !mirror_out
      |> fun pics ->
      (* top OTHER LINE: OTHER drawn over this picture, this one from
         OTHER's line LINE on (a figure in two parts, composed as it is
         placed: zi_comp); its lines in the table the whole's *)
      let tops_of = List.map (fun (n, (wb, h, w, foot, base, d)) ->
          match Hashtbl.find_opt tops n with
          | None -> (n, (wb, h, w, foot, base, d)), (255, 0)
          | Some (t, k) ->
            (match List.find_index (fun (p, _) -> p = t) pics with
             | None -> err line "%s: object %s top %s: no picture %s" f n t t
             | Some ti ->
               let (twb, th, tw, _, _, _) = List.assoc t pics in
               if Hashtbl.mem tops t then err line "%s: object %s top %s: %s has a top of its own" f n t t;
               if tw <> w || twb <> wb then err line "%s: object %s top %s: as wide as it (width N on both)" f n t;
               if k + h < th || k < 0 then err line "%s: object %s top %s %d: its lines end at %d, before the top's (%d)" f n t k (k + h) th;
               (n, (wb, k + h, w, foot, base, d)), (ti, k))) pics in
      tops_out := List.map snd tops_of;
      List.map fst tops_of
    | Some _ -> err line "world %s = iso … objects \"FILE\"" w.wname
    | None -> [] in
  if List.length pics > 128 then err line "world %s = iso: 128 objects' pictures at most" w.wname;
  { i_x = nx; i_y = ny; i_z = nz; i_attr = attr; i_blocks = List.map (fun (_, r) -> picture r) blocks;
    i_rooms = List.mapi cells rooms;
    i_flat = List.map (fun ((_, f), _) -> f) blocks @ List.map (fun ((_, b), _, _) -> snd (fst (List.nth blocks (b - 1)))) faces;
    i_inset = (let ins ((n, _), _) = Option.value (Hashtbl.find_opt insets n) ~default:0 in
               List.map ins blocks @ List.map (fun ((_, b), _, _) -> ins (List.nth blocks (b - 1))) faces);
    i_faces = List.map (fun ((_, b), side, d) -> (b, side, d)) faces; i_pics = pics; i_shifts = iso_shifts;
    i_tops = (if !tops_out = [] then List.map (fun _ -> (255, 0)) pics else !tops_out);
    i_top = (match List.assoc_opt "top" w.wopts with
        | Some (Some e) ->
          let t = int_of line (eval [] e) in
          if t < 0 || t + 8 * (nx + ny) + 12 * nz > 192 then err line "world %s = iso … top %d: the room from 0 to %d" w.wname t (192 - 8 * (nx + ny) - 12 * nz);
          t
        | _ -> -1);
    i_once = once; i_mirror = (if !mirror_out <> [] then !mirror_out else List.map (fun _ -> -2) pics);
    i_flip = (if !flip_out <> [] then !flip_out else List.map (fun _ -> -1) pics);
    i_dark = List.mem_assoc "dark" w.wopts }

let load_world line (w : Syntax.world) =
  let opt k = match List.assoc_opt k w.wopts with Some (Some e) -> Some e | _ -> None in
  let ts = match opt "tiles" with
    | Some { Syntax.e = Name t; _ } -> (match List.assoc_opt t !tilesets with
        | Some ts -> if ts.ts_base <> tile_base then err line "a world's tiles start at %d (%s is at %d)" tile_base t ts.ts_base; ts
        | None -> err line "%s is not tiles" t)
    | _ -> err line "world … tiles T" in
  let top = match opt "top" with Some e -> int_of line (eval [] e) | None -> 0 in
  List.iter (fun (k, _) -> if not (List.mem k [ "tiles"; "top" ]) then err line "world … %s: not yet" k) w.wopts;
  let tile_no n = match List.find_index (( = ) n) ts.ts_names with
    | Some i -> tile_base + i | None -> err line "%s is not a tile of the world's tiles" n in
  let flags = Array.make 256 0 and gflags = ref tile_flags and actions = ref [] in
  let rooms = ref [] and spawns = ref [] and hero = ref None and anims = ref [] and nonce = ref 0 in
  (* the world's hero (L1: the singleton with a controller): the first
     single actor spawned that has one (a platformer's on_ground, a
     topdown's facing), else the first single one *)
  let ctrl_of ai = List.mem_assoc "on_ground" ai.afields || List.mem_assoc "facing" ai.afields in
  let note_hero a l = match actor_named a with
    | Some ai ->
      if ai.single then
        (match !hero with
         | None -> hero := Some a
         | Some h -> (match actor_named h with
             | Some hi when not (ctrl_of hi) && ctrl_of ai -> hero := Some a
             | _ -> ()))
    | None -> err l "%s is not an actor" a in
  let h, w_cols, w_rows, empty =
    match w.wkind with
    | "txt" ->
      if List.exists (fun (n, _, _) -> n <> "on room") w.named then err line "a txt world's legend is by character ('c': …)";
      let lines = String.split_on_char '\n' (read_rel line w.wfile) in
      let blocks = List.fold_left (fun acc l ->
          if String.trim l = "" then (match acc with [] :: _ -> acc | _ -> [] :: acc)
          else match acc with b :: rest -> (l :: b) :: rest | [] -> [ [ l ] ]) [ [] ] lines
                   |> List.filter (( <> ) []) |> List.rev_map List.rev in
      (* a world of blocks (tiles … block 16): a character a 16x16 block,
         2 x 2 cells; the rooms 16 characters wide *)
      let bk = ts.ts_block in
      let rw = 32 / bk in
      let lh = match blocks with b :: _ -> List.length b | [] -> err line "%s has no room" w.wfile in
      let h = lh * bk in
      if h + top > 24 then err line "%d rows of room and %d on top: more than 24" h top;
      let grid = List.map (fun b ->
          if List.length b <> lh then err line "the rows of rooms have %d and %d lines" lh (List.length b);
          let cols = List.map (fun l -> List.filter (( <> ) "") (String.split_on_char ' ' l)) b in
          let n = List.length (List.hd cols) in
          List.init n (fun k -> List.map (fun r -> match List.nth_opt r k with
              | Some s when String.length s = rw -> s
              | Some s -> err line "a room's line is %d characters, not %d" (String.length s) rw
              | None -> err line "the rooms of a row have different widths") cols)) blocks in
      let w_cols = List.length (List.hd grid) and w_rows = List.length grid in
      let empty = if List.mem "empty" ts.ts_names then tile_no "empty" else tile_base in
      (* 'c': [T [flags]] spawn A [(f = v, …)] [once]: A born there at
         each entry into the room, on tile T (the empty tile without one),
         its fields given; once: not again once a slot born there is
         killed (taken, as a pickup: an item, a boss) *)
      let rec at_spawn acc = function
        | Syntax.TName "spawn" :: r -> Some (List.rev acc, r)
        | t :: r -> at_spawn (t :: acc) r
        | [] -> None in
      let spawn_of l = function
        | Syntax.TName a :: r ->
          let ai = match actor_named a with Some ai -> ai | None -> err l "spawn %s: not an actor" a in
          let rec fields acc = function
            | Syntax.TOp ")" :: r -> List.rev acc, r
            | Syntax.TOp "," :: r -> fields acc r
            | Syntax.TName f :: Syntax.TOp "=" :: r ->
              let rec upto d acc' = function
                | (Syntax.TOp ("," | ")") :: _) as r when d = 0 -> List.rev acc', r
                | (Syntax.TOp "(" as t) :: r -> upto (d + 1) (t :: acc') r
                | (Syntax.TOp ")" as t) :: r -> upto (d - 1) (t :: acc') r
                | t :: r -> upto d (t :: acc') r
                | [] -> err l "spawn %s(%s = …: no closing bracket" a f in
              let e, r = upto 0 [] r in
              if not (List.mem_assoc f ai.afields) then err l "spawn %s(%s = …): %s has no field %s" a f a f;
              fields ((f, int_of l (eval [] (Syntax.expr { Syntax.toks = e; no = l }))) :: acc) r
            | _ -> err l "spawn %s(field = value, …)" a in
          let fs, r = match r with Syntax.TOp "(" :: r -> fields [] r | r -> [], r in
          let once = match r with [] -> false | [ Syntax.TName "once" ] -> true | _ -> err l "spawn A [(f = v, …)] [once]" in
          a, fs, once
        | _ -> err l "spawn A" in
      let legend = List.map (fun (c, toks, l) ->
          match at_spawn [] toks with
          | Some (tp, sp) ->
            let n = match tp with
              | [] -> empty
              | Syntax.TName t :: rest ->
                let n = tile_no t in
                (match tile_line ~tile_no l flags gflags n rest with
                 | Some _ -> err l "'%c': a tile with an action and a spawn: not yet" (Char.chr c) | None -> ());
                for q = 1 to bk * bk - 1 do flags.(n + q) <- flags.(n) done;
                n
              | _ -> err l "'c': [T [flags]] spawn A" in
            let a, fs, once = spawn_of l sp in
            (Char.chr c, `Spawn (a, fs, once, n), l)
          | None ->
          match toks with
          | Syntax.TName t :: rest ->
            let n = tile_no t in
            (match tile_line ~tile_no l flags gflags n rest with
             | Some a -> actions := (n, a, l) :: !actions
             | None -> ());
            (* a block: its four tiles the flags of its first *)
            for q = 1 to bk * bk - 1 do flags.(n + q) <- flags.(n) done;
            (Char.chr c, `Tile n, l)
          | _ -> err l "'c': a tile and its flags, or spawn Actor") w.legend in
      List.iteri (fun ry row ->
          List.iteri (fun rx room ->
              let idx = ry * w_cols + rx in
              let cells = Array.make (32 * h) empty in
              let sp = ref [] in
              let put r c n = if bk = 1 then cells.(r * 32 + c) <- n
                else List.iteri (fun q (dr, dc) -> cells.((2 * r + dr) * 32 + 2 * c + dc) <- n + q) [ (0, 0); (0, 1); (1, 0); (1, 1) ] in
              List.iteri (fun r line_ ->
                  String.iteri (fun c ch ->
                      match List.find_opt (fun (k, _, _) -> k = ch) legend with
                      | Some (_, `Tile n, _) -> put r c n
                      | Some (_, `Spawn (a, fs, once, n), l) ->
                        note_hero a l; put r c n;
                        let fs = if once then (incr nonce; fs @ [ "__once", !nonce - 1 ]) else fs in
                        sp := (a, c * 8 * bk, (top + r * bk) * 8, fs) :: !sp
                      | None -> err line "'%c' in room (%d, %d) is not in the legend" ch rx ry) line_) room;
              rooms := cells :: !rooms;
              spawns := (idx, List.rev !sp) :: !spawns) row) grid;
      h, w_cols, w_rows, empty
    | "tiled" ->
      if w.legend <> [] then err line "a tiled world's legend is by tile name (NAME: …)";
      let m = try Tiled.read ~read_file:(fun p -> read_rel line p) w.wfile with Tiled.Error e -> err line "%s" e in
      let h = 24 - top in
      if m.width mod 32 <> 0 || m.height mod h <> 0 then
        err line "%s is %d x %d tiles, not a multiple of 32 x %d (rooms)" w.wfile m.width m.height h;
      let w_cols = m.width / 32 and w_rows = m.height / h in
      let ntiles = List.length ts.ts_names in
      Array.iter (fun c -> if c >= ntiles then err line "%s: tile %d, the tiles have %d" w.wfile c ntiles) m.cells;
      (* the tileset's bool properties: flags *)
      List.iter (fun (id, ps) ->
          if id < ntiles then
            List.iter (fun f ->
                flags.(tile_base + id) <- flags.(tile_base + id) lor game_bit line gflags f) ps) m.props;
      (* the legend by name: more flags, the actions *)
      List.iter (fun (n, toks, l) ->
          if n <> "on room" then
          let t = tile_no n in
          match tile_line ~tile_no l flags gflags t toks with Some a -> actions := (t, a, l) :: !actions | None -> ()) w.named;
      for ry = 0 to w_rows - 1 do
        for rx = 0 to w_cols - 1 do
          rooms := Array.init (32 * h) (fun i -> tile_base + m.cells.((ry * h + i / 32) * m.width + rx * 32 + i mod 32)) :: !rooms
        done
      done;
      let by_room = Array.make (w_cols * w_rows) [] in
      List.iter (fun (kind, x, y, ps) ->
          let a = match List.find_opt (fun (n, _) -> String.lowercase_ascii n = String.lowercase_ascii kind) !actors with
            | Some (n, _) -> n | None -> err line "%s: an object of type %s, and no actor %s" w.wfile kind kind in
          note_hero a line;
          let rx = x / 256 and ry = y / (h * 8) in
          if rx < w_cols && ry < w_rows then
            by_room.(ry * w_cols + rx) <- by_room.(ry * w_cols + rx) @ [ a, x mod 256, y mod (h * 8) + top * 8, ps ]) m.objects;
      Array.iteri (fun i sp -> spawns := (i, sp) :: !spawns) by_room;
      anims := List.map (fun (t, fr, every) -> tile_base + t, List.map (fun f -> tile_base + f) fr, every) m.anims;
      h, w_cols, w_rows, tile_base
    | k -> err line "world … = rooms %s: txt (the default) or tiled" k in
  let wsym n t = { sname = n; label = n; sty = t; owner = ""; init = None; rom = [] } in
  (* what a taken tile becomes: the empty tile; in a world of blocks the
     same quarter of the empty block *)
  let nt = List.length ts.ts_names in
  let after = Array.init 256 (fun t ->
      if ts.ts_block = 2 && t >= tile_base && t < tile_base + nt then empty + (t - tile_base) mod 4 else empty) in
  let bq = ts.ts_block * ts.ts_block in
  List.iter (fun (n, a, _) -> match a with
      | ASwitch (Some b, _) -> for q = 0 to bq - 1 do after.(n + q) <- b + q done
      | _ -> ()) !actions;
  (* the doors: the cells of door tiles, joined to their neighbours (in
     the room, and across its edges into the next rooms), a door each
     group: it opens whole (msxdsl's adventure kit's doors) *)
  (* (the door flag: a door of two tiles, castle's door_t over door_b,
     the action on one, the flag on both) *)
  let dbit = match List.assoc_opt "door" !gflags with Some b -> b | None -> 0 in
  let is_door = Array.init 256 (fun t -> dbit <> 0 && flags.(t) land dbit <> 0) in
  let rooms_a = Array.of_list (List.rev !rooms) in
  let doors =
    let seen = Hashtbl.create 64 and groups = ref [] in
    let door r c = r >= 0 && r < Array.length rooms_a && c >= 0 && c < 32 * h && is_door.(rooms_a.(r).(c)) in
    let next r c = (* the neighbours: (room, cell) *)
      let row = c / 32 and col = c mod 32 and rx = r mod w_cols and ry = r / w_cols in
      (if col > 0 then [ r, c - 1 ] else if rx > 0 then [ r - 1, c + 31 ] else [])
      @ (if col < 31 then [ r, c + 1 ] else if rx < w_cols - 1 then [ r + 1, c - 31 ] else [])
      @ (if row > 0 then [ r, c - 32 ] else if ry > 0 then [ r - w_cols, c + 32 * (h - 1) ] else [])
      @ (if row < h - 1 then [ r, c + 32 ] else if ry < w_rows - 1 then [ r + w_cols, c - 32 * (h - 1) ] else []) in
    Array.iteri (fun r cells -> Array.iteri (fun c _ ->
        if door r c && not (Hashtbl.mem seen (r, c)) then begin
          let g = ref [] in
          let rec visit (r, c) =
            if door r c && not (Hashtbl.mem seen (r, c)) then begin
              Hashtbl.add seen (r, c) (); g := (r, c) :: !g; List.iter visit (next r c) end in
          visit (r, c);
          groups := List.sort compare !g :: !groups
        end) cells) rooms_a;
    List.rev !groups in
  if List.length (List.concat doors) > 255 then err line "%d door cells: 255 at most" (List.length (List.concat doors));
  { w_name = w.wname; w_cols; w_rows; w_h = h; w_top = top; w_tiles = ts; w_rooms = List.rev !rooms;
    w_flags = flags; w_spawns = List.sort compare !spawns |> List.map (fun (i, sp) -> i, sp);
    w_actions = List.rev !actions; w_gflags = !gflags; w_anims = !anims; w_empty = empty; w_hero = !hero;
    w_after = after; w_block = ts.ts_block; w_doors = doors; w_once = !nonce;
    w_onroom = List.find_map (fun (n, t, l) -> if n = "on room" then Some (t, l) else None) w.named;
    w_room = wsym "zw_room" (Arr (U8, 32 * h)); w_taken = wsym "zw_taken" (Arr (U8, w_cols * w_rows * 4 * h + 2 * ((!nonce + 15) / 16)));
    w_cur = wsym "zw_cur" U8; w_rx = wsym "zw_rx" U8; w_ry = wsym "zw_ry" U8; w_scene = wsym "zw_scene" U8;
    w_ex = wsym "zw_entry_x" U8; w_ey = wsym "zw_entry_y" U8 }

(* a world whose taken tiles do not all become the empty tile *)
let world_after (w : world_info) = Array.exists (fun t -> t <> w.w_empty) w.w_after

(* the world's data for the assembler *)
let world_rom (w : world_info) =
  let b = Buffer.create 8192 in
  let db l = List.iteri (fun i v -> if i mod 16 = 0 then Buffer.add_string b (if i = 0 then "    db " else "\n    db ") else Buffer.add_char b ',';
                           Buffer.add_string b (string_of_int v)) l; Buffer.add_char b '\n' in
  (* the flags on a page of their own: ld h,zw_flags >> 8 / ld l,tile *)
  Buffer.add_string b "    ds (256 - ($ & 255)) & 255\nzw_flags:\n"; db (Array.to_list w.w_flags);
  (* what a taken tile becomes, on the next page (zw_load, take) *)
  if world_after w then begin Buffer.add_string b "zw_after:\n"; db (Array.to_list w.w_after) end;
  if String.length !build_target >= 2 && String.sub !build_target 0 2 = "zx" then begin
    (* the Spectrum: the patterns (zw_tiles puts them in the glyph
       pages), an attribute a tile *)
    let pats, attrs = zx_tiles w.w_tiles in
    Buffer.add_string b "zw_tile_src:\n"; db pats;
    Buffer.add_string b "zw_tile_attr:\n"; db attrs
  end else begin
    Buffer.add_string b "zw_tile_pat:\n"; db w.w_tiles.ts_pat;
    Buffer.add_string b "zw_tile_col:\n"; db w.w_tiles.ts_col
  end;
  Buffer.add_string b "zw_rooms_addr:\n";
  List.iteri (fun i _ -> Printf.bprintf b "    dw zw_room_%d\n" i) w.w_rooms;
  (* each room's cells: a fill (a count 1..127, its tile: the runs of 8
     cells or more, written eight at a time) or a literal (128 + a count
     1..127, the cells: copied by ldir); 0 ends *)
  let rle cells =
    let out = ref [] and lit = ref [] and i = ref 0 and n = Array.length cells in
    let flush () =
      if !lit <> [] then begin
        out := List.rev_append ((128 + List.length !lit) :: !lit) !out;
        lit := []
      end in
    while !i < n do
      let t = cells.(!i) and k = ref 1 in
      while !i + !k < n && cells.(!i + !k) = t && !k < 127 do incr k done;
      if !k >= 8 then begin flush (); out := t :: !k :: !out; i := !i + !k end
      else begin
        lit := !lit @ [ t ]; incr i;
        if List.length !lit = 127 then flush ()
      end
    done;
    flush ();
    List.rev (0 :: !out) in
  List.iteri (fun i cells -> Printf.bprintf b "zw_room_%d:\n" i; db (rle cells)) w.w_rooms;
  Buffer.contents b

(* a map (map M = txt "f.txt" tiles T: legend): its rows of 32 tiles, by
   the legend's characters; a tile's flags (D11: no actions, no spawns) *)
let load_map line (w : Syntax.world) =
  let opt k = match List.assoc_opt k w.wopts with Some (Some e) -> Some e | _ -> None in
  let ts = match opt "tiles" with
    | Some { Syntax.e = Name t; _ } -> (match List.assoc_opt t !tilesets with
        | Some ts -> ts
        | None -> err line "%s is not tiles" t)
    | _ -> err line "map … tiles T" in
  List.iter (fun (k, _) -> if k <> "tiles" then err line "map … %s: not yet" k) w.wopts;
  if w.wkind <> "txt" && w.wkind <> "csv" then err line "map %s = txt \"FILE\" or csv \"FILE\" (not %s)" w.wname w.wkind;
  let tbase = ts.ts_base in
  let tile_no n = match List.find_index (( = ) n) ts.ts_names with
    | Some i -> tbase + i | None -> err line "%s is not a tile of the map's tiles" n in
  let flags = Array.make 256 0 and gflags = ref tile_flags in
  (* the sheet's own flags (flags csv) *)
  (match ts.ts_flags with
   | Some fl -> Array.iteri (fun i v -> if tbase + i < 256 then flags.(tbase + i) <- v) fl
   | None -> ());
  if w.wkind = "csv" then begin
    (* rows of 32 tile numbers (the tiles' order, 0 the first); a legend
       of tile names and their flags: NAME: solid … *)
    List.iter (fun (n, toks, l) ->
        if n = "on room" then err l "a map has no on room";
        match tile_line l flags gflags (tile_no n) toks with
        | Some _ -> err l "a map's tile has flags, not actions (pickup, key, door, exit)"
        | None -> ()) w.named;
    if w.legend <> [] then err line "a csv map's legend names its tiles (NAME: flags)";
    let rows = String.split_on_char '\n' (read_rel line w.wfile)
               |> List.map String.trim
               |> List.filter (fun l -> l <> "" && l.[0] <> '#') in
    if rows = [] then err line "%s has no rows" w.wfile;
    let nt = List.length ts.ts_names in
    let width = List.length (String.split_on_char ',' (List.hd rows)) in
    if width < 32 then err line "%s: rows of %d cells (32 at least)" w.wfile width;
    let cells = Array.make (width * List.length rows) tbase in
    List.iteri (fun r l ->
        let vs = List.map String.trim (String.split_on_char ',' l) in
        if List.length vs <> width then err line "%s: row %d has %d cells, not %d" w.wfile (r + 1) (List.length vs) width;
        List.iteri (fun c v -> match int_of_string_opt v with
            | Some n when n >= 0 && n < nt -> cells.(r * width + c) <- tbase + n
            | _ -> err line "%s: row %d: %s is not a tile (0..%d)" w.wfile (r + 1) v (nt - 1)) vs) rows;
    ts, cells, List.length rows, flags, width
  end else
  (* 'c': [T [flags]] spawn A: an actor born there as its column comes
     into a horizontal scroller's view (lib's map spawns), on tile T (the
     map's empty, or its first, without one) *)
  let empty = if List.mem "empty" ts.ts_names then tile_no "empty" else tbase in
  let rec no_spawn = function
    | [ Syntax.TName "spawn"; Syntax.TName a ] ->
      if actor_named a = None then err line "spawn %s: not an actor" a; []
    | Syntax.TName "spawn" :: _ -> err line "'c': … spawn A (an actor's name, the line's end)"
    | t :: r -> t :: no_spawn r
    | [] -> [] in
  let legend = List.map (fun (c, toks, l) ->
      match no_spawn toks with
      | [] -> (Char.chr c, empty)
      | Syntax.TName t :: rest ->
        let n = tile_no t in
        (match tile_line l flags gflags n rest with
         | Some _ -> err l "a map's tile has flags, not actions (pickup, key, door, exit)"
         | None -> ());
        (Char.chr c, n)
      | _ -> err l "'c': a tile and its flags [spawn A]") w.legend in
  let rows = String.split_on_char '\n' (read_rel line w.wfile)
             |> List.map (fun l -> if String.length l > 0 && l.[String.length l - 1] = '\r' then String.sub l 0 (String.length l - 1) else l)
             |> List.filter (fun l -> String.trim l <> "") in
  if rows = [] then err line "%s has no rows" w.wfile;
  let width = String.length (List.hd rows) in
  if width < 32 then err line "%s: rows of %d characters (32 at least)" w.wfile width;
  let cells = Array.make (width * List.length rows) tbase in
  List.iteri (fun r l ->
      if String.length l <> width then err line "%s: row %d is %d characters, not %d" w.wfile (r + 1) (String.length l) width;
      String.iteri (fun c ch -> match List.assoc_opt ch legend with
          | Some n -> cells.(r * width + c) <- n
          | None -> err line "%s: '%c' (row %d) is not in the legend" w.wfile ch (r + 1)) l) rows;
  ts, cells, List.length rows, flags, width

(* Scroller smooth's map (msxdsl's Tilemap.smooth_scroll): each pair of
   horizontal neighbours (a, b) of the map, P of them, and for each shift
   s of the steps the pattern of a's pixels from column s * 8 / steps
   followed by b's, its 8x1 rows two colours (a's background if it is
   there, else the commonest; a third colour an error naming the pair,
   or with clash fg painted with the commonest other: msxdsl's
   clash="fg"); the map one column narrower, of pair numbers, the pairs at the top of the patterns (256 - steps * P to 255).
   far (parallax T / d): T's pair with itself is T rolled (the scroll
   moves it at runtime, at 1/d of the speed: its 8 rolls returned), T's
   pixels beside another tile its background (only the far tile's own
   cells show the far layer) *)
and smooth_map ?(fg_clash = false) ?far ?(pad = 0) line (ts : tileset) cells h (flags : int array) w steps =
  let index = Hashtbl.create 64 and pairs = ref [] and np = ref 0 in
  (* the far tile's pair first (stages: the same pattern in every stage) *)
  (match far with Some (t, _) -> Hashtbl.replace index (t, t) 0; pairs := [ (t, t) ]; np := 1 | None -> ());
  let pmap = Array.make ((w - 1) * h) 0 in
  for r = 0 to h - 1 do
    for c = 0 to w - 2 do
      let k = (cells.(r * w + c), cells.(r * w + c + 1)) in
      let p = match Hashtbl.find_opt index k with
        | Some p -> p
        | None -> let p = !np in Hashtbl.replace index k p; pairs := k :: !pairs; incr np; p in
      pmap.(r * (w - 1) + c) <- p
    done
  done;
  (* stages: as many pairs as the stage with the most (the others' copies of their first) *)
  if pad > !np then begin
    let first = List.nth (List.rev !pairs) 0 in
    for _ = !np + 1 to pad do pairs := first :: !pairs done;
    np := pad
  end;
  let pairs = Array.of_list (List.rev !pairs) and np = !np in
  if 128 + np * steps > 256 then begin
    let fits = List.filter (fun st -> st < steps && 128 + np * st <= 256) [ 8; 4; 2 ] in
    err line "Scroller smooth: %d tile pairs x %d steps = %d patterns, 128 fit (128 to 255): %s" np steps (np * steps)
      (match fits with st :: _ -> Printf.sprintf "steps %d (%d patterns)" st (np * st)
                     | [] -> "fewer distinct tile pairs (fewer kinds of tiles side by side)")
  end;
  (* the pairs at the top of the patterns (pb .. 255), the other tiles
     from 128 up below them (a hud's) *)
  let pb = 256 - np * steps in
  Array.iteri (fun i p -> pmap.(i) <- pb + p) pmap;
  let pat = Array.of_list ts.ts_pat and col = Array.of_list ts.ts_col in
  (* (the map's cells are its tiles' numbers: from the tiles' base) *)
  let tb = ts.ts_base in
  let pixel t x y =
    let t = t - tb in
    let bits = pat.(t * 8 + y) and c = col.(t * 8 + y) in
    if bits land (0x80 lsr x) <> 0 then c lsr 4 else c land 15 in
  let ft = match far with Some (t, _) -> t | None -> -1 in
  let roll t r y = let b = pat.((t - tb) * 8 + y) in ((b lsl r) lor (b lsr (8 - r))) land 0xFF in
  (* the far tile beside another: its background *)
  let pixel_in (a, b) t x y = if t = ft && a <> b then col.((t - tb) * 8 + y) land 15 else pixel t x y in
  let px = 8 / steps in
  let pats = ref [] and cols = ref [] in
  for st = 0 to steps - 1 do
    let sh = st * px in
    Array.iter (fun (a, b) ->
        if a = ft && b = ft then
          for y = 0 to 7 do pats := roll ft sh y :: !pats; cols := col.((ft - tb) * 8 + y) :: !cols done
        else
        let pixel t x y = pixel_in (a, b) t x y in
        for y = 0 to 7 do
          let pix = Array.init 8 (fun x -> if x + sh < 8 then pixel a (x + sh) y else pixel b (x + sh - 8) y) in
          let hist = Hashtbl.create 4 in
          Array.iter (fun c -> Hashtbl.replace hist c (1 + try Hashtbl.find hist c with Not_found -> 0)) pix;
          let ac = col.((a - tb) * 8 + y) in
          let abg = ac land 15 and afg = ac lsr 4 in
          let all = Hashtbl.fold (fun c n acc -> (c, n) :: acc) hist [] in
          let bg = if Hashtbl.mem hist abg then abg
            else fst (List.hd (List.sort (fun (c1, n1) (c2, n2) -> if n1 <> n2 then compare n2 n1 else compare c1 c2) all)) in
          let others = List.sort (fun (c1, n1) (c2, n2) -> if n1 <> n2 then compare n2 n1 else compare c1 c2)
              (List.filter (fun (c, _) -> c <> bg) all) in
          if List.length others > 1 && not fg_clash then
            err line "Scroller smooth: tiles %d and %d side by side need %d colours in pixel row %d at a %d-pixel shift (two a row of 8): give the pair matching row colours, or clash fg"
              (a - tb) (b - tb) (List.length all) y sh;
          let fg = match others with (c, _) :: _ -> c | [] -> if afg <> bg then afg else bg in
          let bits = Array.fold_left (fun (acc, x) c -> ((if c <> bg then acc lor (0x80 lsr x) else acc), x + 1)) (0, 0) pix |> fst in
          pats := bits :: !pats; cols := ((fg lsl 4) lor bg) :: !cols
        done) pairs
  done;
  let fl = Array.copy flags in
  Array.iteri (fun p (a, _) -> fl.(pb + p) <- flags.(a)) pairs;
  let far_info = match far with
    | None -> None
    | Some (t, k) ->
      let pf = match Hashtbl.find_opt index (t, t) with
        | Some p -> p
        | None -> err line "Scroller smooth … parallax: the far tile never beside itself in the map" in
      if not (Array.exists (fun p -> p = pb + pf) pmap) then
        err line "Scroller smooth … parallax: the far tile never beside itself in the map";
      Some (pb + pf, k, List.concat (List.init 8 (fun r -> List.init 8 (fun y -> roll t r y)))) in
  { ts with ts_pat = List.rev !pats; ts_col = List.rev !cols; ts_base = pb }, pmap, fl, w - 1, Some (steps, np), far_info

(* a stage's data (Scroller smooth … stages): its labels renamed L_sK,
   each asserted where the first stage's L is (the same layout in the
   stage's bank), its equ the first's (else an error) *)
and stage_text k first text =
  let equs t = List.filter (fun l -> let w = String.split_on_char ' ' (String.trim l) in List.length w >= 3 && List.nth w 1 = "equ")
      (String.split_on_char '\n' t) in
  if equs first <> equs text then err 0 "stage %d's scroller data differ from the first's in their constants (%s)" k
      (String.concat "; " (List.filter (fun l -> not (List.mem l (equs first))) (equs text)));
  let labels = ref [] in
  let body = List.filter_map (fun l ->
      if List.mem l (equs text) then None
      else match String.index_opt l ':' with
        | Some i when i > 0 && l.[0] <> ' ' && String.for_all (fun c -> c = '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) (String.sub l 0 i) ->
          let lb = String.sub l 0 i in
          labels := lb :: !labels;
          Some (Printf.sprintf "%s_s%d%s" lb k (String.sub l i (String.length l - i)))
        | _ -> Some l) (String.split_on_char '\n' text) in
  String.concat "\n" body ^ "\n"
  ^ String.concat "" (List.rev_map (fun lb -> Printf.sprintf "    ASSERT %s_s%d = %s, \"stage %d's %s is not where the first stage's is\"\n" lb k lb k lb) !labels)

(* a scroller's data: the flags on a page (zw_flags, as a world's), the
   tiles' patterns and colours (zw_tiles loads them), the map, the rows
   outside the view (the HUD, copied at each swap) *)
let scroller_rom (s : scroller) =
  let b = Buffer.create 8192 in
  let db l = List.iteri (fun i v -> if i mod 16 = 0 then Buffer.add_string b (if i = 0 then "    db " else "\n    db ") else Buffer.add_char b ',';
                           Buffer.add_string b (string_of_int v)) l; Buffer.add_char b '\n' in
  Buffer.add_string b "    ds (256 - ($ & 255)) & 255\nzw_flags:\n"; db (Array.to_list s.s_flags);
  if String.starts_with ~prefix:"zx" !build_target then begin
    let pats, attrs = zx_tiles s.s_tiles in
    Buffer.add_string b "zw_tile_src:\n"; db pats;
    Buffer.add_string b "zw_tile_attr:\n"; db attrs
  end else begin
    (match s.s_row with
     | Some (_, _, _, tn) ->
       (* a road: its tiles' own tables (tiles … bank N: the scroller's) *)
       Printf.bprintf b "zw_tile_pat equ t_%s_pat\nzw_tile_col equ t_%s_col\n" tn tn
     | None ->
       Buffer.add_string b "zw_tile_pat:\n"; db s.s_tiles.ts_pat;
       Buffer.add_string b "zw_tile_col:\n"; db s.s_tiles.ts_col);
    Printf.bprintf b "zw_tile_len equ %d\n" (List.length s.s_tiles.ts_pat);
    (* parallax: the far tile's 8 rolls (zsx_far) *)
    (match s.s_far with Some (_, _, l) -> Buffer.add_string b "zsx_far_t:\n"; db l | None -> ())
  end;
  (match s.s_row with
   | Some (p, a, buf, _) when s.s_hw ->
     (* a road: no map; the row proc, its argument, the buffer it fills *)
     Printf.bprintf b "zh_rowproc equ p_%s\nzh_rowarg equ %s\nzh_buf equ %s\nzs_map equ 0\n" p a buf
   | Some (p, a, buf, _) ->
     (* a road on the cells: the map is the RAM ring its rows go into *)
     Printf.bprintf b "zr_rowproc equ p_%s\nzr_rowarg equ %s\nzr_buf equ %s\nzs_map equ zs_ring\n" p a buf
   | None ->
     (* (the road's names, in the routines' branches for a road) *)
     if s.s_hw then Buffer.add_string b "zh_rowproc equ 0\nzh_rowarg equ 0\nzh_buf equ 0\n";
     Buffer.add_string b "zs_map:\n"; db (Array.to_list s.s_cells));
  if s.s_x then begin
    Buffer.add_string b "zsx_rowaddr:\n";
    List.iter (fun r -> Printf.bprintf b "    dw zs_map + %d\n" (r * s.s_w)) (List.init s.s_rows Fun.id)
  end;
  let hud = List.filter (fun r -> r < s.s_top || r >= s.s_top + s.s_rows) (List.init 24 Fun.id) in
  Buffer.add_string b "zs_hudrows:\n"; db (if hud = [] then [ 0 ] else hud);
  Buffer.contents b

let rec scroller_equates (s : scroller) =
  let hud = List.filter (fun r -> r < s.s_top || r >= s.s_top + s.s_rows) (List.init 24 Fun.id) in
  [ "ZS_ROW0", s.s_top; "ZS_ROWS", s.s_rows; "ZS_VIEW", 32 * s.s_rows; "ZS_CHUNK", s.s_chunk;
    "ZS_LAST", s.s_h - s.s_rows; "ZS_HUDN", List.length hud;
    (* a road on the cells: its rows made into a RAM ring (LIBRARY L8) *)
    "ZS_ROAD", (if s.s_row <> None && not s.s_hw then 1 else 0);
    (* the Spectrum's redraw is the world's (zw_rows, zw_tiles) *)
    "ZW_TOP8", 8 * s.s_top; "ZW_H8", 8 * s.s_rows; "ZW_SIZE", 32 * s.s_rows; "ZW_NT", List.length s.s_tiles.ts_names;
    "ZW_TBASE", s.s_tiles.ts_base;
    (* the second name table: on the MSX2 (screen 4's sprite tables at
       0x1C00) in the second pattern bank, the screen in one bank while
       the view is shown (zs_onebank, msxdsl's) *)
    "ZS_NT1", (if !build_target = "msx2" then 0x0800 else 0x1C00);
    (* the 128K's second screen: the rows drawn on the hidden screen each
       frame of a step (the frames: the MSX's chunks) *)
    "ZS2_K", (let frames = if s.s_x then (s.s_rows + s.s_rpf - 1) / s.s_rpf
                else (32 * s.s_rows + s.s_chunk - 1) / s.s_chunk in (s.s_rows + frames - 1) / frames);
    (* a row of the next view to the next one, in the map: down 32, along x a map's width *)
    "ZS2_STRIDE", (if s.s_x then s.s_w else 32) ]
  @ (if s.s_hw then hw_equates s else [])
  @ (if onebank () then [ "ZS_ONEBANK", 1 ] else [])
  @ (if s.s_x then [ "ZSX_W", s.s_w; "ZSX_SKIP", s.s_w - 32; "ZSX_LAST", s.s_w - 32; "ZSX_RPF", s.s_rpf;
                     "ZSX_ROWS", s.s_rows; "ZSX_OFS0", 32 * s.s_top; "ZSX_W1", s.s_w - 1; "ZSX_TOP8", 8 * s.s_top;
                     "ZSX_H8", 8 * s.s_rows; "ZSX_H8M1", 8 * s.s_rows - 1 ] else [])
  @ (match s.s_smooth with
      | Some (steps, p) -> [ "ZSX_SMOOTH", 1; "ZSX_P", p; "ZSX_SMAX", steps - 1; "ZSX_PX", 8 / steps ]
      | None -> [])
  @ (match s.s_far with Some (p, k, _) -> [ "ZSX_FAR", 1; "ZSX_FARP", p; "ZSX_FARK", k ] | None -> [])
  @ (if s.s_stages <> [] then [ "ZS_SBANK", s.s_bank; "ZS_STAGES", 1 + List.length s.s_stages ] else [])

(* Scroller hardware's constants (msxdsl's HWScroller.msx_consts): the
   ring at 0x5800 (VRAM page 1), the split lines, the padding before the
   writes (T-states measured by msxdsl on five machines: 105 top, 102
   bottom), as a djnz loop, nops and `or 0`s *)
and hw_equates (s : scroller) =
  let ring = 0x5800 and early = 5 in
  let top = s.s_top and bottom = 24 - s.s_top - s.s_rows in
  let p = top * 8 and q = (top + s.s_rows) * 8 in
  let xt = p - 2 and xb = q - 2 in
  let et = if top > 0 then max (xt - early) 0 else 0 and eb = xb - early in
  let pad n =
    let best = ref None in
    (try
       for b = 1 to 39 do
         let r = n - 14 * b - 3 in
         if r < 0 then raise Exit;
         for k8 = 0 to 4 do
           if r - 8 * k8 >= 0 && (r - 8 * k8) mod 5 = 0 then begin
             best := Some (b, (r - 8 * k8) / 5, k8);
             if (r - 8 * k8) / 5 <= 2 then raise Exit
           end
         done
       done
     with Exit -> ());
    match !best with Some x -> x | None -> failwith "split padding" in
  let tb, t5, t8 = pad 105 and bb, b5, b8 = pad 102 in
  [ "ZH_ROW0", top; "ZH_ROWS", s.s_rows; "ZH_HEIGHT", s.s_h; "ZH_LASTPX", (s.s_h - s.s_rows) * 8;
    "ZH_PX0", top * 8; "ZH_RPAGE", ring lsr 14; "ZH_RINGOFS", ring land 0x3FFF; "ZH_R2", (ring lsr 10) land 0x7F;
    "ZH_H8", s.s_rows * 8; "ZH_XT", xt land 0xFF; "ZH_ET", et; "ZH_TOPHUD", (if top > 0 then 1 else 0);
    "ZH_BOTHUD", (if bottom > 0 then 1 else 0); "ZH_XB", xb; "ZH_EB", eb;
    "ZH_R19T", (if bottom > 0 then eb else et); "ZH_NEXT", (if bottom > 0 then 1 else 2); "ZH_NPOLL", 4;
    "ZH_DTB", tb; "ZH_DT5", t5; "ZH_DT8", t8; "ZH_DBB", bb; "ZH_DB5", b5; "ZH_DB8", b8;
    "ZH_ROAD", (if s.s_row <> None then 1 else 0) ]

(* the line of Scroller hardware's line interrupt (msxdsl's SPLIT): the
   first split's interrupt + 2; None without HUD rows *)
let hw_split (s : scroller) =
  let top = s.s_top and bottom = 24 - s.s_top - s.s_rows in
  let xt = top * 8 - 2 and xb = (top + s.s_rows) * 8 - 2 in
  if top > 0 then Some (max (xt - 5) 0 + 2) else if bottom > 0 then Some (xb - 5 + 2) else None

(* the 128K's bank 0 (the home's second half, a program under 0xC000):
   its code's bank in here 8 (0 is the home), 0 for the machine (paging,
   the snapshot) *)
let zx_bank0 = 8
let phys_bank b = if b = zx_bank0 then 0 else b    (* (the 128K's only: an MSX MegaROM has a bank 8) *)
let bank_in line b = if b = 0 && !build_target = "zx128" then (ignore line; zx_bank0) else b
(* a procedure's, an actor's or a scene's bank: 0, the 128K's code bank of
   the home's second half, on the MSX with the cells (a game for the
   Spectrum first: Knossos's, its home too small for it, mynos-4zav.77) a
   MegaROM's last bank; a table's bank 0 the home there (bank_in), read
   from every bank *)
let bank_code line b =
  if b = 0 && !msx_cells && !megarom > 0 then msx_bank0 () else bank_in line b

(* bank N on a proc, an actor or a scene: a bank of the machine built *)
let check_bank line what b =
  if b >= auto_base && b < !auto_top then ()          (* bank auto's measuring build *)
  else if !build_target = "zx128" then begin
    (* the 128K: banks 1, 3, 4, 6 and 7 at 0xC000 (5 and 2 are fixed); 0,
       the home's second half, when the program ends under 0xC000 (a game
       with large sprites or an isometric world's pictures in banks: gen
       checks it) *)
    if not (List.mem b [ 0; 1; 3; 4; 6; 7; zx_bank0 ]) then err line "%s bank %d: the 128K's banks 0, 1, 3, 4, 6, 7" what b
  end
  else if String.starts_with ~prefix:"zx" !build_target then err line "%s bank %d: the 48K has no banks" what b
  else if b = 0 then ()                               (* the home, as on the 128K *)
  else if !megarom = 0 then err line "%s bank %d: a MegaROM's (game … megarom N)" what b
  else if b >= auto_base && b < !auto_top then ()          (* bank auto's measuring build *)
  else if b < 2 || b >= !megarom / 16 then err line "%s bank %d: banks 2 to %d" what b (!megarom / 16 - 1)

let new_proc name label decl line =
  { pname = name; plabel = label; params = []; ret = Void; locals = []; body = []; inline = false;
    budget = None; decl; pline = line; calls = []; pbank = 0 }

(* the world's procedures (LIBRARY §L1, §L17), in IR: show a room (its
   cells, the pools emptied, the spawns of the map), start (forget, the
   hero's room), take a cell (empty, remembered), clear a column of a
   flag (doors), animate the tiles, and the step of a frame: the hero
   across an edge to the next room, the action of the tile under its
   centre (pickup, key, exit), a door it bumps, a hazard *)
let world_bodies (w : world_info) =
  let pr m = Hashtbl.find world_procs (w.w_name ^ "." ^ m) in
  let show = pr "show" and start = pr "start" and start_at = pr "start_at" and step = pr "step" and take = pr "take"
  and wedges = pr "edges" and late = pr "late"
  and clear_col = pr "clear_column" and animate = pr "animate" in
  let v s = mk (V s) s.sty and k n t = mk (K n) t in
  let call p args = SExpr (mk (Callp (p, args)) p.ret) in
  let rt name args = SExpr (mk (Rt (name, args)) Void) in
  let calls (p : proc) l = List.iter (fun (q : proc) -> if not (List.mem q.pname p.calls) then p.calls <- q.pname :: p.calls) l in
  let hero = Option.bind w.w_hero actor_named in
  (* the library's hud (Lib): reset at the start, a step each frame *)
  let gproc n = match Hashtbl.find_opt globals n with Some (GProc p, _) -> Some p | _ -> None in
  let hud_reset = gproc "__hud_reset" and hud_step = gproc "__hud" in
  let entry = match hero with
    | Some h ->
      let s0 = k 0 U8 in
      let px f = let s = List.assoc f h.afields in let e = mk (Ix (s, s0)) (elem_ty s) in
        if is_fix e.t || wide e.t then mk (Cast e) U8 else e in
      [ SSet (w.w_ex, px "x"); SSet (w.w_ey, px "y") ]
    | None -> [] in
  (* take: the cell (row * 32 + column) empty, and remembered *)
  let cell = List.hd take.params in
  (* the tile it becomes: the empty one, or w_after's (blocks, switches) *)
  let after_sym = { sname = "zw_after"; label = "zw_after"; sty = Rom (U8, 256); owner = ""; init = None; rom = [] } in
  let flags_sym = { sname = "zw_flags"; label = "zw_flags"; sty = Rom (U8, 256); owner = ""; init = None; rom = [] } in
  (* each room's first byte in zw_taken (a table: no multiplication) *)
  let rbase = { sname = "__zw_room_taken"; label = "t___zw_room_taken"; sty = Rom (U16, w.w_cols * w.w_rows); owner = ""; init = None;
                rom = List.init (w.w_cols * w.w_rows) (fun r -> VInt (r * 4 * w.w_h)) } in
  Hashtbl.replace globals rbase.sname (GRom rbase, 0);
  let tat = fresh_sym take.pname "at" U16 in
  take.locals <- take.locals @ [ tat ];
  let take_cell c =
    let becomes = if world_after w then mk (Ix (after_sym, mk (Ix (w.w_room, c)) U8)) U8 else k w.w_empty U8 in
    [ SExpr (mk (Rt ("zw_set_cell", [ "hl", c; "a", becomes ])) Void);
      SSet (tat, mk (B ("+", mk (Ix (rbase, v w.w_cur)) U16, mk (B (">>", c, k 3 U8)) U16)) U16);
      (let bit = mk (B ("<<", k 1 U8, mk (Cast (mk (B ("&", c, k 7 U16)) U16)) U8)) U8 in
       SSetIx (w.w_taken, v tat, mk (B ("|", mk (Ix (w.w_taken, v tat)) U8, bit)) U8)) ] in
  (* in a world of blocks the cell's block: its four cells *)
  take.body <- (if w.w_block = 1 then take_cell (v cell)
                else begin
                  (* the block's cells: b0, b0 + 1, b0 + 32, b0 + 33 (a loop:
                     the four unrolled cost 0.4 KB) *)
                  let b0 = fresh_sym take.pname "b0" U16 and q = fresh_sym take.pname "q" U8 in
                  take.locals <- take.locals @ [ b0; q ];
                  [ SSet (b0, mk (B ("&", v cell, k 0xFFDE U16)) U16);
                    SFor (q, k 0 U8, k 4 U8, 1, false,
                          take_cell (v b0)
                          @ [ SSet (b0, mk (B ("+", v b0, k 1 U16)) U16);
                              SIf (mk (Cmp ("==", v q, k 1 U8)) Bool, [ SSet (b0, mk (B ("+", v b0, k 30 U16)) U16) ], []) ]) ]
                end);
  (* open(cell): the door whose cell that is in this room, whole (its
     cells in the other rooms remembered taken, this room's drawn): the
     doors' cells in ROM by door, the room, the cell, the door, each
     door's first entry *)
  let opn = pr "open" in
  (if w.w_doors <> [] then begin
     let ents = List.concat (List.mapi (fun g cs -> List.map (fun (r, c) -> r, c, g) cs) w.w_doors) in
     let rom n t l =
       let s = { sname = n; label = "t_" ^ n; sty = Rom (t, List.length l); owner = ""; init = None; rom = List.map (fun x -> VInt x) l } in
       Hashtbl.replace globals n (GRom s, 0); s in
     let dr = rom "__zw_door_room" U8 (List.map (fun (r, _, _) -> r) ents)
     and dc = rom "__zw_door_cell" U16 (List.map (fun (_, c, _) -> c) ents)
     and dg = rom "__zw_door_of" U8 (List.map (fun (_, _, g) -> g) ents)
     and df = rom "__zw_door_first" U8 (List.rev (List.fold_left (fun acc cs -> (List.hd acc + List.length cs) :: acc) [ 0 ] w.w_doors)) in
     let cell = List.hd opn.params in
     let i = fresh_sym opn.pname "i" U8 and g = fresh_sym opn.pname "g" U8 and r = fresh_sym opn.pname "r" U8
     and c = fresh_sym opn.pname "c" U16 and at = fresh_sym opn.pname "at" U16 in
     opn.locals <- [ i; g; r; c; at ];
     let n = List.length ents in
     opn.body <- [
       SSet (g, k 255 U8);
       SFor (i, k 0 U8, k n (if n > 255 then U16 else U8), 1, false,
             [ SIf (mk (Log ("and", mk (Cmp ("==", mk (Ix (dr, v i)) U8, v w.w_cur)) Bool,
                             mk (Cmp ("==", mk (Ix (dc, v i)) U16, v cell)) Bool)) Bool,
                    [ SSet (g, mk (Ix (dg, v i)) U8); SBreak ], []) ]);
       SIf (mk (Cmp ("==", v g, k 255 U8)) Bool, [ SReturn None ], []);
       SFor (i, mk (Ix (df, v g)) U8, mk (Ix (df, mk (B ("+", v g, k 1 U8)) U8)) U8, 1, false,
             [ SSet (r, mk (Ix (dr, v i)) U8); SSet (c, mk (Ix (dc, v i)) U16);
               (* its room's first byte from the table (no multiplication) *)
               SSet (at, mk (B ("+", mk (Ix (rbase, v r)) U16, mk (B (">>", v c, k 3 U8)) U16)) U16);
               (let bit = mk (B ("<<", k 1 U8, mk (Cast (mk (B ("&", v c, k 7 U16)) U16)) U8)) U8 in
                SSetIx (w.w_taken, v at, mk (B ("|", mk (Ix (w.w_taken, v at)) U8, bit)) U8));
               SIf (mk (Cmp ("==", v r, v w.w_cur)) Bool,
                    [ SExpr (mk (Rt ("zw_set_cell", [ "hl", v c; "a",
                                                      (if world_after w then mk (Ix (after_sym, mk (Ix (w.w_room, v c)) U8)) U8
                                                       else k w.w_empty U8) ])) Void) ], []) ]) ]
   end);
  (* clear_column(px, flag): every cell of the column with the flag taken *)
  let cpx = List.nth clear_col.params 0 and cflag = List.nth clear_col.params 1 in
  let row = fresh_sym clear_col.pname "row" U8 in
  clear_col.locals <- [ row ];
  calls clear_col [ take ];
  clear_col.body <- [
    SFor (row, k 0 U8, k w.w_h U8, 1, false,
          [ SIf (mk (Cmp ("!=", mk (B ("&", mk (Rt ("zw_flags_at", [ "a", v cpx; "l", mk (B ("+", mk (B ("*", v row, k 8 U8)) U8, k (w.w_top * 8) U8)) U8 ])) U8,
                                         v cflag)) U8, k 0 U8)) Bool,
                 [ call take [ mk (B ("+", mk (B ("*", mk (Cast (v row)) U16, k 32 U16)) U16,
                                      mk (Cast (mk (B (">>", v cpx, k 3 U8)) U8)) U16)) U16 ] ], []) ]) ];
  (* animate: each animated tile's next frame, every N frames *)
  let anim_syms = List.mapi (fun i (t, fr, every) ->
      let at = { sname = Printf.sprintf "zw_at%d" i; label = Printf.sprintf "zw_at%d" i; sty = U8; owner = ""; init = None; rom = [] }
      and ai = { sname = Printf.sprintf "zw_ai%d" i; label = Printf.sprintf "zw_ai%d" i; sty = U8; owner = ""; init = None; rom = [] }
      and tbl = { sname = Printf.sprintf "__zw_anim%d" i; label = Printf.sprintf "t___zw_anim%d" i; sty = Rom (U8, List.length fr);
                  owner = ""; init = None; rom = List.map (fun f -> VInt (f - tile_base)) fr } in
      Hashtbl.replace globals tbl.sname (GRom tbl, 0);
      (t, fr, every, at, ai, tbl)) w.w_anims in
  animate.body <- if anim_syms = [] then [] else [ SIf (mk (Cmp ("!=", mk (Rt ("zw_busy", [])) U8, k 0 U8)) Bool, [ SReturn None ], []) ] @ List.map (fun (t, fr, every, at, ai, tbl) ->
      (* a frame each `every` calls (msxdsl's anim_t -= 1, at 0 the next) *)
      SIf (k 1 Bool, [ SSet (at, mk (B ("-", v at, k 1 U8)) U8);
      SIf (mk (Cmp ("==", v at, k 0 U8)) Bool,
           [ SSet (at, k every U8);
             SSet (ai, mk (B ("+", v ai, k 1 U8)) U8);
             SIf (mk (Cmp (">=", v ai, k (List.length fr) U8)) Bool, [ SSet (ai, k 0 U8) ], []);
             SExpr (mk (Rt ("zw_anim", [ "a", mk (Ix (tbl, v ai)) U8; "hl", k (t * 8) U16 ])) Void) ], []) ], [])) anim_syms;
  (* show *)
  let sc = { proc = show; vars = List.map (fun s -> s.sname, s) show.params; loop_depth = 0; actor = None; cenv = [] } in
  let idx = mk (B ("+", mk (B ("*", v w.w_ry, k w.w_cols U8)) U8, v w.w_rx)) U8 in
  let clears = List.filter_map (fun (_, a) ->
      if Some a.an = w.w_hero then None
      else begin
        let i = fresh_sym show.pname ("clr_" ^ a.an) U8 in
        show.locals <- show.locals @ [ i ];
        Some (SFor (i, k 0 U8, k a.amax (if a.amax > 255 then U16 else U8), 1, false,
                    [ SSetIx (a.alive, mk (V i) U8, k 0 U8) ]))
      end) !actors in
  let cur = fresh_sym show.pname "room" U8 in
  show.locals <- show.locals @ [ cur ];
  let pop = List.filter_map (fun (r, sp) ->
      if sp = [] then None
      else
        let spawns = List.map (fun (a, x, y, ps) ->
            let ai = Option.get (actor_named a) in
            let num n = { Syntax.e = Int n; at = 0 } in
            List.iter (fun (f, _) -> if not (List.mem_assoc f ai.afields) then
                          err 0 "%s: the map gives it %s, a field it does not have" a f) ps;
            (* home_x, home_y: where it was born, as msxdsl's spawn_from_room *)
            let home = List.filter_map (fun (f, n) -> if List.mem_assoc f ai.afields && not (List.mem_assoc f ps) then Some (Named (f, num n)) else None)
                [ "home_x", x; "home_y", y ] in
            let e = spawn_call sc 0 ai (Named ("x", num x) :: Named ("y", num y) :: home @ List.map (fun (f, n) -> Named (f, num n)) ps) in
            (* once: not if its bit is set (a slot born there was killed) *)
            let st = match List.assoc_opt "__once" ps with
              | Some id ->
                let at = k (4 * w.w_h * w.w_cols * w.w_rows + id / 8) U16 in
                SIf (mk (Cmp ("==", mk (B ("&", mk (Ix (w.w_taken, at)) U8, k (1 lsl (id land 7)) U8)) U8, k 0 U8)) Bool, [ SExpr e ], [])
              | None -> SExpr e in
            if Some a = w.w_hero then SIf (mk (Cmp ("!=", v (List.hd show.params), k 0 U8)) Bool, [ st ], []) else st) sp in
        Some (SIf (mk (Cmp ("==", v cur, k r U8)) Bool, spawns, []))) w.w_spawns in
  let onroom = match w.w_onroom with
    | Some (toks, l) -> stmts sc (Syntax.simple_stmt { Syntax.toks; no = l } !Syntax.src_ref 0)
    | None -> [] in
  (* the display off first (msxdsl's go_edge: no line of this frame shows
     the old room under the new actors), then the room decoded *)
  show.body <- [ SSet (cur, idx); rt "zw_show" []; rt "zw_load" [ "a", v cur ] ] @ clears @ pop @ onroom;
  (* start: forget, the hero's room; the tiles, the room, the rest *)
  let start_rest = (if !world_tiles_by_game then [] else [ rt "zw_tiles" [] ]) @ [ call show [ k 1 U8 ] ]
                   @ (if !scenes = [] then [ rt "zw_present" [] ] else []) @ entry
                   @ (if !scenes <> [] then [ SSet (w.w_scene, v zt_scene) ] else [])
                   @ (match hud_reset with Some p -> [ call p [] ] | None -> []) in
  let hr = match List.find_opt (fun (_, sp) -> List.exists (fun (a, _, _, _) -> Some a = w.w_hero) sp) w.w_spawns with
    | Some (r, _) -> r | None -> 0 in
  (* (a game that loads the tiles itself, w.load_tiles as msxdsl's
     world.load_tiles, has them: start does not upload them again) *)
  start.body <- [ rt "zw_forget" []; SSet (w.w_rx, k (hr mod w.w_cols) U8); SSet (w.w_ry, k (hr / w.w_cols) U8) ] @ start_rest;
  start.calls <- show.pname :: (match hud_reset with Some p -> [ p.pname ] | None -> []);
  (* start_at(rx, ry): the same, from that room *)
  (match start_at.params with
   | [ prx; pry ] -> start_at.body <- [ rt "zw_forget" []; SSet (w.w_rx, v prx); SSet (w.w_ry, v pry) ] @ start_rest
   | _ -> ());
  start_at.calls <- start.calls;
  (* step *)
  calls wedges [ show ];
  wedges.body <- (match hero with
      | None -> []
      | Some h ->
        let s0 = k 0 U8 in
        let field f = List.assoc_opt f h.afields in
        let get f = match field f with Some s -> mk (Ix (s, s0)) (elem_ty s) | None -> k 0 U8 in
        let px f = let e = get f in if is_fix e.t || wide e.t then mk (Cast e) U8 else e in
        let set f e = match field f with Some s -> SSetIx (s, s0, convert 0 (elem_ty s) e) | None -> SIf (k 0 Bool, [], []) in
        let bx, _, bw, bh = h.hitbox in
        let x = fresh_sym wedges.pname "x" U8 and c = fresh_sym wedges.pname "c" U8 and t = fresh_sym wedges.pname "t" U8 in
        wedges.locals <- [ x; c; t ];
        let pix e t = if is_fix t then mk (K (e * 256)) t else mk (K e) t in
        let xt = match field "x" with Some s -> elem_ty s | None -> U8 in
        let yt = match field "y" with Some s -> elem_ty s | None -> U8 in
        (* the next room across an edge; beyond the grid the edge is a
           wall (D9): the hero kept inside, its speed that way 0 *)
        let room dx dy place =
          let inside = match dx, dy with
            | 1, _ -> mk (Cmp ("<", mk (B ("+", v w.w_rx, k 1 U8)) U8, k w.w_cols U8)) Bool
            | 255, _ -> mk (Cmp (">", v w.w_rx, k 0 U8)) Bool
            | _, 1 -> mk (Cmp ("<", mk (B ("+", v w.w_ry, k 1 U8)) U8, k w.w_rows U8)) Bool
            | _ -> mk (Cmp (">", v w.w_ry, k 0 U8)) Bool in
          let wall = match dx, dy with
            | 1, _ -> [ set "x" (pix (255 - bw) xt); set "vx" (k 0 U8) ]
            | 255, _ -> [ set "x" (pix 0 xt); set "vx" (k 0 U8) ]
            | _, 1 -> [ set "y" (pix (191 - bh) yt); set "vy" (k 0 U8) ]
            | _ -> [ set "y" (pix (w.w_top * 8 + 2 - bh / 2) yt); set "vy" (k 0 U8) ] in
          [ SIf (inside,
                 [ SSet (w.w_rx, mk (B ("+", v w.w_rx, k dx U8)) U8); SSet (w.w_ry, mk (B ("+", v w.w_ry, k dy U8)) U8);
                   call show [ k 0 U8 ]; place ]
                 @ (if !scenes = [] then [ SExpr (mk (Rt ("zw_present", [])) Void) ] else [])
                 @ entry @ [ SReturn None ],
                 wall) ] in
        (* the topdown (§L13): its move stops it at x 0..240, y ..176
           (msxdsl's max_x, max_y): it leaves within the exit margin (2,
           msxdsl's adventure kit's edge()), going that way, and enters 2
           pixels inside the next room's margin *)
        let td = field "blocked" <> None && field "facing" <> None in
        let m = 2 in
        let edges_td () =
          let vx = get "vx" and vy = get "vy" in
          [ SSet (x, px "x"); SSet (c, px "y");
            SIf (mk (Log ("and", mk (Cmp ("<", vx, k 0 vx.t)) Bool, mk (Cmp ("<", v x, k m U8)) Bool)) Bool,
                 room 255 0 (set "x" (pix (240 - m - 2) xt)), []);
            SIf (mk (Log ("and", mk (Cmp (">", vx, k 0 vx.t)) Bool, mk (Cmp (">", v x, k (240 - m) U8)) Bool)) Bool,
                 room 1 0 (set "x" (pix (m + 2) xt)), []);
            SIf (mk (Log ("and", mk (Cmp ("<", vy, k 0 vy.t)) Bool, mk (Cmp ("<", v c, k (w.w_top * 8 + m) U8)) Bool)) Bool,
                 room 0 255 (set "y" (pix (176 - m - 4) yt)), []);
            SIf (mk (Log ("and", mk (Cmp (">", vy, k 0 vy.t)) Bool, mk (Cmp (">", v c, k (176 - m) U8)) Bool)) Bool,
                 room 0 1 (set "y" (pix (w.w_top * 8 + m + 2) yt)), []) ] in
        (* a hit never changes room (Ixtal's lesson, §L13): not while knocked *)
        let unknocked l = match field "knock_t" with
          | Some kt when l <> [] -> [ SIf (mk (Cmp ("==", mk (Ix (kt, s0)) U8, k 0 U8)) Bool, l, []) ]
          | _ -> l in
        let edges = if td then unknocked (edges_td ()) else
          (match field "vx" with
           | Some vxs ->
             let vx = mk (Ix (vxs, s0)) (elem_ty vxs) in
             [ SSet (x, px "x");
               SIf (mk (Cmp (">", vx, k 0 vx.t)) Bool,
                    [ SIf (mk (Cmp (">=", v x, k (256 - bw) U8)) Bool, room 1 0 (set "x" (pix 1 xt)), []) ],
                    [ SIf (mk (Cmp ("<", vx, k 0 vx.t)) Bool,
                           [ SIf (mk (Cmp (">=", v x, k 248 U8)) Bool, room 255 0 (set "x" (pix (255 - bw) xt)), []) ], []) ]) ]
           | None -> [])
          @ [ SSet (c, mk (B ("+", px "y", k (bh / 2) U8)) U8);
              SIf (mk (Log ("or", mk (Cmp ("<", v c, k (w.w_top * 8 + 2) U8)) Bool, mk (Cmp (">=", v c, k 224 U8)) Bool)) Bool,
                   room 0 255 (set "y" (pix (w.w_top * 8 + w.w_h * 8 - 1 - bh) yt)),
                   [ SIf (mk (Cmp (">=", v c, k 192 U8)) Bool, room 0 1 (set "y" (pix (w.w_top * 8) yt)), []) ]) ] in
        (* the tile under the centre *)
        let cx = mk (B ("+", px "x", k (bx + bw / 2) U8)) U8 and cy = mk (B ("+", px "y", k (bh / 2) U8)) U8 in
        let sc = { proc = step; vars = []; loop_depth = 0; actor = None; cenv = [] } in
        let cellv = mk (B ("+", mk (B ("*", mk (Cast (mk (B (">>", mk (B ("-", cy, k (w.w_top * 8) U8)) U8, k 3 U8)) U8)) U16, k 32 U16)) U16,
                           mk (Cast (mk (B (">>", cx, k 3 U8)) U8)) U16)) U16 in
        let effects l fx =
          (* score N, COUNTER + N, sound S [priority p], or a statement *)
          let rec split acc cur = function
            | [] -> List.rev (if cur = [] then acc else List.rev cur :: acc)
            | Syntax.TOp "," :: r -> split (List.rev cur :: acc) [] r
            | t :: r -> split acc (t :: cur) r in
          List.concat_map (fun toks ->
              let st = { Syntax.toks; no = l } in
              match toks with
              | [] -> []
              | Syntax.TName "sound" :: Syntax.TName s :: rest ->
                let st = { Syntax.toks = rest; no = l } in
                let opts = ref [] in
                while not (Syntax.at_end st) do
                  let w = Syntax.name st in let e = Syntax.expr st in opts := (w, Some e) :: !opts done;
                stmt sc { Syntax.s = Cmd ("sound", [ { Syntax.e = Name s; at = l } ], List.rev !opts); line = l }
              | Syntax.TName "score" :: _ ->
                Syntax.advance st; let e = Syntax.expr st in
                stmt sc { Syntax.s = Aug ("+", { Syntax.e = Name "score"; at = l }, e); line = l }
              | Syntax.TName n :: Syntax.TOp ("+" | "-" as o) :: _ ->
                Syntax.advance st; Syntax.advance st; let e = Syntax.expr st in
                stmt sc { Syntax.s = Aug (o, { Syntax.e = Name n; at = l }, e); line = l }
              | _ -> stmts sc (Syntax.simple_stmt st !Syntax.src_ref 0)) (split [] [] fx) in
        let counter l c = { Syntax.e = Name c; at = l } in
        calls wedges [ take; clear_col ];
        let bq = w.w_block * w.w_block in
        (* the tile, or a block's four: t - tile < 4 *)
        let is_tile e tile = if bq = 1 then mk (Cmp ("==", e, k tile U8)) Bool
          else mk (Cmp ("<", mk (B ("-", e, k tile U8)) U8, k bq U8)) Bool in
        let touch = List.filter_map (fun (tile, a, l) ->
            let here b = Some (SIf (is_tile (v t) tile, b, [])) in
            match a with
            | APickup fx -> here (call take [ cellv ] :: effects l fx)
            | AKey (cn, fx) ->
              here (call take [ cellv ] :: stmt sc { Syntax.s = Aug ("+", counter l cn, { Syntax.e = Int 1; at = l }); line = l } @ effects l fx)
            | AExit (cnd, st) ->
              let body = effects l st in
              here (if cnd = [] then body
                    else let c = Syntax.expr { Syntax.toks = cnd; no = l } in [ SIf (cond sc c, body, []) ])
            | ASwitch (_, fx) when w.w_flags.(tile) land 1 = 0 -> here (call take [ cellv ] :: effects l fx)
            | ADoor _ | ASwitch _ -> None) w.w_actions in
        (* a door bumped (§L17): the column of door tiles beyond the blocked side *)
        (* the cell of a pixel (pxe, pye): row * 32 + column *)
        let cell_of pxe pye = mk (B ("+", mk (B ("*", mk (Cast (mk (B (">>", mk (B ("-", pye, k (w.w_top * 8) U8)) U8, k 3 U8)) U8)) U16, k 32 U16)) U16,
                                     mk (Cast (mk (B (">>", pxe, k 3 U8)) U8)) U16)) U16 in
        calls wedges [ opn ];
        (* the action on a bumped tile bt at (bxv, cy'): a door opens whole
           with its counter, a switch becomes its tile *)
        let ndoors = List.length (List.filter (fun (_, a, _) -> match a with ADoor _ -> true | _ -> false) w.w_actions) in
        let dbit = match List.assoc_opt "door" w.w_gflags with Some b -> b | None -> 0 in
        let bump_on bt pxe pye =
          List.filter_map (fun (tile, a, l) ->
              match a with
              | ADoor (Some cn, fx) ->
                (* one kind of door: any tile with the door flag (a door of
                   two tiles, the action on one); else the action's tile *)
                let this = if ndoors = 1 then mk (Cmp ("!=", mk (B ("&", mk (Ix (flags_sym, bt)) U8, k dbit U8)) U8, k 0 U8)) Bool
                  else is_tile bt tile in
                Some (SIf (mk (Log ("and", this,
                                    cond sc { Syntax.e = Compare (counter l cn, [ ">", { Syntax.e = Int 0; at = l } ]); at = l })) Bool,
                           [ call opn [ cell_of pxe pye ] ]
                           @ stmt sc { Syntax.s = Aug ("-", counter l cn, { Syntax.e = Int 1; at = l }); line = l }
                           @ effects l fx, []))
              | ASwitch (_, fx) when w.w_flags.(tile) land 1 <> 0 ->
                Some (SIf (is_tile bt tile, call take [ cell_of pxe pye ] :: effects l fx, []))
              | _ -> None) w.w_actions in
        let has_bumps = List.exists (fun (tile, a, _) -> match a with
            | ADoor (Some _, _) -> true | ASwitch _ -> w.w_flags.(tile) land 1 <> 0 | _ -> false) w.w_actions in
        let bumps =
          if not has_bumps then []
          else match field "blocked_left", field "blocked_right", field "blocked" with
            | Some bl, Some br, _ when not td ->
              (* the platformer: the cell beyond the blocked side, at the centre's height *)
              let side b dx = SIf (mk (Cmp ("!=", mk (Ix (b, s0)) U8, k 0 U8)) Bool,
                                   SSet (x, mk (B ("+", px "x", k dx U8)) U8)
                                   :: bump_on (mk (Rt ("zw_tile_at", [ "a", v x; "l", cy ])) U8) (v x) cy, []) in
              [ side br (bx + bw); side bl ((bx - 1) land 255) ]
            | _, _, Some bk when td ->
              (* the topdown (§L13 step 3): the cell beyond the feet box's
                 side that refused the step (x first), at its middle *)
              let cst n = match List.assoc_opt n h.acenv with Some { contents = VInt i } -> i | _ -> err 0 "%s: no %s" h.an n in
              let fx = cst "P_FX" and fy = cst "P_FY" and fw = cst "P_FW" and fh = cst "P_FH" in
              let vx = get "vx" and vy = get "vy" and blk = mk (Ix (bk, s0)) U8 in
              let pyv = fresh_sym wedges.pname "py" U8 in
              wedges.locals <- wedges.locals @ [ pyv ];
              let probe = mk (Rt ("zw_tile_at", [ "a", v x; "l", v pyv ])) U8 in
              [ SIf (mk (Cmp ("!=", mk (B ("&", blk, k 1 U8)) U8, k 0 U8)) Bool,
                     [ SSet (x, mk (B ("+", px "x", k (fx - 1) U8)) U8);
                       SIf (mk (Cmp (">", vx, k 0 vx.t)) Bool, [ SSet (x, mk (B ("+", px "x", k (fx + fw) U8)) U8) ], []);
                       SSet (pyv, mk (B ("+", px "y", k (fy + fh / 2) U8)) U8) ],
                     [ SIf (mk (Cmp ("!=", mk (B ("&", blk, k 2 U8)) U8, k 0 U8)) Bool,
                            [ SSet (x, mk (B ("+", px "x", k (fx + fw / 2) U8)) U8);
                              SSet (pyv, mk (B ("+", px "y", k (fy - 1) U8)) U8);
                              SIf (mk (Cmp (">", vy, k 0 vy.t)) Bool, [ SSet (pyv, mk (B ("+", px "y", k (fy + fh) U8)) U8) ], []) ],
                            [ SSet (pyv, k 0 U8) ]) ]);
                SIf (mk (Cmp ("!=", v pyv, k 0 U8)) Bool,
                     SSet (t, probe) :: bump_on (v t) (v x) (v pyv), []) ] |> unknocked
            | _ -> List.iter (fun (_, a, l) -> match a with
                | ADoor (Some _, _) | ASwitch _ -> err l "a door or a switch bumped: the hero (%s) is a platformer or a topdown" h.an
                | _ -> ()) w.w_actions; [] in
        let hazard =
          (* the hero's hazard: if it has one, else its hurt (given the
             tile's x, the origin of the hit, when it takes one), else kill *)
          let hurt = match List.assoc_opt "hazard" h.amethods, List.assoc_opt "hurt" h.amethods with
            | Some p, _ -> wedges.calls <- p.pname :: wedges.calls; [ SExpr (mk (Callp (p, [ s0 ])) Void) ]
            | None, Some p ->
              wedges.calls <- p.pname :: wedges.calls;
              let args = match p.params with [ _ ] -> [ s0 ] | [ _; a ] -> [ s0; convert 0 a.sty cx ] | _ -> err 0 "%s's hurt takes one argument at most (where from)" h.an in
              [ SExpr (mk (Callp (p, args)) Void) ]
            | None, None -> [ SSetIx (h.alive, s0, k 0 U8) ] in
          (* at the centre and at the feet *)
          let feet = mk (B ("+", px "y", k (bh - 1) U8)) U8 in
          let at y = mk (Rt ("zw_flags_at", [ "a", cx; "l", y ])) U8 in
          [ SIf (mk (Cmp ("!=", mk (B ("&", mk (B ("|", at cy, at feet)) U8, k 4 U8)) U8, k 0 U8)) Bool, hurt, []) ] in
        [ SIf (mk (Cmp ("!=", mk (Ix (h.alive, s0)) U8, k 0 U8)) Bool,
               edges @ [ SSet (t, mk (Rt ("zw_tile_at", [ "a", cx; "l", cy ])) U8) ] @ touch @ bumps @ hazard, []) ])
;
  (* after the actors (msxdsl's Play.update: world.animate, then hud()) *)
  late.body <- (if anim_syms <> [] then [ call animate [] ] else [])
               @ (match hud_step with Some p -> late.calls <- p.pname :: late.calls; [ call p [] ] | None -> []);
  calls late [ animate ];
  (* step: both, for a scene that steps the world itself *)
  calls step [ wedges; late ];
  step.body <- [ call wedges []; call late [] ]

(* ---------------------------------------------------------------- bank auto (SPEC B9) *)
(* `bank auto` on a proc, an actor, a scene or a const table: the compiler
   picks the bank. A first build puts each in a bank of its own past the
   MegaROM (from auto_base) and Gen records what its code names (the
   tables, the procs it calls, the interrupt's); auto_pack then makes the
   groups that must share a bank (a table and its readers), pins those
   with a fixed reason (a table read by code of bank N or of the home,
   code the interrupt calls: the home) and packs the others, largest
   first, in the room left in banks 2.., where their callers are. *)
let auto_place (decls : Syntax.decl list) : Syntax.decl list =
  auto_groups := []; auto_top := 0; auto_refs := []; auto_aligned := [];
  let is_auto (e : Syntax.expr option) = match e with Some { e = Name "auto"; _ } -> true | _ -> false in
  let scroller cls = String.starts_with ~prefix:"Scroller" cls in
  (* a scroller's bank is the MSX's MegaROM's: on the Spectrum, auto as N,
     the map stays in the program *)
  let decls = if not (String.starts_with ~prefix:"zx" !build_target) then decls
    else List.map (fun (d : Syntax.decl) -> match d.d with
        | Object (n, cls, m, opts) when scroller cls && is_auto (Option.join (List.assoc_opt "bank" opts)) ->
          { d with d = Object (n, cls, m, List.remove_assoc "bank" opts) }
        | _ -> d) decls in
  let nodes = List.concat_map (fun (d : Syntax.decl) -> match d.d with
      | Object (n, cls, _, opts) when scroller cls && is_auto (Option.join (List.assoc_opt "bank" opts)) -> [ "o:" ^ n ]
      | Tiles (n, _, _, opts) when is_auto (Option.join (List.assoc_opt "bank" opts)) -> [ "x:" ^ n ]
      | Proc p when p.bank = Some (-1) -> [ "p:" ^ p.name ]
      | Actor a when is_auto (Option.join (List.assoc_opt "bank" a.aopts)) -> [ "a:" ^ a.aname ]
      | Scene sd when is_auto (Option.join (List.assoc_opt "bank" sd.sopts)) -> [ "s:" ^ sd.scname ]
      | _ -> []) decls
              @ Hashtbl.fold (fun n (b, _) acc -> if b < 0 then ("t:" ^ n) :: acc else acc) Syntax.const_banks [] in
  let nodes = List.sort_uniq compare nodes in
  if nodes = [] then decls
  else begin
    let bank_of n =
      if !build_target = "zx48" then 0 else       (* the 48K has no banks: the program's memory *)
      (* the 128K's banks hold code: its tables and tiles stay in the program *)
      if !build_target = "zx128" && (String.starts_with ~prefix:"t:" n || String.starts_with ~prefix:"x:" n) then 0 else
      match !auto_assign with
      | Some tbl -> (match Hashtbl.find_opt tbl n with Some b -> b | None -> err 0 "bank auto: %s was not placed" n)
      | None ->
        let rec idx i = function x :: r -> if x = n then i else idx (i + 1) r | [] -> 0 in
        auto_base + idx 0 nodes in
    if !auto_assign = None && !build_target <> "zx48" then begin
      auto_top := auto_base + List.length nodes;
      if !auto_top > 255 then err 0 "bank auto: %d things, too many" (List.length nodes);
      auto_groups := List.filter (fun (_, b) -> b >= auto_base) (List.map (fun n -> n, bank_of n) nodes)
    end;
    let opt_bank b opts = let opts = List.remove_assoc "bank" opts in
      if b = 0 then opts else opts @ [ "bank", Some { Syntax.e = Int b; at = 0 } ] in
    Hashtbl.fold (fun n (b, no) acc -> if b < 0 then (n, no) :: acc else acc) Syntax.const_banks []
    |> List.iter (fun (t, no) -> let b = bank_of ("t:" ^ t) in
                   if b = 0 then Hashtbl.remove Syntax.const_banks t else Hashtbl.replace Syntax.const_banks t (b, no));
    List.map (fun (d : Syntax.decl) -> match d.d with
        | Proc p when p.bank = Some (-1) -> let b = bank_of ("p:" ^ p.name) in { d with d = Proc { p with bank = (if b = 0 then None else Some b) } }
        | Actor a when is_auto (Option.join (List.assoc_opt "bank" a.aopts)) ->
          { d with d = Actor { a with aopts = opt_bank (bank_of ("a:" ^ a.aname)) a.aopts } }
        | Scene sd when is_auto (Option.join (List.assoc_opt "bank" sd.sopts)) ->
          { d with d = Scene { sd with sopts = opt_bank (bank_of ("s:" ^ sd.scname)) sd.sopts } }
        | Object (n, cls, m, opts) when scroller cls && is_auto (Option.join (List.assoc_opt "bank" opts)) ->
          { d with d = Object (n, cls, m, opt_bank (bank_of ("o:" ^ n)) opts) }
        | Tiles (n, k, f, opts) when is_auto (Option.join (List.assoc_opt "bank" opts)) ->
          { d with d = Tiles (n, k, f, opt_bank (bank_of ("x:" ^ n)) opts) }
        | _ -> d) decls
  end

(* after the measuring build (its symbols, Gen's auto_refs): the groups,
   their pins, their banks *)
let auto_pack (symbols : (string * int) list) =
  (* the banks: the MSX's MegaROM's from 2, 16 KB at 0x8000; the 128K's
     1, 3, 4, 6, 7 at 0xC000, up to the IM2 table at 0xFDFD *)
  let zx = !build_target = "zx128" in
  let nb = if zx then 8 else !megarom / 16 in
  if nb = 0 then err 0 "bank auto: a MegaROM's (game … megarom N)";
  let banks = if zx then [ 1; 3; 4; 6; 7 ] else List.init (max 0 (nb - 2)) (fun i -> i + 2) in
  let base = if zx then 0xC000 else 0x8000 and cap = if zx then 0xFDFD - 0xC000 else 0x4000 in
  let virt b = b >= auto_base && b < !auto_top in
  let used b = match List.assoc_opt (Printf.sprintf "bank%d_end" b) symbols with Some a -> a - base | None -> 0 in
  let key_of = Hashtbl.create 32 in
  List.iter (fun (n, v) -> Hashtbl.replace key_of v n) !auto_groups;
  let name v = let n = Hashtbl.find key_of v in String.sub n 2 (String.length n - 2) in
  (* the groups: a union-find over the measuring banks *)
  let parent = Hashtbl.create 32 in
  let rec find x = match Hashtbl.find_opt parent x with Some p when p <> x -> let r = find p in Hashtbl.replace parent x r; r | _ -> x in
  let union a b = let a = find a and b = find b in if a <> b then Hashtbl.replace parent (max a b) (min a b) in
  let pins = ref [] and edges = ref [] in
  (* a table the home reads (or two fixed banks): in page 1, where every
     bank reads it; its other readers free to go anywhere *)
  let home_t = List.filter_map (fun (pb, _, tables, _, _) ->
      if virt pb then None else Some (List.filter_map (fun tb -> if virt tb && pb = 0 then Some tb else None) tables)) !auto_refs
               |> List.concat in
  let fixed_by tb = List.sort_uniq compare (List.filter_map (fun (pb, _, tables, _, _) ->
      if not (virt pb) && pb > 0 && List.mem tb tables then Some pb else None) !auto_refs) in
  let home_t = home_t @ List.filter (fun v -> List.length (fixed_by v) > 1) (List.map snd !auto_groups) in
  List.iter (fun (pb, name_, tables, calls, irq) ->
      if virt pb && irq then pins := (pb, 0) :: !pins;
      List.iter (fun tb ->
          if List.mem tb home_t then pins := (tb, 0) :: !pins
          else if virt pb && virt tb then union pb tb
          else if virt pb then pins := (pb, tb) :: !pins
          else if virt tb then pins := (tb, pb) :: !pins) tables;
      List.iter (fun (cb, cl) -> if cb <> pb then edges := (pb, cb, name_, cl) :: !edges) calls) !auto_refs;
  let vbanks = List.map snd !auto_groups in
  let gpin = Hashtbl.create 16 in
  List.iter (fun (v, b) ->
      let g = find v in
      match Hashtbl.find_opt gpin g with
      | Some b' when b' <> b ->
        (* read from two banks (or the home and a bank): the home's page 1 *)
        Hashtbl.replace gpin g 0
      | _ -> Hashtbl.replace gpin g b) !pins;
  let groups = List.sort_uniq compare (List.map find vbanks) in
  let members g = List.filter (fun v -> find v = g) vbanks in
  (* a group with a page-aligned table (a world's flags): its padding
     measured where it stood alone, up to 255 bytes where it lands *)
  let size g = List.fold_left (fun a v -> a + used v + (if List.mem v !auto_aligned then 255 else 0)) 0 (members g) in
  let gname g = String.concat ", " (List.map name (members g)) in
  let free = Array.init nb (fun b -> if not (List.mem b banks) then 0 else cap - used b - (if List.mem b !auto_aligned then 255 else 0)) in
  let tbl = Hashtbl.create 16 in
  let place g b =
    if b > 0 then begin
      if free.(b) < size g then err 0 "bank auto: %s (%d bytes) must be in bank %d (the tables it reads), %d bytes free there" (gname g) (size g) b free.(b);
      free.(b) <- free.(b) - size g
    end;
    List.iter (fun v -> Hashtbl.replace tbl (Hashtbl.find key_of v) b) (members g) in
  List.iter (fun g -> match Hashtbl.find_opt gpin g with Some b -> place g b | None -> ()) groups;
  (* a call from the code of every frame (what the updates reach) weighs
     16 times one from an enter: a trampoline there costs each frame *)
  let succ = Hashtbl.create 64 in
  List.iter (fun (_, l, _, calls, _) -> Hashtbl.replace succ l (List.map snd calls)) !auto_refs;
  let hot = Hashtbl.create 64 in
  let rec reach l = if not (Hashtbl.mem hot l) then begin
      Hashtbl.replace hot l ();
      List.iter reach (try Hashtbl.find succ l with Not_found -> []) end in
  List.iter (fun (_, l, _, _, _) -> if String.ends_with ~suffix:"_update" l then reach l) !auto_refs;
  let ew from = if Hashtbl.mem hot from then 16 else 1 in
  let bank_now v = if virt v then (match Hashtbl.find_opt tbl (Hashtbl.find key_of v) with Some b -> Some b | None -> None) else Some v in
  let weight g b = List.fold_left (fun w (x, y, from, _) ->
      let other = if find x = g && (not (virt y) || find y <> g) then Some y
        else if find y = g && (not (virt x) || find x <> g) then Some x else None in
      match other with Some o when bank_now o = Some b -> w + ew from | _ -> w) 0 !edges in
  let free_groups = List.filter (fun g -> not (Hashtbl.mem gpin g)) groups
                    |> List.map (fun g -> g, size g)
                    |> List.stable_sort (fun (a, x) (b, y) -> if x <> y then compare y x else compare a b) in
  List.iter (fun (g, sz) -> if sz > cap then err 0 "bank auto: %s together are %d bytes, more than a bank" (gname g) sz) free_groups;
  (* the clusters: the free groups, and banks 2.. (what they hold); the
     two that call each other most joined while they fit a bank, a bank
     taking the groups that call into it; then each cluster left in the
     bank with the most room *)
  let n_g = List.length free_groups in
  let ids = Hashtbl.create 32 in
  List.iteri (fun i (g, _) -> Hashtbl.replace ids g i) free_groups;
  (* the nodes: 0..n_g-1 the groups, n_g + b bank b *)
  let node_of v =
    if virt v then (let g = find v in match Hashtbl.find_opt ids g with
        | Some i -> Some i
        | None -> (match Hashtbl.find_opt gpin g with Some b when b >= 2 -> Some (n_g + b) | _ -> None))
    else if List.mem v banks then Some (n_g + v) else None in
  let nn = n_g + nb in
  let w = Array.make_matrix nn nn 0 in
  List.iter (fun (x, y, from, _) ->
      let k = ew from in
      match node_of x, node_of y with
      | Some a, Some b when a <> b -> w.(a).(b) <- w.(a).(b) + k; w.(b).(a) <- w.(b).(a) + k
      | _ -> ()) !edges;
  let csize = Array.init nn (fun k -> if k < n_g then snd (List.nth free_groups k) else let b = k - n_g in if List.mem b banks then cap - free.(b) else cap) in
  let alive = Array.init nn (fun k -> k < n_g || List.mem (k - n_g) banks) in
  let owner = Array.init nn (fun k -> k) in   (* a merged node: the one it went into *)
  let rec merge () =
    let best = ref None in
    for a = 0 to nn - 1 do
      for b = a + 1 to nn - 1 do
        if alive.(a) && alive.(b) && w.(a).(b) > 0 && not (a >= n_g && b >= n_g) && csize.(a) + csize.(b) <= cap then
          match !best with
          | Some (_, _, k) when k >= w.(a).(b) -> ()
          | _ -> best := Some (a, b, w.(a).(b))
      done
    done;
    match !best with
    | None -> ()
    | Some (a, b, _) ->
      (* into the bank if one is; else into the first *)
      let into, from = if b >= n_g then b, a else a, b in
      csize.(into) <- csize.(into) + csize.(from);
      alive.(from) <- false;
      owner.(from) <- into;
      for k = 0 to nn - 1 do
        w.(into).(k) <- w.(into).(k) + w.(from).(k); w.(k).(into) <- w.(into).(k);
        w.(from).(k) <- 0; w.(k).(from) <- 0
      done;
      w.(into).(into) <- 0;
      merge () in
  merge ();
  let rec root k = if owner.(k) = k then k else root owner.(k) in
  (* the clusters still without a bank: the largest first, where the room is most *)
  let cbank = Hashtbl.create 16 in
  let loose = List.filter (fun k -> alive.(k) && k < n_g) (List.init nn Fun.id)
              |> List.stable_sort (fun a b -> compare csize.(b) csize.(a)) in
  List.iter (fun k ->
      let best = ref (-1) in
      List.iter (fun b ->
          if free.(b) >= csize.(k) && (!best < 0 || free.(b) > free.(!best)) then best := b) banks;
      if !best < 0 then err 0 "bank auto: no bank with %d bytes free for %s (megarom %d)" csize.(k)
          (String.concat ", " (List.filter_map (fun (i, (g, _)) -> if root i = k then Some (gname g) else None)
                                 (List.mapi (fun i x -> i, x) free_groups))) !megarom;
      free.(!best) <- free.(!best) - csize.(k);
      Hashtbl.replace cbank k !best) loose;
  List.iteri (fun i (g, sz) ->
      let r = root i in
      let b = if r >= n_g then r - n_g else Hashtbl.find cbank r in
      if r >= n_g then free.(b) <- free.(b) - sz;
      List.iter (fun v -> Hashtbl.replace tbl (Hashtbl.find key_of v) b) (members g)) free_groups;
  (* then each group moved where its calls (both ways) stay in the bank,
     while that gains: fewer trampolines in the home *)
  let rec improve k =
    let moved = ref false in
    List.iter (fun (g, sz) ->
        let cur = Hashtbl.find tbl (Hashtbl.find key_of g) in
        let best = ref cur in
        List.iter (fun b ->
            if b <> cur && free.(b) >= sz && weight g b > weight g !best then best := b) banks;
        if !best <> cur then begin
          free.(cur) <- free.(cur) + sz; free.(!best) <- free.(!best) - sz;
          List.iter (fun v -> Hashtbl.replace tbl (Hashtbl.find key_of v) !best) (members g);
          moved := true
        end) free_groups;
    if !moved && k < 20 then improve (k + 1) in
  improve 0;
  if Sys.getenv_opt "ZETA_AUTO" <> None then
    Array.iteri (fun b f -> if b >= 2 then Printf.eprintf "bank auto: bank %d: %d fixed, %d free after\n" b (used b) f) free;
  if Sys.getenv_opt "ZETA_AUTO" <> None then
    List.iter (fun g -> Printf.eprintf "bank auto: %s -> %d (%d bytes%s)\n" (gname g)
                  (Hashtbl.find tbl (Hashtbl.find key_of g)) (size g)
                  (match Hashtbl.find_opt gpin g with Some b -> Printf.sprintf ", pinned %d" b | None -> "")) groups;
  auto_assign := Some tbl

let check (decls : Syntax.decl list) : game =
  Hashtbl.reset globals; Hashtbl.reset const_types; cheats := [];
  strings := [];
  uses_ticks := false;
  sheets := []; sprite_bytes := []; next_pattern := 0; sprite_groups := [];
  actors := []; helpers := []; Hashtbl.reset pools; uses_input := false; uses_dl := false; fixed_top := 0; Controls.reset (); uses_freeze := false; uses_s5 := false;
  scenes := []; shared_pics := []; per_game := []; Hashtbl.reset helper_by_name; flow := None; uses_over_t := false; songs := []; scc_songs := []; waves := []; Mml.wave_max := -1; Mml.reset_tones (); packed_songs := []; music_resume := false; song_buf := 0; pt3s := []; sfxs := []; beeps := []; afxs := [];
  Mml.psg_clock := (if !build_target = "zx128" then 3546900. else 3579545.);
  Mml.cpu_clock := (if !build_target = "zx128" then 3546900 else 3_500_000); Mml.frame_hz := (if !build_target = "msx1" || !build_target = "msx2" then 60 else 50); Hashtbl.reset spawn_variants; Hashtbl.reset count_procs; every_syms := []; keep_bytes := 0; Hashtbl.reset movers;
  tilesets := []; game_font := None; uses_volume := false; uses_repeat := false; uses_mixed := false; tiles_at := []; palettes := []; images := []; canvas := None; worlds := []; iso_worlds := []; scrollers := []; spr2_blocks := []; Hashtbl.reset world_procs; sprite_mode := "mono"; beep_after_flush := false; beeper_songs := [];
  no_music := List.exists (fun (d : Syntax.decl) -> match d.d with Block ("nomusic", _, _) -> true | _ -> false) decls;
  let world_decls = ref [] and map_decls = ref [] and object_decls = ref [] and iso_decls = ref [] in
  let actor_decls = ref [] in
  (* the actors a world's legend spawns once ('k': floor spawn Item(…) once) *)
  let once_actors = List.concat_map (fun (d : Syntax.decl) -> match d.d with
      | World w -> List.filter_map (fun (_, toks, _) ->
          let rec find = function
            | Syntax.TName "spawn" :: Syntax.TName a :: r -> if List.mem (Syntax.TName "once") r then Some a else None
            | _ :: r -> find r
            | [] -> None in
          find toks) w.legend
      | _ -> []) decls in
  let title = ref "" and targets = ref [] and rom_size = ref 32 in
  megarom := 0; scc := false; msx_cells := false; iso_face_ram := Some []; strings_bank0 := false; iso_built := false; fig_tiles := false; fig_copy := false; fig_turn := false; fig_runs := false; fig_clip := None; fig_spare := None; figs := []; fig_frames := []; fig_slots := []; banked := []; audio := []; audio_not := []; audio_bank := 0; audio_labels := []; tile_tables := []; tile_data := []; group_banks := []; bank_fill := []; screen_set := false; loading := ""; loading_tape := ""; ula_bank_used := false; world_tiles_by_game := false; hero_step_by_game := false; bank7 := false; zx_canvas_pages := 0; sc8 := false; tbtext := false;
  let mains = ref [] and handlers = ref [] in
  let define name d line =
    (match Hashtbl.find_opt globals name with
     | Some (_, l) -> err line "%s is already defined (%s)" name (Syntax.where l)
     | None -> ());
    Hashtbl.replace globals name (d, line) in
  (* the fonts (SPEC B1): each a table, (a character's code, its 8 rows)
     … 0, from T's tiles (from the one named, in the order of chars);
     its rows the tiles' pixels not of the paper '.' (colour 1). At each
     scene's enter its font, or the game's, or none: the machine's
     characters again, then the font's over them (zx_font, rt_font) *)
  let font_n = ref 0 and font_codes = ref [] in
  let font_table (f : Syntax.font) =
    let line = f.fline in
    let ts = match List.assoc_opt f.ftiles !tilesets with
      | Some t -> t | None -> err line "font %s: no tiles %s" f.ftiles f.ftiles in
    if ts.ts_block <> 1 then err line "font %s: tiles of 8 x 8 (not block 16)" f.ftiles;
    let str k d = match List.assoc_opt k f.fopts with
      | Some (Some e) -> (match eval [] e with VStr v -> v | _ -> err line "font %s %s \"…\"" f.ftiles k)
      | _ -> d in
    let chars = str "chars" " 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ" in
    let first = match List.assoc_opt "from" f.fopts with
      | None -> 0
      | Some _ -> let n = str "from" "" in
        (match List.find_index (( = ) n) ts.ts_names with
         | Some i -> i | None -> err line "font %s from \"%s\": %s has no tile %s" f.ftiles n f.ftiles n) in
    let count = List.length ts.ts_pat / 8 in
    if first + String.length chars > count then
      err line "font %s: %d characters from its tile %d, it has %d tiles" f.ftiles (String.length chars) first count;
    let pat = Array.of_list ts.ts_pat and col = Array.of_list ts.ts_col and seen = Hashtbl.create 64 in
    let rows = List.concat (List.init (String.length chars) (fun i ->
        let c = Char.code chars.[i] in
        if c < 32 || c > 127 then err line "font %s: %C is not a character (32 to 127)" f.ftiles chars.[i];
        if Hashtbl.mem seen c then err line "font %s: %C twice in its chars" f.ftiles chars.[i];
        Hashtbl.replace seen c ();
        if not (List.mem c !font_codes) then font_codes := !font_codes @ [ c ];
        c :: List.init 8 (fun r ->
            let k = (first + i) * 8 + r in
            let p = pat.(k) and ink = col.(k) lsr 4 and paper = col.(k) land 15 in
            (if ink <> 1 then p else 0) lor (if paper <> 1 then lnot p land 255 else 0)))) @ [ 0 ] in
    let label = Printf.sprintf "zt_font_%d" !font_n in
    incr font_n;
    define label (GRom { sname = label; label; sty = Rom (U8, List.length rows); owner = ""; init = None;
                         rom = List.map (fun b -> VInt b) rows }) line;
    label in
  let game_font_memo = ref None in
  let game_font_label () = match !game_font, !game_font_memo with
    | None, _ -> None
    | Some _, Some l -> Some l
    | Some f, None -> let l = font_table f in game_font_memo := Some l; Some l in
  (* the call that puts a font (its table's label; None: the machine's) *)
  let font_call l =
    let hl = match l with Some l -> mk (KStr l) U16 | None -> mk (K 0) U16 in
    if String.starts_with ~prefix:"zx" !build_target then [ SExpr (mk (Rt ("zx_font", [ "hl", hl ])) Void) ]
    else if !msx_cells then [ SExpr (mk (Rt ("zc_font", [ "hl", hl ])) Void) ]
    else [ SExpr (mk (Rt ("rt_font", [ "hl", hl; "de", mk (KStr "zt_font_codes") U16 ])) Void) ] in
  (* the game's font after a screen is set (the MSX's BIOS font loaded
     with it) and as main begins *)
  font_after_screen := (fun () -> match game_font_label () with Some l -> font_call (Some l) | None -> []);
  (* freeze anywhere: the scenes' loop tests zt_frozen *)
  let rec has_freeze (l : Syntax.stmt list) = List.exists (fun (st : Syntax.stmt) -> match st.s with
      | Cmd ("freeze", _, _) -> true
      | If (arms, els) -> List.exists (fun (_, b) -> has_freeze b) arms || has_freeze els
      | While (_, b) | Loop b | Repeat (_, b) | For (_, _, b) -> has_freeze b
      | _ -> false) l in
  uses_freeze := List.exists (fun (d : Syntax.decl) -> match d.d with
      | Proc p -> has_freeze p.body
      | Main b -> has_freeze b
      | Actor a -> List.exists (fun (m : Syntax.proc) -> has_freeze m.body) a.methods
      | Scene sd -> List.exists (fun (m : Syntax.proc) -> has_freeze m.body) sd.smethods
      | _ -> false) decls;
  (* the banks the program names (bank N on procs, actors, scenes,
     objects, tiles, tables): the images' lines go to the others *)
  let bank_of_opt opts = match List.assoc_opt "bank" opts with
    | Some (Some { Syntax.e = Int b; _ }) -> [ b ] | _ -> [] in
  reserved_banks := List.sort_uniq compare (List.concat_map (fun (d : Syntax.decl) -> match d.d with
      | Proc p -> List.filter (fun b -> b > 0) (Option.to_list p.bank)
      | Actor a -> bank_of_opt a.aopts
      | Scene sd -> bank_of_opt sd.sopts
      | Object (_, _, _, opts) -> bank_of_opt opts
      | Tiles (_, _, _, opts) -> bank_of_opt opts
      | _ -> []) decls @ Hashtbl.fold (fun _ (b, _) acc -> if b > 0 then b :: acc else acc) Syntax.const_banks []);
  (* bank auto: the banks chosen (the measuring build's past the MegaROM) *)
  let decls = auto_place decls in
  (* screen bitmap256 anywhere: known before the bodies (vdp.cmd.fill's
     colour depends on it) *)
  let rec has_sc8 (l : Syntax.stmt list) = List.exists (fun (st : Syntax.stmt) -> match st.s with
      | Cmd ("screen", [ { e = Name "bitmap256"; _ } ], _) -> true
      | If (arms, els) -> List.exists (fun (_, b) -> has_sc8 b) arms || has_sc8 els
      | While (_, b) | Loop b | Repeat (_, b) | For (_, _, b) -> has_sc8 b
      | _ -> false) l in
  if List.exists (fun (d : Syntax.decl) -> match d.d with
      | Proc p -> has_sc8 p.body
      | Main b -> has_sc8 b
      | Actor a -> List.exists (fun (m : Syntax.proc) -> has_sc8 m.body) a.methods
      | Scene sd -> List.exists (fun (m : Syntax.proc) -> has_sc8 m.body) sd.smethods
      | _ -> false) decls then sc8 := true;
  (* the records (type R: f: T, …), before the names that use them *)
  Hashtbl.reset records;
  List.iter (fun (d : Syntax.decl) ->
      match d.d with
      | Block ("type", toks, _) ->
        let st = { Syntax.toks; no = d.dline } in
        let r = Syntax.name st in
        Syntax.expect st ":";
        let rec fields acc =
          let f = Syntax.name st in
          Syntax.expect st ":";
          let t = ty_of d.dline (Syntax.ty st) in
          (match t with U8 | I8 | U16 | I16 | Bool | Fix | UFix -> () | _ -> err d.dline "a record's field is a number or a bool");
          if List.mem_assoc f acc then err d.dline "%s: a second field %s" r f;
          let acc = (f, t) :: acc in
          if Syntax.is_op st "," then (Syntax.advance st; fields acc) else (Syntax.finish st; List.rev acc) in
        if Hashtbl.mem records r then err d.dline "a second type %s" r;
        Hashtbl.replace records r (fields [])
      | _ -> ()) decls;
  (* first: every name, so that order does not matter *)
  List.iter (fun (d : Syntax.decl) ->
      let line = d.dline in
      match d.d with
      | Game (t, ts, opts) ->
        if !title <> "" then err line "a second game line";
        title := t; targets := ts;
        List.iter (fun t -> if not (List.mem t [ "msx1"; "msx2"; "zx48"; "zx128" ]) then
                      err line "%s: the machines are msx1, msx2, zx48, zx128" t) ts;
        if not (List.mem !build_target ts) then
          err line "the game is for %s, not %s" (String.concat ", " ts) !build_target;
        if not (List.mem !build_target buildable) then
          err line "%s is not built yet (%s are)" !build_target (String.concat ", " buildable);
        List.iter (function
            | "rom16", None -> rom_size := 16 | "rom32", None -> rom_size := 32
            | "megarom", Some e ->
              (* an ASCII16 MegaROM of N KB (SPEC §B9): 32 KB of home, the
                 rest 16 KB banks for the large data (image sheets) *)
              let n = int_of line (eval [] e) in
              if not (List.mem n [ 64; 128; 256; 512 ]) then err line "megarom %d: 64, 128, 256 or 512 (KB)" n;
              (* the MSX's: a ZX build of the same game ignores it *)
              if not (String.starts_with ~prefix:"zx" !build_target) then megarom := n
            | "scc", None ->
              (* megarom N scc: Konami's SCC MegaROM (8 KB banks, Zeta's
                 16 KB bank b their 2b and 2b + 1), the SCC in it *)
              if not (List.mem_assoc "megarom" opts) then err line "scc: a MegaROM's (megarom N scc)";
              if not (String.starts_with ~prefix:"zx" !build_target) then scc := true
            | "loading", Some { e = Str f; _ } ->
              (* a loading screen (the Spectrum's): in the snapshot's and
                 the tape's screen, kept by the start (its first screen a
                 keep one draws over it); other machines ignore it *)
              if String.starts_with ~prefix:"zx" !build_target then begin
                let s = zx_loading_screen line f in
                if List.mem_assoc "title" opts then loading_tape := s else loading := s
              end
            | "cells", None ->
              if not (String.starts_with ~prefix:"zx" !build_target) then msx_cells := true
            | "strings", Some e ->
              if int_of line (eval [] e) <> 0 then err line "strings 0: the strings only banked code prints, in bank 0";
              if String.starts_with ~prefix:"zx" !build_target then strings_bank0 := true
            | "title", Some { e = Str f; _ } ->
              (* loading … title "t.png": the screen the game starts on
                 (the snapshot's; the tape's last block, over the loading
                 picture) *)
              if not (List.mem_assoc "loading" opts) then err line "title \"t.png\": with loading \"f.png\" (the picture the tape ends on)";
              if String.starts_with ~prefix:"zx" !build_target then loading := zx_loading_screen line f
            | o, _ -> err line "%s: not a game option (rom16, rom32, megarom N, scc, loading \"f.png\" [title \"t.png\"], strings 0, cells)" o) opts;
        (* (the cells on a MegaROM: a procedure's or a scene's bank 0, the
           128K's code bank of the home's second half, a MegaROM's last
           bank: no picture there) *)
        if !msx_cells && !megarom > 0 then reserved_banks := msx_bank0 () :: !reserved_banks
      | Const (names, None, values) ->
        List.iter2 (fun n v -> define n (GConst (v, ref None, ref false)) line) names values
      | Const ([ n ], Some (TyRom (TyArr (TyName r, len))), [ v ]) when Hashtbl.mem records r ->
        (* a table of records (SPEC §A3, §A4): a table per field, n.f *)
        let fields = Hashtbl.find records r in
        let rows = match v.e with
          | Call ({ e = Name "csv"; _ }, [ Pos { e = Str f; _ } ]) -> load_csv line f fields
          | _ -> (match eval [] v with
              | VList l -> List.map (function
                  | VList vs when List.length vs = List.length fields -> vs
                  | x -> err line "a %s is (%s), not %s" r (String.concat ", " (List.map fst fields)) (show_value x)) l
              | x -> err line "a table of %s is a list or csv \"f.csv\", not %s" r (show_value x)) in
        (match len with Some k when k <> List.length rows -> err line "%s has %d rows, its type says %d" n (List.length rows) k | _ -> ());
        List.iteri (fun i (f, ft) ->
            let col = List.map (fun row -> List.nth row i) rows in
            List.iter (fun x -> ignore (raw_of line ft x)) col;
            let s = { sname = n ^ "." ^ f; label = Printf.sprintf "t_%s_%s" n f; sty = Rom (ft, List.length rows);
                      owner = ""; init = None; rom = col } in
            define (n ^ "." ^ f) (GRom s) line) fields;
        define n (GConst (v, ref (Some (VList (List.map (fun r -> VList r) rows))), ref false)) line
      | Block ("type", _, _) -> ()
      | Const ([ n ], Some t, [ v ]) ->
        (match ty_of line t with
         | Rom (et, len) ->
           let s = { sname = n; label = "t_" ^ n; sty = Rom (et, len); owner = ""; init = None; rom = [] } in
           s.rom <- [ VList [] ];      (* filled below *)
           define n (GRom s) line;
           (match Hashtbl.find_opt Syntax.const_banks n with
            | Some (b, no) ->
              (* (bank 0: the 128K's own bank 0, as a proc's) *)
              let b = bank_in line b in
              if b <> 0 then Hashtbl.replace Syntax.const_banks n (b, no);
              if !megarom = 0 && !build_target <> "zx128" then err line "const %s … bank %d: a MegaROM's" n b;
              if !build_target = "zx128" && b = 7 then err line "const %s … bank 7: the 128K's data banks are 1, 3, 4, 6 (7 holds the second screen)" n;
              check_bank line ("const " ^ n) b;
              (* (bank 0 on a MegaROM: the home, its tables as ever) *)
              if b <> 0 || String.starts_with ~prefix:"zx" !build_target then banked := (b, s.label) :: !banked
            | None -> ());
           (match Hashtbl.find_opt Syntax.const_data n with
            | Some _ when String.starts_with ~prefix:"msx" !build_target -> ()   (* (the MSX: in the home, as tiles … data N) *)
            | Some (b, _) ->
              if !build_target <> "zx128" then err line "const %s … data %d: the 128K's" n b;
              if not (List.mem b [ 1; 3; 6 ]) then err line "const %s … data %d: the 128K's data banks are 1, 3, 6" n b;
              banked := (b, s.label) :: !banked
            | None -> ());
           ignore v
         | ct -> Hashtbl.replace const_types n ct; define n (GConst (v, ref None, ref false)) line)
      | Const _ -> err line "a typed const is one name and one value"
      | Var (n, t, _, _) ->
        let t = ty_of line t in
        define n (GVar { sname = n; label = "g_" ^ n; sty = t; owner = ""; init = None; rom = [] }) line
      | Fn (n, ps, _, b) -> define n (GFn (ps, b)) line
      | Proc p ->
        let pr = new_proc p.name ("p_" ^ p.name) (Some p) line in
        (match p.bank with Some b -> check_bank line ("proc " ^ p.name) b | None -> ());
        define p.name (GProc { pr with inline = p.inline; budget = p.budget; pbank = (match p.bank with Some b -> bank_code line b | None -> 0) }) line
      | Sprite (n, opts, src) -> (try
        if List.mem_assoc n !sheets || List.mem_assoc n !figs then err line "a second sprite %s" n;
        (* figure (w, h) on the Spectrum: a large sprite, drawn whole
           (zxfig.asm): X (or #) ink, - paper, . nothing; frames side by side *)
        let on_zx = String.starts_with ~prefix:"zx" !build_target in
        (* on the MSX too with shifts 1 nomask, drawn on screen 2 in
           software (figmsx.asm); else a figure of hardware sprites *)
        if (on_zx || List.mem_assoc "shifts" opts) && List.mem_assoc "figure" opts then begin
          if on_zx && !build_target <> "zx128" then err line "sprite %s … figure: the Spectrum's large sprites are the 128K's (for zx128)" n;
          let w, h = match List.assoc_opt "figure" opts with
            | Some (Some e) -> (match eval [] e with VList [ a; b ] -> int_of line a, int_of line b | _ -> err line "sprite … figure (w, h)")
            | _ -> err line "sprite … figure (w, h)" in
          if w < 8 || w > 128 || w mod 8 <> 0 || h < 1 || h > 128 then
            err line "sprite %s … figure (%d, %d): on the Spectrum w 8 to 128, a multiple of 8; h 1 to 128" n w h;
          List.iter (fun (k, _) -> if not (List.mem k [ "figure"; "mirror"; "shifts"; "nomask"; "clip"; "runs" ]) then
                        err line "sprite %s … figure: %s, not yet on the Spectrum" n k) opts;
          (* shifts N: each frame in N copies, each 8 / N pixels further
             right (drawn as they are: faster; x in steps of 8 / N); none:
             shifted to the pixel as drawn *)
          let shifts = match List.assoc_opt "shifts" opts with
            | Some (Some e) -> let v = int_of line (eval [] e) in
              if not (List.mem v [ 1; 2; 4; 8 ]) then err line "sprite %s … shifts N: 1, 2, 4 or 8" n; v
            | Some None -> err line "sprite %s … shifts N" n
            | None -> 0 in
          (* nomask: no mask, drawn by OR: the paper inside the figure shows
             what is behind it (a black figure on the vase's red: its
             incisions the backdrop's red); half the memory, quicker. With
             shifts N only *)
          let nomask = List.mem_assoc "nomask" opts in
          if nomask && shifts = 0 then err line "sprite %s … nomask: with shifts N" n;
          if not on_zx && not (nomask && shifts = 1) then
            err line "sprite %s … figure … shifts N on the MSX: shifts 1 and nomask, for now" n;
          (* runs (nomask, shifts 1): the lines kept in runs, each a run of
             lines with the same first byte and count, said once (a byte:
             first << 4 | count - 1, 0xFF none; a byte: its lines), not a
             line (2 bytes): Knossos's duel, a quarter of its frames' bytes;
             drawn as fast (zxfig.asm, ZFRUNS) *)
          let runs = List.mem_assoc "runs" opts && on_zx in     (* (the MSX's are kept by columns) *)
          if runs && not (nomask && shifts = 1) then err line "sprite %s … runs: with shifts 1 and nomask" n;
          if runs then fig_runs := true;
          (* clip N (shifts 1): its x biased by 64 (0 to 255 for -64 to
             191: the frame starting left of the screen), each figure
             clipped to the screen's columns less N each side (a border
             there left alone): a figure at an edge, its frame wider than
             what shows *)
          (match List.assoc_opt "clip" opts with
           | Some e ->
             let m = match e with Some e -> int_of line (eval [] e) | None -> 0 in
             if m < 0 || m > 8 then err line "sprite %s … clip N: 0 to 8 columns" n;
             if shifts <> 1 then err line "sprite %s … clip N: with shifts 1" n;
             (match !fig_clip with
              | Some m' when m' <> m -> err line "sprite %s … clip %d: the figures' clip is %d" n m m'
              | _ -> fig_clip := Some m)
           | None -> ());
          let rows = match src with
            | Art rows -> rows
            | File ("txt", path) -> String.split_on_char '\n' (read_rel line path)
            | File (k, _) -> err line "sprite %s = %s … figure: txt for now on the Spectrum" n k in
          let frames = List.map (fun rows ->
              if List.length rows > h then err line "sprite %s: a frame of %d lines, the figure's %d" n (List.length rows) h;
              List.init h (fun y ->
                  let r = Option.value (List.nth_opt rows y) ~default:"" in
                  if String.length r > w then err line "sprite %s: a frame's line %d pixels across, the figure's %d" n (String.length r) w;
                  r ^ String.make (w - String.length r) '.')) (art_frames line rows) in
          let mirrored = List.mem_assoc "mirror" opts in
          let all = if mirrored then frames @ List.map (List.map (fun r -> String.init w (fun i -> r.[w - 1 - i]))) frames else frames in
          (* each line: a mask byte (the figure's bits) and a picture byte
             each 8 pixels; a copy shifted sh pixels right, a byte wider *)
          (* each frame cropped to its figure: its place in the frame kept *)
          let crop rows =
            let ys = List.filteri (fun _ r -> String.exists (( <> ) '.') r) rows in
            if ys = [] then (0, 0, [ "........" ]) else begin
              let y0 = Option.get (List.find_index (fun r -> String.exists (( <> ) '.') r) rows) in
              let y1 = List.length rows - 1 - Option.get (List.find_index (fun r -> String.exists (( <> ) '.') r) (List.rev rows)) in
              let x0 = List.fold_left (fun m r -> match String.index_from_opt r 0 'X', String.index_from_opt r 0 '-' with
                  | Some a, Some b -> min m (min a b) | Some a, None | None, Some a -> min m a | None, None -> m) w rows in
              (* shifts N: drawn at a byte (x + its crop's x, in steps of
                 8 / N): the crop from a byte, its pixels where they were
                 in it (each frame its own crop: two frames cropped a pixel
                 apart were drawn a byte apart) *)
              let x0 = if shifts > 0 then x0 land lnot 7 else x0 in
              let x1 = List.fold_left (fun m r -> let k = ref (String.length r - 1) in
                                         while !k >= 0 && r.[!k] = '.' do decr k done; max m !k) 0 rows in
              let cw = (x1 - x0 + 8) / 8 * 8 in
              (x0, y0, List.filteri (fun y _ -> y >= y0 && y <= y1) rows
                       |> List.map (fun r -> String.init cw (fun i -> if x0 + i < String.length r then r.[x0 + i] else '.')))
            end in
          let first = List.length !fig_frames in
          if first + List.length all > 255 then err line "sprite %s: the figures' frames, 255 at most" n;
          fig_frames := !fig_frames @ List.map (fun f ->
              let x0, y0, rows = crop f in
              let cw = String.length (List.hd rows) and ch = List.length rows in
              let wb = cw / 8 + (if shifts > 1 then 1 else 0) in
              let bytes sh rows =
                let b = Buffer.create (2 * wb * ch) in
                List.iter (fun r ->
                    for k = 0 to wb - 1 do
                      let m = ref 0 and p = ref 0 in
                      for bit = 0 to 7 do
                        m := !m lsl 1; p := !p lsl 1;
                        let x = 8 * k + bit - sh in
                        (match if x >= 0 && x < cw then r.[x] else '.' with
                         | 'X' | '#' -> m := !m lor 1; p := !p lor 1
                         | '.' | ' ' -> ()
                         | _ -> m := !m lor 1)
                      done;
                      Buffer.add_char b (Char.chr !m); Buffer.add_char b (Char.chr !p)
                    done) rows;
                Buffer.contents b in
              (* a shifted copy's lines as spans: the first byte with
                 something in it, how many, those bytes *)
              let spans data =
                let b = Buffer.create (String.length data) in
                if runs then begin
                  (* each line's first byte and count (nomask: the picture's bytes) *)
                  let lhead y =
                    let ks = List.filter (fun k -> Char.code data.[2 * (y * wb + k) + 1] <> 0) (List.init wb Fun.id) in
                    match ks with
                    | [] -> (0, 0)
                    | k0 :: _ -> (k0, List.fold_left max k0 ks - k0 + 1) in
                  let y = ref 0 in
                  while !y < ch do
                    let (k0, cnt) as h = lhead !y in
                    let y1 = ref (!y + 1) in
                    while !y1 < ch && !y1 - !y < 255 && lhead !y1 = h do incr y1 done;
                    if cnt > 16 || k0 > 15 then err line "sprite %s … runs: a line of %d bytes from %d" n cnt k0;
                    Buffer.add_char b (Char.chr (if cnt = 0 then 0xFF else (k0 lsl 4) lor (cnt - 1)));
                    Buffer.add_char b (Char.chr (!y1 - !y));
                    for yy = !y to !y1 - 1 do
                      for k = k0 to k0 + cnt - 1 do Buffer.add_char b data.[2 * (yy * wb + k) + 1] done
                    done;
                    y := !y1
                  done
                end else
                for y = 0 to ch - 1 do
                  let m k = Char.code data.[2 * (y * wb + k)] in
                  let ks = List.filter (fun k -> (if nomask then Char.code data.[2 * (y * wb + k) + 1] else m k) <> 0) (List.init wb Fun.id) in
                  match ks with
                  | [] -> Buffer.add_char b '\000'; Buffer.add_char b '\000'
                  | k0 :: _ ->
                    let k1 = List.fold_left max k0 ks in
                    Buffer.add_char b (Char.chr k0); Buffer.add_char b (Char.chr (k1 - k0 + 1));
                    if nomask then
                      for k = k0 to k1 do Buffer.add_char b data.[2 * (y * wb + k) + 1] done
                    else Buffer.add_string b (String.sub data (2 * (y * wb + k0)) (2 * (k1 - k0 + 1)))
                done;
                Buffer.contents b in
              let copies = if shifts = 0 || not on_zx then [ bytes 0 rows ] else List.init shifts (fun c -> spans (bytes (c * 8 / shifts) rows)) in
              (wb, ch, (if nomask then 128 else 0) lor (if runs then 64 else 0) lor shifts, copies, x0, y0, max 0 (w - x0 - cw))) all;
          figs := (n, { fg_first = first; fg_frames = List.length frames; fg_w = w; fg_h = h; fg_mirrored = mirrored; fg_shifts = shifts }) :: !figs;
          raise_notrace Exit
        end;
        (* palette P: the colours of an MSX2 palette (its 0..255 RGB); a
           txt's palette {'c': colour, …}: its characters' colours, the
           art then a picture as a png's (several colours, layers) *)
        let txt_pal = match List.assoc_opt "palette" opts with
          | Some (Some { Syntax.e = Dict kv; _ }) ->
            List.map (fun (k, v) -> (match eval [] k with VInt c -> Char.chr c | _ -> err line "palette {'c': colour}"),
                                    int_of line (eval [] v)) kv
          | _ -> [] in
        let custom = match List.assoc_opt "palette" opts with
          | Some (Some { Syntax.e = Dict _; _ }) -> None
          | Some (Some { Syntax.e = Name "sprite8"; _ }) ->
            (* screen 8's 16 fixed sprite colours (msxdsl's SPRITE8, as
               openMSX shows them) *)
            Some [| 0, 0, 0; 0, 0, 81; 118, 0, 0; 118, 0, 81; 0, 118, 0; 0, 118, 81; 118, 118, 0; 118, 118, 81;
                    255, 153, 81; 0, 0, 255; 255, 0, 0; 255, 0, 255; 0, 255, 0; 0, 255, 255; 255, 255, 0; 255, 255, 255 |]
          | Some (Some { Syntax.e = Name p; _ }) ->
            (match List.assoc_opt p !palettes with
             | Some (_, rgb) -> Some (Array.map (fun c -> (c lsr 16) land 255, (c lsr 8) land 255, c land 255) rgb)
             | None -> err line "%s is not a palette" p)
          | Some _ -> err line "sprite … palette P"
          | None -> None in
        let opts = List.remove_assoc "palette" opts in
        (* group G: its patterns numbered from 0 in G's own table *)
        let group = match List.assoc_opt "group" opts with
          | Some (Some { Syntax.e = Name g; _ }) -> Some g
          | Some _ -> err line "sprite … group NAME"
          | None -> None in
        let opts = List.remove_assoc "group" opts in
        let take bytes npat =
          match group with
          | None ->
            let base = !next_pattern in
            next_pattern := base + npat;
            if !next_pattern > 256 then err line "the sprites need %d patterns, the MSX has 256" !next_pattern;
            sprite_bytes := !sprite_bytes @ bytes; base
          | Some g ->
            let nxt, by = match List.assoc_opt g !sprite_groups with
              | Some x -> x
              | None -> let x = (ref 0, ref []) in sprite_groups := !sprite_groups @ [ (g, x) ]; x in
            let base = !nxt in
            nxt := base + npat;
            if !nxt > 256 then err line "the sprites of group %s need %d patterns, the MSX has 256" g !nxt;
            by := !by @ bytes; base in
        let opt k = match List.assoc_opt k opts with Some (Some e) -> Some (eval [] e) | _ -> None in
        let size = match opt "size" with Some v -> int_of line v | None -> 16 in
        if size <> 16 then err line "sprites are 16 x 16 for now";
        let colour = match opt "color" with Some v -> int_of line v | None -> 15 in
        List.iter (fun (k, _) -> if not (List.mem k [ "size"; "color"; "mirror"; "layers"; "width"; "count"; "row"; "shared"; "overlap"; "figure"; "turn" ]) then
                      err line "sprite … %s: not yet" k) opts;
        (* turn [N]: each frame N quarter turns clockwise (what pointed up
           points right: msxdsl's art.turn), a txt's *)
        let turns = match List.assoc_opt "turn" opts with
          | Some None -> 1
          | Some (Some e) -> let n = int_of line (eval [] e) in
            if n < 1 || n > 3 then err line "sprite … turn N: 1 to 3 quarter turns"; n
          | None -> 0 in
        (match src with
         | File ("png", _) when turns > 0 -> err line "sprite … turn: a txt's for now (a png drawn turned)"
         | _ -> ());
        let turn frames =
          let once rows =
            let rows = List.map (fun r -> r ^ String.make (max 0 (size - String.length r)) '.')
                (rows @ List.init (max 0 (size - List.length rows)) (fun _ -> "")) in
            let a = Array.of_list rows in
            List.init size (fun y -> String.init size (fun x -> a.(size - 1 - x).[y])) in
          List.map (fun f -> let r = ref f in for _ = 1 to turns do r := once !r done; !r) frames in
        let mirrored = List.mem_assoc "mirror" opts in
        let ints k = Option.map (int_of line) (opt k) in
        (* figure (w, h): frames of w x h in 16 x 16 quarters (msxdsl's figure=) *)
        let figure = match opt "figure" with
          | Some (VList [ a; b ]) -> Some (int_of line a, int_of line b)
          | Some _ -> err line "sprite … figure (w, h)"
          | None -> None in
        let picture = match src with
          | File ("png", path) -> Some (path, Pic.read_png path (read_rel line path))
          | File ("txt", path) when txt_pal <> [] ->
            if List.mem_assoc "color" opts then err line "sprite = txt … palette {…}: the colours are the palette's, not color";
            let frames = turn (art_frames line (String.split_on_char '\n' (read_rel line path))) in
            let nf = List.length frames in
            let im = { Pic.w = size * nf; h = size; rgb = Array.make (size * size * nf) 0; alpha = Array.make (size * size * nf) 0 } in
            List.iteri (fun f rows ->
                if List.length rows > size then err line "a frame is %d rows, a sprite %d" (List.length rows) size;
                List.iteri (fun y r ->
                    if String.length r > size then err line "a frame row is %d wide, a sprite %d" (String.length r) size;
                    String.iteri (fun x c -> if c <> '.' then begin
                        let k = match List.assoc_opt c txt_pal with
                          | Some k when k >= 1 && k <= 15 -> k
                          | Some _ -> err line "palette {'%c': …}: a colour 1 to 15" c
                          | None -> err line "the colour of '%c' is not in the palette" c in
                        let r, g, b = Pic.palette.(k) and i = y * im.w + f * size + x in
                        im.rgb.(i) <- (r lsl 16) lor (g lsl 8) lor b;
                        im.alpha.(i) <- 255 end) r) rows) frames;
            Some (path, im)
          | _ -> None in
        (match picture with
         | Some (path, im) ->
           let layers = Option.value (ints "layers") ~default:1 in
           (* row r: the sheet's r-th row of frames only *)
           let im = match ints "row" with
             | Some r ->
               if (r + 1) * size > im.h then err line "%s: no row %d of %d-pixel frames" path r size;
               let sub a = Array.init (im.w * size) (fun i -> a.(r * size * im.w + i)) in
               { im with h = size; rgb = sub im.rgb; alpha = sub im.alpha }
             | None -> im in
           Pic.custom := custom;
           let nf, planes, cols =
             Fun.protect ~finally:(fun () -> Pic.custom := None) @@ fun () ->
             try
               if !build_target = "msx2" && ints "color" = None then begin
                 (* sprite mode 2: a colour a line, each plane's an id *)
                 let nf, planes, lines = Pic.sprite_frames_lines ~shared:(List.mem_assoc "shared" opts) ~overlap:(List.mem_assoc "overlap" opts) ?figure ~name:path ~size ~layers ~mirror:mirrored
                     ~width:(ints "width") ?count:(ints "count") im in
                 nf, planes, List.mapi (fun i l -> spr2_id line ~size ~cc:(layers = 2 && i mod 2 = 1) l) lines
               end else
                 Pic.sprite_frames ~name:path ~size ~layers ~mirror:mirrored ~width:(ints "width") ?count:(ints "count") im
             with Pic.Error m -> err line "%s" m in
           let cols = match ints "color" with Some c -> List.map (fun _ -> c) cols | None -> cols in
           let bytes = List.concat_map (Pic.sprite_bytes size) planes in
           let base = take bytes (4 * List.length planes) in
           sheets := (n, { sheet_name = n; base; frames = nf; colour = List.hd cols; mirrored; layers; colours = cols;
                                     quarters = (match figure with Some (w, h) -> (w / 16) * (h / 16) | None -> 1);
                                     fig_nx = (match figure with Some (w, _) -> w / 16 | None -> 1) }) :: !sheets;
           raise_notrace Exit
         | None -> ());
        if List.mem_assoc "layers" opts then err line "sprite … layers: a png's, or a txt's with palette {…}";
        let rows = match src with
          | Art rows -> rows
          | File ("txt", path) ->
            let path = if Filename.is_relative path then Filename.concat (Filename.dirname !Syntax.file) path else path in
            (try String.split_on_char '\n' (In_channel.with_open_bin path In_channel.input_all)
             with Sys_error m -> err line "%s" m)
          | File (k, _) -> err line "sprite = %s: only txt for now" k in
        let frames = turn (art_frames line rows) in
        let all = if mirrored then
            frames @ List.map (List.map (fun r ->
                let r = r ^ String.make (max 0 (size - String.length r)) '.' in
                String.init size (fun i -> r.[size - 1 - i]))) frames
          else frames in
        let bytes = List.concat_map (frame_bytes line size) all in
        let base = take bytes (4 * List.length all) in
        sheets := (n, { sheet_name = n; base; frames = List.length frames; colour; mirrored; layers = 1; quarters = 1; fig_nx = 1;
                        colours = List.map (fun _ -> colour) frames }) :: !sheets
        with Exit -> ())
      | Actor a ->
        if Hashtbl.mem globals a.aname || List.mem_assoc a.aname !actors then err line "%s is already defined" a.aname;
        let max = match a.amax with Some m -> if m < 1 || m > 255 then err line "max 1 to 255" else m | None -> 1 in
        let opt k = match List.assoc_opt k a.aopts with Some (Some e) -> Some e | _ -> None in
        let hitbox = match opt "hitbox" with
          | Some e -> (match eval [] e with
              | VList [ a; b; c; d ] -> (int_of line a, int_of line b, int_of line c, int_of line d)
              | _ -> err line "hitbox (x, y, w, h)")
          | None -> (0, 0, 16, 16) in
        let asprite = match opt "sprite" with Some { e = Name s; _ } -> Some s | Some _ -> err line "sprite NAME" | None -> None in
        List.iter (fun (k, _) -> if not (List.mem k [ "hitbox"; "sprite"; "bank"; "scrolls"; "slot"; "world" ]) then err line "actor … %s: not yet" k) a.aopts;
        (* slot N: its sprites fixed (msxdsl's sprite_base): layer k of slot i is
           sprite N + k * max + i *)
        let aslot = match opt "slot" with
          | Some e -> let v = int_of line (eval [] e) in
            if v < 0 || v > 31 then err line "slot %d: 0 to 31" v; Some v
          | None -> None in
        (* actor A … bank N: its methods and scripts' code in bank N *)
        let abank = match opt "bank" with
          | Some e -> let b = int_of line (eval [] e) in check_bank line ("actor " ^ a.aname) b; b
          | None -> 0 in
        List.iter (fun (k, _, l) -> if k <> "fire" then err l "%s …: not yet" k else err l "fire …: not yet") a.alines;
        (* the scripts: their fields, their bodies made ready; an actor
           without update: runs them and draws *)
        let scr = List.map (fun (n, body, l) -> let flds, b = script_fields n l body in n, flds, b, l) a.ascripts in
        let a = if scr <> [] && not (List.exists (fun (m : Syntax.proc) -> m.name = "update") a.methods) then
            { a with methods = a.methods @ [ { Syntax.name = "update"; params = []; ret = None; inline = false; budget = None; bank = None;
                                               body = List.map (fun (n, _, _, l) -> { Syntax.s = Step n; line = l }) scr
                                                      @ (if List.mem_assoc "sprite" a.aopts
                                                         then [ { Syntax.s = Cmd ("draw", [], []); line = line } ] else []) } ] }
          else a in
        (* the implicit drawing (SPEC D54): an actor with a sprite and no
           update (no vocabulary's, no scripts') gets one that draws it; an
           update written by hand draws only with its own draw *)
        let a = if List.mem_assoc "sprite" a.aopts && not (List.exists (fun (p : Syntax.proc) -> p.name = "update") a.methods)
          then { a with methods = a.methods @ [ { Syntax.name = "update"; params = []; ret = None; inline = false; budget = None;
                                                  bank = None; body = [ { Syntax.s = Cmd ("draw", [], []); line } ] } ] }
          else a in
        let declared = List.map (fun (f, t, d) -> f, ty_of line t, d) a.fields in
        let xy f = match List.find_opt (fun (n, _, _) -> n = f) declared with Some (_, t, _) -> t | None -> U8 in
        let declared = declared @ List.concat_map (fun (_, flds, _, l) ->
            List.filter_map (fun (f, t) ->
                if List.exists (fun (n, _, _) -> n = f) declared then
                  (if String.starts_with ~prefix:"__" f then None else err l "%s: the script's let is also a field of %s" f a.aname)
                else Some (f, (match t with Syntax.TyName "__x" -> xy "x" | Syntax.TyName "__y" -> xy "y" | t -> ty_of l t), None)) flds) scr in
        (* spawned `once` by a world's legend: the spawn's index, its taken
           bit set when the slot is killed (255: not such a spawn) *)
        let declared = if List.mem a.aname once_actors then declared @ [ "__once", U8, Some { Syntax.e = Int 255; at = line } ] else declared in
        let fields =
          (if List.exists (fun (f, _, _) -> f = "x") declared then [] else [ "x", U8, None ])
          @ (if List.exists (fun (f, _, _) -> f = "y") declared then [] else [ "y", U8, None ])
          @ (if List.exists (fun (f, _, _) -> f = "look") declared then [] else [ "look", U8, None ])
          @ declared in
        let arr f t = { sname = a.aname ^ "." ^ f; label = Printf.sprintf "f_%s_%s" a.aname f; sty = Arr (t, max);
                        owner = ""; init = None; rom = [] } in
        let info = { an = a.aname; amax = max; single = a.amax = None;
                     afields = List.map (fun (f, t, _) -> f, arr f t) fields;
                     alive = arr "alive" U8; hitbox; asprite;
                     adefaults = List.map (fun (f, _, d) -> f, d) fields;
                     acenv = List.map (fun (n, e) -> n, ref (eval [] e)) a.aconsts;
                     amethods = []; aspawn = None; ahits = []; ascripts = []; aslot } in
        info.amethods <- List.map (fun (m : Syntax.proc) ->
            let name = a.aname ^ "_" ^ m.name in
            let pr = new_proc name ("p_" ^ name) (Some m) line in
            let self = { sname = "self"; label = Printf.sprintf "a_%s_self" name; sty = U8; owner = name; init = None; rom = [] } in
            pr.params <- self :: List.map (fun (ps : Syntax.param) ->
                { sname = ps.pname; label = Printf.sprintf "a_%s_%s" name ps.pname; sty = ty_of line ps.pty;
                  owner = name; init = None; rom = [] }) m.params;
            pr.ret <- (match m.ret with Some t -> ty_of line t | None -> Void);
            pr.pbank <- abank;
            m.name, pr) a.methods;
        info.ascripts <- List.map (fun (n, _, _, l) ->
            let name = a.aname ^ "_script_" ^ n in
            let pr = new_proc name ("p_" ^ name) None l in
            pr.params <- [ { sname = "self"; label = Printf.sprintf "a_%s_self" name; sty = U8; owner = name; init = None; rom = [] } ];
            pr.ret <- Void;
            pr.pbank <- abank;
            n, (pr, List.assoc ("__" ^ n ^ "_pc") info.afields)) scr;
        List.iter (fun (n, _, b, _) -> Hashtbl.replace script_bodies (a.aname, n) b) scr;
        actors := (a.aname, info) :: !actors;
        actor_decls := (info, a) :: !actor_decls
      | Scene sd ->
        if List.exists (fun x -> x.sc_name = sd.scname) !scenes || Hashtbl.mem globals sd.scname then
          err line "%s is already defined" sd.scname;
        let vars = List.map (fun (n, t, init) ->
            if Hashtbl.mem globals n then err line "%s: a global has that name" n;
            { sname = n; label = Printf.sprintf "g_%s_%s" sd.scname n; sty = ty_of line t; owner = ""; init = None; rom = [] }, init)
            sd.svars in
        (* each timer's counter: a variable of the scene, at 0 as it begins *)
        let counters = List.mapi (fun k (kind, _, _, _, _) ->
            let s = { sname = Printf.sprintf "__timer%d" k; label = Printf.sprintf "g_%s___timer%d" sd.scname k;
                      sty = U16; owner = ""; init = None; rom = [] } in
            if kind = "every" then every_syms := s :: !every_syms;
            s, None) sd.timers in
        (* a screen's: each number's last value drawn, each every's count *)
        let hidden_of fmt n = { sname = Printf.sprintf fmt n; label = Printf.sprintf ("g_%s_" ^^ fmt) sd.scname n;
                                sty = U16; owner = ""; init = None; rom = [] }, None in
        let counters = counters
          @ (if not sd.screen_ then [] else
               List.mapi (fun k _ -> hidden_of "__num%d" k)
                 (List.filter (fun (st : Syntax.stmt) -> match st.s with Cmd ("number", _, _) -> true | _ -> false) sd.shows)
               @ List.mapi (fun k _ -> hidden_of "__every%d" k) (List.filter (fun (k, _, _) -> k = "every") sd.handlers)) in
        scenes := !scenes @ [ { sc_name = sd.scname; sc_index = List.length !scenes; sc_screen = sd.screen_;
                                sc_decl = sd; sc_enter = None; sc_update = None; sc_timers = None; sc_vblank = None; sc_over = None;
                                sc_vars = vars @ counters } ]
      | Asset ("palette", n, kind, path, _) ->
        let zxp = String.starts_with ~prefix:"zx" !build_target in
        if kind <> "pal" then err line "palette %s = pal \"FILE\" (a JASC .pal of 16 colours%s)" n (if zxp then ", or ULAplus's 64" else "");
        let lines = String.split_on_char '\n' (read_rel line path) |> List.map String.trim |> List.filter (( <> ) "") in
        let rgb = match lines with
          | "JASC-PAL" :: _ :: _ :: rest ->
            List.map (fun l -> match List.filter_map int_of_string_opt (String.split_on_char ' ' l) with
                | [ r; g; b ] -> r, g, b | _ -> err line "%s: %s is not R G B" path l) rest
          | _ -> err line "%s: not a JASC palette" path in
        if List.length rgb < 16 then err line "%s: %d colours, not 16" path (List.length rgb);
        let all = Array.of_list rgb in
        let rgb = Array.of_list (List.filteri (fun i _ -> i < 16) rgb) in
        let three v = (v * 7 + 127) / 255 in
        let p3 = Array.map (fun (r, g, b) -> three r, three g, three b) rgb in
        palettes := (n, (p3, Array.map (fun (r, g, b) -> (r lsl 16) lor (g lsl 8) lor b) rgb)) :: !palettes;
        if zxp then begin
          (* the Spectrum's ULAplus (mynos-4zav.10): 64 entries, four tables
             of 8 inks and 8 papers chosen by FLASH and BRIGHT, each a byte
             G3 R3 B2. A .pal of 64: them; of 16 (its colours 0-7 plain,
             8-15 BRIGHT, the Spectrum's order): each table's inks and
             papers alike, FLASH's tables as the others (palette P writes
             them: zx.asm's zt_palette) *)
          let grb (r, g, b) = (((g * 7 + 127) / 255) lsl 5) lor (((r * 7 + 127) / 255) lsl 2) lor ((b * 3 + 127) / 255) in
          let entries =
            if Array.length all >= 64 then List.init 64 (fun i -> grb all.(i))
            else List.init 64 (fun i -> grb rgb.(((i lsr 4) land 1) * 8 + (i land 7))) in
          define n (GRom { sname = n; label = "t_pal_" ^ n; sty = Rom (U8, 64); owner = ""; init = None;
                            rom = List.map (fun b -> VInt b) entries }) line
        end else
        define n (GRom { sname = n; label = "t_pal_" ^ n; sty = Rom (U8, 32); owner = ""; init = None;
                          rom = List.map (fun b -> VInt b) (pal_bytes p3) }) line
      | Asset ("image", n, kind, path, opts) when String.starts_with ~prefix:"zx" !build_target ->
        (* the Spectrum (LIBRARY L9, D20): each cell as its bitmap (rows of
           w / 8 bytes), its mask (1: transparent, the background kept by
           blit_t) and its attributes (a cell of 8x8 an ink, its commonest
           colour, and a paper, the next or black; a third colour drawn as
           the ink), for a Canvas's blit and blit_t *)
        if kind <> "png" then err line "image %s = png \"FILE\" cells (w, h)" n;
        let opt k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
        List.iter (fun (k, _) -> if not (List.mem k [ "cells"; "palette"; "count" ]) then err line "image … %s?" k) opts;
        let im = try Pic.read_png path (read_rel line path) with Pic.Error m -> err line "%s" m in
        let cw, ch = match opt "cells" with
          | Some e -> (match eval [] e with VList [ a; b ] -> int_of line a, int_of line b | _ -> err line "cells (w, h)")
          | None -> im.w, im.h in
        if cw < 8 || cw > 256 || cw mod 8 <> 0 || ch < 1 || ch > 192 then
          err line "image %s: cells of %d x %d (on the Spectrum w a multiple of 8, h 1..192)" n cw ch;
        let nx = im.w / cw and ny = im.h / ch in
        let count = match opt "count" with Some e -> int_of line (eval [] e) | None -> nx * ny in
        if count < 1 || count > nx * ny then err line "image %s: %d cells (the picture has %d)" n count (nx * ny);
        let colour x y = let i = y * im.w + x in if im.alpha.(i) < 128 then 0 else Pic.nearest im.rgb.(i) in
        let wb = cw / 8 and hb = (ch + 7) / 8 in
        let data = ref [] and offs = ref [] and size = ref 0 in
        for k = 0 to count - 1 do
          let sx = (k mod nx) * cw and sy = (k / nx) * ch in
          (* each 8x8 block's ink and paper *)
          let ink_paper = Array.init hb (fun by -> Array.init wb (fun bx ->
              let hist = Hashtbl.create 4 in
              for y = by * 8 to min ch (by * 8 + 8) - 1 do
                for x = bx * 8 to bx * 8 + 7 do
                  let c = colour (sx + x) (sy + y) in
                  if c <> 0 then Hashtbl.replace hist c (1 + try Hashtbl.find hist c with Not_found -> 0)
                done done;
              let cs = Hashtbl.fold (fun c k acc -> (k, c) :: acc) hist [] |> List.sort compare |> List.rev in
              (match cs with (_, i) :: (_, p) :: _ -> i, p | [ (_, i) ] -> i, (if i = 1 then 15 else 1) | [] -> 15, 1))) in
          let bits = ref [] and mask = ref [] in
          for y = 0 to ch - 1 do
            for bx = 0 to wb - 1 do
              let _, paper = ink_paper.(y / 8).(bx) in
              let b = ref 0 and m = ref 0 in
              for x = 0 to 7 do
                let c = colour (sx + bx * 8 + x) (sy + y) in
                b := (!b lsl 1) lor (if c <> 0 && c <> paper then 1 else 0);
                m := (!m lsl 1) lor (if c = 0 then 1 else 0)
              done;
              bits := !b :: !bits; mask := !m :: !mask
            done
          done;
          let attrs = List.concat_map (fun row -> Array.to_list (Array.map (fun (ink, paper) ->
              let zi = zx_colour ink and zp = zx_colour paper in
              let bright = if ink > 1 then zi land 8 else zp land 8 in
              (if bright <> 0 then 0x40 else 0) lor ((zp land 7) lsl 3) lor (zi land 7)) row)) (Array.to_list ink_paper) in
          let cell = List.rev !bits @ List.rev !mask @ attrs in
          offs := !size :: !offs; size := !size + List.length cell; data := List.rev_append cell !data
        done;
        let rom nm ty l = define (n ^ "." ^ nm) (GRom { sname = n ^ "." ^ nm; label = Printf.sprintf "t_%s_%s" n nm;
                                                        sty = Rom (ty, List.length l); owner = ""; init = None;
                                                        rom = List.map (fun b -> VInt b) l }) line in
        rom "data" U8 (List.rev !data); rom "cells" U16 (List.rev !offs);
        images := (n, { im_w = cw; im_h = ch; im_count = count; im_lines = ch; im_mode = 0; im_chunks = [];
                        im_page = hidden (n ^ "_page") U8; im_y = hidden (n ^ "_y") U8; im_bank = 0; im_names = [] }) :: !images
      | Asset ("image", n, kind, path, opts) ->
        if kind <> "png" then err line "image %s = png \"FILE\" cells (w, h) palette P" n;
        if !build_target <> "msx2" then err line "image %s: the MSX2's bitmap screens (this build is for %s)" n !build_target;
        let opt k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
        (* (names "a b …": a world's legend's cells, read by lib) *)
        List.iter (fun (k, _) -> if not (List.mem k [ "cells"; "palette"; "count"; "mode"; "opaque"; "raw"; "names" ]) then err line "image … %s?" k) opts;
        (* mode 8 (screen 8): a GRB332 byte a pixel, no palette (msxdsl's
           grb332: green and red the nearest of 8 levels, blue of 4; 0 the
           transparent colour, so black is 1 unless the picture is opaque) *)
        let mode = match opt "mode" with Some e -> int_of line (eval [] e) | None -> 5 in
        if mode <> 5 && mode <> 8 then err line "image %s: mode 5 or 8" n;
        let opaque = List.mem_assoc "opaque" opts in
        let pal = match opt "palette" with
          | Some { e = Name p; _ } when mode = 5 -> (match List.assoc_opt p !palettes with Some (_, rgb) -> rgb | None -> err line "%s is not a palette" p)
          | Some _ when mode = 8 -> err line "image %s: screen 8 has no palette" n
          | _ when mode = 8 -> [||]
          | _ -> err line "image … palette P" in
        let im = try Pic.read_png path (read_rel line path) with Pic.Error m -> err line "%s" m in
        let cw, ch = match opt "cells" with
          | Some e -> (match eval [] e with VList [ a; b ] -> int_of line a, int_of line b | _ -> err line "cells (w, h)")
          | None -> im.w, im.h in
        if cw < 2 || cw > 256 || cw mod 2 <> 0 || ch < 1 || ch > 256 then err line "image %s: cells of %d x %d (w even, 2..256)" n cw ch;
        let nx = im.w / cw and ny = im.h / ch in
        let count = match opt "count" with Some e -> int_of line (eval [] e) | None -> nx * ny in
        if count < 1 || count > nx * ny then err line "image %s: %d cells (the picture has %d)" n count (nx * ny);
        let per_row = 256 / cw in
        let lines = ((count + per_row - 1) / per_row) * ch in
        if lines > 256 then err line "image %s: %d lines, more than a page's 256" n lines;
        let to3 v = min 7 (max 0 ((v * 7 + 127) / 255)) and to8 v = (v * 255 + 3) / 7 in
        let grb332 c =
          let r, g, b = (c lsr 16) land 255, (c lsr 8) land 255, c land 255 in
          let bb = ref 0 in
          List.iteri (fun k lv -> if abs (to8 lv - b) < abs (to8 (List.nth [ 0; 2; 4; 7 ] !bb) - b) then bb := k) [ 0; 2; 4; 7 ];
          let v = (to3 g lsl 5) lor (to3 r lsl 2) lor !bb in
          if opaque then v else max v 1 in
        (* a pixel's colour: transparent 0, else the palette's nearest *)
        let colour i =
          if mode = 8 then (if im.alpha.(i) < 128 && not opaque then 0 else grb332 im.rgb.(i))
          else if im.alpha.(i) < 128 then 0
          else
            let c = im.rgb.(i) in
            let r, g, b = (c lsr 16) land 255, (c lsr 8) land 255, c land 255 in
            let best = ref 0 and bd = ref max_int in
            Array.iteri (fun k pc ->
                let dr = r - (pc lsr 16) land 255 and dg = g - (pc lsr 8) land 255 and db = b - pc land 255 in
                let d = dr * dr + dg * dg + db * db in
                if d < !bd then (bd := d; best := k)) pal;
            !best in
        let page = Array.make_matrix lines 256 0 in
        let cx = ref [] and cy = ref [] in
        for k = 0 to count - 1 do
          let sx = (k mod nx) * cw and sy = (k / nx) * ch in
          let dx = (k mod per_row) * cw and dy = (k / per_row) * ch in
          cx := dx :: !cx; cy := dy :: !cy;
          for y = 0 to ch - 1 do for x = 0 to cw - 1 do
              page.(dy + y).(dx + x) <- colour ((sy + y) * im.w + sx + x)
            done done
        done;
        (* the lines in RLE runs of 128 bytes (screen 5's line; screen 8's in two
           halves), the loader's chunks of at most 254 of them; raw (msxdsl's
           compress=None): a half-line one literal token, 129 bytes of ROM for
           128 but faster to load (otir, 21 T a byte, against a run's 25 T and
           ~80 T a token) *)
        let raw = List.mem_assoc "raw" opts in
        let enc l = if raw then 127 :: Array.to_list l else rle_line l in
        let halves = List.concat_map (fun row ->
            if mode = 8 then [ enc (Array.sub row 0 128); enc (Array.sub row 128 128) ]
            else [ enc (Array.init 128 (fun i -> (row.(2 * i) lsl 4) lor row.(2 * i + 1))) ]) (Array.to_list page) in
        let rom nm l = define (n ^ "." ^ nm) (GRom { sname = n ^ "." ^ nm; label = Printf.sprintf "t_%s_%s" n nm;
                                                     sty = Rom (U8, List.length l); owner = ""; init = None;
                                                     rom = List.map (fun b -> VInt b) l }) line in
        (* in a MegaROM a sheet's lines go to a bank (the first with room);
           a sheet over 16 KB in parts of whole half-lines, a bank each
           (msxdsl's Images span banks too) *)
        let parts =
          if !megarom = 0 then [ halves ]
          else begin
            let rec cut acc cur sz = function
              | [] -> List.rev (if cur = [] then acc else List.rev cur :: acc)
              | h :: r ->
                let l = List.length h in
                if sz + l > 16384 && cur <> [] then cut (List.rev cur :: acc) [ h ] l r
                else cut acc (h :: cur) (sz + l) r in
            cut [] [] 0 halves
          end in
        let bank_for size =
          let nb = !megarom / 16 in
          let rec find b =
            if b >= nb then err line "image %s: no bank with %d bytes free (megarom %d)" n size !megarom
            else if List.mem b !reserved_banks then find (b + 1)
            else let used = try List.assoc b !bank_fill with Not_found -> 0 in
              if used + size <= 16384 then (bank_fill := (b, used + size) :: List.remove_assoc b !bank_fill; b) else find (b + 1) in
          find 2 in
        let first_line = ref 0 in
        let chunks = List.concat (List.mapi (fun pi part ->
            let nm = if pi = 0 then "data" else Printf.sprintf "data%d" pi in
            let data = List.concat part in
            rom nm data;
            let label = Printf.sprintf "t_%s_%s" n nm in
            let bank = if !megarom = 0 then 0 else begin
                let b = bank_for (List.length data) in banked := (b, label) :: !banked; b end in
            let rec go k off acc = function
              | [] -> List.rev acc
              | l -> let c = List.filteri (fun i _ -> i < 254) l and rest = List.filteri (fun i _ -> i >= 254) l in
                go (k + List.length c) (off + List.length (List.concat c)) ((k, List.length c, off, label, bank) :: acc) rest in
            let cs = go !first_line 0 [] part in
            first_line := !first_line + List.length part;
            cs) parts) in
        rom "cx" (List.rev !cx); rom "cy" (List.rev !cy);
        let bank = match chunks with (_, _, _, _, b) :: _ -> b | [] -> 0 in
        images := (n, { im_w = cw; im_h = ch; im_count = count; im_lines = lines; im_mode = mode; im_chunks = chunks;
                        im_page = hidden (n ^ "_page") U8; im_y = hidden (n ^ "_y") U8; im_bank = bank;
                        im_names = (match opt "names" with
                            | Some { e = Str s; _ } -> List.filter (( <> ) "") (String.split_on_char ' ' s)
                            | Some _ -> err line "image … names \"a b …\"" | None -> []) }) :: !images
      | Asset (kw, _, _, _, _) -> err line "%s: not yet" kw
      | Font f ->
        if !game_font <> None then err line "a second font (a scene may have its own: font T in its body)";
        game_font := Some f
      | Tiles (n, kind, path, opts) ->
        if List.mem_assoc n !tilesets then err line "a second tiles %s" n;
        (* bank N: its tables in MegaROM bank N (read there: a road's) *)
        let tbank = match List.assoc_opt "bank" opts with
          | Some (Some e) -> let b = int_of line (eval [] e) in
            if !megarom = 0 then err line "tiles %s … bank %d: a MegaROM's" n b;
            check_bank line ("tiles " ^ n) b; Some b
          | Some None -> err line "tiles … bank N"
          | None -> None in
        let opts = List.remove_assoc "bank" opts in
        (* data N (the 128K's): its tables in data bank N, the home spared *)
        (match List.assoc_opt "data" opts with
         | Some (Some e) ->
           let b = int_of line (eval [] e) in
           (* (the MSX: its tables in the home, page 1, seen from every
              bank: data N the 128K's, mynos-4zav.77) *)
           if String.starts_with ~prefix:"msx" !build_target then ()
           else begin
           if !build_target <> "zx128" then err line "tiles %s … data %d: the 128K's" n b;
           if not (List.mem b [ 1; 3; 6 ]) then err line "tiles %s … data %d: the 128K's data banks are 1, 3, 6" n b;
           tile_data := (n, b) :: !tile_data
           end
         | Some None -> err line "tiles … data N"
         | None -> ());
        let opts = List.remove_assoc "data" opts in
        (* shift T size (w, h) step s (a cells actor's smooth y, LIBRARY
           L22): T's frames of w x h tiles moved down 0, s, 2s … pixels,
           each w x (h + 1) tiles, the same tiles once; its table T.cells:
           w, the rows, a block's bytes (2), then the blocks' tile numbers;
           at T's own numbers (T itself never loaded) *)
        let shift = if kind <> "shift" then None else begin
            let src = match List.assoc_opt path !tilesets with
              | Some t -> t | None -> err line "tiles %s = shift %s: no tiles %s declared before" n path path in
            let w, h = match List.assoc_opt "size" opts with
              | Some (Some { e = List [ a; b ]; _ }) -> int_of line (eval [] a), int_of line (eval [] b)
              | _ -> err line "shift T size (w, h) step s" in
            let st = match List.assoc_opt "step" opts with Some (Some e) -> int_of line (eval [] e) | _ -> 2 in
            if not (List.mem st [ 1; 2; 4; 8 ]) then err line "shift … step %d: 1, 2, 4 or 8 pixels" st;
            if w < 1 || h < 1 || w > 32 || h > 23 then err line "shift … size (%d, %d): up to 32 x 23 cells" w h;
            let nt = List.length src.ts_pat / 8 in
            if nt mod (w * h) <> 0 then err line "tiles %s = shift %s: %d tiles, not frames of %d x %d" n path nt w h;
            let pat = Array.of_list src.ts_pat and col = Array.of_list src.ts_col in
            let index = Hashtbl.create 64 and tl = ref [] and nu = ref 0 and blocks = ref [] in
            for f = 0 to nt / (w * h) - 1 do
              for k = 0 to 8 / st - 1 do
                for j = 0 to h do
                  for i = 0 to w - 1 do
                    let rows = List.init 8 (fun y ->
                        let yy = j * 8 + y - k * st in
                        if yy < 0 || yy >= 8 * h then (0, 0)
                        else let t = f * w * h + (yy / 8) * w + i in (pat.(t * 8 + yy mod 8), col.(t * 8 + yy mod 8))) in
                    let id = match Hashtbl.find_opt index rows with
                      | Some id -> id
                      | None -> let id = !nu in Hashtbl.replace index rows id; tl := rows :: !tl; incr nu; id in
                    blocks := id :: !blocks
                  done
                done
              done
            done;
            let tiles = List.rev !tl in
            Some ({ src with ts_names = []; ts_pat = List.concat_map (List.map fst) tiles; ts_col = List.concat_map (List.map snd) tiles;
                             ts_map = []; ts_w = w; ts_h = h + 1; ts_flags = None; ts_block = 1 },
                  w, h + 1, List.rev !blocks, src.ts_base)
          end in
        let ts = match shift with Some (t, _, _, _, _) -> t | None -> load_tiles line kind path opts in
        let count = List.length ts.ts_pat / 8 in
        (* at N, or after the tiles declared before (128 the first) *)
        let base = match List.assoc_opt "at" opts, shift with
          | Some (Some e), _ -> int_of line (eval [] e)
          | _, Some (_, _, _, _, b) ->
            (* (tiles placed with at N, and other shifted sheets, share
               their numbers on purpose: loaded when they are drawn) *)
            List.iter (fun (m, t) -> if m <> path && not (List.mem m !tiles_at) && t.ts_base + List.length t.ts_pat / 8 > b && b + count > t.ts_base then
                          err line "tiles %s = shift %s: its %d tiles from %d meet tiles %s (put %s after the others)" n path count b m path) !tilesets;
            b
          | _ -> List.fold_left (fun m (_, t) -> max m (t.ts_base + List.length t.ts_pat / 8)) tile_base !tilesets in
        if base < 0 || base + count > 256 then err line "tiles %s: %d tiles from %d pass 255" n count base;
        let ts = { ts with ts_base = base } in
        let rom nm l = define (n ^ "." ^ nm) (GRom { sname = n ^ "." ^ nm; label = Printf.sprintf "t_%s_%s" n nm;
                                                     sty = Rom (U8, List.length l); owner = ""; init = None;
                                                     rom = List.map (fun b -> VInt b) l }) line in
        rom "pat" ts.ts_pat; rom "col" ts.ts_col; rom "map" (List.map (fun i -> base + i) ts.ts_map);
        (match shift with
         | Some (_, w, rows, blocks, _) ->
           rom "cells" ([ w; rows; (w * rows) land 0xFF; (w * rows) lsr 8 ] @ List.map (fun i -> base + i) blocks)
         | None -> ());
        (match tbank with
         | Some b -> List.iter (fun nm -> let l = Printf.sprintf "t_%s_%s" n nm in
                                  banked := (b, l) :: !banked; tile_tables := (l, b) :: !tile_tables) [ "pat"; "col"; "map" ]
         | None -> ());
        if List.mem_assoc "at" opts || shift <> None then tiles_at := n :: !tiles_at;
        tilesets := (n, ts) :: !tilesets;
        (* data N: its tables now, in their bank (the isometric pictures
           placed after, around them) *)
        (match List.assoc_opt n !tile_data with
         | Some b when String.starts_with ~prefix:"zx" !build_target ->
           let pats, attrs = zx_tiles ts in
           List.iter (fun (nm, l) ->
               let g = n ^ "." ^ nm and label = Printf.sprintf "t_%s_%s" n nm in
               Hashtbl.replace globals g (GRom { sname = g; label; sty = Rom (U8, List.length l); owner = ""; init = None;
                                                 rom = List.map (fun v -> VInt v) l }, line);
               banked := (b, label) :: !banked) [ "zpat", pats; "zattr", attrs ]
         | _ -> ())
      | World w when w.wkind = "iso" -> iso_decls := (w, line) :: !iso_decls
      | World w -> world_decls := (w, line) :: !world_decls
      | Map w -> map_decls := (w, line) :: !map_decls
      | Object (n, "Canvas", _, opts) when String.starts_with ~prefix:"zx" !build_target ->
        (* the Spectrum (D20): pages 5 and 7 (the 128K, double-buffered: bank 7
           kept at 0xC000), or 5 alone (pages 1, the 48K's) *)
        if !canvas <> None then err line "one Canvas a game";
        List.iter (fun (k, _) -> if k <> "pages" then err line "Canvas(pages 1|2) on the Spectrum: not %s" k) opts;
        let pages = match List.assoc_opt "pages" opts with
          | Some (Some e) -> int_of line (eval [] e) | _ -> if !build_target = "zx128" then 2 else 1 in
        if pages <> 1 && pages <> 2 then err line "Canvas: pages 1 or 2";
        if pages = 2 && !build_target <> "zx128" then err line "Canvas(pages 2): the 128K's (screens 5 and 7)";
        if !worlds <> [] || !scrollers <> [] then err line "Canvas on the Spectrum with a world or a scroller: not yet";
        if pages = 2 then bank7 := true;
        zx_canvas_pages := pages;
        zc_front.init <- Some (VInt 5); zc_back.init <- Some (VInt (if pages = 2 then 7 else 5)); zc_posted.init <- Some (VInt 0);
        canvas := Some (n, 192)
      | Object (n, "Canvas", _, opts) ->
        (* Canvas(page P, lines L): pages P and P + 1, double-buffered *)
        if !build_target <> "msx2" then err line "Canvas: the MSX2's bitmap pages (this build is for %s)" !build_target;
        if !canvas <> None then err line "one Canvas a game";
        let num k d = match List.assoc_opt k opts with Some (Some e) -> int_of line (eval [] e) | _ -> d in
        List.iter (fun (k, _) -> if not (List.mem k [ "page"; "lines" ]) then err line "Canvas(page P, lines 212|192): not %s" k) opts;
        let p = num "page" 0 and lines = num "lines" 212 in
        if p < 0 || p > 2 then err line "Canvas: page 0 to 2 (the back page is page + 1)";
        if lines <> 212 && lines <> 192 then err line "Canvas: lines 212 or 192";
        zc_front.init <- Some (VInt p); zc_back.init <- Some (VInt (p + 1)); zc_posted.init <- Some (VInt 0);
        canvas := Some (n, lines)
      | Object (n, cls, m, opts) -> object_decls := (n, cls, m, opts, line) :: !object_decls
      | Block ("sprites", [ Syntax.TName ("clash" | "mono" | "masked" as m) ], _) -> sprite_mode := m
      | Block ("nomusic", _, _) -> no_music := true
      | Block ("flow", toks, _) ->
        if !flow <> None then err line "one flow";
        let rec names = function
          | [ Syntax.TName n ] -> [ n ]
          | Syntax.TName n :: Syntax.TOp "->" :: r -> n :: names r
          | _ -> err line "flow A -> B -> … [-> A]" in
        let ns = names toks in
        let closes = List.length ns > 1 && List.hd ns = List.nth ns (List.length ns - 1) in
        let open_part = if closes then List.filteri (fun i _ -> i < List.length ns - 1) ns else ns in
        List.iteri (fun i n -> if List.exists (( = ) n) (List.filteri (fun j _ -> j < i) open_part) then
                       err line "flow: %s twice (only the first may close the ring)" n) open_part;
        flow := Some (open_part, closes, line)
      | Block ("controls", [], lines) -> Controls.declare !build_target lines
      | Block ("controls", _, _) -> err line "controls: takes nothing before its ':'"
      | Block ("sprites", _, _) -> err line "sprites clash, sprites mono or sprites masked"
      | Block (k, _, _) -> err line "%s: the library did not read it" k
      | When _ -> err line "when: the library did not read it"
      | Use _ -> ()                               (* zt read its files *)
      | Song _ when !no_music -> ()
      | Song (n, parts, _) when is_zx48 () && (List.mem_assoc 'p' parts) ->
        err line "song %s: a PT3 module needs the AY: the 48K plays MML songs on its beeper (or music none on zx48)" n
      | Song (n, _, opts) when is_zx48 () && List.mem_assoc "scc" opts -> err line "song %s: the 48K has no SCC" n
      | Song (n, [ ('p', f) ], opts) ->
        (* a PT3 module, played from ROM as it is (msxdsl's Music.from_pt3):
           its version (3.x, byte 13) and tone table (byte 99) choose the
           tables the player takes *)
        List.iter (fun (k, _) -> if k <> "once" && k <> "bank" then err line "song … pt3 … %s: not yet" k) opts;
        let data = read_rel line f in
        if String.length data < 100 || String.sub data 0 13 <> "ProTracker 3." then err line "%s: not a PT3 module" f;
        let ver = match data.[13] with '0' .. '9' as c -> Char.code c - 48 | _ -> 6 in
        let table = Char.code data.[99] land 3 in
        let nt = Mml.pt3_note_table table ver and vt = Mml.pt3_volume_table ver in
        let tbl name t bytes =
          if not (Hashtbl.mem globals name) then
            Hashtbl.replace globals name (GRom { sname = name; label = "t_" ^ name; sty = Rom (t, List.length bytes); owner = "";
                                                 init = None; rom = List.map (fun b -> VInt b) bytes }, line) in
        let ntn = Printf.sprintf "__pt3_nt%d_%d" table (if ver < 4 then 0 else 1) and vtn = Printf.sprintf "__pt3_vt%d" (if ver >= 5 then 1 else 0) in
        tbl ntn U16 nt; tbl vtn U8 vt;
        let s = { sname = n; label = "t_" ^ n; sty = Rom (U8, String.length data); owner = ""; init = None;
                  rom = List.init (String.length data) (fun i -> VInt (Char.code data.[i])) } in
        define n (GRom s) line;
        let grom x = match Hashtbl.find globals x with GRom s, _ -> s | _ -> assert false in
        to_audio line n opts [ s; grom ntn; grom vtn ];
        songs := n :: !songs;
        pt3s := (n, ("t_" ^ ntn, "t_" ^ vtn, ver lor (if List.mem_assoc "once" opts then 0 else 0x80))) :: !pt3s
      | Wave (n, shape, opts) ->
        (* an SCC waveform: 32 samples (-128..127) or a shape's name *)
        List.iter (fun (k, _) -> if k <> "decay" then err line "wave %s … %s: wave W = SAMPLES [decay N]" n k) opts;
        let decay = match List.assoc_opt "decay" opts with
          | Some (Some e) -> let d = int_of line (eval [] e) in
            if d < 0 || d > 255 then err line "wave %s decay %d: 0..255 (frames a volume step)" n d; d
          | _ -> 0 in
        let pi = 4. *. atan 1. in
        let samples = match shape.e with
          | Name "saw" -> List.init 32 (fun i -> i * 8 - 128)
          | Name "square" -> List.init 32 (fun i -> if i < 16 then 112 else -112)
          | Name "pulse" -> List.init 32 (fun i -> if i < 8 then 112 else -112)
          | Name "narrow" -> List.init 32 (fun i -> if i < 4 then 112 else -112)
          | Name "triangle" -> List.init 32 (fun i -> if i < 16 then i * 16 - 128 else 383 - i * 16)
          | Name "sine" -> List.init 32 (fun i -> Mml.fround (120. *. sin (2. *. pi *. float i /. 32.)))
          | Name "organ" -> List.init 32 (fun i -> let x = 2. *. pi *. float i /. 32. in
                                           Mml.fround (64. *. sin x +. 40. *. sin (2. *. x) +. 24. *. sin (3. *. x)))
          | Name w when not (List.mem_assoc w (List.map (fun (a, _, _) -> a, ()) !waves)) ->
            err line "wave %s = %s: 32 samples, or saw, square, pulse, narrow, triangle, sine, organ" n w
          | Name w -> let _, l, _ = List.find (fun (a, _, _) -> a = w) !waves in l
          | _ ->
            let l = List.map (fun v -> match v with VInt i -> i | _ -> err line "wave %s: numbers" n) (match eval [] shape with VList l -> l | _ -> err line "wave %s = [32 samples] or a shape's name" n) in
            if List.length l <> 32 then err line "wave %s: %d samples, 32 wanted" n (List.length l);
            List.iter (fun v -> if v < -128 || v > 127 then err line "wave %s: a sample %d out of -128..127" n v) l;
            l in
        if List.exists (fun (a, _, _) -> a = n) !waves then err line "wave %s: twice" n;
        waves := !waves @ [ (n, samples, decay) ]
      | Song (n, parts, opts) when List.mem_assoc "scc" opts ->
        (* the SCC's five channels (runtime/scc.asm): a Konami SCC cartridge's *)
        let opt k = List.assoc_opt k opts in
        List.iter (fun (k, _) -> if not (List.mem k [ "once"; "volume"; "scc"; "bank" ]) then err line "song … scc … %s: not yet" k) opts;
        if not !scc then err line "song %s = scc: the SCC is a Konami SCC cartridge's (game … megarom N scc)" n;
        let volume = match opt "volume" with Some (Some e) -> Some (int_of line (eval [] e)) | _ -> None in
        let channels, loop = match List.assoc_opt 'f' parts with
          | Some f ->
            let path = if Filename.is_relative f then Filename.concat (Filename.dirname !Syntax.file) f else f in
            let text = try In_channel.with_open_bin path In_channel.input_all
              with Sys_error _ -> err line "song %s: %s: no such file" n f in
            let chans, hloop = try Mml.parse_file ~scc:true f text with Mml.Error m -> err line "%s" m in
            chans, (if opt "once" <> None then false else Option.value hloop ~default:true)
          | None ->
            let ch c = match List.assoc_opt c parts with Some t -> t | None -> "" in
            [ ch 'a'; ch 'b'; ch 'c'; ch 'd'; ch 'e' ], opt "once" = None in
        let bytes, _ = try Mml.compile_song ~scc:true ~loop ?volume channels
          with Mml.Error m -> err line "%s: %s" n m in
        let s = { sname = n; label = "t_" ^ n; sty = Rom (U8, List.length bytes); owner = ""; init = None;
                  rom = List.map (fun b -> VInt b) bytes } in
        define n (GRom s) line;
        to_audio line n opts [ s ];
        songs := n :: !songs;
        scc_songs := n :: !scc_songs
      | Song (n, parts, opts) ->
        let opt k = List.assoc_opt k opts in
        List.iter (fun (k, _) -> if not (List.mem k [ "once"; "volume"; "bank"; "packed" ]) then err line "song … %s: not yet" k) opts;
        let volume = match opt "volume" with Some (Some e) -> Some (int_of line (eval [] e)) | _ -> None in
        let channels, loop = match List.assoc_opt 'f' parts with
          | Some f ->
            let path = if Filename.is_relative f then Filename.concat (Filename.dirname !Syntax.file) f else f in
            let text = try In_channel.with_open_bin path In_channel.input_all
              with Sys_error _ -> err line "song %s: %s: no such file" n f in
            let chans, hloop = try Mml.parse_file f text with Mml.Error m -> err line "%s" m in
            chans, (if opt "once" <> None then false else Option.value hloop ~default:true)
          | None ->
            let ch c = match List.assoc_opt c parts with Some t -> t | None -> "" in
            Mml.file_echo := None;
            [ ch 'a'; ch 'b'; ch 'c' ], opt "once" = None in
        let echo = !Mml.file_echo in
        (* the 48K: two voices on the beeper, 125 T-states a turn of its
           player (zx.asm's zbs_halt) *)
        let bytes = if is_zx48 () then
            (try Mml.beeper_song ~loop ~loop_rate:(3_500_000. /. 125.) channels with Mml.Error m -> err line "%s: %s" n m)
          else fst (try Mml.compile_song ~loop ?volume ?echo channels with Mml.Error m -> err line "%s: %s" n m) in
        (* packed (the 128K's): ZX0, unpacked as it begins; elsewhere as it is *)
        let bytes = if opt "packed" <> None && !build_target = "zx128" then begin
            song_buf := max !song_buf (List.length bytes);
            packed_songs := n :: !packed_songs;
            List.map Char.code (List.of_seq (String.to_seq (Zx0.compress (String.of_seq (List.to_seq (List.map Char.chr bytes))))))
          end else bytes in
        let s = { sname = n; label = "t_" ^ n; sty = Rom (U8, List.length bytes); owner = ""; init = None;
                  rom = List.map (fun b -> VInt b) bytes } in
        define n (GRom s) line;
        if is_zx48 () then beeper_songs := n :: !beeper_songs else to_audio line n opts [ s ];
        songs := n :: !songs
      | Sfx (n, opts) when List.mem_assoc "afb" opts ->
        (* an ayFX bank (msxdsl's Sfx.from_afb): each effect a table,
           n.name, played by the ayFX player *)
        let f = match List.assoc "afb" opts with Some { e = Str f; _ } -> f | _ -> assert false in
        let path = if Filename.is_relative f then Filename.concat (Filename.dirname !Syntax.file) f else f in
        let data = try In_channel.with_open_bin path In_channel.input_all
          with Sys_error _ -> err line "sfx %s: %s: no such file" n f in
        let bank = try Mml.parse_afb data with Mml.Error m -> err line "%s: %s" f m in
        let names = match List.assoc_opt "names" opts with
          | Some (Some { e = Str s; _ }) ->
            let l = List.filter (( <> ) "") (String.split_on_char ' ' s) in
            if List.length l > List.length bank then err line "%s has %d effects, names gives %d" f (List.length bank) (List.length l);
            List.mapi (fun i x -> Some x, snd (List.nth bank i)) l
          | _ -> List.map (fun (nm, b) -> nm, b) bank in
        List.iter (fun (nm, bytes) ->
            match nm with
            | None -> ()
            | Some nm ->
              let full = n ^ "." ^ nm in
              let s = { sname = full; label = Printf.sprintf "t_%s_%s" n (String.map (fun c -> if c = ' ' || c = '-' then '_' else c) nm);
                        sty = Rom (U8, List.length bytes); owner = ""; init = None; rom = List.map (fun b -> VInt b) bytes } in
              (* the 48K has no AY: the effect's derived beep (SPEC §B3) *)
              if is_zx48 () then begin
                let b = Mml.beep_of_afx bytes in
                define full (GRom { s with sty = Rom (U8, List.length b); rom = List.map (fun v -> VInt v) b }) line;
                sfxs := full :: !sfxs; beeps := full :: !beeps
              end else begin
                define full (GRom s) line;
                to_audio line full opts [ s ];
                sfxs := full :: !sfxs; afxs := full :: !afxs
              end) names
      | Sfx (n, opts) when List.mem_assoc "from" opts ->
        (* sfx N = S from K (mynos-4zav.53): S from its step K to its end,
           in S's own bytes: its label K steps into S's table, the byte
           before that step (the step before's last: an AY period's high
           byte, a beep's word's) read as N's flags byte, so it must say
           what S's says (bit 0, noise) *)
        let src = match List.assoc_opt "from" opts with Some (Some { e = Name s; _ }) -> s | _ -> assert false in
        if List.mem src !afxs then err line "sfx %s = %s from K: an ayFX bank's effect (its steps not of one size)" n src;
        if not (List.mem src !sfxs) then err line "sfx %s = %s from K: no sfx %s before it" n src src;
        let s = match Hashtbl.find_opt globals src with Some (GRom s, _) -> s | _ -> err line "%s is not an sfx" src in
        if String.contains s.label '+' then err line "sfx %s = %s from K: %s is itself part of another" n src src;
        (match s.rom with VInt f :: _ when f land 2 <> 0 -> err line "sfx %s = %s from K: %s mixes tone and noise (its steps' bytes not read as flags)" n src src | _ -> ());
        let k = match List.assoc_opt "step" opts with Some (Some e) -> int_of line (eval [] e) | _ -> assert false in
        let bytes = List.map (function VInt b -> b | _ -> 0) s.rom in
        let beep = List.mem src !beeps in
        let size = if beep then 4 else 3 in
        let steps = (List.length bytes - (if beep then 3 else 2)) / size in
        let can k = k >= 1 && k < steps && List.nth bytes (size * k) land 1 = List.hd bytes land 1 in
        if not (can k) then begin
          let ks = List.filter can (List.init steps Fun.id) in
          err line "sfx %s = %s from %d: %s can start at %s" n src k src
            (if ks = [] then "none of its steps" else String.concat ", " (List.map string_of_int ks))
        end;
        let off = size * k in
        define n (GRom { sname = n; label = Printf.sprintf "%s+%d" s.label off; sty = Rom (U8, List.length bytes - off);
                         owner = ""; init = None; rom = [] }) line;
        sfxs := n :: !sfxs;
        if beep then beeps := n :: !beeps
      | Sfx (n, opts) when List.mem_assoc "beep" opts || is_zx48 () ->
        (* the beeper: a beep, or a tone's derived beep on the 48K *)
        let opt k = List.assoc_opt k opts in
        let ints k = match opt k with
          | Some (Some e) -> (match eval [] e with VList l -> List.map (int_of line) l | v -> [ int_of line v ])
          | _ -> [] in
        let one k d = match ints k with [ v ] -> v | _ -> d in
        if not (String.starts_with ~prefix:"zx" !build_target) then err line "sfx %s = beep: the ZX Spectrum's beeper (put it under when zx48:)" n;
        let bytes =
          if List.mem_assoc "beep" opts then begin
            List.iter (fun (k, _) -> if not (List.mem k [ "beep"; "hz"; "noise"; "frames"; "ms"; "bank" ]) then
                          err line "sfx … = beep … %s?" k) opts;
            let noise = opt "noise" <> None in
            let steps = if noise then List.init (one "frames" 8) (fun i -> Some (1500 + 300 * (i land 3)))
              else List.map (fun h -> Some h) (ints "hz") in
            Mml.beep ~noise ~ms:(one "ms" 3) steps
          end else begin
            List.iter (fun (k, _) ->
                if String.starts_with ~prefix:"kind " k then err line "sfx %s = %s: not on this machine" n (String.sub k 5 (String.length k - 5));
                if not (List.mem k [ "volume"; "period"; "noise"; "bank" ]) then err line "sfx … %s: not yet" k) opts;
            (match opt "noise" with Some (Some _) -> err line "sfx %s … noise [ … ]: tone and noise mixed, not on the beeper" n | _ -> ());
            Mml.beep_of_tone ~noise:(opt "noise" <> None) (ints "volume") (ints "period")
          end in
        let s = { sname = n; label = "t_" ^ n; sty = Rom (U8, List.length bytes); owner = ""; init = None;
                  rom = List.map (fun b -> VInt b) bytes } in
        define n (GRom s) line;
        sfxs := n :: !sfxs; beeps := n :: !beeps
      | Sfx (n, opts) ->
        let opt k = List.assoc_opt k opts in
        List.iter (fun (k, _) ->
            if String.starts_with ~prefix:"kind " k then err line "sfx %s = %s: not on this machine" n (String.sub k 5 (String.length k - 5));
            if not (List.mem k [ "volume"; "period"; "noise"; "bank"; "repeat" ]) then err line "sfx … %s: not yet" k) opts;
        let ints k = match opt k with
          | Some (Some e) -> (match eval [] e with VList l -> List.map (int_of line) l | v -> [ int_of line v ])
          | _ -> [] in
        (* a tone's periods for this machine's AY (noise periods as they are) *)
        let mixed = (match opt "noise" with Some (Some _) -> true | _ -> false) in
        let periods = if opt "noise" <> None && not mixed then ints "period"
          else List.map (fun p -> if mixed && p = 0 then 0 else Mml.rescale p) (ints "period") in
        (* repeat N (mynos-4zav.53): played N times, its bytes once (the
           flags byte's bits 6-7: the times it plays again) *)
        let times = match ints "repeat" with [] -> 1 | [ t ] -> t | _ -> err line "sfx %s … repeat N: one number" n in
        if times < 1 || times > 4 then err line "sfx %s … repeat %d: 1 to 4 times" n times;
        if times > 1 && !build_target = "zx48" then err line "sfx %s … repeat: on the 128K and the MSX" n;
        if times > 1 then uses_repeat := true;
        if mixed && !build_target = "zx48" then err line "sfx %s … noise [ … ]: tone and noise mixed, on the 128K and the MSX" n;
        if mixed then uses_mixed := true;
        let bytes = try (if mixed then Mml.sfx_mixed (ints "volume") periods (ints "noise")
                         else Mml.sfx ~noise:(opt "noise" <> None) (ints "volume") periods)
          with Mml.Error m -> err line "%s: %s" n m in
        let bytes = match bytes with f :: r -> (f lor ((times - 1) lsl 6)) :: r | [] -> [] in
        let s = { sname = n; label = "t_" ^ n; sty = Rom (U8, List.length bytes); owner = ""; init = None;
                  rom = List.map (fun b -> VInt b) bytes } in
        define n (GRom s) line;
        to_audio line n opts [ s ];
        sfxs := n :: !sfxs
      | Main _ -> mains := d :: !mains
      | Cheat _ -> ()                             (* (below, the variables known) *)
      | On (ev, _, _) -> if ev <> "vblank" then err line "on %s: only on vblank so far" ev; handlers := d :: !handlers)
    (* (an sfx … from K last: its effect may be a used file's, read after
       the program's own declarations) *)
    (let from (d : Syntax.decl) = match d.d with Sfx (_, o) -> List.mem_assoc "from" o | _ -> false in
     List.filter (fun d -> not (from d)) decls @ List.filter from decls);
  if !title = "" then err 1 "the game line is missing: game \"Name\" for msx1";
  (match !mains with
   | [] -> if not (List.exists (function { Syntax.d = Scene _; _ } -> true | _ -> false) decls) then err 1 "main: is missing (or a scene)"
   | [ _ ] -> () | _ :: d :: _ -> err d.dline "a second main");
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
           (* a table of strings: their labels (dw) *)
           let items = if et = Str then List.map (function
               | VStr t -> VStr (string_label t)
               | x -> err d.dline "%s is not a string" (show_value x)) items
             else (List.iter (fun x -> ignore (raw_of d.dline et x)) items; items) in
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
      | Var (n, _, None, _) -> ignore n
      | Cheat (title, sets) ->
        let line = d.dline in
        if title = "" || String.length title > 40 then err line "a cheat's name: 1 to 40 letters (a line of the poke screen)";
        if List.mem_assoc title !cheats then err line "a second cheat \"%s\"" title;
        let pokes = List.map (fun (n, e) ->
            match Hashtbl.find_opt globals n with
            | Some (GVar s, _) when is_int s.sty ->
              (match e with
               | None ->
                 if size s.sty <> 1 then err line "%s = ask: a byte's (u8, i8, bool), not a %s's" n (show_ty s.sty);
                 (s.label, 1, None)
               | Some e -> (s.label, size s.sty, Some (raw_of line s.sty (eval [] e))))
            | Some (GVar s, _) -> err line "cheat: %s is a %s: a number's variable (u8, i8, u16, i16, bool)" n (show_ty s.sty)
            | _ -> err line "cheat: %s is not a game's variable (var)" n) sets in
        cheats := !cheats @ [ (title, pokes) ]
      | _ -> ()) decls;
  List.iter (fun (d : Syntax.decl) ->
      match d.d with
      | Var (n, _, init, Some "game") ->
        (match Hashtbl.find globals n with
         | GVar s, _ -> per_game := (s, Option.map (eval []) init) :: !per_game
         | _ -> ())
      | Var (_, _, _, Some p) -> err d.dline "per %s: per game only, for now" p
      | _ -> ()) decls;
  (* the worlds: their data, their procedures (bodies below) *)
  List.iter (fun ((w : Syntax.world), line) ->
      if !worlds <> [] then err line "one world a game, for now";
      let wi = load_world line w in
      worlds := (w.wname, wi) :: !worlds;
      let mkp m = let p = new_proc (w.wname ^ "__" ^ m) ("p_" ^ w.wname ^ "__" ^ m) None line in
        Hashtbl.replace world_procs (w.wname ^ "." ^ m) p; helpers := p :: !helpers; p in
      ignore (mkp "start"); ignore (mkp "step"); ignore (mkp "animate"); ignore (mkp "edges"); ignore (mkp "late");
      let take = mkp "take" in
      take.params <- [ { sname = "cell"; label = Printf.sprintf "a_%s__take_cell" w.wname; sty = U16; owner = take.pname; init = None; rom = [] } ];
      let op = mkp "open" in
      op.params <- [ { sname = "cell"; label = Printf.sprintf "a_%s__open_cell" w.wname; sty = U16; owner = op.pname; init = None; rom = [] } ];
      let cc = mkp "clear_column" in
      cc.params <- [ { sname = "px"; label = Printf.sprintf "a_%s__cc_px" w.wname; sty = U8; owner = cc.pname; init = None; rom = [] };
                     { sname = "flag"; label = Printf.sprintf "a_%s__cc_flag" w.wname; sty = U8; owner = cc.pname; init = None; rom = [] } ];
      let sa = mkp "start_at" in
      sa.params <- List.map (fun n -> { sname = n; label = Printf.sprintf "a_%s__sa_%s" w.wname n; sty = U8; owner = sa.pname;
                                        init = None; rom = [] }) [ "rx"; "ry" ];
      let show = mkp "show" in
      show.params <- [ { sname = "hero"; label = Printf.sprintf "a_%s__show_hero" w.wname; sty = U8; owner = show.pname;
                         init = None; rom = [] } ]) (List.rev !world_decls);
  (* the isometric worlds (SPEC C14) *)
  List.iter (fun ((w : Syntax.world), line) ->
      if !iso_worlds <> [] || !worlds <> [] then err line "one world a game, for now";
      iso_worlds := (w.wname, load_iso line w) :: !iso_worlds) (List.rev !iso_decls);
  (* the objects (SPEC B5): Scroller cells over a map (LIBRARY L5) *)
  List.iter (fun (n, cls, m, opts, line) ->
      if cls <> "Scroller cells" && cls <> "Scroller hardware" && cls <> "Scroller smooth" then
        err line "object %s = %s: not yet (Scroller cells, smooth and hardware are)" n cls;
      let smooth = cls = "Scroller smooth" in
      if smooth && String.starts_with ~prefix:"zx" !build_target then
        err line "Scroller smooth: the MSX's (pre-shifted tile pairs in screen 2's patterns): Scroller cells, axis x, on the Spectrum";
      let hw = cls = "Scroller hardware" in
      if hw && !build_target <> "msx2" then
        err line "Scroller hardware: the MSX2's (R#23; this build is for %s): Scroller cells under when" !build_target;
      if Hashtbl.mem globals n || List.mem_assoc n !worlds then err line "%s is already defined" n;
      if !worlds <> [] then err line "a world and a scroller in one game: not yet";
      (match !scrollers with
       | [] -> ()
       | [ s ] when s.s_hw && hw -> ()
       | _ -> err line "one scroller a game, or two Scroller hardware, for now");
      (* a road (msxdsl's RoadScroller(row=make_row, hardware=True)): its
         rows made by a proc of the game into a buffer, a ring of 32 in RAM *)
      let road = match Hashtbl.find_opt globals m with
        | Some (GProc p, _) -> Some p | _ -> None in
      let ts, cells, h, flags, width, s_row = match road with
        | Some p ->
          if smooth then err line "Scroller smooth(%s, …): a road is a Scroller cells' or hardware's" m;
          if List.mem_assoc "axis" opts then err line "a road scrolls vertically (no axis)";
          let ts = match List.assoc_opt "tiles" opts with
            | Some (Some { Syntax.e = Name t; _ }) -> (match List.assoc_opt t !tilesets with
                | Some ts -> ts | None -> err line "%s is not tiles" t)
            | _ -> err line "Scroller hardware(%s, tiles T, length N, buf B, …)" m in
          let flags = Array.make 256 0 in
          (match ts.ts_flags with
           | Some fl -> Array.iteri (fun i v -> if ts.ts_base + i < 256 then flags.(ts.ts_base + i) <- v) fl
           | None -> ());
          let h = match List.assoc_opt "length" opts with
            | Some (Some e) -> int_of line (eval [] e) | _ -> err line "Scroller hardware(%s, …, length N)" m in
          let buf = match List.assoc_opt "buf" opts with
            | Some (Some { Syntax.e = Name b; _ }) -> (match Hashtbl.find_opt globals b with
                | Some (GVar v, _) when v.sty = Arr (U8, 32) -> v.label
                | _ -> err line "buf %s: a var %s: u8[32]" b b)
            | _ -> err line "Scroller hardware(%s, …, buf B)" m in
          let arg = match (Option.get p.decl).params with
            | [ a ] -> Printf.sprintf "a_%s_%s" p.pname a.pname
            | _ -> err line "%s: proc %s(y: u16), one argument" m m in
          let tn = match List.assoc_opt "tiles" opts with Some (Some { Syntax.e = Name t; _ }) -> t | _ -> "" in
          ts, [||], h, flags, 32, Some (p.pname, arg, buf, tn)
        | None ->
          let mw, ml = match List.find_opt (fun ((w : Syntax.world), _) -> w.wname = m) !map_decls with
            | Some x -> x | None -> err line "%s is not a map (map %s = txt \"FILE\" tiles T: …)" m m in
          let ts, cells, h, flags, width = load_map ml mw in
          ts, cells, h, flags, width, None in
      let steps = match List.assoc_opt "steps" opts with
        | Some (Some e) -> let v = int_of line (eval [] e) in
          if not (List.mem v [ 2; 4; 8 ]) then err line "steps %d: 2, 4 or 8" v; v
        | _ -> 4 in
      if not smooth && List.mem_assoc "steps" opts then err line "steps N: a Scroller smooth's";
      (* Scroller smooth (LIBRARY L6, msxdsl's Tilemap.smooth_scroll): the
         map becomes its pairs of neighbours, pattern 256 - steps * P + s * P + p is
         pair p shifted by s * 8 / steps pixels, the flags of a pair those
         of its left tile *)
      if not smooth && List.mem_assoc "parallax" opts then err line "parallax T / d: a Scroller smooth's";
      if not smooth && List.mem_assoc "stages" opts then err line "stages (M2, …): a Scroller smooth's";
      let stage_built = ref [] in
      let ts, cells, flags, width, smooth_info, far_info =
        if not smooth then ts, cells, flags, width, None, None
        else begin
          let fg_clash = match List.assoc_opt "clash" opts with
            | Some (Some { Syntax.e = Name "fg"; _ }) -> true
            | None -> false
            | _ -> err line "Scroller smooth … clash fg (a pair's third colour painted with the other's)" in
          (* parallax T / d (2, 4 or 8): the far tile T, at 1/d of the speed *)
          let far = match List.assoc_opt "parallax" opts with
            | None -> None
            | Some (Some e) ->
              let t, d = match e.e with
                | Name t -> t, 2
                | Binop ("/", { e = Name t; _ }, { e = Int d; _ }) -> t, d
                | _ -> err line "parallax T / d: a tile's name, and 2, 4 or 8" in
              let k = match d with 2 -> 1 | 4 -> 2 | 8 -> 3 | _ -> err line "parallax %s / %d: 2, 4 or 8" t d in
              (match List.find_index (( = ) t) ts.ts_names with
               | Some i -> Some (ts.ts_base + i, k)
               | None -> err line "parallax %s: no such tile (%s)" t (String.concat ", " ts.ts_names))
            | Some None -> err line "parallax T / d: the far tile" in
          (* stages (M2, …) (mynos-3rsx.53.1.6): maps as wide and high as
             this one, each its own pairs, as many (the most of any), the
             far tile's pair first: their data lie the same in their banks *)
          let stage_maps = match List.assoc_opt "stages" opts with
            | None -> []
            | Some (Some { Syntax.e = List l; _ }) -> List.map (function { Syntax.e = Name n; _ } -> n | _ -> err line "stages (M2, M3, …): maps") l
            | Some (Some { Syntax.e = Name n; _ }) -> [ n ]
            | _ -> err line "stages (M2, M3, …): maps" in
          let stage_loaded = List.map (fun sm ->
              let mw, ml = match List.find_opt ((fun ((w : Syntax.world), _) -> w.wname = sm)) !map_decls with
                | Some x -> x | None -> err line "stages … %s: not a map" sm in
              let sts, scells, sh, sflags, swidth = load_map ml mw in
              if sh <> h || swidth <> width then
                err line "stages … %s: %d x %d, the first map %d x %d (a stage's map is as large as the first's)" sm swidth sh width h;
              let sfar = match far with
                | None -> None
                | Some (_, k) -> (match List.assoc_opt "parallax" opts with
                    | Some (Some { e = (Name t | Binop ("/", { e = Name t; _ }, _)); _ }) ->
                      (match List.find_index (( = ) t) sts.ts_names with
                       | Some i -> Some (sts.ts_base + i, k)
                       | None -> err line "stages … %s: its tiles have no %s (the far tile)" sm t)
                    | _ -> None) in
              sts, scells, sflags, sfar) stage_maps in
          let np_of (ts, cells, flags, far) =
            let _, _, _, _, si, _ = smooth_map ~fg_clash ?far line ts cells h flags width steps in
            match si with Some (_, p) -> p | None -> 0 in
          let pad = if stage_loaded = [] then 0
            else List.fold_left (fun m x -> max m (np_of x)) (np_of (ts, cells, flags, far)) stage_loaded in
          let w0 = width in
          let ts, cells, flags, width, si, fi = smooth_map ~fg_clash ?far ~pad line ts cells h flags width steps in
          stage_built := List.map (fun (sts, scells, sflags, sfar) ->
              let a, b, c, _, _, f = smooth_map ~fg_clash ?far:sfar ~pad line sts scells h sflags w0 steps in
              (a, b, c, f)) stage_loaded;
          ts, cells, flags, width, si, fi
        end in
      if not smooth && List.mem_assoc "clash" opts then err line "clash fg: a Scroller smooth's";
      let axis_x = smooth || match List.assoc_opt "axis" opts with
        | Some (Some { Syntax.e = Name "x"; _ }) -> true
        | Some (Some { Syntax.e = Name "y"; _ }) | None -> false
        | _ -> err line "axis x or axis y" in
      if axis_x && hw then err line "Scroller hardware: vertical only (the V9938 has no horizontal scroll register)";
      if not axis_x && width <> 32 then err line "%s: a vertical scroller's map is 32 wide (%d)" m width;
      let num k d = match List.assoc_opt k opts with
        | Some (Some e) -> int_of line (eval [] e) | Some None -> err line "%s: a number" k | None -> d in
      List.iter (fun (k, _) -> if not (List.mem k [ "rows"; "top"; "bottom"; "chunk"; "axis"; "frames"; "auto"; "every"; "follow"; "margin"; "max"; "steps"; "clash"; "parallax"; "stages"; "bank"; "show_rows"; "tiles"; "length"; "buf" ])
                                  || (hw && (k = "chunk" || k = "frames")) || (not axis_x && k = "frames") then
                    err line "%s … %s: not yet (rows, top, bottom%s are)" cls k (if hw then "" else ", chunk, axis, frames")) opts;
      let top = num "top" 1 and bottom = num "bottom" 0 in
      let rows = num "rows" (if axis_x then h else 24 - top - bottom) in
      if axis_x && rows <> h then err line "axis x: the map is as high as the view (%d rows, the map %d)" rows h;
      if rows < 1 || top < 0 || top + rows > 24 then err line "%d rows from row %d: the screen has 24" rows top;
      if h < rows then err line "the map has %d rows, the view %d" h rows;
      (* a road on the cells: the view and the row coming in in the ring's 32 *)
      if s_row <> None && not hw && rows > 30 then err line "a road on the cells: 30 rows at most in the view (%d)" rows;
      (* screen 4's sprite colours and attributes are at 0x1C00-0x1E7F,
         where the MSX1's second name table goes *)
      if hw && top + rows + bottom <> 24 then err line "Scroller hardware: top %d + rows %d + bottom %d is not 24" top rows bottom;
      if hw && h < rows + 1 then err line "Scroller hardware: the map has %d rows, the view %d + 1" h rows;
      let chunk = num "chunk" (if axis_x then 32 * ((rows + 7) / 8) else 92) in
      if chunk < 1 || chunk > 32 * rows then err line "chunk %d: 1 to %d" chunk (32 * rows);
      (* axis x: whole rows a frame (msxdsl's HScroller: frames N, or chunk
         in rows, else a step in 8 frames) *)
      let rpf = match List.assoc_opt "frames" opts with
        | Some (Some e) -> let f = int_of line (eval [] e) in
          if f < 1 || f > rows then err line "frames %d: 1 to %d" f rows; (rows + f - 1) / f
        | _ -> (chunk + 31) / 32 in
      if axis_x && width * rows > 65535 then err line "axis x: the map is larger than 64 KB";
      scrollers := !scrollers @ [ { s_name = n; s_cells = cells; s_h = h; s_rows = rows; s_top = top; s_chunk = chunk;
                       s_tiles = ts; s_flags = flags; s_hw = hw; s_x = axis_x; s_w = width; s_rpf = rpf; s_smooth = smooth_info; s_far = far_info;
                       s_stages = [];
                       s_show_rows = (let v = num "show_rows" 0 in
                                      if v < 0 || v > 255 then err line "show_rows 0 to 255"; if v >= rows + 2 then 0 else v);
                       s_bank = (match List.assoc_opt "bank" opts with
                           | Some (Some { Syntax.e = Name "auto"; _ }) -> err line "bank auto: not yet (bank N)"
                           | Some (Some _) when String.starts_with ~prefix:"zx" !build_target ->
                             (* the MSX's MegaROM bank: on the Spectrum the map stays in the
                                program's memory, as megarom N is the MSX's only (the 128K's
                                window at 0xC000 is the second screen's) *)
                             ignore cls; 0
                           | Some (Some e) -> let b = int_of line (eval [] e) in check_bank line ("object " ^ n) b; b
                           | Some None -> err line "bank N"
                           | None -> 0);
                       s_auto = (match List.assoc_opt "auto" opts with
                           | Some (Some e) ->
                             let d = int_of line (eval [] e) in
                             if d < -8 || d > 8 then err line "auto %d: -8 to 8" d;
                             Some (d, num "every" 1)
                           | Some None -> err line "auto d [every n]"
                           | None -> if List.mem_assoc "every" opts then err line "every n goes with auto d"; None);
                       s_follow = (match List.assoc_opt "follow" opts with
                           | Some (Some { Syntax.e = Name a; _ }) ->
                             if List.mem_assoc "auto" opts then err line "auto or follow, not both";
                             let m0, m1 = match List.assoc_opt "margin" opts with
                               | Some (Some e) -> (match eval [] e with
                                   | VList [ a; b ] -> int_of line a, int_of line b
                                   | _ -> err line "margin (m0, m1)")
                               | _ -> err line "follow A margin (m0, m1)" in
                             (* max n: pixels a frame on the hardware scroller (a
                                step is a pixel); the cells move a row a step *)
                             let mx = num "max" 1 in
                             if mx < 1 || mx > 8 then err line "max %d: 1 to 8" mx;
                             if mx > 1 && not hw then err line "follow … max %d: a cell scroller moves a row a step (max 1)" mx;
                             Some (a, m0, m1, mx)
                           | Some _ -> err line "follow ACTOR margin (m0, m1)"
                           | None -> None);
                       s_pfx = (if !scrollers = [] then "" else "b");
                       s_row } ];
      (* the stages: the first's record, their map, tiles, flags, far layer *)
      if !stage_built <> [] then begin
        let s0 = List.nth !scrollers (List.length !scrollers - 1) in
        if s0.s_bank = 0 then err line "stages (…): the stages are in MegaROM banks (bank N: the first stage's, N + 1 … the others')";
        List.iteri (fun k _ -> check_bank line (Printf.sprintf "object %s's stage %d" n (k + 2)) (s0.s_bank + k + 1)) !stage_built;
        let st = List.map (fun (ts, cells, flags, far) -> { s0 with s_tiles = ts; s_cells = cells; s_flags = flags; s_far = far }) !stage_built in
        if List.exists (fun x -> (x.s_far = None) <> (s0.s_far = None)) st then err line "stages: the far layer in every stage or in none";
        scrollers := List.map (fun x -> if x == s0 then { s0 with s_stages = st } else x) !scrollers
      end) (List.rev !object_decls);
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
        let sc = { proc = p; vars = List.map (fun s -> s.sname, s) p.params; loop_depth = 0; actor = None; cenv = [] } in
        p.body <- stmts sc decl.body;
        typed := p :: !typed
      | _ -> ()) globals;
  List.iter (fun ((info : actor_info), (a : Syntax.actor)) ->
      List.iter2 (fun (m : Syntax.proc) (_, pr) ->
          let sc = { proc = pr; vars = List.map (fun s -> s.sname, s) pr.params; loop_depth = 0;
                     actor = Some info; cenv = info.acenv } in
          pr.body <- stmts sc m.body;
          typed := pr :: !typed) a.methods info.amethods;
      (* the scripts' state machines *)
      List.iter (fun (n, ((p : proc), pc)) ->
          let self = List.hd p.params in
          let sc = { proc = p; vars = [ "self", self ]; loop_depth = 0; actor = Some info; cenv = info.acenv } in
          let ctx = { s_name = n; s_pc = pc; s_w = List.assoc ("__" ^ n ^ "_w") info.afields; s_k = 0 } in
          cur_script := Some ctx;
          let b = (try stmts sc (Hashtbl.find script_bodies (info.an, n)) with x -> cur_script := None; raise x) in
          cur_script := None;
          let sv = mk (V self) U8 in
          let pcx = mk (Ix (pc, sv)) U8 in
          p.body <- [ SDispatch (pcx, ctx.s_k) ]
                    @ b @ [ SSetIx (pc, sv, mk (K 255) U8) ];
          typed := p :: !typed) info.ascripts) !actor_decls;
  (* a scroller's auto steps from the scenes' update: a game of main
     only never runs it (LIBRARY L4) *)
  if !scenes = [] then
    List.iter (fun (x : scroller) -> if x.s_auto <> None then err 0 "%s … auto d: in a game with scenes (main: only: not yet; call %s.step(d))" x.s_name x.s_name) !scrollers;
  (* the scenes: their enter and update, the dispatchers run calls *)
  if !scenes <> [] then begin
    let mkp name = let p = new_proc name ("p_" ^ name) None 0 in Hashtbl.replace helper_by_name name p; p in
    let zenter = mkp "zt_enter" and zupdate = mkp "zt_update" in
    let scene_labels = List.map (fun x -> x.sc_name, Option.map font_table x.sc_decl.Syntax.sfont) !scenes in
    let fonts_on = game_font_label () <> None || List.exists (fun (_, l) -> l <> None) scene_labels in
    let scene_font (sd : Syntax.scene) =
      if not fonts_on then []
      else font_call (match List.assoc sd.scname scene_labels with Some l -> Some l | None -> game_font_label ()) in
    List.iter (fun x ->
        let sd = x.sc_decl in
        let sline = 0 in
        (* the header's options zt reads: music, bank (keep is the
           parser's); the others LIBRARY describes are not built (a
           screen's picture, palette, fade; a scene's world W) *)
        List.iter (fun (k, _) -> if not (List.mem k [ "music"; "bank"; "picture"; "data"; "cells"; "dark"; "tint" ]) then
                      err 0 "%s %s … %s: not yet (music M, bank N, picture \"f.png\" [data N] are)" (if sd.screen_ then "screen" else "scene") sd.scname k) sd.sopts;
        (* scene S … bank N: its enter, update and timers in bank N *)
        let sbank = match List.assoc_opt "bank" sd.sopts with
          | Some (Some e) -> let b = int_of 0 (eval [] e) in check_bank 0 ("scene " ^ sd.scname) b; bank_code 0 b
          | _ -> 0 in
        (* screen S … picture "f.png" (the Spectrum's): its lines and
           attributes, compressed, in the screen's bank (data N: in bank N,
           mapped while it is drawn), drawn as it begins (after its
           clearing, before its lines); other machines: not yet *)
        let picture = match List.assoc_opt "picture" sd.sopts with
          | Some (Some { e = Str f; _ }) when String.starts_with ~prefix:"zx" !build_target ->
            let dbank = match List.assoc_opt "data" sd.sopts with
              | Some (Some e) ->
                let b = int_of 0 (eval [] e) in
                if !build_target <> "zx128" then err 0 "screen %s … data %d: the 128K's banks" sd.scname b;
                if !bank7 then err 0 "screen %s … data %d: not with the second screen (bank 7)" sd.scname b;
                check_bank 0 ("screen " ^ sd.scname ^ " … data") b; bank_in 0 b
              | _ -> sbank in
            (* … picture "f.png" cells (a picture of the top half, its
               lines and attributes 2048 bytes at most): its bytes cell by
               cell, then its attributes, compressed (some 12% less than
               the screen's order, its rows far apart), decompressed into
               the bottom third and copied into place (zx_pic_cells) *)
            let cells = List.mem_assoc "cells" sd.sopts in
            let key = ((if cells then f ^ "#cells" else f), dbank) in
            let dims = ref (0, 0) in
            (* a picture two screens show (the same file, its data in the
               same bank) kept once: the second reads the first's *)
            let fresh = not (List.mem_assoc key !shared_pics) in
            let label = match List.assoc_opt key !shared_pics with
              | Some l -> let _, _, rows, cols = zx_picture 0 ("screen " ^ sd.scname ^ " picture") f in dims := (rows, cols); l
              | None ->
                let lines, attrs, rows, cols = zx_picture 0 ("screen " ^ sd.scname ^ " picture") f in
                dims := (rows, cols);
                let label = "t_pic_" ^ sd.scname in
                (* ZX0 (src/zx0.ml): the screen from 0x4000 to the picture's
                   last attribute, decompressed into place by zx_dzx0 (the
                   screen cleared just before, the zeros cost a few bytes) *)
                let data =
                  if cells then begin
                    if rows > 12 || rows * cols * 9 > 2048 then
                      err 0 "screen %s … picture … cells: a picture of the top half, 2048 bytes at most (%d x %d cells)" sd.scname cols rows;
                    let b = Buffer.create (rows * cols * 9) in
                    for cy = 0 to rows - 1 do
                      for cx = 0 to cols - 1 do
                        for y = 0 to 7 do Buffer.add_char b lines.[(cy * 8 + y) * cols + cx] done
                      done
                    done;
                    Buffer.add_string b attrs;
                    Zx0.compress (Buffer.contents b)
                  end else Zx0.compress (zx_screen_of lines attrs rows cols) in
                define ("pic_" ^ sd.scname) (GRom { sname = "pic_" ^ sd.scname; label; sty = Rom (U8, String.length data); owner = ""; init = None;
                                                    rom = List.init (String.length data) (fun i -> VInt (Char.code data.[i])) }) 0;
                shared_pics := (key, label) :: !shared_pics;
                label in
            if cells then begin
              let rows, cols = !dims in
              if dbank <> sbank && fresh then banked := (dbank, label) :: !banked;
              if dbank = sbank && sbank > 0 && fresh then (banked := (sbank, label) :: !banked; tile_tables := (label, sbank) :: !tile_tables);
              (* … cells dark N: its first N columns' attributes left black
                 (a part of the picture hidden, never shown a frame) *)
              let dark = match List.assoc_opt "dark" sd.sopts with
                | Some (Some e) -> let n = int_of 0 (eval [] e) in
                  if n < 0 || n >= cols then err 0 "screen %s … dark %d: fewer than its %d columns" sd.scname n cols; n
                | _ -> 0 in
              let args = [ "hl", mk (KStr label) U16; "a", mk (K (if dbank <> sbank then phys_bank dbank else 0)) U8;
                           "bc", mk (K (rows * 256 + cols)) U16 ] in
              (* … cells tint T: T (a rom table of 8, in the home) the
                 colours its attributes are mapped through, ink and paper
                 each, before they are shown (another screen's picture, in
                 other colours: no flash of its own) *)
              let tint = match List.assoc_opt "tint" sd.sopts with
                | Some (Some { e = Name t; _ }) ->
                  (match Hashtbl.find_opt globals t with
                   | Some (GRom s, _) when s.sty = Rom (U8, 8) -> [ SExpr (mk (Rt ("zx_pic_tint", [ "hl", mk (KStr s.label) U16 ])) Void) ]
                   | _ -> err 0 "screen %s … tint %s: a const %s: rom u8[] of 8 colours" sd.scname t t)
                | Some _ -> err 0 "screen %s … tint: a table's name" sd.scname
                | None -> [] in
              tint @ [ SExpr (mk (if dark = 0 then Rt ("zx_pic_cells", args)
                           else Rt ("zx_pic_cells_d", args @ [ "de", mk (K (dark * 256)) U16 ])) Void) ]
            end else
            if dbank <> sbank then begin
              if fresh then banked := (dbank, label) :: !banked;
              [ SExpr (mk (Rt ("zx_dzx0_far", [ "hl", mk (KStr label) U16; "de", mk (K 0x4000) U16; "a", mk (K (phys_bank dbank)) U8 ])) Void) ]
            end else begin
              if sbank > 0 && fresh then (banked := (sbank, label) :: !banked; tile_tables := (label, sbank) :: !tile_tables);
              [ SExpr (mk (Rt ("zx_dzx0", [ "hl", mk (KStr label) U16; "de", mk (K 0x4000) U16 ])) Void) ]
            end
          | Some (Some { e = Str f; _ }) when !msx_cells && !megarom > 0 ->
            (* the MSX's cells (game … cells, mynos-4zav.77): its bytes cell
               by cell, then its attributes (the Spectrum's), as they are,
               in a MegaROM's bank (no room in its RAM to decompress a
               screen), drawn by zc_pic (msxcell.asm); dark N, tint T as
               the Spectrum's; data N the 128K's *)
            let key = (f ^ "#msx", 0) in
            let lines, attrs, rows, cols = zx_picture 0 ("screen " ^ sd.scname ^ " picture") f in
            let label, bank = match List.assoc_opt key !shared_pics with
              | Some l -> l, (match List.find_opt (fun (_, l') -> l' = l) !banked with Some (b, _) -> b | None -> 0)
              | None ->
                let b = Buffer.create (rows * cols * 9) in
                for cy = 0 to rows - 1 do
                  for cx = 0 to cols - 1 do
                    for y = 0 to 7 do Buffer.add_char b lines.[(cy * 8 + y) * cols + cx] done
                  done
                done;
                Buffer.add_string b attrs;
                let data = Buffer.contents b in
                let label = "t_pic_" ^ sd.scname in
                define ("pic_" ^ sd.scname) (GRom { sname = "pic_" ^ sd.scname; label; sty = Rom (U8, String.length data); owner = ""; init = None;
                                                    rom = List.init (String.length data) (fun i -> VInt (Char.code data.[i])) }) 0;
                let bank = alloc_bank 0 ("screen " ^ sd.scname ^ " picture") (String.length data) in
                banked := (bank, label) :: !banked;
                shared_pics := (key, label) :: !shared_pics;
                label, bank in
            let dark = match List.assoc_opt "dark" sd.sopts with
              | Some (Some e) -> let n = int_of 0 (eval [] e) in
                if n < 0 || n >= cols then err 0 "screen %s … dark %d: fewer than its %d columns" sd.scname n cols; n
              | _ -> 0 in
            let tint = match List.assoc_opt "tint" sd.sopts with
              | Some (Some { e = Name t; _ }) ->
                (match Hashtbl.find_opt globals t with
                 | Some (GRom s, _) when s.sty = Rom (U8, 8) -> [ SExpr (mk (Rt ("zc_pic_tint", [ "hl", mk (KStr s.label) U16 ])) Void) ]
                 | _ -> err 0 "screen %s … tint %s: a const %s: rom u8[] of 8 colours" sd.scname t t)
              | Some _ -> err 0 "screen %s … tint: a table's name" sd.scname
              | None -> [] in
            tint @ [ SExpr (mk (Rt ("zc_pic", [ "hl", mk (KStr label) U16; "a", mk (K bank) U8;
                                                 "bc", mk (K (rows * 256 + cols)) U16; "d", mk (K dark) U8 ])) Void) ]
          | Some (Some { e = Str _; _ }) -> err 0 "screen %s … picture: the Spectrum's (not yet on %s; game … cells on a MegaROM)" sd.scname !build_target
          | Some _ -> err 0 "screen %s … picture \"f.png\"" sd.scname
          | None -> [] in
        let new_scene_proc suffix =
          let p = new_proc (sd.scname ^ "_" ^ suffix) ("p_" ^ sd.scname ^ "_" ^ suffix) None sline in
          (* its vblank: in the interrupt, so in the home *)
          p.pbank <- (if suffix = "vblank" then 0 else sbank); p in
        let scope p = { proc = p; vars = List.map (fun (s, _) -> s.sname, s) x.sc_vars; loop_depth = 0; actor = None; cenv = [] } in
        (* the scene's variables, as it begins: their values, or 0 *)
        let set_vars p = List.map (fun (s, init) ->
            SSet (s, match init with Some e -> convert 0 s.sty (elab (scope p) (Some s.sty) e) | None -> mk (K 0) s.sty)) x.sc_vars in
        if sd.screen_ then begin
          let pe = new_scene_proc "enter" and pu = new_scene_proc "update" in
          let se = scope pe and su = scope pu in
          let ups = ref [] and nums = ref [] in
          let var n = List.assoc n (List.map (fun (s, _) -> s.sname, s) x.sc_vars) in
          let shows = List.concat_map (fun (st : Syntax.stmt) ->
              match st.s with
              | Cmd ("number", [ _; _; v ], _) ->
                (* drawn in enter, then again when its value changes (as a
                   HUD's entry) *)
                let last = var (Printf.sprintf "__num%d" (List.length !nums)) in
                let value sc = convert st.line U16 (elab sc None v) in
                let changed = mk (Cmp ("!=", value su, mk (V last) U16)) Bool in
                nums := !nums @ [ SIf (changed, SSet (last, value su) :: stmt su st, []) ];
                SSet (last, value se) :: stmt se st
              | Cmd ("blink", args, opts) ->
                List.iter (fun (k, _) -> if k <> "every" then err st.line "blink … %s: not yet (every n is)" k) opts;
                let n = match List.assoc_opt "every" opts with
                  | Some (Some e) -> int_of st.line (eval [] e) | _ -> 32 in
                let blank = match List.rev args with
                  | s :: rest -> (match eval [] s with
                      | VStr t -> List.rev ({ s with e = Str (String.make (String.length t) ' ') } :: rest)
                      | _ -> err st.line "blink x, y, \"a constant string\"")
                  | [] -> err st.line "blink x, y, \"text\"" in
                let show = stmt se { st with s = Cmd ("text", args, []) } in
                let hide = stmt su { st with s = Cmd ("text", blank, []) } in
                let show_u = stmt su { st with s = Cmd ("text", args, []) } in
                let phase = mk (B ("%", mk (V zt_timer) U16, mk (K (2 * n)) U16)) U16 in
                ups := !ups @ [ SIf (mk (Cmp ("==", phase, mk (K 0) U16)) Bool, show_u,
                                     [ SIf (mk (Cmp ("==", phase, mk (K n) U16)) Bool, hide, []) ]) ];
                show
              | _ -> stmt se st) sd.shows in
          (* enter: after the lines drawn (LIBRARY L19) *)
          let enter = List.concat_map (fun (m : Syntax.proc) -> if m.name = "enter" then stmts se m.body else []) sd.smethods in
          (* drawn with the display off (the MSX's; the Spectrum has none) *)
          let vshow n = if String.starts_with ~prefix:"zx" !build_target then []
            else [ SExpr (mk (Rt ("zt_vshow", [ "a", mk (K n) U8 ])) Void) ] in
          pe.body <- set_vars pe @ scene_font sd @ scene_music sd @ vshow 0 @ (if sd.keep then [] else [ SCmd Cls ]) @ picture @ shows @ enter @ vshow 1;
          (* every frame: the blinks, the numbers, the on lines, then the
             timers (after, every), each in the order written; the first
             that runs a go closes the frame *)
          let ons, timers = List.partition (fun (k, _, _) -> k = "on") sd.handlers in
          let everies = ref 0 in
          let hs = ons @ timers in
          let handlers = List.concat (List.mapi (fun i (kind, arg, body) ->
              (* (the last handler's: none, the frame's update ends there) *)
              let closes = if i = List.length hs - 1 then []
                else [ SIf (mk (Cmp ("!=", mk (V zt_next) U8, mk (K 0) U8)) Bool, [ SReturn None ], []) ] in
              let b = stmts su body @ closes in
              match kind, arg with
              | "every", Some n ->
                let n, c = match n.e with Syntax.List [ n; c ] -> n, Some c | _ -> n, None in
                let t = var (Printf.sprintf "__every%d" !everies) in
                incr everies;
                let tv = mk (V t) U16 in
                let count = [ SSet (t, mk (B ("+", tv, mk (K 1) U16)) U16);
                              SIf (mk (Cmp (">=", tv, convert 0 U16 (elab su (Some U16) n))) Bool, SSet (t, mk (K 0) U16) :: b, []) ] in
                (match c with Some c -> [ SIf (elab su (Some Bool) c, count, []) ] | None -> count)
              | "after", Some { e = List [ n; { e = Name k; at }; m ]; _ } ->
                (* after N or BUTTON after M: at N, or at the button from M on;
                   once in a frame *)
                let t = mk (V zt_timer) U16 in
                let probe = { Syntax.e = Probe ("pressed", k); at } in
                (match stmts su body, Controls.find k with
                 (* its body a go alone, the button in the input's first
                    byte: the runtime's zt_after_go (13 bytes a line, not 56:
                    Knossos's close-ups) *)
                 | [ SSet (v, { k = K sc; _ }) ], Some c when v == zt_next && sc <> 0 && c.byte = 0 && not c.stick ->
                   uses_input := true;
                   SExpr (mk (Rt ("zt_after_go", [ "hl", convert 0 U16 (elab su (Some U16) n); "de", convert 0 U16 (elab su (Some U16) m);
                                                   "a", mk (K sc) U8; "b", mk (K (1 lsl c.bit)) U8 ])) Void) :: closes
                 | _ ->
                [ SIf (mk (Cmp ("==", t, convert 0 U16 (elab su (Some U16) n))) Bool, b,
                       [ SIf (elab su (Some Bool) probe,
                              [ SIf (mk (Cmp (">=", t, convert 0 U16 (elab su (Some U16) m))) Bool, stmts su body @ closes, []) ], []) ]) ])
              | "after", Some n -> [ SIf (mk (Cmp ("==", mk (V zt_timer) U16, convert 0 U16 (elab su (Some U16) n))) Bool, b, []) ]
              | "on", Some { e = Name k; at } ->
                let probe = { Syntax.e = Probe ("pressed", k); at } in
                [ SIf (elab su (Some Bool) probe, b, []) ]
              | _ -> err 0 "on BUTTON:, after N: or every N:") hs) in
          pu.body <- !ups @ !nums @ handlers;
          x.sc_enter <- Some pe; x.sc_update <- Some pu;
          typed := pe :: pu :: !typed
        end else
          List.iter (fun (m : Syntax.proc) ->
              let pr = new_scene_proc m.name in
              pr.body <- stmts (scope pr) m.body;
              typed := pr :: !typed;
              if m.name = "enter" then (pr.body <- set_vars pr @ scene_font sd @ scene_music sd @ pr.body; x.sc_enter <- Some pr)
              else if m.name = "update" then x.sc_update <- Some pr
              else if m.name = "vblank" then x.sc_vblank <- Some pr
              else if m.name = "over" then x.sc_over <- Some pr) sd.smethods;
        (* the scene's timers (SPEC A8, LIBRARY D72): a u16 counter each,
           stopped by freeze; every N [while C] counts the frames with C
           true, at N runs and starts again; after N runs once. A constant
           N is a vocabulary time: rescaled to 50 Hz (D58) *)
        if sd.timers <> [] && not sd.screen_ then begin
          let pr = new_scene_proc "timers" in
          let sc = scope pr in
          let v16 s = mk (V s) U16 in
          let unfrozen = mk (Cmp ("==", mk (V zt_frozen) U8, mk (K 0) U8)) Bool in
          let ( &&& ) a b = mk (Log ("and", a, b)) Bool in
          pr.body <- List.concat (List.mapi (fun k (kind, n, c, body, line) ->
              let t = List.assoc (Printf.sprintf "__timer%d" k) (List.map (fun (s, _) -> s.sname, s) x.sc_vars) in
              let n = match (try Some (eval [] n) with Syntax.Error _ -> None) with
                | Some (VInt i) -> mk (K (Lib.rt i)) U16
                | _ -> convert line U16 (elab sc (Some U16) n) in
              let b = stmts sc body in
              let inc = SSet (t, mk (B ("+", v16 t, mk (K 1) U16)) U16) in
              if kind = "every" then
                let cond = match c with Some c -> unfrozen &&& elab sc (Some Bool) c | None -> unfrozen in
                [ SIf (cond, [ inc; SIf (mk (Cmp (">=", v16 t, n)) Bool, SSet (t, mk (K 0) U16) :: b, []) ], []) ]
              else
                [ SIf (unfrozen &&& mk (Cmp ("<", v16 t, n)) Bool,
                       [ inc; SIf (mk (Cmp ("==", v16 t, n)) Bool, b, []) ], []) ]) sd.timers);
          typed := pr :: !typed;
          uses_freeze := true;
          x.sc_timers <- Some pr
        end;
        if x.sc_enter = None && (!songs <> [] || x.sc_vars <> [] || fonts_on) then begin
          let pr = new_scene_proc "enter" in
          pr.body <- set_vars pr @ scene_font sd @ scene_music sd;
          typed := pr :: !typed;
          x.sc_enter <- Some pr
        end) !scenes;
    let v s = mk (V s) s.sty in
    let call p = SExpr (mk (Callp (p, [])) Void) in
    let dispatch get =
      List.fold_right (fun x rest ->
          match get x with
          | Some p -> [ SIf (mk (Cmp ("==", v zt_scene, mk (K (x.sc_index + 1)) U8)) Bool, [ call p ], rest) ]
          | None -> rest) !scenes [] in
    let calls_of get = List.filter_map (fun x -> Option.map (fun p -> p.pname) (get x)) !scenes in
    (* go empties the pools (SPEC §A8); an actor with fixed sprites (slot
       N) gets its slots hidden too, as kill does (msxdsl's begin: each
       group's clear() kills them): its last frame does not stay on the
       next scene *)
    let clears = List.concat_map (fun (_, a) ->
        let i = fresh_sym "zt_enter" ("clr_" ^ a.an) U8 in
        zenter.locals <- zenter.locals @ [ i ];
        SFor (i, mk (K 0) U8, mk (K a.amax) (if a.amax > 255 then U16 else U8), 1, false,
              [ SSetIx (a.alive, mk (V i) U8, mk (K 0) U8) ])
        :: (match a.aslot with
            | None -> []
            | Some base ->
              let layers = match a.asprite with
                | Some n -> (match List.assoc_opt n !sheets with Some sh -> sh.layers * sh.quarters | None -> 1)
                | None -> 1 in
              List.init (layers * a.amax) (fun k -> SCmd (SatHide (mk (K (base + k)) U8))))) !actors in
    (* two scrollers: both off at a scene's enter, its show turns one on
       (msxdsl calls a scroller's vblank from its scene's) *)
    let offs = (if List.exists (fun s -> s.s_pfx <> "") !scrollers
                || (Hashtbl.mem globals "__ZBW_EB" && !scrollers <> [])
      then List.map (fun s -> SExpr (mk (Rt (spre s "zh_off", [])) Void)) !scrollers else [])
      @ (if Hashtbl.mem globals "__ZBW_EB" then [ SExpr (mk (Rt ("zbw_off", [])) Void) ] else []) in
    (* the library's procedures run at every scene's start (a formation
       stops) and every frame after the scene's update (a formation's
       march, step 4c; the hud of a game without a world, 4e) *)
    let lib_calls (p : proc) names =
      List.filter_map (fun n -> match Hashtbl.find_opt globals n with
          | Some (GProc q, _) -> p.calls <- q.pname :: p.calls; Some (call q)
          | _ -> None) names in
    (* the hud of a game without a world: drawn at a scene's enter (not a
       screen's), a step each frame in the scenes and the keep screens *)
    let no_world_hud = !worlds = [] && !Lib.bitmap_rooms = [] && Hashtbl.mem globals "__hud" in
    let in_scenes ?(keep = false) body = match List.filter (fun x -> not x.sc_decl.screen_ || (keep && x.sc_decl.keep)) !scenes with
      | [] -> []
      | xs -> [ SIf (List.fold_left (fun acc x ->
          let c = mk (Cmp ("==", v zt_scene, mk (K (x.sc_index + 1)) U8)) Bool in
          match acc with None -> Some c | Some a -> Some (mk (Log ("or", a, c)) Bool)) None xs |> Option.get, body, []) ] in
    let hud_enter = if no_world_hud then in_scenes (lib_calls zenter [ "__hud_reset" ]) else [] in
    (* the scenes only (not the screens, the title, a game over kept over
       the play): the waves (their cursor reset at a scene's start), a
       scroller's auto; without screens no test *)
    let only_scenes body =
      if body <> [] && List.exists (fun x -> x.sc_decl.screen_) !scenes then in_scenes body else body in
    let is_waves n = String.starts_with ~prefix:"__waves" n in
    let enter_w, enter_o = List.partition is_waves !Lib.enter_procs in
    (* a screen's enter (not keep: a title, not a game over drawn over the
       play): a hardware scroller shown is hidden, the normal table back
       (msxdsl's title calls view.hide; a scene keeps it, as skyraid's
       Over writes into the ring) *)
    let leaves = match List.filter (fun x -> x.sc_decl.screen_ && not x.sc_decl.keep) !scenes,
                       List.filter (fun s -> s.s_hw) !scrollers with
      | [], _ | _, [] -> []
      | xs, hws ->
        let c = List.fold_left (fun acc x ->
            let c = mk (Cmp ("==", v zt_scene, mk (K (x.sc_index + 1)) U8)) Bool in
            match acc with None -> Some c | Some a -> Some (mk (Log ("or", a, c)) Bool)) None xs |> Option.get in
        [ SIf (c, List.map (fun s -> SExpr (mk (Rt (spre s "zh_leave", [])) Void)) hws, []) ] in
    (* the game's proc entering(), if it has one: called as each scene
       begins, before anything of it (zt_scene its number: zt_scene_NAME
       in assembly); a palette for each, mynos-4zav.10 *)
    let hook = match Hashtbl.find_opt globals "entering" with
      | Some (GProc p, _) when p.params = [] -> Some p
      | Some _ -> err 0 "entering: a proc without parameters (called as each scene begins)"
      | None -> None in
    zenter.body <- (match hook with Some p -> [ SExpr (mk (Callp (p, [])) Void) ] | None -> [])
                   @ offs @ leaves @ clears @ lib_calls zenter enter_o @ only_scenes (lib_calls zenter enter_w)
                   @ dispatch (fun x -> x.sc_enter) @ hud_enter;
    zenter.calls <- zenter.calls @ (match hook with Some p -> [ p.pname ] | None -> []) @ calls_of (fun x -> x.sc_enter);
    let updates = List.filter_map (fun (_, a) ->
        match List.assoc_opt "update" a.amethods with
        | Some { decl = Some d; _ } when d.body <> [] && List.for_all (fun (st : Syntax.stmt) -> st.s = Pass) d.body ->
          (* update: pass (the scene calls its methods): not called at all *)
          Some None
        | Some up ->
          let i = fresh_sym "zt_update" ("upd_" ^ a.an) U8 in
          if a.amax > 1 then zupdate.locals <- zupdate.locals @ [ i ];
          zupdate.calls <- up.pname :: zupdate.calls;
          let vi = mk (V i) U8 in
          (* each live slot's update; frozen, its still (the test once
             a pool, not once a slot); one slot (a singleton): its test
             and its call, without the loop *)
          let over p =
            if a.amax = 1 then
              SIf (mk (Cmp ("!=", mk (Ix (a.alive, mk (K 0) U8)) U8, mk (K 0) U8)) Bool,
                   [ SExpr (mk (Callp (p, [ mk (K 0) U8 ])) Void) ], [])
            else SFor (i, mk (K 0) U8, mk (K a.amax) (if a.amax > 255 then U16 else U8), 1, false,
                             [ SIf (mk (Cmp ("!=", mk (Ix (a.alive, vi)) U8, mk (K 0) U8)) Bool,
                                    [ SExpr (mk (Callp (p, [ vi ])) Void) ], []) ]) in
          (match List.assoc_opt "still" a.amethods with
           | Some still when !uses_freeze ->
             zupdate.calls <- still.pname :: zupdate.calls;
             Some (Some (SIf (mk (Cmp ("!=", mk (V zt_frozen) U8, mk (K 0) U8)) Bool, [ over still ], [ over up ])))
           | _ -> Some (Some (over up)))
        | None -> None) (List.rev !actors) in
    (* a scene with a world steps it right after its hero's behaviour
       (msxdsl's go_edge inside Hero.update: the actors spawned by a room
       change move in that same frame), or after the actors when the hero
       has none (room changes, pickups, hazards) *)
    let world_call m (w, wi) =
      let st = Hashtbl.find world_procs (w ^ "." ^ m) in
      zupdate.calls <- st.pname :: zupdate.calls;
      SIf (mk (Cmp ("==", v zt_scene, v wi.w_scene)) Bool, [ call st ], []) in
    let world_step_of = world_call "step" in
    let hero_of (_, wi) = match Option.bind wi.w_hero actor_named with
      | Some a when List.mem_assoc "update" a.amethods -> Some a.an
      | _ -> None in
    let world_steps = List.filter_map (fun w -> if hero_of w = None then Some (world_step_of w) else Some (world_call "late" w)) !worlds in
    let hero_steps = List.filter_map (fun w -> match hero_of w with
        | Some h when not !hero_step_by_game -> Some (h, world_call "edges" w) | _ -> None) !worlds in
    (* a scroller's auto (step 4b: before the scene's update, the view's
       step the first thing in the frame) and follow (right after the
       followed actor's behaviour: the view keeps its y between the
       margins, and moves it by the view's real step) (LIBRARY L4, D17) *)
    (* the actors that scroll with the view (actor … scrolls with VIEW):
       every live one moved with the scenery, after the view's step (5a′) *)
    let carried (s : scroller) d =
      let k8 n = mk (K n) U8 in
      List.concat_map (fun (_, a) ->
          match List.assoc_opt "scrolls" (List.assoc a.an (List.map (fun (i, d) -> i.an, d.Syntax.aopts) !actor_decls)) with
          | Some (Some { Syntax.e = Name vn; _ }) when vn = s.s_name && s.s_x ->
            (* axis x: x with the scenery, px a step; one that would pass
               the screen's edge is killed (msxdsl's shift_world) *)
            let xs = List.assoc "x" a.afields in
            let px = hx_px s in
            let c = const_of 0 (Some (elem_ty xs)) (VInt px) in
            let vi = mk (V zs_carry_i) U8 in
            let out = if d > 0 then mk (Cmp ("<", pixel xs vi, k8 px)) Bool else mk (Cmp (">=", pixel xs vi, k8 (256 - px))) Bool in
            [ SFor (zs_carry_i, k8 0, mk (K a.amax) U8, 1, false,
                    [ SIf (mk (Cmp ("!=", mk (Ix (a.alive, vi)) U8, k8 0)) Bool,
                           [ SIf (out, SSetIx (a.alive, vi, k8 0) :: hide_fixed a vi,
                                  [ SSetIx (xs, vi, mk (B ((if d > 0 then "-" else "+"), mk (Ix (xs, vi)) (elem_ty xs), c)) (elem_ty xs)) ]) ], []) ]) ]
          | Some (Some { Syntax.e = Name vn; _ }) when vn = s.s_name ->
            let ys = List.assoc "y" a.afields in
            let px = if s.s_hw then 1 else 8 in
            let c = const_of 0 (Some (elem_ty ys)) (VInt px) in
            let vi = mk (V zs_carry_i) U8 in
            [ SFor (zs_carry_i, k8 0, mk (K a.amax) U8, 1, false,
                    [ SIf (mk (Cmp ("!=", mk (Ix (a.alive, vi)) U8, k8 0)) Bool,
                           [ SSetIx (ys, vi, mk (B ((if d < 0 then "+" else "-"), mk (Ix (ys, vi)) (elem_ty ys), c)) (elem_ty ys)) ], []) ]) ]
          | Some (Some { Syntax.e = Name vn; _ }) when not (List.exists (fun (x : scroller) -> x.s_name = vn) !scrollers) ->
            err 0 "actor %s scrolls with %s: not a scroller" a.an vn
          | _ -> []) !actors in
    let step_of s d = match s with
      | s when s.s_hw -> mk (Rt (spre s "zh_step", [ "a", mk (K d) I8 ])) U8
      | s when s.s_x -> mk (Rt ("zsx_step", [ "a", mk (K d) I8 ])) U8
      | _ -> mk (Rt ("zs_step", [ "a", mk (K d) I8 ])) U8 in
    let k8 n = mk (K n) U8 in
    let moved_of (s : scroller) = if s.s_x then mk (Cmp ("==", v zs_moved, k8 1)) Bool else if s.s_hw then mk (Cmp ("!=", v zs_moved, k8 0)) Bool else mk (Cmp ("==", v zs_moved, k8 2)) Bool in
    let carry (s : scroller) d = match carried s d with [] -> [] | c -> [ SIf (moved_of s, c, []) ] in
    let autos = List.concat_map (fun s -> match s.s_auto with
        | None -> []
        | Some (d, 1) ->
          [ SIf (mk (Cmp ("==", v zs_auto_off, k8 0)) Bool, SSet (zs_moved, step_of s d) :: carry s d, [ SSet (zs_moved, k8 0) ]) ]
        | Some (d, n) ->
          [ SIf (mk (Cmp ("==", v zs_auto_off, k8 0)) Bool,
                 [ SSet (zs_autot, mk (B ("+", v zs_autot, k8 1)) U8);
                   SIf (mk (Cmp (">=", v zs_autot, k8 n)) Bool,
                        [ SSet (zs_autot, k8 0); SSet (zs_moved, step_of s d) ] @ carry s d, [ SSet (zs_moved, k8 0) ]) ],
                 [ SSet (zs_moved, k8 0) ]) ]) !scrollers in
    let follows = List.filter_map (fun s -> match s.s_follow with
        | None -> None
        | Some (an, m0, m1, mx) ->
          let a = match actor_named an, actor_named (String.capitalize_ascii an) with
            | Some a, _ | None, Some a -> a | None, None -> err 0 "follow %s: not an actor" an in
          let an = a.an in
          let ys = List.assoc (if s.s_x then "x" else "y") a.afields in
          let slot = k8 0 in
          let y = pixel ys slot in
          let px = if s.s_x then hx_px s else if s.s_hw then 1 else 8 in
          let shift d = (* the view went up (d < 0): the actor down the screen *)
            let c = const_of 0 (Some (elem_ty ys)) (VInt px) in
            SSetIx (ys, slot, mk (B ((if d < 0 then "+" else "-"), mk (Ix (ys, slot)) (elem_ty ys), c)) (elem_ty ys)) in
          let moved_ok = moved_of s in
          let go d = [ SSet (zs_moved, step_of s d); SIf (moved_ok, shift d :: carried s d, []) ] in
          let live = mk (Cmp ("!=", mk (Ix (a.alive, slot)) U8, k8 0)) Bool in
          let once idle = SIf (mk (Log ("and", live, mk (Cmp ("<", y, k8 m0)) Bool)) Bool, go (-1),
                               [ SIf (mk (Log ("and", live, mk (Cmp (">", y, k8 m1)) Bool)) Bool, go 1, idle) ]) in
          (* checkpoints: the next one passed by A's feet (V.reach) *)
          let reach = match Hashtbl.find_opt globals (Printf.sprintf "__%s_reach" s.s_name) with
            | Some (GProc p, _) ->
              zupdate.calls <- p.pname :: zupdate.calls;
              [ SIf (live, [ SExpr (mk (Callp (p, [ mk (B ("+", y, k8 15)) U8 ])) Void) ], []) ]
            | _ -> [] in
          (* max n: up to n steps a frame, each while A is out of the margins *)
          Some (an, (once [ SSet (zs_moved, step_of s 0) ] :: List.init (mx - 1) (fun _ -> once [])) @ reach)) !scrollers in
    let named_updates = List.map2 (fun (n, _) u -> n, u) (List.filter (fun (_, a) -> List.mem_assoc "update" a.amethods) (List.rev !actors)) updates in
    (* a BitmapWorld of rooms (lib's): its hero's step after the hero's
       behaviour; no actor while a room is drawn (its phase DRAWING, 2) *)
    let bproc nm = match Hashtbl.find_opt globals nm with Some (GProc p, _) -> Some p | _ -> None in
    let hero_steps = hero_steps @ List.filter_map (fun (w, h) ->
        match bproc ("__" ^ w ^ "_hero_step") with
        | Some p -> zupdate.calls <- p.pname :: zupdate.calls; Some (h, SExpr (mk (Callp (p, [])) Void))
        | None -> None) !Lib.bitmap_rooms in
    let updates = List.concat_map (fun (n, u) ->
        Option.to_list u @ (match List.assoc_opt n follows with Some f -> f | None -> [])
        @ List.filter_map (fun (h, st) -> if h = n then Some st else None) hero_steps) named_updates in
    let updates = List.fold_left (fun acc (w, _) ->
        match Hashtbl.find_opt globals ("__" ^ w ^ "_phase") with
        | Some (GVar ph, _) when acc <> [] -> [ SIf (mk (Cmp ("!=", mk (V ph) U8, mk (K 2) U8)) Bool, acc, []) ]
        | _ -> acc) updates !Lib.bitmap_rooms in
    List.iter (fun (n, _) -> if not (List.mem_assoc n named_updates) then err 0 "follow %s: it has no behaviour to follow" n) follows;
    (* lives … out S after k: the frames left, then go S *)
    let over_t = if not !uses_over_t then [] else
        match lib_const "__OUT" with
        | Some (VStr o) ->
          let x = List.find (fun x -> x.sc_name = o) !scenes in
          let t = v zt_over_t in
          [ SIf (mk (Cmp ("!=", t, mk (K 0) U16)) Bool,
                 [ SSet (zt_over_t, mk (B ("-", t, mk (K 1) U16)) U16);
                   SIf (mk (Cmp ("==", t, mk (K 0) U16)) Bool, [ SSet (zt_next, mk (K (x.sc_index + 1)) U8) ], []) ], []) ]
        | _ -> [] in
    (match Hashtbl.find_opt helper_by_name "zt_over" with
     | Some p ->
       p.body <- dispatch (fun x -> x.sc_over);
       p.calls <- calls_of (fun x -> x.sc_over);
       helpers := p :: !helpers
     | None -> ());
    let frame_w, frame_o = List.partition is_waves !Lib.frame_procs in
    let lib_frame = lib_calls zupdate frame_o @ only_scenes (lib_calls zupdate frame_w) in
    (* and updated in the screens drawn over a scene (screen … keep, L18) *)
    let hud_frame = if no_world_hud then in_scenes ~keep:true (lib_calls zupdate [ "__hud" ]) else [] in
    zupdate.body <- over_t @ only_scenes autos @ dispatch (fun x -> x.sc_update) @ lib_frame @ hud_frame @ updates @ world_steps @ dispatch (fun x -> x.sc_timers);
    zupdate.calls <- zupdate.calls @ calls_of (fun x -> x.sc_update) @ calls_of (fun x -> x.sc_timers);
    helpers := zenter :: zupdate :: !helpers
  end;
  (* over without scenes: no on over: to run *)
  (match Hashtbl.find_opt helper_by_name "zt_over" with
   | Some p when not (List.memq p !helpers) -> helpers := p :: !helpers
   | _ -> ());
  List.iter (fun (_, (wi : world_info)) -> world_bodies wi) !worlds;
  if !bank7 && !ula_bank_used then
    err 0 "ula.bank with ula.draw_to or a Canvas of 2 pages: they keep bank 7 at 0xC000";
  (* a Scroller smooth's pairs at the top of the patterns: the other tiles
     below them (its own map's sheet is not loaded, only its pairs) *)
  List.iter (fun s -> match s.s_smooth with
      | Some _ ->
        let pb = s.s_tiles.ts_base in
        List.iter (fun (n, t) ->
            let e = t.ts_base + List.length t.ts_pat / 8 in
            if t.ts_names <> s.s_tiles.ts_names && e > pb then
              err 0 "tiles %s (patterns %d to %d) and the Scroller smooth's tile pairs (%d to 255) overlap: fewer tiles, or fewer pairs (steps, kinds of tiles side by side)"
                n t.ts_base (e - 1) pb) !tilesets
      | None -> ()) !scrollers;
  (* the first scene: the flow's (LIBRARY L20), else the first declared *)
  let first = match !flow with
    | Some (f :: _, _, l) ->
      List.iter (fun n -> if not (List.exists (fun x -> x.sc_name = n) !scenes) then err l "flow: %s is not a scene" n)
        (match !flow with Some (ns, _, _) -> ns | None -> []);
      f
    | _ -> (match !scenes with x :: _ -> x.sc_name | [] -> "") in
  let mains = if !mains = [] && !scenes <> [] then
      [ { Syntax.d = Main [ { Syntax.s = Run first; line = 0 } ]; dline = 0 } ]
    else !mains in
  let main = match mains with
    | [ { d = Main b; dline } ] ->
      let p = new_proc "main" "p_main" None dline in
      let sc = { proc = p; vars = []; loop_depth = 0; actor = None; cenv = [] } in
      p.body <- !font_after_screen () @ stmts sc b; p
    | _ -> assert false in
  let vblank = match !handlers with
    | [] -> None
    | [ { d = On (_, _, b); dline } ] ->
      let p = new_proc "vblank" "p_vblank" None dline in
      let sc = { proc = p; vars = []; loop_depth = 0; actor = None; cenv = [] } in
      p.body <- stmts sc b; Some p
    | _ :: d :: _ -> err d.dline "a second on vblank"
    | _ -> assert false in
  (* the players in the frame interrupt, music first (msxdsl's hook) *)
  let players = (if mml_songs () then [ SExpr (mk (Rt ("rt_music_update", [])) Void) ] else [])
                @ (if !scc_songs <> [] then [ SExpr (mk (Rt ("rt_scc_update", [])) Void) ] else [])
                @ (if !pt3s <> [] then [ SExpr (mk (Rt ("rt_pt3_update", [])) Void) ] else [])
                @ (if List.exists (fun n -> not (List.mem n !beeps) && not (List.mem n !afxs)) !sfxs then [ SExpr (mk (Rt ("rt_sfx_update", [])) Void) ] else [])
                @ (if !afxs <> [] then [ SExpr (mk (Rt ("rt_afx_update", [])) Void) ] else [])
                @ (if !beeps <> [] && !sprite_mode <> "masked" then [ SExpr (mk (Rt ("rt_beep_update", [])) Void) ] else []) in
  beep_after_flush := !beeps <> [] && !sprite_mode = "masked";
  (* Scroller hardware: its frame-interrupt half first (the scroll the
     sprites take, the HUD table until the split) *)
  (* a BitmapWorld scroll (lib.ml): its runtime's constants, __ZBW_* *)
  let zbw = Hashtbl.fold (fun name (d, _) acc -> match d with
      | GConst (v, _, _) when String.starts_with ~prefix:"__ZBW_" name || String.starts_with ~prefix:"__ZXP_" name ->
        (String.sub name 2 (String.length name - 2), int_of 0 (eval [] v)) :: acc
      | _ -> acc) globals [] in
  (* the MSX: the controls read first thing in the frame interrupt
     (msxdsl's rt_input_latch); wait frame takes them *)
  let latch = if !uses_input && not !Controls.custom && not (String.starts_with ~prefix:"zx" !build_target)
    then [ SExpr (mk (Rt ("zt_input_latch", [])) Void) ] else [] in
  let players = latch @ List.filter_map (fun s -> if s.s_hw then Some (SExpr (mk (Rt (spre s "zh_vblank", [])) Void)) else None) !scrollers
                @ (if List.mem_assoc "ZBW_EB" zbw then [ SExpr (mk (Rt ("zbw_vblank", [])) Void) ] else [])
                (* a PixelScroll (the 128K): the screen its flush posted *)
                @ (if List.mem_assoc "ZXP_ROWS" zbw then [ SExpr (mk (Rt ("zxp_vblank", [])) Void) ] else [])
                (* the 128K's vertical scroller: the screen its swap made the shown one *)
                @ (if !build_target = "zx128" && List.exists (fun s -> not s.s_x) !scrollers
                   then [ SExpr (mk (Rt ("zs2_vblank", [])) Void) ] else [])
                @ (if !canvas <> None && not (String.starts_with ~prefix:"zx" !build_target && !zx_canvas_pages <> 2)
                   then [ SExpr (mk (Rt ("zt_canvas_vblank", [])) Void) ] else [])
                @ players in
  (* the fixed sprites: their shadow SAT flushed in the frame interrupt,
     after the game's vblank (msxdsl's on_vblank: scenes.vblank, then
     sprites.flush) *)
  let flush_fixed = if !fixed_top > 0 then [ SExpr (mk (Rt ("rt_sprites_flush", [])) Void) ] else [] in
  (* each scene's vblank: (msxdsl's scenes.vblank) the shown one's, after
     the scroller's half of the interrupt (zh_vblank) and the players *)
  let scene_vblanks = List.filter_map (fun x -> match x.sc_vblank with
      | Some p -> Some (SIf (mk (Cmp ("==", mk (V zt_scene) U8, mk (K (x.sc_index + 1)) U8)) Bool,
                             [ SExpr (mk (Callp (p, [])) Void) ], []))
      | None -> None) !scenes in
  let players = players @ scene_vblanks in
  if !fixed_top > 0 && !uses_dl then err 0 "the fixed sprites (actor … slot N) and the display list (draw without slot) in one game: not yet";
  let players = if flush_fixed <> [] && vblank = None then players @ flush_fixed else players in
  let vblank = match vblank, players with
    | Some p, _ when flush_fixed <> [] -> p.body <- players @ p.body @ flush_fixed; Some p
    | _, [] -> vblank
    | Some p, _ -> p.body <- players @ p.body; Some p
    | None, _ -> let p = new_proc "vblank" "p_vblank" None 0 in p.body <- players; Some p in
  (* the scenes' vblank procs: reached from the interrupt *)
  (match vblank with
   | Some p -> List.iter (fun x -> match x.sc_vblank with
       | Some q -> if not (List.mem q.pname p.calls) then p.calls <- q.pname :: p.calls
       | None -> ()) !scenes
   | None -> ());
  let globals_l = Hashtbl.fold (fun _ (d, _) acc -> match d with GVar s -> s :: acc | _ -> acc) globals [] in
  let globals_l = globals_l @ List.concat_map (fun (_, a) -> a.alive :: List.map snd a.afields) !actors in
  let globals_l = globals_l @ (if !scenes <> [] || !uses_freeze then [ zt_scene; zt_next; zt_timer; zt_frozen ] else [])
                  @ (if !uses_over_t then [ zt_over_t ] else []) in
  let globals_l = globals_l @ (if !scrollers <> [] then [ zs_auto_off; zs_moved; zs_autot; zs_carry_i ] else []) in
  let globals_l = globals_l @ [ zt_draw_f ] @ iso_cbuf () @ iso_face_globals () in
  let globals_l = globals_l @ List.concat_map (fun (_, im) -> [ im.im_page; im.im_y ]) !images in
  let globals_l = globals_l @ (if !canvas <> None then [ zc_front; zc_back; zc_posted ] else []) in
  let globals_l = globals_l @ List.concat_map (fun x -> List.map fst x.sc_vars) !scenes in
  let globals_l = globals_l @ List.concat_map (fun (_, w) -> [ w.w_room; w.w_taken; w.w_cur; w.w_rx; w.w_ry; w.w_scene; w.w_ex; w.w_ey ]
      @ List.concat (List.mapi (fun i (_, _, every) ->
          (* msxdsl's anim_t: its period at boot, never reset *)
          [ { sname = Printf.sprintf "zw_at%d" i; label = Printf.sprintf "zw_at%d" i; sty = U8; owner = ""; init = Some (VInt every); rom = [] };
            { sname = Printf.sprintf "zw_ai%d" i; label = Printf.sprintf "zw_ai%d" i; sty = U8; owner = ""; init = None; rom = [] } ]) w.w_anims)) !worlds in
  (* a scroller on the Spectrum: the view's buffer, which zw_rows draws *)
  let globals_l = globals_l @ (if !song_buf > 0 then [ { sname = "zt_song_buf"; label = "zt_song_buf"; sty = Arr (U8, !song_buf);
                                                           owner = ""; init = None; rom = [] } ] else []) in
  let globals_l = globals_l @ (if String.starts_with ~prefix:"zx" !build_target then
                                 List.map (fun s -> { sname = "zw_room"; label = "zw_room"; sty = Arr (U8, 32 * s.s_rows);
                                                      owner = ""; init = None; rom = [] }) !scrollers else []) in
  (* the SCC's waves (runtime/scc.asm): 32 bytes each, then a decay each;
     a square when the program has none *)
  if !scc_songs <> [] then begin
    if !waves = [] then waves := [ ("square", List.init 32 (fun i -> if i < 16 then 112 else -112), 0) ];
    if !Mml.wave_max >= List.length !waves then
      err 0 "an SCC song plays @%d: the program has %d wave%s (@0 the first)" !Mml.wave_max (List.length !waves)
        (if List.length !waves = 1 then "" else "s");
    let tbl name l = Hashtbl.replace globals name (GRom { sname = name; label = "t_" ^ name; sty = Rom (U8, List.length l); owner = "";
                                                           init = None; rom = List.map (fun v -> VInt (v land 0xFF)) l }, 0) in
    tbl "__scc_waves" (List.concat_map (fun (_, l, _) -> l) !waves);
    tbl "__scc_decay" (List.map (fun (_, _, d) -> d) !waves);
    (* the songs in the audio bank: the waves there too (the player and
       the flush read them with the audio bank in page 2) *)
    if List.exists (fun n -> List.exists (fun ((x : sym), _) -> x.sname = n) !audio) !scc_songs then
      List.iter (fun n -> match Hashtbl.find globals n with
          | GRom x, _ -> audio := (x, 0) :: !audio | _ -> ()) [ "__scc_waves"; "__scc_decay" ]
  end;
  (* packed songs: every one of the program's (the player unpacks each) *)
  if !packed_songs <> [] then
    (match List.filter (fun n -> not (List.mem n !packed_songs) && not (List.mem_assoc n !pt3s)
                                 && not (List.mem n !scc_songs) && not (List.mem n !beeper_songs)) !songs with
     | n :: _ -> err 0 "song %s: not packed, %s is: every song of the program packed, or none (the player unpacks each)"
                   n (List.hd !packed_songs)
     | [] -> ());
  (* the large sprites' banks first (the audio bank takes another) *)
  let fig_rom, fig_banks = fig_layout ~second_screen:!bank7 in
  iso_banks := [];
  iso_blk_bank := None;
  (* the audio bank: every song and effect, or none (the players read one
     bank); the first with room, after the images (SPEC B3, B9) *)
  (match !audio, !audio_not with
   | [], _ -> ()
   | (_, l) :: _, (n, _) :: _ -> err l "bank auto on a song or an effect: every one in the audio bank (%s has no bank auto)" n
   | (_, l) :: _, [] ->
     let syms = List.sort_uniq (fun a b -> compare a.label b.label) (List.map fst !audio) in
     audio_labels := List.map (fun s -> s.label) syms;
     if !build_target = "zx128" then
       (* the 128K: the first of the banks at 0xC000 the program does not
          name (bank auto's code fits around it); the tables stay among
          the program's, gen writes them in the bank *)
       audio_bank := (match List.filter (fun b -> not (List.mem b !reserved_banks)) [ 1; 3; 4; 6; 7 ] with
           | b :: _ -> b | [] -> err l "the audio bank: the program names every bank of the 128K")
     else if String.starts_with ~prefix:"zx" !build_target then audio_labels := []   (* the 48K: the program's memory *)
     else begin
       if !megarom = 0 then err l "bank auto on a song or an effect: a MegaROM's (game … megarom N)";
       let size s = match s.sty with Rom (U8, _) -> List.length s.rom | _ -> 2 * List.length s.rom in
       let b = alloc_bank l "the audio bank (the songs and effects)" (List.fold_left (fun a s -> a + size s) 0 syms) in
       List.iter (fun s -> banked := (b, s.label) :: !banked) syms;
       audio_bank := b
     end);
  (* every font's characters (rt_font puts the BIOS's back) *)
  if !font_codes <> [] then
    define "zt_font_codes" (GRom { sname = "zt_font_codes"; label = "zt_font_codes"; sty = Rom (U8, List.length !font_codes + 1);
                                   owner = ""; init = None; rom = List.map (fun b -> VInt b) (!font_codes @ [ 0 ]) }) 0;
  (* (an sfx … from K's label is inside another's table: no table of its own) *)
  let tables = Hashtbl.fold (fun _ (d, _) acc -> match d with GRom s when not (String.contains s.label '+') -> s :: acc | _ -> acc) globals [] in
  let banked_syms = List.filter_map (fun (b, l) -> Option.map (fun s -> b, s) (List.find_opt (fun s -> s.label = l) tables)) !banked in
  let tables = List.filter (fun s -> not (List.mem_assoc s.label (List.map (fun (b, l) -> l, b) !banked))) tables in
  let by_name l = List.sort (fun a b -> compare a.sname b.sname) l in
  (* (after the large sprites' banks and the songs': the isometric
     pictures take the banks left) *)
  let iso_roms = List.map iso_rom !iso_worlds in
  { title = !title; targets = !targets; rom_size = !rom_size * 1024; megarom = !megarom; scc = !scc; banked = banked_syms; audio_bank = !audio_bank; audio_tables = !audio_labels;
    sbank = (match !scrollers with s :: _ -> s.s_bank | [] -> 0);
    fixed_top = !fixed_top;
    bank7 = !bank7; sc8 = !sc8; tbtext = !tbtext;
    globals = by_name globals_l; tables = by_name tables; strings = List.rev !strings;
    (* the tiles' tables: those nothing reads (a font's tiles, its own
       table has their glyphs; on the Spectrum the MSX's patterns and
       colours, its own load and cells reading others): gen leaves them out *)
    prunable = List.concat_map (fun t -> [ "t_" ^ t ^ "_pat"; "t_" ^ t ^ "_col"; "t_" ^ t ^ "_map" ])
        (List.sort_uniq compare (List.map fst !tilesets
                                 @ (match !game_font with Some f -> [ f.Syntax.ftiles ] | None -> [])
                                 @ List.filter_map (fun x -> Option.map (fun (f : Syntax.font) -> f.ftiles) x.sc_decl.Syntax.sfont) !scenes));
    procs = main :: (match vblank with Some v -> [ v ] | None -> [])
            @ List.sort (fun a b -> compare a.pname b.pname) (!typed @ !helpers);
    vblank; uses_ticks = !uses_ticks || vblank <> None;
    line_irq = (let splits = List.filter_map (fun s -> if s.s_hw && hw_split s <> None then Some (spre s "zh_split") else None) !scrollers
                             @ (if List.mem_assoc "ZBW_EB" zbw then [ "zbw_split" ] else []) in
                let line = match List.find_opt (fun s -> s.s_hw) !scrollers with
                  | Some s -> hw_split s
                  | None -> List.assoc_opt "ZBW_SPLIT" zbw in
                match splits, line with
                | [], _ | _, None -> None
                | [ one ], Some l -> Some (l, one)
                | _, Some l -> Some (l, "zt_splits"));
    zt_splits = (let splits = List.filter_map (fun s -> if s.s_hw && hw_split s <> None then Some (spre s "zh_split") else None) !scrollers
                              @ (if List.mem_assoc "ZBW_EB" zbw then [ "zbw_split" ] else []) in
                 if List.length splits > 1 then splits else []);
    sprite_bytes = !sprite_bytes; sprite_groups = List.map (fun (g, (_, b)) -> g, !b) !sprite_groups;
    sprite_group_banks = !group_banks; uses_input = !uses_input; controls = !Controls.custom; uses_dl = !uses_dl;
    fig_rom; fig_banks = (let iso = List.map (fun (bk, t) -> bk, Buffer.contents t) !iso_banks in
                          (* a bank shared (the figures', then the pictures): one text *)
                          List.map (fun (bk, t) -> bk, t ^ (try List.assoc bk iso with Not_found -> "")) fig_banks
                          @ List.filter (fun (bk, _) -> not (List.mem_assoc bk fig_banks)) iso);
    extra_rom = String.concat "" (List.map (fun (_, w) -> world_rom w) !worlds @ List.map scroller_rom (List.filter (fun s -> s.s_pfx = "") !scrollers)
                                  @ iso_roms);
    scroll_b = List.exists (fun s -> s.s_pfx <> "") !scrollers;
    sbank_b = (match List.find_opt (fun s -> s.s_pfx <> "") !scrollers with Some s -> s.s_bank | None -> 0);
    extra_rom_b = (match List.find_opt (fun s -> s.s_pfx <> "") !scrollers with Some s -> rename_b (scroller_rom s) | None -> "");
    stage_roms = (match List.find_opt (fun s -> s.s_pfx = "") !scrollers with
        | Some s when s.s_stages <> [] -> List.mapi (fun k x -> s.s_bank + k + 1, stage_text (k + 2) (scroller_rom s) (scroller_rom x)) s.s_stages
        | _ -> []);
    spr2 = !spr2_blocks;
    equates = zbw @ List.concat_map (fun s -> if s.s_pfx = "" then scroller_equates s
                                else List.map (fun (n, v) -> rename_b n, v) (hw_equates s)) !scrollers @ List.concat_map (fun (_, w) ->
        [ "ZW_TOP8", w.w_top * 8; "ZW_H8", w.w_h * 8; "ZW_SIZE", 32 * w.w_h; "ZW_TB", 4 * w.w_h; "ZW_EMPTY", w.w_empty; "ZW_TBASE", 128;
          "ZW_TAKEN", 4 * w.w_h * w.w_cols * w.w_rows + 2 * ((w.w_once + 15) / 16); "ZW_NT", List.length w.w_tiles.ts_names ]
        @ (if world_after w then [ "ZW_AFTER", 1 ] else [])) !worlds
      @ List.concat_map (fun (_, i) -> [ "ZI_X", i.i_x; "ZI_Y", i.i_y; "ZI_Z", i.i_z; "ZI_OXB", iso_oxb i; "ZI_OY", iso_oy i;
                                         "ZI_ATTR", i.i_attr ]) !iso_worlds
      @ (if !iso_banks <> [] then [ "ZI_BANKED", 1 ] else [])
      @ (if List.exists (fun (_, i) -> i.i_shifts = 4) !iso_worlds then [ "ZI_SH4", 1 ] else [])
      @ (if List.exists (fun (_, i) -> List.exists (fun (t, _) -> t <> 255) i.i_tops) !iso_worlds then [ "ZI_COMP", 1 ] else [])
      @ (match !iso_blk_bank with Some bk -> [ "ZI_BLKB", bk ] | None -> [])
      @ (if List.exists (fun (_, i) -> i.i_once) !iso_worlds then [ "ZI_ONCE", 1 ] else [])
      @ (if List.exists (fun (_, i) -> List.exists (fun k -> k >= 0) i.i_flip) !iso_worlds then [ "ZI_FLIP", 1 ] else [])
      @ (if List.exists (fun (_, i) -> i.i_dark) !iso_worlds then [ "ZI_DARK", 1 ] else [])
      @ (match List.find_opt (fun (_, i) -> i.i_faces <> []) !iso_worlds with
         | Some (_, i) -> [ "ZI_FACE", 1; "ZI_FACE1", List.length i.i_blocks + 1 ]
         | None -> [])
      @ (if !uses_volume then [ "ZT_SNDATT", 1 ] else [])
      @ (if !uses_repeat then [ "ZT_SFXREP", 1 ] else [])
      @ (if !uses_mixed then [ "ZT_SFXMIX", 1 ] else [])
      @ (if !Mml.any_tones then [ "ZT_TONES", 1 ] else [])
      @ (if !Mml.any_echo then [ "ZT_ECHO", 1 ] else [])
      @ (if !packed_songs <> [] then [ "ZT_SONGZ", 1 ] else [])
      @ (if !music_resume then [ "ZT_MUSRES", 1 ] else [])
      @ (if !iso_built then [ "ZI_RBUF", 1 ] else []);
    clash = !sprite_mode = "clash"; masked = !sprite_mode = "masked" && String.starts_with ~prefix:"zx" !build_target; uses_s5 = !uses_s5 || !Lib.bitmap_rooms <> [];
    cells = !msx_cells }
