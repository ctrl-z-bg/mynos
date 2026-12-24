(* checkimg IMAGE...: ext2fs's own check (services/ext2/ext2check.ml) on image
   files, on the host: what ext2fs does at its start with a disk that was not
   left clean. A line each: "IMAGE: repaired: WHAT", "IMAGE: left: WHY".
   checkimg -cut N IMAGE: stops after N of its writes (a power cut while it
   repairs). *)
open Ext2check.Le

exception Cut

let check ?(cut = max_int) file =
  let fd = Unix.openfile file [ Unix.O_RDWR ] 0 in
  Fun.protect ~finally:(fun () -> Unix.close fd) @@ fun () ->
  let read_at pos n =
    ignore (Unix.LargeFile.lseek fd pos Unix.SEEK_SET);
    let b = Bytes.make n '\000' in
    let rec go i = if i < n then match Unix.read fd b i (n - i) with 0 -> () | k -> go (i + k) in
    go 0; b in
  let left = ref cut in
  (* (as ext2fs's write_blocks: only the sectors that change, each a write) *)
  let write_at pos b =
    let old = read_at pos (Bytes.length b) in
    for k = 0 to Bytes.length b / 512 - 1 do
      if Bytes.sub b (512 * k) 512 <> Bytes.sub old (512 * k) 512 then begin
        if !left = 0 then raise Cut;
        decr left;
        ignore (Unix.LargeFile.lseek fd (Int64.add pos (Int64.of_int (512 * k))) Unix.SEEK_SET);
        assert (Unix.write fd b (512 * k) 512 = 512)
      end
    done in
  let sb = read_at 1024L 1024 in
  let size = 1024 lsl u32 sb 24 in
  let place b = Int64.mul (Int64.of_int b) (Int64.of_int size) in
  match Ext2check.run sb ~now:1.7e9 ~read:(fun b n -> read_at (place b) (n * size))
          ~write:(fun b data -> write_at (place b) data) ~write_super:(write_at 1024L) with
  | Ext2check.Repaired what -> Printf.printf "%s: repaired: %s\n%!" file what
  | Ext2check.Left why -> Printf.printf "%s: left: %s\n%!" file why
  | exception Cut -> Printf.printf "%s: cut\n%!" file

let () =
  match Array.to_list Sys.argv with
  | _ :: "-cut" :: n :: files -> List.iter (check ~cut:(int_of_string n)) files
  | _ :: files -> List.iter (fun f -> check f) files
  | [] -> ()
