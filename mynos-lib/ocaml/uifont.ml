(* MyNOS programs' text in an antialiased TrueType face: uifont.mli *)

let dir = "/share/fonts"
let size = 13                           (* pixels to the em: Liberation Mono's advance, 0.6 em, fills a cell of 8 *)
let baseline = 12                       (* from a cell's top, as Terminus's *)

type glyph = Missing | Glyph of { left : int; top : int; mask : Gfx.mask }

type face = { f : Fontd.face; cache : (int, glyph) Hashtbl.t }

let fontd = ref None
let faces : face option array = [| None; None |]   (* regular, bold *)
let sans : face option array = [| None; None |]    (* labels: Liberation Sans, regular, bold *)
let lock = Mutex.create ()

let face_of bold = match faces.(if bold then 1 else 0) with Some f -> Some f | None -> faces.(0)

(* the glyphs of [cps] not kept yet in [cache], asked for at once, at
   [size] pixels to the em *)
let rec fetch fc cps = fetch_at fc ~size ~cache:fc.cache cps

and fetch_at fc ~size ~cache cps =
  let fc = { fc with cache } in
  let want = List.sort_uniq compare (List.filter (fun cp -> not (Hashtbl.mem fc.cache cp)) cps) in
  if want <> [] then begin
    let with_glyph = List.filter_map (fun cp ->
        let g = Fontd.glyph_index fc.f cp in
        if g = 0 then (Hashtbl.replace fc.cache cp Missing; None) else Some (cp, g)) want in
    if with_glyph <> [] then
      match !fontd with
      | None -> List.iter (fun (cp, _) -> Hashtbl.replace fc.cache cp Missing) with_glyph
      | Some c ->
        let bms = Fontd.glyphs ~fontd:c fc.f ~size (List.map snd with_glyph) in
        List.iter2 (fun (cp, _) (b : Fontd.bitmap) ->
            Hashtbl.replace fc.cache cp
              (Glyph { left = b.left; top = b.top;
                       mask = { Gfx.mask_width = b.width; mask_height = b.height; grey = b.grey } }))
          with_glyph bms
  end

(* a UTF-8 string's code points *)
let code_points s =
  let n = String.length s and l = ref [] and i = ref 0 in
  while !i < n do
    let d = String.get_utf_8_uchar s !i in
    l := Uchar.to_int (Uchar.utf_decode_uchar d) :: !l;
    i := !i + max 1 (Uchar.utf_decode_length d)
  done;
  List.rev !l

let draw g x y s colour bold max =
  match face_of bold with
  | None -> Gfx.bitmap_text ~bold ~max g x y s colour
  | Some fc ->
    let cps = code_points s in
    let cps = List.filteri (fun i _ -> i < max) cps in
    if not (List.for_all (Hashtbl.mem fc.cache) cps) then
      (try Mutex.protect lock (fun () -> fetch fc cps)
       with e -> prerr_endline ("uifont: Terminus from now on: " ^ Printexc.to_string e); Gfx.text_hook := None);
    List.iteri (fun i cp ->
        let gx = x + i * Gfx.char_w in
        match Hashtbl.find_opt fc.cache cp with
        | Some (Glyph { left; top; mask }) ->
          if mask.Gfx.mask_width > 0 then Gfx.draw_mask_unscaled g (gx + left) (y + baseline - top) mask colour
        | Some Missing | None ->
          if cp > 32 then ignore (Gfx.bitmap_text ~bold g gx y (Uchar.(let b = Buffer.create 4 in Buffer.add_utf_8_uchar b (of_int cp); Buffer.contents b)) colour))
      cps;
    List.length cps

(* ---- labels, in Liberation Sans: measured from the face's advances and
   kerning (no call to fontd), drawn glyph by glyph at their pens ---- *)
let sans_of bold = match sans.(if bold then 1 else 0) with Some f -> Some f | None -> sans.(0)

let pens ?(size = size) fc cps =
  let scale = float size /. float fc.f.Fontd.upem in
  let pen = ref 0. and prev = ref 0 and l = ref [] in
  List.iter (fun cp ->
      let g = Fontd.glyph_index fc.f cp in
      (if !prev <> 0 && g <> 0 then
         match Hashtbl.find_opt fc.f.kerning ((!prev lsl 16) lor g) with
         | Some k -> pen := !pen +. float k *. scale
         | None -> ());
      let adv = if g > 0 && g < Array.length fc.f.advances then float fc.f.advances.(g) *. scale else float Gfx.char_w in
      l := (cp, !pen, !pen +. adv) :: !l;
      pen := !pen +. adv; prev := g) cps;
  (List.rev !l, !pen)

let label_width s bold =
  match sans_of bold with
  | None -> Gfx.cells s * Gfx.char_w
  | Some fc -> let _, w = pens fc (code_points s) in int_of_float (Float.ceil w)

let label_draw g x y s colour bold max_w =
  match sans_of bold with
  | None -> Gfx.char_w * Gfx.bitmap_text ~bold ~max:(max_w / Gfx.char_w) g x y s colour
  | Some fc ->
    let ps, _ = pens fc (code_points s) in
    let ps = List.filter (fun (_, _, e) -> e <= float max_w +. 0.5) ps in
    let cps = List.map (fun (cp, _, _) -> cp) ps in
    if not (List.for_all (Hashtbl.mem fc.cache) cps) then
      (try Mutex.protect lock (fun () -> fetch fc cps)
       with e -> prerr_endline ("uifont: labels in the cells from now on: " ^ Printexc.to_string e); Gfx.label_hook := None);
    List.iter (fun (cp, p0, _) ->
        let gx = x + int_of_float (Float.round p0) in
        match Hashtbl.find_opt fc.cache cp with
        | Some (Glyph { left; top; mask }) ->
          if mask.Gfx.mask_width > 0 then Gfx.draw_mask_unscaled g (gx + left) (y + baseline - top) mask colour
        | Some Missing | None -> ())
      ps;
    (match List.rev ps with (_, _, e) :: _ -> int_of_float (Float.ceil e) | [] -> 0)

let load c name =
  try Some { f = Fontd.load ~fontd:c (In_channel.with_open_bin (Filename.concat dir name) In_channel.input_all);
             cache = Hashtbl.create 128 }
  with e -> prerr_endline ("uifont: " ^ name ^ ": " ^ Printexc.to_string e); None

let mono_loaded = ref false               (* Liberation Mono's faces looked for *)

let install () =
  if Sys.getenv_opt "MYNOS_BITMAP_FONT" <> Some "1" && !Gfx.text_hook = None then
    match Fontd.connect () with
    | exception _ -> ()
    | c ->
      faces.(0) <- load c "LiberationMono-Regular.ttf";
      faces.(1) <- load c "LiberationMono-Bold.ttf";
      mono_loaded := true;
      sans.(0) <- load c "LiberationSans-Regular.ttf";
      sans.(1) <- load c "LiberationSans-Bold.ttf";
      if faces.(0) <> None then (fontd := Some c; Gfx.text_hook := Some draw);
      if sans.(0) <> None then (fontd := Some c; Gfx.label_hook := Some (label_draw, label_width))

(* ---- cells of any size (mynos-qmih): a terminal's, Liberation Mono at
   [size] pixels to the em; Terminus's bitmaps scaled to the cell where the
   face has no glyph, for box drawing and block elements (they fill the cell
   so that lines join) and for all when there is no face ---- *)

type cells = {
  size : int;
  cell_w : int;
  cell_h : int;
  base : int;                             (* the baseline, from the cell's top *)
  dx : int;                               (* the face's advance centred in the cell *)
  mutable ttf : bool;
  kept : (int, glyph) Hashtbl.t array;    (* regular, bold *)
}

let default_size = size
let cell_w c = c.cell_w
let cell_h c = c.cell_h

let load_mono () =
  if not !mono_loaded then begin
    mono_loaded := true;
    if Sys.getenv_opt "MYNOS_BITMAP_FONT" <> Some "1" then
      match (match !fontd with Some c -> Some c | None -> (try Some (Fontd.connect ()) with _ -> None)) with
      | None -> ()
      | Some c ->
        faces.(0) <- load c "LiberationMono-Regular.ttf";
        faces.(1) <- load c "LiberationMono-Bold.ttf";
        if faces.(0) <> None then fontd := Some c
  end

let by_size : (int, cells) Hashtbl.t = Hashtbl.create 8

let make size =
  let size = max 6 (min 96 size) in
  let cell_h = max 1 ((size * 16 + 6) / 13) in          (* 13: 16, the line of the default cells *)
  let kept = [| Hashtbl.create 128; Hashtbl.create 32 |] in
  match faces.(0) with
  | Some { f; _ } when !fontd <> None ->
    let g = Fontd.glyph_index f (Char.code '0') in
    let adv = if g > 0 && g < Array.length f.advances then f.advances.(g) else f.upem * 6 / 10 in
    let advf = float size *. float adv /. float f.upem in
    let cell_w = max 1 (int_of_float (Float.round advf)) in
    let desc = int_of_float (Float.ceil (float size *. float (abs f.descent) /. float f.upem)) in
    { size; cell_w; cell_h; base = cell_h - desc;
      dx = int_of_float (Float.round ((float cell_w -. advf) /. 2.)); ttf = true; kept }
  | _ ->
    { size; cell_w = max 1 ((size * 8 + 6) / 13); cell_h; base = cell_h * 12 / 16; dx = 0; ttf = false; kept }

let cells size =
  Mutex.protect lock load_mono;
  match Hashtbl.find_opt by_size size with
  | Some c -> c
  | None -> let c = Mutex.protect lock (fun () -> make size) in Hashtbl.replace by_size size c; c

let utf8 cp = let b = Buffer.create 4 in Buffer.add_utf_8_uchar b (Uchar.of_int cp); Buffer.contents b

(* Terminus's glyph, its 8 x 16 cell scaled to [c]'s: the nearest pixel
   along a side that grows, the darkest of those covered along one that
   shrinks (its lines kept); the same columns for every glyph, so that box
   lines join *)
let terminus c bold cp =
  let g = Gfx.create 8 16 in
  Gfx.without_clip (fun () -> ignore (Gfx.bitmap_text ~bold g 0 0 (utf8 cp) 0));
  let src = Array.init 128 (fun i -> Gfx.get g (i land 7) (i lsr 3) land 0xFF) in
  let w = c.cell_w and h = c.cell_h in
  let grey = String.init (w * h) (fun i ->
      let x = i mod w and y = i / w in
      let sx0 = x * 8 / w and sy0 = y * 16 / h in
      let sx1 = if w >= 8 then sx0 + 1 else ((x + 1) * 8 + w - 1) / w in
      let sy1 = if h >= 16 then sy0 + 1 else ((y + 1) * 16 + h - 1) / h in
      let v = ref 255 in
      for sy = sy0 to min 15 (sy1 - 1) do
        for sx = sx0 to min 7 (sx1 - 1) do v := min !v src.(sy * 8 + sx) done
      done;
      Char.chr !v) in
  Glyph { left = 0; top = c.base; mask = { Gfx.mask_width = w; mask_height = h; grey } }

let boxes cp = cp >= 0x2500 && cp <= 0x259F

(* the glyphs of [cps] not kept yet: the face's asked for at once *)
let fill_cells c bold cps =
  let kept = c.kept.(if bold then 1 else 0) in
  let want = List.sort_uniq compare (List.filter (fun cp -> cp > 32 && not (Hashtbl.mem kept cp)) cps) in
  if want <> [] then begin
    let fc = if c.ttf then face_of bold else None in
    let from_face = match fc with
      | None -> []
      | Some fc -> List.filter_map (fun cp ->
          if boxes cp then None else
          let g = Fontd.glyph_index fc.f cp in if g = 0 then None else Some (cp, g)) want in
    (match fc, !fontd with
     | Some fc, Some d when from_face <> [] ->
       (try
          let bms = Fontd.glyphs ~fontd:d fc.f ~size:c.size (List.map snd from_face) in
          List.iter2 (fun (cp, _) (b : Fontd.bitmap) ->
              Hashtbl.replace kept cp
                (Glyph { left = b.left + c.dx; top = b.top;
                         mask = { Gfx.mask_width = b.width; mask_height = b.height; grey = b.grey } }))
            from_face bms
        with e ->
          prerr_endline ("uifont: Terminus in the cells from now on: " ^ Printexc.to_string e);
          c.ttf <- false; Array.iter Hashtbl.reset c.kept)
     | _ -> ());
    List.iter (fun cp -> if not (Hashtbl.mem kept cp) then Hashtbl.replace kept cp (terminus c bold cp)) want
  end

let size c = c.size

let draw_cells ?(bold = false) ?(max = max_int / 2) ?base ?cw c g x y s colour =
  let base = Option.value ~default:c.base base and cw = Option.value ~default:c.cell_w cw in
  if not c.ttf && c.cell_w = Gfx.char_w && c.cell_h = Gfx.char_h && cw = Gfx.char_w then Gfx.bitmap_text ~bold ~max g x y s colour
  else begin
    let cps = code_points s in
    let cps = if List.compare_length_with cps max > 0 then List.filteri (fun i _ -> i < max) cps else cps in
    let kept = c.kept.(if bold then 1 else 0) in
    if not (List.for_all (fun cp -> cp <= 32 || Hashtbl.mem kept cp) cps) then
      Mutex.protect lock (fun () -> fill_cells c bold cps);
    let kept = c.kept.(if bold then 1 else 0) in
    List.iteri (fun i cp ->
        if cp > 32 then
          match Hashtbl.find_opt kept cp with
          | Some (Glyph { left; top; mask }) when mask.Gfx.mask_width > 0 ->
            Gfx.draw_mask_unscaled g (x + i * cw + left) (y + base - top) mask colour
          | _ -> ())
      cps;
    List.length cps
  end

(* ---- a program's windows at a scale (mynos-69ff): Gfx's scaled hooks.
   The cells 8 x 16 times pct / 100 (whole pixels at steps of 25), the
   glyphs of the size that fills them, the baseline 12 times pct / 100 ---- *)

let ui_size pct = Gfx.sc pct default_size

let scaled_text pct g x y s colour bold max =
  let c = cells (ui_size pct) in
  draw_cells ~bold ~max ~base:(Gfx.sc pct baseline) ~cw:(Gfx.char_w * pct / 100) c g x y s colour

(* labels' glyphs at a size: a cache for each (bold, size) *)
let sized : (bool * int, (int, glyph) Hashtbl.t) Hashtbl.t = Hashtbl.create 4

let scaled_label pct g x y s colour bold max_w =
  match sans_of bold with
  | None -> Gfx.char_w * scaled_text pct g x y s colour bold (max_w / Gfx.char_w)
  | Some fc ->
    let size = ui_size pct in
    let cache = match Hashtbl.find_opt sized (bold, size) with
      | Some c -> c
      | None -> let c = Hashtbl.create 128 in Hashtbl.replace sized (bold, size) c; c in
    let ps, _ = pens ~size fc (code_points s) in
    let limit = float (Gfx.sc pct max_w) +. 0.5 in
    let ps = List.filter (fun (_, _, e) -> e <= limit) ps in
    let cps = List.map (fun (cp, _, _) -> cp) ps in
    if not (List.for_all (Hashtbl.mem cache) cps) then
      (try Mutex.protect lock (fun () -> fetch_at fc ~size ~cache cps) with _ -> ());
    let base = Gfx.sc pct baseline in
    List.iter (fun (cp, p0, _) ->
        let gx = x + int_of_float (Float.round p0) in
        match Hashtbl.find_opt cache cp with
        | Some (Glyph { left; top; mask }) ->
          if mask.Gfx.mask_width > 0 then Gfx.draw_mask_unscaled g (gx + left) (y + base - top) mask colour
        | Some Missing | None -> ())
      ps;
    (match List.rev ps with
     | (_, _, e) :: _ -> int_of_float (Float.ceil (e *. 100. /. float pct))
     | [] -> 0)

let () =
  Gfx.scaled_text_hook := Some scaled_text;
  Gfx.scaled_label_hook := Some scaled_label
