(* An emulated machine's window, service and command line
   (emu_frontend.mli), first written in zxspectrum_main.ml, then made
   generic. The service's requests are done here, between frames
   (Emu_service). *)

type stop = Frame_done | Breakpoint of int | Watch of int * int

(** A drive, as the Media menu shows it: its name ("Microdrive 1"), the
    files it takes (".mdr"), the folder of ~/roms/NAME they are
    in ("microdrives"), a new medium's word ("cartridge"; None: none made
    here) *)
type drive = { label : string; exts : string list; dir : string; blank : string option }

module type MACHINE = sig
  type t
  type key
  val program : string
  val service : string
  val title : string
  val hz : t -> float
  val width : int
  val height : int
  val x_scale : int
  val game_exts : string list
  val create : unit -> t
  val machine : t -> string
  val rom_name : t -> string
  val z80 : t -> Z80.t
  val frame : t -> int
  val run_fast : t -> stop
  val run_checked : t -> check:(int -> bool) -> stop
  val step : t -> stop
  val set_watch : t -> (int -> bool -> bool) option -> unit
  val press : t -> key -> bool -> unit
  val set_pad : t -> dirs:int -> buttons:int -> unit
  (** a game controller (gamepad/1): [dirs] up 1, down 2, left 4, right 8;
      [buttons] its buttons, bit 0 the first *)
  val keys_of : string -> key list option
  val queue_keys : t -> string -> unit
  val keys_pending : t -> bool
  val key_names : string
  val peek : t -> Emu_proto.space -> int -> int
  val poke : t -> Emu_proto.space -> int -> int -> unit
  val screen : t -> int array
  val set_draw : t -> bool -> unit
  val changed : t -> bool array
  val screen_text : t -> string
  val cycles : t -> int
  val debug_output : t -> string
  val key_name : key -> string
  val keys_named : string -> key list
  val set_audio : t -> bool -> unit
  val audio_samples : t -> string
  val load : t -> string -> string
  val save_state : t -> string -> unit
  val reset : t -> unit
  val rzx_record : t -> unit
  val rzx_save : t -> string -> int
  val rzx_stop : t -> unit
  val tape_playing : t -> bool
  val reset_keeps_loaded : bool
  val tapes : bool
  (** It takes tapes (the Media menu's tape entries) *)

  val tape_speeds : bool
  (** Its tapes have speeds to choose (the Spectrum's: instant, fast,
      normal; the MSX's BIOS routines are answered at once) *)

  val state_ext : string
  (** A saved state's extension (".z80", ".state"): the Media menu's. *)

  val recordings : bool
  (** RZX recordings (rzx_record...) work on it *)

  val tape : t -> [ `Play | `Stop | `Rewind ] -> unit
  val tape_status : t -> (int * int * bool) option
  (** The tape in it: its block (from 1), of how many, playing; None: none
      (the Media menu, mynos-cmkg) *)

  val set_instant : t -> bool -> unit
  (** A tape's blocks in the ROM's own timing loaded at once, or every
      block played as a signal (the tape speed: Instant, or Fast and
      Normal) *)

  val options : t -> (string * bool) list
  val set_option : t -> int -> unit
  val interfaces : t -> (string * bool) list
  val set_interface : t -> int -> bool -> unit
  val interface_notice : t -> int -> string list
  (** Its interfaces to attach (a Spectrum's Interface 1, its DivIDE):
      their names, attached; interface n attached or taken off (the
      machine started again) *)

  val drives : t -> drive list
  val drive_status : t -> int -> (string * bool) option
  val drive_insert : t -> int -> string -> unit
  val drive_new : t -> int -> string -> unit
  val drive_eject : t -> int -> unit
  val flush : t -> unit
  (** Its drives, of the interfaces attached (a Spectrum's Microdrives 1
      and 2, its DivIDE's disk; [] none): drive n's medium (its file's
      name, write protected); one put in from a file (written back to
      it), a new one kept in a file, one taken out; the changes written
      back (on quitting) *)
end

module Make (M : MACHINE) = struct

  (* ---- a game of the package's, by its name ---- *)

  let games_dir () =
    let beside = Filename.concat (Filename.dirname Sys.argv.(0)) "games" in
    if Sys.file_exists beside then beside else "/usr/local/pkg/" ^ M.program ^ "/games"

  let games () =
    match Sys.readdir (games_dir ()) with
    | names ->
      List.sort compare (List.filter_map (fun n ->
          if List.exists (Filename.check_suffix n) M.game_exts
          then Some (Filename.remove_extension n) else None) (Array.to_list names))
    | exception Sys_error _ -> []

  let resolve f =
    if Sys.file_exists f then f
    else
      let candidates = List.map (fun e -> Filename.concat (games_dir ()) (f ^ e)) ("" :: M.game_exts) in
      match List.find_opt Sys.file_exists candidates with
      | Some g -> g
      | None ->
        Printf.eprintf "%s: %s: no such file, nor a game of the package's (%s)\n" M.program f
          (String.concat ", " (games ()));
        exit 2

  (* ---- the cheats: NAME.pok beside the game (Fuse's .POK; zt build
     writes a Zeta game's), switched on and off in the window (F2) ---- *)

  type cheat = {
    cname : string;
    pokes : (int * int * int) list;     (* bank (8: as the CPU sees it), address, value (256: asked) *)
    mutable on : bool;                  (* held: poked again after each frame *)
    mutable asked : int;                (* the value given for 256 *)
  }

  (* each "N" a cheat's name, its pokes "M", the last "Z" (bank address
     value original), "Y" the end; a file not understood: none *)
  let read_pok game =
    let base = Filename.remove_extension game in
    match List.find_opt Sys.file_exists [ base ^ ".pok"; base ^ ".POK" ] with
    | None -> [||]
    | Some f ->
      try
        let lines = String.split_on_char '\n' (In_channel.with_open_bin f In_channel.input_all) in
        let cheats = ref [] and cur = ref None in
        let close () = Option.iter (fun (n, ps) -> cheats := { cname = n; pokes = List.rev ps; on = false; asked = 0 } :: !cheats) !cur; cur := None in
        let rec go = function
          | [] -> close ()
          | l :: r ->
            let l = if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l in
            if l = "" then go r
            else match l.[0] with
              | 'N' -> close (); cur := Some (String.trim (String.sub l 1 (String.length l - 1)), []); go r
              | 'M' | 'Z' ->
                let p = Scanf.sscanf (String.sub l 1 (String.length l - 1)) " %d %d %d %d" (fun b a v _ -> (b, a, v)) in
                (match !cur with Some (n, ps) -> cur := Some (n, p :: ps) | None -> failwith "a poke before its name");
                if l.[0] = 'Z' then close ();
                go r
              | 'Y' -> close ()
              | _ -> go r in
        go lines;
        Array.of_list (List.rev !cheats)
      with e ->
        Printf.eprintf "%s: %s: not a .pok (%s)\n%!" M.program f (Printexc.to_string e); [||]

  (* ---- the manual: NAME-manual.pdf or NAME.pdf beside the game (the
     owner's, 2026-12-22: zeta's Knossos has one), opened by the pdf
     package from the Machine menu ---- *)

  let manual_of game =
    let base = Filename.remove_extension game in
    List.find_opt Sys.file_exists [ base ^ "-manual.pdf"; base ^ ".pdf"; base ^ "-manual.PDF"; base ^ ".PDF" ]

  (* the pdf package's program and the arguments before a file's, if it is
     installed: its native code (pkg optimize), its bytecode, or a native
     package's script "#!!PROGRAM ARGS" (as the Files window finds a
     package's, gui/kinds.ml) *)
  let pdf_reader () =
    match List.find_opt Sys.file_exists [ "/usr/local/bin/pdf.opt"; "/usr/local/bin/pdf.byte" ] with
    | Some p -> Some (p, [])
    | None ->
      match In_channel.with_open_bin "/usr/local/bin/pdf" In_channel.input_line with
      | Some l when String.length l > 3 && String.sub l 0 3 = "#!!" ->
        (match List.filter (( <> ) "") (String.split_on_char ' ' (String.trim (String.sub l 3 (String.length l - 3)))) with
         | program :: args when Sys.file_exists program -> Some (program, args)
         | _ -> None)
      | _ | exception Sys_error _ -> None

  (* ---- the emulator: the machine, its service, its breakpoints ---- *)

  type st = {
    m : M.t;
    svc : Emu_service.t;
    mutable paused : bool;
    mutable loaded : string;
    mutable fps : float;
    mutable breaks : Emu_proto.breakpoint list;
    mutable next_id : int;
    exec_map : Bytes.t;
    watch_map : Bytes.t;                (* bit 0 read, bit 1 write *)
    mutable waiters : (Emu_service.reply_to * float) list;
    mutable key_waiters : Emu_service.reply_to list;
    mutable last_stop : Emu_proto.stop;
    mutable held : M.key list;          (* emu/1's hold *)
    mutable cheats : cheat array;
    mutable manual : string option;     (* the game's manual, beside it *)
  }

  (* the cheats on, poked (after each frame); a bank's poke above 0xBFFF
     (a 128K's paged one) left alone *)
  let apply_cheats st =
    Array.iter (fun c ->
        if c.on then
          List.iter (fun (bank, a, v) ->
              if bank = 8 || a < 0xC000 then
                try M.poke st.m Emu_proto.Cpu a (if v = 256 then c.asked else v) with _ -> ()) c.pokes) st.cheats

  let pc st = Z80.get (M.z80 st.m) Z80.PC

  let rebuild st =
    Bytes.fill st.exec_map 0 0x10000 '\000';
    Bytes.fill st.watch_map 0 0x10000 '\000';
    let watches = ref false in
    List.iter (fun (b : Emu_proto.breakpoint) ->
        for a = b.addr to b.addr + max 1 b.len - 1 do
          let a = a land 0xFFFF in
          let mark bit =
            watches := true;
            Bytes.set st.watch_map a (Char.chr (Char.code (Bytes.get st.watch_map a) lor bit)) in
          match b.kind with
          | Emu_proto.Exec -> Bytes.set st.exec_map a '\001'
          | Emu_proto.Read -> mark 1
          | Emu_proto.Write -> mark 2
        done) st.breaks;
    M.set_watch st.m
      (if !watches then
         Some (fun a write ->
             Char.code (Bytes.unsafe_get st.watch_map a) land (if write then 2 else 1) <> 0)
       else None)

  let which st kind a =
    match List.find_opt (fun (b : Emu_proto.breakpoint) ->
        b.kind = kind && a >= b.addr && a < b.addr + max 1 b.len) st.breaks with
    | Some b -> b.id | None -> -1

  let stopped st stop =
    st.paused <- true;
    st.last_stop <- stop;
    List.iter (fun (ch, _) -> Emu_service.answer ch (Emu_proto.Wait 0.) stop) st.waiters;
    st.waiters <- [];
    List.iter (fun ch -> Emu_service.fail ch "paused") st.key_waiters;
    st.key_waiters <- []

  let hit st r =
    match r with
    | Frame_done -> None
    | Breakpoint pc ->
      let id = which st Emu_proto.Exec pc in
      Tracer.mark (Printf.sprintf "%s: breakpoint %d at %04X" (Emu_service.name st.svc) id pc);
      Some (Emu_proto.Hit (id, pc, pc))
    | Watch (pc, a) ->
      let id = match which st Emu_proto.Write a with -1 -> which st Emu_proto.Read a | i -> i in
      Tracer.mark (Printf.sprintf "%s: watchpoint %d at %04X (address %04X)" (Emu_service.name st.svc) id pc a);
      Some (Emu_proto.Hit (id, pc, a))

  (* a game controller (gamepad/1: hidpadd), read before each frame; none
     plugged in, or no service: asked again every 2 s *)
  let pad = ref None and pad_next = ref 0. and pad_was = ref (0, 0)
  let read_pad st =
    (match !pad with
     | None when Mynos.uptime () >= !pad_next ->
       pad_next := Mynos.uptime () +. 2.;
       pad := Gamepad.first ()
     | _ -> ());
    match !pad with
    | None -> ()
    | Some (g, p) ->
      let now = match Gamepad.state g p with
        | s -> (Gamepad.directions s, s.Gamepad.pressed)
        | exception _ -> pad := None; (0, 0) in
      if now <> !pad_was then begin
        pad_was := now;
        M.set_pad st.m ~dirs:(fst now) ~buttons:(snd now)
      end

  let run_frame st =
    read_pad st;
    let r =
      if st.breaks = [] then M.run_fast st.m
      else M.run_checked st.m ~check:(fun pc -> Bytes.unsafe_get st.exec_map pc <> '\000') in
    if Array.length st.cheats > 0 then apply_cheats st;
    match hit st r with
    | Some stop -> stopped st stop; false
    | None -> true

  (* ---- emu/1's requests ---- *)

  (* the names of a symbol file (symbols), for symbol: "NAME: EQU 0x1234"
     (Zeta's, zasm's --sym), "NAME = 1234", "NAME EQU 1234" *)
  let syms : (string, int) Hashtbl.t = Hashtbl.create 1024

  let read_symbols f =
    let ic = open_in f in
    Hashtbl.reset syms;
    (try
       while true do
         let l = String.trim (input_line ic) in
         let words = List.filter (( <> ) "") (String.split_on_char ' ' (String.map (fun c -> if c = '\t' || c = ':' || c = '=' then ' ' else c) l)) in
         match words with
         | name :: rest when name <> "" && name.[0] <> ';' ->
           let v = List.find_map (fun w -> match int_of_string_opt (String.lowercase_ascii w) with
               | Some v -> Some v
               | None -> if String.length w > 1 && (w.[0] = '$' || w.[0] = '#') then int_of_string_opt ("0x" ^ String.sub w 1 (String.length w - 1)) else None) rest in
           (match v with Some v -> Hashtbl.replace syms name (v land 0xFFFF) | None -> ())
         | _ -> ()
       done
     with End_of_file -> ());
    close_in ic;
    Hashtbl.length syms

  let symbol w =
    let name, off = match String.index_opt w '+' with
      | Some i -> String.sub w 0 i, (match int_of_string_opt (String.sub w (i + 1) (String.length w - i - 1)) with
          | Some n -> n | None -> failwith ("symbol: " ^ w ^ "?"))
      | None -> w, 0 in
    match Hashtbl.find_opt syms name with
    | Some a -> (a + off) land 0xFFFF
    | None -> failwith (if Hashtbl.length syms = 0 then "symbol: no symbol file read (symbols)" else "symbol: no " ^ name)

  let info st : Emu_proto.info =
    { machine = M.machine st.m; rom = M.rom_name st.m; loaded = st.loaded;
      frame = M.frame st.m; fps = st.fps; paused = st.paused; key_names = M.key_names }

  let pause st = if not st.paused then stopped st (Emu_proto.Paused (pc st))

  let do_job st (Emu_service.Job (ch, r)) =
    let open Emu_proto in
    let ok v = Emu_service.answer ch r v in
    try
      match r with
      | Info -> ok (info st)
      | Regs -> ok (Z80.registers (M.z80 st.m))
      | Peek (space, a, n) ->
        if n < 0 || n > 4096 then failwith "peek: len 0 to 4096";
        ok (List.init n (fun i -> M.peek st.m space (a + i)))
      | Disasm (a, n) ->
        ok (Z80_disasm.lines (fun a -> M.peek st.m Cpu a) a (max 0 (min n 1000)))
      | Screen_text -> ok (M.screen_text st.m)
      | Screenshot ->
        let path = Printf.sprintf "/tmp/%s-%d.png" (Emu_service.name st.svc) (M.frame st.m) in
        Png.save path ~width:M.width ~height:M.height (M.screen st.m);
        ok path
      | Pause -> pause st; ok (Paused (pc st))
      | Resume -> st.paused <- false; ok ()
      | Step n ->
        pause st;
        let rec go k =
          if k = 0 then Paused (pc st)
          else match hit st (M.step st.m) with
            | Some stop -> stop
            | None -> go (k - 1) in
        ok (go (max 0 n))
      | Frames n ->
        pause st;
        let rec go k =
          if k = 0 then Paused (pc st)
          else if run_frame st then go (k - 1)
          else st.last_stop in
        ok (go (max 0 n))
      | Break (kind, a, len) ->
        if len < 0 then failwith "break: len >= 0";
        let id = st.next_id in
        st.next_id <- id + 1;
        st.breaks <- st.breaks @ [ { id; kind; addr = a land 0xFFFF; len = max 1 len } ];
        rebuild st;
        ok id
      | Unbreak id ->
        if not (List.exists (fun (b : breakpoint) -> b.id = id) st.breaks) then
          failwith (Printf.sprintf "unbreak: no breakpoint %d" id);
        st.breaks <- List.filter (fun (b : breakpoint) -> b.id <> id) st.breaks;
        rebuild st;
        ok ()
      | Breaks -> ok st.breaks
      | Wait secs ->
        if st.paused then ok st.last_stop
        else st.waiters <- st.waiters @ [ (ch, Mynos.uptime () +. secs) ]
      | Keys k ->
        if st.paused then failwith "paused";
        M.queue_keys st.m k;
        st.key_waiters <- st.key_waiters @ [ ch ]
      | Poke (space, a, bytes) -> List.iteri (fun i v -> M.poke st.m space (a + i) v) bytes; ok ()
      | Load f ->
        let what = M.load st.m f in
        st.loaded <- what;
        st.cheats <- read_pok f; st.manual <- manual_of f;
        Tracer.mark (Printf.sprintf "%s: loaded %s" (Emu_service.name st.svc) what);
        ok what
      | Save_state f -> M.save_state st.m f; ok ()
      | Load_state f ->
        let what = M.load st.m f in
        Tracer.mark (Printf.sprintf "%s: state %s" (Emu_service.name st.svc) what);
        ok ()
      | Reset -> M.reset st.m; if not M.reset_keeps_loaded then st.loaded <- ""; ok ()
      | Queue_keys k -> M.queue_keys st.m k; ok ()
      | Hold k ->
        let ks = M.keys_named k in
        List.iter (fun x -> if not (List.mem x ks) then M.press st.m x false) st.held;
        List.iter (fun x -> M.press st.m x true) ks;
        st.held <- ks; ok ()
      | Rzx_record -> M.rzx_record st.m; ok ()
      | Rzx_save f -> ok (M.rzx_save st.m f)
      | Rzx_stop -> M.rzx_stop st.m; ok ()
      | Symbols f -> ok (read_symbols f)
      | Symbol n -> ok (symbol n)
      | Debug_text -> ok (M.debug_output st.m)
      | Cycles -> ok (M.cycles st.m)
      | Profile n ->
        (* n frames, each instruction's T-states to its address; the time
           in halt as address -1. Breakpoints are not looked at. *)
        pause st;
        let t = Hashtbl.create 1024 in
        let z = M.z80 st.m in
        let add a d = Hashtbl.replace t a (d + try Hashtbl.find t a with Not_found -> 0) in
        for _ = 1 to max 0 (min n 3600) do
          let last = ref (M.cycles st.m) and lpc = ref (-1) and halted = ref (Z80.halted z) in
          ignore (M.run_checked st.m ~check:(fun pc ->
              let c = M.cycles st.m in
              if !lpc >= 0 || !halted then add (if !halted then -1 else !lpc) (c - !last);
              last := c; lpc := pc; halted := Z80.halted z; false))
        done;
        ok (List.sort compare (Hashtbl.fold (fun a d acc -> (a, d) :: acc) t []))
    with
    | Failure m | Sys_error m | Invalid_argument m -> Emu_service.fail ch m
    | e -> Emu_service.fail ch (Printexc.to_string e)

  let serve st =
    if Emu_service.pending st.svc then List.iter (do_job st) (Emu_service.take st.svc);
    if st.waiters <> [] then begin
      let now = Mynos.uptime () in
      let due, rest = List.partition (fun (_, d) -> d <= now) st.waiters in
      List.iter (fun (ch, _) -> Emu_service.answer ch (Emu_proto.Wait 0.) Emu_proto.Running) due;
      st.waiters <- rest
    end;
    if st.key_waiters <> [] && not (M.keys_pending st.m) then begin
      List.iter (fun ch -> Emu_service.answer ch (Emu_proto.Keys "") ()) st.key_waiters;
      st.key_waiters <- []
    end

  let make ?(service = true) file =
    let m = try M.create () with Failure e -> Printf.eprintf "%s: %s\n" M.program e; exit 1 in
    let st = { m; svc = (if service then Emu_service.start M.service else Emu_service.none ());
               paused = false; loaded = ""; fps = 0.;
               breaks = []; next_id = 1; exec_map = Bytes.make 0x10000 '\000';
               watch_map = Bytes.make 0x10000 '\000'; waiters = []; key_waiters = [];
               last_stop = Emu_proto.Running; held = []; cheats = [||]; manual = None } in
    (match file with
     | Some f ->
       (try let f = resolve f in st.loaded <- M.load m f; st.cheats <- read_pok f; st.manual <- manual_of f
        with Failure e | Sys_error e -> Printf.eprintf "%s: %s\n" M.program e; exit 1);
       Tracer.mark (Printf.sprintf "%s: loaded %s" (Emu_service.name st.svc) st.loaded)
     | None -> ());
    st

  (* ---- without a window: by the clock ---- *)

  let headless file =
    let st = make file in
    M.set_draw st.m false;
    Printf.printf "%s: %s, no window\n%!" M.program (Emu_service.name st.svc);
    let start = ref (Mynos.uptime ()) and done_frames = ref 0 and rate = ref (M.hz st.m) in
    let frames = ref 0 and since = ref !start in
    while true do
      serve st;
      let now = Mynos.uptime () in
      if st.paused then begin start := now; done_frames := 0; Thread.delay 0.02 end
      else begin
        let hz = M.hz st.m in
        if hz <> !rate then begin rate := hz; start := now; done_frames := 0 end;
        let due = int_of_float ((now -. !start) *. hz) - !done_frames in
        if due > 4 then begin start := now; done_frames := 0 end;
        if due >= 1 then begin
          ignore (run_frame st); incr done_frames; incr frames
        end else Thread.delay 0.005
      end;
      if now -. !since >= 2. then begin
        st.fps <- float !frames /. (now -. !since); frames := 0; since := now
      end
    done

  (* ---- a benchmark: the machine and its picture, no window ---- *)

  let bench n service file =
    let st = make ~service file in
    for _ = 1 to 150 do ignore (run_frame st) done;
    let t0 = Mynos.uptime () in
    for _ = 1 to n do
      serve st;
      ignore (run_frame st);
      ignore (M.screen st.m)
    done;
    let dt = Mynos.uptime () -. t0 in
    Printf.printf "%s: %d frames in %.2f s: %.0f frames a second (service %s)\n%!"
      M.program n dt (float n /. dt) (if service then "on" else "off");
    exit 0

  (* ---- in a window ---- *)

  let windowed ?record ?(crt = false) file =
    let st = make file in
    (* --record FILE: the keys held from the window, each time they
       change, as "FRAME:KEY+KEY" (the frame the machine first sees
       them; "FRAME:" none): a test's # input lines, written on quitting *)
    let recorded = ref [] and rec_last = ref [] in
    let record_keys keys =
      if record <> None && keys <> !rec_last then begin
        rec_last := keys;
        recorded := (M.frame st.m + 1, String.concat "+" (List.map M.key_name keys)) :: !recorded
      end in
    (* the video settings (Retro_video, mynos-zkyj; F4): the look, and the
       size, where the system has layers (else 2 times, drawn here as
       before); --crt, a television's for this run *)
    let video = Retro_video.load ~program:M.program (Retro_video.default Retro_video.Crisp) in
    if crt then Retro_video.set_look video Retro_video.Crt;
    let scale, fit_note =
      if !Display.shared_recv = None then 2, None
      else Retro_video.fit ~width:(fun s -> M.width * M.x_scale * s / 2) ~height:(fun s -> M.height * s)
          ~extra:(Gui.menu_bar_height + 24) video.Retro_video.size in
    let width = M.width * M.x_scale * scale / 2 and pic_h = M.height * scale in
    let vsel = ref None in                 (* (the settings open: the setting chosen) *)
    let screen = Gfx.create width pic_h in
    let row = Gfx.create width 1 in
    (* the machine's keys down, each with the frames it must still stay
       down: a key pressed and let go between two frames (the window busy,
       both events waiting) is held for two, as emu/1's keys are; else
       the machine never sees it *)
    let down = ref [] in
    let release held =
      down := List.filter (fun (k, left) ->
          if !left <= 0 && not (List.mem k held) then begin M.press st.m k false; false end
          else true) !down in
    (* (enlarged here, the nearest pixel, to the window's size: no layers,
       or one hidden under a menu) *)
    let draw () =
      let px = M.screen st.m and changed = M.changed st.m in
      for y = 0 to M.height - 1 do
        if changed.(y) then begin
          changed.(y) <- false;
          let base = y * M.width in
          for x = 0 to width - 1 do
            Bigarray.Array1.unsafe_set row.Gfx.pixels x
              (Int32.of_int (Array.unsafe_get px (base + x * M.width / width)))
          done;
          for k = 0 to scale - 1 do Gfx.blit row 0 0 screen 0 (scale * y + k) width 1 done
        end
      done in
    (* the screen as a layer the display enlarges, where the system has
       layers (Retro_screen): each frame copied whole at the machine's
       size (two buffers in turn), else enlarged here; hidden while the
       poke screen, drawn in the window, is open *)
    let layered = !Display.shared_recv <> None in
    let rs = ref None and rs_tried = ref false and rs_hidden = ref false in
    let draw_layer t =
      let px = M.screen st.m and changed = M.changed st.m in
      let g = Retro_screen.buffer t in
      let gp = g.Gfx.pixels and stride = g.Gfx.stride in
      for y = 0 to M.height - 1 do
        changed.(y) <- false;
        let base = y * M.width and o = y * stride in
        for x = 0 to M.width - 1 do
          Bigarray.Array1.unsafe_set gp (o + x) (Int32.of_int (Array.unsafe_get px (base + x)))
        done
      done;
      Retro_screen.show t in
    let stream = try Some (Sound.open_stream ()) with _ -> None in
    let chunks = Queue.create () and lock = Mutex.create () and ready = Condition.create () in
    let muted = ref true and too_slow = ref false in
    (* a tape playing: flat out (F3: real time) *)
    let fast_load = ref true in
    (* the tape's speed (the Media menu, F3; mynos-cmkg): Instant, the ROM's
       loads at once and the rest flat out; Fast, every block a signal,
       flat out; Normal, at its true pace (the stripes, the sound) *)
    let speed = ref `Instant in
    let speed_name () = match !speed with `Instant -> "instant" | `Fast -> "fast" | `Normal -> "normal" in
    let set_speed s = speed := s; fast_load := s <> `Normal; M.set_instant st.m (s = `Instant) in
    let next_speed () = set_speed (match !speed with `Instant -> `Fast | `Fast -> `Normal | `Normal -> `Instant) in
    let windows = ref 0 and slow_windows = ref 0 in
    (* the poke screen (F2): the cheat chosen, the value being typed for
       an asked one; the machine still while it is open *)
    let menu = ref None and entry = ref None in
    let audio () = M.set_audio st.m (stream <> None && not !muted && not !too_slow && not st.paused && !menu = None) in
    let menu_key i k =
      let n = Array.length st.cheats in
      match !entry with
      | Some s ->
        (match k with
         | "\r" | "\n" ->
           (match int_of_string_opt s with
            | Some v when v >= 0 && v <= 255 ->
              let c = st.cheats.(i) in
              c.asked <- v; c.on <- true; apply_cheats st; entry := None
            | _ -> ())
         | "\027" -> entry := None
         | "\127" | "\b" -> entry := Some (if s = "" then "" else String.sub s 0 (String.length s - 1))
         | d when String.length d = 1 && d.[0] >= '0' && d.[0] <= '9' && String.length s < 3 -> entry := Some (s ^ d)
         | _ -> ())
      | None ->
        match k with
        | "\027[A" when n > 0 -> menu := Some ((i + n - 1) mod n)
        | "\027[B" when n > 0 -> menu := Some ((i + 1) mod n)
        | ("\r" | "\n" | " ") when n > 0 ->
          let c = st.cheats.(i) in
          if c.on then c.on <- false
          else if List.exists (fun (_, _, v) -> v = 256) c.pokes then entry := Some ""
          else (c.on <- true; apply_cheats st)
        | _ -> () in
    let draw_menu (g : Gfx.t) i =
      let n = Array.length st.cheats and lh = 18 in
      let w = width - 40 and h = (max 1 n + 1) * lh + 14 in
      let x0 = 20 and y0 = Gui.menu_bar_height + max 4 ((pic_h - h) / 2) in
      Gfx.fill g x0 y0 w h 0x1E2226;
      ignore (Gfx.text g (x0 + 10) (y0 + 6) "Pokes: Up, Down; Enter switches one; F2 or Esc closes" 0xB0BEC5);
      if n = 0 then ignore (Gfx.text g (x0 + 10) (y0 + 6 + lh) "none: no .pok beside the game" 0xECEFF1)
      else
        Array.iteri (fun k c ->
            let y = y0 + 6 + (k + 1) * lh in
            if k = i then Gfx.fill g (x0 + 4) (y - 2) (w - 8) lh 0x37474F;
            let asked = List.exists (fun (_, _, v) -> v = 256) c.pokes in
            let value = match !entry with
              | Some s when k = i -> "  = " ^ s ^ "_"
              | _ -> if asked && c.on then Printf.sprintf "  = %d" c.asked else if asked then "  = ?" else "" in
            ignore (Gfx.text g (x0 + 10) y (Printf.sprintf "[%s] %s%s" (if c.on then "x" else " ") c.cname value)
                      (if c.on then 0xA5D6A7 else 0xECEFF1))) st.cheats in
    audio ();
    (match stream with
     | Some s ->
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
            while Queue.length chunks > 5 do ignore (Queue.pop chunks) done;
            Condition.signal ready) in
    let start = ref (Mynos.uptime ()) and done_frames = ref 0 and rate = ref (M.hz st.m) in
    let frames = ref 0 and since = ref (Mynos.uptime ()) in
    let title = M.title ^ (match file with Some f -> ": " ^ Filename.basename f | None -> "") in
    (* (with a layer, the window's own pixels change only with the status
       line and the poke screen: ~back, only the rows that changed go) *)
    (* the menu bar (Gui's): the machine's, the video's; the picture under it *)
    let bar = Gui.menu_bar_height in
    let do_pause () =
      if st.paused then st.paused <- false else pause st;
      start := Mynos.uptime (); done_frames := 0; audio () in
    let do_sound () =
      if !too_slow then begin too_slow := false; slow_windows := 0; muted := false end
      else muted := not !muted;
      audio () in
    let note = ref (match fit_note with Some w -> w, Mynos.uptime () +. 6. | None -> "", 0.) in   (* (a word in the status line, till then) *)
    let say w = note := (w, Mynos.uptime () +. 5.) in
    (* the Media menu (mynos-cmkg): files opened with Gui's picker (ids 7:
       a game, 8: a state, 9: a recording, all of them loaded alike), the
       states and the recordings kept beside the games, named after the
       last file opened *)
    let roms = Retro_video.home ^ "/roms/" ^ (match M.program with "zxspectrum" -> "zx" | p -> p) in
    let last_file = ref (match file with Some f -> Filename.remove_extension (Filename.basename f) | None -> "machine") in
    let picking = ref false and recording = ref false in
    let rec mkdirs d = if not (Sys.file_exists d) then (mkdirs (Filename.dirname d); try Sys.mkdir d 0o755 with _ -> ()) in
    let fresh dir ext =
      mkdirs dir;
      let rec go n = let f = Filename.concat dir (Printf.sprintf "%s-%d%s" !last_file n ext) in
        if Sys.file_exists f then go (n + 1) else f in
      go 1 in
    (* a notice over the picture till a key or a click: what the user must
       know about an interface just attached (the DivIDE's firmware) *)
    let notice = ref None in
    let noticing f =
      let before = List.map snd (M.interfaces st.m) in
      f ();
      List.iteri (fun n (_, on) ->
          if on && not (List.nth_opt before n = Some true) then
            match M.interface_notice st.m n with [] -> () | l -> notice := Some l)
        (M.interfaces st.m) in
    (* (an interface attached by the file on the command line: told too) *)
    List.iteri (fun n (_, on) ->
        if on then match M.interface_notice st.m n with [] -> () | l -> notice := Some l)
      (M.interfaces st.m);
    let draw_notice (g : Gfx.t) lines =
      let lh = 18 in
      let w = width - 40 and h = (List.length lines + 2) * lh + 14 in
      let x0 = 20 and y0 = Gui.menu_bar_height + max 4 ((pic_h - h) / 2) in
      Gfx.fill g x0 y0 w h 0x1E2226;
      List.iteri (fun k l -> ignore (Gfx.text g (x0 + 10) (y0 + 8 + k * lh) l 0xECEFF1)) lines;
      ignore (Gfx.text g (x0 + 10) (y0 + 8 + (List.length lines + 1) * lh) "Any key or a click closes this." 0xB0BEC5) in
    let open_file path = noticing @@ fun () ->
      match M.load st.m path with
      | what ->
        st.loaded <- what; st.cheats <- read_pok path; st.manual <- manual_of path;
        last_file := Filename.remove_extension (Filename.basename path);
        start := Mynos.uptime (); done_frames := 0; say ("loaded: " ^ what)
      | exception (Failure m | Sys_error m) -> say ("not loaded: " ^ m) in
    let pick id title dir filter = mkdirs dir; picking := true; Gui.open_file_picker ~title ~dir ~filter id in
    let ext_of f = String.lowercase_ascii (Filename.extension f) in
    let media () =
      let tape = M.tape_status st.m in
      let mark b s = (if b then "* " else "  ") ^ s in
      [ "Open...", (fun () -> pick 7 "A game" roms (fun n -> List.mem (ext_of n) (M.game_exts @ [ M.state_ext ]) || (M.recordings && ext_of n = ".rzx"))) ]
      @ (if not M.tapes then [] else
           [ "-", ignore ]
           @ (match tape with
               | Some (_, _, playing) ->
                 [ (if playing then "Tape: stop" else "Tape: play"), (fun () -> M.tape st.m (if playing then `Stop else `Play));
                   "Tape: rewind", (fun () -> M.tape st.m `Rewind; say "the tape at its start, stopped") ]
               | None -> [])
           @ (if not M.tape_speeds then [] else
                [ mark (!speed = `Instant) "Tape speed: instant  F3", (fun () -> set_speed `Instant);
                  mark (!speed = `Fast) "Tape speed: fast", (fun () -> set_speed `Fast);
                  mark (!speed = `Normal) "Tape speed: normal", (fun () -> set_speed `Normal) ]))
      @ [ "-", ignore;
          "Save state", (fun () ->
              let f = fresh (Filename.concat roms "states") M.state_ext in
              (try M.save_state st.m f; say ("saved: " ^ f) with Failure m | Sys_error m -> say ("not saved: " ^ m)));
          "Load state...", (fun () -> pick 8 "A saved state" (Filename.concat roms "states") (fun n -> ext_of n = M.state_ext)) ]
      @ (if not M.recordings then [] else
           [ "-", ignore;
             (if !recording then "Stop recording (RZX)" else "Record (RZX)"), (fun () ->
                 if not !recording then (try M.rzx_record st.m; recording := true; say "recording (RZX)" with Failure m -> say m)
                 else begin
                   let f = fresh (Filename.concat roms "recordings") ".rzx" in
                   (try let n = M.rzx_save st.m f in say (Printf.sprintf "recorded, %d frames: %s" n f)
                    with Failure m | Sys_error m -> say ("not recorded: " ^ m));
                   M.rzx_stop st.m; recording := false
                 end);
             "Play recording...", (fun () -> pick 9 "A recording (RZX)" (Filename.concat roms "recordings") (fun n -> ext_of n = ".rzx")) ])
      (* its options (a Spectrum's joystick): one chosen, no restart *)
      @ (match M.options st.m with
          | [] -> []
          | l -> ("-", ignore) :: List.mapi (fun n (name, on) ->
              mark on name, (fun () -> M.set_option st.m n; say name)) l)
      (* the interfaces (a Spectrum's Interface 1 and DivIDE: mynos-sae0,
         mynos-dlo6), then the drives of those attached, their media in
         /home/user/roms/NAME/DIR *)
      @ (match M.interfaces st.m with
          | [] -> []
          | l ->
            ("-", ignore)
            :: List.mapi (fun n (name, on) ->
                mark on name, (fun () ->
                    noticing (fun () -> M.set_interface st.m n (not on));
                    say (Printf.sprintf "%s %s: the machine started again" name (if on then "off" else "on")))) l)
      @ List.concat (List.mapi (fun n d ->
          match M.drive_status st.m n with
          | Some (name, wp) ->
            [ Printf.sprintf "%s: %s%s (eject)" d.label name (if wp then ", protected" else ""),
              (fun () -> M.drive_eject st.m n; say (d.label ^ ": out")) ]
          | None ->
            (d.label ^ ": insert...",
             (fun () -> pick (10 + n) ("For " ^ d.label) (Filename.concat roms d.dir)
                 (fun f -> List.mem (ext_of f) d.exts)))
            :: (match d.blank with
                | None -> []
                | Some what ->
                  [ Printf.sprintf "%s: new %s" d.label what,
                    (fun () ->
                       let f = fresh (Filename.concat roms d.dir) (List.hd d.exts) in
                       (try M.drive_new st.m n f; say (Printf.sprintf "%s: a new %s, kept in %s" d.label what f)
                        with Failure m -> say m)) ])) (M.drives st.m))
      @ [ "-", ignore;
          "Reset", (fun () -> M.reset st.m; if not M.reset_keeps_loaded then st.loaded <- ""; say "reset") ] in
    Gui.run ~scale:false ~title ~tick:(1. /. !rate) ~back:layered width (bar + pic_h + 24) ()
      (fun ui () ->
         let now = Mynos.uptime () in
         if layered && not !rs_tried then begin
           rs_tried := true;
           rs := Retro_screen.create ~video ui.Gui.window ~x:0 ~y:bar ~w:M.width ~h:M.height ~dw:width ~dh:pic_h;
           if !rs <> None then Gui.menus_over_layers := true      (* (the bar's menus over the picture) *)
         end;
         (* (a menu of the bar open: the keys are its) *)
         let bar_open = Gui.menu_bar_open 1 || !picking in
         let noticed = !notice <> None in
         if noticed && (ui.Gui.keys <> [] || ui.Gui.clicked) then notice := None;
         if not bar_open && not noticed then
         List.iter (fun k ->
             match !vsel, !menu, k with
             | Some r, _, _ ->
               (match Retro_video.key video r k with
                | `Changed -> Option.iter (fun t -> Retro_screen.restyle t video) !rs
                | `Close -> vsel := None; Retro_video.save ~program:M.program video
                | `None -> ())
             | None, None, "\027[14~" -> vsel := Some (ref 0)
             | None, menu_, k ->
             match menu_, k with
             | None, "\027[12~" -> menu := Some 0; audio ()
             | Some _, ("\027[12~" | "\027") when !entry = None ->
               menu := None; start := now; done_frames := 0; audio ()
             | Some i, _ -> menu_key i k
             | None, "\027" -> raise Gui.Quit
             | None, "\027[5~" -> do_pause ()
             | None, "\027[13~" -> next_speed (); say ("tape speed: " ^ speed_name ())
             | None, "\027[6~" -> do_sound ()
             | None, _ -> ()) ui.Gui.keys;
         (* (the poke screen open: the machine's keys let go) *)
         let now_down =
           if !menu <> None || !vsel <> None || bar_open || !notice <> None then []
           else List.sort_uniq compare (List.concat (List.filter_map M.keys_of ui.Gui.held)) in
         record_keys now_down;
         List.iter (fun k ->
             if not (List.mem_assoc k !down) then begin
               M.press st.m k true; down := (k, ref 2) :: !down
             end) now_down;
         release now_down;
         if ui.Gui.tick then begin
           serve st;
           if not st.paused && !menu = None && !fast_load && M.tape_playing st.m then begin
             (* loading flat out: frames for some 15 ms, their sound
                dropped, the pace started again after *)
             let t0 = Mynos.uptime () in
             let k = ref 0 in
             while !k < 400 && not st.paused && M.tape_playing st.m && Mynos.uptime () -. t0 < 0.015 do
               if run_frame st then begin incr frames; ignore (M.audio_samples st.m) end;
               incr k
             done;
             start := Mynos.uptime (); done_frames := 0
           end
           else if not st.paused && !menu = None then begin
             let hz = M.hz st.m in
             if hz <> !rate then begin rate := hz; start := now; done_frames := 0 end;
             let due = int_of_float ((now -. !start) *. hz) - !done_frames in
             let n = max 1 (min 4 due) in
             if due > 4 then begin start := now; done_frames := 0 end;
             let i = ref 0 in
             while !i < n && not st.paused do
               if run_frame st then begin incr done_frames; incr frames; send (M.audio_samples st.m) end;
               List.iter (fun (_, left) -> decr left) !down;
               release now_down;
               incr i
             done;
             if st.paused then audio ()
           end;
           if now -. !since >= 2. then begin
             st.fps <- float !frames /. (now -. !since); frames := 0; since := now;
             incr windows;
             (* slow: below nine tenths of the machine's rate, for two
                windows of two seconds *)
             if !windows > 1 && not st.paused && st.fps < 0.9 *. !rate then incr slow_windows
             else slow_windows := 0;
             if !slow_windows >= 2 && not !too_slow then begin too_slow := true; audio () end
           end;
           (match !rs with
            | Some t when not !rs_hidden ->
              (* (the picture made first: a Spectrum's is rendered when asked
                 for, its rows marked changed then; else the layer never
                 drew again after its first frame) *)
              ignore (M.screen st.m);
              if Array.exists Fun.id (M.changed st.m) then draw_layer t
            | _ -> draw ())
         end;
         (match !rs with
          | Some t ->
            let want_hidden = !menu <> None || !picking || !notice <> None || (bar_open && not !Gui.menus_over_layers) in
            if want_hidden <> !rs_hidden then begin
              rs_hidden := want_hidden;
              Retro_screen.hide t want_hidden;
              Array.fill (M.changed st.m) 0 M.height true;   (* (drawn whole again, there or here) *)
              if want_hidden then draw ()
            end
          | None -> ());
         (match !rs with
          | Some _ when not !rs_hidden -> Gfx.fill ui.Gui.g 0 bar width pic_h 0       (* (under the layer) *)
          | _ -> Gfx.blit screen 0 0 ui.Gui.g 0 bar width pic_h);
         Option.iter (draw_menu ui.Gui.g) !menu;
         Option.iter (draw_notice ui.Gui.g) !notice;
         Gfx.fill ui.Gui.g 0 (bar + pic_h) width 24 0x2B2F33;
         ignore (Gfx.text ui.Gui.g 6 (bar + pic_h + 4)
                   (match !vsel with
                    | Some r -> Retro_video.line video ~size_now:scale !r
                    | None when snd !note > now -> fst !note
                    | None ->
                   Printf.sprintf "%s%s%.0f fps%s   %s   PgUp pause, PgDn sound, %sF4 video, Esc"
                      (if st.paused then "paused  " else "")
                      (match M.tape_status st.m with
                       | Some (b, n, p) ->
                         Printf.sprintf "tape %d of %d, %s%s  " b n (if p then "playing" else "stopped")
                           (if M.tape_speeds then ", " ^ speed_name () ^ " (F3)" else "")
                       | None -> "")
                      st.fps
                      (if stream = None then "" else if !too_slow then ", no sound (slow)"
                       else if !muted then ", sound off" else ", sound")
                      (Emu_service.name st.svc)
                      (if Array.length st.cheats > 0 then "F2 pokes, " else "")) 0xB0BEC5);
         (* the bar, last: its menus over the rest *)
         let media_items = media () in
         (* (the Machine menu's entries and what each does: the game's
            manual's only when it has one) *)
         let machine_items =
           [ (if st.paused then "Resume           PgUp" else "Pause            PgUp"), do_pause;
             (if !muted || !too_slow then "Sound on         PgDn" else "Sound off        PgDn"), do_sound;
             "Pokes...         F2", (fun () -> menu := Some 0; audio ()) ]
           @ (match st.manual with
               | Some m ->
                 [ "Manual...", (fun () ->
                       match pdf_reader () with
                       | Some (p, args) -> Gui.spawn ~args:(args @ [ m ]) p; say ("the manual: " ^ Filename.basename m)
                       | None -> say "the manual needs the PDF reader: pkg install pdf") ]
               | None -> [])
           @ [ "-", ignore; "Quit             Esc", (fun () -> raise Gui.Quit) ] in
         (match Gui.menu_bar ui 1
                  [ "Machine", List.map fst machine_items;
                    "Media", List.map fst media_items;
                    "Video", Retro_video.menu video ] with
          | Some (0, i) -> (snd (List.nth machine_items i)) ()
          | Some (1, i) -> (snd (List.nth media_items i)) ()
          | Some (2, i) ->
            (match Retro_video.chosen ~program:M.program video i with
             | `Look -> Option.iter (fun t -> Retro_screen.restyle t video) !rs
             | `Adjust -> vsel := Some (ref 0)
             | `Size | `None -> ());
            Option.iter (fun w -> note := (w, now +. 4.)) (Retro_video.size_note video ~size_now:scale)
          | _ -> ());
         (* the pickers, over the rest (their window's: the picture hidden meanwhile) *)
         List.iter (fun id ->
             match Gui.file_picker ui id with
             | Some (Gui.Picked p) -> picking := false; open_file p
             | Some Gui.Cancelled -> picking := false
             | None -> ()) [ 7; 8; 9 ];
         List.iteri (fun n d ->
             match Gui.file_picker ui (10 + n) with
             | Some (Gui.Picked p) ->
               picking := false;
               (try M.drive_insert st.m n p; say (Printf.sprintf "%s: %s" d.label (Filename.basename p))
                with Failure m | Sys_error m -> say m)
             | Some Gui.Cancelled -> picking := false
             | None -> ()) (M.drives st.m));
    Option.iter (fun f ->
        (* frames strictly after each other, 2 apart at least (a key the
           window held for less than a frame is held 2, as there) *)
        let rec fix last = function
          | [] -> []
          | (fr, k) :: r -> let fr = if fr < last + 2 && last >= 0 then last + 2 else fr in (fr, k) :: fix fr r in
        let entries = List.map (fun (fr, k) -> Printf.sprintf "%d:%s" fr k) (fix (-1) (List.rev !recorded)) in
        let rec lines acc cur n = function
          | [] -> List.rev (if cur = [] then acc else String.concat " " (List.rev cur) :: acc)
          | e :: r -> if n = 8 then lines (String.concat " " (List.rev cur) :: acc) [ e ] 1 r else lines acc (e :: cur) (n + 1) r in
        Out_channel.with_open_bin f (fun oc ->
            Printf.fprintf oc "# frames: %d\n" (M.frame st.m);
            List.iter (fun l -> Printf.fprintf oc "# input: %s\n" l) (lines [] [] 0 entries))) record;
    M.flush st.m;                       (* (the drives' changes written back) *)
    Option.iter (fun s -> try Sound.stop s with _ -> ()) stream;
    exit 0

  let main ?(args = List.tl (Array.to_list Sys.argv)) () =
    let crt = List.mem "--crt" args and args = List.filter (( <> ) "--crt") args in
    let windowed ?record f = windowed ?record ~crt f in
    match args with
    | "--headless" :: rest -> headless (match rest with f :: _ -> Some f | [] -> None)
    | "--bench" :: n :: rest ->
      let service = not (List.mem "--no-service" rest) in
      bench (int_of_string n) service
        (match List.filter (( <> ) "--no-service") rest with f :: _ -> Some f | [] -> None)
    | "--record" :: r :: rest -> windowed ~record:r (match rest with f :: _ -> Some f | [] -> None)
    | f :: _ -> windowed (Some f)
    | [] -> windowed None
end
