(* RZX input recordings (rzx.mli): the header, then blocks, each an id
   byte and its length (a dword, the block's whole, its five bytes of
   header too). 0x10 the creator, 0x30 a snapshot, 0x80 the input; the
   others (0x20, 0x21: security) passed over. Little-endian throughout. *)

type frame = { fetches : int; ins : string }

type t = {
  creator : string;
  snapshot : (string * string) option;
  frames : frame array;
  tstates : int;
}

let u8 s i = Char.code s.[i]
let u16 s i = u8 s i lor (u8 s (i + 1) lsl 8)
let u32 s i = u16 s i lor (u16 s (i + 2) lsl 16)

(* an ASCIIZ of at most n bytes *)
let asciiz s i n =
  let n = min n (String.length s - i) in
  match String.index_from_opt s i '\000' with
  | Some j when j < i + n -> String.sub s i (j - i)
  | _ -> String.sub s i n

let unpack what flags data =
  if flags land 2 = 0 then data
  else try Inflate.zlib data with Inflate.Error m -> failwith (Printf.sprintf "RZX: its %s does not unpack: %s" what m)

(* the frames of an input block's data: each its fetches, its IN count
   and that many values; 65535: the last frame's values again *)
let frames_of data n =
  let out = Array.make n { fetches = 0; ins = "" } in
  let pos = ref 0 and last = ref "" in
  for k = 0 to n - 1 do
    if !pos + 4 > String.length data then failwith (Printf.sprintf "RZX: its frames end at %d of %d" k n);
    let fetches = u16 data !pos and cnt = u16 data (!pos + 2) in
    pos := !pos + 4;
    let ins =
      if cnt = 0xFFFF then !last
      else begin
        if !pos + cnt > String.length data then failwith (Printf.sprintf "RZX: frame %d's port values cut short" k);
        let v = String.sub data !pos cnt in
        pos := !pos + cnt; v
      end in
    last := ins;
    out.(k) <- { fetches; ins }
  done;
  out

let read s =
  if String.length s < 10 || String.sub s 0 4 <> "RZX!" then failwith "not an RZX (no RZX! signature)";
  let creator = ref "" and snapshot = ref None and frames = ref [] and done_ = ref false and tstates = ref (-1) in
  let pos = ref 10 in
  while not !done_ && !pos + 5 <= String.length s do
    let id = u8 s !pos and len = u32 s (!pos + 1) in
    if len < 5 || !pos + len > String.length s then failwith (Printf.sprintf "RZX: a block %02X of length %d at %d" id len !pos);
    let b = !pos in
    (match id with
     | 0x10 ->
       creator := Printf.sprintf "%s %d.%d" (asciiz s (b + 5) 20) (u16 s (b + 25)) (u16 s (b + 27))
     | 0x30 ->
       if !snapshot <> None then done_ := true      (* a second one: what follows is another run *)
       else begin
         let flags = u32 s (b + 5) in
         if flags land 1 <> 0 then failwith "RZX: its snapshot is an external file (not in the recording)";
         let ext = String.lowercase_ascii (asciiz s (b + 9) 4) in
         let data = unpack "snapshot" flags (String.sub s (b + 17) (len - 17)) in
         snapshot := Some (ext, data)
       end
     | 0x80 ->
       let n = u32 s (b + 5) and flags = u32 s (b + 14) in
       if !tstates < 0 then tstates := u32 s (b + 10);
       if flags land 1 <> 0 then failwith "RZX: its frames are encrypted (protected)";
       let data = unpack "frames" flags (String.sub s (b + 18) (len - 18)) in
       frames := frames_of data n :: !frames
     | _ -> ());
    pos := b + len
  done;
  { creator = !creator; snapshot = !snapshot; frames = Array.concat (List.rev !frames); tstates = max 0 !tstates }
