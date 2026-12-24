(* The check of an ext2 disk that was not left clean (mynos-8byl.4,
   doc/decisions/ext2-system-disk.md, 3), for ext2fs at its start.

   Ours, and small: it puts right what ext2fs's own writes leave when the
   machine stops between two of them (ext2fs.ml, THE ORDER OF THE WRITES), and
   nothing else. Blocks and inodes marked and of nobody are freed; the counts
   (names, blocks, free ones) are made again; a folder moved half way has one
   name and the right ".."; a file that was growing ends where its size says;
   a file with something in it and without a name goes to /lost+found, as
   e2fsck does (it may be one whose removal was cut, or one a Linux machine
   had not named yet: who can say).

   On anything else (a block of two files, a number out of the disk, a name
   for a deleted file...) it changes NOTHING and says so: that is e2fsck's
   work. So it first reads everything, keeping what it would change, and only
   then writes; and each of its writes leaves a disk that it can check again,
   for a second cut in the middle.

   It reads the bitmaps, the inodes in use, the blocks of numbers and the
   directories: not what is in the files. It knows of a disk only [read] and
   [write], so that tests/ext2/checkimg.ml runs it on image files. *)

(* ---- little-endian fields (ext2fs's too) ---- *)

module Le = struct
  let set_u8 b i v = Bytes.set b i (Char.unsafe_chr (v land 0xFF))
  let set_u16 b i v = set_u8 b i v; set_u8 b (i + 1) (v lsr 8)
  let set_u32 b i v = set_u16 b i (v land 0xFFFF); set_u16 b (i + 2) (v lsr 16)
  let u8 b i = Char.code (Bytes.get b i)
  let u16 b i = u8 b i lor (u8 b (i + 1) lsl 8)

  (* OCaml's integers have 31 bits on i386: a number that does not fit there
     (a file of 1 GB and more, a block past the first 2^30) is no number to go
     on with *)
  exception Too_large
  let u32 b i =
    let high = u16 b (i + 2) in
    if Sys.int_size < 32 && high >= 0x4000 then raise Too_large;
    u16 b i lor (high lsl 16)

  (* seconds since 1970: 32 bits, that an int of i386 does not hold *)
  let set_time b i t =
    let high = int_of_float (t /. 65536.) in
    set_u16 b (i + 2) high; set_u16 b i (int_of_float (t -. float high *. 65536.))
end
open Le

type result =
  | Repaired of string                      (* what was put right; "": nothing was wrong *)
  | Left of string                          (* why it is not for us: nothing written *)

exception Stop of string
let stop fmt = Printf.ksprintf (fun s -> raise (Stop s)) fmt

(* bits, of blocks or of inodes *)
let bit b i = u8 b (i lsr 3) land (1 lsl (i land 7)) <> 0
let set_bit b i = set_u8 b (i lsr 3) (u8 b (i lsr 3) lor (1 lsl (i land 7)))
let clear_bit b i = set_u8 b (i lsr 3) (u8 b (i lsr 3) land lnot (1 lsl (i land 7)))
let ones = Array.init 256 (fun n -> let rec go n = if n = 0 then 0 else n land 1 + go (n lsr 1) in go n)

type folder = {
  dir : int;                                (* its inode *)
  places : int list;                        (* its blocks *)
  mutable above : int;                      (* what its ".." says *)
  mutable above_at : int;                   (* the block it is in *)
  mutable names : (int * int * int) list;   (* the names it has: in which folder, block, where there *)
  mutable subs : int;                       (* folders in it *)
  mutable empty : bool;
}

(* [sb], the superblock's 1024 bytes, is changed with the rest, and written by
   [write_super] last of all, clean. [read b n]: n blocks from b *)
let run ~(read : int -> int -> Bytes.t) ~(write : int -> Bytes.t -> unit) ~write_super ~now sb =
  try
    let revision = u32 sb 76 in
    let blocks_count = u32 sb 4 and inodes_count = u32 sb 0 and first_data_block = u32 sb 20 in
    let blocks_per_group = u32 sb 32 and inodes_per_group = u32 sb 40 in
    let first_inode = if revision = 0 then 11 else u32 sb 84 in
    let inode_size = if revision = 0 then 128 else u16 sb 88 in
    let compat = if revision = 0 then 0 else u32 sb 92 in
    let incompat = if revision = 0 then 0 else u32 sb 96 and ro_compat = if revision = 0 then 0 else u32 sb 100 in
    let block_size = 1024 lsl u32 sb 24 in
    let in_sectors = block_size / 512 in
    let numbers = block_size / 4 in
    if compat land lnot 0x3F <> 0 || incompat land lnot 0x2 <> 0 || ro_compat land lnot 0x3 <> 0 then
      stop "features this check does not know (0x%x, 0x%x, 0x%x)" compat incompat ro_compat;
    if revision > 0 && (u16 sb 232 <> 0 || u16 sb 234 <> 0) then stop "a list of orphans";
    if first_inode < 11 || first_inode > inodes_per_group then stop "the first inode is %d" first_inode;
    (* (below, a map of ours and one of the disk's are compared by bytes) *)
    if blocks_per_group land 7 <> 0 || inodes_per_group land 7 <> 0 then stop "groups of %d blocks" blocks_per_group;
    let groups = (blocks_count - first_data_block + blocks_per_group - 1) / blocks_per_group in
    if inodes_count <> groups * inodes_per_group then stop "%d inodes in %d groups" inodes_count groups;
    let read b n =
      if b < first_data_block || n < 1 || b > blocks_count - n then stop "block %d, out of the disk" b;
      read b n in

    (* what is to be written: whole blocks, each a copy that is changed *)
    let edits () : (int, Bytes.t) Hashtbl.t = Hashtbl.create 16 in
    let of_names = edits () and of_inodes = edits () and of_attributes = edits () in
    let edit t b = match Hashtbl.find_opt t b with
      | Some x -> x
      | None -> let x = read b 1 in Hashtbl.replace t b x; x in
    let write_all t = List.iter (fun b -> write b (Hashtbl.find t b)) (List.sort compare (Hashtbl.fold (fun b _ l -> b :: l) t [])) in

    (* what was put right, for the log *)
    let freed = ref 0 and files_freed = ref 0 and counts = ref 0 and saved = ref 0 and unnamed = ref 0
    and moved = ref 0 and shortened = ref 0 and unmarked = ref 0 in

    (* ---- the file system's own blocks ---- *)
    (* (a bit each, from the first on) *)
    let used = Bytes.make (blocks_count / 8 + 1) '\000' in
    let take what b =
      if b <= first_data_block || b >= blocks_count then stop "%s: block %d, out of the disk" (what ()) b;
      let i = b - first_data_block in
      if bit used i then stop "%s: block %d is somebody else's too" (what ()) b;
      set_bit used i in
    let leave b = clear_bit used (b - first_data_block) in
    let table_blocks = (32 * groups + block_size - 1) / block_size in
    let table = read (first_data_block + 1) table_blocks in
    let inode_blocks = (inodes_per_group * inode_size + block_size - 1) / block_size in
    let rec power n of_ = n = 1 || (n mod of_ = 0 && power (n / of_) of_) in
    let blocks_in g = min blocks_per_group (blocks_count - first_data_block - g * blocks_per_group) in
    let start g = first_data_block + g * blocks_per_group in
    for g = 0 to groups - 1 do
      let own () = Printf.sprintf "group %d" g in
      if ro_compat land 1 = 0 || g <= 1 || power g 3 || power g 5 || power g 7 then begin
        if g = 0 then set_bit used 0 else take own (start g);
        for i = 1 to table_blocks do take own (start g + i) done
      end;
      take own (u32 table (32 * g));
      take own (u32 table (32 * g + 4));
      let t = u32 table (32 * g + 8) in
      for i = 0 to inode_blocks - 1 do take own (t + i) done
    done;
    let block_maps = Array.init groups (fun g -> read (u32 table (32 * g)) 1) in
    let inode_maps = Array.init groups (fun g -> read (u32 table (32 * g + 4)) 1) in
    (* (its own inodes are in use, whatever the map says) *)
    for i = 0 to first_inode - 2 do set_bit inode_maps.(0) i done;

    (* ---- the inodes ---- *)
    (* of each inode in use: the names it says it has, those found, its kind
       (0: not in use) *)
    let known = Array.make groups Bytes.empty and folders_in = Array.make groups 0 in
    let group ino = (ino - 1) / inodes_per_group and index ino = (ino - 1) mod inodes_per_group in
    let place ino = 5 * index ino in
    let kind ino = let k = known.(group ino) in if Bytes.length k = 0 then 0 else u8 k (place ino + 4) in
    let named ino = u16 known.(group ino) (place ino + 2) in
    let name_more ino =
      let n = named ino in
      if n >= 65000 then stop "inode %d: more than 65000 names" ino;
      set_u16 known.(group ino) (place ino + 2) (n + 1) in
    let name_less ino = set_u16 known.(group ino) (place ino + 2) (named ino - 1) in
    let inode_at ino =
      let at = index ino * inode_size in
      u32 table (32 * group ino + 8) + at / block_size, at mod block_size in
    let folders : (int, folder) Hashtbl.t = Hashtbl.create 256 in
    let attributes : (int, int) Hashtbl.t = Hashtbl.create 16 in      (* a block of them, whose it is: how many *)

    (* the blocks under an inode's 15 numbers, each given to [own] (those of
       numbers too), the file's to [leaf]. What is from the file's [limit]-th
       on is taken out of the numbers (tables changed: [of_names]; the
       inode's own: [root] gives them to be changed) and not looked at *)
    let tree ~limit ~own ~leaf ~root ~first_numbers =
      let cut = ref false in
      let rec down b level at =
        own b;
        if level = 0 then leaf b
        else begin
          let t = match Hashtbl.find_opt of_names b with Some t -> t | None -> read b 1 in
          let span = if level = 1 then 1 else if level = 2 then numbers else numbers * numbers in
          let changed = ref false in
          for i = 0 to numbers - 1 do
            if u16 t (4 * i) <> 0 || u16 t (4 * i + 2) <> 0 then
              if at + i * span >= limit then (set_u32 t (4 * i) 0; changed := true)
              else down (u32 t (4 * i)) (level - 1) (at + i * span)
          done;
          if !changed then (cut := true; Hashtbl.replace of_names b t)
        end in
      let top i level at =
        if u16 first_numbers (4 * i) <> 0 || u16 first_numbers (4 * i + 2) <> 0 then
          if at >= limit then (set_u32 (root ()) (4 * i) 0; cut := true)
          else down (u32 first_numbers (4 * i)) level at in
      for i = 0 to 11 do top i 0 i done;
      top 12 1 12;
      top 13 2 (12 + numbers);
      if Sys.int_size > 32 || limit > 12 + numbers + numbers * numbers then top 14 3 (12 + numbers + numbers * numbers)
      else if u16 first_numbers 56 <> 0 || u16 first_numbers 58 <> 0 then (set_u32 (root ()) 56 0; cut := true);
      !cut in

    let size_of b at regular =
      if regular && (u16 b (at + 108) <> 0 || u16 b (at + 110) <> 0) then
        (if Sys.int_size < 40 then max_int else u32 b (at + 4) lor (u32 b (at + 108) lsl 32))
      else try u32 b (at + 4) with Too_large -> max_int in

    let look ino b at (table_block, table_at) =
      let what () = Printf.sprintf "inode %d" ino in
      let mode = u16 b at and links = u16 b (at + 26) in
      (* (its place in the block to be written, when something of it changes) *)
      let change () = edit of_inodes table_block in
      let first_numbers = Bytes.sub b (at + 40) 60 in
      let root = fun () -> stop "inode %d: a number to take away" ino in
      if ino < first_inode && ino <> 2 then
        (* the file system's own (1: the bad blocks, 7: the blocks kept for a
           larger table, 8: the journal): its blocks are, it stays as it is *)
        ignore (tree ~limit:max_int ~own:(take what) ~leaf:ignore ~root ~first_numbers)
      else if links = 0 then begin
        (* deleted; or marked, and never written *)
        clear_bit inode_maps.(group ino) (index ino);
        incr files_freed;
        if mode <> 0 && u16 b (at + 20) = 0 && u16 b (at + 22) = 0 then set_time (change ()) (table_at + 20) now
      end else begin
        let k = mode lsr 12 in
        if not (List.mem k [ 1; 2; 4; 6; 8; 10; 12 ]) then stop "inode %d: a mode of 0%o" ino mode;
        if u16 b (at + 34) land 0x5038 <> 0 || u16 b (at + 32) land 0x800 <> 0 || u16 b (at + 116) <> 0 then stop "inode %d: fields of ext4" ino;
        let n = float numbers and half i = float (u16 b i) +. 65536. *. float (u16 b (i + 2)) in
        if k = 8 && half (at + 108) *. 4294967296. +. half (at + 4) > (12. +. n +. n *. n +. n *. n *. n) *. float block_size then
          stop "inode %d: a size that no file has" ino;
        let info = if Bytes.length known.(group ino) > 0 then known.(group ino)
          else (let k = Bytes.make (5 * inodes_per_group) '\000' in known.(group ino) <- k; k) in
        set_u16 info (place ino) links;
        set_u8 info (place ino + 4) k;
        if k = 4 then folders_in.(group ino) <- folders_in.(group ino) + 1;
        let size = size_of b at (k = 8) in
        let mine = ref 0 and places = ref [] in
        let own b = take what b; incr mine in
        if k = 8 || k = 4 || (k = 10 && size >= 60) then begin
          if k = 4 && (size = 0 || size = max_int || size mod block_size <> 0) then stop "directory %d: a size of %d" ino size;
          if k = 10 && size > block_size then stop "inode %d: a link of %d bytes" ino size;
          let limit = if size = max_int then max_int else (size + block_size - 1) / block_size in
          (* (the inode's 15 numbers, in the block to be written) *)
          let fifteen = Bytes.copy first_numbers in
          if tree ~limit ~own ~leaf:(fun b -> if k = 4 then places := b :: !places) ~root:(fun () -> fifteen) ~first_numbers then begin
            incr shortened;
            if not (Bytes.equal fifteen first_numbers) then Bytes.blit fifteen 0 (change ()) (table_at + 40) 60
          end;
          if k = 4 then begin
            if List.length !places <> limit then stop "directory %d: a hole in it" ino;
            Hashtbl.replace folders ino { dir = ino; places = List.rev !places; above = 0; above_at = 0; names = []; subs = 0; empty = true }
          end
        end;
        let acl = u32 b (at + 104) in
        if acl <> 0 then begin
          incr mine;
          match Hashtbl.find_opt attributes acl with
          | Some n -> Hashtbl.replace attributes acl (n + 1)
          | None -> take what acl; Hashtbl.replace attributes acl 1
        end;
        let sectors = !mine * in_sectors in
        if u16 b (at + 28) <> sectors land 0xFFFF || u16 b (at + 30) <> sectors lsr 16 then begin
          set_u32 (change ()) (table_at + 28) sectors;
          incr counts
        end
      end in

    let in_block = block_size / inode_size in
    for g = 0 to groups - 1 do
      let first = u32 table (32 * g + 8) in
      let wanted n =                        (* the n-th block of its table has one in use *)
        let upto = min inodes_per_group ((n + 1) * in_block) in
        let rec any i = i < upto && (if i land 7 = 0 && u8 inode_maps.(g) (i lsr 3) = 0 then any (i + 8)
                                     else bit inode_maps.(g) i || any (i + 1)) in
        n < inode_blocks && any (n * in_block) in
      let rec go n =
        if n < inode_blocks then
          if not (wanted n) then go (n + 1)
          else begin
            let rec run k = if k < 32 && wanted (n + k) then run (k + 1) else k in
            let k = run 1 in
            let b = read (first + n) k in
            for i = n * in_block to min inodes_per_group ((n + k) * in_block) - 1 do
              if bit inode_maps.(g) i then
                look (g * inodes_per_group + i + 1) b ((i - n * in_block) * inode_size)
                  (first + i / in_block, i mod in_block * inode_size)
            done;
            go (n + k)
          end in
      go 0
    done;
    if kind 2 <> 4 then stop "its root is not a directory";

    (* ---- the names ---- *)
    let kind_byte = function 8 -> 1 | 4 -> 2 | 2 -> 3 | 6 -> 4 | 1 -> 5 | 12 -> 6 | 10 -> 7 | _ -> 0 in
    let lost = ref 0 in                     (* lost+found *)
    let entries block b f =
      let rec go i =
        if i < block_size then begin
          if i + 8 > block_size then stop "block %d: an entry cut" block;
          let ino = u32 b i and len = u16 b (i + 4) and n = u8 b (i + 6) in
          if len < 8 || len land 3 <> 0 || i + len > block_size || n + 8 > len then
            stop "block %d: an entry of %d bytes at %d" block len i;
          f i len ino n;
          go (i + len)
        end in
      go 0 in
    let names_of (d, nth, block) =
      let b = read block 1 in
      let count = ref 0 in
      entries block b (fun i _ ino n ->
          incr count;
          let dot = nth = 0 && !count <= 2 in
          if ino = 0 then (if dot then stop "directory %d: no . or .." d.dir)
          else begin
            let name = Bytes.sub_string b (i + 8) n in
            if dot <> (name = "." || name = "..") || (dot && name <> (if !count = 1 then "." else "..")) then
              stop "directory %d: . and .. are not where they should be" d.dir;
            if n = 0 || String.contains name '/' || String.contains name '\000' then stop "directory %d: a name that cannot be" d.dir;
            if ino > inodes_count || (ino < first_inode && ino <> 2) then stop "directory %d: %S is inode %d" d.dir name ino;
            let k = kind ino in
            if name = "." then (if ino <> d.dir then stop "directory %d: its . is %d" d.dir ino)
            else if dot then (d.above <- ino; d.above_at <- block)
            else begin
              if k = 0 then stop "directory %d: %S is of a deleted inode, %d" d.dir name ino;
              if ino = 2 then stop "directory %d: %S is the root" d.dir name;
              d.empty <- false;
              name_more ino;
              if d.dir = 2 && name = "lost+found" && k = 4 then lost := ino;
              if k = 4 then begin
                let sub = Hashtbl.find folders ino in
                sub.names <- (d.dir, block, i) :: sub.names;
                d.subs <- d.subs + 1
              end
            end;
            let byte = if incompat land 2 <> 0 then kind_byte (if dot then 4 else k) else 0 in
            if u8 b (i + 7) <> byte then
              if incompat land 2 = 0 then stop "directory %d: a name of %d bytes" d.dir (n + 256 * u8 b (i + 7))
              else (set_u8 (edit of_names block) (i + 7) byte; incr counts)
          end);
      if nth = 0 && !count < 2 then stop "directory %d: no . or .." d.dir in
    (* (in the order they are on the disk) *)
    Hashtbl.fold (fun _ d l -> snd (List.fold_left (fun (n, l) b -> n + 1, (d, n, b) :: l) (0, l) d.places)) folders []
    |> List.sort (fun (_, _, a) (_, _, b) -> compare a b)
    |> List.iter names_of;

    (* ---- the folders: one name each, and ".." the one above ---- *)
    let all_folders = Hashtbl.fold (fun _ d l -> d :: l) folders [] |> List.sort (fun a b -> compare a.dir b.dir) in
    let without_name = ref [] in
    List.iter (fun d ->
        if d.dir = 2 then (if d.above <> 2 then stop "the root's .. is %d" d.above)
        else begin
          (match d.names with
           | [ a; b ] ->
             (* moved, and the old name not taken away yet: it stays there,
                where its ".." says *)
             let up (p, _, _) = p in
             let gone = if up a = d.above then b else if up b = d.above then a
               else stop "directory %d has two names, and its .. is %d" d.dir d.above in
             let p, block, i = gone in
             set_u32 (edit of_names block) i 0;
             name_less d.dir;
             let above = Hashtbl.find folders p in
             above.subs <- above.subs - 1;
             d.names <- [ (if gone == a then b else a) ];
             incr moved
           | _ :: _ :: _ -> stop "directory %d has %d names" d.dir (List.length d.names)
           | _ -> ());
          match d.names with
          | [ (p, _, _) ] when p <> d.above ->
            set_u32 (edit of_names d.above_at) 12 p;
            d.above <- p;
            incr moved
          | _ -> ()
        end) all_folders;
    (* each is under the root *)
    let under = Hashtbl.create 256 in
    Hashtbl.replace under 2 ();
    List.iter (fun d ->
        let rec up d way =
          if not (Hashtbl.mem under d.dir) then
            match d.names with
            | [ (p, _, _) ] ->
              if List.mem p way then stop "directory %d is inside itself" p;
              up (Hashtbl.find folders p) (d.dir :: way);
              Hashtbl.replace under d.dir ()
            | _ -> if way <> [] || not d.empty then stop "directory %d has no name, and is not empty" d.dir in
        up d []) all_folders;

    (* ---- the inodes again: who has no name, and the counts ---- *)
    let release ino =
      let table_block, at = inode_at ino in
      let b = edit of_inodes table_block in
      let k = kind ino in
      if k = 8 || k = 4 || (k = 10 && size_of b at false >= 60) then
        ignore (tree ~limit:max_int ~own:leave ~leaf:ignore
                  ~root:(fun () -> stop "inode %d: a number to take away" ino) ~first_numbers:(Bytes.sub b (at + 40) 60));
      let acl = u32 b (at + 104) in
      if acl <> 0 then begin
        match Hashtbl.find_opt attributes acl with
        | Some 1 -> Hashtbl.remove attributes acl; leave acl
        | Some n -> Hashtbl.replace attributes acl (n - 1)
        | None -> ()
      end;
      set_u32 b (at + 4) 0; set_u16 b (at + 26) 0; set_u32 b (at + 28) 0; set_u32 b (at + 104) 0;
      if k = 8 then set_u32 b (at + 108) 0;
      Bytes.fill b (at + 40) 60 '\000';
      set_time b (at + 20) now;
      clear_bit inode_maps.(group ino) (index ino);
      set_u8 known.(group ino) (place ino + 4) 0;
      if k = 4 then folders_in.(group ino) <- folders_in.(group ino) - 1;
      incr files_freed in
    (* a name in lost+found; false if there is no room, or no lost+found *)
    let room n = (8 + n + 3) land lnot 3 in
    let find_again ino =
      let name = Printf.sprintf "#%d" ino in
      let n = String.length name in
      !lost <> 0 && begin
        let places = (Hashtbl.find folders !lost).places in
        let look block f =
          let b = match Hashtbl.find_opt of_names block with Some b -> b | None -> read block 1 in
          let r = ref None in
          entries block b (fun i len ino m -> if !r = None then r := f b i len ino m);
          !r in
        List.for_all (fun block ->
            look block (fun b i _ ino m -> if ino <> 0 && Bytes.sub_string b (i + 8) m = name then Some () else None) = None) places
        && List.exists (fun block ->
            match look block (fun _ i len ino m ->
                let used = if ino = 0 then 0 else room m in
                if len - used >= room n then Some (i, len, used) else None) with
            | None -> false
            | Some (i, len, had) ->
              let b = edit of_names block in
              if had > 0 then set_u16 b (i + 4) had;
              let i = i + had in
              set_u32 b i ino;
              set_u16 b (i + 4) (len - had);
              set_u8 b (i + 6) n;
              set_u8 b (i + 7) (if incompat land 2 <> 0 then kind_byte (kind ino) else 0);
              Bytes.blit_string name 0 b (i + 8) n;
              true) places
      end in
    for g = 0 to groups - 1 do
      if Bytes.length known.(g) > 0 then
        for i = 0 to inodes_per_group - 1 do
          let ino = g * inodes_per_group + i + 1 in
          let k = kind ino in
          if k <> 0 then begin
            let table_block, at = inode_at ino in
            let links = u16 known.(g) (place ino) in
            let should =
              if k = 4 then begin
                let d = Hashtbl.find folders ino in
                if ino <> 2 && d.names = [] then (without_name := ino :: !without_name; 0) else 2 + d.subs
              end else
                match named ino with
                | 0 ->
                  let b = match Hashtbl.find_opt of_inodes table_block with Some b -> b | None -> read table_block 1 in
                  if k = 8 && size_of b at true = 0 || k = 10 then (without_name := ino :: !without_name; 0)
                  else if find_again ino then (incr saved; 1)
                  (* (it stays, whole and without a name, till e2fsck gives it one) *)
                  else (incr unnamed; links)
                | n -> n in
            if should > 65000 then stop "inode %d: %d names" ino should;
            if should > 0 && should <> links then begin
              set_u16 (edit of_inodes table_block) (at + 26) should;
              incr counts
            end
          end
        done
    done;
    List.iter release !without_name;

    (* ---- the attributes: how many files each block of them is of ---- *)
    Hashtbl.iter (fun block n ->
        let b = read block 1 in
        if u16 b 0 <> 0 || u16 b 2 <> 0xEA02 then stop "block %d: not one of attributes" block;
        if u16 b 4 <> n land 0xFFFF || u16 b 6 <> n lsr 16 then (set_u32 (edit of_attributes block) 4 n; incr counts)) attributes;

    (* ---- the bitmaps and the counts ---- *)
    let free_blocks = ref 0 and free_inodes = ref 0 in
    let new_table = Bytes.copy table in
    let marked = ref [] and maps = ref [] in
    for g = 0 to groups - 1 do
      let old = block_maps.(g) in
      let fresh = Bytes.copy old and both = Bytes.copy old and n = blocks_in g in
      let more = ref false and free = ref 0 in
      let from = g * blocks_per_group / 8 in
      for k = 0 to (n + 7) / 8 - 1 do
        let here = if 8 * k + 8 <= n then 0xFF else 1 lsl (n land 7) - 1 in
        let ours = u8 used (from + k) land here and its = u8 old k land here in
        free := !free + ones.(here) - ones.(ours);
        if ours <> its then begin
          set_u8 fresh k ours;
          set_u8 both k (ours lor its);
          if ours land lnot its <> 0 then (more := true; unmarked := !unmarked + ones.(ours land lnot its));
          freed := !freed + ones.(its land lnot ours)
        end
      done;
      if !more then marked := (u32 table (32 * g), both) :: !marked;
      (* (past the last of the group: marked, as they are made) *)
      let past map n =
        if n < 8 * block_size then begin
          if n land 7 <> 0 then set_u8 map (n / 8) (u8 map (n / 8) lor (0xFF lsl (n land 7)));
          let k = (n + 7) / 8 in
          Bytes.fill map k (block_size - k) '\255'
        end in
      past fresh n;
      past inode_maps.(g) inodes_per_group;
      maps := (u32 table (32 * g), fresh) :: (u32 table (32 * g + 4), inode_maps.(g)) :: !maps;
      let inodes = ref inodes_per_group in
      for k = 0 to inodes_per_group / 8 - 1 do inodes := !inodes - ones.(u8 inode_maps.(g) k) done;
      set_u16 new_table (32 * g + 12) !free;
      set_u16 new_table (32 * g + 14) !inodes;
      set_u16 new_table (32 * g + 16) folders_in.(g);
      free_blocks := !free_blocks + !free;
      free_inodes := !free_inodes + !inodes
    done;
    if not (Bytes.equal table new_table) || u32 sb 12 <> !free_blocks || u32 sb 16 <> !free_inodes then incr counts;

    (* ---- all of it is right: now it is written ----
       What is used is marked before anything says that it is, and what is
       free is freed after nothing does: as ext2fs does *)
    List.iter (fun (at, b) -> write at b) !marked;
    write_all of_names;
    write_all of_inodes;
    write_all of_attributes;
    List.iter (fun (at, b) -> write at b) (List.rev !maps);
    write (first_data_block + 1) new_table;
    set_u32 sb 12 !free_blocks;
    set_u32 sb 16 !free_inodes;
    set_u16 sb 58 (u16 sb 58 lor 1);
    write_super sb;
    let some n one many = if n = 0 then [] else [ Printf.sprintf "%d %s" n (if n = 1 then one else many) ] in
    Repaired (String.concat ", " (List.concat [
        some !saved "file without a name put in /lost+found" "files without a name put in /lost+found";
        some !unnamed "file without a name left so" "files without a name left so";
        some !moved "folder's move settled" "folders' moves settled";
        some !shortened "file cut where its size says" "files cut where their size says";
        some !freed "block of nobody freed" "blocks of nobody freed";
        some !files_freed "inode of nobody freed" "inodes of nobody freed";
        some !unmarked "block in use marked" "blocks in use marked";
        some !counts "count put right" "counts put right" ]))
  with
  | Stop why -> Left why
  | Too_large -> Left "a number too large for this machine"
