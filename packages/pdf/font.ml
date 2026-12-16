(* PDF's fonts (ISO 32000-1, 9.5 to 9.10): from a font dictionary to what
   the text operators need: a string's codes, each code's width and its
   glyph's outline (in text space: ems), its text (ToUnicode, else the
   glyph's name). Simple fonts (Type1, MMType1, TrueType, Type3) and
   composite ones (Type0, with CIDFontType0 or CIDFontType2). A font not
   embedded is drawn with the system's fonts: Liberation's (metric-
   compatible with Helvetica, Times and Courier), DejaVu Sans for symbols;
   [system] reads them (the program says where they are). *)

open Pdfobj

let system : (string -> string option) ref = ref (fun _ -> None)

type program =
  | TT of Truetype.t
  | CF of Cff.t
  | T1 of Type1.t
  | No_program

type type3 = { procs : dict; t3matrix : Path.matrix; t3res : dict }

type t = {
  id : int;                              (* a number of its own (the glyph cache's key) *)
  subtype : string;
  base : string;
  program : program;
  symbolic : bool;
  names : string array;                  (* simple: code -> glyph name ("" none) *)
  explicit : bool;                       (* simple: an /Encoding in the PDF *)
  widths : float array;                  (* simple: code -> width in text space, nan if none *)
  missing : float;
  cmap : Cmap.t option;                  (* composite *)
  cid_w : (int, float) Hashtbl.t;        (* composite: CID -> width (text space) *)
  dw : float;
  cid_to_gid : int array option;         (* CIDFontType2's map; None: identity *)
  vertical : bool;
  type3 : type3 option;
  tounicode : Cmap.t option;
  glyphs : (int, Path.t) Hashtbl.t;      (* code (or CID) -> outline *)
  mutable cid_table : (int, int) Hashtbl.t option;
  mutable post : (string, int) Hashtbl.t option;
  substituted : bool;                    (* not embedded: the system's font drawn *)
}

let counter = ref 0

(* ---- the program ---- *)

let load_program f (desc : dict) =
  let stream k = match Pdffile.get f desc k with Stream s -> Some s | _ -> None in
  try
    match stream "FontFile2" with
    | Some s -> TT (Truetype.load (Pdffile.decode f s))
    | None ->
      match stream "FontFile3" with
      | Some s ->
        let data = Pdffile.decode f s in
        (match Pdffile.get_name f s.sdict "Subtype" with
         | Some "OpenType" ->
           let tt = Truetype.load data in
           (match Truetype.table tt "CFF " with
            | Some (o, l) -> CF (Cff.load (String.sub data o l))
            | None -> TT tt)
         | _ -> CF (Cff.load data))
      | None ->
        match stream "FontFile" with
        | Some s -> T1 (Type1.load (Pdffile.decode f s))
        | None -> No_program
  with Truetype.Bad _ | Cff.Bad _ | Type1.Bad _ | Invalid_argument _ | Not_found | Division_by_zero -> No_program

(* a font the PDF does not embed: the system's nearest *)
let substitute base (flags : int) =
  let b = String.lowercase_ascii base in
  let has s = let n = String.length s in
    let rec go i = i + n <= String.length b && (String.sub b i n = s || go (i + 1)) in go 0 in
  let fixed = has "courier" || has "mono" || has "consol" || flags land 1 <> 0 in
  let serif = has "times" || has "serif" && not (has "sans") || has "georgia" || has "roman" || has "garamond"
              || has "book" || has "minion" || has "palatino" || has "cambria"
              || (flags land 2 <> 0 && not (has "sans") && not (has "arial") && not (has "helvetica")) in
  let bold = has "bold" || has "black" || has "heavy" || has "semibold" || has "demi" || flags land 0x40000 <> 0 in
  let italic = has "italic" || has "oblique" || flags land 64 <> 0 in
  let fam = if fixed then "Mono" else if serif then "Serif" else "Sans" in
  let style = match bold, italic with
    | false, false -> "Regular" | true, false -> "Bold" | false, true -> "Italic" | true, true -> "BoldItalic" in
  let symbolic = has "symbol" || has "dingbat" || has "wingding" in
  let file = if symbolic then "DejaVuSans.ttf" else Printf.sprintf "Liberation%s-%s.ttf" fam style in
  match !system file with
  | Some data -> (try TT (Truetype.load data) with Truetype.Bad _ -> No_program)
  | None -> No_program

(* ---- encodings ---- *)

let differences f (enc : dict) names =
  match Pdffile.get f enc "Differences" with
  | Array a ->
    let code = ref 0 in
    Array.iter (fun v -> match Pdffile.resolve f v with
        | Int c -> code := c
        | Name n -> if !code >= 0 && !code < 256 then names.(!code) <- n; incr code
        | _ -> ()) a
  | _ -> ()

let load f (fd : dict) =
  incr counter;
  let subtype = Option.value (Pdffile.get_name f fd "Subtype") ~default:"Type1" in
  let base = Option.value (Pdffile.get_name f fd "BaseFont") ~default:"" in
  let tounicode = match Pdffile.get f fd "ToUnicode" with
    | Stream s -> (try Some (Cmap.parse (Pdffile.decode f s)) with _ -> None)
    | _ -> None in
  let empty = { id = !counter; subtype; base; program = No_program; symbolic = false; names = [||]; explicit = false;
                widths = [||]; missing = 0.; cmap = None; cid_w = Hashtbl.create 1; dw = 1.; cid_to_gid = None;
                vertical = false; type3 = None; tounicode; glyphs = Hashtbl.create 64; cid_table = None; post = None;
                substituted = false } in
  if subtype = "Type0" then begin
    let desc = match Pdffile.get f fd "DescendantFonts" with
      | Array a when Array.length a > 0 -> Pdffile.dict f a.(0)
      | v -> Pdffile.dict f v in
    let fdesc = Pdffile.get_dict f desc "FontDescriptor" in
    let program = load_program f fdesc in
    let substituted = program = No_program in
    let program = if substituted then substitute base (Pdffile.get_int f fdesc "Flags" 0) else program in
    let cmap = match Pdffile.get f fd "Encoding" with
      | Name "Identity-V" -> Cmap.identity ~vertical:true
      | Name _ -> Cmap.identity ~vertical:false
      | Stream s ->
        (try
           Cmap.parse ~usecmap:(function
               | "Identity-H" -> Some (Cmap.identity ~vertical:false)
               | "Identity-V" -> Some (Cmap.identity ~vertical:true)
               | _ -> None) (Pdffile.decode f s)
         with _ -> Cmap.identity ~vertical:false)
      | _ -> Cmap.identity ~vertical:false in
    let cid_w = Hashtbl.create 256 in
    (match Pdffile.get f desc "W" with
     | Array a ->
       let n = Array.length a in
       let i = ref 0 in
       while !i < n do
         (match Pdffile.resolve f a.(!i) with
          | Int c ->
            if !i + 1 < n then
              (match Pdffile.resolve f a.(!i + 1) with
               | Array ws ->
                 Array.iteri (fun k w -> Hashtbl.replace cid_w (c + k) (num (Pdffile.resolve f w) /. 1000.)) ws; i := !i + 2
               | (Int _ | Real _) as lv when !i + 2 < n ->
                 let last = int lv in
                 let w = num (Pdffile.resolve f a.(!i + 2)) /. 1000. in
                 for k = c to min last (c + 65535) do Hashtbl.replace cid_w k w done;
                 i := !i + 3
               | _ -> i := n)
            else i := n
          | Real _ -> i := !i + 1
          | _ -> i := !i + 1)
       done
     | _ -> ());
    let dw = Pdffile.get_num f desc "DW" 1000. /. 1000. in
    let cid_to_gid = match Pdffile.get f desc "CIDToGIDMap" with
      | Stream s ->
        let d = Pdffile.decode f s in
        Some (Array.init (String.length d / 2) (fun i -> (Char.code d.[2 * i] lsl 8) lor Char.code d.[2 * i + 1]))
      | _ -> None in
    { empty with program; cmap = Some cmap; cid_w; dw; cid_to_gid; vertical = cmap.Cmap.vertical; substituted;
                 subtype = Option.value (Pdffile.get_name f desc "Subtype") ~default:"CIDFontType2" }
  end else begin
    let fdesc = Pdffile.get_dict f fd "FontDescriptor" in
    let flags = Pdffile.get_int f fdesc "Flags" 0 in
    let program = if subtype = "Type3" then No_program else load_program f fdesc in
    let embedded = program <> No_program in
    let program = if embedded || subtype = "Type3" then program else substitute base flags in
    let symbolic = flags land 4 <> 0 && flags land 32 = 0
                   || (not embedded && (let b = String.lowercase_ascii base in
                                        String.length b >= 6 && (String.sub b 0 6 = "symbol" || String.sub b 0 6 = "zapfdi"))) in
    (* the names of the codes: the PDF's encoding over the base *)
    let enc = Pdffile.get f fd "Encoding" in
    let builtin = match program with
      | T1 t when embedded -> Some (Array.copy t.Type1.encoding)
      | _ -> None in
    let lowered_base = String.lowercase_ascii base in
    let std_symbol = not embedded && (String.length lowered_base >= 6 && String.sub lowered_base 0 6 = "symbol") in
    let std_dingbats = not embedded && (String.length lowered_base >= 6 && String.sub lowered_base 0 6 = "zapfdi") in
    let default_base () =
      if std_symbol then Array.copy Pdf_tables.symbol
      else if std_dingbats then Array.copy Pdf_tables.dingbats
      else match builtin with
        | Some b -> b
        | None -> if subtype = "TrueType" && symbolic then Array.make 256 "" else Array.copy Pdf_tables.standard in
    let names, explicit = match enc with
      | Name n -> ((match Glyphs.encoding_by_name n with Some e -> Array.copy e | None -> default_base ()), true)
      | Dict d ->
        let names = match Pdffile.get_name f d "BaseEncoding" with
          | Some n -> (match Glyphs.encoding_by_name n with Some e -> Array.copy e | None -> default_base ())
          | None -> default_base () in
        differences f d names; (names, true)
      | _ -> (default_base (), false) in
    let names = Array.map (fun n -> if n = ".notdef" then "" else n) names in
    let first = Pdffile.get_int f fd "FirstChar" 0 in
    let ws = Pdffile.get_array f fd "Widths" in
    let t3 = if subtype = "Type3" then begin
        let m = match Pdffile.nums f (find fd "FontMatrix") with
          | [| a; b; c; d; e; f |] -> { Path.a; b; c; d; e; f }
          | _ -> { Path.identity with a = 0.001; d = 0.001 } in
        Some { procs = Pdffile.get_dict f fd "CharProcs"; t3matrix = m; t3res = Pdffile.get_dict f fd "Resources" }
      end else None in
    (* widths in glyph space: /1000, or through a Type 3 font's matrix *)
    let wscale = match t3 with Some t -> t.t3matrix.Path.a | None -> 0.001 in
    let widths = Array.make 256 Float.nan in
    Array.iteri (fun i w -> let c = first + i in if c >= 0 && c < 256 then widths.(c) <- num w *. wscale) ws;
    { empty with program; symbolic; names; explicit; widths; type3 = t3; substituted = not embedded && subtype <> "Type3";
                 missing = Pdffile.get_num f fdesc "MissingWidth" 0. *. wscale }
  end

(* ---- codes ---- *)

(* a string's codes: (bytes, code) each *)
let codes t s =
  match t.cmap with
  | None -> List.init (String.length s) (fun i -> (1, Char.code s.[i]))
  | Some c ->
    let n = String.length s in
    let rec go i acc = if i >= n then List.rev acc else let (len, code) = Cmap.next_code c s i in go (i + len) ((len, code) :: acc) in
    go 0 []

(* ---- glyphs ---- *)

let tt_glyph t tt code =
  let try_cmap key c = Truetype.cmap_lookup tt key c in
  let name = if code < Array.length t.names then t.names.(code) else "" in
  let by_unicode () =
    match Glyphs.unicode_of_name name with
    | Some u -> (match try_cmap (3, 1) u with Some g -> Some g | None -> try_cmap (0, 3) u)
    | None -> None in
  let by_post () =
    if name = "" then None
    else begin
      let h = match t.post with Some h -> h | None -> let h = Truetype.names tt in t.post <- Some h; h in
      Hashtbl.find_opt h name
    end in
  let symbol_cmap () =
    match try_cmap (3, 0) code with
    | Some g -> Some g
    | None ->
      List.fold_left (fun acc hi -> match acc with Some _ -> acc | None -> try_cmap (3, 0) (hi + code)) None [ 0xF000; 0xF100; 0xF200 ] in
  let mac () =
    match try_cmap (1, 0) code with
    | Some g -> Some g
    | None -> None in
  let r =
    if (t.symbolic || not t.explicit) && Truetype.has_cmap tt (3, 0) then
      (match symbol_cmap () with Some g -> Some g | None -> by_unicode ())
    else if Truetype.has_cmap tt (3, 1) || Truetype.has_cmap tt (0, 3) then
      (match by_unicode () with Some g -> Some g | None -> match symbol_cmap () with Some g -> Some g | None -> by_post ())
    else
      (match mac () with Some g -> Some g | None -> match symbol_cmap () with Some g -> Some g | None -> by_post ()) in
  match r with
  | Some g -> g
  | None ->
    (* the last resort: the code as the glyph (subsets often keep it so) *)
    (match by_post () with Some g -> g | None -> if t.symbolic || name = "" then code else 0)

(* a code's outline, in ems (a Type 3 font's are its procedures: None) *)
let outline t (len, code) =
  let key = (len lsl 24) lor code in
  match Hashtbl.find_opt t.glyphs key with
  | Some p -> Some p
  | None ->
    let p =
      match t.cmap with
      | Some cm ->
        let cid = Cmap.cid cm (len, code) in
        (match t.program with
         | TT tt ->
           let gid =
             if t.substituted then
               (* a font not embedded: the code's text through the system font's cmap *)
               let u = match t.tounicode with
                 | Some tu -> (match Cmap.unicode tu (len, code) with Some s -> Glyphs.first_code_point s | None -> cid)
                 | None -> cid in
               Option.value (Truetype.cmap_lookup tt (3, 1) u) ~default:0
             else match t.cid_to_gid with
               | Some m -> if cid < Array.length m then m.(cid) else 0
               | None -> cid in
           Some (Truetype.outline tt gid)
         | CF cff ->
           let gid =
             if cff.Cff.cid then begin
               let h = match t.cid_table with Some h -> h | None -> let h = Cff.cid_table cff in t.cid_table <- Some h; h in
               Option.value (Hashtbl.find_opt h cid) ~default:0
             end else cid in
           Some (fst (Cff.glyph cff gid))
         | T1 t1 -> Some (fst (Type1.glyph t1 (Option.value (Cmap.unicode cm (len, code)) ~default:".notdef")))
         | No_program -> None)
      | None ->
        let name = if code < Array.length t.names then t.names.(code) else "" in
        (match t.program with
         | T1 t1 ->
           let name = if Hashtbl.mem t1.Type1.charstrings name then name else t1.Type1.encoding.(code land 255) in
           Some (fst (Type1.glyph t1 name))
         | CF cff ->
           let g = match (if t.explicit && name <> "" then Cff.glyph_by_name cff name else None) with
             | Some g -> g
             | None ->
               let g = cff.Cff.encoding.(code land 255) in
               if g <> 0 then g
               else match Cff.glyph_by_name cff name with Some g -> g | None -> if cff.Cff.cid then code else 0 in
           Some (fst (Cff.glyph cff g))
         | TT tt -> Some (Truetype.outline tt (tt_glyph t tt code))
         | No_program -> None) in
    (match p with Some p -> Hashtbl.replace t.glyphs key p | None -> ());
    p

(* a code's width in text space (ems) *)
let width t (len, code) =
  match t.cmap with
  | Some cm ->
    let cid = Cmap.cid cm (len, code) in
    (match Hashtbl.find_opt t.cid_w cid with Some w -> w | None -> t.dw)
  | None ->
    let w = if code < Array.length t.widths then t.widths.(code) else Float.nan in
    if not (Float.is_nan w) then w
    else
      (* no width in the PDF (the standard 14): the program's *)
      match t.program with
      | TT tt -> Truetype.advance tt (tt_glyph t tt code)
      | T1 t1 ->
        let name = if code < Array.length t.names then t.names.(code) else "" in
        let _, w = Type1.glyph t1 name in w *. t1.Type1.matrix.Path.a
      | CF cff ->
        let name = if code < Array.length t.names then t.names.(code) else "" in
        (match Cff.glyph_by_name cff name with
         | Some g -> let _, w = Cff.glyph cff g in w *. cff.Cff.matrix.Path.a
         | None -> t.missing)
      | No_program -> if t.missing > 0. then t.missing else 0.5

(* a code's text, for search and copy *)
let text t (len, code) =
  match (match t.tounicode with Some c -> Cmap.unicode c (len, code) | None -> None) with
  | Some s -> s
  | None ->
    let name = if t.cmap = None && code < Array.length t.names then t.names.(code) else "" in
    let b = Buffer.create 4 in
    (match Glyphs.unicodes_of_name name with
     | [] -> if t.cmap = None && code >= 32 && code < 127 then Buffer.add_char b (Char.chr code)
     | us -> List.iter (Glyphs.utf8 b) us);
    Buffer.contents b

let is_space t (len, code) = len = 1 && code = 32
