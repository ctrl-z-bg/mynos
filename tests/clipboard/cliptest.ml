(* tests/clipboard: what the clipboard keeps (services/clipboard/store.ml)
   and Files' work on files (gui/fileops.ml), mynos-0bvw. On the host
   (tests/clipboard/run.sh) and inside MyNOS, where the service is asked too:

     cliptest DIR          both, the files below DIR
     cliptest DIR full     copy until a write fails (a full disk, a limit) *)

let failed = ref 0
let check what ok =
  if not ok then begin incr failed; Printf.printf "cliptest: FAILED: %s\n%!" what end
let fails f = match f () with _ -> false | exception (Failure _ | Fileops.Refused _) -> true

(* ---- the store ---- *)

let png n = Store.png ^ "\000\000\000\rIHDR\000\000\002\000\000\000\001\128" ^ String.make n 'x'

let store () =
  let open Clipboard in
  let t = Store.create () in
  let texts () = List.map (fun c -> c.summary) (Store.history t) in
  check "empty" (Store.get t = None && Store.text t = "" && Store.history t = []);
  Store.set t (Text "one"); Store.set t (Text "two");
  check "the last" (Store.text t = "two" && texts () = [ "two"; "one" ]);
  Store.set t (Text "one");
  check "the same again: once" (texts () = [ "one"; "two" ]);
  (match Store.history t with
   | [ _; two ] -> Store.choose t two.id
   | _ -> check "two in the history" false);
  check "chosen again" (Store.text t = "two" && texts () = [ "two"; "one" ]);
  check "a number of nobody" (fails (fun () -> Store.choose t 9999));
  Store.set t (Text "");
  check "nothing copied, the history stays" (Store.get t = None && texts () = [ "two"; "one" ]);
  let files cut paths = Files { paths; cut } in
  Store.set t (files true [ "/tmp/a b.txt"; "/home/user/c" ]);
  check "files, as text" (Store.text t = "/tmp/a b.txt\n/home/user/c");
  check "files, their summary" (List.hd (texts ()) = "cut: a b.txt, c");
  Store.set t (Text "three");
  check "files cut are not kept" (texts () = [ "three"; "two"; "one" ]);
  Store.set t (files false [ "/tmp/a" ]); Store.set t (Text "four");
  check "files copied are" (texts () = [ "four"; "a"; "three"; "two"; "one" ]);
  Store.set t (Picture (png 100));
  check "a picture" (Store.text t = "" && List.hd (texts ()) = "a picture, 512 x 384");
  let before = Store.history t in
  check "a picture that is none" (fails (fun () -> Store.set t (Picture "GIF89a")));
  check "too large" (fails (fun () -> Store.set t (Text (String.make (Store.max_text + 1) 'a'))));
  check "a relative path" (fails (fun () -> Store.set t (files false [ "a" ])));
  check "no files" (fails (fun () -> Store.set t (files false [])));
  check "refused, nothing changed" (Store.history t = before);
  for i = 1 to 50 do Store.set t (Text (string_of_int i)) done;
  check "so many at most" (List.length (Store.history t) = Store.max_items && List.hd (texts ()) = "50");
  for i = 1 to 5 do Store.set t (Picture (png (3_000_000 + i))) done;
  check "so many bytes at most"
    (List.length (Store.history t) = 2
     && List.fold_left (fun n (c : copied) -> n + c.size) 0 (Store.history t) <= Store.max_bytes);
  Store.set t (Text ("  a\n\n b\tc \001\xC3\xA9\xFF" ^ String.make 200 'z'));
  let s = List.hd (texts ()) in
  check "a summary: one line, UTF-8, short"
    (String.starts_with ~prefix:"a b c .\xC3\xA9\xEF\xBF\xBDzzz" s && String.is_valid_utf_8 s
     && String.length s < 100);
  Store.forget t;
  check "forgotten" (Store.get t = None && Store.history t = []);
  (* what goes over IPC comes back the same *)
  List.iter (fun i ->
      let w = Wire.writer () in
      Protocol.write_request w (Set_item i);
      check "over IPC" (match Protocol.read_request (Wire.reader (Wire.contents w)) with
          | Protocol.Request (Set_item j) -> i = j
          | _ -> false))
    [ Text "a"; files true [ "/a"; "/b" ]; Picture (png 3) ]

(* ---- files: a tree, as a list ---- *)

let write p s = Out_channel.with_open_bin p (fun oc -> output_string oc s)
let read p = In_channel.with_open_bin p In_channel.input_all

let rec tree path =
  if Fileops.is_dir path then
    List.concat_map (fun n ->
        (n ^ "/", "") :: List.map (fun (p, s) -> (n ^ "/" ^ p, s)) (tree (Fileops.join path n)))
      (List.filter (fun n -> Fileops.is_dir (Fileops.join path n)) (Fileops.children path))
    @ List.filter_map (fun n ->
        let p = Fileops.join path n in
        if Fileops.is_dir p then None else Some (n, read p)) (Fileops.children path)
  else []

let rec wipe path =
  if Fileops.is_dir path then begin
    List.iter (fun n -> wipe (Fileops.join path n)) (Fileops.children path); Sys.rmdir path
  end else if Sys.file_exists path then Sys.remove path

let rec grow path depth =
  Sys.mkdir path 0o755;
  for i = 1 to Random.int 4 do
    let size = match Random.int 6 with 0 -> 0 | 1 -> Fileops.chunk | 2 -> Fileops.chunk + 1 | 3 -> 150_000 | _ -> Random.int 3000 in
    write (Fileops.join path (Printf.sprintf "f%d.txt" i)) (String.init size (fun _ -> Char.chr (Random.int 256)))
  done;
  if depth > 0 then
    for i = 1 to Random.int 4 do grow (Fileops.join path (Printf.sprintf "d%d" i)) (depth - 1) done

let finish job =
  while job.Fileops.state = `Running do Fileops.step job done; job.state

let temps path = List.exists (fun (p, _) -> Filename.check_suffix p ".tmp") (tree path)

let files base rounds =
  let ( / ) = Fileops.join in
  wipe base; Sys.mkdir base 0o755;
  let a = base / "a" and b = base / "b" in
  for round = 1 to rounds do
    let what s = Printf.sprintf "round %d: %s" round s in
    wipe a; wipe b; grow a 3; Sys.mkdir b 0o755;
    write (a / "one") "1";
    let was = tree a in
    (* a copy, whole *)
    check (what "copied") (finish (Fileops.paste ~cut:false ~clash:`Keep_both [ a ] b) = `Done);
    check (what "the same, and the source as it was") (tree (b / "a") = was && tree a = was);
    (* again: another name *)
    check (what "both kept") (finish (Fileops.paste ~cut:false ~clash:`Keep_both [ a ] b) = `Done
                              && tree (b / "a 2") = was && tree (b / "a") = was);
    (* replaced: files changed and added go, what was only there stays *)
    write (b / "a" / "one") "other"; write (b / "a" / "mine") "mine";
    check (what "replaced") (finish (Fileops.paste ~cut:false ~clash:`Replace [ a ] b) = `Done
                             && read (b / "a" / "one") = "1" && read (b / "a" / "mine") = "mine");
    Sys.remove (b / "a" / "mine");
    check (what "replaced, the same") (tree (b / "a") = was);
    (* moved onto itself there: every file replaced, the source gone *)
    check (what "moved over") (finish (Fileops.paste ~cut:true ~clash:`Replace [ a ] b) = `Done
                               && tree (b / "a") = was && not (Sys.file_exists a));
    (* stopped at some step: every file whole in one place or in both, no
       half one *)
    Sys.rename (b / "a") a;
    wipe (b / "a 2");
    Sys.mkdir (b / "a") 0o755;                          (* (so that it is copied, not renamed) *)
    let job = Fileops.paste ~cut:true ~clash:`Replace [ a ] b in
    for _ = 1 to Random.int 40 do Fileops.step job done;
    Fileops.stop job;
    let here = tree a and there = tree (b / "a") in
    check (what "stopped: nothing lost, nothing half")
      (List.for_all (fun x -> List.mem x here || List.mem x there) was
       && List.for_all (fun x -> List.mem x was) (here @ there) && not (temps b));
    (* deleted, whole *)
    let n = Fileops.count [ b ] in
    let job = Fileops.delete [ b ] in
    check (what "deleted") (finish job = `Done && not (Sys.file_exists b) && job.files = n)
  done;
  wipe a; wipe b; Sys.mkdir a 0o755; Sys.mkdir (a / "in") 0o755; Sys.mkdir b 0o755; write (a / "x.txt") "x";
  check "never into itself" (fails (fun () -> Fileops.paste ~cut:false ~clash:`Keep_both [ a ] (a / "in"))
                             && fails (fun () -> Fileops.paste ~cut:true ~clash:`Keep_both [ a ] a));
  Sys.mkdir (a / "in" / "a") 0o755;
  check "never over what holds it"
    (fails (fun () -> Fileops.paste ~cut:true ~clash:`Replace [ a / "in" / "a" ] base));
  check "copied where it is" (finish (Fileops.paste ~cut:false ~clash:`Replace [ a / "x.txt" ] a) = `Done
                              && read (a / "x 2.txt") = "x" && Fileops.free_name a "x.txt" = "x 3.txt");
  check "cut where it is: nothing" (let j = Fileops.paste ~cut:true ~clash:`Keep_both [ a / "x.txt" ] a in
                                    finish j = `Done && j.files = 0 && read (a / "x.txt") = "x");
  write (b / "x.txt") "b";
  check "the names there already" (Fileops.clashes [ a / "x.txt"; a / "in" ] b = [ a / "x.txt" ]);
  check "two of one name" (fails (fun () -> Fileops.paste ~cut:false ~clash:`Replace [ a / "x.txt"; b / "x.txt" ] base));
  Sys.mkdir (b / "in2") 0o755; write (a / "in2") "a file";
  check "a file over a folder" (fails (fun () -> Fileops.paste ~cut:false ~clash:`Replace [ a / "in2" ] b));
  check "one that is gone" (fails (fun () -> Fileops.paste ~cut:false ~clash:`Replace [ a / "none" ] b));
  (* (on the host no mount table says which paths are FAT's) *)
  if Lazy.force Fileops.fat_paths <> [] then check "within" (Fileops.within "/home/user/a" "/home/user/A/b" && not (Fileops.within "/tmp/a" "/tmp/A/b") && not (Fileops.within "/home/user/a" "/home/user/ab"));
  wipe base

(* the folders of a file service: what is refused, a full one moved *)
let folders dir =
  let ( / ) = Fileops.join in
  let no what f = check ("folders: " ^ what) (match f () with () -> false | exception Sys_error _ -> true) in
  let a = dir / "cf" and b = dir / "cg" in
  wipe a; wipe b;
  Sys.mkdir a 0o755; Sys.mkdir (a / "in") 0o755; write (a / "in" / "x") "x"; write (a / "y") "y";
  check "folders: listed" (Fileops.children a = [ "in"; "y" ] && Fileops.children (a / "in") = [ "x" ]
                           && Fileops.is_dir (a / "in") && not (Fileops.is_dir (a / "y")));
  no "one that is there" (fun () -> Sys.mkdir a 0o755);
  no "in none" (fun () -> Sys.mkdir (b / "in") 0o755);
  no "a file in none" (fun () -> write (b / "z") "z");
  no "a full one removed" (fun () -> Sys.rmdir a);
  no "a folder removed as a file" (fun () -> Sys.remove a);
  no "a folder written" (fun () -> write (a / "in") "z");
  no "into itself" (fun () -> Sys.rename a (a / "in" / "a"));
  Sys.rename a b;
  check "folders: renamed, whole" (not (Sys.file_exists a) && read (b / "in" / "x") = "x" && read (b / "y") = "y");
  Sys.rename (b / "in" / "x") (b / "x2");
  Sys.rmdir (b / "in");
  check "folders: a file out of one, the empty one removed" (tree b = [ ("x2", "x"); ("y", "y") ]);
  wipe b

(* a write that fails: the old file as it was, no half one, the source there *)
let full base =
  let ( / ) = Fileops.join in
  wipe (base / "big"); wipe (base / "to");
  Sys.mkdir (base / "to") 0o755;
  (* the source in pieces that fit: its path is given *)
  let src = Sys.argv.(3) in
  write (base / "to" / Filename.basename src) "old";
  let job = Fileops.paste ~cut:true ~clash:`Replace [ src ] (base / "to") in
  (match finish job with
   | `Failed m -> Printf.printf "cliptest: it says: %s\n" m
   | _ -> check "a full disk is said" false);
  check "full: the old one stays" (read (base / "to" / Filename.basename src) = "old");
  check "full: the source stays" (Sys.file_exists src);
  check "full: no half file" (not (temps (base / "to")));
  wipe (base / "to")

(* symbolic links: things of their own; a folder deleted, copied or moved
   with one inside leaves what it leads to as it is (mynos-8byl.3) *)
let links dir =
  let j = Fileops.join in
  let d = j dir "links" in
  let write f s = Out_channel.with_open_bin f (fun oc -> output_string oc s) in
  let read f = try In_channel.with_open_bin f In_channel.input_all with Sys_error _ -> "" in
  let finish job = while job.Fileops.state = `Running do Fileops.step job done; job.Fileops.state in
  Sys.mkdir d 0o755;
  match Unix.symlink "x" (j d "try") with
  | exception Unix.Unix_error (Unix.EPERM, _, _) -> Sys.rmdir d; print_endline "cliptest: no links on this disk"
  | () ->
    Sys.remove (j d "try");
    List.iter (fun n -> Sys.mkdir (j d n) 0o755) [ "outside"; "a"; "to" ];
    write (j d "outside/precious") "precious";
    Unix.symlink "../outside" (j d "a/folder");
    Unix.symlink "../outside/precious" (j d "a/file");
    Unix.symlink "nowhere" (j d "a/lost");
    write (j d "a/own") "own";
    let safe () = read (j d "outside/precious") = "precious" && Sys.readdir (j d "outside") = [| "precious" |] in
    let whole at = Fileops.link (j at "folder") = Some "../outside" && Fileops.link (j at "file") = Some "../outside/precious"
                   && Fileops.link (j at "lost") = Some "nowhere" && read (j at "own") = "own" in
    check "links: counted, not entered" (Fileops.count [ j d "a" ] = 5);
    check "links: copied as links" (finish (Fileops.paste ~cut:false ~clash:`Keep_both [ j d "a" ] (j d "to")) = `Done && whole (j d "to/a") && whole (j d "a"));
    check "links: a copy over the copy" (finish (Fileops.paste ~cut:false ~clash:`Replace [ j d "a" ] (j d "to")) = `Done && whole (j d "to/a") && safe ());
    check "links: one alone, moved" (finish (Fileops.paste ~cut:true ~clash:`Keep_both [ j d "a/lost" ] (j d "to")) = `Done
                                     && Fileops.link (j d "to/lost") = Some "nowhere" && not (Fileops.exists (j d "a/lost")));
    check "links: a folder deleted with links inside, the rest as it was"
      (finish (Fileops.delete [ j d "a"; j d "to" ]) = `Done && safe () && not (Sys.file_exists (j d "a")) && not (Sys.file_exists (j d "to")));
    check "links: a link to a folder deleted" (Unix.symlink "outside" (j d "l"); finish (Fileops.delete [ j d "l" ]) = `Done && safe () && not (Fileops.exists (j d "l")));
    ignore (finish (Fileops.delete [ d ]))

(* inside MyNOS: the service itself *)
let service () =
  let open Clipboard in
  match call Forget with
  | exception _ -> print_endline "cliptest: no clipboard service here"
  | () ->
    set "text"; check "service: a text" (get () = "text" && call Get_item = Some (Text "text"));
    let big = Picture (png 3_900_000) in
    call (Set_item big);
    check "service: a large picture" (call Get_item = Some big && get () = "");
    check "service: refused" (match call (Set_item (Picture "no")) with
        | () -> false | exception Ipc.Remote_error _ -> call Get_item = Some big);
    (match call History with
     | [ { kind = "picture"; _ }; { id; kind = "text"; summary = "text"; size = 4 } ] -> call (Choose id)
     | _ -> check "service: its history" false);
    check "service: chosen" (get () = "text");
    call Forget;
    check "service: forgotten" (get () = "" && call History = []);
    print_endline "cliptest: the service asked"

let () =
  Random.init 42;
  (match Array.to_list Sys.argv with
   | [ _; dir; "full"; _ ] -> full dir
   | [ _; dir; "service" ] -> store (); folders dir; links dir; files (Fileops.join dir "ct") 3; service ()
   | [ _; dir ] -> store (); links dir; files (Fileops.join dir "ct") 150
   | _ -> prerr_endline "usage: cliptest DIR [service | full FILE]"; exit 2);
  Printf.printf "cliptest: done %d failed\n%!" !failed;
  exit (if !failed = 0 then 0 else 1)
