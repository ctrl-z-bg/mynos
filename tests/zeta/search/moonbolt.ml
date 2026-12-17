(* moonbolt.zt's run (scenario run), found again: a beam search over the
   moves, one every 12 frames (walk right or left, jump, fire, or stand),
   the runs that lose a life dropped, done when the third level's exit is
   reached (log "exit 3"); a run ranks by its level, then its progress
   (the view's x plus the hero's) plus 3 pixels a point of score (a run
   that shoots); one kept a place of the hero (its progress, its height).
     moonbolt ROOT Z80 SYM
   the environment: PREFIX (the input before the moves: the title's
   SPACE), START (the first move's frame), DIR (the states' directory) *)

open Zx

let seg = 12
let moves = [| "RIGHT"; "RIGHT+SPACE"; "RIGHT+M"; "RIGHT+SPACE+M"; ""; "SPACE"; "M"; "LEFT"; "LEFT+SPACE" |]
let nmoves = Array.length moves
let keys k _ = moves.(k)

let env n = match Sys.getenv_opt n with Some v -> v | None -> failwith ("no " ^ n)

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in go 0

let () =
  let root = Sys.argv.(1) and z80 = Sys.argv.(2) and symf = Sys.argv.(3) in
  let start = int_of_string (env "START") in
  let s = symbols symf in
  let m = machine ~root ~m128:true z80 in
  let prefix = parse_input (env "PREFIX") in
  play m prefix (start - 1);
  ignore (log m);
  let a n = sym s n in
  let level = a "g_level" and score = a "g_score" and view_x = a "g___view_x"
  and hx = a "f_Hero_x" and hy = a "f_Hero_y" in
  let judge m () log =
    if contains log "hit at" then Dropped
    else if contains log "exit 3" then Goal ()
    else begin
      let prog = peek16 m view_x + field_hi m hx and sc = peek16 m score in
      Kept ((), [ peek m level; prog + 3 * sc ], [ peek m level; prog / 4; field_hi m hy / 8 ])
    end in
  let play_move m k _ =
    for i = 0 to seg - 1 do hold m (keys k i); ignore (Spectrum.run_fast m) done in
  let moves, () = search m ~dir:(env "DIR") ~start ~seg ~nmoves ~play_move ~judge ~first:()
      ~beam:(int_of_string (Option.value (Sys.getenv_opt "BEAM") ~default:"8"))
      ~on_segment:(fun n c ->
          if n mod 25 = 0 then
            Printf.printf "segment %d (frame %d): rank %s\n%!" n (start + n * seg)
              (String.concat " " (List.map string_of_int c.rank))) in
  let input = env "PREFIX" ^ " " ^ input_of ~start ~seg ~offset:0 ~keys moves in
  held := [];
  let v = machine ~root ~m128:true z80 in
  let all = parse_input input in
  let out = Buffer.create 256 in
  let frames = start + seg * List.length moves + 100 in
  play v all ~each:(fun _ -> Buffer.add_string out (log v)) frames;
  Printf.printf "replayed: %s\n" (String.concat " | " (String.split_on_char '\n' (String.trim (Buffer.contents out))));
  Printf.printf "frames: %d\ninput: %s\n" frames (String.trim input)
