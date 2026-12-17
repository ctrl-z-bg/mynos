(* A beam search over a game's moves in packages/msx's emulator, the
   machine run_rom makes (C-BIOS, the same frames): the searches of
   tests/zeta/search (README there). Each kept run's machine is a state
   in memory (Msx.state); a segment of SEG frames is played from it for
   each move, the runs that fail dropped, the best BEAM kept (one a
   place). A segment where none survives backs up and searches wider. *)

let read f = In_channel.with_open_bin f In_channel.input_all

(* a .sym of zt's: "name: EQU 0x0000C020" *)
let symbols file =
  let h = Hashtbl.create 1024 in
  List.iter (fun l ->
      try Scanf.sscanf l "%s@: EQU 0x%x" (fun n a -> Hashtbl.replace h n a) with _ -> ())
    (In_channel.with_open_bin file In_channel.input_lines);
  h

let sym h n = match Hashtbl.find_opt h n with Some a -> a | None -> failwith ("no symbol " ^ n)

(* C-BIOS's MSX1 or MSX2, as run_rom makes them *)
let machine ~root ~msx2 rom =
  let cb f = read (Filename.concat root ("third_party/cbios/" ^ f)) in
  let m = if msx2 then
      Msx.create ~sub:(cb "cbios_sub.rom") ~bios:(cb "cbios_main_msx2.rom") ~logo:(cb "cbios_logo_msx2.rom") ()
    else Msx.create ~bios:(cb "cbios_main_msx1.rom") ~logo:(cb "cbios_logo_msx1.rom") () in
  ignore (Msx.load m rom);
  m

let peek m a = Msx.peek m Emu_proto.Cpu a
let peek16 m a = peek m a lor (peek m (a + 1) lsl 8)
(* an actor's field of 2 bytes: its high bytes 256 on (zt's fields) *)
let field_hi m a = peek m (a + 256)

(* the keys a run holds: "UP+SPACE" *)
let all_keys = List.concat_map fst (Msx_keys.parse "UP+DOWN+LEFT+RIGHT+SPACE+M")
let hold m keys =
  let ks = if keys = "" then [] else List.concat_map fst (Msx_keys.parse keys) in
  List.iter (fun k -> Msx.press m k (List.mem k ks)) all_keys

(* the log lines (the debugdevice) printed so far, taken *)
let log m = Msx.debug_output m

(* a recorded input "F:KEYS F:KEYS …" (a scenario's # input), in the
   machine's frames (+ offset) *)
let parse_input ?(offset = 0) s =
  String.split_on_char ' ' (String.trim s) |> List.filter (( <> ) "")
  |> List.map (fun w -> let i = String.index w ':' in
                int_of_string (String.sub w 0 i) + offset, String.sub w (i + 1) (String.length w - i - 1))

(* run frames 1..upto as run_rom does: the input's keys from their frame
   on, [each f] after frame f *)
let play m input ?(from = 1) ?(each = fun _ -> ()) upto =
  for f = from to upto do
    List.iter (fun (at, k) -> if at = f then hold m k) input;
    ignore (Msx.run_fast m);
    each f
  done

(* ---- the search ---- *)

type 'i cand = {
  state : string;                       (* the machine after the run *)
  moves : int list;                     (* the moves, the latest first *)
  info : 'i;                            (* the game's (a run's progress) *)
  rank : int list;                      (* the higher the better *)
  place : int list;                     (* one run kept a place *)
}

type 'i outcome =
  | Dropped                             (* lost a life, …: not kept *)
  | Kept of 'i * int list * int list    (* info, rank, place *)
  | Goal of 'i                          (* done *)

(* [search m ~seg ~moves ~play_move ~judge ~first]: from the machine as it
   is (its frame [start]), segments of [seg] frames; [play_move m k f]
   plays move k from frame f for seg frames; [judge m parent_info log]
   says what came of it. Returns the moves to the goal, and its info *)
let search ?(beam = 8) ?(wide = 24) ?(keep = 24) ?(max_segments = 2000) ?(on_segment = fun _ _ -> ())
    m ~start ~seg ~nmoves ~play_move ~judge ~first =
  let root = { state = Msx.state m; moves = []; info = first; rank = []; place = [] } in
  (* history.(n): the runs ranked after segment n (the best first), at
     most [wide], the states of the last [keep] segments only *)
  let history = Hashtbl.create 64 in
  Hashtbl.replace history 0 [ root ];
  let goal = ref None in
  let n = ref 0 in
  (* the width to use until segment [wide_until], after a dead end *)
  let wide_until = ref 0 and back = ref 1 and dead_at = ref 0 in
  while !goal = None do
    if !n >= max_segments then failwith "the search: too many segments";
    let width = if !n < !wide_until then wide else beam in
    let parents = List.filteri (fun i _ -> i < width) (Hashtbl.find history !n) in
    let f0 = start + !n * seg in
    let found = Hashtbl.create 256 in
    List.iter (fun p ->
        if !goal = None then
          for k = 0 to nmoves - 1 do
            if !goal = None then begin
              Msx.set_state m p.state;
              ignore (log m);
              play_move m k f0;
              match judge m p.info (log m) with
              | Dropped -> ()
              | Goal info -> goal := Some ({ p with moves = k :: p.moves; info }, info)
              | Kept (info, rank, place) ->
                let c = { state = Msx.state m; moves = k :: p.moves; info; rank; place } in
                match Hashtbl.find_opt found place with
                | Some o when compare o.rank rank >= 0 -> ()
                | _ -> Hashtbl.replace found place c
            end
          done) parents;
    if !goal = None then begin
      let all = Hashtbl.fold (fun _ c l -> c :: l) found [] in
      let all = List.sort (fun a b -> compare b.rank a.rank) all in
      let all = List.filteri (fun i _ -> i < wide) all in
      if all = [] then begin
        (* a dead end: back up, further each time the same one comes back *)
        if !n <= !dead_at then back := min (!back * 2) keep else back := 2;
        dead_at := max !dead_at !n;
        let to_ = max 0 (!n - !back) in
        Printf.printf "dead end at segment %d: back to %d, %d wide\n%!" !n to_ wide;
        if not (Hashtbl.mem history to_) then failwith "the search: backed up past the states kept";
        n := to_;
        wide_until := !dead_at + 2
      end else begin
        incr n;
        Hashtbl.replace history !n all;
        Hashtbl.remove history (!n - keep - 1);
        on_segment !n (List.hd all)
      end
    end
  done;
  match !goal with
  | Some (c, info) -> List.rev c.moves, info
  | None -> assert false

(* a run's input from its moves: each move's keys a frame on (KEYS f k:
   the keys held at frame f of the move k's segment), as "F:KEYS", the
   frames less [offset], the same keys twice in a row once *)
let input_of ~start ~seg ~offset ~keys moves =
  let b = Buffer.create 1024 and last = ref "\000" in
  List.iteri (fun n k ->
      for i = 0 to seg - 1 do
        let ks = keys k i in
        if ks <> !last then begin
          Buffer.add_string b (Printf.sprintf "%d:%s " (start + n * seg + i - offset) ks);
          last := ks
        end
      done) moves;
  Buffer.contents b
