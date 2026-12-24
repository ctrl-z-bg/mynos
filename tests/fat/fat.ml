(* FAT test (mynos-rf4): init.byte starts the ATA driver and fatfs (both in
   OCaml), then uses /home/user through the standard library only. The disk
   images are made by mkfs.fat and mtools (Makefile); tools/run-tests.sh
   checks them afterwards with fsck.fat and mtools. *)

let check what ok =
  Printf.printf "fat: %-44s %s\n%!" what (if ok then "ok" else "FAIL");
  ok

let read f = In_channel.with_open_bin f In_channel.input_all
let write f s = Out_channel.with_open_bin f (fun oc -> output_string oc s)

let rec wait_for path tries =
  if Sys.file_exists path || tries = 0 then ()
  else (Mynos.sleep 0.1; wait_for path (tries - 1))

let fails f = match f () with _ -> false | exception Sys_error _ -> true

let () =
  let ok = ref true in
  let ( &&& ) r b = r := !r && b in
  (* the disk's driver: ata, or vblkd on AArch64's virt (no IDE there);
     the other finds nothing and ends *)
  (* mountd first: /tmp and /home/user are its, from /etc/fstab (mynos-ewyy.1) *)
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  (let rec mounted n = match Mynos.lookup "mount" with
     | _ -> () | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.01; mounted (n - 1)
     | exception Mynos.Error _ -> () in mounted 300);
  ignore (Mynos.spawn ~io:true "vblkd" [| "vblkd" |]);
  List.iter (fun p -> ignore (Mynos.spawn ~io:(p = "ata.byte") "ocamlrun" [| "ocamlrun"; p |]))
    [ "ata.byte"; "fatfs.byte" ];
  wait_for "/home/user" 100;
  ok &&& check "/home/user is a directory" (Sys.is_directory "/home/user");
  let root = Sys.readdir "/home/user" in
  Array.sort compare root;
  ok &&& check "list the root (8.3 and long names)"
    (Array.to_list root = [ "Makefile"; "docs"; "hello.txt" ]);
  ok &&& check "read a file" (read "/home/user/hello.txt" = "Hello from a FAT disk!\n");
  ok &&& check "read in a subdirectory, long name"
    (read "/home/user/docs/A long file name.txt" = "Long names work.\n");
  ok &&& check "names are case-insensitive" (Sys.file_exists "/home/user/HELLO.TXT");
  ok &&& check "read 100 KB across clusters"
    (read "/home/user/docs/big.bin" = String.init 100_000 (fun i -> Char.chr (i mod 253)));
  (* writing *)
  write "/home/user/new.ml" "let answer = 42\n";
  ok &&& check "create and read back" (read "/home/user/new.ml" = "let answer = 42\n");
  Out_channel.with_open_gen [ Open_append; Open_wronly ] 0 "/home/user/new.ml"
    (fun oc -> output_string oc "let more = 1\n");
  ok &&& check "append" (read "/home/user/new.ml" = "let answer = 42\nlet more = 1\n");
  ok &&& check "O_EXCL: an existing file is not created again"
    (fails (fun () -> open_out_gen [ Open_creat; Open_excl; Open_wronly ] 0o644 "/home/user/new.ml")
     && read "/home/user/new.ml" = "let answer = 42\nlet more = 1\n");
  let big = String.init 70_000 (fun i -> Char.chr (i * 7 mod 256)) in
  write "/home/user/big.dat" big;
  ok &&& check "write 70 KB and read it back" (read "/home/user/big.dat" = big);
  write "/home/user/big.dat" "short";
  ok &&& check "truncate on rewrite" (read "/home/user/big.dat" = "short");
  Sys.mkdir "/home/user/projects" 0o755;
  write "/home/user/projects/A Longer Name Than Eight.txt" "nested\n";
  ok &&& check "mkdir, long name in it"
    (Sys.readdir "/home/user/projects" = [| "A Longer Name Than Eight.txt" |]
     && read "/home/user/projects/A Longer Name Than Eight.txt" = "nested\n");
  for i = 1 to 40 do write (Printf.sprintf "/home/user/projects/file%02d.txt" i) "x" done;
  ok &&& check "a directory grows past one cluster"
    (Array.length (Sys.readdir "/home/user/projects") = 41);
  for i = 1 to 40 do Sys.remove (Printf.sprintf "/home/user/projects/file%02d.txt" i) done;
  Sys.remove "/home/user/big.dat";
  ok &&& check "remove files" (not (Sys.file_exists "/home/user/big.dat"));
  ok &&& check "rmdir of a non-empty directory fails"
    (fails (fun () -> Sys.rmdir "/home/user/projects"));
  Sys.mkdir "/home/user/empty" 0o755;
  Sys.rmdir "/home/user/empty";
  ok &&& check "rmdir" (not (Sys.file_exists "/home/user/empty"));
  ok &&& check "a missing file" (fails (fun () -> read "/home/user/nothing"));
  (* a directory does not go inside itself, however deep *)
  let into target = match Sys.rename "/home/user/self" target with
    | () -> false | exception Sys_error _ -> true in
  Sys.mkdir "/home/user/self" 0o755; Sys.mkdir "/home/user/self/a" 0o755; Sys.mkdir "/home/user/self/a/b" 0o755;
  ok &&& check "a directory moved inside itself is refused"
    (into "/home/user/self/x" && into "/home/user/self/a/x" && into "/home/user/SELF/a/b/x"
     && Sys.file_exists "/home/user/self/a/b");
  Sys.rmdir "/home/user/self/a/b"; Sys.rmdir "/home/user/self/a"; Sys.rmdir "/home/user/self";
  (* a rename that changes only the case keeps the file *)
  Out_channel.with_open_bin "/home/user/case.txt" (fun oc -> output_string oc "kept");
  Sys.rename "/home/user/case.txt" "/home/user/CASE.txt";
  ok &&& check "rename to the same name in other letters"
    (read "/home/user/CASE.txt" = "kept" && Array.mem "CASE.txt" (Sys.readdir "/home/user"));
  (* a path of 178 characters inside /home/user (at most 63 until 2026-12,
     mynos-qm03), also as the current directory; one of 332 (at most 255
     until 2026-12-24); one past 1023 is refused, and says why *)
  let d1 = "/home/user/A directory with a rather long name, to make the path long" in
  let d2 = d1 ^ "/and another one inside it, again with a name of some length" in
  let name = "and finally the file itself, whose name is long as well.txt" in
  Sys.mkdir d1 0o755;
  Sys.mkdir d2 0o755;
  write (d2 ^ "/" ^ name) "deep\n";
  ok &&& check "a path of 178 characters"
    (read (d2 ^ "/" ^ name) = "deep\n" && Sys.readdir d2 = [| name |]);
  Sys.chdir d2;
  ok &&& check "the current directory there, a relative name"
    (Sys.getcwd () = d2 && read name = "deep\n");
  Sys.chdir "/";
  let x = String.make 200 'x' in
  write (d2 ^ "/" ^ x) "far\n";
  ok &&& check "a path past 255 characters" (read (d2 ^ "/" ^ x) = "far\n" && Array.length (Sys.readdir d2) = 2);
  Sys.remove (d2 ^ "/" ^ x);
  ok &&& check "a path past 1023 characters is refused"
    (match write (String.concat "/" (d2 :: List.init 5 (fun _ -> x))) "x" with
     | () -> false
     | exception Sys_error e -> String.ends_with ~suffix:"too long" e);
  (* a file open twice (mynos-jk1q: a script's sh and its programs, all
     writing to sh's output): each had its own idea of the file's size and
     clusters, and wrote over the other; fsck.fat, after this, finds the
     clusters that were lost *)
  let append f = open_out_gen [ Open_wronly; Open_append; Open_creat; Open_binary ] 0o644 f in
  let say oc s = output_string oc s; flush oc in
  let a = append "/home/user/shared.txt" in
  let b = append "/home/user/shared.txt" in
  say a "a1\n"; say b "b1\n"; say a "a2\n"; say b "b2\n";
  ok &&& check "two appending to a new file" (read "/home/user/shared.txt" = "a1\nb1\na2\nb2\n");
  let k = String.make 9000 'k' and l = String.make 9000 'l' in
  say a k; say b l; say a "end\n";
  ok &&& check "and past a cluster" (read "/home/user/shared.txt" = "a1\nb1\na2\nb2\n" ^ k ^ l ^ "end\n");
  (* emptied by a third: the two go on from its start; another file takes the
     clusters given back, and keeps its contents *)
  close_out (open_out_bin "/home/user/shared.txt");
  write "/home/user/other.txt" (k ^ l);
  say a "again a\n"; say b "again b\n";
  ok &&& check "emptied while open" (read "/home/user/shared.txt" = "again a\nagain b\n"
                                     && read "/home/user/other.txt" = k ^ l);
  let r = open_in_bin "/home/user/shared.txt" in
  say a "more\n";
  ok &&& check "a reader sees what is added" (In_channel.input_all r = "again a\nagain b\nmore\n");
  close_in r; close_out a; close_out b;
  (* written in part, at places that are not a sector's or a cluster's
     start: fatfs writes only the sectors the data is in (mynos-yd80), and
     keeps the rest of a sector, zeros past the end of the file *)
  let m = ref (Bytes.of_string (String.init 50_000 (fun i -> Char.chr (i * 13 mod 251)))) in
  write "/home/user/parts.dat" (Bytes.to_string !m);
  let poke pos s =
    let oc = open_out_gen [ Open_wronly; Open_binary ] 0o644 "/home/user/parts.dat" in
    seek_out oc pos; output_string oc s; close_out oc;
    let len = max (Bytes.length !m) (pos + String.length s) in
    if len > Bytes.length !m then begin
      let b = Bytes.make len '\000' in
      Bytes.blit !m 0 b 0 (Bytes.length !m);
      m := b
    end;
    Bytes.blit_string s 0 !m pos (String.length s) in
  poke 100 (String.make 10 'a');
  poke 511 "bc";
  poke 1000 (String.make 3000 'd');
  poke 5 (String.init 20_000 (fun i -> Char.chr (i mod 7 + 48)));
  ok &&& check "written in part, inside the file" (read "/home/user/parts.dat" = Bytes.to_string !m);
  poke 49_990 (String.make 30 'e');
  poke 60_000 (String.make 100 'f');
  poke 60_050 (String.make 1000 'g');
  ok &&& check "past its end, zeros in between" (read "/home/user/parts.dat" = Bytes.to_string !m);
  let oc = open_out_bin "/home/user/pieces.dat" in
  let expect = Buffer.create 40_000 in
  for i = 0 to 49 do
    let s = String.make 777 (Char.chr (65 + i mod 26)) in
    output_string oc s; flush oc; Buffer.add_string expect s
  done;
  close_out oc;
  ok &&& check "appended in pieces of 777 bytes" (read "/home/user/pieces.dat" = Buffer.contents expect);
  (* written, flushed, never closed (as by a program that ends without
     closing it): fatfs puts its entry and the FAT on the disk within a
     second (its ticker); run-tests.sh reads it with mtools afterwards *)
  let oc = open_out_bin "/home/user/open.txt" in
  output_string oc "written, never closed\n"; flush oc;
  print_endline (if !ok then "fat: all checks passed" else "fat: FAIL");
  Mynos.sleep 3.0
