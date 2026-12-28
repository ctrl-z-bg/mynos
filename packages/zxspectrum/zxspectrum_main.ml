(* zxspectrum: a ZX Spectrum 48K in a window, and the service zx<pid>
   (zx128: a 128K, the service zx128<pid>)
   (emu/1) that lets anyone else look at it and drive it
   (doc/decisions/retro-emulators.md); the window, the service and the
   command line are Emu_frontend's.

     zxspectrum [FILE|GAME]               a window; FILE a .tap, .tzx, .sna or .z80
     zx128 [FILE|GAME]                    the same, a 128K (its ROMs, banks, AY)
     zxspectrum --headless [FILE|GAME]    no window: the machine and its service
     zxspectrum --bench N [--no-service] [FILE|GAME]
                                          N frames as fast as it can, the screen
                                          made each frame as for a window: frames
                                          a second (the package's MYNOS.md)

   Keys: letters, digits, Enter, Space; Shift and a letter: CAPS SHIFT
   and it, Ctrl and a letter: SYMBOL SHIFT and it; the punctuation the
   Spectrum has (the double quote, the colon, the comma, the signs...)
   as SYMBOL SHIFT and its key; Backspace: DELETE (CAPS SHIFT and 0); the arrows:
   CAPS SHIFT and 5-8. F5 the NMI button (the Spectranet's menu). F2 the poke screen (GAME.pok beside the game: its
   cheats on and off), Page Up pauses, Page Down turns the sound on and
   off, Escape quits (P and M are the Spectrum's). *)

let rom_path name =
  let beside = Filename.concat (Filename.dirname Sys.argv.(0)) name in
  if Sys.file_exists beside then beside else "/usr/local/pkg/zxspectrum/" ^ name

let read_file f =
  let ic = open_in_bin f in
  Fun.protect ~finally:(fun () -> close_in ic) (fun () -> really_input_string ic (in_channel_length ic))

(* ---- a window's key: the Spectrum's keys it holds ---- *)

let ss k = Some [ Keyboard.Symbol_shift; k ]
let cs k = Some [ Keyboard.Caps_shift; k ]
let symbols = [
  "\"", 'P'; ":", 'Z'; ";", 'O'; ",", 'N'; ".", 'M'; "+", 'K'; "-", 'J'; "*", 'B'; "/", 'V';
  "=", 'L'; "<", 'R'; ">", 'T'; "?", 'C'; "^", 'H'; "'", '7'; "!", '1'; "@", '2'; "#", '3';
  "$", '4'; "%", '5'; "&", '6'; "(", '8'; ")", '9'; "_", '0' ]

let keys_of s =
  let open Keyboard in
  match s with
  | "\r" | "\n" -> Some [ Enter ]
  | " " -> Some [ Space ]
  | "\127" | "\b" -> cs (Digit 0)
  | "\027[D" -> cs (Digit 5) | "\027[B" -> cs (Digit 6)
  | "\027[A" -> cs (Digit 7) | "\027[C" -> cs (Digit 8)
  | "\027[15~" -> Some [ Nmi ]                (* F5: the NMI button (the Spectranet's menu) *)
  | _ when String.length s = 1 ->
    let c = s.[0] in
    if c >= 'a' && c <= 'z' then Some [ Letter (Char.uppercase_ascii c) ]
    else if c >= 'A' && c <= 'Z' then cs (Letter c)
    else if c >= '0' && c <= '9' then Some [ Digit (Char.code c - 48) ]
    else if c >= '\001' && c <= '\026' then ss (Letter (Char.chr (Char.code c + 64)))
    else (match List.assoc_opt s symbols with
        | Some k when k >= '0' && k <= '9' -> ss (Digit (Char.code k - 48))
        | Some k -> ss (Letter k)
        | None -> None)
  | _ -> None

module Machine (P : sig val m128 : bool end) = struct
  type t = Spectrum.t
  type key = Keyboard.key

  let program = "zxspectrum"
  let service = if P.m128 then "zx128" else "zx"
  let title = if P.m128 then "ZX Spectrum 128K" else "ZX Spectrum"
  let hz _ = 50.
  let width = Ula.width
  let height = Ula.height
  let x_scale = 2
  let game_exts = [ ".tap"; ".tzx"; ".z80"; ".sna"; ".mdr"; ".hdf"; ".img" ]

  let create () =
    let names = if P.m128 then [ "128-0.rom"; "128-1.rom" ] else [ "48.rom" ] in
    let roms = List.map (fun n ->
        let f = rom_path n in
        if not (Sys.file_exists f) then
          failwith ("no ROM: " ^ n ^ " is not in /usr/local/pkg/zxspectrum (pkg install zxspectrum)");
        read_file f) names in
    (* the Interface 1's ROM, with the package (mynos-sae0): its Microdrives
       there to be put on (the Media menu) *)
    let if1 = let f = rom_path "if1-2.rom" in if Sys.file_exists f then Some (read_file f) else None in
    (* the DivIDE's firmware, the user's (ESXDOS: ESXIDE.BIN, 8 KB), in
       ~/roms/zx (mynos-dlo6); without it the DivIDE does not map
       itself, its disk read and written by a program's own *)
    let divide () =
      let dir = Retro_video.home ^ "/roms/zx" in
      match (try Array.to_list (Sys.readdir dir) with Sys_error _ -> []) |> List.find_opt (fun f ->
          List.mem (String.lowercase_ascii f) [ "esxide.bin"; "esxdos.rom"; "divide.rom"; "esxdos.bin" ]
          && (try String.length (read_file (Filename.concat dir f)) = 8192 with _ -> false)) with
      | Some f -> read_file (Filename.concat dir f)
      | None -> "" in
    (* the Spectranet's flash (mynos-rpxa): its firmware, the user's (its
       installer.tap writes it), kept in ~/roms/zx *)
    let snet_file = Retro_video.home ^ "/roms/zx/spectranet.flash" in
    let snet_read () = try read_file snet_file with _ -> "" in
    let snet_keep s =
      (try Sys.mkdir (Retro_video.home ^ "/roms") 0o755 with _ -> ());
      (try Sys.mkdir (Retro_video.home ^ "/roms/zx") 0o755 with _ -> ());
      let tmp = snet_file ^ ".new" in
      Out_channel.with_open_bin tmp (fun oc -> output_string oc s);
      Sys.rename tmp snet_file in
    let t = Spectrum.create ?if1 ~divide ~spectranet:(snet_read, snet_keep) ~rom:(String.concat "" roms) () in
    (* --spectranet: the card attached from the start; --joystick KIND *)
    if Array.mem "--spectranet" Sys.argv then Spectrum.set_spectranet t true;
    (let rec joy = function
       | "--joystick" :: k :: _ ->
         (match List.assoc_opt k [ "none", `None; "kempston", `Kempston; "cursor", `Cursor; "protek", `Cursor;
                                   "sinclair", `Sinclair1; "sinclair1", `Sinclair1; "sinclair2", `Sinclair2 ] with
          | Some j -> Spectrum.set_joystick t j
          | None -> prerr_endline "zxspectrum: --joystick none, kempston, cursor, sinclair1 or sinclair2")
       | _ :: r -> joy r | [] -> () in
     joy (Array.to_list Sys.argv));
    t

  let machine _ = if P.m128 then "ZX Spectrum 128K" else "ZX Spectrum 48K"
  let rom_name _ = if P.m128 then "Sinclair 128K (Amstrad)" else "Sinclair 48K BASIC (Amstrad)"
  let z80 = Spectrum.z80
  let frame = Spectrum.frame
  let conv = function
    | Spectrum.Frame_done -> Emu_frontend.Frame_done
    | Spectrum.Breakpoint pc -> Emu_frontend.Breakpoint pc
    | Spectrum.Watch (pc, a) -> Emu_frontend.Watch (pc, a)
  let run_fast t = conv (Spectrum.run_fast t)
  let run_checked t ~check = conv (Spectrum.run_checked t ~check)
  let step t = conv (Spectrum.step t)
  let set_watch = Spectrum.set_watch
  let press = Spectrum.press
  (* a game controller: its buttons 1 and 3 fire, 2 and 4 the second button *)
  let set_pad t ~dirs ~buttons =
    Spectrum.set_pad t ~dirs ~fire:(buttons land 0b0101 <> 0) ~fire2:(buttons land 0b1010 <> 0)
  let keys_of = keys_of
  let queue_keys t s = Spectrum.queue_keys t (Keyboard.parse s)
  let keys_pending = Spectrum.keys_pending
  let key_names = Keyboard.names
  let peek = Spectrum.peek
  let poke = Spectrum.poke
  let screen = Spectrum.screen
  let set_draw _ _ = ()                       (* the ULA draws when asked *)
  let changed = Spectrum.changed
  let screen_text = Spectrum.screen_text
  let cycles = Spectrum.cycles
  let debug_output = Spectrum.debug_output
  let key_name = Keyboard.name
  let keys_named s = if s = "" then [] else List.concat_map fst (Keyboard.parse s)
  let set_audio = Spectrum.set_audio
  let audio_samples = Spectrum.audio_samples
  let load = Spectrum.load
  let save_state = Spectrum.save_state
  let reset = Spectrum.reset
  let reset_keeps_loaded = false              (* the tape is gone *)
  (* emu/1's recordings: an RZX (Spectrum.rzx_record) *)
  let rzx_record = Spectrum.rzx_record
  let rzx_save t f = Spectrum.rzx_record_save t f; Spectrum.rzx_recorded t
  let rzx_stop = Spectrum.rzx_record_stop
  let tape_playing = Spectrum.tape_playing
  let tapes = true
  let tape_speeds = true
  let state_ext = ".z80"
  let recordings = true
  let tape = Spectrum.tape_control
  let tape_status = Spectrum.tape_status
  let set_instant = Spectrum.set_instant
  let options = Spectrum.joysticks
  let set_option t n = Spectrum.set_joystick t (List.nth Spectrum.joystick_kinds n)
  let interfaces = Spectrum.interfaces
  let set_interface = Spectrum.set_interface
  let interface_notice = Spectrum.interface_notice
  let drives t =
    List.map (fun (label, exts, dir, blank) -> { Emu_frontend.label; exts; dir; blank }) (Spectrum.drives t)
  let drive_status = Spectrum.drive_status
  let drive_insert = Spectrum.drive_insert
  let drive_new = Spectrum.drive_new
  let drive_eject = Spectrum.drive_eject
  let flush = Spectrum.save_drives
end

module F48 = Emu_frontend.Make (Machine (struct let m128 = false end))
module F128 = Emu_frontend.Make (Machine (struct let m128 = true end))

(* zxspectrum and zx128 are scripts of one line that run this program
   (pkg's COMMANDS): their path comes first *)
let () =
  let rec plain = function
    | "--spectranet" :: r -> plain r
    | "--joystick" :: _ :: r -> plain r
    | a :: r -> a :: plain r
    | [] -> [] in
  match plain (List.tl (Array.to_list Sys.argv)) with
  | script :: rest when String.contains script '/' && Filename.basename script = "zx128" -> F128.main ~args:rest ()
  | script :: rest when String.contains script '/' && Filename.basename script = "zxspectrum" ->
    (match rest with "--128" :: r -> F128.main ~args:r () | _ -> F48.main ~args:rest ())
  | "--128" :: rest -> F128.main ~args:rest ()
  | args -> F48.main ~args ()
