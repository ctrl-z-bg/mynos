(* MyNOS programs' text in an antialiased TrueType face: uifont.mli *)

let dir = "/share/fonts"
let size = 13                           (* pixels to the em: Liberation Mono's advance, 0.6 em, fills a cell of 8 *)
let baseline = 12                       (* from a cell's top, as Terminus's *)

type glyph = Missing | Glyph of { left : int; top : int; mask : Gfx.mask }

type face = { f : Fontd.face; cache : (int, glyph) Hashtbl.t }

let fontd = ref None
let faces : face option array = [| None; None |]   (* regular, bold *)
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
       with _ -> Gfx.text_hook := None);               (* (fontd gone: Terminus from now on) *)
    List.iteri (fun i cp ->
        let gx = x + i * Gfx.char_w in
        match Hashtbl.find_opt fc.cache cp with
        | Some (Glyph { left; top; mask }) ->
          if mask.Gfx.mask_width > 0 then Gfx.draw_mask g (gx + left) (y + baseline - top) mask colour
        | Some Missing | None ->
          if cp > 32 then ignore (Gfx.bitmap_text ~bold g gx y (Uchar.(let b = Buffer.create 4 in Buffer.add_utf_8_uchar b (of_int cp); Buffer.contents b)) colour))
      cps;
    List.length cps

let install () =
  if Sys.getenv_opt "MYNOS_BITMAP_FONT" <> Some "1" && !Gfx.text_hook = None then
    match Fontd.connect () with
    | exception _ -> ()
    | c ->
      let load name = try Some { f = Fontd.load ~fontd:c (In_channel.with_open_bin (Filename.concat dir name) In_channel.input_all);
                                 cache = Hashtbl.create 128 } with _ -> None in
      faces.(0) <- load "LiberationMono-Regular.ttf";
      faces.(1) <- load "LiberationMono-Bold.ttf";
      if faces.(0) <> None then (fontd := Some c; Gfx.text_hook := Some draw)
