(* The controls (SPEC §B4): the sticks and the buttons a game declares in
   `controls:`, their sources on the machine built, their bits in the input
   bytes (zt_in_cur, the last frame's in zt_in_prev), and the routine that
   reads them once a frame (wait frame calls it). Without `controls:` the
   runtime's zt_input_poll reads the defaults: move, fire, fire2 in byte 0. *)

open Syntax

type src =
  | Key of string                  (* A..Z, 0..9, SPACE, ENTER, UP, DOWN, LEFT, RIGHT *)
  | Keys of string list            (* a stick's keys: up, down, left, right *)
  | Cursors                        (* the cursor keys (ZX: 7 6 5 8; as a button, 0) *)
  | Joy of int                     (* joystick n: its stick, or its button a (4), b (5) *)
  | Joy_button of int * int

type control = {
  name : string;
  stick : bool;                    (* a stick: four bits, up, down, left, right *)
  byte : int;
  bit : int;
  srcs : src list;
}

(* the defaults: their bits as the runtime's zt_input_poll reads them *)
let defaults = [ { name = "move"; stick = true; byte = 0; bit = 0; srcs = [] };
                 { name = "fire"; stick = false; byte = 0; bit = 4; srcs = [] };
                 { name = "fire2"; stick = false; byte = 0; bit = 5; srcs = [] } ]

(* the defaults' sources, for a `controls:` that does not declare them *)
let default_srcs zx = function
  | "move" -> if zx then [ Cursors; Keys [ "Q"; "A"; "O"; "P" ] ] else [ Cursors; Joy 1 ]
  | "fire" -> if zx then [ Key "SPACE"; Key "0" ] else [ Key "SPACE"; Joy_button (1, 4) ]
  | "fire2" -> if zx then [ Key "M" ] else [ Joy_button (1, 5) ]
  | _ -> []

let table = ref defaults
let custom = ref false             (* a controls: block: the routine is ours *)

let reset () = table := defaults; custom := false

let find name = List.find_opt (fun c -> c.name = name) !table

let bytes () = List.fold_left (fun m c -> max m (c.byte + 1)) 1 !table

(* `on M` limits a source to those machines *)
let matches target t =
  t = target || (t = "zx" && String.starts_with ~prefix:"zx" target)
  || (t = "msx" && String.starts_with ~prefix:"msx" target)

let key_names = "the letters, the digits, space, enter, up, down, left, right"

let check_key line k =
  let ok = (String.length k = 1 && ((k >= "A" && k <= "Z") || (k >= "0" && k <= "9")))
           || List.mem k [ "SPACE"; "ENTER"; "UP"; "DOWN"; "LEFT"; "RIGHT" ] in
  if not ok then err line "key %s: the keys are %s" k key_names;
  k

(* a line: stick NAME = SRC, … or button NAME = SRC, …; a source:
   cursors | joy N [a | b] | keys "UDLR" | key K, each [on M] *)
let parse_line target (toks, line) =
  let stick, name, rest = match toks with
    | TName "stick" :: TName n :: TOp "=" :: rest -> true, n, rest
    | TName "button" :: TName n :: TOp "=" :: rest -> false, n, rest
    | _ -> err line "controls: stick NAME = sources, or button NAME = sources" in
  let rec sources acc toks =
    let src, toks = match toks with
      | TName "cursors" :: r ->
        if not stick && not (String.starts_with ~prefix:"zx" target) then
          err line "button %s = cursors: the cursors are a stick's (a button's on the ZX only: 0)" name;
        Cursors, r
      | TName "joy" :: TInt n :: TName ("a" | "b" as ab) :: r ->
        if stick then err line "stick %s = joy %d %s: a stick takes the joystick, a button its a or b" name n ab;
        if n < 1 || n > 2 then err line "joy %d: the joysticks are 1 and 2" n;
        Joy_button (n, if ab = "a" then 4 else 5), r
      | TName "joy" :: TInt n :: r ->
        if not stick then err line "button %s = joy %d: a button is joy %d a, or joy %d b" name n n n;
        if n < 1 || n > 2 then err line "joy %d: the joysticks are 1 and 2" n;
        Joy n, r
      | TName "keys" :: TStr s :: r ->
        if not stick then err line "button %s = keys: a button is a key" name;
        if String.length s <> 4 then err line "keys \"%s\": four keys, up, down, left, right" s;
        Keys (List.init 4 (fun i -> check_key line (String.uppercase_ascii (String.make 1 s.[i])))), r
      | TName "key" :: TName k :: r -> (if stick then err line "stick %s = key: a stick is keys \"UDLR\"" name);
        Key (check_key line (String.uppercase_ascii k)), r
      | TName "key" :: TInt d :: r -> (if stick then err line "stick %s = key: a stick is keys \"UDLR\"" name);
        Key (check_key line (string_of_int d)), r
      | t :: _ -> err line "controls: %s is not a source (cursors, joy N [a | b], keys \"UDLR\", key K)" (show t)
      | [] -> err line "controls: %s: its sources after the =" name in
    let keep, toks = match toks with
      | TName "on" :: TName m :: r ->
        if not (List.mem m [ "msx"; "msx1"; "msx2"; "zx"; "zx48"; "zx128" ]) then
          err line "on %s: the machines are msx, msx1, msx2, zx, zx48, zx128" m;
        matches target m, r
      | r -> true, r in
    let acc = if keep then src :: acc else acc in
    match toks with
    | [] -> List.rev acc
    | TOp "," :: r -> sources acc r
    | t :: _ -> err line "controls: %s: a comma between the sources" (show t) in
  name, stick, sources [] rest, line

(* the block: move, fire and fire2 keep their bits (and their default
   sources if not declared); the other sticks take a byte's half from byte
   1 on, the other buttons bits 6 and 7 of byte 0, then the bits left *)
let declare target (lines : (tok list * int) list) =
  if !custom then err (snd (List.hd lines)) "a second controls:";
  custom := true;
  let zx = String.starts_with ~prefix:"zx" target in
  let decl = List.map (parse_line target) lines in
  let rec dup = function
    | (n, _, _, l) :: r -> if List.exists (fun (m, _, _, _) -> m = n) r then err l "%s is declared twice" n; dup r
    | [] -> () in
  dup decl;
  List.iter (fun (n, stick, _, l) ->
      match List.find_opt (fun c -> c.name = n) defaults with
      | Some c when c.stick <> stick -> err l "%s is a %s" n (if c.stick then "stick" else "button")
      | _ -> ()) decl;
  let used = Hashtbl.create 16 in
  List.iter (fun c -> for i = 0 to (if c.stick then 3 else 0) do Hashtbl.replace used (c.bit + i) () done) defaults;
  let free_from n k = let rec go b = if List.for_all (fun i -> not (Hashtbl.mem used (b + i))) (List.init k Fun.id) then b else go (b + 1) in go n in
  let own = List.map (fun c ->
      let srcs = match List.find_opt (fun (n, _, _, _) -> n = c.name) decl with
        | Some (_, _, s, _) -> s | None -> default_srcs zx c.name in
      { c with srcs }) defaults in
  let others = List.filter_map (fun (n, stick, srcs, _) ->
      if List.exists (fun c -> c.name = n) defaults then None
      else begin
        let b = if stick then (let rec go b = let b = free_from b 4 in if b mod 4 = 0 then b else go (b + 1) in go 8)
          else free_from 6 1 in
        for i = 0 to (if stick then 3 else 0) do Hashtbl.replace used (b + i) () done;
        Some { name = n; stick; byte = b / 8; bit = b mod 8; srcs }
      end) decl in
  table := own @ others;
  if bytes () > 4 then err (snd (List.hd lines)) "controls: too many (4 bytes of input at most)"

(* ---------------------------------------------------------------- the routine *)

(* where a key is: the MSX's matrix row and bit; the Spectrum's half-row
   (the port's high byte) and bit *)
let msx_key k =
  let idx s = String.index s k.[0] in
  match k with
  | "SPACE" -> 8, 0 | "LEFT" -> 8, 4 | "UP" -> 8, 5 | "DOWN" -> 8, 6 | "RIGHT" -> 8, 7
  | "ENTER" -> 7, 7
  | _ when k >= "0" && k <= "7" -> 0, idx "01234567"
  | "8" -> 1, 0 | "9" -> 1, 1
  | "A" -> 2, 6 | "B" -> 2, 7
  | _ when k >= "C" && k <= "J" -> 3, idx "CDEFGHIJ"
  | _ when k >= "K" && k <= "R" -> 4, idx "KLMNOPQR"
  | _ -> 5, idx "STUVWXYZ"

let zx_key k =
  let k = match k with "UP" -> "7" | "DOWN" -> "6" | "LEFT" -> "5" | "RIGHT" -> "8" | k -> k in
  let rows = [ 0xFE, [ ""; "Z"; "X"; "C"; "V" ]; 0xFD, [ "A"; "S"; "D"; "F"; "G" ];
               0xFB, [ "Q"; "W"; "E"; "R"; "T" ]; 0xF7, [ "1"; "2"; "3"; "4"; "5" ];
               0xEF, [ "0"; "9"; "8"; "7"; "6" ]; 0xDF, [ "P"; "O"; "I"; "U"; "Y" ];
               0xBF, [ "ENTER"; "L"; "K"; "J"; "H" ]; 0x7F, [ "SPACE"; ""; "M"; "N"; "B" ] ] in
  match List.find_map (fun (hi, ks) -> Option.map (fun i -> hi, i) (List.find_index (( = ) k) ks)) rows with
  | Some p -> p
  | None -> assert false

(* the reads: a port (a matrix row, a half-row, a joystick), and for each
   bit of it that a control takes, the input bit it sets *)
type port = Row of int | Half of int | Stick of int | Kempston

let probes zx =
  let ps = ref [] in
  let add port b target = ps := (port, b, target) :: !ps in
  let key k target = if zx then (let h, b = zx_key k in add (Half h) b target) else (let r, b = msx_key k in add (Row r) b target) in
  List.iter (fun c ->
      let t i = c.byte * 8 + c.bit + i in
      List.iter (function
          | Key k -> key k (t 0)
          | Keys ks -> List.iteri (fun i k -> key k (t i)) ks
          | Cursors -> if c.stick then List.iteri (fun i k -> key k (t i)) [ "UP"; "DOWN"; "LEFT"; "RIGHT" ] else key "0" (t 0)
          | Joy n ->
            if zx then
              (if n = 1 then List.iteri (fun i b -> add Kempston b (t i)) [ 3; 2; 1; 0 ]
               else List.iteri (fun i k -> key k (t i)) [ "9"; "8"; "6"; "7" ])
            else List.iter (fun i -> add (Stick (n - 1)) i (t i)) [ 0; 1; 2; 3 ]
          | Joy_button (n, b) ->
            if zx then (if n = 1 then add Kempston b (t 0) else key "0" (t 0))
            else add (Stick (n - 1)) b (t 0)) c.srcs) !table;
  List.rev !ps

(* the routine: the bytes to the last frame's, zeros, then each port read
   once and its bits tested; [joy] says whether it calls rt_joy_port *)
let asm ~zx =
  let b = Buffer.create 2048 in
  let p fmt = Printf.bprintf b fmt in
  let n = bytes () in
  p "; the controls (SPEC §B4), read once a frame by wait frame\nzt_input_poll:\n";
  p "    ld hl,zt_in_cur\n    ld de,zt_in_prev\n    ld bc,%d\n    ldir\n    xor a\n" n;
  for i = 0 to n - 1 do p "    ld (zt_in_cur+%d),a\n" i done;
  let ps = probes zx in
  let ports = List.sort_uniq compare (List.map (fun (port, _, _) -> port) ps) in
  let k = ref 0 in
  List.iter (fun port ->
      let skip = incr k; !k in
      (match port with
       | Row r -> p "    in a,(PPI_ROW)\n    and 0xF0\n    or %d\n    out (PPI_ROW),a\n    in a,(PPI_KBD)\n    cpl\n" r
       | Half h -> p "    ld bc,0x%02XFE\n    in a,(c)\n    cpl\n" h
       | Stick s -> p "    ld a,%d\n    call rt_joy_port\n" s
       | Kempston ->
         (* no interface: the bus's 0xFF, its bits 5-7 set *)
         p "    in a,(0x1F)\n    ld e,a\n    and 0xE0\n    jr nz,.k%d\n    ld a,e\n" skip);
      p "    ld e,a\n";
      List.iter (fun (q, bit, target) ->
          if q = port then begin
            incr k;
            p "    bit %d,e\n    jr z,.k%d\n    ld hl,zt_in_cur+%d\n    set %d,(hl)\n.k%d:\n" bit !k (target / 8) (target mod 8) !k
          end) ps;
      if port = Kempston then p ".k%d:\n" skip) ports;
  p "    ret\n";
  Buffer.contents b, List.exists (fun (q, _, _) -> match q with Stick _ -> true | _ -> false) ps
