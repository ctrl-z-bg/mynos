(* viewer: display/1's viewers (mynos-c9g3.2), checked from inside. It
   starts the graphical session, opens a red window, and reads the screen
   as a viewer does (vncd, screenshot): the first changes is the whole
   screen, frame has the window's pixels, a damage comes back as a
   rectangle, the top bar says REMOTE; keys and the pointer injected reach
   the window; on the whole screen (fullscreen), no top bar but REMOTE
   still, the clicks to the window; the zoom (Ctrl-Alt-PgUp), its clicks,
   the whole screen zoomed to fit; a viewer without input may not inject. Then screenshot
   (from the RAM disk) writes /home/user/shot.png, and the session ends. Each
   check is a line "viewer: ok ..." or "viewer: FAIL ..." in the kernel's
   log, then "viewer: done N failed". *)

let fails = ref 0
let check name ok =
  if not ok then incr fails;
  Mynos.log (Printf.sprintf "viewer: %s %s\n" (if ok then "ok" else "FAIL") name)

let px s w x y =
  let i = 4 * (y * w + x) in
  Char.code s.[i] lor (Char.code s.[i + 1] lsl 8) lor (Char.code s.[i + 2] lsl 16)

let count s w h c =
  let n = ref 0 in
  for y = 0 to h - 1 do for x = 0 to w - 1 do if px s w x y = c then incr n done done;
  !n

let rec event_until ?(tries = 20) win f =
  if tries = 0 then None
  else match Display.next_event ~timeout:0.5 win with
    | e when f e -> Some e
    | _ -> event_until ~tries:(tries - 1) win f

let () =
  let d = Display.connect () in
  Display.call d Display.Start;
  let win = Display.window ~display:d ~title:"Viewer" 200 100 in
  Gfx.fill win.Display.pixels 0 0 200 100 0xFF0000;
  Display.damage win;
  Mynos.sleep 0.3;                       (* (a new window fades in where the display does it: 150 ms) *)
  Display.raw_keys win true;
  let v = Display.screen_open ~display:d ~input:true () in
  let c = Display.changes ~timeout:2. v in
  check "first changes: the whole screen"
    (c.Display.active && c.rects = [ (0, 0, c.width, c.height) ]);
  let w = c.width and h = c.height in
  let all = Display.frame v 0 0 w h in
  check "frame: the screen's size" (String.length all = 4 * w * h);
  check "frame: the window's red pixels" (count all w h 0xFF0000 >= 200 * 100);
  let bar = Display.frame v 0 0 w 24 in
  check "the top bar says REMOTE" (count bar w 24 0xB0452E > 100);
  Gfx.fill win.Display.pixels 10 10 20 20 0x00FF00;
  Display.damage ~x:10 ~y:10 ~w:20 ~h:20 win;
  let c2 = Display.changes ~timeout:2. v in
  check "changes: the damage comes back"
    (List.exists (fun (x, y, rw, rh) -> rw >= 20 && rh >= 20 && rw * rh < w * h / 4
                                        && x >= 0 && y >= 0) c2.rects);
  (* (the clock in the top bar is drawn again every second: that may come) *)
  let c3 = Display.changes ~timeout:0.3 v in
  check "changes: nothing more, in time (but the top bar's clock)"
    (List.for_all (fun (_, y, _, rh) -> y + rh <= 24) c3.rects);
  Display.inject_keys v "a";
  check "inject_keys: a key"
    (event_until win (function Display.Key "a" -> true | _ -> false) <> None);
  Display.inject_keys v "\027[97;1:3u";
  check "inject_keys: its release"
    (event_until win (function Display.Key_up "a" -> true | _ -> false) <> None);
  Display.inject_keys v "\027[>30k";
  check "inject_keys: a scan code"
    (event_until win (function Display.Scan 30 -> true | _ -> false) <> None);
  (* the window's content: where its red pixels are *)
  let rx = ref (-1) and ry = ref (-1) in
  for y = h - 1 downto 0 do for x = w - 1 downto 0 do
      if px all w x y = 0xFF0000 then (rx := x; ry := y) done done;
  Display.inject_pointer v (!rx + 100) (!ry + 50) 1;
  Display.inject_pointer v (!rx + 100) (!ry + 50) 0;
  check "inject_pointer: a click in the window"
    (event_until win (function Display.Mouse { buttons = 1; _ } -> true | _ -> false) <> None);
  (* the whole screen (fullscreen, mynos-pa14.6): a resize to the
     screen's size, the window's pixels up to the top (no top bar), the
     REMOTE warning still there in the top right corner, the pointer's
     clicks to the window; then its place back *)
  Display.fullscreen win true;
  check "fullscreen: a resize to the screen's size"
    (event_until win (function Display.Resize (rw, rh) -> rw = w && rh = h | _ -> false) <> None);
  let full = Display.resize win w h in
  Gfx.fill full.Display.pixels 0 0 w h 0x0000FF;
  Display.damage full;
  ignore (Display.changes ~timeout:1. v);
  let row = Display.frame v 0 30 w 1 in
  check "fullscreen: the window's pixels where the top bar was" (count row w 1 0x0000FF = w);
  let corner = Display.frame v (w - 80) 0 80 24 in
  check "fullscreen: REMOTE still shows" (count corner 80 24 0xB0452E > 100);
  Display.inject_pointer v 5 5 1;
  Display.inject_pointer v 5 5 0;
  check "fullscreen: a click to the window, at its own coordinates"
    (event_until full (function Display.Mouse { x = 5; y = 5; buttons = 1 } -> true | _ -> false) <> None);
  Display.fullscreen full false;
  check "fullscreen off: a resize back"
    (event_until full (function Display.Resize (200, 100) -> true | _ -> false) <> None);
  let win = Display.resize full 200 100 in
  Gfx.fill win.Display.pixels 0 0 200 100 0xFF0000;
  Display.damage win;
  (* the zoom (mynos-1jx1, in quarters mynos-69ff.4): Ctrl-Alt-PgUp makes
     the window a quarter larger, the fourth time each of its pixels 2 x 2
     on the screen, the program unaware (no resize); a click there reaches
     it at its own coordinates, at 1¼ and halved. The whole screen,
     entered zoomed: no resize, the largest whole factor that fits, in
     the middle, the clicks there at the window's coordinates. Then
     Ctrl-Alt-PgDn, four times: 1 x 1 again *)
  let screen () = ignore (Display.changes ~timeout:1. v); Display.frame v 0 0 w h in
  let first_red s =
    let r = ref None in
    for y = h - 1 downto 0 do for x = w - 1 downto 0 do
        if px s w x y = 0xFF0000 then r := Some (x, y) done done;
    !r in
  let before = count (screen ()) w h 0xFF0000 in
  Display.inject_keys v "\027[5;7~";
  let s1 = screen () in
  let n = count s1 w h 0xFF0000 in
  check "zoom: Ctrl-Alt-PgUp, the window a quarter larger" (n >= 250 * 125 && n < 300 * 150);
  (match first_red s1 with
   | Some (zx, zy) ->
     Display.inject_pointer v (zx + 101) (zy + 51) 1;
     Display.inject_pointer v (zx + 101) (zy + 51) 0;
     check "zoom: a click at the window's coordinates, at 1¼"
       (event_until win (function Display.Mouse { x = 80; y = 40; buttons = 1 } -> true | _ -> false) <> None)
   | None -> check "zoom: a click at the window's coordinates, at 1¼" false);
  for _ = 1 to 3 do Display.inject_keys v "\027[5;7~" done;
  Display.inject_pointer v 5 5 0;              (* (off the window: it hides some of its pixels) *)
  let s2 = screen () in
  check "zoom: Ctrl-Alt-PgUp four times, the window's pixels 2 x 2"
    (before >= 200 * 100 && before < 2 * 200 * 100 && count s2 w h 0xFF0000 >= 4 * 200 * 100);
  check "zoom: the program is not told (no resize)"
    (event_until ~tries:3 win (function Display.Resize _ -> true | _ -> false) = None);
  (match first_red s2 with
   | Some (zx, zy) ->
     Display.inject_pointer v (zx + 2 * 30 + 1) (zy + 2 * 20 + 1) 1;
     Display.inject_pointer v (zx + 2 * 30 + 1) (zy + 2 * 20 + 1) 0;
     check "zoom: a click at the window's coordinates, halved"
       (event_until win (function Display.Mouse { x = 30; y = 20; buttons = 1 } -> true | _ -> false) <> None)
   | None -> check "zoom: a click at the window's coordinates, halved" false);
  Display.fullscreen win true;
  check "zoom, the whole screen: no resize"
    (event_until ~tries:3 win (function Display.Resize _ -> true | _ -> false) = None);
  let k = min (w / 200) (h / 100) in
  let s3 = screen () in
  check (Printf.sprintf "zoom, the whole screen: %d x %d, the largest that fits" k k)
    (count s3 w h 0xFF0000 >= 200 * 100 * k * k);
  let ox = (w - 200 * k) / 2 and oy = (h - 100 * k) / 2 in
  Display.inject_pointer v (ox + k * 50 + 1) (oy + k * 40 + 1) 1;
  Display.inject_pointer v (ox + k * 50 + 1) (oy + k * 40 + 1) 0;
  check "zoom, the whole screen: a click at the window's coordinates"
    (event_until win (function Display.Mouse { x = 50; y = 40; buttons = 1 } -> true | _ -> false) <> None);
  Display.fullscreen win false;
  check "zoom, the whole screen left: no resize"
    (event_until ~tries:3 win (function Display.Resize _ -> true | _ -> false) = None);
  for _ = 1 to 4 do Display.inject_keys v "\027[6;7~" done;
  let n = count (screen ()) w h 0xFF0000 in
  check "zoom: Ctrl-Alt-PgDn, 1 x 1 again" (n >= 200 * 100 && n < 2 * 200 * 100);
  (* display/1's buffers and layers (mynos-vpe1, mynos-irm1): a window
     drawn in displayd's buffers, shown in turn; a layer over it, its
     buffer taller than its rectangle: shown, scrolled (its offset), moved;
     a layer of its pixels' alpha blended; a layer dropped *)
  let recv = match !Display.shared_recv with Some r -> r | None -> failwith "this runtime has no caml_gfx_recv_shared" in
  let first_of sc c =
    let r = ref None in
    for y = h - 1 downto 0 do for x = w - 1 downto 0 do
        if px sc w x y = c then r := Some (x, y) done done;
    !r in
  let look c = count (screen ()) w h c in
  let lw = Display.window ~display:d ~title:"Layers" 200 100 in
  (match Display.buffers ~recv lw with
   | None -> check "buffers: given" false
   | Some b ->
     check "buffers: two, rows padded to 64 bytes"
       (Array.length b = 2 && b.(0).Gfx.stride mod 16 = 0 && b.(0).Gfx.stride >= 200);
     Gfx.fill b.(0) 0 0 200 100 0x0000FF;
     Display.show lw 0 ~x:0 ~y:0 ~w:200 ~h:100;
     Mynos.sleep 0.3;                    (* (its fade-in) *)
     check "show: buffer 0 on the screen" (look 0x0000FF >= 200 * 100);
     Gfx.fill b.(1) 0 0 200 100 0x00FFFF;
     Display.show lw 1 ~x:0 ~y:0 ~w:200 ~h:100;
     check "show: buffer 1 instead" (look 0x00FFFF >= 200 * 100 && look 0x0000FF = 0);
     match Display.layer ~recv lw ~x:20 ~y:20 ~w:50 ~h:40 ~bw:50 ~bh:120 with
     | None -> check "layer: made" false
     | Some l ->
       let lb = l.Display.layer_buffers.(0) in
       Gfx.fill lb 0 0 50 40 0xFF00FF;
       Gfx.fill lb 0 40 50 80 0xFFFF00;
       check "layer: not shown before layer_show" (look 0xFF00FF = 0);
       Display.layer_show l 0 ~ox:0 ~oy:0 ~w:50 ~h:120 ();
       let m = look 0xFF00FF in
       check "layer_show: its rectangle over the window" (m >= 50 * 40 && m < 2 * 50 * 40 && look 0xFFFF00 = 0);
       Display.layer_show l 0 ~ox:0 ~oy:60 ();
       let y = look 0xFFFF00 in
       check "layer_show: scrolled by its offset alone" (look 0xFF00FF = 0 && y >= 50 * 40 && y < 2 * 50 * 40);
       Display.layer_place l ~x:100 ~y:20 ~w:50 ~h:40;
       check "layer_place: moved, the window's pixels where it was"
         (look 0xFFFF00 = y && look 0x00FFFF = 200 * 100 - y);
       (match Display.layer ~recv ~count:1 ~alpha:true lw ~x:0 ~y:0 ~w:10 ~h:10 ~bw:10 ~bh:10 with
        | None -> check "layer: alpha, made" false
        | Some a ->
          (* (as an Int32: alpha 0x80 is no int of 31 bits, i386's) *)
          let g = a.Display.layer_buffers.(0) in
          for yy = 0 to 4 do for xx = 0 to 9 do
              Bigarray.Array1.set g.Gfx.pixels (Gfx.index g xx yy) 0x80FFFFFFl done done;
          Display.layer_show a 0 ~ox:0 ~oy:0 ~w:10 ~h:10 ();
          check "layer: its pixels' alpha, blended; transparent ones not seen"
            (look 0x80FFFF >= 50 && look 0x80FFFF < 100 && look 0x00FFFF = 200 * 100 - y - look 0x80FFFF);
          Display.layer_drop a);
       (* animate (mynos-fvpy): the display's own fades and slides *)
       let first c = match first_of (screen ()) c with Some p -> p | None -> (-1, -1) in
       Display.animate ~layer:l ~opacity:128 lw;
       check "animate: a layer's opacity, at once (yellow half over cyan)"
         (look 0x80FF7F = y && look 0xFFFF00 = 0);
       Display.animate ~layer:l ~opacity:255 lw;
       let lx, ly = first 0xFFFF00 in
       Display.animate ~layer:l ~ms:300 ~pos:(20, 20) lw;
       Mynos.sleep 1.5;
       let lx2, ly2 = first 0xFFFF00 in
       check "animate: a layer slid to its place in 300 ms" (lx2 = lx - 80 && ly2 = ly && look 0xFFFF00 = y);
       let cx, cy = first 0x00FFFF in
       Display.animate ~opacity:0 lw;
       check "animate: the window's opacity 0, unseen" (look 0x00FFFF = 0 && look 0xFFFF00 = 0);
       Display.animate ~opacity:255 lw;
       check "animate: opaque again" (look 0x00FFFF = 200 * 100 - y);
       Display.animate ~ms:300 ~pos:(cx + 40, cy) lw;
       Mynos.sleep 1.5;
       check "animate: the window slid 40 pixels in 300 ms" (first 0x00FFFF = (cx + 40, cy));
       (* keyframes (mynos-sfo8): CSS's animations run by the display; a
          fade-in from 0, fill forwards, its end told; a slide in steps,
          fill none: back where it was *)
       Display.keyframes ~layer:l ~from_opacity:0 ~fill:`Forwards ~notify:true lw
         [ { Display.ms = 300; pos = None; opacity = Some 255; timing = Display.Linear } ];
       check "keyframes: its end told (animation_ended)"
         (event_until ~tries:8 lw (function Display.Animation_ended (id, 1000) -> id = l.Display.layer_id | _ -> false) <> None);
       check "keyframes: faded in from 0, kept (fill forwards)" (look 0xFFFF00 = y);
       let lx3, ly3 = first 0xFFFF00 in
       Display.keyframes ~layer:l lw
         [ { Display.ms = 300; pos = Some (60, 20); opacity = None; timing = Display.Steps (4, `End) } ];
       Mynos.sleep 1.0;
       check "keyframes: a slide in steps, back where it was after it (fill none)"
         (first 0xFFFF00 = (lx3, ly3) && look 0xFFFF00 = y);
       (* scaled layers (layer_view): a 10 x 10 picture shown 40 x 40,
          its top half one colour, its bottom half another: the nearest
          pixel, then smooth (a row's difference allowed: a controller's
          own filter) *)
       (match Display.layer ~recv ~count:1 lw ~x:110 ~y:50 ~w:40 ~h:40 ~bw:10 ~bh:10 with
        | None -> check "layer_view: a layer made" false
        | Some sl ->
          let g = sl.Display.layer_buffers.(0) in
          Gfx.fill g 0 0 10 5 0x112233;
          Gfx.fill g 0 5 10 5 0x445566;
          Display.layer_view sl ~w:10 ~h:10;
          Display.layer_show sl 0 ~ox:0 ~oy:0 ~w:10 ~h:10 ();
          let a = look 0x112233 and b = look 0x445566 in
          check (Printf.sprintf "layer_view: 10 x 10 shown 4 x, the nearest pixel (%d, %d of 800)" a b)
            (abs (a - 800) <= 40 && abs (b - 800) <= 40);
          Display.layer_view ~smooth:true sl ~w:10 ~h:10;
          let a = look 0x112233 in
          check (Printf.sprintf "layer_view: smooth, the two halves blended where they meet (%d pure)" a)
            (a > 200 && a < 760);
          (* a kernel down (layer_kernel, mynos-zkyj): a Gaussian narrower
             than a pixel, its weights not adding up to one: the 4 rows of
             each of the picture's (all green 200) two bright, two darker,
             the gaps (186 and 114 from its samples); across the nearest;
             layer_view: the kernel gone *)
          Gfx.fill g 0 0 10 10 0x00C800;
          Display.layer_view sl ~w:10 ~h:10;
          Display.layer_kernel sl ~axis:`Down (Display.kernel (fun x -> exp (-. x *. x /. 0.18)));
          Display.layer_show sl 0 ~ox:0 ~oy:0 ~w:10 ~h:10 ();
          let greens () =
            let sc = screen () and t = Hashtbl.create 8 in
            for y = 0 to h - 1 do for x = 0 to w - 1 do
                let p = px sc w x y in
                if p land 0xFF00FF = 0 && p land 0xFF00 <> 0 then
                  Hashtbl.replace t (p lsr 8 land 255) (1 + try Hashtbl.find t (p lsr 8 land 255) with Not_found -> 0)
              done done;
            List.sort compare (Hashtbl.fold (fun g n l -> if n >= 100 then (g, n) :: l else l) t []) in
          (match greens () with
           | [ (dim, nd); (bright, nb) ] ->
             check (Printf.sprintf "layer_kernel: scanlines down, rows of green %d and %d (%d and %d pixels)" bright dim nb nd)
               (bright >= 176 && bright <= 196 && dim * 100 >= bright * 54 && dim * 100 <= bright * 68
                && abs (nb - 800) <= 80 && abs (nd - 800) <= 80)
           | l -> check (Printf.sprintf "layer_kernel: scanlines down, two greens (%s)"
                           (String.concat " " (List.map (fun (g, n) -> Printf.sprintf "%d:%d" g n) l))) false);
          (* the same beam 1.4 times brighter than a line (mynos-zkyj: on a
             controller that normalises kernels, the view brightened and
             the rows darkened back by an overlay), on green 100 (nothing
             clipped): rows of about 130 and 80 *)
          Gfx.fill g 0 0 10 10 0x006400;
          Display.layer_kernel sl ~axis:`Down (Display.kernel (fun x -> 1.4 *. exp (-. x *. x /. 0.18)));
          Display.layer_show sl 0 ~ox:0 ~oy:0 ~w:10 ~h:10 ();
          (match greens () with
           | [ (dim, nd); (bright, nb) ] ->
             check (Printf.sprintf "layer_kernel: a beam brighter than a line, rows of green %d and %d (%d and %d pixels)" bright dim nb nd)
               (bright >= 124 && bright <= 136 && dim >= 74 && dim <= 86 && abs (nb - 800) <= 80 && abs (nd - 800) <= 80)
           | l -> check (Printf.sprintf "layer_kernel: a beam brighter than a line, two greens (%s)"
                           (String.concat " " (List.map (fun (g, n) -> Printf.sprintf "%d:%d" g n) l))) false);
          (* a kernel adding up to one (a triangle: linear) on rows of green
             and black, shown by the controller where it scales with
             kernels (mynos-3ihu): smooth (levels between) and no darker
             (green 100 on average over the layer's 40 x 40) *)
          for yy = 0 to 9 do Gfx.fill g 0 yy 10 1 (if yy land 1 = 0 then 0x00C800 else 0) done;
          Display.layer_view sl ~w:10 ~h:10;
          Display.layer_kernel sl ~axis:`Down (Display.kernel (fun x -> Float.max 0. (1. -. x)));
          Display.layer_show sl 0 ~ox:0 ~oy:0 ~w:10 ~h:10 ();
          (let sc = screen () and sum = ref 0 and lv = Hashtbl.create 8 in
           for y = 0 to h - 1 do for x = 0 to w - 1 do
               let p = px sc w x y in
               if p land 0xFF00FF = 0 && p land 0xFF00 <> 0 then begin
                 sum := !sum + (p lsr 8 land 255); Hashtbl.replace lv (p lsr 8 land 255) () end done done;
           let mean = !sum / 1600 in
           check (Printf.sprintf "layer_kernel: a triangle down, smooth (%d levels), not darker (%d on average of 100)"
                    (Hashtbl.length lv) mean)
             (Hashtbl.length lv >= 3 && abs (mean - 100) <= 6));
          Gfx.fill g 0 0 10 10 0x00C800;
          Display.layer_view sl ~w:10 ~h:10;
          Display.layer_show sl 0 ~ox:0 ~oy:0 ~w:10 ~h:10 ();
          check "layer_kernel: layer_view's filter again, the kernel gone" (greens () = [ (200, 1600) ]);
          Display.layer_drop sl);
       (* present (mynos-ds0k): a frame at once: the window's other
          buffer, a layer's other buffer and its place, another layer's
          first show *)
       (match Display.layer ~recv ~count:1 lw ~x:150 ~y:60 ~w:10 ~h:10 ~bw:10 ~bh:10 with
        | None -> check "present: a layer made" false
        | Some p ->
          Gfx.fill p.Display.layer_buffers.(0) 0 0 10 10 0x123456;
          Gfx.fill b.(0) 0 0 200 100 0x0000FF;
          Gfx.fill l.Display.layer_buffers.(1) 0 0 50 120 0x00FF00;
          Display.present ~show:(0, None) lw
            [ Display.Show_layer (l, 1, 0, 0, Some (0, 0, 50, 120)); Display.Place_layer (l, 100, 20, 50, 40);
              Display.Show_layer (p, 0, 0, 0, None) ];
          let g = look 0x00FF00 and q = look 0x123456 and bl = look 0x0000FF in
          check (Printf.sprintf "present: all of it in one (layer %d of 2000, other layer %d of 100, window %d)" g q bl)
            (g = 2000 && q = 100 && bl = 200 * 100 - 2100 && look 0xFFFF00 = 0 && look 0x00FFFF = 0);
          Display.layer_drop p;
          Display.layer_show l 0 ~ox:0 ~oy:60 ();
          (* a place and an offset valid only together (the frame's
             end), whatever their order: 70 rows from 30 in 120; the
             place alone, from 60, is not (mynos-b9xa.9) *)
          check "present: a layer's place and offset checked as the frame leaves them"
            (match Display.present lw [ Display.Place_layer (l, 100, 20, 50, 70); Display.Show_layer (l, 0, 0, 30, None) ] with
             | () -> true
             | exception _ -> false);
          check "present: a layer's offset out of its buffer, as the frame leaves it, refused"
            (match Display.present lw [ Display.Show_layer (l, 0, 0, 60, None) ] with
             | () -> false
             | exception Ipc.Remote_error _ -> true
             | exception _ -> false);
          Display.present lw [ Display.Show_layer (l, 0, 0, 60, None); Display.Place_layer (l, 100, 20, 50, 40) ];
          Display.show lw 1 ~x:0 ~y:0 ~w:200 ~h:100);
       (* (mynos-glat) a big layer made and dropped three times: its
          memory given back each time, made again *)
       check "layer: two buffers of 4 MB, made and dropped three times"
         (List.for_all (fun _ ->
              match Display.layer ~recv lw ~x:0 ~y:0 ~w:100 ~h:50 ~bw:1024 ~bh:1024 with
              | Some big -> Display.layer_drop big; true
              | None | exception _ -> false) [ 1; 2; 3 ]);
       (* how (mynos-e704): the backend named; the window then its layer,
          each said how it is shown (and why, where displayd composes) *)
       (let name, _, _ = Display.backend ~display:d () in
        check (Printf.sprintf "backend: named (%s)" name) (name <> ""));
       (* output (mynos-1fj6): answered; a mode said is a size, the
          screen's own with its refresh *)
       (match Display.output ~display:d () with
        | o ->
          let ok = function None -> true | Some (w, h) -> w > 0 && h > 0 in
          check (Printf.sprintf "output: answered (driven %s, own %s at %d Hz)"
                   (match o.Display.driven with Some (w, h) -> Printf.sprintf "%dx%d" w h | None -> "?")
                   (match o.own with Some (w, h) -> Printf.sprintf "%dx%d" w h | None -> "?") o.hz)
            (ok o.driven && ok o.own && (o.own = None || o.hz >= 0))
        | exception e -> check ("output: answered: " ^ Printexc.to_string e) false);
       (* set_size (mynos-scmz.1): the screen 800x600 while the session
          runs, its window kept, then its size before again; refused, with
          the reason, where the firmware fixes the size (a Pi 5's) *)
       (let w0, h0 = Display.screen_size d in
        match Display.set_size ~display:d 800 600 with
        | () ->
          let w1, h1 = Display.screen_size d in
          let kept = (try Display.how lw <> [] with _ -> false) in
          let back = (try Display.set_size ~display:d w0 h0; Display.screen_size d = (w0, h0) with _ -> false) in
          check (Printf.sprintf "set_size: %dx%d to 800x600 (%dx%d), the window kept, back (%b)" w0 h0 w1 h1 back)
            ((w1, h1) = (800, 600) && kept && back)
        | exception Ipc.Remote_error (_, m) ->
          check (Printf.sprintf "set_size: refused where the size is fixed (%s)" m)
            (Display.screen_size d = (w0, h0) && (String.length m > 0)));
       (* workspaces (mynos-3ko8): on another one, this window's layer
          gone from the screen; back, there again; a workspace that is
          not there refused; their number changed and back *)
       (match Display.workspaces ~display:d () with
        | (c0, n0) ->
          let other = if c0 = 0 then 1 else 0 in
          let seen0 = look 0x00FFFF in
          Display.set_workspace ~display:d other;
          let away = look 0x00FFFF and now = fst (Display.workspaces ~display:d ()) in
          Display.set_workspace ~display:d c0;
          let back = look 0x00FFFF in
          let refused = (match Display.set_workspace ~display:d 99 with () -> false | exception Ipc.Remote_error _ -> true) in
          Display.set_workspaces ~display:d 2;
          let two = snd (Display.workspaces ~display:d ()) in
          Display.set_workspaces ~display:d n0;
          check (Printf.sprintf "workspaces: %d of %d; on %d the window hidden (%d -> %d pixels), back (%d), 99 refused (%b), 2 of them (%d)"
                   c0 n0 now seen0 away back refused two)
            (n0 >= 2 && now = other && seen0 > 0 && away = 0 && back = seen0 && refused && two = 2
             && Display.workspaces ~display:d () = (c0, n0))
        | exception e -> check ("workspaces: answered: " ^ Printexc.to_string e) false);
       (match Display.how lw with
        | (h : Display.how) :: ls ->
          check "how: the window first, how it is shown" (h.what = "window" && h.how <> "");
          check "how: its layer after it" (List.exists (fun (x : Display.how) -> x.what = Printf.sprintf "layer %d" l.Display.layer_id && x.how <> "") ls)
        | [] -> check "how: the window first, how it is shown" false);
       (let hv = Display.screen_open ~display:d () in
        let all = Display.how_all hv in
        Display.screen_close hv;
        check "how_all: this window among the screen's" (List.exists (fun (_, t, _) -> t = "Layers") all));
       Display.layer_drop l;
       check "layer_drop: gone" (look 0xFFFF00 = 0 && look 0x00FFFF = 200 * 100));
  Display.destroy lw;
  (* many windows (mynos-uh08; 32 at most, once): each its own pixels, the
     top bar's tabs with how many are left out; all closed, a new one opens *)
  (let n = 150 in
   let many = List.init n (fun i ->
       let m = Display.window ~display:d ~title:(Printf.sprintf "Many %d" i) 60 40 in
       Gfx.fill m.Display.pixels 0 0 60 40 (0x102030 + i);
       Display.damage m; m) in
   Mynos.sleep 0.4;
   let last = List.nth many (n - 1) in
   let seen m c =
     Display.move m 300 300;
     Mynos.sleep 0.1;
     count (Display.frame v 300 300 60 40) 60 40 c in
   check (Printf.sprintf "%d windows: the last one on the screen" n) (seen last (0x102030 + n - 1) = 60 * 40);
   check "many windows: the last has the focus"
     (event_until last (function Display.Focus true -> true | _ -> false) <> None);
   (* the focused window's tab is lit, "+N" after it (the last window's page
      ends with it): a click there goes on to the oldest windows' page *)
   let lit () =
     let bar = Display.frame v 0 0 w 24 and x = ref (-1) in
     for i = 0 to w - 1 do if px bar w i 3 = 0x2D6CA2 then x := i done; !x in
   let was = lit () in
   check "many windows: the last one's tab lit in the bar" (was > 0);
   Display.inject_pointer v (was + 14) 12 1;
   Display.inject_pointer v (was + 14) 12 0;
   check "many windows: a click on how many more goes on to others"
     (event_until last (function Display.Focus false -> true | _ -> false) <> None
      && (let now = lit () in now > 0 && now <> was));
   List.iter Display.destroy many;
   let again = Display.window ~display:d ~title:"After" 60 40 in
   Gfx.fill again.Display.pixels 0 0 60 40 0x654321;
   Display.damage again;
   Mynos.sleep 0.4;
   check "many windows: closed, a new one shown" (seen again 0x654321 = 60 * 40);
   Display.destroy again);
  (* popups, a window's place, its frame, the pointer's picture, raise and
     drag (mynos-1vvg.2): what a program with its own menus needs *)
  (let fill w c = Gfx.fill w.Display.pixels 0 0 w.Display.pixels.Gfx.width w.Display.pixels.Gfx.height c; Display.damage w in
   let rec drained w = if Display.poll w <> Display.Tick then drained w in
   let at x y c = Mynos.sleep 0.15; px (Display.frame v x y 1 1) 1 0 0 = c in
   let point x y b = Display.inject_pointer v x y b in
   let a = Display.window ~display:d ~title:"Owner" 200 120 in
   fill a 0x204060;
   Display.move a 300 200;
   check "place: where the window is" (Display.place a = (300, 200));
   drained a;
   Display.move a 320 220;
   check "place: told when it moves" (event_until a (function Display.Moved (320, 220) -> true | _ -> false) <> None);
   let m = Display.popup a ~x:150 ~y:100 80 60 in
   fill m 0xC08040;
   check "popup: at its place, over its window and past it"
     (at 470 320 0xC08040 && at 549 379 0xC08040 && at 469 319 0x204060);
   check "popup: no focus taken" (event_until ~tries:2 a (function Display.Focus false -> true | _ -> false) = None);
   Display.inject_keys v "k";
   check "popup: the keys to its window" (event_until a (( = ) (Display.Key "k")) <> None);
   drained m;
   point 480 330 0;
   check "popup: the pointer over it" (event_until m (function Display.Mouse { x = 10; y = 10; buttons = 0 } -> true | _ -> false) <> None);
   point 700 600 0;
   drained m;
   point 700 600 1; point 700 600 0;
   check "popup: a press elsewhere told, then its release"
     (event_until m (function Display.Mouse { x = 230; y = 280; buttons = 1 } -> true | _ -> false) <> None
      && event_until m (function Display.Mouse { buttons = 0; _ } -> true | _ -> false) <> None);
   Display.move a 300 200;
   check "popup: moves with its window" (at 455 305 0xC08040 && at 529 359 0xC08040);
   Display.move m 0 0;
   check "popup: moved by its program" (at 305 205 0xC08040);
   (* another program is a window that did not ask for its place: no
      pointer without the focus; this one is told *)
   drained a;
   let b = Display.window ~display:d ~title:"Second" 100 80 in
   fill b 0x406020;
   Display.move b 600 400;
   check "raise: the second window has the focus" (event_until b (( = ) (Display.Focus true)) <> None);
   drained a;
   point 480 310 0;
   check "place: the pointer without the focus" (event_until a (function Display.Mouse { x = 180; y = 110; _ } -> true | _ -> false) <> None);
   Display.raise_window a;
   check "raise: the focus, the first window's again" (event_until a (( = ) (Display.Focus true)) <> None);
   (* held: the pointer wherever it goes *)
   point 480 310 1;
   point 40 500 1;
   check "place: while a button is held, the pointer outside"
     (event_until a (function Display.Mouse { x = -260; y = 300; buttons = 1 } -> true | _ -> false) <> None);
   point 40 500 0;
   (* no frame, and dragged by its content *)
   (* (between the title's text and the zoom's button: no letter there) *)
   check "frame: a title bar" (at 400 190 0x2D6CA2);
   Display.set_frame a false;
   check "frame: none" (not (at 400 190 0x2D6CA2));
   point 480 310 1;
   Display.drag a;
   point 500 340 1;
   check "drag: the window follows the pointer" (event_until a (function Display.Moved (320, 230) -> true | _ -> false) <> None);
   point 500 340 0;
   check "drag: until it is let go" (point 520 360 0; Display.place a = (320, 230));
   Display.set_frame a true;
   (* a picture for the pointer: 40 x 40, its left half half clear *)
   Display.set_pointer_image a ~hot:(20, 20) 40 40
     (Array.init 1600 (fun i -> if i mod 40 < 20 then 0x80800000l else 0xFF00FF00l));
   point 480 330 0;
   check "pointer_image: opaque, half clear, and gone where it was"
     (at 490 335 0x00FF00 && (let c = Display.frame v 470 335 1 1 in Char.code c.[2] > 0x80 && Char.code c.[0] > 0x20 && Char.code c.[0] < 0x40)
      && (point 420 250 0; at 490 335 0x204060));
   check "pointer_image: too large, refused"
     (match Display.set_pointer_image a ~hot:(0, 0) 65 10 (Array.make 650 0l) with
      | () -> false | exception Ipc.Remote_error _ -> true);
   Display.set_pointer a Display.Arrow;
   Display.destroy a;
   check "popup: gone with its window" (match Display.damage m with () -> false | exception Ipc.Remote_error _ -> true);
   Display.destroy b);
  (* the pointer held (mynos-ep9e): only with the keys; distances, added
     while they wait; no arrow; let go by each thing that takes the keys.
     A real mouse, past the screen's edge, and Ctrl-Alt-Esc typed: the
     lane's, at "viewer: mouse", where there is one (an argument says so) *)
  (let rec drained w = if Display.poll w <> Display.Tick then drained w in
   let point = Display.inject_pointer v in
   let refused w = match Display.hold_pointer w true with () -> false | exception Ipc.Remote_error _ -> true in
   let focus w b = event_until w (( = ) (Display.Focus b)) <> None in
   let moved w = event_until ~tries:3 w (function Display.Motion _ -> true | _ -> false) in
   let a = Display.window ~display:d ~title:"Game" 200 120 in
   Gfx.fill a.Display.pixels 0 0 200 120 0x204060; Display.damage a;
   Display.move a 300 200;
   ignore (focus a true);
   point 400 250 0;
   Mynos.sleep 0.2;
   let arrow () = Mynos.sleep 0.2; px (Display.frame v 400 250 1 1) 1 0 0 <> 0x204060 in
   check "hold: the arrow there before" (arrow ());
   Display.hold_pointer a true;
   check "hold: no arrow" (not (arrow ()));
   drained a;
   point 410 245 0; point 430 240 0; point 425 300 0;
   check "hold: distances, added while they wait" (moved a = Some (Display.Motion { dx = 25; dy = 50; buttons = 0 }));
   point 30 5 1; point 30 5 0;
   check "hold: a press, over the menu's place, the window's"
     (moved a = Some (Display.Motion { dx = -395; dy = -295; buttons = 1 })
      && moved a = Some (Display.Motion { dx = 0; dy = 0; buttons = 0 }));
   Display.inject_pointer ~wheel:1 v 400 250 0;
   check "hold: the wheel to it" (event_until a (function Display.Wheel _ -> true | _ -> false) <> None);
   Display.hold_pointer a false;
   check "hold: let go by the program, the arrow where it was" (arrow ());
   drained a;
   point 401 250 0;
   check "hold: places again" (event_until a (function Display.Mouse { x = 101; y = 50; _ } -> true | _ -> false) <> None);
   let b = Display.window ~display:d ~title:"Other" 100 80 in
   Display.damage b;
   Display.move b 600 400;
   ignore (focus b true);
   check "hold: refused without the keys" (refused a);
   Display.raise_window a;
   ignore (focus a true);
   let ends name f =
     drained a;
     Display.hold_pointer a true;
     f ();
     let told = focus a false in
     point 402 251 0; point 403 252 0;
     check ("hold: let go by " ^ name) (told && moved a = None) in
   ends "another window's focus" (fun () -> Display.inject_keys v "\027[9;3u");
   Display.raise_window a; ignore (focus a true);
   ends "another workspace" (fun () -> Display.inject_keys v "\027[1;7C");
   Display.inject_keys v "\027[1;7D"; ignore (focus a true);
   ends "Ctrl-Alt-Esc" (fun () -> Display.inject_keys v "\027[27;7u");
   check "hold: refused after Ctrl-Alt-Esc" (refused a);
   point 400 250 1; point 400 250 0;
   check "hold: a click gives the keys back" (focus a true);
   Display.hold_pointer a true;
   drained a;
   if Array.length Sys.argv > 1 then begin
     Mynos.log "viewer: mouse\n";
     let rec sum x y = match Display.next_event ~timeout:5. a with
       | Display.Motion { dx; dy; _ } -> sum (x + dx) (y + dy)
       | Display.Focus false -> Some (x, y)
       | Display.Tick -> Mynos.log (Printf.sprintf "viewer: the mouse went %d, %d\n" x y); None
       | _ -> sum x y in
     check "hold: a mouse past the screen's edge, all of it; Ctrl-Alt-Esc typed" (sum 0 0 = Some (3000, -600));
     Display.raise_window a; ignore (focus a true);
     Display.hold_pointer a true
   end;
   (* gone while it holds: the others' pointer as before *)
   Display.destroy a;
   ignore (focus b true);
   drained b;
   point 620 420 0;
   check "hold: its window gone, the pointer another's"
     (event_until b (function Display.Mouse { x = 20; y = 20; _ } -> true | _ -> false) <> None);
   Display.destroy b);
  let ro = Display.screen_open ~display:d () in
  check "a viewer without input may not inject"
    (match Display.inject_keys ro "x" with
     | () -> false | exception Ipc.Remote_error _ -> true);
  Display.screen_close ro;
  Display.screen_close v;
  let code = match Mynos.wait (Mynos.spawn "ocamlrun" [| "ocamlrun"; "/bin/screenshot.byte"; "/home/user/shot.png" |]) with
    | Mynos.Exited n -> n | _ -> 255 in
  check "screenshot: written" (code = 0 && Sys.file_exists "/home/user/shot.png");
  (* compressed by imaged (mynos-hhmr.3), and the agent's own (mynos-hhmr.4):
     a PNG of the whole screen *)
  let shot = In_channel.with_open_bin "/home/user/shot.png" In_channel.input_all in
  check "screenshot: a compressed PNG of the screen"
    (match Images.size shot with
     | w, h -> w = c.width && h = c.height && String.length shot < w * h
     | exception e -> Mynos.log ("viewer: " ^ Printexc.to_string e ^ "\n"); false);
  check "the agent's screenshot: the screen, as a PNG"
    (match Agent.screenshot () with
     | png, w, h -> Llm.image_type png = Some "image/png" && Images.size png = (w, h)
                    && w = c.width && h = c.height
     | exception e -> Mynos.log ("viewer: " ^ Printexc.to_string e ^ "\n"); false);
  Display.destroy win;
  Display.call d Display.Stop;
  Mynos.log (Printf.sprintf "viewer: done %d failed\n" !fails)
