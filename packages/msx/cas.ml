(* Cas: an MSX cassette, a .cas file (the owner's, 2026-12-20; mynos-tfjd).
   A .cas is the tape's bytes without their sound: each block after an
   8-byte marker (1F A6 DE BA CC 13 7D 74, at a multiple of 8), as the
   BIOS's tape routines read them after a header tone. A file is a header
   block (10 bytes of its kind, D0 binary, D3 BASIC, EA ASCII, then its
   6-byte name) and its data: a binary's one block (its start, end and
   run addresses, then the bytes), a BASIC program's one block, an ASCII
   file's blocks of 256 bytes up to one with 1A (its end).

   The tape's state: the block to come (bi), the block being read and
   where in it, the motor. The BIOS's routines are answered from it (Msx's
   trap): TAPION finds the next block, TAPIN gives its bytes. *)

let marker = "\x1F\xA6\xDE\xBA\xCC\x13\x7D\x74"

type t = {
  blocks : string array;                (* each block's bytes, after its marker *)
  mutable bi : int;                     (* the next block TAPION finds *)
  mutable cur : string;                 (* the block being read *)
  mutable pos : int;                    (* where in it *)
  mutable motor : bool;                 (* on: playing *)
}

let of_string s =
  let n = String.length s in
  let rec find i acc =
    if i + 8 > n then List.rev acc
    else if String.sub s i 8 = marker then find (i + 8) (i + 8 :: acc)
    else find (i + 8) acc in
  match find 0 [] with
  | [] -> failwith "cas: no block (a .cas's 1F A6 DE BA CC 13 7D 74)"
  | starts ->
    let ends = List.tl (List.map (fun a -> a - 8) starts) @ [ n ] in
    let blocks = Array.of_list (List.map2 (fun a e -> String.sub s a (e - a)) starts ends) in
    { blocks; bi = 0; cur = ""; pos = 0; motor = false }

let blocks t = Array.length t.blocks
let left t = Array.length t.blocks - t.bi
let playing t = t.motor

(* the user's (the Media menu): the motor, the tape back to its start *)
let stop t = t.motor <- false
let play t = if t.bi < Array.length t.blocks then t.motor <- true
let rewind t = t.bi <- 0; t.cur <- ""; t.pos <- 0; t.motor <- false

(* a file's kind, by its header block: `Binary, `Basic, `Ascii *)
let kind_of b =
  if String.length b >= 16 then
    match b.[0] with
    | '\xD0' when String.for_all (( = ) '\xD0') (String.sub b 0 10) -> Some `Binary
    | '\xD3' when String.for_all (( = ) '\xD3') (String.sub b 0 10) -> Some `Basic
    | '\xEA' when String.for_all (( = ) '\xEA') (String.sub b 0 10) -> Some `Ascii
    | _ -> None
  else None

(* the first file's kind, the tape at its start *)
let first_kind t = if Array.length t.blocks > 0 then kind_of t.blocks.(0) else None

(* the next binary file: its start, run address and bytes; the tape after
   it. A loader without BASIC's (C-BIOS's machine) *)
let next_binary t =
  let rec go i =
    if i + 1 >= Array.length t.blocks then None
    else match kind_of t.blocks.(i) with
      | Some `Binary ->
        let d = t.blocks.(i + 1) in
        if String.length d < 6 then None
        else begin
          let w k = Char.code d.[k] lor (Char.code d.[k + 1] lsl 8) in
          let start = w 0 and stop = w 2 and run = w 4 in
          let n = min (stop - start + 1) (String.length d - 6) in
          t.bi <- i + 2; t.cur <- ""; t.pos <- 0;
          if n <= 0 then None else Some (start, run, String.sub d 6 n)
        end
      | _ -> go (i + 1) in
  go t.bi

(* the BIOS's routines, at their entries (the MSX's jump table): TAPION
   (0x00E1) the next block found, the motor on; TAPIN (0x00E4) its next
   byte; TAPIOF (0x00E7) reading done; TAPOON, TAPOUT, TAPOOF (0x00EA,
   0x00ED, 0x00F0) writing, which a .cas played here cannot (an error);
   STMOTR (0x00F3) the motor (A: 0 off, 1 on, 0xFF the other way). Their
   answer: [Some (a, carry)] (A, if it changes, and the carry: an error),
   then the routine's RET; None: not one of them *)
let trap t pc a =
  match pc with
  | 0x00E1 ->
    if t.bi < Array.length t.blocks then begin
      t.cur <- t.blocks.(t.bi); t.pos <- 0; t.bi <- t.bi + 1; t.motor <- true; Some (None, false)
    end else (t.motor <- false; Some (None, true))
  | 0x00E4 ->
    if t.pos < String.length t.cur then begin
      let b = Char.code t.cur.[t.pos] in t.pos <- t.pos + 1; Some (Some b, false)
    end else Some (None, true)
  | 0x00E7 -> Some (None, false)
  | 0x00EA | 0x00ED -> Some (None, true)
  | 0x00F0 -> Some (None, false)
  | 0x00F3 -> t.motor <- (match a with 0 -> false | 1 -> true | _ -> not t.motor); Some (None, false)
  | _ -> None
