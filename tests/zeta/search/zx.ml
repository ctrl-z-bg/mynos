(* The searches' Spectrum: packages/zxspectrum's emulator, the machine
   run_zx makes (MODEL=128: the 128K's two ROMs; the game's .z80 loaded,
   the same frames), and the beam search (beam.ml) over it, each kept run's
   machine a state on disk (Spectrum.save_state: a .z80 and its .ft, in
   DIR), deleted when the search no longer keeps it. *)

include Beam

let machine ~root ~m128 file =
  let rd n = read (Filename.concat root ("packages/zxspectrum/" ^ n)) in
  let rom = if m128 then rd "128-0.rom" ^ rd "128-1.rom" else rd "48.rom" in
  let m = Spectrum.create ~rom in
  ignore (Spectrum.load m file);
  m

let peek m a = Spectrum.peek m Emu_proto.Cpu a
let peek16 m a = peek m a lor (peek m (a + 1) lsl 8)
(* an actor's field of 2 bytes: its high bytes 256 on (zt's fields) *)
let field_hi m a = peek m (a + 256)

(* the keys a run holds, named as the tests name them (run_zx): the
   directions the Spectrum's cursor keys 7 6 5 8 *)
let zx_names k =
  String.concat "+" (List.map (function "UP" -> "7" | "DOWN" -> "6" | "LEFT" -> "5" | "RIGHT" -> "8" | n -> n)
                       (String.split_on_char '+' k))
let held = ref []
let hold m keys =
  let ks = if keys = "" then [] else List.concat_map fst (Keyboard.parse (zx_names keys)) in
  List.iter (fun x -> if not (List.mem x ks) then Spectrum.press m x false) !held;
  List.iter (fun x -> Spectrum.press m x true) ks;
  held := ks

let log m = Spectrum.debug_output m

(* run frames from..upto as run_zx does: the input's keys from their frame
   on, [each f] after frame f *)
let play m input ?(from = 1) ?(each = fun _ -> ()) upto =
  for f = from to upto do
    List.iter (fun (at, k) -> if at = f then hold m k) input;
    ignore (Spectrum.run_fast m);
    each f
  done

(* the beam search (Beam.search) on a Spectrum: its states files in dir,
   the keys held with each (a state does not keep them) *)
let search ?beam ?wide ?keep ?max_segments ?on_segment ~dir m =
  let n = ref 0 in
  let save () =
    incr n;
    let f = Filename.concat dir (Printf.sprintf "%d.z80" !n) in
    Spectrum.save_state m f;
    f, !held in
  let restore (f, h) =
    ignore (Spectrum.load_state m f);
    List.iter (fun x -> Spectrum.press m x false) !held;
    List.iter (fun x -> Spectrum.press m x true) h;
    held := h in
  let forget (f, _) = (try Sys.remove f with _ -> ()); (try Sys.remove (f ^ ".ft") with _ -> ()) in
  Beam.search ?beam ?wide ?keep ?max_segments ?on_segment ~forget m ~save ~restore ~log:(fun () -> log m)
