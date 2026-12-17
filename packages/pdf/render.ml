(* A page's content to pixels (ISO 32000-1, chapters 8 and 9): the content
   streams' operators run on a graphics state (q/Q, the matrix, colours,
   the line's style, the clip), paths filled and stroked through Raster,
   text drawn with its fonts' outlines (a cache of the glyphs as
   drawn), images, shadings and shading patterns, tiling patterns, form
   XObjects, Type 3 glyphs, and the annotations' appearances. Not done (yet): transparency
   groups and soft masks (their content painted as if opaque), blend modes,
   mesh shadings, optional content. No input or output: JPEG pictures are
   decoded by a function the program gives. *)

open Pdfobj

(* a JPEG's pixels: width, height, components (1, 3 or 4), the samples *)
let jpeg : (string -> (int * int * int * string) option) ref = ref (fun _ -> None)

type gs = {
  mutable ctm : Path.matrix;
  mutable clip : Raster.clip;
  mutable fcs : Colour.t;
  mutable scs : Colour.t;
  mutable fc : float array;
  mutable sc : float array;
  mutable fpat : Pdfobj.t option;     (* a pattern, when the space is Pattern *)
  mutable spat : Pdfobj.t option;
  mutable falpha : int;               (* 0..255 *)
  mutable salpha : int;
  mutable lw : float;
  mutable cap : int;
  mutable join : int;
  mutable miter : float;
  mutable dash : float array;
  mutable phase : float;
  mutable font : Font.t option;
  mutable fs : float;
  mutable tc : float;
  mutable tw : float;
  mutable th : float;
  mutable tl : float;
  mutable tr : int;
  mutable rise : float;
  mutable smask_clip : Raster.clip option;   (* the clip before a soft mask was folded into it *)
}

(* what a document keeps between pages: its fonts, pictures, glyphs *)
type cache = {
  fonts : (int, Font.t) Hashtbl.t;
  images : (int * int, Colour.image) Hashtbl.t;      (* (object, scale level) *)
  glyph_cache : (int * int * int * int * int * int * int * int, Raster.cov) Hashtbl.t;
  tiles : (int * int * int, Raster.canvas * Bytes.t) Hashtbl.t;  (* (pattern, scale, colour) -> its cell, its opacity *)
}

let fst3 (a, _, _) = a

let new_cache () = { fonts = Hashtbl.create 16; images = Hashtbl.create 16; glyph_cache = Hashtbl.create 4096; tiles = Hashtbl.create 8 }

type ctx = {
  f : Pdffile.t;
  cv : Raster.canvas;
  base : Path.matrix;                 (* the page's space to the device's *)
  cache : cache;
  mutable g : gs;
  mutable stack : gs list;
  path : Path.t;
  mutable clip_next : bool option;    (* W or W*: the clip after the next painting *)
  mutable tm : Path.matrix;
  mutable tlm : Path.matrix;
  mutable text_clip : float array list;
  mutable depth : int;
  mutable t3_shape : bool;            (* in a Type 3 glyph with d1: colours not its own *)
  stop : unit -> bool;
  mutable pbase : Path.matrix;        (* the pattern space: the content stream's own space (a form's) *)
}

exception Stopped

(* where the time goes (PDF_PROFILE set): seconds by kind *)
let profile = Sys.getenv_opt "PDF_PROFILE" <> None
let times : (string, float) Hashtbl.t = Hashtbl.create 16
let timed name f =
  if not profile then f ()
  else begin
    let t0 = Sys.time () in
    let r = (try f () with e -> Hashtbl.replace times name (Sys.time () -. t0 +. Option.value (Hashtbl.find_opt times name) ~default:0.); raise e) in
    Hashtbl.replace times name (Sys.time () -. t0 +. Option.value (Hashtbl.find_opt times name) ~default:0.);
    r
  end

(* ---- resources ---- *)

let resource ctx (res : dict) cat name = Pdffile.get ctx.f (Pdffile.get_dict ctx.f res cat) name

let colour_space ctx res v =
  match v with
  | Name ("DeviceGray" | "G" | "DeviceRGB" | "RGB" | "DeviceCMYK" | "CMYK" | "Pattern" | "I" | "Indexed") -> Colour.load ctx.f v 0
  | Name n ->
    (match Pdffile.get_dict ctx.f res "ColorSpace" |> fun d -> find d n with
     | Null -> Colour.load ctx.f v 0
     | x -> Colour.load ctx.f x 0)
  | v -> Colour.load ctx.f v 0

(* ---- painting ---- *)

let tol ctx = 0.2 /. 1.

let device_polys ctx (p : Path.t) =
  List.map (fun (q : Path.poly) -> q.Path.pts) (Path.flatten ~m:ctx.g.ctm ~tol:(tol ctx) p)

(* a shading's colour at a point of its space: -1 outside *)
let shading_colour ctx (sh : Pdfobj.t) : (float -> float -> int) option =
  let f = ctx.f in
  let d = Pdffile.dict f sh in
  let cs = Colour.load f (Pdffile.get f d "ColorSpace") 0 in
  let fn = match find d "Function" with Null -> None | v -> Some (Fn.load f v 0) in
  let colour_of t = match fn with
    | Some fn -> Colour.to_rgb cs (fn [| t |])
    | None -> Colour.to_rgb cs [| t |] in
  let domain = match Pdffile.nums f (find d "Domain") with [| a; b |] -> (a, b) | _ -> (0., 1.) in
  let ext = match Pdffile.get f d "Extend" with
    | Array [| a; b |] -> ((match Pdffile.resolve f a with Bool x -> x | _ -> false), (match Pdffile.resolve f b with Bool x -> x | _ -> false))
    | _ -> (false, false) in
  let t0, t1 = domain in
  (* 256 colours along the shading *)
  let lut = lazy (Array.init 256 (fun i -> colour_of (t0 +. (t1 -. t0) *. float i /. 255.))) in
  let at s =
    let s = if s < 0. then (if fst ext then 0. else -1.) else if s > 1. then (if snd ext then 1. else -1.) else s in
    if s < 0. then -1 else (Lazy.force lut).(int_of_float (s *. 255. +. 0.5)) in
  match Pdffile.get_int f d "ShadingType" 0 with
  | 2 ->
    (match Pdffile.nums f (find d "Coords") with
     | [| x0; y0; x1; y1 |] ->
       let dx = x1 -. x0 and dy = y1 -. y0 in
       let l2 = dx *. dx +. dy *. dy in
       Some (fun x y -> if l2 = 0. then at 0. else at (((x -. x0) *. dx +. (y -. y0) *. dy) /. l2))
     | _ -> None)
  | 3 ->
    (match Pdffile.nums f (find d "Coords") with
     | [| x0; y0; r0; x1; y1; r1 |] ->
       let cdx = x1 -. x0 and cdy = y1 -. y0 and dr = r1 -. r0 in
       let a = cdx *. cdx +. cdy *. cdy -. dr *. dr in
       Some (fun x y ->
           let pdx = x -. x0 and pdy = y -. y0 in
           let b = pdx *. cdx +. pdy *. cdy +. r0 *. dr in
           let c = pdx *. pdx +. pdy *. pdy -. r0 *. r0 in
           let ok s = r0 +. s *. dr >= 0. && ((s >= 0. || fst ext) && (s <= 1. || snd ext)) in
           if Float.abs a < 1e-9 then
             (if b = 0. then -1 else let s = c /. (2. *. b) in if ok s then at s else -1)
           else begin
             let disc = b *. b -. a *. c in
             if disc < 0. then -1
             else
               let sq = sqrt disc in
               let s1 = (b +. sq) /. a and s2 = (b -. sq) /. a in
               let hi = Float.max s1 s2 and lo = Float.min s1 s2 in
               if ok hi then at hi else if ok lo then at lo else -1
           end)
     | _ -> None)
  | 1 ->
    let m = match Pdffile.nums f (find d "Matrix") with
      | [| a; b; c; d; e; f |] -> { Path.a; b; c; d; e; f } | _ -> Path.identity in
    let inv = Option.value (Path.invert m) ~default:Path.identity in
    let dom = match Pdffile.nums f (find d "Domain") with [| a; b; c; d |] -> (a, b, c, d) | _ -> (0., 1., 0., 1.) in
    let (xa, xb, ya, yb) = dom in
    (match fn with
     | Some fn ->
       Some (fun x y ->
           let u, v = Path.apply inv x y in
           if u < xa || u > xb || v < ya || v > yb then -1 else Colour.to_rgb cs (fn [| u; v |]))
     | None -> None)
  | _ ->
    (* meshes (4 to 7): their background, else their first colour's average is not known: none *)
    (match Pdffile.nums f (find d "Background") with
     | [||] -> None
     | bg -> let c = Colour.to_rgb cs bg in Some (fun _ _ -> c))

(* a pattern's paint over a coverage *)
let rec paint_pattern ctx (cov : Raster.cov) pat comps alpha =
  let f = ctx.f in
  let pd = Pdffile.dict f pat in
  let m = match Pdffile.nums f (find pd "Matrix") with
    | [| a; b; c; d; e; f |] -> { Path.a; b; c; d; e; f } | _ -> Path.identity in
  (* the pattern's space is the page's default space, not the current one *)
  let to_dev = Path.mul m ctx.pbase in
  match Pdffile.get_int f pd "PatternType" 0 with
  | 2 ->
    (match shading_colour ctx (find pd "Shading"), Path.invert to_dev with
     | Some at, Some inv ->
       Raster.paint_with ctx.cv cov alpha (fun x y ->
           let u, v = Path.apply inv (float x +. 0.5) (float y +. 0.5) in at u v)
     | _ -> ())
  | 1 ->
    (* a tiling pattern: its cell drawn once at the device's scale, then repeated *)
    (match pat with
     | Ref _ | Stream _ ->
       (match Pdffile.resolve f pat with
        | Stream st ->
          let xstep = Float.abs (Pdffile.get_num f st.sdict "XStep" 0.) and ystep = Float.abs (Pdffile.get_num f st.sdict "YStep" 0.) in
          let bbox = Pdffile.nums f (find st.sdict "BBox") in
          let sc = Path.scale to_dev in
          let tw = int_of_float (Float.ceil (xstep *. sc)) and th = int_of_float (Float.ceil (ystep *. sc)) in
          if xstep > 0. && ystep > 0. && tw > 0 && th > 0 && tw <= 2048 && th <= 2048 && Array.length bbox = 4 then begin
            let paint_type = Pdffile.get_int f st.sdict "PaintType" 1 in
            let uncoloured = if paint_type = 2 then Colour.to_rgb (match ctx.g.fcs with Colour.Pattern (Some b) -> b | _ -> Colour.Gray) comps else -1 in
            let key = ((match pat with Ref (n, _) -> n | _ -> -1), int_of_float (sc *. 1000.), uncoloured) in
            let cell, opacity =
              match (if fst3 key >= 0 then Hashtbl.find_opt ctx.cache.tiles key else None) with
              | Some x -> x
              | None ->
                (* the cell, drawn upright at the device's scale on white and on black: its colours and its opacity *)
                let cell_m = { Path.a = sc; b = 0.; c = 0.; d = -. sc; e = 0.; f = float th } in
                let draw bg =
                  let cvs = Raster.canvas tw th bg in
                  let sub = { f; cv = cvs; base = cell_m; cache = ctx.cache;
                              g = { ctx.g with ctm = cell_m; clip = Raster.full_clip cvs; fpat = None; spat = None;
                                               falpha = 255; salpha = 255; smask_clip = None };
                              stack = []; path = Path.create (); clip_next = None; tm = Path.identity; tlm = Path.identity;
                              text_clip = []; depth = ctx.depth + 1; t3_shape = false; stop = ctx.stop; pbase = cell_m } in
                  if paint_type = 2 then begin
                    let c = uncoloured in
                    sub.g.fcs <- Colour.Rgb; sub.g.scs <- Colour.Rgb;
                    sub.g.fc <- [| float ((c lsr 16) land 255) /. 255.; float ((c lsr 8) land 255) /. 255.; float (c land 255) /. 255. |];
                    sub.g.sc <- sub.g.fc; sub.t3_shape <- true
                  end;
                  run sub (Pdffile.get_dict f st.sdict "Resources") (Pdffile.decode f st);
                  cvs in
                let white = draw 0xFFFFFF and black = draw 0x000000 in
                let n = tw * th in
                let opacity = Bytes.create n in
                for i = 0 to n - 1 do
                  let w = white.Raster.px.(i) and b = black.Raster.px.(i) in
                  let a = 255 - (((w lsr 8) land 255) - ((b lsr 8) land 255)) in
                  let a = max 0 (min 255 a) in
                  Bytes.unsafe_set opacity i (Char.unsafe_chr a);
                  (* the colour, its opacity divided out (from the black one) *)
                  if a > 0 && a < 255 then begin
                    let un sft = min 255 (((b lsr sft) land 255) * 255 / a) in
                    black.Raster.px.(i) <- (un 16 lsl 16) lor (un 8 lsl 8) lor un 0
                  end
                done;
                let x = (black, opacity) in
                if fst3 key >= 0 then Hashtbl.replace ctx.cache.tiles key x;
                x in
            (match Path.invert to_dev with
             | Some inv ->
               (* each row's pattern-space coordinates by steps, not a matrix a pixel *)
               let px = ctx.cv.Raster.px and cw = ctx.cv.Raster.w in
               let fw = float tw and fh = float th in
               for y = 0 to cov.Raster.ch - 1 do
                 let dy = float (cov.Raster.y + y) +. 0.5 in
                 let x0 = float cov.Raster.x +. 0.5 in
                 let u = ref (inv.Path.a *. x0 +. inv.Path.c *. dy +. inv.Path.e) in
                 let v = ref (inv.Path.b *. x0 +. inv.Path.d *. dy +. inv.Path.f) in
                 let row = (cov.Raster.y + y) * cw + cov.Raster.x and o = y * cov.Raster.cw in
                 for x = 0 to cov.Raster.cw - 1 do
                   let c = Char.code (Bytes.unsafe_get cov.Raster.c (o + x)) in
                   if c > 0 then begin
                     let uu = Float.rem !u xstep and vv = Float.rem !v ystep in
                     let uu = if uu < 0. then uu +. xstep else uu and vv = if vv < 0. then vv +. ystep else vv in
                     let tx = int_of_float (uu *. sc) and ty = th - 1 - int_of_float (vv *. sc) in
                     let tx = if tx >= tw then tw - 1 else tx and ty = if ty < 0 then 0 else if ty >= th then th - 1 else ty in
                     let i = ty * tw + tx in
                     let a = Char.code (Bytes.unsafe_get opacity i) in
                     if a > 0 then begin
                       let a = c * a / 255 in
                       let a = if alpha >= 255 then a else (a * alpha + 127) / 255 in
                       let j = row + x in
                       Array.unsafe_set px j (Raster.blend (Array.unsafe_get px j) (Array.unsafe_get cell.Raster.px i) a)
                     end
                   end;
                   u := !u +. inv.Path.a; v := !v +. inv.Path.b
                 done
               done;
               ignore fw; ignore fh
             | None -> ())
          end
        | _ -> ())
     | _ -> ())
  | _ -> ()

and fill_cov ctx (cov : Raster.cov) ~stroke =
  if cov.Raster.cw > 0 then timed (if ctx.g.fpat <> None || ctx.g.spat <> None then "paint pattern" else "paint") @@ fun () -> begin
    let g = ctx.g in
    let alpha = if stroke then g.salpha else g.falpha in
    match (if stroke then g.spat else g.fpat), (if stroke then g.scs else g.fcs) with
    | Some pat, Colour.Pattern _ when not ctx.t3_shape -> paint_pattern ctx cov pat (if stroke then g.sc else g.fc) alpha
    | _ ->
      let cs = if stroke then g.scs else g.fcs and c = if stroke then g.sc else g.fc in
      Raster.paint ctx.cv cov (Colour.to_rgb cs c) alpha
  end

and fill_path ctx evenodd =
  let polys = timed "flatten" (fun () -> device_polys ctx ctx.path) in
  let cov = timed "coverage" (fun () -> Raster.coverage ~evenodd ctx.g.clip polys) in
  fill_cov ctx cov ~stroke:false

and stroke_path ctx =
  let g = ctx.g in
  (* the thinnest line a device can show: a pixel wide *)
  let sc = Path.scale g.ctm in
  let w = if g.lw *. sc < 1. then 1. /. Float.max sc 1e-9 else g.lw in
  let style = { Path.width = w; cap = g.cap; join = g.join; miter = g.miter; dash = g.dash; phase = g.phase } in
  let polys = Path.stroke ~m:g.ctm style ctx.path in
  let polys = List.map (fun p ->
      Array.init (Array.length p) (fun i ->
          if i mod 2 = 0 then let x, _ = Path.apply g.ctm p.(i) p.(i + 1) in x
          else let _, y = Path.apply g.ctm p.(i - 1) p.(i) in y)) polys in
  fill_cov ctx (Raster.coverage g.clip polys) ~stroke:true

and end_path ctx =
  (match ctx.clip_next with
   | Some evenodd ->
     let polys = device_polys ctx ctx.path in
     ctx.g.clip <- Raster.intersect ctx.g.clip (Raster.coverage ~evenodd ctx.g.clip polys)
   | None -> ());
  ctx.clip_next <- None;
  Path.reset ctx.path

(* ---- images ---- *)

and image_of ctx (d : dict) (st : stream) =
  let f = ctx.f in
  let gi k1 k2 default = match Pdffile.get f d k1 with Int i -> i | Real r -> int_of_float r | _ -> Pdffile.get_int f d k2 default in
  let w = gi "Width" "W" 0 and h = gi "Height" "H" 0 in
  if w <= 0 || h <= 0 || w * h > 40_000_000 then None
  else begin
    let mask = match Pdffile.get f d "ImageMask" with Bool b -> b | _ -> (match Pdffile.get f d "IM" with Bool b -> b | _ -> false) in
    let bpc = if mask then 1 else gi "BitsPerComponent" "BPC" 8 in
    let decode = Pdffile.nums f (match find d "Decode" with Null -> find d "D" | v -> v) in
    let data, rest = Pdffile.decode_partial f st in
    let cs = if mask then Colour.Gray else (match find d "ColorSpace" with Null -> find d "CS" | v -> v) |> fun v -> match v with
      | Null -> Colour.Gray
      | v -> colour_space ctx [] v in
    let jpeg_pixels = match rest with
      | Some (("DCTDecode" | "DCT"), _) ->
        (match !jpeg data with
         | Some (jw, jh, n, samples) when jw > 0 && jh > 0 ->
           let cs = if n = 4 then Colour.Cmyk else if n = 3 then Colour.Rgb else if n = 1 then Colour.Gray else cs in
           Some (jw, jh, cs, samples, n)
         | _ -> None)
      | _ -> None in
    let unsupported = match rest with Some (("DCTDecode" | "DCT"), _) -> jpeg_pixels = None | Some _ -> true | None -> false in
    if unsupported then
      (* a picture we cannot read: grey, as a placeholder *)
      Some (`Image { Colour.iw = 1; ih = 1; px = [| 0xC0C0C0 |]; alpha = None })
    else if mask then begin
      (* a stencil: 0 paints (1 with Decode [1 0]) *)
      let raw = Colour.samples data w h 1 1 in
      let paint_on = if Array.length decode >= 2 && decode.(0) = 1. then 1 else 0 in
      Some (`Stencil (w, h, Bytes.init (w * h) (fun i -> if raw.(i) = paint_on then '\255' else '\000')))
    end else begin
      let w, h, cs, px, raw =
        match jpeg_pixels with
        | Some (jw, jh, jcs, samples, n) ->
          let raw = Colour.samples samples jw jh n 8 in
          (* Adobe's CMYK JPEGs are stored inverted *)
          let decode = if n = 4 && Array.length decode = 0 then [| 1.; 0.; 1.; 0.; 1.; 0.; 1.; 0. |] else decode in
          (jw, jh, jcs, Colour.to_pixels jcs jw jh 8 raw decode, raw)
        | None ->
          let n = Colour.components cs in
          let raw = Colour.samples data w h n bpc in
          (w, h, cs, Colour.to_pixels cs w h bpc raw decode, raw) in
      (* the masks: a soft mask, a stencil mask, a colour key *)
      let alpha =
        match Pdffile.get f d "SMask" with
        | Stream sm ->
          (match image_of ctx sm.sdict sm with
           | Some (`Image (mi : Colour.image)) ->
             Some (Bytes.init (w * h) (fun i ->
                 let x = i mod w and y = i / w in
                 let mx = x * mi.iw / w and my = y * mi.ih / h in
                 Char.unsafe_chr ((mi.px.(my * mi.iw + mx) lsr 8) land 255)))
           | _ -> None)
        | _ ->
          match Pdffile.get f d "Mask" with
          | Stream mk ->
            (match image_of ctx mk.sdict mk with
             | Some (`Stencil (mw, mh, m)) ->
               (* a mask's samples of 1 hide the image (Decode [0 1]): the stencil's paint is where it shows *)
               Some (Bytes.init (w * h) (fun i ->
                   let x = i mod w and y = i / w in
                   let mx = x * mw / w and my = y * mh / h in
                   if Bytes.get m (my * mw + mx) = '\255' then '\255' else '\000'))
             | _ -> None)
          | Array ranges ->
            let r = Array.map (fun v -> int (Pdffile.resolve f v)) ranges in
            let n = Colour.components cs in
            if Array.length r >= 2 * n then
              Some (Bytes.init (w * h) (fun i ->
                  let hidden = ref true in
                  for k = 0 to n - 1 do
                    let v = raw.(n * i + k) in
                    if v < r.(2 * k) || v > r.(2 * k + 1) then hidden := false
                  done;
                  if !hidden then '\000' else '\255'))
            else None
          | _ -> None in
      Some (`Image { Colour.iw = w; ih = h; px; alpha })
    end
  end

(* a picture shrunk by k (each pixel the average of a k x k block) *)
and shrink (im : Colour.image) k =
  let w = max 1 (im.iw / k) and h = max 1 (im.ih / k) in
  let px = Array.make (w * h) 0 in
  let alpha = Option.map (fun _ -> Bytes.make (w * h) '\255') im.alpha in
  for y = 0 to h - 1 do
    for x = 0 to w - 1 do
      let r = ref 0 and g = ref 0 and b = ref 0 and a = ref 0 and n = ref 0 in
      for yy = y * k to min (im.ih - 1) (y * k + k - 1) do
        for xx = x * k to min (im.iw - 1) (x * k + k - 1) do
          let p = im.px.(yy * im.iw + xx) in
          r := !r + (p lsr 16) land 255; g := !g + (p lsr 8) land 255; b := !b + p land 255;
          (match im.alpha with Some al -> a := !a + Char.code (Bytes.get al (yy * im.iw + xx)) | None -> ());
          incr n
        done
      done;
      let n = max 1 !n in
      px.(y * w + x) <- ((!r / n) lsl 16) lor ((!g / n) lsl 8) lor (!b / n);
      (match alpha with Some al -> Bytes.set al (y * w + x) (Char.chr (!a / n)) | None -> ())
    done
  done;
  { Colour.iw = w; ih = h; px; alpha }

and draw_image ctx key d st = timed "image" (fun () -> draw_image' ctx key d st)
and draw_image' ctx key (d : dict) (st : stream) =
  let g = ctx.g in
  (* the unit square on the device *)
  let corners = [| 0., 0.; 1., 0.; 1., 1.; 0., 1. |] in
  let poly = Array.concat (Array.to_list (Array.map (fun (x, y) -> let a, b = Path.apply g.ctm x y in [| a; b |]) corners)) in
  let cov = Raster.coverage g.clip [ poly ] in
  if cov.Raster.cw > 0 then
    match Path.invert g.ctm with
    | None -> ()
    | Some inv ->
      let lookup im =
        (fun x y ->
           let u, v = Path.apply inv (float x +. 0.5) (float y +. 0.5) in
           let ix = int_of_float (u *. float im.Colour.iw) and iy = int_of_float ((1. -. v) *. float im.Colour.ih) in
           let ix = max 0 (min (im.Colour.iw - 1) ix) and iy = max 0 (min (im.Colour.ih - 1) iy) in
           iy * im.Colour.iw + ix) in
      let get level =
        match (match key with Some k -> Hashtbl.find_opt ctx.cache.images (k, level) | None -> None) with
        | Some im -> Some (`Image im)
        | None ->
          match image_of ctx d st with
          | Some (`Image im) ->
            (match key with Some k -> Hashtbl.replace ctx.cache.images (k, 1) im | None -> ());
            Some (`Image im)
          | other -> other in
      match get 1 with
      | Some (`Image im) ->
        (* a picture much larger than its place: shrunk first, as a filter would *)
        let devw = sqrt (g.ctm.Path.a ** 2. +. g.ctm.Path.b ** 2.) and devh = sqrt (g.ctm.Path.c ** 2. +. g.ctm.Path.d ** 2.) in
        let k = int_of_float (Float.min (float im.Colour.iw /. Float.max 1. devw) (float im.Colour.ih /. Float.max 1. devh)) in
        let im =
          if k >= 2 then begin
            match (match key with Some kk -> Hashtbl.find_opt ctx.cache.images (kk, k) | None -> None) with
            | Some s -> s
            | None ->
              let s = shrink im k in
              (match key with Some kk -> Hashtbl.replace ctx.cache.images (kk, k) s | None -> ());
              s
          end else im in
        let at = lookup im in
        (match im.Colour.alpha with
         | None -> Raster.paint_with ctx.cv cov g.falpha (fun x y -> im.Colour.px.(at x y))
         | Some al -> Raster.paint_rgba ctx.cv cov g.falpha (fun x y -> im.Colour.px.(at x y)) (fun x y -> Char.code (Bytes.get al (at x y))))
      | Some (`Stencil (w, h, m)) ->
        let at = lookup { Colour.iw = w; ih = h; px = [||]; alpha = None } in
        (* the stencil's coverage times the image's square's *)
        let c = Bytes.mapi (fun i v ->
            if v = '\000' then v
            else
              let x = cov.Raster.x + i mod cov.Raster.cw and y = cov.Raster.y + i / cov.Raster.cw in
              if Bytes.get m (at x y) = '\255' then v else '\000') cov.Raster.c in
        fill_cov ctx { cov with Raster.c } ~stroke:false
      | None -> ()

(* ---- text ---- *)

and text_matrix ctx =
  let g = ctx.g in
  Path.mul { Path.a = g.fs *. g.th; b = 0.; c = 0.; d = g.fs; e = 0.; f = g.rise } ctx.tm

and draw_glyph ctx (font : Font.t) code trm =
  let g = ctx.g in
  let mode = g.tr in
  match font.Font.type3 with
  | Some t3 ->
    (* a Type 3 glyph: its procedure, in glyph space through the font's matrix *)
    if mode <> 3 && mode <> 7 && ctx.depth < 6 then begin
      let name = if snd code < Array.length font.Font.names then font.Font.names.(snd code) else "" in
      match Pdffile.get ctx.f t3.Font.procs name with
      | Stream st ->
        let saved = ctx.g and saved_stack = ctx.stack and saved_path = ctx.path.Path.segs in
        let saved_tm = ctx.tm and saved_tlm = ctx.tlm and saved_shape = ctx.t3_shape in
        ctx.g <- { g with ctm = Path.mul t3.Font.t3matrix (Path.mul trm g.ctm) };
        ctx.stack <- [];
        ctx.depth <- ctx.depth + 1;
        let res = if t3.Font.t3res = [] then [] else t3.Font.t3res in
        (try run ctx res (Pdffile.decode ctx.f st) with Stopped -> raise Stopped | _ -> ());
        ctx.depth <- ctx.depth - 1;
        ctx.g <- saved; ctx.stack <- saved_stack; ctx.path.Path.segs <- saved_path;
        ctx.tm <- saved_tm; ctx.tlm <- saved_tlm; ctx.t3_shape <- saved_shape
      | _ -> ()
    end
  | None ->
    match Font.outline font code with
    | None -> ()
    | Some outline ->
      let m = Path.mul trm g.ctm in
      let fills = mode = 0 || mode = 2 || mode = 4 || mode = 6 in
      let strokes = mode = 1 || mode = 2 || mode = 5 || mode = 6 in
      let clips = mode >= 4 in
      let size = Path.scale m in
      if fills && size > 0.05 then begin
        let simple = g.fpat = None || (match g.fcs with Colour.Pattern _ -> false | _ -> true) in
        if simple && size < 200. then begin
          (* the glyph as drawn at this size, slant and quarter pixel, cached *)
          let q v = int_of_float (Float.round (v *. 64.)) in
          let ox = m.Path.e and oy = m.Path.f in
          let ix = int_of_float (Float.floor ox) and iy = int_of_float (Float.floor oy) in
          let fx = int_of_float ((ox -. float ix) *. 4.) and fy = int_of_float ((oy -. float iy) *. 4.) in
          let key = (font.Font.id, (fst code lsl 24) lor snd code, q m.Path.a, q m.Path.b, q m.Path.c, q m.Path.d, fx, fy) in
          let cov = match Hashtbl.find_opt ctx.cache.glyph_cache key with
            | Some c -> c
            | None ->
              let gm = { m with Path.e = float fx /. 4.; f = float fy /. 4. } in
              let polys = List.map (fun (q : Path.poly) -> q.Path.pts) (Path.flatten ~m:gm ~tol:0.2 outline) in
              let big = { Raster.bx0 = -100000; by0 = -100000; bx1 = 100000; by1 = 100000; mask = None } in
              let c = Raster.coverage big polys in
              let c = { c with Raster.c = Bytes.copy c.Raster.c } in
              if Hashtbl.length ctx.cache.glyph_cache > 20000 then Hashtbl.reset ctx.cache.glyph_cache;
              Hashtbl.replace ctx.cache.glyph_cache key c;
              c in
          Raster.paint_moved ctx.cv cov ix iy g.clip (Colour.to_rgb g.fcs g.fc) g.falpha
        end else begin
          let polys = List.map (fun (q : Path.poly) -> q.Path.pts) (Path.flatten ~m ~tol:0.2 outline) in
          fill_cov ctx (Raster.coverage g.clip polys) ~stroke:false
        end
      end;
      if strokes then begin
        let saved = ctx.path.Path.segs in
        ctx.path.Path.segs <- [];
        (* the outline in user space: through the text matrix only *)
        List.iter (fun s -> match s with
            | Path.Move (x, y) -> let x, y = Path.apply trm x y in Path.move ctx.path x y
            | Path.Line (x, y) -> let x, y = Path.apply trm x y in Path.line ctx.path x y
            | Path.Curve (a, b, c, d, e, f) ->
              let a, b = Path.apply trm a b and c, d = Path.apply trm c d and e, f = Path.apply trm e f in
              Path.curve ctx.path a b c d e f
            | Path.Close -> Path.close ctx.path) (List.rev outline.Path.segs);
        stroke_path ctx;
        ctx.path.Path.segs <- saved
      end;
      if clips then
        ctx.text_clip <- List.map (fun (q : Path.poly) -> q.Path.pts) (Path.flatten ~m ~tol:0.2 outline) @ ctx.text_clip

and show ctx s = timed "text" (fun () -> show' ctx s)
and show' ctx s =
  match ctx.g.font with
  | None -> ()
  | Some font ->
    let g = ctx.g in
    List.iter (fun code ->
        let w0 = Font.width font code in
        let trm = text_matrix ctx in
        if font.Font.vertical then begin
          (* vertical writing: the glyph's origin half its width to the left, 0.88 em up *)
          let v = Path.mul { Path.identity with e = -. w0 /. 2.; f = -0.88 } trm in
          if g.tr <> 3 then draw_glyph ctx font code v;
          let ty = -. g.fs +. g.tc +. (if Font.is_space font code then g.tw else 0.) in
          ctx.tm <- Path.mul { Path.identity with f = ty } ctx.tm
        end else begin
          if g.tr <> 3 || g.tr = 7 then draw_glyph ctx font code trm;
          let tx = (w0 *. g.fs +. g.tc +. (if Font.is_space font code then g.tw else 0.)) *. g.th in
          ctx.tm <- Path.mul { Path.identity with e = tx } ctx.tm
        end) (Font.codes font s)

and set_font ctx res name size =
  ctx.g.fs <- size;
  match find (Pdffile.get_dict ctx.f res "Font") name with
  | Null -> ()
  | v ->
    let key = match v with Ref (n, _) -> n | _ -> -1 in
    let font = match (if key >= 0 then Hashtbl.find_opt ctx.cache.fonts key else None) with
      | Some fo -> Some fo
      | None ->
        (match Pdffile.resolve ctx.f v with
         | Dict d ->
           let fo = Font.load ctx.f d in
           if key >= 0 then Hashtbl.replace ctx.cache.fonts key fo;
           Some fo
         | _ -> None) in
    ctx.g.font <- font

(* ---- forms ---- *)

and draw_form ctx (st : stream) res =
  let f = ctx.f in
  let group = Pdffile.get_dict f st.sdict "Group" in
  let transparent = Pdffile.get_name f group "S" = Some "Transparency" in
  if transparent && ctx.g.falpha < 255 && ctx.depth < 8 then draw_group ctx st res
  else draw_form_plain ctx st res

and draw_form_plain ctx (st : stream) res =
  if ctx.depth < 12 then begin
    let f = ctx.f in
    let saved = ctx.g and saved_stack = ctx.stack and saved_pbase = ctx.pbase in
    ctx.g <- { ctx.g with ctm = ctx.g.ctm };
    (match Pdffile.nums f (find st.sdict "Matrix") with
     | [| a; b; c; d; e; f |] -> ctx.g.ctm <- Path.mul { Path.a; b; c; d; e; f } ctx.g.ctm
     | _ -> ());
    ctx.pbase <- ctx.g.ctm;
    (match Pdffile.nums f (find st.sdict "BBox") with
     | [| x0; y0; x1; y1 |] ->
       let p = Path.create () in
       Path.rect p x0 y0 (x1 -. x0) (y1 -. y0);
       let polys = List.map (fun (q : Path.poly) -> q.Path.pts) (Path.flatten ~m:ctx.g.ctm ~tol:0.2 p) in
       ctx.g.clip <- Raster.intersect ctx.g.clip (Raster.coverage ctx.g.clip polys)
     | _ -> ());
    let res = match Pdffile.get f st.sdict "Resources" with Dict d -> d | _ -> res in
    ctx.depth <- ctx.depth + 1;
    ctx.stack <- [];
    (try run ctx res (Pdffile.decode f st) with Stopped -> raise Stopped | _ -> ());
    ctx.depth <- ctx.depth - 1;
    ctx.g <- saved; ctx.stack <- saved_stack; ctx.pbase <- saved_pbase
  end

(* a form drawn alone on a canvas of its box on the device, over [bg]:
   the canvas and where it goes *)
and offscreen ctx (st : stream) res bg =
  let f = ctx.f in
  let g = ctx.g in
  let m = match Pdffile.nums f (find st.sdict "Matrix") with
    | [| a; b; c; d; e; f |] -> Path.mul { Path.a; b; c; d; e; f } g.ctm | _ -> g.ctm in
  match Pdffile.nums f (find st.sdict "BBox") with
  | [| x0; y0; x1; y1 |] ->
    let pts = [ Path.apply m x0 y0; Path.apply m x1 y0; Path.apply m x1 y1; Path.apply m x0 y1 ] in
    let fl v = int_of_float (Float.floor v) and ce v = int_of_float (Float.ceil v) in
    let bx0 = max g.clip.Raster.bx0 (fl (List.fold_left (fun a (x, _) -> Float.min a x) infinity pts))
    and by0 = max g.clip.Raster.by0 (fl (List.fold_left (fun a (_, y) -> Float.min a y) infinity pts))
    and bx1 = min g.clip.Raster.bx1 (ce (List.fold_left (fun a (x, _) -> Float.max a x) neg_infinity pts))
    and by1 = min g.clip.Raster.by1 (ce (List.fold_left (fun a (_, y) -> Float.max a y) neg_infinity pts)) in
    let w = bx1 - bx0 and h = by1 - by0 in
    if w <= 0 || h <= 0 || w * h > 16_000_000 then None
    else begin
      let cv = Raster.canvas w h bg in
      let shift = { Path.identity with e = float (- bx0); f = float (- by0) } in
      let ctm = Path.mul g.ctm shift in
      let sub = { ctx with cv; base = Path.mul ctx.base shift; pbase = Path.mul ctx.pbase shift;
                           g = { g with ctm; clip = Raster.full_clip cv; falpha = 255; salpha = 255; smask_clip = None };
                           stack = []; path = Path.create (); clip_next = None; text_clip = [] } in
      draw_form_plain sub st res;
      Some (cv, bx0, by0)
    end
  | _ -> None

(* a transparency group (11.4) at an opacity: drawn alone on white and on
   black, which give each pixel's colour and opacity; then composited *)
and draw_group ctx st res = timed "group" (fun () -> draw_group' ctx st res)
and draw_group' ctx st res =
  match offscreen ctx st res 0xFFFFFF, offscreen ctx st res 0x000000 with
  | Some (wcv, x0, y0), Some (bcv, _, _) ->
    let g = ctx.g in
    let px = ctx.cv.Raster.px and cw = ctx.cv.Raster.w in
    for y = 0 to wcv.Raster.h - 1 do
      for x = 0 to wcv.Raster.w - 1 do
        let wp = wcv.Raster.px.(y * wcv.Raster.w + x) and bp = bcv.Raster.px.(y * wcv.Raster.w + x) in
        if wp <> 0xFFFFFF || bp <> 0 then begin
          let ch v s = (v lsr s) land 255 in
          let a = max (255 - (ch wp 16 - ch bp 16)) (max (255 - (ch wp 8 - ch bp 8)) (255 - (ch wp 0 - ch bp 0))) in
          let a = max 0 (min 255 a) in
          let clipv = Raster.clip_at g.clip (x0 + x) (y0 + y) in
          let a = a * clipv / 255 * g.falpha / 255 in
          if a > 0 then begin
            let al = max 1 (max (255 - (ch wp 16 - ch bp 16)) (max (255 - (ch wp 8 - ch bp 8)) (255 - (ch wp 0 - ch bp 0)))) in
            let un s = min 255 (ch bp s * 255 / al) in
            let col = (un 16 lsl 16) lor (un 8 lsl 8) lor un 0 in
            let i = (y0 + y) * cw + x0 + x in
            px.(i) <- Raster.blend px.(i) col a
          end
        end
      done
    done
  | _ -> ()

(* a soft mask (11.6.5): its group drawn, its luminosity (or its opacity)
   a coverage, folded into the clip *)
and soft_mask ctx (sm : dict) res =
  let f = ctx.f in
  match Pdffile.get f sm "G" with
  | Stream st ->
    let luminosity = Pdffile.get_name f sm "S" <> Some "Alpha" in
    let bc = Pdffile.nums f (find sm "BC") in
    let cs = Colour.load f (Pdffile.get f (Pdffile.get_dict f st.sdict "Group") "CS") 0 in
    let backdrop = if luminosity && Array.length bc > 0 then Colour.to_rgb cs bc else 0 in
    let lum p = (((p lsr 16) land 255) * 77 + ((p lsr 8) land 255) * 151 + (p land 255) * 28) / 256 in
    let cov =
      if luminosity then
        (match offscreen ctx st res backdrop with
         | Some (cv, x0, y0) ->
           Some { Raster.x = x0; y = y0; cw = cv.Raster.w; ch = cv.Raster.h;
                  c = Bytes.init (cv.Raster.w * cv.Raster.h) (fun i -> Char.unsafe_chr (lum cv.Raster.px.(i))) }
         | None -> None)
      else
        (match offscreen ctx st res 0xFFFFFF, offscreen ctx st res 0 with
         | Some (w, x0, y0), Some (b, _, _) ->
           Some { Raster.x = x0; y = y0; cw = w.Raster.w; ch = w.Raster.h;
                  c = Bytes.init (w.Raster.w * w.Raster.h) (fun i ->
                      let d = lum w.Raster.px.(i) - lum b.Raster.px.(i) in Char.unsafe_chr (max 0 (min 255 (255 - d)))) }
         | _ -> None) in
    (match cov with
     | Some c ->
       if ctx.g.smask_clip = None then ctx.g.smask_clip <- Some ctx.g.clip;
       let base = Option.value ctx.g.smask_clip ~default:ctx.g.clip in
       (* the mask times the clip it was set on *)
       let c = { c with Raster.c = Bytes.mapi (fun i v ->
           let x = c.Raster.x + i mod c.Raster.cw and y = c.Raster.y + i / c.Raster.cw in
           Char.unsafe_chr (Char.code v * Raster.clip_at base x y / 255)) c.Raster.c } in
       ctx.g.clip <- { Raster.bx0 = max base.Raster.bx0 c.Raster.x; by0 = max base.Raster.by0 c.Raster.y;
                       bx1 = min base.Raster.bx1 (c.Raster.x + c.Raster.cw); by1 = min base.Raster.by1 (c.Raster.y + c.Raster.ch);
                       mask = Some c }
     | None -> ())
  | _ -> ()

(* ---- the operators ---- *)

and run ctx (res : dict) data =
  let l = lexer data in
  let ops = ref [] in
  let f = ctx.f in
  let count = ref 0 in
  let nums () = Array.of_list (List.rev_map (fun v -> num v) !ops) in
  let exec op =
      let a = nums () in
      let arg i = if i < Array.length a then a.(i) else 0. in
      let operands = List.rev !ops in
      ops := [];
      incr count;
      if !count land 255 = 0 && ctx.stop () then raise Stopped;
      let g = ctx.g in
      (match op with
       (* the graphics state *)
       | "q" -> if List.length ctx.stack < 256 then (ctx.stack <- { g with ctm = g.ctm } :: ctx.stack)
       | "Q" -> (match ctx.stack with s :: r -> ctx.g <- s; ctx.stack <- r | [] -> ())
       | "cm" when Array.length a >= 6 ->
         g.ctm <- Path.mul { Path.a = a.(0); b = a.(1); c = a.(2); d = a.(3); e = a.(4); f = a.(5) } g.ctm
       | "w" -> g.lw <- arg 0
       | "J" -> g.cap <- int_of_float (arg 0)
       | "j" -> g.join <- int_of_float (arg 0)
       | "M" -> g.miter <- arg 0
       | "d" ->
         (match operands with
          | [ Array da; ph ] -> g.dash <- Array.map num da; g.phase <- num ph;
            if Array.for_all (fun x -> x = 0.) g.dash then g.dash <- [||]
          | _ -> ())
       | "gs" ->
         (match operands with
          | [ Name n ] ->
            let e = Pdffile.dict f (resource ctx res "ExtGState" n) in
            List.iter (fun (k, v) ->
                let v = Pdffile.resolve f v in
                match k with
                | "LW" -> g.lw <- num v
                | "LC" -> g.cap <- int v
                | "LJ" -> g.join <- int v
                | "ML" -> g.miter <- num v
                | "D" -> (match v with Array [| da; ph |] -> g.dash <- Pdffile.nums f da; g.phase <- num (Pdffile.resolve f ph) | _ -> ())
                | "CA" -> g.salpha <- int_of_float (Colour.clamp01 (num v) *. 255. +. 0.5)
                | "ca" -> g.falpha <- int_of_float (Colour.clamp01 (num v) *. 255. +. 0.5)
                | "SMask" ->
                  (match v with
                   | Dict sm -> soft_mask ctx sm res
                   | _ -> (match ctx.g.smask_clip with Some c -> ctx.g.clip <- c; ctx.g.smask_clip <- None | None -> ()))
                | "Font" -> (match v with Array [| fo; sz |] -> (match fo with Ref _ -> () | _ -> ()); ignore sz | _ -> ())
                | _ -> ()) e
          | _ -> ())
       (* paths *)
       | "m" -> Path.move ctx.path (arg 0) (arg 1)
       | "l" -> Path.line ctx.path (arg 0) (arg 1)
       | "c" -> Path.curve ctx.path (arg 0) (arg 1) (arg 2) (arg 3) (arg 4) (arg 5)
       | "v" -> Path.curve ctx.path ctx.path.Path.cx ctx.path.Path.cy (arg 0) (arg 1) (arg 2) (arg 3)
       | "y" -> Path.curve ctx.path (arg 0) (arg 1) (arg 2) (arg 3) (arg 2) (arg 3)
       | "h" -> Path.close ctx.path
       | "re" -> Path.rect ctx.path (arg 0) (arg 1) (arg 2) (arg 3)
       | "S" -> stroke_path ctx; end_path ctx
       | "s" -> Path.close ctx.path; stroke_path ctx; end_path ctx
       | "f" | "F" -> fill_path ctx false; end_path ctx
       | "f*" -> fill_path ctx true; end_path ctx
       | "B" -> fill_path ctx false; stroke_path ctx; end_path ctx
       | "B*" -> fill_path ctx true; stroke_path ctx; end_path ctx
       | "b" -> Path.close ctx.path; fill_path ctx false; stroke_path ctx; end_path ctx
       | "b*" -> Path.close ctx.path; fill_path ctx true; stroke_path ctx; end_path ctx
       | "n" -> end_path ctx
       | "W" -> ctx.clip_next <- Some false
       | "W*" -> ctx.clip_next <- Some true
       (* colours *)
       | ("CS" | "cs") when not ctx.t3_shape ->
         (match operands with
          | [ v ] ->
            let cs = colour_space ctx res v in
            if op = "CS" then (g.scs <- cs; g.sc <- Colour.initial cs; g.spat <- None)
            else (g.fcs <- cs; g.fc <- Colour.initial cs; g.fpat <- None)
          | _ -> ())
       | ("SC" | "SCN" | "sc" | "scn") when not ctx.t3_shape ->
         let pat = match List.rev operands with Name n :: _ -> Some (resource ctx res "Pattern" n |> fun _ -> find (Pdffile.get_dict f res "Pattern") n) | _ -> None in
         let comps = Array.of_list (List.filter_map (fun v -> match v with Int _ | Real _ -> Some (num v) | _ -> None) operands) in
         if op = "SC" || op = "SCN" then (g.sc <- comps; (match pat with Some p -> g.spat <- Some p | None -> ()))
         else (g.fc <- comps; (match pat with Some p -> g.fpat <- Some p | None -> ()))
       | "G" when not ctx.t3_shape -> g.scs <- Colour.Gray; g.sc <- [| arg 0 |]; g.spat <- None
       | "g" when not ctx.t3_shape -> g.fcs <- Colour.Gray; g.fc <- [| arg 0 |]; g.fpat <- None
       | "RG" when not ctx.t3_shape -> g.scs <- Colour.Rgb; g.sc <- [| arg 0; arg 1; arg 2 |]; g.spat <- None
       | "rg" when not ctx.t3_shape -> g.fcs <- Colour.Rgb; g.fc <- [| arg 0; arg 1; arg 2 |]; g.fpat <- None
       | "K" when not ctx.t3_shape -> g.scs <- Colour.Cmyk; g.sc <- [| arg 0; arg 1; arg 2; arg 3 |]; g.spat <- None
       | "k" when not ctx.t3_shape -> g.fcs <- Colour.Cmyk; g.fc <- [| arg 0; arg 1; arg 2; arg 3 |]; g.fpat <- None
       (* shadings *)
       | "sh" ->
         (match operands with
          | [ Name n ] ->
            (match shading_colour ctx (find (Pdffile.get_dict f res "Shading") n), Path.invert g.ctm with
             | Some at, Some inv ->
               let cov = Raster.clip_cov g.clip in
               Raster.paint_with ctx.cv cov g.falpha (fun x y ->
                   let u, v = Path.apply inv (float x +. 0.5) (float y +. 0.5) in at u v)
             | _ -> ())
          | _ -> ())
       (* text *)
       | "BT" -> ctx.tm <- Path.identity; ctx.tlm <- Path.identity; ctx.text_clip <- []
       | "ET" ->
         if g.tr >= 4 then
           g.clip <- Raster.intersect g.clip (Raster.coverage g.clip ctx.text_clip);
         ctx.text_clip <- []
       | "Tc" -> g.tc <- arg 0
       | "Tw" -> g.tw <- arg 0
       | "Tz" -> g.th <- arg 0 /. 100.
       | "TL" -> g.tl <- arg 0
       | "Tr" -> g.tr <- int_of_float (arg 0)
       | "Ts" -> g.rise <- arg 0
       | "Tf" -> (match operands with [ Name n; sz ] -> set_font ctx res n (num sz) | _ -> ())
       | "Td" -> ctx.tlm <- Path.mul { Path.identity with e = arg 0; f = arg 1 } ctx.tlm; ctx.tm <- ctx.tlm
       | "TD" -> g.tl <- -. arg 1; ctx.tlm <- Path.mul { Path.identity with e = arg 0; f = arg 1 } ctx.tlm; ctx.tm <- ctx.tlm
       | "Tm" when Array.length a >= 6 ->
         ctx.tlm <- { Path.a = a.(0); b = a.(1); c = a.(2); d = a.(3); e = a.(4); f = a.(5) }; ctx.tm <- ctx.tlm
       | "T*" -> ctx.tlm <- Path.mul { Path.identity with f = -. g.tl } ctx.tlm; ctx.tm <- ctx.tlm
       | "Tj" -> (match operands with [ Str s ] -> show ctx s | _ -> ())
       | "'" ->
         ctx.tlm <- Path.mul { Path.identity with f = -. g.tl } ctx.tlm; ctx.tm <- ctx.tlm;
         (match operands with [ Str s ] -> show ctx s | _ -> ())
       | "\"" ->
         (match operands with
          | [ aw; ac; Str s ] ->
            g.tw <- num aw; g.tc <- num ac;
            ctx.tlm <- Path.mul { Path.identity with f = -. g.tl } ctx.tlm; ctx.tm <- ctx.tlm; show ctx s
          | _ -> ())
       | "TJ" ->
         (match operands with
          | [ Array items ] ->
            Array.iter (fun v ->
                match v with
                | Str s -> show ctx s
                | Int _ | Real _ ->
                  let adj = -. num v /. 1000. *. g.fs in
                  (match g.font with
                   | Some fo when fo.Font.vertical -> ctx.tm <- Path.mul { Path.identity with f = adj } ctx.tm
                   | _ -> ctx.tm <- Path.mul { Path.identity with e = adj *. g.th } ctx.tm)
                | _ -> ()) items
          | _ -> ())
       (* Type 3 glyphs *)
       | "d0" -> ()
       | "d1" -> ctx.t3_shape <- true
       (* XObjects *)
       | "Do" ->
         (match operands with
          | [ Name n ] ->
            let v = find (Pdffile.get_dict f res "XObject") n in
            (match Pdffile.resolve f v with
             | Stream st ->
               (match Pdffile.get_name f st.sdict "Subtype" with
                | Some "Image" -> draw_image ctx (match v with Ref (k, _) -> Some k | _ -> None) st.sdict st
                | Some "Form" -> draw_form ctx st res
                | _ -> ())
             | _ -> ())
          | _ -> ())
       | "BI" ->
         (* an inline image: its dictionary, ID, its data up to EI *)
         let rec entries acc =
           match token l with
           | TKw "ID" -> acc
           | TName k -> let v = parse ~refs:false l in entries ((k, v) :: acc)
           | TEof -> acc
           | _ -> entries acc in
         let d = List.rev (entries []) in
         let s = l.s in
         let start = if l.pos < String.length s && is_space s.[l.pos] then l.pos + 1 else l.pos in
         (* EI between white space, followed by an operator or the end *)
         let rec find_ei p =
           if p + 2 > String.length s then String.length s
           else if s.[p] = 'E' && s.[p + 1] = 'I' && (p = 0 || is_space s.[p - 1])
                   && (p + 2 = String.length s || is_space s.[p + 2]) then p
           else find_ei (p + 1) in
         let e = find_ei start in
         l.pos <- min (String.length s) (e + 2);
         let len = max 0 (if e > start && is_space s.[e - 1] then e - 1 - start else e - start) in
         (* abbreviations of names (8.9.7) *)
         let full = List.map (fun (k, v) ->
             let v = match v with
               | Name "AHx" -> Name "ASCIIHexDecode" | Name "A85" -> Name "ASCII85Decode" | Name "LZW" -> Name "LZWDecode"
               | Name "Fl" -> Name "FlateDecode" | Name "RL" -> Name "RunLengthDecode" | Name "DCT" -> Name "DCTDecode"
               | Name "CCF" -> Name "CCITTFaxDecode"
               | v -> v in
             ((match k with "F" -> "Filter" | "DP" -> "DecodeParms" | k -> k), v)) d in
         (* a named colour space from the resources *)
         let full = List.map (fun (k, v) ->
             match k, v with
             | ("CS" | "ColorSpace"), Name n when not (List.mem n [ "G"; "RGB"; "CMYK"; "I"; "DeviceGray"; "DeviceRGB"; "DeviceCMYK"; "Indexed" ]) ->
               (k, (match find (Pdffile.get_dict f res "ColorSpace") n with Null -> v | x -> x))
             | _ -> (k, v)) full in
         let st = { sdict = full; sdata = s; soff = start; slen = len; sobj = (0, 0) } in
         draw_image ctx None full st
       | _ -> ()) in
  let rec loop () =
    match token l with
    | TEof -> ()
    | TKw ("true" | "false" | "null") as t -> ops := value ~refs:false l t :: !ops; loop ()
    | TKw op -> exec op; loop ()
    | t -> ops := value ~refs:false l t :: !ops; loop () in
  loop ()

(* ---- the page ---- *)

let initial_gs cv ctm = {
  ctm; clip = Raster.full_clip cv; fcs = Colour.Gray; scs = Colour.Gray; fc = [| 0. |]; sc = [| 0. |];
  fpat = None; spat = None; falpha = 255; salpha = 255; lw = 1.; cap = 0; join = 0; miter = 10.;
  dash = [||]; phase = 0.; font = None; fs = 0.; tc = 0.; tw = 0.; th = 1.; tl = 0.; tr = 0; rise = 0.;
  smask_clip = None;
}

(* the matrix from a page's space to a canvas of its size at [scale]
   pixels a point, its rotation applied *)
let page_matrix (p : Doc.page) scale =
  let (x0, y0, x1, y1) = p.Doc.crop in
  let w = (x1 -. x0) *. scale and h = (y1 -. y0) *. scale in
  let flip = { Path.a = scale; b = 0.; c = 0.; d = -. scale; e = -. x0 *. scale; f = y1 *. scale } in
  match p.Doc.rotate with
  | 90 -> Path.mul flip { Path.a = 0.; b = 1.; c = -1.; d = 0.; e = h; f = 0. }
  | 180 -> Path.mul flip { Path.a = -1.; b = 0.; c = 0.; d = -1.; e = w; f = h }
  | 270 -> Path.mul flip { Path.a = 0.; b = -1.; c = 1.; d = 0.; e = 0.; f = w }
  | _ -> flip

let contents f (p : Doc.page) =
  match Pdffile.get f p.Doc.dict "Contents" with
  | Stream st -> Pdffile.decode f st
  | Array a ->
    String.concat "\n" (Array.to_list (Array.map (fun v -> match Pdffile.resolve f v with Stream st -> Pdffile.decode f st | _ -> "") a))
  | _ -> ""

(* the annotations' appearances (12.5.5): their normal appearance, the
   form's box fitted to the annotation's rectangle *)
let annotations ctx (p : Doc.page) =
  let f = ctx.f in
  Array.iter (fun a ->
      let ad = Pdffile.dict f a in
      let flags = Pdffile.get_int f ad "F" 0 in
      let sub = Pdffile.get_name f ad "Subtype" in
      if flags land 2 = 0 && flags land 1 = 0 && sub <> Some "Popup" && sub <> Some "Link" then begin
        let ap = Pdffile.get_dict f ad "AP" in
        let n = Pdffile.get f ap "N" in
        let n = match n with
          | Dict states ->
            (* a dictionary of states: the one /AS names *)
            (match Pdffile.get_name f ad "AS" with Some s -> Pdffile.get f states s | None -> Null)
          | v -> v in
        match n, Pdffile.nums f (find ad "Rect") with
        | Stream st, [| rx0; ry0; rx1; ry1 |] ->
          let rx0, rx1 = (Float.min rx0 rx1, Float.max rx0 rx1) and ry0, ry1 = (Float.min ry0 ry1, Float.max ry0 ry1) in
          (match Pdffile.nums f (find st.sdict "BBox") with
           | [| bx0; by0; bx1; by1 |] ->
             let m = match Pdffile.nums f (find st.sdict "Matrix") with
               | [| a; b; c; d; e; f |] -> { Path.a; b; c; d; e; f } | _ -> Path.identity in
             (* the box through the form's matrix: its bounds *)
             let pts = [ Path.apply m bx0 by0; Path.apply m bx1 by0; Path.apply m bx1 by1; Path.apply m bx0 by1 ] in
             let xs = List.map fst pts and ys = List.map snd pts in
             let tx0 = List.fold_left Float.min infinity xs and tx1 = List.fold_left Float.max neg_infinity xs in
             let ty0 = List.fold_left Float.min infinity ys and ty1 = List.fold_left Float.max neg_infinity ys in
             if tx1 > tx0 && ty1 > ty0 then begin
               let sx = (rx1 -. rx0) /. (tx1 -. tx0) and sy = (ry1 -. ry0) /. (ty1 -. ty0) in
               let fit = { Path.a = sx; b = 0.; c = 0.; d = sy; e = rx0 -. tx0 *. sx; f = ry0 -. ty0 *. sy } in
               ctx.g <- initial_gs ctx.cv (Path.mul fit ctx.base);
               ctx.stack <- [];
               (* the form's own matrix comes in draw_form: the fit is from its box's image *)
               (try draw_form ctx st p.Doc.resources with Stopped -> raise Stopped | _ -> ())
             end
           | _ -> ())
        | _ -> ()
      end) (Pdffile.get_array f p.Doc.dict "Annots")

(* a page drawn on a canvas, white first; [stop] asked now and then: true
   stops (the page left as far as it got) *)
let page ?(stop = fun () -> false) ?(annots = true) cache (d : Doc.t) i scale =
  let p = d.Doc.pages.(i) in
  let pw, ph = Doc.size p in
  let w = max 1 (int_of_float (Float.ceil (pw *. scale))) and h = max 1 (int_of_float (Float.ceil (ph *. scale))) in
  let cv = Raster.canvas w h 0xFFFFFF in
  let base = page_matrix p scale in
  let ctx = { f = d.Doc.file; cv; base; cache; g = initial_gs cv base; stack = []; path = Path.create ();
              clip_next = None; tm = Path.identity; tlm = Path.identity; text_clip = []; depth = 0; t3_shape = false; stop;
              pbase = base } in
  (try
     run ctx p.Doc.resources (contents d.Doc.file p);
     if annots then annotations ctx p
   with Stopped -> () | Stack_overflow -> ());
  cv
