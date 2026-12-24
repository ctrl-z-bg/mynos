(* vncd: the graphical session's screen over VNC (RFB 3.8, RFC 6143),
   for any VNC client (TigerVNC, Remmina, noVNC...): the screen as
   displayd composes it, through a viewer of display/1 with input
   (screen_open, changes, frame, inject_keys, inject_pointer;
   mynos-c9g3.3). The client's keys are typed as MyNOS's keyboard types
   them (consoled's raw mode: scan codes, text, releases), its pointer
   and wheel as the mouse's.

     vncd [-p PORT] [-a ADDRESS] [-v]          (port 5900)

   Connections from this machine only (127.0.0.1): from elsewhere,
   through SSH's forwarding, which gives the login and the encryption
   VNC's own lacks:
     ssh -L 5900:127.0.0.1:5900 alice@MYNOS       then: vncviewer 127.0.0.1
   Of this machine's programs only nettools' (sshd) and httpd (its page
   /screen), a person's: whoever connects has the keyboard and the mouse,
   and a program could press Allow with them (mynos-ljp7).
   No VNC password, then (the security type "None"). -a lets ADDRESS
   connect too, with no password: QEMU's host, 10.0.2.2, reaching MyNOS
   through a forwarding of QEMU's (the tests). One client at a
   time: a new one takes the place of the one before, which is closed.
   Only the pixels that changed: vncd keeps a copy of what the client
   has, and of what displayd says it composed again sends the 16x16
   tiles that differ (a window drawn again the same sends nothing). To a
   client that takes them (mynos-ja48): CopyRect, a scroll's rows moved
   on the client's side (the rows that match the client's copy shifted
   up or down, found by their hashes), and Tight, the rest in 3 bytes a
   pixel compressed with zlib (compd: its stream reset each rectangle);
   else raw. Raw pixels of a scrolled page through ssh's forwarding made
   a Pi 4's client seconds late. The client's pixel format honoured (true
   colour). A client that takes a cursor (RFB's Cursor pseudo-encoding)
   draws the pointer itself, at once where its mouse is: displayd leaves
   it out of this viewer's frames (own_pointer). While a client is
   connected the top bar says REMOTE. The clipboard is shared with the
   client both ways (mynos-c1xi: below). *)

let verbose = ref false
let log m = Printf.printf "vncd: %s\n%!" m
let vlog m = if !verbose then log m

(* {1 A client's connection: bytes read whole, written in pieces} *)

type conn = {
  sock : int;
  r : Net.t;                         (* reads (a Recv waits) *)
  w : Net.t;                         (* writes *)
  mutable buf : string;
  mutable pos : int;
  wlock : Mutex.t;
}

let rec need c n =
  if String.length c.buf - c.pos >= n then begin
    let s = String.sub c.buf c.pos n in
    c.pos <- c.pos + n; s
  end else begin
    let more = try Net.call c.r (Net.Recv (c.sock, 65536)) with _ -> "" in
    if more = "" then raise End_of_file;
    c.buf <- String.sub c.buf c.pos (String.length c.buf - c.pos) ^ more;
    c.pos <- 0;
    need c n
  end

let u8 c = Char.code (need c 1).[0]
let u16 c = String.get_uint16_be (need c 2) 0
let s32 c = Int32.to_int (String.get_int32_be (need c 4) 0)

(* (wlock held) *)
let put c s =
  let n = String.length s in
  let rec go o =
    if o < n then begin
      let k = min 16384 (n - o) in
      ignore (Net.call c.w (Net.Send (c.sock, String.sub s o k)));
      go (o + k)
    end in
  go 0

let send c s = Mutex.protect c.wlock (fun () -> put c s)

let b_u8 b v = Buffer.add_char b (Char.chr (v land 0xFF))
let b_u16 b v = b_u8 b (v lsr 8); b_u8 b v
let b_s32 b v = b_u16 b ((v asr 16) land 0xFFFF); b_u16 b (v land 0xFFFF)

(* {1 Pixel formats} *)

type pf = {
  bpp : int; depth : int; big : bool; truecolour : bool;
  rmax : int; gmax : int; bmax : int; rs : int; gs : int; bs : int;
}

(* displayd's pixels as frame gives them: 32-bit little-endian 0xRRGGBB *)
let native = { bpp = 32; depth = 24; big = false; truecolour = true;
               rmax = 255; gmax = 255; bmax = 255; rs = 16; gs = 8; bs = 0 }

let pf_bytes p =
  let b = Buffer.create 16 in
  b_u8 b p.bpp; b_u8 b p.depth; b_u8 b (if p.big then 1 else 0); b_u8 b (if p.truecolour then 1 else 0);
  b_u16 b p.rmax; b_u16 b p.gmax; b_u16 b p.bmax; b_u8 b p.rs; b_u8 b p.gs; b_u8 b p.bs;
  Buffer.add_string b "\000\000\000";
  Buffer.contents b

let read_pf c =
  let s = need c 16 in
  let g i = Char.code s.[i] and g16 i = String.get_uint16_be s i in
  { bpp = g 0; depth = g 1; big = g 2 <> 0; truecolour = g 3 <> 0;
    rmax = g16 4; gmax = g16 6; bmax = g16 8; rs = g 10; gs = g 11; bs = g 12 }

(* the frame's pixels in the client's format *)
let convert p px =
  if p = native || (p.bpp = 32 && not p.big && p.rmax = 255 && p.gmax = 255 && p.bmax = 255
                    && p.rs = 16 && p.gs = 8 && p.bs = 0) then px
  else begin
    let n = String.length px / 4 and k = p.bpp / 8 in
    let out = Bytes.create (n * k) in
    let aligned = p.bpp = 32 && p.rmax = 255 && p.gmax = 255 && p.bmax = 255
                  && List.for_all (fun s -> s mod 8 = 0 && s <= 24) [ p.rs; p.gs; p.bs ] in
    for i = 0 to n - 1 do
      let b = Char.code px.[4 * i] and g = Char.code px.[4 * i + 1] and r = Char.code px.[4 * i + 2] in
      if aligned then begin
        Bytes.fill out (4 * i) 4 '\000';
        let put s v = Bytes.set out (4 * i + (if p.big then 3 - s / 8 else s / 8)) (Char.chr v) in
        put p.rs r; put p.gs g; put p.bs b
      end else begin
        (* (as Int32: an int is 31 bits on the i386) *)
        let comp v mx sh = Int32.shift_left (Int32.of_int ((v * mx + 127) / 255)) sh in
        let v = Int32.logor (comp r p.rmax p.rs) (Int32.logor (comp g p.gmax p.gs) (comp b p.bmax p.bs)) in
        for j = 0 to k - 1 do
          let byte = Int32.to_int (Int32.logand (Int32.shift_right_logical v (8 * j)) 0xFFl) in
          Bytes.set out (k * i + (if p.big then k - 1 - j else j)) (Char.chr byte)
        done
      end
    done;
    Bytes.unsafe_to_string out
  end

(* {1 Keys: X11's keysyms as consoled's raw mode types them} *)

(* US layout: a character's key (scan code set 1) *)
let char_scan ch =
  let lower = Char.lowercase_ascii ch in
  let find c =
    List.find_map (fun (s, base) -> match String.index_opt s c with
        | Some i -> Some (base + i) | None -> None)
      [ ("1234567890-=", 0x02); ("qwertyuiop[]", 0x10); ("asdfghjkl;'`", 0x1E);
        ("\\zxcvbnm,./", 0x2B) ] in
  match ch with
  | ' ' -> Some 0x39
  | _ -> (match find lower with
      | Some s -> Some s
      | None -> find (match ch with
          | '!' -> '1' | '@' -> '2' | '#' -> '3' | '$' -> '4' | '%' -> '5' | '^' -> '6'
          | '&' -> '7' | '*' -> '8' | '(' -> '9' | ')' -> '0' | '_' -> '-' | '+' -> '='
          | '{' -> '[' | '}' -> ']' | ':' -> ';' | '"' -> '\'' | '~' -> '`' | '|' -> '\\'
          | '<' -> ',' | '>' -> '.' | '?' -> '/' | c -> c))

let utf8 cp =
  let b = Buffer.create 4 in
  Buffer.add_utf_8_uchar b (Uchar.of_int cp);
  Buffer.contents b

type mods = { mutable shift : bool; mutable ctrl : bool; mutable alt : bool }

(* a keysym pressed: its scan code (0xE000 + byte for the grey keys), the
   text it types, the release of that text *)
let key_press m ks =
  let seq ?(shifted = false) final n release_final =
    if shifted then Some (Printf.sprintf "\027[1;2%c" final, Printf.sprintf "\027[1;2:3%c" final)
    else if release_final = '~' then Some (Printf.sprintf "\027[%d~" n, Printf.sprintf "\027[%d;1:3~" n)
    else Some (Printf.sprintf "\027[%c" final, Printf.sprintf "\027[1;1:3%c" final) in
  let text cp = Some (utf8 cp, Printf.sprintf "\027[%d;1:3u" cp) in
  let ctl c = Some (String.make 1 (Char.chr c), Printf.sprintf "\027[%d;1:3u" c) in
  let arrow final sc =
    sc, (if m.ctrl && m.alt && String.contains "ABCD" final then   (* Ctrl+Alt (+Shift): 7 (8), displayd's workspaces *)
           let k = if m.shift then 8 else 7 in
           Some (Printf.sprintf "\027[1;%d%c" k final, Printf.sprintf "\027[1;%d:3%c" k final)
         else if m.shift && String.contains "ABCDHF" final then seq ~shifted:true final 1 final
         else if m.ctrl && not m.alt then        (* Ctrl-Left...: as xterm, the modifier 5 *)
           Some (Printf.sprintf "\027[1;5%c" final, Printf.sprintf "\027[1;5:3%c" final)
         else seq final 1 final) in
  match ks with
  | 0xff08 -> Some 0x0E, ctl 0x7F                         (* BackSpace *)
  | 0xff09 when m.alt && not m.ctrl ->            (* Alt+Tab: displayd's (mynos-jiee) *)
    Some 0x0F, Some (if m.shift then "\027[9;4u", "\027[9;4:3u" else "\027[9;3u", "\027[9;3:3u")
  | 0xff09 -> Some 0x0F, ctl 9                            (* Tab *)
  | 0xff0d -> Some 0x1C, ctl 13                           (* Return *)
  | 0xff8d -> Some 0xE01C, ctl 13                         (* KP_Enter *)
  | 0xff1b -> Some 0x01, ctl 27                           (* Escape *)
  | 0xffff -> Some 0xE053, seq '~' 3 '~'                  (* Delete *)
  | 0xff63 -> Some 0xE052, seq '~' 2 '~'                  (* Insert *)
  | 0xff55 -> Some 0xE049, seq '~' 5 '~'                  (* Page_Up *)
  | 0xff56 -> Some 0xE051, seq '~' 6 '~'                  (* Page_Down *)
  | 0xff52 -> arrow 'A' (Some 0xE048)
  | 0xff54 -> arrow 'B' (Some 0xE050)
  | 0xff53 -> arrow 'C' (Some 0xE04D)
  | 0xff51 -> arrow 'D' (Some 0xE04B)
  | 0xff50 -> arrow 'H' (Some 0xE047)
  | 0xff57 ->
    if m.ctrl && m.alt then Some 0xE04F, Some ("\027[1;7F", "\027[1;7:3F")   (* the session ends *)
    else arrow 'F' (Some 0xE04F)
  (* (F1-F12: their text too, the console's (consoled: ESC [ 11..24 ~,
     xterm's numbers, 16 and 22 skipped): a window reading the keys as
     text had none of them, Ariadne's F11) *)
  | k when k >= 0xffbe && k <= 0xffc7 ->
    Some (0x3B + k - 0xffbe), seq '~' [| 11; 12; 13; 14; 15; 17; 18; 19; 20; 21 |].(k - 0xffbe) '~'   (* F1-F10 *)
  | 0xffc8 -> Some 0x57, seq '~' 23 '~' | 0xffc9 -> Some 0x58, seq '~' 24 '~'   (* F11, F12 *)
  | 0xffe1 -> Some 0x2A, None | 0xffe2 -> Some 0x36, None                   (* Shift *)
  | 0xffe3 -> Some 0x1D, None | 0xffe4 -> Some 0xE01D, None                 (* Control *)
  | 0xffe9 | 0xffe7 -> Some 0x38, None                                      (* Alt, Meta *)
  | 0xffea | 0xfe03 -> Some 0xE038, None                                    (* AltGr *)
  | 0xffeb -> Some 0xE05B, None                                             (* Super *)
  | 0xffe5 -> Some 0x3A, None                                               (* Caps_Lock *)
  | k when (k >= 0x20 && k <= 0x7E) || (k >= 0xA0 && k <= 0xFF) || (k lsr 24 = 1) ->
    let cp = if k >= 0x01000000 then k land 0xFFFFFF else k in
    let sc = if cp < 0x80 then char_scan (Char.chr cp) else None in
    if m.ctrl && not m.alt && cp < 0x80 && Char.lowercase_ascii (Char.chr cp) >= 'a'
       && Char.lowercase_ascii (Char.chr cp) <= 'z' then
      sc, ctl (Char.code (Char.lowercase_ascii (Char.chr cp)) land 0x1F)
    else if m.alt && not m.ctrl then sc, None
    else sc, text cp
  | _ -> None, None

let scan_seq ?(release = false) sc =
  let v = if sc >= 0xE000 then 0xE000 + ((sc land 0xFF) lor (if release then 0x80 else 0))
    else sc lor (if release then 0x80 else 0) in
  Printf.sprintf "\027[>%dk" v

(* {1 A client} *)

type state = {
  m : Mutex.t;
  cond : Condition.t;
  mutable requested : bool;          (* an update asked for *)
  mutable full : bool;               (* the whole screen asked for *)
  mutable recheck : bool;            (* the whole screen compared with the client's copy *)
  mutable cursor : string list option;   (* the pointer's shape, to send *)
  mutable pf : pf;
  mutable desktop_size : bool;       (* the client takes a new size *)
  mutable tight : bool;              (* the client takes Tight (7) *)
  mutable copyrect : bool;           (* the client takes CopyRect (1) *)
  mutable over : bool;
}

(* {1 What the client has: a copy, compared by tiles} *)

let tile = 16

(* a rectangle composed again: frame it, compare it tile by tile with the
   client's copy (sw wide, displayd's pixels), keep the tiles that differ
   (into the copy too); runs of them along a row of tiles merged. Each:
   (x, y, w, h, its pixels) *)
let changed shadow sw (x, y, w, h) px =
  let out = ref [] in
  let ty0 = y / tile and ty1 = (y + h - 1) / tile
  and tx0 = x / tile and tx1 = (x + w - 1) / tile in
  for ty = ty0 to ty1 do
    let cy = max y (ty * tile) and cy1 = min (y + h) ((ty + 1) * tile) in
    let run = ref None in
    let flush () = Option.iter (fun r -> out := r :: !out) !run; run := None in
    for tx = tx0 to tx1 do
      let cx = max x (tx * tile) and cx1 = min (x + w) ((tx + 1) * tile) in
      let cw = cx1 - cx in
      let differs = ref false and line = ref cy in
      while not !differs && !line < cy1 do
        let fo = ((!line - y) * w + (cx - x)) * 4 and so = (!line * sw + cx) * 4 in
        if String.sub px fo (cw * 4) <> Bytes.sub_string shadow so (cw * 4) then differs := true;
        incr line
      done;
      if !differs then begin
        for line = cy to cy1 - 1 do
          Bytes.blit_string px (((line - y) * w + (cx - x)) * 4) shadow ((line * sw + cx) * 4) (cw * 4)
        done;
        match !run with
        | Some (rx, ry, rw, rh) when rx + rw = cx -> run := Some (rx, ry, rw + cw, rh)
        | _ -> flush (); run := Some (cx, cy, cw, cy1 - cy)
      end else flush ()
    done;
    flush ()
  done;
  List.rev_map (fun (rx, ry, rw, rh) ->
      let b = Buffer.create (rw * rh * 4) in
      for line = ry to ry + rh - 1 do
        Buffer.add_string b (String.sub px (((line - y) * w + (rx - x)) * 4) (rw * 4))
      done;
      (rx, ry, rw, rh, Buffer.contents b)) !out

(* the pointer as RFB's Cursor pseudo-rectangle: its pixels in the
   client's format, then its mask (a bit a pixel, rows of whole bytes) *)
let cursor_rect pf rows =
  let h = List.length rows and w = String.length (List.hd rows) in
  let px = Buffer.create (w * h * 4) and mask = Buffer.create (h * ((w + 7) / 8)) in
  List.iter (fun row ->
      String.iter (fun ch -> Buffer.add_string px (if ch = 'X' then "\000\000\000\000" else "\255\255\255\000")) row;
      for byte = 0 to (w + 7) / 8 - 1 do
        let v = ref 0 in
        for bit = 0 to 7 do
          let i = byte * 8 + bit in
          if i < w && row.[i] <> ' ' then v := !v lor (0x80 lsr bit)
        done;
        Buffer.add_char mask (Char.chr !v)
      done) rows;
  let b = Buffer.create 64 in
  b_u16 b 0; b_u16 b 0; b_u16 b w; b_u16 b h; b_s32 b (-239);
  Buffer.contents b ^ convert pf (Buffer.contents px) ^ Buffer.contents mask

(* {1 Scrolls: CopyRect (mynos-ja48)}

   A rectangle composed again whose rows are the client's rows (its copy's)
   shifted by dy: the most common shift among sampled rows' hashes, then
   the runs of 16 rows or more that match whole. Each run moved in the
   copy as the client will (CopyRect from (x, ry + dy) to (x, ry)); the
   tiles compared after, against the moved copy: what remains. *)
let moves shadow sw (x, y, w, h) px =
  if w < 64 || h < 64 then []
  else begin
    let nrow r = String.sub px (r * w * 4) (w * 4)
    and srow r = Bytes.sub_string shadow (((y + r) * sw + x) * 4) (w * 4) in
    let old = Hashtbl.create h in
    for r = 0 to h - 1 do Hashtbl.add old (Hashtbl.hash (srow r)) r done;
    let votes = Hashtbl.create 16 in
    let r = ref 0 in
    while !r < h do
      List.iter (fun o -> let dy = o - !r in
                  if dy <> 0 then Hashtbl.replace votes dy (1 + try Hashtbl.find votes dy with Not_found -> 0))
        (Hashtbl.find_all old (Hashtbl.hash (nrow !r)));
      r := !r + 7
    done;
    match Hashtbl.fold (fun dy n best -> match best with
        | Some (_, m) when m >= n -> best | _ -> Some (dy, n)) votes None with
    | None -> []
    | Some (dy, n) when n < 3 -> ignore dy; []
    | Some (dy, _) ->
      let same r = r + dy >= 0 && r + dy < h && nrow r = srow (r + dy) in
      let runs = ref [] and start = ref (-1) in
      for r = 0 to h do
        if r < h && same r then (if !start < 0 then start := r)
        else if !start >= 0 then begin
          if r - !start >= 16 then runs := (!start, r - !start) :: !runs;
          start := -1
        end
      done;
      (* the copy moved as the client moves its pixels, the runs in the
         order they are sent: from the side the move goes away from (up:
         the top run first; down: the bottom one), so that no run reads
         rows another wrote; in a run, rows likewise *)
      let row_bytes = w * 4 in
      let runs = if dy > 0 then List.rev !runs else !runs in
      List.map (fun (r0, n) ->
          let src = y + r0 + dy and dst = y + r0 in
          for k = 0 to n - 1 do
            let i = if dy > 0 then k else n - 1 - k in
            Bytes.blit shadow (((src + i) * sw + x) * 4) shadow (((dst + i) * sw + x) * 4) row_bytes
          done;
          (x, dst, w, n, x, src)) runs
  end

(* {1 Tight (mynos-ja48)}: basic compression, no filter, stream 0 reset
   each rectangle (compd's zlib, each a whole stream); its pixels as
   TPIXELs (3 bytes: red, green, blue) for a client of 32 bits, depth 24.
   A rectangle of fewer than 2048 bytes so goes raw (a compd call costs
   more) *)
let tight_ok pf = pf.bpp = 32 && pf.truecolour && pf.rmax = 255 && pf.gmax = 255 && pf.bmax = 255

let tpixels px =
  let n = String.length px / 4 in
  let out = Bytes.create (n * 3) in
  for i = 0 to n - 1 do
    Bytes.unsafe_set out (3 * i) (String.unsafe_get px (4 * i + 2));
    Bytes.unsafe_set out (3 * i + 1) (String.unsafe_get px (4 * i + 1));
    Bytes.unsafe_set out (3 * i + 2) (String.unsafe_get px (4 * i))
  done;
  Bytes.unsafe_to_string out

let compact_len b n =
  b_u8 b ((n land 0x7F) lor (if n > 0x7F then 0x80 else 0));
  if n > 0x7F then begin
    b_u8 b (((n lsr 7) land 0x7F) lor (if n > 0x3FFF then 0x80 else 0));
    if n > 0x3FFF then b_u8 b ((n lsr 14) land 0xFF)
  end

(* one message, the lock held until its end: the clipboard's (another
   thread's) never comes in the middle of it. It leaves in pieces, as [f]
   adds to the buffer: whole in memory, a screen's raw pixels took several
   times their size (a Buffer grows by doubling), and the i386's 256 MB
   ended (mynos-qyz8) *)
let piece = 65536
let message c f =
  Mutex.protect c.wlock (fun () ->
      let b = Buffer.create piece in
      let sent () = put c (Buffer.contents b); Buffer.clear b in
      f b (fun () -> if Buffer.length b >= piece then sent ());
      sent ())

let update_header b n = b_u8 b 0; b_u8 b 0; b_u16 b n
let rect_header b x y w h encoding = b_u16 b x; b_u16 b y; b_u16 b w; b_u16 b h; b_s32 b encoding

(* the client's format and whether Tight goes: asked once a message: the
   thread that reads may change them halfway *)
let form st comp = Mutex.protect st.m (fun () ->
    st.pf, if st.tight && tight_ok st.pf then comp else None)

let tight_for comp w h = if w * h * 3 >= 2048 && w <= 2048 then comp else None

let add_rect pf comp b (x, y, w, h, px) =
  match tight_for comp w h with
  | Some comp ->
    let z = Comp.encode ~comp ~level:1 ~coding:"zlib" (tpixels px) in
    rect_header b x y w h 7;
    b_u8 b 0x01;                     (* basic, stream 0, reset *)
    compact_len b (String.length z);
    Buffer.add_string b z
  | None ->
    rect_header b x y w h 0;
    Buffer.add_string b (convert pf px)

(* what changed: the moves first (from the client's pixels as they were),
   then the rectangles *)
let send_update ?(moves = []) ?comp c st cursor rects =
  let pf, comp = form st comp in
  message c (fun b sent ->
      update_header b (List.length moves + List.length rects + (if cursor = None then 0 else 1));
      Option.iter (fun rows -> Buffer.add_string b (cursor_rect pf rows)) cursor;
      List.iter (fun (x, y, w, h, sx, sy) -> rect_header b x y w h 1; b_u16 b sx; b_u16 b sy) moves;
      List.iter (fun r -> add_rect pf comp b r; sent ()) rects)

(* the whole screen, [rows y n] the pixels of n rows from y: a band at a
   time, never all of it here. In Tight a rectangle each band, raw one
   rectangle in all *)
let band = 128
let send_screen ?comp c st cursor w h rows =
  let bands = List.init ((h + band - 1) / band) (fun i -> i * band, min band (h - i * band)) in
  let pf, comp = form st comp in
  let tight = tight_for comp w (min band h) <> None in
  message c (fun b sent ->
      update_header b ((if tight then List.length bands else 1) + (if cursor = None then 0 else 1));
      Option.iter (fun rows -> Buffer.add_string b (cursor_rect pf rows)) cursor;
      if not tight then rect_header b 0 0 w h 0;
      List.iter (fun (y, n) ->
          let px = rows y n in
          if tight then add_rect pf comp b (0, y, w, n, px)
          else Buffer.add_string b (convert pf px);
          sent ()) bands)

(* {1 The clipboard (mynos-c1xi)}

   The client's (ClientCutText) is MyNOS's (clipboard/1), and MyNOS's,
   when it changes, the client's (ServerCutText). RFB's text is Latin-1;
   a client that sends valid UTF-8 (this repository's page, /screen) is
   taken as UTF-8. What has no Latin-1 goes to the client as '?'. *)

let utf8_of_latin1 s =
  let b = Buffer.create (String.length s) in
  String.iter (fun ch -> Buffer.add_utf_8_uchar b (Uchar.of_int (Char.code ch))) s;
  Buffer.contents b

let latin1_of_utf8 s =
  let b = Buffer.create (String.length s) in
  let rec go i =
    if i < String.length s then begin
      let d = String.get_utf_8_uchar s i in
      let u = Uchar.to_int (Uchar.utf_decode_uchar d) in
      Buffer.add_char b (if u < 0x100 then Char.chr u else '?');
      go (i + Uchar.utf_decode_length d)
    end in
  go 0;
  Buffer.contents b

let client_text s =
  let s = if String.is_valid_utf_8 s then s else utf8_of_latin1 s in
  (* a client's line ends may be CR LF: MyNOS's are LF *)
  String.concat "\n" (List.map (fun l ->
      let n = String.length l in
      if n > 0 && l.[n - 1] = '\r' then String.sub l 0 (n - 1) else l)
      (String.split_on_char '\n' s))

let server_cut_text c text =
  let t = latin1_of_utf8 text in
  let b = Buffer.create (8 + String.length t) in
  b_u8 b 3; b_u8 b 0; b_u16 b 0; b_s32 b (String.length t); Buffer.add_string b t;
  send c (Buffer.contents b)

(* MyNOS's clipboard looked at every second: sent when it changes (what
   the client gave it is not sent back) *)
let clip_watch c over last =
  while not (over ()) do
    Mynos.sleep 1.0;
    match Clipboard.get () with
    | t when t <> "" && t <> Atomic.get last ->
      Atomic.set last t;
      (try server_cut_text c t with _ -> ())
    | _ -> ()
  done

let updater c st viewer size =
  let size = ref size in
  (* the client's copy: nothing yet (a byte no pixel has: all differ) *)
  let fresh (w, h) = Bytes.make (w * h * 4) '\255' in
  let shadow = ref (fresh !size) in
  (* compd for Tight: none (an older system), raw then *)
  let comp = try Some (Comp.connect ()) with _ -> None in
  let rec loop () =
    Mutex.lock st.m;
    while not st.requested && not st.over do Condition.wait st.cond st.m done;
    let over = st.over and full = st.full and recheck = st.recheck and cursor = st.cursor in
    st.full <- false; st.recheck <- false; st.cursor <- None;
    Mutex.unlock st.m;
    if not over then begin
      let ch = Display.changes ~timeout:(if full || recheck || cursor <> None then -1. else 0.5) viewer in
      if not ch.Display.active then loop ()
      else if (ch.width, ch.height) <> !size then begin
        if not st.desktop_size then failwith "the screen changed size, and the client takes no new size";
        size := (ch.width, ch.height);
        shadow := fresh !size;
        Mutex.protect st.m (fun () -> st.requested <- false);
        let b = Buffer.create 16 in
        b_u8 b 0; b_u8 b 0; b_u16 b 1; b_u16 b 0; b_u16 b 0; b_u16 b ch.width; b_u16 b ch.height; b_s32 b (-223);
        send c (Buffer.contents b);
        loop ()
      end else begin
        let w, h = !size in
        let copyrect = Mutex.protect st.m (fun () -> st.copyrect) in
        let mv = ref [] in
        if full then begin
          Mutex.protect st.m (fun () -> st.requested <- false);
          (* (what changes between two bands, displayd's next changes say;
             the screen's size too: a band it no longer has is black, for
             the client waits for its pixels) *)
          send_screen ?comp c st cursor w h (fun y n ->
              let px = try Display.frame viewer 0 y w n
                with Ipc.Remote_error _ -> String.make (w * n * 4) '\000' in
              Bytes.blit_string px 0 !shadow (y * w * 4) (String.length px);
              px)
        end else begin
          let rects =
            (* all framed, the moves found against the client's copy as
               it is, then the tiles that still differ *)
            let framed = List.map (fun (x, y, rw, rh) -> ((x, y, rw, rh), Display.frame viewer x y rw rh))
                (if recheck then [ (0, 0, w, h) ] else
                   (* (within the screen: a displayd before 2026-12-21 gave
                      rectangles past its edge, whose frames it refused) *)
                   List.filter_map (fun (x, y, rw, rh) ->
                       let x0 = max 0 x and y0 = max 0 y in
                       let x1 = min w (x + rw) and y1 = min h (y + rh) in
                       if x1 > x0 && y1 > y0 then Some (x0, y0, x1 - x0, y1 - y0) else None) ch.rects) in
            if copyrect then mv := List.concat_map (fun (r, px) -> moves !shadow w r px) framed;
            List.concat_map (fun (r, px) -> changed !shadow w r px) framed in
          if rects <> [] || !mv <> [] || cursor <> None then begin
            Mutex.protect st.m (fun () -> st.requested <- false);
            send_update ~moves:!mv ?comp c st cursor rects
          end
        end;
        loop ()
      end
    end in
  loop ()

let serve c =
  (* the protocol's version, the security (None), the client's init *)
  send c "RFB 003.008\n";
  let v = need c 12 in
  let minor = try int_of_string (String.sub v 8 3) with _ -> 8 in
  if minor >= 7 then begin
    send c "\001\001";                          (* one type: None *)
    if u8 c <> 1 then failwith "the client chose no known security";
    if minor >= 8 then send c "\000\000\000\000"
  end else send c "\000\000\000\001";
  ignore (u8 c);                                (* shared: one client anyway *)
  let viewer = Display.screen_open ~input:true () in
  Fun.protect ~finally:(fun () -> Display.screen_close viewer) (fun () ->
      let rec session () =
        let ch = Display.changes ~timeout:5. viewer in
        if ch.Display.active then ch
        else (vlog "waiting for the graphical session"; session ()) in
      let ch = session () in
      let w, h = ch.width, ch.height in
      let b = Buffer.create 64 in
      b_u16 b w; b_u16 b h; Buffer.add_string b (pf_bytes native);
      let name = "MyNOS" in
      b_s32 b (String.length name); Buffer.add_string b name;
      send c (Buffer.contents b);
      let st = { m = Mutex.create (); cond = Condition.create (); requested = false; full = false;
                 recheck = false; cursor = None; pf = native; desktop_size = false; over = false;
                 tight = false; copyrect = false } in
      let up = Domain.spawn (fun () ->
          try updater c st viewer (w, h)
          with e -> vlog ("updates: " ^ Printexc.to_string e);
            Mutex.protect st.m (fun () -> st.over <- true);
            (try Net.call c.w (Net.Close c.sock) with _ -> ())) in
      (* the clipboard: what it holds now is not sent, only its changes *)
      let last_clip = Atomic.make (Clipboard.get ()) in
      let clip = Domain.spawn (fun () ->
          clip_watch c (fun () -> Mutex.protect st.m (fun () -> st.over)) last_clip) in
      let mods = { shift = false; ctrl = false; alt = false } in
      let own = ref false and shape = ref None in
      let held : (int, string) Hashtbl.t = Hashtbl.create 8 in
      let buttons = ref 0 in
      let finish () =
        Mutex.protect st.m (fun () -> st.over <- true; Condition.broadcast st.cond);
        Domain.join up;
        Domain.join clip in
      (try
         while not (Mutex.protect st.m (fun () -> st.over)) do
           match u8 c with
           | 0 -> ignore (need c 3); let p = read_pf c in
             if not p.truecolour then failwith "a colour map: not supported";
             Mutex.protect st.m (fun () ->
                 st.pf <- p; st.full <- true;
                 (* the cursor's pixels too, in the new format *)
                 if st.cursor = None && !own then st.cursor <- !shape)
           | 2 -> ignore (need c 1);
             let n = u16 c in
             Mutex.protect st.m (fun () -> st.tight <- false; st.copyrect <- false);
             let cursor = ref false in
             for _ = 1 to n do
               match s32 c with
               | -223 -> Mutex.protect st.m (fun () -> st.desktop_size <- true)
               | -239 -> cursor := true
               | 7 -> Mutex.protect st.m (fun () -> st.tight <- true)
               | 1 -> Mutex.protect st.m (fun () -> st.copyrect <- true)
               | _ -> ()
             done;
             (* the client draws the pointer: displayd leaves it out of
                our frames, the client's copy compared again *)
             if !cursor && not !own then begin
               let rows = Display.own_pointer viewer in
               own := true; shape := Some rows;
               Mutex.protect st.m (fun () -> st.cursor <- Some rows; st.recheck <- true)
             end
           | 3 ->
             let incremental = u8 c <> 0 in
             ignore (need c 8);
             Mutex.protect st.m (fun () ->
                 st.requested <- true;
                 if not incremental then st.full <- true;
                 Condition.broadcast st.cond)
           | 4 ->
             let down = u8 c <> 0 in
             ignore (need c 2);
             let ks = s32 c in                 (* (a keysym: under 2^25) *)
             (match ks with
              | 0xffe1 | 0xffe2 -> mods.shift <- down
              | 0xffe3 | 0xffe4 -> mods.ctrl <- down
              | 0xffe9 | 0xffea | 0xffe7 -> mods.alt <- down
              | _ -> ());
             if down then begin
               let sc, t = key_press mods ks in
               let keys = (match sc with Some s -> scan_seq s | None -> "")
                          ^ (match t with Some (p, _) -> p | None -> "") in
               (match t with Some (_, r) -> Hashtbl.replace held ks r | None -> ());
               if keys <> "" then Display.inject_keys viewer keys
             end else begin
               let sc, _ = key_press mods ks in
               let release = match Hashtbl.find_opt held ks with
                 | Some r -> Hashtbl.remove held ks; r | None -> "" in
               let keys = (match sc with Some s -> scan_seq ~release:true s | None -> "") ^ release in
               if keys <> "" then Display.inject_keys viewer keys
             end
           | 5 ->
             let mask = u8 c in
             let x = u16 c and y = u16 c in
             let b = (if mask land 1 <> 0 then 1 else 0) lor (if mask land 2 <> 0 then 4 else 0)
                     lor (if mask land 4 <> 0 then 2 else 0) in
             let pressed bit = mask land bit <> 0 && !buttons land bit = 0 in
             let wheel = if pressed 8 then 1 else if pressed 16 then -1 else 0 in
             buttons := mask;
             Display.inject_pointer ~wheel viewer x y b
           | 6 -> ignore (need c 3);                (* the client's clipboard: MyNOS's *)
             let n = s32 c in
             let t = client_text (need c n) in
             Atomic.set last_clip t;
             Clipboard.set t
           | t -> failwith (Printf.sprintf "unknown message %d" t)
         done
       with e -> finish (); raise e);
      finish ())

(* why the client on [sock], from [addr], is not let in; None: it is *)
let refused net also sock addr =
  match Net.call net (Net.Peers sock) with
  | [] when List.mem addr also -> None
  | [] -> Some "this machine only (use ssh -L)"
  | pids ->
    Option.map (fun who -> "only ssh -L and httpd's page, not " ^ who)
      (List.find_map (Person.refused [ "nettools"; "httpd" ]) pids)
  | exception e -> Some (Printexc.to_string e)

let () =
  let port = ref 5900 and also = ref [] in
  let rec opts = function
    | "-p" :: p :: rest -> port := int_of_string p; opts rest
    | "-a" :: a :: rest -> also := a :: !also; opts rest
    | "-v" :: rest -> verbose := true; opts rest
    | [] -> ()
    | _ -> prerr_endline "usage: vncd [-p PORT] [-a ADDRESS] [-v]"; exit 2 in
  opts (List.tl (Array.to_list Sys.argv));
  let net = Net.connect () in
  let ls = try Net.call net (Net.Listen !port)
    with e -> prerr_endline ("vncd: port " ^ string_of_int !port ^ ": " ^ Printexc.to_string e); exit 1 in
  log (Printf.sprintf "listening on port %d, for this machine only (ssh -L %d:127.0.0.1:%d)"
         !port !port !port);
  (* the client served: its socket, and whether its serving has ended *)
  let current = ref None and cur_lock = Mutex.create () in
  while true do
    match Net.call net (Net.Accept ls) with
    | exception e -> log ("accept: " ^ Printexc.to_string e); Mynos.sleep 1.0
    | (sock, addr, rport) ->
      match refused net !also sock addr with
      | Some why ->
        log (Printf.sprintf "%s:%d refused: %s" addr rport why);
        (try Net.call net (Net.Close sock) with _ -> ())
      | None ->
        (* one at a time: the one before goes (closed: its serving ends),
           the new one is served once it has *)
        let before = Mutex.protect cur_lock (fun () -> !current) in
        Option.iter (fun (old, _) ->
            log "a new client: the one before closed";
            (try Net.call net (Net.Close old) with _ -> ())) before;
        let ended = Atomic.make false in
        Mutex.protect cur_lock (fun () -> current := Some (sock, ended));
        let wait_for = Option.map snd before in
        ignore (Domain.spawn (fun () ->
            (match wait_for with
             | Some e ->
               let rec wait n = if not (Atomic.get e) && n > 0 then (Mynos.sleep 0.1; wait (n - 1)) in
               wait 100
             | None -> ());
            let c = { sock; r = Net.connect (); w = Net.connect (); buf = ""; pos = 0;
                      wlock = Mutex.create () } in
            log (Printf.sprintf "a client (%s:%d)" addr rport);
            (try serve c with
             | End_of_file -> log "the client left"
             | e -> log ("the client: " ^ Printexc.to_string e));
            (try Net.call c.w (Net.Close sock) with _ -> ());
            Atomic.set ended true;
            Mutex.protect cur_lock (fun () ->
                match !current with
                | Some (s, _) when s = sock -> current := None
                | _ -> ())))
  done
