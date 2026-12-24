(* A disk's sectors, through a cache: see sectors.mli. (fatfs's until
   2026-12-24; ext2fs reads through it too) *)

let bps = Block.sector
let chunk_sectors = 2048                               (* 1 MB *)

(* The cache's sectors in slots of 1 MB buffers (made as they fill), not
   one OCaml block each: 64 MB of sectors, each with its table's and its
   queue's blocks, were 400000 blocks for the GC, and the Pi 500 read
   1 MB from the cache at 115 MB/s, not 135 (mynos-yd80). The slots are
   taken in turn (the oldest sector goes); slot_lba says which sector a
   slot holds (-1: none); a sector's slot is found in a table of ints
   (open addressing, twice the slots: never full) *)
type t = {
  dev : Block.t;
  base : int;
  max : int;                             (* sectors kept *)
  chunks : Bytes.t array;
  slot_lba : int array;
  mutable next_slot : int;
  tmask : int;
  tkey : int array;
  tslot : int array;
  owed : (int * Bytes.t) Queue.t;        (* writes the disk did not take, oldest first *)
  mutable why : string;
}

let make dev ~base =
  let max =
    let ram_sectors = try (Mynos.process_stats 0).Mynos.resident * 8 with _ -> 0 in
    let n = Stdlib.max 4096 (min 131072 (ram_sectors / 128)) in
    (n + chunk_sectors - 1) / chunk_sectors * chunk_sectors in
  let rec pow2 n = if n >= 2 * max then n else pow2 (2 * n) in
  let size = pow2 1 in
  { dev; base; max; chunks = Array.make (max / chunk_sectors) Bytes.empty; slot_lba = Array.make max (-1);
    next_slot = 0; tmask = size - 1; tkey = Array.make size (-1); tslot = Array.make size 0;
    owed = Queue.create (); why = "" }

let kb c = c.max / 2

let home c lba = (lba * 0x9E3779B) land c.tmask       (* (fits the i386's 31-bit ints) *)

(* the sector's slot, or -1 *)
let find c lba =
  let rec go i = let k = c.tkey.(i) in
    if k = lba then c.tslot.(i) else if k < 0 then -1 else go ((i + 1) land c.tmask) in
  go (home c lba)

(* a sector's entry taken out of the table; those after it, in the same
   run, moved back where a search finds them *)
let forget c lba =
  let rec at i = let k = c.tkey.(i) in
    if k = lba then i else if k < 0 then -1 else at ((i + 1) land c.tmask) in
  let i = at (home c lba) in
  if i >= 0 then begin
    c.tkey.(i) <- -1;
    let hole = ref i and j = ref ((i + 1) land c.tmask) in
    while c.tkey.(!j) >= 0 do
      let h = home c c.tkey.(!j) in
      (* stays if its home is in (hole, j], going round *)
      let stays = if !hole <= !j then h > !hole && h <= !j else h > !hole || h <= !j in
      if not stays then begin
        c.tkey.(!hole) <- c.tkey.(!j); c.tslot.(!hole) <- c.tslot.(!j); c.tkey.(!j) <- -1; hole := !j
      end;
      j := (!j + 1) land c.tmask
    done
  end

let chunk c s =
  let n = s / chunk_sectors in
  if c.chunks.(n) == Bytes.empty then c.chunks.(n) <- Bytes.create (chunk_sectors * bps);
  c.chunks.(n)

(* a copy of sector lba (bps bytes of b from off) kept *)
let put c lba b off =
  let s = match find c lba with
    | -1 ->
      let s = c.next_slot in
      c.next_slot <- (s + 1) mod c.max;
      if c.slot_lba.(s) >= 0 then forget c c.slot_lba.(s);
      c.slot_lba.(s) <- lba;
      let rec put i = if c.tkey.(i) < 0 then (c.tkey.(i) <- lba; c.tslot.(i) <- s)
        else put ((i + 1) land c.tmask) in
      put (home c lba);
      s
    | s -> s in
  Bytes.blit b off (chunk c s) (s mod chunk_sectors * bps) bps

let read c lba n =
  let out = Bytes.create (n * bps) in
  let i = ref 0 in
  while !i < n do
    match find c (lba + !i) with
    | s when s >= 0 ->
      Bytes.blit (chunk c s) (s mod chunk_sectors * bps) out (!i * bps) bps;
      incr i
    | _ ->
      (* the run of missing sectors from here: one request *)
      let j = ref (!i + 1) in
      while !j < n && !j - !i < 64 && find c (lba + !j) < 0 do incr j done;
      let data = Bytes.unsafe_of_string (Block.read c.dev (c.base + lba + !i) (!j - !i)) in
      for k = !i to !j - 1 do
        put c (lba + k) data ((k - !i) * bps);
        Bytes.blit data ((k - !i) * bps) out (k * bps) bps
      done;
      i := !j
  done;
  (* (what is owed is newer than the disk, and may have left the cache) *)
  Queue.iter (fun (l, b) ->
      let from = max lba l and upto = min (lba + n) (l + Bytes.length b / bps) in
      if from < upto then Bytes.blit b ((from - l) * bps) out ((from - lba) * bps) ((upto - from) * bps)) c.owed;
  out

let kept c lba b = for k = 0 to Bytes.length b / bps - 1 do put c (lba + k) b (k * bps) done
let to_disk c lba b = Block.write c.dev (c.base + lba) (Bytes.to_string b)

let owes c = Queue.length c.owed
let why c = c.why

let write c lba b =
  if owes c > 0 then failwith c.why;
  to_disk c lba b;
  kept c lba b

let write_owing c lba b =
  let owe () = Queue.add (lba, Bytes.copy b) c.owed in
  if owes c > 0 then owe ()
  else (try to_disk c lba b with
      | Failure m -> c.why <- m; owe ()
      | Mynos.Error (f, e) -> c.why <- Printf.sprintf "io: %s: %s" f (Mynos.error_name e); owe ());
  kept c lba b

let settle c =
  try
    while owes c > 0 do
      let lba, b = Queue.peek c.owed in
      to_disk c lba b;
      ignore (Queue.pop c.owed)
    done;
    true
  with Failure _ | Mynos.Error _ -> false
