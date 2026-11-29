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

let fixe no (v : float) = { e = Fix v; at = no }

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

(* anims stand 0, walk [1, 0, 2, 0] every 6, …: state, frames, every *)
let parse_anims no toks =
  let st = { toks; no } in
  let rec go acc =
    if at_end st then List.rev acc
    else begin
      let s = name st in
      if not (List.mem_assoc s states) then err no "%s: the states are %s" s (String.concat ", " (List.map fst states));
      let frames = ints_of no (expr st) in
      let every = if is_name st "every" then (advance st; int_of no (expr st)) else 1 in
      if is_op st "," then advance st;
      go ((s, (frames, every)) :: acc)
    end in
  go []

(* each state's frames: its entry, or its parent's (hang: climb's first) *)
let resolve anims =
  let get s = List.assoc_opt s anims in
  List.map (fun (s, n) ->
      let a = match s, get s with
        | _, Some a -> a
        | "hang", None -> (match get "climb" with Some (f :: _, _) -> [ f ], 1 | _ -> [ 0 ], 1)
        | ("climb" | "air" | "walk"), None -> (match get "stand" with Some a -> a | None -> [ 0 ], 1)
        | _ -> [ 0 ], 1 in
      n, s, a) states

(* the look method: the state chosen by [choose], its frame, the drawing *)
let look_text actor anims ~choose ~draw =
  let b = Buffer.create 1024 in
  let p fmt = Printf.bprintf b fmt in
  let consts = Buffer.create 256 in
  p "    proc pose_():\n";
  p "        let st: u8 = 0\n";
  List.iter (fun l -> p "        %s\n" l) choose;
  p "        if st != state:\n            state = st\n            anim_t = 0\n            anim_i = 0\n";
  let first = ref true in
  List.iter (fun (n, s, (frames, every)) ->
      let kw = if !first then "if" else "elif" in
      first := false;
      p "        %s state == %d:\n" kw n;
      match frames with
      | [ f ] -> p "            look = %d\n" f
      | _ ->
        let tbl = Printf.sprintf "__%s_%s" actor s in
        Printf.bprintf consts "const %s: rom u8[] = [%s]\n" tbl (String.concat ", " (List.map string_of_int frames));
        p "            anim_t += 1\n            if anim_t >= %d:\n                anim_t = 0\n                anim_i += 1\n" every;
        p "                if anim_i >= %d: anim_i = 0\n" (List.length frames);
        p "            look = %s[anim_i]\n" tbl) (resolve anims);
  p "    proc look_():\n        pose_()\n";
  List.iter (fun l -> p "        %s\n" l) draw;
  Buffer.contents consts, Buffer.contents b

(* ---------------------------------------------------------------- the body *)

(* move: gravity, then x against the solid tiles of the leading column, then
   y against the leading row (solid; platform when falling onto it from
   above); the row under the feet is tested at rest (on_ground); on a
   ladder the box is the 8 centre columns. msxdsl's Body.move. *)
let move_text w (bx, by, bw, bh) =
  Printf.sprintf {|    proc move_():
        if not on_ladder:
            vy += P_GRAVITY
            if vy > P_FALL: vy = P_FALL
        blocked_left = false
        blocked_right = false
        let px: u8 = 0
        if vx != 0:
            let nx: ufix = ufix(fix(x) + vx)
            let top: u8 = int(y) + %d
            if vx > 0:
                px = int(nx) + %d
                if px >= int(nx):
                    if %s.span_v(px, top, top + %d) & 1 != 0:
                        nx = ufix((px & 0xF8) - %d)
                        vx = 0
                        blocked_right = true
            else:
                px = int(nx) + %d
                if nx < x:
                    if %s.span_v(px, top, top + %d) & 1 != 0:
                        nx = ufix((px & 0xF8) + %d)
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
                    if int(y) + %d <= (px & 0xF8): land = 1
                if land != 0:
                    ny = ufix((px & 0xF8) - %d)
                    vy = 0
                    on_ground = true
        else:
            px = int(ny) + %d
            if ny < y:
                if %s.span_h(left, right, px) & 1 != 0:
                    ny = ufix((px & 0xF8) + %d)
                    vy = 0
        y = ny
|}
    by (bx + bw - 1) w (bh - 1) (bx + bw) bx w (bh - 1) (8 - bx)
    bx (bw - 1) (bx + (bw - 8) / 2)
    (by + bh) w (by + bh) (by + bh) by w (8 - by)

let body_fields = [ "x", "ufix"; "y", "ufix"; "vx", "fix"; "vy", "fix"; "on_ground", "bool"; "on_ladder", "bool";
                    "blocked_left", "bool"; "blocked_right", "bool"; "flip", "bool"; "coyote", "u8"; "safe", "u8";
                    "state", "u8"; "anim_t", "u8"; "anim_i", "u8"; "mt", "u8" ]

(* ---------------------------------------------------------------- the program *)

type ctx = {
  world : string option;                       (* the game's only world *)
  mirrored : string list;                      (* the sprites with mirror *)
  lives : (string * string option) option;     (* rules: lives' variable, its out scene *)
}

let opt_of opts k = match List.assoc_opt k opts with Some (Some e) -> Some e | _ -> None

let expand_actor ctx (dline : int) (a : actor) =
  let flags = List.filter_map (fun (k, v) -> if v = None then Some k else None) a.aopts in
  let platformer = List.mem "platformer" flags in
  let body = List.mem "body" flags in
  if List.mem "topdown" flags then err dline "topdown: not yet";
  let moves = List.find_opt (fun (k, _, _) -> k = "moves") a.alines in
  let harms = List.filter_map (fun (k, t, l) -> if k = "harms" then Some (t, l) else None) a.alines in
  let anims_l = List.find_opt (fun (k, _, _) -> k = "anims") a.alines in
  let header_anim = opt_of a.aopts "anim" in
  if not platformer && not body && moves = None && anims_l = None && header_anim = None && harms = [] then (a, [])
  else begin
    let w = match ctx.world with Some w -> w | None -> err dline "%s: its controller needs a world" a.aname in
    let hb = match opt_of a.aopts "body", opt_of a.aopts "hitbox" with
      | Some e, _ | None, Some e ->
        (match ints_of dline e with [ x; y; bw; bh ] -> (x, y, bw, bh) | _ -> err dline "(x, y, w, h)")
      | None, None -> (0, 0, 16, 16) in
    let _, _, _, bh = hb in
    let anims = match anims_l, header_anim with
      | Some (_, t, l), _ -> parse_anims l t
      | None, Some e ->
        let every = match opt_of a.aopts "every" with Some n -> int_of dline n | None -> 1 in
        [ "stand", (ints_of dline e, every) ]
      | None, None -> [] in
    let mirrored = match opt_of a.aopts "sprite" with
      | Some { e = Name s; _ } -> List.mem s ctx.mirrored | _ -> false in
    let declared n = List.exists (fun (f, _, _) -> f = n) a.fields in
    let has_method n = List.exists (fun (m : proc) -> m.name = n) a.methods in
    let fields = List.filter (fun (f, _) -> not (declared f)) body_fields in
    let p o d = match opt_of a.aopts o with Some e -> num dline e | None -> fixe dline d in
    let consts = ref [] in
    let const n e = consts := (n, e) :: !consts in
    let text = Buffer.create 4096 in
    let pr fmt = Printf.bprintf text fmt in
    pr "actor __lib:\n";
    List.iter (fun (f, t) -> pr "    %s: %s\n" f t) fields;
    pr "%s" (move_text w hb);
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
    let blink = match opt_of a.aopts "blink" with Some e -> int_of dline e | None -> 4 in
    let draw = [ Printf.sprintf "if safe & %d == 0: draw%s" blink (if mirrored then " flip" else "") ] in
    let tables, look =
      if platformer then
        look_text a.aname anims
          ~choose:[ "if on_ladder:"; "    st = 4"; "    if vy != 0: st = 3";
                    "elif not on_ground: st = 2"; "elif vx != 0: st = 1" ]
          ~draw
      else look_text a.aname anims ~choose:[] ~draw in
    pr "%s" look;
    if platformer then begin
      const "P_SPEED" (p "speed" 1.5);
      let jump = p "jump" (-3.75) in
      const "P_JUMP" jump;
      const "P_CUT" (match opt_of a.aopts "cut" with Some e -> num dline e | None -> jump);
      const "P_GRAVITY" (p "gravity" 0.25);
      const "P_FALL" (p "fall" 4.0);
      const "P_CLIMB" (p "climb" 1.0);
      const "P_COYOTE" (match opt_of a.aopts "coyote" with Some e -> num dline e | None -> { e = Int 4; at = dline });
      let bx, _, bw, _ = hb in
      let _, by, _, bh = hb in
      pr {|    proc climb_(my: i8):
        on_ladder = true
        vy = 0
        if my < 0: vy = -P_CLIMB
        elif my > 0: vy = P_CLIMB
    proc walk_(mx: i8):
        if mx > 0:
            vx = P_SPEED
            flip = false
        elif mx < 0:
            vx = -P_SPEED
            flip = true
        else:
            vx = 0
    proc ladder_(my: i8) -> bool:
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
        if pressed fire and (coyote > 0 or on_ladder):
            vy = P_JUMP
            on_ladder = false
            on_ground = false
            coyote = 0
%s            return true
        if vy < P_CUT and not held fire: vy = P_CUT
        return false
    proc control():
        if safe > 0: safe -= 1
        walk_(move.x)
        ladder_(move.y)
        hop_()
        move_()
        look_()
|} (bx + bw / 2) w (by + bh / 2) w (by + bh) (bx + (bw - 8) / 2) (sound_of "jump" "            ");
      if not (has_method "update") then pr "    update:\n        control()\n";
      if not (has_method "hurt") then begin
        let hw = match List.find_opt (fun (k, _, _) -> k = "hurt") a.alines with
          | Some (_, t, l) -> words l [ "entry" ] t | None -> [] in
        List.iter (fun (k, _) -> if not (List.mem k [ "sound"; "priority"; "safe"; "blink"; "respawn"; "entry" ]) then
                      err dline "hurt … %s: not yet" k) hw;
        let safe = match opt_of hw "safe", opt_of a.aopts "safe" with
          | Some e, _ | None, Some e -> int_of dline e | None, None -> 90 in
        pr "    hurt:\n        if safe > 0: return\n%s" (sound_of "hurt" "        ");
        (match ctx.lives with
         | Some (l, out) ->
           pr "        %s -= 1\n" l;
           (match out with Some o -> pr "        if %s == 0: go %s\n" l o | None -> ())
         | None -> ());
        pr "        x = ufix(%s.entry_x)\n        y = ufix(%s.entry_y)\n" w w;
        pr "        vx = 0\n        vy = 0\n        on_ladder = false\n        safe = %d\n" safe
      end
    end else begin
      let bx, _, bw, _ = hb in
      (* at_ledge_: moving with no floor under the pixel just ahead, or the
         screen's edge ahead (msxdsl's Body.at_ledge) *)
      pr {|    proc at_ledge_() -> bool:
        let ahead: u8 = 0
        if vx > 0: ahead = int(x) + %d
        elif vx < 0: ahead = int(x) + %d
        else: return false
        if ahead >= 248: return true
        return %s.flags_at(ahead, int(y) + %d) & 17 == 0
|} (bx + bw) ((bx - 1) land 255) w (let _, by, _, bh = hb in by + bh);
      (* moves wave vx A period P vy B period Q [bounce walls] (§L22): the
         speeds' signs flip every P frames (P a power of 2: the bit P of a
         counter, msxdsl's t & 64); bounce walls flips the phase on x *)
      (* a body falls (gravity, fall); a moves wave flies *)
      const "P_GRAVITY" (if body then p "gravity" 0.25 else fixe dline 0.0);
      const "P_FALL" (p "fall" 4.0);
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
             List.iteri (fun i (ax, amp, _) -> const (Printf.sprintf "P_V%s%d" ax i) (num l amp)) ps;
             let bounce = List.mem_assoc "bounce" ws in
             let px = List.find_map (fun (ax, _, n) -> if ax = "x" then Some n else None) ps in
             ("        mt += 1\n"
              ^ String.concat "" (List.mapi (fun i (ax, _, n) ->
                  Printf.sprintf "        if mt & %d != 0: v%s = -P_V%s%d\n        else: v%s = P_V%s%d\n" n ax ax i ax ax i) ps)
              ^ "        move_()\n"
              ^ (match bounce, px with
                  | true, Some n -> Printf.sprintf "        if blocked_left or blocked_right: mt = mt ^ %d\n" n
                  | _ -> ""))
           | TName "patrol" :: rest ->
             (* moves patrol speed v: along its floor, turning at walls,
                ledges and the screen's edge (flip says which way) *)
             let ws = words l [] rest in
             const "P_PATROL" (match opt_of ws "speed" with Some e -> num l e | None -> fixe l 0.5);
             "        if flip: vx = -P_PATROL\n        else: vx = P_PATROL\n        move_()\n"
             ^ "        if on_ground and (blocked_left or blocked_right or at_ledge_()): flip = not flip\n"
           | _ -> err l "moves wave …, moves patrol …: the other moves are not yet")
        | None -> "" in
      let hm = String.concat "" (List.concat_map (fun (t, l) ->
          List.map (fun (k, _) ->
              Printf.sprintf "        if hits %s: %s.hurt()\n" k (String.uncapitalize_ascii k))
            (List.filter_map (function TName k -> Some (k, ()) | TOp "," -> None | _ -> err l "harms A, B") t)) harms) in
      if not (has_method "update") then pr "    update:\n%s%s        look_()\n" mv hm
    end;
    ignore bh;
    let ds = parse_text (tables ^ Buffer.contents text) in
    let lib_actor, extra = List.partition (fun d -> match d.d with Actor _ -> true | _ -> false) ds in
    let la = match lib_actor with [ { d = Actor x; _ } ] -> x | _ -> assert false in
    let taken = List.map (fun (m : proc) -> m.name) a.methods in
    let lib_keys = [ "platformer"; "body"; "speed"; "jump"; "cut"; "gravity"; "fall"; "climb"; "coyote"; "safe"; "blink";
                     "anim"; "every"; "body" ] in
    ({ a with fields = a.fields @ la.fields;
              aconsts = a.aconsts @ List.rev !consts;
              methods = a.methods @ List.filter (fun (m : proc) -> not (List.mem m.name taken)) la.methods;
              aopts = List.filter (fun (k, _) -> not (List.mem k lib_keys)) a.aopts;
              alines = List.filter (fun (k, _, _) -> not (List.mem k [ "anims"; "moves"; "harms"; "jump"; "hurt" ])) a.alines },
     extra)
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
      | When (ts, yes, no) -> flat (if List.exists matches ts then yes else no)
      | Use _ -> []                               (* zt read its files *)
      | Block ("inline", (TName "sprites" :: m), _) -> [ { d with d = Block ("sprites", m, []) } ]
      | Block ("inline", t, _) -> err d.dline "when …: %s: not yet" (String.concat " " (List.map show t))
      | Block ("music", [ TName "none"; TName "on"; TName t ], _) ->
        (* this machine has no music (a 48K): the songs are left out *)
        if matches t then [ { d with d = Block ("nomusic", [], []) } ] else []
      | Block ("music", _, _) -> err d.dline "music none on TARGET"
      | _ -> [ d ]) ds in
  let decls = flat decls in
  let world = List.find_map (fun d -> match d.d with World w -> Some w.wname | _ -> None) decls in
  let mirrored = List.filter_map (fun d -> match d.d with
      | Sprite (n, opts, _) when List.mem_assoc "mirror" opts -> Some n | _ -> None) decls in
  let vars = List.filter_map (fun d -> match d.d with Var (n, TyName t, _, _) -> Some (n, t) | _ -> None) decls in
  let rules = List.concat_map (fun d -> match d.d with
      | Block ("rules", [], lines) -> List.concat_map (fun (t, l) -> List.map (fun t -> t, l) (split_semi t)) lines
      | Block ("rules", _, _) -> err d.dline "rules: takes nothing before its ':'"
      | _ -> []) decls in
  let digits = Hashtbl.create 4 in
  let lives = ref None in
  let new_vars = List.filter_map (fun (t, l) ->
      let var n ty init =
        if List.mem_assoc n vars then None
        else Some { d = Var (n, TyName ty, Some { e = Int init; at = l }, Some "game"); dline = l } in
      match t with
      | TName "score" :: rest ->
        (match words l [] rest with
         | [ "digits", Some n ] -> Hashtbl.replace digits "score" (int_of l n)
         | [] -> () | _ -> err l "score [digits n]");
        var "score" "u16" 0
      | TName "lives" :: TInt n :: rest ->
        let out = match rest with [ TName "out"; TName s ] -> Some s | [] -> None | _ -> err l "lives N [out Scene]" in
        lives := Some ("lives", out);
        var "lives" "u8" n
      | [ TName "counter"; TName c ] -> var c "u8" 0
      | _ -> err l "rules: score [digits n], lives N [out Scene], counter NAME") rules in
  let ctx = { world; mirrored; lives = !lives } in
  (* the hud *)
  let tiles = List.filter_map (fun d -> match d.d with
      | Tiles (n, _, _, opts) ->
        (match opt_of opts "names" with
         | Some { e = Str s; _ } -> Some (n, List.filter (( <> ) "") (String.split_on_char ' ' s))
         | _ -> Some (n, []))
      | _ -> None) decls in
  let tile_no l = function
    | { e = Field ({ e = Name t; _ }, n); _ } ->
      (match List.assoc_opt t tiles with
       | Some names -> (match List.find_index (( = ) n) names with
           | Some i -> 128 + i | None -> err l "%s has no tile %s" t n)
       | None -> err l "%s is not tiles" t)
    | e -> int_of l e in
  let hud = List.concat_map (fun d -> match d.d with
      | Block ("hud", h, lines) ->
        let row = match h with [ TName "top" ] -> 0 | [ TName "bottom" ] -> 23 | [] -> 0
                               | _ -> err d.dline "hud [top | bottom]:" in
        List.concat_map (fun (t, l) -> List.map (fun t -> row, t, l) (split_semi t)) lines
      | _ -> []) decls in
  let hud_decls =
    if hud = [] then []
    else begin
      let reset = Buffer.create 512 and step = Buffer.create 1024 and vs = Buffer.create 256 in
      List.iteri (fun i (row, t, l) ->
          let shadow = Printf.sprintf "__hud_%d" i in
          match t with
          | TName "tile" :: rest ->
            let st = { toks = rest; no = l } in
            let e = expr st in
            expect_name st "at";
            let x = int_of l (expr st) in
            finish st;
            Printf.bprintf reset "    tile %d, %d, %d\n" x row (tile_no l e)
          | TName v :: TName "at" :: rest ->
            let st = { toks = rest; no = l } in
            let x = int_of l (expr st) in
            let ws = words l [ "zeros" ] st.toks in
            Printf.bprintf vs "var %s: u16 = 0\n" shadow;
            Printf.bprintf reset "    %s = u16(%s) + 1\n" shadow v;
            Printf.bprintf step "    if u16(%s) != %s:\n        %s = u16(%s)\n" v shadow shadow v;
            (match opt_of ws "icon" with
             | Some icon ->
               let mx = match opt_of ws "max" with Some n -> int_of l n | None -> 5 in
               Printf.bprintf step "        for i in 0..%d:\n            if i < %s: tile %d + i, %d, %d\n            else: tile %d + i, %d, 32\n"
                 mx v x row (tile_no l icon) x row
             | None ->
               let dg = match opt_of ws "digits" with
                 | Some n -> int_of l n
                 | None -> (match Hashtbl.find_opt digits v with Some n -> n | None -> 5) in
               if dg > 5 then
                 Printf.bprintf step "        text %d, %d, \"%s\"\n        number %d, %d, %s digits 5\n"
                   x row (String.make (dg - 5) '0') (x + dg - 5) row v
               else Printf.bprintf step "        number %d, %d, %s digits %d\n" x row v dg)
          | _ -> err l "hud: tile T.name at x, VALUE at x [digits n] [zeros] [icon T.name max n]") hud;
      parse_text (Printf.sprintf "%sproc __hud_reset():\n%s    pass\nproc __hud():\n%s    pass\n"
                    (Buffer.contents vs) (Buffer.contents reset) (Buffer.contents step))
    end in
  let out = List.concat_map (fun d ->
      match d.d with
      | Block (("rules" | "hud"), _, _) -> []
      | Actor a -> let a', extra = expand_actor ctx d.dline a in extra @ [ { d with d = Actor a' } ]
      | _ -> [ d ]) decls in
  (* the new variables after the game line, the hud at the end *)
  let rec after_game = function
    | ({ d = Game _; _ } as g) :: r -> g :: new_vars @ r
    | d :: r -> d :: after_game r
    | [] -> new_vars in
  after_game out @ hud_decls
