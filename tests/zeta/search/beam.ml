(* The beam search of tests/zeta/search (README there), whatever the
   machine: each kept run's machine a state (the machine's own: Msx.state
   in memory, a .z80 file on the Spectrum); a segment of SEG frames is
   played from it for each move, the runs that fail dropped, the best BEAM
   kept (one a place). A segment where none survives backs up and searches
   wider. The machines' sides: common.ml (the MSX), zx.ml (the Spectrum). *)

let read f = In_channel.with_open_bin f In_channel.input_all

(* a .sym of zt's: "name: EQU 0x0000C020" *)
let symbols file =
  let h = Hashtbl.create 1024 in
  List.iter (fun l ->
      try Scanf.sscanf l "%s@: EQU 0x%x" (fun n a -> Hashtbl.replace h n a) with _ -> ())
    (In_channel.with_open_bin file In_channel.input_lines);
  h

let sym h n = match Hashtbl.find_opt h n with Some a -> a | None -> failwith ("no symbol " ^ n)

(* a recorded input "F:KEYS F:KEYS …" (a scenario's # input), in the
   machine's frames (+ offset) *)
let parse_input ?(offset = 0) s =
  String.split_on_char ' ' (String.trim s) |> List.filter (( <> ) "")
  |> List.map (fun w -> let i = String.index w ':' in
                int_of_string (String.sub w 0 i) + offset, String.sub w (i + 1) (String.length w - i - 1))

(* ---- the search ---- *)

type ('s, 'i) cand = {
  state : 's;                           (* the machine after the run *)
  moves : int list;                     (* the moves, the latest first *)
  info : 'i;                            (* the game's (a run's progress) *)
  rank : int list;                      (* the higher the better *)
  place : int list;                     (* one run kept a place *)
}

type 'i outcome =
  | Dropped                             (* lost a life, …: not kept *)
  | Kept of 'i * int list * int list    (* info, rank, place *)
  | Goal of 'i                          (* done *)

(* [search m ~save ~restore ~log ~seg ~moves ~play_move ~judge ~first]:
   from the machine as it is (its frame [start]), segments of [seg]
   frames; [save ()] its state, [restore s] it again ([forget s]: a state
   no longer kept), [log ()] the log lines since the last call;
   [play_move m k f] plays move k from frame f for seg frames;
   [judge m parent_info log] says what came of it. Returns the moves to
   the goal, and its info *)
let search ?(beam = 8) ?(wide = 24) ?(keep = 24) ?(max_segments = 2000) ?(on_segment = fun _ _ -> ())
    ?(forget = fun _ -> ()) m ~save ~restore ~log ~start ~seg ~nmoves ~play_move ~judge ~first =
  let root = { state = save (); moves = []; info = first; rank = []; place = [] } in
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
              restore p.state;
              ignore (log ());
              play_move m k f0;
              match judge m p.info (log ()) with
              | Dropped -> ()
              | Goal info -> goal := Some ({ p with moves = k :: p.moves; info }, info)
              | Kept (info, rank, place) ->
                match Hashtbl.find_opt found place with
                | Some o when compare o.rank rank >= 0 -> ()
                | o ->
                  Option.iter (fun o -> forget o.state) o;
                  Hashtbl.replace found place { state = save (); moves = k :: p.moves; info; rank; place }
            end
          done) parents;
    if !goal = None then begin
      let all = Hashtbl.fold (fun _ c l -> c :: l) found [] in
      let all = List.sort (fun a b -> compare b.rank a.rank) all in
      List.iteri (fun i c -> if i >= wide then forget c.state) all;
      let all = List.filteri (fun i _ -> i < wide) all in
      if all = [] then begin
        (* a dead end: back up, further each time the same one comes back *)
        if !n <= !dead_at then back := min (!back * 2) keep else back := 2;
        dead_at := max !dead_at !n;
        let to_ = max 0 (!n - !back) in
        Printf.printf "dead end at segment %d: back to %d, %d wide\n%!" !n to_ wide;
        if not (Hashtbl.mem history to_) then failwith "the search: backed up past the states kept";
        (* the runs after it gone: searched again *)
        Hashtbl.filter_map_inplace (fun k l -> if k > to_ then (List.iter (fun c -> forget c.state) l; None) else Some l) history;
        n := to_;
        wide_until := !dead_at + 2
      end else begin
        incr n;
        Hashtbl.replace history !n all;
        Option.iter (List.iter (fun c -> forget c.state)) (Hashtbl.find_opt history (!n - keep - 1));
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
