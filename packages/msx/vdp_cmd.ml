(* The V9938's command engine (vdp_cmd.mli).

   Registers 32-46: SX (32, 33: 9 bits), SY (34, 35: 10), DX (36, 37),
   DY (38, 39), NX (40, 41), NY (42, 43), CLR (44), ARG (45: bit 0 MAJ,
   1 EQ, 2 DIX left, 3 DIY up), CMD (46: the command in the high nibble,
   the logical operation in the low). The commands work on the bitmap
   modes' pixels (Graphics 4 to 7; the others' VRAM as Graphics 7's).

   A command runs a unit (a byte, a pixel) at a time as the VDP's time
   goes ([advance]), each unit taking the VDP cycles openMSX 21's engine
   gives it (measured with tests/msx/rom/cmdtime.asm, mynos-ccb.1), and
   a row of a rectangle 64 more: more while the beam draws the picture,
   more again with the sprites on. CE is set until the last unit. Those
   that move bytes between the CPU and the VRAM (HMMC, LMMC, LMCM) go a
   byte or a pixel at a time, as the CPU writes register 44 or reads
   status register 7, TR saying when it may. *)

type kind = Idle | To_vram of bool | From_vram   (* bool: logical (pixels) *)
         | Run                                     (* a command the engine runs on its own *)

type t = {
  vram : Bytes.t;
  mutable kind : kind;
  (* a transfer's or a command's progress: the destination's x (bytes or
     pixels) and row, the units left in the row, the rows left *)
  mutable x : int; mutable y : int; mutable left : int;
  mutable rows : int;
  mutable x0 : int; mutable nx : int;
  mutable dix : int; mutable diy : int;
  mutable lop : int;
  mutable tr : bool;
  mutable bd : bool;
  (* a running command's: which (CMD's high nibble), its mode, the
     source's x and row, CLR, LINE's error and sides and MAJ, SRCH's EQ,
     and the VDP cycles it may still spend (below 0: what its last unit
     took beyond them) *)
  mutable op : int;
  mutable mode : int;
  mutable sx : int; mutable sy : int; mutable sx0 : int;
  mutable clr : int;
  mutable e : int; mutable long : int; mutable short : int; mutable maj : bool;
  mutable eq : bool;
  mutable budget : int;
  mutable planar : bool;                (* Graphics 6, 7: the two banks interleaved *)
}

let create vram = { vram; kind = Idle; x = 0; y = 0; left = 0; rows = 0; x0 = 0; nx = 0;
                    dix = 1; diy = 1; lop = 0; tr = false; bd = false;
                    op = 0; mode = 7; sx = 0; sy = 0; sx0 = 0; clr = 0;
                    e = 0; long = 0; short = 0; maj = false; eq = false; budget = 0;
                    planar = false }

let reset t = t.kind <- Idle; t.tr <- false; t.bd <- false; t.budget <- 0

let vmask t = Bytes.length t.vram - 1
(* Graphics 6 and 7's addresses: bit 0 the bank (vdp.ml's phys) *)
let phys t a = if t.planar then ((a land 1) lsl 16) lor ((a land vmask t) lsr 1) else a land vmask t
let get t a = Char.code (Bytes.unsafe_get t.vram (phys t a))
let set t a v = Bytes.unsafe_set t.vram (phys t a) (Char.unsafe_chr (v land 0xFF))
let set_mode t (m : int) = t.planar <- m = 6 || m = 7

type geometry = { width : int; bpp : int; line : int }   (* pixels, bits a pixel, bytes a line *)

let geometry (mode : int) =
  match mode with
  | 4 -> { width = 256; bpp = 4; line = 128 }
  | 5 -> { width = 512; bpp = 2; line = 128 }
  | 6 -> { width = 512; bpp = 4; line = 256 }
  | _ -> { width = 256; bpp = 8; line = 256 }   (* 7, and 8: the modes not bitmaps *)

let pixel_addr g x y = y * g.line + x * g.bpp / 8

let point t g x y =
  let b = get t (pixel_addr g x y) in
  match g.bpp with
  | 4 -> if x land 1 = 0 then b lsr 4 else b land 15
  | 2 -> (b lsr (6 - 2 * (x land 3))) land 3
  | _ -> b

(* the logical operations: IMP AND OR EOR NOT, 8 and up the same with
   colour 0 leaving the pixel as it is (TIMP...) *)
let logic lop src dst =
  if lop land 8 <> 0 && src = 0 then dst
  else match lop land 7 with
    | 0 -> src
    | 1 -> src land dst
    | 2 -> src lor dst
    | 3 -> src lxor dst
    | 4 -> lnot src
    | _ -> dst

let pset t g lop x y c =
  let a = pixel_addr g x y in
  let b = get t a in
  match g.bpp with
  | 4 ->
    let sh = if x land 1 = 0 then 4 else 0 in
    let d = (b lsr sh) land 15 in
    let v = logic lop (c land 15) d land 15 in
    set t a ((b land lnot (15 lsl sh)) lor (v lsl sh))
  | 2 ->
    let sh = 6 - 2 * (x land 3) in
    let d = (b lsr sh) land 3 in
    let v = logic lop (c land 3) d land 3 in
    set t a ((b land lnot (3 lsl sh)) lor (v lsl sh))
  | _ -> set t a (logic lop c b)

let r16 regs lo mask = (regs.(lo) lor (regs.(lo + 1) lsl 8)) land mask

let mode_number = function
  | `G4 -> 4 | `G5 -> 5 | `G6 -> 6 | `G7 -> 7

(* the pixels a byte holds in this mode *)
let per_byte g = 8 / g.bpp

(* the next unit of a transfer from the CPU (register 44 written) *)
let colour_written t regs v st (m : int) =
  ignore regs; ignore st;
  set_mode t m;
  match t.kind with
  | To_vram logical ->
    let g = geometry m in
    let w = if logical then g.width else g.width / per_byte g in
    if t.x >= 0 && t.x < w then begin
      if logical then pset t g t.lop t.x (t.y land 1023) v
      else set t ((t.y land 1023) * g.line + t.x) v
    end;
    t.x <- t.x + t.dix; t.left <- t.left - 1;
    if t.left <= 0 then begin
      t.rows <- t.rows - 1; t.y <- t.y + t.diy; t.x <- t.x0; t.left <- t.nx;
      (* TR stays set after the last unit (openMSX's, tests/msx/rom/vdp.asm) *)
      if t.rows <= 0 then t.kind <- Idle
    end
  | _ -> ()

let start t regs st (m : int) =
  set_mode t m;
  let g = geometry m in
  let cmd = regs.(46) lsr 4 and lop = regs.(46) land 15 in
  let arg = regs.(45) in
  let dix = if arg land 4 <> 0 then -1 else 1 and diy = if arg land 8 <> 0 then -1 else 1 in
  let sx = r16 regs 32 0x1FF and sy = r16 regs 34 0x3FF in
  let dx = r16 regs 36 0x1FF and dy = r16 regs 38 0x3FF in
  let nx = (match r16 regs 40 0x1FF with 0 -> 512 | n -> n)
  and ny = (match r16 regs 42 0x3FF with 0 -> 1024 | n -> n) in
  let clr = regs.(44) in
  t.kind <- Idle; t.tr <- false; t.budget <- 0;
  let pb = per_byte g in
  (* a rectangle the engine runs: its first row's units from x (the
     source's from sx), nx of them a row, ny rows *)
  let run ~x ~sx ~nx =
    t.kind <- Run; t.op <- cmd; t.mode <- m; t.lop <- lop; t.clr <- clr;
    t.dix <- dix; t.diy <- diy;
    t.x0 <- x; t.x <- x; t.sx0 <- sx; t.sx <- sx; t.y <- dy; t.sy <- sy;
    t.nx <- nx; t.left <- nx; t.rows <- ny in
  let first_unit = ref false in
  (match cmd with
  | 0xF | 0xB ->                                    (* HMMC, LMMC: from the CPU *)
    let logical = cmd = 0xB in
    t.kind <- To_vram logical; t.lop <- lop; t.dix <- dix; t.diy <- diy;
    t.x0 <- (if logical then dx else dx / pb); t.x <- t.x0; t.y <- dy;
    t.nx <- (if logical then nx else max 1 (nx / pb)); t.left <- t.nx; t.rows <- ny;
    t.tr <- true;
    first_unit := true
  | 0xA ->                                          (* LMCM: to the CPU *)
    t.kind <- From_vram; t.dix <- dix; t.diy <- diy;
    t.x0 <- sx; t.x <- sx; t.y <- sy; t.nx <- nx; t.left <- nx; t.rows <- ny;
    st.(7) <- point t g sx sy; t.tr <- true
  | 0xE -> run ~x:(dx / pb) ~sx:(dx / pb) ~nx:1024      (* YMMM: the column from DX to the edge *)
  | 0xD -> run ~x:(dx / pb) ~sx:(sx / pb) ~nx:(max 1 (nx / pb))   (* HMMM: bytes *)
  | 0xC -> run ~x:(dx / pb) ~sx:0 ~nx:(max 1 (nx / pb))           (* HMMV: bytes of CLR *)
  | 0x9 | 0x8 -> run ~x:dx ~sx ~nx                   (* LMMM, LMMV: pixels, logical *)
  | 0x7 ->                                          (* LINE: NX the long side, NY the short *)
    run ~x:dx ~sx:0 ~nx:0;
    t.y <- dy; t.e <- 0; t.maj <- arg land 1 <> 0;
    t.long <- r16 regs 40 0x3FF; t.short <- r16 regs 42 0x3FF;
    t.left <- t.long + 1
  | 0x6 ->                                          (* SRCH: along X, for CLR (EQ: for another) *)
    (* BD set if it finds it, else left as it was (openMSX's) *)
    run ~x:sx ~sx ~nx:0;
    t.y <- sy; t.eq <- arg land 2 <> 0
  | 0x5 -> if dx < g.width then pset t g lop dx dy clr        (* PSET *)
  | 0x4 -> st.(7) <- point t g sx sy                        (* POINT *)
  | _ -> ());                                               (* STOP, and the unused *)
  (* HMMC's and LMMC's first unit is register 44 already *)
  if !first_unit then colour_written t regs clr st m

(* ---- a running command, a unit at a time ---- *)

(* VDP cycles a unit: with the display off or the beam outside the
   picture's lines (class 0), drawing them with the sprites off (1), with
   them on (2); openMSX 21's, measured *)
let unit_cost = [|
  [| 49; 62; 65 |];                     (* HMMV, a byte *)
  [| 98; 122; 139 |];                   (* LMMV, a pixel *)
  [| 92; 97; 135 |];                    (* HMMM *)
  [| 130; 132; 153 |];                  (* LMMM *)
  [| 63; 89; 122 |];                    (* YMMM *)
  [| 126; 138; 160 |];                  (* LINE *)
  [| 91; 98; 125 |] |]                  (* SRCH *)
let row_cost = 64

let cost_index = function
  | 0xC -> 0 | 0x8 -> 1 | 0xD -> 2 | 0x9 -> 3 | 0xE -> 4 | 0x7 -> 5 | _ -> 6

let finish t = t.kind <- Idle; t.budget <- 0

(* the rectangle's row done: the next, or the command's end *)
let next_row t =
  t.rows <- t.rows - 1;
  t.y <- t.y + t.diy; t.sy <- t.sy + t.diy;
  t.x <- t.x0; t.sx <- t.sx0; t.left <- t.nx;
  if t.rows <= 0 then finish t;
  row_cost

(* one step of the command: a unit, or a row's end; its VDP cycles *)
let step t st cls =
  set_mode t t.mode;
  let g = geometry t.mode in
  let unit () = unit_cost.(cost_index t.op).(cls) in
  match t.op with
  | 0xC | 0xD | 0xE ->                               (* bytes *)
    let w = g.width / per_byte g in
    if t.left > 0 && t.x >= 0 && t.x < w && t.sx >= 0 && t.sx < w then begin
      let d = (t.y land 1023) * g.line + t.x in
      (match t.op with
       | 0xC -> set t d t.clr
       | _ -> set t d (get t ((t.sy land 1023) * g.line + t.sx)));
      t.x <- t.x + t.dix; t.sx <- t.sx + t.dix; t.left <- t.left - 1;
      unit ()
    end else next_row t
  | 0x8 ->                                          (* LMMV *)
    if t.left > 0 && t.x >= 0 && t.x < g.width then begin
      pset t g t.lop t.x (t.y land 1023) t.clr;
      t.x <- t.x + t.dix; t.left <- t.left - 1;
      unit ()
    end else next_row t
  | 0x9 ->                                          (* LMMM *)
    if t.left > 0 && t.x >= 0 && t.x < g.width && t.sx >= 0 && t.sx < g.width then begin
      pset t g t.lop t.x (t.y land 1023) (point t g t.sx (t.sy land 1023));
      t.x <- t.x + t.dix; t.sx <- t.sx + t.dix; t.left <- t.left - 1;
      unit ()
    end else next_row t
  | 0x7 ->                                          (* LINE *)
    if t.x >= 0 && t.x < g.width then pset t g t.lop t.x (t.y land 1023) t.clr;
    if not t.maj then begin
      t.x <- t.x + t.dix; t.e <- t.e + t.short;
      if 2 * t.e >= t.long && t.long > 0 then begin t.y <- t.y + t.diy; t.e <- t.e - t.long end
    end else begin
      t.y <- t.y + t.diy; t.e <- t.e + t.short;
      if 2 * t.e >= t.long && t.long > 0 then begin t.x <- t.x + t.dix; t.e <- t.e - t.long end
    end;
    t.left <- t.left - 1;
    if t.left <= 0 then finish t;
    unit ()
  | _ ->                                            (* SRCH *)
    if t.x < 0 || t.x >= g.width then begin finish t; 0 end
    else begin
      let target = t.clr land ((1 lsl g.bpp) - 1) in
      if (point t g t.x (t.y land 1023) = target) <> t.eq then begin
        t.bd <- true; st.(8) <- t.x land 0xFF; st.(9) <- (t.x lsr 8) land 1;
        finish t
      end else t.x <- t.x + t.dix;
      unit ()
    end

let advance t st ~cycles ~cls =
  if t.kind = Run then begin
    t.budget <- t.budget + cycles;
    while t.kind = Run && t.budget > 0 do t.budget <- t.budget - step t st cls done
  end

let complete t st = while t.kind = Run do ignore (step t st 0) done

(* status register 7 read: a pixel of LMCM's, the next fetched; else
   what POINT left there *)
let read_colour t regs st (m : int) =
  ignore regs;
  set_mode t m;
  let v = st.(7) in
  (match t.kind with
   | From_vram ->
     let g = geometry m in
     t.x <- t.x + t.dix; t.left <- t.left - 1;
     if t.left <= 0 then begin
       t.rows <- t.rows - 1; t.y <- t.y + t.diy; t.x <- t.x0; t.left <- t.nx
     end;
     if t.rows <= 0 then begin t.kind <- Idle; t.tr <- false end
     else st.(7) <- point t g t.x (t.y land 1023)
   | _ -> ());
  v

let busy t = t.kind <> Idle

(* status register 2's bits of the engine's: TR (7), BD (4), CE (0) *)
let status2 t = (if t.tr then 0x80 else 0) lor (if t.bd then 0x10 else 0) lor (if busy t then 1 else 0)

(* a state: 48 bytes (a state of msx 2.4 and before: the first 16, no
   command running then) *)
let state_size = 48
let old_state_size = 16

let save t =
  let b = Bytes.make state_size '\000' in
  let put i v = Bytes.set b i (Char.chr (v land 0xFF)) in
  let put16 i v = put i v; put (i + 1) (v asr 8) in
  put 0 (match t.kind with Idle -> 0 | To_vram false -> 1 | To_vram true -> 2 | From_vram -> 3 | Run -> 4);
  put16 1 t.x; put16 3 t.y; put16 5 t.left; put16 7 t.rows; put16 9 t.x0; put16 11 t.nx;
  put 13 ((if t.dix < 0 then 1 else 0) lor (if t.diy < 0 then 2 else 0) lor (if t.tr then 4 else 0)
          lor (if t.bd then 8 else 0) lor (if t.maj then 16 else 0) lor (if t.eq then 32 else 0));
  put 14 t.lop;
  put 16 t.op; put 17 t.mode; put16 18 t.sx; put16 20 t.sy; put16 22 t.sx0; put 24 t.clr;
  put16 25 t.e; put16 27 t.long; put16 29 t.short;
  put16 31 t.budget; put16 33 (t.budget asr 16);
  Bytes.to_string b

let restore t s =
  let g i = Char.code s.[i] in
  let w i = let v = g i lor (g (i + 1) lsl 8) in if v >= 0x8000 then v - 0x10000 else v in
  t.kind <- (match g 0 with 1 -> To_vram false | 2 -> To_vram true | 3 -> From_vram | 4 -> Run | _ -> Idle);
  t.x <- w 1; t.y <- w 3; t.left <- w 5; t.rows <- w 7; t.x0 <- w 9; t.nx <- w 11;
  let f = g 13 in
  t.dix <- (if f land 1 <> 0 then -1 else 1); t.diy <- (if f land 2 <> 0 then -1 else 1);
  t.tr <- f land 4 <> 0; t.bd <- f land 8 <> 0; t.maj <- f land 16 <> 0; t.eq <- f land 32 <> 0;
  t.lop <- g 14;
  if String.length s >= state_size then begin
    t.op <- g 16; t.mode <- g 17; t.sx <- w 18; t.sy <- w 20; t.sx0 <- w 22; t.clr <- g 24;
    t.e <- w 25; t.long <- w 27; t.short <- w 29;
    t.budget <- (g 31 lor (g 32 lsl 8)) lor (w 33 lsl 16)
  end else t.budget <- 0
