(* Euterpe's WAV files (doc/decisions/daw.md): read and written, no input
   or output here (the caller reads the bytes: Cache).

   Read: RIFF and RF64 (a file over 4 GB: a gig's whole length, its data
   size in the ds64 chunk), PCM 8-bit unsigned, 16, 24, 32-bit signed,
   floats of 32 and 64 bits, WAVE_FORMAT_EXTENSIBLE's the same; any
   number of channels. Written: 16 or 24-bit PCM, or 32-bit floats, RIFF
   (RF64 past 4 GB). *)

type format = Int | Float

type info = {
  channels : int;
  rate : int;
  bits : int;              (* 8, 16, 24, 32; floats 32, 64 *)
  format : format;
  data_offset : int;       (* where the samples begin in the file *)
  frames : int;            (* how many frames there are *)
}

let u16 s o = Char.code s.[o] lor (Char.code s.[o + 1] lsl 8)
let u32 s o = u16 s o lor (u16 s (o + 2) lsl 16)
(* (sizes: Int64, a 4 GB file's past a 31-bit int) *)
let u32L s o = Int64.logand (Int64.of_int32 (String.get_int32_le s o)) 0xFFFFFFFFL
let u64L s o = String.get_int64_le s o

let bytes_per_frame i = i.channels * (i.bits / 8)

(* the header, from [read off len] (the file's bytes there, fewer at its
   end) and the file's size: its info, or why not. The chunks before the
   samples are near the start (their offsets ints); the sizes Int64 *)
let parse ~(read : int -> int -> string) ~(size : int64) =
  let open Int64 in
  let h = read 0 12 in
  if String.length h < 12 then Error "not a WAV file: too short"
  else
    let riff = String.sub h 0 4 and wave = String.sub h 8 4 in
    if (riff <> "RIFF" && riff <> "RF64") || wave <> "WAVE" then Error "not a WAV file"
    else begin
      let fmt = ref None and data = ref None and ds64 = ref None in
      let rec chunks off =
        if compare (of_int (off + 8)) size <= 0 && !data = None then begin
          let c = read off 8 in
          if String.length c = 8 then begin
            let id = String.sub c 0 4 and len = u32L c 4 in
            let left = sub size (of_int (off + 8)) in
            (match id with
             | "fmt " -> fmt := Some (read (off + 8) (to_int (min len 40L)))
             | "ds64" -> let d = read (off + 8) 28 in if String.length d >= 16 then ds64 := Some (u64L d 8)
             | "data" ->
               let len = if equal len 0xFFFFFFFFL then (match !ds64 with Some n -> n | None -> left) else len in
               data := Some (off + 8, min len left)
             | _ -> ());
            (* (a chunk before the samples past an int's reach: not a file of ours) *)
            let next = add (of_int (off + 8)) (add len (logand len 1L)) in
            if !data = None && compare next (of_int Stdlib.max_int) < 0 then chunks (to_int next)
          end
        end in
      chunks 12;
      match !fmt, !data with
      | None, _ -> Error "a WAV file without its format"
      | _, None -> Error "a WAV file without samples"
      | Some f, Some (off, len) ->
        if String.length f < 16 then Error "a WAV file's format too short"
        else
          let tag = u16 f 0 and channels = u16 f 2 and rate = Stdlib.min (to_int (u32L f 4)) 10_000_000 and bits = u16 f 14 in
          let tag = if tag = 0xFFFE && String.length f >= 26 then u16 f 24 else tag in
          let format = match tag, bits with
            | 1, (8 | 16 | 24 | 32) -> Some Int
            | 3, (32 | 64) -> Some Float
            | _ -> None in
          match format with
          | None -> Error (Printf.sprintf "a WAV file's samples not read (format %d, %d bits)" tag bits)
          | Some _ when channels < 1 || rate < 1 -> Error "a WAV file without channels or rate"
          | Some format ->
            let i = { channels; rate; bits; format; data_offset = off; frames = 0 } in
            Ok { i with frames = to_int (div len (of_int (bytes_per_frame i))) }
    end

(* frames decoded: [n] frames of [s] (from [o]) into [out] from [at],
   interleaved, as floats in -1 .. 1 *)
let decode i s o n (out : float array) at =
  let k = n * i.channels in
  (match i.format, i.bits with
   | Int, 8 -> for j = 0 to k - 1 do out.(at + j) <- float (Char.code s.[o + j] - 128) /. 128. done
   | Int, 16 ->
     for j = 0 to k - 1 do
       let v = u16 s (o + 2 * j) in
       out.(at + j) <- float (if v >= 0x8000 then v - 0x10000 else v) /. 32768.
     done
   | Int, 24 ->
     for j = 0 to k - 1 do
       let p = o + 3 * j in
       let v = Char.code s.[p] lor (Char.code s.[p + 1] lsl 8) lor (Char.code s.[p + 2] lsl 16) in
       out.(at + j) <- float (if v >= 0x800000 then v - 0x1000000 else v) /. 8388608.
     done
   | Int, 32 ->
     for j = 0 to k - 1 do
       out.(at + j) <- Int32.to_float (String.get_int32_le s (o + 4 * j)) /. 2147483648.
     done
   | Float, 32 -> for j = 0 to k - 1 do out.(at + j) <- Int32.float_of_bits (String.get_int32_le s (o + 4 * j)) done
   | Float, 64 -> for j = 0 to k - 1 do out.(at + j) <- Int64.float_of_bits (String.get_int64_le s (o + 8 * j)) done
   | _ -> invalid_arg "Wav.decode")

(* ---- writing ---- *)

type depth = Pcm16 | Pcm24 | Float32

let depth_bits = function Pcm16 -> 16 | Pcm24 -> 24 | Float32 -> 32

(* the header for [frames] frames (RF64 past 4 GB, or [rf64]: its length
   not known yet, the header written again at the end the same size) *)
let header ?(rf64 = false) ~depth ~channels ~rate ~frames () =
  let bits = depth_bits depth in
  let block = channels * bits / 8 in
  let data = Int64.mul (Int64.of_int frames) (Int64.of_int block) in
  let rf64 = rf64 || Int64.compare (Int64.add data 36L) 0xFFFFFFFFL > 0 in
  let b = Buffer.create 80 in
  let add32L v = Buffer.add_int32_le b (Int64.to_int32 v) in           (* (its low 32 bits) *)
  let add32 v = add32L (Int64.of_int v) in
  let add16 v = Buffer.add_uint16_le b v in
  Buffer.add_string b (if rf64 then "RF64" else "RIFF");
  add32L (if rf64 then 0xFFFFFFFFL else Int64.add 36L data);
  Buffer.add_string b "WAVE";
  if rf64 then begin
    Buffer.add_string b "ds64"; add32 28;
    Buffer.add_int64_le b (Int64.add 72L data);
    Buffer.add_int64_le b data;
    Buffer.add_int64_le b (Int64.of_int frames);
    add32 0
  end;
  Buffer.add_string b "fmt "; add32 16;
  add16 (if depth = Float32 then 3 else 1); add16 channels; add32 rate;
  add32 (rate * block); add16 block; add16 bits;
  Buffer.add_string b "data"; add32L (if rf64 then 0xFFFFFFFFL else data);
  Buffer.contents b

(* [n] interleaved samples of [a] (from [at]) encoded; for integers on the
   scale decoding uses (x 32768, x 8388608: a file read and written at
   unity is the same bytes), clipped at the largest; 16 bits with
   triangular dither ([dither]: uniform numbers in 0 .. 1; none: 0.5) *)
let encode ?(dither = fun () -> 0.5) depth (a : float array) at n =
  let clip x = if x > 1. then 1. else if x < -1. then -1. else x in
  match depth with
  | Pcm16 ->
    let b = Bytes.create (2 * n) in
    for j = 0 to n - 1 do
      let d = dither () -. dither () in
      let v = int_of_float (Float.round (clip a.(at + j) *. 32768. +. d)) in
      let v = if v > 32767 then 32767 else if v < -32768 then -32768 else v in
      Bytes.set_int16_le b (2 * j) v
    done;
    Bytes.unsafe_to_string b
  | Pcm24 ->
    let b = Bytes.create (3 * n) in
    for j = 0 to n - 1 do
      let v = int_of_float (Float.round (clip a.(at + j) *. 8388608.)) in
      let v = (if v > 8388607 then 8388607 else v) land 0xFFFFFF in
      let o = 3 * j in
      Bytes.unsafe_set b o (Char.unsafe_chr (v land 0xFF));
      Bytes.unsafe_set b (o + 1) (Char.unsafe_chr ((v lsr 8) land 0xFF));
      Bytes.unsafe_set b (o + 2) (Char.unsafe_chr (v lsr 16))
    done;
    Bytes.unsafe_to_string b
  | Float32 ->
    let b = Bytes.create (4 * n) in
    for j = 0 to n - 1 do Bytes.set_int32_le b (4 * j) (Int32.bits_of_float a.(at + j)) done;
    Bytes.unsafe_to_string b
