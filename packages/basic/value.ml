(* MyNOS BASIC's values (doc/decisions/basic.md, "Text", "Truth", "Lists
   and dictionaries"): numbers, texts, TRUE and FALSE, lists,
   dictionaries.

   Lists and dictionaries are values: an assignment copies. They are
   shared until one is changed: a structure stored in a second place is
   marked [shared], and the place that changes it first takes a copy of
   its own (a shallow one, whose structures are marked shared in turn).
   No reference counts: a structure marked shared may be copied once
   without need, never changed under another name. *)

exception Error of string

let error s = raise (Error s)
let errorf fmt = Printf.ksprintf error fmt

type t =
  | Num of Number.t
  | Str of string
  | Bool of bool
  | List of vlist
  | Dict of vdict
  | Null                                    (* JSON's null, a service's value left out *)
  | Unset                                   (* a variable never assigned *)

and vlist = { mutable items : t array; mutable len : int; mutable shared : bool }

and vdict = {
  mutable keys : string array;
  mutable vals : t array;
  mutable dlen : int;
  mutable index : (string, int) Hashtbl.t;
  mutable dshared : bool;
}

let type_mismatch () = error "Type mismatch"

(* {1 UTF-8} *)

module Utf8 = struct
  (* the byte where the character after the one at [i] starts *)
  let next s i =
    let n = String.length s in
    let j = ref (i + 1) in
    while !j < n && Char.code s.[!j] land 0xC0 = 0x80 do incr j done;
    !j

  let length s =
    let n = ref 0 in
    String.iter (fun c -> if Char.code c land 0xC0 <> 0x80 then incr n) s;
    !n

  (* the byte offset of the character [k] (from 0); the length past the end *)
  let offset s k =
    let i = ref 0 and k = ref k and n = String.length s in
    while !k > 0 && !i < n do i := next s !i; decr k done;
    !i

  (* [count] characters from the character [first] (from 0) *)
  let sub s first count =
    if count <= 0 then ""
    else
      let a = offset s first in
      let b = a + offset (String.sub s a (String.length s - a)) count in
      String.sub s a (b - a)

  let of_code c =
    let b = Buffer.create 4 in
    if c < 0 || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF) then errorf "No character %d" c;
    Buffer.add_utf_8_uchar b (Uchar.of_int c);
    Buffer.contents b

  let code s =
    if s = "" then error "ASC of an empty text";
    let d = String.get_utf_8_uchar s 0 in
    Uchar.to_int (Uchar.utf_decode_uchar d)

  let chars s =
    let r = ref [] and i = ref 0 and n = String.length s in
    while !i < n do
      let j = next s !i in
      r := String.sub s !i (j - !i) :: !r;
      i := j
    done;
    List.rev !r

  (* the character position (from 1) where [w] is in [s] from position
     [start], 0 if it is not *)
  let find s w start =
    let a = offset s (start - 1) in
    let n = String.length s and m = String.length w in
    let rec go i = if i + m > n then -1 else if String.sub s i m = w then i else go (i + 1) in
    let i = go a in
    if i < 0 then 0 else length (String.sub s 0 i) + 1

  let map_ascii f s = String.map (fun c -> if Char.code c < 128 then f c else c) s
end

(* {1 Structures} *)

let share v =
  (match v with
   | List l -> l.shared <- true
   | Dict d -> d.dshared <- true
   | _ -> ());
  v

let new_list items = List { items; len = Array.length items; shared = false }

let new_dict () = { keys = [||]; vals = [||]; dlen = 0; index = Hashtbl.create 8; dshared = false }

let list_items l = Array.sub l.items 0 l.len

let copy_list l =
  let items = Array.map share (list_items l) in
  { items; len = l.len; shared = false }

let copy_dict d =
  { keys = Array.sub d.keys 0 d.dlen; vals = Array.map share (Array.sub d.vals 0 d.dlen);
    dlen = d.dlen; index = Hashtbl.copy d.index; dshared = false }

(* a copy sharing nothing with [v]: a message to another task (an OCaml
   domain), where "shared until one is changed" would not be safe *)
let rec deep_copy v =
  match v with
  | List l -> List { items = Array.map deep_copy (list_items l); len = l.len; shared = false }
  | Dict d ->
    Dict { keys = Array.sub d.keys 0 d.dlen; vals = Array.map deep_copy (Array.sub d.vals 0 d.dlen);
           dlen = d.dlen; index = Hashtbl.copy d.index; dshared = false }
  | Num n -> Num (Number.copy n)
  | v -> v

(* what a structure or a text may hold (doc/decisions/basic.md, "Limits") *)
let max_elements = 1_000_000
let max_text = 16_000_000

let too_large () = errorf "Too large (%d elements)" max_elements

let check_text s =
  if String.length s > max_text && Utf8.length s > max_text then
    errorf "Too large (%d characters)" max_text;
  s

let list_append l v =
  if l.len >= max_elements then too_large ();
  if l.len = Array.length l.items then begin
    let a = Array.make (max 8 (2 * l.len)) Unset in
    Array.blit l.items 0 a 0 l.len;
    l.items <- a
  end;
  l.items.(l.len) <- v;
  l.len <- l.len + 1

let list_remove l i =
  Array.blit l.items i l.items (i - 1) (l.len - i);
  l.len <- l.len - 1;
  l.items.(l.len) <- Unset

let dict_find d k = Hashtbl.find_opt d.index k

let dict_get d k = match dict_find d k with Some i -> Some d.vals.(i) | None -> None

let dict_set d k v =
  match dict_find d k with
  | Some i -> d.vals.(i) <- v
  | None ->
    if d.dlen >= max_elements then too_large ();
    if d.dlen = Array.length d.keys then begin
      let n = max 8 (2 * d.dlen) in
      let ks = Array.make n "" and vs = Array.make n Unset in
      Array.blit d.keys 0 ks 0 d.dlen;
      Array.blit d.vals 0 vs 0 d.dlen;
      d.keys <- ks; d.vals <- vs
    end;
    d.keys.(d.dlen) <- k;
    d.vals.(d.dlen) <- v;
    Hashtbl.replace d.index k d.dlen;
    d.dlen <- d.dlen + 1

let dict_remove d k =
  match dict_find d k with
  | None -> errorf "No key %s" (Printf.sprintf "%S" k)
  | Some i ->
    Array.blit d.keys (i + 1) d.keys i (d.dlen - i - 1);
    Array.blit d.vals (i + 1) d.vals i (d.dlen - i - 1);
    d.dlen <- d.dlen - 1;
    Hashtbl.reset d.index;
    for j = 0 to d.dlen - 1 do Hashtbl.replace d.index d.keys.(j) j done

(* {1 Writing} *)

let quote s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter (fun c -> if c = '"' then Buffer.add_string b "\"\"" else Buffer.add_char b c) s;
  Buffer.add_char b '"';
  Buffer.contents b

let rec repr v =
  match v with
  | Num n -> Number.to_string n
  | Str s -> quote s
  | Bool b -> if b then "TRUE" else "FALSE"
  | List l -> "[" ^ String.concat ", " (List.map repr (Array.to_list (list_items l))) ^ "]"
  | Dict d ->
    let kv = List.init d.dlen (fun i -> quote d.keys.(i) ^ ": " ^ repr d.vals.(i)) in
    "{" ^ String.concat ", " kv ^ "}"
  | Null -> "NULL"
  | Unset -> "?"

(* as PRINT writes it: a text as it is *)
let to_print = function Str s -> s | v -> repr v

let type_name = function
  | Num _ -> "a number" | Str _ -> "a text" | Bool _ -> "TRUE or FALSE"
  | List _ -> "a list" | Dict _ -> "a dictionary" | Null -> "NULL" | Unset -> "nothing"

(* {1 Comparing} *)

let rec equal a b =
  match a, b with
  | Null, Null -> true
  | Null, _ | _, Null -> false
  | Num x, Num y -> Number.equal x y
  | Str x, Str y -> x = y
  | Bool x, Bool y -> x = y
  | List x, List y ->
    x.len = y.len &&
    (let r = ref true in
     for i = 0 to x.len - 1 do if !r && not (equal x.items.(i) y.items.(i)) then r := false done;
     !r)
  | Dict x, Dict y ->
    x.dlen = y.dlen &&
    (let r = ref true in
     for i = 0 to x.dlen - 1 do
       if !r then
         match dict_get y x.keys.(i) with
         | Some v when equal x.vals.(i) v -> ()
         | _ -> r := false
     done;
     !r)
  | _ -> type_mismatch ()

(* < and the others: numbers and texts (by code point: UTF-8's bytes
   are in the same order) *)
let order a b =
  match a, b with
  | Num x, Num y -> Number.compare x y
  | Str x, Str y -> compare x y
  | _ -> type_mismatch ()

(* {1 JSON, exact} *)

let json_string s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter (fun c ->
      match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\r' -> Buffer.add_string b "\\r"
      | '\t' -> Buffer.add_string b "\\t"
      | c when Char.code c < 32 -> Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char b c) s;
  Buffer.add_char b '"';
  Buffer.contents b

let rec to_json v =
  match v with
  | Num n ->
    (match Number.decimal_string n with
     | Some s -> s
     | None -> errorf "%s has no exact decimal (use ROUND)" (Number.frac_string n))
  | Str s -> json_string s
  | Bool b -> if b then "true" else "false"
  | List l -> "[" ^ String.concat "," (List.map to_json (Array.to_list (list_items l))) ^ "]"
  | Dict d ->
    "{" ^ String.concat "," (List.init d.dlen (fun i -> json_string d.keys.(i) ^ ":" ^ to_json d.vals.(i))) ^ "}"
  | Null | Unset -> "null"

(* a message between two machines (LINK): JSON, with the numbers as
   they are: an exact one as a fraction ("10/3", "5"), an approximate one
   after "~" ("~0.1"); one line *)
let rec to_wire v =
  match v with
  | Num n ->
    if Number.is_exact n then Number.frac_string n
    else Printf.sprintf "~%.17g" (Number.to_float n)
  | List l -> "[" ^ String.concat "," (List.map to_wire (Array.to_list (list_items l))) ^ "]"
  | Dict d ->
    "{" ^ String.concat "," (List.init d.dlen (fun i -> json_string d.keys.(i) ^ ":" ^ to_wire d.vals.(i))) ^ "}"
  | v -> to_json v

let of_json ?(wire = false) s =
  let n = String.length s in
  let i = ref 0 in
  let bad () = errorf "Not JSON at character %d" (!i + 1) in
  let rec ws () = if !i < n && (s.[!i] = ' ' || s.[!i] = '\n' || s.[!i] = '\r' || s.[!i] = '\t') then (incr i; ws ()) in
  let expect c = ws (); if !i < n && s.[!i] = c then incr i else bad () in
  let word w v = if !i + String.length w <= n && String.sub s !i (String.length w) = w then (i := !i + String.length w; v) else bad () in
  let str () =
    expect '"';
    let b = Buffer.create 16 in
    let rec go () =
      if !i >= n then bad ();
      let c = s.[!i] in
      incr i;
      match c with
      | '"' -> ()
      | '\\' ->
        if !i >= n then bad ();
        let e = s.[!i] in
        incr i;
        (match e with
         | '"' -> Buffer.add_char b '"' | '\\' -> Buffer.add_char b '\\' | '/' -> Buffer.add_char b '/'
         | 'b' -> Buffer.add_char b '\b' | 'f' -> Buffer.add_char b '\012' | 'n' -> Buffer.add_char b '\n'
         | 'r' -> Buffer.add_char b '\r' | 't' -> Buffer.add_char b '\t'
         | 'u' ->
           let hex () =
             if !i + 4 > n then bad ();
             let h = int_of_string_opt ("0x" ^ String.sub s !i 4) in
             i := !i + 4;
             match h with Some h -> h | None -> bad () in
           let h = hex () in
           let c =
             if h >= 0xD800 && h <= 0xDBFF && !i + 6 <= n && s.[!i] = '\\' && s.[!i + 1] = 'u' then begin
               i := !i + 2;
               let l = hex () in
               0x10000 + ((h - 0xD800) lsl 10) + (l - 0xDC00)
             end else h in
           Buffer.add_utf_8_uchar b (if Uchar.is_valid c then Uchar.of_int c else Uchar.rep)
         | _ -> bad ());
        go ()
      | c -> Buffer.add_char b c; go () in
    go ();
    Buffer.contents b in
  let rec value () =
    ws ();
    if !i >= n then bad ();
    match s.[!i] with
    | '{' ->
      incr i;
      let d = new_dict () in
      ws ();
      if !i < n && s.[!i] = '}' then incr i
      else begin
        let rec members () =
          let k = (ws (); str ()) in
          expect ':';
          dict_set d k (value ());
          ws ();
          if !i < n && s.[!i] = ',' then (incr i; members ()) else expect '}' in
        members ()
      end;
      Dict d
    | '[' ->
      incr i;
      let l = { items = [||]; len = 0; shared = false } in
      ws ();
      if !i < n && s.[!i] = ']' then incr i
      else begin
        let rec elements () =
          list_append l (value ());
          ws ();
          if !i < n && s.[!i] = ',' then (incr i; elements ()) else expect ']' in
        elements ()
      end;
      List l
    | '"' -> Str (str ())
    | 't' -> word "true" (Bool true)
    | 'f' -> word "false" (Bool false)
    | 'n' -> word "null" Null
    | '~' when wire ->
      incr i;
      let st = !i in
      while !i < n && (match s.[!i] with '0' .. '9' | '.' | 'e' | 'E' | '+' | '-' -> true | _ -> false) do incr i done;
      (match float_of_string_opt (String.sub s st (!i - st)) with
       | Some f -> Num (Number.approx (Number.of_float f))
       | None -> bad ())
    | '-' | '0' .. '9' ->
      let st = !i in
      incr i;
      while !i < n && (match s.[!i] with '0' .. '9' | '.' | 'e' | 'E' | '+' | '-' -> true | '/' -> wire | _ -> false) do incr i done;
      (match Number.of_string (String.sub s st (!i - st)) with
       | Some x -> Num x
       | None -> bad ())
    | _ -> bad () in
  let v = value () in
  ws ();
  if !i < n then bad ();
  v

let of_wire s = of_json ~wire:true s
