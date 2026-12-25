(* xbridge: this machine's programs on an X screen (mynos-1vvg.9,
   doc/decisions/xserver.md; the way of ipcd's, remote-ipc.md).

     xbridge [-n NAME] [-s PID] [-v]

   A service as displayd is, under a name of its own (x10/display when
   DISPLAY is :10): a program started with MYNOS_DISPLAY=x10/display
   opens its windows here as it would on another MyNOS, its pixels by
   value (display/1's attach_copy, put, resize_copy), and does not know.
   On the other side it is an X program (xclient.ml), of the X server
   DISPLAY names: a far one's through ssh -X, or Xmynos. displayd has no
   part in it, nor need it be running.

   With it that screen's clipboard, x10/clipboard (MYNOS_CLIPBOARD:
   xclip.ml), and, with PULSE_SERVER, its sound, x10/sound (MYNOS_SOUND:
   xsound.ml).

   sshd starts one for each session that has X11 forwarding (-s, its
   shell) and sets MYNOS_DISPLAY; by hand: "xbridge &", then export
   MYNOS_DISPLAY.

   As ipcd's bridge: only the requests of a program's own windows
   (Display.window_requests); a program that ended has its windows closed;
   the X server gone, who waits gets an error that names this display, and
   nothing is sent twice. Unlike ipcd's imports, which are the machine's:
   only the programs of the session that has the display, PID's (without
   -s, of the shell xbridge was started from).

   It is connected to the X server only while there are windows, and 2 s
   more: ssh waits for the X programs' connections before it ends. *)

module X = Xclient
module D = Display
module I = Ipc.Make (Display.Protocol)
module Clip_service = Ipc.Make (Clipboard.Protocol)

let verbose = ref false
let log m = if !verbose then prerr_endline ("xbridge: " ^ m)
let name = ref ""

type window = {
  id : int;
  pid : int;
  xid : int;
  mutable w : int;
  mutable h : int;
  mutable pixmap : int;                  (* 0: not attached *)
  mutable stale : bool;                  (* a new size, nothing drawn yet: the old picture stays *)
  mutable least : (int * int) option;    (* resizable, down to that *)
  mutable place : (int * int) option;
  mutable full : bool;
  mutable raw : bool;
  mutable xw : int;                      (* its size on the X screen *)
  mutable xh : int;
  mutable told : int * int;              (* the last resize event's *)
  mutable buttons : int;
  dead : int ref;                        (* the accent typed, its letter not yet *)
  held : (int, int option * string option) Hashtbl.t;   (* keys down: scan code, text *)
  events : D.event Queue.t;              (* under [m]; a byte in the pipe while not empty *)
  rd : Unix.file_descr;
  wr : Unix.file_descr;
  mutable waiting : int;
  mutable gone : string option;          (* closed: why *)
}

(* the windows, the connection, the programs let in; held for no X
   request that may wait but the connection's own making *)
let m = Mutex.create ()
let locked f = Mutex.lock m; Fun.protect ~finally:(fun () -> Mutex.unlock m) f
let windows : (int, window) Hashtbl.t = Hashtbl.create 8
let last_id = ref 0
let server : X.t option ref = ref None
let used = ref 0.0
let connecting = Mutex.create ()

(* {1 Events, from the X server to a program} *)

let push_locked w e =
  if w.gone = None then begin
    let was = Queue.is_empty w.events in
    (* only the last of the pointer's places, or of the sizes, in a row *)
    let same = match e, Queue.fold (fun _ x -> Some x) None w.events with
      | D.Mouse a, Some (D.Mouse b) -> a.buttons = b.buttons
      | D.Resize _, Some (D.Resize _) -> true
      | _ -> false in
    if same then begin
      let l = List.of_seq (Queue.to_seq w.events) in
      Queue.clear w.events;
      let n = List.length l in
      List.iteri (fun i x -> if i < n - 1 then Queue.push x w.events) l
    end;
    if Queue.length w.events < 256 then Queue.push e w.events;
    if was then ignore (Unix.write_substring w.wr "." 0 1)
  end

let push w e = locked (fun () -> push_locked w e)

let close_pipe w = Unix.close w.rd; Unix.close w.wr

(* under [m]: out of the table; who waits is told why *)
let forget w why =
  if w.gone = None then begin
    w.gone <- Some why;
    Hashtbl.remove windows w.id;
    if w.waiting = 0 then close_pipe w
    else if Queue.is_empty w.events then ignore (Unix.write_substring w.wr "." 0 1)
  end

let next_event w timeout_ms =
  let take () =
    match w.gone with
    | Some why -> failwith why
    | None ->
      if Queue.is_empty w.events then None
      else begin
        let e = Queue.pop w.events in
        if Queue.is_empty w.events then ignore (Unix.read w.rd (Bytes.create 1) 0 1);
        Some e
      end in
  let until = if timeout_ms > 0 then Unix.gettimeofday () +. float timeout_ms /. 1000. else 0. in
  locked (fun () -> if w.gone = None then w.waiting <- w.waiting + 1);
  Fun.protect ~finally:(fun () -> locked (fun () ->
      w.waiting <- w.waiting - 1;
      if w.waiting = 0 && w.gone <> None then close_pipe w))
    (fun () ->
       let rec go () =
         match locked take with
         | Some e -> e
         | None ->
           let left = if timeout_ms = 0 then -1. else until -. Unix.gettimeofday () in
           if timeout_ms < 0 || (timeout_ms > 0 && left <= 0.) then D.Tick
           else begin
             (try ignore (Unix.select [ w.rd ] [] [] left) with Unix.Unix_error (Unix.EINTR, _, _) -> ());
             go ()
           end in
       go ())

let of_xid xid = locked (fun () ->
    Hashtbl.fold (fun _ w r -> if w.xid = xid then Some w else r) windows None)

let mods state = { Keysym.shift = state land 1 <> 0; ctrl = state land 4 <> 0; alt = state land 8 <> 0 }

let release w (scan, text) =
  if w.raw then Option.iter (fun s -> push w (D.Scan (s lor 0x80))) scan;
  Option.iter (fun s -> push w (D.Key_up s)) text

let key x w code state =
  let ks = X.keysym x code state in
  let press k = let _, text = Keysym.press (mods state) k in Option.map fst text in
  let scan = match X.scan x code with Some s -> Some s | None -> fst (Keysym.press (mods state) ks) in
  (* (an accent that its letter does not take is typed before it) *)
  let text = match Keysym.accented w.dead ks with
    | [] -> None
    | [ k ] -> press k
    | accent :: k :: _ -> Option.iter (fun s -> push w (D.Key s); push w (D.Key_up s)) (press accent); press k in
  Hashtbl.replace w.held code (scan, text);
  if w.raw then Option.iter (fun s -> push w (D.Scan s)) scan;
  Option.iter (fun s -> push w (D.Key s)) text

let expose x w (px, py) size =
  let p = w.pixmap in
  if p <> 0 && not w.stale then X.copy x ~src:p ~dst:w.xid (px, py) size

let event x e =
  let win i f = Option.iter f (of_xid (X.u32 e i)) in
  match X.u8 e 0 land 127 with
  | 0 -> log (Printf.sprintf "X error %d, request %d" (X.u8 e 1) (X.u8 e 10)); X.answer x e
  | 1 -> X.answer x e
  | 2 -> win 12 (fun w -> key x w (X.u8 e 1) (X.u16 e 28))
  | 3 ->
    (* a key held, from a server that says releases between: not one *)
    let again = X.more x 0.002
                && (let n = x.X.buffered in
                    X.u8 n 0 land 127 = 2 && X.u8 n 1 = X.u8 e 1 && String.sub n 4 4 = String.sub e 4 4) in
    if not again then
      win 12 (fun w ->
          let code = X.u8 e 1 in
          Option.iter (fun k -> Hashtbl.remove w.held code; release w k) (Hashtbl.find_opt w.held code))
  | (4 | 5 | 6) as kind ->
    win 12 (fun w ->
        let button = if kind = 6 then 0 else X.u8 e 1 in
        let mask = match button with 1 -> 1 | 2 -> 4 | 3 -> 2 | _ -> 0 in
        if button = 4 || button = 5 then begin
          if kind = 4 then push w (D.Wheel (if button = 4 then -1 else 1))
        end else if kind = 6 || mask <> 0 then begin
          w.buttons <- (match kind with 4 -> w.buttons lor mask | 5 -> w.buttons land lnot mask | _ -> w.buttons);
          push w (D.Mouse { x = X.i16 e 24; y = X.i16 e 26; buttons = w.buttons })
        end)
  | (9 | 10) as kind ->
    (* (not the keyboard's grabs, nor the pointer's own) *)
    if X.u8 e 8 <> 1 && X.u8 e 8 <> 2 && X.u8 e 1 < 5 then
      win 4 (fun w ->
          if kind = 10 then begin
            (* their releases will go to another window *)
            Hashtbl.iter (fun _ k -> release w k) w.held;
            Hashtbl.reset w.held;
            w.dead := 0
          end;
          push w (D.Focus (kind = 9)))
  | 12 -> win 4 (fun w -> expose x w (X.u16 e 8, X.u16 e 10) (X.u16 e 12, X.u16 e 14))
  | 17 -> win 8 (fun w -> locked (fun () -> forget w (!name ^ ": the window was closed")))
  | 22 ->
    win 8 (fun w ->
        let size = X.u16 e 20, X.u16 e 22 in
        w.xw <- fst size; w.xh <- snd size;
        (* told once: a program may answer with another size (a terminal's
           whole lines), and a window manager may not grant it *)
        if size = (w.w, w.h) then w.told <- size
        else if size <> w.told then begin w.told <- size; push w (D.Resize (fst size, snd size)) end)
  | 28 | 29 | 30 | 31 -> Xclip.event x e
  | 33 -> if X.u32 e 8 = X.atom x "WM_PROTOCOLS" && X.u32 e 12 = X.atom x "WM_DELETE_WINDOW" then
      win 4 (fun w -> push w D.Close)
  | 34 -> if X.u8 e 4 <> 2 then X.ask_keys x
  | k when k = x.X.xkb_event && k > 0 -> X.ask_keys x
  | _ -> ()

(* {1 The connection} *)

let ended x why =
  Xclip.disconnected ();
  locked (fun () ->
      if (match !server with Some y -> y == x | None -> false) then server := None;
      List.iter (fun w -> forget w (!name ^ ": disconnected: " ^ why)) (List.of_seq (Hashtbl.to_seq_values windows)))

let reader x =
  (try while true do event x (X.next x) done with
   | X.Closed why -> log why; ended x why
   | e -> log (Printexc.to_string e); ended x (Printexc.to_string e));
  X.shut x;
  X.disconnected x;
  (* (closed under its lock: no request is being written to it) *)
  Mutex.lock x.X.m;
  Unix.close x.X.fd;
  Mutex.unlock x.X.m

let display_number () =
  match Sys.getenv_opt "DISPLAY" with
  | None | Some "" -> failwith "DISPLAY is not set"
  | Some d -> match Ssh_x11.number d with
    | Some n -> n
    | None -> failwith ("DISPLAY is " ^ d ^ ", not one of this machine (:0)")

let xserver () =
  Mutex.lock connecting;
  Fun.protect ~finally:(fun () -> Mutex.unlock connecting) (fun () ->
      match locked (fun () -> used := Unix.gettimeofday (); !server) with
      | Some x -> x
      | None ->
        let n = display_number () in
        let file = match Sys.getenv_opt "XAUTHORITY" with
          | Some f when f <> "" -> f
          | _ -> Filename.concat (Option.value (Sys.getenv_opt "HOME") ~default:"/home/user") ".Xauthority" in
        match X.connect (Ssh_x11.socket_of n) (Ssh_x11.cookie_of_file file n) with
        | x ->
          locked (fun () -> server := Some x; used := Unix.gettimeofday ());
          ignore (Thread.create reader x);
          log "connected to the X server";
          x
        | exception X.Closed why -> failwith (!name ^ ": the X server: " ^ why))

(* {1 The programs} *)

let session = ref 0
let let_in : (int, unit) Hashtbl.t = Hashtbl.create 8

(* of the session: [session] itself, or a process under it; once let in,
   so for good (its shell may end before it) *)
let ours pid =
  locked (fun () -> Hashtbl.mem let_in pid)
  || begin
    let all = Mynos.processes () in
    let rec up pid n =
      pid = !session || locked (fun () -> Hashtbl.mem let_in pid)
      || (n > 0 && match List.find_opt (fun (p : Mynos.process) -> p.p_pid = pid) all with
        | Some p when p.parent > 1 && p.parent <> pid -> up p.parent (n - 1)
        | _ -> false) in
    let ok = up pid 64 in
    if ok then locked (fun () -> Hashtbl.replace let_in pid ());
    ok
  end

let alive pid = match Mynos.process_info pid with Some i -> i.alive | None -> false

(* a window of the caller's *)
let find (c : Ipc.caller) id =
  match locked (fun () -> Hashtbl.find_opt windows id) with
  | Some w when w.pid = c.pid -> w
  | _ -> failwith "invalid: no such window"

let largest = 16384
let size_ok w h = w > 0 && h > 0 && w <= largest && h <= largest
let check_size w h = if not (size_ok w h) then failwith "invalid: a window's size"

let attach w =
  let x = xserver () in
  if w.pixmap = 0 then begin
    w.pixmap <- X.create_pixmap x (w.w, w.h);
    X.map x w.xid
  end;
  expose x w (0, 0) (w.w, w.h)

let hints x w =
  X.set_sizes x w.xid ?place:w.place ~least:(if w.full then Some (1, 1) else w.least) (w.w, w.h)

let fresh x w =
  if w.stale then begin w.stale <- false; expose x w (0, 0) (w.w, w.h) end

let resize w width height =
  check_size width height;
  let x = xserver () in
  let old = w.pixmap in
  w.w <- width; w.h <- height;
  w.pixmap <- X.create_pixmap x (width, height);
  if old <> 0 then X.free_pixmap x old;
  if w.least = None then hints x w;
  if (w.xw, w.xh) <> (width, height) then X.resize x w.xid width height;
  w.stale <- true;
  (* (all white, nothing is put: shown all the same) *)
  ignore (Thread.create (fun () ->
      Thread.delay 0.3;
      if w.gone = None then try fresh x w with X.Closed _ -> ()) ())

let large = 65536

let put w tiles =
  if w.pixmap = 0 then failwith "invalid: the window has no pixels yet";
  List.iter (fun ((x, y), (tw, th), pixels) ->
      if x < 0 || y < 0 || not (size_ok tw th) || x + tw > w.w || y + th > w.h
         || String.length pixels <> 4 * tw * th then failwith "invalid: a rectangle outside the window") tiles;
  let x = xserver () in
  List.iter (fun (at, size, pixels) -> X.put x w.pixmap at size pixels) tiles;
  if w.stale then fresh x w else List.iter (fun (at, size, _) -> expose x w at size) tiles;
  (* a large picture (a video's): once it is on the screen, or the next
     ones would queue in ssh, each seen later than the one before; and the
     program knows what one takes (Media.vring_drawn) *)
  if List.fold_left (fun n (_, _, pixels) -> n + String.length pixels) 0 tiles >= large then X.wait_done x

let destroy w =
  locked (fun () -> forget w (!name ^ ": the window was closed"));
  match locked (fun () -> !server) with
  | None -> ()
  | Some x -> try
      X.destroy_window x w.xid;
      if w.pixmap <> 0 then X.free_pixmap x w.pixmap
    with X.Closed _ -> ()

let create (c : Ipc.caller) title w h =
  check_size w h;
  let x = xserver () in
  let xid = X.create_window x ~title (w, h) in
  let rd, wr = Unix.pipe ~cloexec:true () in
  locked (fun () ->
      incr last_id;
      let win = { id = !last_id; pid = c.pid; xid; w; h; pixmap = 0; stale = false; least = None; place = None; full = false;
                  raw = false; xw = w; xh = h; told = (w, h); buttons = 0; dead = ref 0; held = Hashtbl.create 4;
                  events = Queue.create (); rd; wr; waiting = 0; gone = None } in
      Hashtbl.replace windows win.id win;
      win.id)

let handle : type a. Ipc.caller -> a D.request -> a = fun c req ->
  if not (ours c.pid) then failwith ("denied: " ^ !name ^ " is another session's");
  match req with
  | D.Info -> let x = xserver () in x.X.width, x.X.height
  | D.Sizes -> let x = xserver () in [ x.X.width, x.X.height ]
  | D.Create (title, w, h) -> create c title w h
  | D.Attach_copy id -> attach (find c id)
  | D.Put (id, tiles) -> put (find c id) tiles
  | D.Damage (id, _, _, _, _) -> ignore (find c id)
  | D.Resize_copy (id, w, h) -> resize (find c id) w h
  | D.Next_event (id, timeout) -> next_event (find c id) timeout
  | D.Destroy id -> destroy (find c id)
  | D.Set_title (id, title) -> let w = find c id in X.set_title (xserver ()) w.xid title
  | D.Move (id, px, py) ->
    let w = find c id in
    let x = xserver () in
    w.place <- Some (px, py);
    hints x w;
    X.move x w.xid px py
  | D.Resizable (id, mw, mh) ->
    let w = find c id in
    w.least <- (if mw > 0 && mh > 0 then Some (mw, mh) else None);
    hints (xserver ()) w
  | D.Raw_keys (id, on) -> (find c id).raw <- on
  | D.Fullscreen (id, on) ->
    let w = find c id in
    let x = xserver () in
    w.full <- on;
    hints x w;
    X.fullscreen x w.xid on
  | D.Pointer (id, shape) ->
    let w = find c id in
    X.set_cursor (xserver ()) w.xid (if shape >= 0 && shape <= 3 then shape else 0)
  | _ -> failwith ("denied: " ^ !name ^ " is for windows only")

let handler = { I.handle = fun c req ->
    try handle c req with
    | X.Closed why -> failwith (!name ^ ": disconnected: " ^ why)
    | Unix.Unix_error (e, _, _) -> failwith (!name ^ ": " ^ Unix.error_message e) }

(* programs that ended; the connection nobody uses; the session's end *)
let rec tidy ~bound =
  Thread.delay 1.0;
  let all = locked (fun () -> List.of_seq (Hashtbl.to_seq_values windows)) in
  List.iter (fun w -> if not (alive w.pid) then destroy w) all;
  let idle = locked (fun () ->
      List.iter (fun p -> if not (alive p) then Hashtbl.remove let_in p) (List.of_seq (Hashtbl.to_seq_keys let_in));
      if Hashtbl.length windows > 0 then begin used := Unix.gettimeofday (); None end
      (* (what was copied is asked of us: as long as the session) *)
      else if (Unix.gettimeofday () -. !used > 2.0
               (* (nobody left who may open another) *)
               || (bound && Hashtbl.length let_in = 0 && not (alive !session))) && not (Xclip.owned () && (not bound || alive !session)) then begin
        let x = !server in server := None; x
      end else None) in
  Option.iter (fun x -> log "no windows: disconnected"; X.shut x) idle;
  Xsound.tidy alive;
  if bound && not (alive !session) && Xsound.idle ()
     && locked (fun () -> Hashtbl.length windows = 0 && Hashtbl.length let_in = 0 && !server = None) then exit 0;
  tidy ~bound

let service_name n = "x" ^ n ^ "/display"

(* beside a display's name, those of its clipboard and its sound *)
let beside name what =
  (match String.rindex_opt name '/' with Some i -> String.sub name 0 i | None -> name) ^ "/" ^ what

(* what the programs of a session with that display are to have *)
let environment name ~sound =
  [ "MYNOS_DISPLAY", name; "MYNOS_CLIPBOARD", beside name "clipboard" ]
  @ (if sound then [ "MYNOS_SOUND", beside name "sound" ] else [])

let main args =
  let bound = ref false in
  let rec opts = function
    | "-n" :: n :: rest when n <> "" && String.length n < 64 -> name := n; opts rest
    | "-s" :: p :: rest when int_of_string_opt p <> None -> session := int_of_string p; bound := true; opts rest
    | "-v" :: rest -> verbose := true; opts rest
    | [] -> ()
    | _ -> prerr_endline "usage: xbridge [-n NAME] [-s PID] [-v]"; exit 2 in
  opts args;
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  if not !bound then session := Unix.getppid ();
  (try if !name = "" then name := service_name (display_number ())
   with Failure e -> prerr_endline ("xbridge: " ^ e); exit 1);
  if !name = "display" then (prerr_endline "xbridge: display is displayd's name"; exit 2);
  let register name = try Mynos.register name
    with e -> prerr_endline ("xbridge: " ^ name ^ ": " ^ Net_io.error e); exit 1 in
  let port = register !name in
  let sound = match Sys.getenv_opt "PULSE_SERVER" with None | Some "" -> false | Some _ -> true in
  if not !bound then
    List.iter (fun (k, v) -> Printf.printf "export %s=%s\n%!" k v) (environment !name ~sound);
  let spawn f = ignore (Thread.create f ()) in
  let allowed what (c : Ipc.caller) =
    if not (ours c.pid) then failwith ("denied: " ^ beside !name what ^ " is another session's") in
  let clip = register (beside !name "clipboard") in
  let clip_handler = { Clip_service.handle = fun c req ->
      allowed "clipboard" c;
      try Xclip.handle xserver req with X.Closed why -> failwith ("disconnected: " ^ why) } in
  spawn (fun () -> Clip_service.serve_sessions_port ~spawn clip clip_handler);
  if sound then begin
    let port = register (beside !name "sound") in
    spawn (fun () -> Xsound.I.serve_sessions_port ~spawn port
              { Xsound.I.handle = fun c req -> if not (Xsound.guest req) then allowed "sound" c; Xsound.handle c.pid req })
  end;
  let bound = !bound in
  ignore (Thread.create (fun () -> tidy ~bound) ());
  I.serve_sessions_port ~spawn port handler
