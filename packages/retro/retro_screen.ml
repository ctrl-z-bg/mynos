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
  mutable hidden : bool;
}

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
  (match t.overlay with
   | Some (o, k) when Some k <> want -> (try Display.layer_drop o with _ -> ()); t.overlay <- None
   | _ -> ());
  match t.overlay, want with
  | None, Some k ->
    (match Display.layer ~count:1 ~alpha:true t.win ~x:t.x ~y:t.y ~w:(if t.hidden then 0 else t.dw)
             ~h:(if t.hidden then 0 else t.dh) ~bw:t.dw ~bh:t.dh with
     | Some o ->
       mask o.Display.layer_buffers.(0) ~w:t.w ~h:t.h ~dw:t.dw ~dh:t.dh k;
       Display.layer_show o 0 ~ox:0 ~oy:0 ~w:t.dw ~h:t.dh ();
       t.overlay <- Some (o, k)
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
      let t = { layer = l; w; h; next = 0; win; x; y; dw; dh; overlay = None; hidden = false } in
      set_overlay t video; Some t
    | exception _ -> (try Display.layer_drop l with _ -> ()); None

(* the look set again (the settings changed) *)
let restyle t video = (try style t.layer ~w:t.w ~h:t.h video with _ -> ()); set_overlay t video

(* hidden (a menu drawn in the window, under the layers), or shown again *)
let hide t hidden =
  t.hidden <- hidden;
  let place l = try
      if hidden then Display.layer_place l ~x:0 ~y:0 ~w:0 ~h:0
      else Display.layer_place l ~x:t.x ~y:t.y ~w:t.dw ~h:t.dh
    with _ -> () in
  place t.layer; Option.iter (fun (o, _) -> place o) t.overlay

(* the buffer the next frame is drawn in: w x h, its pixel (x, y) at
   y * stride + x of its pixels *)
let buffer t = t.layer.Display.layer_buffers.(t.next)

(* the frame drawn shown; the other buffer the next one's *)
let show t =
  Display.layer_show t.layer t.next ~ox:0 ~oy:0 ~w:t.w ~h:t.h ();
  t.next <- 1 - t.next

let drop t =
  Option.iter (fun (o, _) -> try Display.layer_drop o with _ -> ()) t.overlay;
  try Display.layer_drop t.layer with _ -> ()
