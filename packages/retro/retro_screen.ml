(* Retro_screen: an emulated machine's screen as a scaled layer of its
   window (display/1's layer and layer_view: mynos-irm1). The emulator
   draws each frame at the machine's own size; the display enlarges it,
   the nearest pixel (crisp): the Pis' HVS for nothing, elsewhere
   displayd. Two buffers in turn: show returns once the other is free
   (the display's pace). Where the system has no layers (a package linked
   for 2.0's primitives: Display.shared_recv None; a remote display),
   none: the emulator draws its window as before.

   ~video (mynos-zkyj): its look by Retro_video's settings: the display's
   scaling kernels (display/1's layer_kernel), and a layer over the
   picture (scanlines, a grid: transparent but for dark rows and columns,
   composed by the display, a Pi 5's controller for nothing); set again
   with restyle, hidden with hide. A display without them: crisp. *)

type t = {
  layer : Display.layer; w : int; h : int; mutable next : int;
  win : Display.window; x : int; y : int; dw : int; dh : int;
  mutable overlay : (Display.layer * [ `Scanlines of float | `Grid of float ]) option;
  mutable glow : (Display.layer * int) option;     (* the glow's layer, the buffer it draws next *)
  mutable hidden : bool;
}

(* a colour's glow: itself, opaque as it is bright (none under 55% of its
   brightest channel, 85% at full); a few colours a machine, so cached *)
let gkeys = Array.make 256 (-1) and gvals = Array.make 256 0l
let glow_px rgb =
  let i = ((rgb * 0x2545F491) lsr 16) land 255 in      (* (a 30-bit multiplier: 32-bit OCaml too) *)
  if gkeys.(i) = rgb then gvals.(i)
  else begin
    let l = float (max ((rgb lsr 16) land 255) (max ((rgb lsr 8) land 255) (rgb land 255))) /. 255. in
    let a = if l < 0.55 then 0. else Float.min 0.85 ((l -. 0.55) /. 0.45 *. 0.85) in
    let v = Int32.logor (Int32.shift_left (Int32.of_int (int_of_float (255. *. a))) 24)
        (Int32.of_int (rgb land 0xFFFFFF)) in
    gkeys.(i) <- rgb; gvals.(i) <- v; v
  end

(* the overlay's pixels: black, the darkness its alpha, between the
   picture's lines (scanlines: the last row of each line's, the last two
   of each from 5 rows a line, the one before the last a little at 4) or
   between its pixels too (a grid: the last row and column of each) *)
let mask (g : Gfx.t) ~w ~h ~dw ~dh kind =
  let px = g.Gfx.pixels and stride = g.Gfx.stride in
  let a d = Int32.shift_left (Int32.of_int (int_of_float (255. *. d))) 24 in
  let last_row y = y = dh - 1 || (y + 1) * h / dh <> y * h / dh in
  let last_col x = x = dw - 1 || (x + 1) * w / dw <> x * w / dw in
  let rows = max 1 (dh / h) in
  for y = 0 to dh - 1 do
    let phase = y - (y * h / dh) * dh / h in
    let row = match kind with
      | `Scanlines d ->
        if last_row y then d
        else if rows >= 5 && phase = rows - 2 then d
        else if rows = 4 && phase = 2 then d /. 3.
        else 0.
      | `Grid d -> if last_row y then d else 0. in
    for x = 0 to dw - 1 do
      let d = match kind with `Grid d when last_col x -> d | _ -> row in
      Bigarray.Array1.unsafe_set px (y * stride + x) (if d > 0. then a d else 0l)
    done
  done

(* the overlay as the settings want it: made, drawn again, or dropped *)
let set_overlay t video =
  let want = match Retro_video.overlay video with
    | `None -> None | `Scanlines d -> Some (`Scanlines d) | `Grid d -> Some (`Grid d) in
  let changed = ref false in
  (match t.overlay with
   | Some (o, k) when Some k <> want ->
     (try Display.layer_drop o with _ -> ()); t.overlay <- None; changed := true
   | _ -> ());
  (match t.overlay, want with
   | None, Some k ->
     (match Display.layer ~count:1 ~alpha:true t.win ~x:t.x ~y:t.y ~w:(if t.hidden then 0 else t.dw)
              ~h:(if t.hidden then 0 else t.dh) ~bw:t.dw ~bh:t.dh with
      | Some o ->
        mask o.Display.layer_buffers.(0) ~w:t.w ~h:t.h ~dw:t.dw ~dh:t.dh k;
        Display.layer_show o 0 ~ox:0 ~oy:0 ~w:t.dw ~h:t.dh ();
        t.overlay <- Some (o, k); changed := true
      | None -> ()
      | exception _ -> ())
   | _ -> ());
  !changed

(* the glow's layer (Retro_video.glow): over the rest, the picture's size,
   smoothed by the display; its copy drawn at each show *)
let drop_glow t =
  Option.iter (fun (g, _) -> try Display.layer_drop g with _ -> ()) t.glow; t.glow <- None
let set_glow t video =
  match t.glow, Retro_video.glow video with
  | Some _, false -> drop_glow t
  | None, true ->
    (match Display.layer ~count:2 ~alpha:true t.win ~x:t.x ~y:t.y ~w:(if t.hidden then 0 else t.dw)
             ~h:(if t.hidden then 0 else t.dh) ~bw:t.w ~bh:t.h with
     | Some g -> (try Display.layer_view ~smooth:true g ~w:t.w ~h:t.h; t.glow <- Some (g, 0)
                  with _ -> (try Display.layer_drop g with _ -> ()))
     | None -> ()
     | exception _ -> ())
  | _ -> ()

(* the layer's look: its view, then the kernels the settings give (an
   error from them, a display without kernels: the nearest pixel) *)
let style l ~w ~h video =
  Display.layer_view l ~w ~h;
  match Retro_video.kernels video with
  | across, down ->
    (try
       Option.iter (Display.layer_kernel l ~axis:`Across) across;
       Option.iter (Display.layer_kernel l ~axis:`Down) down
     with _ -> (try Display.layer_view l ~w ~h with _ -> ()))

(* the machine's w x h screen shown at (x, y) of the window, dw x dh,
   its look the settings'; None: no layers here *)
let create ?(video = Retro_video.default Retro_video.Crisp) (win : Display.window) ~x ~y ~w ~h ~dw ~dh =
  match Display.layer ~count:2 win ~x ~y ~w:dw ~h:dh ~bw:w ~bh:h with
  | exception _ -> None
  | None -> None
  | Some l ->
    match style l ~w ~h video with
    | () ->
      let t = { layer = l; w; h; next = 0; win; x; y; dw; dh; overlay = None; glow = None; hidden = false } in
      ignore (set_overlay t video); set_glow t video; Some t
    | exception _ -> (try Display.layer_drop l with _ -> ()); None

(* the look set again (the settings changed) *)
let restyle t video =
  (try style t.layer ~w:t.w ~h:t.h video with _ -> ());
  if set_overlay t video then drop_glow t;          (* (the glow over the overlay: made again after it) *)
  set_glow t video

(* hidden (a menu drawn in the window, under the layers), or shown again *)
let hide t hidden =
  t.hidden <- hidden;
  let place l = try
      if hidden then Display.layer_place l ~x:0 ~y:0 ~w:0 ~h:0
      else Display.layer_place l ~x:t.x ~y:t.y ~w:t.dw ~h:t.dh
    with _ -> () in
  place t.layer; Option.iter (fun (o, _) -> place o) t.overlay; Option.iter (fun (g, _) -> place g) t.glow

(* the buffer the next frame is drawn in: w x h, its pixel (x, y) at
   y * stride + x of its pixels *)
let buffer t = t.layer.Display.layer_buffers.(t.next)

(* the frame drawn shown; the other buffer the next one's. With the glow,
   its copy made from the frame, both shown at once (display/1's
   present: one wait for the display; separately where it has none) *)
let show t =
  match t.glow with
  | None ->
    Display.layer_show t.layer t.next ~ox:0 ~oy:0 ~w:t.w ~h:t.h ();
    t.next <- 1 - t.next
  | Some (g, k) ->
    let src = (buffer t).Gfx.pixels and ss = (buffer t).Gfx.stride in
    let dg = g.Display.layer_buffers.(k) in
    let dst = dg.Gfx.pixels and ds = dg.Gfx.stride in
    for y = 0 to t.h - 1 do
      let o = y * ss and d = y * ds in
      for x = 0 to t.w - 1 do
        Bigarray.Array1.unsafe_set dst (d + x)
          (glow_px (Int32.to_int (Bigarray.Array1.unsafe_get src (o + x)) land 0xFFFFFF))
      done
    done;
    (try
       Display.present t.win
         [ Display.Show_layer (t.layer, t.next, 0, 0, Some (0, 0, t.w, t.h));
           Display.Show_layer (g, k, 0, 0, Some (0, 0, t.w, t.h)) ]
     with _ ->
       Display.layer_show t.layer t.next ~ox:0 ~oy:0 ~w:t.w ~h:t.h ();
       Display.layer_show g k ~ox:0 ~oy:0 ~w:t.w ~h:t.h ());
    t.next <- 1 - t.next; t.glow <- Some (g, 1 - k)

let drop t =
  drop_glow t;
  Option.iter (fun (o, _) -> try Display.layer_drop o with _ -> ()) t.overlay;
  try Display.layer_drop t.layer with _ -> ()
