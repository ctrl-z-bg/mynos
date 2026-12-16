(* Glyph names and Unicode (the Adobe Glyph List's rules: the list itself,
   "uniXXXX", "uXXXX[XX]", a suffix after a dot dropped, ligatures by "_"),
   and the base encodings by name. *)

(* a code point as UTF-8 *)
let utf8 b cp =
  if cp < 0x80 then Buffer.add_char b (Char.chr cp)
  else if cp < 0x800 then (Buffer.add_char b (Char.chr (0xC0 lor (cp lsr 6))); Buffer.add_char b (Char.chr (0x80 lor (cp land 0x3F))))
  else if cp < 0x10000 then begin
    Buffer.add_char b (Char.chr (0xE0 lor (cp lsr 12))); Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 6) land 0x3F)));
    Buffer.add_char b (Char.chr (0x80 lor (cp land 0x3F)))
  end else begin
    Buffer.add_char b (Char.chr (0xF0 lor (cp lsr 18))); Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 12) land 0x3F)));
    Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 6) land 0x3F))); Buffer.add_char b (Char.chr (0x80 lor (cp land 0x3F)))
  end

(* the first code point of a UTF-8 string *)
let first_code_point s =
  let n = String.length s in
  if n = 0 then 0
  else
    let c = Char.code s.[0] in
    let cont i = if i < n then Char.code s.[i] land 0x3F else 0 in
    if c < 0x80 then c
    else if c < 0xE0 then ((c land 0x1F) lsl 6) lor cont 1
    else if c < 0xF0 then ((c land 0x0F) lsl 12) lor (cont 1 lsl 6) lor cont 2
    else ((c land 0x07) lsl 18) lor (cont 1 lsl 12) lor (cont 2 lsl 6) lor cont 3

let agl = lazy (
  let h = Hashtbl.create 4500 in
  List.iter (fun line ->
      match String.split_on_char ' ' line with
      | name :: first :: _ -> (match int_of_string_opt ("0x" ^ first) with Some u -> Hashtbl.replace h name u | None -> ())
      | _ -> ()) (String.split_on_char '\n' Pdf_tables.agl);
  h)

let hex s = if s <> "" && String.for_all (function '0' .. '9' | 'A' .. 'F' -> true | _ -> false) s then int_of_string_opt ("0x" ^ s) else None

(* the first code point a glyph name stands for *)
let unicode_of_name name =
  let base = match String.index_opt name '.' with Some 0 -> name | Some i -> String.sub name 0 i | None -> name in
  let base = match String.index_opt base '_' with Some i when i > 0 -> String.sub base 0 i | _ -> base in
  match Hashtbl.find_opt (Lazy.force agl) base with
  | Some u -> Some u
  | None ->
    let n = String.length base in
    if n >= 7 && String.sub base 0 3 = "uni" then hex (String.sub base 3 4)
    else if n >= 5 && n <= 7 && base.[0] = 'u' then hex (String.sub base 1 (n - 1))
    else if n >= 2 && n <= 5 && (base.[0] = 'g' || base.[0] = 'G') then None
    else None

(* every code point a name stands for (a ligature's several) *)
let unicodes_of_name name =
  let base = match String.index_opt name '.' with Some i when i > 0 -> String.sub name 0 i | _ -> name in
  if String.contains base '_' then
    List.filter_map unicode_of_name (String.split_on_char '_' base)
  else if String.length base > 7 && String.sub base 0 3 = "uni" && (String.length base - 3) mod 4 = 0 then
    List.init ((String.length base - 3) / 4) (fun i -> hex (String.sub base (3 + 4 * i) 4)) |> List.filter_map Fun.id
  else match unicode_of_name base with Some u -> [ u ] | None -> []

let encoding_by_name = function
  | "StandardEncoding" -> Some Pdf_tables.standard
  | "WinAnsiEncoding" -> Some Pdf_tables.win_ansi
  | "MacRomanEncoding" -> Some Pdf_tables.mac_roman
  | "MacExpertEncoding" -> Some Pdf_tables.mac_expert
  | "PDFDocEncoding" -> Some Pdf_tables.pdf_doc
  | "SymbolEncoding" -> Some Pdf_tables.symbol
  | "ZapfDingbatsEncoding" | "DingbatsEncoding" -> Some Pdf_tables.dingbats
  | _ -> None
