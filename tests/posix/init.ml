(* POSIX in libmynos (mynos-otuj.2): init.byte on its RAM disk starts
   mountd, tmpfs, and the disk's driver with fatfs, then runs
   tests/posix/posix on /tmp and on the disk, and says how they ended. *)
let rec wait_for path tries =
  Sys.file_exists path || tries > 0 && (Mynos.sleep 0.1; wait_for path (tries - 1))

let rec mounted n = match Mynos.lookup "mount" with
  | _ -> ()
  | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.01; mounted (n - 1)
  | exception Mynos.Error _ -> ()

let ocamlrun ?(io = false) prog = ignore (Mynos.spawn ~io "ocamlrun" [| "ocamlrun"; prog |])

let run dir = match Mynos.wait (Mynos.spawn "posix" [| "posix"; dir |]) with
  | Mynos.Exited n -> n
  | _ -> 99

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  mounted 300;
  ocamlrun "tmpfs.byte";
  (* ata, or vblkd on AArch64: the other finds nothing and ends *)
  ignore (Mynos.spawn ~io:true "vblkd" [| "vblkd" |]);
  ocamlrun ~io:true "ata.byte";
  ocamlrun "fatfs.byte";
  ocamlrun ~io:true "pagerd.byte";
  ignore (wait_for "/tmp" 100);
  ignore (try Mynos.lookup "pager" with Mynos.Error _ -> Mynos.sleep 1.; 0);
  let a = run "/tmp" in
  let b = if wait_for "/home/user" 100 then run "/home/user" else 98 in
  (* dates, permissions, links (tests/ext2/links.c), each service its own *)
  let links args = ignore (Mynos.wait (Mynos.spawn "links" (Array.append [| "links" |] args))) in
  links [| "/tmp"; "/home/user" |];
  links [| "-fat"; "/home/user" |];
  (* the C library's own calls, in a program that makes none (mynos-hrgj) *)
  ignore (Mynos.wait (Mynos.spawn "alone" [| "alone"; "/tmp" |]));
  (* a program of init's that becomes "llmd" is not init's llmd (secretsd) *)
  ocamlrun "secretsd.byte";
  let rec there n = match Mynos.lookup "secrets" with
    | _ -> () | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; there (n - 1)
    | exception Mynos.Error _ -> () in
  there 100;
  let who name how = match Mynos.wait (Mynos.spawn "posix" [| name; how |]) with Mynos.Exited n -> n | _ -> 99 in
  let llmd = who "llmd" "--x-secret" in
  let thief = who "posix" "--x-steal" in
  Printf.printf "posix: secrets: init's llmd %d, one that became llmd %d: %s\n%!" llmd thief
    (if llmd = 7 && thief = 8 then "ok" else "FAIL");
  Mynos.sleep 1.5;                              (* the disk written *)
  Printf.printf "posix: ended with %d %d\n%!" a b
