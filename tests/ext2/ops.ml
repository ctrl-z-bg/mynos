(* The ext2 writer's test (mynos-8byl.2): init.byte of its boots.
     posix DRIVER DEVICE   tests/posix on the machine's disk
     many 0 NAMES DRIVER DEVICE   a folder of that many names, changed in every
        way there is; then as write
     write SEED OPERATIONS DRIVER DEVICE [PROGRAM]  operations at random on the machine's
        disk, with a model of them in memory; then what the model has, one
        line each, for the host to compare with what Linux's tools find
     read DRIVER DEVICE PROGRAM   what a disk made elsewhere has, as such lines
     big DRIVER DEVICE PROGRAM   a file longer than 4 GB
     after N SECTORS DRIVER DEVICE PROGRAM   disks as a cut left them, one after
        the other on the machine's: read, and written on
     cuts SEED OPERATIONS DRIVER DEVICE [PROGRAM]   the file system on an image in
        memory (/img/work), each write to it put down on the machine's disk,
        in order (a sector: "WRITE lba sectors", then the data), and between
        them what must be there from then on ("SAFE path size md5", "GONE
        path"; "STAYS path", during an operation): the host makes the disk as it was after any of them *)

let say fmt = Printf.printf (fmt ^^ "\n%!")
let rec wait_for f n = f () || n > 0 && (Mynos.sleep 0.05; wait_for f (n - 1))
let service n () = match Mynos.lookup n with _ -> true | exception Mynos.Error _ -> false
(* (FATFS_CHECK: fatfs compares the directories it keeps with the disk's after
   each change; EXT2FS_CHECK: ext2fs, its indexes) *)
let env = Array.append (Mynos.environment ()) [| "FATFS_CHECK=1"; "EXT2FS_CHECK=1" |]
let ocamlrun ?(io = false) a = Mynos.spawn ~env ~io "ocamlrun" (Array.of_list ("ocamlrun" :: a))

(* ---- the model: each path, a file's bytes or a folder ---- *)

type thing = File of Bytes.t ref | Dir | Link of string     (* (a ref: one for all the names of a file) *)
let model : (string, thing) Hashtbl.t = Hashtbl.create 256
let shaky = ref false
let links = ref true                        (* (not on FAT) *)
let top = ref ""
let real p = !top ^ "/" ^ p
let bad = ref 0
let fail fmt = Printf.ksprintf (fun s -> incr bad; if !bad < 20 then say "ops: FAIL %s" s) fmt

(* (Out_channel.with_open_bin forgets an error of its last write: it closes
   with close_out_noerr) *)
let save p f =
  let oc = open_out_bin p in
  match f oc; close_out oc with () -> () | exception e -> close_out_noerr oc; raise e

let paths want = Hashtbl.fold (fun p t l -> if want t then p :: l else l) model [] |> List.sort compare |> Array.of_list
let is_file = function File _ -> true | Dir | Link _ -> false
let names r = Hashtbl.fold (fun p t l -> match t with File x when x == r -> p :: l | _ -> l) model []
let below d p = String.starts_with ~prefix:(d ^ "/") p
let parent p = match String.rindex_opt p '/' with Some i -> String.sub p 0 i | None -> ""

let read p = In_channel.with_open_bin (real p) In_channel.input_all
let same p b = match read p with
  | s -> if s <> Bytes.to_string b then fail "%s: %d bytes, not the %d written, or others" p (String.length s) (Bytes.length b)
  | exception Sys_error e -> fail "%s" e

(* one operation. told: what is so once it is done (cuts) *)
let replacing : (string -> unit) ref = ref ignore       (* a file's name, about to be another's *)
let step rnd ~told =
  let int = Random.State.int rnd in
  let pick a = a.(int (Array.length a)) in
  let bytes n = Bytes.init n (let s = int 1000 in fun i -> Char.unsafe_chr ((i * 7 + s + i lsr 8) land 255)) in
  let folder () = let d = paths (fun t -> t = Dir) in if Array.length d = 0 || int 3 = 0 then "" else pick d in
  let name () = (if int 12 = 0 then String.make (60 + int 190) 'n' else "") ^ Printf.sprintf "%c%d" (Char.chr (97 + int 26)) (int 400) in
  let place () = let d = folder () in if d = "" then name () else d ^ "/" ^ name () in
  let size () = match int 10 with 0 -> 0 | 1 | 2 | 3 -> int 300 | 4 | 5 | 6 -> int 9000 | 7 | 8 -> int 60000 | _ -> int 400000 in
  let files () = paths is_file in
  let some_file f = let a = files () in if Array.length a > 0 then f (pick a) in
  let update p f =
    let r = match Hashtbl.find model p with File r -> r | Dir | Link _ -> assert false in
    let old = !r in
    let fd = Unix.openfile (real p) [ Unix.O_RDWR ] 0 in
    let b = try f fd old with e -> (try Unix.close fd with _ -> ()); raise e in
    Unix.close fd;
    r := b;
    List.iter told (names r) in
  let write_all fd b = let n = Bytes.length b in
    let rec go o = if o < n then go (o + Unix.write fd b o (n - o)) in go 0 in
  match int 24 with
  | 0 | 1 | 2 | 3 | 4 | 5 ->
    let p = place () in
    (match Hashtbl.find_opt model p with
     | Some (Dir | Link _) -> ()
     | was ->
       let b = bytes (size ()) in
       save (real p) (fun oc -> Out_channel.output_bytes oc b);
       (match was with
        | Some (File r) -> r := b; List.iter told (names r)
        | _ -> Hashtbl.replace model p (File (ref b)); told p))
  | 6 | 7 | 8 -> some_file (fun p -> update p (fun fd old ->           (* somewhere in it, or past its end *)
      let b = bytes (1 + int 20000) in
      let at = int (Bytes.length old + 1 + (if int 4 = 0 then 200000 else 0)) in
      ignore (Unix.lseek fd at Unix.SEEK_SET);
      write_all fd b;
      let n = max (Bytes.length old) (at + Bytes.length b) in
      let r = Bytes.make n '\000' in
      Bytes.blit old 0 r 0 (Bytes.length old); Bytes.blit b 0 r at (Bytes.length b); r))
  | 9 | 10 -> some_file (fun p -> update p (fun fd old ->
      let b = bytes (1 + int 5000) in
      ignore (Unix.lseek fd 0 Unix.SEEK_END); write_all fd b; Bytes.cat old b))
  | 11 | 12 -> some_file (fun p -> update p (fun fd old ->
      let n = if int 5 = 0 then Bytes.length old + int 100000 else int (Bytes.length old + 1) in
      Unix.ftruncate fd n;
      let r = Bytes.make n '\000' in Bytes.blit old 0 r 0 (min n (Bytes.length old)); r))
  | 13 | 14 | 15 ->
    let a = paths (fun t -> t <> Dir) in
    if Array.length a > 0 then (let p = pick a in Sys.remove (real p); Hashtbl.remove model p; told p)
  | 20 ->                                      (* a symbolic link: its text in the inode, or in a block *)
    let p = place () in
    if !links && not (Hashtbl.mem model p) then begin
      let text = if int 2 = 0 then name () else String.make (50 + int 20) 't' ^ "/../" ^ name () in
      Unix.symlink text (real p); Hashtbl.replace model p (Link text); told p
    end
  | 21 -> some_file (fun p ->                  (* a second name *)
      let q = place () in
      if !links && not (Hashtbl.mem model q) then (Unix.link (real p) (real q); Hashtbl.replace model q (Hashtbl.find model p); told q))
  | 22 -> some_file (fun p -> Unix.chmod (real p) (int 0o1000); Unix.utimes (real p) 1e9 1.1e9)
  | 16 ->
    let p = place () in
    if not (Hashtbl.mem model p) then (Sys.mkdir (real p) 0o755; Hashtbl.replace model p Dir; told p)
  | 17 ->
    let d = paths (fun t -> t = Dir) in
    if Array.length d > 0 then begin
      let p = pick d in
      let empty = Hashtbl.fold (fun q _ e -> e && not (below p q)) model true in
      match Sys.rmdir (real p) with
      | () -> if empty then (Hashtbl.remove model p; told p) else fail "%s: removed, and it was not empty" p
      | exception Sys_error e -> if empty then if !shaky then raise (Sys_error e) else fail "rmdir %s: %s" p e
    end
  | _ ->                                    (* renamed, over another file sometimes *)
    let a = paths (fun _ -> true) in
    if Array.length a > 0 then begin
      let p = pick a in
      let q = if int 3 = 0 && Array.length (files ()) > 0 then pick (files ()) else place () in
      let t = Hashtbl.find model p in
      let there = Hashtbl.find_opt model q in
      let may = q <> p && not (below p q) && (match there with None -> true | Some Dir -> false | Some _ -> t <> Dir) in
      let one = match t, there with File a, Some (File b) -> a == b | _ -> false in   (* two names of one file: both stay *)
      if may && q <> p && there <> None then !replacing q;
      match Sys.rename (real p) (real q) with
      | () ->
        if not may && q <> p then fail "rename %s %s: done, and it could not be" p q
        else if q <> p && not one then begin
          Hashtbl.remove model p; Hashtbl.replace model q t;
          let inside = Hashtbl.fold (fun x t l -> if below p x then (x, t) :: l else l) model [] in
          List.iter (fun (x, t) ->
              let y = q ^ String.sub x (String.length p) (String.length x - String.length p) in
              Hashtbl.remove model x; Hashtbl.replace model y t) inside;
          told p; told q; List.iter (fun (x, _) -> told x; told (q ^ String.sub x (String.length p) (String.length x - String.length p))) inside
        end
      | exception Sys_error e -> if may then if !shaky then raise (Sys_error e) else fail "rename %s %s: %s" p q e
    end

(* everything under the mount point, as the model has it *)
let compare_all () =
  let seen = ref 0 in
  let rec walk rel =
    Array.iter (fun n ->
        let p = if rel = "" then n else rel ^ "/" ^ n in
        if p <> "lost+found" && p <> "sync" then begin
          incr seen;
          let st = Unix.lstat (real p) in
          match Hashtbl.find_opt model p, st.Unix.st_kind with
          | Some Dir, Unix.S_DIR -> walk p
          | Some (File r), Unix.S_REG ->
            same p !r;
            if st.Unix.st_nlink <> List.length (names r) then fail "%s: %d names, not %d" p st.Unix.st_nlink (List.length (names r))
          | Some (Link text), Unix.S_LNK -> if Unix.readlink (real p) <> text then fail "%s: a link that says something else" p
          | Some _, _ -> fail "%s: a file for a folder, or the other way" p
          | None, _ -> fail "%s: there, and it should not be" p
        end) (Sys.readdir (if rel = "" then !top else real rel)) in
  walk "";
  if !seen <> Hashtbl.length model then fail "%d things there, %d in the model" !seen (Hashtbl.length model)

(* what a program can do to a file that is open: removed, replaced, held *)
let open_ones () =
  let p = "open one" in
  Out_channel.with_open_bin (real p) (fun oc -> output_string oc (String.make 50000 'o'));
  let ic = open_in_bin (real p) in
  Sys.remove (real p);
  let t = Sys.file_exists (real p) in
  Out_channel.with_open_bin (real "another") (fun oc -> output_string oc (String.make 60000 'a'));
  if t || really_input_string ic 50000 <> String.make 50000 'o' then fail "a file removed while open: not itself any more";
  close_in ic;
  let ic = open_in_bin (real "another") in
  Out_channel.with_open_bin (real "new") (fun oc -> output_string oc "new");
  Sys.rename (real "new") (real "another");
  if really_input_string ic 60000 <> String.make 60000 'a' then fail "a file replaced while open: not itself any more";
  close_in ic;
  if read "another" <> "new" then fail "a file put in another's place: not there";
  Sys.remove (real "another")

(* the disk filled: the error, what was written before it, and room again once
   the file is gone *)
let full () =
  let p = real "all of it" in
  let fd = Unix.openfile p [ Unix.O_WRONLY; Unix.O_CREAT ] 0o600 in
  let b = Bytes.make 16384 'f' and n = ref 0 in
  (match while true do n := !n + Unix.single_write fd b 0 16384 done with
   | () -> ()
   | exception Unix.Unix_error (Unix.ENOSPC, _, _) -> ()
   | exception e -> fail "a full disk: %s" (Printexc.to_string e));
  (match Sys.mkdir (real "no room") 0o755 with
   | () -> fail "a folder made on a full disk"
   | exception Sys_error _ -> ());
  if (Unix.fstat fd).Unix.st_size <> !n then fail "a full disk: %d bytes in the file, %d were written" (Unix.fstat fd).Unix.st_size !n;
  Unix.close fd;
  Sys.remove p;
  Sys.mkdir (real "room") 0o755;
  Sys.rmdir (real "room");
  !n

(* exFAT's own (tests/exfat): names in any letters, one whatever its capitals;
   a length given and never written is zeros; a file in pieces *)
let exfat_ones () =
  let make p s = save (real p) (fun oc -> output_string oc s); Hashtbl.replace model p (File (ref (Bytes.of_string s))) in
  let refused what f = match f () with () -> fail "%s: done, and it could not be" what | exception (Sys_error _ | Unix.Unix_error _) -> () in
  List.iter (fun n -> make n ("in " ^ n)) [ "\xc3\x89t\xc3\xa9 \xe2\x82\xac"; "\xe6\x97\xa5\xe6\x9c\xac"; "\xf0\x9f\x90\xa7.txt"; "a.b..c"; String.make 255 'L' ];
  make "Mixed Case.TXT" "one";
  if read "mixed case.txt" <> "one" then fail "a name is not found by other capitals";
  refused "the same name in other capitals" (fun () -> Sys.mkdir (real "MIXED CASE.txt") 0o755);
  refused "the same, letters not ASCII" (fun () -> Sys.mkdir (real "\xc3\xa9t\xc3\xa9 \xe2\x82\xac") 0o755);
  Sys.rename (real "Mixed Case.TXT") (real "mixed CASE.txt");
  Hashtbl.replace model "mixed CASE.txt" (Hashtbl.find model "Mixed Case.TXT"); Hashtbl.remove model "Mixed Case.TXT";
  List.iter (fun n -> refused n (fun () -> save (real n) ignore)) [ "a:b"; "a?"; "a*"; "a|b"; "a\"b"; String.make 256 'n'; "\xff" ];
  (* two files written in turns: neither has its clusters in a row *)
  let a = open_out_bin (real "in turns 1") and b = open_out_bin (real "in turns 2") in
  let sa = Buffer.create 1000000 and sb = Buffer.create 1000000 in
  for i = 1 to 60 do
    let x = String.make 9000 (Char.chr (i + 32)) and y = String.make 7000 (Char.chr (i + 100)) in
    output_string a x; flush a; output_string b y; flush b; Buffer.add_string sa x; Buffer.add_string sb y
  done;
  close_out a; close_out b;
  Hashtbl.replace model "in turns 1" (File (ref (Buffer.to_bytes sa))); Hashtbl.replace model "in turns 2" (File (ref (Buffer.to_bytes sb)));
  (* longer and never written; then written in the middle *)
  make "longer" "begins";
  let fd = Unix.openfile (real "longer") [ Unix.O_RDWR ] 0 in
  Unix.ftruncate fd 300000;
  ignore (Unix.lseek fd 100000 Unix.SEEK_SET); ignore (Unix.write_substring fd "middle" 0 6);
  Unix.close fd;
  let l = Bytes.make 300000 '\000' in
  Bytes.blit_string "begins" 0 l 0 6; Bytes.blit_string "middle" 0 l 100000 6;
  Hashtbl.replace model "longer" (File (ref l));
  (* dates *)
  Unix.utimes (real "a.b..c") 1e9 1234567891.;
  if (Unix.stat (real "a.b..c")).Unix.st_mtime <> 1234567891. then fail "a date: %.2f" (Unix.stat (real "a.b..c")).Unix.st_mtime;
  compare_all ()

(* a large folder, whose names ext2fs keeps an index of (mynos-h57l) *)
let many n =
  let t = ref (Mynos.uptime ()) in
  let time what k = let now = Mynos.uptime () in say "ops: many: %s: %.2f ms each" what ((now -. !t) *. 1000. /. float k); t := Mynos.uptime () in
  let name ?(d = "large") i = Printf.sprintf "%s/a rather long name, %s%05d" d (String.make (i mod 40) 'x') i in
  let make p s = save (real p) (fun oc -> output_string oc s); Hashtbl.replace model p (File (ref (Bytes.of_string s))) in
  let dir p = Sys.mkdir (real p) 0o755; Hashtbl.replace model p Dir in
  let gone p = Sys.remove (real p); Hashtbl.remove model p in
  let move p q =
    Sys.rename (real p) (real q);
    let t = Hashtbl.find model p in Hashtbl.remove model p; Hashtbl.replace model q t in
  let absent p = if Sys.file_exists (real p) then fail "%s: there, and it should not be" p in
  let refused what f = match f () with () -> fail "%s: done, and it could not be" what | exception (Sys_error _ | Unix.Unix_error _) -> () in
  let all k f = for i = 0 to n - 1 do if i mod k = 0 then f i done in
  dir "large"; dir "other";
  all 1 (fun i -> make (name i) (string_of_int i)); time "files made" n;
  all 1 (fun i -> absent (name (n + i))); time "names not there" n;
  all 3 (fun i -> gone (name i)); time "removed" (n / 3);
  all 3 (fun i -> absent (name i));
  all 6 (fun i -> make (name i) "again"); time "made in the room left" (n / 6);
  all 7 (fun i -> if Hashtbl.mem model (name i) then move (name i) (name (2 * n + i))); time "renamed there" (n / 7);
  all 11 (fun i -> if Hashtbl.mem model (name i) then move (name i) (name ~d:"other" i));
  all 5 (fun i -> if Hashtbl.mem model (name i) && Hashtbl.mem model (name (i + 1)) then move (name i) (name (i + 1)));
  all 13 (fun i -> let p = name i and q = name (3 * n + i) in
      if Hashtbl.mem model p then (Unix.link (real p) (real q); Hashtbl.replace model q (Hashtbl.find model p)));
  all 17 (fun i -> let q = name (4 * n + i) in Unix.symlink "somewhere" (real q); Hashtbl.replace model q (Link "somewhere"));
  all 50 (fun i -> dir (name (5 * n + i)); make (name (5 * n + i) ^ "/in it") "x");
  all 100 (fun i -> gone (name (5 * n + i) ^ "/in it"); Sys.rmdir (real (name (5 * n + i))); Hashtbl.remove model (name (5 * n + i)));
  (match paths (fun t -> t = Dir) |> Array.to_list |> List.find_opt (below "large") with
   | None -> fail "no folder in the large one"
   | Some d ->
     refused "a folder twice" (fun () -> Sys.mkdir (real d) 0o755);
     (* a folder of many names moved: its ".." *)
     Sys.rename (real "other") (real (d ^ "/other"));
     let inside = Hashtbl.fold (fun p t l -> if p = "other" || below "other" p then (p, t) :: l else l) model [] in
     List.iter (fun (p, t) -> Hashtbl.remove model p; Hashtbl.replace model (d ^ "/" ^ p) t) inside;
     if (Unix.stat (real (d ^ "/other/.."))).Unix.st_ino <> (Unix.stat (real d)).Unix.st_ino then fail "a folder moved: its .. is not where it is");
  t := Mynos.uptime ();
  compare_all (); time "all of it read" (Hashtbl.length model);
  (* a folder that goes, and its inode another folder's: large, and of two
     blocks (an index left behind would be taken for the new one's as soon as
     that is as large, if it had none before) *)
  let ino () = (Unix.stat (real "goes")).Unix.st_ino in
  let old i = Printf.sprintf "goes/%05d of a folder that will not be there" i in
  let other i = Printf.sprintf "goes/%05d in the folder that came after it" i in
  List.iter (fun k ->
      dir "goes";
      for i = 1 to k do make (old i) "" done;
      let was = ino () in
      for i = 1 to k do gone (old i) done;
      Sys.rmdir (real "goes"); Hashtbl.remove model "goes";
      dir "goes";
      if ino () <> was then fail "the inode %d was not taken again: %d (then this tries nothing)" was (ino ());
      for i = 1 to k do absent (old i) done;
      for i = 1 to k + 10 do make (other i) "new" done;
      for i = 1 to k do absent (old i); refused (other i ^ " made again") (fun () -> Sys.mkdir (real (other i)) 0o755) done;
      for i = 1 to k + 10 do gone (other i) done;
      Sys.rmdir (real "goes"); Hashtbl.remove model "goes") [ 300; 30 ];
  ignore (full ());
  compare_all ()

let start ?(program = "ext2fs.byte") name =
  let pid = ocamlrun [ program; name ] in
  let mounted () = match Mount.call Mount.List with
    | l -> List.exists (fun (e : Mount.entry) -> e.path = "/mnt/" ^ name || e.path = "mnt/" ^ name) l | exception _ -> false in
  ignore (wait_for mounted 200);
  top := "/mnt/" ^ name;
  pid

let driver d dev =
  (match d with "ata" -> ignore (ocamlrun ~io:true [ "ata.byte" ]) | d -> ignore (Mynos.spawn ~io:true d [| d |]));
  ignore (wait_for (service dev) 200)

(* the confined program: top's folder in is at p, ro at r, read only
   (etc/profiles/fence); all else of the service is out of its reach, by any
   name and any road, links it finds or makes among them *)
let fenced top p r service =
  ignore (Mount.call (Mount.Confine ("fence", [])));
  let check what ok = say "ops: fence: %s: %s: %s" top what (if ok then "ok" else "FAIL") in
  let no f = match f () with _ -> false | exception (Unix.Unix_error _ | Sys_error _ | Failure _ | Ipc.Remote_error _) -> true in
  let refused f = match f () with
    | _ -> false
    | exception Ipc.Remote_error (_, m) -> List.mem (Fs.error_of m) [ Fs.denied; Fs.read_only; Fs.link ] in
  let read f = In_channel.with_open_bin f In_channel.input_all in
  let write f = Unix.close (Unix.openfile f [ Unix.O_WRONLY; Unix.O_CREAT ] 0o644) in
  check "its own file, by a link" (read (p ^ "/good") = "mine");
  List.iter (fun l -> check ("not read by the link " ^ l) (no (fun () -> read (p ^ l)))) [ "/l"; "/abs"; "/ld/secret" ];
  List.iter (fun l -> check ("nothing made by the link " ^ l) (no (fun () -> write (p ^ l)))) [ "/ld/new"; "/abs"; "/ld/secret" ];
  Unix.symlink (top ^ "/out/secret") (p ^ "/own");
  check "a link it made" (no (fun () -> read (p ^ "/own")) && no (fun () -> read (top ^ "/out/secret")));
  let c = Fs.connect service in
  let ask what r = check ("asked of the service: " ^ what) (refused (fun () -> ignore (Fs.call c r))) in
  ask "open by a link" (Fs.Open ("in/l", 0));
  ask "open by a folder's" (Fs.Open ("in/ld/secret", 0));
  ask "open" (Fs.Open ("out/secret", 0));
  ask "open by .." (Fs.Open ("in/../out/secret", 0));
  ask "create by a folder's" (Fs.Open ("in/ld/new", Fs.(o_write lor o_creat)));
  ask "stat" (Fs.Stat ("out/secret", true));
  ask "stat by a link" (Fs.Stat ("in/l", true));
  ask "readlink" (Fs.Readlink "out/secret");
  ask "a second name of it" (Fs.Link ("out/secret", "in/stolen"));
  ask "a second name of what it only reads" (Fs.Link ("ro/shown", "in/stolen"));
  ask "a name there" (Fs.Link ("in/mine", "out/mine"));
  ask "a link there" (Fs.Symlink ("x", "out/x"));
  ask "set" (Fs.Set ((-1, "out/secret", true), { Fs.no_change with Fs.to_mode = 0 }));
  ask "set of what it only reads" (Fs.Set ((-1, "ro/shown", true), { Fs.no_change with Fs.to_mode = 0 }));
  let fd = Fs.call c (Fs.Open ("ro/shown", 0)) in
  ask "set of what it only reads, open" (Fs.Set ((fd, "", true), { Fs.no_change with Fs.to_mode = 0; to_mtime = 5. }));
  check "chmod, utimes of what it only reads" (no (fun () -> Unix.chmod (r ^ "/shown") 0) && no (fun () -> Unix.utimes (r ^ "/shown") 5. 5.));
  let pc = let module P = Ipc.Make (Pager.Protocol) in
    let c = P.connect "pager" in fun mode path -> ignore (P.call c (Pager.Map_at ((path, 0, 4096), (mode, false, 0)))) in
  check "mapped: its own file, by a link" (match pc Pager.Read_only (top ^ "/in/good") with () -> true | exception _ -> false);
  List.iter (fun l ->
      check ("not mapped: " ^ l) (no (fun () -> pc Pager.Read_only (top ^ l)) && no (fun () -> pc Pager.Shared (top ^ l))))
    [ "/out/secret"; "/in/l"; "/in/abs"; "/in/ld/secret"; "/in/own" ];
  check "mapped to read, not to write, by a link" (match pc Pager.Read_only (top ^ "/in/shown") with
      | () -> no (fun () -> pc Pager.Shared (top ^ "/in/shown")) | exception _ -> false)

let () =
  match Array.to_list Sys.argv with
  | [ _; "fenced"; top; p; r; service ] ->
    (try fenced top p r service with e -> say "ops: fence: %s: FAIL %s" top (Printexc.to_string e));
    exit 0
  | _ -> ()

(* ntfsfs's and ext4fs's (tests/ntfs/run.sh): a file read here and there is what it was from
   one end to the other; its length said before it is opened *)
let places = ref 0
let in_places p whole =
  let size = String.length whole in
  if (Unix.stat (real p)).Unix.st_size <> size then fail "%s: its length: %d, not %d" p (Unix.stat (real p)).Unix.st_size size;
  if size > 5000 then begin
    let fd = Unix.openfile (real p) [ Unix.O_RDONLY ] 0 in
    let rnd = Random.State.make [| size |] and b = Bytes.create 20000 in
    for _ = 1 to 30 do
      let at = Random.State.int rnd size in
      ignore (Unix.lseek fd at Unix.SEEK_SET);
      let n = Unix.read fd b 0 (1 + Random.State.int rnd 20000) in
      incr places;
      if n = 0 || Bytes.sub_string b 0 n <> String.sub whole at n then fail "%s: %d bytes at %d are others" p n at
    done;
    Unix.close fd
  end

let read_only () =
  say "ops: %d reads here and there" !places;
  (match Unix.stat (real "empty") with
   | s -> if s.Unix.st_mtime <> 1000000000. then fail "the date of 'empty': %f" s.Unix.st_mtime
   | exception Unix.Unix_error _ -> ());
  (* (ext4's, past the 32 bits) *)
  (match Unix.stat (real "pipe"), Unix.stat (real "few/2"), Unix.stat (real "Été 日本") with
   | p, o, d -> if p.Unix.st_kind <> Unix.S_FIFO || o.Unix.st_uid <> 1000 || o.Unix.st_gid <> 70000 || d.Unix.st_mtime <> 4102444800. then
       fail "a pipe, an owner or a date: %d %d, %f" o.Unix.st_uid o.Unix.st_gid d.Unix.st_mtime
   | exception Unix.Unix_error _ -> ());
  List.iter (fun (what, f) -> match f () with
      | () -> fail "read only, and not refused: %s" what
      | exception (Unix.Unix_error (Unix.EROFS, _, _) | Sys_error _) -> ()
      | exception e -> fail "%s: %s" what (Printexc.to_string e))
    [ "a new file", (fun () -> ignore (Unix.openfile (real "new") [ Unix.O_WRONLY; Unix.O_CREAT ] 0o644));
      "a file written", (fun () -> ignore (Unix.openfile (real "empty") [ Unix.O_WRONLY ] 0));
      "a folder", (fun () -> Unix.mkdir (real "newer") 0o755);
      "a file removed", (fun () -> Unix.unlink (real "empty"));
      "a folder removed", (fun () -> Unix.rmdir (real "a/b"));
      "another name", (fun () -> Unix.rename (real "empty") (real "full"));
      "a link", (fun () -> Unix.symlink "x" (real "y"));
      "a date", (fun () -> Unix.utimes (real "empty") 5. 5.) ]

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (wait_for (service "mount") 100);
  ignore (ocamlrun [ "tmpfs.byte" ]);
  let t0 = Mynos.uptime () in
  (match String.split_on_char ' ' (String.trim (In_channel.with_open_text "/plan" In_channel.input_all)) with
   | ("write" | "many" as what) :: seed :: n :: d :: dev :: program when List.length program < 2 ->
     driver d dev;
     let program = match program with [ p ] -> p | _ -> "ext2fs.byte" in
     links := program = "ext2fs.byte";
     ignore (start ~program dev);
     (* (one that was cut off before: in a folder of our own there) *)
     if program = "exfatfs.byte" && Sys.readdir !top <> [||] then (Sys.mkdir (real "again") 0o755; top := real "again");
     let rnd = Random.State.make [| int_of_string seed |] in
     (try if what = "many" then many (int_of_string n) else begin
        for i = 1 to int_of_string n do
          step rnd ~told:ignore;
          if i mod 400 = 0 then compare_all ()
        done;
        open_ones ();
        if program = "exfatfs.byte" then exfat_ones ();
        let n = full () in
        say "ops: the disk filled with %d KB more, and room again" (n / 1024);
        compare_all ()
      end with e -> fail "%s" (Printexc.to_string e));
     Mynos.sleep 4.;                              (* the disk says that it is clean *)
     Hashtbl.iter (fun p t -> match t with
         | Dir -> say "model: D %s" p
         | Link text -> say "model: L %s %s" p text
        | File { contents = b } -> say "model: F %s %d %s" p (Bytes.length b) (Digest.to_hex (Digest.bytes b))) model;
     say "ops: %d operations, %d things left, in %.1f s: %s" (int_of_string n) (Hashtbl.length model) (Mynos.uptime () -. t0)
       (if !bad = 0 then "ok" else "FAIL")
   | [ "read"; d; dev; program ] ->               (* a disk made elsewhere: what it has, as the model's lines *)
     driver d dev;
     ignore (start ~program dev);
     let reads = List.mem program [ "ntfsfs.byte"; "ext4fs.byte" ] in     (* (those that only read) *)
     let rec walk rel =
       let names = Sys.readdir (if rel = "" then !top else real rel) in
       (* (a line to the serial port is 20 ms: the files of a big folder are one, here) *)
       let lines = ref [] in
       let tell l = if reads && Array.length names > 100 then lines := l :: !lines else say "model: %s" l in
       Array.iter (fun n ->
         let p = if rel = "" then n else rel ^ "/" ^ n in
         if reads && (match Unix.lstat (real p) with s -> s.Unix.st_kind = Unix.S_LNK | exception Unix.Unix_error _ -> false) then
           say "model: L %s %s" p (Unix.readlink (real p))
         else if Sys.is_directory (real p) then begin
           say "model: D %s" p;
           if String.length p < 400 then try walk p with Sys_error e -> say "ops: %s" e    (* (a broken one may go round) *)
         end
         else if reads && (match Unix.stat (real p) with s -> s.Unix.st_size > 12000000 | exception Unix.Unix_error _ -> false) then begin
           (* (too long to have whole: its end, and a piece of its middle) *)
           let size = (Unix.stat (real p)).Unix.st_size and fd = Unix.openfile (real p) [ Unix.O_RDONLY ] 0 and b = Bytes.create 1000 in
           let get at = ignore (Unix.lseek fd at Unix.SEEK_SET); Bytes.sub_string b 0 (Unix.read fd b 0 1000) in
           let last = get (size - 1000) in
           say "model: B %s %d %s" p size (Digest.to_hex (Digest.string (last ^ get (size / 2))))
         end
         else match read p with
           | b -> tell (Printf.sprintf "F %s %d %s" p (String.length b) (Digest.to_hex (Digest.string b))); if reads then in_places p b
           | exception Sys_error e -> say "ops: %s" e; if reads then say "model: N %s" p)
         names;
       if !lines <> [] then
         say "model: M %s %d %s" rel (List.length !lines) (Digest.to_hex (Digest.string (String.concat "\n" (List.sort compare !lines)))) in
     (try walk "" with e -> fail "%s" (Printexc.to_string e));
     if reads then read_only ()
   | [ "big"; d; dev; program ] ->                (* a file longer than FAT's 4 GB (64-bit machines) *)
     driver d dev;
     ignore (start ~program dev);
     (try
        let t = Mynos.uptime () in
        say "ops: big: mounted, %d files there" (Array.length (Sys.readdir !top));
        let at = 4300 * 1048576 + 77 in
        let fd = Unix.openfile (real "big") [ Unix.O_RDWR; Unix.O_CREAT ] 0o600 in
        ignore (Unix.write_substring fd "begins" 0 6);
        Unix.ftruncate fd (at + 1000);
        say "ops: big: made longer in %.2f s" (Mynos.uptime () -. t);
        ignore (Unix.lseek fd at Unix.SEEK_SET);
        ignore (Unix.write_substring fd "the end" 0 7);
        let get o n = ignore (Unix.lseek fd o Unix.SEEK_SET); let b = Bytes.create n in let k = Unix.read fd b 0 n in Bytes.sub_string b 0 k in
        if get 0 7 <> "begins\000" || get (at - 1) 9 <> "\000the end\000" || get (at + 999) 5 <> "\000" || get ((1 lsl 32) - 6) 12 <> String.make 12 '\000'
        then fail "a file of 4.2 GB is not what was written";
        if (Unix.fstat fd).Unix.st_size <> at + 1000 then fail "its length: %d" (Unix.fstat fd).Unix.st_size;
        Unix.close fd;
        say "ops: big: written and read in %.1f s: %s" (Mynos.uptime () -. t) (if !bad = 0 then "ok" else "FAIL")
      with e -> fail "%s" (Printexc.to_string e));
     Mynos.sleep 4.
   | [ "save"; program; d; dev ] ->               (* module Save (mynos-5vxi): a disk that fills *)
     driver d dev;
     ignore (start ~program dev);
     let ext2 = program = "ext2fs.byte" in
     let check what ok = say "ops: save: %s: %s: %s" !top what (if ok then "ok" else "FAIL") in
     let told f = match f () with () -> false | exception Sys_error _ -> true in
     let old = String.make 3000 'o' and long = String.make 60000 'n' in
     let one () =
       Save.text (real "new") "first"; check "a new file" (read "new" = "first");
       Save.text (real "new") old; check "over it" (read "new" = old && not (Sys.file_exists (real "new.new~")));
       if ext2 || !top = "/tmp" then begin
         Unix.chmod (real "new") 0o750;
         Save.text (real "new") old;
         check "its mode kept" ((Unix.stat (real "new")).Unix.st_perm = 0o750);
         Unix.symlink "new" (real "link"); Save.text (real "link") "by the link";
         check "a link stays one" ((Unix.lstat (real "link")).Unix.st_kind = Unix.S_LNK && read "new" = "by the link");
         Unix.link (real "new") (real "second"); Save.text (real "second") old;
         check "two names stay one file" (read "new" = old && (Unix.stat (real "new")).Unix.st_nlink = 2);
         Sys.remove (real "second"); Sys.remove (real "link")
       end in
     one ();
     (* full, but for a little *)
     let fd = Unix.openfile (real "all of it") [ Unix.O_WRONLY; Unix.O_CREAT ] 0o600 in
     let b = Bytes.make 16384 'f' in
     (try while true do ignore (Unix.single_write fd b 0 16384) done with Unix.Unix_error _ -> ());
     (try while true do ignore (Unix.single_write fd b 0 512) done with Unix.Unix_error _ -> ());
     Unix.close fd;
     check "full: told, and the old one there"
       (told (fun () -> Save.text (real "new") long) && read "new" = old && not (Sys.file_exists (real "new.new~")));
     check "full: a new one told, and not there" (told (fun () -> Save.text (real "other") long) && not (Sys.file_exists (real "other")));
     check "full: with_open_bin tells" (told (fun () -> Save.with_open_bin (real "third") (fun oc -> output_string oc long)));
     check "(Out_channel's does not)" (not (told (fun () -> Out_channel.with_open_bin (real "fourth") (fun oc -> output_string oc long))));
     Sys.remove (real "all of it");
     Save.text (real "new") long; check "room again: saved" (read "new" = long);
     top := "/tmp"; one ();
     Mynos.sleep 3.
   | [ "shaky"; program; seed; n; d; dev ] ->    (* the disk refuses some writes (run.sh) *)
     driver d dev;
     shaky := true;
     links := program = "ext2fs.byte";
     ignore (start ~program dev);
     let rnd = Random.State.make [| int_of_string seed |] in
     let on_disk () = match Unix.openfile (real "sync") [ Unix.O_WRONLY; Unix.O_CREAT ] 0o600 with
       | fd ->
         let ok = match Unix.fsync fd with () -> true | exception _ -> false in
         (try Unix.close fd with _ -> ());
         ok
       | exception _ -> false in
     let failed = ref 0 in
     (* an operation that failed may be done or not, whole: what is there now
        is the model from then on, if it is what it was but for that *)
     let again () =
       let was = Hashtbl.copy model and inodes = Hashtbl.create 64 in
       Hashtbl.reset model;
       let rec walk rel = Array.iter (fun n ->
           let p = if rel = "" then n else rel ^ "/" ^ n in
           if p <> "lost+found" && p <> "sync" then
             let st = Unix.lstat (real p) in
             match st.Unix.st_kind with
             | Unix.S_DIR -> Hashtbl.replace model p Dir; walk p
             | Unix.S_LNK -> Hashtbl.replace model p (Link (Unix.readlink (real p)))
             | _ ->
               let b = Bytes.of_string (read p) in
               (* (two names of one file are one: its inode's; FAT has none) *)
               let r = match Hashtbl.find_opt inodes st.Unix.st_ino with
                 | Some r when !links -> r
                 | _ -> let r = ref b in Hashtbl.replace inodes st.Unix.st_ino r; r in
               Hashtbl.replace model p (File r)) (Sys.readdir (if rel = "" then !top else real rel)) in
       walk "";
       let text = function Some Dir -> "D" | Some (Link t) -> "L" ^ t | Some (File r) -> "F" ^ Digest.bytes !r | None -> "" in
       let all = Hashtbl.create 64 in
       Hashtbl.iter (fun p _ -> Hashtbl.replace all p ()) was; Hashtbl.iter (fun p _ -> Hashtbl.replace all p ()) model;
       let differ = Hashtbl.fold (fun p () l -> if text (Hashtbl.find_opt was p) <> text (Hashtbl.find_opt model p) then p :: l else l) all [] in
       (* (a folder moved: all that is in it) *)
       let roots = List.filter (fun p -> not (List.exists (fun q -> below q p) differ)) differ in
       if List.length roots > 2 then fail "after an operation that failed, %d things are others: %s" (List.length roots) (String.concat ", " roots) in
     (try
        for _ = 1 to int_of_string n do
          match step rnd ~told:ignore with
          | () -> ()
          | exception ((Sys_error _ | Unix.Unix_error _) as e) ->
            incr failed;
            if !failed < 6 then say "ops: refused: %s" (Printexc.to_string e);
            if !failed > 40 then raise Exit;
            if wait_for on_disk 1200 then again () else raise Exit
        done;
        if on_disk () then compare_all ()
      with Exit -> say "ops: the disk takes nothing more"
         | e -> fail "%s" (Printexc.to_string e));
     (try Sys.remove (real "sync") with _ -> ());
     Mynos.sleep 4.;
     Hashtbl.iter (fun p t -> match t with
         | Dir -> say "model: D %s" p
         | Link text -> say "model: L %s %s" p text
         | File { contents = b } -> say "model: F %s %d %s" p (Bytes.length b) (Digest.to_hex (Digest.bytes b))) model;
     say "ops: %d operations, %d refused, %d things left: %s" (int_of_string n) !failed (Hashtbl.length model) (if !bad = 0 then "ok" else "FAIL")
   | "cuts" :: seed :: n :: d :: dev :: program when List.length program < 2 ->
     driver d dev;
     let program = match program with [ p ] -> p | _ -> "ext2fs.byte" in
     links := program = "ext2fs.byte";
     let log = Block.connect ~service:dev () in
     let at = ref 0 and lock = Mutex.create () in
     let sectors s = let n = (String.length s + 511) / 512 * 512 in s ^ String.make (n - String.length s) '\000' in
     let put s = Mutex.protect lock (fun () -> Block.write log !at s; at := !at + String.length s / 512) in
     let image = Bytes.of_string (In_channel.with_open_bin "/img/work" In_channel.input_all) in
     ignore (Thread.create (fun () ->
         Block.serve "work0" { Block.handle = fun (type a) _ (r : a Block.request) : a ->
             match r with
             | Block.Info -> Bytes.length image / 512
             | Block.Read (lba, n) -> Bytes.sub_string image (lba * 512) (n * 512)
             | Block.Write (lba, s) ->
               Bytes.blit_string s 0 image (lba * 512) (String.length s);
               put (sectors (Printf.sprintf "WRITE %d %d\n" lba (String.length s / 512)) ^ s)
             | Block.Flush -> ()
             | Block.Model -> ""
             | Block.Eject -> () }) ());
     ignore (wait_for (service "work0") 100);
     ignore (start ~program "work0");
     if not !links then replacing := (fun p -> put (sectors (Printf.sprintf "STAYS - - %s\n" p)));
     let rnd = Random.State.make [| int_of_string seed |] in
     let changed = Hashtbl.create 16 in
     (try
        for i = 1 to int_of_string n do
          (* (what an operation touches is promised no more until it is told) *)
          let touched = ref [] in
          put (sectors (Printf.sprintf "BEGIN %d\n" i));
          step rnd ~told:(fun p -> touched := p :: !touched);
          List.iter (fun p -> Hashtbl.replace changed p ()) !touched;
          put (sectors (Printf.sprintf "END %d\n" i));
          List.iter (fun p -> put (sectors (Printf.sprintf "TOUCH %d %s\n" i p))) !touched;
          (* what a program that asks for it has: on the disk now *)
          if i mod 5 = 0 then begin
            let fd = Unix.openfile (real "sync") [ Unix.O_WRONLY; Unix.O_CREAT ] 0o600 in
            Unix.fsync fd; Unix.close fd;
            Hashtbl.iter (fun p () -> put (sectors (match Hashtbl.find_opt model p with
                | Some (File { contents = b }) -> Printf.sprintf "SAFE %d %s %s\n" (Bytes.length b) (Digest.to_hex (Digest.bytes b)) p
                | Some (Link text) -> Printf.sprintf "SAFE link %s %s\n" text p
                | Some Dir -> Printf.sprintf "SAFE dir - %s\n" p
                | None -> Printf.sprintf "GONE - - %s\n" p))) changed;
            Hashtbl.reset changed
          end
        done
      with e -> fail "%s" (Printexc.to_string e));
     put (sectors "THE END\n");
     Mynos.sleep 1.;
     say "ops: %d operations, %d KB of writes put down, in %.1f s: %s" (int_of_string n) (!at / 2) (Mynos.uptime () -. t0)
       (if !bad = 0 then "ok" else "FAIL")
   | [ "after"; n; size; d; dev; program ] ->     (* N disks of SIZE sectors on the machine's, each as a cut left it (fatcuts.py) *)
     driver d dev;
     let all = Block.connect ~service:dev () and size = int_of_string size in
     for i = 0 to int_of_string n - 1 do
       let name = Printf.sprintf "work%d" i in
       ignore (Thread.create (fun () ->
           Block.serve name { Block.handle = fun (type a) _ (r : a Block.request) : a ->
               match r with
               | Block.Info -> size
               | Block.Read (lba, n) -> Block.read all (i * size + lba) n
               | Block.Write (lba, s) -> Block.write all (i * size + lba) s
               | Block.Flush -> ()
               | Block.Model -> ""
               | Block.Eject -> () }) ());
       ignore (wait_for (service name) 100);
       let pid = start ~program name in
       (try
          let rec walk rel l = Array.fold_left (fun l n ->
              let p = if rel = "" then n else rel ^ "/" ^ n in
              if Sys.is_directory (real p) then walk p (p :: l) else (ignore (read p); p :: l))
              l (let a = Sys.readdir (if rel = "" then !top else real rel) in Array.sort compare a; a) in
          (* every other file gone, and its room taken by new ones *)
          let files = List.filter (fun p -> not (Sys.is_directory (real p))) (walk "" []) in
          List.iteri (fun k p -> if (k + i) land 1 = 0 then Sys.remove (real p)
                       else Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 (real p) (fun oc -> output_string oc (String.make 3000 'a'))) files;
          for k = 1 to 20 do save (real (Printf.sprintf "after%d" k)) (fun oc -> output_string oc (String.make 20000 'b')) done
        with e -> fail "%s: %s" name (Printexc.to_string e));
       Mynos.sleep 1.5;
       Mynos.kill pid
     done;
     say "ops: after: %s disks: %s" n (if !bad = 0 then "ok" else "FAIL")
   | [ "posix"; d; dev ] ->                       (* tests/posix's program there *)
     driver d dev;
     ignore (ocamlrun ~io:true [ "pagerd.byte" ]);
     ignore (wait_for (service "pager") 200);
     ignore (start dev);
     let how = Mynos.wait (Mynos.spawn "posix" [| "posix"; !top |]) in
     Mynos.sleep 4.;
     say "ops: tests/posix there, 0 operations of ours: %s" (if how = Mynos.Exited 0 then "ok" else "FAIL")
   | [ "links"; d; dev ] ->                       (* links.c there, then on /tmp *)
    driver d dev;
    ignore (start dev);
    let how = Mynos.wait (Mynos.spawn "links" [| "links"; !top; "/tmp" |]) in
    Mynos.sleep 4.;
    say "ops: links there, 0 operations of ours: %s" (if how = Mynos.Exited 0 then "ok" else "FAIL")
  | [ "programs"; d; dev ] ->                    (* the shell's and utils's commands (programs.sh) *)
    driver d dev;
    ignore (start dev);
    List.iter (fun top ->
        Sys.chdir top;
        say "programs: in %s" top;
        ignore (Mynos.wait (ocamlrun [ "/bin/sh.byte"; "/programs.sh" ]))) [ !top; "/tmp" ];
    Mynos.sleep 4.
  | [ "fence"; d; dev ] ->                       (* a confined program, and links *)
    driver d dev;
    ignore (ocamlrun ~io:true [ "pagerd.byte" ]);
    ignore (wait_for (service "pager") 200);
    ignore (start dev);
    let disk = !top in
    let make f s = Out_channel.with_open_bin f (fun oc -> output_string oc s) in
    List.iter (fun top ->                        (* the disk, and /tmp *)
        List.iter (fun d -> Unix.mkdir (top ^ d) 0o755) [ "/in"; "/out"; "/ro" ];
        make (top ^ "/out/secret") "secret"; make (top ^ "/in/mine") "mine"; make (top ^ "/ro/shown") "shown";
        Unix.symlink "mine" (top ^ "/in/good");
        Unix.symlink "../out/secret" (top ^ "/in/l");
        Unix.symlink "../out" (top ^ "/in/ld");
        Unix.symlink (top ^ "/out/secret") (top ^ "/in/abs");
        Unix.symlink "../ro/shown" (top ^ "/in/shown")) [ disk; "/tmp" ];
    ignore (Mynos.wait (ocamlrun [ "init.byte"; "fenced"; disk; "/p"; "/r"; "ext2-" ^ dev ]));
    ignore (Mynos.wait (ocamlrun [ "init.byte"; "fenced"; "/tmp"; "/q"; "/s"; "tmpfs" ]));
    List.iter (fun top ->
        let read f = In_channel.with_open_bin (top ^ f) In_channel.input_all in
        let dir f = List.sort compare (Array.to_list (Sys.readdir (top ^ f))) in
        let st = Unix.stat (top ^ "/ro/shown") in
        say "ops: fence: %s: nothing outside changed: %s" top
          (if read "/out/secret" = "secret" && dir "/out" = [ "secret" ] && dir "/ro" = [ "shown" ] && read "/ro/shown" = "shown"
              && st.Unix.st_perm = 0o644 && st.Unix.st_mtime > 1e9 && (Unix.stat (top ^ "/out/secret")).Unix.st_nlink = 1 then "ok" else "FAIL"))
      [ disk; "/tmp" ]
  | _ -> say "ops: FAIL no such plan");
  say "ops: ended"
