(* The ULA's picture (ula.mli). A frame is 312 lines of 224 T-states; the
   first of the 192 lines of the picture is line 64; the border shown is
   24 lines above it and 24 below (lines 40 to 279), 32 pixels each
   side. A line's border takes the colour it has when the line starts.

   The picture is composed as the beam goes (mynos-3rsx.53.3.1): the ULA
   fetches a line's 32 cells in its first 128 T-states, two cells (their
   bitmap and attribute bytes) every 8; a write to the screen first draws
   the cells the beam has fetched since the last one, from the memory as
   it was, so that a sprite drawn while the beam passes it tears as on
   the real machine. The frame's end draws the rest; the composed picture
   is the one [render] shows. *)

let width = 320 and height = 240
let first_line = 40                     (* the first line shown (a 48K's; a 128K's 39) *)
let line_t = 224                        (* a 48K's; a 128K's 228 *)
let cells = 32 * 192

let palette = [|
  0x000000; 0x0000D7; 0xD70000; 0xD700D7; 0x00D700; 0x00D7D7; 0xD7D700; 0xD7D7D7;
  0x000000; 0x0000FF; 0xFF0000; 0xFF00FF; 0x00FF00; 0x00FFFF; 0xFFFF00; 0xFFFFFF |]

(* ULAplus (mynos-4zav.10): 64 colours, four tables of 16 (8 inks, then 8
   papers) chosen by an attribute's FLASH and BRIGHT (bits 7 and 6), each
   a byte G3 R3 B2; its blue's third bit the OR of its two (the ULAplus
   specification's), each 3-bit level spread over 8 bits *)
let grb332 v =
  let g = (v lsr 5) land 7 and r = (v lsr 2) land 7 and b2 = v land 3 in
  let b = (b2 lsl 1) lor (if b2 <> 0 then 1 else 0) in
  let e x = (x lsl 5) lor (x lsl 2) lor (x lsr 1) in
  (e r lsl 16) lor (e g lsl 8) lor e b

type t = {
  pixels : int array;
  changed : bool array;
  l_t : int;                            (* T-states a line *)
  first : int;                          (* the first line shown *)
  mutable border : int;                 (* now *)
  mutable start_border : int;           (* at the frame's start *)
  mutable changes : (int * int) list;   (* (T-state, colour), latest first *)
  mutable shown_start : int;            (* the last frame done: its border at the start *)
  mutable shown_changes : (int * int) list;   (* and its changes *)
  px0 : int;                            (* the T-state the ULA fetches the picture's first cell *)
  mutable pic : int array;              (* the frame's picture so far, 256 x 192 *)
  mutable done_pic : int array;         (* the last frame's, whole *)
  mutable pos : int;                    (* the cells of [pic] drawn: line * 32 + column *)
  mutable composed : bool;              (* [done_pic] is the memory's: no load or poke since *)
  mutable tears : Bytes.t option;       (* counting the torn cells: the screen at the last frame's end *)
  mutable torn : int;                   (* the last frame's *)
  mutable plus : bool;                  (* ULAplus's palette mode on *)
  mutable preg : int;                   (* ULAplus: the register chosen (port 0xBF3B) *)
  mutable pmode : int;                  (* its mode register (group 01): bit 0 the palette *)
  pal : int array;                      (* its 64 entries, as written (G3 R3 B2) *)
  prgb : int array;                     (* the same, 0xRRGGBB *)
}

let create ?(m128 = false) () =
  { pixels = Array.make (width * height) 0; changed = Array.make height true;
    border = 7; start_border = 7; changes = []; shown_start = 7; shown_changes = [];
    l_t = (if m128 then 228 else line_t); first = (if m128 then 39 else first_line);
    px0 = (if m128 then 63 * 228 else 64 * line_t);
    pic = Array.make (256 * 192) 0; done_pic = Array.make (256 * 192) 0; pos = 0; composed = false;
    tears = None; torn = 0; plus = false; preg = 0; pmode = 0; pal = Array.make 64 0; prgb = Array.make 64 0 }

(* ULAplus's ports: 0xBF3B written, the register (bits 7-6 its group: 00
   a palette entry, bits 5-0; 01 the mode); 0xFF3B written or read, its
   value. The caller composes the picture up to now first (a colour
   changed mid-frame shows from there on) *)
let plus_select t v = t.preg <- v land 0xFF
let plus_write t v =
  let v = v land 0xFF in
  match t.preg lsr 6 with
  | 0 -> let i = t.preg land 63 in t.pal.(i) <- v; t.prgb.(i) <- grb332 v
  | 1 -> t.pmode <- v; t.plus <- v land 1 <> 0
  | _ -> ()
let plus_read t =
  match t.preg lsr 6 with
  | 0 -> t.pal.(t.preg land 63)
  | 1 -> t.pmode
  | _ -> 0xFF
let plus_on t = t.plus
let plus_reset t =
  t.plus <- false; t.preg <- 0; t.pmode <- 0;
  Array.fill t.pal 0 64 0; Array.fill t.prgb 0 64 0

let border t = t.border

let set_border t ~tstate c =
  let c = c land 7 in
  if c <> t.border then begin
    t.border <- c;
    t.changes <- (tstate, c) :: t.changes
  end

let pixels t = t.pixels
let changed t = t.changed

let row_border t y colour =
  let base = y * width in
  let before = ref false in
  let c = if t.plus then t.prgb.(8 + colour) else palette.(colour) in   (* (ULAplus: table 0's paper) *)
  let fill a b = for i = base + a to base + b - 1 do
      if Array.unsafe_get t.pixels i <> c then begin Array.unsafe_set t.pixels i c; before := true end
    done in
  if y < 24 || y >= 216 then fill 0 width else begin fill 0 32; fill 288 width end;
  if !before then t.changed.(y) <- true

(* a cell (line * 32 + column) of the screen at [base] into [pic] *)
let draw_cell t mem base flash k =
  let y = k lsr 5 and col = k land 31 in
  let bits = Char.code (Bytes.unsafe_get mem (base + (((y land 0xC0) lsl 5) lor ((y land 7) lsl 8) lor ((y land 0x38) lsl 2)) + col)) in
  let a = Char.code (Bytes.unsafe_get mem (base + 0x1800 + (y lsr 3) * 32 + col)) in
  (* its ink and paper: ULAplus's tables (FLASH and BRIGHT choosing one),
     or the Spectrum's (FLASH swapping them on the frames it is on); written
     out here, not a function's pair, so the native build allocates no
     tuple per cell (5% of the frame rate, measured) *)
  let ink, paper =
    if t.plus then begin
      let c = (a lsr 2) land 0x30 in
      Array.unsafe_get t.prgb (c lor (a land 7)), Array.unsafe_get t.prgb (c lor 8 lor ((a lsr 3) land 7))
    end else begin
      let bright = (a lsr 3) land 8 in
      let ink = palette.(bright lor (a land 7)) and paper = palette.(bright lor ((a lsr 3) land 7)) in
      if flash && a land 0x80 <> 0 then paper, ink else ink, paper
    end in
  let p = y * 256 + col * 8 in
  for b = 0 to 7 do
    Array.unsafe_set t.pic (p + b) (if bits land (0x80 lsr b) <> 0 then ink else paper)
  done

(* whether a cell of [pic] (a line's 8 pixels: line * 32 + column) is
   the one the screen at [base] of [mem] shows *)
let same_cell t pic mem base flash k =
  let y = k lsr 5 and col = k land 31 in
  let a = Char.code (Bytes.unsafe_get mem (base + 0x1800 + (y lsr 3) * 32 + col)) in
  let ink, paper =
    if t.plus then begin
      let c = (a lsr 2) land 0x30 in
      Array.unsafe_get t.prgb (c lor (a land 7)), Array.unsafe_get t.prgb (c lor 8 lor ((a lsr 3) land 7))
    end else begin
      let bright = (a lsr 3) land 8 in
      let ink = palette.(bright lor (a land 7)) and paper = palette.(bright lor ((a lsr 3) land 7)) in
      if flash && a land 0x80 <> 0 then paper, ink else ink, paper
    end in   (* (as draw_cell's) *)
  let bits = Char.code (Bytes.unsafe_get mem (base + (((y land 0xC0) lsl 5) lor ((y land 7) lsl 8) lor ((y land 0x38) lsl 2)) + col)) in
  let p = y * 256 + col * 8 in
  let ok = ref true in
  for b = 0 to 7 do
    if Array.unsafe_get pic (p + b) <> (if bits land (0x80 lsr b) <> 0 then ink else paper) then ok := false
  done;
  !ok

(* the cells the beam has fetched by T-state [ts]: a line's two at a time *)
let reached t ts =
  let dt = ts - t.px0 in
  if dt < 0 then 0
  else
    let y = dt / t.l_t in
    if y >= 192 then cells
    else
      let p = dt - y * t.l_t in
      y * 32 + (if p >= 128 then 32 else (p lsr 3) * 2 + 2)

let catch_up t mem ~base ~flash ~tstate =
  let r = reached t tstate in
  if r > t.pos then begin
    for k = t.pos to r - 1 do draw_cell t mem base flash k done;
    t.pos <- r
  end

let restart t mem ~base ~flash ~tstate =
  t.pos <- 0;
  catch_up t mem ~base ~flash ~tstate;
  t.composed <- false

let floating t mem ~base ~tstate =
  let dt = tstate - t.px0 in
  if dt < 0 then 0xFF
  else
    let y = dt / t.l_t in
    if y >= 192 then 0xFF
    else
      let p = dt - y * t.l_t in
      if p >= 128 || p land 7 >= 4 then 0xFF
      else
        let col = (p lsr 3) * 2 + (p lsr 1) land 1 in
        if p land 1 = 0 then
          Char.code (Bytes.unsafe_get mem (base + (((y land 0xC0) lsl 5) lor ((y land 7) lsl 8) lor ((y land 0x38) lsl 2)) + col))
        else Char.code (Bytes.unsafe_get mem (base + 0x1800 + (y lsr 3) * 32 + col))

(* a frame done: the rest of its picture drawn; it and its border's
   changes are the ones the picture shows, whenever it is asked for (a
   window asks after each frame; a test, or emu/1's screenshot, once in a
   while: then the frames between are not mixed) *)
let frame_done t mem ~base ~flash =
  catch_up t mem ~base ~flash ~tstate:max_int;
  (* torn: a cell (8 pixels of a line) the beam showed as neither the last frame's end left it
     nor this one's (a picture caught while it was being drawn) *)
  (match t.tears with
   | None -> ()
   | Some prev ->
     let n = ref 0 in
     for k = 0 to cells - 1 do
       if not (same_cell t t.pic mem base flash k) && not (same_cell t t.pic prev 0 flash k) then incr n
     done;
     t.torn <- !n;
     Bytes.blit mem base prev 0 6912);
  let d = t.done_pic in
  t.done_pic <- t.pic;
  t.pic <- d;
  t.pos <- 0;
  t.composed <- true;
  t.shown_start <- t.start_border;
  t.shown_changes <- t.changes;
  t.changes <- [];
  t.start_border <- t.border

let render ?(base = 0x4000) t mem ~flash =
  (* the border, line by line: the colour at each line's start *)
  let changes = List.rev t.shown_changes in
  let rest = ref changes and colour = ref t.shown_start in
  for y = 0 to height - 1 do
    let start = (t.first + y) * t.l_t in
    while (match !rest with (ts, _) :: _ -> ts <= start | [] -> false) do
      (match !rest with (_, c) :: r -> colour := c; rest := r | [] -> ())
    done;
    row_border t y !colour
  done;
  (* the picture: the last frame's as the beam composed it; after a load
     or a poke, the memory's now *)
  if not t.composed then begin
    let p = t.pic in
    t.pic <- t.done_pic;
    for k = 0 to cells - 1 do draw_cell t mem base flash k done;
    t.pic <- p
  end;
  let src = t.done_pic in
  for y = 0 to 191 do
    let o = (y + 24) * width + 32 and s = y * 256 in
    let any = ref false in
    for i = 0 to 255 do
      let c = Array.unsafe_get src (s + i) in
      if Array.unsafe_get t.pixels (o + i) <> c then begin
        Array.unsafe_set t.pixels (o + i) c; any := true
      end
    done;
    if !any then t.changed.(y + 24) <- true
  done

let invalidate t = t.composed <- false

let count_tears t mem ~base on =
  t.tears <- (if on then (let b = Bytes.create 6912 in Bytes.blit mem base b 0 6912; Some b) else None);
  t.torn <- 0

let torn t = t.torn
