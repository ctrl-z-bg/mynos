(* The fonts text is measured and drawn in (M2): the Liberation families
   (third_party/liberation-fonts), chosen from CSS's font-family,
   font-weight and font-style; their files read once, from the system RAM
   disk in MyNOS or from third_party on the host (ARIADNE_FONTS overrides).

   Text is measured with the fonts' advances and kerning, at whole pixel
   sizes; each glyph is rasterized once per size (Ttf) and kept as a grey
   mask, which the window draws with Gfx.draw_mask. Without the font files,
   text is measured as Terminus (8 x 16), and the window draws it so.
   The caches are shared by the threads that lay pages out: a mutex keeps
   them whole. *)

type family = Sans | Serif | Mono

type font = {
  ttf : Ttf.t option;
  key : string;          (* "sans-bold 16": for the caches and the tests *)
  size : int;            (* pixels per em *)
  ascent : int;          (* pixels, above the baseline *)
  descent : int;         (* pixels, below it (positive) *)
  line : int;            (* the normal line height *)
}

let lock = Mutex.create ()
let locked f = Mutex.protect lock f

(* ---- the files ---- *)

let dirs () =
  (match Sys.getenv_opt "ARIADNE_FONTS" with Some d -> [ d ] | None -> [])
  @ [ "/share/fonts"; "/"; "../third_party/liberation-fonts"; "third_party/liberation-fonts";
      "../../third_party/liberation-fonts"; "../third_party/dejavu-fonts"; "third_party/dejavu-fonts";
      "../../third_party/dejavu-fonts"; "../third_party/noto-emoji"; "third_party/noto-emoji";
      "../../third_party/noto-emoji" ]

let file_name family bold italic =
  let fam = match family with Sans -> "Sans" | Serif -> "Serif" | Mono -> "Mono" in
  let style = match bold, italic with
    | false, false -> "Regular" | true, false -> "Bold" | false, true -> "Italic" | true, true -> "BoldItalic" in
  Printf.sprintf "Liberation%s-%s.ttf" fam style

let faces : (string, Ttf.t option) Hashtbl.t = Hashtbl.create 16

let face name =
  match Hashtbl.find_opt faces name with
  | Some f -> f
  | None ->
    let f = List.find_map (fun d ->
        let path = Filename.concat d name in
        if Sys.file_exists path then
          (try Some (Ttf.load (In_channel.with_open_bin path In_channel.input_all))
           with _ -> None)
        else None) (dirs ()) in
    Hashtbl.replace faces name f;
    f

(* ---- font-family to a family ---- *)

let family_of_uncached css =
  let names = List.map (fun n ->
      let n = String.trim n in
      let n = if String.length n >= 2 && (n.[0] = '"' || n.[0] = '\'') then String.sub n 1 (String.length n - 2) else n in
      String.lowercase_ascii n) (String.split_on_char ',' css) in
  let contains s sub =
    let ls = String.length s and lsub = String.length sub in
    let rec go i = i + lsub <= ls && (String.sub s i lsub = sub || go (i + 1)) in
    go 0 in
  let classify n =
    if n = "monospace" || contains n "mono" || contains n "courier" || contains n "consol"
       || contains n "menlo" || contains n "monaco" || contains n "code" then Some Mono
    else if n = "sans-serif" || n = "system-ui" || n = "-apple-system" || n = "blinkmacsystemfont"
            || contains n "sans" || contains n "arial" || contains n "helvetica" || contains n "verdana"
            || contains n "tahoma" || contains n "segoe" || contains n "roboto" || contains n "inter"
            || contains n "lato" || contains n "ubuntu" || contains n "trebuchet" || contains n "geneva"
            || contains n "lucida" || contains n "cantarell" || contains n "noto" then Some Sans
    else if n = "serif" || contains n "times" || contains n "georgia" || contains n "serif"
            || contains n "garamond" || contains n "palatino" || contains n "libertine"
            || contains n "cambria" || contains n "book" || contains n "baskerville" then Some Serif
    else None in
  match List.find_map classify names with Some f -> f | None -> Serif

let families : (string, family) Hashtbl.t = Hashtbl.create 64

let family_of css =
  match locked (fun () -> Hashtbl.find_opt families css) with
  | Some f -> f
  | None -> let f = family_of_uncached css in locked (fun () -> Hashtbl.replace families css f); f

(* ---- fonts ---- *)

let fonts : (string, font) Hashtbl.t = Hashtbl.create 64

let get ~family ~bold ~italic ~size =
  let size = max 1 size in
  let fam = match family with Sans -> "sans" | Serif -> "serif" | Mono -> "mono" in
  let key = Printf.sprintf "%s%s%s %d" fam (if bold then "-bold" else "") (if italic then "-italic" else "") size in
  locked (fun () ->
      match Hashtbl.find_opt fonts key with
      | Some f -> f
      | None ->
        let ttf = face (file_name family bold italic) in
        let f = match ttf with
          | Some t ->
            let s v = float v *. float size /. float t.Ttf.upem in
            let ascent = int_of_float (Float.ceil (s t.ascent)) in
            let descent = int_of_float (Float.ceil (s (- t.descent))) in
            { ttf; key; size; ascent; descent;
              line = int_of_float (Float.round (s (t.ascent - t.descent + t.line_gap))) }
          | None -> { ttf = None; key; size; ascent = 12; descent = 4; line = 16 } in
        Hashtbl.replace fonts key f;
        f)

(* ---- code points ---- *)

let decode s f =
  let n = String.length s in
  let i = ref 0 in
  while !i < n do
    let b = Char.code s.[!i] in
    let len, cp =
      if b < 0x80 then (1, b)
      else if b < 0xE0 && !i + 1 < n then (2, ((b land 0x1F) lsl 6) lor (Char.code s.[!i + 1] land 0x3F))
      else if b < 0xF0 && !i + 2 < n then
        (3, ((b land 0x0F) lsl 12) lor ((Char.code s.[!i + 1] land 0x3F) lsl 6) lor (Char.code s.[!i + 2] land 0x3F))
      else if !i + 3 < n then
        (4, ((b land 0x07) lsl 18) lor ((Char.code s.[!i + 1] land 0x3F) lsl 12)
            lor ((Char.code s.[!i + 2] land 0x3F) lsl 6) lor (Char.code s.[!i + 3] land 0x3F))
      else (1, 0xFFFD) in
    f !i len cp;
    i := !i + len
  done

(* ---- measuring ---- *)

(* the fallback faces, in order: a character the font has no glyph for
   (a symbol, a script Liberation lacks) drawn with DejaVu Sans's
   (third_party/dejavu-fonts), else Noto Emoji's (third_party/noto-emoji:
   the emoji past U+1F000) *)
let fallback_names = [| "DejaVuSans.ttf"; "NotoEmoji.ttf" |]
let fallback_face k = if k >= 1 && k <= Array.length fallback_names then face fallback_names.(k - 1) else None

(* Unicode's default ignorable code points a font has no glyph for: not
   drawn, no room taken (an emoji's variation selector U+FE0F, the joiner
   U+200D, the bidi controls, the word joiner...) *)
let ignorable cp =
  (cp >= 0x200B && cp <= 0x200F) || (cp >= 0x202A && cp <= 0x202E) || (cp >= 0x2060 && cp <= 0x206F)
  || (cp >= 0xFE00 && cp <= 0xFE0F) || cp = 0xFEFF || (cp >= 0xE0000 && cp <= 0xE0FFF) || cp = 0x034F
  || (cp >= 0x180B && cp <= 0x180F)

(* the pen's positions: each code point's glyph, its x offset (float px),
   its face: 0 the font's, k the k-th fallback face's *)
let glyph_run font s =
  match font.ttf with
  | None ->
    let out = ref [] and x = ref 0. in
    decode s (fun _ _ cp -> out := (cp, !x, 0) :: !out; x := !x +. 8.);
    (List.rev !out, !x)
  | Some t ->
    let scale = float font.size /. float t.Ttf.upem in
    (* each code point's glyph: the font's (k 0), or a fallback face's *)
    let items = ref [] in
    decode s (fun _ _ cp ->
        let g = Ttf.glyph_index t cp in
        let rec fb k =
          if k > Array.length fallback_names then None
          else match fallback_face k with
            | Some f -> let g' = Ttf.glyph_index f cp in if g' <> 0 then Some (k, f, g') else fb (k + 1)
            | None -> fb (k + 1) in
        let fb = if g = 0 && cp > 0x20 && not (ignorable cp) then fb 1 else None in
        if g = 0 && ignorable cp then ()
        else match fb with
          | Some (k, f, g') -> items := (g', k, f) :: !items
          | None -> items := (g, 0, t) :: !items);
    let items = List.rev !items in
    (* (the font's ligatures over its runs of glyphs: a web font's icons,
       Material Symbols' "expand_more" one glyph) *)
    let items =
      if Array.length t.Ttf.ligatures = 0 then items
      else begin
        let out = ref [] and run = ref [] in
        let flush () =
          if !run <> [] then begin
            Array.iter (fun g -> out := (g, 0, t) :: !out) (Ttf.ligate t (Array.of_list (List.rev !run)));
            run := []
          end in
        List.iter (fun ((g, k, _) as it) -> if k = 0 then run := g :: !run else (flush (); out := it :: !out)) items;
        flush ();
        List.rev !out
      end in
    let out = ref [] and x = ref 0. and prev = ref (-1) in
    List.iter (fun (g, k, f) ->
        if k > 0 then begin
          out := (g, !x, k) :: !out;
          x := !x +. float (Ttf.advance f g) *. float font.size /. float f.Ttf.upem;
          prev := -1
        end else begin
          if !prev >= 0 then x := !x +. float (Ttf.kern t !prev g) *. scale;
          out := (g, !x, 0) :: !out;
          x := !x +. float (Ttf.advance t g) *. scale;
          prev := g
        end) items;
    (List.rev !out, !x)

let widths : (string, int) Hashtbl.t = Hashtbl.create 4096

let width font s =
  if s = "" then 0
  else
    let k = font.key ^ "\000" ^ s in
    match locked (fun () -> Hashtbl.find_opt widths k) with
    | Some w -> w
    | None ->
      let _, w = glyph_run font s in
      let w = int_of_float (Float.round w) in
      locked (fun () -> if Hashtbl.length widths > 200_000 then Hashtbl.reset widths; Hashtbl.replace widths k w);
      w

(* the width of each code point's prefix: where a too long word may be cut *)
let prefix_widths font s =
  let out = ref [] in
  let acc = Buffer.create (String.length s) in
  decode s (fun i len _ ->
      Buffer.add_string acc (String.sub s i len);
      out := (Buffer.contents acc, width font (Buffer.contents acc)) :: !out);
  List.rev !out

(* ---- drawing ---- *)

let masks : (string * int, Ttf.bitmap) Hashtbl.t = Hashtbl.create 1024

(* each glyph's mask and where it goes: (x from the text's start, y from
   the baseline to the mask's top (negative: above), the bitmap) *)
let runs : (string, (int * int * Ttf.bitmap) list) Hashtbl.t = Hashtbl.create 4096

let rec glyphs font s =
  let k = font.key ^ "\000" ^ s in
  match locked (fun () -> Hashtbl.find_opt runs k) with
  | Some r -> r
  | None ->
    let r = glyphs_uncached font s in
    locked (fun () -> if Hashtbl.length runs > 50_000 then Hashtbl.reset runs; Hashtbl.replace runs k r);
    r

and glyphs_uncached font s =
  match font.ttf with
  | None -> []
  | Some t ->
    let run, _ = glyph_run font s in
    List.filter_map (fun (g, x, fb) ->
        let k = ((if fb > 0 then "fallback " ^ string_of_int fb ^ " " ^ string_of_int font.size else font.key), g) in
        let b = match locked (fun () -> Hashtbl.find_opt masks k) with
          | Some b -> b
          | None ->
            let face = if fb > 0 then Option.value (fallback_face fb) ~default:t else t in
            let b = Ttf.rasterize face g ~size:font.size in
            locked (fun () -> Hashtbl.replace masks k b);
            b in
        if b.Ttf.width = 0 then None
        else Some (int_of_float (Float.round x) + b.left, - b.top, b)) run

let available () = face (file_name Sans false false) <> None

(* ---- web fonts (CSS Fonts' @font-face): a document's declared faces
   (by its scope: its node's id), fetched by the window when its text asks
   for them (wanted), kept by URL; TrueType and OpenType, and WOFF (its
   tables inflated) ---- *)

(* WOFF 1.0 to an sfnt: the tables, inflated, in an sfnt's directory *)
let sfnt_of_woff d =
  let u16 i = (Char.code d.[i] lsl 8) lor Char.code d.[i + 1] in
  let u32 i = (u16 i lsl 16) lor u16 (i + 2) in
  if String.length d < 44 || String.sub d 0 4 <> "wOFF" then failwith "not WOFF";
  let n = u16 12 in
  let tables = List.init n (fun k ->
      let e = 44 + 20 * k in
      let tag = String.sub d e 4 and off = u32 (e + 4) and comp = u32 (e + 8) and orig = u32 (e + 12) in
      let raw = String.sub d off comp in
      (tag, if comp < orig then Inflate.zlib raw else raw)) in
  let b = Buffer.create (2 * String.length d) in
  let put16 v = Buffer.add_char b (Char.chr ((v lsr 8) land 255)); Buffer.add_char b (Char.chr (v land 255)) in
  let put32 v = put16 ((v lsr 16) land 0xFFFF); put16 (v land 0xFFFF) in
  let pad l = (l + 3) land lnot 3 in
  Buffer.add_string b (String.sub d 4 4);
  let rec lg x k = if x >= 2 then lg (x / 2) (k + 1) else k in
  let sel = lg n 0 in
  put16 n; put16 (16 lsl sel); put16 sel; put16 (n * 16 - (16 lsl sel));
  let off = ref (12 + 16 * n) in
  List.iter (fun (tag, data) ->
      Buffer.add_string b tag; put32 0; put32 !off; put32 (String.length data);
      off := !off + pad (String.length data)) tables;
  List.iter (fun (_, data) ->
      Buffer.add_string b data;
      Buffer.add_string b (String.make (pad (String.length data) - String.length data) '\000')) tables;
  Buffer.contents b

(* a font file's face: TrueType, OpenType (glyf), WOFF *)
let face_of_data data =
  let data = if String.length data >= 4 && String.sub data 0 4 = "wOFF" then sfnt_of_woff data
    else if String.length data >= 4 && String.sub data 0 4 = "wOF2" then Woff2.to_sfnt data else data in
  Ttf.load data

let web : (string, Ttf.t option) Hashtbl.t = Hashtbl.create 16      (* by URL: None, it failed *)
let wanted : string Queue.t = Queue.create ()
let asked : (string, unit) Hashtbl.t = Hashtbl.create 16
let arrived = ref false
let web_gen = ref 0   (* one more at each web font read *)

(* fonts the user installed: /home/user/fonts's TrueType and OpenType files,
   their families their names ("Ahem.ttf": Ahem) *)
let read_installed () =
  let dirs = (match Sys.getenv_opt "ARIADNE_USER_FONTS" with Some d -> [ d ] | None -> []) @ [ "/home/user/fonts" ] in
  List.concat_map (fun d ->
      match Sys.readdir d with
      | files ->
        List.filter_map (fun f ->
            let l = String.lowercase_ascii f in
            if Filename.check_suffix l ".ttf" || Filename.check_suffix l ".otf" || Filename.check_suffix l ".woff" then
              (match face_of_data (In_channel.with_open_bin (Filename.concat d f) In_channel.input_all) with
               | t -> Some (Filename.remove_extension l, t)
               | exception _ -> None)
            else None) (Array.to_list files)
      | exception Sys_error _ -> []) dirs

(* read once, whichever thread asks first (the others wait for it) *)
let installed_lock = Mutex.create ()
let installed_list = ref None
let installed () =
  Mutex.protect installed_lock (fun () ->
      match !installed_list with
      | Some l -> l
      | None -> let l = read_installed () in installed_list := Some l; l)

(* the fonts the window should fetch now (each once) *)
let take_wanted () = locked (fun () -> let l = List.of_seq (Queue.to_seq wanted) in Queue.clear wanted; l)
let took_arrival () = locked (fun () -> let a = !arrived in arrived := false; a)

(* a fetched font file: its face (or none, if it is not a font we read) *)
(* a web font read by fontd (doc/decisions/fontd.md), set by the window
   where fontd is: Some (Some face), Some None (fontd refused it: not read
   here either), None (no fontd: read here) *)
let web_face : (string -> Ttf.t option option) ref = ref (fun _ -> None)

let fetched url data =
  let f = match !web_face data with
    | Some f -> f
    | None -> try Some (face_of_data data) with _ -> None in
  locked (fun () -> Hashtbl.replace web url f; arrived := true; incr web_gen)

(* the source to use: the first of a format this reader knows *)
let usable (url, format) =
  match format with
  | Some ("truetype" | "opentype" | "woff" | "woff2" | "truetype-variations" | "opentype-variations"
         | "woff-variations" | "woff2-variations") -> true
  | Some _ -> false
  | None ->
    let u = String.lowercase_ascii (List.hd (String.split_on_char '?' url)) in
    not (Filename.check_suffix u ".eot" || Filename.check_suffix u ".svg")

(* CSS Fonts' font matching (§5.2), among a family's faces: the style, then
   the weight (a range holding it; else the nearest, the standard's way) *)
type web_face = { srcs : (string * string option) list; wmin : int; wmax : int; fitalic : bool }

let pick faces ~weight ~italic =
  let style_ok = List.filter (fun f -> f.fitalic = italic) faces in
  let faces = if style_ok <> [] then style_ok else faces in
  match List.find_opt (fun f -> weight >= f.wmin && weight <= f.wmax) faces with
  | Some f -> Some f
  | None ->
    let below = List.filter (fun f -> f.wmax < weight) faces and above = List.filter (fun f -> f.wmin > weight) faces in
    let nearest_below = List.fold_left (fun b f -> match b with Some g when g.wmax >= f.wmax -> b | _ -> Some f) None below in
    let nearest_above = List.fold_left (fun b f -> match b with Some g when g.wmin <= f.wmin -> b | _ -> Some f) None above in
    let up_to_500 = List.filter (fun f -> f.wmin > weight && f.wmin <= 500) faces in
    if weight >= 400 && weight <= 500 && up_to_500 <> [] then
      List.fold_left (fun b f -> match b with Some g when g.wmin <= f.wmin -> b | _ -> Some f) None up_to_500
    else if weight <= 500 then (match nearest_below with Some f -> Some f | None -> nearest_above)
    else (match nearest_above with Some f -> Some f | None -> nearest_below)

let web_fonts : (string, font) Hashtbl.t = Hashtbl.create 16

(* a web font's name in its key: its URL; a long one's (a data: URL: the
   font itself, some 100 KB), a number. The key is in those of the caches,
   each word's width, each element's font: with the URL, a copy of the font
   in each (npr.org's charts: 117 MB a layout, and the widths' kept) *)
let long_names : (string, string) Hashtbl.t = Hashtbl.create 4
let name_of_url url =
  if String.length url <= 256 then url
  else match Hashtbl.find_opt long_names url with
    | Some n -> n
    | None -> let n = Printf.sprintf "#%d" (Hashtbl.length long_names + 1) in Hashtbl.replace long_names url n; n

let font_of_face key t size =
  let s v = float v *. float size /. float t.Ttf.upem in
  { ttf = Some t; key; size; ascent = int_of_float (Float.ceil (s t.ascent)); descent = int_of_float (Float.ceil (s (- t.descent)));
    line = int_of_float (Float.round (s (t.ascent - t.descent + t.line_gap))) }

(* a font zoomed (page zoom): the same face at z times its size; its key
   the same with that size (the same as a font asked for at that size) *)
let zoomed_fonts : (string, font) Hashtbl.t = Hashtbl.create 64
let zoomed (f : font) z =
  if z = 1. then f
  else begin
    let size = max 1 (int_of_float (Float.round (float f.size *. z))) in
    let stem = match String.rindex_opt f.key ' ' with Some i -> String.sub f.key 0 i | None -> f.key in
    let key = Printf.sprintf "%s %d" stem size in
    locked (fun () ->
        match Hashtbl.find_opt zoomed_fonts key with
        | Some g -> g
        | None ->
          let g = match f.ttf with
            | Some t -> font_of_face key t size
            | None ->
              let k v = max 1 (int_of_float (Float.round (float v *. z))) in
              { f with key; size; ascent = k f.ascent; descent = k f.descent; line = k f.line } in
          Hashtbl.replace zoomed_fonts key g;
          g)
  end

(* a style's font: the first of its families its document declared (and
   loaded: one still to come is wanted, and the next family stands in),
   else the built-in families *)
let names_cache : (string, string list) Hashtbl.t = Hashtbl.create 64

let names_of css =
  match locked (fun () -> Hashtbl.find_opt names_cache css) with
  | Some l -> l
  | None ->
    let l = List.map (fun n ->
        let n = String.trim n in
        let n = if String.length n >= 2 && (n.[0] = '"' || n.[0] = '\'') then String.sub n 1 (String.length n - 2) else n in
        String.lowercase_ascii n) (String.split_on_char ',' css) in
    locked (fun () -> Hashtbl.replace names_cache css l);
    l

(* the choices made, by the style's font properties, until a document's
   faces change or a web font arrives *)
let chosen : (int * string * int * bool * int, font) Hashtbl.t = Hashtbl.create 64
let chosen_gen = ref (-1, -1)

let rec font_for (st : Style.t) =
  let size = max 1 (int_of_float (Float.round st.font_size)) in
  let k = (st.scope, st.font_family, st.font_weight, st.italic, size) in
  let gen = (!Style.faces_gen, locked (fun () -> !web_gen)) in
  match locked (fun () -> if !chosen_gen <> gen then (Hashtbl.reset chosen; chosen_gen := gen); Hashtbl.find_opt chosen k) with
  | Some f -> f
  | None ->
    let f = font_for_uncached st in
    locked (fun () -> if !chosen_gen = gen then Hashtbl.replace chosen k f);
    f

and font_for_uncached (st : Style.t) =
  let declared = Style.faces_of st.scope in
  if declared = [] && installed () = [] then
    get ~family:(family_of st.font_family) ~bold:(st.font_weight >= 600) ~italic:st.italic
      ~size:(max 1 (int_of_float (Float.round st.font_size)))
  else font_for_named st declared

and font_for_named (st : Style.t) declared =
  let size = max 1 (int_of_float (Float.round st.font_size)) in
  let names = names_of st.font_family in
  let web_font =
    if declared = [] then None
    else locked (fun () ->
        List.find_map (fun name ->
            match List.filter_map (fun (f : Style.font_face) ->
                if f.ff_family = name then Some { srcs = f.ff_src; wmin = f.ff_wmin; wmax = f.ff_wmax; fitalic = f.ff_italic }
                else None) declared with
            | [] -> None
            | faces ->
              match pick faces ~weight:st.font_weight ~italic:st.italic with
              | None -> None
              | Some f ->
                match List.find_opt usable f.srcs with
                | None -> None
                | Some (url, _) ->
                  match Hashtbl.find_opt web url with
                  | Some (Some t) ->
                    let key = Printf.sprintf "web:%s %d" (name_of_url url) size in
                    (match Hashtbl.find_opt web_fonts key with
                     | Some f -> Some f
                     | None -> let f = font_of_face key t size in Hashtbl.replace web_fonts key f; Some f)
                  | Some None -> None
                  | None ->
                    if not (Hashtbl.mem asked url) then (Hashtbl.replace asked url (); Queue.add url wanted);
                    None) names) in
  match web_font with
  | Some f -> f
  | None ->
    (* an installed font of one of its names, else the built-in families *)
    let inst = installed () in
    match List.find_map (fun n -> List.assoc_opt n inst) names with
    | Some t ->
      let key = Printf.sprintf "installed:%s %d" (List.find (fun n -> List.mem_assoc n inst) names) size in
      locked (fun () -> match Hashtbl.find_opt web_fonts key with
          | Some f -> f
          | None -> let f = font_of_face key t size in Hashtbl.replace web_fonts key f; f)
    | None -> get ~family:(family_of st.font_family) ~bold:(st.font_weight >= 600) ~italic:st.italic ~size
