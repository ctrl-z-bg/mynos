(* fmk: services/disks/fatmk.ml on a disk image file, for tests/disks/fatmk.sh.

     fmk IMAGE FIRST SECTORS [fat16|fat32|auto] [LABEL] [SPC]

   A FAT volume of SECTORS made at sector FIRST of IMAGE (FIRST also its
   hidden sectors); prints the layout, or "bad REASON" (exit 3). *)

let () =
  let a = Sys.argv in
  if Array.length a < 4 then (prerr_endline "usage: fmk IMAGE FIRST SECTORS [fat16|fat32|auto] [LABEL] [SPC]"; exit 2);
  let image = a.(1) and first = int_of_string a.(2) and total = int_of_string a.(3) in
  let kind = if Array.length a > 4 then (match a.(4) with
      | "fat16" -> Some Fatmk.Fat16 | "fat32" -> Some Fatmk.Fat32 | _ -> None) else None in
  let label = if Array.length a > 5 then a.(5) else "" in
  let spc = if Array.length a > 6 then Some (int_of_string a.(6)) else None in
  try
    let l = Fatmk.plan ?kind ?spc ~total ~hidden:first () in
    let ops = Fatmk.ops l ~label ~serial:"\x78\x56\x34\x12" ~stamp:(0x5E21, 0x6000) () in
    let oc = open_out_gen [ Open_wronly; Open_binary ] 0o644 image in
    let zeros = String.make (512 * 256) '\000' in
    List.iter (function
        | Fatmk.Data (at, s) -> seek_out oc ((first + at) * 512); output_string oc s
        | Fatmk.Zeros (at, n) ->
          seek_out oc ((first + at) * 512);
          let left = ref n in
          while !left > 0 do
            let k = min !left 256 in
            output oc (Bytes.unsafe_of_string zeros) 0 (k * 512);
            left := !left - k
          done) ops;
    close_out oc;
    print_endline (Fatmk.describe l)
  with Fatmk.Bad m -> Printf.printf "bad %s\n" m; exit 3
