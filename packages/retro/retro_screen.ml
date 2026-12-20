(* Retro_screen: an emulated machine's screen as a scaled layer of its
   window (display/1's layer and layer_view: mynos-irm1). The emulator
   draws each frame at the machine's own size; the display enlarges it,
   the nearest pixel (crisp): the Pis' HVS for nothing, elsewhere
   displayd. Two buffers in turn: show returns once the other is free
   (the display's pace). Where the system has no layers (a package linked
   for 2.0's primitives: Display.shared_recv None; a remote display),
   none: the emulator draws its window as before.

   ~look (mynos-zkyj): the machine's own screen's, by the display's
   scaling kernels (display/1's layer_kernel). `Crt, a television's: down
   a Gaussian beam narrower than a line (sigma 0.3), its weights not adding
   up to one, so darker gaps between the lines (scanlines: 3 times down or
   more, at 2 both of a line's rows are as far from its middle); across a
   soft one, the beam's spot blurring its neighbours. `Lcd, a handheld's
   (the Game Boy's): a flat kernel a little narrower than a pixel, both
   ways, a faint grid between the pixels. A display without kernels, and
   `Crisp: the nearest pixel. *)

type t = { layer : Display.layer; w : int; h : int; mutable next : int }

(* (1.4 times: the gaps' light given back to the lines, the picture as
   bright as a crisp one; bright colours saturate and close the gaps,
   dark ones keep them: a tube's beam, wider the brighter) *)
let scanlines = Display.kernel (fun x -> 1.4 *. exp (-. x *. x /. 0.18))
let soft = Display.kernel (fun x -> 0.855 *. exp (-. x *. x /. 0.405))
let grid = Display.kernel (fun x ->
    let t = Float.min 1. (Float.max 0. ((x -. 0.25) /. 0.35)) in 1.1 *. (1. -. t *. t *. (3. -. 2. *. t)))

(* the machine's w x h screen shown at (x, y) of the window, dw x dh;
   None: no layers here *)
let create ?(look = `Crisp) (win : Display.window) ~x ~y ~w ~h ~dw ~dh =
  match Display.layer ~count:2 win ~x ~y ~w:dw ~h:dh ~bw:w ~bh:h with
  | exception _ -> None
  | None -> None
  | Some l ->
    match Display.layer_view l ~w ~h with
    | () ->
      (try
         match look with
         | `Crt -> Display.layer_kernel l ~axis:`Down scanlines; Display.layer_kernel l ~axis:`Across soft
         | `Lcd -> Display.layer_kernel l ~axis:`Down grid; Display.layer_kernel l ~axis:`Across grid
         | `Crisp -> ()
       with _ -> (try Display.layer_view l ~w ~h with _ -> ()));
      Some { layer = l; w; h; next = 0 }
    | exception _ -> (try Display.layer_drop l with _ -> ()); None

(* the buffer the next frame is drawn in: w x h, its pixel (x, y) at
   y * stride + x of its pixels *)
let buffer t = t.layer.Display.layer_buffers.(t.next)

(* the frame drawn shown; the other buffer the next one's *)
let show t =
  Display.layer_show t.layer t.next ~ox:0 ~oy:0 ~w:t.w ~h:t.h ();
  t.next <- 1 - t.next

let drop t = try Display.layer_drop t.layer with _ -> ()
