(* archipelago.zt's run (scenario run), found again: a beam search over
   the moves, one every 16 frames (nine ways, or none), fire held, the
   runs that lose a life dropped, done when the third stage is cleared
   (log "next 0 lap 1"); a run ranks by its lap, stage, phase,
   the boss's damage, its power and score; one kept a place of the ship.
     archipelago ROOT ROM SYM
   the environment: OFFSET (run_rom's), PREFIX (the input before the
   moves: the title's SPACE), START (the first move's frame) *)

open Common

let seg = 16
let dirs = [| ""; "UP"; "DOWN"; "LEFT"; "RIGHT"; "UP+LEFT"; "UP+RIGHT"; "DOWN+LEFT"; "DOWN+RIGHT" |]
let nmoves = 9
let keys k _ = if dirs.(k) = "" then "SPACE" else dirs.(k) ^ "+SPACE"

let env n = match Sys.getenv_opt n with Some v -> v | None -> failwith ("no " ^ n)

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in go 0

let () =
  let root = Sys.argv.(1) and rom = Sys.argv.(2) and symf = Sys.argv.(3) in
  let offset = int_of_string (env "OFFSET") and start = int_of_string (env "START") in
  let s = symbols symf in
  let m = machine ~root ~msx2:true rom in
  Msx.set_draw m false;
  let prefix = parse_input ~offset (env "PREFIX") in
  play m prefix (start + offset - 1);
  let a n = sym s n in
  let lives = a "g_lives" and stage = a "g_stage" and lap = a "g_lap" and phase = a "g_phase"
  and power = a "g_power" and score = a "g_score" and boss_alive = a "f_Boss_alive"
  and boss_hp = a "f_Boss_hp" and sx = a "f_Ship_x" and sy = a "f_Ship_y" in
  let start_lives = peek m lives in
  let judge m () log =
    if contains log "over" || peek m lives < start_lives then Dropped
    (* the third boss's stage cleared: the next lap begins *)
    else if contains log "next 0 lap 1" then Goal ()
    else begin
      (* the boss's damage: its hp from 255 down (each boss its own hp) *)
      let boss = if peek m boss_alive <> 0 then 255 - peek m boss_hp else 0 in
      let x = field_hi m sx and y = field_hi m sy in
      Kept ((), [ peek m lap; peek m stage; peek m phase; boss; peek m power; peek16 m score ],
            [ x / 8; y / 8 ])
    end in
  let play_move m k _ =
    for i = 0 to seg - 1 do hold m (keys k i); ignore (Msx.run_fast m) done in
  let moves, () = search m ~start:(start + offset) ~seg ~nmoves ~play_move ~judge ~first:()
      ~beam:(int_of_string (Option.value (Sys.getenv_opt "BEAM") ~default:"8"))
      ~on_segment:(fun n c ->
          if n mod 25 = 0 then
            Printf.printf "segment %d (frame %d): rank %s\n%!" n (start + n * seg)
              (String.concat " " (List.map string_of_int c.rank))) in
  let input = env "PREFIX" ^ " " ^ input_of ~start ~seg ~offset:0 ~keys moves in
  let v = machine ~root ~msx2:true rom in
  let all = parse_input ~offset input in
  let out = Buffer.create 256 in
  let frames = start + seg * List.length moves + 60 in
  play v all ~each:(fun _ -> Buffer.add_string out (log v)) (frames + offset);
  Printf.printf "replayed: %s\n" (String.concat " | " (String.split_on_char '\n' (String.trim (Buffer.contents out))));
  Printf.printf "frames: %d\ninput: %s\n" frames (String.trim input)
