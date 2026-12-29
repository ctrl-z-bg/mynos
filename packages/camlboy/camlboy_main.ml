(* camlboy: a Game Boy, in a window, and the service camlboy<pid> (emu/1,
   doc/decisions/retro-emulators.md). The emulator is CAMLBOY, by
   linoscope (MIT, third_party/camlboy); this is its face in MyNOS.

     camlboy ROM.gb
     camlboy --headless ROM.gb     no window: the machine and its service

   Arrows: the cross; X: A; Z: B; Enter: Start; Space: Select; P pauses;
   Escape quits. The game runs at its own pace, 60 frames a second, when
   the machine is fast enough: on a PC or under KVM; in QEMU without KVM,
   at about a third of it.

   A button is down while one of its keys is held (Gui's held keys: the
   window gets the keys' releases), several at once: Right held, X
   jumps, and Mario goes on running.

   Sound: the Game Boy's (third_party/camlboy/src/apu.ml), through
   MyNOS's sound service when there is one; M turns it off and on. A
   thread of its own sends the samples, so that the game never waits for
   them; if it falls behind by more than a tenth of a second the oldest
   are dropped. Below 50 frames a second for four seconds (QEMU without
   KVM, v86) the sound would stutter: it goes off by itself.

   The service: emu/1's requests, done between frames (Emu_service).
   A Game Boy has no text screen, no disassembler here yet, no
   watchpoints, no saved states: those requests answer an error. *)

let gb_w = 160 and gb_h = 144
(* the video settings (Retro_video, mynos-zkyj; the Video menu, F4): its
   look (--lcd: a handheld's, for this run) and its size, 3 times unless
   set, where the system has layers; the menu bar over the screen *)
let video =
  let v = Retro_video.load ~program:"camlboy" { (Retro_video.default Retro_video.Crisp) with Retro_video.size = 3 } in
  if Array.mem "--lcd" Sys.argv then Retro_video.set_look v Retro_video.Lcd;
  v
let scale, fit_note =
  if !Display.shared_recv = None then 3, None
  else Retro_video.fit ~width:(fun s -> gb_w * s) ~height:(fun s -> gb_h * s)
      ~extra:(Gui.menu_bar_height + 24) video.Retro_video.size
let bar = Gui.menu_bar_height
let width = gb_w * scale and height = bar + gb_h * scale + 24

let colour = function
  | `White -> 0xE5FBF4 | `Light_gray -> 0x97AEB8 | `Dark_gray -> 0x61687D | `Black -> 0x221E31

let key_names = "A B START SELECT UP DOWN LEFT RIGHT"

let key_of_name s =
  match String.uppercase_ascii s with
  | "A" -> Joypad.A | "B" -> Joypad.B | "START" -> Joypad.Start | "SELECT" -> Joypad.Select
  | "UP" -> Joypad.Up | "DOWN" -> Joypad.Down | "LEFT" -> Joypad.Left | "RIGHT" -> Joypad.Right
  | _ -> failwith ("no key " ^ s ^ " (" ^ key_names ^ ")")

let key_name = function
  | Joypad.A -> "A" | Joypad.B -> "B" | Joypad.Start -> "START" | Joypad.Select -> "SELECT"
  | Joypad.Up -> "UP" | Joypad.Down -> "DOWN" | Joypad.Left -> "LEFT" | Joypad.Right -> "RIGHT"

(* emu/1's notation: groups of names joined by +, held 2 frames or :n *)
let parse_keys s =
  List.map (fun w ->
      let keys, n = match String.index_opt w ':' with
        | Some i -> String.sub w 0 i, int_of_string (String.sub w (i + 1) (String.length w - i - 1))
        | None -> w, 2 in
      List.map key_of_name (String.split_on_char '+' keys), max 1 n)
    (List.filter (( <> ) "") (String.split_on_char ' ' s))

(* a game the package brings (/usr/local/pkg/camlboy/games): named without its
   directory or its extension, [camlboy tobutobugirl] *)
let games_dir () =
  let beside = Filename.concat (Filename.dirname Sys.argv.(0)) "games" in
  if Sys.file_exists beside then beside else "/usr/local/pkg/camlboy/games"

let games () =
  match Sys.readdir (games_dir ()) with
  | names ->
    List.sort compare (List.filter_map (fun n ->
        if Filename.check_suffix n ".gb" then Some (Filename.remove_extension n) else None)
        (Array.to_list names))
  | exception Sys_error _ -> []

let resolve f =
  if Sys.file_exists f then f
  else
    match List.find_opt Sys.file_exists
            (List.map (fun e -> Filename.concat (games_dir ()) (f ^ e)) [ ""; ".gb" ]) with
    | Some g -> g
    | None ->
      Printf.eprintf "camlboy: %s: no such file, nor a game of the package's (%s)\n" f
        (String.concat ", " (games ()));
      exit 2

let () =
  let args = List.tl (Array.to_list Sys.argv) in
  let headless = List.mem "--headless" args in
  (* --record FILE: the buttons held from the window, each time they
     change, as "FRAME:BUTTON+BUTTON" (the frame the Game Boy first sees
     them; "FRAME:" none): a test's # input lines, written on quitting,
     as the MSX's and the Spectrum's front end writes them *)
  let rec record_of = function "--record" :: f :: _ -> Some f | _ :: r -> record_of r | [] -> None in
  let record = record_of args in
  (* --link-listen PORT, --link-connect HOST[:PORT] (mynos-wsnk): the link
     cable, from the start (the Game Boy menu's too) *)
  let rec opt_of k = function x :: v :: _ when x = k -> Some v | _ :: r -> opt_of k r | [] -> None in
  let link_listen_arg = opt_of "--link-listen" args and link_connect_arg = opt_of "--link-connect" args in
  let rec others = function
    | ("--record" | "--link-listen" | "--link-connect") :: _ :: r -> others r
    | ("--headless" | "--lcd") :: r -> others r
    | a :: r -> a :: others r
    | [] -> [] in
  let rom = match others args with
    | r :: _ -> resolve r
    | [] ->
      Printf.eprintf "usage: camlboy [--headless] [--lcd] [--record FILE] [--link-listen PORT | --link-connect HOST[:PORT]] ROM.gb (or a game of the package's: %s)\n"
        (String.concat ", " (games ()));
      exit 2 in
  let rom_bytes = match Read_rom_file.f rom with
    | b -> b
    | exception Sys_error m -> prerr_endline ("camlboy: " ^ m); exit 1 in
  let cartridge = Detect_cartridge.f ~rom_bytes in
  let module C = Camlboy.Make (val cartridge) in
  let gb = ref (C.create_with_rom ~rom_bytes ~print_serial_port:false) in
  let svc = Emu_service.start "camlboy" in
  (* the link cable (Gblink, mynos-wsnk): plugged once its partner is
     there (the waiting and the connecting in threads of their own: the
     game runs on); its state in the status line *)
  let link = ref None and link_note = ref "" in
  let plug l what =
    link := Some l; link_note := "link: " ^ what; C.set_link !gb (Some (Gblink.serial_link l)) in
  let unplug () =
    Option.iter Gblink.close !link; link := None; link_note := ""; C.set_link !gb None in
  let link_listen port =
    unplug ();
    link_note := Printf.sprintf "link: waiting on port %d" port;
    ignore (Thread.create (fun () ->
        (try
           let a = (Net.call (Net.connect ()) Net.Config).Net.address in
           if !link = None then link_note := Printf.sprintf "link: waiting on %s:%d" a port
         with _ -> ());
        try let l, a = Gblink.listen ~port () in plug l ("to " ^ a)
        with e -> link_note := "link: " ^ Printexc.to_string e) ()) in
  let link_connect spec =
    unplug ();
    let host, port = match String.index_opt spec ':' with
      | Some i -> String.sub spec 0 i, (try int_of_string (String.sub spec (i + 1) (String.length spec - i - 1)) with _ -> Gblink.port_default)
      | None -> spec, Gblink.port_default in
    link_note := "link: connecting to " ^ spec;
    ignore (Thread.create (fun () ->
        try plug (Gblink.connect ~port host) ("to " ^ spec)
        with e -> link_note := "link: no partner at " ^ spec ^ " (" ^ Printexc.to_string e ^ ")") ()) in
  Option.iter (fun p -> link_listen (try int_of_string p with _ -> Gblink.port_default)) link_listen_arg;
  Option.iter link_connect link_connect_arg;
  let asking = ref None in                  (* the partner's address being typed *)
  let name = Emu_service.name svc in
  let last_fb = ref None in                  (* the last frame, for screenshots *)
  let frame_no = ref 0 in
  let paused = ref false and fps = ref 0. in
  (* breakpoints (on the PC only), the waits, the keys typed *)
  let breaks = ref [] and next_id = ref 1 in
  let exec_map = Bytes.make 0x10000 '\000' in
  let rebuild () =
    Bytes.fill exec_map 0 0x10000 '\000';
    List.iter (fun (b : Emu_proto.breakpoint) ->
        for a = b.addr to b.addr + max 1 b.len - 1 do Bytes.set exec_map (a land 0xFFFF) '\001' done)
      !breaks in
  let waiters = ref [] and key_waiters = ref [] in
  let last_stop = ref Emu_proto.Running in
  let keys_queue = Queue.create () and key_now = ref None and key_gap = ref 0 in
  let queued = ref [] in                     (* the buttons emu/1 holds now *)
  let window_down = ref [] and down = ref [] in
  let recorded = ref [] and rec_last = ref [] in       (* (--record's: the changes, the buttons held last) *)
  let keys_pending () = !key_now <> None || !key_gap > 0 || not (Queue.is_empty keys_queue) in
  let keys_frame () =
    match !key_now with
    | Some (keys, n) ->
      if n <= 1 then begin
        queued := []; key_now := None;
        key_gap := (match Queue.peek_opt keys_queue with
            | Some (next, _) when List.exists (fun k -> List.mem k keys) next -> 6 | _ -> 1)
      end else key_now := Some (keys, n - 1)
    | None ->
      if !key_gap > 0 then decr key_gap
      else if not (Queue.is_empty keys_queue) then begin
        let keys, n = Queue.pop keys_queue in
        queued := keys; key_now := Some (keys, n)
      end in
  (* the buttons down: the window's and emu/1's, pressed and released as
     they change *)
  let apply_buttons () =
    let now_down = List.sort_uniq compare (!window_down @ !queued) in
    List.iter (fun b -> if not (List.mem b !down) then C.press !gb b) now_down;
    List.iter (fun b -> if not (List.mem b now_down) then C.release !gb b) !down;
    down := now_down in
  let stopped stop =
    paused := true;
    last_stop := stop;
    List.iter (fun ch -> Emu_service.answer ch (Emu_proto.Wait 0.) stop) (List.map fst !waiters);
    waiters := [];
    List.iter (fun ch -> Emu_service.fail ch "paused") !key_waiters;
    key_waiters := [] in
  let pause () = if not !paused then stopped (Emu_proto.Paused (C.pc !gb)) in
  (* a frame: instructions until the screen is done; with breakpoints,
     the PC looked at before each one (the first excepted: resuming from
     a breakpoint); false if one stopped it *)
  let frame () =
    let rec go first =
      if !breaks <> [] && not first && Bytes.unsafe_get exec_map (C.pc !gb) <> '\000' then begin
        let pc = C.pc !gb in
        let id = match List.find_opt (fun (b : Emu_proto.breakpoint) ->
            pc >= b.addr && pc < b.addr + max 1 b.len) !breaks with Some b -> b.id | None -> -1 in
        Tracer.mark (Printf.sprintf "%s: breakpoint %d at %04X" name id pc);
        stopped (Emu_proto.Hit (id, pc, pc));
        false
      end else
        match C.run_instruction !gb with
        | Gpu.In_frame -> go false
        | Gpu.Frame_ended fb -> last_fb := Some fb; incr frame_no; keys_frame (); apply_buttons (); true in
    go true in
  let pixels () =
    match !last_fb with
    | None -> Array.make (gb_w * gb_h) 0
    | Some fb -> Array.init (gb_w * gb_h) (fun i -> colour fb.(i / gb_w).(i mod gb_w)) in
  let do_job (Emu_service.Job (ch, r)) =
    let open Emu_proto in
    let ok v = Emu_service.answer ch r v in
    try
      match r with
      | Info -> ok { machine = "Game Boy (DMG)"; rom = Filename.basename rom;
                     loaded = Filename.basename rom; frame = !frame_no; fps = !fps;
                     paused = !paused; key_names }
      | Regs -> ok (C.registers !gb)
      | Peek (space, a, n) ->
        if n < 0 || n > 4096 then failwith "peek: len 0 to 4096";
        let base, size = match space with
          | Cpu -> 0, 0x10000 | Rom -> 0, 0x8000 | Vram -> 0x8000, 0x2000 | Ram -> 0xC000, 0x2000 in
        ok (List.init n (fun i ->
            if a + i < 0 || a + i >= size then failwith "peek: out of the space"
            else C.peek !gb (base + a + i)))
      | Disasm _ -> failwith "camlboy: no disassembler for the Game Boy's CPU (yet)"
      | Screen_text -> failwith "a Game Boy's screen has no text: screenshot shows it"
      | Screenshot ->
        let path = Printf.sprintf "/tmp/%s-%d.png" name !frame_no in
        Png.save path ~width:gb_w ~height:gb_h (pixels ());
        ok path
      | Pause -> pause (); ok (Paused (C.pc !gb))
      | Resume -> paused := false; ok ()
      | Step n ->
        pause ();
        for _ = 1 to max 0 n do
          match C.run_instruction !gb with
          | Gpu.In_frame -> ()
          | Gpu.Frame_ended fb -> last_fb := Some fb; incr frame_no
        done;
        ok (Paused (C.pc !gb))
      | Frames n ->
        pause ();
        let rec go k = if k = 0 then Paused (C.pc !gb) else if frame () then go (k - 1) else !last_stop in
        ok (go (max 0 n))
      | Break (Exec, a, len) ->
        let id = !next_id in
        incr next_id;
        breaks := !breaks @ [ { id; kind = Exec; addr = a land 0xFFFF; len = max 1 len } ];
        rebuild ();
        ok id
      | Break _ -> failwith "camlboy: no watchpoints (yet): only exec breakpoints"
      | Unbreak id ->
        if not (List.exists (fun (b : breakpoint) -> b.id = id) !breaks) then
          failwith (Printf.sprintf "unbreak: no breakpoint %d" id);
        breaks := List.filter (fun (b : breakpoint) -> b.id <> id) !breaks;
        rebuild ();
        ok ()
      | Breaks -> ok !breaks
      | Wait secs ->
        if !paused then ok !last_stop
        else waiters := !waiters @ [ (ch, Mynos.uptime () +. secs) ]
      | Keys k ->
        if !paused then failwith "paused";
        List.iter (fun g -> Queue.push g keys_queue) (parse_keys k);
        key_waiters := !key_waiters @ [ ch ]
      | Poke (space, a, bytes) ->
        let base = match space with
          | Cpu -> 0 | Vram -> 0x8000 | Ram -> 0xC000 | Rom -> failwith "the rom is read only" in
        List.iteri (fun i v -> C.poke !gb (base + a + i) v) bytes;
        ok ()
      | Load _ -> failwith "camlboy: start camlboy with another ROM"
      | Save_state _ | Load_state _ -> failwith "camlboy: no saved states (yet)"
      | Debug_text -> ok ""
      | Queue_keys _ | Hold _ -> failwith "camlboy: keys, not queue_keys or hold"
      | Rzx_record | Rzx_save _ | Rzx_stop -> failwith "camlboy: no recordings (RZX is the Spectrum's)"
      | Symbols _ | Symbol _ -> failwith "camlboy: no symbols"
      | Cycles | Profile _ -> failwith "camlboy: no T-state counter (a Game Boy's CPU is not a Z80)"
      | Reset ->
        gb := C.create_with_rom ~rom_bytes ~print_serial_port:false;
        down := []; apply_buttons ();
        ok ()
    with
    | Failure m | Sys_error m | Invalid_argument m -> Emu_service.fail ch m
    | e -> Emu_service.fail ch (Printexc.to_string e) in
  let serve () =
    if Emu_service.pending svc then List.iter do_job (Emu_service.take svc);
    if !waiters <> [] then begin
      let now = Mynos.uptime () in
      let due, rest = List.partition (fun (_, d) -> d <= now) !waiters in
      List.iter (fun (ch, _) -> Emu_service.answer ch (Emu_proto.Wait 0.) Emu_proto.Running) due;
      waiters := rest
    end;
    if !key_waiters <> [] && not (keys_pending ()) then begin
      List.iter (fun ch -> Emu_service.answer ch (Emu_proto.Keys "") ()) !key_waiters;
      key_waiters := []
    end in
  Tracer.mark (Printf.sprintf "%s: loaded %s" name (Filename.basename rom));
  if headless then begin
    Printf.printf "camlboy: %s, no window\n%!" name;
    let start = ref (Mynos.uptime ()) and done_frames = ref 0 in
    let frames = ref 0 and since = ref !start in
    while true do
      serve ();
      let now = Mynos.uptime () in
      if !paused then begin start := now; done_frames := 0; Thread.delay 0.02 end
      else begin
        let due = int_of_float ((now -. !start) *. 60.) - !done_frames in
        if due > 4 then begin start := now; done_frames := 0 end;
        if due >= 1 then begin ignore (frame ()); incr done_frames; incr frames end
        else Thread.delay 0.005
      end;
      if now -. !since >= 2. then begin fps := float !frames /. (now -. !since); frames := 0; since := now end
    done
  end;
  let screen = Gfx.create width (gb_h * scale) in
  let row = Gfx.create width 1 in
  let frames = ref 0 and since = ref (Mynos.uptime ()) in
  let keys = [ "\027[A", Joypad.Up; "\027[B", Joypad.Down; "\027[D", Joypad.Left;
               "\027[C", Joypad.Right; "x", Joypad.A; "X", Joypad.A; "z", Joypad.B;
               "Z", Joypad.B; "\r", Joypad.Start; "\n", Joypad.Start; " ", Joypad.Select ] in
  (* the screen as a layer the display enlarges, where the system has
     layers (Retro_screen): drawn at 160 x 144, once; else enlarged here *)
  let layered = !Display.shared_recv <> None in
  let rs = ref None and rs_tried = ref false in
  let draw_layer t fb =
    let g = Retro_screen.buffer t in
    let px = g.Gfx.pixels and stride = g.Gfx.stride in
    for y = 0 to gb_h - 1 do
      let line = fb.(y) and o = y * stride in
      for x = 0 to gb_w - 1 do Bigarray.Array1.unsafe_set px (o + x) (Int32.of_int (colour line.(x))) done
    done;
    Retro_screen.show t in
  let draw fb =
    for y = 0 to gb_h - 1 do
      let line = fb.(y) in
      for x = 0 to gb_w - 1 do
        let c = Int32.of_int (colour line.(x)) in
        let o = x * scale in
        for k = 0 to scale - 1 do Bigarray.Array1.unsafe_set row.Gfx.pixels (o + k) c done
      done;
      for k = 0 to scale - 1 do Gfx.blit row 0 0 screen 0 (y * scale + k) width 1 done
    done in
  (* the frames due: 60 a second since the start, the ticks being at the
     kernel's 10 ms (a tick of 1/60 s comes every 20 ms); 4 at most at
     once, so that a slow machine falls behind instead of stalling *)
  let start = ref (Mynos.uptime ()) and done_frames = ref 0 in
  (* the sound: a stream, fed by a thread from a queue of chunks *)
  let stream = try Some (Sound.open_stream ()) with _ -> None in
  let chunks = Queue.create () and lock = Mutex.create () and ready = Condition.create () in
  let muted = ref false and too_slow = ref false in
  let windows = ref 0 and slow_windows = ref 0 in
  let audio_on () = stream <> None && not !muted && not !too_slow && not !paused in
  C.set_audio !gb (audio_on ());
  (match stream with
   | Some s ->
     (* a thread, not a domain: a second domain must join every minor
        collection, and waking it each time slowed the game to 54 frames *)
     ignore (Thread.create (fun () ->
         try
           while true do
             let c = Mutex.protect lock (fun () ->
                 while Queue.is_empty chunks do Condition.wait ready lock done;
                 Queue.pop chunks) in
             Sound.write s c
           done
         with _ -> ()) ())
   | None -> ());
  let send c =
    if c <> "" then
      Mutex.protect lock (fun () ->
          Queue.push c chunks;
          (* 6 chunks: a tenth of a second behind at most *)
          while Queue.length chunks > 6 do ignore (Queue.pop chunks) done;
          Condition.signal ready) in
  let shown = ref (-1) in
  let vsel = ref None and rs_hidden = ref false in
  (* the Media menu (mynos-cmkg): another cartridge (CamlBoy started again
     on it, this one gone: its emulator is made for one cartridge's
     kind), and a reset *)
  let picking = ref false in
  let reset_gb () =
    gb := C.create_with_rom ~rom_bytes ~print_serial_port:false; down := []; apply_buttons ();
    Option.iter (fun l -> C.set_link !gb (Some (Gblink.serial_link l))) !link in
  let note = ref (match fit_note with Some w -> w, Mynos.uptime () +. 6. | None -> "", 0.) in
  let do_pause () =
    if !paused then paused := false else pause ();
    start := Mynos.uptime (); done_frames := 0; C.set_audio !gb (audio_on ()) in
  let do_sound () = muted := not !muted; C.set_audio !gb (audio_on ()) in
  (* (with a layer, the window's own pixels change only with the status
     line: ~back, only the rows that changed go to the display) *)
  Gui.run ~scale:false ~title:("Game Boy: " ^ Filename.basename rom) ~tick:(1. /. 60.) ~back:layered width height ()
    (fun ui () ->
       let now = Mynos.uptime () in
       if layered && not !rs_tried then begin
         rs_tried := true;
         rs := Retro_screen.create ~video ui.Gui.window ~x:0 ~y:bar ~w:gb_w ~h:gb_h ~dw:(gb_w * scale) ~dh:(gb_h * scale);
         if !rs <> None then Gui.menus_over_layers := true        (* (the bar's menus over the picture) *)
       end;
       (* (a menu of the bar open: the keys are its; the settings open in
          the status line: theirs) *)
       let bar_open = Gui.menu_bar_open 1 || !picking || !asking <> None in
       if not bar_open then
         List.iter (fun k ->
             match !vsel, k with
             | Some r, _ ->
               (match Retro_video.key video r k with
                | `Changed -> Option.iter (fun t -> Retro_screen.restyle t video) !rs
                | `Close -> vsel := None; Retro_video.save ~program:"camlboy" video
                | `None -> ())
             | None, "\027[14~" -> vsel := Some (ref 0)
             | None, "\027" -> raise Gui.Quit
             | None, ("p" | "P") -> do_pause ()
             | None, ("m" | "M") -> do_sound ()
             | None, _ -> ()) ui.Gui.keys;
       window_down :=
         if bar_open || !vsel <> None then []
         else List.sort_uniq compare (List.filter_map (fun k -> List.assoc_opt k keys) ui.Gui.held);
       if record <> None && !window_down <> !rec_last then begin
         rec_last := !window_down;
         recorded := (!frame_no + 1, String.concat "+" (List.map key_name !window_down)) :: !recorded
       end;
       apply_buttons ();
       if ui.Gui.tick then begin
         serve ();
         if not !paused then begin
           let due = int_of_float ((now -. !start) *. 60.) - !done_frames in
           let n = max 1 (min 4 due) in
           if due > 4 then begin start := now; done_frames := 0 end;
           let i = ref 0 in
           while !i < n && not !paused do
             if frame () then incr done_frames;
             incr i
           done;
           frames := !frames + !i;
           send (C.audio_samples !gb);
           if !paused then C.set_audio !gb (audio_on ())
         end;
         if now -. !since >= 2. then begin
           fps := float !frames /. (now -. !since); frames := 0; since := now;
           (* the first two seconds are the start's: not counted; then two
              slow ones in a row turn the sound off *)
           incr windows;
           if !windows > 1 && not !paused && !fps < 50. then incr slow_windows else slow_windows := 0;
           if !slow_windows >= 2 && not !too_slow then begin
             too_slow := true; C.set_audio !gb false end
         end;
         (match !last_fb with
          | Some fb when !frame_no <> !shown ->
            (match !rs with Some t when not !rs_hidden -> draw_layer t fb | _ -> draw fb);
            shown := !frame_no
          | _ -> ())
       end;
       (* (the layer hidden while a menu, drawn in the window, is open: the
          screen drawn here meanwhile) *)
       (match !rs with
        | Some t when (!picking || (bar_open && not !Gui.menus_over_layers)) <> !rs_hidden ->
          rs_hidden := !picking || (bar_open && not !Gui.menus_over_layers);
          Retro_screen.hide t !rs_hidden;
          Option.iter draw !last_fb; shown := -1
        | _ -> ());
       (match !rs with
        | Some _ when not !rs_hidden -> Gfx.fill ui.Gui.g 0 bar width (gb_h * scale) 0     (* (under the layer) *)
        | _ -> Gfx.blit screen 0 0 ui.Gui.g 0 bar width (gb_h * scale));
       Gfx.fill ui.Gui.g 0 (bar + gb_h * scale) width 24 0x2B2F33;
       ignore (Gfx.text ui.Gui.g 6 (bar + gb_h * scale + 4)
                 (match !vsel with
                  | Some r -> Retro_video.line video ~size_now:scale !r
                  | None when snd !note > now -> fst !note
                  | None ->
                    Printf.sprintf "%s%.0f fps%s  %s  %s"
                      (if !paused then "paused  " else "") !fps
                      (if stream = None then "" else if !too_slow then ", no sound (slow)"
                       else if !muted then ", sound off" else ", sound") name
                      (if !link_note <> "" then !link_note else "arrows X Z Enter Space; P, M, F4, Esc")) 0xB0BEC5);
       (* the partner's address, typed in the status line (Enter: connect;
          Escape: not) *)
       (match !asking with
        | Some v ->
          Gfx.fill ui.Gui.g 0 (bar + gb_h * scale) width 24 0x2B2F33;
          ignore (Gfx.text ui.Gui.g 6 (bar + gb_h * scale + 4) "Partner (host or host:port):" 0xB0BEC5);
          ui.Gui.field <- 9;
          let v = Gui.text_field ui 9 220 (bar + gb_h * scale + 1) (width - 226) v in
          if List.exists (fun k -> k = "\r" || k = "\n") ui.Gui.keys then begin
            asking := None; ui.Gui.field <- -1; if String.trim v <> "" then link_connect (String.trim v) end
          else if List.mem "\027" ui.Gui.keys then begin asking := None; ui.Gui.field <- -1 end
          else asking := Some v
        | None -> ());
       (* the bar, last: its menus over the rest *)
       (match Gui.menu_bar ui 1
                [ "Game Boy",
                  [ (if !paused then "Resume      P" else "Pause       P");
                    (if !muted then "Sound on    M" else "Sound off   M"); "-";
                    "Link cable: wait for a partner"; "Link cable: connect to...";
                    "Link cable: unplug"; "-"; "Quit        Esc" ];
                  "Media", [ "Open cartridge..."; "-"; "Reset" ];
                  "Video", Retro_video.menu video ] with
        | Some (0, 0) -> do_pause ()
        | Some (0, 1) -> do_sound ()
        | Some (0, 3) -> link_listen Gblink.port_default
        | Some (0, 4) -> asking := Some ""
        | Some (0, 5) -> unplug (); note := ("link cable unplugged", now +. 4.)
        | Some (0, 7) -> raise Gui.Quit
        | Some (1, 0) ->
          let dir = Retro_video.home ^ "/roms/gb" in
          (try if not (Sys.file_exists dir) then Sys.mkdir dir 0o755 with _ -> ());
          picking := true;
          Gui.open_file_picker ~title:"A Game Boy cartridge" ~dir
            ~filter:(fun n -> List.mem (String.lowercase_ascii (Filename.extension n)) [ ".gb"; ".gbc" ]) 7
        | Some (1, 2) -> reset_gb (); note := ("reset", now +. 4.)
        | Some (2, i) ->
          (match Retro_video.chosen ~program:"camlboy" video i with
           | `Look -> Option.iter (fun t -> Retro_screen.restyle t video) !rs
           | `Adjust -> vsel := Some (ref 0)
           | `Size | `None -> ());
          Option.iter (fun w -> note := (w, now +. 4.)) (Retro_video.size_note video ~size_now:scale)
        | _ -> ());
       (match Gui.file_picker ui 7 with
        | Some (Gui.Picked p) ->
          picking := false;
          Gui.spawn ~args:((if Array.mem "--lcd" Sys.argv then [ "--lcd" ] else []) @ [ p ]) Sys.argv.(0);
          raise Gui.Quit
        | Some Gui.Cancelled -> picking := false
        | None -> ());
       ());
  Option.iter (fun f ->
      (* frames strictly after each other, 2 apart at least (buttons the
         window held for less than a frame are held 2, as there) *)
      let rec fix last = function
        | [] -> []
        | (fr, k) :: r -> let fr = if fr < last + 2 && last >= 0 then last + 2 else fr in (fr, k) :: fix fr r in
      let entries = List.map (fun (fr, k) -> Printf.sprintf "%d:%s" fr k) (fix (-1) (List.rev !recorded)) in
      let rec lines acc cur n = function
        | [] -> List.rev (if cur = [] then acc else String.concat " " (List.rev cur) :: acc)
        | e :: r -> if n = 8 then lines (String.concat " " (List.rev cur) :: acc) [ e ] 1 r else lines acc (e :: cur) (n + 1) r in
      Out_channel.with_open_bin f (fun oc ->
          Printf.fprintf oc "# frames: %d\n" !frame_no;
          List.iter (fun l -> Printf.fprintf oc "# input: %s\n" l) (lines [] [] 0 entries))) record;
  Option.iter (fun s -> try Sound.stop s with _ -> ()) stream;
  exit 0
