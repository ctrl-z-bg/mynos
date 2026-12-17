(* Zeta's Z80 assembler (zasm.mli).

   A source is split into lines once; then passes run over them until
   every symbol keeps its value from one pass to the next and none is
   missing (a forward reference reads 0 the first time). The last pass
   checks the ranges, the assertions and the relative jumps, and keeps the
   bytes. Sizes never depend on values (an instruction's length is fixed
   by its form), so two or three passes settle a program; [ds], [org] and
   [dup] counts that depend on later labels settle too, or the assembler
   says they do not. *)

exception Error of string * int * string

type output = {
  bytes : string;
  symbols : (string * int) list;
  messages : string list;
}

(* an error at the line being assembled; [Error] gets the file and line *)
exception Fail of string
let fail fmt = Printf.ksprintf (fun m -> raise (Fail m)) fmt

(* ---------------------------------------------------------------- lexing *)

type tok =
  | Num of int
  | Id of string                     (* as written; af' is one *)
  | Str of string                    (* "…" or '…' *)
  | Sym of string                    (* operators, parentheses, comma *)
  | Dollar

let is_digit c = c >= '0' && c <= '9'
let is_hex c = is_digit c || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
let is_id_start c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_' || c = '.' || c = '@'
let is_id c = is_id_start c || is_digit c || c = '?'

let digits base s =
  if s = "" then fail "a number without digits";
  String.fold_left (fun v c ->
      let d = match c with
        | '0' .. '9' -> Char.code c - 48
        | 'a' .. 'f' -> Char.code c - 87
        | 'A' .. 'F' -> Char.code c - 55
        | '_' -> -1
        | _ -> fail "%C is not a digit" c in
      if d < 0 then v
      else if d >= base then fail "%C is not a base-%d digit" c base
      else v * base + d) 0 s

(* 42, 0x2A, 2Ah, 0b101010, 101010b *)
let number s =
  let n = String.length s and l = String.lowercase_ascii s in
  let bin t = t <> "" && String.for_all (fun c -> c = '0' || c = '1' || c = '_') t in
  if n > 2 && String.sub l 0 2 = "0x" then digits 16 (String.sub s 2 (n - 2))
  else if n > 2 && String.sub l 0 2 = "0b" && bin (String.sub s 2 (n - 2)) then digits 2 (String.sub s 2 (n - 2))
  else if l.[n - 1] = 'h' then digits 16 (String.sub s 0 (n - 1))
  else if l.[n - 1] = 'b' && bin (String.sub s 0 (n - 1)) then digits 2 (String.sub s 0 (n - 1))
  else digits 10 s

let escape c = match c with
  | 'n' -> '\n' | 't' -> '\t' | 'r' -> '\r' | '0' -> '\000' | 'a' -> '\007'
  | 'b' -> '\b' | 'e' -> '\027' | 'f' -> '\012' | 'v' -> '\011'
  | c -> c

let tokens s =
  let n = String.length s in
  let value_before = function
    | Num _ :: _ | Id _ :: _ | Str _ :: _ | Dollar :: _ | Sym ")" :: _ | Sym "]" :: _ -> true
    | _ -> false in
  let rec go i acc =
    if i >= n then List.rev acc
    else
      let c = s.[i] in
      let run i p = let j = ref i in while !j < n && p s.[!j] do incr j done; !j in
      match c with
      | ' ' | '\t' | '\r' -> go (i + 1) acc
      | '"' ->
        let b = Buffer.create 16 in
        let rec str j =
          if j >= n then fail "a string without its closing quote"
          else match s.[j] with
            | '"' -> j + 1
            | '\\' when j + 1 < n -> Buffer.add_char b (escape s.[j + 1]); str (j + 2)
            | ch -> Buffer.add_char b ch; str (j + 1) in
        let j = str (i + 1) in
        go j (Str (Buffer.contents b) :: acc)
      | '\'' ->
        let j = match String.index_from_opt s (i + 1) '\'' with
          | Some j -> j | None -> fail "a character without its closing quote" in
        go (j + 1) (Str (String.sub s (i + 1) (j - i - 1)) :: acc)
      | '$' when i + 1 < n && is_hex s.[i + 1] ->
        let j = run (i + 1) is_hex in go j (Num (digits 16 (String.sub s (i + 1) (j - i - 1))) :: acc)
      | '$' -> go (i + 1) (Dollar :: acc)
      | '#' when i + 1 < n && is_hex s.[i + 1] ->
        let j = run (i + 1) is_hex in go j (Num (digits 16 (String.sub s (i + 1) (j - i - 1))) :: acc)
      | '%' when not (value_before acc) && i + 1 < n && (s.[i + 1] = '0' || s.[i + 1] = '1') ->
        let j = run (i + 1) (fun c -> c = '0' || c = '1' || c = '_') in
        go j (Num (digits 2 (String.sub s (i + 1) (j - i - 1))) :: acc)
      | '0' .. '9' ->
        let j = run i (fun c -> is_hex c || c = 'x' || c = 'X' || c = 'h' || c = 'H' || c = '_') in
        go j (Num (number (String.sub s i (j - i))) :: acc)
      | c when is_id_start c ->
        let j = run i is_id in
        let w = String.sub s i (j - i) in
        if String.lowercase_ascii w = "af" && j < n && s.[j] = '\'' then go (j + 1) (Id (w ^ "'") :: acc)
        else go j (Id w :: acc)
      | '<' | '>' | '=' | '!' | '&' | '|' when i + 1 < n ->
        let two = String.sub s i 2 in
        if List.mem two [ "<<"; ">>"; "<="; ">="; "=="; "!="; "&&"; "||" ] then go (i + 2) (Sym two :: acc)
        else go (i + 1) (Sym (String.make 1 c) :: acc)
      | '+' | '-' | '*' | '/' | '%' | '~' | '(' | ')' | '[' | ']' | ',' | '^' | '<' | '>' | '='
      | '!' | '&' | '|' | ':' ->
        go (i + 1) (Sym (String.make 1 c) :: acc)
      | c -> fail "%C is not understood here" c in
  go 0 []

(* the comment's start: a ';' outside quotes (af' is not a quote) *)
let strip_comment s =
  let n = String.length s in
  let rec scan i quote =
    if i >= n then s
    else match s.[i], quote with
      | ';', None -> String.sub s 0 i
      | ('"' | '\''), None ->
        if s.[i] = '\'' && i >= 2 && String.lowercase_ascii (String.sub s (i - 2) 2) = "af" then scan (i + 1) None
        else scan (i + 1) (Some s.[i])
      | '\\', Some '"' -> scan (i + 2) quote
      | c, Some q when c = q -> scan (i + 1) None
      | _ -> scan (i + 1) quote in
  scan 0 None

(* the operands: tokens split at the commas outside parentheses *)
let split_commas toks =
  let rec go depth cur acc = function
    | [] -> List.rev (List.rev cur :: acc)
    | Sym ("(" | "[") as t :: r -> go (depth + 1) (t :: cur) acc r
    | Sym (")" | "]") as t :: r -> go (depth - 1) (t :: cur) acc r
    | Sym "," :: r when depth = 0 -> go depth [] (List.rev cur :: acc) r
    | t :: r -> go depth (t :: cur) acc r in
  if toks = [] then [] else go 0 [] [] toks

(* ---------------------------------------------------------------- expressions *)

type env = {
  lookup : string -> int option;      (* a full name *)
  scope : string;                     (* the last label that was not local *)
  pc : int;                           (* the line's address: $ *)
  final : bool;
  mutable missing : bool;             (* a name not (yet) defined *)
}

let full_name scope name = if name <> "" && name.[0] = '.' then scope ^ name else name

let eval env toks =
  let toks = ref toks in
  let peek () = match !toks with t :: _ -> Some t | [] -> None in
  let next () = match !toks with t :: r -> toks := r; t | [] -> fail "an expression ends too soon" in
  let truth b = if b then -1 else 0 in
  let binop = function
    | "||" -> Some 1 | "&&" -> Some 2 | "|" -> Some 3 | "^" -> Some 4 | "&" -> Some 5
    | "==" | "!=" | "=" -> Some 6 | "<" | "<=" | ">" | ">=" -> Some 7
    | "<<" | ">>" -> Some 8 | "+" | "-" -> Some 9 | "*" | "/" | "%" -> Some 10
    | _ -> None in
  let apply op a b = match op with
    | "||" -> truth (a <> 0 || b <> 0) | "&&" -> truth (a <> 0 && b <> 0)
    | "|" -> a lor b | "^" -> a lxor b | "&" -> a land b
    | "==" | "=" -> truth (a = b) | "!=" -> truth (a <> b)
    | "<" -> truth (a < b) | "<=" -> truth (a <= b) | ">" -> truth (a > b) | ">=" -> truth (a >= b)
    | "<<" -> a lsl b | ">>" -> a asr b
    | "+" -> a + b | "-" -> a - b | "*" -> a * b
    | "/" | "%" ->
      if b = 0 then (if env.final then fail "division by zero" else 0)
      else if op = "/" then a / b else a mod b
    | _ -> assert false in
  let rec expr min =
    let lhs = ref (unary ()) in
    let rec more () =
      match peek () with
      | Some (Sym op) ->
        (match binop op with
         | Some p when p >= min ->
           ignore (next ());
           let rhs = expr (p + 1) in
           lhs := apply op !lhs rhs; more ()
         | _ -> ())
      | _ -> () in
    more (); !lhs
  and unary () =
    match next () with
    | Sym "-" -> - (unary ())
    | Sym "+" -> unary ()
    | Sym "~" -> lnot (unary ())
    | Sym "!" -> truth (unary () = 0)
    | Id w when String.lowercase_ascii w = "low" && peek () <> None && not (is_op (peek ())) -> unary () land 0xFF
    | Id w when String.lowercase_ascii w = "high" && peek () <> None && not (is_op (peek ())) -> (unary () lsr 8) land 0xFF
    | t -> primary t
  and is_op = function Some (Sym s) -> s <> "(" && s <> "[" && binop s <> None | _ -> false
  and primary = function
    | Num v -> v
    | Dollar -> env.pc
    | Str s when String.length s = 1 -> Char.code s.[0]
    | Str s when String.length s = 2 -> Char.code s.[0] lor (Char.code s.[1] lsl 8)
    | Str s -> fail "the string %S is not a value" s
    | Id w ->
      (match env.lookup (full_name env.scope w) with
       | Some v -> v
       | None -> if env.final then fail "%s is not defined" w else (env.missing <- true; 0))
    | Sym "(" -> let v = expr 0 in (match next () with Sym ")" -> v | _ -> fail "a ( without its )")
    | Sym "[" -> let v = expr 0 in (match next () with Sym "]" -> v | _ -> fail "a [ without its ]")
    | Sym s -> fail "%s cannot start a value" s in
  let v = expr 0 in
  if !toks <> [] then fail "the expression has something after its end";
  v

(* ---------------------------------------------------------------- operands *)

type operand =
  | Reg8 of int                       (* b c d e h l a: 0-5, 7 *)
  | Idx8 of int * int                 (* IXH IXL IYH IYL: prefix, 4 or 5 *)
  | RegI | RegR
  | Reg16 of string                   (* bc de hl sp af af' ix iy *)
  | Ind of string                     (* (bc) (de) (hl) (sp) (c) *)
  | IndIdx of int * tok list          (* (ix+d): prefix, the displacement's tokens *)
  | Mem of tok list                   (* (nn) *)
  | Imm of tok list

let reg8_codes = [ "b", 0; "c", 1; "d", 2; "e", 3; "h", 4; "l", 5; "a", 7 ]
let idx8_codes = [ "ixh", (0xDD, 4); "ixl", (0xDD, 5); "iyh", (0xFD, 4); "iyl", (0xFD, 5);
                   "xh", (0xDD, 4); "xl", (0xDD, 5); "yh", (0xFD, 4); "yl", (0xFD, 5);
                   "hx", (0xDD, 4); "lx", (0xDD, 5); "hy", (0xFD, 4); "ly", (0xFD, 5) ]
let reg16_names = [ "bc"; "de"; "hl"; "sp"; "af"; "af'"; "ix"; "iy" ]
let prefix_of = function "ix" -> 0xDD | _ -> 0xFD

(* the token after the '(' that opens [toks] closes at its end *)
let wrapped toks =
  match toks with
  | Sym "(" :: _ ->
    let rec go depth i = function
      | [] -> false
      | Sym "(" :: r -> go (depth + 1) (i + 1) r
      | Sym ")" :: r -> if depth = 1 then r = [] else go (depth - 1) (i + 1) r
      | _ :: r -> go depth (i + 1) r in
    go 0 0 toks
  | _ -> false

let classify toks =
  let lc = String.lowercase_ascii in
  match toks with
  | [ Id w ] when List.mem_assoc (lc w) reg8_codes -> Reg8 (List.assoc (lc w) reg8_codes)
  | [ Id w ] when lc w = "i" -> RegI
  | [ Id w ] when lc w = "r" -> RegR
  | [ Id w ] when List.mem_assoc (lc w) idx8_codes -> let p, k = List.assoc (lc w) idx8_codes in Idx8 (p, k)
  | [ Id w ] when List.mem (lc w) reg16_names -> Reg16 (lc w)
  | _ when wrapped toks ->
    let inner = List.filteri (fun i _ -> i > 0 && i < List.length toks - 1) toks in
    (match inner with
     | [ Id w ] when List.mem (lc w) [ "bc"; "de"; "hl"; "sp"; "c" ] -> Ind (lc w)
     | [ Id w ] when List.mem (lc w) [ "ix"; "iy" ] -> IndIdx (prefix_of (lc w), [])
     | Id w :: (Sym ("+" | "-") :: _ as d) when List.mem (lc w) [ "ix"; "iy" ] -> IndIdx (prefix_of (lc w), d)
     | _ -> Mem inner)
  | _ -> Imm toks

(* ---------------------------------------------------------------- encoding *)

let check env lo hi v what =
  if env.final && (v < lo || v > hi) then fail "%s %d is out of range (%d to %d)" what v lo hi

(* assemble ~lax: a word out of range wraps (a measuring pass, its
   labels' places all it is for: a bank past 0xFFFF with its jumps long
   may end under 0xFDFD with them short) *)
let lax_words = ref false

let byte env toks = let v = eval env toks in check env (-128) 255 v "the byte"; v land 0xFF
let word env toks =
  let v = eval env toks in
  if not !lax_words then check env (-32768) 65535 v "the word";
  [ v land 0xFF; (v lsr 8) land 0xFF ]
let disp env toks =
  if toks = [] then 0 else (let v = eval env toks in check env (-128) 127 v "the displacement"; v land 0xFF)

(* an 8-bit place: a register, an index half, (hl), (ix+d) *)
type place = R of int | X of int * int | M | MI of int * tok list
let place = function
  | Reg8 r -> Some (R r) | Idx8 (p, k) -> Some (X (p, k)) | Ind "hl" -> Some M
  | IndIdx (p, d) -> Some (MI (p, d)) | _ -> None

let with_place env base shift = function
  | R k -> [ base lor (k lsl shift) ]
  | M -> [ base lor (6 lsl shift) ]
  | X (p, k) -> [ p; base lor (k lsl shift) ]
  | MI (p, d) -> [ p; base lor (6 lsl shift); disp env d ]

let rp_code = function "bc" -> 0 | "de" -> 1 | "hl" | "ix" | "iy" -> 2 | "sp" -> 3 | "af" -> 3 | r -> fail "%s cannot be used here" r
let alu_codes = [ "add", 0; "adc", 1; "sub", 2; "sbc", 3; "and", 4; "xor", 5; "or", 6; "cp", 7 ]
let rot_codes = [ "rlc", 0; "rrc", 1; "rl", 2; "rr", 3; "sla", 4; "sra", 5; "sll", 6; "sli", 6; "srl", 7 ]
let cond_codes = [ "nz", 0; "z", 1; "nc", 2; "c", 3; "po", 4; "pe", 5; "p", 6; "m", 7 ]

let cond_of = function
  | Reg8 1 -> Some 3
  | Imm [ Id w ] -> List.assoc_opt (String.lowercase_ascii w) cond_codes
  | _ -> None

let simple = [
  "nop", [ 0x00 ]; "rlca", [ 0x07 ]; "rrca", [ 0x0F ]; "rla", [ 0x17 ]; "rra", [ 0x1F ];
  "daa", [ 0x27 ]; "cpl", [ 0x2F ]; "scf", [ 0x37 ]; "ccf", [ 0x3F ]; "halt", [ 0x76 ];
  "exx", [ 0xD9 ]; "di", [ 0xF3 ]; "ei", [ 0xFB ];
  "neg", [ 0xED; 0x44 ]; "retn", [ 0xED; 0x45 ]; "reti", [ 0xED; 0x4D ];
  "rrd", [ 0xED; 0x67 ]; "rld", [ 0xED; 0x6F ];
  "ldi", [ 0xED; 0xA0 ]; "cpi", [ 0xED; 0xA1 ]; "ini", [ 0xED; 0xA2 ]; "outi", [ 0xED; 0xA3 ];
  "ldd", [ 0xED; 0xA8 ]; "cpd", [ 0xED; 0xA9 ]; "ind", [ 0xED; 0xAA ]; "outd", [ 0xED; 0xAB ];
  "ldir", [ 0xED; 0xB0 ]; "cpir", [ 0xED; 0xB1 ]; "inir", [ 0xED; 0xB2 ]; "otir", [ 0xED; 0xB3 ];
  "lddr", [ 0xED; 0xB8 ]; "cpdr", [ 0xED; 0xB9 ]; "indr", [ 0xED; 0xBA ]; "otdr", [ 0xED; 0xBB ];
]

let bad mn = fail "%s: these operands are not a Z80 instruction" mn

let encode env mn ops =
  let nn e = word env e in
  let alu code = function
    | Imm e -> [ 0xC6 lor (code lsl 3); byte env e ]
    | o -> (match place o with Some p -> with_place env (0x80 lor (code lsl 3)) 0 p | None -> bad mn) in
  let rel e size =
    let target = eval env e in
    let d = target - (env.pc + size) in
    if env.final && (d < -128 || d > 127) then fail "%s: the target is %d bytes away (-128 to 127)" mn d;
    d land 0xFF in
  match mn, ops with
  | _, [] when List.mem_assoc mn simple -> List.assoc mn simple
  (* ---- loads *)
  | "ld", [ a; b ] ->
    (match a, b with
     | Reg8 7, Ind "bc" -> [ 0x0A ] | Reg8 7, Ind "de" -> [ 0x1A ]
     | Ind "bc", Reg8 7 -> [ 0x02 ] | Ind "de", Reg8 7 -> [ 0x12 ]
     | Reg8 7, Mem e -> 0x3A :: nn e | Mem e, Reg8 7 -> 0x32 :: nn e
     | Reg8 7, RegI -> [ 0xED; 0x57 ] | Reg8 7, RegR -> [ 0xED; 0x5F ]
     | RegI, Reg8 7 -> [ 0xED; 0x47 ] | RegR, Reg8 7 -> [ 0xED; 0x4F ]
     | Reg16 ("bc" | "de" | "hl" | "sp" as r), Imm e -> (0x01 lor (rp_code r lsl 4)) :: nn e
     | Reg16 ("ix" | "iy" as r), Imm e -> prefix_of r :: 0x21 :: nn e
     | Reg16 "hl", Mem e -> 0x2A :: nn e
     | Reg16 ("ix" | "iy" as r), Mem e -> prefix_of r :: 0x2A :: nn e
     | Reg16 ("bc" | "de" | "sp" as r), Mem e -> 0xED :: (0x4B lor (rp_code r lsl 4)) :: nn e
     | Mem e, Reg16 "hl" -> 0x22 :: nn e
     | Mem e, Reg16 ("ix" | "iy" as r) -> prefix_of r :: 0x22 :: nn e
     | Mem e, Reg16 ("bc" | "de" | "sp" as r) -> 0xED :: (0x43 lor (rp_code r lsl 4)) :: nn e
     | Reg16 "sp", Reg16 "hl" -> [ 0xF9 ]
     | Reg16 "sp", Reg16 ("ix" | "iy" as r) -> [ prefix_of r; 0xF9 ]
     | _, Imm e ->
       (match place a with
        | Some p -> with_place env 0x06 3 p @ [ byte env e ]
        | None -> bad mn)
     | _ ->
       (match place a, place b with
        | Some M, Some M -> bad mn
        | Some (R x), Some (R y) -> [ 0x40 lor (x lsl 3) lor y ]
        | Some (R x), Some M -> [ 0x46 lor (x lsl 3) ]
        | Some M, Some (R y) -> [ 0x70 lor y ]
        | Some (R x), Some (MI (p, d)) -> [ p; 0x46 lor (x lsl 3); disp env d ]
        | Some (MI (p, d)), Some (R y) -> [ p; 0x70 lor y; disp env d ]
        | Some (X (p, k)), Some (R y) when y <> 4 && y <> 5 -> [ p; 0x40 lor (k lsl 3) lor y ]
        | Some (R x), Some (X (p, k)) when x <> 4 && x <> 5 -> [ p; 0x40 lor (x lsl 3) lor k ]
        | Some (X (p, k)), Some (X (q, j)) when p = q -> [ p; 0x40 lor (k lsl 3) lor j ]
        | _ -> bad mn))
  (* ---- arithmetic *)
  | "add", [ Reg16 "hl"; Reg16 ("bc" | "de" | "hl" | "sp" as r) ] -> [ 0x09 lor (rp_code r lsl 4) ]
  | "add", [ Reg16 ("ix" | "iy" as x); Reg16 r ] when r = x || List.mem r [ "bc"; "de"; "sp" ] ->
    [ prefix_of x; 0x09 lor (rp_code r lsl 4) ]
  | "adc", [ Reg16 "hl"; Reg16 ("bc" | "de" | "hl" | "sp" as r) ] -> [ 0xED; 0x4A lor (rp_code r lsl 4) ]
  | "sbc", [ Reg16 "hl"; Reg16 ("bc" | "de" | "hl" | "sp" as r) ] -> [ 0xED; 0x42 lor (rp_code r lsl 4) ]
  | ("add" | "adc" | "sub" | "sbc" | "and" | "xor" | "or" | "cp"), ([ Reg8 7; x ] | [ x ]) ->
    alu (List.assoc mn alu_codes) x
  | ("inc" | "dec"), [ Reg16 ("bc" | "de" | "hl" | "sp" as r) ] ->
    [ (if mn = "inc" then 0x03 else 0x0B) lor (rp_code r lsl 4) ]
  | ("inc" | "dec"), [ Reg16 ("ix" | "iy" as r) ] -> [ prefix_of r; if mn = "inc" then 0x23 else 0x2B ]
  | ("inc" | "dec"), [ o ] ->
    (match place o with Some p -> with_place env (if mn = "inc" then 0x04 else 0x05) 3 p | None -> bad mn)
  (* ---- stack, exchanges *)
  | ("push" | "pop"), (_ :: _ as regs) ->
    List.concat_map (function
        | Reg16 ("bc" | "de" | "hl" | "af" as r) -> [ (if mn = "push" then 0xC5 else 0xC1) lor (rp_code r lsl 4) ]
        | Reg16 ("ix" | "iy" as r) -> [ prefix_of r; if mn = "push" then 0xE5 else 0xE1 ]
        | _ -> bad mn) regs
  | "ex", [ Reg16 "de"; Reg16 "hl" ] -> [ 0xEB ]
  | "ex", [ Reg16 "af"; Reg16 ("af'" | "af") ] -> [ 0x08 ]
  | "ex", [ Ind "sp"; Reg16 "hl" ] -> [ 0xE3 ]
  | "ex", [ Ind "sp"; Reg16 ("ix" | "iy" as r) ] -> [ prefix_of r; 0xE3 ]
  (* ---- jumps *)
  | "jp", [ (Ind "hl" | Reg16 "hl") ] -> [ 0xE9 ]
  | "jp", [ IndIdx (p, []) ] -> [ p; 0xE9 ]
  | "jp", [ Reg16 ("ix" | "iy" as r) ] -> [ prefix_of r; 0xE9 ]
  | "jp", [ Imm e ] -> 0xC3 :: nn e
  | "jp", [ c; Imm e ] -> (match cond_of c with Some k -> (0xC2 lor (k lsl 3)) :: nn e | None -> bad mn)
  | "call", [ Imm e ] -> 0xCD :: nn e
  | "call", [ c; Imm e ] -> (match cond_of c with Some k -> (0xC4 lor (k lsl 3)) :: nn e | None -> bad mn)
  | "ret", [] -> [ 0xC9 ]
  | "ret", [ c ] -> (match cond_of c with Some k -> [ 0xC0 lor (k lsl 3) ] | None -> bad mn)
  | "jr", [ Imm e ] -> [ 0x18; rel e 2 ]
  | "jr", [ c; Imm e ] ->
    (match cond_of c with Some k when k < 4 -> [ 0x20 lor (k lsl 3); rel e 2 ] | _ -> bad mn)
  | "djnz", [ Imm e ] -> [ 0x10; rel e 2 ]
  | "rst", [ Imm e ] ->
    let v = eval env e in
    if v land 0x38 <> v then (if env.final then fail "rst %d: not 0, 8, … 0x38" v);
    [ 0xC7 lor (v land 0x38) ]
  | "im", [ Imm e ] ->
    (match eval env e with
     | 0 -> [ 0xED; 0x46 ] | 1 -> [ 0xED; 0x56 ] | 2 -> [ 0xED; 0x5E ]
     | v -> if env.final then fail "im %d: 0, 1 or 2" v else [ 0xED; 0x46 ])
  (* ---- ports *)
  | "in", [ Reg8 7; Mem e ] -> [ 0xDB; byte env e ]
  | "in", [ Reg8 r; Ind "c" ] -> [ 0xED; 0x40 lor (r lsl 3) ]
  | "in", ([ Imm [ Id ("f" | "F") ]; Ind "c" ] | [ Ind "c" ]) -> [ 0xED; 0x70 ]
  | "out", [ Mem e; Reg8 7 ] -> [ 0xD3; byte env e ]
  | "out", [ Ind "c"; Reg8 r ] -> [ 0xED; 0x41 lor (r lsl 3) ]
  | "out", [ Ind "c"; Imm e ] when eval env e = 0 -> [ 0xED; 0x71 ]
  (* ---- the CB group *)
  | _, _ when List.mem_assoc mn rot_codes ->
    let y = List.assoc mn rot_codes lsl 3 in
    (match ops with
     | [ o ] ->
       (match place o with
        | Some (R r) -> [ 0xCB; y lor r ]
        | Some M -> [ 0xCB; y lor 6 ]
        | Some (MI (p, d)) -> [ p; 0xCB; disp env d; y lor 6 ]
        | _ -> bad mn)
     | [ IndIdx (p, d); Reg8 r ] -> [ p; 0xCB; disp env d; y lor r ]
     | _ -> bad mn)
  | ("bit" | "res" | "set"), (Imm b :: o :: copy) ->
    let n = eval env b in
    if env.final && (n < 0 || n > 7) then fail "%s %d: the bit is 0 to 7" mn n;
    let x = match mn with "bit" -> 0x40 | "res" -> 0x80 | _ -> 0xC0 in
    let y = x lor ((n land 7) lsl 3) in
    (match place o, copy with
     | Some (R r), [] -> [ 0xCB; y lor r ]
     | Some M, [] -> [ 0xCB; y lor 6 ]
     | Some (MI (p, d)), [] -> [ p; 0xCB; disp env d; y lor 6 ]
     | Some (MI (p, d)), [ Reg8 r ] when mn <> "bit" -> [ p; 0xCB; disp env d; y lor r ]
     | _ -> bad mn)
  | _ -> if List.mem_assoc mn simple then bad mn else fail "%s is not a Z80 instruction or a directive" mn

(* ---------------------------------------------------------------- lines *)

type line = {
  num : int;
  label : string option;
  op : string;                        (* lowercase; "" for none *)
  args : string;
}

let parse_lines text =
  let lines = String.split_on_char '\n' text in
  Array.of_list (List.mapi (fun i raw ->
      let s = strip_comment raw in
      let n = String.length s in
      let label, rest =
        if n > 0 && s.[0] <> ' ' && s.[0] <> '\t' && s.[0] <> '\r' then begin
          let j = ref 0 in
          while !j < n && is_id s.[!j] do incr j done;
          if !j = 0 then (None, s)
          else
            let name = String.sub s 0 !j in
            let k = if !j < n && s.[!j] = ':' then !j + 1 else !j in
            (Some name, String.sub s k (n - k))
        end else (None, s) in
      let rest = String.trim rest in
      let m = String.length rest in
      let j = ref 0 in
      while !j < m && (is_id rest.[!j]) do incr j done;
      let op = String.lowercase_ascii (String.sub rest 0 !j) in
      let args = String.trim (String.sub rest !j (m - !j)) in
      (* "name = value" is an equ *)
      let op, args =
        if op = "" && m > 0 && rest.[0] = '=' && label <> None then ("equ", String.trim (String.sub rest 1 (m - 1)))
        else (op, args) in
      { num = i + 1; label; op; args }) lines)

(* ---------------------------------------------------------------- passes *)

type pass = {
  prev : (string, int) Hashtbl.t;     (* the last pass's values *)
  syms : (string, int) Hashtbl.t;     (* this pass's *)
  out : Buffer.t;
  mutable pc : int;
  mutable line_pc : int;              (* $: the address the line starts at *)
  mutable scope : string;
  mutable missing : bool;
  mutable messages : string list;
  final : bool;
}

exception End_of_source

let run_pass file lines prev final =
  let st = { prev; syms = Hashtbl.create 1024; out = Buffer.create 32768; pc = 0; line_pc = 0; scope = "";
             missing = false; messages = []; final } in
  let lookup name =
    match Hashtbl.find_opt st.syms name with
    | Some v -> Some v
    | None -> Hashtbl.find_opt st.prev name in
  let env () = { lookup; scope = st.scope; pc = st.line_pc; final; missing = false } in
  let value toks =
    let e = env () in
    let v = eval e toks in
    if e.missing then st.missing <- true;
    v in
  let emit bytes =
    List.iter (fun b -> Buffer.add_char st.out (Char.unsafe_chr (b land 0xFF))) bytes;
    st.pc <- st.pc + List.length bytes in
  let define name v =
    let full = full_name st.scope name in
    if name.[0] <> '.' then st.scope <- name;
    if Hashtbl.mem st.syms full then fail "%s is defined twice" full;
    Hashtbl.replace st.syms full v in
  (* the line of the block's end, and of an else at the block's depth *)
  let matching i opens closes =
    let rec go j depth els =
      if j >= Array.length lines then fail "%s without its %s" lines.(i).op (List.hd closes)
      else
        let op = lines.(j).op in
        if List.mem op opens then go (j + 1) (depth + 1) els
        else if List.mem op closes then (if depth = 0 then (j, els) else go (j + 1) (depth - 1) els)
        else if op = "else" && depth = 0 && List.mem "endif" closes then go (j + 1) depth (Some j)
        else go (j + 1) depth els in
    go (i + 1) 0 None in
  let rec exec lo hi =
    let i = ref lo in
    while !i < hi do
      let l = lines.(!i) in
      st.line_pc <- st.pc;
      (try
         let toks () = tokens l.args in
         (match l.label with
          | Some name when l.op <> "equ" -> define name st.pc
          | _ -> ());
         (match l.op with
          | "" -> ()
          | "equ" ->
            (match l.label with
             | Some name -> define name (value (toks ()))
             | None -> fail "equ without a label")
          | "org" -> st.pc <- value (toks ())
          | "db" | "defb" | "byte" | "dm" | "defm" ->
            List.iter (function
                | [ Str s ] ->
                  String.iter (fun c -> emit [ Char.code c ]) s
                | t ->
                  let e = env () in
                  let v = eval e t in
                  if e.missing then st.missing <- true;
                  check e (-128) 255 v "the byte";
                  emit [ v ]) (split_commas (toks ()))
          | "dw" | "defw" | "word" ->
            List.iter (fun t ->
                let e = env () in
                let v = eval e t in
                if e.missing then st.missing <- true;
                check e (-32768) 65535 v "the word";
                emit [ v land 0xFF; (v lsr 8) land 0xFF ]) (split_commas (toks ()))
          | "ds" | "defs" | "block" ->
            (match split_commas (toks ()) with
             | [ n ] | [ n; _ ] as l ->
               let count = value n in
               let fill = match l with [ _; f ] -> value f | _ -> 0 in
               if count < 0 then (if final then fail "ds %d: a negative count" count)
               else emit (List.init count (fun _ -> fill))
             | _ -> fail "ds: a count, and a byte to fill with")
          | "if" ->
            let fin, els = matching !i [ "if" ] [ "endif" ] in
            let cond = value (toks ()) <> 0 in
            (match els with
             | Some e -> if cond then exec (!i + 1) e else exec (e + 1) fin
             | None -> if cond then exec (!i + 1) fin);
            i := fin
          | "dup" | "rept" ->
            let fin, _ = matching !i [ "dup"; "rept" ] [ "edup"; "endr" ] in
            let n = value (toks ()) in
            if n < 0 && final then fail "%s %d: a negative count" l.op n;
            for _ = 1 to n do exec (!i + 1) fin done;
            i := fin
          | "else" | "endif" | "edup" | "endr" -> fail "%s without its opening" l.op
          | "assert" ->
            (match split_commas (toks ()) with
             | c :: msg ->
               let v = value c in
               if final && v = 0 then
                 fail "assertion failed%s" (match msg with [ [ Str m ] ] -> ": " ^ m | _ -> "")
             | [] -> fail "assert without a condition")
          | "display" ->
            if final then begin
              let b = Buffer.create 64 in
              let fmt = ref `Hex in
              List.iter (function
                  | [ Str s ] -> Buffer.add_string b s
                  | [ Sym "/"; Id f ] ->
                    fmt := (match String.lowercase_ascii f with "d" -> `Dec | "a" -> `Both | _ -> `Hex)
                  | t ->
                    let v = value t in
                    Buffer.add_string b (match !fmt with
                        | `Dec -> string_of_int v
                        | `Hex -> Printf.sprintf "0x%04X" (v land 0xFFFF)
                        | `Both -> Printf.sprintf "0x%04X, %d" (v land 0xFFFF) v);
                    fmt := `Hex) (split_commas (toks ()));
              st.messages <- Buffer.contents b :: st.messages
            end
          | "end" -> raise End_of_source
          | ("include" | "incbin" | "output" | "device" | "macro" | "struct" | "module") as d ->
            fail "%s is not supported" d
          | mn ->
            let ops = List.map classify (split_commas (toks ())) in
            let e = env () in
            let bytes = encode e mn ops in
            if e.missing then st.missing <- true;
            emit bytes)
       with Fail m -> raise (Error (file, l.num, m)));
      incr i
    done in
  (try exec 0 (Array.length lines) with End_of_source -> ());
  st

let same a b =
  Hashtbl.length a = Hashtbl.length b
  && Hashtbl.fold (fun k v ok -> ok && Hashtbl.find_opt b k = Some v) a true

let assemble ?(file = "") ?(lax = false) text =
  lax_words := lax;
  Fun.protect ~finally:(fun () -> lax_words := false) @@ fun () ->
  let lines = parse_lines text in
  let rec settle prev k =
    let st = run_pass file lines prev false in
    (* settled when no value changed: a name still missing then is
       missing for good, and the last pass says which *)
    if same st.syms prev && (not st.missing || k > 1) then st.syms
    else if k >= 30 then raise (Error (file, 0, "the values do not settle (a count or org that depends on itself?)"))
    else settle st.syms (k + 1) in
  let syms = settle (Hashtbl.create 1) 1 in
  let st = run_pass file lines syms true in
  let symbols = List.sort compare (Hashtbl.fold (fun k v acc -> (k, v) :: acc) st.syms []) in
  { bytes = Buffer.contents st.out; symbols; messages = List.rev st.messages }

let sym_file syms =
  String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: EQU 0x%08lX\n" k (Int32.of_int v)) syms)
