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

(* the glyphs of [cps] not kept yet, asked for at once *)
let fetch fc cps =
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
          if mask.Gfx.mask_width > 0 then Gfx.draw_mask g (gx + left) (y + baseline - top) mask colour
        | Some Missing | None ->
          if cp > 32 then ignore (Gfx.bitmap_text ~bold g gx y (Uchar.(let b = Buffer.create 4 in Buffer.add_utf_8_uchar b (of_int cp); Buffer.contents b)) colour))
      cps;
    List.length cps

(* ---- labels, in Liberation Sans: measured from the face's advances and
   kerning (no call to fontd), drawn glyph by glyph at their pens ---- *)
let sans_of bold = match sans.(if bold then 1 else 0) with Some f -> Some f | None -> sans.(0)

let pens fc cps =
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
          if mask.Gfx.mask_width > 0 then Gfx.draw_mask g (gx + left) (y + baseline - top) mask colour
        | Some Missing | None -> ())
      ps;
    (match List.rev ps with (_, _, e) :: _ -> int_of_float (Float.ceil e) | [] -> 0)

let install () =
  if Sys.getenv_opt "MYNOS_BITMAP_FONT" <> Some "1" && !Gfx.text_hook = None then
    match Fontd.connect () with
    | exception _ -> ()
    | c ->
      let load name = try Some { f = Fontd.load ~fontd:c (In_channel.with_open_bin (Filename.concat dir name) In_channel.input_all);
                                 cache = Hashtbl.create 128 }
        with e -> prerr_endline ("uifont: " ^ name ^ ": " ^ Printexc.to_string e); None in
      faces.(0) <- load "LiberationMono-Regular.ttf";
      faces.(1) <- load "LiberationMono-Bold.ttf";
      sans.(0) <- load "LiberationSans-Regular.ttf";
      sans.(1) <- load "LiberationSans-Bold.ttf";
      if faces.(0) <> None then (fontd := Some c; Gfx.text_hook := Some draw);
      if sans.(0) <> None then (fontd := Some c; Gfx.label_hook := Some (label_draw, label_width))
