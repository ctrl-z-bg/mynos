(* The ext2 reader's test (mynos-8byl.1): init.byte. For each image of the RAM
   disk (/img/NAME) it serves a block device of its own, NAME, starts ext2fs on
   it, and prints what it finds under /mnt/NAME: the suite compares it with
   the folder the image was made from (tests/ext2/mktree.py). Then images
   broken at random: ext2fs may refuse one, or answer some requests with an
   error; it must neither end nor stop answering. With a disk (ata0, vblk0):
   the same through its driver. *)

let say fmt = Printf.printf (fmt ^^ "\n%!")
let rec wait_for f n = f () || n > 0 && (Mynos.sleep 0.05; wait_for f (n - 1))
let service n () = match Mynos.lookup n with _ -> true | exception Mynos.Error _ -> false
let ocamlrun ?(io = false) a = Mynos.spawn ~io "ocamlrun" (Array.of_list ("ocamlrun" :: a))

(* a block device whose sectors are an image's *)
let serve_image name (image : Bytes.t ref) =
  ignore (Thread.create (fun () ->
      Block.serve name { Block.handle = fun (type a) _ (r : a Block.request) : a ->
          match r with
          | Block.Info -> Bytes.length !image / 512
          | Block.Read (lba, n) -> Bytes.sub_string !image (lba * 512) (n * 512)
          | Block.Write (lba, s) -> Bytes.blit_string s 0 !image (lba * 512) (String.length s)
          | Block.Flush -> ()
          | Block.Model -> "" }) ());
  ignore (wait_for (service name) 100)

let digest path size =
  In_channel.with_open_bin path (fun ic ->
      if size <= 1 lsl 20 then Digest.to_hex (Digest.string (really_input_string ic size))
      else begin
        let b = Buffer.create 262144 in
        for i = 0 to 63 do
          In_channel.seek ic (Int64.of_int (if i < 63 then (size - 4096) / 63 * i else size - 4096));
          Buffer.add_string b (really_input_string ic 4096)
        done;
        Digest.to_hex (Digest.string (Buffer.contents b))
      end)

(* each thing under dir, by f line; true if all could be read *)
let rec walk f top rel =
  let dir = if rel = "" then top else top ^ "/" ^ rel in
  Array.iter (fun name ->
      let r = if rel = "" then name else rel ^ "/" ^ name in
      let path = top ^ "/" ^ r in
      match (Unix.lstat path).Unix.st_kind with
      | Unix.S_LNK -> f (Printf.sprintf "L %s -> %s" r (Unix.readlink path))
      | exception Unix.Unix_error _ -> f ("L " ^ r)
      | _ ->
      match Sys.is_directory path with
      | true -> f ("D " ^ r); walk f top r
      | false ->
        (match In_channel.with_open_bin path In_channel.length with
         | n -> let n = Int64.to_int n in f (Printf.sprintf "F %s %d %s" r n (digest path n))
         | exception Sys_error _ -> f ("L " ^ r))
      | exception Sys_error _ -> f ("L " ^ r)) (Sys.readdir dir)

let start name =
  let pid = ocamlrun [ "ext2fs.byte"; name ] in
  let mounted () = match Mount.call Mount.List with
    | l -> List.exists (fun (e : Mount.entry) -> e.path = "/mnt/" ^ name || e.path = "mnt/" ^ name) l
    | exception _ -> false in
  let ended () = match Mynos.process_info pid with Some i -> not i.Mynos.alive | None -> true | exception _ -> true in
  ignore (wait_for (fun () -> mounted () || ended ()) 200);
  pid, mounted ()

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (wait_for (service "mount") 100);
  let plan = String.split_on_char ' ' (String.trim (In_channel.with_open_text "/plan" In_channel.input_all)) in
  let whole name =
    let t = Mynos.uptime () in
    match start name with
    | _, false -> say "ext2: %s: not mounted" name
    | _, true ->
      (match walk (fun l -> say "ext2 %s: %s" name l) ("/mnt/" ^ name) "" with
       | () ->
         say "ext2: %s: read in %.1f s" name (Mynos.uptime () -. t);
         if name = "dirty" || name = "wrong" then
           (match Out_channel.with_open_bin ("/mnt/" ^ name ^ "/b") (fun oc -> output_string oc "b") with
            | () -> say "ext2: %s: written" name
            | exception Sys_error e -> say "ext2: %s: not written: %s" name e)
       | exception e -> say "ext2: %s: FAIL %s" name (Printexc.to_string e)) in
  List.iter (fun what ->
      match String.split_on_char ':' what with
      | [ "image"; name ] ->
        serve_image name (ref (Bytes.of_string (In_channel.with_open_bin ("/img/" ^ name) In_channel.input_all)));
        whole name
      | [ "disk"; name; driver ] ->
        (match driver with
         | "ata" -> ignore (ocamlrun ~io:true [ "ata.byte" ])
         | d -> ignore (Mynos.spawn ~io:true d [| d |]));
        ignore (wait_for (service name) 200);
        whole name
      | [ "broken"; name; first; count ] ->
        let good = Bytes.of_string (In_channel.with_open_bin ("/img/" ^ name) In_channel.input_all) in
        let refused = ref 0 and read = ref 0 and died = ref 0 and stuck = ref 0 in
        for seed = int_of_string first to int_of_string first + int_of_string count - 1 do
          let rnd = Random.State.make [| seed |] in
          let b = Bytes.copy good in
          (* the superblock, the groups' table, the inodes, the directories:
             the first 300 KB, and a few anywhere *)
          for i = 0 to 40 + Random.State.int rnd 200 do
            let at = if i land 7 = 0 then Random.State.int rnd (Bytes.length b)
              else if i land 7 = 1 && seed land 3 = 0 then 1024 + Random.State.int rnd 200
              else 2048 + Random.State.int rnd (min 300000 (Bytes.length b - 2048)) in
            Bytes.set b at (Char.chr (if Random.State.bool rnd then Random.State.int rnd 256 else if Random.State.bool rnd then 255 else 0))
          done;
          let dev = Printf.sprintf "broken%d" seed in
          let image = ref b in
          serve_image dev image;
          let pid, up = start dev in
          if not up then incr refused
          else begin
            (* (a loop of directories can be deep: some hundred things) *)
            let n = ref 0 in
            (try walk (fun _ -> incr n; if !n > 300 then raise Exit) ("/mnt/" ^ dev) "" with _ -> ());
            (* and written: some of it may be refused, and none may end it *)
            for i = 0 to 5 do
              let p = Printf.sprintf "/mnt/%s/new%d" dev i in
              (try Out_channel.with_open_bin p (fun oc -> output_string oc (String.make (i * 9000) 'n')) with Sys_error _ -> ());
              (try if i land 1 = 0 then Sys.remove p else Sys.rename p (p ^ "x") with Sys_error _ -> ());
              (try Sys.mkdir (p ^ "d") 0o755 with Sys_error _ -> ())
            done;
            Array.iter (fun n -> try Sys.remove (Printf.sprintf "/mnt/%s/sub/%s" dev n) with Sys_error _ -> ())
              (try Sys.readdir (Printf.sprintf "/mnt/%s/sub" dev) with Sys_error _ -> [||]);
            let answered = ref false in
            ignore (Thread.create (fun () -> (try ignore (Sys.readdir ("/mnt/" ^ dev)) with Sys_error _ -> ()); answered := true) ());
            if not (wait_for (fun () -> !answered) 200) then (incr stuck; say "ext2: seed %d: FAIL no answer" seed);
            (match Mynos.process_info pid with
             | Some { Mynos.alive = true; _ } -> incr read
             | _ | exception _ -> incr died; say "ext2: seed %d: FAIL it ended" seed);
            (try Mount.call (Mount.Umount ("/mnt/" ^ dev)) with _ -> ());
            (try Mynos.kill pid with _ -> ())
          end;
          ignore (try Mynos.wait pid with _ -> Mynos.Exited 0);
          image := Bytes.empty                    (* (its server stays) *)
        done;
        say "ext2: broken %s: %d refused, %d read as far as they went, %d ended, %d without an answer: %s" name !refused !read
          !died !stuck (if !died + !stuck = 0 then "ok" else "FAIL")
      | _ -> ()) plan;
  say "ext2: ended"
