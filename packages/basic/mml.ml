(* MyNOS BASIC's music: the MSX's MML (doc/decisions/basic.md, "Sound"),
   read into notes. Pure: the interpreter checks a PLAY's strings with it
   (a mistake is an error wherever the program runs), the window's player
   plays them (sound_play.ml).

   Notes C D E F G A B, with # or + (a sharp), - (a flat), a length (4 a
   quarter) and dots; N and a number (1-96) a note by its number; R a
   rest; O the octave (1-8, 4 to start), < and > one down and up; L the
   length of the notes without one (4); T the tempo, quarters a minute
   (32-255, 120); V the volume (0-15, 8), which also ends an envelope.
   Phase 4: S the envelope's shape (0-15, the AY-3-8910's), after which
   the notes follow it; M its period (1-65535, the chip's); X what the
   voice sounds, 0 its note, 1 its note and the noise, 2 the noise alone;
   Y the noise's pitch (0-31, the chip's period). Each string starts from
   the defaults. *)

type note = {
  hz : float;                           (* 0: a rest *)
  secs : float;
  volume : int;                         (* 0 to 15 *)
  envelope : (int * int) option;        (* S and M: the shape, the period *)
  mix : int;                            (* X: 0 the note, 1 and the noise, 2 the noise alone *)
  noise : int;                          (* Y: the noise's period *)
}

let parse mml =
  let s = String.uppercase_ascii mml in
  let n = String.length s in
  let i = ref 0 in
  let tempo = ref 120 and octave = ref 4 and length = ref 4 and volume = ref 8 in
  let shape = ref None and period = ref 255 and mix = ref 0 and noise = ref 16 in
  let out = ref [] in
  let number () =
    let st = !i in
    while !i < n && s.[!i] >= '0' && s.[!i] <= '9' && !i - st < 6 do incr i done;
    if !i = st then None else Some (int_of_string (String.sub s st (!i - st))) in
  let dots () = let d = ref 0 in while !i < n && s.[!i] = '.' do incr d; incr i done; !d in
  let duration len d =
    let quarter = 60. /. float !tempo in
    let base = quarter *. 4. /. float len in
    let rec add b k = if k = 0 then b else b +. add (b /. 2.) (k - 1) in
    add base d in
  let bad what = Error (Printf.sprintf "Bad music: %s at %d" what (!i + 1)) in
  let setting lo hi what f =
    match number () with
    | Some v when v >= lo && v <= hi -> f v; None
    | _ -> Some (bad (Printf.sprintf "%s from %d to %d" what lo hi)) in
  let rec go () =
    if !i >= n then Ok (List.rev !out)
    else begin
      let c = s.[!i] in
      incr i;
      let next = function None -> go () | Some e -> e in
      match c with
      | ' ' | '\t' -> go ()
      | 'A' .. 'G' | 'R' | 'N' ->
        let semis =
          if c = 'R' then Ok None
          else if c = 'N' then
            (match number () with
             | Some k when k >= 0 && k <= 96 -> Ok (if k = 0 then None else Some (k - 1 - 12 * (!octave - 1)))
             | _ -> Error "N and a number from 0 to 96")
          else begin
            let base = match c with 'C' -> 0 | 'D' -> 2 | 'E' -> 4 | 'F' -> 5 | 'G' -> 7 | 'A' -> 9 | _ -> 11 in
            let acc = if !i < n && (s.[!i] = '#' || s.[!i] = '+') then (incr i; 1)
              else if !i < n && s.[!i] = '-' then (incr i; -1) else 0 in
            Ok (Some (base + acc))
          end in
        (match semis with
         | Error e -> bad e
         | Ok semis ->
           let len = match (if c = 'N' then None else number ()) with Some l -> l | None -> !length in
           if len < 1 || len > 64 then bad "a length from 1 to 64"
           else begin
             let d = dots () in
             let secs = duration len d in
             let hz = match semis with
               | None -> 0.
               | Some k -> 440. *. Float.pow 2. (float ((!octave - 4) * 12 + k - 9) /. 12.) in
             let envelope = match !shape with Some sh -> Some (sh, !period) | None -> None in
             out := { hz; secs; volume = !volume; envelope; mix = !mix; noise = !noise } :: !out;
             go ()
           end)
      | 'O' -> next (setting 1 8 "an octave" (fun o -> octave := o))
      | 'L' -> next (setting 1 64 "a length" (fun l -> length := l))
      | 'T' -> next (setting 32 255 "a tempo" (fun t -> tempo := t))
      | 'V' -> next (setting 0 15 "a volume" (fun v -> volume := v; shape := None))
      | 'S' -> next (setting 0 15 "a shape" (fun v -> shape := Some v))
      | 'M' -> next (setting 1 65535 "a period" (fun v -> period := v))
      | 'X' -> next (setting 0 2 "X" (fun v -> mix := v))
      | 'Y' -> next (setting 0 31 "a noise" (fun v -> noise := v))
      | '<' -> if !octave > 1 then decr octave; go ()
      | '>' -> if !octave < 8 then incr octave; go ()
      | _ -> bad (Printf.sprintf "%c" c)
    end in
  go ()

let check mml = match parse mml with Ok _ -> None | Error e -> Some e
