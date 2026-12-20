(* Retro_screen: an emulated machine's screen as a scaled layer of its
   window (display/1's layer and layer_view: mynos-irm1). The emulator
   draws each frame at the machine's own size; the display enlarges it,
   the nearest pixel (crisp): the Pis' HVS for nothing, elsewhere
   displayd. Two buffers in turn: show returns once the other is free
   (the display's pace). Where the system has no layers (a package linked
   for 2.0's primitives: Display.shared_recv None; a remote display),
   none: the emulator draws its window as before.

   ~video (mynos-zkyj): its look by Retro_video's settings (a television's
   scanlines, a handheld's grid), by the display's scaling kernels
   (display/1's layer_kernel); set again with restyle. A display without
   kernels: crisp. *)

type t = { layer : Display.layer; w : int; h : int; mutable next : int }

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
    | () -> Some { layer = l; w; h; next = 0 }
    | exception _ -> (try Display.layer_drop l with _ -> ()); None

(* the look set again (the settings changed) *)
let restyle t video = try style t.layer ~w:t.w ~h:t.h video with _ -> ()

(* the buffer the next frame is drawn in: w x h, its pixel (x, y) at
   y * stride + x of its pixels *)
let buffer t = t.layer.Display.layer_buffers.(t.next)

(* the frame drawn shown; the other buffer the next one's *)
let show t =
  Display.layer_show t.layer t.next ~ox:0 ~oy:0 ~w:t.w ~h:t.h ();
  t.next <- 1 - t.next

let drop t = try Display.layer_drop t.layer with _ -> ()
