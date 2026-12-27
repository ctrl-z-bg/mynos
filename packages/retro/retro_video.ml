(* Retro_video: the emulators' video settings (the owner's, 2026-12-20,
   mynos-zkyj). The screen's look, its size, and the looks' numbers. Set
   in the Video menu, and in the status line (Adjust, F4): Up and Down
   choose a setting, Left and Right change it, seen at once on the running
   game (the size from the next start: the window's); F4 or Esc closes and
   keeps them, in ~/.PROGRAM.video, one "key value" a line.

   The looks (the owner's: in the display controller, but for a few):
   - Crisp: the pixels as they are, enlarged by the display.
   - Television: scanlines as a layer over the picture, dark rows between
     its lines (Retro_screen's overlay), and a softness across by a
     kernel adding up to one: what a display controller composes and
     scales itself (the Pi 5's HVS: for nothing).
   - Television tube: the scanlines made by the scaling itself, a Gaussian
     beam narrower than a line, brighter than one: bright colours close
     their gaps as on a tube. Where it is scaled is displayd's business
     (the Pis' HVS since next f4f5270c, the kernel's shape and its sums
     as an overlay of displayd's; a PC's planes have no kernels: in
     software): the menu does not say.
   - Television: glowing scanlines: Television's, and over them a copy of
     the picture smoothed by the display, its pixels opaque as they are
     bright: bright lines cover their gaps, dark ones keep them, as a
     tube's do, composed by the display (Retro_screen's glow).
   - LCD: a grid between the pixels, a layer over them, as Television. *)

type look = Crisp | Crt | Glow | Tube | Lcd

type t = {
  mutable look : look;
  mutable size : int;                  (* the window's scale, 2 to 4, from the next start *)
  mutable lines : int;                 (* Television's scanlines: 0 light, 1 medium, 2 dark *)
  mutable beam : int;                  (* the tube's: 0 strong, 1 classic, 2 soft *)
  mutable bright : int;                (* the tube's brightness, in tenths: 10 to 16 *)
  mutable soft : int;                  (* across: 0 none, 1 soft, 2 softer *)
  mutable grid : int;                  (* the LCD's grid: 0 faint, 1 medium, 2 strong *)
}

let default look =
  { look; size = (if look = Crisp then 2 else 3); lines = 1; beam = 1; bright = 14; soft = 1; grid = 0 }

(* the home of who runs this program (login's HOME); /home/user on a MyNOS
   of one user, from before *)
let home = match Sys.getenv_opt "HOME" with
  | Some h when h <> "" && h.[0] = '/' -> h
  | _ -> "/home/user"

let file program = home ^ "/." ^ program ^ ".video"

let looks = [| Crisp; Crt; Glow; Tube; Lcd |]
let look_name = function Crisp -> "crisp" | Crt -> "crt" | Glow -> "glow" | Tube -> "tube" | Lcd -> "lcd"
let index_of_look l = match l with Crisp -> 0 | Crt -> 1 | Glow -> 2 | Tube -> 3 | Lcd -> 4

let clamp lo hi v = max lo (min hi v)

(* the settings kept, over [d] (none kept, or unreadable: d) *)
let load ~program d =
  let t = { d with look = d.look } in
  (match In_channel.with_open_bin (file program) In_channel.input_all with
   | exception Sys_error _ -> ()
   | s ->
     List.iter (fun line ->
         match String.split_on_char ' ' (String.trim line) with
         | [ "look"; n ] -> Array.iter (fun l -> if look_name l = n then t.look <- l) looks
         | [ k; v ] ->
           (match int_of_string_opt v with
            | None -> ()
            | Some n ->
              match k with
              | "size" -> t.size <- clamp 2 4 n
              | "lines" -> t.lines <- clamp 0 2 n
              | "beam" -> t.beam <- clamp 0 2 n
              | "bright" -> t.bright <- clamp 10 16 n
              | "soft" -> t.soft <- clamp 0 2 n
              | "grid" -> t.grid <- clamp 0 2 n
              | _ -> ())
         | _ -> ()) (String.split_on_char '\n' s));
  t

let save ~program t =
  try
    Out_channel.with_open_bin (file program) (fun oc ->
        Printf.fprintf oc "look %s\nsize %d\nlines %d\nbeam %d\nbright %d\nsoft %d\ngrid %d\n"
          (look_name t.look) t.size t.lines t.beam t.bright t.soft t.grid)
  with Sys_error _ -> ()

(* ---- what the display is asked for ---- *)

let gauss s x = exp (-. x *. x /. (2. *. s *. s))
let beams = [| "strong"; "classic"; "soft" |]
let beam_sigma = [| 0.22; 0.30; 0.42 |]
let beam_bright = [| 13; 14; 10 |]             (* (each tube's brightness, set with it) *)

(* across, softly, adding up to one at every place (a controller's own):
   a triangle (bilinear), a cubic B-spline (softer) *)
let soft_across t =
  match t.soft with
  | 0 -> None
  | 1 -> Some (Display.kernel (fun x -> Float.max 0. (1. -. x)))
  | _ -> Some (Display.kernel (fun x ->
      if x < 1. then 2. /. 3. -. x *. x +. x *. x *. x /. 2.
      else if x < 2. then (2. -. x) ** 3. /. 6. else 0.))

(* the kernels, across and down (None: the nearest pixel) *)
let kernels t =
  match t.look with
  | Crisp | Lcd -> None, None
  | Crt | Glow -> soft_across t, None
  | Tube ->
    let b = float t.bright /. 10. in
    Some (Display.kernel (fun x -> 0.855 *. gauss 0.45 x)),
    Some (Display.kernel (fun x -> b *. gauss beam_sigma.(t.beam) x))

(* the layer over the picture: scanlines (the darkness of the rows between
   its lines, 0 to 1), a grid (of the rows and columns between its
   pixels), or none *)
let overlay t =
  match t.look with
  | Crt | Glow -> `Scanlines [| 0.35; 0.55; 0.75 |].(t.lines)
  | Lcd -> `Grid [| 0.20; 0.35; 0.50 |].(t.grid)
  | Crisp | Tube -> `None

(* a copy of the picture over the rest, glowing (Glow's) *)
let glow t = t.look = Glow

(* a look chosen: its numbers with it *)
let set_look t l =
  t.look <- l;
  if l = Tube then t.bright <- beam_bright.(t.beam);
  if (l = Tube || l = Lcd) && t.size < 3 then t.size <- 3     (* (a tube's beam and a grid need 3 times) *)
let set_beam t b = t.beam <- b; if t.look = Tube then t.bright <- beam_bright.(b)

(* the size the window opens at: the one chosen, or the largest under it
   that fits the screen (its top bar 24, a title bar 22, the window's own
   menu bar and status line [extra]; 2 at least); with a word for the
   status line when it is smaller *)
let fit ~width ~height ~extra size =
  match Display.screen_size (Display.connect ()) with
  | exception _ -> size, None
  | sw, sh ->
    let rec go s =
      if s <= 2 || (width s <= sw - 8 && height s + extra <= sh - 24 - 22 - 8) then max 2 s else go (s - 1) in
    let s = go size in
    s, if s < size then Some (Printf.sprintf "%d x does not fit this screen: %d x" size s) else None


(* ---- set in the status line ---- *)

let items = [| "look"; "size"; "scanlines"; "tube"; "tube's brightness"; "softness across"; "LCD grid" |]

let value t ~size_now i =
  match i with
  | 0 -> (match t.look with Crisp -> "crisp" | Crt -> "television" | Glow -> "television, glowing"
                          | Tube -> "television tube" | Lcd -> "LCD")
  | 1 -> Printf.sprintf "%d x%s" t.size (if t.size <> size_now then " (from the next start)" else "")
  | 2 -> [| "light"; "medium"; "dark" |].(t.lines)
  | 3 -> beams.(t.beam)
  | 4 -> Printf.sprintf "%d.%d" (t.bright / 10) (t.bright mod 10)
  | 5 -> [| "none"; "soft"; "softer" |].(t.soft)
  | _ -> [| "faint"; "medium"; "strong" |].(t.grid)

(* item i changed by d (-1 or +1) *)
let change t i d =
  let wrap n v = ((v mod n) + n) mod n in
  match i with
  | 0 -> set_look t looks.(wrap 5 (index_of_look t.look + d))
  | 1 -> t.size <- clamp 2 4 (t.size + d)
  | 2 -> t.lines <- clamp 0 2 (t.lines + d)
  | 3 -> set_beam t (clamp 0 2 (t.beam + d))
  | 4 -> t.bright <- clamp 10 16 (t.bright + d)
  | 5 -> t.soft <- clamp 0 2 (t.soft + d)
  | _ -> t.grid <- clamp 0 2 (t.grid + d)

(* a key while the settings are open (sel the setting chosen): `Changed
   (the look to be set again), `Close, or `None *)
let key t sel k =
  let n = Array.length items in
  match k with
  | "\027[A" -> sel := (!sel + n - 1) mod n; `None
  | "\027[B" -> sel := (!sel + 1) mod n; `None
  | "\027[D" -> change t !sel (-1); `Changed
  | "\027[C" | "\r" | "\n" | " " -> change t !sel 1; `Changed
  | "\027[14~" | "\027" -> `Close
  | _ -> `None

(* the status line's text while open *)
let line t ~size_now sel =
  Printf.sprintf "Video: %s %s   Up Down: setting, Left Right: value, F4: done"
    items.(sel) (value t ~size_now sel)

(* ---- the Video menu of a menu bar (Gui's) ---- *)

(* its labels, the settings now marked *)
let menu t =
  let mark b s = (if b then "* " else "  ") ^ s in
  let tube b = mark (t.look = Tube && t.beam = b) ("Television tube: " ^ beams.(b)) in
  [ mark (t.look = Crisp) "Crisp"; mark (t.look = Crt) "Television: scanlines";
    mark (t.look = Glow) "Television: glowing scanlines"; tube 0; tube 1; tube 2;
    mark (t.look = Lcd) "LCD"; "-";
    mark (t.size = 2) "2 x"; mark (t.size = 3) "3 x"; mark (t.size = 4) "4 x"; "-";
    "Adjust...        F4" ]

(* its label i chosen: `Look (the look to be set again; kept), `Size
   (kept: from the next start), `Adjust (the settings in the status
   line), `None *)
let chosen ~program t i =
  match i with
  | 0 -> set_look t Crisp; save ~program t; `Look
  | 1 -> set_look t Crt; save ~program t; `Look
  | 2 -> set_look t Glow; save ~program t; `Look
  | 3 | 4 | 5 -> t.beam <- i - 3; set_look t Tube; save ~program t; `Look
  | 6 -> set_look t Lcd; save ~program t; `Look
  | 8 | 9 | 10 -> t.size <- i - 6; save ~program t; `Size
  | 12 -> `Adjust
  | _ -> `None

(* a word for the status line once the size chosen is not the window's *)
let size_note t ~size_now =
  if t.size = size_now then None else Some (Printf.sprintf "%d x from the next start" t.size)
