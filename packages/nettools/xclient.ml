(* The little of the X11 protocol that xbridge speaks: windows whose
   content is a pixmap on the server's side (an Expose is answered from
   there, no pixels sent again), pictures into it, the events. Core
   requests only, little-endian; no Xlib. *)

let b8 n = String.make 1 (Char.chr (n land 255))
let b16 n = let b = Bytes.create 2 in Bytes.set_uint16_le b 0 (n land 0xFFFF); Bytes.unsafe_to_string b
let b32 n = let b = Bytes.create 4 in Bytes.set_int32_le b 0 (Int32.of_int n); Bytes.unsafe_to_string b
let u8 s i = Char.code s.[i]
let u16 = String.get_uint16_le
let i16 = String.get_int16_le
let u32 s i = Int32.to_int (String.get_int32_le s i)      (* ids: under 2^29 *)
let pad s = s ^ String.make ((4 - String.length s land 3) land 3) '\000'

exception Closed of string

type t = {
  fd : Unix.file_descr;
  m : Mutex.t;                          (* a request is written whole *)
  mutable seq : int;                    (* requests sent *)
  mutable free_id : int;
  id_step : int;
  root : int;
  width : int;
  height : int;
  max : int;                            (* a request's bytes, at most *)
  swap : bool;                          (* its pictures big-endian *)
  bitmap_pad : int;                     (* its bitmaps: a row's bits, a multiple of *)
  bitmap_msb : bool;                    (* the leftmost pixel the highest bit *)
  first_key : int;
  last_key : int;
  mutable keys : int array array;       (* by key code: its keysyms *)
  mutable xkb_event : int;              (* XKEYBOARD's events' number; 0: none *)
  atoms : (string, int) Hashtbl.t;
  mutable gc : int;                     (* white; copies *)
  mutable paint : int;                  (* put's: its colours change, under [painting] *)
  painting : Mutex.t;
  mutable cursors : int array;          (* display/1's shapes *)
  mutable buffered : string;            (* read, not taken yet *)
  mutable gone : bool;                 (* nobody reads: no reply will come *)
  asked : (int, string option -> unit) Hashtbl.t;   (* replies awaited, by their request's number *)
  mutable mail : int;                   (* a window never shown: the selections' *)
}

let read_n t n =
  let b = Buffer.create n in
  Buffer.add_string b t.buffered;
  let chunk = Bytes.create 16384 in
  while Buffer.length b < n do
    match Unix.read t.fd chunk 0 (Bytes.length chunk) with
    | 0 -> raise (Closed "the X server closed the connection")
    | k -> Buffer.add_subbytes b chunk 0 k
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> ()
    | exception Unix.Unix_error (e, _, _) -> raise (Closed (Unix.error_message e))
  done;
  let s = Buffer.contents b in
  t.buffered <- String.sub s n (String.length s - n);
  String.sub s 0 n

(* whether a whole event is there already, or comes within [secs] *)
let rec more t secs =
  String.length t.buffered >= 32
  || (match Unix.select [ t.fd ] [] [] secs with
      | [ _ ], _, _ ->
        let b = Bytes.create 4096 in
        (match Unix.read t.fd b 0 4096 with
         | 0 -> false
         | k -> t.buffered <- t.buffered ^ Bytes.sub_string b 0 k; more t secs)
      | _ -> false
      | exception Unix.Unix_error _ -> false)

(* a request: its number, the byte after it, the rest (padded here);
   [reply] is given its reply by the thread that reads, or None *)
let request ?reply t op data body =
  let body = pad body in
  let n = String.length body / 4 + 1 in
  Mutex.lock t.m;
  Fun.protect ~finally:(fun () -> Mutex.unlock t.m) (fun () ->
      if t.gone then raise (Closed "disconnected");
      t.seq <- t.seq + 1;
      Option.iter (Hashtbl.replace t.asked (t.seq land 0xFFFF)) reply;
      try Ssh_x11.write_all t.fd (b8 op ^ b8 data ^ b16 n ^ body)
      with Unix.Unix_error (e, _, _) -> raise (Closed (Unix.error_message e)))

(* the next message: an error, a reply (whole) or an event *)
let next t =
  let h = read_n t 32 in
  if u8 h 0 = 1 then h ^ read_n t (4 * u32 h 4) else h

(* a reply or an error that came: to who asked *)
let answer t msg =
  let n = u16 msg 2 in
  Mutex.lock t.m;
  let f = Hashtbl.find_opt t.asked n in
  Hashtbl.remove t.asked n;
  Mutex.unlock t.m;
  Option.iter (fun f -> f (if u8 msg 0 = 1 then Some msg else None)) f

(* a reply, while the connection is being made: nothing else is awaited *)
let rec reply t = let m = next t in match u8 m 0 with
  | 1 -> Some m | 0 -> None | _ -> reply t

let new_id t =
  Mutex.lock t.m;
  let id = t.free_id in
  t.free_id <- id + t.id_step;
  Mutex.unlock t.m; id

let set_keys t m =
  let per = u8 m 1 in
  t.keys <- Array.init (t.last_key - t.first_key + 1) (fun k ->
      Array.init per (fun i -> u32 m (32 + 4 * (k * per + i))))
let which_keys t = b8 t.first_key ^ b8 (t.last_key - t.first_key + 1)
let ask_keys t = request t 101 0 (which_keys t) ~reply:(Option.iter (set_keys t))

let atom t name = Hashtbl.find t.atoms name
let names = [ "WM_PROTOCOLS"; "WM_DELETE_WINDOW"; "UTF8_STRING"; "_NET_WM_NAME"; "_NET_WM_STATE";
              "_NET_WM_STATE_FULLSCREEN"; "CLIPBOARD"; "TARGETS"; "INCR"; "TEXT"; "text/plain";
              "text/plain;charset=utf-8"; "image/png"; "MYNOS_SELECTION" ]

(* the shapes' pictures in X's font of cursors: an arrow, a hand, an I-beam *)
let glyphs = [| 68; 60; 152 |]

let connect path (proto, data) =
  let fd = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  try
    Unix.connect fd (Unix.ADDR_UNIX path);
    Ssh_x11.write_all fd (b8 (Char.code 'l') ^ b8 0 ^ b16 11 ^ b16 0 ^ b16 (String.length proto)
                          ^ b16 (String.length data) ^ b16 0 ^ pad proto ^ pad data);
    let t0 = { fd; m = Mutex.create (); seq = 0; free_id = 0; id_step = 1; root = 0; width = 0; height = 0;
               max = 0; swap = false; bitmap_pad = 32; bitmap_msb = false; first_key = 8; last_key = 255; keys = [||]; xkb_event = 0; atoms = Hashtbl.create 8;
               gc = 0; paint = 0; painting = Mutex.create (); cursors = [||]; buffered = "";
               asked = Hashtbl.create 8; gone = false; mail = 0 } in
    let h = read_n t0 8 in
    let rest = read_n t0 (4 * u16 h 6) in
    if u8 h 0 <> 1 then
      raise (Closed ("refused: " ^ String.trim (String.sub rest 0 (min (u8 h 1) (String.length rest)))));
    (* (offsets without the first 8 bytes) *)
    let base = u32 rest 4 and mask = u32 rest 8 and vendor = u16 rest 16 in
    let formats = u8 rest 21 in
    let f = 32 + ((vendor + 3) land lnot 3) in
    let s = f + 8 * formats in
    let depth = u8 rest (s + 38) in
    let bits = List.find_map (fun i -> if u8 rest (f + 8 * i) = depth then Some (u8 rest (f + 8 * i + 1)) else None)
        (List.init formats Fun.id) in
    if depth <> 24 || bits <> Some 32 then
      raise (Closed (Printf.sprintf "its screen has %d bits a pixel, not 24" depth));
    let t = { t0 with free_id = base; id_step = mask land (- mask); root = u32 rest s;
                      width = u16 rest (s + 20); height = u16 rest (s + 22);
                      max = min (4 * u16 rest 18) 131072; swap = u8 rest 22 = 1;
                      bitmap_pad = u8 rest 25; bitmap_msb = u8 rest 23 = 1;
                      first_key = u8 rest 26; last_key = u8 rest 27; buffered = t0.buffered } in
    List.iter (fun n -> request t 16 0 (b16 (String.length n) ^ b16 0 ^ n)) names;
    List.iter (fun n -> match reply t with
        | Some m -> Hashtbl.replace t.atoms n (u32 m 8)
        | None -> raise (Closed "no atoms")) names;
    request t 101 0 (which_keys t);
    Option.iter (set_keys t) (reply t);
    (* a key held says itself again without releases in between, if the
       server has XKEYBOARD (else xbridge sorts them out) *)
    request t 98 0 (b16 9 ^ b16 0 ^ "XKEYBOARD");
    (match reply t with
     | Some m when u8 m 8 = 1 ->
       let xkb = u8 m 9 in
       request t xkb 0 (b16 1 ^ b16 0);
       ignore (reply t);
       request t xkb 21 (b16 0x100 ^ b16 0 ^ b32 1 ^ b32 1 ^ b32 0 ^ b32 0 ^ b32 0);
       ignore (reply t);
       (* who uses it is told by its events of another layout, not by
          MappingNotify: a new keyboard, a new map *)
       request t xkb 1 (b16 0x100 ^ b16 3 ^ b16 0 ^ b16 3 ^ b16 0xFF ^ b16 0xFF);
       t.xkb_event <- u8 m 10
     | _ -> ());
    t.gc <- new_id t;
    (* foreground white; no GraphicsExposures *)
    request t 55 0 (b32 t.gc ^ b32 t.root ^ b32 0x10004 ^ b32 0xFFFFFF ^ b32 0);
    t.paint <- new_id t;
    request t 55 0 (b32 t.paint ^ b32 t.root ^ b32 0x10000 ^ b32 0);
    let font = new_id t in
    request t 45 0 (b32 font ^ b16 6 ^ b16 0 ^ "cursor");
    let shapes = Array.map (fun g ->
        let c = new_id t in
        request t 94 0 (b32 c ^ b32 font ^ b32 font ^ b16 g ^ b16 (g + 1)
                        ^ b16 0 ^ b16 0 ^ b16 0 ^ b16 0xFFFF ^ b16 0xFFFF ^ b16 0xFFFF);
        c) glyphs in
    (* none: a cursor of one pixel, its mask empty *)
    let p = new_id t in
    let g = new_id t in
    let none = new_id t in
    request t 53 1 (b32 p ^ b32 t.root ^ b16 1 ^ b16 1);
    request t 55 0 (b32 g ^ b32 p ^ b32 4 ^ b32 0);
    request t 70 0 (b32 p ^ b32 g ^ b16 0 ^ b16 0 ^ b16 1 ^ b16 1);
    request t 93 0 (b32 none ^ b32 p ^ b32 p ^ String.make 12 '\000' ^ b16 0 ^ b16 0);
    t.cursors <- Array.append shapes [| none |];
    t.mail <- new_id t;
    request t 1 0 (b32 t.mail ^ b32 t.root ^ b16 0 ^ b16 0 ^ b16 1 ^ b16 1 ^ b16 0 ^ b16 1 ^ b32 0
                   ^ b32 0x800 ^ b32 0x400000);
    t
  with
  | Unix.Unix_error (e, _, _) -> Unix.close fd; raise (Closed (Unix.error_message e))
  | Invalid_argument _ -> Unix.close fd; raise (Closed "not an X server")
  | e -> Unix.close fd; raise e

(* the thread that reads sees the end, and closes *)
let shut t = try Unix.shutdown t.fd Unix.SHUTDOWN_ALL with Unix.Unix_error _ -> ()

(* returns once the server has done all it was asked so far, or is gone
   ([disconnected]) *)
let wait_done t =
  let m = Mutex.create () and c = Condition.create () and over = ref false in
  request t 43 0 "" ~reply:(fun _ -> Mutex.protect m (fun () -> over := true; Condition.signal c));
  Mutex.protect m (fun () -> while not !over do Condition.wait c m done)

(* by the thread that read, at its end: nobody waits for a reply any more *)
let disconnected t =
  Mutex.lock t.m;
  t.gone <- true;
  let waiting = List.of_seq (Hashtbl.to_seq_values t.asked) in
  Hashtbl.reset t.asked;
  Mutex.unlock t.m;
  List.iter (fun f -> f None) waiting

let property t win name kind format data =
  let n = String.length data / (format / 8) in
  request t 18 0 (b32 win ^ b32 name ^ b32 kind ^ b8 format ^ "\000\000\000" ^ b32 n ^ data)

let set_title t win title =
  property t win (atom t "_NET_WM_NAME") (atom t "UTF8_STRING") 8 title;
  property t win 39 31 8 (String.map (fun c -> if c < ' ' || c > '~' then '?' else c) title)

(* the sizes a window manager may give it: from [least], or, None, only its own *)
let set_sizes t win ?place ~least (w, h) =
  let flags, (a, b), (c, d) = match least with
    | Some l -> 16, l, (0, 0)
    | None -> 48, (w, h), (w, h) in
  let flags = if place = None then flags else flags lor 1 in
  let x, y = Option.value place ~default:(0, 0) in
  property t win 40 41 32
    (String.concat "" (List.map b32 ([ flags; x; y; w; h; a; b; c; d ] @ List.init 9 (fun _ -> 0))))

(* keys, buttons, the pointer, exposures, its structure, the focus *)
let event_mask = 0x1 lor 0x2 lor 0x4 lor 0x8 lor 0x40 lor 0x8000 lor 0x20000 lor 0x200000

let create_window t ~title (w, h) =
  let win = new_id t in
  request t 1 0 (b32 win ^ b32 t.root ^ b16 0 ^ b16 0 ^ b16 w ^ b16 h ^ b16 0 ^ b16 1 ^ b32 0
                 ^ b32 0x810 ^ b32 1 ^ b32 event_mask);
  property t win 67 31 8 "mynos\000MyNOS\000";
  property t win (atom t "WM_PROTOCOLS") 4 32 (b32 (atom t "WM_DELETE_WINDOW"));
  set_title t win title;
  set_sizes t win ~least:None (w, h);
  win

let map t win = request t 8 0 (b32 win)
let destroy_window t win = request t 4 0 (b32 win)
let free_pixmap t p = request t 54 0 (b32 p)
let move t win x y = request t 12 0 (b32 win ^ b16 3 ^ b16 0 ^ b32 x ^ b32 y)
let resize t win w h = request t 12 0 (b32 win ^ b16 12 ^ b16 0 ^ b32 w ^ b32 h)
let set_cursor t win shape = request t 2 0 (b32 win ^ b32 0x4000 ^ b32 t.cursors.(shape))

(* a white one *)
let create_pixmap t (w, h) =
  let p = new_id t in
  request t 53 24 (b32 p ^ b32 t.root ^ b16 w ^ b16 h);
  request t 70 0 (b32 p ^ b32 t.gc ^ b16 0 ^ b16 0 ^ b16 w ^ b16 h);
  p

let copy t ~src ~dst (x, y) (w, h) =
  request t 62 0 (b32 src ^ b32 dst ^ b32 t.gc ^ b16 x ^ b16 y ^ b16 x ^ b16 y ^ b16 w ^ b16 h)

(* A picture to send: most of a window is of one colour, or of two (a
   text), and pixels cost 4 bytes each through ssh. In rows of blocks of
   16 x 16, neighbours of the same kind together: [Fill]ed with a colour;
   [Bits], of two colours, a bit a pixel (1: the second); [Pixels] else.
   Each with its place and size in the picture *)
type piece =
  | Fill of int * (int * int * int * int)
  | Bits of int * int * (int * int * int * int)
  | Pixels of (int * int * int * int)

let block = 16

let pieces (w, h) pixels =
  let at x y = Int32.to_int (String.get_int32_le pixels (4 * (y * w + x))) land 0xFFFFFF in
  (* a block's colours: (a, a) one, (a, b) two, (-1, -1) more *)
  let colours x0 y0 bw bh =
    let a = at x0 y0 in
    let b = ref a in
    (try
       (* (a row as the first: none new) *)
       let row y = String.sub pixels (4 * (y * w + x0)) (4 * bw) in
       let first = row y0 in
       for y = y0 to y0 + bh - 1 do
         if y = y0 || row y <> first then for x = x0 to x0 + bw - 1 do
           let c = at x y in
           if c <> a && c <> !b then if !b = a then b := c else raise Exit
         done
       done
     with Exit -> b := -1);
    if !b < 0 then -1, -1 else a, !b in
  let out = ref [] in
  let y = ref 0 in
  while !y < h do
    let bh = min block (h - !y) in
    (* the run so far: its colours, where it began *)
    let a = ref (-2) and b = ref (-2) and from = ref 0 in
    let close x =
      if x > !from then begin
        let r = !from, !y, x - !from, bh in
        out := (if !a < 0 then Pixels r else if !a = !b then Fill (!a, r) else Bits (!a, !b, r)) :: !out
      end;
      from := x in
    let x = ref 0 in
    while !x < w do
      let bw = min block (w - !x) in
      let c, d = colours !x !y bw bh in
      if c < 0 || !a < 0 then begin
        if c <> !a then begin close !x; a := c; b := d end
      end else if c = d && (c = !a || c = !b) && !a <> !b then ()        (* one of the text's two *)
      else if c = d && !a = !b && c = !a then ()
      else if (c = !a && d = !b) || (c = !b && d = !a) then ()
      else begin close !x; a := c; b := d end;
      x := !x + bw
    done;
    close w;
    (* the same fill as the row's above: one, taller *)
    (match !out with
     | Fill (c, (0, y1, w1, h1)) :: Fill (c', (0, y0, w0, h0)) :: rest
       when c = c' && w1 = w && w0 = w && y0 + h0 = y1 -> out := Fill (c, (0, y0, w, h0 + h1)) :: rest
     | _ -> ());
    y := !y + bh
  done;
  List.rev !out

(* a [Bits] piece's rows, each to a multiple of [unit] bits, the leftmost
   pixel the first bit of its byte: the lowest ([msb]: the highest) *)
let bitmap (w, _) pixels second (x0, y0, bw, bh) ~unit ~msb =
  let row = (bw + unit - 1) / unit * (unit / 8) in
  let b = Bytes.make (row * bh) '\000' in
  for y = 0 to bh - 1 do
    for x = 0 to bw - 1 do
      if Int32.to_int (String.get_int32_le pixels (4 * ((y0 + y) * w + x0 + x))) land 0xFFFFFF = second then begin
        let i = y * row + x lsr 3 in
        let bit = if msb then 0x80 lsr (x land 7) else 1 lsl (x land 7) in
        Bytes.unsafe_set b i (Char.unsafe_chr (Char.code (Bytes.unsafe_get b i) lor bit))
      end
    done
  done;
  Bytes.unsafe_to_string b

(* display/1's pixels, 32 bits little-endian, onto a pixmap *)
let put t dst (x, y) (w, h) pixels =
  let image format depth (px, py, pw, ph) data =
    request t 72 format (b32 dst ^ b32 t.paint ^ b16 pw ^ b16 ph ^ b16 (x + px) ^ b16 (y + py)
                         ^ b8 0 ^ b8 depth ^ b16 0 ^ data) in
  (* the colours, then what is drawn with them: windows are put by a
     thread each, and none may change them in between *)
  let coloured f = Mutex.lock t.painting; Fun.protect ~finally:(fun () -> Mutex.unlock t.painting) f in
  List.iter (function
      | Fill (c, (px, py, pw, ph)) ->
        coloured (fun () ->
            request t 56 0 (b32 t.paint ^ b32 4 ^ b32 c);
            request t 70 0 (b32 dst ^ b32 t.paint ^ b16 (x + px) ^ b16 (y + py) ^ b16 pw ^ b16 ph))
      | Bits (a, b, r) when t.swap = t.bitmap_msb ->
        let bits = bitmap (w, h) pixels b r ~unit:t.bitmap_pad ~msb:t.bitmap_msb in
        coloured (fun () ->
            request t 56 0 (b32 t.paint ^ b32 12 ^ b32 b ^ b32 a);
            image 0 1 r bits)
      (* (a bitmap whose bytes and bits go opposite ways: as pixels) *)
      | Bits (_, _, (px, py, pw, ph)) | Pixels (px, py, pw, ph) ->
        (* as many rows as a request holds *)
        let rows = max 1 ((t.max - 24) / (4 * pw)) in
        let rec go r =
          if r < ph then begin
            let k = min rows (ph - r) in
            let b = Bytes.create (4 * pw * k) in
            for i = 0 to k - 1 do Bytes.blit_string pixels (4 * ((py + r + i) * w + px)) b (4 * pw * i) (4 * pw) done;
            if t.swap then
              for i = 0 to pw * k - 1 do Bytes.set_int32_be b (4 * i) (Bytes.get_int32_le b (4 * i)) done;
            image 2 24 (px, py + r, pw, k) (Bytes.unsafe_to_string b);
            go (r + k)
          end in
        go 0) (pieces (w, h) pixels)

let fullscreen t win on =
  let msg = b8 33 ^ b8 32 ^ b16 0 ^ b32 win ^ b32 (atom t "_NET_WM_STATE") ^ b32 (if on then 1 else 0)
            ^ b32 (atom t "_NET_WM_STATE_FULLSCREEN") ^ b32 0 ^ b32 1 ^ b32 0 in
  request t 25 0 (b32 t.root ^ b32 0x180000 ^ msg)

(* {1 Keys} *)

let upper ks =
  if (ks >= 0x61 && ks <= 0x7A) || (ks >= 0xE0 && ks <= 0xFE && ks <> 0xF7) then ks - 0x20 else ks

(* the keypad's keysyms, and others, as the ones Keysym knows *)
let plain ks =
  if ks >= 0xFFAA && ks <= 0xFFB9 then ks - 0xFF80                      (* KP * + , - . / 0-9 *)
  else match ks with
    | 0xFF95 -> 0xFF50 | 0xFF96 -> 0xFF51 | 0xFF97 -> 0xFF52 | 0xFF98 -> 0xFF53
    | 0xFF99 -> 0xFF54 | 0xFF9A -> 0xFF55 | 0xFF9B -> 0xFF56 | 0xFF9C -> 0xFF57
    | 0xFF9E -> 0xFF63 | 0xFF9F -> 0xFFFF
    | 0xFE20 -> 0xFF09                                                  (* Shift-Tab *)
    | 0x20AC -> 0x010020AC                                              (* the euro *)
    | k -> k

(* a key code with those modifiers held: its keysym, 0 if none *)
let keysym t code state =
  let k = code - t.first_key in
  if k < 0 || k >= Array.length t.keys then 0
  else begin
    let syms = t.keys.(k) in
    let sym i = if i < Array.length syms then syms.(i) else 0 in
    let shift = state land 1 <> 0 and lock = state land 2 <> 0 and num = state land 16 <> 0 in
    if sym 1 >= 0xFF80 && sym 1 <= 0xFFBD && num then plain (sym (if shift then 0 else 1))
    else begin
      let col = if state land 0x80 <> 0 && sym 4 <> 0 then 4
        else if state lsr 13 land 3 = 1 && sym 2 <> 0 then 2 else 0 in
      let ks = if shift then (match sym (col + 1) with 0 -> upper (sym col) | s -> s) else sym col in
      plain (if lock then (if shift then ks else upper ks) else ks)
    end
  end

(* a key's scan code by its place, when the server's key codes are
   Linux's (8 more than the kernel's: Escape 9, Up 111); None: by its
   keysym, as on a US keyboard *)
let scan t code =
  let first c = let k = c - t.first_key in
    if k >= 0 && k < Array.length t.keys && t.keys.(k) <> [||] then t.keys.(k).(0) else 0 in
  if first 9 <> 0xFF1B || first 111 <> 0xFF52 then None
  else match code - 8 with
    | k when k >= 1 && k <= 88 -> Some k
    | 96 -> Some 0xE01C | 97 -> Some 0xE01D | 98 -> Some 0xE035 | 100 -> Some 0xE038
    | k when k >= 102 && k <= 111 ->
      Some [| 0xE047; 0xE048; 0xE049; 0xE04B; 0xE04D; 0xE04F; 0xE050; 0xE051; 0xE052; 0xE053 |].(k - 102)
    | 125 -> Some 0xE05B
    | _ -> None
