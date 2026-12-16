(* PDF's objects (ISO 32000-1, 7.3) and their syntax: a lexer over a string
   and a parser of objects, shared by the file's body (indirect objects,
   references) and by content streams (operands, then an operator). Tolerant
   as readers must be: a stray delimiter is skipped, an unterminated string
   ends at the end of the data. No input or output. *)

type t =
  | Null
  | Bool of bool
  | Int of int
  | Real of float
  | Str of string
  | Name of string
  | Array of t array
  | Dict of dict
  | Ref of int * int
  | Stream of stream

and dict = (string * t) list

and stream = {
  sdict : dict;
  sdata : string;        (* the string holding the stream's bytes, still encoded *)
  soff : int;
  slen : int;
  sobj : int * int;      (* the indirect object it is (its encryption key's) *)
}

exception Syntax of string

let syntax fmt = Printf.ksprintf (fun s -> raise (Syntax s)) fmt

(* ---- the lexer ---- *)

type token =
  | TInt of int
  | TReal of float
  | TStr of string
  | TName of string
  | TKw of string          (* true, false, null, R, obj, stream, an operator *)
  | TArr                    (* [ *)
  | TEndArr                 (* ] *)
  | TDict                   (* << *)
  | TEndDict                (* >> *)
  | TBrace                  (* { *)
  | TEndBrace               (* } *)
  | TEof

type lexer = { s : string; mutable pos : int; lim : int }

let lexer ?(pos = 0) ?lim s = { s; pos; lim = (match lim with Some l -> l | None -> String.length s) }

let is_space = function ' ' | '\n' | '\r' | '\t' | '\012' | '\000' -> true | _ -> false
let is_delim = function '(' | ')' | '<' | '>' | '[' | ']' | '{' | '}' | '/' | '%' -> true | _ -> false
let is_regular c = not (is_space c || is_delim c)

let skip_space l =
  let s = l.s and lim = l.lim in
  let rec go p =
    if p >= lim then p
    else match String.unsafe_get s p with
      | ' ' | '\n' | '\r' | '\t' | '\012' | '\000' -> go (p + 1)
      | '%' ->
        let rec eol q = if q >= lim then q else match String.unsafe_get s q with '\n' | '\r' -> q | _ -> eol (q + 1) in
        go (eol p)
      | _ -> p in
  l.pos <- go l.pos

let hexval c = match c with
  | '0' .. '9' -> Char.code c - 48
  | 'a' .. 'f' -> Char.code c - 87
  | 'A' .. 'F' -> Char.code c - 55
  | _ -> -1

(* a literal string, from after its "(" *)
let literal l =
  let s = l.s and lim = l.lim in
  let b = Buffer.create 32 in
  let rec go p depth =
    if p >= lim then p
    else match String.unsafe_get s p with
      | '(' -> Buffer.add_char b '('; go (p + 1) (depth + 1)
      | ')' -> if depth = 0 then p + 1 else (Buffer.add_char b ')'; go (p + 1) (depth - 1))
      | '\\' when p + 1 < lim ->
        let c = String.unsafe_get s (p + 1) in
        (match c with
         | 'n' -> Buffer.add_char b '\n'; go (p + 2) depth
         | 'r' -> Buffer.add_char b '\r'; go (p + 2) depth
         | 't' -> Buffer.add_char b '\t'; go (p + 2) depth
         | 'b' -> Buffer.add_char b '\b'; go (p + 2) depth
         | 'f' -> Buffer.add_char b '\012'; go (p + 2) depth
         | '\r' -> if p + 2 < lim && s.[p + 2] = '\n' then go (p + 3) depth else go (p + 2) depth
         | '\n' -> go (p + 2) depth
         | '0' .. '7' ->
           let rec oct q v n = if n < 3 && q < lim && s.[q] >= '0' && s.[q] <= '7'
             then oct (q + 1) (v * 8 + Char.code s.[q] - 48) (n + 1) else (q, v) in
           let q, v = oct (p + 1) 0 0 in
           Buffer.add_char b (Char.chr (v land 255)); go q depth
         | c -> Buffer.add_char b c; go (p + 2) depth)
      | '\r' ->
        (* an end of line in a string is a \n, whatever it was *)
        Buffer.add_char b '\n';
        if p + 1 < lim && s.[p + 1] = '\n' then go (p + 2) depth else go (p + 1) depth
      | c -> Buffer.add_char b c; go (p + 1) depth in
  l.pos <- go l.pos 0;
  Buffer.contents b

(* a hexadecimal string, from after its "<" *)
let hexstring l =
  let s = l.s and lim = l.lim in
  let b = Buffer.create 32 in
  let rec go p hi =
    if p >= lim then (if hi >= 0 then Buffer.add_char b (Char.chr (hi lsl 4)); p)
    else match String.unsafe_get s p with
      | '>' -> if hi >= 0 then Buffer.add_char b (Char.chr (hi lsl 4)); p + 1
      | c ->
        let v = hexval c in
        if v < 0 then go (p + 1) hi
        else if hi < 0 then go (p + 1) v
        else (Buffer.add_char b (Char.chr ((hi lsl 4) lor v)); go (p + 1) (-1)) in
  l.pos <- go l.pos (-1);
  Buffer.contents b

let name l =
  let s = l.s and lim = l.lim in
  let start = l.pos in
  let rec plain p = if p < lim && is_regular (String.unsafe_get s p) && String.unsafe_get s p <> '#' then plain (p + 1) else p in
  let e = plain start in
  if e >= lim || String.unsafe_get s e <> '#' then (l.pos <- e; String.sub s start (e - start))
  else begin
    let b = Buffer.create 16 in
    Buffer.add_substring b s start (e - start);
    let rec go p =
      if p >= lim || not (is_regular s.[p]) then p
      else if s.[p] = '#' && p + 2 < lim && hexval s.[p + 1] >= 0 && hexval s.[p + 2] >= 0 then
        (Buffer.add_char b (Char.chr ((hexval s.[p + 1] lsl 4) lor hexval s.[p + 2])); go (p + 3))
      else (Buffer.add_char b s.[p]; go (p + 1)) in
    l.pos <- go e;
    Buffer.contents b
  end

(* a number or a keyword: a run of regular characters *)
let word l =
  let s = l.s and lim = l.lim in
  let start = l.pos in
  let rec go p = if p < lim && is_regular (String.unsafe_get s p) then go (p + 1) else p in
  let e = go start in
  l.pos <- e;
  (* an integer, fast *)
  let rec int p v neg =
    if p = e then Some (if neg then -v else v)
    else match String.unsafe_get s p with
      | '0' .. '9' as c when v < 0x3FFFFFFF -> int (p + 1) (v * 10 + Char.code c - 48) neg
      | _ -> None in
  let c0 = String.unsafe_get s start in
  let first, neg = if c0 = '-' then (start + 1, true) else if c0 = '+' then (start + 1, false) else (start, false) in
  match (if first < e then int first 0 neg else None) with
  | Some v -> TInt v
  | None ->
    let w = String.sub s start (e - start) in
    let numeric = String.for_all (function '0' .. '9' | '.' | '-' | '+' -> true | _ -> false) w
                  && String.exists (function '0' .. '9' -> true | _ -> false) w in
    if numeric then begin
      (* "-.5", "5.", and the malformed "--5", "0.0.1", "1-2" as readers take them *)
      let sign = if String.contains w '-' && w.[0] = '-' then -1. else 1. in
      let digits = String.concat "" (String.split_on_char '-' (String.concat "" (String.split_on_char '+' w))) in
      let digits = match String.index_opt digits '.' with
        | Some i -> String.sub digits 0 (i + 1) ^ String.concat "" (String.split_on_char '.' (String.sub digits (i + 1) (String.length digits - i - 1)))
        | None -> digits in
      match float_of_string_opt (if digits.[0] = '.' then "0" ^ digits else digits) with
      | Some f -> TReal (sign *. f)
      | None -> TInt 0
    end else TKw w

let rec token l =
  skip_space l;
  if l.pos >= l.lim then TEof
  else
    let c = String.unsafe_get l.s l.pos in
    match c with
    | '/' -> l.pos <- l.pos + 1; TName (name l)
    | '(' -> l.pos <- l.pos + 1; TStr (literal l)
    | '<' ->
      if l.pos + 1 < l.lim && l.s.[l.pos + 1] = '<' then (l.pos <- l.pos + 2; TDict)
      else (l.pos <- l.pos + 1; TStr (hexstring l))
    | '>' ->
      if l.pos + 1 < l.lim && l.s.[l.pos + 1] = '>' then (l.pos <- l.pos + 2; TEndDict)
      else (l.pos <- l.pos + 1; token l)
    | '[' -> l.pos <- l.pos + 1; TArr
    | ']' -> l.pos <- l.pos + 1; TEndArr
    | '{' -> l.pos <- l.pos + 1; TBrace
    | '}' -> l.pos <- l.pos + 1; TEndBrace
    | ')' -> l.pos <- l.pos + 1; token l
    | _ -> word l

(* ---- the parser ---- *)

(* the object that starts with [tok]; [refs]: "n g R" is a reference (the
   file's body; not in content streams). Arrays and dictionaries nest. *)
let rec value ?(refs = true) l tok =
  match tok with
  | TInt a when refs ->
    let save = l.pos in
    (match token l with
     | TInt b when b >= 0 ->
       (match token l with
        | TKw "R" -> Ref (a, b)
        | _ -> l.pos <- save; Int a)
     | _ -> l.pos <- save; Int a)
  | TInt a -> Int a
  | TReal f -> Real f
  | TStr s -> Str s
  | TName n -> Name n
  | TKw "true" -> Bool true
  | TKw "false" -> Bool false
  | TKw "null" -> Null
  | TArr ->
    let rec items acc =
      match token l with
      | TEndArr | TEof -> Array (Array.of_list (List.rev acc))
      | TEndDict -> Array (Array.of_list (List.rev acc))
      | TKw ("endobj" | "stream" | "endstream") -> Array (Array.of_list (List.rev acc))
      | t -> items (value ~refs l t :: acc) in
    items []
  | TDict ->
    let rec entries acc =
      match token l with
      | TEndDict | TEof -> Dict (List.rev acc)
      | TName k ->
        let t = token l in
        (match t with
         | TEndDict -> Dict (List.rev ((k, Null) :: acc))
         | _ -> entries ((k, value ~refs l t) :: acc))
      | TKw ("endobj" | "stream") -> Dict (List.rev acc)
      | _ -> entries acc in
    entries []
  | TBrace ->
    (* a PostScript calculator function's body, kept as an array of its tokens *)
    let rec items acc =
      match token l with
      | TEndBrace | TEof -> Array (Array.of_list (List.rev acc))
      | TBrace -> items (value ~refs:false l TBrace :: acc)
      | TKw k -> items (Name ("$" ^ k) :: acc)
      | t -> items (value ~refs:false l t :: acc) in
    items []
  | TKw k -> Name ("$" ^ k)       (* an operator where a value was expected *)
  | TEndArr | TEndDict | TEndBrace | TEof -> Null

let parse ?refs l = value ?refs l (token l)

(* ---- access ---- *)

let find (d : dict) k = match List.assoc_opt k d with Some v -> v | None -> Null

let to_int = function Int i -> Some i | Real f -> Some (int_of_float f) | _ -> None
let to_float = function Int i -> Some (float i) | Real f -> Some f | _ -> None
let num ?(default = 0.) v = match to_float v with Some f -> f | None -> default
let int ?(default = 0) v = match to_int v with Some i -> i | None -> default

let rec pp b = function
  | Null -> Buffer.add_string b "null"
  | Bool x -> Buffer.add_string b (string_of_bool x)
  | Int i -> Buffer.add_string b (string_of_int i)
  | Real f -> Buffer.add_string b (Printf.sprintf "%g" f)
  | Str s -> Buffer.add_string b (Printf.sprintf "(%s)" (String.escaped s))
  | Name n -> Buffer.add_char b '/'; Buffer.add_string b n
  | Array a -> Buffer.add_char b '['; Array.iteri (fun i v -> if i > 0 then Buffer.add_char b ' '; pp b v) a; Buffer.add_char b ']'
  | Dict d -> Buffer.add_string b "<<"; List.iter (fun (k, v) -> Buffer.add_string b (" /" ^ k ^ " "); pp b v) d; Buffer.add_string b " >>"
  | Ref (n, g) -> Buffer.add_string b (Printf.sprintf "%d %d R" n g)
  | Stream s -> pp b (Dict s.sdict); Buffer.add_string b (Printf.sprintf " stream(%d)" s.slen)

let to_string v = let b = Buffer.create 64 in pp b v; Buffer.contents b
