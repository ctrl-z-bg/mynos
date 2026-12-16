(* A PDF file's structure (ISO 32000-1, 7.5): the cross-reference
   sections (tables and streams, the chain of /Prev: incremental updates),
   the trailer, indirect objects (in the body or in object streams), and
   streams' data through their filters. A file whose cross-reference is
   missing or wrong is read again by scanning for "n g obj", as readers
   do. Decryption is a function given to it (Crypt). No input or output:
   the file is a string. *)

open Pdfobj

type entry =
  | Free
  | At of int                  (* an offset in the file *)
  | In_stream of int * int     (* the object stream's number, the index in it *)

type t = {
  data : string;
  xref : (int, entry) Hashtbl.t;
  mutable trailer : dict;
  cache : (int, Pdfobj.t) Hashtbl.t;
  objstms : (int, (int * int) array * string * int) Hashtbl.t;  (* (num, offset) list, decoded data, First *)
  mutable decrypt_string : int * int -> string -> string;
  mutable decrypt_stream : int * int -> dict -> string -> string;
  mutable resolving : int list;        (* the objects being read: a loop stopped *)
  mutable repaired : bool;
}

exception Damaged of string

let damaged fmt = Printf.ksprintf (fun s -> raise (Damaged s)) fmt

(* ---- searching the bytes ---- *)

let find_from s pat from =
  let n = String.length s and m = String.length pat in
  let rec go i =
    if i + m > n then -1
    else if String.unsafe_get s i = String.unsafe_get pat 0 && String.sub s i m = pat then i
    else go (i + 1) in
  if from < 0 then -1 else go from

let rfind s pat =
  let m = String.length pat in
  let rec go i = if i < 0 then -1 else if String.sub s i m = pat then i else go (i - 1) in
  go (String.length s - m)

(* ---- objects ---- *)

(* the object at [off]: "n g obj ... endobj", a stream's data found *)
let rec object_at f off =
  let l = lexer ~pos:off f.data in
  match token l with
  | TInt n ->
    (match token l with
     | TInt g ->
       (match token l with
        | TKw "obj" ->
          let v = parse l in
          let save = l.pos in
          (match v, token l with
           | Dict d, TKw "stream" -> (n, g, Stream (stream_data f l (n, g) d))
           | _ -> l.pos <- save; (n, g, v))
        | _ -> damaged "no obj at %d" off)
     | _ -> damaged "no generation at %d" off)
  | _ -> damaged "no object at %d" off

(* after the keyword "stream": its end of line, then /Length bytes (when
   /Length is right: else up to "endstream") *)
and stream_data f l obj d =
  let s = f.data in
  let p = l.pos in
  let p = if p < String.length s && s.[p] = '\r' then p + 1 else p in
  let p = if p < String.length s && s.[p] = '\n' then p + 1 else p in
  let declared = match find d "Length" with
    | Int n -> Some n
    | Ref (rn, _) when not (List.mem rn f.resolving) -> (match resolve f (find d "Length") with Int n -> Some n | _ -> None)
    | _ -> None in
  let ok len =
    len >= 0 && p + len <= String.length s &&
    (let q = ref (p + len) in
     while !q < String.length s && is_space s.[!q] do incr q done;
     !q + 9 <= String.length s && String.sub s !q 9 = "endstream") in
  let len = match declared with
    | Some len when ok len -> len
    | _ ->
      let e = find_from s "endstream" p in
      if e < 0 then String.length s - p
      else
        (* the end of line before "endstream" is not the data's *)
        let e = if e > p && s.[e - 1] = '\n' then e - 1 else e in
        let e = if e > p && s.[e - 1] = '\r' then e - 1 else e in
        e - p in
  { sdict = d; sdata = s; soff = p; slen = len; sobj = obj }

(* the strings of an object read from the file, decrypted *)
and decrypt_strings f obj v =
  let rec go v = match v with
    | Str s -> Str (f.decrypt_string obj s)
    | Array a -> Array (Array.map go a)
    | Dict d -> Dict (List.map (fun (k, v) -> (k, go v)) d)
    | Stream st -> Stream { st with sdict = List.map (fun (k, v) -> (k, go v)) st.sdict }
    | v -> v in
  go v

and fetch f n =
  match Hashtbl.find_opt f.cache n with
  | Some v -> v
  | None ->
    if List.mem n f.resolving then Null
    else begin
      f.resolving <- n :: f.resolving;
      let v =
        try
          match Hashtbl.find_opt f.xref n with
          | Some (At off) ->
            let n', g, v = object_at f off in
            if n' <> n then damaged "object %d found at %d" n' off;
            decrypt_strings f (n, g) v
          | Some (In_stream (sn, idx)) -> in_object_stream f sn idx n
          | Some Free | None -> Null
        with Damaged _ | Syntax _ | Invalid_argument _ | Not_found -> Null in
      f.resolving <- List.tl f.resolving;
      Hashtbl.replace f.cache n v;
      v
    end

(* an object stream's objects (7.5.7): not encrypted on their own *)
and in_object_stream f sn idx n =
  let table, data, first =
    match Hashtbl.find_opt f.objstms sn with
    | Some x -> x
    | None ->
      (match fetch f sn with
       | Stream st ->
         let data = decode f st in
         let count = int (resolve f (find st.sdict "N")) and first = int (resolve f (find st.sdict "First")) in
         let l = lexer data in
         let table = Array.init count (fun _ ->
             let a = match token l with TInt a -> a | _ -> -1 in
             let b = match token l with TInt b -> b | _ -> 0 in
             (a, b)) in
         let x = (table, data, first) in
         Hashtbl.replace f.objstms sn x; x
       | _ -> damaged "object stream %d" sn) in
  let at =
    if idx < Array.length table && fst table.(idx) = n then snd table.(idx)
    else match Array.find_opt (fun (a, _) -> a = n) table with Some (_, o) -> o | None -> damaged "%d not in %d" n sn in
  parse (lexer ~pos:(first + at) data)

and resolve f v =
  match v with
  | Ref (n, _) -> fetch f n
  | v -> v

(* a stream's data through its filters, up to the first image filter
   (whose name is returned with its parameters) *)
and decode_partial f (st : stream) =
  let raw = String.sub st.sdata st.soff st.slen in
  let raw = f.decrypt_stream st.sobj st.sdict raw in
  let filters = match resolve f (find st.sdict "Filter") with
    | Name n -> [ n ]
    | Array a -> Array.to_list a |> List.filter_map (fun v -> match resolve f v with Name n -> Some n | _ -> None)
    | _ -> [] in
  let parms = match resolve f (find st.sdict "DecodeParms") with
    | Dict d -> [ d ]
    | Array a -> Array.to_list a |> List.map (fun v -> match resolve f v with Dict d -> d | _ -> [])
    | _ -> match resolve f (find st.sdict "DP") with Dict d -> [ d ] | _ -> [] in
  let rec go data filters parms =
    match filters with
    | [] -> (data, None)
    | name :: rest ->
      let p, prest = match parms with p :: r -> (p, r) | [] -> ([], []) in
      let gi k d = match resolve f (find p k) with Int i -> i | _ -> d in
      let predicted data =
        Filters.predict ~predictor:(gi "Predictor" 1) ~colors:(gi "Colors" 1)
          ~bpc:(gi "BitsPerComponent" 8) ~columns:(gi "Columns" 1) data in
      match name with
      | "FlateDecode" | "Fl" -> go (predicted (Filters.flate data)) rest prest
      | "LZWDecode" | "LZW" -> go (predicted (Filters.lzw ~early:(gi "EarlyChange" 1) data)) rest prest
      | "ASCIIHexDecode" | "AHx" -> go (Filters.ascii_hex data) rest prest
      | "ASCII85Decode" | "A85" -> go (Filters.ascii85 data) rest prest
      | "RunLengthDecode" | "RL" -> go (Filters.run_length data) rest prest
      | "Crypt" -> go data rest prest
      | other -> (data, Some (other, p)) in
  go raw filters parms

and decode f st = fst (decode_partial f st)

(* ---- the cross-reference ---- *)

let set_once f n e = if not (Hashtbl.mem f.xref n) then Hashtbl.replace f.xref n e

(* a table section ("xref" ... "trailer" << >>) at [off]: its trailer *)
let read_table f off =
  let l = lexer ~pos:off f.data in
  (match token l with TKw "xref" -> () | _ -> damaged "no xref at %d" off);
  let rec sections () =
    let save = l.pos in
    match token l with
    | TInt start ->
      (match token l with
       | TInt count ->
         for i = 0 to count - 1 do
           let o = token l in
           let _g = token l in
           let k = token l in
           match o, k with
           | TInt o, TKw "n" -> if o > 0 then set_once f (start + i) (At o) else set_once f (start + i) Free
           | _, TKw "f" -> set_once f (start + i) Free
           | _ -> damaged "a bad xref entry"
         done;
         sections ()
       | _ -> damaged "a bad xref section")
    | TKw "trailer" -> (match parse l with Dict d -> d | _ -> damaged "no trailer")
    | _ -> l.pos <- save; damaged "no trailer" in
  sections ()

(* a cross-reference stream (7.5.8) at [off]: its dictionary *)
let read_stream f off =
  match object_at f off with
  | _, _, Stream st when find st.sdict "Type" = Name "XRef" ->
    let data = decode f st in
    let w = match find st.sdict "W" with Array a -> Array.map (fun v -> int v) a | _ -> damaged "no W" in
    if Array.length w < 3 then damaged "short W";
    let size = int (find st.sdict "Size") in
    let index = match find st.sdict "Index" with
      | Array a -> let rec pairs i = if i + 1 >= Array.length a then [] else (int a.(i), int a.(i + 1)) :: pairs (i + 2) in pairs 0
      | _ -> [ (0, size) ] in
    let rowlen = w.(0) + w.(1) + w.(2) in
    let pos = ref 0 in
    let field width default =
      if width = 0 then default
      else begin
        let v = ref 0 in
        for _ = 1 to width do
          v := (!v lsl 8) lor (if !pos < String.length data then Char.code data.[!pos] else 0); incr pos
        done; !v
      end in
    List.iter (fun (start, count) ->
        for i = 0 to count - 1 do
          if !pos + rowlen <= String.length data then begin
            let ty = field w.(0) 1 in
            let a = field w.(1) 0 in
            let b = field w.(2) 0 in
            match ty with
            | 0 -> set_once f (start + i) Free
            | 1 -> set_once f (start + i) (if a > 0 then At a else Free)
            | 2 -> set_once f (start + i) (In_stream (a, b))
            | _ -> ()
          end
        done) index;
    st.sdict
  | _ -> damaged "no xref stream at %d" off

(* the chain of sections from the last *)
let read_xref f start =
  let seen = Hashtbl.create 4 in
  let rec go off first =
    if Hashtbl.mem seen off then ()
    else begin
      Hashtbl.replace seen off ();
      let l = lexer ~pos:off f.data in
      let trailer = match token l with
        | TKw "xref" ->
          let t = read_table f off in
          (* a hybrid file's stream of the objects compressed *)
          (match find t "XRefStm" with Int o -> (try ignore (read_stream f o) with Damaged _ | Syntax _ -> ()) | _ -> ());
          t
        | _ -> read_stream f off in
      if first then f.trailer <- trailer;
      match find trailer "Prev" with
      | Int p -> (try go p false with Damaged _ | Syntax _ -> ())
      | _ -> ()
    end in
  go start true

(* ---- repair: every "n g obj" of the file ---- *)

let repair f =
  Hashtbl.reset f.xref; Hashtbl.reset f.cache; Hashtbl.reset f.objstms;
  f.repaired <- true;
  let s = f.data in
  let n = String.length s in
  let trailer = ref [] in
  let i = ref 0 in
  while !i < n - 3 do
    let j = find_from s "obj" !i in
    if j < 0 then i := n
    else begin
      (* "n g obj": back over the generation and the number *)
      let isdig c = c >= '0' && c <= '9' in
      let k = ref (j - 1) in
      while !k >= 0 && is_space s.[!k] do decr k done;
      let ge = !k in
      while !k >= 0 && isdig s.[!k] do decr k done;
      let gs = !k + 1 in
      while !k >= 0 && is_space s.[!k] do decr k done;
      let ne = !k in
      while !k >= 0 && isdig s.[!k] do decr k done;
      let ns = !k + 1 in
      let after = j + 3 in
      if ge >= gs && ne >= ns && ns <= ne && (ns = 0 || not (isdig s.[ns - 1]))
         && (after >= n || not (is_regular s.[after]) ) then begin
        let num = int_of_string (String.sub s ns (ne - ns + 1)) in
        Hashtbl.replace f.xref num (At ns);
        (* an object stream's objects, and xref streams' trailers *)
        (try
           match object_at f ns with
           | _, _, Stream st ->
             (match find st.sdict "Type" with
              | Name "ObjStm" ->
                let data = decode f st in
                let count = int (find st.sdict "N") in
                let l = lexer data in
                for idx = 0 to count - 1 do
                  match token l, token l with
                  | TInt a, TInt _ -> if not (Hashtbl.mem f.xref a) then Hashtbl.replace f.xref a (In_stream (num, idx))
                  | _ -> ()
                done
              | Name "XRef" -> if find st.sdict "Root" <> Null then trailer := st.sdict
              | _ -> ())
           | _ -> ()
         with Damaged _ | Syntax _ | Invalid_argument _ -> ())
      end;
      i := j + 3
    end
  done;
  (* the trailers' dictionaries: the last with a /Root *)
  let p = ref 0 in
  while !p >= 0 do
    let t = find_from s "trailer" !p in
    if t < 0 then p := -1
    else begin
      (match parse (lexer ~pos:(t + 7) s) with
       | Dict d when find d "Root" <> Null -> trailer := d
       | _ -> ());
      p := t + 7
    end
  done;
  if find !trailer "Root" = Null then begin
    (* no trailer: the catalog found among the objects *)
    let root = Hashtbl.fold (fun num _ acc ->
        match acc with
        | Some _ -> acc
        | None -> (match fetch f num with Dict d when find d "Type" = Name "Catalog" -> Some num | _ -> None))
        f.xref None in
    match root with
    | Some r -> trailer := [ ("Root", Ref (r, 0)) ]
    | None -> ()      (* no catalog: Doc looks for the pages themselves *)
  end;
  Hashtbl.reset f.cache;
  f.trailer <- !trailer

let no_decrypt _ s = s

let of_string ?(setup = fun _ -> ()) data =
  let f = { data; xref = Hashtbl.create 1024; trailer = []; cache = Hashtbl.create 1024; objstms = Hashtbl.create 16;
            decrypt_string = no_decrypt; decrypt_stream = (fun _ _ s -> s); resolving = []; repaired = false } in
  if String.length data < 8 || find_from (String.sub data 0 (min 1024 (String.length data))) "%PDF" 0 < 0 then
    damaged "not a PDF file";
  (* the header may come after some junk: offsets count from it *)
  let base = find_from data "%PDF" 0 in
  let f = if base > 0 then { f with data = String.sub data base (String.length data - base) } else f in
  let ok =
    try
      let sx = rfind f.data "startxref" in
      if sx < 0 then damaged "no startxref";
      let off = match token (lexer ~pos:(sx + 9) f.data) with TInt o -> o | _ -> damaged "no offset" in
      read_xref f off;
      setup f;
      (* the catalog reachable, else the cross-reference was wrong *)
      (match resolve f (find f.trailer "Root") with Dict _ -> true | _ -> false)
    with Damaged _ | Syntax _ | Invalid_argument _ -> false in
  if not ok then (repair f; setup f);
  f

(* ---- conveniences ---- *)

let get f (d : dict) k = resolve f (find d k)

let dict f v = match resolve f v with Dict d -> d | Stream s -> s.sdict | _ -> []

let get_dict f d k = dict f (find d k)

let get_name f d k = match get f d k with Name n -> Some n | _ -> None

let get_num f d k default = match get f d k with Int i -> float i | Real x -> x | _ -> default

let get_int f d k default = match get f d k with Int i -> i | Real x -> int_of_float x | _ -> default

let get_array f d k = match get f d k with Array a -> Array.map (resolve f) a | _ -> [||]

let nums f v = match resolve f v with
  | Array a -> Array.map (fun x -> num (resolve f x)) a
  | _ -> [||]
