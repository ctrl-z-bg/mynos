(* Zeta's library (LIBRARY §L11, §L12, §L18, §L20, §L22): the controllers,
   the moves, the anims, the rules and the hud, written in Zeta itself and
   spliced into the program before it is checked, as msxdsl writes its
   Body in its own DSL. What the library generates goes through the same
   checker and generator as the game's code. *)

open Syntax


(* a program fragment, parsed: the library's own text *)
let parse_text text =
  let f = !file and s = !src_ref in
  let d = parse ~file:"<library>" text in
  file := f; src_ref := s; d

(* the values of options, at build time: whole numbers and lists of them *)
let rec int_of no (e : expr) =
  match e.e with
  | Int n -> n
  | Unop ("-", x) -> - (int_of no x)
  | _ -> err no "a whole number"

let ints_of no (e : expr) =
  match e.e with
  | List l -> List.map (int_of no) l
  | _ -> [ int_of no e ]

let num no (e : expr) = { e with e = (match e.e with Int _ | Fix _ | Unop ("-", _) -> e.e | _ -> err no "a number") }

(* an object's bank option as the text its generated procs and tables
   take: "" (the home), " bank N", " bank auto" (the compiler's choice) *)
let bank_text no opts =
  match List.assoc_opt "bank" opts with
  | Some (Some { e = Name "auto"; _ }) -> " bank auto"
  | Some (Some e) -> Printf.sprintf " bank %d" (int_of no e)
  | Some None -> err no "bank N or bank auto"
  | None -> ""

let fixe no (v : float) = { e = Fix v; at = no }

(* 50 and 60 Hz (SPEC §C13, LIBRARY D58): the vocabulary's numbers are
   per frame at 60 Hz; on the Spectrum (50 Hz), unless rate native, the
   times x 5/6, the speeds x 6/5, the accelerations x 36/25, so that the
   game runs at the MSX's pace *)
let rate_scale = ref false
(* tick every N (SPEC §C13): the main loop's frames a step of the game *)
let tick = ref 1
let rt n = if !rate_scale && n > 0 then max 1 (int_of_float (Float.round (float_of_int n *. 5. /. 6.))) else n
let rv f = if !rate_scale then f *. 1.2 else f
let ra f = if !rate_scale then f *. 1.44 else f
let rec num_f no (e : expr) = match e.e with
  | Int n -> float_of_int n | Fix f -> f | Unop ("-", x) -> -. (num_f no x) | _ -> err no "a number"
let is_pow2 n = n > 0 && n land (n - 1) = 0
(* the wave's counters when its periods are not powers of 2 *)
let wave_counters : string list ref = ref []
(* the library's procedures the run loop calls: at every scene's start,
   every frame after the scene's update (a formation's march) *)
let enter_procs : string list ref = ref []
let frame_procs : string list ref = ref []
(* the BitmapWorlds of rooms (world … cells IMG), known before the actors
   are expanded (their topdown hero's input off while a room fades out) *)
let bitmap_room_names : string list ref = ref []

(* a line's words, after its keyword: `jump sound S`, `moves wave vx -1.0
   period 64 …`: the options as name, value; flags without a value *)
let words no flags toks =
  let st = { toks; no } in
  let rec go acc =
    match peek st with
    | None -> List.rev acc
    | Some (TName w) when List.mem w flags -> advance st; go ((w, None) :: acc)
    | Some (TName w) -> advance st; let e = expr st in go ((w, Some e) :: acc)
    | Some (TOp ",") -> advance st; go acc
    | Some t -> err no "%s is not expected here" (show t) in
  go []

(* a line's tokens written back as Zeta text (a fix with its point) *)
let toks_src toks =
  String.concat " " (List.map (function
      | TFix f -> if Float.is_integer f then Printf.sprintf "%.1f" f else Printf.sprintf "%.17g" f
      | t -> show t) toks)

(* tiles T … flags {name: solid | rough, …} (LIBRARY L4, L0): the
   library's flags (bits 0-4) and the game's own, bits 5, 6, 7 in the
   order they first appear; each named tile's flags *)
let lib_tile_flags = [ "solid", 1; "ladder", 2; "hazard", 4; "pickup", 8; "platform", 16 ]
let flag_bits no (kv : (expr * expr) list) =
  let own = ref [] in
  let rec words (e : expr) = match e.e with
    | Name w -> [ w ]
    | Binop ("|", a, b) -> words a @ words b
    | _ -> err no "tiles … flags {name: flag | flag, …}" in
  List.iter (fun (_, v) -> List.iter (fun w ->
      if not (List.mem_assoc w lib_tile_flags) && not (List.mem_assoc w !own) then begin
        if List.length !own = 3 then err no "tiles … flags: three flags of the game's own at most (%s)" w;
        own := !own @ [ w, 32 lsl List.length !own ]
      end) (words v)) kv;
  let bits = lib_tile_flags @ !own in
  bits, List.map (fun ((k : expr), v) ->
      let n = match k.e with Name n | Str n -> n | _ -> err no "tiles … flags {name: …}: a tile's name" in
      n, List.fold_left (fun acc w -> acc lor List.assoc w bits) 0 (words v)) kv

(* split a line's tokens at ';' *)
let split_semi toks =
  let rec go acc cur = function
    | [] -> List.rev (if cur = [] then acc else List.rev cur :: acc)
    | TOp ";" :: r -> go (if cur = [] then acc else List.rev cur :: acc) [] r
    | t :: r -> go acc (t :: cur) r in
  go [] [] toks

(* ---------------------------------------------------------------- anims *)

(* the states of the controllers, their numbers, their parents (§L11) *)
let states = [ "stand", 0; "walk", 1; "air", 2; "climb", 3; "hang", 4 ]
(* a pool's (§L11): after a hit that leaves it alive, while dying *)
let pool_states = [ "hurt", 5; "dead", 6 ]
(* the platformer's finer states (§L11), each only when the anims name
   it: rise and fall (else air's), skid and run (else walk's) *)
let fine_states = [ "rise", 7; "fall", 8; "skid", 9; "run", 10 ]

(* anims stand 0, walk [1, 0, 2, 0] every 6, …: state, frames, every *)
let parse_anims no toks =
  let st = { toks; no } in
  let rec go acc =
    if at_end st then List.rev acc
    else begin
      let s = name st in
      if not (List.mem_assoc s (states @ pool_states @ fine_states)) then
        err no "%s: the states are %s" s (String.concat ", " (List.map fst (states @ pool_states @ fine_states)));
      let frames = ints_of no (expr st) in
      let every = if is_name st "every" then (advance st; int_of no (expr st)) else 1 in
      (* facing K (§L11, the topdown's and the twinstick's): frame + K·f,
         f = down 0, up 1, side 2 (left: the mirrored side, else 3) *)
      let facing = if is_name st "facing" then (advance st; int_of no (expr st)) else 0 in
      if is_op st "," then advance st;
      go ((s, (frames, every, facing)) :: acc)
    end in
  go []

(* each state's frames: its entry, or its parent's (hang: climb's first) *)
let resolve ?(pools = false) anims =
  let get s = List.assoc_opt s anims in
  let stand () = match get "stand" with Some a -> a | None -> [ 0 ], 1, 0 in
  List.map (fun (s, n) ->
      let a = match s, get s with
        | _, Some a -> a
        | "hang", None -> (match get "climb" with Some (f :: _, _, k) -> [ f ], 1, k | _ -> [ 0 ], 1, 0)
        | ("climb" | "air" | "walk" | "hurt"), None -> stand ()
        | "dead", None -> (match get "hurt" with Some a -> a | None -> stand ())
        | _ -> [ 0 ], 1, 0 in
      n, s, a) (states @ (if pools then pool_states else [])
                @ List.filter (fun (s, _) -> List.mem_assoc s anims) fine_states)

(* the look method: the state chosen by [choose], its frame, the drawing *)
let look_text ?(pools = false) ?(mirror = true) actor anims ~choose ~draw =
  let b = Buffer.create 1024 in
  let p fmt = Printf.bprintf b fmt in
  let consts = Buffer.create 256 in
  p "    proc pose_():\n";
  p "        let st: u8 = 0\n";
  (* the facing's offset (anims … facing K): down 0, up 1, side 2 *)
  if List.exists (fun (_, (_, _, k)) -> k <> 0) anims then
    p "        let fc: u8 = facing\n%s" (if mirror then "        if fc == 3: fc = 2\n" else "");
  List.iter (fun l -> p "        %s\n" l) choose;
  p "        if st != state:\n            state = st\n            anim_t = 0\n            anim_i = 0\n";
  let first = ref true in
  List.iter (fun (n, s, (frames, every, k)) ->
      let kw = if !first then "if" else "elif" in
      first := false;
      p "        %s state == %d:\n" kw n;
      (match frames with
       | [ f ] -> p "            look = %d\n" f
       | _ ->
         let tbl = Printf.sprintf "__%s_%s" actor s in
         Printf.bprintf consts "const %s: rom u8[] = [%s]\n" tbl (String.concat ", " (List.map string_of_int frames));
         p "            anim_t += 1\n            if anim_t >= %d:\n                anim_t = 0\n                anim_i += 1\n" every;
         p "                if anim_i >= %d: anim_i = 0\n" (List.length frames);
         p "            look = %s[anim_i]\n" tbl);
      if k <> 0 then p "            look += %d * fc\n" k) (resolve ~pools anims);
  p "    proc look_():\n        pose_()\n";
  List.iter (fun l -> p "        %s\n" l) draw;
  Buffer.contents consts, Buffer.contents b

(* ---------------------------------------------------------------- the body *)

(* move: gravity, then x against the solid tiles of the leading column, then
   y against the leading row (solid; platform when falling onto it from
   above); the row under the feet is tested at rest (on_ground); on a
   ladder the box is the 8 centre columns. msxdsl's Body.move. *)
let move_text ?(scroll_y = false) ?(scroll_x = false) w (bx, by, bw, bh) =
  (* a vertical hardware scroller: its tiles' edges on the screen are at
     8k - phase (phase = world_y & 7, its sub), msxdsl's Body.move with
     SCROLL_Y; a smooth horizontal one's at 8k - phase_x (SCROLL_X) *)
  let edge e = if scroll_y then Printf.sprintf "u8(((%s + %s.sub) & 0xF8) - %s.sub)" e w w else Printf.sprintf "(%s & 0xF8)" e in
  let xedge e = if scroll_x then Printf.sprintf "u8(((%s + %s.phase_x) & 0xF8) - %s.phase_x)" e w w else Printf.sprintf "(%s & 0xF8)" e in
  Printf.sprintf {|    proc move_():
        if not on_ladder:
            vy += P_GRAVITY
            if vy > P_FALL: vy = P_FALL
        blocked_left = false
        blocked_right = false
        let px: u8 = 0
        if vx != 0:
            let nx: ufix = ufix(fix(x) + vx)
            let __top: u8 = int(y) + %d
            if vx > 0:
                px = int(nx) + %d
                if px >= int(nx):
                    if %s.span_v(px, __top, __top + %d) & 1 != 0:
                        nx = ufix(%s - %d)
                        vx = 0
                        blocked_right = true
            else:
                px = int(nx) + %d
                if nx < x:
                    if %s.span_v(px, __top, __top + %d) & 1 != 0:
                        nx = ufix(%s + %d)
                        vx = 0
                        blocked_left = true
            x = nx
        on_ground = false
        let ny: ufix = ufix(fix(y) + vy)
        let left: u8 = int(x) + %d
        let right: u8 = left + %d
        if on_ladder:
            left = int(x) + %d
            right = left + 7
        if vy >= 0:
            px = int(ny) + %d
            if px >= int(ny):
                let f: u8 = %s.span_h(left, right, px)
                let land: u8 = f & 1
                if f & 16 != 0 and not on_ladder:
                    if int(y) + %d <= %s: land = 1
                if land != 0:
                    ny = ufix(%s - %d)
                    vy = 0
                    on_ground = true
        else:
            px = int(ny) + %d
            if ny < y:
                if %s.span_h(left, right, px) & 1 != 0:
                    ny = ufix(%s + %d)
                    vy = 0
        y = ny
|}
    by (bx + bw - 1) w (bh - 1) (xedge "px") (bx + bw) bx w (bh - 1) (xedge "px") (8 - bx)
    bx (bw - 1) (bx + (bw - 8) / 2)
    (by + bh) w (by + bh) (edge "px") (edge "px") (by + bh) by w (edge "px") (8 - by)

(* an actor without a world and without a controller: what the moves, the
   bounds, the anims and the blink use *)
let nw_fields = [ "x", "ufix"; "y", "ufix"; "vx", "fix"; "vy", "fix"; "flip", "bool"; "safe", "u8";
                  "state", "u8"; "anim_t", "u8"; "anim_i", "u8"; "mt", "u8" ]

let body_fields = [ "x", "ufix"; "y", "ufix"; "vx", "fix"; "vy", "fix"; "on_ground", "bool"; "on_ladder", "bool";
                    "blocked_left", "bool"; "blocked_right", "bool"; "flip", "bool"; "coyote", "u8"; "safe", "u8";
                    "state", "u8"; "anim_t", "u8"; "anim_i", "u8"; "mt", "u8" ]

(* ---------------------------------------------------------------- the program *)

let opt_of opts k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None

type ctx = {
  world : string option;                       (* the game's only world *)
  mirrored : string list;                      (* the sprites with mirror *)
  lives : (string * string option) option;     (* rules: lives' variable, its out scene *)
  arena : int * int * int * int;               (* arena (x0, y0)..(x1, y1), or the screen *)
  fired : (string * int) list;                 (* the actors a fire … every spawns, its dirs *)
  sticks : string list;                        (* the sticks of the controls *)
  buttons : string list;                       (* the buttons a controls: block declares *)
  vscroll : string list;                       (* the vertical hardware scrollers: their tiles off the screen's grid *)
  xsmooth : string list;                       (* the smooth horizontal scrollers: theirs too, on x *)
  views : string list;                         (* every scroller (no rooms: no entry to go back to) *)
  stomps : (string * string * float * int * int) list;  (* stomps A: the stomper, A, bounce, margin, its box's bottom *)
  boxes : (string * (int * int * int * int)) list;       (* every actor's hitbox (its body without one; 16 x 16) *)
  safe_d : int; blink_d : int;                 (* rules' safe n blink b: hurt's defaults (90, 4) *)
  formed : string list;                        (* the formations' members: drawn by them *)
  roads : (string * (string * int) list) list; (* the roads (a Road, or a scroller with a row proc), their sheet's flag bits *)
}

(* twinstick (§L15): the fields *)
let twin_fields = [ "x", "ufix"; "y", "ufix"; "dx", "fix"; "dy", "fix"; "reload", "u8"; "aim_dir", "u8"; "locked", "bool";
                    "facing", "u8"; "flip", "bool"; "safe", "u8"; "state", "u8"; "anim_t", "u8"; "anim_i", "u8" ]

(* v += d, clamped to lo..hi on the box (b, sz); a step past 0 or 255
   wraps: nv < v going up, nv > v going down (the twinstick's, the ship's) *)
let clamp_text v d lo hi b sz =
  Printf.sprintf {|        if %s != 0:
            let n%s: ufix = ufix(fix(%s) + %s)
            if %s > 0:
                if n%s < %s or u16(int(n%s)) + %d > %d: n%s = ufix(%d)
            elif n%s > %s or u16(int(n%s)) + %d < %d: n%s = ufix(%d)
            %s = n%s
|} d v v d d v v v (b + sz) hi v (max 0 (hi - b - sz)) v v v b lo v (max 0 (lo - b)) v v

(* ship (§L14): the fields *)
let ship_fields = [ "x", "ufix"; "y", "ufix"; "dx", "fix"; "dy", "fix"; "reload", "u8"; "flip", "bool"; "safe", "u8";
                    "state", "u8"; "anim_t", "u8"; "anim_i", "u8" ]

(* racer (§L16): the fields *)
let racer_fields = [ "x", "ufix"; "y", "ufix"; "v", "fix"; "dx", "fix"; "vx", "fix"; "knock_t", "u8"; "flip", "bool"; "safe", "u8";
                     "state", "u8"; "anim_t", "u8"; "anim_i", "u8" ]

(* the 8 directions of a stick (Aim's: 0 right, 2 down, 4 left, 6 up), by
   (x + 1) * 3 + (y + 1); 255 centred *)
let dir8 = [ 5; 4; 3; 6; 255; 2; 7; 0; 1 ]

(* fire A every N [on B] [dirs 8 | dir up|down|left|right] [speed v]
   [from (dx, dy)] [sound S [priority p]] *)
let fire_clause (t, l) =
  match t with
  | TName shot :: rest ->
    let ws = words l [] rest in
    List.iter (fun (k, _) -> if not (List.mem k [ "every"; "dirs"; "dir"; "on"; "speed"; "from"; "sound"; "priority"; "while" ]) then
                  err l "fire A every N [on B] [dirs 8 | dir up] [speed v] [from (dx, dy)] [sound S] [while C]: not %s" k) ws;
    let every = match opt_of ws "every" with Some e -> rt (int_of l e) | None -> err l "fire %s every N" shot in
    let dirs = match opt_of ws "dirs" with Some e -> int_of l e | None -> 8 in
    if dirs <> 8 then err l "fire … dirs %d: 8 only, for now" dirs;
    let speed = match opt_of ws "speed" with
      | Some { e = Fix f; _ } -> f | Some { e = Int n; _ } -> float_of_int n
      | Some _ -> err l "speed: a number" | None -> 4.0 in
    let speed = rv speed in
    let fx, fy = match opt_of ws "from" with
      | Some e -> (match ints_of l e with [ x; y ] -> x, y | _ -> err l "from (dx, dy)")
      | None -> 0, 0 in
    let snd = match opt_of ws "sound" with
      | Some { e = Name n; _ } ->
        let pri = match opt_of ws "priority" with Some e -> Printf.sprintf " priority %d" (int_of l e) | None -> "" in
        Some (n ^ pri)
      | Some _ -> err l "sound S" | None -> None in
    let dir = match opt_of ws "dir" with
      | Some { e = Name (("up" | "down" | "left" | "right") as d); _ } -> Some d
      | Some _ -> err l "fire … dir up, down, left or right"
      | None -> None in
    let button = match opt_of ws "on" with
      | Some { e = Name b; _ } -> b | Some _ -> err l "fire … on BUTTON" | None -> "fire" in
    shot, every, dirs, speed, (fx, fy), snd, (dir, button)
  | _ -> err l "fire A every N …"

(* emits A[(field = v, …)] (every E [phase E0] | chance 1 in N) [from
   (dx, dy)] [while C] (LIBRARY L23): the actor, its spawn's fields as
   text, every (E, E0) or the chance's N (times rescaled to 50 Hz), the
   offset, the condition as text *)
type emit = { em_actor : string; em_args : string; em_every : (int * int) option; em_chance : int option;
              em_from : int * int; em_while : string option }
let emit_clause (t, l) =
  let usage = "emits A[(field = v, …)] every E [phase E0] | chance 1 in N [from (dx, dy)] [while C]" in
  match t with
  | TName a :: rest ->
    let args, rest = match rest with
      | TOp "(" :: r ->
        let rec go depth acc = function
          | TOp ")" :: r when depth = 0 -> List.rev acc, r
          | (TOp ("(" | "[") as x) :: r -> go (depth + 1) (x :: acc) r
          | (TOp (")" | "]") as x) :: r -> go (depth - 1) (x :: acc) r
          | x :: r -> go depth (x :: acc) r
          | [] -> err l "emits %s(…: a ')' is missing" a in
        let inner, r = go 0 [] r in
        toks_src inner, r
      | r -> "", r in
    (* while C: the rest of the line *)
    let rec cut acc = function
      | TName "while" :: c -> List.rev acc, (if c = [] then err l "%s" usage else Some (toks_src c))
      | x :: r -> cut (x :: acc) r
      | [] -> List.rev acc, None in
    let rest, cond = cut [] rest in
    let ws = words l [] rest in
    List.iter (fun (k, _) -> if not (List.mem k [ "every"; "phase"; "chance"; "in"; "from" ]) then err l "%s: not %s" usage k) ws;
    let every = match opt_of ws "every" with
      | Some e ->
        let n = rt (int_of l e) in
        let p = match opt_of ws "phase" with Some p -> rt (int_of l p) | None -> n in
        if n < 1 || n > 255 || p < 1 || p > 255 then err l "emits … every E [phase E0]: 1 to 255 frames";
        Some (n, p)
      | None -> None in
    let chance = match opt_of ws "chance", opt_of ws "in" with
      | Some c, Some n ->
        if int_of l c <> 1 then err l "emits … chance 1 in N";
        let n = rt (int_of l n) in
        if n < 1 || n > 255 then err l "emits … chance 1 in N: N 1 to 255";
        Some n
      | None, None -> None
      | _ -> err l "emits … chance 1 in N" in
    (match every, chance with
     | None, None | Some _, Some _ -> err l "%s: every E or chance 1 in N" usage
     | _ -> ());
    let from = match opt_of ws "from" with
      | Some e -> (match ints_of l e with [ x; y ] -> x, y | _ -> err l "emits … from (dx, dy)")
      | None -> 0, 0 in
    { em_actor = a; em_args = args; em_every = every; em_chance = chance; em_from = from; em_while = cond }
  | _ -> err l "%s" usage

(* the spawn of an emits, at (x, y) (pixels, as text) plus its offset *)
let emit_spawn em x y =
  let off v d = if d >= 0 then Printf.sprintf "%s + %d" v d else Printf.sprintf "%s - %d" v (- d) in
  let dx, dy = em.em_from in
  Printf.sprintf "spawn %s(x = %s, y = %s%s)" em.em_actor (off x dx) (off y dy)
    (if em.em_args = "" then "" else ", " ^ em.em_args)

(* a chance of 1 in n: rand's low bits for a power of 2 *)
let chance_text n = if is_pow2 n then Printf.sprintf "rand() & %d == 0" (n - 1) else Printf.sprintf "rand(%d) == 0" n

(* an actor of an isometric world (SPEC C14, mynos-ovtn.1): `actor Hero
   iso walker picture P [height h] [foot f] [x X y Y z Z] [speed n]
   [jump j] [fall f] [slot k] [slide s] [bound P]` (speed: a number or
   a variable's name): its place in the world's units (wx, wy, wz), and
   act_(): the stick moves it along x and y where its box is free (and,
   with bound P, where the game's P(x, y) is false: Knossos's front
   walls, drawn low, keep it off their tops), fire
   jumps it (j frames, 2 units each) from what it stands on, it falls
   onto what is under it (f units a frame, 1 if not given; 2: as fast as
   it rose, Knossos's), and it is placed in the world (object k) when
   it moved. Its own update, if it has one, calls act_(); the game calls
   W.update() once a frame, after its actors' *)
let iso_actor decls dline (a : actor) =
  let w = match List.find_map (fun d -> match d.d with World w when w.wkind = "iso" -> Some w.wname | _ -> None) decls with
    | Some w -> w | None -> err dline "%s: an iso actor needs a world W = iso" a.aname in
  let ours = [ "iso"; "walker"; "picture"; "height"; "foot"; "stand"; "x"; "y"; "z"; "speed"; "jump"; "fall"; "swim"; "slot"; "turns"; "steps"; "stride"; "slide"; "bound" ] in
  let num k d = match List.assoc_opt k a.aopts with Some (Some e) -> int_of dline e | Some None -> err dline "%s: %s N" a.aname k | None -> d in
  (match List.assoc_opt "iso" a.aopts with
   | Some (Some { e = Name "walker"; _ }) -> ()
   | _ -> err dline "%s: iso walker (the others: not yet)" a.aname);
  if a.amax <> None then err dline "%s: an iso walker is a singleton, for now" a.aname;
  let pic = match List.assoc_opt "picture" a.aopts with
    | Some (Some { e = Name p; _ }) -> p | _ -> err dline "%s: iso walker picture P (an object's picture of %s)" a.aname w in
  (* speed n, or speed V: a variable's units a frame (as the game sets it:
     Knossos's escape, quicker with Hermes's idol on his altar) *)
  let speed = match List.assoc_opt "speed" a.aopts with
    | Some (Some { e = Name v; _ }) -> v
    | _ -> string_of_int (num "speed" 1) in
  let h = num "height" 20 and f = num "foot" 12 and slot = num "slot" 0 in
  if slot < 0 || slot > 7 then err dline "%s: slot 0 to 7" a.aname;
  (* jump j and fall f: numbers, or variables' names (the game's, set as it
     plays: Knossos's Theseus swims, short strokes up, a slow sinking);
     swim V: a bool variable, true: fire strokes him up from anywhere, not
     only from what he stands on *)
  let jump = match List.assoc_opt "jump" a.aopts with
    | Some (Some { e = Name v; _ }) -> v
    | _ -> string_of_int (num "jump" 10) in
  let fall_v = match List.assoc_opt "fall" a.aopts with
    | Some (Some { e = Name v; _ }) -> Some v | _ -> None in
  let fall = if fall_v <> None then 2 else num "fall" 1 in
  if fall < 1 || fall > 8 then err dline "%s: fall 1 to 8" a.aname;
  let fall_s = match fall_v with Some v -> v | None -> string_of_int fall in
  let swim = match List.assoc_opt "swim" a.aopts with
    | None -> None
    | Some (Some { e = Name v; _ }) -> Some v
    | _ -> err dline "%s: swim V (a bool variable)" a.aname in
  let bound = match List.assoc_opt "bound" a.aopts with
    | None -> None
    | Some (Some { e = Name p; _ }) -> Some p
    | _ -> err dline "%s: bound P (a proc P(x, y) -> bool)" a.aname in
  (* (the world's blocks first: blocked() reads what free() found) *)
  let free_at x y = Printf.sprintf "%s.free(%s, %s, wz, %d, %d, %d)%s" w x y f f h
      (match bound with Some p -> Printf.sprintf " and not %s(%s, %s)" p x y | None -> "") in
  (* stand N: what it stands on looked for under its feet, a square N
     units wide in the middle of its foot (the foot, f, its box against
     the walls): off a block's edge once they are, though its foot still
     overlaps the block (Knossos's Theseus, his feet beside a larnax's
     lid, the owner's 2026-12-30); stepped off it a unit a frame, as at
     a doorway, till its foot clears it, then falling: never dropped into
     a block (the place it would land tested, the fall's whole step: it
     sank into a larnax's lid a unit, stuck there) *)
  let stand = num "stand" f in
  if stand < 1 || stand > f then err dline "%s: stand 1 to its foot (%d)" a.aname f;
  let so = (f - stand) / 2 in
  let under = if stand = f then Printf.sprintf "%s.floor(wx, wy, wz, %d, %d)" w f f
    else Printf.sprintf "%s.floor(wx + %d, wy + %d, wz, %d, %d)" w so so stand stand in
  (* falling: a unit a frame onto the floor under it; more, not past it
     (its floor looked for once) *)
  let falls = if stand < f then Printf.sprintf {|
        else:
            let fl: u8 = %s
            if wz > fl:
                let t: u8 = fl
                if wz > fl + %s: t = wz - %s
                if %s.free(wx, wy, t, %d, %d, %d): wz = t
                else:
                    slide_x_(wy)
                    slide_y_(wx)
                moved = true|} under fall_s fall_s w f f h
    else if fall = 1 then Printf.sprintf {|
        elif wz > %s.floor(wx, wy, wz, %d, %d):
            wz -= 1
            moved = true|} w f f
    else Printf.sprintf {|
        else:
            let fl: u8 = %s.floor(wx, wy, wz, %d, %d)
            if wz > fl:
                if wz > fl + %s: wz -= %s
                else: wz = fl
                moved = true|} w f f fall_s fall_s in
  (* turns: P is the first of four pictures, one for each way it faces: +y
     (down-left on the screen), +x (down-right), -x (up-left), -y
     (up-right); steps N: each of them the first of N, in turn as it walks
     (a frame every 6; stride S: the first standing, the others the walk,
     the next every S units walked, the feet keeping to the ground, still
     when it pushes against a wall) *)
  let turns = match List.assoc_opt "turns" a.aopts with
    | Some None -> true | None -> false | Some (Some _) -> err dline "%s: turns (no value)" a.aname in
  let steps = num "steps" 1 in
  if steps < 1 || steps > 8 then err dline "%s: steps 1 to 8" a.aname;
  let stride = num "stride" 0 in
  if stride < 0 || stride > 32 then err dline "%s: stride 1 to 32" a.aname;
  if stride > 0 && steps < 2 then err dline "%s: stride S with steps N (2 or more)" a.aname;
  let paced = if stride > 0 then "; pace += 1" else "" in
  (* slide N: walking straight into a block that overlaps its side by N
     units or less (a doorway's jamb, a column's corner), it sidesteps a
     unit a frame toward the opening until it is free, as Filmation's
     hero is sidestepped into a doorway (Knight Lore's door code); looked
     for once a frame, not at a corner it walks diagonally into *)
  let slide = num "slide" 0 in
  if slide < 0 || slide > 15 then err dline "%s: slide 0 to 15" a.aname;
  (* (stepped off by the doorways' sidestep: the foot past the feet no more
     than slide units each side) *)
  if stand < f && (slide = 0 || f - stand > 2 * slide) then
    err dline "%s: stand n with slide s, n at least the foot less 2 s (%d)" a.aname (f - 2 * slide);
  (* a step along an axis (x or y, +1 or -1): the box free there, or, with
     slide, the sidestep looked for (once a frame) when it walks straight *)
  let go ax sg =
    let o = if ax = "x" then "y" else "x" and op = if sg > 0 then "+" else "-" and cmp = if sg > 0 then ">" else "<" in
    let nx = Printf.sprintf "w%s %s 1" ax op in
    let x, y = if ax = "x" then nx, "wy" else "wx", nx in
    if slide = 0 then
      Printf.sprintf "\n            if move.%s %s 0 and %s: w%s %s= 1; moved = true%s" ax cmp (free_at x y) ax op paced
    else Printf.sprintf {|
            if move.%s %s 0:
                if %s: w%s %s= 1; moved = true%s
                elif move.%s == 0 and not slid:
                    slid = true
                    slide_%s_(%s)|} ax cmp (free_at x y) ax op paced o o nx in
  (* the sidestep along o (x or y), blocked at n on the other axis: as
     Knight Lore's doorways, a few sums before any box is tested. The
     square that blocked it (W.blocked: a block's cell, or less if the
     block is inset, as Knight Lore's objects have each their size) gives
     how far it reaches past the square's near end (back by b) or before
     its far end (on by a): only when that is slide units or less is the
     place clear of it tested (and the unit stepped into); a wall flat
     along its side costs nothing more *)
  (* (each unit sidestepped a stride's leg frame: he is seen to step
     aside, not glide; slides are short, a few units) *)
  let stepped = if stride > 0 then Printf.sprintf "; pace += %d" stride else "" in
  let sidestep o =
    let k0 = if o = "x" then 0 else 2 in
    let at sg v = if o = "x" then free_at (Printf.sprintf "wx %s %s" sg v) "n" else free_at "n" (Printf.sprintf "wy %s %s" sg v) in
    let one sg = if o = "x" then free_at (Printf.sprintf "wx %s 1" sg) "wy" else free_at "wx" (Printf.sprintf "wy %s 1" sg) in
    Printf.sprintf {|
    proc slide_%s_(n: u8):
        let b: u8 = w%s + %d - %s.blocked(%d)
        let a: u8 = %s.blocked(%d) + 1 - w%s
        if b - 1 < %d and %s and %s:
            w%s -= 1; moved = true%s
            return
        if a - 1 < %d and %s and %s:
            w%s += 1; moved = true%s|} o o f w k0 w (k0 + 1) o slide (at "-" "b") (one "-") o stepped slide (at "+" "a") (one "+") o stepped in

  let picture = Printf.sprintf "%s%s%s" pic
      (if turns then Printf.sprintf " + look * %d" steps else "")
      (if steps > 1 then " + step" else "") in
  let facing = if not turns && steps = 1 then "" else Printf.sprintf {|
        let was: u8 = look * %d + step
        if move.y > 0: look = 0
        elif move.y < 0: look = 3
        elif move.x > 0: look = 1
        elif move.x < 0: look = 2
%s
        if look * %d + step != was: moved = true|} steps
      (if stride > 0 then Printf.sprintf {|
        if pace >= %d:
            pace -= %d
            step += 1
            if step >= %d: step = 1
        if move.x == 0 and move.y == 0:
            pace = 0
            step = 0|} stride stride steps
       else Printf.sprintf {|
        if move.x != 0 or move.y != 0:
            pace += 1
            if pace >= 6:
                pace = 0
                step += 1
                if step >= %d: step = 0
        else:
            pace = 0
            step = 0|} steps) steps in
  let text = Printf.sprintf {|actor %s:
    wx: u8 = %d
    wy: u8 = %d
    wz: u8 = %d
    up: u8
    shown: bool
    moved: bool
    look: u8
    step: u8
    pace: u8
    proc act_():
        moved = not shown%s
        repeat %s:%s%s%s%s
        if pressed fire and up == 0 and %s%s%s: up = %s
        if up > 0:
            up -= 1
            if %s.free(wx, wy, wz + 2, %d, %d, %d): wz += 2; moved = true
            else: up = 0%s%s
        if moved:
            %s.place(%d, %s, wx, wy, wz)
            shown = true
    update:
        act_()%s
|} a.aname (num "x" 16) (num "y" 16) (num "z" 0)
      (if slide = 0 then "" else "\n        let slid: bool = false") speed (go "x" 1) (go "x" (-1)) (go "y" 1) (go "y" (-1))
      (match swim with Some v -> "(" ^ v ^ " or wz == " | None -> "wz == ") under (if swim <> None then ")" else "") jump w f f h falls facing w slot picture
      (if slide = 0 then "" else sidestep "x" ^ sidestep "y") in
  match parse_text text with
  | [ { d = Actor g; _ } ] ->
    let mine m = List.exists (fun (x : proc) -> x.name = m) a.methods in
    let declared n = List.exists (fun (x, _, _) -> x = n) a.fields in
    { dline; d = Actor { a with
        aopts = List.filter (fun (k, _) -> not (List.mem k ours)) a.aopts;
        fields = List.filter (fun (n, _, _) -> not (declared n)) g.fields @ a.fields;
        methods = List.filter (fun (m : proc) -> not (mine m.name)) g.methods @ a.methods } }
  | _ -> err dline "%s: the iso walker's text" a.aname

let expand_actor ctx (dline : int) (a : actor) =
  let flags = List.filter_map (fun (k, v) -> if v = None then Some k else None) a.aopts in
  let platformer = List.mem "platformer" flags in
  let twin = List.mem "twinstick" flags in
  let topdown = List.mem "topdown" flags in
  let ship = List.mem "ship" flags in
  let racer = List.mem "racer" flags in
  let ctrl = platformer || topdown || twin || ship || racer in
  (* body: the flag, or the box body (x, y, w, h) of an actor without a
     controller (msxdsl's Body with its own w, h and another hitbox) *)
  let body = List.mem "body" flags
             || (List.mem_assoc "body" a.aopts && not ctrl) in
  let line k = List.find_opt (fun (k', _, _) -> k' = k) a.alines in
  let moves = line "moves" in
  let harms = List.filter_map (fun (k, t, l) -> if k = "harms" then Some (t, l) else None) a.alines in
  let anims_l = line "anims" in
  let header_anim = opt_of a.aopts "anim" in
  let fired = List.assoc_opt a.aname ctx.fired in
  let bounds_l = line "bounds" in
  (* cells T [size (w, h)] (LIBRARY L22): drawn with tiles, not a sprite *)
  let cells = match opt_of a.aopts "cells" with
    | Some { e = Name t; _ } ->
      if opt_of a.aopts "sprite" <> None then err dline "%s: cells or sprite, not both" a.aname;
      let big = opt_of a.aopts "smooth" <> None in
      let w, h = match opt_of a.aopts "size" with
        | Some e -> (match ints_of dline e with
            | [ w; h ] when w >= 1 && h >= 1 && (w * h <= 16 || (big && w <= 32 && h <= 23)) -> w, h
            | _ -> err dline (if big then "cells T size (w, h) smooth s: up to 32 x 23 cells" else "cells T size (w, h): 1 to 16 cells (more with smooth s)"))
        | None -> 2, 2 in
      Some (t, w, h)
    | Some _ -> err dline "cells T: a sheet of tiles"
    | None -> if opt_of a.aopts "size" <> None then err dline "size (w, h): a cells actor's" else None in
  (* cells T … smooth s: moved down s pixels at a time (a sheet of T's
     frames shifted, tiles shift; drawn by zt_cells_rect) *)
  let smooth_cells = match opt_of a.aopts "smooth", cells with
    | None, _ -> None
    | Some _, None -> err dline "smooth s: a cells actor's (cells T size (w, h) smooth s)"
    | Some e, Some _ -> let v = int_of dline e in
      if not (List.mem v [ 1; 2; 4; 8 ]) then err dline "cells … smooth %d: 1, 2, 4 or 8 pixels" v; Some v in
  (* the draw [options] line (D54): the implicit drawing's options *)
  let draw_l = line "draw" in
  let emits = List.filter_map (fun (k, t, l) -> if k = "emits" then Some (emit_clause (t, l)) else None) a.alines in
  (* on step: …, on hurt: …: the statements after the library's step and hurt *)
  let on_ls = List.filter_map (fun (k, t, l) -> if k = "on" then Some (t, l) else None) a.alines in
  List.iter (fun (t, l) -> match t with
      | TName ("step" | "hurt" | "die") :: TOp ":" :: _ :: _ -> ()
      | TName ("crash" | "respawn") :: TOp ":" :: _ :: _ when racer -> ()
      | TName "respawn" :: TOp ":" :: _ :: _ when ship -> ()
      | _ -> err l "on step: STATEMENT, on hurt: STATEMENT, on die: STATEMENT%s (statements split by ;)" (if racer then ", on crash: STATEMENT, on respawn: STATEMENT" else "")) on_ls;
  List.iter (fun k -> match line k with
      | Some (_, _, l) when not racer -> err l "%s …: a racer's (actor %s racer …)" k a.aname
      | _ -> ()) [ "rough"; "gas"; "crash" ];
  let on_text ev indent =
    String.concat "" (List.concat_map (fun (t, _) -> match t with
        | TName e :: TOp ":" :: st when e = ev ->
          List.map (fun t -> indent ^ toks_src t ^ "\n") (split_semi st)
        | _ -> []) on_ls) in
  List.iter (fun k -> match line k with
      | Some (_, _, l) when not twin -> err l "%s …: a twinstick's (actor %s twinstick …)" k a.aname
      | _ -> ()) [ "move"; "aim"; "lock" ];
  (match line "fire" with Some (_, _, l) when not twin && not ship -> err l "fire … every: the twinstick's and the ship's, for now" | _ -> ());
  (* (LIBRARY L13, L15, L22: not built, and not read) *)
  (match bounds_l with
   | Some (_, _, l) when platformer || topdown -> err l "bounds on a %s: not yet (its world's tiles stop it)" (if platformer then "platformer" else "topdown")
   | _ -> ());
  if twin then List.iter (fun k -> if List.mem_assoc k a.aopts then err dline "%s twinstick … %s: not yet" a.aname k) [ "feet"; "blocking" ];
  (* a respawn: method of one's own: the controllers' hurt never calls it *)
  if ctrl && List.exists (fun (m : proc) -> m.name = "respawn") a.methods then
    err dline "%s: a respawn: method on a controller's actor: not yet (its hurt does the respawn)" a.aname;
  (* a controller's hurt takes a life: hp is a pool's (LIBRARY L21) *)
  (match line "hp" with
   | Some (_, _, l) when ctrl && not topdown -> err l "hp on a controller's actor: not yet (its hurt takes a life)"
   | _ -> ());
  let stomped = List.exists (fun (_, a', _, _, _) -> a' = a.aname) ctx.stomps in
  let combat = List.exists (fun k -> line k <> None) [ "hp"; "score"; "die"; "strikes"; "life"; "on" ]
               || (line "hurt" <> None && not ctrl) || stomped in
  if not ctrl && not body && fired = None && bounds_l = None && moves = None && anims_l = None
     && header_anim = None && harms = [] && not combat && cells = None && draw_l = None && emits = [] then (a, [])
  else begin
    (* world W: the object its body reads (a world, a BitmapWorld, a
       scroller: span_v, span_h, flags_at); else the game's world *)
    let w = match opt_of a.aopts "world", ctx.world with
      | Some { e = Name "none"; _ }, _ -> ""            (* world none: no world under it (a plane over a BitmapScroll) *)
      | Some { e = Name w; _ }, _ -> w
      | Some _, _ -> err dline "%s … world W: an object's name" a.aname
      | None, Some w -> w
      | None, None ->
        if platformer || body || topdown then err dline "%s: its controller needs a world" a.aname;
        (match moves with
         | Some (_, TName ("wave" | "patrol") :: _, l) -> err l "moves wave, moves patrol: on a world"
         | _ -> ());
        "" in
    let hb = match opt_of a.aopts "body", opt_of a.aopts "hitbox" with
      | Some e, _ | None, Some e ->
        (match ints_of dline e with [ x; y; bw; bh ] -> (x, y, bw, bh) | _ -> err dline "(x, y, w, h)")
      | None, None -> (0, 0, 16, 16) in
    let anims = match anims_l, header_anim with
      | Some (_, t, l), _ -> parse_anims l t
      | None, Some e ->
        let every = match opt_of a.aopts "every" with Some n -> int_of dline n | None -> 1 in
        [ "stand", (ints_of dline e, every, 0) ]
      | None, None -> [] in
    (* the controllers' looks have no hurt, dead states (LIBRARY L11) *)
    if ctrl && not racer then
      List.iter (fun st -> if List.mem_assoc st anims then
                    err (match anims_l with Some (_, _, l) -> l | None -> dline) "anims … %s on a controller: not yet" st) [ "hurt"; "dead" ];
    let mirrored = match opt_of a.aopts "sprite" with
      | Some { e = Name s; _ } -> List.mem s ctx.mirrored | _ -> false in
    let declared n = List.exists (fun (f, _, _) -> f = n) a.fields in
    let has_method n = List.exists (fun (m : proc) -> m.name = n) a.methods in
    let wander = match moves with Some (_, TName "wander" :: _, _) -> true | _ -> false in
    (* a wave whose periods, rescaled, are not powers of 2: its counters *)
    let wave_np = match moves with
      | Some (_, TName "wave" :: rest, l) ->
        let ps = List.filter_map (function ("period", Some n) -> Some (rt (int_of l n)) | _ -> None) (words l [ "bounce"; "walls" ] rest) in
        List.exists (fun n -> not (is_pow2 n)) ps
      | _ -> false in
    let int_line k = match line k with
      | Some (_, t, l) -> (match t with [ TInt n ] -> Some n | _ -> err l "%s N" k) | None -> None in
    let life_n = Option.map rt (int_line "life") in
    (* hp N or hp CONST (a constant: more than 1, for the safe frames) *)
    let hp_n, hp_src = match line "hp" with
      | Some (_, [ TInt n ], _) -> Some n, string_of_int n
      | Some (_, [ TName c ], _) -> Some 2, c
      | Some (_, _, l) -> err l "hp N" | None -> None, "" in
    (* score E: a number or an expression of the slot's fields *)
    let score_e = match line "score" with
      | Some (_, [], l) -> err l "score N"
      | Some (_, t, _) -> Some (toks_src t)
      | None -> None in
    (* a pool's hurt [safe n] [blink b] [knock v for n] [dying n] [sound S]
       (§L21): an actor without a controller (on a world too: the
       platformer kit's walkers, squashed for a while once stomped) *)
    let pool = not ctrl in
    let hw = match line "hurt" with Some (_, t, l) when pool -> words l [] t | _ -> [] in
    if pool then List.iter (fun (k, _) -> if not (List.mem k [ "safe"; "blink"; "knock"; "for"; "dying"; "sound"; "priority" ]) then
                               err dline "hurt [safe n] [blink b] [knock v for n] [dying n] [sound S]: not %s" k) hw;
    (* the times among them rescaled (safe, for, dying), not blink *)
    let hint k = match opt_of hw k with
      | Some e -> Some (if List.mem k [ "safe"; "for"; "dying" ] then rt (int_of dline e) else int_of dline e) | None -> None in
    let knock = match opt_of hw "knock", hint "for" with
      | Some v, Some n -> Some (int_of_float (Float.round (rv (num_f dline v))), n) | None, None -> None | _ -> err dline "hurt … knock v for n" in
    let dying_n = hint "dying" in
    (* a racer's crash dying n: the wreck's frames (§L16) *)
    let crash_dying = (racer && (match line "crash" with Some (_, t, l) -> opt_of (words l [] t) "dying" <> None | None -> false))
                      || (ship && (match line "hurt" with Some (_, t, l) -> opt_of (words l [ "entry" ] t) "dying" <> None | None -> false)) in
    (* without a world (and without a controller) the fields the
       vocabulary uses, not the platformer's body *)
    let base = if twin then twin_fields else if ship then ship_fields else if racer then racer_fields else if w = "" && not platformer && not body then nw_fields else body_fields in
    let fields = List.filter (fun (f, _) -> not (declared f))
        (base @ (if topdown then [ "facing", "u8"; "blocked", "u8" ] else []) @ (if fired <> None || wander then [ "dir", "u8" ] else [])
         @ (if wave_np then [ "mtx", "u8"; "mty", "u8" ] else [])
         @ (if wander then [ "wt", "u8" ] else [])
         @ (match life_n with Some n -> [ "life_t", Printf.sprintf "u8 = %d" n ] | None -> [])
         @ (match hp_n with Some _ -> [ "hp", Printf.sprintf "u8 = %s" hp_src ] | None -> [])
         @ (if knock <> None || (topdown && (match line "hurt" with Some (_, t, _) -> List.mem (TName "knock") t | None -> false)) then [ "knock_t", "u8" ] else [])
         @ (if platformer && line "rides" <> None then [ "ride", "u8 = 255"; "ride_k", "u8" ] else [])
         @ (if dying_n <> None || crash_dying then [ "dying_t", "u8" ] else [])
         @ (if cells <> None then [ "__cx", "u8 = 255"; "__cy", "u8 = 255"; "__cf", "u8 = 255" ] else [])
         @ List.concat (List.mapi (fun i em -> match em.em_every with
             | Some (_, p) -> [ Printf.sprintf "__em%d" i, Printf.sprintf "u8 = %d" p ] | None -> []) emits)) in
    let p o d = match opt_of a.aopts o with Some e -> num dline e | None -> fixe dline d in
    let pf o d = match opt_of a.aopts o with Some e -> num_f dline e | None -> d in
    let consts = ref [] in
    let const n e = consts := (n, e) :: !consts in
    let text = Buffer.create 4096 in
    let pr fmt = Printf.bprintf text fmt in
    pr "actor __lib:\n";
    List.iter (fun (f, t) -> pr "    %s: %s\n" f t) fields;
    if w <> "" && not twin && not topdown && not ship then pr "%s" (move_text ~scroll_y:(List.mem w ctx.vscroll) ~scroll_x:(List.mem w ctx.xsmooth) w hb);
    (* `jump sound S [priority p]`, `hurt sound S …`: the sound statement *)
    let sound_of k indent =
      match List.find_opt (fun (k', _, _) -> k' = k) a.alines with
      | Some (_, t, l) ->
        let ws = words l [ "entry" ] t in
        (match opt_of ws "sound" with
         | Some { e = Name snd; _ } ->
           let pri = match opt_of ws "priority" with Some e -> Printf.sprintf " priority %d" (int_of l e) | None -> "" in
           Printf.sprintf "%ssound %s%s\n" indent snd pri
         | Some _ -> err l "%s sound S" k
         | None -> if k = "jump" then err l "jump sound S" else "")
      | None -> "" in
    (* hurt (§L21), the library's: safe, the sound, a life, [reset] the
       respawn's lines *)
    let hurt_text reset =
      if not (has_method "hurt") then begin
        let hw = match line "hurt" with
          | Some (_, t, l) -> words l [ "entry" ] t | None -> [] in
        (* (blink: the header's blink is the one read, LIBRARY L21) *)
        List.iter (fun (k, _) -> if not (List.mem k [ "sound"; "priority"; "safe"; "blink"; "respawn"; "entry"; "dying" ]
                                         || (topdown && List.mem k [ "knock"; "for" ])) then
                      err dline "hurt … %s: not yet" k) hw;
        if List.mem_assoc "dying" hw && not ship then err dline "hurt … dying n: the ship's (the other controllers' not yet)";
        (* respawn: what the controller does (the platformer and topdown
           back to the room's entry, the twinstick and the ship where
           they are) *)
        let can = if twin || ship then "here" else "entry" in
        (match List.assoc_opt "respawn" hw with
         | None | Some None -> ()
         | Some (Some { e = Name v; _ }) when v = can -> ()
         | Some _ -> err dline "hurt … respawn: this controller's is respawn %s (the others not yet)" can);
        let safe = rt (match opt_of hw "safe", opt_of a.aopts "safe" with
          | Some e, _ | None, Some e -> int_of dline e | None, None -> ctx.safe_d) in
        (* dying n (the ship): gone n frames (no input, not drawn, not
           hurt), then the respawn: safe, on respawn: *)
        let dying = match opt_of hw "dying" with Some e -> Some (rt (int_of dline e)) | None -> None in
        pr "    hurt:\n        if safe > 0%s: return\n%s" (if dying <> None then " or dying_t > 0" else "") (sound_of "hurt" "        ");
        (match ctx.lives with
         | Some _ -> pr "        lose life\n"
         | None -> ());
        reset ();
        (match dying with
         | Some n ->
           pr "        dying_t = %d\n%s" n (on_text "hurt" "        ");
           pr "    proc respawn_():\n        safe = %d\n%s" safe (on_text "respawn" "        ")
         | None -> pr "        safe = %d\n%s" safe (on_text "hurt" "        "))
      end in
    let extra_tables = ref "" in
    let ctrl_blink = match line "hurt" with
      | Some (_, t, l) when not pool -> (match opt_of (words l [ "entry" ] t) "blink" with Some e -> Some (int_of l e) | None -> None)
      | _ -> None in
    let blink = match hint "blink", ctrl_blink, opt_of a.aopts "blink" with
      | Some b, _, _ | None, Some b, _ -> b | None, None, Some e -> int_of dline e | None, None, None -> ctx.blink_d in
    (* a pool that nothing hurts (no hurt, hp, score, die: safe stays 0)
       draws without the blink's test *)
    let hurtable = not pool || List.exists (fun k -> line k <> None) [ "hurt"; "hp"; "score"; "die" ] || has_method "hurt" in
    (* the drawing: draw with the draw line's options (a mirrored sprite
       flipped), not while it blinks; a cells actor's cells_ *)
    let draw_opts = match draw_l with Some (_, t, _) -> toks_src t | None -> "" in
    let has_flip = match draw_l with Some (_, t, _) -> List.mem (TName "flip") t | None -> false in
    let draw_st = String.concat " " (List.filter (( <> ) "") [ "draw"; (if mirrored && not has_flip then "flip" else ""); draw_opts ]) in
    let cells_frame = match draw_l with
      | Some (_, TName "frame" :: (_ :: _ as e), _) -> toks_src e
      | Some (_, _, l) when cells <> None -> err l "a cells actor's draw line: draw frame F"
      | _ -> "look" in
    let draw = match cells with
      | Some _ -> [ "cells_()" ]
      | None -> if hurtable then [ Printf.sprintf "if safe & %d == 0: %s" blink draw_st ] else [ draw_st ] in
    let tables, look =
      if platformer then
        (* the finer states (§L11) only when the anims name them: rise
           and fall in the air by vy's sign, skid pushing against the
           motion, run faster than speed *)
        let has s = List.mem_assoc s anims in
        let air = match has "rise", has "fall" with
          | false, false -> [ "elif not on_ground: st = 2" ]
          | r, f -> [ "elif not on_ground:"; Printf.sprintf "    st = %d" (if f then 8 else 2);
                      Printf.sprintf "    if vy < 0: st = %d" (if r then 7 else 2) ] in
        let ground = [ "elif vx != 0:"; "    st = 1" ]
                     @ (if has "run" then [ "    if vx > P_SPEED or vx < -P_SPEED: st = 10" ] else [])
                     @ (if has "skid" then [ "    if move.x > 0 and vx < 0 or move.x < 0 and vx > 0: st = 9" ] else []) in
        look_text a.aname anims
          ~choose:([ "if on_ladder:"; "    st = 4"; "    if vy != 0: st = 3" ] @ air @ ground)
          ~draw
      else if twin || ship then look_text ~mirror:mirrored a.aname anims ~choose:[ "if dx != 0 or dy != 0: st = 1" ] ~draw
      else if racer then look_text ~pools:true a.aname anims ~choose:[ "if knock_t > 0: st = 5"; "elif v != 0: st = 1" ] ~draw
      else if topdown then look_text ~mirror:mirrored a.aname anims ~choose:[ "if vx != 0 or vy != 0: st = 1" ] ~draw
      else if pool && (knock <> None || dying_n <> None || hint "safe" <> None) && anims <> [] then
        look_text ~pools:true a.aname anims ~draw
          ~choose:((if dying_n <> None then [ "if dying_t > 0: st = 6"; "elif safe > 0: st = 5" ] else [ "if safe > 0: st = 5" ]))
      else if anims = [] then
        (* without anims the frame is the game's (look), drawn as it is *)
        "", Printf.sprintf "    proc pose_():\n        pass\n    proc look_():\n%s"
          (if opt_of a.aopts "sprite" = None && cells = None then "        pass\n" else String.concat "" (List.map (fun l -> "        " ^ l ^ "\n") draw))
      else look_text a.aname anims ~choose:[] ~draw in
    let x0, y0, x1, y1 = ctx.arena in
    let bx, by, bw, bh = hb in
    (* x and y: their type (declared, or ufix), as a pixel (u8), a constant *)
    let fty f = match List.find_opt (fun (n, _, _) -> n = f) a.fields with
      | Some (_, TyName t, _) -> t | _ -> "ufix" in
    let px v = if fty v = "ufix" || fty v = "fix" then Printf.sprintf "u8(%s)" v else v in
    let cst v n = if fty v = "ufix" then Printf.sprintf "ufix(%d)" n else string_of_int n in
    let target_pos tg v = (* a singleton's x or y, as this actor's x is typed *)
      let s = Printf.sprintf "u8(%s.%s)" (String.uncapitalize_ascii tg) v in
      if fty v = "ufix" then Printf.sprintf "ufix(%s)" s else s in
    let on_step = on_text "step" "            " in
    (* moves chase A speed s [every E] (§L22): every E frames (E an
       expression: a field, a variable) a step of s toward A on each axis
       farther than s; the first after mt frames (the spawn's: a phase),
       then on step *)
    let chase_text l tg ws =
      List.iter (fun (k, _) -> if not (List.mem k [ "speed"; "every" ]) then err l "moves chase A speed s [every E]: not %s" k) ws;
      let sp = match opt_of ws "speed" with Some e -> e | None -> err l "moves chase A speed s" in
      let every = match opt_of ws "every" with
        | Some e -> (match e.e with Name n -> n | Int n -> string_of_int (rt n) | _ -> err l "every: a number or a name") | None -> "1" in
      let s = match sp.e with Int n -> string_of_int n | Fix f -> Printf.sprintf "%g" f | _ -> err l "speed: a number" in
      Printf.sprintf {|        if mt <= 1:
            mt = %s
            let __tx: %s = %s
            let __ty: %s = %s
            if x + %s < __tx: x += %s
            elif x > __tx + %s: x -= %s
            if y + %s < __ty: y += %s
            elif y > __ty + %s: y -= %s
%s        else: mt -= 1
|} every (fty "x") (target_pos tg "x") (fty "y") (target_pos tg "y") s s s s s s s s on_step in
    (* moves wander speed s [every E] [dirs 4 | 8] turn every a..b [toward A
       [odds n]] (§L22): one step of s in dir every E frames (E a power of
       2: the same frames for all, msxdsl's sys.frame & 1); a new dir every
       a..b steps: one in n toward A on the longer axis, else at random *)
    let wander_text l toks =
      let rec go acc = function
        | TName "turn" :: TName "every" :: r -> go (("turn", None) :: acc) r
        | r -> List.rev acc, r in
      let pre, rest = go [] toks in
      ignore pre;
      let st = { toks; no = l } in
      let ws = ref [] in
      while not (at_end st) do
        let k = name st in
        if k = "turn" then (expect_name st "every"; ws := ("turn", Some (range st)) :: !ws)
        else ws := (k, Some (expr st)) :: !ws
      done;
      ignore rest;
      let ws = List.rev !ws in
      List.iter (fun (k, _) -> if not (List.mem k [ "speed"; "every"; "dirs"; "turn"; "toward"; "odds" ]) then
                    err l "moves wander speed s [every E] [dirs 4 | 8] turn every a..b [toward A [odds n]]: not %s" k) ws;
      let spd = match opt_of ws "speed" with Some e -> int_of l e | None -> 1 in
      let every0 = match opt_of ws "every" with Some e -> int_of l e | None -> 1 in
      if every0 land (every0 - 1) <> 0 then err l "moves wander … every E: a power of 2";
      let every = every0 in
      let dirs = match opt_of ws "dirs" with Some e -> int_of l e | None -> 8 in
      if dirs <> 4 && dirs <> 8 then err l "dirs 4 or 8";
      let a0, a1 = match opt_of ws "turn" with
        | Some { e = Range (p, q, incl); _ } -> rt (int_of l p), rt (int_of l q - if incl then 0 else 1)
        | _ -> err l "turn every a..b" in
      let odds = match opt_of ws "odds" with Some e -> int_of l e | None -> 2 in
      let tbl = Printf.sprintf "__%s_wx" a.aname and tbly = Printf.sprintf "__%s_wy" a.aname in
      let typ = if fty "x" = "ufix" then "fix" else "i8" in
      extra_tables := !extra_tables ^ Printf.sprintf "const %s: rom %s[] = [%s]\nconst %s: rom %s[] = [%s]\n"
          tbl typ (String.concat ", " (List.map (fun d -> string_of_int (d * spd)) [ 1; 1; 0; -1; -1; -1; 0; 1 ]))
          tbly typ (String.concat ", " (List.map (fun d -> string_of_int (d * spd)) [ 0; 1; 1; 1; 0; -1; -1; -1 ]));
      let random = if dirs = 4 then "(rand() & 3) << 1" else "rand() & 7" in
      let toward = match opt_of ws "toward" with
        | Some { e = Name tg; _ } ->
          Printf.sprintf {|                if rand() %% %d == 0:
                    let __hx: u8 = u8(%s.x)
                    let __hy: u8 = u8(%s.y)
                    let __mx: u8 = %s
                    let __my: u8 = %s
                    let __dx: u8 = __hx - __mx
                    if __mx > __hx: __dx = __mx - __hx
                    let __dy: u8 = __hy - __my
                    if __my > __hy: __dy = __my - __hy
                    if __dx > __dy:
                        if __mx > __hx: dir = 4
                        else: dir = 0
                    elif __my > __hy: dir = 6
                    else: dir = 2
                else: dir = %s
|} odds (String.uncapitalize_ascii tg) (String.uncapitalize_ascii tg) (px "x") (px "y") random
        | Some _ -> err l "toward A"
        | None -> Printf.sprintf "                dir = %s\n" random in
      let mv v t = if typ = "fix" then Printf.sprintf "            %s = ufix(fix(%s) + %s[dir])\n" v v t
        else Printf.sprintf "            %s += %s[dir]\n" v t in
      (* every E: the same frames for all (E a power of 2); rescaled to
         another E, a counter of its own *)
      let gate =
        if not !rate_scale then Printf.sprintf "        if u8(ticks) & %d == %d:\n" (every - 1) (every - 1)
        else
          (* at 50 Hz a step every E * 5/6 frames: 6 added a frame, a step
             when 5E is reached (every 2: 3 steps in 5 frames) *)
          Printf.sprintf "        wt += 6\n        if wt >= %d:\n            wt -= %d\n" (5 * every) (5 * every) in
      Printf.sprintf "%s            if mt <= 1:\n                mt = %d + rand(%d)\n%s            else: mt -= 1\n%s%s"
        gate a0 (a1 - a0 + 1) toward (mv "x" tbl) (mv "y" tbly) in
    pr "%s" look;
    (* cells T size (w, h) (LIBRARY L22): its cells written where x, y
       fall (x >> 3, y >> 3), frame F's tiles (F · w · h on, row by row),
       when the cell or the frame changes; the cells it left erased (32,
       the blank); cells_erase_ at kill and clear *)
    (match cells, smooth_cells with
     | Some (t, cw, ch), Some st ->
       (* the shifted sheet: frame F's block F * (8 / st) + the shift *)
       let sheet = Printf.sprintf "__%s_cells" a.aname in
       extra_tables := !extra_tables ^ Printf.sprintf "tiles %s = shift \"%s\" size (%d, %d) step %d\n" sheet t cw ch st;
       let k = match st with 1 -> 0 | 2 -> 1 | 4 -> 2 | _ -> 3 in
       pr "    proc cells_():\n        let __x: u8 = %s >> 3\n        let __y: u8 = %s >> 3\n        let __f: u8 = (%s) * %d + ((%s & 7) >> %d)\n"
         (px "x") (px "y") cells_frame (8 / st) (px "y") k;
       pr "        if __x == __cx and __y == __cy and __f == __cf: return\n";
       pr "        __cells_rect(%s, __f, __x, __y, __cx, __cy)\n" sheet;
       pr "        __cx = __x\n        __cy = __y\n        __cf = __f\n";
       pr "    proc cells_erase_():\n        if __cx != 255:\n";
       pr "            __cells_rect(%s, 0, 255, 255, __cx, __cy)\n            __cx = 255\n" sheet
     | Some (t, cw, ch), None ->
       let cs = List.concat (List.init ch (fun j -> List.init cw (fun i -> i, j))) in
       let plus v n = if n = 0 then v else Printf.sprintf "%s + %d" v n in
       pr "    proc cells_():\n        let __x: u8 = %s >> 3\n        let __y: u8 = %s >> 3\n        let __f: u8 = %s\n"
         (px "x") (px "y") cells_frame;
       pr "        if __x == __cx and __y == __cy and __f == __cf: return\n";
       pr "        let __t: u8 = u8(%s.base) + __f * %d\n" t (cw * ch);
       List.iteri (fun k (i, j) -> pr "        tile %s, %s, %s\n" (plus "__x" i) (plus "__y" j) (plus "__t" k)) cs;
       pr "        if __cx != 255:\n";
       List.iter (fun (i, j) ->
           pr "            if u8(%s - __x) >= %d or u8(%s - __y) >= %d: tile %s, %s, 32\n"
             (plus "__cx" i) cw (plus "__cy" j) ch (plus "__cx" i) (plus "__cy" j)) cs;
       pr "        __cx = __x\n        __cy = __y\n        __cf = __f\n";
       pr "    proc cells_erase_():\n        if __cx != 255:\n";
       List.iter (fun (i, j) -> pr "            tile %s, %s, 32\n" (plus "__cx" i) (plus "__cy" j)) cs;
       pr "            __cx = 255\n"
     | _ -> ());
    if platformer then begin
      const "P_SPEED" (fixe dline (rv (pf "speed" 1.5)));
      let jump = rv (pf "jump" (-3.75)) in
      const "P_JUMP" (fixe dline jump);
      const "P_CUT" (match opt_of a.aopts "cut" with Some e -> fixe dline (rv (num_f dline e)) | None -> fixe dline jump);
      const "P_GRAVITY" (fixe dline (ra (pf "gravity" 0.25)));
      const "P_FALL" (fixe dline (rv (pf "fall" 4.0)));
      const "P_CLIMB" (fixe dline (rv (pf "climb" 1.0)));
      const "P_COYOTE" { e = Int (rt (match opt_of a.aopts "coyote" with Some e -> int_of dline e | None -> 4)); at = dline };
      (* jump on the controls' jump button if they declare one, else fire *)
      let jb = if List.mem "jump" ctx.buttons then "jump" else "fire" in
      (* run v accel a friction f skid s (msxdsl's Body.run): momentum up to
         speed, up to run with fire2 held; against the motion skid, with no
         direction (or above the top speed) friction, never past it *)
      let walk = match opt_of a.aopts "run" with
        | None ->
          List.iter (fun k -> if opt_of a.aopts k <> None then err dline "%s … %s: with run v" a.aname k) [ "accel"; "friction"; "skid" ];
          {|    proc walk_(mx: i8):
        if mx > 0:
            vx = P_SPEED
            flip = false
        elif mx < 0:
            vx = -P_SPEED
            flip = true
        else:
            vx = 0
|}
        | Some e ->
          const "P_RUN" (fixe dline (rv (num_f dline e)));
          const "P_ACCEL" (fixe dline (ra (pf "accel" 0.0625)));
          const "P_FRICTION" (fixe dline (ra (pf "friction" 0.0625)));
          const "P_SKID" (fixe dline (ra (pf "skid" 0.125)));
          {|    proc walk_(mx: i8):
        let __top: fix = P_SPEED
        if held fire2: __top = P_RUN
        if mx > 0:
            flip = false
            if vx < 0: vx += P_SKID
            elif vx < __top:
                vx += P_ACCEL
                if vx > __top: vx = __top
            elif vx > __top:
                vx -= P_FRICTION
                if vx < __top: vx = __top
        elif mx < 0:
            flip = true
            if vx > 0: vx -= P_SKID
            elif vx > -__top:
                vx -= P_ACCEL
                if vx < -__top: vx = -__top
            elif vx < -__top:
                vx += P_FRICTION
                if vx > -__top: vx = -__top
        elif vx > P_FRICTION: vx -= P_FRICTION
        elif vx < -P_FRICTION: vx += P_FRICTION
        else: vx = 0
|} in
      let bx, _, bw, _ = hb in
      let _, by, _, bh = hb in
      (* rides A, B (§L12): the top of a slot of A's hitbox is a platform:
         falling onto it (its feet within 6 pixels below the top) it
         stands there, and the frames after it takes A's vx before its
         own move (A declared before it: its move done this frame) *)
      let rides = match line "rides" with
        | Some (_, t, l) -> List.filter_map (function TName n -> Some (n, l) | TOp "," -> None | _ -> err l "rides A, B") t
        | None -> [] in
      let ride_text = if rides = [] then "" else begin
          let b = Buffer.create 512 in
          let p fmt = Printf.bprintf b fmt in
          p "    proc ride_():
        if ride != 255:
";
          List.iteri (fun j (r, _) ->
              p "            %s ride_k == %d: x = ufix(fix(x) + %s[ride].vx)
" (if j = 0 then "if" else "elif") (j + 1) r) rides;
          p "    proc land_():
        ride = 255
        if vy < 0 or on_ground: return
";
          p "        let __b: u8 = int(y) + %d
" (by + bh);
          List.iteri (fun j (r, l) ->
              let ax, ay, aw, _ = match List.assoc_opt r ctx.boxes with Some b -> b | None -> err l "rides %s: not an actor" r in
              p "        for __r in %s:
" r;
              p "            let __rx: u8 = int(%s[__r].x)
            let __ry: u8 = int(%s[__r].y) + %d
" r r ay;
              p "            if int(x) + %d >= __rx + %d and int(x) + %d <= __rx + %d and __b >= __ry and __b <= __ry + 6:
"
                (bx + bw - 1) ax bx (ax + aw - 1);
              p "                y = ufix(__ry - %d)
                vy = 0
                on_ground = true
                ride = __r
                ride_k = %d
                return
"
                (by + bh) (j + 1)) rides;
          Buffer.contents b
        end in
      pr "%s" ride_text;
      (* edges stop (§L12, the default off a world of rooms): x kept in
         the screen, [0, 256 - the box's right]; one that passed the left
         edge (x wrapped) at 0 *)
      let stop = List.mem w ctx.views in
      (match opt_of a.aopts "edges" with
       | Some { e = Name "stop"; _ } when stop -> ()
       | Some { e = Name "room"; _ } when not stop -> ()
       | Some _ -> err dline "edges: room on a world of rooms, stop on a scroller (the others not yet)"
       | None -> ());
      if stop then pr {|    proc edge_(ox: ufix):
        if vx < 0 and x > ox:
            x = ufix(0)
            vx = 0
        elif int(x) > %d:
            x = ufix(%d)
            vx = 0
|} (256 - bx - bw) (256 - bx - bw);
      pr {|    proc climb_(my: i8):
        on_ladder = true
        vy = 0
        if my < 0: vy = -P_CLIMB
        elif my > 0: vy = P_CLIMB
%s    proc ladder_(my: i8) -> bool:
        let cx: u8 = int(x) + %d
        let lad_c: u8 = %s.flags_at(cx, int(y) + %d) & 2
        let lad_f: u8 = %s.flags_at(cx, int(y) + %d) & 2
        if on_ladder:
            if lad_c | lad_f == 0 or vx != 0: on_ladder = false
            else: climb_(my)
        elif my < 0 and lad_c != 0 or my > 0 and lad_f != 0:
            x = ufix((cx & 0xF8) - %d)
            vx = 0
            climb_(my)
            return true
        return false
    proc hop_() -> bool:
        if on_ground: coyote = P_COYOTE
        elif coyote > 0: coyote -= 1
        if pressed %s and (coyote > 0 or on_ladder):
            vy = P_JUMP
            on_ladder = false
            on_ground = false
            coyote = 0
%s            return true
        if vy < P_CUT and not held %s: vy = P_CUT
        return false
    proc control():
        if safe > 0: safe -= 1
        walk_(move.x)
        ladder_(move.y)
        hop_()
%s%s        move_()
%s%s        look_()
|} walk (bx + bw / 2) w (by + bh / 2) w (by + bh) (bx + (bw - 8) / 2) jb (sound_of "jump" "            ") jb
        (if stop then "        let __ox: ufix = x\n" else "") (if rides = [] then "" else "        ride_()\n")
        (if rides = [] then "" else "        land_()\n") (if stop then "        edge_(__ox)\n" else "");
      if not (has_method "update") then pr "    update:\n        control()\n";
      hurt_text (fun () ->
          (* on a scroller there is no room's entry: it stays where it is *)
          if not (List.mem w ctx.views) then pr "        x = ufix(%s.entry_x)\n        y = ufix(%s.entry_y)\n" w w;
          pr "        vx = 0\n        vy = 0\n        on_ladder = false\n")
    end else if topdown then begin
      (* topdown (§L13): 8 directions at speed (diagonals not slowed, as
         msxdsl's TopDown); x then y, each refused when the leading side of
         the feet box would enter a blocking cell, or x past 240, y past
         176 (msxdsl's max_x, max_y): one slides along the walls *)
      const "P_SPEED" (fixe dline (rv (pf "speed" 1.0)));
      let fx, fy, fw, fh = match opt_of a.aopts "feet" with
        | Some e -> (match ints_of dline e with [ x; y; w'; h ] -> x, y, w', h | _ -> err dline "feet (x, y, w, h)")
        | None -> 2, 6, 12, 10 in
      (* the feet box, for the world's bumps (the cell that refused a step) *)
      List.iter (fun (n, v) -> const n { e = Int v; at = dline }) [ "P_FX", fx; "P_FY", fy; "P_FW", fw; "P_FH", fh ];
      (match opt_of a.aopts "dirs" with
       | Some e when int_of dline e <> 8 -> err dline "topdown dirs %d: 8 for now" (int_of dline e)
       | _ -> ());
      let block = match opt_of a.aopts "blocking" with
        | Some { e = Name "solid"; _ } | None -> 1
        | Some e -> int_of dline e in
      pr {|    proc steer_(mx: i8, my: i8):
        vx = 0
        vy = 0
        if mx > 0: vx = P_SPEED
        elif mx < 0: vx = -P_SPEED
        if my > 0: vy = P_SPEED
        elif my < 0: vy = -P_SPEED
        if mx > 0: facing = 2
        elif mx < 0: facing = 3
        elif my < 0: facing = 1
        elif my > 0: facing = 0
        flip = facing == 3
    proc move_():
        blocked = 0
        if vx != 0:
            let nx: ufix = ufix(fix(x) + vx)
            let __top: u8 = int(y) + %d
            let px: u8 = int(nx) + %d
            if vx > 0: px = int(nx) + %d
            if int(nx) <= 240 and %s.span_v(px, __top, __top + %d) & %d == 0: x = nx
            else: blocked |= 1
        if vy != 0:
            let ny: ufix = ufix(fix(y) + vy)
            let left: u8 = int(x) + %d
            let py: u8 = int(ny) + %d
            if vy > 0: py = int(ny) + %d
            if int(ny) <= %d and %s.span_h(left, left + %d, py) & %d == 0: y = ny
            else: blocked |= 2
|} fy fx (fx + fw - 1) w (fh - 1) block fx fy (fy + fh - 1) (min 176 (192 - (fy + fh))) w (fw - 1) block;
      (* hurt … knock v for n (§L21): pushed away from who hit it (hit_x,
         hit_y) on the dominant axis, n frames without input (nor a change
         of room: the world's step); hp N: a hit a point, at 0 die *)
      let hw = match line "hurt" with Some (_, t, l) -> words l [ "entry" ] t | None -> [] in
      let knock = match opt_of hw "knock", opt_of hw "for" with
        | Some v, Some n -> Some (int_of_float (Float.round (rv (num_f dline v))), rt (int_of dline n))
        | None, None -> None | _ -> err dline "hurt … knock v for n" in
      (* on a BitmapWorld of rooms no input while the room fades out (its
         phase LEAVING, 1: msxdsl's adventure kit) *)
      let steer = if List.mem w !bitmap_room_names
        then Printf.sprintf "steer_(move.x if %s.phase != 1 else 0, move.y if %s.phase != 1 else 0)" w w
        else "steer_(move.x, move.y)" in
      pr "    proc control():\n        if safe > 0: safe -= 1\n";
      (* knocked: the push's velocity, then still at its end (its last
         step does not carry it across a room's edge) *)
      (match knock with
       | Some _ -> pr "        if knock_t == 0: %s\n        move_()\n        if knock_t > 0:\n            knock_t -= 1\n            if knock_t == 0:\n                vx = 0\n                vy = 0\n" steer
       | None -> pr "        %s\n        move_()\n" steer);
      pr "        look_()\n";
      if not (has_method "update") then pr "    update:
        control()
";
      if (hp_n = None && knock = None) || has_method "hurt" then
      hurt_text (fun () ->
          pr "        x = ufix(%s.entry_x)
        y = ufix(%s.entry_y)
" w w;
          pr "        vx = 0
        vy = 0
")
      else begin
        let safe = rt (match opt_of hw "safe", opt_of a.aopts "safe" with
          | Some e, _ | None, Some e -> int_of dline e | None, None -> ctx.safe_d) in
        pr "    hurt:\n        if safe > 0: return\n%s" (sound_of "hurt" "        ");
        if hp_n <> None then pr "        hp -= 1\n";
        pr "%s" (on_text "hurt" "        ");
        if hp_n <> None then pr "        if hp == 0:\n            die()\n            return\n"
        else (match ctx.lives with Some _ -> pr "        lose life\n" | None -> ());
        pr "        safe = %d\n" safe;
        (match knock with
         | Some (v, n) ->
           pr {|        let __kx: u8 = int(x)
        let __ky: u8 = int(y)
        let __dx: u8 = __kx - hit_x
        if hit_x > __kx: __dx = hit_x - __kx
        let __dy: u8 = __ky - hit_y
        if hit_y > __ky: __dy = hit_y - __ky
        vx = 0
        vy = 0
        if __dx >= __dy:
            if __kx >= hit_x: vx = %d
            else: vx = -%d
        elif __ky >= hit_y: vy = %d
        else: vy = -%d
        knock_t = %d
|} v v v v n
         | None -> ());
        (* die (hp at 0): on die:, then with rules lives a life lost and
           back at the room's entry, hp full; else gone *)
        if not (has_method "die") then begin
          pr "    proc die():\n%s" (on_text "die" "        ");
          (match ctx.lives with
           | Some _ ->
             pr "        lose life\n        x = ufix(%s.entry_x)\n        y = ufix(%s.entry_y)\n        vx = 0\n        vy = 0\n        safe = %d\n" w w safe;
             if hp_n <> None then pr "        hp = %s\n" hp_src;
             if knock <> None then pr "        knock_t = 0\n"
           | None -> pr "        kill\n")
        end
      end
    end else if twin then begin
      (* twinstick (§L15): 8 directions at speed, clamped to the arena;
         the shots in the aim's direction, or the facing's while the lock
         is held (the facing then stays: it strafes) *)
      const "P_SPEED" (fixe dline (rv (pf "speed" 1.5)));
      let named k what default =
        match line k with
        | Some (_, [ TName w'; TName s ], _) when w' = what -> s
        | Some (_, _, l) -> err l "%s %s NAME" k what
        | None -> default in
      let mv = named "move" "stick" "move" in
      let aim = match line "aim" with
        | Some _ -> Some (named "aim" "stick" "")
        | None -> if List.mem "aim" ctx.sticks then Some "aim" else None in
      let lock = named "lock" "button" "fire" in
      (match bounds_l with
       | Some (_, [ TName "clamp" ], _) | None -> ()
       | Some (_, _, l) -> err l "a twinstick's bounds: clamp (to the arena)");
      let d8 = Printf.sprintf "__%s_dir8" a.aname in
      let tables = Printf.sprintf "const %s: rom u8[] = [%s]\n" d8 (String.concat ", " (List.map string_of_int dir8)) in
      let clamp = clamp_text in
      pr {|    proc walk_(mx: i8, my: i8):
        dx = 0
        dy = 0
        if mx > 0: dx = P_SPEED
        elif mx < 0: dx = -P_SPEED
        if my > 0: dy = P_SPEED
        elif my < 0: dy = -P_SPEED
%s%s        if mx != 0 or my != 0:
            if not held %s: facing = %s[u8((mx + 1) * 3 + (my + 1))]
|} (clamp "x" "dx" x0 x1 bx bw) (clamp "y" "dy" y0 y1 by bh) lock d8;
      pr "    proc aim_() -> u8:\n        let d: u8 = 255\n";
      (match aim with
       | Some s -> pr "        if %s.x != 0 or %s.y != 0: d = %s[u8((%s.x + 1) * 3 + (%s.y + 1))]\n" s s d8 s s
       | None -> ());
      pr "        locked = held %s\n        if d == 255 and locked: d = facing\n        if d != 255: aim_dir = d\n        return d\n" lock;
      let tables = match line "fire" with
        | Some (_, t, l) ->
          let shot, every, dirs, speed, (fx, fy), snd, (dir, button) = fire_clause (t, l) in
          if dir <> None || button <> "fire" then err l "a twinstick's fire: dirs 8, on the aim (dir and on are the ship's)";
          let comp f = String.concat ", " (List.init dirs (fun d ->
              let v = Float.round (speed *. f (float_of_int d *. 2. *. Float.pi /. float_of_int dirs) *. 256.) /. 256. in
              Printf.sprintf "%.6f" (if Float.abs v < 1e-9 then 0. else v))) in
          let off v n = if n >= 0 then Printf.sprintf "int(%s) + %d" v n else Printf.sprintf "int(%s) - %d" v (- n) in
          pr {|    proc shoot_(d: u8):
        if reload > 0: reload -= 1
        if reload == 0 and d != 255:
            if spawn %s(x = ufix(%s), y = ufix(%s), vx = __%s_fvx[d], vy = __%s_fvy[d], dir = d) >= 0:
                reload = %d
%s|} shot (off "x" fx) (off "y" fy) a.aname a.aname every
            (match snd with Some s -> Printf.sprintf "                sound %s\n" s | None -> "");
          tables ^ Printf.sprintf "const __%s_fvx: rom fix[] = [%s]\nconst __%s_fvy: rom fix[] = [%s]\n"
                     a.aname (comp Float.cos) a.aname (comp Float.sin)
        | None -> pr "    proc shoot_(d: u8):\n        pass\n"; tables in
      extra_tables := tables;
      pr "    proc control():\n        if safe > 0: safe -= 1\n        walk_(%s.x, %s.y)\n        shoot_(aim_())\n        look_()\n" mv mv;
      if not (has_method "update") then pr "    update:\n        control()\n";
      hurt_text (fun () -> pr "        dx = 0\n        dy = 0\n")
    end else if ship then begin
      (* ship (§L14): 8 directions at speed (dirs x, dirs y: one axis),
         without inertia, clamped to the arena on its box; fire A every N
         [on B] [dir up | down | left | right] (up by default) while B is
         held, a shot every N frames if the pool has room *)
      const "P_SPEED" (fixe dline (rv (pf "speed" 1.5)));
      let ax, ay = match opt_of a.aopts "dirs" with
        | Some { e = Name "x"; _ } -> true, false
        | Some { e = Name "y"; _ } -> false, true
        | Some { e = Int 8; _ } | None -> true, true
        | Some _ -> err dline "ship … dirs 8, dirs x or dirs y" in
      (* bounds [clamp] (x0, y0)..(x1, y1): a box of its own (the
         horizontal shooter's ship on the left of the screen, its shots
         and the enemies' in the arena) *)
      let x0, y0, x1, y1 = match bounds_l with
        | Some (_, [ TName "clamp" ], _) | None -> x0, y0, x1, y1
        | Some (_, (TName "clamp" :: (TOp "(" :: _ as t) | (TOp "(" :: _ as t)), l) ->
          let st = { toks = t; no = l } in
          (match (range st).e with
           | Range ({ e = List [ a; b ]; _ }, { e = List [ c; d ]; _ }, false) when at_end st ->
             let x0 = int_of l a and y0 = int_of l b and x1 = int_of l c and y1 = int_of l d in
             if not (0 <= x0 && x0 < x1 && x1 <= 256 && 0 <= y0 && y0 < y1 && y1 <= 192) then
               err l "bounds (x0, y0)..(x1, y1): inside the screen, 0..256 by 0..192";
             x0, y0, x1, y1
           | _ -> err l "a ship's bounds: clamp (to the arena), or (x0, y0)..(x1, y1)")
        | Some (_, _, l) -> err l "a ship's bounds: clamp (to the arena), or (x0, y0)..(x1, y1)" in
      pr "    proc walk_(mx: i8, my: i8):\n        dx = 0\n        dy = 0\n";
      if ax then pr "        if mx > 0: dx = P_SPEED\n        elif mx < 0: dx = -P_SPEED\n";
      if ay then pr "        if my > 0: dy = P_SPEED\n        elif my < 0: dy = -P_SPEED\n";
      pr "%s%s" (if ax then clamp_text "x" "dx" x0 x1 bx bw else "") (if ay then clamp_text "y" "dy" y0 y1 by bh else "");
      (* fire lines (one or more: the guns, each with its while C, the
         power-up's second gun): one reload, the same every and button *)
      let fire_ls = List.filter_map (fun (k, t, l) -> if k = "fire" then Some (t, l) else None) a.alines in
      let guns = List.map (fun (t, l) ->
          let shot, every, _, speed, (fx, fy), snd, (dir, button) = fire_clause (t, l) in
          (match List.find_opt (fun (k, _) -> k = "dirs") (words l [] (List.tl t)) with
           | Some _ -> err l "a ship's fire: dir up, down, left or right (not dirs)"
           | None -> ());
          let rec after_while = function
            | TName "while" :: c -> if c = [] then err l "fire … while C" else Some (toks_src c)
            | _ :: r -> after_while r
            | [] -> None in
          let cond = after_while t in
          let vx, vy = match dir with
            | Some "down" -> 0., speed | Some "left" -> -. speed, 0. | Some "right" -> speed, 0. | _ -> 0., -. speed in
          shot, every, (fx, fy), snd, button, (vx, vy), cond, l) fire_ls in
      let fires = match guns with
        | [] -> false
        | (_, every, _, snd, button, _, _, _) :: _ ->
          List.iter (fun (_, e, _, _, b, _, _, l) ->
              if e <> every || b <> button then err l "a ship's fire lines: the same every and button (one reload)") guns;
          let off v n = if n >= 0 then Printf.sprintf "int(%s) + %d" v n else Printf.sprintf "int(%s) - %d" v (- n) in
          pr "    proc shoot_():\n        if reload > 0: reload -= 1\n        if reload == 0 and held %s:\n            let __f: bool = false\n" button;
          List.iter (fun (shot, _, (fx, fy), _, _, (vx, vy), cond, _) ->
              let ind = match cond with Some c -> pr "            if %s:\n" c; "                " | None -> "            " in
              pr "%sif spawn %s(x = ufix(%s), y = ufix(%s), vx = %.6f, vy = %.6f) >= 0: __f = true\n"
                ind shot (off "x" fx) (off "y" fy) vx vy) guns;
          pr "            if __f:\n                reload = %d\n%s" every
            (match snd with Some s -> Printf.sprintf "                sound %s\n" s | None -> "");
          true in
      let ship_dying = match line "hurt" with
        | Some (_, t, l) -> opt_of (words l [ "entry" ] t) "dying" <> None | None -> false in
      (* world W (a scroller, a world): a solid tile under one of its
         box's corners, not while safe, is a hit (the cave's walls) *)
      let walls = match opt_of a.aopts "world" with
        | Some { e = Name w; _ } when w <> "none" ->
          let bx, by, bw, bh = hb in
          let c cx cy = Printf.sprintf "%s.flags_at(__px + %d, __py + %d)" w cx cy in
          Printf.sprintf "        if safe == 0:\n            let __px: u8 = u8(x)\n            let __py: u8 = u8(y)\n            if (%s | %s | %s | %s) & 1 != 0:\n                hurt()\n%s"
            (c bx by) (c (bx + bw - 1) by) (c bx (by + bh - 1)) (c (bx + bw - 1) (by + bh - 1))
            (if ship_dying then "                return\n" else "")
        | _ -> "" in
      pr "    proc control():\n%s        if safe > 0: safe -= 1\n        walk_(move.x, move.y)\n%s%s        look_()\n"
        (if ship_dying then "        if dying_t > 0:\n            dying_t -= 1\n            if dying_t == 0: respawn_()\n            return\n" else "")
        walls (if fires then "        shoot_()\n" else "");
      if not (has_method "update") then pr "    update:\n        control()\n";
      hurt_text (fun () -> pr "        dx = 0\n        dy = 0\n")
    end else if racer then begin
      (* racer (§L16): the car at a fixed screen line (at y) pushes its
         road (R.push(v)); steer sideways within the arena; up or fire the
         gas (gas while C), down the brake, drag without, ease above the
         ground's top (rough F speed v: on F tiles); a solid tile under its
         box is the crash (a life, on crash:), a hurt (harms, strikes) the
         bump: spun round (knock v for n), slowed (slow s) *)
      let road = match opt_of a.aopts "road", ctx.roads with
        | Some { e = Name r; _ }, _ -> r
        | Some _, _ -> err dline "racer … road R"
        | None, [ (r, _) ] -> r
        | None, [] -> err dline "%s racer: its road (object R = Road(make_row, …))" a.aname
        | None, _ -> err dline "%s racer: which road (racer road R)" a.aname in
      let bits = match List.assoc_opt road ctx.roads with Some b -> b | None -> err dline "racer road %s: not a Road" road in
      let at = match opt_of a.aopts "at" with Some e -> int_of dline e | None -> 150 in
      const "P_TOP" (fixe dline (rv (pf "top" 3.0)));
      let accel = pf "accel" 0.03125 in
      const "P_ACCEL" (fixe dline (ra accel));
      const "P_ACCEL_HI" (fixe dline (ra (pf "accel_hi" (accel /. 2.))));
      const "P_BAND" (fixe dline (rv (pf "band" 1.25)));
      const "P_BRAKE" (fixe dline (ra (pf "brake" 0.0625)));
      const "P_DRAG" (fixe dline (ra (pf "drag" 0.015625)));
      const "P_EASE" (fixe dline (ra (pf "ease" 0.0625)));
      const "P_STEER" (fixe dline (rv (pf "steer" 1.5)));
      let rough = match line "rough" with
        | Some (_, [ TName f; TName "speed"; v ], l) ->
          let bit = match List.assoc_opt f bits with Some b -> b | None -> err l "rough %s: %s's sheet has no flag %s" f road f in
          let sp = match v with TFix x -> x | TInt n -> float_of_int n | _ -> err l "rough F speed v" in
          const "P_ROUGH" (fixe l (rv sp));
          Some bit
        | Some (_, _, l) -> err l "rough F speed v (F a flag of the road's sheet)"
        | None -> None in
      let gas = match line "gas" with
        | Some (_, TName "while" :: (_ :: _ as c), _) -> " and (" ^ toks_src c ^ ")"
        | Some (_, _, l) -> err l "gas while C"
        | None -> "" in
      (* the bump (hurt): knock v for n, slow s, sound S *)
      let hw = match line "hurt" with Some (_, t, l) -> words l [] t | None -> [] in
      List.iter (fun (k, _) -> if not (List.mem k [ "knock"; "for"; "slow"; "sound"; "priority"; "safe" ]) then
                    err dline "a racer's hurt (the bump) [knock v for n] [slow s] [sound S]: not %s" k) hw;
      let kv = match opt_of hw "knock" with Some e -> rv (num_f dline e) | None -> 1.0 in
      let kn = match opt_of hw "for" with Some e -> rt (int_of dline e) | None -> rt 40 in
      let slow = match opt_of hw "slow" with Some e -> Some (rv (num_f dline e)) | None -> None in
      let snd_of ws = match opt_of ws "sound" with
        | Some { e = Name n; _ } ->
          Printf.sprintf "        sound %s%s\n" n (match opt_of ws "priority" with Some p -> Printf.sprintf " priority %d" (int_of dline p) | None -> "")
        | Some _ -> err dline "sound S" | None -> "" in
      (* the crash: crash [safe n] [dying n] [sound S [priority p]] *)
      let cw = match line "crash" with Some (_, t, l) -> words l [] t | None -> [] in
      List.iter (fun (k, _) -> if not (List.mem k [ "safe"; "dying"; "sound"; "priority" ]) then
                    err dline "crash [safe n] [dying n] [sound S [priority p]]: not %s" k) cw;
      let csafe = rt (match opt_of cw "safe" with Some e -> int_of dline e | None -> ctx.safe_d) in
      let cdying = match opt_of cw "dying" with Some e -> Some (rt (int_of dline e)) | None -> None in
      let bx, by, bw, bh = hb in
      pr "    proc drive_(mx: i8):\n        dx = 0\n        if knock_t > 0:\n            knock_t -= 1\n            dx = vx\n";
      pr "        elif mx > 0: dx = P_STEER\n        elif mx < 0: dx = -P_STEER\n%s" (clamp_text "x" "dx" x0 x1 bx bw);
      pr "    proc pedal_(f: u8):\n        let __top: fix = P_TOP\n";
      (match rough with Some b -> pr "        if f & %d != 0: __top = P_ROUGH\n" b | None -> ());
      pr {|        if (move.y < 0 or held fire) and knock_t == 0%s:
            if v < P_BAND: v += P_ACCEL
            else: v += P_ACCEL_HI
        elif move.y > 0: v -= P_BRAKE
        else: v -= P_DRAG
        if v > __top: v -= P_EASE
        if v < 0: v = 0
|} gas;
      let corner cx cy = Printf.sprintf "%s.flags_at(__px + %d, %d)" road cx cy in
      (* crash dying n: the wreck, n frames gone (not drawn, no input, the
         road still, no crash or bump), then the respawn *)
      pr "    proc control():\n%s"
        (if cdying <> None then "        if dying_t > 0:\n            dying_t -= 1\n            if dying_t == 0: respawn_()\n            return\n" else "");
      pr {|        if safe > 0: safe -= 1
        y = ufix(%d)
        drive_(move.x)
        let __px: u8 = u8(x)
        let __f: u8 = %s | %s | %s | %s
        pedal_(__f)
        %s.push(v)
        look_()
        if __f & 1 != 0 and safe == 0: crash_()
|} at (corner bx (at + by)) (corner (bx + bw - 1) (at + by)) (corner bx (at + by + bh - 1)) (corner (bx + bw - 1) (at + by + bh - 1)) road;
      pr "    proc crash_():\n%s" (snd_of cw);
      (match ctx.lives with Some _ -> pr "        lose life\n" | None -> ());
      pr "        v = 0\n        knock_t = 0\n";
      (match cdying with
       | Some n -> pr "        dying_t = %d\n%s" n (on_text "crash" "        ")
       | None -> pr "%s        respawn_()\n" (on_text "crash" "        "));
      pr "    proc respawn_():\n        v = 0\n        knock_t = 0\n        safe = %d\n%s" csafe (on_text "respawn" "        ");
      if not (has_method "update") then pr "    update:\n        control()\n";
      if not (has_method "hurt") then begin
        pr "    hurt:\n        if safe > 0 or knock_t > 0%s: return\n%s" (if cdying <> None then " or dying_t > 0" else "") (snd_of hw);
        pr "        knock_t = %d\n        if hit_x > u8(x): vx = %.6f\n        else: vx = %.6f\n" kn (-. kv) kv;
        (match slow with Some sv -> pr "        if v > %.6f: v = %.6f\n" sv sv | None -> ());
        pr "%s" (on_text "hurt" "        ")
      end
    end else begin
      let bx, _, bw, _ = hb in
      (* at_ledge_: moving with no floor under the pixel just ahead, or the
         screen's edge ahead (msxdsl's Body.at_ledge) *)
      if w <> "" then pr {|    proc at_ledge_() -> bool:
        let ahead: u8 = 0
        if vx > 0: ahead = int(x) + %d
        elif vx < 0: ahead = int(x) + %d
        else: return false
        if ahead >= 248: return true
        return %s.flags_at(ahead, int(y) + %d) & 17 == 0
    proc edge_ahead_() -> bool:
        return vx > 0 and int(x) + %d >= 248
|} (bx + bw) ((bx - 1) land 255) w (let _, by, _, bh = hb in by + bh) (bx + bw);
      (* moves wave vx A period P vy B period Q [bounce walls] (§L22): the
         speeds' signs flip every P frames (P a power of 2: the bit P of a
         counter, msxdsl's t & 64); bounce walls flips the phase on x *)
      (* a body falls (gravity, fall); a moves wave flies *)
      const "P_GRAVITY" (if body then fixe dline (ra (pf "gravity" 0.25)) else fixe dline 0.0);
      const "P_FALL" (fixe dline (rv (pf "fall" 4.0)));
      let mv = match moves with
        | Some (_, t, l) ->
          (match t with
           | TName "wave" :: rest ->
             let ws = words l [ "bounce"; "walls" ] rest in
             let rec pairs acc = function
               | ("vx", Some a) :: ("period", Some n) :: r -> pairs (("x", a, int_of l n) :: acc) r
               | ("vy", Some a) :: ("period", Some n) :: r -> pairs (("y", a, int_of l n) :: acc) r
               | (("bounce" | "walls"), None) :: r -> pairs acc r
               | (k, _) :: _ -> err l "moves wave: vx A period P, vy B period Q, bounce walls (not %s)" k
               | [] -> List.rev acc in
             let ps = pairs [] ws in
             List.iter (fun (_, _, n) -> if n land (n - 1) <> 0 || n = 0 then err l "period: a power of 2") ps;
             List.iteri (fun i (ax, amp, _) -> const (Printf.sprintf "P_V%s%d" ax i) (fixe l (rv (num_f l amp)))) ps;
             let ps = List.map (fun (ax, amp, n) -> ax, amp, rt n) ps in
             let bounce = List.mem_assoc "bounce" ws in
             let px = List.find_map (fun (ax, _, n) -> if ax = "x" then Some n else None) ps in
             if List.for_all (fun (_, _, n) -> is_pow2 n) ps then
             ("        mt += 1\n"
              ^ String.concat "" (List.mapi (fun i (ax, _, n) ->
                  Printf.sprintf "        if mt & %d != 0: v%s = -P_V%s%d\n        else: v%s = P_V%s%d\n" n ax ax i ax ax i) ps)
              ^ "        move_()\n"
              ^ (match bounce, px with
                  | true, Some n -> Printf.sprintf "        if blocked_left or blocked_right: mt = mt ^ %d\n" n
                  | _ -> ""))
             else begin
               (* a period that is not a power of 2 (rescaled to 50 Hz): a
                  counter an axis, 1 .. 2p - 1 then 0: the bit's signs *)
               wave_counters := List.map (fun (ax, _, _) -> "mt" ^ ax) ps;
               String.concat "" (List.mapi (fun i (ax, _, n) ->
                   Printf.sprintf "        mt%s += 1\n        if mt%s >= %d: mt%s = 0\n        if mt%s >= %d: v%s = -P_V%s%d\n        else: v%s = P_V%s%d\n"
                     ax ax (2 * n) ax ax n ax ax i ax ax i) ps)
               ^ "        move_()\n"
               ^ (match bounce, px with
                   | true, Some n -> Printf.sprintf "        if blocked_left or blocked_right:\n            if mtx >= %d: mtx -= %d\n            else: mtx += %d\n" n n n
                   | _ -> "")
             end
           | TName "patrol" :: rest ->
             (* moves patrol speed v: along its floor, turning at walls,
                ledges and the screen's edge (flip says which way) *)
             let ws = words l [ "fly" ] rest in
             (* turn walls, turn ledges: where it turns (both without
                either); a wall's turn counts the screen's right edge
                (msxdsl's platformer kit: a walker walks off a ledge and
                falls). fly, axis y: not built *)
             let turns = List.filter_map (fun (k, e) -> match k, e with
                 | "turn", Some { e = Name ("walls" | "ledges" as t); _ } -> Some t
                 | "turn", _ -> err l "moves patrol … turn walls | turn ledges"
                 | "speed", _ -> None
                 | _ -> err l "moves patrol … %s: not yet (speed v, turn walls, turn ledges are)" k) ws in
             const "P_PATROL" (fixe l (rv (match opt_of ws "speed" with Some e -> num_f l e | None -> 0.5)));
             "        if flip: vx = -P_PATROL\n        else: vx = P_PATROL\n        move_()\n"
             ^ (match List.mem "walls" turns, List.mem "ledges" turns with
                 | true, true | false, false -> "        if on_ground and (blocked_left or blocked_right or at_ledge_()): flip = not flip\n"
                 | true, false -> "        if blocked_left or blocked_right or edge_ahead_(): flip = not flip\n"
                 | false, true -> "        if on_ground and at_ledge_(): flip = not flip\n")
           | TName "chase" :: TName target :: rest -> chase_text l target (words l [] rest)
           | TName "wander" :: rest -> wander_text l rest
           | [ TName "straight" ] -> "        x = ufix(fix(x) + vx)\n        y = ufix(fix(y) + vy)\n"
           | TName "straight" :: _ -> err l "moves straight: vx, vy are the spawn's (moves straight takes nothing yet)"
           | _ -> err l "moves wave …, moves patrol …, moves straight: the other moves are not yet")
        | None -> if fired <> None then "        x = ufix(fix(x) + vx)\n        y = ufix(fix(y) + vy)\n" else "" in
      (* bounds kill | clamp | bounce [sprite] (§L22): on the body box (the
         sprite's 16 x 16 with sprite), against the arena or the screen *)
      let bk = match bounds_l with
        | Some (_, mode :: rest, l) ->
          (* on W: the world whose solid tiles kill too (a shot's, without
             making it a body as world W does) *)
          let rest, w = match List.rev rest with
            | TName ww :: TName "on" :: r ->
              if mode <> TName "kill" then err l "bounds … on W: bounds kill's";
              List.rev r, ww
            | _ -> rest, w in
          let bx, by, bw, bh = match rest with
            | [] -> hb | [ TName "sprite" ] -> (0, 0, 16, 16) | _ -> err l "bounds kill | clamp | bounce [sprite]" in
          (match mode with
           | TName "kill" ->
             (* with a world (world W, the game's, or on W): a solid tile
                under the box's centre kills too (a shot against the cave) *)
             let wall = if w = "" then ""
               else Printf.sprintf " or %s.flags_at(%s + %d, %s + %d) & 1 != 0" w (px "x") (bx + bw / 2) (px "y") (by + bh / 2) in
             (* the box out of [v0, v1]: the pixel's tests that can be
                true, in 8 bits (p + b < v0: p < v0 - b; p + b + w > v1:
                p > v1 - b - w); a step past 0 or 255 wraps beyond the far
                side, so it dies there too *)
             let side v b w v0 v1 =
               (if v0 - b > 0 then [ Printf.sprintf "%s < %d" (px v) (v0 - b) ] else [])
               @ (if v1 - b - w < 0 then [ "true" ]
                  else if v1 - b - w < 255 then [ Printf.sprintf "%s > %d" (px v) (v1 - b - w) ] else []) in
             let tests = side "x" bx bw x0 x1 @ side "y" by bh y0 y1 in
             let tests = if tests = [] then [ "false" ] else tests in
             Printf.sprintf "        if %s%s: kill\n" (String.concat " or " tests) wall
           | TName (("clamp" | "bounce") as m) ->
             let lo v b lim = max 0 (lim - b) and hi v b sz lim = lim - b - sz in
             let one v b sz l0 l1 back =
               Printf.sprintf "        if %s < %s:\n            %s = %s\n%s        elif %s > %s:\n            %s = %s\n%s"
                 v (cst v (lo v b l0)) v (cst v (lo v b l0)) back v (cst v (hi v b sz l1)) v (cst v (hi v b sz l1)) back in
             let back ax = if m = "clamp" then ""
               else if wander then "            dir = (dir + 4) & 7\n"
               else Printf.sprintf "            v%s = -v%s\n" ax ax in
             one "x" bx bw x0 x1 (back "x") ^ one "y" by bh y0 y1 (back "y")
           | _ -> err l "bounds kill | clamp | bounce [sprite]")
        | Some (_, [], l) -> err l "bounds kill | clamp | bounce [sprite]"
        | None -> "" in
      (* life n (§L22): dies (kill, not die) n frames after its spawn *)
      let lf = if life_n <> None then "        life_t -= 1\n        if life_t == 0: kill\n" else "" in
      (* strikes A, B [once] [every n] (§L21): A[k].hurt() for each one it
         touches; with once it dies at the first; every n: a slot tests one
         frame in n *)
      let st = match List.filter_map (fun (k, t, l) -> if k = "strikes" then Some (t, l) else None) a.alines with
        | [] -> ""
        | ls -> String.concat "" (List.map (fun (t, l) ->
            let rec split acc = function
              | TName n :: TOp "," :: r -> split (n :: acc) r
              | TName n :: r -> List.rev (n :: acc), r
              | _ -> err l "strikes A, B [once] [every n]" in
            let targets, rest = split [] t in
            let ws = words l [ "once" ] rest in
            List.iter (fun (k, _) -> if not (List.mem k [ "once"; "every" ]) then err l "strikes … %s: not yet" k) ws;
            let once = List.mem_assoc "once" ws in
            let every = match opt_of ws "every" with Some e -> int_of l e | None -> 1 in
            if every land (every - 1) <> 0 then err l "strikes … every n: a power of 2";
            let ind = if every > 1 then "            " else "        " in
            (if every > 1 then Printf.sprintf "        if (u8(ticks) + self) & %d == 0:\n" (every - 1) else "")
            ^ String.concat "" (List.mapi (fun i tg ->
                let k = Printf.sprintf "__k%d_%d" l i in
                Printf.sprintf "%slet %s = hit %s\n%sif %s >= 0:\n%s    hit_x = %s\n%s    hit_y = %s\n%s    %s[%s].hurt()\n%s"
                  ind k tg ind k ind (px "x") ind (px "y") ind tg k (if once then Printf.sprintf "%s    kill\n" ind else "")) targets)) ls) in
      (* a hit's after-effects: safe counts down; dying: still, no
         collisions, then die; knock: pushed instead of the moves *)
      let indent t = String.concat "\n" (List.map (fun l -> if l = "" then l else "    " ^ l) (String.split_on_char '\n' t)) in
      (* safe counts down wherever the library's hurt can set it: a hurt
         line, or hp > 1 (8 frames by default); a pool's slot or a single
         actor without a controller (a boss: it stayed safe after its
         first hit), the controllers count it in their control() *)
      let sets_safe = not ctrl && not (has_method "hurt")
                      && (line "hurt" <> None || (match hp_n with Some n -> n > 1 | None -> false)) in
      let after = (if sets_safe then "        if safe > 0: safe -= 1\n" else "")
                  ^ (if dying_n <> None then "        if dying_t > 0:\n            dying_t -= 1\n            if dying_t == 0: die()\n            return\n" else "") in
      let mv = match knock with
        | Some _ ->
          let push v = if fty v = "ufix" then Printf.sprintf "            %s = ufix(fix(%s) + v%s)\n" v v v
            else Printf.sprintf "            %s += i8(int(v%s))\n" v v in
          "        if knock_t > 0:\n            knock_t -= 1\n" ^ push "x" ^ push "y"
          ^ (if mv = "" then "" else "        else:\n" ^ indent mv)
        | None -> mv in
      (* emits (§L23): after the moves, before the bounds *)
      let ind n t = String.concat "" (List.map (fun l -> if l = "" then "" else String.make n ' ' ^ l ^ "\n")
                                        (String.split_on_char '\n' t)) in
      let em = String.concat "" (List.mapi (fun i em ->
          let sp = emit_spawn em (px "x") (px "y") in
          let body = match em.em_every, em.em_chance with
            | Some (n, _), _ -> Printf.sprintf "__em%d -= 1\nif __em%d == 0:\n    __em%d = %d\n    %s" i i i n sp
            | None, Some n -> Printf.sprintf "if %s: %s" (chance_text n) sp
            | None, None -> assert false in
          match em.em_while with
          | Some c -> ind 8 (Printf.sprintf "if %s:\n%s" c (ind 4 body))
          | None -> ind 8 body) emits) in
      let mv = lf ^ after ^ mv ^ em ^ bk ^ st in
      let harmed = List.concat_map (fun (t, l) ->
          List.filter_map (function TName k -> Some k | TOp "," -> None | _ -> err l "harms A, B") t) harms in
      (* stomps (§L21): the stomper S falling onto this one (overlapping,
         S.vy > 0, its box's bottom at most margin + vy into this one's
         top: msxdsl's hits_from_above) hurts it and bounces; otherwise a
         harm, if it harms S *)
      let stompers = List.filter_map (fun (st, a', b, m, bot) -> if a' = a.aname then Some (st, b, m, bot) else None) ctx.stomps in
      let _, hby, _, _ = hb in
      let stomp_text (st, b, m, bot) els =
        let sv = String.uncapitalize_ascii st in
        Printf.sprintf "        if hits %s:\n            if %s.vy > 0 and int(%s.y) + %d <= %s + %d + int(%s.vy):\n                hit_x = int(%s.x)\n                hit_y = int(%s.y)\n                %s.vy = %s\n                hurt()\n%s"
          st sv sv bot (px "y") (hby + m) sv sv sv sv (toks_src [ TFix (rv b) ])
          (match els with
           | Some k -> Printf.sprintf "            else:\n                hit_x = %s\n                hit_y = %s\n                %s.hurt()\n" (px "x") (px "y") k
           | None -> "") in
      let hm = String.concat "" (List.map (fun k ->
          match List.find_opt (fun (st, _, _, _) -> st = k) stompers with
          | Some sp -> stomp_text sp (Some (String.uncapitalize_ascii k))
          | None -> Printf.sprintf "        if hits %s:\n            hit_x = %s\n            hit_y = %s\n            %s.hurt()\n" k (px "x") (px "y") (String.uncapitalize_ascii k)) harmed)
               ^ String.concat "" (List.filter_map (fun ((st, _, _, _) as sp) ->
                   if List.mem st harmed then None else Some (stomp_text sp None)) stompers) in
      (* act_: the vocabulary's steps (life, moves, bounds, strikes,
         harms), for an update: written by hand; update: act_, look_ *)
      let steps = mv ^ hm in
      pr "    proc act_():\n%s" (if steps = "" then "        pass\n" else steps);
      (* its scripts too, a frame each, after the steps (SPEC §A7: after
         the moves) *)
      if not (has_method "update") && (steps <> "" || opt_of a.aopts "sprite" <> None || cells <> None || a.ascripts <> []) then begin
        if steps = "" && a.ascripts = [] && anims = [] && cells <> None && List.mem a.aname ctx.formed then
          (* a formation's member with nothing else to do: its formation
             draws it (as it appears, as it moves); no update *)
          ()
        else if steps = "" && a.ascripts = [] && anims = [] then
          (* nothing but the drawing: no calls on the way (a formation's 24
             members each frame) *)
          pr "    update:\n%s" (String.concat "" (List.map (fun l -> "        " ^ l ^ "\n") draw))
        else
          pr "    update:\n        act_()\n%s        look_()\n"
            (String.concat "" (List.map (fun (n, _, _) -> Printf.sprintf "        step %s\n" n) a.ascripts))
      end;
      (* hp N, score N, die [effect E] [sound S [priority p]] (§L21): the
         library's hurt and die *)
      if line "hp" <> None || line "score" <> None || line "die" <> None || (pool && line "hurt" <> None) then begin
        if not (has_method "hurt") then begin
          (* safe: 8 frames for an actor with hp > 1, 0 otherwise (§L21) *)
          let safe = match hint "safe" with Some n -> n | None -> (match hp_n with Some n when n > 1 -> rt 8 | _ -> 0) in
          pr "    hurt:\n";
          if safe > 0 || line "hurt" <> None then pr "        if safe > 0: return\n";
          if dying_n <> None then pr "        if dying_t > 0: return\n";
          if opt_of hw "priority" <> None then err dline "hurt … priority on %s: not yet (the controllers' hurt takes it)" a.aname;
          (match opt_of hw "sound" with
           | Some { e = Name snd; _ } -> pr "        sound %s\n" snd
           | Some { e = Field ({ e = Name b; _ }, m); _ } -> pr "        sound %s.%s\n" b m
           | Some _ -> err dline "hurt … sound S" | None -> ());
          if hp_n <> None then begin
            (* on hurt: at every hit taken, hp already down (a boss's flash
               and its point a hit), before the die at 0 *)
            pr "        hp -= 1\n%s        if hp != 0:\n" (on_text "hurt" "        ");
            if safe > 0 then pr "            safe = %d\n" safe;
            (match knock with
             | Some (v, n) ->
               (* away from who hit it (hit_x, hit_y) on the dominant axis *)
               pr {|            let __kx: u8 = %s
            let __ky: u8 = %s
            let __dx: u8 = __kx - hit_x
            if hit_x > __kx: __dx = hit_x - __kx
            let __dy: u8 = __ky - hit_y
            if hit_y > __ky: __dy = hit_y - __ky
            vx = 0
            vy = 0
            if __dx >= __dy:
                if __kx >= hit_x: vx = %d
                else: vx = -%d
            elif __ky >= hit_y: vy = %d
            else: vy = -%d
            knock_t = %d
|} (px "x") (px "y") v v v v n
             | None -> ());
            pr "            return\n"
          end;
          (match dying_n with Some n -> pr "        dying_t = %d\n        return\n" n | None -> pr "        die()\n")
        end;
        if not (has_method "die") then begin
          pr "    proc die():\n";
          (match score_e with Some e -> pr "        score += %s\n" e | None -> ());
          (* on die: the statements before it goes, where it is (a
             power-up dropped), not on a die quiet *)
          pr "%s" (on_text "die" "        ");
          pr "        die_quiet()\n"
        end;
        if not (has_method "die_quiet") then begin
          (* die_quiet: die without the score (msxdsl's grunt on an electrode) *)
          pr "    proc die_quiet():\n";
          (match line "die" with
           | Some (_, t, l) ->
             let ws = words l [] t in
             List.iter (fun (k, _) -> if not (List.mem k [ "effect"; "sound"; "priority" ]) then err l "die [effect E] [sound S [priority p]]: not %s" k) ws;
             (match opt_of ws "effect" with
              | Some { e = Name e; _ } -> pr "        spawn %s(x = %s, y = %s)\n" e (px "x") (px "y")
              | Some _ -> err l "die effect E" | None -> ());
             (match opt_of ws "sound" with
              | Some { e = Name snd; _ } ->
                pr "        sound %s%s\n" snd (match opt_of ws "priority" with Some e -> Printf.sprintf " priority %d" (int_of l e) | None -> "")
              | Some { e = Field ({ e = Name b; _ }, m); _ } ->
                pr "        sound %s.%s%s\n" b m (match opt_of ws "priority" with Some e -> Printf.sprintf " priority %d" (int_of l e) | None -> "")
              | Some _ -> err l "die sound S" | None -> ())
           | None -> ());
          pr "        kill\n"
        end
      end
    end;
    ignore (bh, by);
    let ds = parse_text (tables ^ !extra_tables ^ Buffer.contents text) in
    let lib_actor, extra = List.partition (fun d -> match d.d with Actor _ -> true | _ -> false) ds in
    let la = match lib_actor with [ { d = Actor x; _ } ] -> x | _ -> assert false in
    let taken = List.map (fun (m : proc) -> m.name) a.methods in
    let lib_keys = [ "platformer"; "topdown"; "feet"; "blocking"; "dirs"; "twinstick"; "ship"; "racer"; "road"; "top"; "accel"; "accel_hi"; "band";
                     "brake"; "drag"; "ease"; "steer"; "run"; "friction"; "skid"; "edges"; "at"; "body"; "speed"; "jump"; "cut"; "gravity"; "fall"; "climb"; "coyote"; "safe"; "blink";
                     "anim"; "every"; "body"; "cells"; "size"; "smooth" ] in
    ({ a with fields = a.fields @ la.fields;
              aconsts = a.aconsts @ List.rev !consts;
              methods = a.methods @ List.filter (fun (m : proc) -> not (List.mem m.name taken)) la.methods;
              aopts = List.filter (fun (k, _) -> not (List.mem k lib_keys)) a.aopts;
              alines = List.filter (fun (k, _, _) -> not (List.mem k [ "anims"; "moves"; "harms"; "stomps"; "rides"; "jump"; "hurt"; "fire"; "move"; "aim"; "lock"; "bounds";
                                                        "hp"; "score"; "die"; "strikes"; "life"; "on"; "draw"; "emits"; "rough"; "gas"; "crash" ])) a.alines },
     extra)
  end

(* object A = Aim(dirs N, speeds [v, …], cell C) (§L10, msxdsl's Aim): the
   direction table (atan2 of each cell's centre, 512/C by 384/C), the
   steps vx, vy per speed, A.dir(dx, dy) and A.toward(x, y, tx, ty); its
   members are the globals __A_member *)
(* a vertical scroller's checkpoints (LIBRARY L4, D67): `checkpoints CP`,
   CP a list (or a const's list) of (row, x) pairs of the map, ordered in
   the travel's direction (rows shrinking: up the map; growing: down);
   V.check the last one passed, V.reach(py) moves it on when screen line
   py (the hero's feet) is at or beyond the next one's row, V.restart shows the view
   around the current one (its row in the middle, within the map) and
   puts its place on the screen in V.check_x, V.check_y *)
let checkpoints_text decls line n opts =
  let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
  if (match get "axis" with Some { e = Name "x"; _ } -> true | _ -> false) then
    err line "checkpoints on axis x: not yet (the vertical scrollers have them)";
  let cp = match get "checkpoints" with
    | Some { e = Name c; _ } ->
      (match List.find_map (fun d -> match d.d with
           | Const (names, _, es) -> (match List.assoc_opt c (List.combine names es) with Some e -> Some e | None -> None)
           | _ -> None) decls with
       | Some e -> e | None -> err line "checkpoints %s: not a const list" c)
    | Some e -> e
    | None -> err line "checkpoints LIST" in
  let pairs = match cp.e with
    | List l -> List.map (fun p -> match p.e with
        | List [ { e = Int r; _ }; { e = Int x; _ } ] -> r, x
        | _ -> err line "checkpoints: (row, x) pairs of numbers") l
    | _ -> err line "checkpoints: a list of (row, x) pairs" in
  if pairs = [] then err line "checkpoints: at least one";
  (* the travel's direction: rows going up the list (down the map) or down *)
  let rs = List.map fst pairs in
  let down = List.sort compare rs = rs && List.length rs > 1 in
  if not down && List.sort (fun a b -> compare b a) rs <> rs then
    err line "checkpoints: in the travel's order (the rows all growing, or all shrinking)";
  let num k d = match get k with Some { e = Int v; _ } -> v | _ -> d in
  let top = num "top" 1 and bottom = num "bottom" 0 in
  let rows = num "rows" (24 - top - bottom) in
  let ints l = String.concat ", " (List.map string_of_int l) in
  let p = "__" ^ n ^ "_" in
  Printf.sprintf {|var %scheck: u8 = 0
var %scheck_x: u8 = 0
var %scheck_y: u8 = 0
const %sCPROW: rom u16[] = [%s]
const %sCPX: rom u8[] = [%s]
proc %sreach(py: u8):
    if %scheck + 1 < %d:
        if u16(%s.top) + u16(py >> 3) %s %sCPROW[%scheck + 1] + %d: %scheck += 1
proc %srestart():
    let __r: u16 = %sCPROW[%scheck]
    let __t: u16 = 0
    if __r > %d: __t = __r - %d
    if __t > u16(%s.LAST): __t = u16(%s.LAST)
    %s.show(__t)
    %scheck_x = %sCPX[%scheck]
    %scheck_y = u8((__r - __t + %d) * 8)
|} p p p p (ints (List.map fst pairs)) p (ints (List.map snd pairs))
    p p (List.length pairs) n (if down then ">=" else "<=") p p top p
    p p p (rows / 2) (rows / 2) n n n p p p p top

(* BitmapWorld rooms (LIBRARY L2, MSX2 screen 5): msxdsl's
   BitmapWorld.from_rooms written in Zeta: rooms of 16 x ROWS cells of 16 x
   16 (an image sheet's cells, loaded by the game at its page), drawn with
   HMMM in two pages; the room change non-blocking (change_room, then
   room_step once a frame): a fade to black, the room drawn with the
   display off (12 cells a frame), a fade in; the room's spawns into the
   pools at its loading.
   object W = BitmapWorld(rooms "f.csv", cells IMG, flags "t.csv", palette P,
                          top 0, bottom 20, page 0, fade 8, spawns "s.csv",
                          pools [A, B]) *)
let csv_rows line path =
  let path = if Filename.is_relative path then Filename.concat (Filename.dirname !Syntax.file) path else path in
  let text = try In_channel.with_open_bin path In_channel.input_all with Sys_error _ -> err line "%s: no such file" path in
  String.split_on_char '\n' text |> List.map String.trim
  |> List.filter (fun l -> l <> "" && l.[0] <> '#')
  |> List.map (fun l -> List.map String.trim (String.split_on_char ',' l))

(* the BitmapWorld's procedures (both forms): the map (16 x rh cells a
   room, rooms in order), the cells' flags, the front's constants (extra)
   and its spawn procedure (spawn, with @ for the world's prefix) *)
let bitmap_core pal_files line n opts ~data ~flags ~names ~rh ~cols ~nrooms ~extra ~spawn =
  let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
  let nm k = match get k with Some { e = Name s; _ } -> s | _ -> err line "BitmapWorld(%s NAME)" k in
  let num k d = match get k with Some e -> int_of line e | None -> d in
  let img = nm "cells" and pal = nm "palette" in
  let top = num "top" 0 and page = num "page" 0 and fade = num "fade" 8 in
  let cpf = match get "cells_per_frame" with
    | Some e -> (match ints_of line e with [ a; _ ] | [ a ] -> a | _ -> err line "cells_per_frame (a, b)")
    | None -> 12 in
  let fade_tab k = match get k with
    | Some { e = Name f; _ } -> Some f
    | Some _ -> err line "BitmapWorld(%s F): a fade(A, B, n) table" k
    | None -> None in
  let fo = fade_tab "fade_out" and fi_t = fade_tab "fade_in" in
  let b = Buffer.create 8192 in
  let pr fmt = Printf.bprintf b fmt in
  let p = "__" ^ n ^ "_" in
  let ints l = String.concat ", " (List.map string_of_int l) in
  pr "const %smap: rom u8[] = [%s]\n" p (ints data);
  pr "const %sflg: rom u8[] = [%s]\n" p (ints flags);
  List.iter (fun (nm, c) -> pr "const %s%s = %d\n" p nm c) names;
  pr "const %sCOLS = %d\nconst %sROWS = %d\nconst %sSIZE = %d\nconst %sTOP = %d\nconst %sNROOMS = %d\n" p cols p rh p (16 * rh) p top p nrooms;
  pr "const %sROOM_TOP = %d\nconst %sROOM_BOTTOM = %d\nconst %sCPF = %d\n" p top p (top + 16 * rh) p cpf;
  pr "const %sLEAVING = 1\nconst %sDRAWING = 2\nconst %sENTERING = 3\nconst %sFADE = %d\n" p p p p fade;
  List.iter (fun v -> pr "var %s%s: u8 = 0\n" p v) [ "cur"; "rx"; "ry"; "phase"; "loaded"; "nrx"; "nry"; "rcell"; "rpass"; "fi";
                                                     "entry_x"; "entry_y" ];
  pr "%s" extra;
  (* the pages: its own, or a Canvas's (canvas C: the boss's flips) *)
  let canvas = match get "canvas" with Some { e = Name c; _ } -> Some c | Some _ -> err line "canvas C" | None -> None in
  if canvas = None then pr "var %sfront: u8 = %d\nvar %sback: u8 = %d\n" p page p (page + 1);
  pr "var %scpf: u8 = 12\nvar %spages: u8 = 2\nvar %sspare: u8 = 3\n" p p p;
  pr "var %sroom: u8[%d]\n" p (16 * rh);
  let replace pat by t =
    let b = Buffer.create (String.length t) and n = String.length pat and i = ref 0 in
    while !i < String.length t do
      if !i + n <= String.length t && String.sub t !i n = pat then (Buffer.add_string b by; i := !i + n)
      else (Buffer.add_char b t.[!i]; incr i)
    done;
    Buffer.contents b in
  let tpl t =
    let t = match canvas with
      | Some c -> replace "@front" (c ^ ".front") (replace "@back" (c ^ ".back") t)
      | None -> t in
    replace "$IMG" img (replace "@" p t) in
  pr "%s" (tpl {|proc @load_room(rx: u8, ry: u8):
    @rx = rx
    @ry = ry
    @cur = ry * @COLS + rx
    let off: u16 = u16(@cur) * @SIZE
    asm:
        ld hl,{&@map}
        ld de,{off}
        add hl,de
        ld de,{&@room}
        ld bc,{@SIZE}
        ldir
|});
  (* the room's spawns (the front's: a CSV's pools, a legend's) *)
  pr "%s" (tpl spawn);
  pr "%s" (tpl {|proc @flags_at(px: u8, py: u8) -> u8:
    # the flags of the cell under (px, py), 0 outside the room (msxdsl's,
    # ~150 T: the collisions call it most)
    let f: u8 = 0
    asm:
        ld a,{py}
        sub {@TOP}
        cp {@ROWS * 16}
        jr nc,.out
        and 0xF0
        ld c,a
        ld a,{px}
        rrca
        rrca
        rrca
        rrca
        and 0x0F
        or c
        ld e,a
        ld d,0
        ld hl,{@room}
        add hl,de
        ld e,(hl)
        ld hl,{@flg}
        add hl,de
        ld a,(hl)
        ld {f},a
        .out:
    return f
proc @tile_at(px: u8, py: u8) -> u8:
    if py < @TOP or py >= @TOP + @ROWS * 16: return 255
    return @room[((py - @TOP) & 0xF0) + (px >> 4)]
proc @span_v(px: u8, y0: u8, y1: u8) -> u8:
    # the OR of the flags of column px from y0 to y1, a cell a step (the
    # collisions' test of a side): y1's, then y0's and each cell's below it
    let f: u8 = 0
    asm:
        ld a,{px}
        rrca
        rrca
        rrca
        rrca
        and 0x0F
        ld c,a
        ld b,0
        ld a,{y1}
        call .cell
        ld a,{y0}
        .lp:
        ld d,a
        ld a,{y1}
        cp d
        jr z,.done
        jr c,.done
        ld a,d
        call .cell
        ld a,d
        and 0xF0
        add a,16
        jr c,.done
        jr .lp
        .cell:
        sub {@TOP}
        cp {@ROWS * 16}
        ret nc
        and 0xF0
        or c
        ld l,a
        ld h,0
        push de
        ld de,{@room}
        add hl,de
        ld e,(hl)
        ld d,0
        ld hl,{@flg}
        add hl,de
        pop de
        ld a,(hl)
        or b
        ld b,a
        ret
        .done:
        ld a,b
        ld {f},a
    return f
proc @span_h(x0: u8, x1: u8, py: u8) -> u8:
    # the OR of the flags of row py from x0 to x1, a cell a step
    let f: u8 = 0
    asm:
        ld a,{py}
        sub {@TOP}
        cp {@ROWS * 16}
        jr nc,.out
        and 0xF0
        ld c,a
        ld b,0
        ld a,{x1}
        call .cell
        ld a,{x0}
        .lp:
        ld d,a
        ld a,{x1}
        cp d
        jr z,.done
        jr c,.done
        ld a,d
        call .cell
        ld a,d
        and 0xF0
        add a,16
        jr c,.done
        jr .lp
        .cell:
        rrca
        rrca
        rrca
        rrca
        and 0x0F
        or c
        ld l,a
        ld h,0
        push de
        ld de,{@room}
        add hl,de
        ld e,(hl)
        ld d,0
        ld hl,{@flg}
        add hl,de
        pop de
        ld a,(hl)
        or b
        ld b,a
        ret
        .done:
        ld a,b
        ld {f},a
        .out:
    return f
proc @draw_cell(t: u8, x: u8, y: u8, pg: u8):
    $IMG.draw(t, x, y, pg)
proc @set_tile_at(px: u8, py: u8, t: u8):
    # the RAM room, then (not in the loaded frame: the room is drawn after
    # it) both pages, and the spare too while pages is 3 (a soft sprites'
    # clean page)
    if py < @TOP or py >= @TOP + @ROWS * 16: return
    let k: u8 = ((py - @TOP) & 0xF0) + (px >> 4)
    @room[k] = t
    if @loaded != 0: return
    @draw_cell(t, px & 0xF0, ((py - @TOP) & 0xF0) + @TOP, @front)
    @draw_cell(t, px & 0xF0, ((py - @TOP) & 0xF0) + @TOP, @back)
    if @pages >= 3: @draw_cell(t, px & 0xF0, ((py - @TOP) & 0xF0) + @TOP, @spare)
proc @draw_all(pg: u8):
    let k: u8 = 0
    while k < @SIZE:
        @draw_cell(@room[k], (k & 15) << 4, (k & 0xF0) + @TOP, pg)
        k += 1
proc @show_room(rx: u8, ry: u8):
    vdp.hide()
    @load_room(rx, ry)
    @loaded = 1
    @spawn()
    @loaded = 0
    @draw_all(@front)
    @draw_all(@back)
    vdp.cmd.wait()
    vdp.display_page(@front)
    vdp.show()
proc @change_room(rx: u8, ry: u8):
    # (no fade out: W.fi = W.FADE after it)
    @nrx = rx
    @nry = ry
    @fi = 0
    @cpf = @CPF
    @pages = 2
    @loaded = 0
    @phase = @LEAVING
|});
  let tpl t = replace "$FOUT" (match fo with Some f -> f | None -> p ^ "fout")
      (replace "$FOFF" (if fo = None then "0" else "32")
         (replace "$FIN" (match fi_t with Some f -> f | None -> p ^ "fin")
            (replace "$FIOFF" (if fi_t = None then "0" else "32") (tpl t)))) in
  let bk = bank_text line opts in
  pr "%s" (tpl {|proc @room_step() -> bool:
    if @phase == 0: return false
    if @phase == @LEAVING:
        if @fi < @FADE:
            vdp.palette_table($FOUT, $FOFF + u16(@fi) * 32)
            @fi += 1
            return true
        vdp.hide()
        @load_room(@nrx, @nry)
        @loaded = 1
        @spawn()
        @rcell = 0
        @rpass = 0
        @phase = @DRAWING
        return true
    if @phase == @DRAWING:
        @loaded = 0
        let pg: u8 = @front
        if @rpass == 1: pg = @back
        elif @rpass == 2: pg = @spare
        let k: u8 = @rcell
        let c: u8 = @cpf
        while c != 0:
            @draw_cell(@room[k], (k & 15) << 4, (k & 0xF0) + @TOP, pg)
            k += 1
            if k == @SIZE: break
            c -= 1
        @rcell = k
        if k == @SIZE:
            @rcell = 0
            @rpass += 1
            if @rpass >= @pages:
                vdp.cmd.wait()
                vdp.show()
                @fi = 0
                @phase = @ENTERING
        return true
    if @fi < @FADE:
        vdp.palette_table($FIN, $FIOFF + u16(@fi) * 32)
        @fi += 1
        return true
    @phase = 0
    return false
|});
  (* the fades: the palette to black and back, FADE + 1 palettes each *)
  let path = match List.assoc_opt pal pal_files with Some f -> f | None -> err line "%s is not a palette (palette %s = pal \"FILE\")" pal pal in
  let rgb = match List.map (fun r -> String.concat " " r) (csv_rows line path) with
    | _ :: _ :: _ :: rest ->
      List.filteri (fun i _ -> i < 16) (List.map (fun l -> match List.filter_map int_of_string_opt (String.split_on_char ' ' l) with
          | [ r; g; b ] -> ((r * 7 + 127) / 255, (g * 7 + 127) / 255, (b * 7 + 127) / 255)
          | _ -> err line "%s: %s is not R G B" path l) rest)
    | _ -> err line "%s: not a JASC palette" path in
  let mix x k = (x * (fade - k) + fade / 2) / fade in
  let table up = String.concat ", " (List.concat (List.init fade (fun k ->
      let k = if up then fade - 1 - k else k + 1 in
      List.concat_map (fun (r, g, bl) -> [ string_of_int ((mix r k lsl 4) lor mix bl k); string_of_int (mix g k) ]) rgb))) in
  pr "const %sfout: rom u8[] = [%s]\nconst %sfin: rom u8[] = [%s]\n" p (table false) p (table true);
  (* bank N: the rooms' map and the world's procs in MegaROM bank N *)
  if bk = "" then Buffer.contents b
  else
    String.split_on_char '\n' (Buffer.contents b)
    |> List.map (fun l ->
        let n = String.length l in
        if String.starts_with ~prefix:"proc " l && n > 0 && l.[n - 1] = ':' then
          String.sub l 0 (n - 1) ^ bk ^ ":"
        else if String.starts_with ~prefix:("const " ^ p ^ "map:") l then l ^ bk
        else l)
    |> String.concat "\n"

let bitmap_world_text pal_files line n opts =
  let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
  List.iter (fun (k, _) -> if not (List.mem k [ "rooms"; "cells"; "flags"; "palette"; "top"; "bottom"; "page"; "fade";
                                                "spawns"; "pools"; "lines"; "canvas";
                                                "fade_out"; "fade_in"; "cells_per_frame"; "bank" ]) then
                err line "BitmapWorld(%s …): not yet" k) opts;
  let str k = match get k with Some { e = Str s; _ } -> Some s | Some _ -> err line "BitmapWorld(%s \"FILE\")" k | None -> None in
  let nm k = match get k with Some { e = Name s; _ } -> s | _ -> err line "BitmapWorld(%s NAME)" k in
  let num k d = match get k with Some e -> int_of line e | None -> d in
  let rooms = match str "rooms" with Some f -> f | None -> err line "BitmapWorld(rooms \"f.csv\")" in
  let img = nm "cells" and pal = nm "palette" in
  let top = num "top" 0 and bottom = num "bottom" 0 and page = num "page" 0 and fade = num "fade" 8 in
  let lines = num "lines" 212 in
  let rh = (lines - top - bottom) / 16 in
  (* cells_per_frame (a, b): a at 60 Hz (b, at 50, not yet told apart) *)
  let cpf = match get "cells_per_frame" with
    | Some e -> (match ints_of line e with [ a; _ ] | [ a ] -> a | _ -> err line "cells_per_frame (a, b)")
    | None -> 12 in
  (* fade_out F, fade_in F: fade(A, B, fade) tables (their first palette
     A, skipped: msxdsl's fade_to); else made from the palette *)
  let fade_tab k = match get k with
    | Some { e = Name f; _ } -> Some f
    | Some _ -> err line "BitmapWorld(%s F): a fade(A, B, n) table" k
    | None -> None in
  let fo = fade_tab "fade_out" and fi_t = fade_tab "fade_in" in
  let grid = List.map (fun r -> List.map (fun v -> match int_of_string_opt v with Some k -> k
                                                                                 | None -> err line "%s: %s is not a cell" rooms v) r)
      (csv_rows line rooms) in
  let gh = List.length grid and gw = match grid with r :: _ -> List.length r | [] -> err line "%s: no rows" rooms in
  if gw mod 16 <> 0 || rh < 1 || gh mod rh <> 0 then err line "%s: %d x %d cells: rooms of 16 x %d side by side" rooms gw gh rh;
  let g = Array.of_list (List.map Array.of_list grid) in
  let cols = gw / 16 and nrooms = (gw / 16) * (gh / rh) in
  let data = List.concat (List.init nrooms (fun r ->
      let rx = r mod cols and ry = r / cols in
      List.concat (List.init rh (fun y -> List.init 16 (fun x -> g.(ry * rh + y).(rx * 16 + x)))))) in
  (* the flags (and the cells' names: W.name is a cell's number) *)
  let flags, names = match str "flags" with
    | Some f ->
      (match csv_rows line f with
       | head :: rows ->
         let ci k = match List.find_index (( = ) k) head with Some i -> i | None -> err line "%s: no column %s" f k in
         let c = ci "cell" and fl = ci "flags" in
         let nmi = List.find_index (( = ) "name") head in
         let fs = List.map (fun r -> int_of_string (List.nth r c), int_of_string (List.nth r fl)) rows in
         let mx = List.fold_left (fun m (k, _) -> max m k) 0 fs in
         Array.to_list (Array.init (mx + 1) (fun k -> match List.assoc_opt k fs with Some v -> v | None -> 0)),
         (match nmi with Some i -> List.map (fun r -> List.nth r i, int_of_string (List.nth r c)) rows | None -> [])
       | [] -> err line "%s: no lines" f)
    | None -> [ 0 ], [] in
  (* the spawns: room, kind, x, y; a kind is a pool (Slime for slime) or
     the hero (W.hero_room, hero_x, hero_y) *)
  let pools = match get "pools" with
    | Some { e = List l; _ } -> List.map (fun (e : expr) -> match e.e with Name p -> p | _ -> err line "pools [A, B]") l
    | Some _ -> err line "pools [A, B]" | None -> [] in
  let spawns = match str "spawns" with
    | Some f -> (match csv_rows line f with
        | _ :: rows -> List.map (fun r -> match r with
            | room :: kind :: x :: y :: _ -> int_of_string room, kind, int_of_string x, int_of_string y
            | _ -> err line "%s: room,kind,x,y" f) rows
        | [] -> [])
    | None -> [] in
  (* a kind without a pool (the hero, a boss): its first spawn as constants *)
  let singles = List.fold_left (fun acc (r, k, x, y) ->
      if List.exists (fun p -> String.lowercase_ascii p = k) pools || List.mem_assoc k acc then acc
      else acc @ [ k, (r, x, y) ]) [] spawns in
  let sp = List.filter_map (fun (r, k, x, y) ->
      match List.find_index (fun p -> String.lowercase_ascii p = k) pools with
      | Some i -> Some (r, i, x, y) | None -> None) spawns in
  let p = "__" ^ n ^ "_" in
  let ints l = String.concat ", " (List.map string_of_int l) in
  let ex = Buffer.create 256 in
  List.iter (fun (k, (r, x, y)) -> Printf.bprintf ex "const %s%s_room = %d\nconst %s%s_x = %d\nconst %s%s_y = %d\n" p k r p k x p k y) singles;
  if sp <> [] then begin
    let col f = ints (List.map f sp) in
    Printf.bprintf ex "const %ssp_room: rom u8[] = [%s]\n" p (col (fun (r, _, _, _) -> r));
    Printf.bprintf ex "const %ssp_kind: rom u8[] = [%s]\n" p (col (fun (_, k, _, _) -> k));
    Printf.bprintf ex "const %ssp_x: rom u8[] = [%s]\n" p (col (fun (_, _, x, _) -> x));
    Printf.bprintf ex "const %ssp_y: rom u8[] = [%s]\n" p (col (fun (_, _, _, y) -> y))
  end;
  let sb = Buffer.create 256 in
  Printf.bprintf sb "proc @spawn():\n";
  if pools <> [] then Printf.bprintf sb "    clear %s\n" (String.concat ", " pools);
  if sp <> [] then begin
    Printf.bprintf sb "    for i in 0..%d:\n        if @sp_room[i] == @cur:\n            let k: u8 = @sp_kind[i]\n" (List.length sp);
    List.iteri (fun i pool ->
        Printf.bprintf sb "            %s k == %d: spawn %s(x = ufix(@sp_x[i]), y = ufix(@sp_y[i]))\n" (if i = 0 then "if" else "elif") i pool) pools
  end;
  Printf.bprintf sb "    pass\n";
  bitmap_core pal_files line n opts ~data ~flags ~names ~rh ~cols ~nrooms ~extra:(Buffer.contents ex) ~spawn:(Buffer.contents sb)

(* BitmapWorld rooms in the world's own form (LIBRARY L2, D1): `world W =
   rooms "f.txt" cells IMG [top T] [lines L] [bottom B] [fade N] …` and a
   legend by character, as a world of tiles: the same map file (16 x ROWS
   characters a room), the same flags and actions (pickup, key, door,
   switch, exit, hazard), the same spawns (on a tile, with fields, once),
   the cells remembered; the room change by the hero's edges, through the
   fades (msxdsl's change_room / room_step, the adventure kit's MSX2
   game). The worlds made so, their heroes: check runs the hero's step
   after its behaviour and no actor while a room is drawn *)
let bitmap_rooms : (string * string) list ref = ref []

(* a world drawn in screen 5: `cells IMG`, or `tiles T` where T is an
   image (the MSX2's declaration of the same name: one world for every
   machine, top and bottom in rows of 8 pixels then) *)
let is_bitmap_rooms decls (w : world) =
  List.mem_assoc "cells" w.wopts
  || (match opt_of w.wopts "tiles" with
      | Some { e = Name t; _ } -> List.exists (fun d -> match d.d with Asset ("image", i, _, _, _) -> i = t | _ -> false) decls
      | _ -> false)

let bitmap_rooms_text pal_files decls line (w : world) =
  let n = w.wname in
  (* tiles T (an image): cells T, top and bottom in rows of 8 lines, 192 lines *)
  let rows8 = not (List.mem_assoc "cells" w.wopts) in
  let opts = if not rows8 then w.wopts else
      List.map (fun (k, v) -> match k, v with
          | "tiles", v -> "cells", v
          | ("top" | "bottom"), Some e -> k, Some { e with e = Int (8 * int_of line e) }
          | _ -> k, v) w.wopts @ [ "lines", Some { e = Int 192; at = line } ] in
  let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
  let num k d = match get k with Some e -> int_of line e | None -> d in
  List.iter (fun (k, _) -> if not (List.mem k [ "cells"; "top"; "bottom"; "lines"; "fade"; "palette"; "page"; "cells_per_frame";
                                                "fade_out"; "fade_in" ]) then
                err line "world … cells … %s: not yet" k) opts;
  let img = match get "cells" with Some { e = Name s; _ } -> s | _ -> err line "world … cells IMG" in
  (* the image: its cells' names (names "a b …") and its palette *)
  let iopts = match List.find_map (fun d -> match d.d with
      | Asset ("image", i, _, _, o) when i = img -> Some o | _ -> None) decls with
    | Some o -> o | None -> err line "%s is not an image" img in
  let cnames = match opt_of iopts "names" with
    | Some { e = Str s; _ } -> List.filter (( <> ) "") (String.split_on_char ' ' s)
    | _ -> err line "image %s … names \"a b …\": the world's legend names its cells" img in
  let opts = if get "palette" <> None then opts else match opt_of iopts "palette" with
      | Some e -> opts @ [ "palette", Some e ] | None -> err line "world … cells %s: a palette (the image's, or palette P)" img in
  let top = num "top" 0 and bottom = num "bottom" 0 and lines = num "lines" 212 in
  let rh = (lines - top - bottom) / 16 in
  if rh < 1 then err line "world … cells: %d lines from %d, %d under: no room" lines top bottom;
  let kind t = match List.find_index (( = ) t) cnames with Some i -> i | None -> err line "%s is not a cell of %s" t img in
  let nk = List.length cnames in
  let empty = match List.find_index (( = ) "empty") cnames with Some i -> i | None -> 0 in
  (* the flags (LIBRARY L0, L17) and the actions, by cell kind *)
  let flags = Array.make nk 0 and gflags = ref [] and actions = ref [] in
  let gbit f = match List.assoc_opt f !gflags with
    | Some b -> b
    | None -> let used = List.length !gflags in
      if used = 3 then err line "%s: the game has three flags of its own at most (bits 5..7)" f;
      let b = 32 lsl used in gflags := !gflags @ [ f, b ]; b in
  let lib_flags = [ "solid", 1; "ladder", 2; "hazard", 4; "pickup", 8; "platform", 16 ] in
  let strip_comma = function TOp "," :: r -> r | r -> r in
  let tile_line l k toks =
    let set b = flags.(k) <- flags.(k) lor b in
    let rec go = function
      | [] -> ()
      | TName "pickup" :: r -> set 8; actions := (k, `Pickup r, l) :: !actions
      | TName "key" :: TName c :: r -> set 8; set (gbit "key"); actions := (k, `Key (c, strip_comma r), l) :: !actions
      | TName "door" :: r ->
        set 1; set (gbit "door");
        let c, r = match r with TName "opens" :: TName "with" :: TName c :: r -> Some c, r | r -> None, r in
        actions := (k, `Door (c, strip_comma r), l) :: !actions
      | TName "switch" :: r ->
        let b, r = match r with TName "becomes" :: TName t :: r -> Some (kind t), r | r -> None, r in
        actions := (k, `Switch (b, strip_comma r), l) :: !actions
      | TName "exit" :: r ->
        set (gbit "exit");
        let rec split acc = function TOp ":" :: s -> List.rev acc, s | t :: s -> split (t :: acc) s | [] -> err l "exit [if C]: STATEMENT" in
        let c, st = split [] r in
        let c = match c with TName "if" :: c -> c | [] -> [] | _ -> err l "exit [if C]: STATEMENT" in
        actions := (k, `Exit (c, st), l) :: !actions
      | TName f :: r when List.mem_assoc f lib_flags -> set (List.assoc f lib_flags); go r
      | TName (("say" | "on" | "spawn") as x) :: _ -> err l "%s (a cell's action): not yet" x
      | TName f :: r -> set (gbit f); go r
      | t :: _ -> err l "%s: a flag, or pickup, key C, door, switch, exit" (show t) in
    go toks in
  let actor_decl a = List.find_map (fun d -> match d.d with Actor x when x.aname = a -> Some x | _ -> None) decls in
  let legend = List.map (fun (c, toks, l) ->
      let rec at_spawn acc = function TName "spawn" :: r -> Some (List.rev acc, r) | t :: r -> at_spawn (t :: acc) r | [] -> None in
      let cell_of = function
        | [] -> empty
        | TName t :: rest -> let k = kind t in tile_line l k rest; k
        | _ -> err l "'c': a cell and its flags" in
      match at_spawn [] toks with
      | Some (tp, sp) ->
        let k = cell_of tp in
        let a, rest = match sp with TName a :: r -> a, r | _ -> err l "spawn A" in
        if actor_decl a = None then err l "spawn %s: not an actor" a;
        let rec fields acc = function
          | TOp ")" :: r -> List.rev acc, r
          | TOp "," :: r -> fields acc r
          | TName f :: TOp "=" :: r ->
            let rec upto acc' = function (TOp ("," | ")") :: _) as r -> List.rev acc', r | t :: r -> upto (t :: acc') r | [] -> err l "spawn %s(…" a in
            let e, r = upto [] r in fields ((f, toks_src e) :: acc) r
          | _ -> err l "spawn %s(field = value, …)" a in
        let fs, rest = match rest with TOp "(" :: r -> fields [] r | r -> [], r in
        let once = match rest with [] -> false | [ TName "once" ] -> true | _ -> err l "spawn A [(f = v, …)] [once]" in
        (Char.chr c, k, Some (a, fs, once))
      | None -> (Char.chr c, cell_of toks, None)) w.legend in
  (* the rooms: rows of rooms side by side (a space between), blank lines
     between the rows of rooms; 16 characters a room's line *)
  let path = if Filename.is_relative w.wfile then Filename.concat (Filename.dirname !file) w.wfile else w.wfile in
  let text = try In_channel.with_open_bin path In_channel.input_all with Sys_error m -> err line "%s" m in
  let blocks = List.fold_left (fun acc l ->
      if String.trim l = "" then (match acc with [] :: _ -> acc | _ -> [] :: acc)
      else match acc with b :: rest -> (l :: b) :: rest | [] -> [ [ l ] ]) [ [] ] (String.split_on_char '\n' text)
               |> List.filter (( <> ) []) |> List.rev_map List.rev in
  let grid = List.map (fun b ->
      if List.length b <> rh then err line "%s: a row of rooms has %d lines, a room %d (lines, top, bottom)" w.wfile (List.length b) rh;
      let cols = List.map (fun l -> List.filter (( <> ) "") (String.split_on_char ' ' l)) b in
      List.init (List.length (List.hd cols)) (fun k -> List.map (fun r -> match List.nth_opt r k with
          | Some s when String.length s = 16 -> s
          | Some s -> err line "%s: a room's line is %d characters, not 16" w.wfile (String.length s)
          | None -> err line "%s: the rooms of a row have different widths" w.wfile) cols)) blocks in
  let cols = List.length (List.hd grid) and nrows = List.length grid in
  let nrooms = cols * nrows in
  let rooms = Array.make nrooms [||] and spawns = Array.make nrooms [] and nonce = ref 0 and hero = ref None in
  let ctrl a = match actor_decl a with Some x -> List.mem_assoc "topdown" x.aopts || List.mem_assoc "platformer" x.aopts | None -> false in
  List.iteri (fun ry row -> List.iteri (fun rx room ->
      let r = ry * cols + rx in
      let cells = Array.make (16 * rh) empty in
      List.iteri (fun y l -> String.iteri (fun x ch ->
          match List.find_opt (fun (c, _, _) -> c = ch) legend with
          | Some (_, k, sp) ->
            cells.(y * 16 + x) <- k;
            (match sp with
             | Some (a, fs, once) ->
               let single = match actor_decl a with Some d -> d.amax = None | None -> false in
               if single && ctrl a && !hero = None then hero := Some (a, r, x * 16, top + y * 16)
               else begin
                 let id = if once then (incr nonce; Some (!nonce - 1)) else None in
                 spawns.(r) <- spawns.(r) @ [ a, x * 16, top + y * 16, fs, id ]
               end
             | None -> ())
          | None -> err line "'%c' in room (%d, %d) is not in the legend" ch rx ry) l) room;
      rooms.(r) <- cells) row) grid;
  let hero_a, hr, hx, hy = match !hero with Some h -> h | None -> err line "world %s: no hero (a single actor with a controller spawned by the legend)" n in
  let hd = Option.get (actor_decl hero_a) in
  if not (List.mem_assoc "topdown" hd.aopts) then err line "world … cells: a topdown hero (%s), for now" hero_a;
  let hv = String.uncapitalize_ascii hero_a in
  let box k d = match opt_of hd.aopts k with
    | Some e -> (match ints_of line e with [ a; b; c; d ] -> a, b, c, d | _ -> err line "%s (x, y, w, h)" k) | None -> d in
  let bx, by, bw, bh = box "hitbox" (0, 0, 16, 16) and fx, fy, fw, fh = box "feet" (2, 6, 12, 10) in
  let knock = List.exists (fun (k, t, _) -> k = "hurt" && List.mem (TName "knock") t) hd.alines in
  (* what a taken cell becomes: the empty cell, a switch's T *)
  let after = Array.make nk empty in
  List.iter (fun (k, a, _) -> match a with `Switch (Some b, _) -> after.(k) <- b | _ -> ()) !actions;
  (* the doors: door-flag cells joined across the rooms' edges *)
  let dbit = match List.assoc_opt "door" !gflags with Some b -> b | None -> 0 in
  let is_door r c = r >= 0 && r < nrooms && c >= 0 && c < 16 * rh && dbit <> 0 && flags.(rooms.(r).(c)) land dbit <> 0 in
  let doors =
    let seen = Hashtbl.create 64 and groups = ref [] in
    let next r c =
      let row = c / 16 and col = c mod 16 and rx = r mod cols and ry = r / cols in
      (if col > 0 then [ r, c - 1 ] else if rx > 0 then [ r - 1, c + 15 ] else [])
      @ (if col < 15 then [ r, c + 1 ] else if rx < cols - 1 then [ r + 1, c - 15 ] else [])
      @ (if row > 0 then [ r, c - 16 ] else if ry > 0 then [ r - cols, c + 16 * (rh - 1) ] else [])
      @ (if row < rh - 1 then [ r, c + 16 ] else if ry < nrows - 1 then [ r + cols, c - 16 * (rh - 1) ] else []) in
    Array.iteri (fun r cells -> Array.iteri (fun c _ ->
        if is_door r c && not (Hashtbl.mem seen (r, c)) then begin
          let g = ref [] in
          let rec visit (r, c) =
            if is_door r c && not (Hashtbl.mem seen (r, c)) then begin
              Hashtbl.add seen (r, c) (); g := (r, c) :: !g; List.iter visit (next r c) end in
          visit (r, c); groups := List.sort compare !g :: !groups
        end) cells) rooms;
    List.rev !groups in
  let ndoor = List.length (List.concat doors) in
  if ndoor > 255 then err line "%d door cells: 255 at most" ndoor;
  let rb = (16 * rh + 7) / 8 in
  let ntaken = nrooms * rb + (!nonce + 7) / 8 in
  let ints l = String.concat ", " (List.map string_of_int l) in
  let data = List.concat_map Array.to_list (Array.to_list rooms) in
  let names = List.mapi (fun i c -> c, i) cnames in
  (* the constants and the variables of this form *)
  let ex = Buffer.create 2048 in
  let e fmt = Printf.bprintf ex fmt in
  let p = "__" ^ n ^ "_" in
  e "const %safter: rom u8[] = [%s]\n" p (ints (Array.to_list after));
  e "const %srbase: rom u16[] = [%s]\n" p (ints (List.init nrooms (fun r -> r * rb)));
  e "const %sONCE = %d\nconst %sTAKEN = %d\nvar %staken: u8[%d]\nvar %sexit_by: u8 = 255\nvar %son: u8 = 0\nvar %simg: u8 = 0\n"
    p (nrooms * rb) p ntaken p ntaken p p p;
  if doors <> [] then begin
    let ents = List.concat (List.mapi (fun g cs -> List.map (fun (r, c) -> r, c, g) cs) doors) in
    e "const %sdoor_room: rom u8[] = [%s]\n" p (ints (List.map (fun (r, _, _) -> r) ents));
    e "const %sdoor_k: rom u8[] = [%s]\n" p (ints (List.map (fun (_, c, _) -> c) ents));
    e "const %sdoor_of: rom u8[] = [%s]\n" p (ints (List.map (fun (_, _, g) -> g) ents));
    e "const %sdoor_first: rom u8[] = [%s]\n" p
      (ints (List.rev (List.fold_left (fun acc cs -> (List.hd acc + List.length cs) :: acc) [ 0 ] doors)))
  end;
  (* the spawn at a room's loading: the others gone, the taken cells
     patched, the room's spawns (once: not if taken), the hero at the edge
     it came in by, on room *)
  let others = List.filter_map (fun d -> match d.d with Actor x when x.aname <> hero_a -> Some x.aname | _ -> None) decls in
  let sb = Buffer.create 2048 in
  let s fmt = Printf.bprintf sb fmt in
  s "proc @spawn():\n";
  if others <> [] then s "    clear %s\n" (String.concat ", " others);
  s "    let base: u16 = @rbase[@cur]\n    for b in 0..%d:\n        let m: u8 = @taken[base + b]\n        if m != 0:\n            for q in 0..8:\n                if m & 1 != 0:\n                    let k: u8 = b * 8 + q\n                    if k < @SIZE: @room[k] = @after[@room[k]]\n                m = m >> 1\n" rb;
  Array.iteri (fun r sp -> if sp <> [] then begin
      s "    if @cur == %d:\n" r;
      List.iter (fun (a, x, y, fs, id) ->
          let args = String.concat "" (List.map (fun (f, v) -> Printf.sprintf ", %s = %s" f v) fs) in
          match id with
          | Some i -> s "        if @taken[@ONCE + %d] & %d == 0: spawn %s(x = %d, y = %d%s, __once = %d)\n" (i / 8) (1 lsl (i land 7)) a x y args i
          | None -> s "        spawn %s(x = %d, y = %d%s)\n" a x y args) sp
    end) spawns;
  s "    if @exit_by == 3: %s.x = %d.0\n    elif @exit_by == 2: %s.x = %d.0\n    elif @exit_by == 1: %s.y = %d.0\n    elif @exit_by == 0: %s.y = %d.0\n"
    hv 236 hv 4 hv 170 hv (top + 4);
  if knock then s "    %s.knock_t = 0\n" hv;
  s "    @entry_x = int(%s.x)\n    @entry_y = int(%s.y)\n" hv hv;
  (match List.find_opt (fun (nm, _, _) -> nm = "on room") w.named with
   | Some (_, t, _) -> s "    %s\n" (toks_src t)
   | None -> ());
  s "    pass\n";
  (* the world's procedures: the core's, then this form's *)
  let core = bitmap_core pal_files line n opts ~data ~flags:(Array.to_list flags) ~names ~rh ~cols ~nrooms
      ~extra:(Buffer.contents ex) ~spawn:(Buffer.contents sb) in
  (* an effect: score N, COUNTER + N, sound S [priority P], or a statement *)
  let effects ind toks =
    let rec split acc cur = function
      | [] -> List.rev (if cur = [] then acc else List.rev cur :: acc)
      | TOp "," :: r -> split (List.rev cur :: acc) [] r
      | t :: r -> split acc (t :: cur) r in
    String.concat "" (List.map (fun t ->
        let st = match t with
          | TName "score" :: r -> "score += " ^ toks_src r
          | TName c :: TOp ("+" | "-" as o) :: r -> Printf.sprintf "%s %s= %s" c o (toks_src r)
          | _ -> toks_src t in
        ind ^ st ^ "\n") (split [] [] toks)) in
  let b = Buffer.create 4096 in
  let pr fmt = Printf.bprintf b fmt in
  pr "proc @forget():\n    for i in 0..@TAKEN: @taken[i] = 0\n";
  pr "proc @cell(px: u8, py: u8) -> u8:\n    if py < @TOP or py >= @TOP + @ROWS * 16: return 255\n    return ((py - @TOP) & 0xF0) + (px >> 4)\n";
  pr "proc @take(k: u8):\n    @taken[@rbase[@cur] + (k >> 3)] |= 1 << (k & 7)\n    @set_tile_at((k & 15) << 4, (k & 0xF0) + @TOP, @after[@room[k]])\n";
  pr "proc @open(k: u8):\n";
  if doors = [] then pr "    pass\n"
  else
    pr "    let g: u8 = 255\n    for i in 0..%d:\n        if @door_room[i] == @cur and @door_k[i] == k:\n            g = @door_of[i]\n            break\n    if g == 255: return\n    let j: u8 = @door_first[g]\n    while j < @door_first[g + 1]:\n        let r: u8 = @door_room[j]\n        let c: u8 = @door_k[j]\n        @taken[@rbase[r] + (c >> 3)] |= 1 << (c & 7)\n        if r == @cur: @set_tile_at((c & 15) << 4, (c & 0xF0) + @TOP, @after[@room[c]])\n        j += 1\n" ndoor;
  pr "proc @once_take(id: u8):\n    @taken[@ONCE + (id >> 3)] |= 1 << (id & 7)\n";
  (* one page drawn (the front: no soft sprites here) *)
  pr "proc @leave(e: u8):\n    @exit_by = e\n    if e == 3: @change_room(@rx - 1, @ry)\n    elif e == 2: @change_room(@rx + 1, @ry)\n    elif e == 1: @change_room(@rx, @ry - 1)\n    else: @change_room(@rx, @ry + 1)\n    @pages = 1\n";
  (* the hero's step (L13): its edges, the cell under its centre, the cell
     that refused its step, a hazard *)
  pr "proc @hero_step():\n    if @on == 0 or @phase != 0 or not %s.alive: return\n    let x: u8 = int(%s.x)\n    let y: u8 = int(%s.y)\n" hv hv hv;
  let ind = if knock then (pr "    if %s.knock_t == 0:\n" hv; "        ") else "    " in
  pr "%sif %s.vx < 0 and x < 2:\n%s    @leave(3)\n%s    return\n" ind hv ind ind;
  pr "%sif %s.vx > 0 and x > 238:\n%s    @leave(2)\n%s    return\n" ind hv ind ind;
  pr "%sif %s.vy < 0 and y < @TOP + 2:\n%s    @leave(1)\n%s    return\n" ind hv ind ind;
  pr "%sif %s.vy > 0 and y > 174:\n%s    @leave(0)\n%s    return\n" ind hv ind ind;
  pr "    let cx: u8 = x + %d\n    let cy: u8 = y + %d\n    let k: u8 = @cell(cx, cy)\n    if k != 255:\n        let t: u8 = @room[k]\n" (bx + bw / 2) (by + bh / 2);
  List.iter (fun (k, a, _) -> match a with
      | `Pickup fx -> pr "        if t == %d:\n            @take(k)\n%s" k (effects "            " fx)
      | `Key (c, fx) -> pr "        if t == %d:\n            @take(k)\n            %s += 1\n%s" k c (effects "            " fx)
      | `Switch (_, fx) when flags.(k) land 1 = 0 -> pr "        if t == %d:\n            @take(k)\n%s" k (effects "            " fx)
      | `Exit (c, st) -> pr "        if t == %d%s:\n            %s\n" k (if c = [] then "" else " and (" ^ toks_src c ^ ")") (toks_src st)
      | _ -> ()) (List.rev !actions);
  pr "        pass\n";
  let bumps = List.filter (fun (k, a, _) -> match a with `Door (Some _, _) -> true | `Switch _ -> flags.(k) land 1 <> 0 | _ -> false) (List.rev !actions) in
  if bumps <> [] then begin
    pr "    if %s.blocked != 0%s:\n" hv (if knock then Printf.sprintf " and %s.knock_t == 0" hv else "");
    pr "        let px: u8 = x + %d\n        let py: u8 = y + %d\n" (fx + fw / 2) (fy + fh / 2);
    pr "        if %s.blocked & 1 != 0:\n            px = x + %d\n            if %s.vx > 0: px = x + %d\n" hv (fx - 1) hv (fx + fw);
    pr "        else:\n            py = y + %d\n            if %s.vy > 0: py = y + %d\n" (fy - 1) hv (fy + fh);
    pr "        let kb: u8 = @cell(px, py)\n        if kb != 255:\n            let tb: u8 = @room[kb]\n";
    let ndk = List.length (List.filter (fun (_, a, _) -> match a with `Door _ -> true | _ -> false) bumps) in
    List.iter (fun (k, a, _) -> match a with
        | `Door (Some c, fx) ->
          let this = if ndk = 1 then Printf.sprintf "@flg[tb] & %d != 0" dbit else Printf.sprintf "tb == %d" k in
          pr "            if %s and %s > 0:\n                %s -= 1\n                @open(kb)\n%s" this c c (effects "                " fx)
        | `Switch (_, fx) -> pr "            if tb == %d:\n                @take(kb)\n%s" k (effects "                " fx)
        | _ -> ()) bumps;
    pr "            pass\n"
  end;
  if Array.exists (fun f -> f land 4 <> 0) flags then
    pr "    if (@flags_at(cx, cy) | @flags_at(cx, y + %d)) & 4 != 0:\n        hit_x = cx\n        hit_y = cy\n        %s.hurt()\n" (by + bh - 1) hv;
  (* start: the sheet loaded once, the rooms forgotten, the hero from the
     map, the first room through a fade in (the palette black first) *)
  pr "proc @start():\n    if @img == 0:\n        %s.load(2, 0)\n        @img = 1\n    @forget()\n    @exit_by = 255\n    @on = 1\n    clear %s\n    spawn %s(x = %d, y = %d)\n" img hero_a hero_a hx hy;
  pr "    vdp.palette_table(%s, %s + u16(@FADE - 1) * 32)\n" (match get "fade_out" with Some { e = Name f; _ } -> f | _ -> p ^ "fout")
    (if get "fade_out" <> None then "32" else "0");
  pr "    @change_room(%d, %d)\n    @fi = @FADE\n    @pages = 1\n%s" (hr mod cols) (hr / cols)
    (if List.exists (fun d -> match d.d with Block ("hud", _, _) -> true | _ -> false) decls then "    __hud_reset()\n" else "");
  pr "proc @stop():\n    @on = 0\n    @phase = 0\n";
  (* the hud (L18): drawn by the world's start, updated by its frame, as a
     world of tiles' (not in the other scenes) *)
  let has_hud = List.exists (fun d -> match d.d with Block ("hud", _, _) -> true | _ -> false) decls in
  pr "proc @frame():\n    if @room_step(): pass\n%s" (if has_hud then "    if @on != 0: __hud()\n" else "");
  enter_procs := !enter_procs @ [ p ^ "stop" ];
  frame_procs := !frame_procs @ [ p ^ "frame" ];
  bitmap_rooms := !bitmap_rooms @ [ n, hero_a ];
  let tail = Buffer.contents b in
  let rec replace s = match String.index_opt s '@' with
    | Some i -> String.sub s 0 i ^ p ^ replace (String.sub s (i + 1) (String.length s - i - 1))
    | None -> s in
  core ^ replace tail

(* BitmapWorld scroll (LIBRARY L3, the MSX2): msxdsl's BitmapWorld(rows,
   cells, scroll="y", bottom=n) written in Zeta: map rows of 16 cells
   (row 0 the top, the end of a vertical shooter) in a ring of 16 rows in
   the scrolled page, R#23 = world_y & 255, nothing ever copied; step(dy)
   draws one cell of the row ahead (one HMMM); a HUD strip under the view
   shown by the line interrupt (runtime/bwscroll.asm, its constants the
   __ZBW_ ones, given to the assembler by the compiler).
   object W = BitmapWorld scroll(map "f.csv", cells IMG, flags "t.csv",
                                 page 1, bottom 24, hud_y 212, hud_page 0,
                                 lines 212, bank B) *)
(* an expression written back as Zeta text (an object's options passed on
   to the code it generates, evaluated there with the program's constants) *)
let rec src_of (e : expr) : string =
  let args l = String.concat ", " (List.map (function Pos x -> src_of x | Named (k, x) -> k ^ " " ^ src_of x) l) in
  match e.e with
  | Int n -> string_of_int n
  | Fix f -> if Float.is_integer f then Printf.sprintf "%.1f" f else Printf.sprintf "%.17g" f
  | Str s -> Printf.sprintf "%S" s
  | Bool b -> if b then "true" else "false"
  | Name n -> n
  | Field (a, f) -> src_of a ^ "." ^ f
  | Index (a, i) -> src_of a ^ "[" ^ src_of i ^ "]"
  | Call (f, l) -> src_of f ^ "(" ^ args l ^ ")"
  | Unop ("not", a) -> "(not " ^ src_of a ^ ")"
  | Unop (o, a) -> "(" ^ o ^ src_of a ^ ")"
  | Binop (o, a, b) -> "(" ^ src_of a ^ " " ^ o ^ " " ^ src_of b ^ ")"
  | Compare (a, r) -> "(" ^ src_of a ^ String.concat "" (List.map (fun (o, b) -> " " ^ o ^ " " ^ src_of b) r) ^ ")"
  | Cond (c, a, b) -> "(" ^ src_of a ^ " if " ^ src_of c ^ " else " ^ src_of b ^ ")"
  | List l -> "[" ^ String.concat ", " (List.map src_of l) ^ "]"
  | Comp (b, v, it) -> "[" ^ src_of b ^ " for " ^ v ^ " in " ^ src_of it ^ "]"
  | Range (a, b, incl) -> src_of a ^ (if incl then "..=" else "..") ^ src_of b
  | Spawn _ | Dict _ | Probe _ -> err e.at "this cannot be an object's option"

(* BitmapHud (LIBRARY L18, msxdsl's BitmapHud): a HUD in the lines of a
   bitmap page. Its number fields' cells keep what they should show (want)
   and what they show (shown); num, add, icons and cell change want, update
   copies the changed cells (HMMM) from the digit sheet, max_cells_per_frame
   a frame; a bar is filled (HMMV) where it changed, at once.
     object hud = BitmapHud(page 0, y 212, lines 24, dy 6, mode 8,
         digits d_digits, digits_y 192, ink HUD_INK, paper [colour a line…],
         labels [[4, "SC"], [88, "HI"]],
         numbers [HI(106, 6), LIVES(192, 5), SCORE(22, 6)],
         bars [ENERGY(32, 18, 192, 3, 0x3C, 0x09)], max_cells_per_frame 1)
   hud.draw(), hud.flush(), hud.update(), hud.num(hud.SCORE, v [, zeros]),
   hud.add(hud.SCORE, points [, place]), hud.icons(F, n, icon, blank),
   hud.cell(F, k, c), hud.bar(hud.ENERGY, v, max), hud.bar_hide(F).
   The digit sheet's cells are 8 pixels wide in one row from (0, digits_y)
   of digits_page; the program loads it there. *)
let bitmap_hud_text line n opts =
  List.iter (fun (k, _) ->
      if not (List.mem k [ "page"; "y"; "lines"; "dy"; "mode"; "digits"; "digits_page"; "digits_y"; "ink"; "paper";
                           "border"; "labels"; "numbers"; "bars"; "max_cells_per_frame"; "bank"; "cell_h" ]) then
        err line "BitmapHud(%s …): not an option (page, y, lines, dy, mode, digits, digits_page, digits_y, ink, paper, border, labels, numbers, bars, max_cells_per_frame, bank)" k) opts;
  let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
  let src k d = match get k with Some e -> src_of e | None -> d in
  let lit k d = match get k with Some e -> int_of line e | None -> d in
  let mode = lit "mode" 8 in
  if not (List.mem mode [ 5; 6; 7; 8 ]) then err line "BitmapHud(mode %d): the bitmap screens 5 to 8" mode;
  let width = if mode = 6 || mode = 7 then 512 else 256 in
  let xt = if mode = 6 || mode = 7 then "u16" else "u8" in
  let amask = match mode with 5 | 7 -> 0xFE | 6 -> 0xFC | _ -> 0xFF in
  let ch = lit "cell_h" 8 in
  if ch <> 8 && ch <> 16 then err line "BitmapHud(cell_h %d): the digit cells are 8x8 or 8x16" ch;
  let page = src "page" "0" and y = src "y" "0" and lines = src "lines" (string_of_int ch) in
  let dy = src "dy" (Printf.sprintf "((%s - %d) // 2)" lines ch) in
  let dpage = src "digits_page" page and dy0 = src "digits_y" "0" in
  let ink = src "ink" "15" in
  let cap = lit "max_cells_per_frame" 2 in
  if cap < 1 || cap > 254 then err line "BitmapHud: max_cells_per_frame is 1..254";
  let bk = match get "bank" with
    | Some { e = Name "auto"; _ } -> " bank auto"
    | Some e -> Printf.sprintf " bank %d" (int_of line e)
    | None -> "" in
  (match get "digits" with Some { e = Name _; _ } | None -> () | Some _ -> err line "BitmapHud(digits IMG): the digit sheet, an image");
  let entries k = match get k with
    | Some { e = List l; _ } -> List.map (fun (e : expr) -> match e.e with
        | Call ({ e = Name f; _ }, a) -> f, List.map (function Pos x | Named (_, x) -> x) a
        | _ -> err line "BitmapHud(%s [NAME(…), …])" k) l
    | Some _ -> err line "BitmapHud(%s [NAME(…), …])" k
    | None -> [] in
  let numbers = entries "numbers" and bars = entries "bars" in
  if numbers = [] && bars = [] then err line "BitmapHud: no numbers and no bars: nothing to show";
  (* the cells: x, the line (y + dy), field by field *)
  let first = ref [] and last = ref [] and cx = ref [] and cy = ref [] in
  List.iter (fun (f, a) ->
      let x, nd, fdy = match a with
        | [ x; d ] -> src_of x, int_of line d, dy
        | [ x; d; fd ] -> src_of x, int_of line d, src_of fd
        | _ -> err line "BitmapHud numbers: %s(x, digits [, dy])" f in
      if nd < 1 || nd > 16 then err line "BitmapHud numbers: %s: 1..16 digits" f;
      first := List.length !cx :: !first;
      for k = 0 to nd - 1 do
        cx := !cx @ [ if k = 0 then x else Printf.sprintf "%s + %d" x (8 * k) ];
        cy := !cy @ [ Printf.sprintf "%s + %s" y fdy ]
      done;
      last := List.length !cx - 1 :: !last) numbers;
  let first = List.rev !first and last = List.rev !last and cx = !cx and cy = !cy in
  let nd = List.length cx and nf = List.length numbers and nb = List.length bars in
  if nd > 255 then err line "BitmapHud: more than 255 digit cells";
  let one_cy = List.for_all (( = ) (List.hd (cy @ [ "" ]))) cy in
  let b = Buffer.create 8192 in
  let pr fmt = Printf.bprintf b fmt in
  let p = "__" ^ n ^ "_" in
  pr "const %sND = %d\nconst %sNB = %d\nconst %sMAXC = %d\nconst %sPAGE = %s\nconst %sDPAGE = %s\nconst %sY = %s\nconst %sLINES = %s\nconst %sAMASK = %d\n"
    p nd p nb p cap p page p dpage p y p lines p amask;
  List.iteri (fun k (f, _) -> pr "const %s%s = %d\n" p f k) numbers;
  List.iteri (fun k (f, _) -> pr "const %s%s = %d\n" p f k) bars;
  let ints l = String.concat ", " (List.map string_of_int l) in
  if nd > 0 then begin
    pr "const %sfirst: rom u8[] = [%s]%s\nconst %slast: rom u8[] = [%s]%s\n" p (ints first) bk p (ints last) bk;
    pr "const %scx: rom %s[] = [%s]%s\n" p xt (String.concat ", " cx) bk;
    if one_cy then pr "const %sCY = %s\n" p (List.hd cy)
    else pr "const %scy: rom u8[] = [%s]%s\n" p (String.concat ", " cy) bk;
    pr "const %sP10: rom u16[] = [10000, 1000, 100, 10, 1]%s\n" p bk;
    pr "var %swant: u8[%d]\nvar %sshown: u8[%d]\nvar %spos: u8 = %d\nvar %shi: u8 = 0\nvar %sbuf: u8[5]\nvar %snok: u8[%d]\nvar %snval: u16[%d]\n"
      p nd p nd p nd p p p (max 1 nf) p (max 1 nf)
  end;
  (* the paper: a colour, or a colour a line (one fill a run of equal
     lines: the runs computed at build time) *)
  let runs = match get "paper" with
    | Some ({ e = List _ | Binop _; _ } as e) ->
      pr "const %sPAPER = %s\n" p (src_of e);
      pr "fn %sruns() -> list:\n    let l = %sPAPER\n    let py = []\n    let pn = []\n    let pc = []\n    let start = 0\n    let k = 1\n" p p;
      pr "    if len(l) != %s: error(\"BitmapHud(paper [...]): a colour a line of the HUD\")\n" lines;
      pr "    while k <= len(l):\n        if k == len(l) or l[k] != l[start]:\n";
      pr "            py = append(py, %s + start)\n            pn = append(pn, k - start)\n            pc = append(pc, l[start])\n            start = k\n        k += 1\n" y;
      pr "    return [py, pn, pc]\nconst %sRUNS = %sruns()\nconst %sNRUNS = len(%sRUNS[0])\n" p p p p;
      pr "const %spy: rom u8[] = %sRUNS[0]%s\nconst %spn: rom u8[] = %sRUNS[1]%s\nconst %spc: rom u8[] = %sRUNS[2]%s\n" p p bk p p bk p p bk;
      `Runs
    | Some e -> `One (src_of e)
    | None -> `None in
  (* the bars: constants for one, tables for more *)
  let bar_specs = List.map (fun (f, a) -> match a with
      | [ x; bdy; w; h; full; empty ] -> f, src_of x, Printf.sprintf "%s + %s" y (src_of bdy), src_of w, src_of h, src_of full, src_of empty
      | _ -> err line "BitmapHud bars: %s(x, dy, w, h, full, empty)" f) bars in
  let bar_k what = if nb = 1 then Printf.sprintf "%sB%s" p what else Printf.sprintf "%sb%s[field]" p (String.lowercase_ascii what) in
  (match bar_specs with
   | [ (_, x, by, w, h, full, empty) ] ->
     pr "const %sBX = %s\nconst %sBY = %s\nconst %sBW = %s\nconst %sBH = %s\nconst %sBFULL = %s\nconst %sBEMPTY = %s\n"
       p x p by p w p h p full p empty;
     pr "var %sbshown: u8 = 255\nvar %sbval: u8 = 0\nvar %sbmax: u8 = 0\n" p p p
   | [] -> ()
   | l ->
     let col sel = String.concat ", " (List.map sel l) in
     pr "const %sbx: rom %s[] = [%s]%s\n" p xt (col (fun (_, x, _, _, _, _, _) -> x)) bk;
     pr "const %sby: rom u8[] = [%s]%s\n" p (col (fun (_, _, y, _, _, _, _) -> y)) bk;
     pr "const %sbw: rom u8[] = [%s]%s\n" p (col (fun (_, _, _, w, _, _, _) -> w)) bk;
     pr "const %sbh: rom u8[] = [%s]%s\n" p (col (fun (_, _, _, _, h, _, _) -> h)) bk;
     pr "const %sbfull: rom u8[] = [%s]%s\n" p (col (fun (_, _, _, _, _, f, _) -> f)) bk;
     pr "const %sbempty: rom u8[] = [%s]%s\n" p (col (fun (_, _, _, _, _, _, e) -> e)) bk;
     pr "var %sbshown: u8[%d]\nvar %sbval: u8[%d]\nvar %sbmax: u8[%d]\n" p nb p nb p nb);
  let bshown = if nb = 1 then p ^ "bshown" else p ^ "bshown[field]" in
  let bval = if nb = 1 then p ^ "bval" else p ^ "bval[field]" in
  let bmax = if nb = 1 then p ^ "bmax" else p ^ "bmax[field]" in
  (* draw: the paper, the border, the labels, every cell queued, the bars
     drawn whole by their next bar() *)
  pr "proc %sdraw()%s:\n" p bk;
  (match runs with
   | `Runs -> pr "    for i in 0..%sNRUNS: vdp.cmd.fill(0, %spy[i], %d, %spn[i], %spc[i], %s)\n" p p width p p page
   | `One c -> pr "    vdp.cmd.fill(0, %s, %d, %s, %s, %s)\n" y width lines c page
   | `None -> ());
  (match get "border" with Some e -> pr "    vdp.cmd.fill(0, %s, %d, 1, %s, %s)\n" y width (src_of e) page | None -> ());
  let labels = match get "labels" with
    | Some { e = List l; _ } -> List.map (fun (e : expr) -> match e.e with
        | List [ x; { e = Str s; _ } ] -> src_of x, s, dy
        | List [ x; { e = Str s; _ }; ld ] -> src_of x, s, src_of ld
        | _ -> err line "BitmapHud(labels [[x, \"TEXT\"] or [x, \"TEXT\", dy], …])") l
    | Some _ -> err line "BitmapHud(labels [[x, \"TEXT\"], …])"
    | None -> [] in
  if labels <> [] then begin
    pr "    vdp.cmd.wait()\n";
    List.iter (fun (x, s, ld) ->
        (match runs with
         | `One c -> pr "    vdp.cmd.fill(%s, %s + %s, %d, 8, %s, %s)\n    vdp.cmd.wait()\n" x y ld (8 * String.length s) c page
         | _ -> ());
        pr "    vdp.print(%s, %s + %s, %S, %s, %s)\n" x y ld s ink page) labels
  end;
  if nd > 0 then pr "    for k in 0..%sND: %sshown[k] = 255\n    %spos = 0\n    %shi = %sND - 1\n" p p p p p;
  if nb = 1 then pr "    %sbshown = 255\n" p
  else if nb > 1 then pr "    for k in 0..%sNB: %sbshown[k] = 255\n" p p;
  pr "    pass\n";
  let replace pairs t =
    List.fold_left (fun t (pat, by) ->
        let bf = Buffer.create (String.length t) and k = String.length pat and i = ref 0 in
        while !i < String.length t do
          if !i + k <= String.length t && String.sub t !i k = pat then (Buffer.add_string bf by; i := !i + k)
          else (Buffer.add_char bf t.[!i]; incr i)
        done;
        Buffer.contents bf) t pairs in
  let fill t = replace [ "$BK", bk; "$DY0", dy0; "$CYK", (if one_cy then p ^ "CY" else p ^ "cy[k]");
                         "$CH", string_of_int ch; "$DPAGE", dpage; "$PAGE", page; "@", p ] t in
  if nd > 0 then Buffer.add_string b (fill {|proc @cells(cap: u8)$BK:
    # at most cap cells whose want is not what they show (HMMM from the sheet)
    let k: u8 = @pos
    if k >= @ND: return
    let e: u8 = @hi
    let n: u8 = 0
    while k <= e:
        let c: u8 = @want[k]
        if @shown[k] != c:
            if n == cap:
                @pos = k
                return
            @shown[k] = c
            vdp.cmd.copy(c * 8, $DY0, @cx[k], $CYK, 8, $CH, $DPAGE, $PAGE)
            n += 1
        k += 1
    @pos = @ND
    @hi = 0
proc @update()$BK:
    @cells(@MAXC)
proc @flush()$BK:
    @cells(255)
proc @num(field: u8, value: u16, zeros: u8 = 0)$BK:
    # value in decimal into the field's cells (its last 5 digits), then
    # zeros fixed 0s (a score kept in tens)
    if @nok[field] != 0 and @nval[field] == value: return
    @nok[field] = 1
    @nval[field] = value
    let f: u8 = @first[field]
    let k: u8 = @last[field]
    let v: u16 = value
    for i in 0..5:
        let d: u8 = 0
        while v >= @P10[i]:
            v -= @P10[i]
            d += 1
        @buf[i] = d
    let c: u8 = k
    let z: u8 = zeros
    let left: u8 = 5
    loop:
        if z > 0:
            @want[c] = 0
            z -= 1
        elif left > 0:
            left -= 1
            @want[c] = @buf[left]
        else: @want[c] = 0
        if c == f: break
        c -= 1
    if f < @pos: @pos = f
    if k > @hi: @hi = k
proc @add(field: u8, points: u8, place: u8 = 0)$BK:
    # points added at decimal place `place` of the field's digits, carrying
    # to the left; past the first digit the field all nines
    @nok[field] = 0
    let f: u8 = @first[field]
    let k: u8 = @last[field]
    if place > k - f: return
    k -= place
    let c: u8 = points
    let hh: u8 = 0
    while c >= 100:
        c -= 100
        hh += 1
    let t: u8 = 0
    while c >= 10:
        c -= 10
        t += 1
    loop:
        let v: u8 = @want[k] + c
        c = t
        t = hh
        hh = 0
        if v >= 10:
            v -= 10
            c += 1
        @want[k] = v
        if c == 0 and t == 0: break
        if k == f:
            k = @last[field]
            loop:
                @want[k] = 9
                if k == f: break
                k -= 1
            break
        k -= 1
    if f < @pos: @pos = f
    k = @last[field]
    if k > @hi: @hi = k
proc @icons(field: u8, n: u8, icon: u8, blank: u8)$BK:
    # the field's cells: n copies of sheet cell icon, then blank
    @nok[field] = 0
    let k: u8 = @first[field]
    if k < @pos: @pos = k
    let e: u8 = @last[field]
    if e > @hi: @hi = e
    let i: u8 = 0
    loop:
        if i < n: @want[k] = icon
        else: @want[k] = blank
        if k == e: break
        k += 1
        i += 1
proc @cell(field: u8, k: u8, c: u8)$BK:
    # cell k of the field shows sheet cell c (queued for update)
    @nok[field] = 0
    let i: u8 = @first[field] + k
    @want[i] = c
    if i < @pos: @pos = i
    if i > @hi: @hi = i
|});
  if nb > 0 then begin
    let fb = replace [ "$BX", bar_k "X"; "$BY", bar_k "Y"; "$BW", bar_k "W"; "$BH", bar_k "H";
                       "$BFULL", bar_k "FULL"; "$BEMPTY", bar_k "EMPTY";
                       "$BSHOWN", bshown; "$BVAL", bval; "$BMAX", bmax;
                       "$MASK", (if amask = 0xFF then "" else Printf.sprintf "\n    px &= %d" amask) ] in
    Buffer.add_string b (fill (fb {|proc @bar(field: u8, value: u8, max: u8)$BK:
    # the bar value / max full: only the part that changed filled, now
    if $BSHOWN != 255 and $BVAL == value and $BMAX == max: return
    $BVAL = value
    $BMAX = max
    let px: u8 = $BW
    if value < max: px = u8((u16($BW) * u16(value)) // u16(max))$MASK
    let s: u8 = $BSHOWN
    if px == s: return
    $BSHOWN = px
    if s == 255:
        vdp.cmd.fill($BX, $BY, $BW, $BH, $BEMPTY, $PAGE)
        s = 0
    let c: u8 = $BFULL
    let a: u8 = s
    let n: u8 = px - s
    if px < s:
        c = $BEMPTY
        a = px
        n = s - px
    if n > 0: vdp.cmd.fill($BX + a, $BY, n, $BH, c, $PAGE)
|}));
    (match runs with
     | `Runs -> Buffer.add_string b (fill (fb {|proc @bar_hide(field: u8)$BK:
    # the paper over the bar (its lines' runs); the next bar() draws it whole
    $BSHOWN = 255
    for i in 0..@NRUNS:
        let a: u8 = @py[i]
        let b: u8 = a + @pn[i]
        if a < $BY: a = $BY
        if b > $BY + $BH: b = $BY + $BH
        if a < b: vdp.cmd.fill($BX, a, $BW, b - a, @pc[i], $PAGE)
|}))
     | `One c -> Buffer.add_string b (fill (fb (Printf.sprintf {|proc @bar_hide(field: u8)$BK:
    $BSHOWN = 255
    vdp.cmd.fill($BX, $BY, $BW, $BH, %s, $PAGE)
|} c)))
     | `None -> ())
  end;
  Buffer.contents b

(* HudLayer (LIBRARY L18, msxdsl's HudLayer): a HUD of tile rows, the top
   `rows` and the bottom `bottom` of the 24, each cell's tile kept in a
   shadow so only what changes is written.
     object hud = HudLayer(rows 0, bottom 2, digit0 G_0, blank G_SPACE,
         letters G_A, texts ["READY", "GAME OVER"], bank auto)
   hud.reset(), hud.put(x, y, t), hud.score(x, y, v [, digits]) (1..5),
   hud.lives(x, y, n, tile [, max]), hud.bar(x, y, v, max, tile0, levels)
   (a cell holds 0..levels units, tiles tile0..tile0 + levels),
   hud.say_text(k, x, y [, per_frame]) and hud.say_step() once a frame
   (texts[k], per_frame glyphs a frame, cut at the row's end), hud.saying
   (the glyphs left). A text's letters are letters + 0..25, its digits
   digit0 + 0..9, the rest blank. *)
let hud_layer_text line n opts =
  List.iter (fun (k, _) ->
      if not (List.mem k [ "rows"; "bottom"; "digit0"; "blank"; "letters"; "texts"; "bank" ]) then
        err line "HudLayer(%s …): not an option (rows, bottom, digit0, blank, letters, texts, bank)" k) opts;
  let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
  let src k d = match get k with Some e -> src_of e | None -> d in
  let lit k d = match get k with Some e -> int_of line e | None -> d in
  let top = lit "rows" 2 and bot = lit "bottom" 0 in
  if top < 0 || top > 8 || bot < 0 || bot > 8 || top + bot < 1 || top + bot > 8 then
    err line "HudLayer: rows (the top ones) and bottom 0..8, 1..8 rows in all";
  let bk = match get "bank" with
    | Some { e = Name "auto"; _ } -> " bank auto"
    | Some e -> Printf.sprintf " bank %d" (int_of line e)
    | None -> "" in
  let size = (top + bot) * 32 and bofs = 24 - bot - top in
  let p = "__" ^ n ^ "_" in
  let b = Buffer.create 4096 in
  let pr fmt = Printf.bprintf b fmt in
  pr "const %sTOP = %d\nconst %sBOT = %d\nconst %sBOFS = %d\nconst %sSIZE = %d\n" p top p bot p bofs p size;
  pr "const %sD0 = %s\nconst %sBLANK = %s\nconst %sLETTERS = %s\n" p (src "digit0" "48") p (src "blank" "32") p (src "letters" "65");
  pr "var %sshadow: u8[%d]\nvar %slast: u16[%d]\nvar %sbuf: u8[5]\nvar %ssaying: u8 = 0\nvar %ssay_p: u16 = 0\nvar %ssay_s: u8 = 0\nvar %ssay_v: u16 = 0\nvar %ssay_pf: u8 = 4\n"
    p size p size p p p p p p;
  (* the shadow cell of (x, y) *)
  let cell = if bot = 0 then "y * 32 + x" else if top = 0 then "(y - @BOFS) * 32 + x"
    else "(y if y < @TOP else y - @BOFS) * 32 + x" in
  let texts = match get "texts" with
    | Some { e = List l; _ } -> List.map (fun (e : expr) -> match e.e with Str s -> s | _ -> err line "HudLayer(texts [\"…\", …])") l
    | Some _ -> err line "HudLayer(texts [\"…\", …])"
    | None -> [] in
  if List.length texts > 128 then err line "HudLayer: 128 texts at most";
  if texts <> [] then begin
    (* the texts as tiles, at build time *)
    pr "fn %sglyph(c: int) -> int:\n    if c >= 97 and c <= 122: c -= 32\n    if c >= 65 and c <= 90: return %sLETTERS + c - 65\n    if c >= 48 and c <= 57: return %sD0 + c - 48\n    return %sBLANK\n" p p p p;
    let ts = String.concat ", " (List.map (Printf.sprintf "%S") texts) in
    pr "const %sTEXTS = [%s]\n" p ts;
    pr "const %stxt: rom u8[] = [%sglyph(c) for c in %sTEXTS[0]]" p p p;
    List.iteri (fun i _ -> if i > 0 then pr " + [%sglyph(c) for c in %sTEXTS[%d]]" p p i) texts;
    pr "%s\n" bk;
    let offs = List.rev (snd (List.fold_left (fun (o, acc) t -> o + String.length t, o :: acc) (0, []) texts)) in
    pr "const %stoff: rom u16[] = [%s]%s\n" p (String.concat ", " (List.map string_of_int offs)) bk;
    pr "const %stlen: rom u8[] = [%s]%s\n" p (String.concat ", " (List.map (fun t -> string_of_int (min 255 (String.length t))) texts)) bk
  end;
  let replace pairs t =
    List.fold_left (fun t (pat, by) ->
        let bf = Buffer.create (String.length t) and k = String.length pat and i = ref 0 in
        while !i < String.length t do
          if !i + k <= String.length t && String.sub t !i k = pat then (Buffer.add_string bf by; i := !i + k)
          else (Buffer.add_char bf t.[!i]; incr i)
        done;
        Buffer.contents bf) t pairs in
  let fill t = replace [ "$CELL", cell; "$BK", bk; "@", p ] t in
  Buffer.add_string b (fill {|proc @reset()$BK:
    # forget what is on screen: the next calls write every tile
    for k in 0..@SIZE: @shadow[k] = 255
proc @put(x: u8, y: u8, t: u8)$BK:
    let i: u8 = $CELL
    if @shadow[i] != t:
        @shadow[i] = t
        tile x, y, t
proc @score(x: u8, y: u8, value: u16, digits: u8 = 5)$BK:
    # value in decimal, its last `digits` digits (1..5), leading zeros
    let i: u8 = $CELL
    if @shadow[i] != 255 and @last[i] == value: return
    @last[i] = value
    # its five digits' tiles into buf: subtract each power of ten while
    # it goes (msxdsl's Hud.score)
    asm:
        ld hl,{value}
        ld de,{&@buf}
        ld bc,-10000
        call .dig
        ld bc,-1000
        call .dig
        ld bc,-100
        call .dig
        ld bc,-10
        call .dig
        ld a,l
        add a,{@D0}
        ld (de),a
        jr .end
        .dig:
        ld a,{@D0 - 1}
        .d1:
        inc a
        add hl,bc
        jr c,.d1
        sbc hl,bc
        ld (de),a
        inc de
        ret
        .end:
    for k in 0..digits: @put(x + k, y, @buf[k + 5 - digits])
proc @lives(x: u8, y: u8, n: u8, t: u8, max: u8 = 5)$BK:
    # n copies of tile t, then blanks up to max cells
    let i: u8 = $CELL
    let v: u16 = (u16(t) << 8) | u16(n)
    if @shadow[i] != 255 and @last[i] == v: return
    @last[i] = v
    for k in 0..max:
        if k < n: @put(x + k, y, t)
        else: @put(x + k, y, @BLANK)
proc @bar(x: u8, y: u8, value: u8, max: u8, tile0: u8, levels: u8)$BK:
    # value units of max, a cell holding 0..levels (tile0 + units)
    let i: u8 = $CELL
    if @shadow[i] != 255 and @last[i] == u16(value): return
    @last[i] = u16(value)
    let k: u8 = 0
    let lo: u8 = 0
    while lo < max:
        if value <= lo: @put(x + k, y, tile0)
        elif value >= lo + levels: @put(x + k, y, tile0 + levels)
        else: @put(x + k, y, tile0 + value - lo)
        lo += levels
        k += 1
|});
  if texts <> [] then Buffer.add_string b (fill {|proc @say_text(k: u8, x: u8, y: u8, per_frame: u8 = 4)$BK:
    # texts[k] at (x, y), per_frame glyphs a say_step, cut at the row's end
    @say_pf = per_frame
    @say_v = u16(y) * 32 + x
    @say_s = $CELL
    @say_p = @toff[k]
    let n: u8 = @tlen[k]
    if n > 32 - x: n = 32 - x
    @saying = n
proc @say_step()$BK:
    # once a frame: up to per_frame glyphs of the text, those not shown
    if @saying == 0: return
    let n: u8 = @saying
    if n > @say_pf: n = @say_pf
    @saying -= n
    for k in 0..n:
        let g: u8 = @txt[@say_p]
        if @shadow[@say_s] != g:
            @shadow[@say_s] = g
            tile u8(@say_v) & 31, u8(@say_v >> 5), g
        @say_s += 1
        @say_v += 1
        @say_p += 1
|});
  Buffer.contents b

let bitmap_scroll_text line n opts =
  let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
  List.iter (fun (k, _) -> if not (List.mem k [ "map"; "cells"; "flags"; "page"; "bottom"; "hud_y"; "hud_page"; "lines"; "bank" ]) then
                err line "BitmapWorld scroll(%s …): not yet" k) opts;
  let str k = match get k with Some { e = Str s; _ } -> Some s | Some _ -> err line "BitmapWorld scroll(%s \"FILE\")" k | None -> None in
  let num k d = match get k with Some e -> int_of line e | None -> d in
  let rows = match str "map" with Some f -> f | None -> err line "BitmapWorld scroll(map \"f.csv\")" in
  let img = match get "cells" with Some { e = Name s; _ } -> s | _ -> err line "BitmapWorld scroll(cells IMG)" in
  let page = num "page" 1 and bottom = num "bottom" 0 and hud_y = num "hud_y" 212 and hud_page = num "hud_page" 0 in
  let lines = num "lines" 212 in
  if bottom = 0 then err line "BitmapWorld scroll: a strip under the view (bottom n) for now";
  if bottom mod 8 <> 0 || bottom < 8 || bottom > 40 then err line "BitmapWorld scroll: bottom %d: 8..40, a multiple of 8" bottom;
  let grid = List.map (fun r -> List.map (fun v -> match int_of_string_opt v with Some k -> k
                                                                                 | None -> err line "%s: %s is not a cell" rows v) r)
      (csv_rows line rows) in
  if List.exists (fun r -> List.length r <> 16) grid then err line "%s: rows of 16 cells" rows;
  let height = List.length grid in
  let data = List.concat grid in
  let flags, names = match str "flags" with
    | Some f ->
      (match csv_rows line f with
       | head :: rs ->
         let ci k = match List.find_index (( = ) k) head with Some i -> i | None -> err line "%s: no column %s" f k in
         let c = ci "cell" and fl = ci "flags" in
         let nmi = List.find_index (( = ) "name") head in
         let fs = List.map (fun r -> int_of_string (List.nth r c), int_of_string (List.nth r fl)) rs in
         Array.to_list (Array.init 256 (fun k -> match List.assoc_opt k fs with Some v -> v | None -> 0)),
         (match nmi with
          | Some i -> List.filter_map (fun r -> let nm = List.nth r i in
                                        if String.for_all (fun ch -> ch = '_' || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) nm
                                        then Some (nm, int_of_string (List.nth r c)) else None) rs
          | None -> [])
       | [] -> err line "%s: no lines" f)
    | None -> List.init 256 (fun _ -> 0), [] in
  let view = lines - bottom in
  let q = view and early = 5 in
  let xb = q - 2 in
  let eb = xb - early in
  (* msxdsl's _pad(68): a djnz loop, nops, or 0s *)
  let pad n =
    let best = ref None in
    (try
       for b = 1 to 39 do
         let r = n - 14 * b - 3 in
         if r < 0 then raise Exit;
         for k8 = 0 to 4 do
           if r - 8 * k8 >= 0 && (r - 8 * k8) mod 5 = 0 then begin
             best := Some (b, (r - 8 * k8) / 5, k8);
             if (r - 8 * k8) / 5 <= 2 then raise Exit
           end
         done
       done
     with Exit -> ());
    match !best with Some x -> x | None -> err line "split padding" in
  let dbb, db5, db8 = pad 68 in
  let b = Buffer.create 32768 in
  let pr fmt = Printf.bprintf b fmt in
  let p = "__" ^ n ^ "_" in
  let ints l = String.concat ", " (List.map string_of_int l) in
  let bk = bank_text line opts in
  pr "const %smap: rom u8[] = [%s]%s\n" p (ints data) bk;
  pr "const %sflg: rom u8[] = [%s]%s\n" p (ints flags) bk;
  List.iter (fun (nm, c) -> pr "const %s%s = %d\n" p nm c) names;
  pr "const %sHEIGHT = %d\nconst %sMAPSIZE = %d\nconst %sVIEW = %d\nconst %sLASTPX = %d\nconst %sPAGE = %d\n"
    p height p (16 * height) p view p (max 0 (16 * height - view)) p page;
  (* the runtime's constants (bwscroll.asm) *)
  List.iter (fun (k, v) -> pr "const __ZBW_%s = %d\n" k v)
    [ "EB", eb; "XB", xb; "R2V", (page lsl 5) lor 0x1F; "R2H", (hud_page lsl 5) lor 0x1F;
      "HUDV", (hud_y - q) land 255; "NPOLL", 4; "DBB", dbb; "DB5", db5; "DB8", db8; "SPLIT", eb + 2 ];
  pr "var %sworld_y: u16 = 0\nvar %sring: u8[256]\n" p p;
  let replace pat by t =
    let bf = Buffer.create (String.length t) and k = String.length pat and i = ref 0 in
    while !i < String.length t do
      if !i + k <= String.length t && String.sub t !i k = pat then (Buffer.add_string bf by; i := !i + k)
      else (Buffer.add_char bf t.[!i]; incr i)
    done;
    Buffer.contents bf in
  let t = {|proc @draw_cell(t: u8, x: u8, y: u8)$BK:
    $IMG.draw(t, x, y, @PAGE)
proc @set_vs(v: u8)$BK:
    asm:
        ld a,{v}
        ld (zbw_vs),a
proc @put_row(r: u16)$BK:
    let o: u8 = (u8(r) & 15) * 16
    let m: u16 = r * 16
    let y: u8 = u8(r) * 16
    let x: u8 = 0
    for c in 0..16:
        let t: u8 = @map[m + c]
        @ring[o + c] = t
        @draw_cell(t, x, y)
        x += 16
proc @scroll_to(y: u16)$BK:
    # map pixel row y at the top: the rows on screen, the one above and the
    # cells of the row below that step(1) would have drawn; R#23, the page
    @world_y = y
    let first: u16 = y >> 4
    if first > 0: first -= 1
    let last: u16 = (y >> 4) + 14
    if last >= @HEIGHT: last = @HEIGHT - 1
    let r: u16 = first
    while r <= last:
        @put_row(r)
        r += 1
    r = (y >> 4) + 15
    if r < @HEIGHT:
        let o: u8 = (u8(r) & 15) * 16
        let m: u16 = r * 16
        let ry: u8 = u8(r) * 16
        let c: u8 = 0
        while c < (u8(y) & 15):
            let t: u8 = @map[m + c]
            @ring[o + c] = t
            @draw_cell(t, c << 4, ry)
            c += 1
    vdp.display_page(@PAGE)
    let v: u8 = u8(y)
    vdp.reg(23, v)
    asm:
        ld a,{v}
        ld (zbw_vs),a
        ld (rv_vscroll),a
        ld a,1
        ld (zbw_active),a
proc @step(dy: i8) -> u8$BK:
    # one pixel along the map (-1 towards row 0): one cell of the row ahead
    let q: u16 = @world_y
    if dy < 0:
        if q == 0: return 0
        q -= 1
        @world_y = q
        @set_vs(u8(q))
        if q < 16: return 1
        q -= 16
    else:
        if q >= @LASTPX: return 0
        @world_y = q + 1
        @set_vs(u8(q) + 1)
        q += 240
        if q >= @MAPSIZE: return 1
    let t: u8 = @map[q]
    let k: u8 = u8(q)
    @ring[k] = t
    @draw_cell(t, k << 4, k & 0xF0)
    return 1
proc @flags_at(px: u8, py: u8) -> u8$BK:
    return @flg[@ring[((u8(@world_y) + py) & 0xF0) + (px >> 4)]]
proc @tile_at(px: u8, py: u8) -> u8$BK:
    return @ring[((u8(@world_y) + py) & 0xF0) + (px >> 4)]
proc @vram_y(py: u8) -> u8$BK:
    return u8(@world_y) + py
proc @refresh(px: u8, py: u8, w: u8, h: u8)$BK:
    # the cells under the screen rectangle drawn again
    let y: u8 = (u8(@world_y) + py) & 0xF0
    let rows: u8 = (((u8(@world_y) + py) & 15) + h + 15) >> 4
    let cols: u8 = ((px & 15) + w + 15) >> 4
    while rows > 0:
        let x: u8 = px & 0xF0
        let k: u8 = cols
        while k > 0:
            @draw_cell(@ring[y + (x >> 4)], x, y)
            x += 16
            k -= 1
        y += 16
        rows -= 1
|} in
  pr "%s" (replace "$BK" bk (replace "$IMG" img (replace "@" p t)));
  Buffer.contents b

(* PixelScroll (the ZX Spectrum 128K, mynos-3rsx.53.4.1): a horizontal
   view scrolled 2 pixels at a time on the hidden screen (runtime/zxpix.asm).
   At build time: the map's 16 x 16 tiles cut into 8 x 8 cells, each
   horizontal pair of neighbouring cells an id (the uniform pairs, the same
   at every phase, first), each pair's image at the phases 0, 2, 4, 6
   ((a << s) | (b >> 8 - s), a line at a time), the images deduplicated;
   the tables put in bank 7 above its screen (0xDB00: a phase's low and high
   pages, then the images from 0xE300) by start *)
let pixel_scroll_text line n opts =
  let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
  List.iter (fun (k, _) -> if not (List.mem k [ "map"; "maps"; "banks"; "tiles"; "rows"; "top"; "colours"; "flags" ]) then
                err line "PixelScroll(%s …): not yet" k) opts;
  let str k = match get k with Some { e = Str s; _ } -> s | _ -> err line "PixelScroll(%s \"FILE\")" k in
  let num k d = match get k with Some e -> int_of line e | None -> d in
  let rel f = if Filename.is_relative f then Filename.concat (Filename.dirname !Syntax.file) f else f in
  let mapfs = match get "map", get "maps" with
    | Some { e = Str f; _ }, None -> [ f ]
    | None, Some { e = List l; _ } -> List.map (function { e = Str f; _ } -> f | _ -> err line "PixelScroll(maps [\"f.csv\", …])") l
    | _ -> err line "PixelScroll(map \"f.csv\") or (maps [\"f.csv\", …] banks [N, …])" in
  let banks = match get "banks" with
    | Some { e = List l; _ } -> Some (List.map (int_of line) l)
    | Some _ -> err line "PixelScroll(banks [N, …]): a bank a map"
    | None -> None in
  (match banks with Some bs when List.length bs <> List.length mapfs -> err line "PixelScroll: %d maps, %d banks" (List.length mapfs) (List.length bs) | _ -> ());
  let tilef = str "tiles" in
  let im = (try Pic.read_png tilef (In_channel.with_open_bin (rel tilef) In_channel.input_all)
            with Sys_error m -> err line "%s" m | Pic.Error m -> err line "%s" m) in
  let per_row = im.Pic.w / 16 in
  (* a pixel is ink when opaque and light (Kenney's 1-bit: white on black or on transparent) *)
  let ink x y =
    let i = y * im.Pic.w + x in
    let c = im.Pic.rgb.(i) in
    im.Pic.alpha.(i) > 128 && ((c lsr 16) land 255) + ((c lsr 8) land 255) + (c land 255) > 384 in
  let read_map mapf =
    let grid = List.map (fun r -> List.map (fun v -> match int_of_string_opt (String.trim v) with Some k -> k
                                                                                    | None -> err line "%s: %s is not a tile" mapf v) r)
        (csv_rows line mapf) in
    if grid = [] then err line "%s: no rows" mapf;
    let tw = List.length (List.hd grid) in
    if List.exists (fun r -> List.length r <> tw) grid then err line "%s: rows of %d tiles" mapf tw;
    List.iter (List.iter (fun t -> if t < 0 || t > 255 || (t / per_row + 1) * 16 > im.Pic.h then err line "%s: no tile %d in %s" mapf t tilef)) grid;
    grid in
  let grids = List.map read_map mapfs in
  let th = List.length (List.hd grids) in
  if List.exists (fun g -> List.length g <> th) grids then err line "PixelScroll: the maps are %d tiles high, all of them" th;
  let view = num "rows" (2 * th) and top = num "top" 0 in
  if view > 2 * th then err line "PixelScroll: rows %d, the maps have %d" view (2 * th);
  if top + view > 24 then err line "PixelScroll: top %d + rows %d past the screen's 24" top view;
  if top mod 2 <> 0 then err line "PixelScroll: top %d: an even row (the tiles' rows of 16 pixels on the screen's)" top;
  let tview = (view + 1) / 2 in
  (* a cell: 8 bytes, of tile t's quarter (qx, qy) *)
  let cell t qx qy =
    let x0 = (t mod per_row) * 16 + qx * 8 and y0 = (t / per_row) * 16 + qy * 8 in
    List.init 8 (fun y -> List.fold_left (fun a x -> (a lsl 1) lor (if ink (x0 + x) (y0 + y) then 1 else 0)) 0 (List.init 8 Fun.id)) in
  let shift a b s = List.map2 (fun x y -> ((x lsl s) lor (y lsr (8 - s))) land 255) a b in
  (* a level: its blob for bank 7 (the phase tables, the pair map from
     0xE300, the images after it), its uniform pairs, its width *)
  let level mapf grid =
    let tw = List.length (List.hd grid) in
    let cols = 2 * tw in
    let g = Array.of_list (List.map Array.of_list grid) in
    let cells = Array.init view (fun r -> Array.init cols (fun c -> cell g.(r / 2).(c / 2) (c mod 2) (r mod 2))) in
    let w = cols - 1 in
    if w < 32 then err line "%s: at least 17 tiles across (the view's 32 columns and one)" mapf;
    let pairs = Hashtbl.create 256 and order = ref [] in
    for r = 0 to view - 1 do
      for c = 0 to w - 1 do
        let k = (cells.(r).(c), cells.(r).(c + 1)) in
        if not (Hashtbl.mem pairs k) then (Hashtbl.add pairs k (); order := k :: !order)
      done
    done;
    let imgs (a, b) = List.map (fun s -> shift a b s) [ 0; 2; 4; 6 ] in
    let uniform k = match imgs k with i0 :: rest -> List.for_all (( = ) i0) rest | [] -> true in
    let ps = List.rev !order in
    let ps = List.filter uniform ps @ List.filter (fun k -> not (uniform k)) ps in
    let nu = List.length (List.filter uniform ps) in
    if List.length ps > 255 then err line "%s: %d pairs of cells; at most 255 (fewer kinds of tiles side by side)" mapf (List.length ps);
    let id = Hashtbl.create 256 in
    List.iteri (fun i k -> Hashtbl.replace id k i) ps;
    let msize = view * w in
    let ibase = 0xE300 + ((msize + 7) land (lnot 7)) in
    let images = Hashtbl.create 512 and ilist = ref [] and ni = ref 0 in
    let img_of i = match Hashtbl.find_opt images i with
      | Some k -> k
      | None -> let k = !ni in Hashtbl.add images i k; ilist := i :: !ilist; incr ni; k in
    let pt = Array.make 2048 0 in
    List.iteri (fun p k ->
        List.iteri (fun ph i ->
            let a = ibase + 8 * img_of i in
            pt.(512 * ph + p) <- a land 255;
            pt.(512 * ph + 256 + p) <- a lsr 8) (imgs k)) ps;
    if ibase + 8 * !ni > 0xFDFC then
      err line "%s: the map (%d bytes) and %d images of 8 bytes pass bank 7's room (0xE300..0xFDFC: fewer kinds of tiles side by side, or a shorter map)" mapf msize !ni;
    let map = List.concat (List.init view (fun r -> List.init w (fun c -> Hashtbl.find id (cells.(r).(c), cells.(r).(c + 1))))) in
    let blob = Array.to_list pt @ map @ List.init (ibase - 0xE300 - msize) (fun _ -> 0) @ List.concat (List.rev !ilist) in
    let tmap = List.concat (List.filteri (fun i _ -> i < tview) grid) in
    (blob, tmap, nu, w, tw, List.length ps, !ni) in
  let levels = List.map2 level mapfs grids in
  let colours = match get "colours" with
    | Some { e = List l; _ } -> List.map (int_of line) l
    | Some _ -> err line "PixelScroll(colours [attribute a row, …])"
    | None -> List.init view (fun _ -> 7) in
  if List.length colours <> view then err line "PixelScroll: colours, one attribute for each of the %d rows" view;
  (* the tiles' flags (flags "f.csv": columns tile, flags; LIBRARY's
     solid 1, ladder 2, hazard 4, pickup 8, platform 16), read by span_v,
     span_h, flags_at on the level's map of tiles *)
  let flags = match get "flags" with
    | Some { e = Str f; _ } ->
      (match csv_rows line f with
       | head :: rs ->
         let ci k = match List.find_index (( = ) k) head with Some i -> i | None -> err line "%s: no column %s" f k in
         let c = ci "tile" and fl = ci "flags" in
         let fs = List.map (fun r -> int_of_string (String.trim (List.nth r c)), int_of_string (String.trim (List.nth r fl))) rs in
         List.init 256 (fun k -> match List.assoc_opt k fs with Some v -> v | None -> 0)
       | [] -> err line "%s: no lines" f)
    | Some _ -> err line "PixelScroll(flags \"f.csv\")"
    | None -> List.init 256 (fun _ -> 0) in
  let b = Buffer.create 65536 in
  let pr fmt = Printf.bprintf b fmt in
  let p = "__" ^ n ^ "_" in
  let ints l = String.concat ", " (List.map string_of_int l) in
  let bk i = match banks with Some bs -> Printf.sprintf " bank %d" (List.nth bs i) | None -> "" in
  List.iteri (fun i (blob, tmap, _, _, _, _, _) ->
      pr "const %sl%d: rom u8[] = [%s]%s\n" p i (ints blob) (bk i);
      pr "const %st%d: rom u8[] = [%s]%s\n" p i (ints tmap) (bk i)) levels;
  let col f = List.map f levels in
  pr "const %sNUS: rom u8[] = [%s]\n" p (ints (col (fun (_, _, nu, _, _, _, _) -> nu)));
  pr "const %sWS: rom u16[] = [%s]\n" p (ints (col (fun (_, _, _, w, _, _, _) -> w)));
  pr "const %sTWS: rom u16[] = [%s]\n" p (ints (col (fun (_, _, _, _, tw, _, _) -> tw)));
  pr "const %sLASTXS: rom u16[] = [%s]\n" p (ints (col (fun (_, _, _, w, _, _, _) -> 8 * (w - 32))));
  pr "const %sPAIRS: rom u8[] = [%s]\n" p (ints (col (fun (_, _, _, _, _, np, _) -> np)));
  pr "const %sIMAGES: rom u16[] = [%s]\n" p (ints (col (fun (_, _, _, _, _, _, ni) -> ni)));
  pr "const %sattr: rom u8[] = [%s]\n" p (ints colours);
  pr "const %sflg: rom u8[] = [%s]\n" p (ints flags);
  (* the tile map in RAM: a row every 256 bytes (tile_at without a
     multiplication) *)
  List.iter (fun (_, _, _, _, tw, _, _) -> if tw > 256 then err line "PixelScroll: maps of at most 256 tiles across") levels;
  let maxt = 256 * (tview - 1) + List.fold_left (fun a (_, _, _, _, tw, _, _) -> max a tw) 0 levels in
  pr "const %sROWS = %d\nconst %sTOP = %d\nconst %sTH = %d\nconst %sLEVELS = %d\n" p view p top p tview p (List.length levels);
  List.iter (fun (k, v) -> pr "const __ZXP_%s = %d\n" k v) [ "ROWS", view; "TOP", top; "PT", 0xDB ];
  pr "var %sx: u16 = 0\nvar %sphase_x: u8 = 0\nvar %slevel: u8 = 0\nvar %slastx: u16 = 0\nvar %stw: u16 = 0\nvar %stmap: u8[%d]\n" p p p p p p maxt;
  (* the level's tables into place: its blob into bank 7, its tile map into RAM *)
  let copies = String.concat "" (List.mapi (fun i (blob, tmap, _, _, _, _, _) ->
      let cp lbl len dst = match banks with
        | Some bs -> Printf.sprintf "            ld a,%d\n            ld hl,far_%s\n            ld de,%s\n            ld bc,%d\n            call zt_bank_copy\n" (List.nth bs i) lbl dst len
        | None -> Printf.sprintf "            ld hl,%s\n            ld de,%s\n            ld bc,%d\n            ldir\n" lbl dst len in
      Printf.sprintf "    %sif __lv == %d:\n        asm:\n%s%s" (if i = 0 then "" else "el") i
        (cp (Printf.sprintf "t_%sl%d" p i) (List.length blob) "0xDB00")
        (let tw = List.length tmap / tview in
         let one = match banks with
           | Some bs -> Printf.sprintf "            ld a,%d\n            ld bc,%d\n            call zt_bank_copy\n" (List.nth bs i) tw
           | None -> Printf.sprintf "            ld bc,%d\n            ldir\n" tw in
         Printf.sprintf "            ld hl,%st_%st%d\n            ld de,{&%stmap}\n            ld b,%d\n            .tr%d:\n            push bc\n            push de\n%s            pop de\n            inc d\n            pop bc\n            djnz .tr%d\n"
           (if banks <> None then "far_" else "") p i p tview i one i)) levels) in
  let replace pat by t =
    let bf = Buffer.create (String.length t) and k = String.length pat and i = ref 0 in
    while !i < String.length t do
      if !i + k <= String.length t && String.sub t !i k = pat then (Buffer.add_string bf by; i := !i + k)
      else (Buffer.add_char bf t.[!i]; incr i)
    done;
    Buffer.contents bf in
  let t = {|proc @scroll_to(__x: u16):
    # the view's left edge at map pixel x (even), drawn at the next flush
    @x = __x & 0xFFFE
    @phase_x = u8(@x) & 7
    let __v: u16 = @x
    asm:
        ld hl,{__v}
        ld (zxp_x),hl
proc @start(__lv: u8, __x: u16):
    # level lv's tables into bank 7 (kept at 0xC000) and its tile map into
    # RAM, the view's rows coloured on both screens, then drawn on each
    ula.draw_to(5)
    @level = __lv
$COPIES    let __nu: u8 = @NUS[__lv]
    let __w: u16 = @WS[__lv]
    @tw = @TWS[__lv]
    @lastx = @LASTXS[__lv]
    asm:
        ld a,{__nu}
        ld (zxp_nu),a
        ld hl,{__w}
        ld (zxp_w),hl
        ld hl,0xE300
        ld (zxp_map),hl
        ld hl,zxp_sh5
        ld de,zxp_sh5 + 1
        ld bc,1023
        ld (hl),255
        ldir
        ld hl,zxp_last5
        ld de,zxp_last5 + 1
        ld bc,5
        ld (hl),255
        ldir
        ld hl,zs_rects
        ld (zs_rp),hl
        xor a
        ld (zs_nrect),a
        ld (zxp_post),a
    let __r: u8 = 0
    while __r < @ROWS:
        let __a: u8 = @attr[__r]
        let __y: u8 = @TOP + __r
        asm:
            ld a,{__y}
            ld l,a
            ld h,0
            add hl,hl
            add hl,hl
            add hl,hl
            add hl,hl
            add hl,hl
            push hl
            ld de,0x5800
            add hl,de
            ld a,{__a}
            ld b,32
            .a5:
            ld (hl),a
            inc hl
            djnz .a5
            pop hl
            ld de,0xD800
            add hl,de
            ld b,32
            .a7:
            ld (hl),a
            inc hl
            djnz .a7
        __r += 1
    @scroll_to(__x)
    asm:
        ld a,7
        ld (zxp_hid),a
        call zxp_render
        ld a,5
        ld (zxp_hid),a
        call zxp_render
        xor a
        call zx_ula_shadow
        ld a,7
        ld (zxp_hid),a
        ld a,1
        ld (zxp_on),a
proc @stop():
    # no more drawing (a screen between levels): screen 5 shown, drawn on
    asm:
        di
        xor a
        ld (zxp_on),a
        ld (zxp_post),a
        ei
        call zx_ula_shadow
    ula.draw_to(5)
proc @tile_at(__px: u8, __py: u8) -> u8:
    # the tile under a point of the screen (py from the screen's top)
    if __py < @TOP * 8: return 0
    let __my: u8 = __py - @TOP * 8
    if __my >= @TH * 16: return 0
    let __wx: u16 = @x + __px
    let __c: u16 = __wx >> 4
    if __c >= @tw: return 0
    return @tmap[(u16(__my >> 4) << 8) + __c]
proc @flags_at(__px: u8, __py: u8) -> u8:
    return @flg[@tile_at(__px, __py)]
proc @span_v(__px: u8, __top: u8, __bottom: u8) -> u8:
    # the flags of the tiles on a column of the screen, from line top to bottom
    let __f: u8 = @flags_at(__px, __bottom)
    let __y: u8 = __top
    while __y < __bottom:
        __f |= @flags_at(__px, __y)
        if __y > 239: return __f
        __y += 16
    return __f
proc @span_h(__left: u8, __right: u8, __py: u8) -> u8:
    # the flags of the tiles on a line of the screen, from column left to right
    let __f: u8 = @flags_at(__right, __py)
    let __x: u8 = __left
    while __x < __right:
        __f |= @flags_at(__x, __py)
        if __x > 239: return __f
        __x += 16
    return __f
|} in
  pr "%s" (replace "@" p (replace "$COPIES" copies t));
  Buffer.contents b

let aim_text line n opts =
  let get k = List.assoc_opt k opts in
  List.iter (fun (k, _) -> if not (List.mem k [ "dirs"; "speeds"; "cell"; "bank" ]) then err line "Aim(dirs N, speeds [v, …], cell C, bank B): not %s" k) opts;
  (* bank B: the table and the procs in MegaROM bank B (its users' bank) *)
  let bank = bank_text line opts in
  let dirs = match get "dirs" with Some (Some e) -> int_of line e | Some None -> err line "dirs N" | None -> 32 in
  let cell = match get "cell" with Some (Some e) -> int_of line e | Some None -> err line "cell C" | None -> 16 in
  let speeds = match get "speeds" with
    | Some (Some { e = List l; _ }) -> List.map (fun (x : expr) -> match x.e with
        | Int k -> float_of_int k | Fix f -> f | _ -> err line "speeds [v, …]: numbers") l
    | Some (Some { e = Int k; _ }) -> [ float_of_int k ] | Some (Some { e = Fix f; _ }) -> [ f ]
    | Some _ -> err line "speeds [v, …]" | None -> [ 1.0 ] in
  if not (List.mem dirs [ 4; 8; 16; 32; 64 ]) then err line "Aim: dirs 4, 8, 16, 32 or 64";
  if not (List.mem cell [ 4; 8; 16; 32 ]) then err line "Aim: cell 4, 8, 16 or 32";
  if speeds = [] || List.length speeds * dirs > 256 then err line "Aim: 1 to 256 / dirs speeds";
  List.iter (fun v -> if not (v > 0. && v < 128.) then err line "Aim: a speed in 0 .. 128 pixels a frame") speeds;
  let speeds = List.map rv speeds in
  let cols = 512 / cell and rows = 384 / cell in
  let pi = 4.0 *. atan 1.0 in
  (* Python's round (half to even) and %: as msxdsl computes them *)
  let pyround x = let r = Float.round x in if Float.abs (x -. Float.trunc x) = 0.5 then 2. *. Float.round (x /. 2.) else r in
  let table = List.concat (List.init rows (fun dyq -> List.init cols (fun dxq ->
      let a = atan2 (float_of_int (dyq * cell + cell / 2 - 192)) (float_of_int (dxq * cell + cell / 2 - 256)) in
      let d = int_of_float (pyround (a *. float_of_int dirs /. (2. *. pi))) in
      ((d mod dirs) + dirs) mod dirs))) in
  let steps f = List.concat_map (fun v -> List.init dirs (fun d ->
      let x = pyround (v *. f (float_of_int d *. 2. *. pi /. float_of_int dirs) *. 256.) /. 256. in
      Printf.sprintf "%.8f" (if Float.abs x < 1e-12 then 0. else x))) speeds in
  let bits k = let rec go b = if 1 lsl b >= k then b else go (b + 1) in go 0 in
  let sh = bits cell and csh = bits cols in
  Printf.sprintf {|const __%s_table: rom u8[] = [%s]%s
const __%s_vx: rom fix[] = [%s]%s
const __%s_vy: rom fix[] = [%s]%s
const __%s_N = %d
proc __%s_dir(dx: i16, dy: i16) -> u8%s:
    let x: i16 = dx + 256
    let y: i16 = dy + 192
    if x < 0: x = 0
    elif x > 511: x = 511
    if y < 0: y = 0
    elif y > 383: y = 383
    return __%s_table[((u16(y) >> %d) << %d) + (u16(x) >> %d)]
proc __%s_toward(x: u8, y: u8, tx: u8, ty: u8) -> u8%s:
    let yy: u16 = u16(ty) + 192 - y
    if yy > 383:
        if ty < y: yy = 0
        else: yy = 383
    return __%s_table[((yy >> %d) << %d) + ((u16(tx) + 256 - x) >> %d)]
|} n (String.concat ", " (List.map string_of_int table)) bank n (String.concat ", " (steps cos)) bank n (String.concat ", " (steps sin)) bank
    n dirs n bank n sh csh sh n bank n sh csh sh

(* effect E [max N] sprite S [anim [f, …] every n [loop]] [life n] [rise |
   fall every n] (§L22): a pool (4) without collisions or input that
   animates and dies after its last frame, or after life n frames, or
   loops; spawned at x, y (and look, for one without anim) *)
let effect_text line toks =
  let st = { toks; no = line } in
  let n = name st in
  let ws = ref [] in
  while not (at_end st) do
    let k = name st in
    match k with
    | "loop" -> ws := (k, None) :: !ws
    | "rise" | "fall" -> expect_name st "every"; ws := (k, Some (expr st)) :: !ws
    | _ -> ws := (k, Some (expr st)) :: !ws
  done;
  let ws = List.rev !ws in
  List.iter (fun (k, _) -> if not (List.mem k [ "max"; "sprite"; "anim"; "every"; "loop"; "life"; "rise"; "fall" ]) then
                err line "effect %s [max N] sprite S [anim [f, …] every n [loop]] [life n] [rise every n]: not %s" n k) ws;
  let mx = match opt_of ws "max" with Some e -> int_of line e | None -> 4 in
  let spr = match opt_of ws "sprite" with Some { e = Name sp; _ } -> sp | _ -> err line "effect %s … sprite S" n in
  let frames = match opt_of ws "anim" with Some e -> Some (ints_of line e) | None -> None in
  let every = match opt_of ws "every" with Some e -> rt (int_of line e) | None -> 1 in
  let b = Buffer.create 512 in
  let p fmt = Printf.bprintf b fmt in
  (match frames with
   | Some f -> p "const __%s_anim: rom u8[] = [%s]\n" n (String.concat ", " (List.map string_of_int f)) | None -> ());
  p "actor %s max %d sprite %s:\n    x: ufix\n    y: ufix\n    __t: u8\n    update:\n        __t += 1\n" n mx spr;
  (match frames, List.mem_assoc "loop" ws, opt_of ws "life" with
   | _, _, Some l -> p "        if __t == %d: kill\n" (rt (int_of line l))
   | Some f, true, None -> p "        if __t == %d: __t = 0\n" (List.length f * every)
   | Some f, false, None -> p "        if __t == %d: kill\n" (List.length f * every)
   | None, _, None -> err line "effect %s: anim [f, …] every n, or life n" n);
  (match frames with
   | Some f when List.mem_assoc "loop" ws -> p "        look = __%s_anim[(__t // %d) %% %d]\n" n every (List.length f)
   | Some _ -> p "        look = __%s_anim[__t // %d]\n" n every
   | None -> ());
  (match opt_of ws "rise", opt_of ws "fall" with
   | Some e, _ -> p "        if __t %% %d == 0: y = ufix(u8(y) - 1)\n" (rt (int_of line e))
   | _, Some e -> p "        if __t %% %d == 0: y = ufix(u8(y) + 1)\n" (rt (int_of line e))
   | None, None -> ());
  p "        draw\n";
  Buffer.contents b

(* fire A from (x, y) at B speed v [dirs D] [sound S [priority p]] (§L23)
   in an actor's methods: a method __fire_L(fx, fy) of the actor, which
   aims with an Aim of D directions holding speed v (a declared one, or
   __fireD_K made for it) from (x, y) to B's position (corner to corner:
   centre to centre for figures of the same size), and spawns A there
   with that step; the statement becomes its call *)
let fire_rewrite (aims : (string * int * float list) list ref) (newaims : string list ref) (a : actor) =
  let helpers = ref [] in
  let rec tr (l : stmt list) = List.map (fun (st : stmt) ->
      match st.s with
      | Cmd ("fire", [ { e = Name shot; _ }; from; { e = Name b; _ } ], opts) ->
        let line = st.line in
        let fx, fy = match from.e with List [ x; y ] -> x, y | _ -> err line "fire A from (x, y) at B …" in
        List.iter (fun (k, _) -> if not (List.mem k [ "speed"; "dirs"; "sound"; "priority" ]) then
                      err line "fire A from (x, y) at B speed v [dirs D] [sound S [priority p]]: not %s" k) opts;
        let speed = match opt_of opts "speed" with
          | Some { e = Fix f; _ } -> f | Some { e = Int n; _ } -> float_of_int n | _ -> err line "fire … speed v" in
        let dirs = match opt_of opts "dirs" with Some e -> int_of line e | None -> 32 in
        let aim, k = match List.find_map (fun (n, d, sp) ->
            if d <> dirs then None
            else Option.map (fun k -> n, k) (List.find_index (fun v -> Float.abs (v -. speed) < 1e-9) sp)) !aims with
          | Some x -> x
          | None ->
            let n = Printf.sprintf "__fire%d_%d" dirs (List.length !newaims) in
            aims := (n, dirs, [ speed ]) :: !aims;
            newaims := Printf.sprintf "object %s = Aim(dirs %d, speeds [%g])\n" n dirs speed :: !newaims;
            n, 0 in
        let snd = match opt_of opts "sound" with
          | Some { e = Name n; _ } -> Some n
          | Some { e = Field ({ e = Name b; _ }, m); _ } -> Some (b ^ "." ^ m)
          | Some _ -> err line "fire … sound S" | None -> None in
        let pri = match opt_of opts "priority" with Some e -> Printf.sprintf " priority %d" (int_of line e) | None -> "" in
        let h = Printf.sprintf "__fire_%d" line in
        let tb = String.uncapitalize_ascii b in
        helpers := Printf.sprintf {|    proc %s(fx: ufix, fy: ufix):
        let __d: u8 = %s.toward(u8(fx), u8(fy), u8(%s.x), u8(%s.y)) + %d
        if spawn %s(x = fx, y = fy, vx = %s.vx[__d], vy = %s.vy[__d]) >= 0:
%s            pass
|} h aim tb tb (k * dirs) shot aim aim (match snd with Some n -> Printf.sprintf "            sound %s%s\n" n pri | None -> "")
                    :: !helpers;
        { st with s = Expr { e = Call ({ e = Name h; at = line }, [ Pos fx; Pos fy ]); at = line } }
      | If (arms, els) -> { st with s = If (List.map (fun (c, b) -> c, tr b) arms, tr els) }
      | While (c, b) -> { st with s = While (c, tr b) }
      | Loop b -> { st with s = Loop (tr b) }
      | Repeat (n, b) -> { st with s = Repeat (n, tr b) }
      | For (v, it, b) -> { st with s = For (v, it, tr b) }
      | _ -> st) l in
  let methods = List.map (fun (m : proc) -> { m with body = tr m.body }) a.methods in
  if !helpers = [] then a
  else match parse_text ("actor __f:\n" ^ String.concat "" (List.rev !helpers)) with
    | [ { d = Actor f; _ } ] -> { a with methods = methods @ f.methods }
    | _ -> assert false

(* formation F of A grid (c, r) step (gx, gy) (LIBRARY L23): a grid of
   A's slots (row by row: slot row * c + col) that marches together.
     each FIELD = E, …          the members' fields at the start (row, col)
     march d down e within a..b every slow..fast
     emits B[(…)] chance 1 in N | every E [from (dx, dy)] [while C]
     on step: …   on empty: …
   F.start(x, y) spawns the grid (its corner at x, y) and starts it;
   F.stop() stops it (a scene's start too); F.count, F.left, F.right,
   F.top, F.bottom: its live members', counted each frame. A step: every
   period[count] frames (slow with all, fast with one) the members move d
   pixels sideways, or e down when one would leave a..b (then the other
   way), a row a frame from the bottom one; each member's phase flips as
   it moves (its frame: draw frame kind * 2 + phase); on step runs as a
   step starts, on empty when none is left *)
let formation_text decls line (f : actor) =
  let n = f.aname in
  let usage = Printf.sprintf "formation %s of A grid (cols, rows) step (dx, dy)" n in
  let a = match opt_of f.aopts "of" with Some { e = Name a; _ } -> a | _ -> err line "%s" usage in
  let pair k = match opt_of f.aopts k with
    | Some e -> (match ints_of line e with [ x; y ] -> x, y | _ -> err line "%s" usage)
    | None -> err line "%s" usage in
  List.iter (fun (k, _) -> if not (List.mem k [ "__formation"; "of"; "grid"; "step" ]) then err line "%s: not %s" usage k) f.aopts;
  let cols, rows = pair "grid" and gx, gy = pair "step" in
  let nm = cols * rows in
  if cols < 1 || rows < 1 || nm > 255 then err line "formation … grid (cols, rows): 1 to 255 members";
  let member = List.find_map (fun d -> match d.d with Actor x when x.aname = a && not (List.mem_assoc "__formation" x.aopts) -> Some x | _ -> None) decls in
  let member = match member with Some m -> m | None -> err line "formation %s of %s: not an actor" n a in
  (match member.amax with
   | Some m when m >= nm -> ()
   | _ -> err line "formation %s: %s needs max %d at least (its grid)" n a nm);
  let fty v = match List.find_opt (fun (x, _, _) -> x = v) member.fields with Some (_, TyName t, _) -> t | _ -> "ufix" in
  let by v d = if fty v = "ufix" then Printf.sprintf "ufix(%d)" d else string_of_int d in
  List.iter (fun (m : proc) -> if not (List.mem m.name [ "on_step"; "on_empty" ]) then
                err line "formation %s: on step: and on empty: (not %s)" n m.name) f.methods;
  let each = String.concat "" (List.filter_map (fun (k, t, _) -> if k = "each" then Some (", " ^ toks_src t) else None) f.alines) in
  let march = match List.filter (fun (k, _, _) -> k = "march") f.alines with
    | [ (_, t, l) ] -> t, l
    | [] -> err line "formation %s: a march d down e within a..b every slow..fast line" n
    | _ :: (_, _, l) :: _ -> err l "a second march line" in
  let dx, dy, lo, hi, slow, fast =
    let t, l = march in
    let st = { toks = t; no = l } in
    let mu = "march d down e within a..b every slow..fast" in
    let num () = int_of l (expr st) in
    let dx = num () in
    expect_name st "down"; let dy = num () in
    expect_name st "within";
    let lo, hi = match (range st).e with
      | Range (a, b, incl) -> int_of l a, (if incl then int_of l b else int_of l b - 1)
      | _ -> err l "%s" mu in
    expect_name st "every";
    let slow, fast = match (range st).e with
      | Range (a, b, _) -> rt (int_of l a), rt (int_of l b)
      | _ -> err l "%s" mu in
    finish st;
    if dx < 1 || dx > 127 || dy < 0 || dy > 255 then err l "march d down e: d 1 to 127, e 0 to 255";
    if lo < 0 || hi > 255 || lo >= hi then err l "march … within a..b: 0 <= a < b <= 255";
    if slow < 1 || fast < 1 || slow > 255 || fast > slow then err l "march … every slow..fast: 1 <= fast <= slow <= 255";
    dx, dy, lo, hi, slow, fast in
  let emits = List.filter_map (fun (k, t, l) -> if k = "emits" then Some (emit_clause (t, l)) else None) f.alines in
  let period = List.init (nm + 1) (fun k -> if k = 0 then fast else fast + (slow - fast) * (k - 1) / max 1 (nm - 1)) in
  let b = Buffer.create 4096 in
  let p fmt = Printf.bprintf b fmt in
  let v x = Printf.sprintf "__%s_%s" n x in
  List.iter (fun (x, t, i) -> p "var %s: %s = %s\n" (v x) t i)
    [ "on", "u8", "0"; "count", "u8", "0"; "left", "u8", "0"; "right", "u8", "0"; "top", "u8", "0"; "bottom", "u8", "0";
      "rightward", "u8", "1"; "down", "u8", "0"; "t", "u8", "0"; "row", "u8", string_of_int rows ];
  List.iteri (fun i em -> match em.em_every with
      | Some (_, ph) -> p "var %s: u8 = %d\n" (v (Printf.sprintf "em%d" i)) ph | None -> ()) emits;
  p "const %s: rom u8[] = [%s]\n" (v "period") (String.concat ", " (List.map string_of_int period));
  p "proc %s(x: u8, y: u8):\n    clear %s\n    for row in 0..%d:\n        for col in 0..%d:\n" (v "start") a rows cols;
  p "            spawn %s(x = x + col * %d, y = y + row * %d, phase = 0%s)\n" a gx gy each;
  (* a member drawn with cells: the formation draws it, a row a frame as
     it appears (down 2), then as it moves *)
  let draws = List.mem_assoc "cells" member.aopts in
  p "    %s = 1\n    %s = 1\n    %s = %d\n    %s = 0\n    %s = %d\n    %s = %d\n" (v "on") (v "rightward") (v "down") (if draws then 2 else 0)
    (v "t") (v "row") (if draws then 0 else rows) (v "count") nm;
  p "    %s()\n" (v "scan_");
  p "proc %s():\n    %s = 0\n" (v "stop") (v "on");
  if member.amax = Some nm then p "proc %s():\n    %s = %s.count\n" (v "count_") (v "count") a
  else p "proc %s():\n    %s = 0\n    for __k in 0..%d:\n        if %s[__k].alive: %s += 1\n" (v "count_") (v "count") nm a (v "count");
  p {|proc %s():
    %s = 255
    %s = 0
    %s = 255
    %s = 0
    for __k in 0..%d:
        if %s[__k].alive:
            let __x: u8 = u8(%s[__k].x)
            let __y: u8 = u8(%s[__k].y)
            if __x < %s: %s = __x
            if __x > %s: %s = __x
            if __y < %s: %s = __y
            if __y > %s: %s = __y
|} (v "scan_") (v "left") (v "right") (v "top") (v "bottom") nm a a a
    (v "left") (v "left") (v "right") (v "right") (v "top") (v "top") (v "bottom") (v "bottom");
  p {|proc %s(r: u8):
    let __k0: u8 = r * %d
    for __i in 0..%d:
        let __c: u8 = __i
        if %s != 0 and %s == 0: __c = %d - __i
        let __k: u8 = __k0 + __c
        if %s[__k].alive:
            if %s != 2:
                if %s != 0: %s[__k].y += %s
                elif %s != 0: %s[__k].x += %s
                else: %s[__k].x -= %s
                %s[__k].phase ^= 1
%s|} (v "move_row_") cols cols (v "rightward") (v "down") (cols - 1) a (v "down") (v "down") a (by "y" dy) (v "rightward") a (by "x" dx) a (by "x" dx) a
    (if draws then Printf.sprintf "            %s[__k].cells_()\n" a else "");
  let has m = List.exists (fun (x : proc) -> x.name = m) f.methods in
  p {|proc %s():
    if %s == 0: return
%s
        %s = 0
%s        return
    if %s < %d:
        %s(%d - %s)
        %s += 1
    else:
        %s += 1
        if %s >= %s[%s]:
            %s = 0
            %s = 0
            %s()
            %s()
            if %s != 0:
                if u16(%s) + %d > %d:
                    %s = 1
                    %s = 0
            elif %s < %d:
                %s = 1
                %s = 1
            %s = 0
%s|} (v "frame") (v "on")
    (* none left: A.count == 0 stops at the first live slot *)
    (if member.amax = Some nm then Printf.sprintf "    if %s.count == 0:\n        %s = 0" a (v "count")
     else Printf.sprintf "    %s()\n    if %s == 0:" (v "count_") (v "count"))
    (v "on") (if has "on_empty" then Printf.sprintf "        %s()\n" (v "on_empty") else "")
    (v "row") rows (v "move_row_") (rows - 1) (v "row") (v "row")
    (v "t") (v "t") (v "period") (v "count") (v "t") (v "down") (v "count_") (v "scan_") (v "rightward") (v "right") dx hi (v "down") (v "rightward")
    (v "left") (lo + dx) (v "down") (v "rightward") (v "row")
    (if has "on_step" then Printf.sprintf "            %s()\n" (v "on_step") else "");
  (* emits from a member chosen at random (none if that one is dead) *)
  List.iteri (fun i em ->
      let pick = Printf.sprintf "let __k: u8 = rand(%d)\nif %s[__k].alive: %s" nm a
          (emit_spawn em (Printf.sprintf "u8(%s[__k].x)" a) (Printf.sprintf "u8(%s[__k].y)" a)) in
      let body = match em.em_every, em.em_chance with
        | Some (e, _), _ -> Printf.sprintf "%s -= 1\nif %s == 0:\n    %s = %d\n%s" (v (Printf.sprintf "em%d" i)) (v (Printf.sprintf "em%d" i))
                              (v (Printf.sprintf "em%d" i)) e (String.concat "\n" (List.map (fun l -> "    " ^ l) (String.split_on_char '\n' pick)))
        | None, Some c -> Printf.sprintf "if %s:\n%s" (chance_text c) (String.concat "\n" (List.map (fun l -> "    " ^ l) (String.split_on_char '\n' pick)))
        | None, None -> assert false in
      let body = match em.em_while with
        | Some c -> Printf.sprintf "if %s:\n%s" c (String.concat "\n" (List.map (fun l -> "    " ^ l) (String.split_on_char '\n' body)))
        | None -> body in
      p "%s\n" (String.concat "\n" (List.map (fun l -> "    " ^ l) (String.split_on_char '\n' body)))) emits;
  let procs = List.map (fun (m : proc) -> { d = Proc { m with name = v m.name }; dline = line }) f.methods in
  enter_procs := !enter_procs @ [ v "stop" ];
  frame_procs := !frame_procs @ [ v "frame" ];
  parse_text (Buffer.contents b) @ procs

(* a road's course (LIBRARY L8): R.push(v) moves the road on by v
   pixels (the fractions carried; on the cells a step of the fill each
   8 / calls pixels, calls the fill's frames for a row), R.pushed the
   pixels the scenery came down this frame (the actors that scroll with
   R moved by them), R.row_at(y) the course row under screen line y and
   R.row_y(t) the screen line of course row t's top (course row t is map
   row length - 1 - t: 0 the map's bottom, where the road starts) *)
let road_text ?(ons = []) ?(shown = false) decls hw line n opts =
  let num k d = match opt_of opts k with Some e -> int_of line e | None -> d in
  (* a road's length, or a map scroller's rows (its member length) *)
  let len = match opt_of opts "length" with Some e -> src_of e | None -> n ^ ".length" in
  let top = num "top" 1 and bottom = num "bottom" 0 in
  let rows = num "rows" (24 - top - bottom) and chunk = num "chunk" 92 in
  let calls = (32 * rows + chunk - 1) / chunk in
  let v x = Printf.sprintf "__%s_%s" n x in
  let carried = List.filter_map (fun d -> match d.d with
      | Actor a when (match opt_of a.aopts "scrolls" with Some { e = Name r; _ } -> r = n | _ -> false) ->
        let fy = match List.find_opt (fun (f, _, _) -> f = "y") a.fields with Some (_, TyName t, _) -> t | _ -> "ufix" in
        Some (a.aname, (match a.amax with Some m -> m | None -> 1), fy)
      | _ -> None) decls in
  let carry = String.concat "" (List.map (fun (a, mx, fy) ->
      Printf.sprintf "        for __k in 0..%d:\n            if %s[__k].alive: %s[__k].y += %s\n" mx a a
        (if fy = "ufix" then Printf.sprintf "ufix(%s)" (v "pushed") else v "pushed")) carried) in
  let b = Buffer.create 1024 in
  let p fmt = Printf.bprintf b fmt in
  p "var %s: fix = 0\nvar %s: u8 = 0\n" (v "acc") (v "pushed");
  (* the view's world line: a road's the next frame's (its push carries
     its actors as the step completes), a map scroller's the one shown
     (the actors that scroll with it move as it is shown) *)
  p "proc %s() -> u16:\n    return %s\n" (v "wy")
    (if hw then n ^ ".world_y" else if shown then n ^ ".shown_top() * 8" else n ^ ".atop * 8");
  p "proc %s(y: u8) -> u16:\n    return (%s) - 1 - ((%s() + u16(y) - %d) >> 3)\n" (v "row_at") len (v "wy") (8 * top);
  p "proc %s(t: u16) -> u8:\n    return u8(((%s) - 1 - t) * 8 - %s()) + %d\n" (v "row_y") len (v "wy") (8 * top);
  (* R.at(): the course row at the view's first line (what comes in) *)
  p "proc %s() -> u16:\n    return %s(%d)\n" (v "at") (v "row_at") (8 * top);
  (* R.fill(x, n, t): n cells of the row buf from x set to tile t, in
     make_row (msxdsl's road.fill: an LDIR, not a loop of the game's) *)
  (match opt_of opts "buf" with
   | Some { e = Name buf; _ } ->
     p {|proc %s(x: u8, n: u8, t: u8):
    asm:
        ld a,{n}
        or a
        jr z,.done
        ld c,a
        ld b,0
        ld hl,{&%s}
        ld a,{x}
        add a,l
        ld l,a
        adc a,h
        sub l
        ld h,a
        ld a,{t}
        ld (hl),a
        dec c
        jr z,.done
        ld d,h
        ld e,l
        inc de
        ldir
        .done:
|} (v "fill") buf
   | _ -> ());
  p "proc %s(s: fix) -> u8:\n    %s = 0\n    %s += s\n" (v "push") (v "pushed") (v "acc");
  (* the waves on this road: they run once it is pushed *)
  List.iter (fun o -> p "    %s = 1\n" o) ons;
  if hw then
    p {|    let __n: u8 = u8(int(%s))
    if __n != 0:
        %s -= fix(__n)
        if %s.step(-i8(__n)) != 0: %s = __n
|} (v "acc") (v "acc") n (v "pushed")
  else begin
    let px = 8.0 /. float_of_int calls in
    p {|    let __r: u8 = 0
    if %s >= %.6f:
        %s -= %.6f
        if %s > %.6f: %s = %.6f
        __r = %s.step(-1)
    else: __r = %s.step(0)
    if __r == 1: %s = 8
|} (v "acc") px (v "acc") px (v "acc") px (v "acc") px n n (v "pushed")
  end;
  if carry <> "" then p "    if %s != 0:\n%s" (v "pushed") carry;
  p "    return %s\n" (v "pushed");
  parse_text (Buffer.contents b)

(* waves T on R: (LIBRARY L23) T a build-time table of records (a
   const, or csv "f.csv") with row (a course row: 0 the road's start) and
   kind (a name); each line KIND -> STATEMENT runs, one record a frame,
   when the record's row comes in at the top of R's view, its fields as
   .f and .y the row's screen line (its top); the kinds without a line are
   left out; a scene's start sets the cursor back to the first, and it
   moves while R is pushed *)
let waves_text decls k line toks (lines : (tok list * int) list) =
  let usage = "waves TABLE on R [at Y] [squads N]: then KIND -> STATEMENT [every G count N] lines" in
  (* squads N: at most N squads at once (4), a record whose line is a
     squad's waits for a free one *)
  let toks, squads = match List.rev toks with
    | TInt n :: TName "squads" :: r -> if n < 1 || n > 8 then err line "squads 1 to 8" else List.rev r, n
    | _ -> toks, 4 in
  (* at Y: when the row reaches screen line Y (the car's line), not as it
     comes in at the view's top *)
  let toks, at = match toks with
    | [ a; b; c; TName "at"; TInt y ] -> [ a; b; c ], Some y
    | _ -> toks, None in
  let src = match List.nth_opt !files (line / line_span) with Some f -> f | None -> !file in
  let tbl, road, csv = match toks with
    | [ TName t; TName "on"; TName r ] -> t, r, None
    | [ TStr f; TName "on"; TName r ] ->
      (* the file beside the game's file that declares the waves (the
         library's text is read as "<library>") *)
      let f = if Filename.is_relative f then Filename.concat (Filename.dirname src) f else f in
      Printf.sprintf "csv %S" f, r, Some f
    | _ -> err line "%s" usage in
  (* the records' key: row (a course row, 0 the map's bottom: when it comes
     in at the top) or at (the tiles travelled, the scroller's progress:
     msxdsl's shooter waves) *)
  let fields_of_csv f =
    match In_channel.with_open_bin f In_channel.input_lines
          |> List.find_opt (fun l -> String.trim l <> "" && (String.trim l).[0] <> '#') with
    | Some h -> List.map String.trim (String.split_on_char ',' h)
    | None -> []
    | exception Sys_error _ -> [] in
  let fields_of_const t =
    List.find_map (fun d -> match d.d with
        | Const ([ n ], Some (TyArr (TyName r, _)), _) when n = t ->
          List.find_map (fun d -> match d.d with
              | Block ("type", TName r' :: TOp ":" :: rest, _) when r' = r ->
                let rec names acc = function
                  | TName f :: TOp ":" :: r -> names (f :: acc) r
                  | _ :: r -> names acc r
                  | [] -> List.rev acc in
                Some (names [] rest)
              | _ -> None) decls
        | _ -> None) decls |> Option.value ~default:[] in
  let has_at = List.mem "at" (match csv with Some f -> fields_of_csv f | None -> fields_of_const tbl)
               && not (List.mem "row" (match csv with Some f -> fields_of_csv f | None -> fields_of_const tbl)) in
  let key = if has_at then "at" else "row" in
  if has_at && at <> None then err line "waves … at Y: the records' row, not at";
  let w x = Printf.sprintf "__waves%d_%s" k x in
  (* KIND -> STATEMENT [every G count N]: a squad of N, G frames apart *)
  let kinds = List.mapi (fun i (t, l) -> match t with
      | TName kind :: TOp "->" :: (_ :: _ as st) ->
        let rec split acc = function
          | TName "every" :: r ->
            let rec cnt g = function
              | TName "count" :: (_ :: _ as n) -> Some (List.rev g, n)
              | x :: r -> cnt (x :: g) r
              | [] -> None in
            (match cnt [] r with
             | Some (g, n) when g <> [] -> List.rev acc, Some (g, n)
             | _ -> split (TName "every" :: acc) r)
          | x :: r -> split (x :: acc) r
          | [] -> List.rev acc, None in
        let st, sq = split [] st in
        kind, i, st, sq, l
      | _ -> err l "%s" usage) lines in
  let any_squad = List.exists (fun (_, _, _, sq, _) -> sq <> None) kinds in
  (* the fields the lines read (.f), .y, .i, .last aside *)
  let own = [ "y"; "i"; "last" ] in
  (* .f where a value starts (not after a name, ) or ]: view.progress is
     a member, not a field) *)
  let rec fields prev acc = function
    | TOp "." :: TName f :: r when (match prev with Some (TName _ | TOp (")" | "]")) -> false | _ -> true) ->
      fields (Some (TName f)) (if List.mem f own || List.mem f acc then acc else acc @ [ f ]) r
    | x :: r -> fields (Some x) acc r
    | [] -> acc in
  let fs = List.fold_left (fun acc (_, _, st, sq, _) ->
      let acc = fields None acc st in
      match sq with Some (g, n) -> fields None (fields None acc g) n | None -> acc) [] kinds in
  (* .f where a value starts (not after a name, ) or ]): the record's *)
  let rec subst prev = function
    | TOp "." :: TName f :: r when (match prev with Some (TName _ | TOp (")" | "]")) -> false | _ -> true) ->
      let t = match f with
        | "y" -> [ TName "__y" ] | "i" -> [ TName "__i" ] | "last" -> [ TName "__last" ]
        | _ -> [ TName (w f); TOp "["; TName "__k"; TOp "]" ] in
      t @ subst (Some (TOp "]")) r
    | x :: r -> x :: subst (Some x) r
    | [] -> [] in
  let b = Buffer.create 2048 in
  let p fmt = Printf.bprintf b fmt in
  p "const %s = sorted(%s, \"%s\")\n" (w "t") tbl key;
  p "fn %s(k: str) -> int:\n" (w "kind");
  List.iter (fun (kind, i, _, _, _) -> p "    if k == %S: return %d\n" kind (i + 1)) kinds;
  p "    return 0\n";
  p "const %s: rom u16[] = [r.%s for r in %s] + [65535]\n" (w "row") key (w "t");
  p "const %s: rom u8[] = [%s(r.kind) for r in %s] + [0]\n" (w "k") (w "kind") (w "t");
  List.iter (fun f -> p "const %s: rom u16[] = [r.%s for r in %s] + [0]\n" (w f) f (w "t")) fs;
  p "var %s: u16 = 0\nvar %s: u8 = 0\n" (w "i") (w "on");
  if any_squad then
    p "var %s: u8[%d]\nvar %s: u8[%d]\nvar %s: u8[%d]\nvar %s: u8[%d]\nvar %s: u8[%d]\nvar %s: u16[%d]\n"
      (w "sn") squads (w "st") squads (w "sg") squads (w "si") squads (w "sl") squads (w "sk") squads;
  (* on a road the cursor moves once it is pushed; on another scroller
     from the scene's start *)
  let is_road = List.exists (fun d -> match d.d with
      | Object (n, ("Scroller cells" | "Scroller hardware"), m, _) when n = road ->
        List.exists (fun d -> match d.d with Proc pr -> pr.name = m | _ -> false) decls
      | _ -> false) decls in
  p "proc %s():\n    %s = 0\n    %s = %d\n" (w "reset") (w "i") (w "on") (if is_road then 0 else 1);
  if any_squad then p "    for __s in 0..%d: %s[__s] = 0\n" squads (w "sn");
  (* .y (where the record's row is on the screen): only when a line reads
     it (a scroller on axis x has no row_y) *)
  let rec reads_y prev = function
    | TOp "." :: TName "y" :: _ when (match prev with Some (TName _ | TOp (")" | "]")) -> false | _ -> true) -> true
    | x :: r -> reads_y (Some x) r
    | [] -> false in
  let reads_y = reads_y None in
  let uses_y = List.exists (fun (_, _, st, sq, _) ->
      reads_y st || (match sq with Some (g, n) -> reads_y g || reads_y n | None -> false)) kinds in
  let ycalc = if not uses_y then "0"
    else if key = "at" then Printf.sprintf "%s.row_y(%s.at())" road road
    else Printf.sprintf "%s.row_y(%s[__k])" road (w "row") in
  let threshold = match at, key with
    | _, "at" -> road ^ ".progress()"
    | Some y, _ -> Printf.sprintf "%s.row_at(%d)" road y
    | None, _ -> road ^ ".at()" in
  p "proc %s():\n    if %s == 0: return\n" (w "frame") (w "on");
  (* the squads: a spawn each G frames, the first at once (before the
     record due, which may wait for a free squad) *)
  if any_squad then begin
    p "    for __s in 0..%d:\n        if %s[__s] != 0:\n            %s[__s] -= 1\n            if %s[__s] == 0:\n"
      squads (w "sn") (w "st") (w "st");
    p "                %s[__s] = %s[__s]\n                %s[__s] -= 1\n" (w "st") (w "sg") (w "sn");
    p "                let __k: u16 = %s[__s]\n                let __i: u8 = %s[__s]\n                %s[__s] += 1\n"
      (w "sk") (w "si") (w "si");
    p "                let __last: bool = %s[__s] == 0\n" (w "sn");
    if uses_y then p "                let __y: u8 = %s\n" ycalc;
    let first = ref true in
    List.iter (fun (_, i, st, sq, _) -> match sq with
        | Some _ ->
          p "                %s %s[__s] == %d: %s\n" (if !first then "if" else "elif") (w "sl") (i + 1) (toks_src (subst None st));
          first := false
        | None -> ()) kinds
  end;
  (* the record due: its line (a squad's needs a free slot) *)
  p "    if %s[%s] <= %s:\n        let __k: u16 = %s\n" (w "row") (w "i") threshold (w "i");
  if any_squad then begin
    p "        let __f: u8 = 255\n";
    p "        for __s in 0..%d:\n            if %s[__s] == 0: __f = u8(__s)\n" squads (w "sn");
    let sq_ids = List.filter_map (fun (_, i, _, sq, _) -> if sq <> None then Some (i + 1) else None) kinds in
    p "        if __f == 255 and (%s): return\n"
      (String.concat " or " (List.map (fun i -> Printf.sprintf "%s[__k] == %d" (w "k") i) sq_ids))
  end;
  p "        %s += 1\n" (w "i");
  if uses_y then p "        let __y: u8 = %s\n" ycalc;
  List.iteri (fun j (_, i, st, sq, _) ->
      let kw = if j = 0 then "if" else "elif" in
      match sq with
      | None -> p "        %s %s[__k] == %d: %s\n" kw (w "k") (i + 1) (toks_src (subst None st))
      | Some (g, n) ->
        p "        %s %s[__k] == %d:\n" kw (w "k") (i + 1);
        p "            %s[__f] = u8(%s)\n            %s[__f] = u8(%s)\n" (w "sn") (toks_src (subst None n)) (w "sg") (toks_src (subst None g));
        p "            %s[__f] = 1\n            %s[__f] = 0\n            %s[__f] = %d\n            %s[__f] = __k\n"
          (w "st") (w "si") (w "sl") (i + 1) (w "sk")) kinds;
  enter_procs := !enter_procs @ [ w "reset" ];
  frame_procs := !frame_procs @ [ w "frame" ];
  road, w "on", parse_text (Buffer.contents b)

(* a map's spawns on a horizontal scroller (LIBRARY L4): the legend's
   'c': [T] spawn A, each such cell a record (its column's world pixel,
   its row's screen line, A), in column order; once a frame, in the
   scenes (as the waves), every record whose column has come into the
   view the next frame shows is born there (spawn A(x, y): nothing if
   A's pool is full, msxdsl's platformer kit's spawn_due); the scene's
   start back to the first *)
let map_spawns_text decls line n m top =
  let w = match List.find_map (fun d -> match d.d with Map w when w.wname = m -> Some (d, w) | _ -> None) decls with
    | Some (d, w) -> Some (d.dline, w) | None -> None in
  match w with
  | None -> ""
  | Some (_, w) ->
    let spawn_of toks =
      let rec go = function
        | [ TName "spawn"; TName a ] -> Some a
        | _ :: r -> go r
        | [] -> None in
      go toks in
    let legend = List.filter_map (fun (c, toks, _) -> match spawn_of toks with Some a -> Some (Char.chr c, a) | None -> None) w.legend in
    if legend = [] then "" else begin
      if w.wkind <> "txt" then err line "spawn A in a map's legend: a txt map's";
      let src = match List.nth_opt !files (line / line_span) with Some f -> f | None -> !file in
      let path = if Filename.is_relative w.wfile then Filename.concat (Filename.dirname src) w.wfile else w.wfile in
      let rows = (try In_channel.with_open_bin path In_channel.input_all with Sys_error _ -> err line "%s: no such file" path)
                 |> String.split_on_char '\n'
                 |> List.map (fun l -> if String.length l > 0 && l.[String.length l - 1] = '\r' then String.sub l 0 (String.length l - 1) else l)
                 |> List.filter (fun l -> String.trim l <> "") in
      let kinds = List.sort_uniq compare (List.map snd legend) in
      let recs = List.concat (List.mapi (fun r l ->
          List.concat (List.init (String.length l) (fun c -> match List.assoc_opt l.[c] legend with
              | Some a -> [ c * 8, (top + r) * 8, a ]
              | None -> []))) rows)
                 |> List.stable_sort (fun (c, _, _) (c', _, _) -> compare c c') in
      let k a = 1 + Option.get (List.find_index (( = ) a) kinds) in
      let v x = Printf.sprintf "__waves_map_%s_%s" n x in
      let b = Buffer.create 1024 in
      let p fmt = Printf.bprintf b fmt in
      let ints f = String.concat ", " (List.map f recs) in
      p "const %s: rom u16[] = [%s%s65535]\n" (v "c") (ints (fun (c, _, _) -> string_of_int c)) (if recs = [] then "" else ", ");
      p "const %s: rom u8[] = [%s%s0]\n" (v "y") (ints (fun (_, y, _) -> string_of_int y)) (if recs = [] then "" else ", ");
      p "const %s: rom u8[] = [%s%s0]\n" (v "k") (ints (fun (_, _, a) -> string_of_int (k a))) (if recs = [] then "" else ", ");
      p "var %s: u16 = 0\n" (v "i");
      p "proc %s():\n    %s = 0\n" (v "reset") (v "i");
      p "proc %s():\n    let __ax: u16 = %s.ahead_x\n" (v "frame") n;
      p "    while %s[%s] < __ax + 256:\n" (v "c") (v "i");
      p "        let __k: u16 = %s\n        %s += 1\n" (v "i") (v "i");
      p "        if %s[__k] >= __ax:\n" (v "c");
      p "            let __x: u8 = u8(%s[__k] - __ax)\n            let __y: u8 = %s[__k]\n" (v "c") (v "y");
      List.iteri (fun j a ->
          p "            %s %s[__k] == %d: spawn %s(x = __x, y = __y)\n" (if j = 0 then "if" else "elif") (v "k") (k a) a) kinds;
      enter_procs := !enter_procs @ [ v "reset" ];
      frame_procs := !frame_procs @ [ v "frame" ];
      Buffer.contents b
    end

(* rules: score digits 6, lives 3 out Over, counter coins (§L20): the
   variables, per game; hud top: its entries (§L18) *)
let expand ?(target = "msx1") (decls : decl list) =
  (* when T: the declarations of the target built (zx: zx48 and zx128, msx:
     msx1 and msx2) *)
  let matches t = t = target || (t = "zx" && String.starts_with ~prefix:"zx" target)
                  || (t = "msx" && String.starts_with ~prefix:"msx" target) in
  let rec flat ds = List.concat_map (fun d ->
      match d.d with
      | When (ts, yes, no) ->
        (* a name that is no machine (megarom, a typo) is never true: an
           error, not a silent else *)
        List.iter (fun t -> if not (List.mem t [ "msx"; "zx"; "msx1"; "msx2"; "zx48"; "zx128" ]) then
                      err d.dline "when %s: the machines are msx, zx, msx1, msx2, zx48, zx128" t) ts;
        flat (if List.exists matches ts then yes else no)
      | Use _ -> []                               (* zt read its files *)
      | Block ("inline", (TName "sprites" :: m), _) -> [ { d with d = Block ("sprites", m, []) } ]
      | Block ("inline", t, _) -> err d.dline "when …: %s: not yet" (String.concat " " (List.map show t))
      | Block ("music", [ TName "none"; TName "on"; TName t ], _) ->
        (* this machine has no music (a 48K): the songs are left out *)
        if matches t then [ { d with d = Block ("nomusic", [], []) } ] else []
      | Block ("music", _, _) -> err d.dline "music none on TARGET"
      | _ -> [ d ]) ds in
  let decls = flat decls in
  (* object R = Road(make_row, tiles T, length N, buf B, …) (LIBRARY L8):
     the MSX2's hardware scroller (R#23, a pixel a step), the cells
     elsewhere (8 pixels a step, the rows in a RAM ring) *)
  let decls = List.map (fun d -> match d.d with
      | Object (n, "Road", "", (m, None) :: opts) ->
        (* chunk is the cells' (the hardware fills a row as it comes in) *)
        if target = "msx2" then { d with d = Object (n, "Scroller hardware", m, List.remove_assoc "chunk" opts) }
        else if String.starts_with ~prefix:"zx" target then begin
          (* the Spectrum draws a step's rows (the 128K on its second
             screen, ~9 kT a row; the 48K at once, as it moves): at most
             3 rows a frame, beside a game's ~30 kT, so that a frame is
             not overrun; the road then at most 8 px in ⌈rows / 3⌉
             frames (and the swap's) *)
          let num k dv = match opt_of opts k with Some e -> int_of d.dline e | None -> dv in
          let top = num "top" 1 and bottom = num "bottom" 0 in
          let rows = num "rows" (24 - top - bottom) and chunk = num "chunk" 92 in
          let frames = max ((32 * rows + chunk - 1) / chunk) ((rows + 2) / 3) in
          let chunk = (32 * rows + frames - 1) / frames in
          { d with d = Object (n, "Scroller cells", m,
                               ("chunk", Some { e = Int chunk; at = d.dline }) :: List.remove_assoc "chunk" opts) }
        end
        else { d with d = Object (n, "Scroller cells", m, opts) }
      | Object (_, "Road", _, _) -> err d.dline "object R = Road(make_row, tiles T, length N, buf B, …)"
      | _ -> d) decls in
  enter_procs := [];
  frame_procs := [];
  bitmap_rooms := [];
  (* waves T on R: their procedures, and the switch R's push turns on *)
  let waves = List.filter_map (fun d -> match d.d with Block ("waves", t, ls) -> Some (d, t, ls) | _ -> None) decls
              |> List.mapi (fun k (d, t, ls) -> d.dline, waves_text decls k d.dline t ls) in
  (* a formation's members: the field phase (0, 1), flipped at each step *)
  let members = List.filter_map (fun d -> match d.d with
      | Actor f when List.mem_assoc "__formation" f.aopts ->
        (match opt_of f.aopts "of" with Some { e = Name a; _ } -> Some a | _ -> None)
      | _ -> None) decls in
  (* the actors a BitmapWorld's legend spawns once: their spawn's index
     (a world of tiles: check adds it) *)
  bitmap_room_names := List.filter_map (fun d -> match d.d with
      | World w when is_bitmap_rooms decls w -> Some w.wname | _ -> None) decls;
  let onces = List.concat_map (fun d -> match d.d with
      | World w when is_bitmap_rooms decls w ->
        List.filter_map (fun (_, toks, _) ->
            let rec find = function
              | TName "spawn" :: TName a :: r -> if List.mem (TName "once") r then Some a else None
              | _ :: r -> find r | [] -> None in
            find toks) w.legend
      | _ -> []) decls in
  let decls = List.map (fun d -> match d.d with
      | Actor x when List.mem x.aname onces && not (List.exists (fun (f, _, _) -> f = "__once") x.fields) ->
        { d with d = Actor { x with fields = x.fields @ [ "__once", TyName "u8", Some { e = Int 255; at = d.dline } ] } }
      | _ -> d) decls in
  let decls = List.map (fun d -> match d.d with
      | Actor x when List.mem x.aname members && not (List.exists (fun (f, _, _) -> f = "phase") x.fields) ->
        { d with d = Actor { x with fields = x.fields @ [ "phase", TyName "u8", None ] } }
      | _ -> d) decls in
  (* rate 60 (the default) | rate native: the 50 Hz rescaling *)
  let rate = List.filter_map (fun d -> match d.d with Block ("rate", t, _) -> Some (t, d.dline) | _ -> None) decls in
  let native = match rate with
    | [] -> false
    | [ ([ TName "native" ], _) ] -> true
    | [ ([ TInt 60 ], _) ] -> false
    | (_, l) :: _ -> err l "rate 60 or rate native (one line)" in
  rate_scale := String.starts_with ~prefix:"zx" target && not native;
  (* tick every N: the game's logic every N frames (the main loop waits N);
     its times are then the game's own (rate native) *)
  tick := (match List.filter_map (fun d -> match d.d with Block ("tick", t, _) -> Some (t, d.dline) | _ -> None) decls with
      | [] -> 1
      | [ ([ TName "every"; TInt k ], l) ] ->
        if k < 1 || k > 4 then err l "tick every 1 to 4";
        if k > 1 && !rate_scale then err l "tick every %d: with rate native (the times rescaled for it: not yet)" k;
        k
      | (_, l) :: _ -> err l "tick every N (one line)");
  let world = List.find_map (fun d -> match d.d with
      | World w when w.wkind <> "iso" -> Some w.wname
      | Object (n, ("BitmapWorld" | "BitmapScroll"), _, _) -> Some n | _ -> None) decls in
  let pal_files = List.filter_map (fun d -> match d.d with
      | Asset ("palette", n, "pal", f, _) -> Some (n, f) | _ -> None) decls in
  let mirrored = List.filter_map (fun d -> match d.d with
      | Sprite (n, opts, _) when List.mem_assoc "mirror" opts -> Some n | _ -> None) decls in
  let vars = List.filter_map (fun d -> match d.d with Var (n, TyName t, _, _) -> Some (n, t) | _ -> None) decls in
  let rules = List.concat_map (fun d -> match d.d with
      | Block ("rules", [], lines) -> List.concat_map (fun (t, l) -> List.map (fun t -> t, l) (split_semi t)) lines
      | Block ("rules", _, _) -> err d.dline "rules: takes nothing before its ':'"
      | _ -> []) decls in
  let digits = Hashtbl.create 4 in
  let lives = ref None and extra = ref None and safe_d = ref 90 and blink_d = ref 4 in
  let lives_max = ref 255 and out_after = ref 0 in
  let const n v l = { d = Const ([ n ], None, [ { e = v; at = l } ]); dline = l } in
  let new_vars = List.concat_map (fun (t, l) ->
      let var n ty init =
        if List.mem_assoc n vars then []
        else [ { d = Var (n, TyName ty, Some { e = Int init; at = l }, Some "game"); dline = l } ] in
      match t with
      | TName "score" :: rest ->
        (* … best NAME [= V]: the record, per boot (§L20) *)
        let rec cut acc = function
          | TName "best" :: TName b :: TOp "=" :: TInt v :: r -> Some (b, v), List.rev_append acc r
          | TName "best" :: TName b :: r -> Some (b, 0), List.rev_append acc r
          | TName "best" :: _ -> err l "score … best NAME [= V]"
          | t :: r -> cut (t :: acc) r
          | [] -> None, List.rev acc in
        let best, rest = cut [] rest in
        let best_decls = match best with
          | None -> []
          | Some (b, v) ->
            (if List.mem_assoc b vars then [] else [ { d = Var (b, TyName "u16", Some { e = Int v; at = l }, None); dline = l } ])
            @ parse_text (Printf.sprintf "proc __best():\n    if score > %s: %s = score\n" b b) in
        best_decls @ (
        (* score [digits n] [extra life every N [max M] [sound S [priority p]]] *)
        let ws = words l [ "extra"; "life" ] rest in
        List.iter (fun (k, _) -> if not (List.mem k [ "digits"; "extra"; "life"; "every"; "max"; "sound"; "priority" ]) then
                      err l "score [digits n] [extra life every N [max M] [sound S [priority p]]]: %s?" k) ws;
        (match opt_of ws "digits" with Some n -> Hashtbl.replace digits "score" (int_of l n) | None -> ());
        (match List.mem_assoc "extra" ws && List.mem_assoc "life" ws, opt_of ws "every" with
         | true, Some n ->
           let snd = match opt_of ws "sound" with
             | Some { e = Name s; _ } ->
               Printf.sprintf "            sound %s%s\n" s
                 (match opt_of ws "priority" with Some p -> Printf.sprintf " priority %d" (int_of l p) | None -> "")
             | Some _ -> err l "extra life … sound S" | None -> "" in
           extra := Some (int_of l n, (match opt_of ws "max" with Some m -> int_of l m | None -> 9), snd, l)
         | false, None -> ()
         | _ -> err l "score … extra life every N [max M] [sound S]");
        var "score" "u16" 0)
      | TName "lives" :: TInt n :: rest ->
        (* lives n [max m] [out SCENE [after k]] (§L20): u8 per game,
           saturated at m; lose life at 0 does over *)
        let rest = match rest with
          | TName "max" :: TInt m :: r -> lives_max := m; r
          | TName "max" :: _ -> err l "lives N max M"
          | r -> r in
        let out = match rest with
          | [ TName "out"; TName s ] -> Some s
          | [ TName "out"; TName s; TName "after"; TInt k ] -> out_after := k; Some s
          | [] -> None
          | _ -> err l "lives N [max M] [out Scene [after k]]" in
        lives := Some ("lives", out);
        var "lives" "u8" n @ [ const "__max_lives" (Int !lives_max) l ]
        @ (match out with Some o -> [ const "__OUT" (Str o) l; const "__OUT_AFTER" (Int (rt !out_after)) l ] | None -> [])
        @ parse_text "proc __lose_life():\n    if lives > 0:\n        lives -= 1\n        if lives == 0: over\n"
      | TName "counter" :: rest ->
        (* counter a, b, … [max m]: u8 per game, saturated at m (255) *)
        let rec names = function
          | [] -> [], 255
          | TName c :: TOp "," :: r -> let ns, m = names r in c :: ns, m
          | [ TName c ] -> [ c ], 255
          | [ TName c; TName "max"; TInt m ] -> [ c ], m
          | _ -> err l "counter NAME[, NAME …] [max m]" in
        let ns, m = names rest in
        if m < 1 || m > 255 then err l "counter … max 1 to 255";
        List.concat_map (fun c -> var c "u8" 0 @ [ const ("__max_" ^ c) (Int m) l ]) ns
      | [ TName "safe"; TInt n; TName "blink"; TInt b ] | [ TName "blink"; TInt b; TName "safe"; TInt n ] ->
        safe_d := n; blink_d := b; []
      | [ TName "safe"; TInt n ] -> safe_d := n; []
      | _ -> err l "rules: score [digits n] [extra life every N …] [best B], lives N [max M] [out Scene [after k]], counter NAME, …, safe n blink b") rules in
  (* extra life every N (LIBRARY L20): the next score that gives one, per
     game; check calls __extra_life after each score += *)
  let new_vars = new_vars @ match !extra with
    | None -> []
    | Some (n, m, snd, l) ->
      if !lives = None then err l "extra life: the rules need lives N";
      { d = Var ("__life_next", TyName "u16", Some { e = Int n; at = l }, Some "game"); dline = l }
      :: parse_text (Printf.sprintf "proc __extra_life():\n    if score >= __life_next:\n        __life_next += %d\n        if lives < %d:\n            lives += 1\n%s" n (min m !lives_max) snd) in
  (* arena (x0, y0)..(x1, y1) (§L22): its corners, arena.x0 … in the game *)
  let arenas = List.filter_map (fun d -> match d.d with Block ("arena", t, _) -> Some (t, d.dline) | _ -> None) decls in
  let arena = match arenas with
    | [] -> (0, 0, 256, 192)
    | [ (t, l) ] ->
      let st = { toks = t; no = l } in
      (match (range st).e with
       | Range ({ e = List [ a; b ]; _ }, { e = List [ c; d ]; _ }, false) when at_end st ->
         let x0 = int_of l a and y0 = int_of l b and x1 = int_of l c and y1 = int_of l d in
         if not (0 <= x0 && x0 < x1 && x1 <= 256 && 0 <= y0 && y0 < y1 && y1 <= 192) then
           err l "arena (x0, y0)..(x1, y1): inside the screen, 0..256 by 0..192";
         (x0, y0, x1, y1)
       | _ -> err l "arena (x0, y0)..(x1, y1)")
    | _ :: (_, l) :: _ -> err l "a second arena" in
  let arena_consts = if arenas = [] then [] else
      (let x0, y0, x1, y1 = arena in
       parse_text (Printf.sprintf "const __arena_x0 = %d\nconst __arena_y0 = %d\nconst __arena_x1 = %d\nconst __arena_y1 = %d\n" x0 y0 x1 y1)) in
  let fired = List.concat_map (fun d -> match d.d with
      | Actor a -> List.filter_map (fun (k, t, l) -> if k = "fire" then (let s, _, dirs, _, _, _, _ = fire_clause (t, l) in Some (s, dirs)) else None) a.alines
      | _ -> []) decls in
  let sticks = "move" :: List.concat_map (fun d -> match d.d with
      | Block ("controls", _, lines) -> List.filter_map (function (TName "stick" :: TName n :: _, _) -> Some n | _ -> None) lines
      | _ -> []) decls in
  let vscroll = List.filter_map (fun d -> match d.d with
      | Object (n, "Scroller hardware", _, _) -> Some n | _ -> None) decls in
  let xsmooth = List.filter_map (fun d -> match d.d with
      | Object (n, ("Scroller smooth" | "PixelScroll"), _, _) -> Some n | _ -> None) decls in
  let views = List.filter_map (fun d -> match d.d with
      | Object (n, t, _, _) when String.starts_with ~prefix:"Scroller" t -> Some n | _ -> None) decls in
  let roads = List.filter_map (fun d -> match d.d with
      | Object (n, ("Scroller cells" | "Scroller hardware"), m, opts)
        when List.exists (fun d -> match d.d with Proc p -> p.name = m | _ -> false) decls ->
        let bits = match opt_of opts "tiles" with
          | Some { e = Name t; _ } ->
            (match List.find_map (fun d -> match d.d with Tiles (n', _, _, o) when n' = t -> Some o | _ -> None) decls with
             | Some o -> (match opt_of o "flags" with Some { e = Dict kv; _ } -> fst (flag_bits d.dline kv) | _ -> lib_tile_flags)
             | None -> lib_tile_flags)
          | _ -> lib_tile_flags in
        Some (n, bits)
      | _ -> None) decls in
  let buttons = List.concat_map (fun d -> match d.d with
      | Block ("controls", _, lines) -> List.filter_map (function (TName "button" :: TName n :: _, _) -> Some n | _ -> None) lines
      | _ -> []) decls in
  (* stomps A, B [bounce v] [margin m] (§L21): on a single actor with
     vy; A tests it where it tests harms *)
  let stomps = List.concat_map (fun d -> match d.d with
      | Actor s -> List.concat_map (fun (k, t, l) ->
          if k <> "stomps" then [] else begin
            if List.exists (fun (k', _) -> k' = "max") s.aopts then err l "stomps: a single actor's (%s is a pool)" s.aname;
            let rec split acc = function
              | TName n :: TOp "," :: r -> split (n :: acc) r
              | TName n :: r -> List.rev (n :: acc), r
              | _ -> err l "stomps A, B [bounce v] [margin m]" in
            let targets, rest = split [] t in
            let ws = words l [] rest in
            List.iter (fun (k, _) -> if not (List.mem k [ "bounce"; "margin" ]) then err l "stomps … %s: bounce v, margin m" k) ws;
            let jump = match opt_of s.aopts "jump" with Some e -> num_f l e | None -> -3.75 in
            let bounce = match opt_of ws "bounce" with Some e -> num_f l e | None -> jump /. 2. in
            let margin = match opt_of ws "margin" with Some e -> int_of l e | None -> 4 in
            let bottom = match opt_of s.aopts "body", opt_of s.aopts "hitbox" with
              | Some e, _ | None, Some e -> (match ints_of l e with [ _; y; _; h ] -> y + h | _ -> 16)
              | None, None -> 16 in
            List.map (fun a -> s.aname, a, bounce, margin, bottom) targets
          end) s.alines
      | _ -> []) decls in
  let boxes = List.filter_map (fun d -> match d.d with
      | Actor a -> Some (a.aname, match opt_of a.aopts "hitbox", opt_of a.aopts "body" with
          | Some e, _ | None, Some e -> (match ints_of d.dline e with [ x; y; w'; h ] -> x, y, w', h | _ -> 0, 0, 16, 16)
          | None, None -> 0, 0, 16, 16)
      | _ -> None) decls in
  let ctx = { world; mirrored; lives = !lives; arena; fired; sticks; buttons; stomps; boxes; vscroll; xsmooth; views; safe_d = !safe_d; blink_d = !blink_d; formed = members; roads } in
  (* hit_x, hit_y: where the one that hits is, for hurt's knock (§L21's src) *)
  let hit_vars = if List.exists (fun d -> match d.d with
      | Actor a -> List.exists (fun (k, t, _) -> k = "strikes" || k = "harms" || k = "stomps"
                                              || (k = "hurt" && List.mem (TName "knock") t)) a.alines | _ -> false) decls
    then parse_text "var hit_x: u8 = 0\nvar hit_y: u8 = 0\n" else [] in
  (* the Aims declared: fire … at uses one that has its dirs and speed *)
  let aims = ref (List.filter_map (fun d -> match d.d with
      | Object (n, "Aim", _, opts) ->
        let get k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None in
        let dirs = match get "dirs" with Some e -> int_of d.dline e | None -> 32 in
        let sp = match get "speeds" with
          | Some { e = List l; _ } -> List.map (fun (x : expr) -> match x.e with Int k -> float_of_int k | Fix f -> f | _ -> 0.) l
          | Some { e = Int k; _ } -> [ float_of_int k ] | Some { e = Fix f; _ } -> [ f ] | _ -> [ 1.0 ] in
        Some (n, dirs, sp)
      | _ -> None) decls) and newaims = ref [] in
  (* the hud *)
  let tiles = List.filter_map (fun d -> match d.d with
      | Tiles (n, _, _, opts) ->
        (match opt_of opts "names" with
         | Some { e = Str s; _ } -> Some (n, List.filter (( <> ) "") (String.split_on_char ' ' s))
         | _ -> Some (n, []))
      | _ -> None) decls in
  (* (and an image's cells by name: the hud on a screen 5 world) *)
  let himages = List.filter_map (fun d -> match d.d with
      | Asset ("image", n, _, _, opts) ->
        (match opt_of opts "names" with
         | Some { e = Str s; _ } -> Some (n, List.filter (( <> ) "") (String.split_on_char ' ' s))
         | _ -> None)
      | _ -> None) decls in
  let used_image = ref None in
  let tiles = tiles @ himages in
  (* a tile: T.name, written as it is (the check numbers it), or a number *)
  let tile_no l = function
    | { e = Field ({ e = Name t; _ }, n); _ } ->
      (match List.assoc_opt t tiles with
       | Some names ->
         if not (List.mem n names) then err l "%s has no tile %s" t n;
         if List.mem_assoc t himages then used_image := Some t;
         t ^ "." ^ n
       | None -> err l "%s is not tiles" t)
    | e -> string_of_int (int_of l e) in
  let hud = List.concat_map (fun d -> match d.d with
      | Block ("hud", h, lines) ->
        let row = match h with [ TName "top" ] -> 0 | [ TName "bottom" ] -> 23 | [] -> 0
                               | _ -> err d.dline "hud [top | bottom]:" in
        (* a world of rooms draws it (its start, its late step); without
           one the run loop, in the scenes (not the screens) *)
        List.concat_map (fun (t, l) -> List.map (fun t -> row, t, l) (split_semi t)) lines
      | _ -> []) decls in
  let hud_decls =
    if hud = [] then []
    else begin
      let reset = Buffer.create 512 and step = Buffer.create 1024 and vs = Buffer.create 256 in
      List.iteri (fun i (row, t, l) ->
          let shadow = Printf.sprintf "__hud_%d" i in
          (* at c (the hud's row) or at (c, r) (r rows below it) *)
          let at_pos l (e : expr) = match e.e with
            | List [ c; r ] -> int_of l c, row + int_of l r
            | _ -> int_of l e, row in
          match t with
          | TStr txt :: TName "at" :: rest ->
            (* "TEXT" at c: once, at the start *)
            let st = { toks = rest; no = l } in
            let x, y = at_pos l (expr st) in
            finish st;
            Printf.bprintf reset "    text %d, %d, %S\n" x y txt
          | TStr _ :: _ -> err l "hud: \"TEXT\" at c"
          | TName "say" :: TName "at" :: rest ->
            (* say at c [width w] (L18): where say "…" writes, centred in w;
               the say statement, then spaces after its frames *)
            let st = { toks = rest; no = l } in
            let x, y = at_pos l (expr st) in
            let ws = words l [] st.toks in
            List.iter (fun (k, _) -> if k <> "width" then err l "hud: say at c [width w]: not %s" k) ws;
            let wd = match opt_of ws "width" with Some e -> int_of l e | None -> 32 - x in
            Printf.bprintf vs "var __say_t: u16 = 0\nconst __SAY_X = %d\nconst __SAY_Y = %d\nconst __SAY_W = %d\n" x y wd;
            (* the message's frames: none as a scene starts (before its
               enter:, which may say), not at the hud's reset (after it) *)
            Printf.bprintf vs "proc __say_clear():\n    __say_t = 0\n";
            enter_procs := !enter_procs @ [ "__say_clear" ];
            Printf.bprintf step "    if __say_t > 0:\n        __say_t -= 1\n        if __say_t == 0: text %d, %d, \"%s\"\n" x y (String.make wd ' ')
          | TName "tile" :: rest ->
            let st = { toks = rest; no = l } in
            let e = expr st in
            expect_name st "at";
            let x, y = at_pos l (expr st) in
            finish st;
            Printf.bprintf reset "    tile %d, %d, %s\n" x y (tile_no l e)
          | (TName _ :: _) as toks when List.mem (TName "at") toks ->
            (* VALUE at x: a name or an expression (boss.hp) before at *)
            let rec upto acc = function
              | TName "at" :: r -> List.rev acc, r
              | x :: r -> upto (x :: acc) r
              | [] -> List.rev acc, [] in
            let vt, rest = upto [] toks in
            let v = toks_src vt in
            let shadow = if List.length vt = 1 then shadow else Printf.sprintf "__hud_v%d" i in
            let st = { toks = rest; no = l } in
            let x, row = at_pos l (expr st) in
            let ws = words l [ "zeros" ] st.toks in
            (* (LIBRARY L18's suffix, spaces, while, icon … empty, the
               bar's default levels: not built) *)
            List.iter (fun (k, _) -> if not (List.mem k [ "zeros"; "digits"; "icon"; "max"; "bar"; "of"; "tiles"; "while" ]) then
                          err l "hud … %s at %d … %s: not yet (digits n, zeros, icon T.name max n, bar n of MAX tiles [t0, …], while C are)" v x k) ws;
            Printf.bprintf vs "var %s: u16 = 0\n" shadow;
            Printf.bprintf reset "    %s = u16(%s) + 1\n" shadow v;
            (* while C: drawn while C holds, its cells blank once it does
               not (a boss's bar) *)
            let cond = match opt_of ws "while" with Some e -> Some (src_of e) | None -> None in
            let on = Printf.sprintf "__hud_on%d" i in
            let step0 = step in
            let step = Buffer.create 256 in
            Printf.bprintf step "    if u16(%s) != %s:\n        %s = u16(%s)\n" v shadow shadow v;
            (match opt_of ws "icon", opt_of ws "bar" with
             | Some icon, _ ->
               let mx = match opt_of ws "max" with Some n -> int_of l n | None -> 5 in
               Printf.bprintf step "        for i in 0..%d:\n            if i < %s: tile %d + i, %d, %s\n            else: tile %d + i, %d, 32\n"
                 mx v x row (tile_no l icon) x row
             | None, Some n ->
               (* bar n of MAX tiles [t0, …, tk]: n cells, k levels a cell,
                  filled in proportion (v · n · k / MAX levels) *)
               let n = int_of l n in
               let mx = match opt_of ws "of" with Some e -> src_of e | None -> err l "hud … bar n of MAX" in
               let ts = match opt_of ws "tiles" with
                 | Some { e = List ts; _ } when List.length ts >= 2 -> List.map (tile_no l) ts
                 | _ -> err l "hud … bar n of MAX tiles [empty, …, full]: the levels' tiles (the default levels: not yet)" in
               let k = List.length ts - 1 in
               let tbl = Printf.sprintf "__hud_bar%d" i in
               (* the levels' tiles (T.name: numbered by the check): set at the reset *)
               Printf.bprintf vs "var %s: u8[%d]\n" tbl (k + 1);
               List.iteri (fun j t -> Printf.bprintf reset "    %s[%d] = %s\n" tbl j t) ts;
               Printf.bprintf step "        let __u: u16 = u16(%s) * %d // (%s)\n        for i in 0..%d:\n            let __c: u16 = 0\n            if __u > u16(i) * %d: __c = __u - u16(i) * %d\n            if __c > %d: __c = %d\n            tile %d + i, %d, %s[__c]\n"
                 v (n * k) mx n k k k k x row tbl
             | None, None ->
               let dg = match opt_of ws "digits" with
                 | Some n -> int_of l n
                 | None -> (match Hashtbl.find_opt digits v with Some n -> n | None -> 5) in
               if dg > 5 then
                 Printf.bprintf step "        text %d, %d, \"%s\"\n        number %d, %d, %s digits 5\n"
                   x row (String.make (dg - 5) '0') (x + dg - 5) row v
               else Printf.bprintf step "        number %d, %d, %s digits %d\n" x row v dg)
            ;
            let width = match opt_of ws "icon", opt_of ws "bar" with
              | Some _, _ -> (match opt_of ws "max" with Some n -> int_of l n | None -> 5)
              | None, Some n -> int_of l n
              | None, None -> (match opt_of ws "digits" with Some n -> int_of l n
                                                       | None -> (match Hashtbl.find_opt digits v with Some n -> n | None -> 5)) in
            (match cond with
             | None -> Buffer.add_buffer step0 step
             | Some c ->
               Printf.bprintf vs "var %s: u8 = 2\n" on;
               Printf.bprintf reset "    %s = 2\n" on;
               (* the entry's lines one level in, under if C (a change of C
                  draws it again) *)
               let body = Buffer.contents step in
               let body = String.concat "\n" (List.map (fun ln -> if ln = "" then ln else "    " ^ ln) (String.split_on_char '\n' body)) in
               Printf.bprintf step0 "    if %s:\n        if %s != 1: %s = u16(%s) + 1\n        %s = 1\n%s" c on shadow v on body;
               Printf.bprintf step0 "    elif %s != 0:\n        %s = 0\n        for i in 0..%d: tile %d + i, %d, 32\n" on on width x row)
          | _ -> err l "hud: \"TEXT\" at x, tile T.name at x, VALUE at x [digits n] [zeros] [icon T.name max n] [bar n of MAX tiles […]], say at x [width w]") hud;
      (* on a world of rooms in screen 5 (L2) a cell is an image's: drawn
         (HMMM, page 0), a blank filled black (32: the tiles' space) *)
      let cellify t =
        if !bitmap_room_names = [] then t
        else String.concat "\n" (List.map (fun ln ->
            let n = String.length ln in
            let at = match String.index_opt ln 't' with
              | Some i when i + 5 <= n && String.sub ln i 5 = "tile " && (String.trim (String.sub ln 0 i) = ""
                                                                          || (i >= 2 && String.sub ln (i - 2) 2 = ": ")) -> Some i
              | _ -> (let rec find i = if i + 7 > n then None else if String.sub ln i 7 = ": tile " then Some (i + 2) else find (i + 1) in find 0) in
            match at with
            | Some i -> String.sub ln 0 i ^ "__hud_cell(" ^ String.sub ln (i + 5) (n - i - 5) ^ ")"
            | None -> ln) (String.split_on_char '\n' t)) in
      let cell_proc = if !bitmap_room_names = [] then "" else
          (match !used_image with
           | Some img -> Printf.sprintf "proc __hud_cell(x: u8, y: u8, t: u8):\n    if t == 32: vdp.cmd.fill(x * 8, y * 8, 8, 8, 1, 0)\n    else: %s.draw(t, x * 8, y * 8, 0)\n" img
           | None -> "proc __hud_cell(x: u8, y: u8, t: u8):\n    vdp.cmd.fill(x * 8, y * 8, 8, 8, 1, 0)\n") in
      parse_text (Printf.sprintf "%s%sproc __hud_reset():\n%s    pass\nproc __hud():\n%s    pass\n"
                    (Buffer.contents vs) cell_proc (cellify (Buffer.contents reset)) (cellify (Buffer.contents step)))
    end in
  let out = List.concat_map (fun d ->
      match d.d with
      | Object (n, (("Scroller cells" | "Scroller hardware") as cls), m, opts) when List.mem_assoc "checkpoints" opts ->
        { d with d = Object (n, cls, m, List.remove_assoc "checkpoints" opts) }
        :: parse_text (checkpoints_text decls d.dline n opts)
      | Block (("rules" | "hud" | "arena" | "rate" | "tick"), _, _) -> []
      | Object (n, (("Scroller cells" | "Scroller hardware") as cls), m, opts)
        when List.exists (fun d -> match d.d with Proc p -> p.name = m | _ -> false) decls ->
        (* a road: its course's procedures after it *)
        let ons = List.filter_map (fun (_, (r, o, _)) -> if r = n then Some o else None) waves in
        d :: road_text ~ons decls (cls = "Scroller hardware") d.dline n opts
      | Object (n, (("Scroller cells" | "Scroller hardware") as cls), m, opts)
        when (match opt_of opts "axis" with Some { e = Name "x"; _ } -> false | _ -> true)
             && List.exists (fun (_, (r, _, _)) -> r = n) waves ->
        (* a map's vertical scroller with waves on it: the course's
           procedures too (at, row_at, row_y; the rows its map's) *)
        ignore m;
        d :: road_text ~shown:true decls (cls = "Scroller hardware") d.dline n opts
      | Block ("waves", _, _) ->
        (match List.assoc_opt d.dline waves with Some (_, _, ds) -> ds | None -> [])
      | Object (n, (("Scroller cells" | "Scroller smooth") as cls), m, opts)
        when cls = "Scroller smooth" || (match opt_of opts "axis" with Some { e = Name "x"; _ } -> true | _ -> false) ->
        (* a horizontal scroller: its map's legend's spawns *)
        let top = match opt_of opts "top" with Some e -> int_of d.dline e | None -> 1 in
        d :: parse_text (map_spawns_text decls d.dline n m top)
      | Object (n, "Aim", _, opts) -> parse_text (aim_text d.dline n opts)
      | Object (n, "BitmapWorld", _, opts) -> parse_text (bitmap_world_text pal_files d.dline n opts)
      | World w when is_bitmap_rooms decls w -> parse_text (bitmap_rooms_text pal_files decls d.dline w)
      | Object (n, "BitmapScroll", _, opts) -> parse_text (bitmap_scroll_text d.dline n opts)
      | Object (n, "PixelScroll", _, opts) -> parse_text (pixel_scroll_text d.dline n opts)
      | Object (n, "BitmapHud", _, opts) -> parse_text (bitmap_hud_text d.dline n opts)
      | Object (n, "HudLayer", _, opts) -> parse_text (hud_layer_text d.dline n opts)
      | Block ("effect", t, _) -> parse_text (effect_text d.dline t)
      | Actor f when List.mem_assoc "__formation" f.aopts -> formation_text decls d.dline f
      | Actor a when List.mem_assoc "iso" a.aopts -> [ iso_actor decls d.dline a ]
      | Actor a ->
        let a = fire_rewrite aims newaims a in
        let a', extra = expand_actor ctx d.dline a in
        (* still: what a frozen actor does (freeze, §L23): its last pose *)
        let a' =
          if opt_of a'.aopts "sprite" = None || List.exists (fun (m : proc) -> m.name = "still") a'.methods then a'
          else begin
            let flip = List.exists (fun (f, _, _) -> f = "flip") a'.fields
                       && (match opt_of a'.aopts "sprite" with Some { e = Name sp; _ } -> List.mem sp mirrored | _ -> false) in
            match parse_text (Printf.sprintf "actor __s:\n    still:\n        draw%s\n" (if flip then " flip" else "")) with
            | [ { d = Actor s; _ } ] -> { a' with methods = a'.methods @ s.methods }
            | _ -> assert false
          end in
        extra @ [ { d with d = Actor a' } ]
      | _ -> [ d ]) decls in
  (* the new variables after the game line, the hud at the end *)
  let rec after_game = function
    | ({ d = Game _; _ } as g) :: r -> g :: new_vars @ arena_consts @ hit_vars @ r
    | d :: r -> d :: after_game r
    | [] -> new_vars @ arena_consts @ hit_vars in
  let fire_aims = if !newaims = [] then [] else
      List.concat_map (fun t -> match parse_text t with
          | [ { d = Object (n, "Aim", _, opts); dline } ] -> parse_text (aim_text dline n opts)
          | ds -> ds) (List.rev !newaims) in
  (* the start-up: the tiles of the actors drawn with cells, loaded once
     (LIBRARY L22; SPEC B1's loading at a scene's enter is not built) *)
  let cell_sheets = List.sort_uniq compare (List.filter_map (fun d -> match d.d with
      | Actor x -> (match opt_of x.aopts "cells" with
          | Some { e = Name _; _ } when opt_of x.aopts "smooth" <> None -> Some (Printf.sprintf "__%s_cells" x.aname)
          | Some { e = Name t; _ } -> Some t | _ -> None)
      | _ -> None) decls
      (* and the sheets the hud's entries draw (tile, icon, bar), not a
         world's or a road's (their start loads them) *)
      @ List.concat_map (fun (_, t, _) ->
          let rec sheets = function
            | TName s :: TOp "." :: TName _ :: r when List.mem_assoc s tiles -> s :: sheets r
            | _ :: r -> sheets r
            | [] -> [] in
          sheets t) hud
      |> List.filter (fun t -> not (List.exists (fun d -> match d.d with
          | Object (_, _, _, o) -> (match opt_of o "tiles" with Some { e = Name t'; _ } -> t' = t | _ -> false)
          | World w -> (match opt_of w.wopts "tiles" with Some { e = Name t'; _ } -> t' = t | _ -> false)
          | _ -> false) decls))) in
  let boot = if cell_sheets = [] then [] else
      (* (an image, a screen 5 hud's icons: in page 2, under the world's
         sheet, from line 240) *)
      parse_text ("proc __lib_boot():\n" ^ String.concat "" (List.map (fun t ->
          if List.mem_assoc t himages then Printf.sprintf "    %s.load(2, 240)\n" t
          else Printf.sprintf "    %s.load()\n" t) cell_sheets)) in
  after_game out @ hud_decls @ fire_aims @ boot
