(* tests/bench/maps, in a boot of its own: init.byte starts mountd, tmpfs,
   the disk's driver with fatfs, and pagerd, then runs it on a library's
   file on the RAM disk, on tmpfs and on the FAT disk. *)
let rec wait_for path tries =
  Sys.file_exists path || tries > 0 && (Mynos.sleep 0.1; wait_for path (tries - 1))

let rec up name n = match Mynos.lookup name with
  | _ -> true
  | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; up name (n - 1)
  | exception Mynos.Error _ -> false

let ocamlrun ?(io = false) prog = ignore (Mynos.spawn ~io "ocamlrun" [| "ocamlrun"; prog |])

let copy a b =
  let s = In_channel.with_open_bin a In_channel.input_all in
  Out_channel.with_open_bin b (fun oc -> output_string oc s)

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (up "mount" 100);
  ocamlrun "tmpfs.byte";
  ignore (Mynos.spawn ~io:true "vblkd" [| "vblkd" |]);
  ocamlrun ~io:true "ata.byte";
  ocamlrun "fatfs.byte";
  ocamlrun ~io:true "pagerd.byte";
  ignore (wait_for "/tmp" 100 && wait_for "/home/user" 100 && up "pager" 100);
  copy "/lib.so" "/tmp/lib.so";
  copy "/lib.so" "/home/user/lib.so";
  Mynos.sleep 1.5;
  ignore (Mynos.wait (Mynos.spawn "maps" [| "maps"; "/lib.so"; "/tmp/lib.so"; "/home/user/lib.so" |]))
