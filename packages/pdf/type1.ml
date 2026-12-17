(* Type 1 fonts (Adobe Type 1 Font Format), as PDF embeds them (FontFile:
   the clear part, then the eexec-encrypted one, binary or hexadecimal; a
   PFB's segment headers are skipped): the font matrix, the built-in
   encoding, the Subrs and the CharStrings, and the outlines of their
   charstrings (flex, seac; hints ignored), in ems. *)

type t = {
  matrix : Path.matrix;
  encoding : string array;                         (* code -> glyph name *)
  charstrings : (string, string) Hashtbl.t;        (* name -> decrypted charstring *)
  subrs : string array;
}

exception Bad of string

(* eexec's and the charstrings' cipher *)
let decrypt r0 skip s =
  let r = ref r0 in
  let n = String.length s in
  let b = Bytes.create (max 0 (n - skip)) in
  for i = 0 to n - 1 do
    let c = Char.code (String.unsafe_get s i) in
    let p = c lxor (!r lsr 8) in
    r := ((c + !r) * 52845 + 22719) land 0xFFFF;
    if i >= skip then Bytes.unsafe_set b (i - skip) (Char.unsafe_chr (p land 255))
  done;
  Bytes.to_string b

let find_from s pat from =
  let n = String.length s and m = String.length pat in
  let rec go i = if i + m > n then -1 else if String.sub s i m = pat then i else go (i + 1) in
  if from < 0 then -1 else go from

(* a PFB file's segments joined *)
let unpfb s =
  if String.length s < 6 || Char.code s.[0] <> 0x80 then s
  else begin
    let b = Buffer.create (String.length s) in
    let p = ref 0 in
    (try
       while !p + 6 <= String.length s && Char.code s.[!p] = 0x80 && Char.code s.[!p + 1] <> 3 do
         let len = Char.code s.[!p + 2] lor (Char.code s.[!p + 3] lsl 8) lor (Char.code s.[!p + 4] lsl 16) lor (Char.code s.[!p + 5] lsl 24) in
         let len = min len (String.length s - !p - 6) in
         Buffer.add_string b (String.sub s (!p + 6) len);
         p := !p + 6 + len
       done
     with Invalid_argument _ -> ());
    Buffer.contents b
  end

let is_hex c = Pdfobj.hexval c >= 0

let load ?(length1 = 0) data =
  let data = unpfb data in
  (* the clear part ends after "eexec" and its end of line *)
  let ex = find_from data "eexec" 0 in
  if ex < 0 then raise (Bad "no eexec");
  let clear = String.sub data 0 ex in
  let start = ref (ex + 5) in
  while !start < String.length data && Pdfobj.is_space data.[!start] do incr start done;
  ignore length1;
  let enc = String.sub data !start (String.length data - !start) in
  let enc =
    if String.length enc >= 4 && is_hex enc.[0] && is_hex enc.[1] && is_hex enc.[2] && is_hex enc.[3] then
      Filters.ascii_hex enc
    else enc in
  let priv = decrypt 55665 4 enc in
  (* the font matrix and the encoding, from the clear part *)
  let matrix =
    let i = find_from clear "/FontMatrix" 0 in
    if i < 0 then { Path.identity with a = 0.001; d = 0.001 }
    else
      let l = Pdfobj.lexer ~pos:(i + 11) clear in
      match Pdfobj.parse ~refs:false l with
      | Pdfobj.Array [| a; b; c; d; e; f |] ->
        let n = Pdfobj.num in { Path.a = n a; b = n b; c = n c; d = n d; e = n e; f = n f }
      | _ -> { Path.identity with a = 0.001; d = 0.001 } in
  let encoding =
    let i = find_from clear "/Encoding" 0 in
    if i < 0 || find_from clear "StandardEncoding" i = i + 10 then Array.copy Pdf_tables.standard
    else begin
      let e = Array.make 256 ".notdef" in
      (* "dup 65 /A put" *)
      let l = Pdfobj.lexer ~pos:(i + 9) clear in
      let rec go n =
        if n > 2000 then ()
        else match Pdfobj.token l with
          | Pdfobj.TKw "dup" ->
            (match Pdfobj.token l with
             | Pdfobj.TInt code ->
               (match Pdfobj.token l with
                | Pdfobj.TName name -> if code >= 0 && code < 256 then e.(code) <- name; go (n + 1)
                | _ -> go (n + 1))
             | _ -> go (n + 1))
          | Pdfobj.TKw ("readonly" | "def") when n > 0 -> ()
          | Pdfobj.TEof -> ()
          | _ -> go (n + 1) in
      go 0;
      e
    end in
  let leniv =
    let i = find_from priv "/lenIV" 0 in
    if i < 0 then 4 else match Pdfobj.token (Pdfobj.lexer ~pos:(i + 6) priv) with Pdfobj.TInt n -> n | _ -> 4 in
  let cs s = if leniv < 0 then s else decrypt 4330 leniv s in
  (* binary runs: "n RD <n bytes>" (RD or -| as the font names it) *)
  let read_binary l =
    match Pdfobj.token l with
    | Pdfobj.TInt n ->
      (match Pdfobj.token l with
       | Pdfobj.TKw _ ->
         let p = l.Pdfobj.pos + 1 in
         if p + n <= String.length priv && n >= 0 then (l.Pdfobj.pos <- p + n; Some (String.sub priv p n)) else None
       | _ -> None)
    | _ -> None in
  let subrs =
    let i = find_from priv "/Subrs" 0 in
    if i < 0 then [||]
    else begin
      let l = Pdfobj.lexer ~pos:(i + 6) priv in
      let n = match Pdfobj.token l with Pdfobj.TInt n -> n | _ -> 0 in
      let a = Array.make (max 0 (min n 65536)) "" in
      let rec go k =
        if k >= Array.length a then ()
        else match Pdfobj.token l with
          | Pdfobj.TKw "dup" ->
            (match Pdfobj.token l with
             | Pdfobj.TInt idx ->
               (match read_binary l with
                | Some b -> if idx >= 0 && idx < Array.length a then a.(idx) <- cs b; go (k + 1)
                | None -> ())
             | _ -> ())
          | Pdfobj.TEof -> ()
          | Pdfobj.TKw ("ND" | "|-" | "def" | "readonly" | "noaccess" | "NP" | "|" | "put") -> go k
          | Pdfobj.TName "CharStrings" -> ()
          | _ -> go k in
      go 0;
      a
    end in
  let charstrings = Hashtbl.create 256 in
  let i = find_from priv "/CharStrings" 0 in
  if i >= 0 then begin
    let l = Pdfobj.lexer ~pos:(i + 12) priv in
    let rec go guard =
      if guard > 100000 then ()
      else match Pdfobj.token l with
        | Pdfobj.TName name ->
          (match read_binary l with
           | Some b -> Hashtbl.replace charstrings name (cs b); go (guard + 1)
           | None -> go (guard + 1))
        | Pdfobj.TKw "end" when Hashtbl.length charstrings > 0 -> ()
        | Pdfobj.TEof -> ()
        | _ -> go (guard + 1) in
    go 0
  end;
  { matrix; encoding; charstrings; subrs }

exception Seac of string option * string option * float * float * float * float * float

let std_name c = if c >= 0 && c < 256 then (match Pdf_tables.standard.(c) with ".notdef" -> None | n -> Some n) else None

(* a charstring's outline (glyph space: sbx, the left side bearing,
   included), its advance, its left side bearing *)
let raw_glyph t name =
  let p = Path.create () in
  let width = ref 0. and sbx = ref 0. in
  match Hashtbl.find_opt t.charstrings name with
  | None -> (p, 0., 0.)
  | Some code ->
    let st = Array.make 32 0. and sp = ref 0 in
    let ps = ref [] in
    let x = ref 0. and y = ref 0. in
    let open_ = ref false in
    let flexing = ref false and flex = ref [] in
    let mv () = if !open_ then Path.close p; Path.move p !x !y; open_ := true in
    let ln () = if not !open_ then mv () else Path.line p !x !y in
    let depth = ref 0 in
    let fin = ref false in
    let rec run s =
      let n = String.length s in
      let i = ref 0 in
      while !i < n && not !fin do
        let v = Char.code s.[!i] in
        incr i;
        if v >= 32 then begin
          let num =
            if v <= 246 then float (v - 139)
            else if v <= 250 then (let w = Char.code s.[!i] in incr i; float ((v - 247) * 256 + w + 108))
            else if v <= 254 then (let w = Char.code s.[!i] in incr i; float (- (v - 251) * 256 - w - 108))
            else begin
              let b k = if !i + k < n then Char.code s.[!i + k] else 0 in
              let hi = (b 0 lsl 8) lor b 1 in
              let w = float (if hi >= 0x8000 then hi - 0x10000 else hi) *. 65536. +. float ((b 2 lsl 8) lor b 3) in
              i := !i + 4;
              w
            end in
          if !sp < 32 then (st.(!sp) <- num; incr sp)
        end else begin
          let arg k = if k < !sp then st.(k) else 0. in
          (match v with
           | 13 -> (* hsbw *) sbx := arg 0; width := arg 1; x := arg 0; y := 0.; sp := 0
           | 21 ->
             x := !x +. arg 0; y := !y +. arg 1;
             if !flexing then flex := (!x, !y) :: !flex else mv ();
             sp := 0
           | 22 -> x := !x +. arg 0; if !flexing then flex := (!x, !y) :: !flex else mv (); sp := 0
           | 4 -> y := !y +. arg 0; if !flexing then flex := (!x, !y) :: !flex else mv (); sp := 0
           | 5 -> x := !x +. arg 0; y := !y +. arg 1; ln (); sp := 0
           | 6 -> x := !x +. arg 0; ln (); sp := 0
           | 7 -> y := !y +. arg 0; ln (); sp := 0
           | 8 | 30 | 31 ->
             let dx1, dy1, dx2, dy2, dx3, dy3 = match v with
               | 8 -> (arg 0, arg 1, arg 2, arg 3, arg 4, arg 5)
               | 30 -> (0., arg 0, arg 1, arg 2, arg 3, 0.)
               | _ -> (arg 0, 0., arg 1, arg 2, 0., arg 3) in
             if not !open_ then mv ();
             let x1 = !x +. dx1 and y1 = !y +. dy1 in
             let x2 = x1 +. dx2 and y2 = y1 +. dy2 in
             let x3 = x2 +. dx3 and y3 = y2 +. dy3 in
             Path.curve p x1 y1 x2 y2 x3 y3; x := x3; y := y3; sp := 0
           | 9 -> if !open_ then (Path.close p; open_ := false); sp := 0
           | 10 ->
             if !sp > 0 then begin
               decr sp;
               let k = int_of_float st.(!sp) in
               if k >= 0 && k < Array.length t.subrs && !depth < 10 then (incr depth; run t.subrs.(k); decr depth)
             end
           | 11 -> i := n
           | 14 -> fin := true
           | 1 | 3 -> sp := 0
           | 12 ->
             let op = if !i < n then Char.code s.[!i] else 0 in
             incr i;
             (match op with
              | 7 -> (* sbw *) sbx := arg 0; width := arg 2; x := arg 0; y := arg 1; sp := 0
              | 6 -> raise (Seac (std_name (int_of_float (arg 3)), std_name (int_of_float (arg 4)), arg 0, arg 1, arg 2, !width, !sbx))
              | 12 -> if !sp >= 2 then (st.(!sp - 2) <- (if st.(!sp - 1) = 0. then 0. else st.(!sp - 2) /. st.(!sp - 1)); decr sp)
              | 16 ->
                (* callothersubr: flex (0, 1, 2), hint replacement (3) *)
                if !sp >= 2 then begin
                  let othersubr = int_of_float st.(!sp - 1) and nargs = int_of_float st.(!sp - 2) in
                  let nargs = max 0 (min nargs (!sp - 2)) in
                  let args = Array.sub st (!sp - 2 - nargs) nargs in
                  sp := !sp - 2 - nargs;
                  (match othersubr with
                   | 1 -> flexing := true; flex := []
                   | 2 -> ()
                   | 0 ->
                     flexing := false;
                     (match List.rev !flex with
                      | [ _ref; p1; p2; p3; p4; p5; p6 ] ->
                        if not !open_ then (Path.move p (fst _ref) (snd _ref); open_ := true);
                        let (a, b) = p1 and (c, d) = p2 and (e, f) = p3 in Path.curve p a b c d e f;
                        let (a, b) = p4 and (c, d) = p5 and (e, f) = p6 in Path.curve p a b c d e f;
                        x := fst p6; y := snd p6
                      | _ -> ());
                     ps := [ !x; !y ]
                   | 3 -> ps := [ 3. ]
                   | _ -> ps := List.rev (Array.to_list args))
                end
              | 17 -> (match !ps with v :: r -> ps := r; if !sp < 32 then (st.(!sp) <- v; incr sp) | [] -> ())
              | 33 -> x := arg 0; y := arg 1; sp := 0
              | _ -> sp := 0)
           | _ -> sp := 0)
        end
      done in
    run code;
    if !open_ then Path.close p;
    (p, !width, !sbx)

(* in ems through the font matrix; seac's accent moved where its
   arguments say (relative to the base's side bearing) *)
let glyph t name =
  let m = t.matrix in
  let through (q : Path.t) =
    let r = Path.create () in
    List.iter (fun s ->
        match s with
        | Path.Move (x, y) -> let x, y = Path.apply m x y in Path.move r x y
        | Path.Line (x, y) -> let x, y = Path.apply m x y in Path.line r x y
        | Path.Curve (a, b, c, d, e, f) ->
          let a, b = Path.apply m a b and c, d = Path.apply m c d and e, f = Path.apply m e f in Path.curve r a b c d e f
        | Path.Close -> Path.close r) (List.rev q.Path.segs);
    r in
  match raw_glyph t name with
  | (p, w, _) -> (through p, w)
  | exception Seac (base, accent, asb, adx, ady, w, sbx) ->
    (* the accent's outline (its own side bearing in it) moved by adx, from
       the composite's side bearing less the accent's (pdf.js's way) *)
    let p = Path.create () in
    (match base with
     | Some b -> (match raw_glyph t b with (q, _, _) -> Path.append p q 0. 0. | exception Seac _ -> ())
     | None -> ());
    (match accent with
     | Some a -> (match raw_glyph t a with (q, _, _) -> Path.append p q (adx +. sbx -. asb) ady | exception Seac _ -> ())
     | None -> ());
    (through p, w)
