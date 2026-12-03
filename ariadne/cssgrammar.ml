(* CSS's grammars: the value definition syntax (CSS Values and Units 4,
   §2) parsed, and declarations matched against their property's grammar
   (webref's data: Css_data). What it answers: is a value valid for a
   property, as the cascade, @supports and CSSOM need to know (an invalid
   declaration is dropped at parse time). The base types (numbers,
   dimensions, identifiers, strings, hex colors...) are matched here;
   math functions (calc()...) are taken wherever a number, dimension or
   percentage is; var() and env() make any value valid until computed. *)

(* ---- the syntax ---- *)

type mult = { lo : int; hi : int option; hash : bool }

type g =
  | Kw of string                          (* a keyword, in lower case *)
  | Lit of string                         (* a literal: "," "/" ":"... *)
  | Ty of string * (float * float) option (* <type>, its range: "length", "rgb()", "'margin'" *)
  | Fn of string * g                      (* name( inner ), its name in lower case *)
  | Seq of g list
  | All of g list                         (* && *)
  | Any of g list                         (* || *)
  | One of g list                         (* | *)
  | Rep of g * mult
  | Req of g                              (* ! : a group that must not be empty *)

type stok = SType of string | SKw of string | SFunc of string | SLit of string
          | SLbr | SRbr | SRparen | SBar | SOrOr | SAndAnd | SMult of mult | SBang

exception Bad_syntax of string

let tokenize_syntax (s : string) =
  let n = String.length s in
  let out = ref [] in
  let i = ref 0 in
  let push t = out := t :: !out in
  let is_name c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '-' || c = '_' in
  while !i < n do
    let c = s.[!i] in
    if c = ' ' || c = '\t' || c = '\n' then incr i
    else if c = '<' then begin
      (* to the matching >, brackets inside (a range) *)
      let j = ref (!i + 1) and depth = ref 0 in
      while !j < n && not (s.[!j] = '>' && !depth = 0) do
        if s.[!j] = '[' then incr depth else if s.[!j] = ']' then decr depth;
        incr j
      done;
      push (SType (String.trim (String.sub s (!i + 1) (!j - !i - 1))));
      i := !j + 1
    end
    else if c = '[' then (push SLbr; incr i)
    else if c = ']' then (push SRbr; incr i)
    else if c = ')' then (push SRparen; incr i)
    else if c = '|' && !i + 1 < n && s.[!i + 1] = '|' then (push SOrOr; i := !i + 2)
    else if c = '|' then (push SBar; incr i)
    else if c = '&' && !i + 1 < n && s.[!i + 1] = '&' then (push SAndAnd; i := !i + 2)
    else if c = '*' then (push (SMult { lo = 0; hi = None; hash = false }); incr i)
    else if c = '+' then (push (SMult { lo = 1; hi = None; hash = false }); incr i)
    else if c = '?' then (push (SMult { lo = 0; hi = Some 1; hash = false }); incr i)
    else if c = '!' then (push SBang; incr i)
    else if c = '#' || c = '{' then begin
      let hash = c = '#' in
      if hash then incr i;
      if !i < n && s.[!i] = '{' then begin
        let j = String.index_from s !i '}' in
        let inner = String.sub s (!i + 1) (j - !i - 1) in
        let lo, hi = match String.split_on_char ',' inner with
          | [ a ] -> let a = int_of_string (String.trim a) in (a, Some a)
          | [ a; b ] -> (int_of_string (String.trim a), (if String.trim b = "" then None else Some (int_of_string (String.trim b))))
          | _ -> raise (Bad_syntax s) in
        push (SMult { lo; hi; hash });
        i := j + 1
      end else push (SMult { lo = 1; hi = None; hash = true })
    end
    else if c = '\'' then begin
      let j = String.index_from s (!i + 1) '\'' in
      push (SLit (String.sub s (!i + 1) (j - !i - 1)));
      i := j + 1
    end
    else if is_name c then begin
      let j = ref !i in
      while !j < n && is_name s.[!j] do incr j done;
      let w = String.sub s !i (!j - !i) in
      if !j < n && s.[!j] = '(' then (push (SFunc (String.lowercase_ascii w)); i := !j + 1)
      else (push (SKw (String.lowercase_ascii w)); i := !j)
    end
    else (push (SLit (String.make 1 c)); incr i)
  done;
  List.rev !out

(* a type's content: its name, its range ("length [0,∞]") *)
let parse_type (t : string) =
  match String.index_opt t '[' with
  | None -> Ty (t, None)
  | Some i ->
    let name = String.trim (String.sub t 0 i) in
    let r = String.sub t (i + 1) (String.length t - i - 1) in
    let r = match String.index_opt r ']' with Some j -> String.sub r 0 j | None -> r in
    let num x =
      let x = String.trim x in
      if x = "∞" || x = "+∞" then infinity else if x = "-∞" || x = "−∞" then neg_infinity
      else
        (* a number, maybe with a unit: its number *)
        let j = ref 0 in
        while !j < String.length x && (let c = x.[!j] in (c >= '0' && c <= '9') || c = '.' || c = '-' || c = '+') do incr j done;
        match float_of_string_opt (String.sub x 0 !j) with Some f -> f | None -> neg_infinity in
    (match String.split_on_char ',' r with
     | [ a; b ] -> Ty (name, Some (num a, num b))
     | _ -> Ty (name, None))

(* precedence: juxtaposition, &&, ||, | (loosest) *)
let parse_syntax (s : string) : g =
  let toks = ref (tokenize_syntax s) in
  let peek () = match !toks with t :: _ -> Some t | [] -> None in
  let next () = match !toks with t :: r -> toks := r; t | [] -> raise (Bad_syntax s) in
  let rec one_of () =
    let first = any_of () in
    let rec more acc = match peek () with Some SBar -> ignore (next ()); more (any_of () :: acc) | _ -> List.rev acc in
    match more [ first ] with [ x ] -> x | l -> One l
  and any_of () =
    let first = all_of () in
    let rec more acc = match peek () with Some SOrOr -> ignore (next ()); more (all_of () :: acc) | _ -> List.rev acc in
    match more [ first ] with [ x ] -> x | l -> Any l
  and all_of () =
    let first = seq () in
    let rec more acc = match peek () with Some SAndAnd -> ignore (next ()); more (seq () :: acc) | _ -> List.rev acc in
    match more [ first ] with [ x ] -> x | l -> All l
  and seq () =
    let rec go acc =
      match peek () with
      | None | Some (SBar | SOrOr | SAndAnd | SRbr | SRparen) -> List.rev acc
      | _ -> go (multiplied () :: acc) in
    match go [] with [ x ] -> x | l -> Seq l
  and multiplied () =
    let base = component () in
    let rec post g =
      match peek () with
      | Some (SMult m) -> ignore (next ()); post (Rep (g, m))
      | Some SBang -> ignore (next ()); post (Req g)
      | _ -> g in
    post base
  and component () =
    match next () with
    | SType t -> parse_type t
    | SKw w -> Kw w
    | SLit l -> Lit l
    | SFunc f -> let inner = one_of () in (match next () with SRparen -> Fn (f, inner) | _ -> raise (Bad_syntax s))
    | SLbr -> let inner = one_of () in (match next () with SRbr -> inner | _ -> raise (Bad_syntax s))
    | _ -> raise (Bad_syntax s) in
  let g = one_of () in
  if !toks <> [] then raise (Bad_syntax s);
  g

(* ---- the grammars: webref's, parsed when first needed ---- *)

(* a name defined twice (rect(): CSS Shapes' and CSS Masking's): either *)
let table l =
  let h = Hashtbl.create 1024 in
  List.iter (fun (k, v) ->
      match Hashtbl.find_opt h k with
      | Some (v0, _) when v0 <> v -> Hashtbl.replace h k ("[ " ^ v0 ^ " ] | [ " ^ v ^ " ]", ref None)
      | _ -> Hashtbl.replace h k (v, ref None)) l;
  h

(* where webref's grammar is a draft's that the browsers do not ship, the
   one all three do (the interoperable web's), with its source *)
let type_overrides = [
  (* SVG 2's <paint> (CSS Fill and Stroke's draft has none | <image> | <svg-paint>) *)
  ("paint", "none | <color> | <url> [ none | <color> ]? | context-fill | context-stroke");
  (* clip's rect(): its commas optional, as CSS 2.1's errata and all three take it *)
  ("shape", "rect( <top> , <right> , <bottom> , <left> ) | rect( <top> <right> <bottom> <left> )");
]
(* the Compat Standard's (compat.spec.whatwg.org) -webkit- aliases: the
   properties browsers all take under both names *)
let webkit_aliases = [
  "align-content"; "align-items"; "align-self"; "animation"; "animation-delay"; "animation-direction";
  "animation-duration"; "animation-fill-mode"; "animation-iteration-count"; "animation-name"; "animation-play-state";
  "animation-timing-function"; "appearance"; "backface-visibility"; "background-clip"; "background-origin";
  "background-size"; "border-bottom-left-radius"; "border-bottom-right-radius"; "border-image"; "border-radius";
  "border-top-left-radius"; "border-top-right-radius"; "box-shadow"; "box-sizing"; "filter"; "flex"; "flex-basis";
  "flex-direction"; "flex-flow"; "flex-grow"; "flex-shrink"; "flex-wrap"; "justify-content"; "mask"; "mask-clip";
  "mask-composite"; "mask-image"; "mask-origin"; "mask-position"; "mask-repeat"; "mask-size"; "order"; "perspective";
  "perspective-origin"; "text-size-adjust"; "transform"; "transform-origin"; "transform-style"; "transition";
  "transition-delay"; "transition-duration"; "transition-property"; "transition-timing-function"; "user-select" ]

let unaliased p =
  if String.length p > 8 && String.sub p 0 8 = "-webkit-" && List.mem (String.sub p 8 (String.length p - 8)) webkit_aliases
  then String.sub p 8 (String.length p - 8) else p

(* the Compat Standard's value aliases: display's -webkit-box family, the
   -webkit- gradients (their legacy syntax: taken as they come) *)
let extend name extra l = List.map (fun (n, s) -> if n = name then (n, "[ " ^ s ^ " ] | " ^ extra) else (n, s)) l
(* the legacy box's orientation, which webref does not list but every
   engine takes (Firefox's alias of its -moz-box-orient): with display:
   -webkit-box, -webkit-line-clamp's boxes *)
let legacy_props = [ ("-webkit-box-orient", "horizontal | vertical | inline-axis | block-axis") ]
let prop_syntax = lazy (table (extend "display" "-webkit-box | -webkit-inline-box | -webkit-flex | -webkit-inline-flex"
                                 (List.map (fun (n, s, _, _, _) -> (n, s)) Css_data.properties @ legacy_props)))
let type_syntax = lazy (table (extend "gradient"
                                 "-webkit-linear-gradient( <declaration-value> ) | -webkit-radial-gradient( <declaration-value> ) \
                                  | -webkit-repeating-linear-gradient( <declaration-value> ) \
                                  | -webkit-repeating-radial-gradient( <declaration-value> )"
                                 Css_data.types @ type_overrides))
let func_syntax = lazy (table Css_data.functions)

let grammar tbl name =
  match Hashtbl.find_opt (Lazy.force tbl) name with
  | None -> None
  | Some (_, { contents = Some g }) -> Some g
  | Some (s, cell) ->
    let g = try Some (parse_syntax s) with Bad_syntax _ | Not_found | Failure _ | Invalid_argument _ -> None in
    (* a grammar that does not parse: anything goes (better than refusing) *)
    let g = Option.value g ~default:(Ty ("declaration-value", None)) in
    cell := Some g; Some g

(* the tables made (before several domains read them: Style.prepare) *)
let ready () = ignore (Lazy.force prop_syntax); ignore (Lazy.force type_syntax); ignore (Lazy.force func_syntax)

let known_property name = Hashtbl.mem (Lazy.force prop_syntax) name

(* ---- the base types ---- *)

let length_units = [ "em"; "rem"; "ex"; "rex"; "cap"; "rcap"; "ch"; "rch"; "ic"; "ric"; "lh"; "rlh"; "vw"; "vh"; "vi"; "vb";
                     "vmin"; "vmax"; "svw"; "svh"; "svi"; "svb"; "svmin"; "svmax"; "lvw"; "lvh"; "lvi"; "lvb"; "lvmin";
                     "lvmax"; "dvw"; "dvh"; "dvi"; "dvb"; "dvmin"; "dvmax"; "cqw"; "cqh"; "cqi"; "cqb"; "cqmin"; "cqmax";
                     "px"; "cm"; "mm"; "q"; "in"; "pt"; "pc" ]
let angle_units = [ "deg"; "grad"; "rad"; "turn" ]
let time_units = [ "s"; "ms" ]
let frequency_units = [ "hz"; "khz" ]
let resolution_units = [ "dpi"; "dpcm"; "dppx"; "x" ]
let math_functions = [ "calc"; "min"; "max"; "clamp"; "round"; "mod"; "rem"; "abs"; "sign"; "sin"; "cos"; "tan"; "asin";
                       "acos"; "atan"; "atan2"; "pow"; "sqrt"; "hypot"; "log"; "exp"; "calc-size"; "progress";
                       "random"; "sibling-count"; "sibling-index"; "container-progress"; "media-progress" ]
let css_wide = [ "initial"; "inherit"; "unset"; "revert"; "revert-layer" ]

let in_range range v = match range with None -> true | Some (lo, hi) -> v >= lo && v <= hi

open Css

let is_math = function Func (f, args) -> List.mem f math_functions && args <> [] | _ -> false

(* a base type at one component: matched or not; None: not a base type *)
let base name range (c : cv) : bool option =
  let dim units = match c with
    | Tok (Dimension (v, u)) -> List.mem u units && in_range range v
    | c -> is_math c in
  match name with
  | "length" -> Some (match c with Tok (Number (0., _)) -> true | _ -> dim length_units)
  | "angle" -> Some (dim angle_units)
  | "time" -> Some (dim time_units)
  | "frequency" -> Some (dim frequency_units)
  | "resolution" -> Some (dim resolution_units)
  | "flex" -> Some (dim [ "fr" ])
  | "decibel" -> Some (dim [ "db" ])
  | "semitones" -> Some (dim [ "st" ])
  | "dimension" | "dimension-token" -> Some (match c with Tok (Dimension (v, _)) -> in_range range v | c -> is_math c)
  | "percentage" -> Some (match c with Tok (Percentage v) -> in_range range v | c -> is_math c)
  | "number" | "number-token" -> Some (match c with Tok (Number (v, _)) -> in_range range v | c -> is_math c)
  | "integer" -> Some (match c with Tok (Number (v, true)) -> in_range range v | c -> is_math c)
  | "zero" -> Some (match c with Tok (Number (0., _)) -> true | _ -> false)
  | "string" | "string-token" -> Some (match c with Tok (String _) -> true | _ -> false)
  | "url-token" -> Some (match c with Tok (Url _) -> true | _ -> false)
  | "ident" | "ident-token" -> Some (match c with Tok (Ident _) -> true | _ -> false)
  | "custom-ident" ->
    Some (match c with
        | Tok (Ident i) -> let l = String.lowercase_ascii i in not (List.mem l css_wide) && l <> "default"
        | _ -> false)
  | "dashed-ident" | "custom-property-name" -> Some (match c with Tok (Ident i) -> String.length i > 2 && String.sub i 0 2 = "--" | _ -> false)
  | "hex-color" ->
    Some (match c with
        | Tok (Hash (h, _)) -> List.mem (String.length h) [ 3; 4; 6; 8 ] && String.for_all Css.is_hex h
        | _ -> false)
  | "hash-token" | "id" -> Some (match c with Tok (Hash _) -> true | _ -> false)
  | "function-token" -> Some (match c with Func _ -> true | _ -> false)
  | "at-keyword-token" -> Some (match c with Tok (At_keyword _) -> true | _ -> false)
  | "top" | "right" | "bottom" | "left" ->
    Some (match c with Tok (Ident i) -> String.lowercase_ascii i = "auto" | Tok (Number (0., _)) -> true | c -> dim length_units)
  | _ -> None

(* the types whose values run over several components: anything (one or more) *)
let any_value = [ "declaration-value"; "any-value"; "declaration"; "declaration-list"; "media-query-list";
                  "supports-condition-name"; "boolean-expr-group"; "whole-value" ]

(* ---- matching ---- *)

(* the components, without whitespace; a [ ] block's as its brackets and
   contents (the grammars' '[' ... ']': grid's line names) *)
let strip (l : cv list) =
  Array.of_list (List.concat_map (function
      | Tok Whitespace -> []
      | Css.Block ('[', inner) -> (Tok Lbracket :: List.filter (fun c -> c <> Tok Whitespace) inner) @ [ Tok Rbracket ]
      | c -> [ c ]) l)

let is_lit l (c : cv) = match l, c with
  | ",", Tok Comma -> true | ":", Tok Colon -> true | ";", Tok Semicolon -> true
  | "(", Tok Lparen -> true | ")", Tok Rparen -> true | "[", Tok Lbracket -> true | "]", Tok Rbracket -> true
  | "{", Tok Lbrace -> true | "}", Tok Rbrace -> true
  | d, Tok (Delim d') -> d = d'
  | _ -> false

(* m g inp pos k: g matched from pos in inp, k given each place it may end
   (backtracking: true as soon as one continuation is) *)
let rec m (g : g) (inp : cv array) (pos : int) (k : int -> bool) : bool =
  let n = Array.length inp in
  match g with
  | Kw w -> pos < n && (match inp.(pos) with Tok (Ident i) -> String.lowercase_ascii i = w | _ -> false) && k (pos + 1)
  | Lit l -> pos < n && is_lit l inp.(pos) && k (pos + 1)
  | Fn (f, inner) ->
    pos < n
    && (match inp.(pos) with
        | Func (f', args) when f' = f -> let a = strip args in m inner a 0 (fun e -> e = Array.length a)
        | _ -> false)
    && k (pos + 1)
  | Ty (name, range) -> ty name range inp pos k
  | Seq l -> seq l inp pos ~consumed:false ~after_comma:false k
  | One l -> List.exists (fun g -> m g inp pos k) l
  | All l ->
    let rec go rest pos = match rest with
      | [] -> k pos
      | _ -> List.exists (fun g -> m g inp pos (fun p -> go (List.filter (fun x -> x != g) rest) p)) rest in
    go l pos
  | Any l ->
    let rec go rest pos used =
      (used && k pos)
      || List.exists (fun g -> m g inp pos (fun p -> p > pos && go (List.filter (fun x -> x != g) rest) p true)) rest in
    go l pos false
  | Rep (g, { lo; hi; hash }) ->
    let rec go count pos =
      (count >= lo && k pos)
      || ((match hi with Some h -> count < h | None -> true)
          && (let start = if hash && count > 0 then (if pos < n && inp.(pos) = Tok Comma then Some (pos + 1) else None) else Some pos in
              match start with
              | None -> false
              | Some s -> m g inp s (fun p -> p > s && go (count + 1) p))) in
    go 0 pos
  | Req g -> m g inp pos (fun p -> p > pos && k p)

(* a sequence; its commas omitted where the Standard omits them: when all
   before were omitted, after another comma with nothing between, or when
   all after are *)
and seq l inp pos ~consumed ~after_comma k =
  match l with
  | [] -> k pos
  | Lit "," :: rest ->
    if not consumed || after_comma then seq rest inp pos ~consumed ~after_comma k
    else
      (pos < Array.length inp && inp.(pos) = Tok Comma
       && seq rest inp (pos + 1) ~consumed ~after_comma:true (fun p -> p > pos + 1 && k p))
      || seq rest inp pos ~consumed ~after_comma (fun p -> p = pos && k p)
  | g :: rest ->
    m g inp pos (fun p ->
        seq rest inp p ~consumed:(consumed || p > pos) ~after_comma:(after_comma && p = pos) k)

and ty name range inp pos k =
  let n = Array.length inp in
  if List.mem name any_value then
    (* one or more components: every end, the longest first *)
    let rec ends e = e > pos && (k e || ends (e - 1)) in
    ends n
  else
    if base name range (Tok Whitespace) <> None then
      (* a base type: one component *)
      pos < n && base name range inp.(pos) = Some true && k (pos + 1)
    else
      let g =
        if String.length name > 2 && name.[0] = '\'' then
          grammar prop_syntax (String.sub name 1 (String.length name - 2))
        else if String.ends_with ~suffix:"()" name then grammar func_syntax name
        else grammar type_syntax name in
      match g with
      | Some g -> m g inp pos k
      | None ->
        (* a type no grammar defines: one component, any *)
        pos < n && k (pos + 1)

(* ---- declarations ---- *)

let rec has_substitution (l : cv list) =
  List.exists (function
      | Func (("var" | "env" | "attr"), _) -> true
      | Func (_, args) | Block (_, args) -> has_substitution args
      | Tok _ -> false) l

(* is [value] valid for [property] (a known one: a custom property's is
   always; an unknown property's never) *)
let valid property (value : cv list) =
  let property = unaliased property in
  let inp = strip value in
  if String.length property > 2 && String.sub property 0 2 = "--" then true
  else if Array.length inp = 0 then false
  else if has_substitution value then known_property property
  else if Array.length inp = 1
       && (match inp.(0) with Tok (Ident i) -> List.mem (String.lowercase_ascii i) css_wide | _ -> false)
  then known_property property
  else match grammar prop_syntax property with
    | None -> false
    | Some g -> m g inp 0 (fun e -> e = Array.length inp)

(* ---- serializing (CSSOM's "serialize a CSS value", as far as tokens go):
   whitespace one space, none before a comma and one after; numbers as CSS
   writes them (no exponent); hex colors as rgb() or rgba() ---- *)

let number v =
  if Float.is_integer v && Float.abs v < 1e15 then Printf.sprintf "%.0f" v
  else
    let s = Printf.sprintf "%.6f" v in
    let s = if String.contains s '.' then
        let n = ref (String.length s) in
        while !n > 0 && s.[!n - 1] = '0' do decr n done;
        if !n > 0 && s.[!n - 1] = '.' then decr n;
        String.sub s 0 !n
      else s in
    if s = "-0" then "0" else s

let hex_rgb h =
  let n = String.length h in
  let digit i = int_of_string ("0x" ^ String.make 1 h.[i]) in
  let pair i = int_of_string ("0x" ^ String.sub h i 2) in
  let r, g, b, a = match n with
    | 3 -> (digit 0 * 17, digit 1 * 17, digit 2 * 17, 255)
    | 4 -> (digit 0 * 17, digit 1 * 17, digit 2 * 17, digit 3 * 17)
    | 6 -> (pair 0, pair 2, pair 4, 255)
    | _ -> (pair 0, pair 2, pair 4, pair 6) in
  if a = 255 then Printf.sprintf "rgb(%d, %d, %d)" r g b
  else
    (* the alpha: the shortest of two or three decimals that gives the byte back *)
    let x = float_of_int a /. 255. in
    let two = Float.round (x *. 100.) /. 100. in
    let alpha = if int_of_float (Float.round (two *. 255.)) = a then two else Float.round (x *. 1000.) /. 1000. in
    Printf.sprintf "rgba(%d, %d, %d, %s)" r g b (number alpha)

let rec serialize (cvs : cv list) =
  let b = Buffer.create 32 in
  let space () = let n = Buffer.length b in if n > 0 && Buffer.nth b (n - 1) <> ' ' then Buffer.add_char b ' ' in
  let trim_end () = let n = Buffer.length b in if n > 0 && Buffer.nth b (n - 1) = ' ' then Buffer.truncate b (n - 1) in
  List.iter (fun (c : cv) ->
      match c with
      | Tok Whitespace -> space ()
      | Tok Comma -> trim_end (); Buffer.add_string b ", "
      | Tok (Hash (h, _)) when List.mem (String.length h) [ 3; 4; 6; 8 ] && String.for_all Css.is_hex h ->
        Buffer.add_string b (hex_rgb h)
      | Tok (Number (v, _)) -> Buffer.add_string b (number v)
      | Tok (Percentage v) -> Buffer.add_string b (number v ^ "%")
      | Tok (Dimension (v, u)) -> Buffer.add_string b (number v ^ u)
      | Tok (String s) ->
        Buffer.add_char b '"';
        String.iter (fun ch -> if ch = '"' || ch = '\\' then Buffer.add_char b '\\'; Buffer.add_char b ch) s;
        Buffer.add_char b '"'
      | Tok (Url u) -> Buffer.add_string b ("url(\"" ^ u ^ "\")")
      | Func (f, args) -> Buffer.add_string b (f ^ "(" ^ serialize (Css.trim args) ^ ")")
      | c -> Buffer.add_string b (Css.to_string [ c ])) (Css.trim cvs);
  trim_end ();
  Buffer.contents b
