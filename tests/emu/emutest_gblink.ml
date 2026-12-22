(* The Game Boy's link cable (mynos-wsnk): three camlboys on the test ROM
   linktest.gb (tests/emu/gblink/make.py), driven through emu/1: two
   linked (--link-listen 7174, --link-connect 127.0.0.1:7174) and one
   alone (its copy linkalone.gb). The ROM, its 0xC001 poked, sends 0x42 on
   its own clock (0xC000 not 0) or answers with 0x99 on the other's (0),
   the byte received at 0xC002, 1 at 0xC003. Linked: the clock's side gets
   0x99, the other 0x42; alone, the clock's side 0xFF (no cable, the line
   high). A line per check, "emu-gblink: ... ok".

   Two machines (emutest_gblink clock | answer, a camlboy on linktest.gb
   linked to the other machine's): its own side alone, the answering one
   started first (it waits), then the clock's; each checks its byte. *)
module E = Emu_proto
module C = Emu_proto.I

let rec services tries =
  let all = List.filter_map (fun n ->
      match C.connect n with
      | c -> (match C.call c E.Info with i -> Some (n, c, i.E.loaded) | exception _ -> None)
      | exception _ -> None) (E.find "camlboy") in
  let linked = List.filter (fun (_, _, l) -> l = "linktest.gb") all
  and alone = List.filter (fun (_, _, l) -> l = "linkalone.gb") all in
  if List.length linked = 2 && List.length alone = 1 then linked, alone
  else if tries = 0 then failwith "not three camlboys on the link's ROM"
  else (Mynos.sleep 0.5; services (tries - 1))

let peek c a = match C.call c (E.Peek (E.Cpu, a, 1)) with [ v ] -> v | _ -> -1
let poke c a v = C.call c (E.Poke (E.Cpu, a, [ v ]))
let frames c n = ignore (C.call c (E.Frames n))

let one mode =
  let rec find tries =
    match E.find "camlboy" with
    | n :: _ -> C.connect n
    | [] -> if tries = 0 then failwith "no camlboy" else (Mynos.sleep 0.5; find (tries - 1)) in
  let c = find 60 in
  Mynos.sleep 2.;
  let clock = mode = "clock" in
  poke c 0xC000 (if clock then 1 else 0);
  poke c 0xC001 1;
  (* (the answering side: frames till the other's clock came) *)
  let rec go k = frames c 10; if peek c 0xC003 = 0 && k > 0 then (Mynos.sleep 0.2; go (k - 1)) in
  go (if clock then 3 else 300);
  let want = if clock then 0x99 else 0x42 and got = peek c 0xC002 in
  let ok = peek c 0xC003 = 1 && got = want in
  Printf.printf "emu-gblink-%s: got 0x%02X from the other machine (0x%02X)  %s\n%!" mode got want (if ok then "ok" else "FAIL");
  print_endline (Printf.sprintf "emu-gblink-%s: %s" mode (if ok then "all checks passed" else "some checks FAILED"));
  exit (if ok then 0 else 1)

let () =
  if Array.length Sys.argv > 1 then one Sys.argv.(1);
  let linked, alone = services 60 in
  Mynos.sleep 2.;                       (* (the cable's two ends found each other) *)
  let all = ref true in
  let ok n b = Printf.printf "emu-gblink: %-50s %s\n%!" n (if b then "ok" else "FAIL"); if not b then all := false in
  let (_, m, _), (_, s, _) = match linked with [ a; b ] -> a, b | _ -> assert false in
  let _, a, _ = List.hd alone in
  (* the side on the other's clock started first, waiting; then the clock's *)
  poke m 0xC000 1; poke s 0xC000 0; poke a 0xC000 1;
  poke s 0xC001 1; frames s 5;
  poke m 0xC001 1; frames m 10; frames s 2;
  poke a 0xC001 1; frames a 10;
  ok "linked: the clock's side done" (peek m 0xC003 = 1);
  ok (Printf.sprintf "linked: the clock's side got 0x99 (0x%02X)" (peek m 0xC002)) (peek m 0xC002 = 0x99);
  ok "linked: the other's side done" (peek s 0xC003 = 1);
  ok (Printf.sprintf "linked: the other's side got 0x42 (0x%02X)" (peek s 0xC002)) (peek s 0xC002 = 0x42);
  ok "alone: done" (peek a 0xC003 = 1);
  ok (Printf.sprintf "alone: 0xFF, no cable (0x%02X)" (peek a 0xC002)) (peek a 0xC002 = 0xFF);
  print_endline (if !all then "emu-gblink: all checks passed" else "emu-gblink: some checks FAILED");
  exit (if !all then 0 else 1)
