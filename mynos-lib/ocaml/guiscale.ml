(* The scale of programs' windows (mynos-69ff): guiscale.mli *)

let file () = Filename.concat (Users.home ()) ".gui-scale"

let steps = [ 75; 100; 125; 150; 175; 200 ]

type t = Auto | Percent of int

let read () =
  match In_channel.with_open_bin (file ()) In_channel.input_all with
  | exception Sys_error _ -> Auto
  | s ->
    match Scanf.sscanf_opt (String.trim s) "scale %d%!" Fun.id with
    | Some p when List.mem p steps -> Percent p
    | _ -> Auto

let write v =
  try Save.file (file ()) (fun oc ->
      match v with
      | Auto -> output_string oc "scale auto\n"
      | Percent p -> Printf.fprintf oc "scale %d\n" p)
  with Sys_error _ -> ()

(* the step nearest to [x] percent *)
let nearest x =
  List.fold_left (fun best p -> if abs (p - x) < abs (best - x) then p else best) 100 steps

let auto ?display () =
  match (match display with Some d -> d | None -> Display.connect ()) with
  | exception _ -> (100, None)
  | d ->
    match Display.screen_size d, Display.physical ~display:d () with
    | exception _ -> (100, None)
    | _, None -> (100, None)
    | (sw, sh), Some (mw, _) ->
      let dpi = float sw *. 25.4 /. float mw in
      let want = nearest (int_of_float (Float.round (100. *. dpi /. 96.))) in
      (* the screen kept at least 1024 x 720 of programs' pixels *)
      let room = min (sw * 100 / 1024) (sh * 100 / 720) in
      let fits = List.fold_left (fun best p -> if p <= room && p > best then p else best) 100 steps in
      (max 100 (min want fits), Some dpi)

let percent ?display = function
  | Percent p -> p
  | Auto -> fst (auto ?display ())

let larger p = match List.find_opt (fun s -> s > p) steps with Some s -> s | None -> p
let smaller p = match List.find_opt (fun s -> s < p) (List.rev steps) with Some s -> s | None -> p
