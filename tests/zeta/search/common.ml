(* The searches' MSX: packages/msx's emulator, the machine run_rom makes
   (C-BIOS, the same frames), and the beam search (beam.ml) over it, each
   kept run's machine a state in memory (Msx.state). *)

include Beam

(* C-BIOS's MSX1 or MSX2, as run_rom makes them *)
let machine ~root ~msx2 rom =
  let cb f = read (Filename.concat root ("third_party/cbios/" ^ f)) in
  let m = if msx2 then
      Msx.create ~sub:(cb "cbios_sub.rom") ~bios:(cb "cbios_main_msx2.rom") ~logo:(cb "cbios_logo_msx2.rom") ()
    else Msx.create ~bios:(cb "cbios_main_msx1.rom") ~logo:(cb "cbios_logo_msx1.rom") () in
  ignore (Msx.load m rom);
  m

let peek m a = Msx.peek m Emu_proto.Cpu a
let peek16 m a = peek m a lor (peek m (a + 1) lsl 8)
(* an actor's field of 2 bytes: its high bytes 256 on (zt's fields) *)
let field_hi m a = peek m (a + 256)

(* the keys a run holds: "UP+SPACE" *)
let all_keys = List.concat_map fst (Msx_keys.parse "UP+DOWN+LEFT+RIGHT+SPACE+M")
let hold m keys =
  let ks = if keys = "" then [] else List.concat_map fst (Msx_keys.parse keys) in
  List.iter (fun k -> Msx.press m k (List.mem k ks)) all_keys

(* the log lines (the debugdevice) printed so far, taken *)
let log m = Msx.debug_output m

(* run frames 1..upto as run_rom does: the input's keys from their frame
   on, [each f] after frame f *)
let play m input ?(from = 1) ?(each = fun _ -> ()) upto =
  for f = from to upto do
    List.iter (fun (at, k) -> if at = f then hold m k) input;
    ignore (Msx.run_fast m);
    each f
  done

(* the beam search (Beam.search) on an MSX: its states in memory *)
let search ?beam ?wide ?keep ?max_segments ?on_segment m =
  Beam.search ?beam ?wide ?keep ?max_segments ?on_segment m
    ~save:(fun () -> Msx.state m) ~restore:(Msx.set_state m) ~log:(fun () -> log m)
