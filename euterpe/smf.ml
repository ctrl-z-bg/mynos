(* Euterpe's Standard MIDI Files (mynos-dchy.23): read (formats 0 and 1:
   notes paired by channel and key, program changes, the tempo and the
   time signature with their changes (mynos-dchy.63), tracks' names;
   running status, sysex and other events skipped) and written (format 1:
   a tempo track with the changes, then a track a part). Ticks are
   Euterpe's, 960 a quarter note. *)

exception Bad of string

let ppq = 960

type note = { ch : int; key : int; vel : int; start : int; len : int }   (* ticks *)
(* a part: what a track and a channel played; its name, its first program *)
type part = { name : string; channel : int; program : int; notes : note list }
(* the first tempo; every tempo (tick, BPM) and time signature (tick,
   beats, note) by tick *)
type t = { tempo : float; parts : part list; tempos : (int * float) list; meters : (int * int * int) list }

let read_string s =
  let len = String.length s in
  let pos = ref 0 in
  let need k = if !pos + k > len then raise (Bad "a MIDI file cut short") in
  let byte () = need 1; let b = Char.code s.[!pos] in incr pos; b in
  let u16 () = let a = byte () in let b = byte () in (a lsl 8) lor b in
  let u32 () = let a = u16 () in let b = u16 () in (a lsl 16) lor b in
  let vlq () = let rec go acc k = if k > 4 then raise (Bad "a length too long") else
                   let b = byte () in let acc = (acc lsl 7) lor (b land 127) in if b land 128 <> 0 then go acc (k + 1) else acc in go 0 0 in
  need 14;
  if String.sub s 0 4 <> "MThd" then raise (Bad "not a MIDI file (MThd)");
  pos := 4;
  let hlen = u32 () in
  let format = u16 () in
  let ntrks = u16 () in
  let division = u16 () in
  pos := 8 + hlen;
  if format > 1 then raise (Bad "a MIDI file of format 2 (patterns): not read");
  if division land 0x8000 <> 0 then raise (Bad "a MIDI file timed in SMPTE frames: not read");
  let scale t = t * ppq / max 1 division in
  let tempo = ref 0. in
  let tempos = ref [] and meters = ref [] in
  let parts = ref [] in
  for _ = 1 to ntrks do
    if !pos + 8 <= len then begin
      let id = String.sub s !pos 4 in
      pos := !pos + 4;
      let tlen = u32 () in
      let stop = min len (!pos + tlen) in
      if id = "MTrk" then begin
        let name = ref "" and t = ref 0 and status = ref 0 in
        let prog = Array.make 16 (-1) in
        let open_notes = Hashtbl.create 32 in                      (* (ch, key) -> starts (oldest first) *)
        let notes = Array.make 16 [] in
        let close ch key at =
          match Hashtbl.find_opt open_notes (ch, key) with
          | Some ((st, vel) :: rest) ->
            Hashtbl.replace open_notes (ch, key) rest;
            notes.(ch) <- { ch; key; vel; start = scale st; len = max 1 (scale at - scale st) } :: notes.(ch)
          | _ -> () in
        while !pos < stop do
          t := !t + vlq ();
          let b = Char.code s.[!pos] in
          let st = if b >= 0x80 then (incr pos; if b < 0xF0 then status := b; b) else !status in
          match st land 0xF0 with
          | 0x80 -> let k = byte () in ignore (byte ()); close (st land 15) k !t
          | 0x90 -> let k = byte () in let v = byte () in let ch = st land 15 in
            if v = 0 then close ch k !t
            else Hashtbl.replace open_notes (ch, k) (Option.value (Hashtbl.find_opt open_notes (ch, k)) ~default:[] @ [ (!t, v) ])
          | 0xA0 | 0xB0 | 0xE0 -> ignore (byte ()); ignore (byte ())
          | 0xC0 -> let p = byte () in if prog.(st land 15) < 0 then prog.(st land 15) <- p
          | 0xD0 -> ignore (byte ())
          | _ ->
            if st = 0xFF then begin
              let ty = byte () in
              let l = vlq () in
              need l;
              let d = String.sub s !pos l in
              pos := !pos + l;
              if ty = 0x03 && !name = "" then name := d
              else if ty = 0x51 && l = 3 then begin
                let bpm = 60_000_000. /. float (max 1 ((Char.code d.[0] lsl 16) lor (Char.code d.[1] lsl 8) lor Char.code d.[2])) in
                if !tempo = 0. then tempo := bpm;
                tempos := (scale !t, bpm) :: !tempos
              end else if ty = 0x58 && l >= 2 then
                meters := (scale !t, max 1 (Char.code d.[0]), 1 lsl min 5 (Char.code d.[1])) :: !meters
            end else if st = 0xF0 || st = 0xF7 then (let l = vlq () in need l; pos := !pos + l)
            else raise (Bad (Printf.sprintf "an event unknown (%02x)" st))
        done;
        (* notes never let go: ended at the track's end *)
        Hashtbl.iter (fun (ch, key) l -> List.iter (fun (st, vel) ->
            notes.(ch) <- { ch; key; vel; start = scale st; len = max 1 (scale !t - scale st) } :: notes.(ch)) l) open_notes;
        Array.iteri (fun ch l -> if l <> [] then
                        parts := { name = !name; channel = ch; program = max 0 prog.(ch);
                                   notes = List.sort (fun a b -> compare (a.start, a.key) (b.start, b.key)) l } :: !parts) notes
      end;
      pos := stop
    end
  done;
  (* (by tick; at one tick, the last said) *)
  let fst3 (a, _, _) = a in
  let by_tick l = List.rev (List.fold_left (fun acc x -> match acc with
      | y :: rest when fst3 y = fst3 x -> x :: rest | _ -> x :: acc) [] (List.stable_sort (fun a b -> compare (fst3 a) (fst3 b)) l)) in
  let tempos = List.map (fun (t, b) -> (t, b, 0)) (List.rev !tempos) |> by_tick |> List.map (fun (t, b, _) -> (t, b)) in
  { tempo = (if !tempo > 0. then !tempo else 120.); parts = List.rev !parts;
    tempos; meters = by_tick (List.rev !meters) }

let read path =
  match In_channel.with_open_bin path In_channel.input_all with
  | exception Sys_error e -> Error e
  | s -> (try Ok (read_string s) with Bad e -> Error e)

(* ---- writing ---- *)
let to_string { tempo; parts; tempos; meters } =
  let b = Buffer.create 4096 in
  let add_u16 v = Buffer.add_char b (Char.chr ((v lsr 8) land 255)); Buffer.add_char b (Char.chr (v land 255)) in
  let add_u32 v = add_u16 ((v lsr 16) land 0xFFFF); add_u16 (v land 0xFFFF) in
  let vlq buf v =
    let rec bytes v acc = if v < 128 then v :: acc else bytes (v lsr 7) ((v land 127) :: acc) in
    let l = bytes v [] in
    let n = List.length l in
    List.iteri (fun i x -> Buffer.add_char buf (Char.chr (if i < n - 1 then x lor 128 else x))) l in
  let track events =
    (* events: (tick, bytes), sorted; written with their deltas *)
    let t = Buffer.create 1024 in
    let last = ref 0 in
    List.iter (fun (tick, data) -> vlq t (tick - !last); last := tick; Buffer.add_string t data) events;
    vlq t 0; Buffer.add_string t "\xFF\x2F\x00";
    Buffer.add_string b "MTrk"; add_u32 (Buffer.length t); Buffer.add_buffer b t in
  Buffer.add_string b "MThd"; add_u32 6; add_u16 1; add_u16 (1 + List.length parts); add_u16 ppq;
  let tempo_ev (t, bpm) =
    let us = int_of_float (Float.round (60_000_000. /. Float.max 1. bpm)) in
    (t, Printf.sprintf "\xFF\x51\x03%c%c%c" (Char.chr ((us lsr 16) land 255)) (Char.chr ((us lsr 8) land 255)) (Char.chr (us land 255))) in
  let log2 n = let rec go k = if 1 lsl k >= n then k else go (k + 1) in go 0 in
  let meter_ev (t, a, d) = (t, Printf.sprintf "\xFF\x58\x04%c%c\x18\x08" (Char.chr (a land 255)) (Char.chr (log2 d))) in
  let tempos = if List.exists (fun (t, _) -> t = 0) tempos then tempos else (0, tempo) :: tempos in
  track (List.stable_sort (fun (a, _) (b, _) -> compare a b) (List.map tempo_ev tempos @ List.map meter_ev meters));
  List.iter (fun p ->
      let ch = p.channel land 15 in
      let ev = ref [ (0, Printf.sprintf "\xFF\x03%c%s" (Char.chr (min 127 (String.length p.name))) (String.sub p.name 0 (min 127 (String.length p.name))));
                     (0, Printf.sprintf "%c%c" (Char.chr (0xC0 lor ch)) (Char.chr (p.program land 127))) ] in
      List.iter (fun n ->
          ev := (n.start, Printf.sprintf "%c%c%c" (Char.chr (0x90 lor ch)) (Char.chr (n.key land 127)) (Char.chr (max 1 (min 127 n.vel))))
                :: (n.start + n.len, Printf.sprintf "%c%c%c" (Char.chr (0x80 lor ch)) (Char.chr (n.key land 127)) (Char.chr 64)) :: !ev) p.notes;
      (* (at one tick, offs before ons: a note repeated is not cut short) *)
      let rank (t, d) = (t, (if Char.code d.[0] land 0xF0 = 0x80 then 0 else 1)) in
      track (List.stable_sort (fun a c -> compare (rank a) (rank c)) !ev)) parts;
  Buffer.contents b
