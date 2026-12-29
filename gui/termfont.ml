(* The Terminal's font size (mynos-qmih), shared by the Terminal and
   Settings: the setting in ~/.terminal, "font auto" (or no file: the
   size from the screen) or "font N" (N pixels to the em). The Terminal
   writes it at Ctrl+= and Ctrl+- (a size), Ctrl+0 (automatic); Settings
   too; terminals read it when they open and when they get the focus. *)

let file = Filename.concat (Users.home ()) ".terminal"

(* the sizes Ctrl+= and Ctrl+- step through *)
let sizes = [| 8; 9; 10; 11; 12; 13; 14; 15; 16; 17; 18; 20; 22; 24; 26; 28; 32; 36; 40; 48; 56; 64 |]
let smallest = sizes.(0)
let largest = sizes.(Array.length sizes - 1)

type t = Auto | Size of int

let read () =
  match In_channel.with_open_bin file In_channel.input_all with
  | exception Sys_error _ -> Auto
  | s ->
    match Scanf.sscanf_opt (String.trim s) "font %d%!" Fun.id with
    | Some n when n >= smallest && n <= largest -> Size n
    | _ -> Auto

let write v =
  try Save.file file (fun oc ->
      match v with
      | Auto -> output_string oc "font auto\n"
      | Size n -> Printf.fprintf oc "font %d\n" n)
  with Sys_error _ -> ()

let larger n = Option.value ~default:n (Array.find_opt (fun s -> s > n) sizes)
let smaller n = Option.value ~default:n (List.find_opt (fun s -> s < n) (List.rev (Array.to_list sizes)))

(* The size from the screen: the default's 13 pixels at 96 pixels an inch
   (a desktop monitor's, where the default was chosen), as many more as
   the screen's pixels are denser (its picture's width in millimetres,
   from its EDID, over the session's width in pixels); never below 13,
   never so large that 80 x 24 cells and the window's frame do not fit
   the screen. With the density, None where the screen's size is not
   known (13 then). *)
let auto ?display () =
  match (match display with Some d -> d | None -> Display.connect ()) with
  | exception _ -> (Uifont.default_size, None)
  | d ->
    match Display.screen_size d, Display.physical ~display:d () with
    | exception _ -> (Uifont.default_size, None)
    | _, None -> (Uifont.default_size, None)
    | (sw, sh), Some (mw, _) ->
      let dpi = float sw *. 25.4 /. float mw in
      let want = min largest (int_of_float (Float.round (float Uifont.default_size *. dpi /. 96.))) in
      let fits n =
        let c = Uifont.cells n in
        80 * Uifont.cell_w c + 20 <= sw && 24 * Uifont.cell_h c + 54 <= sh in
      let rec cap n = if n <= Uifont.default_size || fits n then n else cap (n - 1) in
      (max Uifont.default_size (cap want), Some dpi)

(* the size a setting means *)
let size ?display = function
  | Size n -> n
  | Auto -> fst (auto ?display ())
