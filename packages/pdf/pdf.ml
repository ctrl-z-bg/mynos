(* pdf: a PDF reader, in a window.

     pdf [FILE] [PAGE]      FILE (from PAGE), or a file picker
     pdf --info FILE, pdf --render FILE PAGE SCALE OUT: for Ariadne (below)

   The pages one under the other, as wide as the window at first. The wheel,
   the arrows, Page Up and Page Down (or Space) scroll; Home and End go to
   the first and the last page; N and P to the next and the previous one;
   + and - zoom, W fits the width, F a whole page; G asks for a page's
   number; a link clicked goes where it says (a web address is shown);
   O opens another file, Q quits.

   The pages are drawn by a thread of their own, the visible ones first,
   then their neighbours, and kept (a few). The document's modules (Doc,
   Render...) do no input or output: the fonts of the system and the JPEG
   pictures (imaged) come from here. *)

(* the home of who runs this program (login's HOME); /home/user on a MyNOS
   of one user, from before *)
let home = match Sys.getenv_opt "HOME" with
  | Some h when h <> "" && h.[0] = '/' -> h
  | _ -> "/home/user"

let bar = 34
let gap = 12
let back = 0x525659
let sbw = 12        (* the scroll bar's width *)

(* ---- what the modules need from MyNOS ---- *)

let () =
  Font.system := (fun name ->
      List.find_map (fun dir ->
          let p = Filename.concat dir name in
          if Sys.file_exists p then (try Some (In_channel.with_open_bin p In_channel.input_all) with Sys_error _ -> None) else None)
        [ "/share/fonts"; "/usr/local/share/fonts" ]);
  Render.jpeg := (fun data ->
      match Images.decode data with
      | p ->
        let im = p.Images.image in
        let w = im.Gfx.image_width and h = im.Gfx.image_height in
        let rgb = Bytes.create (3 * w * h) in
        for i = 0 to w * h - 1 do
          Bytes.unsafe_set rgb (3 * i) im.Gfx.bgra.[4 * i + 2];
          Bytes.unsafe_set rgb (3 * i + 1) im.Gfx.bgra.[4 * i + 1];
          Bytes.unsafe_set rgb (3 * i + 2) im.Gfx.bgra.[4 * i]
        done;
        Some (w, h, 3, Bytes.unsafe_to_string rgb)
      | exception _ -> None)

(* ---- the pages drawn in a thread ---- *)

type job = { page : int; scale : float }

type shared = {
  lock : Mutex.t;
  mutable wanted : job list;                       (* the order to draw them in *)
  drawn : (int, float * Gfx.t) Hashtbl.t;          (* page -> scale, pixels *)
  mutable generation : int;                        (* a new document *)
  mutable work_doc : (Doc.t * Render.cache) option;
}

let shared = { lock = Mutex.create (); wanted = []; drawn = Hashtbl.create 16; generation = 0; work_doc = None }

let to_gfx (cv : Raster.canvas) =
  let g = Gfx.create cv.Raster.w cv.Raster.h in
  let px = g.Gfx.pixels in
  for i = 0 to cv.Raster.w * cv.Raster.h - 1 do
    Bigarray.Array1.unsafe_set px i (Int32.of_int (Array.unsafe_get cv.Raster.px i))
  done;
  g

let worker () =
  while true do
    let job = Mutex.protect shared.lock (fun () ->
        match shared.work_doc, shared.wanted with
        | Some (d, cache), j :: _ ->
          let done_ = match Hashtbl.find_opt shared.drawn j.page with Some (s, _) -> s = j.scale | None -> false in
          if done_ then (shared.wanted <- List.tl shared.wanted; None)
          else Some (d, cache, j, shared.generation)
        | _ -> None) in
    match job with
    | None -> Thread.delay 0.02
    | Some (d, cache, j, gen) ->
      (* stopped when nobody wants this page at this scale any more *)
      let stop () = Mutex.protect shared.lock (fun () -> shared.generation <> gen || not (List.mem j shared.wanted)) in
      let cv = try Some (Render.page ~stop cache d j.page j.scale) with _ -> None in
      Mutex.protect shared.lock (fun () ->
          if shared.generation = gen && List.mem j shared.wanted then begin
            (* a page that fails is kept white: not tried again at this scale *)
            Hashtbl.replace shared.drawn j.page (j.scale, match cv with Some cv -> to_gfx cv | None -> Gfx.create 1 1);
            shared.wanted <- List.filter (fun x -> x <> j) shared.wanted
          end)
  done

(* ---- without a window: for Ariadne (its PDF viewer) ----

     pdf --info FILE                    what the file is: a line each,
                                        fields split by tabs:
       title TEXT
       page W H                         each page's size, in points (turned)
       link PAGE X Y W H uri URL        a link, its rectangle in points from
       link PAGE X Y W H page N TOP     the page's top left; N from 1, TOP
                                        the place on it (points, -1: none)
     pdf --render FILE PAGE SCALE OUT   page PAGE (from 1) drawn at SCALE
                                        pixels a point, as a BMP file OUT

   Exit code 0, else 1 (the reason on the standard error). *)

let clean s = String.map (fun c -> if c = '\t' || c = '\n' || c = '\r' then ' ' else c) s

let info path =
  let d = Doc.of_string (In_channel.with_open_bin path In_channel.input_all) in
  let b = Buffer.create 1024 in
  (match Doc.title d with Some t -> Printf.bprintf b "title\t%s\n" (clean t) | None -> ());
  Array.iter (fun p -> let w, h = Doc.size p in Printf.bprintf b "page\t%g\t%g\n" w h) d.Doc.pages;
  Array.iteri (fun i p ->
      let m = Render.page_matrix p 1. in
      List.iter (fun ((x0, y0, x1, y1), target) ->
          let ax, ay = Path.apply m x0 y0 and bx, by = Path.apply m x1 y1 in
          let x = Float.min ax bx and y = Float.min ay by
          and w = Float.abs (bx -. ax) and h = Float.abs (by -. ay) in
          match target with
          | Doc.Uri u -> Printf.bprintf b "link\t%d\t%g\t%g\t%g\t%g\turi\t%s\n" (i + 1) x y w h (clean u)
          | Doc.Internal (j, top) ->
            let top = match top with
              | Some t when j < Array.length d.Doc.pages ->
                let (_, _, _, y1) = d.Doc.pages.(j).Doc.crop in Float.max 0. (y1 -. t)
              | _ -> -1. in
            Printf.bprintf b "link\t%d\t%g\t%g\t%g\t%g\tpage\t%d\t%g\n" (i + 1) x y w h (j + 1) top)
        (try Doc.links d i with _ -> [])) d.Doc.pages;
  print_string (Buffer.contents b)

(* a canvas as a BMP file: 24 bits, rows from the bottom, each padded to 4 bytes *)
let bmp (cv : Raster.canvas) =
  let w = cv.Raster.w and h = cv.Raster.h in
  let row = (3 * w + 3) land (lnot 3) in
  let size = 54 + row * h in
  let b = Bytes.make size '\000' in
  let u16 o v = Bytes.set_uint16_le b o v and u32 o v = Bytes.set_int32_le b o (Int32.of_int v) in
  Bytes.set b 0 'B'; Bytes.set b 1 'M';
  u32 2 size; u32 10 54; u32 14 40; u32 18 w; u32 22 h; u16 26 1; u16 28 24; u32 34 (row * h);
  u32 38 2835; u32 42 2835;
  for y = 0 to h - 1 do
    let o = 54 + (h - 1 - y) * row in
    for x = 0 to w - 1 do
      let c = Array.unsafe_get cv.Raster.px (y * w + x) in
      Bytes.unsafe_set b (o + 3 * x) (Char.unsafe_chr (c land 0xFF));
      Bytes.unsafe_set b (o + 3 * x + 1) (Char.unsafe_chr ((c lsr 8) land 0xFF));
      Bytes.unsafe_set b (o + 3 * x + 2) (Char.unsafe_chr ((c lsr 16) land 0xFF))
    done
  done;
  b

let render path page scale out =
  let d = Doc.of_string (In_channel.with_open_bin path In_channel.input_all) in
  if page < 1 || page > Array.length d.Doc.pages then failwith (Printf.sprintf "no page %d" page);
  let cv = Render.page (Render.new_cache ()) d (page - 1) scale in
  let tmp = out ^ ".new" in
  Out_channel.with_open_bin tmp (fun oc -> Out_channel.output_bytes oc (bmp cv));
  Sys.rename tmp out

let () =
  let fail m = prerr_endline ("pdf: " ^ m); exit 1 in
  let guard f = try f (); exit 0 with
    | Pdffile.Damaged m -> fail m
    | Sys_error m | Failure m -> fail m
    | e -> fail (Printexc.to_string e) in
  match List.tl (Array.to_list Sys.argv) with
  | [ "--info"; f ] -> guard (fun () -> info f)
  | [ "--render"; f; p; s; out ] ->
    (match int_of_string_opt p, float_of_string_opt s with
     | Some p, Some s when s > 0. && s <= 8. -> guard (fun () -> render f p s out)
     | _ -> fail "--render FILE PAGE SCALE OUT")
  | ("--info" | "--render") :: _ -> fail "--info FILE, or --render FILE PAGE SCALE OUT"
  | _ -> ()

(* ---- the reader ---- *)

type fit = Width | Whole | Zoom

type state = {
  mutable doc : Doc.t option;
  mutable path : string option;
  mutable error : string;
  mutable scale : float;               (* pixels a point *)
  mutable fit : fit;
  mutable top : float;                 (* the view's top, in points from the first page's top *)
  mutable left : int;                  (* the view's left in pixels, when a page is wider *)
  mutable drag : (int * int * float * int) option;
  mutable picker_asked : bool;
  mutable ask_page : string option;    (* G: the number being typed *)
  mutable message : string;
  mutable last_w : int;
}

let pages st = match st.doc with Some d -> d.Doc.pages | None -> [||]

(* each page's top, in points, and the whole height *)
let layout st =
  let ps = pages st in
  let tops = Array.make (Array.length ps) 0. in
  let y = ref 0. in
  Array.iteri (fun i p -> tops.(i) <- !y; let _, h = Doc.size p in y := !y +. h +. float gap /. st.scale) ps;
  (tops, !y)

let load st path page =
  st.path <- Some path; st.error <- ""; st.top <- 0.; st.left <- 0; st.fit <- Width; st.message <- "";
  (match Doc.of_string (In_channel.with_open_bin path In_channel.input_all) with
   | d when Array.length d.Doc.pages > 0 -> st.doc <- Some d
   | _ -> st.doc <- None; st.error <- Filename.basename path ^ ": no pages"
   | exception Pdffile.Damaged m -> st.doc <- None; st.error <- Filename.basename path ^ ": " ^ m
   | exception Sys_error m -> st.doc <- None; st.error <- m
   | exception e -> st.doc <- None; st.error <- Filename.basename path ^ ": " ^ Printexc.to_string e);
  Mutex.protect shared.lock (fun () ->
      shared.generation <- shared.generation + 1;
      shared.wanted <- [];
      Hashtbl.reset shared.drawn;
      shared.work_doc <- Option.map (fun d -> (d, Render.new_cache ())) st.doc);
  if page > 0 then st.top <- (let tops, _ = layout st in if page - 1 < Array.length tops then tops.(page - 1) else 0.)

let page_at st y =
  let tops, _ = layout st in
  let n = Array.length tops in
  let rec go i = if i + 1 < n && tops.(i + 1) <= y then go (i + 1) else i in
  if n = 0 then 0 else go 0

let go_page st i =
  let tops, _ = layout st in
  if i >= 0 && i < Array.length tops then st.top <- tops.(i)

let () =
  ignore (Thread.create worker ());
  let st = { doc = None; path = None; error = ""; scale = 1.; fit = Width; top = 0.; left = 0; drag = None;
             picker_asked = false; ask_page = None; message = ""; last_w = 0 } in
  (match List.tl (Array.to_list Sys.argv) with
   | f :: p :: _ -> load st f (Option.value (int_of_string_opt p) ~default:1)
   | [ f ] -> load st f 1
   | [] -> ());
  let title = match st.doc with
    | Some d -> (match Doc.title d with Some t -> t | None -> Option.fold ~none:"PDF" ~some:Filename.basename st.path)
    | None -> "PDF" in
  Gui.run ~scale:false ~title ~tick:0.1 ~resizable:(400, 300) 900 700 st (fun ui st ->
      let width = Gui.width ui and height = Gui.height ui in
      let g = ui.Gui.g in
      let view_h = height - bar in
      Gfx.fill g 0 bar width view_h back;
      let open_picker () =
        Gui.open_file_picker ~title:"A PDF document"
          ?dir:(match st.path with Some p -> Some p | None -> Some home)
          ~filter:(fun n -> Filename.check_suffix (String.lowercase_ascii n) ".pdf") 1 in
      if st.path = None && not st.picker_asked then begin st.picker_asked <- true; open_picker () end;
      let ps = pages st in
      let n = Array.length ps in
      (* the scale: the widest page fits, or a whole page *)
      let widest = Array.fold_left (fun a p -> Float.max a (fst (Doc.size p))) 1. ps in
      (match st.fit, ps with
       | Width, _ when n > 0 -> st.scale <- Float.max 0.1 (float (width - 2 * gap - sbw) /. widest)
       | Whole, _ when n > 0 ->
         let i = page_at st st.top in
         let w, h = Doc.size ps.(i) in
         st.scale <- Float.max 0.1 (Float.min (float (width - 2 * gap - sbw) /. w) (float (view_h - 2 * gap) /. h))
       | _ -> ());
      let tops, total = layout st in
      let view_pts = float view_h /. st.scale in
      st.top <- Float.max 0. (Float.min st.top (Float.max 0. (total -. view_pts)));
      (* the pages in view, and what the thread is to draw *)
      let visible = ref [] in
      Array.iteri (fun i p ->
          let _, h = Doc.size p in
          if tops.(i) +. h >= st.top && tops.(i) <= st.top +. view_pts then visible := i :: !visible) ps;
      let visible = List.rev !visible in
      let around = match visible with
        | [] -> []
        | l -> let lo = List.hd l and hi = List.nth l (List.length l - 1) in
          List.filter (fun i -> i >= 0 && i < n && not (List.mem i l)) [ hi + 1; lo - 1; hi + 2 ] in
      let scale = st.scale in
      Mutex.protect shared.lock (fun () ->
          (* the pages not drawn yet at this scale *)
          let missing page = match Hashtbl.find_opt shared.drawn page with Some (s, _) -> s <> scale | None -> true in
          shared.wanted <- List.map (fun page -> { page; scale }) (List.filter missing (visible @ around));
          (* the pages far away let go *)
          let keep = visible @ around in
          let far = Hashtbl.fold (fun k _ acc -> if List.mem k keep then acc else k :: acc) shared.drawn [] in
          if Hashtbl.length shared.drawn > 8 then List.iter (Hashtbl.remove shared.drawn) far);
      let busy = Mutex.protect shared.lock (fun () -> shared.wanted <> []) in
      Gui.settled := not busy;
      (* drawing them *)
      let content_w = int_of_float (widest *. st.scale) + 2 * gap in
      let maxleft = max 0 (content_w - (width - sbw)) in
      st.left <- max 0 (min st.left maxleft);
      let link_rects = ref [] in
      Gfx.with_clip 0 bar (width - sbw) view_h (fun () ->
          List.iter (fun i ->
              let pw, ph = Doc.size ps.(i) in
              let w = int_of_float (Float.ceil (pw *. st.scale)) and h = int_of_float (Float.ceil (ph *. st.scale)) in
              let x = max gap ((width - sbw - w) / 2) - st.left in
              let y = bar + int_of_float ((tops.(i) -. st.top) *. st.scale) in
              let drawn = Mutex.protect shared.lock (fun () -> Hashtbl.find_opt shared.drawn i) in
              (match drawn with
               | Some (s, pix) ->
                 if s = st.scale then begin
                   if pix.Gfx.width < w || pix.Gfx.height < h then Gfx.fill g x y w h 0xFFFFFF;
                   Gfx.blit pix 0 0 g x y (min w pix.Gfx.width) (min h pix.Gfx.height)
                 end
                 else begin
                   (* drawn at another scale: white until the new one comes *)
                   Gfx.fill g x y w h 0xFFFFFF
                 end
               | None -> Gfx.fill g x y w h 0xFFFFFF);
              (* the links, in the window's coordinates *)
              (match st.doc with
               | Some d ->
                 let p = ps.(i) in
                 let m = Render.page_matrix p st.scale in
                 List.iter (fun ((x0, y0, x1, y1), target) ->
                     let ax, ay = Path.apply m x0 y0 and bx, by = Path.apply m x1 y1 in
                     let rx = x + int_of_float (Float.min ax bx) and ry = y + int_of_float (Float.min ay by) in
                     let rw = int_of_float (Float.abs (bx -. ax)) and rh = int_of_float (Float.abs (by -. ay)) in
                     link_rects := ((rx, ry, rw, rh), target) :: !link_rects) (try Doc.links d i with _ -> [])
               | None -> ())) visible);
      (* the scroll bar *)
      let total_px = max 1 (int_of_float (total *. st.scale)) in
      let bx = width - sbw in
      Gfx.fill g bx bar sbw view_h 0x3A3D40;
      if total_px > view_h then begin
        let th = max 24 (view_h * view_h / total_px) in
        let ty = bar + int_of_float (float (view_h - th) *. (st.top *. st.scale) /. float (max 1 (total_px - view_h))) in
        Gfx.fill g (bx + 2) ty (sbw - 4) th 0xB0B4B8;
        (* pressed on the bar: the thumb's middle goes there *)
        if ui.Gui.buttons land 1 <> 0 && Gui.hovered ui bx bar sbw view_h then begin
          let frac = float (ui.Gui.my - bar - th / 2) /. float (max 1 (view_h - th)) in
          st.top <- Float.max 0. (Float.min 1. frac) *. float (total_px - view_h) /. st.scale
        end
      end;
      if n = 0 then begin
        let msg = if st.error <> "" then st.error else "No document: O opens one" in
        ignore (Gfx.text g 20 (bar + 20) msg (if st.error <> "" then 0xFF8A80 else 0xFFFFFF))
      end;
      (* the bar *)
      Gfx.fill g 0 0 width bar Gui.panel_colour;
      if Gui.button ui 6 4 60 "Open" then open_picker ();
      let cur = page_at st (st.top +. 1.) in
      if Gui.button ui 72 4 32 "<" then go_page st (cur - 1);
      if Gui.button ui 108 4 32 ">" then go_page st (cur + 1);
      if Gui.button ui 150 4 32 "-" then (st.fit <- Zoom; st.scale <- Float.max 0.1 (st.scale /. 1.25));
      if Gui.button ui 186 4 32 "+" then (st.fit <- Zoom; st.scale <- Float.min 8. (st.scale *. 1.25));
      if Gui.button ui 222 4 60 "Width" then st.fit <- Width;
      if Gui.button ui 286 4 60 "Page" then st.fit <- Whole;
      let info = match st.ask_page with
        | Some s -> Printf.sprintf "Go to page: %s_" s
        | None ->
          if n = 0 then ""
          else Printf.sprintf "%d / %d   %d%%%s%s" (cur + 1) n (int_of_float (st.scale *. 100. +. 0.5))
              (if busy then "   drawing..." else "") (if st.message <> "" then "   " ^ st.message else "") in
      ignore (Gfx.text ~max:((width - 360) / Gfx.char_w) g 356 9 info Gui.foreground);
      (* links: a click on one *)
      if ui.Gui.clicked && st.drag = None then begin
        let mx = ui.Gui.mx and my = ui.Gui.my in
        match List.find_opt (fun ((x, y, w, h), _) -> mx >= x && mx < x + w && my >= y && my < y + h) !link_rects with
        | Some (_, Doc.Internal (i, top)) ->
          go_page st i;
          (match top with
           | Some t -> let _, ph = Doc.size ps.(i) in
             let (_, y0, _, _) = ps.(i).Doc.crop in
             st.top <- tops.(i) +. Float.max 0. (ph -. (t -. y0))
           | None -> ())
        | Some (_, Doc.Uri u) -> st.message <- u
        | None -> ()
      end;
      (* dragging moves the pages *)
      let pressed = ui.Gui.buttons land 1 <> 0 && Gui.hovered ui 0 bar (width - sbw) view_h
                    && (st.drag <> None || Gui.hovered ui 0 bar (width - sbw) view_h) in
      (match pressed, st.drag with
       | true, None -> st.drag <- Some (ui.Gui.mx, ui.Gui.my, st.top, st.left)
       | true, Some (mx, my, top, left) ->
         st.top <- top -. float (ui.Gui.my - my) /. st.scale; st.left <- left - (ui.Gui.mx - mx)
       | false, Some (mx, my, _, _) when abs (ui.Gui.mx - mx) + abs (ui.Gui.my - my) > 3 -> st.drag <- None
       | false, _ -> st.drag <- None);
      let screen = float (view_h - 40) /. st.scale in
      List.iter (fun k ->
          match st.ask_page with
          | Some s ->
            (match k with
             | "\r" | "\n" -> (match int_of_string_opt s with Some p -> go_page st (p - 1) | None -> ()); st.ask_page <- None
             | "\027" -> st.ask_page <- None
             | "\127" | "\b" -> st.ask_page <- Some (if s = "" then "" else String.sub s 0 (String.length s - 1))
             | k when String.length k = 1 && k.[0] >= '0' && k.[0] <= '9' -> st.ask_page <- Some (s ^ k)
             | _ -> ())
          | None ->
            match k with
            | "q" | "Q" -> raise Gui.Quit
            | "o" | "O" -> open_picker ()
            | "+" | "=" -> st.fit <- Zoom; st.scale <- Float.min 8. (st.scale *. 1.25)
            | "-" -> st.fit <- Zoom; st.scale <- Float.max 0.1 (st.scale /. 1.25)
            | "w" | "W" | "0" -> st.fit <- Width
            | "f" | "F" -> st.fit <- Whole
            | "g" | "G" -> st.ask_page <- Some ""
            | "n" | "N" -> go_page st (cur + 1)
            | "p" | "P" -> go_page st (cur - 1)
            | "\027[A" -> st.top <- st.top -. 40. /. st.scale
            | "\027[B" -> st.top <- st.top +. 40. /. st.scale
            | "\027[D" -> st.left <- st.left - 40
            | "\027[C" -> st.left <- st.left + 40
            | "\027[6~" | " " -> st.top <- st.top +. screen
            | "\027[5~" -> st.top <- st.top -. screen
            | "\027[H" | "\027[1~" -> st.top <- 0.
            | "\027[F" | "\027[4~" -> st.top <- total
            | _ -> ()) ui.Gui.keys;
      if ui.Gui.wheel <> 0 then st.top <- st.top +. float (60 * ui.Gui.wheel) /. st.scale;
      (match Gui.file_picker ui 1 with
       | Some (Gui.Picked p) -> load st p 1
       | Some Gui.Cancelled | None -> ());
      st.last_w <- width;
      st)
