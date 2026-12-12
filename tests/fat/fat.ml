(* FAT test (mynos-rf4): init.byte starts the ATA driver and fatfs (both in
   OCaml), then uses /disk through the standard library only. The disk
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
  ignore (Mynos.spawn ~io:true "vblkd" [| "vblkd" |]);
  List.iter (fun p -> ignore (Mynos.spawn ~io:(p = "ata.byte") "ocamlrun" [| "ocamlrun"; p |]))
    [ "ata.byte"; "fatfs.byte" ];
  wait_for "/disk" 100;
  ok &&& check "/disk is a directory" (Sys.is_directory "/disk");
  let root = Sys.readdir "/disk" in
  Array.sort compare root;
  ok &&& check "list the root (8.3 and long names)"
    (Array.to_list root = [ "Makefile"; "docs"; "hello.txt" ]);
  ok &&& check "read a file" (read "/disk/hello.txt" = "Hello from a FAT disk!\n");
  ok &&& check "read in a subdirectory, long name"
    (read "/disk/docs/A long file name.txt" = "Long names work.\n");
  ok &&& check "names are case-insensitive" (Sys.file_exists "/disk/HELLO.TXT");
  ok &&& check "read 100 KB across clusters"
    (read "/disk/docs/big.bin" = String.init 100_000 (fun i -> Char.chr (i mod 253)));
  (* writing *)
  write "/disk/new.ml" "let answer = 42\n";
  ok &&& check "create and read back" (read "/disk/new.ml" = "let answer = 42\n");
  Out_channel.with_open_gen [ Open_append; Open_wronly ] 0 "/disk/new.ml"
    (fun oc -> output_string oc "let more = 1\n");
  ok &&& check "append" (read "/disk/new.ml" = "let answer = 42\nlet more = 1\n");
  ok &&& check "O_EXCL: an existing file is not created again"
    (fails (fun () -> open_out_gen [ Open_creat; Open_excl; Open_wronly ] 0o644 "/disk/new.ml")
     && read "/disk/new.ml" = "let answer = 42\nlet more = 1\n");
  let big = String.init 70_000 (fun i -> Char.chr (i * 7 mod 256)) in
  write "/disk/big.dat" big;
  ok &&& check "write 70 KB and read it back" (read "/disk/big.dat" = big);
  write "/disk/big.dat" "short";
  ok &&& check "truncate on rewrite" (read "/disk/big.dat" = "short");
  Sys.mkdir "/disk/projects" 0o755;
  write "/disk/projects/A Longer Name Than Eight.txt" "nested\n";
  ok &&& check "mkdir, long name in it"
    (Sys.readdir "/disk/projects" = [| "A Longer Name Than Eight.txt" |]
     && read "/disk/projects/A Longer Name Than Eight.txt" = "nested\n");
  for i = 1 to 40 do write (Printf.sprintf "/disk/projects/file%02d.txt" i) "x" done;
  ok &&& check "a directory grows past one cluster"
    (Array.length (Sys.readdir "/disk/projects") = 41);
  for i = 1 to 40 do Sys.remove (Printf.sprintf "/disk/projects/file%02d.txt" i) done;
  Sys.remove "/disk/big.dat";
  ok &&& check "remove files" (not (Sys.file_exists "/disk/big.dat"));
  ok &&& check "rmdir of a non-empty directory fails"
    (fails (fun () -> Sys.rmdir "/disk/projects"));
  Sys.mkdir "/disk/empty" 0o755;
  Sys.rmdir "/disk/empty";
  ok &&& check "rmdir" (not (Sys.file_exists "/disk/empty"));
  ok &&& check "a missing file" (fails (fun () -> read "/disk/nothing"));
  (* a directory does not go inside itself, however deep *)
  let into target = match Sys.rename "/disk/self" target with
    | () -> false | exception Sys_error _ -> true in
  Sys.mkdir "/disk/self" 0o755; Sys.mkdir "/disk/self/a" 0o755; Sys.mkdir "/disk/self/a/b" 0o755;
  ok &&& check "a directory moved inside itself is refused"
    (into "/disk/self/x" && into "/disk/self/a/x" && into "/disk/SELF/a/b/x"
     && Sys.file_exists "/disk/self/a/b");
  Sys.rmdir "/disk/self/a/b"; Sys.rmdir "/disk/self/a"; Sys.rmdir "/disk/self";
  (* a rename that changes only the case keeps the file *)
  Out_channel.with_open_bin "/disk/case.txt" (fun oc -> output_string oc "kept");
  Sys.rename "/disk/case.txt" "/disk/CASE.txt";
  ok &&& check "rename to the same name in other letters"
    (read "/disk/CASE.txt" = "kept" && Array.mem "CASE.txt" (Sys.readdir "/disk"));
  (* a path of 178 characters inside /disk (at most 63 until 2026-12,
     mynos-qm03), also as the current directory; one past 255 is refused *)
  let d1 = "/disk/A directory with a rather long name, to make the path long" in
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
  ok &&& check "a path past 255 characters is refused"
    (fails (fun () -> write (d2 ^ "/" ^ String.make 200 'x') "x"));
  (* a file open twice (mynos-jk1q: a script's sh and its programs, all
     writing to sh's output): each had its own idea of the file's size and
     clusters, and wrote over the other; fsck.fat, after this, finds the
     clusters that were lost *)
  let append f = open_out_gen [ Open_wronly; Open_append; Open_creat; Open_binary ] 0o644 f in
  let say oc s = output_string oc s; flush oc in
  let a = append "/disk/shared.txt" in
  let b = append "/disk/shared.txt" in
  say a "a1\n"; say b "b1\n"; say a "a2\n"; say b "b2\n";
  ok &&& check "two appending to a new file" (read "/disk/shared.txt" = "a1\nb1\na2\nb2\n");
  let k = String.make 9000 'k' and l = String.make 9000 'l' in
  say a k; say b l; say a "end\n";
  ok &&& check "and past a cluster" (read "/disk/shared.txt" = "a1\nb1\na2\nb2\n" ^ k ^ l ^ "end\n");
  (* emptied by a third: the two go on from its start; another file takes the
     clusters given back, and keeps its contents *)
  close_out (open_out_bin "/disk/shared.txt");
  write "/disk/other.txt" (k ^ l);
  say a "again a\n"; say b "again b\n";
  ok &&& check "emptied while open" (read "/disk/shared.txt" = "again a\nagain b\n"
                                     && read "/disk/other.txt" = k ^ l);
  let r = open_in_bin "/disk/shared.txt" in
  say a "more\n";
  ok &&& check "a reader sees what is added" (In_channel.input_all r = "again a\nagain b\nmore\n");
  close_in r; close_out a; close_out b;
  (* written in part, at places that are not a sector's or a cluster's
     start: fatfs writes only the sectors the data is in (mynos-yd80), and
     keeps the rest of a sector, zeros past the end of the file *)
  let m = ref (Bytes.of_string (String.init 50_000 (fun i -> Char.chr (i * 13 mod 251)))) in
  write "/disk/parts.dat" (Bytes.to_string !m);
  let poke pos s =
    let oc = open_out_gen [ Open_wronly; Open_binary ] 0o644 "/disk/parts.dat" in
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
  ok &&& check "written in part, inside the file" (read "/disk/parts.dat" = Bytes.to_string !m);
  poke 49_990 (String.make 30 'e');
  poke 60_000 (String.make 100 'f');
  poke 60_050 (String.make 1000 'g');
  ok &&& check "past its end, zeros in between" (read "/disk/parts.dat" = Bytes.to_string !m);
  let oc = open_out_bin "/disk/pieces.dat" in
  let expect = Buffer.create 40_000 in
  for i = 0 to 49 do
    let s = String.make 777 (Char.chr (65 + i mod 26)) in
    output_string oc s; flush oc; Buffer.add_string expect s
  done;
  close_out oc;
  ok &&& check "appended in pieces of 777 bytes" (read "/disk/pieces.dat" = Buffer.contents expect);
  (* written, flushed, never closed (as by a program that ends without
     closing it): fatfs puts its entry and the FAT on the disk within a
     second (its ticker); run-tests.sh reads it with mtools afterwards *)
  let oc = open_out_bin "/disk/open.txt" in
  output_string oc "written, never closed\n"; flush oc;
  print_endline (if !ok then "fat: all checks passed" else "fat: FAIL");
  Mynos.sleep 3.0
