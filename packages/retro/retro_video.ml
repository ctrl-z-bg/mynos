(* Retro_video: the emulators' video settings (the owner's, 2026-12-20,
   mynos-zkyj). The screen's look (crisp, an old television's, a
   handheld's LCD), its size, and the looks' numbers, made by the
   display's scaling kernels (display/1's layer_kernel, through
   Retro_screen). Set in the status line (F4): Up and Down choose a
   setting, Left and Right change it, seen at once on the running game
   (the size from the next start: the window's); F4 or Esc closes and
   keeps them, in /home/user/.PROGRAM.video, one "key value" a line. *)

type look = Crisp | Crt | Lcd

type t = {
  mutable look : look;
  mutable size : int;                  (* the window's scale, 2 to 4, from the next start *)
  mutable bright : int;                (* the look's brightness, in tenths: 10 to 16 (above 10: in software) *)
  mutable beam : int;                  (* its width: 0 thin, 1 normal, 2 wide *)
  mutable soft : int;                  (* across: 0 none, 1 soft, 2 softer *)
  mutable grid : int;                  (* the LCD's grid: 0 faint, 1 medium, 2 strong *)
}

let default look = { look; size = (if look = Crisp then 2 else 3); bright = 10; beam = 2; soft = 1; grid = 0 }

let file program = "/home/user/." ^ program ^ ".video"

let look_name = function Crisp -> "crisp" | Crt -> "crt" | Lcd -> "lcd"

let clamp lo hi v = max lo (min hi v)

(* the settings kept, over [d] (none kept, or unreadable: d) *)
let load ~program d =
  let t = { d with look = d.look } in
  (match In_channel.with_open_bin (file program) In_channel.input_all with
   | exception Sys_error _ -> ()
   | s ->
     List.iter (fun line ->
         match String.split_on_char ' ' (String.trim line) with
         | [ "look"; "crisp" ] -> t.look <- Crisp
         | [ "look"; "crt" ] -> t.look <- Crt
         | [ "look"; "lcd" ] -> t.look <- Lcd
         | [ k; v ] ->
           (match int_of_string_opt v with
            | None -> ()
            | Some n ->
              match k with
              | "size" -> t.size <- clamp 2 4 n
              | "bright" -> t.bright <- clamp 10 16 n
              | "beam" -> t.beam <- clamp 0 2 n
              | "soft" -> t.soft <- clamp 0 2 n
              | "grid" -> t.grid <- clamp 0 2 n
              | _ -> ())
         | _ -> ()) (String.split_on_char '\n' s));
  t

let save ~program t =
  try
    Out_channel.with_open_bin (file program) (fun oc ->
        Printf.fprintf oc "look %s\nsize %d\nbright %d\nbeam %d\nsoft %d\ngrid %d\n"
          (look_name t.look) t.size t.bright t.beam t.soft t.grid)
  with Sys_error _ -> ()

(* the kernels, across and down (None: the nearest pixel). The CRT's:
   down a Gaussian beam narrower than a line (scanlines need 3 times down
   or more; the wide one, the default, as bright as a crisp picture, its
   gaps softer); across a soft one, adding up to about one. The LCD's: a
   flat kernel a little narrower than a pixel both ways, a grid between
   the pixels. Their weights 255/256 at most, as a display controller
   takes them (the Pi 5's: 9-bit coefficients; the owner's, 2026-12-20):
   the display scales for nothing. Brighter than 1.0 (the gaps' light
   given back: bright colours saturate and close their gaps, a tube's beam
   wider the brighter) only displayd can: in software *)
let gauss s x = exp (-. x *. x /. (2. *. s *. s))
let in_software t = t.look <> Crisp && t.bright > 10
let kernel t f =
  let k = Display.kernel (fun x -> float t.bright /. 10. *. f x) in
  if in_software t then k else Array.map (min 255) k
let kernels t =
  match t.look with
  | Crisp -> None, None
  | Crt ->
    let s = [| 0.30; 0.36; 0.42 |].(t.beam) in
    let across = match t.soft with
      | 0 -> None
      | 1 -> Some (Array.map (min 255) (Display.kernel (fun x -> 0.855 *. gauss 0.45 x)))
      | _ -> Some (Array.map (min 255) (Display.kernel (fun x -> 0.664 *. gauss 0.60 x))) in
    across, Some (kernel t (gauss s))
  | Lcd ->
    let t0 = [| 0.28; 0.25; 0.18 |].(t.grid) in
    let k = kernel t (fun x ->
        let u = Float.min 1. (Float.max 0. ((x -. t0) /. (0.6 -. t0))) in 1. -. u *. u *. (3. -. 2. *. u)) in
    Some k, Some k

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

let items = [| "look"; "size"; "brightness"; "scanlines, width"; "softness across"; "LCD grid" |]

let value t ~size_now i =
  match i with
  | 0 -> (match t.look with Crisp -> "crisp" | Crt -> "CRT" | Lcd -> "LCD")
  | 1 -> Printf.sprintf "%d x%s" t.size (if t.size <> size_now then " (from the next start)" else "")
  | 2 -> Printf.sprintf "%d.%d%s" (t.bright / 10) (t.bright mod 10) (if in_software t then " (in software)" else "")
  | 3 -> [| "thin"; "normal"; "wide" |].(t.beam)
  | 4 -> [| "none"; "soft"; "softer" |].(t.soft)
  | _ -> [| "faint"; "medium"; "strong" |].(t.grid)

(* item i changed by d (-1 or +1) *)
let change t i d =
  let wrap n v = ((v mod n) + n) mod n in
  match i with
  | 0 ->
    t.look <- [| Crisp; Crt; Lcd |].(wrap 3 ((match t.look with Crisp -> 0 | Crt -> 1 | Lcd -> 2) + d));
    if t.look <> Crisp && t.size < 3 then t.size <- 3          (* (scanlines and grids need 3 times) *)
  | 1 -> t.size <- clamp 2 4 (t.size + d)
  | 2 -> t.bright <- clamp 10 16 (t.bright + d)
  | 3 -> t.beam <- clamp 0 2 (t.beam + d)
  | 4 -> t.soft <- clamp 0 2 (t.soft + d)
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
  [ mark (t.look = Crisp) "Crisp"; mark (t.look = Crt) "Television (CRT)"; mark (t.look = Lcd) "LCD"; "-";
    mark (t.size = 2) "2 x"; mark (t.size = 3) "3 x"; mark (t.size = 4) "4 x"; "-";
    "Adjust...        F4" ]

(* its label i chosen: `Look (the look to be set again; kept), `Size
   (kept: from the next start), `Adjust (the settings in the status
   line), `None *)
let chosen ~program t i =
  match i with
  | 0 | 1 | 2 ->
    t.look <- [| Crisp; Crt; Lcd |].(i);
    if t.look <> Crisp && t.size < 3 then t.size <- 3;
    save ~program t; `Look
  | 4 | 5 | 6 -> t.size <- i - 2; save ~program t; `Size
  | 8 -> `Adjust
  | _ -> `None

(* a word for the status line once the size chosen is not the window's *)
let size_note t ~size_now =
  if t.size = size_now then None else Some (Printf.sprintf "%d x from the next start" t.size)
