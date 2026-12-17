(* adventure.zt's run on the MSX2 (scenario run2), found again: segments
   of 12 frames, nine ways (or standing) or a sword stroke (SPACE for 4
   frames) standing or facing one of four, the runs that lose a heart
   dropped (the kit's find_run.py). Its guide is the MSX1's run (scenario
   run), which wins: the hero's room and place at each of its segments,
   the waypoints (passed when near it, in its room, with the guide's
   score there at least: the chest opened, the boss beaten); a run ranks
   by the waypoints it has passed, the boss's damage, its score and keys,
   then its nearness to a waypoint ahead (in the whole world's pixels).
     adventure ROOT ROM SYM MSX1ROM MSX1SYM
   the environment: OFFSET (run_rom's, the MSX2's later start), PREFIX
   (the input before the moves: the title's SPACE), START (the first
   move's frame), GUIDE (the MSX1 run's input) *)

open Common

let seg = 12
let tap = 4
let dirs = [| ""; "UP"; "DOWN"; "LEFT"; "RIGHT"; "UP+LEFT"; "UP+RIGHT"; "DOWN+LEFT"; "DOWN+RIGHT" |]
(* the moves: the nine, then a stroke standing or facing one of four *)
let nmoves = 9 + 5
let keys k i =
  if k < 9 then dirs.(k)
  else
    let d = dirs.(k - 9) in
    if i < tap then (if d = "" then "SPACE" else d ^ "+SPACE") else d

let env n = match Sys.getenv_opt n with Some v -> v | None -> failwith ("no " ^ n)

type place = { room : int; x : int; y : int; score : int; keys : int }

(* the world: 3 x 2 rooms of 16 x 11 blocks of 16 pixels (adventure.zt's
   world level); a place's pixel in the whole world, so that the distance
   to a waypoint in the next room leads to the way there *)
let cols = 3
let gx p = (p.room mod cols) * 256 + p.x
let gy p = (p.room / cols) * 176 + p.y

let where s m =
  (* the room's number: the MSX1's world (zw_cur), the MSX2's level *)
  let room = match Hashtbl.find_opt s "zw_cur" with Some a -> a | None -> sym s "g___level_cur" in
  { room = peek m room;
    x = field_hi m (sym s "f_Hero_x"); y = field_hi m (sym s "f_Hero_y");
    score = peek16 m (sym s "g_score"); keys = peek m (sym s "g_keys") }

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in go 0

let () =
  let root = Sys.argv.(1) and rom = Sys.argv.(2) and symf = Sys.argv.(3) in
  let rom1 = Sys.argv.(4) and sym1f = Sys.argv.(5) in
  let offset = int_of_string (env "OFFSET") and start = int_of_string (env "START") in
  (* the guide: the MSX1's run, the hero's place after each segment *)
  let s1 = symbols sym1f in
  let g = machine ~root ~msx2:false rom1 in
  Msx.set_draw g false;
  let guide_input = parse_input (env "GUIDE") in
  let way = ref [] and won = ref false and f = ref 0 in
  play g guide_input (start - 1);
  f := start - 1;
  ignore (log g);
  while not !won && !f < start + 6000 do
    play g guide_input ~from:(!f + 1) (!f + seg);
    f := !f + seg;
    way := where s1 g :: !way;
    if contains (log g) "victory" then won := true
  done;
  if not !won then failwith "the guide (the MSX1's run) does not win";
  let way = Array.of_list (List.rev !way) in
  let last = Array.length way - 1 in
  Array.iteri (fun j p -> Printf.printf "  waypoint %d: room %d (%d, %d), score %d, keys %d\n" j p.room p.x p.y p.score p.keys) way;
  Printf.printf "guide: %d segments, rooms %s\n%!" (last + 1)
    (String.concat " " (List.sort_uniq compare (Array.to_list (Array.map (fun p -> string_of_int p.room) way))));
  (* the MSX2 *)
  let s = symbols symf in
  let m = machine ~root ~msx2:true rom in
  Msx.set_draw m false;
  let prefix = parse_input ~offset (env "PREFIX") in
  play m prefix (start + offset - 1);
  let hp = sym s "f_Hero_hp" and score = sym s "g_score" and keys_at = sym s "g_keys" in
  let boss_alive = sym s "f_Boss_alive" and boss_hp = sym s "f_Boss_hp" in
  let hearts = peek m hp in
  let dist a b = abs (gx a - gx b) + abs (gy a - gy b) in
  let judge m r log =
    if contains log "over" || peek m hp < hearts then Dropped
    else if contains log "victory" then Goal (r, where s m)
    else begin
      let p = where s m in
      (* the furthest waypoint near, a little ahead of the last passed *)
      let r = ref r in
      for j = !r + 1 to min last (!r + 30) do
        if p.room = way.(j).room && dist p way.(j) <= 10 && p.score >= way.(j).score then r := j done;
      let next = way.(min last (!r + 2)) in
      let boss = if peek m boss_alive <> 0 then 8 - peek m boss_hp else 0 in
      Kept ((!r, p), [ !r; boss; peek16 m score; peek m keys_at; - dist p next ],
            [ p.room; p.x / 4; p.y / 4; peek m keys_at; peek16 m score ])
    end in
  let play_move m k f0 =
    for i = 0 to seg - 1 do hold m (keys k i); ignore (Msx.run_fast m) done;
    ignore f0 in
  let judge m (r, _) log = judge m r log in
  let moves, _ = search m ~start:(start + offset) ~seg ~nmoves ~play_move ~judge ~first:(-1, where s m)
      ~on_segment:(fun n c ->
          if n mod 5 = 0 then
            let r, p = c.info in
            Printf.printf "segment %d: waypoint %d of %d, room %d (%d, %d), rank %s\n%!" n r last p.room p.x p.y
              (String.concat " " (List.map string_of_int c.rank))) in
  let input = env "PREFIX" ^ " " ^ input_of ~start ~seg ~offset:0 ~keys moves in
  (* the run replayed from the start, as run_rom plays it *)
  let v = machine ~root ~msx2:true rom in
  let all = parse_input ~offset input in
  let out = Buffer.create 256 in
  let frames = start + seg * List.length moves + 60 in
  play v all ~each:(fun _ -> Buffer.add_string out (log v)) (frames + offset);
  Printf.printf "replayed: %s\n" (String.concat " | " (String.split_on_char '\n' (String.trim (Buffer.contents out))));
  Printf.printf "frames: %d\ninput: %s\n" frames (String.trim input)
