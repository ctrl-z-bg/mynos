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
   No VNC password, then (the security type "None"). -a lets ADDRESS
   connect too, with no password: QEMU's host, 10.0.2.2, reaching MyNOS
   through a forwarding of QEMU's (the tests). One client at a
   time. Pixels raw (no compression), updates of what changed; the
   client's pixel format honoured (true colour). While a client is
   connected the top bar says REMOTE. *)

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

let send c s =
  Mutex.protect c.wlock (fun () ->
      let n = String.length s in
      let rec go o =
        if o < n then begin
          let k = min 16384 (n - o) in
          ignore (Net.call c.w (Net.Send (c.sock, String.sub s o k)));
          go (o + k)
        end in
      go 0)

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
    sc, (if m.shift && String.contains "ABCDHF" final then seq ~shifted:true final 1 final
         else seq final 1 final) in
  match ks with
  | 0xff08 -> Some 0x0E, ctl 0x7F                         (* BackSpace *)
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
  | k when k >= 0xffbe && k <= 0xffc7 -> Some (0x3B + k - 0xffbe), None     (* F1-F10 *)
  | 0xffc8 -> Some 0x57, None | 0xffc9 -> Some 0x58, None                   (* F11, F12 *)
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
  mutable pf : pf;
  mutable desktop_size : bool;       (* the client takes a new size *)
  mutable over : bool;
}

let raw_rects c st viewer rects =
  let b = Buffer.create 64 in
  b_u8 b 0; b_u8 b 0; b_u16 b (List.length rects);
  send c (Buffer.contents b);
  List.iter (fun (x, y, w, h) ->
      let px = convert st.pf (Display.frame viewer x y w h) in
      let hd = Buffer.create 12 in
      b_u16 hd x; b_u16 hd y; b_u16 hd w; b_u16 hd h; b_s32 hd 0;
      send c (Buffer.contents hd ^ px)) rects

let updater c st viewer size =
  let size = ref size in
  let rec loop () =
    Mutex.lock st.m;
    while not st.requested && not st.over do Condition.wait st.cond st.m done;
    let over = st.over and full = st.full in
    st.full <- false;
    Mutex.unlock st.m;
    if not over then begin
      let ch = Display.changes ~timeout:(if full then -1. else 0.5) viewer in
      if not ch.Display.active then loop ()
      else if (ch.width, ch.height) <> !size then begin
        if not st.desktop_size then failwith "the screen changed size, and the client takes no new size";
        size := (ch.width, ch.height);
        Mutex.protect st.m (fun () -> st.requested <- false);
        let b = Buffer.create 16 in
        b_u8 b 0; b_u8 b 0; b_u16 b 1; b_u16 b 0; b_u16 b 0; b_u16 b ch.width; b_u16 b ch.height; b_s32 b (-223);
        send c (Buffer.contents b);
        loop ()
      end else begin
        let rects = if full then [ (0, 0, fst !size, snd !size) ] else ch.rects in
        if rects <> [] then begin
          Mutex.protect st.m (fun () -> st.requested <- false);
          raw_rects c st viewer rects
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
                 pf = native; desktop_size = false; over = false } in
      let up = Domain.spawn (fun () ->
          try updater c st viewer (w, h)
          with e -> vlog ("updates: " ^ Printexc.to_string e);
            Mutex.protect st.m (fun () -> st.over <- true);
            (try Net.call c.w (Net.Close c.sock) with _ -> ())) in
      let mods = { shift = false; ctrl = false; alt = false } in
      let held : (int, string) Hashtbl.t = Hashtbl.create 8 in
      let buttons = ref 0 in
      let finish () =
        Mutex.protect st.m (fun () -> st.over <- true; Condition.broadcast st.cond);
        Domain.join up in
      (try
         while not (Mutex.protect st.m (fun () -> st.over)) do
           match u8 c with
           | 0 -> ignore (need c 3); let p = read_pf c in
             if not p.truecolour then failwith "a colour map: not supported";
             Mutex.protect st.m (fun () -> st.pf <- p; st.full <- true)
           | 2 -> ignore (need c 1);
             let n = u16 c in
             for _ = 1 to n do
               if s32 c = -223 then Mutex.protect st.m (fun () -> st.desktop_size <- true)
             done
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
           | 6 -> ignore (need c 3); let n = s32 c in ignore (need c n)   (* the client's clipboard: not yet *)
           | t -> failwith (Printf.sprintf "unknown message %d" t)
         done
       with e -> finish (); raise e);
      finish ())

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
  let busy = Atomic.make false in
  while true do
    match Net.call net (Net.Accept ls) with
    | (sock, addr, rport) ->
      if addr <> "127.0.0.1" && not (List.mem addr !also) then begin
        log (Printf.sprintf "%s:%d refused: this machine only (use ssh -L)" addr rport);
        (try Net.call net (Net.Close sock) with _ -> ())
      end else if not (Atomic.compare_and_set busy false true) then begin
        log "a second client refused: one at a time";
        (try Net.call net (Net.Close sock) with _ -> ())
      end else
        ignore (Domain.spawn (fun () ->
            let c = { sock; r = Net.connect (); w = Net.connect (); buf = ""; pos = 0;
                      wlock = Mutex.create () } in
            log (Printf.sprintf "a client (%s:%d)" addr rport);
            (try serve c with
             | End_of_file -> log "the client left"
             | e -> log ("the client: " ^ Printexc.to_string e));
            (try Net.call c.w (Net.Close sock) with _ -> ());
            Atomic.set busy false))
    | exception e -> log ("accept: " ^ Printexc.to_string e); Mynos.sleep 1.0
  done
